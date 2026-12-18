import ActivityKit
import Foundation

/// Shared by the app (starts and updates it) and the widget extension (draws it).
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speed: String        // "67"
        var unit: String         // "km/h"
        var limit: String?       // "80"
        var over: Bool           // above the speed limit
        var paused: Bool         // camera paused (needs attention)
    }
    var startedAt: Date
}
