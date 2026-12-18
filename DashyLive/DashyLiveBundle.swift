import ActivityKit
import SwiftUI
import WidgetKit

@main
struct DashyLiveBundle: WidgetBundle {
    var body: some Widget { RecordingLiveActivity() }
}

private let brakeRed = Color(red: 0xD9/255, green: 0x3A/255, blue: 0x2F/255)
private let amber = Color(red: 0xE3/255, green: 0xA9/255, blue: 0x3E/255)

struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            // Lock Screen and banner
            HStack(spacing: 14) {
                Circle().fill(context.state.paused ? amber : brakeRed).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.paused ? "Camera paused" : "Recording")
                        .font(.subheadline.weight(.semibold))
                    Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                speed(context.state, big: true)
            }
            .padding(16)
            .activityBackgroundTint(.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle().fill(context.state.paused ? amber : brakeRed).frame(width: 10, height: 10)
                        Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .frame(maxWidth: 70, alignment: .leading)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) { speed(context.state, big: true) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(context.state.paused ? "Camera paused" : "Dashy is recording")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        if let limit = context.state.limit {
                            Text("Limit \(limit)").font(.footnote.weight(.semibold))
                                .foregroundStyle(context.state.over ? amber : .secondary)
                        }
                    }
                }
            } compactLeading: {
                Circle().fill(context.state.paused ? amber : brakeRed).frame(width: 10, height: 10)
            } compactTrailing: {
                Text(context.state.speed).font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(context.state.over ? amber : .white)
            } minimal: {
                Circle().fill(context.state.paused ? amber : brakeRed).frame(width: 10, height: 10)
            }
            .keylineTint(brakeRed)
        }
    }

    private func speed(_ s: RecordingActivityAttributes.ContentState, big: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(s.speed).font(.system(size: big ? 34 : 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(s.over ? amber : .white)
            Text(s.unit).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
