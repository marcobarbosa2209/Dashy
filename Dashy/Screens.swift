import SwiftUI
import AVFoundation

// MARK: - Drive screen (full-screen camera + HUD, portrait and landscape)

struct RecordView: View {
    @EnvironmentObject var engine: DashcamEngine
    @EnvironmentObject var store: ClipStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var ent: Entitlements
    @ObservedObject private var speed = DashcamEngine.shared.speed
    @Environment(\.verticalSizeClass) private var vClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("cabinNoticeSeen") private var cabinNoticeSeen = false
    @State private var showCabinNotice = false
    @ScaledMetric(relativeTo: .largeTitle) private var speedBase: CGFloat = 84

    private var onVideo: Bool { engine.isRecording }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                DashyColor.background.ignoresSafeArea()

                PreviewHost(view: engine.previewView)
                    .ignoresSafeArea()
                    .opacity(engine.isRecording ? 1 : 0)

                if !engine.isRecording { idleMessage(landscape: landscape) }

                if landscape { landscapeHUD } else { portraitHUD }

                if let b = engine.banner { toast(b) }
            }
            .alert("Cabin camera is on", isPresented: $showCabinNotice) {
                Button("Continue") { cabinNoticeSeen = true; engine.start() }
                Button("Turn off cabin camera") { settings.frontCamera = false; cabinNoticeSeen = true; engine.start() }
            } message: {
                Text("Dashy also records the front camera, so if something happens the footage is already saved on this iPhone. You can watch it with Dashy Pro. Nothing leaves your iPhone.")
            }
            .toolbar(landscape && engine.isRecording ? .hidden : .visible, for: .tabBar)
            .onAppear {
                updateGravity(uiLandscape: landscape)
                #if DEBUG
                engine.applyUIPreview()
                #endif
            }
            .onChange(of: landscape) { _, l in updateGravity(uiLandscape: l) }
            .onChange(of: geo.size) { _, _ in reportLayout(geo) }
            .onAppear { reportLayout(geo) }
            .onChange(of: engine.orientation) { _, _ in updateGravity(uiLandscape: landscape) }
        }
    }

    private func reportLayout(_ geo: GeometryProxy) {
        let i = geo.safeAreaInsets
        let full = CGSize(width: geo.size.width + i.leading + i.trailing, height: geo.size.height + i.top + i.bottom)
        engine.setScreenLayout(size: full, safeLeft: i.leading, safeTop: i.top)
    }

    private func updateGravity(uiLandscape: Bool) {
        // Fill the screen when the video and the screen point the same way, otherwise show it whole
        engine.previewView.displayLayer.videoGravity =
            uiLandscape == engine.orientation.isLandscape ? .resizeAspectFill : .resizeAspect
    }

    // MARK: Layouts

    private var portraitHUD: some View {
        VStack(spacing: 0) {
            topCluster
            Spacer()
            if engine.isRecording && engine.isPaused { pausedBanner.padding(.bottom, 12) }
            speedPanel(compact: false)
            lensPicker(vertical: false).padding(.top, 12)
            controls.padding(.top, 14).padding(.bottom, 24)
        }
        .padding(.horizontal, 16)
    }

    private var landscapeHUD: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                topCluster
                Spacer(minLength: 8)
                if engine.isRecording && engine.isPaused { pausedBanner.frame(maxWidth: 360) }
                speedPanel(compact: true).frame(maxWidth: 400)
            }
            .padding(.vertical, 8)
            Spacer(minLength: 8)
            HStack(alignment: .center, spacing: 14) {
                lensPicker(vertical: true)
                VStack(spacing: 14) {
                    Spacer(minLength: 0)
                    RoundAction(icon: "bookmark", title: "Save 2 min", enabled: engine.isRecording, compact: true) { engine.saveRecent() }
                    recordButton
                    sideAction(compact: true)
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 8)
        }
        .padding(.horizontal, 16)
    }

    // MARK: Idle

    private func idleMessage(landscape: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "road.lanes")
                .font(.system(size: landscape ? 34 : 52, weight: .regular))
                .foregroundStyle(DashyColor.tertiary)
            Text("Ready to roll").font(.title2.weight(.semibold)).foregroundStyle(DashyColor.label)
            Text("Mount your phone, then tap record.\nEvery minute is kept for \(settings.loopDescription).")
                .font(.subheadline).foregroundStyle(DashyColor.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
        .offset(y: landscape ? -40 : -70)
        .accessibilityElement(children: .combine)
    }

    // MARK: Top

    /// Status chips (and the dim button) in one glass cluster, so they blend and sample the video together.
    private var topCluster: some View {
        HStack(alignment: .center, spacing: 8) {
            if engine.isRecording, let start = engine.recordingStarted {
                HStack(spacing: 8) {
                    GlassPill {
                        if engine.isPaused { Image(systemName: "pause.fill").foregroundStyle(DashyColor.caution) } else { RecDot() }
                        TimelineView(.periodic(from: start, by: 1)) { ctx in
                            Text(Fmt.elapsed(ctx.date.timeIntervalSince(start))).monospacedDigit()
                        }
                    }
                    GlassPill { Text("Road \(engine.activeLens.title)") }
                    GlassPill(tint: cabinTint) {
                        HStack(spacing: 4) {
                            Text(cabinLabel).lineLimit(1).minimumScaleFactor(0.8)
                            if !ent.isPro && settings.cabinEnabled { Image(systemName: "lock.fill").font(.caption2) }
                        }
                    }
                }
                .dashyGlassGroup()
                Spacer(minLength: 0)
                Button { ScreenDim.shared.dim() } label: {
                    Image(systemName: "moon").font(.system(size: 17))
                        .frame(width: 44, height: 44)
                        .dashyGlass(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dim screen")
            } else {
                modeMenu
                Spacer(minLength: 0)
            }
        }
        .padding(.top, 6)
    }

    private var cabinLabel: String {
        let s = engine.cabinStatus
        return s == "Off" ? "Cabin off" : "Cabin \(s)"
    }

    private var cabinTint: Color {
        let s = engine.cabinStatus
        if s.hasSuffix("fps") || s.hasSuffix("↻") { return DashyColor.label }
        if s == "Off" { return DashyColor.secondary }
        return DashyColor.caution
    }

    /// Camera mode. Solid, because nothing moves under it while idle.
    private var modeMenu: some View {
        Menu {
            Button { settings.frontCamera = true } label: {
                if settings.cabinEnabled { Label("Road + cabin", systemImage: "checkmark") } else { Text("Road + cabin") }
            }
            Button { settings.frontCamera = false } label: {
                if !settings.cabinEnabled { Label("Road only", systemImage: "checkmark") } else { Text("Road only") }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "video")
                Text(settings.cabinEnabled ? "Road + cabin" : "Road only")
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(DashyColor.tertiary)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(DashyColor.label)
            .padding(.horizontal, 14).frame(minHeight: 44)
            .background(DashyColor.raised, in: Capsule())
        }
    }

    private var pausedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.fill")
            VStack(alignment: .leading, spacing: 2) {
                Text("Recording paused").font(.headline)
                Text(BuildInfo.isAppStore ? "Keep Dashy open on screen." : "Keep the floating window on screen.").font(.footnote)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.black)
        .padding(14)
        .background(DashyColor.caution, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: Speed panel

    /// Speed, road limit, quick stats and the loop tape. Over the limit it turns solid chalk.
    private func speedPanel(compact: Bool) -> some View {
        let over = speed.isSpeeding
        let size = min(max(speedBase, 84), 120) * (compact ? 0.67 : 1)
        let ink: Color = over ? DashyColor.background : DashyColor.label
        let sub: Color = over ? DashyColor.background.opacity(0.7) : DashyColor.secondary
        let max = AppSettings.maxLoopClips
        let count = Swift.min(store.loopCount, max)

        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                                  : AnyLayout(HStackLayout(alignment: .center, spacing: 0))
        return VStack(alignment: .leading, spacing: 12) {
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    Text(speed.kmh.map { "\(Units.speed($0))" } ?? "--")
                        .font(.system(size: size, weight: .semibold).width(.expanded))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.5)
                        .foregroundStyle(ink)
                        .contentTransition(.numericText(value: Double(Units.speed(speed.kmh ?? 0))))
                        .animation(.smooth(duration: 0.25), value: Units.speed(speed.kmh ?? -1))
                        .frame(height: size * 0.82)
                    Text(over ? "\(Units.label) · Slow down" : Units.label)
                        .font(.footnote.weight(.semibold)).foregroundStyle(sub)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .layoutPriority(1)

                if typeSize.isAccessibilitySize == false { Spacer(minLength: 8) }

                if settings.speedLimitsEnabled, let limit = speed.limit ?? speed.estimatedLimit {
                    SpeedLimitSign(limit: Units.speed(Double(limit)), size: size * 0.78, estimated: speed.limit == nil)
                    if typeSize.isAccessibilitySize == false { Spacer(minLength: 8) }
                }

                sideStats(ink: ink, sub: sub)
            }
            HStack(spacing: 10) {
                LoopTape(count: count, maximum: max, height: 12, ink: ink)
                Text("\(count) of \(max) min").font(.caption2.weight(.medium)).foregroundStyle(sub).fixedSize()
            }
        }
        .padding(20)
        .background { panelBackground(over: over) }
    }

    @ViewBuilder
    private func panelBackground(over: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        if over {
            shape.fill(DashyColor.label)
        } else if onVideo {
            Color.clear.dashyGlass(in: shape, darkness: 0.45)
        } else {
            shape.fill(DashyColor.cell)
        }
    }

    private func sideStats(ink: Color, sub: Color) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            miniStat(icon: "thermometer.medium", text: engine.thermal, ink: ink, sub: sub)
            miniStat(icon: "bookmark", text: "\(store.savedCount)", ink: ink, sub: sub)
            miniStat(icon: "internaldrive", text: Fmt.bytes(store.bytesUsed), ink: ink, sub: sub)
        }
        .fixedSize()
    }

    private func miniStat(icon: String, text: String, ink: Color, sub: Color) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.footnote).foregroundStyle(ink)
            Image(systemName: icon).font(.footnote).foregroundStyle(sub)
        }
    }

    // MARK: Lens picker

    /// 0.5x / 1x / 2x road camera lens (horizontal in portrait, vertical in landscape).
    private func lensPicker(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ForEach(RoadLens.allCases) { lens in
                let selected = settings.roadLens == lens
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    engine.setLens(lens)
                } label: {
                    Text(lens.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? DashyColor.background : DashyColor.label)
                        .frame(width: 44, height: 44)
                        .background(selected ? DashyColor.label : .clear, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Lens \(lens.title)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background {
            let shape = Capsule()
            if onVideo { Color.clear.dashyGlass(in: shape, darkness: 0.35) } else { shape.fill(DashyColor.raised) }
        }
        .animation(.smooth(duration: 0.25), value: settings.roadLens)
    }

    // MARK: Controls

    private var controls: some View {
        HStack(alignment: .top) {
            RoundAction(icon: "bookmark", title: "Save 2 min", enabled: engine.isRecording) { engine.saveRecent() }
                .frame(maxWidth: .infinity)
            recordButton.frame(maxWidth: .infinity)
            sideAction(compact: false).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func sideAction(compact: Bool) -> some View {
        if BuildInfo.isAppStore {
            RoundAction(icon: "moon", title: "Dim screen", enabled: engine.isRecording, compact: compact) { ScreenDim.shared.dim() }
        } else {
            RoundAction(icon: settings.pipContent == .dot ? "record.circle" : "video",
                        title: settings.pipContent == .dot ? "Window: dot" : "Window: cam", compact: compact) {
                settings.pipContent = settings.pipContent == .dot ? .camera : .dot
            }
        }
    }

    private var recordButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if engine.isRecording { engine.stop(); ReviewPrompt.shared.moment(.stoppedRecording) }
            else if settings.cabinEnabled && !ent.isPro && !cabinNoticeSeen { showCabinNotice = true }
            else { engine.start() }
        } label: {
            ZStack {
                Circle().stroke(DashyColor.label, lineWidth: 3).frame(width: 76, height: 76)
                RoundedRectangle(cornerRadius: engine.isRecording ? 7 : 28, style: .continuous)
                    .frame(width: engine.isRecording ? 28 : 56, height: engine.isRecording ? 28 : 56)
            }
            .contentShape(Circle())
            .animation(.smooth(duration: 0.25), value: engine.isRecording)
        }
        .buttonStyle(RecordButtonStyle())
        .accessibilityLabel(engine.isRecording ? "Stop recording" : "Start recording")
    }

    private func toast(_ text: String) -> some View {
        VStack {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(DashyColor.label)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .dashyGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), darkness: 0.4)
                .padding(.top, 64)
            Spacer()
        }
        .padding(.horizontal, 24)
        .transition(.opacity)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { withAnimation(.smooth(duration: 0.25)) { engine.banner = nil } }
        }
    }
}

