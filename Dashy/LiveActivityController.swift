import ActivityKit
import Foundation

/// Shows a Live Activity (Dynamic Island + Lock Screen) while Dashy records, so you can see it is
/// recording, how long, and your speed without opening the app. Ends when recording stops.
final class LiveActivityController {
    static let shared = LiveActivityController()

    private var activity: Activity<RecordingActivityAttributes>?
    private var timer: Timer?
    private var lastState: RecordingActivityAttributes.ContentState?
    private var provider: (() -> (kmh: Double?, limit: Int?, paused: Bool))?

    func start(since: Date, provider: @escaping () -> (kmh: Double?, limit: Int?, paused: Bool)) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, activity == nil else { return }
        self.provider = provider
        let content = ActivityContent(state: state(), staleDate: nil)
        activity = try? Activity.request(attributes: RecordingActivityAttributes(startedAt: since), content: content)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        timer?.tolerance = 1      // let iOS coalesce the wake-up with others
    }

    func end() {
        timer?.invalidate(); timer = nil
        provider = nil; lastState = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func refresh() {
        guard let activity else { return }
        let s = state()
        guard s != lastState else { return }     // nothing changed (stopped at a light, no limit): skip the update
        lastState = s
        Task { await activity.update(ActivityContent(state: s, staleDate: nil)) }
    }

    private func state() -> RecordingActivityAttributes.ContentState {
        let s = provider?() ?? (kmh: nil, limit: nil, paused: false)
        let over = (s.kmh != nil && s.limit != nil) ? (s.kmh! > Double(s.limit!) + 2) : false
        return .init(speed: s.kmh.map { String(Units.speed($0)) } ?? "--",
                     unit: Units.label,
                     limit: s.limit.map { String(Units.speed(Double($0))) },
                     over: over, paused: s.paused)
    }
}
