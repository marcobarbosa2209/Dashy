import Foundation
import CoreLocation

/// Configuration of the Dashy speed-limit backend (HERE posted limits, proxied by dashy-dashcam.com).
/// The token below is the ONLY place it appears in the app. It is a rate-limited client token for a read-only endpoint,
/// not a user credential. Nothing here is logged or printed.
enum DashySpeedBackend {
    static let endpoint = "https://dashy-dashcam.com/api/speed"
    static let clientToken = "YOUR_DASHY_CLIENT_TOKEN"
    static let tokenHeader = "x-dashy-token"
}

/// One GPS fix as the HERE client needs it (decoupled from CLLocation so it can be unit-tested).
struct HereFix {
    var lat: Double
    var lon: Double
    var course: Double        // degrees, < 0 when invalid
    var speedKmh: Double      // < 0 when unknown
    var accuracy: Double
    init(lat: Double, lon: Double, course: Double, speedKmh: Double, accuracy: Double = 5) {
        self.lat = lat; self.lon = lon; self.course = course; self.speedKmh = speedKmh; self.accuracy = accuracy
    }
    init(_ l: CLLocation) {
        self.init(lat: l.coordinate.latitude, lon: l.coordinate.longitude, course: l.course,
                  speedKmh: l.speed >= 0 ? l.speed * 3.6 : -1, accuracy: l.horizontalAccuracy)
    }
}

/// Client-side guard against single wrong answers (the road under an overpass, a ramp next to the motorway, a parallel road).
/// Pure logic, no clock or network; the replay tool in the report mirrors it in JS. Rules:
/// - a change inside the answer that gave the shown limit (a sign on the same road) is shown at once;
/// - an ordinary change from a new answer (under 30 km/h difference) is shown at once;
/// - a big change from a new answer must be confirmed by a second answer, or persist for 6 s and 80 m;
/// - an implausible drop (shown >= 90, new <= 60 while driving > 80 km/h) needs two answers AND falling speed (or three answers);
/// - with no value (gap, end of the covered stretch, failed request) the shown limit is kept for at most 6 s / 150 m, and never
///   beyond the cache rules (the caller passes holdAllowed = false then).
struct SpeedLimitGuard {
    static let confirmSeconds: TimeInterval = 6
    static let confirmMeters = 80.0
    static let holdSeconds: TimeInterval = 6
    static let holdMeters = 150.0
    static let candidateTimeout: TimeInterval = 30
    static let suspiciousDelta = 30

    private(set) var shown: Int?
    private var shownResp = -1
    private var lastT = 0.0, lastOdo = 0.0
    private(set) var candidate: Int?
    private var candResps = Set<Int>()
    private var candT0 = 0.0, candOdo0 = 0.0, candV0 = 0.0
    private var candImplausible = false

    /// A big change is waiting for more answers (2, or 3 for an implausible drop): the client may ask again early (still at most once per 5 s).
    var needsVerification: Bool { candidate != nil && candResps.count < (candImplausible ? 3 : 2) }

    mutating func reset() { self = SpeedLimitGuard() }

    static func implausibleDrop(from: Int?, to: Int, speedKmh v: Double) -> Bool {
        guard let from else { return false }
        return from >= 90 && to <= 60 && v > 80
    }

    /// raw: limit at this position from the latest answer (nil = none). resp: id of that answer. t: seconds, odo: metres, v: km/h.
    /// holdAllowed: the answer behind the shown limit is still within the cache rules (60 s / 1500 m). When it is not, the shown
    /// limit is never kept: a gap clears it and a different value replaces it at once.
    mutating func update(raw: Int?, resp: Int, t: Double, odo: Double, speedKmh v: Double, holdAllowed: Bool = true) -> Int? {
        guard let raw else {
            if shown != nil && (!holdAllowed || t - lastT > Self.holdSeconds || odo - lastOdo > Self.holdMeters) { shown = nil; candidate = nil }
            return shown
        }
        if raw == shown { lastT = t; lastOdo = odo; shownResp = resp; candidate = nil; return shown }
        if candidate != raw { candidate = raw; candResps = [resp]; candT0 = t; candOdo0 = odo; candV0 = v } else { candResps.insert(resp) }
        let accept: Bool
        let firstImplausible = shown == nil && raw <= 50 && v > 90
        candImplausible = Self.implausibleDrop(from: shown, to: raw, speedKmh: v) || firstImplausible
        if shown != nil && !holdAllowed {
            accept = true                                  // the shown limit is older than the cache rules: never keep it
        } else if candImplausible {
            accept = candResps.count >= 3 || (candResps.count >= 2 && (firstImplausible || v <= candV0 - 5 || v <= Double(raw) + 20))
        } else if let s = shown {
            if resp == shownResp || abs(raw - s) < Self.suspiciousDelta { accept = true }
            else { accept = candResps.count >= 2 || (t - candT0 >= Self.confirmSeconds && odo - candOdo0 >= Self.confirmMeters) }
        } else {
            accept = true
        }
        if accept { shown = raw; shownResp = resp; lastT = t; lastOdo = odo; candidate = nil }
        else if t - candT0 > Self.candidateTimeout { candidate = nil }
        return shown
    }
}

