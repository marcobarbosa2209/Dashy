import SwiftUI
import StoreKit

struct PaywallView: View {
    @EnvironmentObject var ent: Entitlements
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            DashyColor.background.ignoresSafeArea()
            if ent.loadFailed {
                ScrollView { header }
                    .safeAreaInset(edge: .bottom, spacing: 0) { footer }
            } else {
                SubscriptionStoreView(groupID: Entitlements.groupID) { header }
                    .subscriptionStoreControlStyle(.picker)
                    .subscriptionStoreButtonLabel(.multiline)
                    .subscriptionStorePickerItemBackground(DashyColor.raised)
                    .storeButton(.hidden, for: .restorePurchases)
                    .storeButton(.hidden, for: .policies)
                    .storeButton(.hidden, for: .cancellation)
                    .tint(DashyColor.record)
                    .backgroundStyle(DashyColor.background)
                    .safeAreaInset(edge: .bottom, spacing: 0) { footer }
                    .onInAppPurchaseCompletion { _, _ in await ent.refresh(); if ent.isPro { dismiss() } }
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .foregroundStyle(DashyColor.secondary)
            .padding(.top, 8).padding(.trailing, 8)
            .zIndex(10)
            .accessibilityLabel("Close")
        }
        .preferredColorScheme(.dark)
        .alert("Dashy Pro", isPresented: Binding(get: { ent.purchaseError != nil }, set: { if !$0 { ent.purchaseError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(ent.purchaseError ?? "") }
    }

    private var header: some View {
        VStack(spacing: 8) {
            AppMark().frame(width: 64, height: 64).padding(.top, 40)
            Text("Dashy Pro").font(.title.bold()).foregroundStyle(DashyColor.label)
            Text("Try free for 7 days on the yearly plan. Cancel anytime.")
                .font(.subheadline).foregroundStyle(DashyColor.secondary).multilineTextAlignment(.center)
            VStack(spacing: 4) {
                ForEach(ProFeature.allCases) { f in row(f) }
            }
            .padding(.top, 16)
            if ent.loadFailed {
                Text("Prices can't be loaded right now. Check your connection and try again.")
                    .font(.footnote).foregroundStyle(DashyColor.secondary).multilineTextAlignment(.center)
                    .padding(.top, 16)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
    }

    private func row(_ f: ProFeature) -> some View {
        let on = ent.highlighted == f
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: f.icon).font(.body).foregroundStyle(DashyColor.secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.title).font(.headline).foregroundStyle(DashyColor.label)
                Text(f.detail).font(.footnote).foregroundStyle(DashyColor.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(on ? DashyColor.raised : .clear, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let life = ent.lifetime {
                Button { Task { await ent.purchase(life) } } label: {
                    Text("Lifetime \(life.displayPrice), pay once")
                }
                .buttonStyle(DashyButtonStyle(kind: .secondary)).disabled(ent.working)
            } else if ent.loadFailed {
                Button("Retry") { Task { await ent.loadProducts() } }
                    .buttonStyle(DashyButtonStyle(kind: .neutral))
            }
            HStack(spacing: 20) {
                Button("Restore purchases") { Task { await ent.restore() } }
                Link("Terms of Use", destination: Entitlements.termsURL)
                Link("Privacy Policy", destination: Entitlements.privacyURL)
            }
            .font(.footnote).foregroundStyle(DashyColor.secondary)
        }
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)
        .background(DashyColor.background)
    }
}

/// App mark: two road edges meeting at a red dot, on an asphalt tile. Flat shapes only.
struct AppMark: View {
    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: s * 0.225, style: .continuous).fill(DashyColor.cell)
                Path { p in
                    p.move(to: CGPoint(x: s * 0.22, y: s * 0.82)); p.addLine(to: CGPoint(x: s * 0.46, y: s * 0.38))
                    p.move(to: CGPoint(x: s * 0.78, y: s * 0.82)); p.addLine(to: CGPoint(x: s * 0.54, y: s * 0.38))
                }
                .stroke(DashyColor.label, style: StrokeStyle(lineWidth: s * 0.05, lineCap: .round))
                Circle().fill(DashyColor.record).frame(width: s * 0.13, height: s * 0.13)
                    .position(x: s * 0.5, y: s * 0.28)
            }
            .frame(width: s, height: s)
        }
        .accessibilityHidden(true)
    }
}
