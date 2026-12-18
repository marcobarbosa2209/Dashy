import XCTest
import CoreLocation
@testable import Dashy

/// Real Porto data: Overpass-equivalent OpenStreetMap extract (BBBike Porto, 2026-12-05), the same 9,652 highway ways the
/// production query sees. Fixtures: Fixtures/porto_osm.json.
final class SpeedLimitTests: XCTestCase {
    struct P: Decodable { let lat: Double; let lon: Double; let course: Double; let speed: Double; let hw: String; let name: String; let wayId: Int64; let label: String? }
    struct Fx: Decodable { let ways: [OSMWay]; let curated: [P]; let weighted: [P]; let holdout: [P] }

    static let fx: Fx = {
        let url = Bundle(for: SpeedLimitTests.self).url(forResource: "porto_osm", withExtension: "json")!
        return try! JSONDecoder().decode(Fx.self, from: Data(contentsOf: url))
    }()

    // MARK: Old production algorithm, kept verbatim for the before/after comparison

    enum Legacy {
        static func parseValue(_ raw: String) -> Int? {
            let v = raw.lowercased().trimmingCharacters(in: .whitespaces)
            if v.contains("urban") { return 50 }
            if v.contains("rural") { return 90 }
            if v.contains("motorway") { return 120 }
            if v.contains("trunk") { return 100 }
            if v.contains("living_street") { return 20 }
            if v == "walk" { return 6 }
            let digits = v.prefix { $0.isNumber }
            guard let n = Int(digits), n > 0 else { return nil }
            return v.contains("mph") ? Int((Double(n) * 1.609).rounded()) : n
        }
        static func parseLimit(_ tags: [String: String]) -> Int? {
            for key in ["maxspeed", "maxspeed:forward", "maxspeed:backward", "maxspeed:type", "source:maxspeed", "zone:maxspeed"] {
                if let v = tags[key], let n = parseValue(v) { return n }
            }
            return nil
        }
        /// The old query: every way within 25 m, then nearest (+ angle penalty) wins, limit read from its tags.
        static func limit(_ ways: [OSMWay], lat: Double, lon: Double, course: Double) -> Int? {
            let mPerLat = 111_320.0, mPerLon = 111_320.0 * cos(lat * .pi / 180)
            var best: (Double, Int?)?
            for w in ways {
                guard let hw = w.tags["highway"], SpeedLimitResolver.roadClasses.contains(hw) else { continue }
                var minDist = Double.infinity, bearing = 0.0
                for i in 0..<(w.geom.count - 1) {
                    let ax = (w.geom[i][1] - lon) * mPerLon, ay = (w.geom[i][0] - lat) * mPerLat
                    let bx = (w.geom[i + 1][1] - lon) * mPerLon, by = (w.geom[i + 1][0] - lat) * mPerLat
                    let dx = bx - ax, dy = by - ay, len2 = dx * dx + dy * dy
                    let t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
                    let px = ax + t * dx, py = ay + t * dy
                    let d = (px * px + py * py).squareRoot()
                    if d < minDist { minDist = d; bearing = atan2(dx, dy) * 180 / .pi }
                }
                guard minDist <= 25 else { continue }   // Overpass way(around:25)
                var score = minDist
                if course >= 0 {
                    var diff = abs((bearing - course).truncatingRemainder(dividingBy: 180))
                    if diff > 90 { diff = 180 - diff }
                    score += diff * 0.3
                }
                if best == nil || score < best!.0 { best = (score, parseLimit(w.tags)) }
            }
            return best?.1 ?? nil
        }
    }

    // MARK: Tag parsing

