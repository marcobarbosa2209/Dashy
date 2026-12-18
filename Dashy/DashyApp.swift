import SwiftUI
import UIKit

@main
struct DashyApp: App {
    @StateObject private var engine = DashcamEngine.shared
    @StateObject private var store = ClipStore.shared
    @StateObject private var settings = AppSettings.shared
    @StateObject private var trips = TripStore.shared
    @StateObject private var entitlements = Entitlements.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(engine)
                .environmentObject(store)
                .environmentObject(settings)
                .environmentObject(trips)
                .environmentObject(entitlements)
        }
    }
}

// MARK: - Design tokens

/// Legacy names, now mapped onto DashyColor (flat, one accent). New code uses DashyColor directly.
enum Theme {
    static let bg = DashyColor.background
    static let surface = DashyColor.cell
    static let surfaceHi = DashyColor.raised
    static let stroke = DashyColor.separator
    static let red = DashyColor.record
    static let amber = DashyColor.caution
    static let green = DashyColor.switchOn
    static let blue = Color(red: 0.35, green: 0.6, blue: 1.0)       // map position marker only
    static let muted = DashyColor.secondary
    static let faint = DashyColor.tertiary

    /// SF Pro (no rounded design). Prefer text styles (.headline, .footnote...) in new code.
    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight)
    }
}

enum AppTab { case drive, clips, trips, settings }

struct RootView: View {
    @EnvironmentObject var engine: DashcamEngine
    @EnvironmentObject var entitlements: Entitlements
    @EnvironmentObject var store: ClipStore
    @ObservedObject private var dim = ScreenDim.shared
    @State private var tab: AppTab = .drive

    var body: some View {
        TabView(selection: $tab) {
            RecordView()
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .tabItem { Label("Drive", systemImage: "steeringwheel") }
                .tag(AppTab.drive)
            LibraryView()
                .tabItem { Label("Clips", systemImage: "play.rectangle.on.rectangle") }
                .tag(AppTab.clips)
            TripsView()
                .tabItem { Label("Trips", systemImage: "map") }
                .tag(AppTab.trips)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                .tag(AppTab.settings)
        }
        // While recording on another tab, keep a mini preview on screen:
        // the floating window needs a visible preview to start when you swipe home.
        .overlay(alignment: .bottomTrailing) {
            if !BuildInfo.isAppStore && engine.isRecording && tab != .drive {
                MiniPreview { tab = .drive }
                    .padding(.trailing, 14)
                    .padding(.bottom, 64)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.25), value: tab)
        .overlay { if dim.isDimmed && engine.isRecording { DimOverlay().transition(.opacity) } }
        .onChange(of: engine.isRecording) { _, on in dim.recordingChanged(on) }
        .onChange(of: store.savedCount) { _, _ in CloudBackup.shared.scheduleBackup() }
        .sheet(isPresented: $entitlements.showPaywall) {
            PaywallView().environmentObject(entitlements)
        }
        // Errors from "Restore purchases" in Settings (the paywall shows its own while it is open).
        .alert("Dashy Pro", isPresented: Binding(
            get: { entitlements.purchaseError != nil && !entitlements.showPaywall },
            set: { if !$0 { entitlements.purchaseError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(entitlements.purchaseError ?? "") }
        .onAppear {
            CloudBackup.shared.scheduleBackup()
            ReviewPrompt.shared.appLaunched()
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-limitProbe") {
                let pts: [(Double, Double)] = [(41.1588,-8.6307),(41.1590,-8.6420),(41.1479,-8.6068),(41.1587,-8.6730),(41.1480,-8.6330),
                    (41.1765,-8.6240),(41.1560,-8.6200),(41.1495,-8.5860),(41.1750,-8.6000),(41.1620,-8.5830),(41.1560,-8.6020),
                    (41.1500,-8.6760),(41.1490,-8.5950),(41.1660,-8.6500),(41.1550,-8.6600),(41.1530,-8.6440),(41.1740,-8.6870),(41.1415,-8.6365)]
                Task.detached { await SpeedLimitTiles.shared.probe(pts) }
            }
            if let i = args.firstIndex(of: "-purgeClipsSince"), i + 1 < args.count, let t = Double(args[i + 1]) { DebugStats.purge(since: Date(timeIntervalSince1970: t)) }
            if args.contains("-forceDim") { DispatchQueue.main.asyncAfter(deadline: .now() + 6) { ScreenDim.shared.dim() } }
            if let i = args.firstIndex(of: "-autoRecord"), i + 1 < args.count, let n = Double(args[i + 1]) {
                DebugStats.begin(label: args.joined(separator: " "))
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { engine.start() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3 + n) { engine.stop(); DebugStats.end() }
            }
            if args.contains("-uiSeed") { TripStore.shared.debugSeed() }
            if args.contains("-uiPaywall") { entitlements.present(.speedLimit) }
            if args.contains("-uiTab"), let i = args.firstIndex(of: "-uiTab"), i + 1 < args.count {
                switch args[i + 1] { case "clips": tab = .clips; case "trips": tab = .trips; case "settings": tab = .settings; default: tab = .drive }
            }
            if let i = args.firstIndex(of: "-uiPiP"), i + 2 < args.count, let w = Double(args[i + 1]), let h = Double(args[i + 2]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    engine.pip.debugApply(CGSize(width: w, height: h))
                    engine.pip.debugStart(source: engine.previewView)
                }
            }
            if args.contains("-uiReport") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    guard let t = TripStore.shared.trips.first else { return }
                    let mid = t.start.addingTimeInterval(t.duration / 2)
                    Task {
                        if let url = await IncidentReport.create(moment: mid, clip: nil, trip: t, store: ClipStore.shared) {
                            print("REPORT_PDF \(url.path)")
                        }
                    }
                }
            }
            #endif
        }
        .preferredColorScheme(.dark)
        .tint(DashyColor.label)
    }
}

