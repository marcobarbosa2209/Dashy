import AVFoundation
import CoreImage
import UIKit
import UserNotifications
import Combine
import Metal

// MARK: - One .mov file being written

final class VideoSegmentWriter {
    let size: CGSize
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var started = false
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    init?(url: URL, size: CGSize, bitrate: Int) {
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return nil }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoAllowFrameReorderingKey: false,   // no B-frames: less encoder buffering, real-time friendly
            ],
        ]
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        i.expectsMediaDataInRealTime = true
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: [
            // NV12 straight to the hardware encoder: no BGRA -> YUV conversion inside the encoder, 2.7x less memory traffic.
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard w.canAdd(i) else { return nil }
        w.add(i)
        writer = w; input = i; adaptor = a; self.size = size
    }

    /// Renders `image` into a new frame and appends it. Returns the rendered buffer (for preview).
    @discardableResult
    func append(_ image: CIImage, at pts: CMTime, context: CIContext) -> CVPixelBuffer? {
        if !started {
            guard writer.startWriting() else { return nil }
            writer.startSession(atSourceTime: pts)
            started = true
        }
        guard writer.status == .writing, input.isReadyForMoreMediaData,
              let pool = adaptor.pixelBufferPool else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return nil }
        context.render(image, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: colorSpace)
        return adaptor.append(out, withPresentationTime: pts) ? out : nil
    }

    func finish(_ done: @escaping () -> Void) {
        guard started else { writer.cancelWriting(); done(); return }
        input.markAsFinished()
        writer.finishWriting { done() }
    }
}

// MARK: - One 1-minute clip (up to 3 files)

private final class Segment {
    let id: String
    let folder: URL
    let start = Date()
    let orientation: VideoOrientation
    let drive: String
    var startPTS: CMTime
    var lastPTS: CMTime
    var back: VideoSegmentWriter?
    var front: VideoSegmentWriter?
    var mix: VideoSegmentWriter?
    var speeds: [Double] = []
    var lastSpeedSample = Date.distantPast
    var pauses: [Double] = []
    var track: [TrackPoint] = []

    init(id: String, folder: URL, orientation: VideoOrientation, drive: String, pts: CMTime) {
        self.id = id; self.folder = folder; self.orientation = orientation; self.drive = drive
        startPTS = pts; lastPTS = pts
    }
}

// MARK: - Engine