    func testParseValues() {
        XCTAssertEqual(SpeedLimitResolver.numericValue("50"), 50)
        XCTAssertEqual(SpeedLimitResolver.numericValue("50 km/h"), 50)
        XCTAssertEqual(SpeedLimitResolver.numericValue("30 mph"), 48)
        XCTAssertEqual(SpeedLimitResolver.numericValue("walk"), 6)
        XCTAssertNil(SpeedLimitResolver.numericValue("none"))
        XCTAssertNil(SpeedLimitResolver.numericValue("signals"))
        XCTAssertNil(SpeedLimitResolver.numericValue("PT:urban"))
        XCTAssertNil(SpeedLimitResolver.numericValue("0"))
        XCTAssertEqual(SpeedLimitResolver.typeValue("PT:urban"), 50)
        XCTAssertEqual(SpeedLimitResolver.typeValue("PT:rural"), 90)
        XCTAssertEqual(SpeedLimitResolver.typeValue("PT:motorway"), 120)
    }

    func testExplicitDirectionAndPrecedence() {
        let t = ["maxspeed:forward": "70", "maxspeed:backward": "50"]
        XCTAssertEqual(SpeedLimitResolver.explicitLimit(t, forward: true), 70)
        XCTAssertEqual(SpeedLimitResolver.explicitLimit(t, forward: false), 50)
        XCTAssertNil(SpeedLimitResolver.explicitLimit(t, forward: nil), "disagreeing directions: do not guess")
        XCTAssertEqual(SpeedLimitResolver.explicitLimit(["maxspeed": "80", "maxspeed:forward": "60"], forward: false), 80)
        XCTAssertEqual(SpeedLimitResolver.explicitLimit(["zone:maxspeed": "30"], forward: nil), 30)
        XCTAssertNil(SpeedLimitResolver.explicitLimit(["maxspeed:type": "PT:urban"], forward: nil))
        XCTAssertEqual(SpeedLimitResolver.typeLimit(["maxspeed:type": "PT:urban"]), 50)
        XCTAssertEqual(SpeedProvider.parseLimit(["maxspeed": "40"]), 40)
        XCTAssertEqual(SpeedProvider.parseLimit(["source:maxspeed": "PT:rural"]), 90)
    }

    func testOverpassParserRejectsMirrorErrorPages() {
        let html = "<?xml version=\"1.0\"?><html><body>Error: runtime error: open64: 2 No such file</body></html>"
        XCTAssertNil(SpeedLimitResolver.parseOverpass(Data(html.utf8)))
        let timedOut = #"{"elements":[],"remark":"runtime error: Query timed out in \"query\" at line 3"}"#
        XCTAssertNil(SpeedLimitResolver.parseOverpass(Data(timedOut.utf8)))
        let ok = #"{"elements":[{"type":"way","id":1,"tags":{"highway":"residential","maxspeed":"30","foo":"bar"},"geometry":[{"lat":41.1,"lon":-8.6},{"lat":41.1001,"lon":-8.6}]}]}"#
        let ways = SpeedLimitResolver.parseOverpass(Data(ok.utf8))
        XCTAssertEqual(ways?.count, 1)
        XCTAssertEqual(ways?.first?.tags["maxspeed"], "30")
        XCTAssertNil(ways?.first?.tags["foo"])
    }

    // MARK: Matching and fallback (synthetic geometry on a real Porto latitude)

    private func way(_ id: Int64, _ tags: [String: String], _ geom: [[Double]]) -> OSMWay { OSMWay(id: id, tags: tags, geom: geom) }
    private let lat = 41.1579, lon = -8.6291
    /// A straight east-west road through the origin, d metres north of it.
    private func eastWest(_ d: Double) -> [[Double]] {
        let dl = d / 111_320.0
        return [[lat + dl, lon - 0.002], [lat + dl, lon + 0.002]]
    }

    func testServiceRoadNoLongerWinsOverRealRoad() {
        let service = way(1, ["highway": "service"], eastWest(3))
        let res = way(2, ["highway": "residential", "maxspeed": "30"], eastWest(12))
        XCTAssertNil(Legacy.limit([service, res], lat: lat, lon: lon, course: 90), "old code: parking-lot service way won and returned nil")
        let r = SpeedLimitResolver.resolve([service, res], lat: lat, lon: lon, course: 90, speedKmh: 30)
        XCTAssertEqual(r?.kmh, 30)
        XCTAssertEqual(r?.estimated, false)
    }

