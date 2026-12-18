import XCTest
import CoreLocation
@testable import Dashy

/// Mocked HTTP layer: no network. Fixes are generated along a straight line at a given heading.
final class HereSpeedLimitTests: XCTestCase {
    final class Mock {
        var requests: [URLRequest] = []
        var response: (Data, Int) = (Data(), 200)
        /// Answers used in order before falling back to `response`.
        var queue: [(Data, Int)] = []
        var failure: Error?
        var transport: HereSpeedLimit.Transport {
            { [unowned self] req, done in
                self.requests.append(req)
                if let e = self.failure { done(.failure(e)) }
                else if !self.queue.isEmpty { done(.success(self.queue.removeFirst())) }
                else { done(.success(self.response)) }
            }
        }
        func body(_ segs: [(Int, Int, Int)]) { response = Self.json(segs) }
        func enqueue(_ segs: [(Int, Int, Int)]) { queue.append(Self.json(segs)) }
        static func json(_ segs: [(Int, Int, Int)]) -> (Data, Int) {
            let a = segs.map { "{\"from\":\($0.0),\"to\":\($0.1),\"kmh\":\($0.2)}" }.joined(separator: ",")
            return (Data("{\"ahead\":[\(a)],\"source\":\"here\"}".utf8), 200)
        }
    }
    struct Boom: Error {}

    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let mock = Mock()
    var here: HereSpeedLimit!

    override func setUp() {
        clock = Date(timeIntervalSince1970: 1_800_000_000)
        here = HereSpeedLimit(transport: mock.transport, now: { [unowned self] in self.clock })
    }

    /// A fix `m` metres north of the origin, heading north at 72 km/h.
    func fix(_ m: Double, course: Double = 0, kmh: Double = 72) -> HereFix {
        HereFix(lat: 41.0 + m / 111_195, lon: -8.6, course: course, speedKmh: kmh)
    }
    /// Drive north from `from` to `to` metres in 10 m steps (1 step = 0.5 s at 72 km/h). Returns the limit after each step.
    @discardableResult
    func drive(_ from: Double, _ to: Double, enabled: Bool = true) -> [(Double, Int?)] {
        var out: [(Double, Int?)] = []
        var m = from
        while m <= to {
            out.append((m, here.update(fix(m), enabled: enabled)))
            clock.addTimeInterval(0.5); m += 10
        }
        return out
    }

    func testSwitchesExactlyAtSegmentBoundary() {
        mock.body([(0, 184, 30), (184, 1500, 50)])
        let r = drive(0, 400)
        XCTAssertEqual(mock.requests.count, 1)
        XCTAssertEqual(r.first?.1, 30)
        for (m, v) in r where m < 184 { XCTAssertEqual(v, 30, "at \(m) m") }
        for (m, v) in r where m >= 190 { XCTAssertEqual(v, 50, "at \(m) m") }   // odometer is accurate to the 10 m step
        // the very first fix at or past 184 m flips
        XCTAssertEqual(r.first { $0.0 >= 184 }?.1, 50)
    }

    func testRequestShape() {
        mock.body([(0, 1500, 120)])
        _ = here.update(HereFix(lat: 41.24, lon: -8.65, course: 330, speedKmh: 100), enabled: true)
        let u = mock.requests[0].url!.absoluteString
        XCTAssertTrue(u.hasPrefix("https://dashy-dashcam.com/api/speed?"))
        XCTAssertTrue(u.contains("lat=41.24000") && u.contains("lon=-8.65000") && u.contains("course=330"))
        XCTAssertEqual(mock.requests[0].value(forHTTPHeaderField: "x-dashy-token"), DashySpeedBackend.clientToken)
    }

    func testRequestsAgainWhenCoverageBelow400mButNotBefore() {
        mock.body([(0, 1000, 80)])
        drive(0, 590)                       // remaining coverage 1000-590 = 410 -> still enough
        XCTAssertEqual(mock.requests.count, 1)
        drive(600, 700)                     // remaining < 400, >= 150 m moved, >= 5 s elapsed
        XCTAssertEqual(mock.requests.count, 2)
    }

    func testRateLimitedToOncePer5sAnd150m() {
        mock.body([(0, 300, 50)])           // short list: always "needs more"
        drive(0, 140)
        XCTAssertEqual(mock.requests.count, 1, "less than 150 m since the last request")
        drive(150, 400)
        XCTAssertGreaterThanOrEqual(mock.requests.count, 2)
        let n = mock.requests.count
        XCTAssertLessThanOrEqual(n, 3, "at most one request per 150 m")
    }

