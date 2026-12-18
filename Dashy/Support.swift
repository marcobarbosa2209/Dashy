import Foundation
import AVFoundation
import CoreLocation
import CoreMotion
import CoreImage
import UIKit

// MARK: - Settings

enum AudioMode: String, CaseIterable, Identifiable {
    case musicFriendly, playbackMix, callMode
    var id: String { rawValue }
    var title: String {
        switch self {
        case .musicFriendly: return "Play nicely with music"
        case .playbackMix:   return "Mix with music"
        case .callMode:      return "Most reliable (lowers music)"
        }
    }
    var detail: String {
        switch self {
        case .musicFriendly: return "Your music keeps playing at full volume. Try this first."
        case .playbackMix:   return "Use this if recording pauses while music is playing."
        case .callMode:      return "Recording never pauses, but iOS lowers your music volume."
        }
    }
}

enum OrientationSetting: String, CaseIterable, Identifiable {
    case auto, portrait, landscapeLeft, landscapeRight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .portrait: return "Portrait"
        case .landscapeLeft: return "Landscape (camera left)"
        case .landscapeRight: return "Landscape (camera right)"
        }
    }
}

enum RoadLens: String, CaseIterable, Identifiable {
    case ultraWide, wide, zoom2
    var id: String { rawValue }
    var title: String {
        switch self { case .ultraWide: return "0.5×"; case .wide: return "1×"; case .zoom2: return "2×" }
    }
}

enum PiPContent: String, CaseIterable, Identifiable {
    case dot, camera
    var id: String { rawValue }
    var title: String { self == .dot ? "Red dot" : "Live camera" }
}

enum SpeedUnit: String, CaseIterable, Identifiable {
    case kmh, mph
    var id: String { rawValue }
    var title: String { self == .kmh ? "km/h" : "mph" }
    func value(_ kmh: Double) -> Double { self == .kmh ? kmh : kmh / 1.609344 }
    /// km/h per displayed unit (for converting a value the user typed in their unit back to km/h).
    var kmhPerUnit: Double { self == .kmh ? 1 : 1.609344 }
    var distanceLabel: String { self == .kmh ? "km" : "mi" }
    func distance(_ km: Double) -> Double { self == .kmh ? km : km / 1.609344 }
    /// Read straight from UserDefaults so the capture queue can use it too.
    static var current: SpeedUnit {
        SpeedUnit(rawValue: UserDefaults.standard.string(forKey: "units") ?? "") ?? (Locale.current.usesMetricSystem ? .kmh : .mph)
    }
}

/// Speeds are kept in km/h everywhere; these convert for display only.
enum Units {
    static var label: String { SpeedUnit.current.title }
    static func speed(_ kmh: Double) -> Int { Int(SpeedUnit.current.value(kmh).rounded()) }
    static func text(_ kmh: Double?) -> String { kmh.map { "\(speed($0)) \(label)" } ?? "-- \(label)" }
    static var distanceLabel: String { SpeedUnit.current.distanceLabel }
    static func distance(_ km: Double) -> Double { SpeedUnit.current.distance(km) }
    /// "8.6 km" or "5.3 mi"
    static func distanceText(_ km: Double, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f %@", distance(km), distanceLabel)
    }
}

enum VideoQuality: String, CaseIterable, Identifiable {
    case standard, high, uhd
    var id: String { rawValue }
    var title: String { switch self { case .standard: return "Standard"; case .high: return "High"; case .uhd: return "4K" } }
    var detail: String {
        switch self {
        case .standard: return "1080p, standard bitrate"
        case .high: return "1080p, higher bitrate"
        case .uhd: return "3840×2160 road camera"
        }
    }
    var isPro: Bool { self != .standard }
    var roadWidth: Int32 { self == .uhd ? 3840 : 1920 }
    var bitrate: Int { switch self { case .standard: return 8_000_000; case .high: return 16_000_000; case .uhd: return 40_000_000 } }
}

enum LoopLength: Int, CaseIterable, Identifiable {
    case m15 = 15, m30 = 30, m45 = 45, h1 = 60, h2 = 120, h3 = 180
    var id: Int { rawValue }
    var title: String { rawValue < 60 ? "\(rawValue) min" : "\(rawValue / 60) h" }
    var isPro: Bool { rawValue > 45 }
}

