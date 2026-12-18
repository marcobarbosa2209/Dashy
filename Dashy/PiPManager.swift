import AVKit
import UIKit

/// UIView backed by an AVSampleBufferDisplayLayer (no manual resizing needed).
final class DisplayLayerView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var displayLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The floating "video call" window that keeps the cameras alive in the background.
/// iOS only keeps recording while this window is VISIBLE (hiding it at the edge pauses the camera).
final class PiPManager: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isActive = false

    let cameraView = DisplayLayerView()
    private let badge = RecBadgeView()
    private var controller: AVPictureInPictureController?
    private var callVC: AVPictureInPictureVideoCallViewController?
    private var content: PiPContent = .dot
    private var landscape = false
    /// Window size for the red-dot mode. iOS enforces its own minimum, so this is a request.
    static var dotWindowSize = CGSize(width: 5, height: 5)

    func setUp(sourceView: UIView) {
        guard controller == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let vc = AVPictureInPictureVideoCallViewController()
        vc.view.backgroundColor = .black
        for v in [cameraView, badge] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            vc.view.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: vc.view.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: vc.view.trailingAnchor),
                v.topAnchor.constraint(equalTo: vc.view.topAnchor),
                v.bottomAnchor.constraint(equalTo: vc.view.bottomAnchor),
            ])
        }
        callVC = vc
        applyContent()

        let source = AVPictureInPictureController.ContentSource(activeVideoCallSourceView: sourceView,
                                                                contentViewController: vc)
        let c = AVPictureInPictureController(contentSource: source)
        c.canStartPictureInPictureAutomaticallyFromInline = false   // only while recording
        c.delegate = self
        controller = c
    }

    #if DEBUG
    /// Size experiments (Settings → Advanced, DEBUG builds only). nil = the normal size.
    static var debugSize: CGSize? = {
        let d = UserDefaults.standard
        let w = d.double(forKey: "debugPiPWidth"), h = d.double(forKey: "debugPiPHeight")
        return w > 0 && h > 0 ? CGSize(width: w, height: h) : nil
    }()
    func debugApply(_ size: CGSize?) {
        Self.debugSize = size
        let d = UserDefaults.standard
        d.set(size?.width ?? 0, forKey: "debugPiPWidth"); d.set(size?.height ?? 0, forKey: "debugPiPHeight")
        applyContent()
    }
    /// Starts the window without a recording, to try sizes.
    func debugStart(source: UIView) {
        setUp(sourceView: source)
        setRecording(true)
        start()
    }
    var debugSupported: Bool { AVPictureInPictureController.isPictureInPictureSupported() }
    #endif

    func setContent(_ c: PiPContent) { content = c; applyContent() }
    func setLandscape(_ l: Bool) { landscape = l; applyContent() }
    /// The floating window only appears when you leave the app WHILE recording.
    func setRecording(_ on: Bool) {
        badge.recording = on
        controller?.canStartPictureInPictureAutomaticallyFromInline = on
    }

    func start() { controller?.startPictureInPicture() }
    func stop() { controller?.stopPictureInPicture() }

    /// Removes the floating window completely. A live controller stays registered with iOS and can bring the
    /// window back when you leave the app, even after recording stopped. It is rebuilt by setUp on the next start.
    func tearDown() {
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.stopPictureInPicture()
        controller?.delegate = nil
        controller = nil
        callVC = nil
        badge.recording = false
        DispatchQueue.main.async { self.isActive = false }
    }

    private func applyContent() {
        cameraView.isHidden = content == .dot
        badge.isHidden = content != .dot
        let dotSize = Self.dotWindowSize
        badge.setNeedsLayout()
        callVC?.preferredContentSize = content == .dot
            ? dotSize
            : (landscape ? CGSize(width: 1920, height: 1080) : CGSize(width: 1080, height: 1920))
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isActive = true }
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        DispatchQueue.main.async { self.isActive = false }
    }
}

/// Black window with a blinking red dot sized to the shorter side, so it stays round at any aspect ratio.
final class RecBadgeView: UIView {
    private let dot = RoundView()
    /// The blink is a Core Animation loop run by the render server: no app timer, no main-thread wake-ups.
    var recording = false {
        didSet {
            dot.alpha = recording ? 1 : 0.3
            dot.layer.removeAnimation(forKey: "blink")
            guard recording else { return }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1; a.toValue = 0.6; a.duration = 0.8; a.autoreverses = true; a.repeatCount = .infinity
            dot.layer.add(a, forKey: "blink")
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = max(2, min(bounds.width, bounds.height) * 0.55)
        dot.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        dot.backgroundColor = .systemRed
        addSubview(dot)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Always a perfect circle.
final class RoundView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }
}