    func testNoRequestWithoutValidCourseOrAtLowSpeed() {
        mock.body([(0, 1500, 50)])
        _ = here.update(HereFix(lat: 41, lon: -8.6, course: -1, speedKmh: 60), enabled: true)
        _ = here.update(HereFix(lat: 41, lon: -8.6, course: 90, speedKmh: 3), enabled: true)
        XCTAssertEqual(mock.requests.count, 0)
        XCTAssertNil(here.currentLimit())
    }

    func testTurnDropsCacheAndRerequests() {
        mock.body([(0, 1500, 50)])
        drive(0, 100)
        XCTAssertEqual(mock.requests.count, 1)
        XCTAssertEqual(here.currentLimit(), 50)
        mock.body([(0, 1500, 30)])
        clock.addTimeInterval(6)
        let v = here.update(HereFix(lat: 41.001, lon: -8.6, course: 80, speedKmh: 40), enabled: true)   // 80 deg turn
        XCTAssertEqual(mock.requests.count, 2)
        XCTAssertEqual(v, 30, "new cache replaces the old one")
    }

    func testSmallHeadingChangeKeepsCache() {
        mock.body([(0, 1500, 50)])
        drive(0, 100)
        _ = here.update(HereFix(lat: 41.001, lon: -8.6, course: 20, speedKmh: 72), enabled: true)
        XCTAssertEqual(mock.requests.count, 1)
        XCTAssertEqual(here.currentLimit(), 50)
    }

    func testTurnWithNoReplyShowsNothing() {
        mock.body([(0, 1500, 50)])
        drive(0, 100)
        mock.failure = Boom()
        clock.addTimeInterval(6)
        let v = here.update(HereFix(lat: 41.001, lon: -8.6, course: 120, speedKmh: 40), enabled: true)
        XCTAssertNil(v, "old road's limit must not survive a turn")
    }

    func testStaleCacheByAgeIsNotShownAndIsRefetched() {
        mock.body([(0, 1500, 50)])
        _ = here.update(fix(0), enabled: true)
        XCTAssertEqual(here.currentLimit(), 50)
        clock.addTimeInterval(61)
        XCTAssertNil(here.currentLimit(), "older than 60 s is never shown")
        mock.failure = Boom()
        XCTAssertNil(here.update(fix(1), enabled: true))   // standing still: odometer ~0, but 60 s passed
        XCTAssertEqual(mock.requests.count, 2)
    }

    func testStaleCacheByDistance() {
        mock.body([(0, 400, 50)])
        drive(0, 100)
        mock.failure = Boom()
        let r = drive(110, 1600)
        XCTAssertNil(r.last?.1, "past the covered stretch nothing is shown")
    }

    func testStopWithJitterDoesNotAdvanceOdometer() {
        mock.body([(0, 100, 30), (100, 1500, 50)])
        _ = here.update(fix(0), enabled: true)
        for i in 0..<20 { _ = here.update(fix(Double(i % 2) * 9, kmh: 0), enabled: true); clock.addTimeInterval(1) }
        XCTAssertEqual(here.currentLimit(), 30)
    }

    func testRateLimit429FallsBackAndBacksOff() {
        mock.response = (Data("{}".utf8), 429)
        XCTAssertNil(here.update(fix(0), enabled: true))
        let n = mock.requests.count
        let r = drive(10, 1200)
        XCTAssertTrue(r.allSatisfy { $0.1 == nil })
        XCTAssertLessThanOrEqual(mock.requests.count - n, 1, "cooldown after 429")
    }

    func testServerErrorsNetworkErrorsAndEmptyGiveNil() {
        mock.response = (Data(), 502); XCTAssertNil(here.update(fix(0), enabled: true))
        mock.failure = Boom();         XCTAssertNil(here.update(fix(10), enabled: true))
        mock.failure = nil; mock.response = (Data("{\"ahead\":[],\"source\":\"here\"}".utf8), 200)
        clock.addTimeInterval(6)
        XCTAssertNil(here.update(fix(20), enabled: true))
        mock.response = (Data("not json".utf8), 200)
        clock.addTimeInterval(6)
        XCTAssertNil(here.update(fix(180), enabled: true))
    }

