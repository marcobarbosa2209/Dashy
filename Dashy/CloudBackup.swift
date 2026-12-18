import SwiftUI
import CloudKit
import Network

/// Backs up saved clips to the user's private iCloud (CloudKit). Pro feature.
/// One record per saved clip: meta JSON, thumbnail and the mix/back/front videos as assets.
@MainActor
final class CloudBackup: ObservableObject {
    static let shared = CloudBackup()
    static let containerID = "iCloud.app.marcobarbosa.dashy"
    private static let recordType = "SavedClip"

    @Published private(set) var status = "Off"
    @Published private(set) var progress: Double?
    @Published private(set) var lastBackup: Date?
    @Published private(set) var remote: [RemoteClip] = []
    @Published private(set) var loadingRemote = false
    @Published var restoreMessage: String?

    struct RemoteClip: Identifiable {
        let id: String
        let meta: ClipMeta
        let thumb: URL?
        var alreadyLocal = false
    }

    private let defaults = UserDefaults.standard
    private let monitor = NWPathMonitor()
    private var onWiFi = true
    private var running = false
    private var debounce: Task<Void, Never>?
    private var uploaded: Set<String> {
        get { Set(defaults.stringArray(forKey: "cloudBacked") ?? []) }
        set { defaults.set(Array(newValue), forKey: "cloudBacked") }
    }
    private lazy var container: CKContainer = CKContainer(identifier: Self.containerID)
    private var db: CKDatabase { container.privateCloudDatabase }

    private init() {
        lastBackup = defaults.object(forKey: "cloudLastBackup") as? Date
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = !path.isExpensive && path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let changed = self.onWiFi != wifi
                self.onWiFi = wifi
                if changed && wifi { self.scheduleBackup() }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        refreshStatus()
    }

    /// Optimistic until `checkAccount()` says otherwise. Uses CKContainer.accountStatus, the reliable check for CloudKit-only apps.
    @Published private(set) var accountOK = true

    func checkAccount() async {
        guard enabled || loadingRemote else { return }
        let s = try? await container.accountStatus()
        accountOK = (s == .available)
    }

    var enabled: Bool { AppSettings.shared.iCloudBackup && Entitlements.isProNow }

    func refreshStatus() {
        guard AppSettings.shared.iCloudBackup else { status = "Off"; return }
        guard Entitlements.isProNow else { status = "Requires Dashy Pro"; return }
        guard accountOK else { status = "Sign in to iCloud in the Settings app"; return }
        if running { return }
        if let lastBackup {
            status = "Last backup " + lastBackup.formatted(date: .abbreviated, time: .shortened)
        } else {
            status = "Waiting for the first backup"
        }
    }

    /// Debounced trigger: call when saved clips change, the toggle flips, or the app comes to the foreground.
    func scheduleBackup() {
        guard enabled else { refreshStatus(); return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.backupPending()
        }
    }

    func backupPending() async {
        guard enabled, !running else { return }
        await checkAccount()
        guard accountOK else { refreshStatus(); return }
        if AppSettings.shared.iCloudWifiOnly && !onWiFi { status = "Waiting for Wi-Fi"; return }
        let pending = ClipStore.shared.clips.filter { $0.meta.saved && !uploaded.contains($0.id) }
        guard !pending.isEmpty else { refreshStatus(); return }
        running = true
        defer { running = false; progress = nil; refreshStatus() }
        var done = 0
        for clip in pending {
            guard enabled else { return }
            if AppSettings.shared.iCloudWifiOnly && !onWiFi { status = "Waiting for Wi-Fi"; return }
            status = "Backing up \(done + 1) of \(pending.count)"
            do {
                try await upload(clip)
                uploaded.insert(clip.id)
                done += 1
                lastBackup = Date(); defaults.set(lastBackup, forKey: "cloudLastBackup")
            } catch {
                status = Self.describe(error)
                return
            }
        }
    }

