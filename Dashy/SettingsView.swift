import SwiftUI
import StoreKit

/// True in the App Store build configuration (no background floating window, no voip).
enum BuildInfo {
    #if APPSTORE
    static let isAppStore = true
    #else
    static let isAppStore = false
    #endif
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: ClipStore
    @EnvironmentObject var engine: DashcamEngine
    @EnvironmentObject var ent: Entitlements
    @StateObject private var cloud = CloudBackup.shared
    @Environment(\.openURL) private var openURL
    @State private var confirmWipe = false
    @State private var showManage = false
    @State private var showSetup = false
    @State private var showRestore = false
    @State private var advancedOpen = false

    var body: some View {
        NavigationStack {
            List {
                proSection
                recordingSection
                drivingSection
                startSection
                if !BuildInfo.isAppStore { windowSection }
                storageSection
                privacySection
                supportSection
                advancedSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DashyColor.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .confirmationDialog("Delete all loop clips? Saved clips are kept.", isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("Delete loop clips", role: .destructive) { store.deleteAllLoop() }
            }
            .manageSubscriptionsSheet(isPresented: $showManage)
            .sheet(isPresented: $showSetup) { ShortcutsSetupView() }
            .sheet(isPresented: $showRestore) { CloudRestoreView() }
        }
        .tabBarMinimizeIfAvailable()
    }

    // MARK: Pro

    private var proSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Dashy Pro").font(.headline)
                    Spacer()
                    if ent.isPro { Text("Active").font(.subheadline).foregroundStyle(DashyColor.secondary) }
                }
                if ent.isPro {
                    Text("Every Pro feature is unlocked.").font(.subheadline).foregroundStyle(DashyColor.secondary)
                    Button("Manage subscription") { showManage = true }.buttonStyle(DashyButtonStyle(kind: .secondary))
                } else {
                    Text("Cabin camera, speed limits and alerts, incident reports, iCloud backup, 4K and longer loops, driving stats.")
                        .font(.subheadline).foregroundStyle(DashyColor.secondary)
                    Button("Try free for 7 days") { ent.present() }.buttonStyle(DashyButtonStyle(kind: .record))
                }
            }
            .padding(.vertical, 6)
            .listRowBackground(DashyColor.cell)
        }
    }

    // MARK: Recording

    private var recordingSection: some View {
        Section {
            menuRow("Loop length", value: settings.loopLength.title, options: LoopLength.allCases, isPro: { $0.isPro },
                    label: { $0.title }, selected: settings.loopLength, feature: .quality) { settings.loopLength = $0 }
            menuRow("Video quality", value: settings.quality.title, options: VideoQuality.allCases, isPro: { $0.isPro },
                    label: { "\($0.title), \($0.detail)" }, selected: settings.quality, feature: .quality) { settings.quality = $0 }
            VStack(alignment: .leading, spacing: 10) {
                Text("Default lens")
                PillPicker(options: RoadLens.allCases, selection: Binding(get: { settings.roadLens }, set: { engine.setLens($0) }),
                           label: { $0.title })
            }
            .padding(.vertical, 4).listRowBackground(DashyColor.cell)
            Toggle(isOn: $settings.frontCamera) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cabin camera")
                    Text(ent.isPro ? "Record the front camera with the road"
                                   : "Always recorded when on, so nothing is missed. Watching it needs Pro.")
                        .font(.footnote).foregroundStyle(DashyColor.secondary)
                }
            }
            .tint(DashyColor.switchOn)
            .listRowBackground(DashyColor.cell)
            VStack(alignment: .leading, spacing: 10) {
                Text("Video orientation")
                PillPicker(options: OrientationSetting.allCases, selection: $settings.orientation, label: { shortTitle($0) })
            }
            .padding(.vertical, 4).listRowBackground(DashyColor.cell)
            Toggle(isOn: $settings.dimScreen) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Dim screen while recording")
                    Text("Black screen with speed and REC. Tap to wake.").font(.footnote).foregroundStyle(DashyColor.secondary)
                }
            }
            .tint(DashyColor.switchOn).listRowBackground(DashyColor.cell)
        } header: {
            header("Recording")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                storageFooter
                Text("Camera, quality and orientation changes apply the next time you start recording.")
            }
            .font(.footnote).foregroundStyle(DashyColor.secondary)
        }
    }

    private var storageFooter: some View {
        let est = settings.estimatedLoopBytes()
        let free = AppSettings.freeBytes
        let low = free > 0 && free < est + 2_000_000_000
        return VStack(alignment: .leading, spacing: 4) {
            Text("About \(Fmt.bytes(est)) for a full \(settings.loopLength.title) loop. \(Fmt.bytes(free)) free.")
                .foregroundStyle(low ? DashyColor.caution : DashyColor.secondary)
            if low { Text("Free space is low. Pick a shorter loop or lower quality.").foregroundStyle(DashyColor.caution) }
            if settings.quality == .uhd && settings.cabinEnabled {
                Text("With the cabin camera on, 4K falls back to the best format both cameras support.")
            }
        }
    }

    // MARK: Driving

    private var drivingSection: some View {
        Section {
            proToggle("Speed-limit sign", detail: "Show the road's posted limit (HERE, OpenStreetMap as backup)", feature: .speedLimit,
                      isOn: Binding(get: { settings.speedLimits && ent.isPro }, set: { v in ent.require(.speedLimit) { settings.speedLimits = v } }))
            proToggle("Over-limit alert", detail: "A soft chime and a tap after 2 seconds over the limit", feature: .speedLimit,
                      isOn: Binding(get: { settings.speedAlert && ent.isPro }, set: { v in ent.require(.speedLimit) { settings.speedAlert = v } }))
            if settings.speedAlert && ent.isPro {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Alert when more than this over the limit (\(Units.label))")
                    PillPicker(options: AlertTolerance.allCases, selection: $settings.alertTolerance, label: { $0.title })
                }
                .padding(.vertical, 4).listRowBackground(DashyColor.cell)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Units")
                PillPicker(options: SpeedUnit.allCases, selection: $settings.units, label: { $0.title })
            }
            .padding(.vertical, 4).listRowBackground(DashyColor.cell)
        } header: { header("Driving") }
    }

    // MARK: Start automatically

    private var startSection: some View {
        Section {
            Button { showSetup = true } label: { chevronRow("How to set it up") }
                .listRowBackground(DashyColor.cell)
        } header: {
            header("Start automatically")
        } footer: {
            Text("Say \u{201C}Hey Siri, Start Dashy\u{201D} or \u{201C}Stop Dashy\u{201D}, or let CarPlay or your car's Bluetooth start it with a Shortcuts automation.")
                .font(.footnote).foregroundStyle(DashyColor.secondary)
        }
    }

    // MARK: Floating window

    private var windowSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Window shows")
                PillPicker(options: PiPContent.allCases, selection: $settings.pipContent, label: { $0.title })
            }
            .padding(.vertical, 4).listRowBackground(DashyColor.cell)
        } header: {
            header("Floating window")
        } footer: {
            Text("Keep it on screen. Hiding it at the edge of the screen pauses recording.")
                .font(.footnote).foregroundStyle(DashyColor.secondary)
        }
    }

    // MARK: Storage & backup

    private var storageSection: some View {
        Section {
            storageCard.listRowBackground(DashyColor.cell)
            proToggle("iCloud backup", detail: "Back up saved clips to your private iCloud", feature: .iCloudBackup,
                      isOn: Binding(get: { settings.iCloudBackup && ent.isPro },
                                    set: { v in ent.require(.iCloudBackup) { settings.iCloudBackup = v; cloud.scheduleBackup(); cloud.refreshStatus() } }))
            if settings.iCloudBackup && ent.isPro {
                Toggle(isOn: $settings.iCloudWifiOnly) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wi-Fi only")
                        Text("Don't upload over mobile data").font(.footnote).foregroundStyle(DashyColor.secondary)
                    }
                }
                .tint(DashyColor.switchOn).listRowBackground(DashyColor.cell)
                VStack(alignment: .leading, spacing: 8) {
                    Text(cloud.status).font(.footnote).foregroundStyle(DashyColor.secondary)
                    if let p = cloud.progress { ProgressView(value: p) }
                }
                .listRowBackground(DashyColor.cell)
                Button { showRestore = true } label: { chevronRow("Restore from iCloud") }
                    .listRowBackground(DashyColor.cell)
            }
            Button("Delete loop clips", role: .destructive) { confirmWipe = true }
                .listRowBackground(DashyColor.cell)
        } header: { header("Storage and backup") }
    }

    private var storageCard: some View {
        let loop = min(store.loopCount, AppSettings.maxLoopClips)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.bytes(store.bytesUsed)).font(.title2.weight(.semibold))
                Text("used").foregroundStyle(DashyColor.secondary)
                Spacer()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(DashyColor.label.opacity(0.14))
                    Capsule().fill(DashyColor.label.opacity(0.85))
                        .frame(width: g.size.width * Double(loop) / Double(max(AppSettings.maxLoopClips, 1)))
                }
            }
            .frame(height: 6)
            HStack {
                Text("\(loop) loop clips (max \(AppSettings.maxLoopClips))")
                Spacer()
                Text("\(store.savedCount) saved")
            }
            .font(.footnote).foregroundStyle(DashyColor.secondary)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    // MARK: Privacy and support

    private var privacySection: some View {
        Section {
            Text("Your videos stay on this iPhone unless you share them or turn on iCloud backup.")
                .listRowBackground(DashyColor.cell)
            Link("Privacy Policy", destination: Entitlements.privacyURL).listRowBackground(DashyColor.cell)
            Link("Terms of Use", destination: Entitlements.termsURL).listRowBackground(DashyColor.cell)
        } header: { header("Privacy") }
    }

    private var supportSection: some View {
        Section {
            Button("Restore purchases") { Task { await ent.restore() } }.listRowBackground(DashyColor.cell)
            Button("Rate Dashy") { if let u = URL(string: "https://apps.apple.com/app/id6843306586?action=write-review") { openURL(u) } }.listRowBackground(DashyColor.cell)
            // TODO: confirm the support address before release.
            Link("Contact", destination: URL(string: "mailto:support@marcobarbosa.engineer")!).listRowBackground(DashyColor.cell)
            LabeledContent("Version", value: versionText).listRowBackground(DashyColor.cell)
        } header: { header("Support") }
    }

    private var versionText: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "1.0") (\(i?["CFBundleVersion"] as? String ?? "1"))"
    }

    // MARK: Advanced

    private var advancedSection: some View {
        Section {
            DisclosureGroup("Advanced", isExpanded: $advancedOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Music mode").font(.headline)
                    Text("How Dashy shares the audio with your music app.").font(.footnote).foregroundStyle(DashyColor.secondary)
                    ForEach(AudioMode.allCases) { mode in
                        Button { settings.audioMode = mode } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: settings.audioMode == mode ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(settings.audioMode == mode ? DashyColor.label : DashyColor.tertiary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.title)
                                    Text(mode.detail).font(.footnote).foregroundStyle(DashyColor.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
                Toggle(isOn: $settings.flipCabin) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Flip cabin camera")
                        Text("Portrait only. Turn off if the cabin video is upside down").font(.footnote).foregroundStyle(DashyColor.secondary)
                    }
                }
                .tint(DashyColor.switchOn)
            }
            .tint(DashyColor.secondary)
            .listRowBackground(DashyColor.cell)
        }
    }


    // MARK: Building blocks

    private func header(_ t: String) -> some View {
        Text(t).font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.secondary).textCase(nil)
    }

    private func chevronRow(_ t: String) -> some View {
        HStack {
            Text(t).foregroundStyle(DashyColor.label)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func shortTitle(_ o: OrientationSetting) -> String {
        switch o {
        case .auto: return "Auto"
        case .portrait: return "Portrait"
        case .landscapeLeft: return "Land. L"
        case .landscapeRight: return "Land. R"
        }
    }

    /// A toggle that opens the paywall for free users. Locked rows say "Pro" with a lock.
    private func proToggle(_ title: String, detail: String, feature: ProFeature, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                    if !ent.isPro { Label("Pro", systemImage: "lock").labelStyle(.titleAndIcon).font(.footnote).foregroundStyle(DashyColor.secondary) }
                }
                Text(detail).font(.footnote).foregroundStyle(DashyColor.secondary)
            }
        }
        .tint(DashyColor.switchOn)
        .listRowBackground(DashyColor.cell)
    }

    private func menuRow<T: Hashable>(_ title: String, value: String, options: [T], isPro: @escaping (T) -> Bool,
                                      label: @escaping (T) -> String, selected: T, feature: ProFeature,
                                      onSelect: @escaping (T) -> Void) -> some View {
        Menu {
            ForEach(options, id: \.self) { o in
                Button {
                    if isPro(o) && !ent.isPro { ent.present(feature) } else { onSelect(o) }
                } label: {
                    let text = label(o) + (isPro(o) && !ent.isPro ? ", Pro" : "")
                    if o == selected { Label(text, systemImage: "checkmark") } else { Text(text) }
                }
            }
        } label: {
            HStack {
                Text(title).foregroundStyle(DashyColor.label)
                Spacer(minLength: 8)
                Text(value).foregroundStyle(DashyColor.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(DashyColor.tertiary)
            }
            .contentShape(Rectangle())
        }
        .listRowBackground(DashyColor.cell)
    }
}

