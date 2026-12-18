import XCTest
@testable import Dashy

final class ReviewPromptTests: XCTestCase {
    final class FakeStore: ReviewPromptStore {
        var firstLaunch: Date?; var completedSessions = 0; var lastRequest: Date?; var lastRequestVersion: String?
    }
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func day(_ n: Double) -> Date { t0.addingTimeInterval(n * 86_400) }
    func input(_ now: Date, v: String = "1.0.2", rec: Bool = false, speed: Double? = nil) -> ReviewEligibility.Input {
        .init(now: now, appVersion: v, isRecording: rec, speedKmh: speed)
    }
    func ready() -> FakeStore { let s = FakeStore(); s.firstLaunch = t0; s.completedSessions = 3; return s }

    func testEligibleWhenAllMet() { XCTAssertTrue(ReviewEligibility.isEligible(ready(), input(day(3)))) }
    func testNeedsThreeSessions() {
        let s = ready(); s.completedSessions = 2
        XCTAssertFalse(ReviewEligibility.isEligible(s, input(day(10))))
        s.completedSessions = 3
        XCTAssertTrue(ReviewEligibility.isEligible(s, input(day(10))))
    }
    func testNeedsThreeDays() {
        XCTAssertFalse(ReviewEligibility.isEligible(ready(), input(day(2.9))))
        XCTAssertTrue(ReviewEligibility.isEligible(ready(), input(day(3))))
    }
    func testNoFirstLaunchNotEligible() {
        let s = ready(); s.firstLaunch = nil
        XCTAssertFalse(ReviewEligibility.isEligible(s, input(day(30))))
    }
    func testSixtyDaysSinceLastRequest() {
        let s = ready(); s.lastRequest = day(10); s.lastRequestVersion = "1.0.1"
        XCTAssertFalse(ReviewEligibility.isEligible(s, input(day(69.9))))
        XCTAssertTrue(ReviewEligibility.isEligible(s, input(day(70))))
    }
    func testOncePerVersion() {
        let s = ready(); s.lastRequest = day(10); s.lastRequestVersion = "1.0.2"
        XCTAssertFalse(ReviewEligibility.isEligible(s, input(day(200), v: "1.0.2")))
        XCTAssertTrue(ReviewEligibility.isEligible(s, input(day(200), v: "1.0.3")))
    }
    func testNeverWhileRecording() {
        XCTAssertFalse(ReviewEligibility.isEligible(ready(), input(day(30), rec: true)))
    }
    func testNeverWhileMoving() {
        XCTAssertFalse(ReviewEligibility.isEligible(ready(), input(day(30), speed: 12)))
        XCTAssertTrue(ReviewEligibility.isEligible(ready(), input(day(30), speed: 0)))
        XCTAssertTrue(ReviewEligibility.isEligible(ready(), input(day(30), speed: nil)))
    }
}
