import XCTest
import StoreKit
import StoreKitTest
@testable import Dashy

/// Loads Dashy.storekit and checks the products, the free trial, the group ID and a purchase.
@MainActor
final class StoreKitConfigTests: XCTestCase {
    /// The test session needs a moment after reset; wait until StoreKit can see the products.
    private func session() async throws -> SKTestSession {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Dashy", withExtension: "storekit"), "Dashy.storekit missing from the test bundle")
        let s = try SKTestSession(contentsOf: url)
        s.resetToDefaultState()
        s.disableDialogs = true
        s.clearTransactions()
        for _ in 0..<50 {
            if (try? await Product.products(for: Entitlements.ProductID.all))?.count == 3 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        return s
    }

    func testProductsTrialAndGroup() async throws {
        _ = try await session()
        let products = try await Product.products(for: Entitlements.ProductID.all)
        XCTAssertEqual(Set(products.map(\.id)), Set(Entitlements.ProductID.all))
        let yearly = try XCTUnwrap(products.first { $0.id == Entitlements.ProductID.yearly })
        let monthly = try XCTUnwrap(products.first { $0.id == Entitlements.ProductID.monthly })
        let lifetime = try XCTUnwrap(products.first { $0.id == Entitlements.ProductID.lifetime })
        XCTAssertEqual(yearly.price, Decimal(string: "19.99"))
        XCTAssertEqual(monthly.price, Decimal(string: "2.99"))
        XCTAssertEqual(lifetime.price, Decimal(string: "39.99"))
        XCTAssertEqual(lifetime.type, .nonConsumable)
        let offer = try XCTUnwrap(yearly.subscription?.introductoryOffer)
        XCTAssertEqual(offer.paymentMode, .freeTrial)
        XCTAssertEqual(offer.period.unit, .week)
        XCTAssertEqual(offer.period.value, 1)
        XCTAssertEqual(yearly.subscription?.subscriptionGroupID, Entitlements.groupID)
        XCTAssertEqual(monthly.subscription?.subscriptionGroupID, Entitlements.groupID)
    }

    func testPurchaseUnlocksPro() async throws {
        let s = try await session()
        try await s.buyProduct(productIdentifier: Entitlements.ProductID.yearly)
        await Entitlements.shared.refresh()
        XCTAssertTrue(Entitlements.shared.isPro, "yearly purchase should unlock Pro")
        s.clearTransactions()
        await Entitlements.shared.refresh()
        XCTAssertFalse(Entitlements.shared.isPro, "clearing transactions should lock Pro again")
    }

    func testLifetimeUnlocksPro() async throws {
        let s = try await session()
        try await s.buyProduct(productIdentifier: Entitlements.ProductID.lifetime)
        await Entitlements.shared.refresh()
        XCTAssertTrue(Entitlements.shared.isPro)
        s.clearTransactions()
    }
}
