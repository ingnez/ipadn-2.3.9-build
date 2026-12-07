import XCTest
@testable import iPadn

/// Answers every request to `https://stub.ipadn.test/<path>` from a scripted
/// list, so the real DownloadManager start / retry / fail code can be driven
/// through a real URLSession without touching the network.
final class DownloadStubProtocol: URLProtocol {
    enum Reply {
        /// Fail at the transport level with an NSURLErrorDomain code.
        case transport(Int)
        /// HTTP response with a body, optionally after a delay.
        case http(Int, Data, delay: TimeInterval = 0)
        /// Headers promise `declared` bytes; only `body` arrives, then the
        /// connection drops (`dropWith`) or the stub finishes cleanly (nil).
        case truncated(declared: Int, body: Data, dropWith: Int?)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var scripts: [String: [Reply]] = [:]
    nonisolated(unsafe) private static var counts: [String: Int] = [:]
    nonisolated(unsafe) private static var inFlight = 0
    nonisolated(unsafe) private(set) static var maxInFlight = 0

    static func script(_ path: String, _ replies: [Reply]) {
        lock.withLock { scripts[path] = replies; counts[path] = 0 }
    }
    static func requests(_ path: String) -> Int { lock.withLock { counts[path] ?? 0 } }
    static func resetConcurrency() { lock.withLock { inFlight = 0; maxInFlight = 0 } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "stub.ipadn.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // Scripts are keyed without the leading slash ("timeout", not "/timeout").
        let path = String((request.url?.path ?? "").drop(while: { $0 == "/" }))
        let reply: Reply = Self.lock.withLock {
            let index = Self.counts[path, default: 0]
            Self.counts[path] = index + 1
            Self.inFlight += 1
            Self.maxInFlight = max(Self.maxInFlight, Self.inFlight)
            let list = Self.scripts[path] ?? []
            // The last reply repeats for any further attempt.
            return list.isEmpty ? .transport(NSURLErrorBadURL) : list[min(index, list.count - 1)]
        }
        let url = request.url!
        let finish: () -> Void = { Self.lock.withLock { Self.inFlight -= 1 } }
        switch reply {
        case .transport(let code):
            finish()
            client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: code))
        case let .http(status, body, delay):
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Length": "\(body.count)"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: body)
                finish()
                self.client?.urlProtocolDidFinishLoading(self)
            }
        case let .truncated(declared, body, dropWith):
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": "\(declared)"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            finish()
            if let dropWith {
                client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: dropWith))
            } else {
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {}
}

private struct FixedCapacity: VolumeCapacityReading {
    let bytes: Int64?
    func availableBytes() -> Int64? { bytes }
}

/// Item 3 of round 3: the download chain, driven end to end through
/// URLSession with a stubbed transport (timeouts, dropped connections,
/// 403/410/416, truncated bodies), an injected free-space reading, and two
/// transfers at once.
final class DownloadNetworkStubTests: XCTestCase {
    private var created: [UUID] = []
    private var packages: [String] = []

    override func setUp() {
        super.setUp()
        AppText.locale = Locale(identifier: "zh-Hans")
        DownloadStubProtocol.resetConcurrency()
    }