extension AppSettings {
    /// "45 minutes" / "2 hours" for the current loop length.
    var loopDescription: String {
        let m = effectiveLoopMinutes
        return m < 60 ? "\(m) minutes" : (m == 60 ? "1 hour" : "\(m / 60) hours")
    }
}

enum AlertTolerance: Int, CaseIterable, Identifiable {
    case none = 0, five = 5, ten = 10
    var id: Int { rawValue }
    var title: String { "+\(rawValue)" }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    static let clipSeconds: Double = 60
    /// Loop length in 1-minute clips (the setting, capped for free users).
    static var maxLoopClips: Int { shared.effectiveLoopMinutes }

    private let d = UserDefaults.standard
    @Published var audioMode: AudioMode { didSet { d.set(audioMode.rawValue, forKey: "audioMode") } }
    @Published var orientation: OrientationSetting { didSet { d.set(orientation.rawValue, forKey: "orientation") } }
    @Published var pipContent: PiPContent { didSet { d.set(pipContent.rawValue, forKey: "pipContent") } }
    @Published var frontCamera: Bool { didSet { d.set(frontCamera, forKey: "frontCamera") } }
    @Published var flipCabin: Bool { didSet { d.set(flipCabin, forKey: "flipCabin") } }
    @Published var roadLens: RoadLens { didSet { d.set(roadLens.rawValue, forKey: "roadLens") } }
    @Published var speedLimits: Bool { didSet { d.set(speedLimits, forKey: "speedLimits") } }
    @Published var loopLength: LoopLength { didSet { d.set(loopLength.rawValue, forKey: "loopLength"); ClipStore.shared.prune() } }
    @Published var quality: VideoQuality { didSet { d.set(quality.rawValue, forKey: "quality") } }
    @Published var units: SpeedUnit { didSet { d.set(units.rawValue, forKey: "units") } }
    @Published var speedAlert: Bool { didSet { d.set(speedAlert, forKey: "speedAlert") } }
    @Published var alertTolerance: AlertTolerance { didSet { d.set(alertTolerance.rawValue, forKey: "alertTolerance") } }
    @Published var iCloudBackup: Bool { didSet { d.set(iCloudBackup, forKey: "iCloudBackup") } }
    @Published var iCloudWifiOnly: Bool { didSet { d.set(iCloudWifiOnly, forKey: "iCloudWifiOnly") } }
    @Published var dimScreen: Bool { didSet { d.set(dimScreen, forKey: "dimScreen") } }

    // Values the engine and UI actually use: Pro-only options fall back to the free ones.
    var effectiveLoopMinutes: Int { loopLength.isPro && !Entitlements.isProNow ? 45 : loopLength.rawValue }
    var effectiveQuality: VideoQuality { quality.isPro && !Entitlements.isProNow ? .standard : quality }
    var cabinEnabled: Bool { frontCamera }   // recorded for everyone; watching it needs Pro
    var speedLimitsEnabled: Bool { speedLimits && Entitlements.isProNow }