/// Posted speed limits ahead of the driver from the Dashy backend (HERE data), advanced by distance driven so the
/// shown number flips exactly where the real sign is passed. Thread-safe; the network call runs outside the lock.
final class HereSpeedLimit {
    struct Segment: Equatable { let from: Double; let to: Double; let kmh: Int }

    /// Injectable HTTP layer. Calls back exactly once with (body, HTTP status) or an error.
    typealias Transport = (URLRequest, @escaping (Result<(Data, Int), Error>) -> Void) -> Void

    // Tunables (design: request when < 400 m covered, >= 5 s and >= 150 m apart, drop on turn > 35 deg / stale 60 s / 1500 m)
    static let minCoverage = 400.0
    static let minInterval: TimeInterval = 5
    static let minRequestDistance = 150.0
    static let turnLimit = 35.0
    static let maxAge: TimeInterval = 60
    static let maxDistance = 1500.0
    static let minSpeedKmh = 5.0
    static let rateLimitCooldown: TimeInterval = 60
    static let authCooldown: TimeInterval = 600

    private struct Cache { var segments: [Segment]; var odo: Double; var date: Date; var course: Double; var id: Int }
    private struct TracePoint { let lat: Double; let lon: Double; let course: Double; let odo: Double; let date: Date }

    // Trace sent with each request so the backend matches the road from the driver's history, not from one point.
    static let traceSpacing = 70.0        // metres between trace points
    static let traceMaxBack = 400.0       // metres
    static let traceMaxAge: TimeInterval = 60
    static let traceCount = 3
    static let verifyMinDistance = 50.0   // an early "verification" request needs this much movement (and the 5 s rule)

    private let transport: Transport
    private let now: () -> Date
    private let lock = NSLock()
    private var cache: Cache?
    private var odo = 0.0
    private var prevFix: HereFix?
    private var inFlight = false
    private var generation = 0
    private var lastRequestDate: Date?
    private var lastRequestOdo: Double?
    private var lastFailureDate: Date?
    private var cooldownUntil = Date.distantPast
    private var lastCourse: Double?
    private var history: [TracePoint] = []
    private var responseCounter = 0
    private var limitGuard = SpeedLimitGuard()
    private var shownFrom: (date: Date, odo: Double)?   // answer that last gave the shown limit (for the cache rules on holds)
    private(set) var requestCount = 0
    /// Short human status for the debug log (no coordinates, no token).
    var onStatus: ((String) -> Void)?

    init(transport: @escaping Transport = HereSpeedLimit.urlSessionTransport, now: @escaping () -> Date = Date.init) {
        self.transport = transport; self.now = now
    }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 6
        c.timeoutIntervalForResource = 8
        c.waitsForConnectivity = false
        c.urlCache = nil
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    static func urlSessionTransport(_ req: URLRequest, _ done: @escaping (Result<(Data, Int), Error>) -> Void) {
        session.dataTask(with: req) { data, resp, err in
            if let err { done(.failure(err)); return }
            done(.success((data ?? Data(), (resp as? HTTPURLResponse)?.statusCode ?? 0)))
        }.resume()
    }

    /// Forget everything (recording stopped, user not Pro, setting off). Late responses are ignored.
    func reset() {
        lock.lock(); defer { lock.unlock() }
        resetLocked()
        cooldownUntil = .distantPast; lastFailureDate = nil
    }