    func testFreeUserMakesZeroRequests() {
        mock.body([(0, 1500, 50)])
        let r = drive(0, 2000, enabled: false)
        XCTAssertEqual(mock.requests.count, 0)
        XCTAssertTrue(r.allSatisfy { $0.1 == nil })
    }

    func testLosingProClearsCache() {
        mock.body([(0, 1500, 50)])
        drive(0, 50)
        XCTAssertEqual(here.currentLimit(), 50)
        _ = here.update(fix(60), enabled: false)
        XCTAssertNil(here.currentLimit())
    }

    func testParserRejectsGarbage() {
        XCTAssertEqual(HereSpeedLimit.parse(Data("{\"ahead\":[{\"from\":0,\"to\":0,\"kmh\":50},{\"from\":0,\"to\":10,\"kmh\":0}]}".utf8)), [])
        XCTAssertEqual(HereSpeedLimit.parse(Data("{\"ahead\":[{\"from\":100,\"to\":200,\"kmh\":50},{\"from\":0,\"to\":100,\"kmh\":30}]}".utf8)).map(\.kmh), [30, 50])
    }

    // MARK: SpeedProvider integration

    func testProviderFreeUserNeverCallsBackend() {
        let p = SpeedProvider()
        let m = Mock(); m.body([(0, 1500, 50)])
        p.setHereForTests(HereSpeedLimit(transport: m.transport))
        p.limitsEnabledProvider = { false }
        let exp = expectation(description: "queue")
        for i in 0..<10 { p.debugFeed(CLLocation(coordinate: CLLocationCoordinate2D(latitude: 41 + Double(i) * 1e-4, longitude: -8.6), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 20, timestamp: Date())) }
        DispatchQueue(label: "t").asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 3)
        XCTAssertEqual(m.requests.count, 0)
        XCTAssertNil(p.currentLimit)
    }

    func testProviderProPublishesHereLimitAsSolid() {
        let p = SpeedProvider()
        let m = Mock(); m.body([(0, 1500, 120)])
        p.setHereForTests(HereSpeedLimit(transport: m.transport))
        p.limitsEnabledProvider = { true }
        p.debugFeed(CLLocation(coordinate: CLLocationCoordinate2D(latitude: 41.24, longitude: -8.65), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5, course: 330, speed: 30, timestamp: Date()))
        let exp = expectation(description: "queue")
        DispatchQueue(label: "t").asyncAfter(deadline: .now() + 0.5) { exp.fulfill() }
        wait(for: [exp], timeout: 3)
        XCTAssertEqual(m.requests.count, 1)
        XCTAssertEqual(p.currentLimit, 120)   // explicit, so it drives alerts, HUD, trips, overlay, Live Activity
    }
}


/// The client-side guard (overpass spikes, 30/40 glitches on a motorway) as pure logic, plus the same story end to end through HereSpeedLimit.
final class SpeedLimitGuardTests: XCTestCase {
    /// Recorded-style sequence at 1 fix/s, 115 km/h (32 m per fix). raw = what the latest answer says at this position.
    struct Step { let raw: Int?; let resp: Int; let kmh: Double }

    func run(_ steps: [Step], _ g: inout SpeedLimitGuard, t0: Double = 0, odo0: Double = 0) -> [Int?] {
        var out: [Int?] = []
        var t = t0, odo = odo0
        for s in steps { out.append(g.update(raw: s.raw, resp: s.resp, t: t, odo: odo, speedKmh: s.kmh)); t += 1; odo += s.kmh / 3.6 }
        return out
    }

    func testOverpassSpikeOfThreeSamplesIsNeverShown() {
        var g = SpeedLimitGuard()
        var steps = Array(repeating: Step(raw: 120, resp: 1, kmh: 115), count: 10)
        steps += Array(repeating: Step(raw: 50, resp: 2, kmh: 115), count: 3)     // the bridge above (answer 2 matched it)
        steps += Array(repeating: Step(raw: 120, resp: 3, kmh: 115), count: 10)   // next answer: back on the motorway
        let shown = run(steps, &g)
        XCTAssertTrue(shown.allSatisfy { $0 == 120 }, "\(shown)")
    }

    func testThirtyFortyGlitchOnMotorwayIsNeverShown() {
        var g = SpeedLimitGuard()
        var steps = Array(repeating: Step(raw: 120, resp: 1, kmh: 118), count: 8)
        steps += Array(repeating: Step(raw: 40, resp: 2, kmh: 118), count: 4)     // ramp / service road
        steps += Array(repeating: Step(raw: 30, resp: 3, kmh: 118), count: 4)     // another wrong answer, different number
        steps += Array(repeating: Step(raw: 120, resp: 4, kmh: 118), count: 6)
        let shown = run(steps, &g)
        XCTAssertTrue(shown.allSatisfy { $0 == 120 }, "\(shown)")
    }

