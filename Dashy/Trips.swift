import SwiftUI
import MapKit
import AVKit

// MARK: - Native player (has the full-screen button and the speed menu)

struct PlayerControllerView: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.allowsPictureInPicturePlayback = false
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.exitsFullScreenWhenPlaybackEnds = false
        vc.videoGravity = .resizeAspect
        vc.view.backgroundColor = .black
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player { vc.player = player }
    }
}

// MARK: - Trips list

struct TripsView: View {
    @EnvironmentObject var trips: TripStore
    @EnvironmentObject var store: ClipStore
    @EnvironmentObject var ent: Entitlements
    @EnvironmentObject var settings: AppSettings

    /// Free users see the last 7 days. Older trips stay on disk and come back with Pro.
    private var visible: [Trip] {
        ent.isPro ? trips.trips : trips.trips.filter { $0.start >= Date().addingTimeInterval(-7 * 86_400) }
    }
    private var hiddenCount: Int { trips.trips.count - visible.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if visible.isEmpty && hiddenCount == 0 {
                        ContentUnavailableView("No trips yet", systemImage: "map",
                            description: Text("Every drive you record shows up here on a map. Drag along it to see the video from that moment."))
                    }
                    ForEach(visible) { trip in
                        NavigationLink(value: trip.id) { TripCard(trip: trip, videoCount: videoCount(trip)) }
                            .buttonStyle(PressScale())
                            .contextMenu {
                                Button(role: .destructive) { trips.delete(trip) } label: {
                                    Label("Delete trip (keeps videos)", systemImage: "trash")
                                }
                            }
                    }
                    if hiddenCount > 0 { unlockHistory }
                }
                .padding(16)
            }
            .background(DashyColor.background.ignoresSafeArea())
            .navigationTitle("Trips")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { StatsView() } label: { Image(systemName: "chart.bar") }
                        .accessibilityLabel("Driving stats")
                }
            }
            .navigationDestination(for: String.self) { id in
                if let t = trips.trips.first(where: { $0.id == id }) { TripDetailView(trip: t) }
            }
            .refreshable { trips.reload() }
        }
        .tabBarMinimizeIfAvailable()
    }

    private func videoCount(_ t: Trip) -> Int { store.clips.filter { $0.meta.drive == t.id }.count }

    /// Plain grouped row: lock, title, count. The one call to action here is the paywall it opens.
    private var unlockHistory: some View {
        Button { ent.present(.stats) } label: {
            HStack(spacing: 12) {
                Image(systemName: "lock").foregroundStyle(DashyColor.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Unlock full history").font(.headline).foregroundStyle(DashyColor.label)
                    Text("\(hiddenCount) older trip\(hiddenCount == 1 ? "" : "s") kept on this iPhone")
                        .font(.footnote).foregroundStyle(DashyColor.secondary)
                }
                Spacer()
                Text("Pro").font(.footnote).foregroundStyle(DashyColor.secondary)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(DashyColor.tertiary)
            }
            .padding(16)
            .background(DashyColor.cell, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PressScale())
    }
}

