import XCTest

/// Launches Dashy under the scheme's StoreKit configuration and saves the real paywall screenshots.
final class PaywallScreenshotTests: XCTestCase {
    func testCapturePaywall() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiPaywall", "-forceFree"]
        app.launch()
        sleep(6)   // let StoreKit load the prices
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/dashy_paywall_live.png"))
        app.swipeUp()
        sleep(1)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/dashy_paywall_live_scrolled.png"))
        XCTAssertTrue(app.staticTexts["Dashy Pro"].exists)
    }
}