    func testDrivewayIgnoredEvenWhenAlone() {
        let d = way(1, ["highway": "service", "service": "driveway"], eastWest(2))
        XCTAssertNil(SpeedLimitResolver.resolve([d], lat: lat, lon: lon, course: 90, speedKmh: 20))
    }

    func testLegalDefaults() {
        let res = SpeedLimitResolver.resolve([way(1, ["highway": "residential", "name": "Rua X"], eastWest(2))], lat: lat, lon: lon, course: 90, speedKmh: 30)
        XCTAssertEqual(res?.kmh, 50); XCTAssertEqual(res?.source, .legalDefault); XCTAssertTrue(res!.estimated)
        XCTAssertEqual(SpeedLimitResolver.resolve([way(1, ["highway": "living_street"], eastWest(2))], lat: lat, lon: lon, course: 90, speedKmh: 10)?.kmh, 20)
        XCTAssertEqual(SpeedLimitResolver.resolve([way(1, ["highway": "motorway", "oneway": "yes"], eastWest(2))], lat: lat, lon: lon, course: 90, speedKmh: 100)?.kmh, 120)
        // A lone rural tertiary with no urban evidence: 90.
        XCTAssertEqual(SpeedLimitResolver.resolve([way(1, ["highway": "tertiary"], eastWest(2))], lat: lat, lon: lon, course: 90, speedKmh: 70)?.kmh, 90)
    }

    func testEstimateNeverBecomesExplicit() {
        let r = SpeedLimitResolver.resolve([way(1, ["highway": "residential", "maxspeed:type": "PT:urban"], eastWest(2))], lat: lat, lon: lon, course: 90, speedKmh: 30)
        XCTAssertEqual(r?.kmh, 50)
        XCTAssertEqual(r?.source, .typeTag)
        XCTAssertTrue(r!.estimated)
    }

    func testInheritFromSameNamedWay() {
        let a = way(1, ["highway": "secondary", "name": "Rua da Constituição"], eastWest(2))
        let b = way(2, ["highway": "secondary", "name": "Rua da Constituição", "maxspeed": "40"], [[lat + 0.001, lon + 0.003], [lat + 0.001, lon + 0.004]])
        let r = SpeedLimitResolver.resolve([a, b], lat: lat, lon: lon, course: 90, speedKmh: 40)
        XCTAssertEqual(r?.kmh, 40); XCTAssertEqual(r?.source, .inherited)
        let c = way(3, ["highway": "secondary", "name": "Rua da Constituição", "maxspeed": "50"], [[lat + 0.001, lon - 0.003], [lat + 0.001, lon - 0.004]])
        XCTAssertNotEqual(SpeedLimitResolver.resolve([a, b, c], lat: lat, lon: lon, course: 90, speedKmh: 40)?.source, .inherited, "disagreeing neighbours must not be inherited")
    }

    func testViaductVersusStreetBelow() {
        let viaduct = way(1, ["highway": "motorway", "oneway": "yes", "maxspeed": "90", "bridge": "yes"], eastWest(4))
        let street = way(2, ["highway": "residential", "maxspeed": "30"], eastWest(6))
        XCTAssertEqual(SpeedLimitResolver.resolve([viaduct, street], lat: lat, lon: lon, course: 90, speedKmh: 90)?.kmh, 90)
        XCTAssertEqual(SpeedLimitResolver.resolve([viaduct, street], lat: lat, lon: lon, course: 90, speedKmh: 20)?.kmh, 30, "crawling: it is the street under the VCI, not 90")
    }

    // MARK: Real Porto: before / after

    private func ways(near p: P, in all: [OSMWay]) -> [OSMWay] {
        // Same data a tile download would hold: everything within ~700 m.
        all.filter { w in w.geom.contains { abs($0[0] - p.lat) < 0.0065 && abs($0[1] - p.lon) < 0.0085 } }
    }

    struct Tally { var n = 0, legacyHit = 0, newShown = 0, newExplicit = 0, newEstimated = 0, none = 0 }

