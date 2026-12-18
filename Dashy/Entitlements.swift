import SwiftUI
import StoreKit

/// Dashy Pro purchase state (StoreKit 2).
@MainActor
final class Entitlements: ObservableObject {
    static let shared = Entitlements()

    static let groupID = "22665520"
    enum ProductID {
        static let monthly = "app.marcobarbosa.dashy.pro.monthly"
        static let yearly = "app.marcobarbosa.dashy.pro.yearly"
        static let lifetime = "app.marcobarbosa.dashy.pro.lifetime"
        static let all = [yearly, monthly, lifetime]
    }
    // Hosted on Vercel (project dashy-site, source in Dashy/Website). Swap for a custom domain later if wanted.
    static let termsURL = URL(string: "https://dashy-dashcam.vercel.app/terms")!
    static let privacyURL = URL(string: "https://dashy-dashcam.vercel.app/privacy")!

    @Published private(set) var isPro = UserDefaults.standard.bool(forKey: "lastKnownPro")
    @Published private(set) var products: [Product] = []
    @Published private(set) var loadFailed = false
    @Published var purchaseError: String?
    @Published private(set) var working = false

    /// Paywall presentation (a single sheet in RootView).
    @Published var showPaywall = false
    @Published private(set) var highlighted: ProFeature?

    /// Thread-safe snapshot for the capture engine and background queues.
    nonisolated private static let proLock = NSLock()
    nonisolated(unsafe) private static var proFlag = false
    nonisolated static var isProNow: Bool { proLock.lock(); defer { proLock.unlock() }; return proFlag }
    nonisolated private static func setProNow(_ v: Bool) { proLock.lock(); proFlag = v; proLock.unlock() }

    private var storeIsPro = false
    /// False until the first StoreKit answer. Until then the last known state stays in force (a Shortcut-started
    /// recording must not see Pro flip off and back on).
    private var storeResolved = false
    private var updatesTask: Task<Void, Never>?

    private init() {
        // Start from the last known state so a launch from Shortcuts records as Pro straight away,
        // then confirm with StoreKit (currentEntitlements works offline) before loading prices.
        Self.setProNow(UserDefaults.standard.bool(forKey: "lastKnownPro"))
        applyOverride()
        updatesTask = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let t) = result { await t.finish() }
                await self?.refresh()
            }
        }
        Task { await refresh(); await loadProducts() }
    }

    // MARK: Gate

    /// Runs `action` if Pro is active, otherwise shows the paywall with `feature` highlighted.
    func require(_ feature: ProFeature, _ action: () -> Void) {
        if isPro { action() } else { present(feature) }
    }

    func present(_ feature: ProFeature? = nil) {
        purchaseError = nil
        highlighted = feature
        showPaywall = true
    }

    // MARK: Store

    var lifetime: Product? { products.first { $0.id == ProductID.lifetime } }

    func loadProducts() async {
        do {
            let p = try await Product.products(for: ProductID.all)
            products = p.sorted { (ProductID.all.firstIndex(of: $0.id) ?? 9) < (ProductID.all.firstIndex(of: $1.id) ?? 9) }
            loadFailed = p.isEmpty
        } catch {
            loadFailed = true
        }
    }

    func refresh() async {
        var pro = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let t) = result, t.revocationDate == nil else { continue }
            if ProductID.all.contains(t.productID) { pro = true }
        }
        storeIsPro = pro
        storeResolved = true
        applyOverride()
    }

    func purchase(_ product: Product) async {
        working = true; defer { working = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                if case .verified(let t) = result { await t.finish() }
                else { purchaseError = "The purchase could not be verified." }
                await refresh()
                if isPro { showPaywall = false }
            case .pending, .userCancelled: break
            @unknown default: break
            }
        } catch {
            purchaseError = error.localizedDescription
        }
    }

    func restore() async {
        working = true; defer { working = false }
        do { try await AppStore.sync() } catch { purchaseError = error.localizedDescription }
        await refresh()
        if !isPro && purchaseError == nil { purchaseError = "No previous purchase found for this Apple ID." }
    }

    private func applyOverride() {
        #if DEBUG
        let a = ProcessInfo.processInfo.arguments
        if a.contains("-forcePro") { isPro = true; Self.setProNow(true); return }
        if a.contains("-forceFree") { isPro = false; Self.setProNow(false); return }
        #endif
        guard storeResolved else { return }
        isPro = storeIsPro
        Self.setProNow(storeIsPro)
        UserDefaults.standard.set(storeIsPro, forKey: "lastKnownPro")
        objectWillChangeSettings()
    }

    /// Settings with Pro-gated values (loop length, quality...) re-publish when Pro changes.
    private func objectWillChangeSettings() { AppSettings.shared.objectWillChange.send() }
}