final class DashcamEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = DashcamEngine()

    @Published private(set) var isRecording = false
    @Published private(set) var recordingStarted: Date?
    @Published private(set) var dualCamera = false
    @Published private(set) var backgroundSupported = false
    @Published private(set) var isPaused = false
    @Published private(set) var orientation: VideoOrientation = .portrait
    @Published private(set) var thermal = "Normal"
    @Published private(set) var cabinStatus = "Off"     // shown on the Drive screen
    @Published private(set) var activeLens: RoadLens = .wide
    @Published private(set) var log: [String] = []
    @Published var banner: String?

    let speed = SpeedProvider()
    let pip: PiPManager
    let previewView: DisplayLayerView

    private let settings = AppSettings.shared
    private let store = ClipStore.shared
    private let overlay = OverlayRenderer()
    private let orientationMonitor = OrientationMonitor()
    private let queue = DispatchQueue(label: "dashy.capture", qos: .userInitiated)
    private let ciContext: CIContext
    private let previewLayer: AVSampleBufferDisplayLayer
    private let pipLayer: AVSampleBufferDisplayLayer
    private var bag = Set<AnyCancellable>()

    // Capture objects (capture queue)
    private var session: AVCaptureSession?
    private var builtWithFront: Bool?
    private var builtLens: RoadLens?
    private var builtQuality: VideoQuality?
    private var backOutput = AVCaptureVideoDataOutput()
    private var frontOutput = AVCaptureVideoDataOutput()
    private var backConnection: AVCaptureConnection?
    private var frontConnection: AVCaptureConnection?

    // Recording state (capture queue)
    private var running = false
    private var segment: Segment?
    private var driveID = ""
    private var appliedOrientation: VideoOrientation?
    private var orientationSetting: OrientationSetting = .auto
    private var latestFront: CIImage?
    private var frontSeen = 0        // front frames received
    private var frontUsed = 0        // front frames written
    private var frontRotated = false
    private var flipCabin = true
    /// Full screen size (points) and left/top safe insets, reported by the Drive screen. Used to place the
    /// landscape cabin preview between the top pills and the speed card.
    private var screenLayout = (size: CGSize(width: 874, height: 402), safeLeft: CGFloat(59), safeTop: CGFloat(0))
    private let screenLock = NSLock()
    func setScreenLayout(size: CGSize, safeLeft: CGFloat, safeTop: CGFloat) {
        screenLock.lock(); screenLayout = (size, safeLeft, safeTop); screenLock.unlock()
    }
    private var lastBackPTS: CMTime = .invalid
    private var saveCurrentOnFinish = false
    private var pipShowsCamera = false

    // Is anybody looking at the live preview? Rendering it costs a second full GPU pass per frame, so it only runs when
    // the app is on screen, not dimmed and not too hot (or the floating window shows the live camera).
    private let visLock = NSLock()
    private var appInBackground = false
    private var screenDimmed = false
    private var thermalHot = false
    private var previewWanted: Bool {
        visLock.lock(); defer { visLock.unlock() }
        if thermalHot || screenDimmed { return false }
        return appInBackground ? pipShowsCamera : true
    }
    private var cachedTimeSecond = -1
    private var cachedTimeText = ""
    private func timeString(_ d: Date) -> String {
        let s = Int(d.timeIntervalSince1970)
        if s != cachedTimeSecond { cachedTimeSecond = s; cachedTimeText = timeFormatter.string(from: d) }
        return cachedTimeText
    }
    private var previewPool: CVPixelBufferPool?
    private var previewPoolSize = CGSize.zero

    #if DEBUG
    static let ablateDiscard = ProcessInfo.processInfo.arguments.contains("-ablateDiscard")
    #endif

    // Pause alarm
    private let lock = NSLock()
    private var lastFrameWall = Date()
    private var wantsRecording = false
    private var pauseAlerted = false
    private var watchdog: DispatchSourceTimer?

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_PT")
        f.dateFormat = "dd/MM/yyyy  HH:mm:ss"
        return f
    }()
    private let idFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f
    }()

    private override init() {
        if let mtl = MTLCreateSystemDefaultDevice() {
            ciContext = CIContext(mtlDevice: mtl, options: [.cacheIntermediates: false])
        } else {
            ciContext = CIContext(options: [.cacheIntermediates: false])
        }
        let pv = DisplayLayerView()
        let p = PiPManager()
        previewView = pv
        pip = p
        previewLayer = pv.displayLayer
        pipLayer = p.cameraView.displayLayer
        super.init()

        settings.$pipContent.sink { [weak self] c in
            self?.pip.setContent(c)
            self?.pipShowsCamera = (c == .camera)
        }.store(in: &bag)

        NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateThermal() }
            .store(in: &bag)
        updateThermal()

        appInBackground = UIApplication.shared.applicationState == .background
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            self?.visLock.lock(); self?.appInBackground = true; self?.visLock.unlock()
        }.store(in: &bag)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification).sink { [weak self] _ in
            self?.visLock.lock(); self?.appInBackground = false; self?.visLock.unlock()
        }.store(in: &bag)
    }

    /// Called by ScreenDim: while the screen is black nobody sees the preview, so it is not rendered.
    func setScreenDimmed(_ d: Bool) { visLock.lock(); screenDimmed = d; visLock.unlock() }

    #if DEBUG
    /// UI-preview only. Launch with `-uiPreview [-uiSpeed 87] [-uiLimit 50] [-uiPaused]` to fake the recording state.
    func applyUIPreview() {
        let a = ProcessInfo.processInfo.arguments
        guard a.contains("-uiPreview"), !isRecording else { return }
        func val(_ k: String) -> Double? {
            guard let i = a.firstIndex(of: k), i + 1 < a.count else { return nil }
            return Double(a[i + 1])
        }
        isRecording = true
        if let i = a.firstIndex(of: "-uiBackdrop"), i + 1 < a.count, let img = UIImage(contentsOfFile: a[i + 1])?.cgImage {
            // Store screenshots only: a still road frame behind the HUD, since the simulator has no camera.
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, img.width, img.height, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
            if let pb {
                ciContext.render(CIImage(cgImage: img), to: pb)
                show(pb, pts: CMTime(seconds: 1, preferredTimescale: 600))
            }
        }
        recordingStarted = Date().addingTimeInterval(-754)
        isPaused = a.contains("-uiPaused")
        cabinStatus = "30fps"
        let est = val("-uiEst").map { Int($0) }     // -uiEst 50: show the estimated (dashed, "~") sign instead
        speed.debugSet(kmh: val("-uiSpeed") ?? 87, limit: est != nil ? nil : (val("-uiLimit").map { Int($0) } ?? 50), estimated: est)
    }
    #endif

    // MARK: Public controls

    func start() {
        guard !isRecording else { return }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                guard ok else { self.addLog("Camera permission denied"); self.banner = "Allow camera access in Settings"; return }
                self.beginRecording()
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        recordingStarted = nil
        ReviewPrompt.shared.sessionCompleted()
        LiveActivityController.shared.end()
        isPaused = false
        cabinStatus = "Off"
        lock.lock(); wantsRecording = false; lock.unlock()
        watchdog?.cancel(); watchdog = nil
        pip.setRecording(false)
        pip.tearDown()   // no floating window may outlive the recording
        speed.stop()
        orientationMonitor.stop()
        queue.async {
            self.running = false
            self.finishSegment()
            self.session?.stopRunning()
            self.addLog("Stopped")
        }
    }

    /// Saves ONE clip: the one being recorded, cut right now so it appears in the library at once.
    /// Only when that clip is shorter than 10 s (so the moment just before would be lost) the previous clip is saved too.
    func saveRecent() {
        queue.async {
            guard let seg = self.segment else { DispatchQueue.main.async { self.store.saveNewest() }; return }
            let elapsed = CMTimeGetSeconds(CMTimeSubtract(seg.lastPTS, seg.startPTS))
            if elapsed < 10 { DispatchQueue.main.async { self.store.saveNewest() } }
            self.saveCurrentOnFinish = true
            self.finishSegment()
        }
        banner = "Saved."
    }

    /// Switches the road camera lens (0.5× / 1× / 2×). While recording this starts a new clip.
    func setLens(_ lens: RoadLens) {
        settings.roadLens = lens
        guard isRecording else { return }
        let wantFront = settings.cabinEnabled
        queue.async {
            self.finishSegment()
            self.running = false
            self.buildSession(wantFront: wantFront, lens: lens)
            self.appliedOrientation = nil
            self.latestFront = nil
            self.lastBackPTS = .invalid
            self.running = true
            self.session?.startRunning()
        }
    }

    /// Ends the current clip now so it shows up in the library.
    func cutClip() {
        queue.async { self.finishSegment() }
    }

    // MARK: Start

    private func beginRecording() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        AudioSessionManager.apply(settings.audioMode, log: addLog)
        speed.start()
        if settings.orientation == .auto { orientationMonitor.start() }   // the accelerometer is only needed for Automatic
        // TODO(crash-detection): start an accelerometer impact monitor here (auto-save the clip on a hard impact).
        if !BuildInfo.isAppStore {      // the App Store build records in On-screen mode only
            pip.setUp(sourceView: previewView)
            pip.setContent(settings.pipContent)
            pip.setRecording(true)
        }

        isRecording = true
        recordingStarted = Date()
        LiveActivityController.shared.start(since: recordingStarted ?? Date()) { [weak self] in
            (self?.speed.current, self?.speed.currentLimit, self?.isPaused ?? false)
        }
        lock.lock(); wantsRecording = true; lastFrameWall = Date(); pauseAlerted = false; lock.unlock()
        startWatchdog()

        let wantFront = settings.cabinEnabled
        let orient = settings.orientation
        let flip = settings.flipCabin
        let lens = settings.roadLens
        // Speed-limit lookups check Pro + the setting at every fix (SpeedProvider.limitsEnabledProvider), not once here.
        queue.async {
            self.flipCabin = flip
            if self.session == nil || self.builtWithFront != wantFront || self.builtLens != lens || self.builtQuality != self.settings.effectiveQuality {
                self.buildSession(wantFront: wantFront, lens: lens)
            }
            self.orientationSetting = orient
            self.driveID = UUID().uuidString
            self.appliedOrientation = nil
            self.latestFront = nil
            self.frontSeen = 0; self.frontUsed = 0
            self.lastBackPTS = .invalid
            self.running = true
            self.session?.startRunning()
            self.addLog("Recording (session running: \(self.session?.isRunning ?? false))")
        }
    }

    // MARK: Session

    private func buildSession(wantFront: Bool, lens: RoadLens) {
        session?.stopRunning()
        backOutput = AVCaptureVideoDataOutput()
        frontOutput = AVCaptureVideoDataOutput()
        backConnection = nil; frontConnection = nil
        for out in [backOutput, frontOutput] {
            out.alwaysDiscardsLateVideoFrames = true
            out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            out.setSampleBufferDelegate(self, queue: queue)
        }

        guard let wideDev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            addLog("No back camera"); return
        }
        let frontDev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        let useMulti = wantFront && AVCaptureMultiCamSession.isMultiCamSupported && frontDev != nil
        let quality = settings.effectiveQuality

        // Road lens: 0.5× = ultra-wide camera, 2× = wide camera zoomed in
        var backDev = wideDev
        var usedLens = lens
        if lens == .ultraWide {
            if let uw = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) {
                if useMulti, let frontDev {
                    let sets = AVCaptureDevice.DiscoverySession(
                        deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera],
                        mediaType: .video, position: .unspecified).supportedMultiCamDeviceSets
                    if sets.contains(where: { $0.contains(uw) && $0.contains(frontDev) }) {
                        backDev = uw
                    } else {
                        usedLens = .wide
                        addLog("0.5× can't run together with the cabin camera on this phone, using 1×")
                    }
                } else {
                    backDev = uw
                }
            } else {
                usedLens = .wide
                addLog("No ultra-wide camera, using 1×")
            }
        }

        let s: AVCaptureSession
        if useMulti, let frontDev {
            let multi = AVCaptureMultiCamSession()
            multi.beginConfiguration()
            backConnection = connect(backDev, to: backOutput, in: multi)
            frontConnection = connect(frontDev, to: frontOutput, in: multi)
            if frontConnection == nil { addLog("⚠️ Could not connect the cabin camera") }
            configure(backDev, width: quality.roadWidth, multi: true)
            if quality == .uhd {
                DispatchQueue.main.async { self.banner = "4K isn't available with the cabin camera on. Using the best supported quality." }
            }
            configure(frontDev, width: 1280, multi: true)
            if multi.isMultitaskingCameraAccessSupported { multi.isMultitaskingCameraAccessEnabled = true }
            multi.commitConfiguration()
            if multi.hardwareCost > 1.0 {
                addLog("Hardware cost \(String(format: "%.2f", multi.hardwareCost)), lowering road camera to 720p")
                configure(backDev, width: 1280, multi: true)
            }
            s = multi
        } else {
            s = AVCaptureSession()
            s.beginConfiguration()
            if let input = try? AVCaptureDeviceInput(device: backDev), s.canAddInput(input) { s.addInput(input) }
            let wantPreset: AVCaptureSession.Preset = quality == .uhd ? .hd4K3840x2160 : .hd1920x1080
            if s.canSetSessionPreset(wantPreset) { s.sessionPreset = wantPreset }
            else {
                s.sessionPreset = .hd1920x1080
                if quality == .uhd { DispatchQueue.main.async { self.banner = "This iPhone can't record 4K here. Using 1080p." } }
            }
            if s.canAddOutput(backOutput) { s.addOutput(backOutput) }
            backConnection = backOutput.connection(with: .video)
            if s.isMultitaskingCameraAccessSupported { s.isMultitaskingCameraAccessEnabled = true }
            s.commitConfiguration()
        }

        if usedLens == .zoom2 {
            do {
                try backDev.lockForConfiguration()
                backDev.videoZoomFactor = min(2, backDev.activeFormat.videoMaxZoomFactor)
                backDev.unlockForConfiguration()
            } catch { addLog("Zoom error: \(error.localizedDescription)") }
        }

        let dual = frontConnection != nil
        let bg = s.isMultitaskingCameraAccessEnabled
        session = s
        builtWithFront = wantFront
        builtLens = lens
        builtQuality = quality
        DispatchQueue.main.async { self.activeLens = usedLens }
        addLog("Session: \(dual ? "2 cameras" : "1 camera"), background camera \(bg ? "ON" : "NOT supported")")
        DispatchQueue.main.async { self.dualCamera = dual; self.backgroundSupported = bg }
    }

    private func connect(_ device: AVCaptureDevice, to output: AVCaptureVideoDataOutput,
                         in s: AVCaptureMultiCamSession) -> AVCaptureConnection? {
        guard let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input) else { return nil }
        s.addInputWithNoConnections(input)
        guard s.canAddOutput(output) else { return nil }
        s.addOutputWithNoConnections(output)
        guard let port = input.ports(for: .video, sourceDeviceType: device.deviceType,
                                     sourceDevicePosition: device.position).first else { return nil }
        let c = AVCaptureConnection(inputPorts: [port], output: output)
        guard s.canAddConnection(c) else { return nil }
        s.addConnection(c)
        return c
    }

    /// Picks the best format the camera supports (multi-cam capable when needed), up to `width`.
    private func configure(_ d: AVCaptureDevice, width maxWidth: Int32, multi: Bool) {
        func dims(_ f: AVCaptureDevice.Format) -> CMVideoDimensions { CMVideoFormatDescriptionGetDimensions(f.formatDescription) }
        func area(_ f: AVCaptureDevice.Format) -> Int32 { dims(f).width * dims(f).height }
        let full = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let usable = d.formats.filter { f in
            (!multi || f.isMultiCamSupported)
                && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 }
                && CMFormatDescriptionGetMediaSubType(f.formatDescription) == full
        }
        let wide = usable.filter { dims($0).width <= maxWidth && dims($0).width * 9 == dims($0).height * 16 }
        let under = usable.filter { dims($0).width <= maxWidth }
        // Same size: prefer the format that is binned and tops out at the lowest frame rate (lowest sensor/ISP power).
        func rank(_ f: AVCaptureDevice.Format) -> Int64 {
            Int64(area(f)) * 1_000_000 - Int64(f.videoSupportedFrameRateRanges.map { $0.maxFrameRate }.max() ?? 0) * 10 + (f.isVideoBinned ? 5 : 0)
        }
        guard let f = wide.max(by: { rank($0) < rank($1) })
                ?? under.max(by: { rank($0) < rank($1) })
                ?? usable.min(by: { area($0) < area($1) }) else {
            addLog("⚠️ No usable \(multi ? "multi-cam " : "")format for \(d.position == .front ? "cabin" : "road") camera")
            return
        }
        do {
            try d.lockForConfiguration()
            d.activeFormat = f
            d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
            d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
            d.unlockForConfiguration()
            addLog("\(d.position == .front ? "Cabin" : "Road") camera: \(dims(f).width)x\(dims(f).height)")
        } catch {
            addLog("Format error: \(error.localizedDescription)")
        }
    }

    private func applyRotation(_ o: VideoOrientation) {
        appliedOrientation = o
        for c in [backConnection, frontConnection].compactMap({ $0 }) {
            if c.isVideoRotationAngleSupported(o.angle) {
                c.videoRotationAngle = o.angle
            } else {
                addLog("Rotation \(Int(o.angle))° not supported on \(c === frontConnection ? "cabin" : "road") camera, rotating in software")
            }
        }
        DispatchQueue.main.async {
            self.orientation = o
            self.pip.setLandscape(o.isLandscape)
        }
        addLog("Orientation: \(o.rawValue)")
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard running, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        #if DEBUG
        if Self.ablateDiscard { return }   // measurement only: camera + ISP running, nothing else
        #endif
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if output === frontOutput {
            handleFront(pb, pts: pts)
        } else {
            handleBack(pb, pts: pts)
        }
    }

    private func handleBack(_ pb: CVPixelBuffer, pts: CMTime) {
        markFrameArrived()

        // Camera pause detection (PiP hidden, phone call, etc.)
        if lastBackPTS.isValid {
            let gap = CMTimeGetSeconds(CMTimeSubtract(pts, lastBackPTS))
            if gap > 1 {
                segment?.pauses.append(gap)
                addLog(String(format: "⏸ Camera paused for %.1f s", gap))
            }
        }
        lastBackPTS = pts

        // Orientation: rotate the cameras and start a new clip when it changes
        let desired = VideoOrientation(orientationSetting, auto: orientationMonitor.current)
        if desired != appliedOrientation {
            finishSegment()
            applyRotation(desired)
            return
        }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard desired.isLandscape == (w > h) else { return }   // frames from before the rotation

        if let seg = segment, CMTimeGetSeconds(CMTimeSubtract(pts, seg.startPTS)) >= AppSettings.clipSeconds {
            finishSegment()
        }
        if segment == nil {
            let id = idFormatter.string(from: Date())
            segment = Segment(id: id, folder: store.newFolder(id: id), orientation: desired, drive: driveID, pts: pts)
        }
        guard let seg = segment else { return }
        seg.lastPTS = pts

        let now = Date()
        let kmh = speed.current
        let limit = speed.currentLimit
        if now.timeIntervalSince(seg.lastSpeedSample) >= 1 {
            seg.lastSpeedSample = now
            if let kmh { seg.speeds.append(kmh) }
            if let loc = speed.currentLocation, now.timeIntervalSince(loc.timestamp) < 5 {
                seg.track.append(TrackPoint(t: now, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                            kmh: kmh ?? 0, limit: limit))
            }
        }
        let speedText = Self.speedText(kmh, limit)
        let timeText = timeString(now)
        let size = CGSize(width: w, height: h)

        let backImage = CIImage(cvPixelBuffer: pb)

        // 1) Road camera
        if seg.back == nil {
            seg.back = VideoSegmentWriter(url: seg.folder.appendingPathComponent("back.mov"), size: size, bitrate: settings.effectiveQuality.bitrate)
        }
        let backFrame = seg.back?.append(
            overlay.composite(over: backImage, size: size, speed: speedText, time: timeText, tag: "ROAD"),
            at: pts, context: ciContext)

        // 2) Mix: road + cabin inset top-left
        guard frontConnection != nil else {
            if backFrame != nil, previewWanted { show(pb, pts: pts) }   // live preview: clean frame, no burned-in overlay
            return
        }
        var mixImage = backImage
        var previewMix = backImage   // live preview: same cabin inset, moved inside what a full-screen crop shows
        if let front = latestFront {
            let sf = min(size.width, size.height) / 720
            let scale = (size.width * (orientationIsLandscape(size) ? 0.22 : 0.27)) / front.extent.width
            func composite(marginX: CGFloat, marginTop: CGFloat) -> CIImage {
                var inset = front.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                inset = inset.transformed(by: CGAffineTransform(
                    translationX: marginX - inset.extent.minX,
                    y: size.height - inset.extent.height - marginTop - inset.extent.minY))
                inset = roundedInset(inset)
                return inset.composited(over: backImage)
            }
            mixImage = composite(marginX: 20 * sf, marginTop: 20 * sf)
            let portrait = !orientationIsLandscape(size)
            // Landscape preview: the cabin inset sits on the left, vertically centred between the three top pills
            // (bottom edge about 53 pt) and the speed card (top edge about 248 pt) of the HUD, left edge aligned with the pills.
            if portrait {
                previewMix = composite(marginX: size.width * 0.12, marginTop: size.height * 0.15)
            } else {
                screenLock.lock(); let sl = screenLayout; screenLock.unlock()
                let scr = max(sl.size.width, sl.size.height) / max(1, min(sl.size.width, sl.size.height))
                let vid = size.width / size.height
                // Visible part of the video on screen (aspect fill): crops top/bottom or left/right
                let visW = scr > vid ? size.width : size.height * scr
                let visH = scr > vid ? size.width / scr : size.height
                let offX = (size.width - visW) / 2, offY = (size.height - visH) / 2
                let ptToVideo = visW / max(1, max(sl.size.width, sl.size.height))
                let insetH = front.extent.height * scale
                let centerY = offY + (sl.safeTop + 150) * ptToVideo          // 150 pt = middle of the gap (from top)
                let left = offX + (sl.safeLeft + 16) * ptToVideo               // same left edge as the pills
                previewMix = composite(marginX: max(left, 8 * sf),
                                       marginTop: max(8 * sf, centerY - insetH / 2))
            }
        }
        if seg.mix == nil {
            seg.mix = VideoSegmentWriter(url: seg.folder.appendingPathComponent("mix.mov"), size: size, bitrate: settings.effectiveQuality.bitrate)
        }
        let mixOK = seg.mix?.append(
            overlay.composite(over: mixImage.cropped(to: backImage.extent), size: size, speed: speedText, time: timeText, tag: "MIX"),
            at: pts, context: ciContext) != nil
        if mixOK, previewWanted, let clean = renderClean(previewMix.cropped(to: backImage.extent), size: size) {
            show(clean, pts: pts)   // live preview without the burned-in overlay
        }
    }

    private func orientationIsLandscape(_ s: CGSize) -> Bool { s.width > s.height }

    private var maskCache: [String: CIImage] = [:]

    /// Clips the cabin inset to a continuous-corner rounded rectangle (squircle). No outline.
    private func roundedInset(_ image: CIImage) -> CIImage {
        let r = image.extent
        let key = "\(Int(r.width))x\(Int(r.height))"
        let mask: CIImage
        if let m = maskCache[key] { mask = m } else {
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = false
            let ui = UIGraphicsImageRenderer(size: r.size, format: fmt).image { _ in
                UIColor.white.setFill()
                let p = UIBezierPath(roundedRect: CGRect(origin: .zero, size: r.size), cornerRadius: min(r.width, r.height) * 0.16)
                p.fill()
            }
            mask = ui.cgImage.map { CIImage(cgImage: $0) } ?? CIImage.empty()
            maskCache[key] = mask
        }
        let placed = mask.transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY))
        return image.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: placed]).cropped(to: r)
    }

    /// Renders the live preview into a pooled buffer, at most 1280 px on the long side (the screen preview does not need
    /// the recorded resolution).
    private func renderClean(_ image: CIImage, size: CGSize) -> CVPixelBuffer? {
        let k = min(1, 1280 / max(size.width, size.height))
        let pw = Int((size.width * k).rounded()) & ~1, ph = Int((size.height * k).rounded()) & ~1
        if previewPool == nil || previewPoolSize != CGSize(width: pw, height: ph) {
            let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                                          kCVPixelBufferWidthKey: pw, kCVPixelBufferHeightKey: ph,
                                          kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary, attrs as CFDictionary, &pool)
            previewPool = pool; previewPoolSize = CGSize(width: pw, height: ph)
        }
        guard let pool = previewPool else { return nil }
        var out: CVPixelBuffer?
        let aux: [CFString: Any] = [kCVPixelBufferPoolAllocationThresholdKey: 8]
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux as CFDictionary, &out) == kCVReturnSuccess, let out else { return nil }
        let scaled = k < 1 ? image.transformed(by: CGAffineTransform(scaleX: CGFloat(pw) / size.width, y: CGFloat(ph) / size.height)) : image
        ciContext.render(scaled, to: out)
        return out
    }

    static func speedText(_ kmh: Double?, _ limit: Int?) -> String {
        let v = Units.text(kmh)
        return limit.map { "\(v)  ·  limit \(Units.speed(Double($0)))" } ?? v
    }

    private func handleFront(_ pb: CVPixelBuffer, pts: CMTime) {
        frontSeen += 1
        guard let applied = appliedOrientation else { return }
        var img = CIImage(cvPixelBuffer: pb)
        // If the connection didn't rotate the buffer, rotate it here
        if applied.isLandscape != (img.extent.width > img.extent.height) {
            img = img.oriented(applied == .portraitUpsideDown ? .left : .right)
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
            frontRotated = true
        }
        if flipCabin && !applied.isLandscape {
            img = img.oriented(.down)   // turn the cabin picture right side up
            img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        }
        latestFront = img
        guard let seg = segment else { return }

        let size = img.extent.size
        if seg.front == nil {
            seg.front = VideoSegmentWriter(url: seg.folder.appendingPathComponent("front.mov"), size: size, bitrate: 4_000_000)
        }
        guard seg.front?.size == size else { return }
        let speedText = Self.speedText(speed.current, speed.currentLimit)
        let frame = overlay.composite(over: img, size: size, speed: speedText, time: timeString(Date()), tag: "CABIN")
        if seg.front?.append(frame, at: pts, context: ciContext) != nil { frontUsed += 1 }
    }

    /// Called once a second from the watchdog: publishes the cabin camera status.
    private func publishCabinStatus() {
        queue.async {
            let seen = self.frontSeen, used = self.frontUsed
            self.frontSeen = 0; self.frontUsed = 0
            let status: String
            if self.frontConnection == nil { status = self.builtWithFront == true ? "Not available" : "Off" }
            else if seen == 0 { status = "No frames" }
            else if used == 0 && self.segment != nil { status = "Not saving (\(seen) fps)" }
            else { status = "\(seen) fps" + (self.frontRotated ? " ↻" : "") }
            DispatchQueue.main.async { if self.cabinStatus != status { self.cabinStatus = status } }
        }
    }

    // MARK: Finish a clip

    private func finishSegment() {
        guard let seg = segment else { return }
        segment = nil
        let saved = saveCurrentOnFinish
        saveCurrentOnFinish = false
        TripStore.shared.append(seg.track, drive: seg.drive)
        let writers = [seg.back, seg.front, seg.mix].compactMap { $0 }
        let duration = max(0, CMTimeGetSeconds(CMTimeSubtract(seg.lastPTS, seg.startPTS)))
        let group = DispatchGroup()
        for w in writers { group.enter(); w.finish { group.leave() } }
        group.notify(queue: .global(qos: .utility)) { [store = self.store] in
            guard !writers.isEmpty, duration > 1 else {
                try? FileManager.default.removeItem(at: seg.folder); return
            }
            let speeds = seg.speeds
            let meta = ClipMeta(
                id: seg.id, drive: seg.drive, start: seg.start, duration: duration,
                orientation: seg.orientation.rawValue,
                maxKmh: speeds.max(),
                avgKmh: speeds.isEmpty ? nil : speeds.reduce(0, +) / Double(speeds.count),
                saved: saved, pauses: seg.pauses)
            store.writeMeta(meta, in: seg.folder)
            store.makeThumbnail(for: seg.folder)
            store.prune()
        }
        addLog("Clip finished (\(Int(duration)) s)")
    }

    // MARK: Preview

    private func show(_ pb: CVPixelBuffer, pts: CMTime) {
        var fd: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &fd)
        guard let fd else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb,
                                                 formatDescription: fd, sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { return }
        if let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true), CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        enqueue(sb, previewLayer)
        if pipShowsCamera { enqueue(sb, pipLayer) }
    }

    private func enqueue(_ sb: CMSampleBuffer, _ layer: AVSampleBufferDisplayLayer) {
        let r = layer.sampleBufferRenderer
        if r.status == .failed { r.flush() }
        r.enqueue(sb)
    }

    // MARK: Pause alarm

    private func markFrameArrived() {
        lock.lock()
        lastFrameWall = Date()
        let wasAlerted = pauseAlerted
        pauseAlerted = false
        lock.unlock()
        if wasAlerted {
            addLog("▶️ Camera resumed")
            DispatchQueue.main.async { self.isPaused = false }
        }
    }

    private func startWatchdog() {
        watchdog?.cancel()
        let t = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        t.schedule(deadline: .now() + 3, repeating: 1, leeway: .milliseconds(400))
        t.setEventHandler { [weak self] in self?.checkForPause(); self?.publishCabinStatus() }
        t.resume()
        watchdog = t
    }

    private func checkForPause() {
        lock.lock()
        let stalled = wantsRecording && !pauseAlerted && Date().timeIntervalSince(lastFrameWall) > 2
        if stalled { pauseAlerted = true }
        lock.unlock()
        guard stalled else { return }
        addLog("🔔 No frames for 2 s")
        DispatchQueue.main.async { self.isPaused = true }
        let content = UNMutableNotificationContent()
        content.title = "Dashy paused recording"
        content.body = BuildInfo.isAppStore ? "Open Dashy to keep recording." : "Bring the floating window back on screen to keep recording."
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "dashy.paused", content: content, trigger: nil))
    }

    // MARK: Misc

    private func updateThermal() {
        visLock.lock(); thermalHot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue; visLock.unlock()
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "Normal"
        case .fair: thermal = "Warm"
        case .serious: thermal = "Hot"
        case .critical: thermal = "Too hot"
        @unknown default: thermal = "?"
        }
    }

    func addLog(_ s: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        let line = "[\(f.string(from: Date()))] \(s)"
        print(line)
        DispatchQueue.main.async {
            self.log.insert(line, at: 0)
            if self.log.count > 300 { self.log.removeLast(self.log.count - 300) }
        }
    }
}
