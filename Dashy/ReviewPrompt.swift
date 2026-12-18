import Foundation
import UIKit
import StoreKit

/// Persisted facts the review-prompt rules need. A protocol so the tests can use a fake.
protocol ReviewPromptStore: AnyObject {
    var firstLaunch: Date? { get set }
    var completedSessions: Int { get set }
    var lastRequest: Date? { get set }
    var lastRequestVersion: String? { get set }
}

/// The rules for asking the system for an App Store rating. Pure: no clock, no UIKit, no globals.
/// Only the platform's own review API is ever called (the OS decides whether anything shows).
/// No pre-screen, no sentiment filter, no incentive.
struct ReviewEligibility {
    static let minSessions = 3
    static let minInstallDays = 3
    static let minDaysBetweenRequests = 60

    struct Input {
        var now: Date
        var appVersion: String
        var isRecording: Bool
        var speedKmh: Double?          // nil = unknown / not moving
    }

    static func isEligible(_ s: ReviewPromptStore, _ i: Input) -> Bool {
        if i.isRecording { return false }
        if let v = i.speedKmh, v > 0 { return false }
        if s.completedSessions < minSessions { return false }
        guard let first = s.firstLaunch, days(from: first, to: i.now) >= minInstallDays else { return false }
        if s.lastRequestVersion == i.appVersion { return false }                    // at most one per app version
        if let last = s.lastRequest, days(from: last, to: i.now) < minDaysBetweenRequests { return false }
        return true
    }

    static func days(from a: Date, to b: Date) -> Int {
        Int((b.timeIntervalSince(a) / 86_400).rounded(.down))
    }
}

/// UserDefaults-backed store (local only).
final class DefaultsReviewStore: ReviewPromptStore {
    private let d: UserDefaults
    init(_ d: UserDefaults = .standard) { self.d = d }
    var firstLaunch: Date? {
        get { d.object(forKey: "review.firstLaunch") as? Date }
        set { d.set(newValue, forKey: "review.firstLaunch") }
    }
    var completedSessions: Int {
        get { d.integer(forKey: "review.sessions") }
        set { d.set(newValue, forKey: "review.sessions") }
    }
    var lastRequest: Date? {
        get { d.object(forKey: "review.lastRequest") as? Date }
        set { d.set(newValue, forKey: "review.lastRequest") }
    }
    var lastRequestVersion: String? {
        get { d.string(forKey: "review.lastRequestVersion") }
        set { d.set(newValue, forKey: "review.lastRequestVersion") }
    }
}

/// Positive moments the app can detect.
enum ReviewMoment { case stoppedRecording, savedClip, openedTrip }

final class ReviewPrompt {
    static let shared = ReviewPrompt()
    private let store: ReviewPromptStore = DefaultsReviewStore()
    private var pending: DispatchWorkItem?

    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// Call once at launch.
    func appLaunched() {
        if store.firstLaunch == nil { store.firstLaunch = Date() }
    }

    /// Call when a recording ends (any path: button, Siri, automation).
    func sessionCompleted() {
        store.completedSessions += 1
    }

    /// Call at a positive moment. Waits a moment so the UI settles, then re-checks every rule.
    func moment(_ m: ReviewMoment) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.requestIfEligible() } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    @MainActor private func requestIfEligible() {
        let engine = DashcamEngine.shared
        var ok = ReviewEligibility.isEligible(store, .init(now: Date(), appVersion: version,
                                                          isRecording: engine.isRecording, speedKmh: engine.speed.kmh))
        #if DEBUG
        // Test aid, Debug builds only: -forceReviewPrompt skips the counters (never the recording/driving guard).
        if ProcessInfo.processInfo.arguments.contains("-forceReviewPrompt") {
            ok = !engine.isRecording && !((engine.speed.kmh ?? 0) > 0)
        }
        #endif
        guard ok, let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else { return }
        store.lastRequest = Date()
        store.lastRequestVersion = version
        AppStore.requestReview(in: scene)
    }
}