    func testImplausibleDropNeedsTwoAnswersAndFallingSpeed() {
        var g = SpeedLimitGuard()
        _ = run(Array(repeating: Step(raw: 120, resp: 1, kmh: 115), count: 5), &g)
        // two answers agree on 60 but the driver keeps 115 km/h: still 120
        var shown = run([Step(raw: 60, resp: 2, kmh: 115), Step(raw: 60, resp: 2, kmh: 115), Step(raw: 60, resp: 3, kmh: 115)], &g, t0: 5, odo0: 160)
        XCTAssertEqual(shown.last!, 120)
        // the driver slows down (a real exit): accepted
        shown = run([Step(raw: 60, resp: 3, kmh: 95)], &g, t0: 8, odo0: 250)
        XCTAssertEqual(shown.last!, 60)
    }

    func testThreeAgreeingAnswersWinEvenWithoutSlowingDown() {
        var g = SpeedLimitGuard()
        _ = run(Array(repeating: Step(raw: 120, resp: 1, kmh: 115), count: 5), &g)
        let shown = run([Step(raw: 60, resp: 2, kmh: 115), Step(raw: 60, resp: 3, kmh: 115), Step(raw: 60, resp: 4, kmh: 115)], &g, t0: 5, odo0: 160)
        XCTAssertEqual(shown, [120, 120, 60])
    }

    func testOrdinaryChangeAndSignInsideSameAnswerAreImmediate() {
        var g = SpeedLimitGuard()
        _ = run([Step(raw: 120, resp: 1, kmh: 110)], &g)
        XCTAssertEqual(run([Step(raw: 100, resp: 2, kmh: 110)], &g, t0: 1, odo0: 30), [100], "20 km/h difference: not suspicious")
        XCTAssertEqual(run([Step(raw: 60, resp: 2, kmh: 70)], &g, t0: 2, odo0: 60), [60], "sign inside the same answer")
    }

    func testBigChangeFromNewAnswerConfirmedBySecondAnswerOrPersistence() {
        var g = SpeedLimitGuard()
        _ = run([Step(raw: 50, resp: 1, kmh: 45)], &g)
        // 50 -> 90 from a new answer: suspicious, needs confirmation
        XCTAssertEqual(run([Step(raw: 90, resp: 2, kmh: 50)], &g, t0: 1, odo0: 12), [50])
        XCTAssertTrue(g.needsVerification)
        XCTAssertEqual(run([Step(raw: 90, resp: 3, kmh: 55)], &g, t0: 2, odo0: 26), [90], "second answer confirms")
        // persistence: 6 s and 80 m with one answer
        var h = SpeedLimitGuard()
        _ = run([Step(raw: 50, resp: 1, kmh: 60)], &h)
        let shown = run(Array(repeating: Step(raw: 90, resp: 2, kmh: 60), count: 8), &h, t0: 1, odo0: 17)
        XCTAssertEqual(shown.first!, 50)
        XCTAssertEqual(shown.last!, 90)
    }

    func testShortGapKeepsLastLimitLongGapDoesNot() {
        var g = SpeedLimitGuard()
        _ = run([Step(raw: 120, resp: 1, kmh: 110)], &g)
        var shown = run(Array(repeating: Step(raw: nil, resp: -1, kmh: 110), count: 4), &g, t0: 1, odo0: 30)
        XCTAssertTrue(shown.allSatisfy { $0 == 120 }, "gap under 6 s / 150 m")
        shown = run(Array(repeating: Step(raw: nil, resp: -1, kmh: 110), count: 4), &g, t0: 5, odo0: 153)
        XCTAssertNil(shown.last!, "gap over 150 m")
        var h = SpeedLimitGuard()
        _ = h.update(raw: 120, resp: 1, t: 0, odo: 0, speedKmh: 110)
        XCTAssertNil(h.update(raw: nil, resp: -1, t: 1, odo: 30, speedKmh: 110, holdAllowed: false), "never beyond the cache rules")
    }

    // MARK: end to end through HereSpeedLimit (mocked backend, injected clock)

    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let mock = HereSpeedLimitTests.Mock()

