import SwiftUI
import UIKit

/// On-screen mode: while recording with Dashy open, the screen can go dark (only speed and REC stay on). Tap to wake.
@MainActor
final class ScreenDim: ObservableObject {
    static let shared = ScreenDim()
    @Published private(set) var isDimmed = false
    private var savedBrightness: CGFloat?
    private var autoTask: Task<Void, Never>?

    private init() {
        // Never leave the system brightness low if the app is backgrounded or the screen locks while dimmed.
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.wake(reschedule: false) }
        }
    }

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
    }

    func dim() {
        guard !isDimmed else { return }
        autoTask?.cancel()
        savedBrightness = screen?.brightness
        screen?.brightness = 0.03
        DashcamEngine.shared.setScreenDimmed(true)
        withAnimation(.easeInOut(duration: 0.3)) { isDimmed = true }
    }

    func wake(reschedule: Bool = true) {
        autoTask?.cancel()
        if isDimmed {
            if let b = savedBrightness { screen?.brightness = b }
            savedBrightness = nil
            DashcamEngine.shared.setScreenDimmed(false)
            withAnimation(.easeInOut(duration: 0.2)) { isDimmed = false }
        }
        if reschedule { scheduleAutoDim(after: 20) }
    }

    /// With "Dim screen while recording" on, the screen goes dark after a few idle seconds.
    func scheduleAutoDim(after seconds: Double = 8) {
        autoTask?.cancel()
        guard AppSettings.shared.dimScreen, DashcamEngine.shared.isRecording else { return }
        autoTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dim()
        }
    }

    /// Call when recording starts or stops.
    func recordingChanged(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on      // keep the screen on while recording
        if on { scheduleAutoDim() } else { autoTask?.cancel(); wake(reschedule: false) }
    }
}

/// Black screen with only the speed and a REC indicator. Dim grey so it doesn't light the cabin;
/// over the limit the numerals go full chalk and the limit sign appears.
struct DimOverlay: View {
    @EnvironmentObject var engine: DashcamEngine
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var speed = DashcamEngine.shared.speed

    var body: some View {
        let over = speed.isSpeeding
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 8) {
                Text(speed.kmh.map { "\(Units.speed($0))" } ?? "--")
                    .font(.system(size: 150, weight: .semibold).width(.expanded)).monospacedDigit()
                    .minimumScaleFactor(0.4).lineLimit(1)
                    .foregroundStyle(over ? DashyColor.label : DashyColor.dim)
                Text(Units.label).font(.subheadline.weight(.semibold))
                    .foregroundStyle(over ? DashyColor.label : DashyColor.dim)
                if over, settings.speedLimitsEnabled, let limit = speed.limit {
                    SpeedLimitSign(limit: Units.speed(Double(limit)), size: 64).padding(.top, 8)
                }
                HStack(spacing: 8) {
                    RecDot(size: 10)
                    Text("REC").font(.subheadline.weight(.semibold)).foregroundStyle(DashyColor.dim)
                    if let start = engine.recordingStarted {
                        TimelineView(.periodic(from: start, by: 1)) { ctx in
                            Text(Fmt.elapsed(ctx.date.timeIntervalSince(start))).monospacedDigit()
                                .font(.subheadline).foregroundStyle(DashyColor.dim)
                        }
                    }
                }
                .padding(.top, 16)
                Text("Tap to wake").font(.footnote).foregroundStyle(DashyColor.dim.opacity(0.6)).padding(.top, 28)
            }
            .padding(.horizontal, 20)
        }
        .contentShape(Rectangle())
        .onTapGesture { ScreenDim.shared.wake() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Screen dimmed. Recording. Tap to wake.")
        .accessibilityAddTraits(.isButton)
    }
}