    private func upload(_ clip: Clip) async throws {
        let rec = CKRecord(recordType: Self.recordType, recordID: CKRecord.ID(recordName: clip.id))
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        rec["meta"] = String(data: try enc.encode(clip.meta), encoding: .utf8)
        if FileManager.default.fileExists(atPath: clip.thumbURL.path) { rec["thumb"] = CKAsset(fileURL: clip.thumbURL) }
        for v in clip.variants { rec[v.rawValue] = CKAsset(fileURL: clip.url(v)) }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let op = CKModifyRecordsOperation(recordsToSave: [rec], recordIDsToDelete: nil)
            op.savePolicy = .allKeys
            op.isAtomic = true
            op.configuration.isLongLived = true
            op.perRecordProgressBlock = { [weak self] _, p in Task { @MainActor in self?.progress = p } }
            op.modifyRecordsResultBlock = { result in
                switch result { case .success: cont.resume(); case .failure(let e): cont.resume(throwing: e) }
            }
            db.add(op)
        }
    }

    // MARK: Restore

    func loadRemote() async {
        loadingRemote = true; restoreMessage = nil
        await checkAccount()
        guard accountOK else { restoreMessage = "Sign in to iCloud in the Settings app."; loadingRemote = false; return }
        defer { loadingRemote = false }
        do {
            let q = CKQuery(recordType: Self.recordType, predicate: NSPredicate(value: true))
            let (results, _) = try await db.records(matching: q, desiredKeys: ["meta", "thumb"], resultsLimit: 100)
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            let local = Set(ClipStore.shared.clips.map(\.id))
            remote = results.compactMap { (_, r) -> RemoteClip? in
                guard case .success(let rec) = r, let s = rec["meta"] as? String,
                      let meta = try? dec.decode(ClipMeta.self, from: Data(s.utf8)) else { return nil }
                return RemoteClip(id: rec.recordID.recordName, meta: meta, thumb: (rec["thumb"] as? CKAsset)?.fileURL,
                                  alreadyLocal: local.contains(rec.recordID.recordName))
            }.sorted { $0.meta.start > $1.meta.start }
            if remote.isEmpty { restoreMessage = "No backed-up clips yet." }
        } catch {
            restoreMessage = Self.describe(error)
        }
    }

    func restore(_ item: RemoteClip) async {
        do {
            let rec = try await db.record(for: CKRecord.ID(recordName: item.id))
            let store = ClipStore.shared
            let folder = store.newFolder(id: item.id)
            for key in ["mix", "back", "front", "thumb"] {
                guard let src = (rec[key] as? CKAsset)?.fileURL else { continue }
                let dst = folder.appendingPathComponent(key == "thumb" ? "thumb.jpg" : "\(key).mov")
                try? FileManager.default.removeItem(at: dst)
                try FileManager.default.copyItem(at: src, to: dst)
            }
            var meta = item.meta; meta.saved = true
            store.writeMeta(meta, in: folder)
            store.reload()
            uploaded.insert(item.id)
            if let i = remote.firstIndex(where: { $0.id == item.id }) { remote[i].alreadyLocal = true }
        } catch {
            restoreMessage = Self.describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        guard let e = error as? CKError else { return "iCloud error: \(error.localizedDescription)" }
        switch e.code {
        case .notAuthenticated: return "Sign in to iCloud in the Settings app"
        case .quotaExceeded: return "iCloud storage is full"
        case .networkUnavailable, .networkFailure: return "No connection. Will retry."
        case .permissionFailure: return "iCloud access is turned off for Dashy"
        case .serviceUnavailable, .requestRateLimited, .zoneBusy: return "iCloud is busy. Will retry."
        default: return "iCloud error: \(e.localizedDescription)"
        }
    }
}

// MARK: - Restore sheet

struct CloudRestoreView: View {
    @StateObject private var cloud = CloudBackup.shared
    @Environment(\.dismiss) private var dismiss
    @State private var busy: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                if cloud.loadingRemote { HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear) }
                if let m = cloud.restoreMessage {
                    Text(m).font(.subheadline).foregroundStyle(DashyColor.secondary).listRowBackground(Color.clear)
                }
                ForEach(cloud.remote) { item in row(item).listRowBackground(DashyColor.cell) }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DashyColor.background)
            .navigationTitle("Restore from iCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .task { await cloud.loadRemote() }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
    }

    private func row(_ item: CloudBackup.RemoteClip) -> some View {
        HStack(spacing: 12) {
            Group {
                if let t = item.thumb, let img = UIImage(contentsOfFile: t.path) { Image(uiImage: img).resizable().scaledToFill() }
                else { DashyColor.raised.overlay(Image(systemName: "video").foregroundStyle(DashyColor.tertiary)) }
            }
            .frame(width: 84, height: 56).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.meta.start.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                Text(Fmt.duration(item.meta.duration) + (item.meta.maxKmh.map { ", " + Units.text($0) } ?? ""))
                    .font(.footnote).foregroundStyle(DashyColor.secondary)
            }
            Spacer()
            if item.alreadyLocal {
                Label("On this iPhone", systemImage: "checkmark").font(.footnote).foregroundStyle(DashyColor.secondary)
            } else if busy.contains(item.id) {
                ProgressView()
            } else {
                Button("Restore") {
                    busy.insert(item.id)
                    Task { await cloud.restore(item); busy.remove(item.id) }
                }
                .buttonStyle(.bordered).tint(DashyColor.label)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
