import XCTest
@testable import iPadn

/// Covers the G1 rule: a retry storm must not flush the diagnostics file, but
/// nothing may be lost silently — the repeats are counted and reported.
final class LogThrottleTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    func testFirstLineIsWritten() {
        var throttle = LogThrottle(window: 5)
        XCTAssertEqual(throttle.decide("loopback connection failed 54", at: at(0)),
                       .write("loopback connection failed 54"))
    }

    func testIdenticalLineInsideWindowIsDropped() {
        var throttle = LogThrottle(window: 5)
        _ = throttle.decide("same", at: at(0))
        XCTAssertEqual(throttle.decide("same", at: at(1)), .drop)
        XCTAssertEqual(throttle.decide("same", at: at(4.9)), .drop)
    }

    func testDifferentLineIsWrittenImmediately() {
        var throttle = LogThrottle(window: 5)
        _ = throttle.decide("a", at: at(0))
        XCTAssertEqual(throttle.decide("b", at: at(0.1)), .write("b"))
    }

    func testSameLineAfterWindowIsWrittenAgain() {
        var throttle = LogThrottle(window: 5)
        _ = throttle.decide("same", at: at(0))
        XCTAssertEqual(throttle.decide("same", at: at(6)), .write("same"))
    }

    func testSummaryCarriesSuppressedCount() {
        var throttle = LogThrottle(window: 5)
        _ = throttle.decide("same", at: at(0))
        _ = throttle.decide("same", at: at(1))
        _ = throttle.decide("same", at: at(2))
        _ = throttle.decide("same", at: at(3))
        XCTAssertEqual(throttle.decide("next", at: at(4)), .writeWithSummary("next", suppressed: 3))
    }

    func testCounterResetsAfterSummary() {
        var throttle = LogThrottle(window: 5)
        _ = throttle.decide("same", at: at(0))
        _ = throttle.decide("same", at: at(1))
        _ = throttle.decide("next", at: at(2))
        XCTAssertEqual(throttle.decide("next", at: at(3)), .drop)
        XCTAssertEqual(throttle.decide("third", at: at(4)), .writeWithSummary("third", suppressed: 1))
    }

    func testNoSummaryWhenNothingWasSuppressed() {
        var throttle = LogThrottle(window: 5)
        _ = throttle.decide("a", at: at(0))
        _ = throttle.decide("b", at: at(1))
        XCTAssertEqual(throttle.decide("c", at: at(2)), .write("c"))
    }
}
