import Foundation

/// Downloads, caches (memory + disk) and serves road data per ~450 m tile.
/// One request fills a tile, so driving through a city costs one small request per few hundred metres instead of
/// one per 120 m, and a tile that was ever downloaded keeps working offline.
final class SpeedLimitTiles {
    static let shared = SpeedLimitTiles()

    struct Key: Hashable, Codable { let y: Int; let x: Int }
    struct Tile: Codable { let key: Key; let fetchedAt: Date; let ways: [OSMWay] }

    static let latStep = 0.004, lonStep = 0.005          // ~445 m x ~420 m at Porto's latitude
    static let latMargin = 0.0012, lonMargin = 0.0016    // ~130 m of context around each tile
    static let freshFor: TimeInterval = 30 * 24 * 3600
    static let emptyFreshFor: TimeInterval = 600
    static let maxTilesOnDisk = 400

    /// Mirrors tried in order. Privacy: only the tile's bounding box is sent, never an account or device id.
    static let defaultEndpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
    ]
    var endpoints = SpeedLimitTiles.defaultEndpoints

    private let lock = NSLock()
    private var mem: [Key: Tile] = [:]
    private var inFlight = Set<Key>()
    private var failures: [Key: (count: Int, retryAt: Date)] = [:]
    private var hostBadUntil: [String: Date] = [:]
    private var hostFails: [String: Int] = [:]
    private let dir: URL
    private let session: URLSession
    /// Last network outcome, for the debug log: "ok overpass-api.de 0.4s", "failed: ...".
    private(set) var lastStatus = "idle"
    var onStatus: ((String) -> Void)?

    init(directory: URL? = nil, session: URLSession? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpeedLimitTiles", isDirectory: true)
        dir = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var u = base; var rv = URLResourceValues(); rv.isExcludedFromBackup = true; try? u.setResourceValues(rv)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.waitsForConnectivity = false
        self.session = session ?? URLSession(configuration: cfg)
    }

    static func key(lat: Double, lon: Double) -> Key { Key(y: Int(floor(lat / latStep)), x: Int(floor(lon / lonStep))) }

    static func bounds(_ k: Key) -> (s: Double, w: Double, n: Double, e: Double) {
        (Double(k.y) * latStep - latMargin, Double(k.x) * lonStep - lonMargin,
         Double(k.y + 1) * latStep + latMargin, Double(k.x + 1) * lonStep + lonMargin)
    }

    static func query(_ k: Key) -> String {
        let b = bounds(k)
        let box = String(format: "%.5f,%.5f,%.5f,%.5f", b.s, b.w, b.n, b.e)
        return """
        [out:json][timeout:15];
        way[highway~"^(motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street|service|motorway_link|trunk_link|primary_link|secondary_link|tertiary_link)$"](\(box))->.h;
        way[landuse~"^(residential|commercial|retail|industrial)$"](\(box))->.l;
        .h out tags geom(\(box));
        .l out tags geom;
        """
    }

    // MARK: Reading

    /// Ways around a point if its tile is already loaded (memory or disk), else nil.
    func ways(lat: Double, lon: Double) -> [OSMWay]? {
        let k = Self.key(lat: lat, lon: lon)
        lock.lock()
        if let t = mem[k] { lock.unlock(); return t.ways }
        lock.unlock()
        guard let t = readDisk(k) else { return nil }
        lock.lock(); mem[k] = t; if mem.count > 24 { mem.removeValue(forKey: mem.keys.first { $0 != k }!) }; lock.unlock()
        return t.ways
    }

    /// Makes sure the tile for this point (and the next one along the course when close to the edge) is on the way.
    func prefetch(lat: Double, lon: Double, course: Double) {
        ensure(Self.key(lat: lat, lon: lon))
        guard course >= 0 else { return }
        let k = Self.key(lat: lat, lon: lon)
        let b = Self.bounds(k)
        let edge = 150.0, mLat = 111_320.0, mLon = 111_320.0 * cos(lat * .pi / 180)
        let tileS = b.s + Self.latMargin, tileN = b.n - Self.latMargin, tileW = b.w + Self.lonMargin, tileE = b.e - Self.lonMargin
        let rad = course * .pi / 180
        let dy = cos(rad), dx = sin(rad)
        var nk = k
        if dy > 0.38, (tileN - lat) * mLat < edge { nk = Key(y: nk.y + 1, x: nk.x) }
        if dy < -0.38, (lat - tileS) * mLat < edge { nk = Key(y: nk.y - 1, x: nk.x) }
        if dx > 0.38, (tileE - lon) * mLon < edge { nk = Key(y: nk.y, x: nk.x + 1) }
        if dx < -0.38, (lon - tileW) * mLon < edge { nk = Key(y: nk.y, x: nk.x - 1) }
        if nk != k { ensure(nk) }
    }

    // MARK: Loading

    private func ensure(_ k: Key) {
        lock.lock()
        if inFlight.contains(k) { lock.unlock(); return }
        if let f = failures[k], f.retryAt > Date() { lock.unlock(); return }
        let cached = mem[k]
        lock.unlock()
        if let t = cached ?? readDisk(k) {
            lock.lock(); mem[k] = t; lock.unlock()
            let age = Date().timeIntervalSince(t.fetchedAt)
            if age < (t.ways.isEmpty ? Self.emptyFreshFor : Self.freshFor) { return }
        }
        lock.lock(); inFlight.insert(k); lock.unlock()
        Task.detached(priority: .utility) { [weak self] in await self?.download(k) }
    }

    private func download(_ k: Key) async {
        let body = "data=" + (Self.query(k).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        var result: [OSMWay]?
        var note = ""
        for host in orderedHosts() {
            guard let url = URL(string: host) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 12
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("Dashy/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1") (iOS dashcam; +https://dashy-dashcam.vercel.app)",
                         forHTTPHeaderField: "User-Agent")
            req.httpBody = body.data(using: .utf8)
            let t0 = Date()
            do {
                let (data, resp) = try await session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, let ways = SpeedLimitResolver.parseOverpass(data) {
                    result = ways
                    note = "ok \(URL(string: host)?.host ?? host) \(String(format: "%.1f", Date().timeIntervalSince(t0)))s \(ways.count) ways"
                    hostOK(host)
                    break
                }
                note = "bad answer \(URL(string: host)?.host ?? host) http \(code)"
                hostBad(host, hard: code == 429 || code == 403 || code == 200)
            } catch {
                note = "failed \(URL(string: host)?.host ?? host): \((error as NSError).code)"
                hostBad(host, hard: false)
            }
        }
        lock.lock(); inFlight.remove(k); lock.unlock()
        publish(note)
        if let ways = result {
            let t = Tile(key: k, fetchedAt: Date(), ways: ways)
            lock.lock(); mem[k] = t; failures[k] = nil; lock.unlock()
            writeDisk(t)
        } else {
            lock.lock()
            let n = (failures[k]?.count ?? 0) + 1
            failures[k] = (n, Date().addingTimeInterval(min(120, 3 * pow(2, Double(n - 1)))))   // 3 s, 6 s, 12 s ... 2 min
            lock.unlock()
        }
    }

    private func publish(_ s: String) { lastStatus = s; onStatus?(s) }

    private func orderedHosts() -> [String] {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        let good = endpoints.filter { (hostBadUntil[$0] ?? .distantPast) <= now }
        let bad = endpoints.filter { (hostBadUntil[$0] ?? .distantPast) > now }.sorted { (hostBadUntil[$0]!) < (hostBadUntil[$1]!) }
        return good + bad.prefix(1)       // everything cooling down: still try the one that recovers first
    }
    private func hostOK(_ h: String) { lock.lock(); hostFails[h] = 0; hostBadUntil[h] = nil; lock.unlock() }
    private func hostBad(_ h: String, hard: Bool) {
        lock.lock()
        let n = (hostFails[h] ?? 0) + 1
        hostFails[h] = n
        hostBadUntil[h] = Date().addingTimeInterval(min(600, (hard ? 60 : 20) * pow(2, Double(n - 1))))
        lock.unlock()
    }

    // MARK: Disk

    private func file(_ k: Key) -> URL { dir.appendingPathComponent("\(k.y)_\(k.x).json") }
    private func readDisk(_ k: Key) -> Tile? {
        guard let d = try? Data(contentsOf: file(k)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(Tile.self, from: d)
    }
    private func writeDisk(_ t: Tile) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        guard let d = try? enc.encode(t) else { return }
        try? d.write(to: file(t.key), options: .atomic)
        trimDisk()
    }
    private func trimDisk() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]),
              files.count > Self.maxTilesOnDisk else { return }
        let sorted = files.sorted {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) <
            ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }
        for f in sorted.prefix(files.count - Self.maxTilesOnDisk) { try? fm.removeItem(at: f) }
    }

    #if DEBUG
    /// Fetches tiles for the given points one after another and logs the outcome to Documents/limitprobe.log.
    /// Launch with -limitProbe. The tile JSON ends up in Application Support/SpeedLimitTiles (pull with devicectl).
    func probe(_ pts: [(Double, Double)]) async {
        let log = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("limitprobe.log")
        var text = "probe start \(Date())\n"
        for (la, lo) in pts {
            let k = Self.key(lat: la, lon: lo)
            let t0 = Date()
            ensure(k)
            var tries = 0
            while ways(lat: la, lon: lo) == nil && tries < 60 { try? await Task.sleep(nanoseconds: 500_000_000); tries += 1; if tries % 20 == 0 { ensure(k) } }
            let n = ways(lat: la, lon: lo)?.count ?? -1
            text += "\(la),\(lo) tile \(k.y)_\(k.x) ways=\(n) \(String(format: "%.1f", Date().timeIntervalSince(t0)))s last=\(lastStatus)\n"
            try? text.write(to: log, atomically: true, encoding: .utf8)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
        text += "probe done\n"
        try? text.write(to: log, atomically: true, encoding: .utf8)
    }
    #endif

    /// Test/debug hook: put a tile straight into the cache (memory only).
    func inject(_ ways: [OSMWay], lat: Double, lon: Double) {
        let k = Self.key(lat: lat, lon: lon)
        lock.lock(); mem[k] = Tile(key: k, fetchedAt: Date(), ways: ways); lock.unlock()
    }
}