/// Solid brake red; pressed is a shade darker.
struct RecordButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? DashyColor.recordPressed : DashyColor.record)
    }
}

/// European-style speed limit sign (a depicted real road sign, so it keeps its own red).
struct SpeedLimitSign: View {
    let limit: Int
    var size: CGFloat = 60
    var alert = false
    /// Inferred (road class / locality), not tagged on the map: dashed ring, muted, small "~". Never triggers the alert.
    var estimated = false
    var body: some View {
        ZStack {
            Circle().fill(estimated ? Color.white.opacity(0.88) : .white)
            if estimated {
                Circle().strokeBorder(DashyColor.sign.opacity(0.8), style: StrokeStyle(lineWidth: size * 0.09, lineCap: .butt, dash: [size * 0.16, size * 0.07]))
                Text("~").font(.system(size: size * 0.2, weight: .bold)).foregroundStyle(.black.opacity(0.55))
                    .offset(y: -size * 0.30)
            } else {
                Circle().strokeBorder(DashyColor.sign, lineWidth: size * 0.11)
            }
            Text("\(limit)")
                .font(.system(size: size * (limit >= 100 ? 0.34 : 0.4), weight: .bold).width(.expanded))
                .foregroundStyle(.black)
                .monospacedDigit()
                .minimumScaleFactor(0.6)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(estimated ? "Estimated speed limit \(limit)" : "Speed limit \(limit)")
    }
}

struct LogView: View {
    @EnvironmentObject var engine: DashcamEngine
    var body: some View {
        List(engine.log, id: \.self) {
            Text($0).font(.caption.monospaced()).foregroundStyle(DashyColor.secondary)
                .listRowBackground(DashyColor.cell)
        }
        .scrollContentBackground(.hidden)
        .background(DashyColor.background)
        .navigationTitle("Recording log")
        .navigationBarTitleDisplayMode(.inline)
    }
}