/// Map, then text. No card around it.
struct TripCard: View {
    @EnvironmentObject private var settings: AppSettings
    let trip: Trip
    let videoCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Map(initialPosition: .automatic, interactionModes: []) {
                TripRoute(trip: trip)
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .allowsHitTesting(false)

            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.day.string(from: trip.start).capitalized).font(.title3.weight(.semibold)).foregroundStyle(DashyColor.label)
                Spacer()
                Text("\(Fmt.time.string(from: trip.start)) to \(Fmt.time.string(from: trip.end))")
                    .font(.footnote).foregroundStyle(DashyColor.secondary)
            }
            Text([Units.distanceText(trip.distanceKm), Fmt.elapsed(trip.duration), "top " + Units.text(trip.maxKmh),
                  videoCount == 0 ? "no video" : "\(videoCount) min video"].joined(separator: ", "))
                .font(.footnote).foregroundStyle(DashyColor.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Route drawn chalk, amber where you were over the limit.
struct TripRoute: MapContent {
    let trip: Trip
    var body: some MapContent {
        ForEach(runs(), id: \.id) { run in
            MapPolyline(coordinates: run.coords)
                .stroke(run.speeding ? DashyColor.caution : DashyColor.label, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
        if let first = trip.points.first {
            Annotation("", coordinate: first.coordinate) {
                Circle().fill(DashyColor.label).frame(width: 12, height: 12).overlay(Circle().stroke(DashyColor.background, lineWidth: 3))
            }
        }
        if let last = trip.points.last {
            Annotation("", coordinate: last.coordinate) {
                Circle().fill(DashyColor.record).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2))
            }
        }
    }

    struct Run { let id: Int; let speeding: Bool; let coords: [CLLocationCoordinate2D] }

    private func runs() -> [Run] {
        var out: [Run] = []
        var current: [CLLocationCoordinate2D] = []
        var flag = trip.points.first?.speeding ?? false
        for p in trip.points {
            if p.speeding != flag, !current.isEmpty {
                current.append(p.coordinate)               // keep the line continuous
                out.append(Run(id: out.count, speeding: flag, coords: current))
                current = [p.coordinate]
                flag = p.speeding
            } else {
                current.append(p.coordinate)
            }
        }
        if current.count > 1 { out.append(Run(id: out.count, speeding: flag, coords: current)) }
        return out
    }
}

// MARK: - Trip playback model

final class TripPlayback: ObservableObject {
    let player = AVPlayer()
    @Published var time: Date
    @Published private(set) var currentClipID: String?
    @Published var variant: Clip.Variant = .mix { didSet { if oldValue != variant { reloadCurrent() } } }
    var scrubbing = false
    var clips: [Clip] = []          // this trip's clips, oldest first

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init(start: Date) {
        time = start
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                                                      queue: .main) { [weak self] t in self?.tick(t) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil,
                                                             queue: .main) { [weak self] n in self?.ended(n) }
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    var currentClip: Clip? { clips.first { $0.id == currentClipID } }

    func clip(at date: Date) -> Clip? {
        clips.first { date >= $0.meta.start.addingTimeInterval(-0.5) && date < $0.end.addingTimeInterval(0.5) }
    }

    /// Moves the playhead to a moment of the trip (loads the right clip and seeks inside it).
    func seek(to date: Date) {
        time = date
        guard let c = clip(at: date) else {
            if currentClipID != nil { player.replaceCurrentItem(with: nil); currentClipID = nil }
            return
        }
        if c.id != currentClipID { load(c) }
        let offset = max(0, date.timeIntervalSince(c.meta.start))
        let tol = CMTime(seconds: scrubbing ? 0.4 : 0.05, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: offset, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
    }

    private func load(_ c: Clip) {
        let allowed: Clip.Variant = (variant.requiresPro && !Entitlements.isProNow) ? .back : variant
        let v = c.has(allowed) ? allowed : (c.variants.first(where: { !$0.requiresPro || Entitlements.isProNow }) ?? .back)
        player.replaceCurrentItem(with: AVPlayerItem(url: c.url(v)))
        currentClipID = c.id
    }

    private func reloadCurrent() {
        guard let c = currentClip else { return }
        let wasPlaying = player.timeControlStatus == .playing
        load(c)
        seek(to: time)
        if wasPlaying { player.play() }
    }

    private func tick(_ t: CMTime) {
        guard !scrubbing, let c = currentClip, player.timeControlStatus == .playing else { return }
        time = c.meta.start.addingTimeInterval(t.seconds)
    }

    /// Keeps playing into the next minute of the same trip.
    private func ended(_ n: Notification) {
        guard (n.object as? AVPlayerItem) === player.currentItem, let c = currentClip,
              let i = clips.firstIndex(where: { $0.id == c.id }), i + 1 < clips.count else { return }
        let next = clips[i + 1]
        load(next)
        time = next.meta.start
        player.play()
    }
}

// MARK: - Trip detail: map + scrubber + synced video

struct TripDetailView: View {
    let trip: Trip
    @EnvironmentObject var store: ClipStore
    @EnvironmentObject var ent: Entitlements
    @EnvironmentObject var settings: AppSettings
    @StateObject private var playback: TripPlayback
    @State private var camera: MapCameraPosition = .automatic
    @State private var report: ReportFile?
    @State private var buildingReport = false

    init(trip: Trip) {
        self.trip = trip
        _playback = StateObject(wrappedValue: TripPlayback(start: trip.start))
    }

    private var tripClips: [Clip] {
        store.clips.filter { $0.meta.drive == trip.id }.sorted { $0.meta.start < $1.meta.start }
    }
    private var point: TrackPoint? { trip.point(at: playback.time) }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            Group {
                if landscape {
                    HStack(spacing: 14) {
                        mapView
                        VStack(spacing: 12) { videoView; scrubber; Spacer(minLength: 0) }
                            .frame(width: geo.size.width * 0.45)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 16) {
                            mapView.frame(height: geo.size.height * 0.38)
                            videoView
                            scrubber
                            variantPicker
                            summary
                        }
                        .padding(16)
                    }
                }
            }
            .padding(landscape ? 10 : 0)
        }
        .background(DashyColor.background.ignoresSafeArea())
        .navigationTitle(Fmt.day.string(from: trip.start).capitalized)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            playback.clips = tripClips
            playback.seek(to: trip.start)
            ReviewPrompt.shared.moment(.openedTrip)
        }
        .onChange(of: store.clips) { _, _ in playback.clips = tripClips }
        .onDisappear { playback.player.pause() }
        .sheet(item: $report) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
    }

    private func makeReport() {
        ent.require(.incidentReport) {
            playback.player.pause()
            buildingReport = true
            let moment = playback.time
            Task {
                let url = await IncidentReport.create(moment: moment, clip: playback.clip(at: moment), trip: trip, store: store)
                buildingReport = false
                if let url { report = ReportFile(url: url) }
            }
        }
    }

    // MARK: Map

    private var mapView: some View {
        MapReader { proxy in
            Map(position: $camera) {
                TripRoute(trip: trip)
                if let p = point {
                    Annotation("", coordinate: p.coordinate) {
                        Circle().fill(Theme.blue).frame(width: 16, height: 16)
                            .overlay(Circle().stroke(.white, lineWidth: 3))
                    }
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .onTapGesture { location in
                // Tap anywhere on the route to jump there
                guard let c = proxy.convert(location, from: .local), let p = trip.nearest(to: c) else { return }
                playback.scrubbing = false
                playback.seek(to: p.t)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(alignment: .topLeading) { liveBadge.padding(10) }
    }

    /// Time, speed and limit over the map. Glass: it floats over moving content.
    private var liveBadge: some View {
        HStack(spacing: 10) {
            Text(Fmt.clock.string(from: playback.time)).font(.subheadline.weight(.semibold)).monospacedDigit()
            if let p = point {
                Text(Units.text(p.kmh)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(p.speeding ? DashyColor.caution : DashyColor.label)
                if let l = p.limit { SpeedLimitSign(limit: Units.speed(Double(l)), size: 28) }
            }
        }
        .foregroundStyle(DashyColor.label)
        .padding(.horizontal, 12).frame(minHeight: 40)
        .dashyGlass(in: Capsule(), darkness: 0.4)
    }

    // MARK: Video

    private var videoView: some View {
        ZStack {
            if playback.currentClipID != nil {
                PlayerControllerView(player: playback.player)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "video.slash").font(.title2).foregroundStyle(DashyColor.tertiary)
                    Text("No video for this moment").font(.headline)
                    Text("The loop has recorded over it. Save clips to keep them.")
                        .font(.footnote).foregroundStyle(DashyColor.secondary).multilineTextAlignment(.center)
                }
                .padding()
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .background(DashyColor.cell)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: Scrubber

    private var scrubber: some View {
        let total = max(trip.duration, 1)
        let value = Binding<Double>(
            get: { min(max(playback.time.timeIntervalSince(trip.start), 0), total) },
            set: { playback.seek(to: trip.start.addingTimeInterval($0)) })
        return VStack(spacing: 8) {
            Slider(value: value, in: 0...total, onEditingChanged: { editing in
                playback.scrubbing = editing
                if editing { playback.player.pause() }
            })
            .tint(DashyColor.label)
            HStack {
                Text(Fmt.clock.string(from: trip.start))
                Spacer()
                Button {
                    if playback.player.timeControlStatus == .playing { playback.player.pause() }
                    else { playback.player.play() }
                } label: {
                    Image(systemName: "playpause").font(.system(size: 18)).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).foregroundStyle(DashyColor.label)
                .accessibilityLabel("Play or pause")
                Button(action: makeReport) {
                    HStack(spacing: 6) {
                        if buildingReport { ProgressView().controlSize(.mini) } else { Image(systemName: "doc.richtext") }
                        Text(ent.isPro ? "Report" : "Report, Pro").lineLimit(1).fixedSize()
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(DashyColor.raised, in: Capsule())
                }
                .buttonStyle(.plain).foregroundStyle(DashyColor.label).disabled(buildingReport)
                .accessibilityLabel("Create incident report at this moment")
                Spacer()
                Text(Fmt.clock.string(from: trip.end))
            }
            .font(.footnote).foregroundStyle(DashyColor.secondary).monospacedDigit()
        }
    }

    private var variantPicker: some View {
        PillPicker(options: Clip.Variant.allCases,
                   selection: Binding(get: { playback.variant }, set: { v in
                       if v.requiresPro && !ent.isPro { ent.present(.cabinCamera) } else { playback.variant = v } }),
                   label: { $0.title }, icon: { $0.requiresPro && !ent.isPro ? "lock.fill" : nil })
    }

    private var summary: some View {
        HStack(alignment: .top, spacing: 0) {
            stat("Distance", Units.distanceText(trip.distanceKm))
            stat("Time", Fmt.elapsed(trip.duration))
            stat("Top speed", Units.text(trip.maxKmh))
            stat("Speeding", "\(Int(Double(trip.points.filter(\.speeding).count) / Double(max(trip.points.count, 1)) * 100))%")
        }
    }

    private func stat(_ t: String, _ v: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(t).font(.caption).foregroundStyle(DashyColor.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
