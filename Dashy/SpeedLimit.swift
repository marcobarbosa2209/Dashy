import Foundation
import CoreLocation

// MARK: - Speed-limit data model (OpenStreetMap via Overpass)

/// One OSM road, trimmed to what the sign needs. Geometry is [lat, lon] pairs, clipped to the downloaded tile.
struct OSMWay: Codable, Equatable {
    let id: Int64
    let tags: [String: String]
    let geom: [[Double]]
}

/// What the sign shows. 'estimated' limits (legal default / inherited / road-type) never trigger the over-limit alert.
struct RoadLimit: Equatable {
    enum Source: String { case tag, typeTag, inherited, legalDefault }
    var kmh: Int
    var source: Source
    var wayID: Int64
    var estimated: Bool { source != .tag }
}

/// Picks the road under the car and its limit. Pure functions, no I/O: unit-tested with real Porto fixtures.
enum SpeedLimitResolver {
    static let roadClasses: Set<String> = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential",
                                           "living_street", "service", "motorway_link", "trunk_link", "primary_link",
                                           "secondary_link", "tertiary_link"]
    static let landuseBuiltUp: Set<String> = ["residential", "commercial", "retail", "industrial"]
    static let matchRadius = 25.0

    // MARK: Parsing

    /// Overpass JSON -> ways (and built-up polygons). Returns nil when the body is not a valid Overpass answer
    /// (mirrors answer HTTP 200 with an HTML error page when their database is down).
    static func parseOverpass(_ data: Data) -> [OSMWay]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = json["elements"] as? [[String: Any]] else { return nil }
        if let remark = json["remark"] as? String, remark.lowercased().contains("error") || remark.lowercased().contains("timed out") { return nil }
        var out: [OSMWay] = []
        out.reserveCapacity(elements.count)
        for e in elements {
            guard (e["type"] as? String ?? "way") == "way",
                  let id = (e["id"] as? NSNumber)?.int64Value,
                  let tags = e["tags"] as? [String: String],
                  let g = e["geometry"] as? [[String: Any]] else { continue }
            let geom: [[Double]] = g.compactMap { p in
                guard let la = (p["lat"] as? NSNumber)?.doubleValue, let lo = (p["lon"] as? NSNumber)?.doubleValue else { return nil }
                return [la, lo]
            }
            guard geom.count >= 2 else { continue }
            let keep = ["highway", "maxspeed", "maxspeed:forward", "maxspeed:backward", "maxspeed:type", "source:maxspeed",
                        "zone:maxspeed", "zone:traffic", "name", "ref", "lit", "sidewalk", "oneway", "service", "expressway",
                        "landuse", "area", "access", "tunnel", "bridge", "layer", "junction"]
            out.append(OSMWay(id: id, tags: tags.filter { keep.contains($0.key) }, geom: geom))
        }
        return out
    }

    // MARK: Tag parsing

    /// "50", "50 km/h", "30 mph". nil for "none", "signals", "walk" (no usable number), conditionals etc.
    static func numericValue(_ raw: String) -> Int? {
        let v = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if v == "walk" { return 6 }
        let digits = v.prefix { $0.isNumber }
        guard let n = Int(digits), n >= 5, n <= 140 else { return nil }
        if v.contains("mph") { return Int((Double(n) * 1.609).rounded()) }
        return n
    }

    /// Legal default named by a tag such as maxspeed:type=PT:urban, maxspeed=PT:rural, source:maxspeed=PT:urban.
    static func typeValue(_ raw: String) -> Int? {
        let v = raw.lowercased()
        if v.contains("urban") { return 50 }
        if v.contains("rural") { return 90 }
        if v.contains("motorway") { return 120 }
        if v.contains("trunk") { return 100 }
        if v.contains("living_street") { return 20 }
        return nil
    }

    /// Explicit numeric limit of a way. 'forward' = the car drives along the way's node order (nil = unknown).
    static func explicitLimit(_ tags: [String: String], forward: Bool?) -> Int? {
        let dirKeys = forward == false ? ["maxspeed:backward", "maxspeed:forward"] : ["maxspeed:forward", "maxspeed:backward"]
        if let f = forward {
            if let v = tags[f ? "maxspeed:forward" : "maxspeed:backward"], let n = numericValue(v) { return n }
        }
        if let v = tags["maxspeed"], let n = numericValue(v) { return n }
        if let v = tags["zone:maxspeed"], let n = numericValue(v) { return n }
        // Direction unknown: only trust a directional value when it is the only one or both agree.
        let vals = dirKeys.compactMap { tags[$0] }.compactMap(numericValue)
        if forward == nil, let m = vals.min(), vals.allSatisfy({ $0 == m }) { return m }
        return nil
    }

    static func typeLimit(_ tags: [String: String]) -> Int? {
        for k in ["maxspeed", "maxspeed:type", "source:maxspeed", "zone:maxspeed", "zone:traffic"] {
            if let v = tags[k], numericValue(v) == nil, let n = typeValue(v) { return n }
        }
        return nil
    }

    // MARK: Geometry

    private struct Hit { var dist: Double; var bearing: Double }

    private static func nearest(_ w: OSMWay, lat: Double, lon: Double) -> Hit {
        let mPerLat = 111_320.0, mPerLon = 111_320.0 * cos(lat * .pi / 180)
        var best = Hit(dist: .infinity, bearing: 0)
        for i in 0..<(w.geom.count - 1) {
            let ax = (w.geom[i][1] - lon) * mPerLon, ay = (w.geom[i][0] - lat) * mPerLat
            let bx = (w.geom[i + 1][1] - lon) * mPerLon, by = (w.geom[i + 1][0] - lat) * mPerLat
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            let t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
            let px = ax + t * dx, py = ay + t * dy
            let d = (px * px + py * py).squareRoot()
            if d < best.dist { best = Hit(dist: d, bearing: (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)) }
        }
        return best
    }

    private static func inside(_ w: OSMWay, lat: Double, lon: Double) -> Bool {
        guard w.geom.count >= 4, w.geom.first == w.geom.last else { return false }
        var c = false
        var j = w.geom.count - 1
        for i in 0..<w.geom.count {
            let (yi, xi) = (w.geom[i][0], w.geom[i][1]), (yj, xj) = (w.geom[j][0], w.geom[j][1])
            if (yi > lat) != (yj > lat), lon < (xj - xi) * (lat - yi) / (yj - yi) + xi { c.toggle() }
            j = i
        }
        return c
    }

    private static func angleDiff(_ a: Double, _ b: Double) -> Double {
        var d = abs((a - b).truncatingRemainder(dividingBy: 360))
        if d > 180 { d = 360 - d }
        return d
    }

    private static func isDriveway(_ t: [String: String]) -> Bool {
        guard t["highway"] == "service" else { return false }
        if let s = t["service"], ["driveway", "parking_aisle", "drive-through", "alley", "emergency_access", "garage"].contains(s) { return true }
        return false
    }

    // MARK: Matching

    struct Match { var way: OSMWay; var dist: Double; var forward: Bool? }

    /// Nearest road within 25 m, preferring the one that runs in the car's direction. Service roads / driveways /
    /// parking aisles only count when nothing else is around. 'speedKmh' separates a viaduct from the street below it.
    static func bestMatch(_ ways: [OSMWay], lat: Double, lon: Double, course: Double, speedKmh: Double?,
                          previousWay: Int64? = nil) -> Match? {
        var main: [(Double, Match)] = [], minor: [(Double, Match)] = []
        for w in ways {
            guard let hw = w.tags["highway"], roadClasses.contains(hw), !isDriveway(w.tags) else { continue }
            if w.tags["access"] == "private" || w.tags["access"] == "no" { continue }
            let h = nearest(w, lat: lat, lon: lon)
            guard h.dist <= matchRadius else { continue }
            var score = h.dist
            var fwd: Bool?
            if course >= 0 {
                let diff = angleDiff(h.bearing, course)
                let line = diff > 90 ? 180 - diff : diff
                score += line * 0.3                 // roads crossing your direction count as further away
                let oneway = w.tags["oneway"]
                if oneway == "yes" || oneway == "true" || oneway == "1" || hw.hasPrefix("motorway") {
                    fwd = true; if diff > 120 { score += 20 }   // against a one-way: probably not it
                } else if oneway == "-1" { fwd = false }
                else { fwd = diff <= 90 }
            }
            if let v = speedKmh, v >= 0 {
                let fast = hw == "motorway" || hw == "trunk" || hw == "motorway_link"
                let slow = hw == "residential" || hw == "living_street" || hw == "service"
                if fast && v < 35 { score += 15 }       // crawling: probably the street under the viaduct
                if slow && v > 85 { score += 15 }       // fast: probably the road above
            }
            if let p = previousWay, p == w.id { score -= 6 }   // hysteresis
            let m = Match(way: w, dist: h.dist, forward: fwd)
            if hw == "service" { minor.append((score, m)) } else { main.append((score, m)) }
        }
        return (main.min { $0.0 < $1.0 } ?? minor.min { $0.0 < $1.0 })?.1
    }

    // MARK: Limit

    static func resolve(_ ways: [OSMWay], lat: Double, lon: Double, course: Double, speedKmh: Double?,
                        previousWay: Int64? = nil) -> RoadLimit? {
        guard let m = bestMatch(ways, lat: lat, lon: lon, course: course, speedKmh: speedKmh, previousWay: previousWay) else { return nil }
        let t = m.way.tags
        if let n = explicitLimit(t, forward: m.forward) { return RoadLimit(kmh: n, source: .tag, wayID: m.way.id) }
        if let n = typeLimit(t) { return RoadLimit(kmh: n, source: .typeTag, wayID: m.way.id) }
        guard t["highway"] != "service" else { return nil }
        if let n = inheritedLimit(for: m.way, in: ways, lat: lat, lon: lon) { return RoadLimit(kmh: n, source: .inherited, wayID: m.way.id) }
        if let n = legalDefault(for: m.way, in: ways, lat: lat, lon: lon) { return RoadLimit(kmh: n, source: .legalDefault, wayID: m.way.id) }
        return nil
    }

    /// Same road (same ref, else same name, same class) elsewhere in the tile with an explicit tag, all agreeing.
    static func inheritedLimit(for way: OSMWay, in ways: [OSMWay], lat: Double, lon: Double) -> Int? {
        let ref = way.tags["ref"], name = way.tags["name"]
        guard ref != nil || name != nil, let cls = way.tags["highway"] else { return nil }
        var values = Set<Int>()
        for w in ways where w.id != way.id && w.tags["highway"] == cls {
            let same = (ref != nil && w.tags["ref"] == ref) || (ref == nil && name != nil && w.tags["name"] == name)
            guard same, let n = explicitLimit(w.tags, forward: nil), nearest(w, lat: lat, lon: lon).dist <= 400 else { continue }
            values.insert(n)
        }
        return values.count == 1 ? values.first : nil
    }

    /// Portugal (Código da Estrada): 50 inside localities, 90 outside, 100 expressway, 120 motorway, 20 living street.
    /// Only returned when the road class and the built-up context agree; otherwise nil (no sign) rather than a guess.
    static func legalDefault(for way: OSMWay, in ways: [OSMWay], lat: Double, lon: Double) -> Int? {
        let t = way.tags
        guard let hw = t["highway"] else { return nil }
        switch hw {
        case "motorway":
            // 120 is the legal ceiling, but around cities (Via de Cintura, A28, bridges) the signed value is 70-90:
            // only guess it in open country.
            return builtUpScore(way, ways, lat: lat, lon: lon) == 0 ? 120 : nil
        case "living_street": return 20
        case "trunk":
            // Via rápida / IP / IC: signed 50-100 depending on the stretch (hold-out: the default was never right).
            // Only an explicit tag or the same road's tag nearby will do.
            return nil
        case "primary", "secondary", "tertiary", "unclassified", "residential":
            let s = builtUpScore(way, ways, lat: lat, lon: lon)
            if s >= 2 { return 50 }
            if s == 0 && hw != "residential" { return 90 }
            return nil
        default: return nil     // *_link, service: no default
        }
    }

    /// Evidence that the car is inside a locality. >= 2 urban, 0 rural, 1 unknown.
    static func builtUpScore(_ way: OSMWay, _ ways: [OSMWay], lat: Double, lon: Double) -> Int {
        let t = way.tags
        var s = 0
        if t["highway"] == "residential" || t["highway"] == "living_street" { s += 2 }
        if let l = t["lit"], l == "yes" || l == "automatic" { s += 1 }
        if let sw = t["sidewalk"], sw != "no", sw != "none" { s += 1 }
        let types = ["maxspeed:type", "source:maxspeed", "zone:traffic", "zone:maxspeed"].compactMap { t[$0]?.lowercased() }
        if types.contains(where: { $0.contains("urban") }) { return 3 }
        var streets = Set<Int64>(), slow = 0, fast = 0
        for w in ways {
            let tg = w.tags
            if let lu = tg["landuse"], landuseBuiltUp.contains(lu), inside(w, lat: lat, lon: lon) { s += 2 }
            guard let hw = tg["highway"], roadClasses.contains(hw), hw != "service", !hw.hasSuffix("_link"), hw != "motorway", hw != "trunk" else { continue }
            let d = nearest(w, lat: lat, lon: lon).dist
            if d <= 100 { streets.insert(w.id) }
            if d <= 150, let n = explicitLimit(tg, forward: nil) { if n <= 50 { slow += 1 } else if n >= 80 { fast += 1 } }
        }
        if streets.count >= 4 { s += 1 }
        if slow >= 1 && fast == 0 { s += 1 }
        if fast >= 1 && slow == 0 { s = max(0, s - 2) }
        return s
    }
}