extension View {
    /// Tab bar collapses while scrolling on iOS 26+.
    @ViewBuilder func tabBarMinimizeIfAvailable() -> some View {
        if #available(iOS 26, *) { self.tabBarMinimizeBehavior(.onScrollDown) } else { self }
    }
}

// MARK: - Shortcuts setup

struct ShortcutsSetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private let steps: [(String, String)] = [
        ("Open Shortcuts", "Open the Shortcuts app and tap the Automation tab, then the + button."),
        ("Pick a trigger", "Choose CarPlay, Bluetooth (select your car) or Focus (Driving). Set it to run when it connects or turns on."),
        ("Add the action", "Tap Add Action, search for Dashy and choose Start Recording."),
        ("Run immediately", "Select Run Immediately and turn off Notify When Run, so it starts without asking."),
        ("Optional: stop automatically", "Make a second automation for when it disconnects, with the action Stop Recording."),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("iOS only lets an app use the camera while it is open, so Start Recording opens Dashy and starts straight away.")
                        .font(.subheadline).foregroundStyle(DashyColor.secondary)
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 14) {
                            Text("\(i + 1)").font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(DashyColor.label)
                                .frame(width: 28, height: 28).background(DashyColor.raised, in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.0).font(.headline)
                                Text(s.1).font(.subheadline).foregroundStyle(DashyColor.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Text("Or just say \u{201C}Hey Siri, Start Dashy\u{201D} or \u{201C}Stop Dashy\u{201D}.").font(.subheadline.weight(.semibold))
                    Button("Open Shortcuts") { if let u = URL(string: "shortcuts://") { openURL(u) } }
                        .buttonStyle(DashyButtonStyle(kind: .neutral))
                }
                .padding(20)
            }
            .background(DashyColor.background)
            .navigationTitle("Start automatically")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
    }
}