    /// Rough bytes for a loop of `minutes` at the given quality (road file, plus mix + cabin files when the cabin camera is on).
    func estimatedLoopBytes(minutes: Int? = nil, quality q: VideoQuality? = nil) -> Int64 {
        let road = Double((q ?? effectiveQuality).bitrate) * 60 / 8
        let cabin = cabinEnabled ? road + 4_000_000.0 * 60 / 8 : 0
        return Int64((road + cabin) * Double(minutes ?? effectiveLoopMinutes))
    }
    static var freeBytes: Int64 {
        let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    private init() {
        audioMode = AudioMode(rawValue: d.string(forKey: "audioMode") ?? "") ?? .musicFriendly
        orientation = OrientationSetting(rawValue: d.string(forKey: "orientation") ?? "") ?? .auto
        pipContent = PiPContent(rawValue: d.string(forKey: "pipContent") ?? "") ?? .dot
        frontCamera = d.object(forKey: "frontCamera") as? Bool ?? true
        flipCabin = d.object(forKey: "flipCabin") as? Bool ?? true
        roadLens = RoadLens(rawValue: d.string(forKey: "roadLens") ?? "") ?? .ultraWide
        speedLimits = d.object(forKey: "speedLimits") as? Bool ?? true
        loopLength = LoopLength(rawValue: d.integer(forKey: "loopLength")) ?? .m45
        quality = VideoQuality(rawValue: d.string(forKey: "quality") ?? "") ?? .standard
        units = SpeedUnit.current
        speedAlert = d.object(forKey: "speedAlert") as? Bool ?? true
        alertTolerance = AlertTolerance(rawValue: d.integer(forKey: "alertTolerance")) ?? .none
        iCloudBackup = d.object(forKey: "iCloudBackup") as? Bool ?? false
        iCloudWifiOnly = d.object(forKey: "iCloudWifiOnly") as? Bool ?? true
        dimScreen = d.object(forKey: "dimScreen") as? Bool ?? true   // the screen is the biggest power draw while recording
    }
}

// MARK: - Music fix

/// The old build used .playAndRecord + .videoChat. That turns on voice processing,
/// which makes iOS lower other apps' audio. Dashy records no sound, so it doesn't need that mode.
enum AudioSessionManager {
    static func apply(_ mode: AudioMode, log: @escaping (String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = AVAudioSession.sharedInstance()
            do {
                switch mode {
                case .musicFriendly:
                    try s.setCategory(.ambient, mode: .default, options: [])
                case .playbackMix:
                    try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                case .callMode:
                    try s.setCategory(.playAndRecord, mode: .videoChat,
                                      options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
                }
                try s.setActive(true)
                log("Audio: \(mode.title)")
            } catch {
                log("Audio session error: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Speed, location and speed limit

final class SpeedProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var kmh: Double?
    /// Explicit limit of the road you're on (km/h): posted HERE limit, else an OpenStreetMap tag. Drives the alert, the red HUD, trips and the video overlay.
    @Published private(set) var limit: Int?
    /// Limit inferred from road class / locality / the same road elsewhere (Portugal's legal defaults). Sign only, never alerts.
    @Published private(set) var estimatedLimit: Int?
    private let manager = CLLocationManager()
    private let alert = SpeedAlert()
    private let lock = NSLock()
    private var latestKmh: Double = -1
    private var latestLimit: Int?
    private var latestLocation: CLLocation?

    // Speed-limit lookups (all on limitQueue)
    private let limitQueue = DispatchQueue(label: "dashy.limit", qos: .utility)
    private var lastResolveLocation: CLLocation?
    private var lastResolveDate = Date.distantPast
    private var lastWayID: Int64?
    private let tiles = SpeedLimitTiles.shared
    /// Primary source: posted limits from the Dashy backend (HERE). OSM tiles above are the fallback.
    private(set) var here = HereSpeedLimit()
    #if DEBUG
    func setHereForTests(_ h: HereSpeedLimit) { limitQueue.sync { here = h } }
    #endif
    private var shownFromHere = false
    /// Evaluated at every fix (not latched at start), so a Pro status that is confirmed a moment after launch still counts.
    var limitsEnabledProvider: () -> Bool = {
        (UserDefaults.standard.object(forKey: "speedLimits") as? Bool ?? true) && Entitlements.isProNow
    }
    var limitsEnabled: Bool {
        get { limitsEnabledProvider() }
        set { limitsEnabledProvider = { newValue } }
    }
    /// Last tile download outcome (debug log).
    var onLimitStatus: ((String) -> Void)? { didSet { tiles.onStatus = onLimitStatus; here.onStatus = onLimitStatus } }

    /// Thread-safe reads for the capture queue.
    var current: Double? { lock.lock(); defer { lock.unlock() }; return latestKmh >= 0 ? latestKmh : nil }
    var currentLimit: Int? { lock.lock(); defer { lock.unlock() }; return latestLimit }
    var currentLocation: CLLocation? { lock.lock(); defer { lock.unlock() }; return latestLocation }

    var isSpeeding: Bool {
        guard let kmh, let limit else { return false }
        return kmh > Double(limit) + 2
    }

    override init() {
        super.init()
        manager.delegate = self
        // Best (not BestForNavigation): same GPS+Doppler speed, without the always-on sensor fusion of navigation mode.
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone   // keep: speed must refresh (and drop to 0) even when position barely changes
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        manager.requestWhenInUseAuthorization()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    #if DEBUG
    /// UI-preview only: fakes a speed and a road limit.
    func debugSet(kmh: Double?, limit: Int?, estimated: Int? = nil) { self.kmh = kmh; self.limit = limit; self.estimatedLimit = estimated }
    /// Simulator harness: feed a location as if CoreLocation delivered it.
    func debugFeed(_ l: CLLocation) { locationManager(manager, didUpdateLocations: [l]) }
    #endif

    func stop() {
        manager.stopUpdatingLocation()
        lock.lock(); latestKmh = -1; latestLimit = nil; latestLocation = nil; lock.unlock()
        limitQueue.async { self.lastResolveLocation = nil; self.lastWayID = nil; self.here.reset(); self.shownFromHere = false }
        DispatchQueue.main.async { self.kmh = nil; self.limit = nil; self.estimatedLimit = nil; self.alert.reset() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last, l.horizontalAccuracy >= 0 else { return }
        let v = l.speed >= 0 ? l.speed * 3.6 : -1
        lock.lock(); latestKmh = v; latestLocation = l; lock.unlock()
        DispatchQueue.main.async {
            self.kmh = v >= 0 ? v : nil
            self.alert.update(kmh: self.kmh, limit: self.limit)
        }
        resolveLimit(at: l)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    // MARK: Speed limit (HERE posted limits via the Dashy backend, OpenStreetMap tiles as fallback)

    private func resolveLimit(at l: CLLocation) {
        limitQueue.async { [self] in
            guard limitsEnabled, l.horizontalAccuracy < 65 else {
                #if DEBUG
                NSLog("LIMIT disabled=\(!limitsEnabled) acc=\(l.horizontalAccuracy)")
                #endif
                if !limitsEnabled { here.reset(); shownFromHere = false }   // free / setting off: nothing is kept, nothing is requested
                publish(nil)
                return
            }
            // Primary: posted limit from the backend, advanced by distance driven (evaluated at every fix so it flips at the sign).
            if let kmh = here.update(HereFix(l), enabled: true) {
                shownFromHere = true
                publishExplicit(kmh)
                return
            }
            if shownFromHere { shownFromHere = false; lastResolveLocation = nil; publish(nil) }   // HERE ended: do not keep its stale number
            // Fallback (OpenStreetMap). Re-resolve every ~8 m or 3 s (a lookup walks a few hundred road segments: cheap, but no need per fix).
            let moved = lastResolveLocation.map { l.distance(from: $0) } ?? .infinity
            guard moved > 8 || Date().timeIntervalSince(lastResolveDate) > 3 else { return }
            lastResolveLocation = l; lastResolveDate = Date()
            let lat = l.coordinate.latitude, lon = l.coordinate.longitude
            tiles.prefetch(lat: lat, lon: lon, course: l.course)
            guard let ways = tiles.ways(lat: lat, lon: lon) else {   // tile still downloading: keep what is shown
                #if DEBUG
                NSLog("LIMIT tile not loaded \(SpeedLimitTiles.key(lat: lat, lon: lon)) \(tiles.lastStatus)")
                #endif
                return
            }
            let r = SpeedLimitResolver.resolve(ways, lat: lat, lon: lon, course: l.course,
                                               speedKmh: l.speed >= 0 ? l.speed * 3.6 : nil, previousWay: lastWayID)
            #if DEBUG
            NSLog("LIMIT \(lat),\(lon) course \(l.course) ways=\(ways.count) -> \(r.map { "\($0.kmh) \($0.source.rawValue)" } ?? "nil")")
            #endif
            lastWayID = r?.wayID
            publish(r)
        }
    }

    private func publishExplicit(_ kmh: Int) {
        lock.lock(); latestLimit = kmh; lock.unlock()
        DispatchQueue.main.async {
            if self.limit != kmh { self.limit = kmh }
            if self.estimatedLimit != nil { self.estimatedLimit = nil }
        }
    }

    private func publish(_ r: RoadLimit?) {
        let explicit = (r?.estimated == false) ? r?.kmh : nil
        let est = (r?.estimated == true) ? r?.kmh : nil
        lock.lock(); latestLimit = explicit; lock.unlock()
        DispatchQueue.main.async {
            if self.limit != explicit { self.limit = explicit }
            if self.estimatedLimit != est { self.estimatedLimit = est }
        }
    }

    /// Kept for tests and callers that only have the tags: explicit numeric limit, else the type-tag default.
    static func parseLimit(_ tags: [String: String]) -> Int? {
        SpeedLimitResolver.explicitLimit(tags, forward: nil) ?? SpeedLimitResolver.typeLimit(tags)
    }
}

// MARK: - Orientation (accelerometer, works with rotation lock and in background)

enum VideoOrientation: String {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight

    /// AVCaptureConnection.videoRotationAngle for this *device* orientation.
    var angle: CGFloat {
        switch self {
        case .portrait: return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft: return 0
        case .landscapeRight: return 180
        }
    }
    var isLandscape: Bool { self == .landscapeLeft || self == .landscapeRight }
    var title: String { isLandscape ? "Landscape" : "Portrait" }

    init(_ s: OrientationSetting, auto: VideoOrientation) {
        switch s {
        case .auto: self = auto
        case .portrait: self = .portrait
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        }
    }
}

final class OrientationMonitor {
    private let motion = CMMotionManager()
    private let queue = OperationQueue()
    private let lock = NSLock()
    private var _current: VideoOrientation = .portrait
    private var candidate: VideoOrientation = .portrait
    private var candidateSince = Date()

    var current: VideoOrientation { lock.lock(); defer { lock.unlock() }; return _current }

    func start() {
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        motion.accelerometerUpdateInterval = 0.33   // 3 Hz is plenty for a 0.8 s debounce
        motion.startAccelerometerUpdates(to: queue) { [weak self] data, _ in
            guard let self, let a = data?.acceleration else { return }
            var o: VideoOrientation?
            if abs(a.x) > 0.7 && abs(a.x) > abs(a.y) {
                o = a.x < 0 ? .landscapeLeft : .landscapeRight
            } else if abs(a.y) > 0.7 && abs(a.y) > abs(a.x) {
                o = a.y < 0 ? .portrait : .portraitUpsideDown
            }
            guard let o else { return }   // flat: keep the last orientation
            if o != self.candidate { self.candidate = o; self.candidateSince = Date(); return }
            if Date().timeIntervalSince(self.candidateSince) > 0.8 {
                self.lock.lock(); self._current = o; self.lock.unlock()
            }
        }
    }

    func stop() { motion.stopAccelerometerUpdates() }
}

// MARK: - Burned-in overlay (speed, date/time, camera tag)

final class OverlayRenderer {
    /// Three small "pill" images (speed, time, camera tag) instead of one full-frame bitmap: the text changes once a
    /// second, and a full-size transparent bitmap per camera meant 8 MB of CPU drawing + GPU upload + a full-frame blend input.
    private var cache: [String: CIImage] = [:]

    func composite(over bg: CIImage, size: CGSize, speed: String, time: String, tag: String) -> CIImage {
        let sf = max(min(size.width, size.height) / 720, 0.5)
        let m = 20 * sf
        let big = UIFont.monospacedDigitSystemFont(ofSize: 34 * sf, weight: .heavy)
        let mid = UIFont.monospacedDigitSystemFont(ofSize: 26 * sf, weight: .semibold)
        let small = UIFont.systemFont(ofSize: 18 * sf, weight: .bold)
        let sp = pill(speed, big, sf: sf, dot: false), tp = pill(time, mid, sf: sf, dot: false), gp = pill("DASHY · \(tag)", small, sf: sf, dot: true)
        // UIKit-style rects (origin top-left), converted to Core Image (origin bottom-left) below.
        let sRect = CGPoint(x: m, y: size.height - m - sp.size.height)
        let tRect = CGPoint(x: size.width - m - tp.size.width, y: size.height - m - tp.size.height)
        let gRect = CGPoint(x: size.width - m - gp.size.width, y: m)
        var out = bg
        for (p, o) in [(sp, sRect), (tp, tRect), (gp, gRect)] {
            let placed = p.image.transformed(by: CGAffineTransform(translationX: o.x, y: size.height - o.y - p.size.height))
            out = placed.composited(over: out)
        }
        return out
    }

    private func pill(_ text: String, _ font: UIFont, sf: CGFloat, dot: Bool) -> (image: CIImage, size: CGSize) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let ts = (text as NSString).size(withAttributes: attrs)
        let padX = 14 * sf, padY = 7 * sf
        let dotW: CGFloat = dot ? 16 * sf : 0
        let w = ceil(ts.width + 2 * padX + dotW), h = ceil(ts.height + 2 * padY)
        let key = "\(text)|\(Int(font.pointSize * 10))|\(dot)"   // font size already encodes the frame scale
        if let c = cache[key] { return (c, CGSize(width: w, height: h)) }
        if cache.count > 24 { cache.removeAll() }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = 1
        fmt.opaque = false
        let ui = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: fmt).image { _ in
            let r = CGRect(x: 0, y: 0, width: w, height: h)
            UIColor.black.withAlphaComponent(0.55).setFill()
            UIBezierPath(roundedRect: r, cornerRadius: h / 2).fill()
            if dot {
                UIColor.systemRed.setFill()
                let d = 9 * sf
                UIBezierPath(ovalIn: CGRect(x: padX, y: r.midY - d / 2, width: d, height: d)).fill()
            }
            (text as NSString).draw(at: CGPoint(x: padX + dotW, y: padY), withAttributes: attrs)
        }
        let ci = ui.cgImage.map { CIImage(cgImage: $0) } ?? CIImage.empty()
        cache[key] = ci
        return (ci, CGSize(width: w, height: h))
    }
}

// MARK: - Clip storage (45 × 1 min loop + saved clips)

struct ClipMeta: Codable {
    var id: String
    var drive: String
    var start: Date
    var duration: Double
    var orientation: String
    var maxKmh: Double?
    var avgKmh: Double?
    var saved: Bool
    var pauses: [Double]
}

struct Clip: Identifiable, Hashable {
    let folder: URL
    var meta: ClipMeta
    var id: String { meta.id }

    static func == (a: Clip, b: Clip) -> Bool { a.id == b.id && a.meta.saved == b.meta.saved }
    func hash(into h: inout Hasher) { h.combine(id) }

    enum Variant: String, CaseIterable, Identifiable {
        case mix, back, front
        var id: String { rawValue }
        var title: String {
            switch self { case .mix: return "Mix"; case .back: return "Road"; case .front: return "Cabin" }
        }
        /// The cabin camera is always recorded, but only Pro can watch it (Mix includes the cabin inset).
        var requiresPro: Bool { self != .back }
    }

    func url(_ v: Variant) -> URL { folder.appendingPathComponent("\(v.rawValue).mov") }
    func has(_ v: Variant) -> Bool { FileManager.default.fileExists(atPath: url(v).path) }
    var variants: [Variant] { Variant.allCases.filter { has($0) } }
    var thumbURL: URL { folder.appendingPathComponent("thumb.jpg") }
    var end: Date { meta.start.addingTimeInterval(meta.duration) }
}

final class ClipStore: ObservableObject {
    static let shared = ClipStore()

    @Published private(set) var clips: [Clip] = []   // newest first
    @Published private(set) var bytesUsed: Int64 = 0

    let root: URL
    private let io = DispatchQueue(label: "dashy.store")
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    var loopCount: Int { clips.filter { !$0.meta.saved }.count }
    var savedCount: Int { clips.filter { $0.meta.saved }.count }

    private init() {
        root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Clips", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func newFolder(id: String) -> URL {
        let f = root.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }

    func writeMeta(_ m: ClipMeta, in folder: URL) {
        if let data = try? encoder.encode(m) {
            try? data.write(to: folder.appendingPathComponent("meta.json"), options: .atomic)
        }
    }

    func reload() {
        io.async {
            let fm = FileManager.default
            let folders = (try? fm.contentsOfDirectory(at: self.root, includingPropertiesForKeys: nil)) ?? []
            var out: [Clip] = []
            var bytes: Int64 = 0
            for f in folders {
                guard let data = try? Data(contentsOf: f.appendingPathComponent("meta.json")),
                      let m = try? self.decoder.decode(ClipMeta.self, from: data) else { continue }
                out.append(Clip(folder: f, meta: m))
                for file in (try? fm.contentsOfDirectory(at: f, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
                    bytes += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
            }
            out.sort { $0.meta.start > $1.meta.start }
            DispatchQueue.main.async { self.clips = out; self.bytesUsed = bytes }
        }
    }

    func setSaved(_ clip: Clip, _ saved: Bool) {
        var m = clip.meta
        m.saved = saved
        writeMeta(m, in: clip.folder)
        reload()
    }

    /// Marks the newest finished clip as saved (used by "Save last 2 min").
    func saveNewest() {
        if let c = clips.first { setSaved(c, true) }
    }

    func delete(_ clip: Clip) {
        try? FileManager.default.removeItem(at: clip.folder)
        reload()
    }

    func deleteAllLoop() {
        for c in clips where !c.meta.saved { try? FileManager.default.removeItem(at: c.folder) }
        reload()
    }

    /// Keeps the newest 45 unsaved clips. Saved clips are never deleted automatically.
    func prune() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-noPrune") { reload(); return }   // measurement runs must not delete the loop
        #endif
        io.async {
            let fm = FileManager.default
            let folders = (try? fm.contentsOfDirectory(at: self.root, includingPropertiesForKeys: [.creationDateKey])) ?? []
            var loop: [(URL, Date)] = []
            for f in folders {
                if let data = try? Data(contentsOf: f.appendingPathComponent("meta.json")),
                   let m = try? self.decoder.decode(ClipMeta.self, from: data) {
                    if !m.saved { loop.append((f, m.start)) }
                } else {
                    // Leftover folder from a crash (no meta) older than 10 min
                    let created = (try? f.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                    if Date().timeIntervalSince(created) > 600 { try? fm.removeItem(at: f) }
                }
            }
            loop.sort { $0.1 > $1.1 }
            for (f, _) in loop.dropFirst(AppSettings.maxLoopClips) { try? fm.removeItem(at: f) }
        }
        reload()
    }

    func makeThumbnail(for folder: URL) {
        let src = ["mix", "back", "front"].map { folder.appendingPathComponent("\($0).mov") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let src else { return }
        Task.detached {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: src))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            if let result = try? await gen.image(at: CMTime(seconds: 1, preferredTimescale: 600)),
               let jpg = UIImage(cgImage: result.image).jpegData(compressionQuality: 0.7) {
                try? jpg.write(to: folder.appendingPathComponent("thumb.jpg"))
                self.reload()
            }
        }
    }
}


// MARK: - Trips (GPS track per drive, kept even after the loop deletes the videos)

struct TrackPoint: Codable, Hashable {
    var t: Date
    var lat: Double
    var lon: Double
    var kmh: Double
    var limit: Int?
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
    var speeding: Bool { limit.map { kmh > Double($0) + 2 } ?? false }
}

struct Trip: Codable, Identifiable, Hashable {
    var id: String          // = drive id
    var start: Date
    var end: Date
    var points: [TrackPoint]
    var maxKmh: Double
    var distanceKm: Double
    var duration: TimeInterval { end.timeIntervalSince(start) }

    /// Point closest in time to `date`.
    func point(at date: Date) -> TrackPoint? {
        guard !points.isEmpty else { return nil }
        var lo = 0, hi = points.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].t < date { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(points[lo - 1].t.timeIntervalSince(date)) < abs(points[lo].t.timeIntervalSince(date)) { return points[lo - 1] }
        return points[lo]
    }

    func nearest(to c: CLLocationCoordinate2D) -> TrackPoint? {
        let target = CLLocation(latitude: c.latitude, longitude: c.longitude)
        return points.min { CLLocation(latitude: $0.lat, longitude: $0.lon).distance(from: target)
                          < CLLocation(latitude: $1.lat, longitude: $1.lon).distance(from: target) }
    }
}

final class TripStore: ObservableObject {
    static let shared = TripStore()
    @Published private(set) var trips: [Trip] = []    // newest first

    private let root: URL
    private let io = DispatchQueue(label: "dashy.trips")
    private let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    private init() {
        root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Trips", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    private func url(_ id: String) -> URL { root.appendingPathComponent("\(id).json") }

    func append(_ points: [TrackPoint], drive: String) {
        guard !points.isEmpty, !drive.isEmpty else { return }
        io.async {
            var trip = (try? Data(contentsOf: self.url(drive))).flatMap { try? self.decoder.decode(Trip.self, from: $0) }
                ?? Trip(id: drive, start: points[0].t, end: points[0].t, points: [], maxKmh: 0, distanceKm: 0)
            var last = trip.points.last.map { CLLocation(latitude: $0.lat, longitude: $0.lon) }
            for p in points {
                let loc = CLLocation(latitude: p.lat, longitude: p.lon)
                if let last { trip.distanceKm += loc.distance(from: last) / 1000 }
                last = loc
                trip.points.append(p)
                trip.maxKmh = max(trip.maxKmh, p.kmh)
            }
            trip.start = min(trip.start, points[0].t)
            trip.end = max(trip.end, points[points.count - 1].t)
            if let data = try? self.encoder.encode(trip) { try? data.write(to: self.url(drive), options: .atomic) }
            self.loadAll()
        }
    }

    func reload() { io.async { self.loadAll() } }

    #if DEBUG
    /// UI testing only (`-uiSeed`): writes six synthetic Lisbon trips over the last three weeks, once.
    func debugSeed() {
        io.async {
            let days: [Double] = [1, 3, 5, 9, 15, 21]
            for (n, d) in days.enumerated() {
                let id = "demo-\(n)"
                guard !FileManager.default.fileExists(atPath: self.url(id).path) else { continue }
                let start = Date().addingTimeInterval(-d * 86_400 - 3_600)
                var lat = 38.7223 + Double(n) * 0.004, lon = -9.1393 - Double(n) * 0.003
                var pts: [TrackPoint] = []
                var km = 0.0, top = 0.0
                for s in 0..<(600 + n * 120) {
                    let t = Double(s)
                    var v = 45 + 30 * sin(t / 40) + 10 * sin(t / 7 + Double(n))
                    if s % 140 > 120 { v += 25 }                       // short bursts over the limit
                    if s % 211 == 0 { v = max(8, v - 38) }             // a harsh brake now and then
                    v = max(0, v)
                    let limit = s < 300 ? 50 : 90
                    let bearing = (Double(n) * 40 + t / 6).truncatingRemainder(dividingBy: 360) * .pi / 180
                    let step = v / 3.6
                    lat += cos(bearing) * step / 111_320
                    lon += sin(bearing) * step / (111_320 * cos(lat * .pi / 180))
                    km += step / 1000; top = max(top, v)
                    pts.append(TrackPoint(t: start.addingTimeInterval(t), lat: lat, lon: lon, kmh: v, limit: limit))
                }
                let trip = Trip(id: id, start: pts[0].t, end: pts[pts.count - 1].t, points: pts, maxKmh: top, distanceKm: km)
                if let data = try? self.encoder.encode(trip) { try? data.write(to: self.url(id), options: .atomic) }
            }
            self.loadAll()
        }
    }
    #endif

    func delete(_ trip: Trip) {
        io.async {
            try? FileManager.default.removeItem(at: self.url(trip.id))
            self.loadAll()
        }
    }

    private func loadAll() {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let list = files.compactMap { f -> Trip? in
            guard f.pathExtension == "json", let d = try? Data(contentsOf: f) else { return nil }
            return try? decoder.decode(Trip.self, from: d)
        }
        .filter { $0.points.count >= 2 }
        .sorted { $0.start > $1.start }
        DispatchQueue.main.async { self.trips = list }
    }
}