    private func tally(_ pts: [P], label: String) -> Tally {
        var t = Tally()
        var perClass: [String: Tally] = [:]
        for p in pts {
            let ws = ways(near: p, in: Self.fx.ways)
            let old = Legacy.limit(ws, lat: p.lat, lon: p.lon, course: p.course)
            let new = SpeedLimitResolver.resolve(ws, lat: p.lat, lon: p.lon, course: p.course, speedKmh: p.speed)
            for key in ["ALL", p.hw] {
                var c = perClass[key] ?? Tally()
                c.n += 1
                if old != nil { c.legacyHit += 1 }
                if let new { c.newShown += 1; if new.estimated { c.newEstimated += 1 } else { c.newExplicit += 1 } } else { c.none += 1 }
                perClass[key] = c
            }
        }
        for (k, c) in perClass.sorted(by: { $0.key < $1.key }) {
            print(String(format: "HITRATE %@ %@ n=%d before=%.1f%% after_shown=%.1f%% (explicit %.1f%% + estimated %.1f%%) none=%d", label, k, c.n,
                         100 * Double(c.legacyHit) / Double(c.n), 100 * Double(c.newShown) / Double(c.n),
                         100 * Double(c.newExplicit) / Double(c.n), 100 * Double(c.newEstimated) / Double(c.n), c.none))
        }
        t = perClass["ALL"] ?? t
        return t
    }

    func testBeforeAfterHitRate() {
        let cur = tally(Self.fx.curated, label: "curated57")
        let wtd = tally(Self.fx.weighted, label: "weighted300")
        XCTAssertGreaterThan(cur.newShown, cur.legacyHit)
        XCTAssertGreaterThan(wtd.newShown, wtd.legacyHit)
        XCTAssertGreaterThanOrEqual(wtd.newExplicit, wtd.legacyHit - wtd.n / 25, "the new matcher must not lose explicit hits")
    }

    /// Hide the tag of the way under the car (neighbours keep theirs) and see what the fallback says.
    func testHoldOutAccuracy() {
        var n = 0, shown = 0, exact = 0, within10 = 0, wrongHigh = 0
        var byClass: [String: (n: Int, shown: Int, exact: Int)] = [:]
        var wrongs: [String] = []
        let strip = ["maxspeed", "maxspeed:forward", "maxspeed:backward", "maxspeed:type", "source:maxspeed", "zone:maxspeed"]
        for p in Self.fx.holdout {
            var ws = ways(near: p, in: Self.fx.ways)
            guard let i = ws.firstIndex(where: { $0.id == p.wayId }), let truth = SpeedLimitResolver.explicitLimit(ws[i].tags, forward: nil) else { continue }
            var tags = ws[i].tags; for k in strip { tags[k] = nil }
            ws[i] = OSMWay(id: ws[i].id, tags: tags, geom: ws[i].geom)
            // The matcher must pick that same way for the comparison to mean anything
            guard let m = SpeedLimitResolver.bestMatch(ws, lat: p.lat, lon: p.lon, course: p.course, speedKmh: p.speed), m.way.id == p.wayId else { continue }
            n += 1
            var c = byClass[p.hw] ?? (0, 0, 0); c.n += 1
            if let r = SpeedLimitResolver.resolve(ws, lat: p.lat, lon: p.lon, course: p.course, speedKmh: p.speed) {
                XCTAssertTrue(r.estimated)
                shown += 1; c.shown += 1
                if r.kmh == truth { exact += 1; c.exact += 1 }
                if abs(r.kmh - truth) <= 10 { within10 += 1 }
                if r.kmh > truth + 10 { wrongHigh += 1; wrongs.append("\(p.hw) \(p.name) truth \(truth) est \(r.kmh) via \(r.source)") }
            }
            byClass[p.hw] = c
        }
        print(String(format: "HOLDOUT n=%d shown=%d (%.1f%%) exact=%d (%.1f%% of shown) within10=%d (%.1f%% of shown) estimate_more_than_10_too_high=%d",
                     n, shown, 100 * Double(shown) / Double(max(n, 1)), exact, 100 * Double(exact) / Double(max(shown, 1)),
                     within10, 100 * Double(within10) / Double(max(shown, 1)), wrongHigh))
        for (k, c) in byClass.sorted(by: { $0.key < $1.key }) {
            print("HOLDOUT \(k) n=\(c.n) shown=\(c.shown) exact=\(c.exact)")
        }
        for w in wrongs.prefix(12) { print("HOLDOUT_WRONG_HIGH \(w)") }
        XCTAssertGreaterThan(n, 100)
    }