struct MiniPreview: View {
    @EnvironmentObject var engine: DashcamEngine
    var onTap: () -> Void
    var body: some View {
        PreviewHost(view: engine.previewView)
            .frame(width: 132, height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topLeading) { RecDot().padding(8) }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.2), lineWidth: 0.5))
            .onTapGesture(perform: onTap)
    }
}

// MARK: - Hosts the single live preview view wherever it is shown

struct PreviewHost: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> GrabberView { GrabberView(target: view) }
    func updateUIView(_ v: GrabberView, context: Context) { v.grab() }
}

final class GrabberView: UIView {
    let target: UIView
    init(target: UIView) {
        self.target = target
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { grab() }
    }
    func grab() {
        guard window != nil, target.superview !== self else { return }
        target.removeFromSuperview()
        target.frame = bounds
        target.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(target)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if target.superview === self { target.frame = bounds }
    }
}

// MARK: - Shared components

/// Recording dot. Static: it does not blink.
struct RecDot: View {
    var size: CGFloat = 8
    var body: some View {
        Circle().fill(DashyColor.record)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Capsule label over video. Dark-tinted Liquid Glass (material before iOS 26).
struct GlassPill<Content: View>: View {
    var tint: Color = DashyColor.label
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 6) { content }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12).frame(minHeight: 34)
            .dashyGlass(in: Capsule())
    }
}

/// Segmented control (native on every OS version).
struct PillPicker<T: Hashable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String
    var icon: ((T) -> String?)? = nil

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(options, id: \.self) { o in
                if let icon, let name = icon(o) { Label(label(o), systemImage: name).tag(o) } else { Text(label(o)).tag(o) }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Round control with a caption. Glass over video.
struct RoundAction: View {
    let icon: String
    let title: String
    var tint: Color = DashyColor.label
    var enabled = true
    var compact = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: compact ? 17 : 19, weight: .regular))
                    .frame(width: compact ? 48 : 54, height: compact ? 48 : 54)
                    .dashyGlass(in: Circle(), interactive: true)
                if !compact {
                    Text(title).font(.caption.weight(.medium)).foregroundStyle(DashyColor.secondary)
                }
            }
            .accessibilityLabel(title)
            .foregroundStyle(tint)
            .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(PressScale())
        .disabled(!enabled)
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// Section label: sentence case, secondary text.
struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(DashyColor.secondary)
    }
}

enum Fmt {
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
    static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "pt_PT"); f.dateFormat = "EEEE, d MMM"; return f
    }()
    static func duration(_ s: Double) -> String {
        let t = Int(s.rounded()); return String(format: "%d:%02d", t / 60, t % 60)
    }
    static func elapsed(_ s: TimeInterval) -> String {
        let t = Int(max(0, s)); let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }
    static func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}
