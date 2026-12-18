import SwiftUI
import AVKit
import Photos

// MARK: - Library

struct LibraryView: View {
    @EnvironmentObject var store: ClipStore
    @EnvironmentObject var settings: AppSettings
    @State private var filter = Filter.loop

    enum Filter: Hashable { case loop, saved }
    struct DriveGroup: Identifiable { let id: String; let clips: [Clip] }

    private var shown: [Clip] { store.clips.filter { filter == .loop ? !$0.meta.saved : $0.meta.saved } }

    /// Groups clips by drive (one recording session), newest first.
    private var drives: [DriveGroup] {
        var order: [String] = []
        var map: [String: [Clip]] = [:]
        for c in shown {
            if map[c.meta.drive] == nil { order.append(c.meta.drive) }
            map[c.meta.drive, default: []].append(c)
        }
        return order.map { DriveGroup(id: $0, clips: map[$0] ?? []) }
    }

    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        PillPicker(options: [Filter.loop, .saved], selection: $filter,
                                   label: { $0 == .loop ? "Loop \(store.loopCount)" : "Saved \(store.savedCount)" })
                        if filter == .loop {
                            HStack(spacing: 10) {
                                LoopTape(count: min(store.loopCount, AppSettings.maxLoopClips), maximum: AppSettings.maxLoopClips, height: 12)
                                Text("\(min(store.loopCount, AppSettings.maxLoopClips)) of \(AppSettings.maxLoopClips) min")
                                    .font(.caption.weight(.medium)).foregroundStyle(DashyColor.secondary).fixedSize()
                            }
                        }
                    }

                    if shown.isEmpty { emptyState }

                    ForEach(drives) { drive in
                        VStack(alignment: .leading, spacing: 12) {
                            driveHeader(drive.clips)
                            LazyVGrid(columns: columns, spacing: 20) {
                                ForEach(drive.clips) { clip in
                                    NavigationLink(value: clip.id) { ClipCard(clip: clip) }
                                        .buttonStyle(PressScale())
                                        .contextMenu {
                                            Button { let saving = !clip.meta.saved; store.setSaved(clip, saving); if saving { ReviewPrompt.shared.moment(.savedClip) } } label: {
                                                Label(clip.meta.saved ? "Unsave" : "Save", systemImage: clip.meta.saved ? "bookmark.slash" : "bookmark")
                                            }
                                            Button(role: .destructive) { store.delete(clip) } label: {
                                                Label("Delete", systemImage: "trash")
                                            }
                                        }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .background(DashyColor.background.ignoresSafeArea())
            .navigationTitle("Clips")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(for: String.self) { id in PlayerView(startID: id) }
            .refreshable { store.reload() }
        }
        .tabBarMinimizeIfAvailable()
    }

    @ViewBuilder
    private var emptyState: some View {
        if filter == .loop {
            ContentUnavailableView("No drives yet", systemImage: "film.stack",
                description: Text("Start recording and your last \(settings.loopDescription) will show up here."))
        } else {
            ContentUnavailableView("Nothing saved", systemImage: "bookmark",
                description: Text("Long-press a clip and tap Save to keep it."))
        }
    }

    private func driveHeader(_ clips: [Clip]) -> some View {
        let first = clips.last?.meta.start ?? Date()
        let last = clips.first?.end ?? Date()
        let maxKmh = clips.compactMap { $0.meta.maxKmh }.max()
        var meta = "\(Fmt.time.string(from: first)) to \(Fmt.time.string(from: last)), \(clips.count) min"
        if let maxKmh { meta += ", top \(Units.text(maxKmh))" }
        return VStack(alignment: .leading, spacing: 2) {
            Text(Fmt.day.string(from: first).capitalized).font(.title3.weight(.semibold))
            Text(meta).font(.footnote).foregroundStyle(DashyColor.secondary)
        }
    }
}

struct ClipCard: View {
    @EnvironmentObject private var settings: AppSettings
    let clip: Clip
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .frame(maxWidth: .infinity).frame(height: 110)
                .overlay { Thumb(url: clip.thumbURL) }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 6) {
                        if !clip.meta.pauses.isEmpty { badge("pause.fill") }
                        if clip.meta.saved { badge("bookmark.fill") }
                    }
                    .dashyGlassGroup(spacing: 6)
                    .padding(6)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.time.string(from: clip.meta.start)).font(.headline).monospacedDigit().foregroundStyle(DashyColor.label)
                Text(Fmt.duration(clip.meta.duration) + (clip.meta.maxKmh.map { ", " + Units.text($0) } ?? ""))
                    .font(.footnote).foregroundStyle(DashyColor.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func badge(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(DashyColor.label)
            .frame(width: 26, height: 26)
            .dashyGlass(in: Circle())
    }
}