    /// Roads the user named, printed so the report can quote them.
    func testNamedStreets() {
        for p in Self.fx.curated where (p.label ?? "").hasPrefix("named:") {
            let ws = ways(near: p, in: Self.fx.ways)
            let old = Legacy.limit(ws, lat: p.lat, lon: p.lon, course: p.course)
            let new = SpeedLimitResolver.resolve(ws, lat: p.lat, lon: p.lon, course: p.course, speedKmh: p.speed)
            print("NAMED \(p.label!) \(p.hw) \(p.name) at \(p.lat),\(p.lon) before=\(old.map(String.init) ?? "-") after=\(new.map { "\($0.kmh)\($0.estimated ? "~" : "") (\($0.source.rawValue))" } ?? "-")")
        }
    }

    // MARK: Network layer: failover, backoff, cache

    final class Stub: URLProtocol {
        nonisolated(unsafe) static var handler: ((URLRequest) -> (Int, Data))?
        nonisolated(unsafe) static var hits: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Stub.hits.append(request.url!.host!)
            let (code, data) = Stub.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func stubSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [Stub.self]; return URLSession(configuration: c)
    }
    private let okJSON = #"{"elements":[{"type":"way","id":7,"tags":{"highway":"residential","maxspeed":"30"},"geometry":[{"lat":41.1579,"lon":-8.63},{"lat":41.1579,"lon":-8.62}]}]}"#

    private func waitFor(_ cond: () -> Bool, _ secs: Double = 8) {
        let end = Date().addingTimeInterval(secs)
        while !cond() && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }

    func testMirrorFailoverAndDiskCache() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tiles-\(UUID().uuidString)")
        Stub.hits = []
        Stub.handler = { req in
            switch req.url!.host! {
            case "a.test": return (200, Data("<html>Error: runtime error: open64</html>".utf8))   // down mirror answers 200 + HTML
            case "b.test": return (502, Data("Gateway Timeout".utf8))
            default: return (200, Data(self.okJSON.utf8))
            }
        }
        let t = SpeedLimitTiles(directory: dir, session: stubSession())
        t.endpoints = ["https://a.test/x", "https://b.test/x", "https://c.test/x"]
        t.prefetch(lat: lat, lon: lon, course: -1)
        waitFor { t.ways(lat: self.lat, lon: self.lon) != nil }
        XCTAssertEqual(t.ways(lat: lat, lon: lon)?.first?.id, 7)
        XCTAssertEqual(Stub.hits, ["a.test", "b.test", "c.test"])
        // A fresh instance (new app launch) reads the tile from disk with no network at all.
        Stub.hits = []; Stub.handler = { _ in XCTFail("network used"); return (500, Data()) }
        let t2 = SpeedLimitTiles(directory: dir, session: stubSession())
        XCTAssertEqual(t2.ways(lat: lat, lon: lon)?.first?.id, 7)
        t2.prefetch(lat: lat, lon: lon, course: -1)
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertTrue(Stub.hits.isEmpty)
    }

    func testBackoffWhenEverythingFails() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tiles-\(UUID().uuidString)")
        Stub.hits = []
        Stub.handler = { _ in (503, Data()) }
        let t = SpeedLimitTiles(directory: dir, session: stubSession())
        t.endpoints = ["https://a.test/x", "https://b.test/x"]
        t.prefetch(lat: lat, lon: lon, course: -1)
        waitFor({ Stub.hits.count >= 2 }, 3)
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let first = Stub.hits.count
        for _ in 0..<10 { t.prefetch(lat: lat, lon: lon, course: -1) }      // hammering must not hit the network again
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(Stub.hits.count, first, "retry is delayed (3 s, 6 s, 12 s ...), not per GPS fix")
        XCTAssertNil(t.ways(lat: lat, lon: lon))
    }
}