    private func resetLocked() {
        generation += 1
        cache = nil; odo = 0; prevFix = nil; inFlight = false
        lastRequestDate = nil; lastRequestOdo = nil; lastCourse = nil
        history = []; limitGuard.reset(); shownFrom = nil
    }

    /// Call at every GPS fix. Returns the limit to SHOW at the driver's position now (after the guard), or nil (caller falls back to OSM).
    /// `enabled` must be the Pro + setting check evaluated for this fix: when false, no request is made and state is cleared.
    @discardableResult
    func update(_ fix: HereFix, enabled: Bool) -> Int? {
        guard enabled else { reset(); return nil }
        let t = now()
        var request: URLRequest?
        var gen = 0
        var sent = (odo: 0.0, date: Date.distantPast, course: 0.0)
        lock.lock()
        // Odometer: distance accumulated between fixes, only while actually moving (GPS jitter at a standstill is ignored).
        if let p = prevFix {
            let d = CLLocation(latitude: p.lat, longitude: p.lon).distance(from: CLLocation(latitude: fix.lat, longitude: fix.lon))
            if fix.speedKmh >= 3.6 || (fix.speedKmh < 0 && d > 5) { odo += d }
        }
        prevFix = fix
        let courseValid = fix.course >= 0 && fix.speedKmh > Self.minSpeedKmh
        if courseValid {
            if let c = cache, Self.angleDiff(c.course, fix.course) > Self.turnLimit {
                cache = nil; lastRequestOdo = nil       // turn: drop and re-request without waiting for 150 m
                limitGuard.reset(); shownFrom = nil      // the old road's limit must not survive a turn
                onStatus?("HERE: turn, cache dropped")
            }
            lastCourse = fix.course
        }
        if let c = cache, t.timeIntervalSince(c.date) > Self.maxAge || odo - c.odo > Self.maxDistance || t < c.date {
            cache = nil; lastRequestOdo = nil
            onStatus?("HERE: cache stale, dropped")
        }
        let needs = needsRequest(t), verify = !needs && limitGuard.needsVerification
        if courseValid, !inFlight, t >= cooldownUntil, needs || verify {
            let spacing = lastRequestDate.map { t.timeIntervalSince($0) >= Self.minInterval } ?? true
            let failSpacing = lastFailureDate.map { t.timeIntervalSince($0) >= Self.minInterval } ?? true
            let moved = lastRequestOdo.map { odo - $0 >= (verify ? Self.verifyMinDistance : Self.minRequestDistance) } ?? true
            if spacing && failSpacing && moved {
                inFlight = true; gen = generation
                lastRequestDate = t; requestCount += 1
                sent = (odo, t, fix.course)
                request = Self.makeRequest(fix, trace: traceLocked(t))
                if verify { onStatus?("HERE: verifying a big change") }
            }
        }
        if courseValid {
            history.append(TracePoint(lat: fix.lat, lon: fix.lon, course: fix.course, odo: odo, date: t))
            if history.count > 120 { history.removeFirst(history.count - 120) }
        }
        lock.unlock()

        if let request {
            transport(request) { [weak self] result in
                self?.handle(result, generation: gen, odoAtSend: sent.odo, dateAtSend: sent.date, course: sent.course)
            }
        }
        lock.lock(); defer { lock.unlock() }
        let raw = rawLimitLocked()
        let holdAllowed = shownFrom.map { t.timeIntervalSince($0.date) <= Self.maxAge && odo - $0.odo <= Self.maxDistance } ?? false
        let shown = limitGuard.update(raw: raw, resp: cache?.id ?? -1, t: t.timeIntervalSince1970, odo: odo,
                                      speedKmh: max(0, fix.speedKmh), holdAllowed: holdAllowed)
        if let c = cache, shown != nil, shown == raw { shownFrom = (c.date, c.odo) }
        if shown == nil { shownFrom = nil }
        return shown
    }

    /// Up to 3 earlier positions, >= 70 m apart, within the last 400 m and 60 s, oldest first: "lat,lon,course;...".
    private func traceLocked(_ t: Date) -> String {
        var out: [TracePoint] = []
        var lastOdo = odo
        for p in history.reversed() {
            if t.timeIntervalSince(p.date) > Self.traceMaxAge || odo - p.odo > Self.traceMaxBack { break }
            if lastOdo - p.odo >= Self.traceSpacing { out.insert(p, at: 0); lastOdo = p.odo; if out.count == Self.traceCount { break } }
        }
        return out.map { String(format: "%.5f,%.5f,%d", $0.lat, $0.lon, Int($0.course.rounded()) % 360) }.joined(separator: ";")
    }

