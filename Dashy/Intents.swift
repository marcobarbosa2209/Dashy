import AppIntents

/// "Start Recording": opens Dashy and starts recording. Use it in a Shortcuts automation
/// (e.g. When Driving Focus turns on / When CarPlay connects / When car Bluetooth connects).
struct StartDashyRecording: AppIntent {
    static var title: LocalizedStringResource = "Start Recording"
    static var description = IntentDescription("Opens Dashy and starts recording your drive.")
    static var openAppWhenRun: Bool = true   // iOS only allows the camera while the app is open

    @MainActor
    func perform() async throws -> some IntentResult {
        DashcamEngine.shared.start()
        return .result()
    }
}

/// "Stop Recording": stops and saves the current clip.
struct StopDashyRecording: AppIntent {
    static var title: LocalizedStringResource = "Stop Recording"
    static var description = IntentDescription("Stops Dashy's recording.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult {
        DashcamEngine.shared.stop()
        return .result()
    }
}

struct DashyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartDashyRecording(),
                    phrases: ["Start \(.applicationName)", "Start recording with \(.applicationName)"],
                    shortTitle: "Start Recording",
                    systemImageName: "record.circle")
        AppShortcut(intent: StopDashyRecording(),
                    phrases: ["Stop \(.applicationName)", "Stop recording with \(.applicationName)"],
                    shortTitle: "Stop Recording",
                    systemImageName: "stop.circle")
    }
}