    func testHereClientIgnoresOverpassSpikeAnswerAndVerifiesEarly() {
        let here = HereSpeedLimit(transport: mock.transport, now: { [unowned self] in self.clock })
        mock.enqueue([(0, 300, 120)])                       // short answer: the client asks again after 150 m
        mock.enqueue([(0, 100, 50), (100, 350, 120)])       // answer 2 starts on the bridge above (3 fixes of 50)
        mock.enqueue([(0, 400, 40)])                        // answer 3: a 30/40 glitch (ramp)
        mock.body([(0, 1500, 120)])                         // every later answer: the motorway
        var shown: [Int?] = []
        var m = 0.0
        for _ in 0..<40 {                                   // 40 s at 115 km/h, 1 fix/s, heading north
            shown.append(here.update(HereFix(lat: 41.0 + m / 111_195, lon: -8.6, course: 0, speedKmh: 115), enabled: true))
            clock.addTimeInterval(1); m += 32
        }
        XCTAssertGreaterThanOrEqual(mock.requests.count, 4)
        XCTAssertTrue(shown.dropFirst().allSatisfy { $0 == 120 }, "\(shown)")
        // requests after the first carry the trace of earlier positions
        XCTAssertTrue(mock.requests.dropFirst().contains { $0.url!.absoluteString.contains("trace=") })
        XCTAssertFalse(mock.requests[0].url!.absoluteString.contains("trace="), "no history yet at the first request")
    }

    func testRealDropIsShownEvenIfDriverKeepsSpeed() {
        let here = HereSpeedLimit(transport: mock.transport, now: { [unowned self] in self.clock })
        mock.enqueue([(0, 300, 120)])
        mock.body([(0, 1500, 60)])                          // a real drop: every later answer says 60
        var shown: [Int?] = []
        var m = 0.0
        for _ in 0..<40 {                                   // the driver keeps 115 km/h
            shown.append(here.update(HereFix(lat: 41.0 + m / 111_195, lon: -8.6, course: 0, speedKmh: 115), enabled: true))
            clock.addTimeInterval(1); m += 32
        }
        XCTAssertEqual(shown[2], 120)
        let first60 = shown.firstIndex { $0 == 60 }
        XCTAssertNotNil(first60, "\(shown)")
        XCTAssertLessThanOrEqual(first60 ?? 99, 20, "three agreeing answers within ~15 s: \(shown)")
        if let i = first60 { XCTAssertTrue(shown[i...].allSatisfy { $0 == 60 }) }
    }

    func testStaleShownLimitIsReplacedAtOnce() {
        var g = SpeedLimitGuard()
        _ = g.update(raw: 120, resp: 1, t: 0, odo: 0, speedKmh: 115)
        XCTAssertEqual(g.update(raw: 60, resp: 2, t: 61, odo: 1900, speedKmh: 115, holdAllowed: false), 60)
    }

    func testTraceWireFormat() {
        let here = HereSpeedLimit(transport: mock.transport, now: { [unowned self] in self.clock })
        mock.body([(0, 100, 50)])                           // always short: asks whenever the rules allow
        for i in 0..<3 {
            _ = here.update(HereFix(lat: 41.0 + Double(i) * 100 / 111_195, lon: -8.6, course: 0, speedKmh: 60), enabled: true)
            clock.addTimeInterval(6)
        }
        XCTAssertEqual(mock.requests.count, 2)
        let item = URLComponents(url: mock.requests[1].url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "trace" }
        XCTAssertEqual(item?.value, "41.00000,-8.60000,0;41.00090,-8.60000,0")
    }

    func testHereClientShowsRealExitAfterConfirmationWhenSlowing() {
        let here = HereSpeedLimit(transport: mock.transport, now: { [unowned self] in self.clock })
        mock.enqueue([(0, 300, 120)])
        mock.body([(0, 1500, 60)])                          // from now on every answer: the exit ramp (60)
        var shown: [Int?] = []
        var m = 0.0, v = 115.0
        for i in 0..<30 {
            shown.append(here.update(HereFix(lat: 41.0 + m / 111_195, lon: -8.6, course: 0, speedKmh: v), enabled: true))
            clock.addTimeInterval(1); m += v / 3.6
            if i > 8 { v = max(60, v - 5) }                 // braking on the ramp
        }
        XCTAssertEqual(shown[2], 120)
        XCTAssertEqual(shown.last!, 60, "\(shown)")
    }
}