    /// True when the cache does not cover the next ~400 m (or there is none).
    private func needsRequest(_ t: Date) -> Bool {
        guard let c = cache else { return true }
        let pos = odo - c.odo
        let end = c.segments.last?.to ?? 0
        return end - pos < Self.minCoverage
    }

    /// The raw limit at the current position from the latest answer (no guard), or nil: no cache, stale (> 60 s), past the covered stretch, or in a gap.
    func currentLimit() -> Int? {
        lock.lock(); defer { lock.unlock() }
        return rawLimitLocked()
    }

    private func rawLimitLocked() -> Int? {
        guard let c = cache else { return nil }
        let t = now()
        guard t >= c.date, t.timeIntervalSince(c.date) <= Self.maxAge else { return nil }
        let pos = odo - c.odo
        guard pos >= 0, pos <= Self.maxDistance else { return nil }
        return c.segments.first { pos >= $0.from && pos < $0.to }?.kmh
    }

    private func handle(_ result: Result<(Data, Int), Error>, generation gen: Int, odoAtSend: Double, dateAtSend: Date, course: Double) {
        lock.lock(); defer { lock.unlock() }
        guard gen == generation else { return }          // reset happened meanwhile
        inFlight = false
        switch result {
        case .failure:
            lastFailureDate = now(); onStatus?("HERE: network error, using OSM")
        case .success(let (data, code)):
            switch code {
            case 200:
                let segs = Self.parse(data)
                if segs.isEmpty {
                    cache = nil; lastRequestOdo = odoAtSend; lastFailureDate = now()
                    onStatus?("HERE: no data here, using OSM")
                } else {
                    responseCounter += 1
                    cache = Cache(segments: segs, odo: odoAtSend, date: dateAtSend, course: course, id: responseCounter)
                    lastRequestOdo = odoAtSend; lastFailureDate = nil
                    onStatus?("HERE: \(segs.count) segment(s)")
                }
            case 429:
                cooldownUntil = now().addingTimeInterval(Self.rateLimitCooldown); cache = nil
                onStatus?("HERE: rate limited, using OSM")
            case 401, 403:
                cooldownUntil = now().addingTimeInterval(Self.authCooldown); cache = nil
                onStatus?("HERE: token rejected, using OSM")
            default:
                lastFailureDate = now(); onStatus?("HERE: server error \(code), using OSM")
            }
        }
    }

    // MARK: Pure helpers

    static func makeRequest(_ f: HereFix, trace: String = "") -> URLRequest {
        var c = URLComponents(string: DashySpeedBackend.endpoint)!
        c.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.5f", f.lat)),
            URLQueryItem(name: "lon", value: String(format: "%.5f", f.lon)),
            URLQueryItem(name: "course", value: String(Int(f.course.rounded()) % 360)),
        ]
        if !trace.isEmpty { c.queryItems?.append(URLQueryItem(name: "trace", value: trace)) }
        var r = URLRequest(url: c.url!)
        r.setValue(DashySpeedBackend.clientToken, forHTTPHeaderField: DashySpeedBackend.tokenHeader)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.timeoutInterval = 6
        return r
    }

    /// {"ahead":[{"from":0,"to":184,"kmh":30},...]} -> sorted, validated segments. Garbage or empty -> [].
    static func parse(_ data: Data) -> [Segment] {
        struct Body: Decodable { struct S: Decodable { let from: Double; let to: Double; let kmh: Double }; let ahead: [S]? }
        guard let b = try? JSONDecoder().decode(Body.self, from: data), let a = b.ahead else { return [] }
        return a.filter { $0.from >= 0 && $0.to > $0.from && $0.kmh >= 5 && $0.kmh <= 200 }
            .map { Segment(from: $0.from, to: $0.to, kmh: Int($0.kmh.rounded())) }
            .sorted { $0.from < $1.from }
    }

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = abs((a - b).truncatingRemainder(dividingBy: 360))
        return d > 180 ? 360 - d : d
    }
}