struct Thumb: View {
    let url: URL
    var body: some View {
        if let img = UIImage(contentsOfFile: url.path) {
            Image(uiImage: img).resizable().scaledToFill()
        } else {
            ZStack {
                DashyColor.cell
                Image(systemName: "video").foregroundStyle(DashyColor.tertiary)
            }
        }
    }
}

// MARK: - Player

struct PlayerView: View {
    @EnvironmentObject var store: ClipStore
    @EnvironmentObject var trips: TripStore
    @EnvironmentObject var ent: Entitlements
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var report: ReportFile?
    @State private var buildingReport = false

    @State private var currentID: String
    @State private var variant: Clip.Variant = .mix
    @State private var rate: Float = 1
    @State private var player = AVPlayer()
    @State private var confirmDelete = false
    @State private var toast: String?

    init(startID: String) { _currentID = State(initialValue: startID) }

    private var clip: Clip? { store.clips.first { $0.id == currentID } }
    private var index: Int? { store.clips.firstIndex { $0.id == currentID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let clip {
                    PlayerControllerView(player: player)
                        .aspectRatio(clip.meta.orientation.hasPrefix("landscape") ? 16 / 9 : 9 / 16, contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 460)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                    header(clip)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Camera").font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.secondary)
                        PillPicker(options: clip.variants,
                                   selection: Binding(get: { variant }, set: { v in
                                       if v.requiresPro && !ent.isPro { ent.present(.cabinCamera) } else { variant = v } }),
                                   label: { $0.title }, icon: { $0.requiresPro && !ent.isPro ? "lock.fill" : nil })
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Playback speed").font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.secondary)
                        PillPicker(options: [Float(0.5), Float(1), Float(2)], selection: $rate, label: { r in
                            r == 0.5 ? "0.5×" : (r == 1 ? "1×" : "2×")
                        })
                    }

                    stats(clip)
                    actions(clip)
                } else {
                    ContentUnavailableView("Clip not found", systemImage: "film")
                }
            }
            .padding(16)
        }
        .background(DashyColor.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast).font(.subheadline)
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .dashyGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), darkness: 0.4)
                    .padding(.bottom, 20).transition(.opacity)
            }
        }
        .confirmationDialog("Delete this clip (all 3 videos)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let clip { player.pause(); store.delete(clip); dismiss() }
            }
        }
        .onAppear { pickDefaultVariant(); load(keepTime: false) }
        .onDisappear { player.pause() }
        .onChange(of: variant) { _, _ in load(keepTime: true) }
        .onChange(of: currentID) { _, _ in pickDefaultVariant(); load(keepTime: false) }
        .onChange(of: rate) { _, r in
            player.defaultRate = r
            if player.timeControlStatus != .paused { player.rate = r }
        }
        .sheet(item: $report) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
    }

    private func actions(_ clip: Clip) -> some View {
        HStack(alignment: .top, spacing: 0) {
            action(clip.meta.saved ? "bookmark.fill" : "bookmark", clip.meta.saved ? "Saved" : "Save") { let saving = !clip.meta.saved; store.setSaved(clip, saving); if saving { ReviewPrompt.shared.moment(.savedClip) } }
            ShareLink(item: clip.url(variant)) { actionLabel("square.and.arrow.up", "Share") }.buttonStyle(.plain)
                .frame(maxWidth: .infinity)
            action("photo", "Photos") { saveToPhotos(clip.url(variant)) }
            action(buildingReport ? "hourglass" : "doc.richtext", ent.isPro ? "Report" : "Report, Pro", disabled: buildingReport) { makeReport(clip) }
            action("trash", "Delete", destructive: true) { confirmDelete = true }
        }
    }

    private func action(_ icon: String, _ title: String, destructive: Bool = false, disabled: Bool = false,
                        _ run: @escaping () -> Void) -> some View {
        Button(action: run) { actionLabel(icon, title, destructive: destructive) }
            .buttonStyle(.plain).disabled(disabled)
            .frame(maxWidth: .infinity)
    }

    private func actionLabel(_ icon: String, _ title: String, destructive: Bool = false) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 20)).frame(height: 28)
            Text(title).font(.caption).multilineTextAlignment(.center)
        }
        .foregroundStyle(destructive ? Color(red: 1, green: 0.27, blue: 0.23) : DashyColor.label)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    /// Incident report for the moment currently on screen (Pro).
    private func makeReport(_ clip: Clip) {
        ent.require(.incidentReport) {
            player.pause()
            let moment = clip.meta.start.addingTimeInterval(max(0, player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0))
            let trip = trips.trips.first { $0.id == clip.meta.drive }
            buildingReport = true
            Task {
                let url = await IncidentReport.create(moment: moment, clip: clip, trip: trip, store: store)
                buildingReport = false
                if let url { report = ReportFile(url: url) } else { show("Couldn't create the report") }
            }
        }
    }

    private func header(_ clip: Clip) -> some View {
        HStack {
            navArrow("chevron.left", label: "Earlier clip", target: index.map { $0 + 1 })
            Spacer()
            VStack(spacing: 2) {
                Text("\(Fmt.time.string(from: clip.meta.start)) to \(Fmt.time.string(from: clip.end))")
                    .font(.title3.weight(.semibold)).monospacedDigit()
                Text(Fmt.day.string(from: clip.meta.start).capitalized).font(.footnote).foregroundStyle(DashyColor.secondary)
            }
            Spacer()
            navArrow("chevron.right", label: "Later clip", target: index.map { $0 - 1 })
        }
    }

    private func navArrow(_ icon: String, label: String, target: Int?) -> some View {
        let valid = target.map { $0 >= 0 && $0 < store.clips.count } ?? false
        return Button {
            if let target, valid { currentID = store.clips[target].id }
        } label: {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(valid ? DashyColor.label : DashyColor.tertiary)
        .disabled(!valid)
        .accessibilityLabel(label)
    }

    private func stats(_ clip: Clip) -> some View {
        HStack(alignment: .top, spacing: 0) {
            stat("Length", Fmt.duration(clip.meta.duration))
            stat("Top \(Units.label)", clip.meta.maxKmh.map { "\(Units.speed($0))" } ?? "--")
            stat("Avg \(Units.label)", clip.meta.avgKmh.map { "\(Units.speed($0))" } ?? "--")
        }
        .padding(.vertical, 4)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            Text(title).font(.footnote).foregroundStyle(DashyColor.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func pickDefaultVariant() {
        guard let clip else { return }
        if variant.requiresPro && !ent.isPro { variant = .back }
        if !clip.has(variant) { variant = clip.variants.first ?? .back }
    }

    private func load(keepTime: Bool) {
        guard let clip, clip.has(variant) else { return }
        let t = player.currentTime()
        player.replaceCurrentItem(with: AVPlayerItem(url: clip.url(variant)))
        if keepTime { player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) }
        player.defaultRate = rate
        player.play()
        player.rate = rate
    }

    private func saveToPhotos(_ url: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { show("No permission for Photos"); return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { ok, _ in show(ok ? "Saved to Photos" : "Couldn't save") }
        }
    }

    private func show(_ s: String) {
        DispatchQueue.main.async {
            withAnimation(.smooth(duration: 0.25)) { toast = s }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation(.smooth(duration: 0.25)) { toast = nil } }
        }
    }
}