    override func tearDown() {
        for id in created {
            try? FileManager.default.removeItem(at: LocalResources.resumeURL(id))
            try? FileManager.default.removeItem(at: LocalResources.stagingURL(id))
        }
        for name in packages {
            try? FileManager.default.removeItem(at: LocalResources.packages.appendingPathComponent(name))
        }
        created = []; packages = []
        super.tearDown()
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadStubProtocol.self]
        return config
    }

    /// A queued job that downloads `path`. `rawFormat: "zip"` finishes as a
    /// plain file (no IPA parsing) so a successful transfer can complete.
    private func job(_ path: String, expected: Int64 = 0, rawFormat: String? = "zip") -> DownloadJob {
        var job = DownloadJob(app: StoreApp(id: path, name: "Stub \(path)"), status: .queued)
        job.sourceURL = URL(string: "https://stub.ipadn.test/\(path)")
        job.expected = expected
        job.rawFormat = rawFormat
        created.append(job.id)
        return job
    }

    @MainActor
    private func manager(_ jobs: [DownloadJob], capacity: Int64? = nil, retryDelayScale: Double = 0.01) -> DownloadManager {
        DownloadManager(testJobs: jobs, configuration: configuration(), capacity: FixedCapacity(bytes: capacity),
                        retryDelayScale: retryDelayScale)
    }

    @MainActor
    private func waitFor(_ manager: DownloadManager, _ id: UUID, timeout: TimeInterval = 15,
                         _ condition: (DownloadJob) -> Bool) async throws -> DownloadJob {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let job = manager.jobs.first(where: { $0.id == id }), condition(job) { return job }
            try await Task.sleep(for: .milliseconds(50))
        }
        let state = manager.jobs.first(where: { $0.id == id })
        XCTFail("timed out; status=\(String(describing: state?.status)) error=\(state?.error ?? "nil")")
        return try XCTUnwrap(state)
    }

    private var zipBody: Data { Data([0x50, 0x4B, 0x03, 0x04]) + Data(repeating: 0x41, count: 2048) }

    @MainActor
    func testTimeoutIsRetriedTwiceThenFails() async throws {
        DownloadStubProtocol.script("timeout", [.transport(NSURLErrorTimedOut)])
        let job = job("timeout")
        let manager = manager([job])
        manager.startQueuedForTesting()
        let done = try await waitFor(manager, job.id) { $0.status == .failed }
        XCTAssertEqual(DownloadStubProtocol.requests("timeout"), 3, "one try plus two retries")
        XCTAssertEqual(manager.retryCountForTesting(job.id), DownloadRetryPolicy.maxAttempts)
        XCTAssertNotNil(done.error)
    }

    @MainActor
    func testConnectionLostOnceThenSucceeds() async throws {
        DownloadStubProtocol.script("lost", [.transport(NSURLErrorNetworkConnectionLost), .http(200, zipBody)])
        let job = job("lost")
        let manager = manager([job])
        manager.startQueuedForTesting()
        let done = try await waitFor(manager, job.id) { $0.status == .completed || $0.status == .failed }
        XCTAssertEqual(done.status, .completed, done.error ?? "")
        XCTAssertEqual(DownloadStubProtocol.requests("lost"), 2)
        XCTAssertEqual(manager.retryCountForTesting(job.id), 0, "a finished job forgets its retries")
        if let name = done.localFilename { packages.append(name) }
    }

    @MainActor
    func testOfflineIsNotRetried() async throws {
        DownloadStubProtocol.script("offline", [.transport(NSURLErrorNotConnectedToInternet)])
        let job = job("offline")
        let manager = manager([job])
        manager.startQueuedForTesting()
        _ = try await waitFor(manager, job.id) { $0.status == .failed }
        XCTAssertEqual(DownloadStubProtocol.requests("offline"), 1)
    }

    @MainActor
    func testHTTPRejectionsFailOnceWithoutRetry() async throws {
        for status in [403, 410, 416] {
            let path = "http\(status)"
            DownloadStubProtocol.script(path, [.http(status, Data("denied".utf8))])
            let job = job(path)
            let manager = manager([job])
            manager.startQueuedForTesting()
            let done = try await waitFor(manager, job.id) { $0.status == .failed }
            XCTAssertEqual(DownloadStubProtocol.requests(path), 1, "HTTP \(status) must never loop against the CDN")
            XCTAssertTrue(done.error?.contains("\(status)") == true, "error should name \(status): \(done.error ?? "nil")")
            XCTAssertFalse(FileManager.default.fileExists(atPath: LocalResources.stagingURL(job.id).path),
                           "an error page must never be staged as a package")
        }
    }

    /// A rejected link can never serve the saved resume blob: after 403/410/416
    /// the blob must be gone so the next attempt starts from a fresh link.
    /// The blob is written while the request is in flight (as a pause on an
    /// earlier attempt would have left it), so start() cannot consume it first.
    @MainActor
    func testHTTPRejectionDropsSavedResumeData() async throws {
        for status in [403, 410, 416] {
            let path = "resume\(status)"
            DownloadStubProtocol.script(path, [.http(status, Data("denied".utf8), delay: 0.6)])
            let job = job(path)
            let manager = manager([job])
            manager.startQueuedForTesting()
            LocalResources.ensureDirectoriesExist()
            try Data("stale resume blob".utf8).write(to: LocalResources.resumeURL(job.id))
            _ = try await waitFor(manager, job.id) { $0.status == .failed }
            XCTAssertEqual(DownloadStubProtocol.requests(path), 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: LocalResources.resumeURL(job.id).path),
                           "HTTP \(status) left the resume blob behind")
        }
    }

    @MainActor
    func testTruncatedBodyThatDropsIsRetried() async throws {
        let declared = 4096
        DownloadStubProtocol.script("drop", [
            .truncated(declared: declared, body: zipBody.prefix(512), dropWith: NSURLErrorNetworkConnectionLost),
            .http(200, zipBody)])
        let job = job("drop")
        let manager = manager([job])
        manager.startQueuedForTesting()
        let done = try await waitFor(manager, job.id) { $0.status == .completed || $0.status == .failed }
        XCTAssertEqual(DownloadStubProtocol.requests("drop"), 2)
        XCTAssertEqual(done.status, .completed, done.error ?? "")
        if let name = done.localFilename { packages.append(name) }
    }

    /// The server closes cleanly after half the promised bytes. Whatever the
    /// loading system does with that, a half IPA must never end up completed.
    @MainActor
    func testTruncatedIPANeverCompletes() async throws {
        DownloadStubProtocol.script("half", [.truncated(declared: 8192, body: zipBody.prefix(600), dropWith: nil)])
        let job = job("half", rawFormat: nil)
        let manager = manager([job])
        manager.startQueuedForTesting()
        let done = try await waitFor(manager, job.id) { $0.status == .completed || $0.status == .failed }
        XCTAssertEqual(done.status, .failed)
        XCTAssertLessThanOrEqual(DownloadStubProtocol.requests("half"), 1 + DownloadRetryPolicy.maxAttempts)
        if let name = done.localFilename { packages.append(name) }
    }

    @MainActor
    func testSpacePreflightRefusesBeforeAnyRequest() async throws {
        DownloadStubProtocol.script("big", [.http(200, zipBody)])
        let expected: Int64 = 2 * 1024 * 1024 * 1024
        let job = job("big", expected: expected)
        let manager = manager([job], capacity: 512 * 1024 * 1024)
        manager.startQueuedForTesting()
        let done = try await waitFor(manager, job.id) { $0.status == .failed }
        XCTAssertEqual(DownloadStubProtocol.requests("big"), 0, "no byte may be requested without room")
        XCTAssertTrue(done.error?.contains("存储空间不足") == true, done.error ?? "nil")
    }

    @MainActor
    func testSpacePreflightAllowsWhenThereIsRoomOrNoReading() async throws {
        for (path, capacity) in [("roomy", Int64(10) * 1024 * 1024 * 1024), ("unknown", nil)] as [(String, Int64?)] {
            DownloadStubProtocol.script(path, [.http(200, zipBody)])
            let job = job(path, expected: 1024 * 1024 * 1024)
            let manager = manager([job], capacity: capacity)
            manager.startQueuedForTesting()
            let done = try await waitFor(manager, job.id) { $0.status == .completed || $0.status == .failed }
            XCTAssertEqual(DownloadStubProtocol.requests(path), 1)
            XCTAssertFalse(done.error?.contains("存储空间不足") == true, done.error ?? "")
            if let name = done.localFilename { packages.append(name) }
        }
    }

    /// 8.6: the 2 s backoff holds even when something else calls schedule()
    /// (a new download, a resume, the network coming back) during it.
    @MainActor
    func testRetryBackoffIsNotSkippedByAnotherSchedule() async throws {
        DownloadStubProtocol.script("backoff", [.transport(NSURLErrorTimedOut), .http(200, zipBody)])
        let job = job("backoff")
        let manager = manager([job], retryDelayScale: 1)
        manager.startQueuedForTesting()
        _ = try await waitFor(manager, job.id) { $0.status == .queued && manager.retryCountForTesting($0.id) == 1 }
        let requeuedAt = Date()
        manager.startQueuedForTesting()
        XCTAssertEqual(manager.jobs.first { $0.id == job.id }?.status, .queued, "the retry must wait out its backoff")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(DownloadStubProtocol.requests("backoff"), 1, "no second request inside the backoff")
        let done = try await waitFor(manager, job.id) { $0.status == .completed || $0.status == .failed }
        XCTAssertEqual(done.status, .completed, done.error ?? "")
        XCTAssertEqual(DownloadStubProtocol.requests("backoff"), 2)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(requeuedAt), 1.5, "the retry came after the backoff")
        if let name = done.localFilename { packages.append(name) }
    }

    /// 8.6: Continue after a failure gives the job its retries back, so the
    /// next transient error is retried again instead of failing at once.
    @MainActor
    func testManualResumeGivesTheJobItsRetriesBack() async throws {
        DownloadStubProtocol.script("again", [.transport(NSURLErrorTimedOut)])
        let job = job("again")
        let manager = manager([job])
        manager.startQueuedForTesting()
        _ = try await waitFor(manager, job.id) { $0.status == .failed }
        XCTAssertEqual(manager.retryCountForTesting(job.id), DownloadRetryPolicy.maxAttempts)
        DownloadStubProtocol.script("again", [.transport(NSURLErrorTimedOut), .http(200, zipBody)])
        manager.resume(job.id)
        let done = try await waitFor(manager, job.id) { $0.status == .completed || $0.status == .failed }
        XCTAssertEqual(done.status, .completed, done.error ?? "")
        XCTAssertEqual(DownloadStubProtocol.requests("again"), 2, "one timeout, one retry")
        if let name = done.localFilename { packages.append(name) }
    }

    /// 8.5: progress only counts when there is a resume blob to continue
    /// from; without one the transfer restarts and needs the full space.
    @MainActor
    func testSpacePreflightIgnoresProgressThatCannotResume() async throws {
        DownloadStubProtocol.script("stale", [.http(200, zipBody)])
        let expected: Int64 = 2 * 1024 * 1024 * 1024
        var job = job("stale", expected: expected)
        job.downloaded = expected - 1024 * 1024
        let manager = manager([job], capacity: 1024 * 1024 * 1024)
        manager.startQueuedForTesting()
        let done = try await waitFor(manager, job.id) { $0.status == .failed }
        XCTAssertEqual(DownloadStubProtocol.requests("stale"), 0)
        XCTAssertTrue(done.error?.contains("存储空间不足") == true, done.error ?? "nil")
    }

    @MainActor
    func testTwoDownloadsRunAtTheSameTime() async throws {
        DownloadStubProtocol.script("pair-a", [.http(200, zipBody, delay: 0.8)])
        DownloadStubProtocol.script("pair-b", [.http(200, zipBody, delay: 0.8)])
        let a = job("pair-a"), b = job("pair-b")
        let manager = manager([a, b])
        manager.startQueuedForTesting()
        XCTAssertEqual(manager.jobs.filter { $0.status == .running }.count, 2, "both start without waiting")
        let doneA = try await waitFor(manager, a.id) { $0.status == .completed || $0.status == .failed }
        let doneB = try await waitFor(manager, b.id) { $0.status == .completed || $0.status == .failed }
        XCTAssertEqual(DownloadStubProtocol.maxInFlight, 2, "the two transfers overlapped on the wire")
        XCTAssertEqual(doneA.status, .completed, doneA.error ?? "")
        XCTAssertEqual(doneB.status, .completed, doneB.error ?? "")
        XCTAssertNotEqual(doneA.localFilename, doneB.localFilename)
        packages += [doneA.localFilename, doneB.localFilename].compactMap { $0 }
    }
}
