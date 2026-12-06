import XCTest
@testable import iPadn

/// Covers the B3 boundary rules: which failures retry, how often, when a
/// saved resume blob is thrown away, and the pre-flight space check.
final class DownloadRetryPolicyTests: XCTestCase {
    func testOnlyTimedOutAndConnectionLostAreTransient() {
        XCTAssertTrue(DownloadRetryPolicy.isTransient(domain: NSURLErrorDomain, code: NSURLErrorTimedOut))
        XCTAssertTrue(DownloadRetryPolicy.isTransient(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost))
        XCTAssertFalse(DownloadRetryPolicy.isTransient(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet))
        XCTAssertFalse(DownloadRetryPolicy.isTransient(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        XCTAssertFalse(DownloadRetryPolicy.isTransient(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost))
        XCTAssertFalse(DownloadRetryPolicy.isTransient(domain: "NSCocoaErrorDomain", code: NSURLErrorTimedOut))
    }

    func testRetriesStopAtTwoAttempts() {
        XCTAssertTrue(DownloadRetryPolicy.shouldRetry(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, attempts: 0))
        XCTAssertTrue(DownloadRetryPolicy.shouldRetry(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, attempts: 1))
        XCTAssertFalse(DownloadRetryPolicy.shouldRetry(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, attempts: 2))
    }

    func testNonTransientNeverRetries() {
        XCTAssertFalse(DownloadRetryPolicy.shouldRetry(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, attempts: 0))
        XCTAssertFalse(DownloadRetryPolicy.shouldRetry(domain: NSURLErrorDomain, code: NSURLErrorCancelled, attempts: 0))
    }

    func testBackoffIsTwoSecondsThenSix() {
        XCTAssertEqual(DownloadRetryPolicy.retryDelay(attempt: 0), 2)
        XCTAssertEqual(DownloadRetryPolicy.retryDelay(attempt: 1), 2)
        XCTAssertEqual(DownloadRetryPolicy.retryDelay(attempt: 2), 6)
        XCTAssertEqual(DownloadRetryPolicy.retryDelay(attempt: 9), 6)
    }

    func testExpiredCdnLinksDropResumeData() {
        XCTAssertTrue(DownloadRetryPolicy.clearsResumeData(status: 403))
        XCTAssertTrue(DownloadRetryPolicy.clearsResumeData(status: 410))
        XCTAssertTrue(DownloadRetryPolicy.clearsResumeData(status: 416))
        XCTAssertFalse(DownloadRetryPolicy.clearsResumeData(status: 401))
        XCTAssertFalse(DownloadRetryPolicy.clearsResumeData(status: 404))
        XCTAssertFalse(DownloadRetryPolicy.clearsResumeData(status: 429))
        XCTAssertFalse(DownloadRetryPolicy.clearsResumeData(status: 500))
        XCTAssertFalse(DownloadRetryPolicy.clearsResumeData(status: nil))
    }

    func testRequiredSpaceAddsQuarterPlusHeadroom() {
        let twoGB: Int64 = 2 * 1024 * 1024 * 1024
        XCTAssertEqual(DownloadRetryPolicy.requiredBytes(expected: twoGB), twoGB + twoGB / 4 + 128 * 1024 * 1024)
        XCTAssertEqual(DownloadRetryPolicy.requiredBytes(expected: 0), 0)
        XCTAssertEqual(DownloadRetryPolicy.requiredBytes(expected: -5), 0)
    }

    func testRoomCheckBoundaries() {
        let expected: Int64 = 1_000_000_000
        let required = DownloadRetryPolicy.requiredBytes(expected: expected)
        XCTAssertTrue(DownloadRetryPolicy.hasRoom(expected: expected, available: required))
        XCTAssertTrue(DownloadRetryPolicy.hasRoom(expected: expected, available: required + 1))
        XCTAssertFalse(DownloadRetryPolicy.hasRoom(expected: expected, available: required - 1))
    }

    func testUnknownSizeOrCapacityNeverBlocks() {
        XCTAssertTrue(DownloadRetryPolicy.hasRoom(expected: 0, available: 0))
        XCTAssertTrue(DownloadRetryPolicy.hasRoom(expected: -1, available: 0))
        XCTAssertTrue(DownloadRetryPolicy.hasRoom(expected: 5_000_000_000, available: nil))
    }
}
