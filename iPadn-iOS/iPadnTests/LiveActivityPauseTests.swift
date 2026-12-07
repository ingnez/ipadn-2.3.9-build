import XCTest
@testable import iPadn

/// Round 3 item 6 (E2): the Live Activity carries the shown task's key and
/// whether pausing makes sense; the Lock Screen button pauses that task.
@available(iOS 16.1, *)
final class LiveActivityPauseTests: XCTestCase {
    typealias ActivityTaskSnapshot = DownloadActivity.ActivityTaskSnapshot

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ key: String, _ phase: ActivityTaskSnapshot.Phase, name: String = "App") -> ActivityTaskSnapshot {
        ActivityTaskSnapshot(key: key, name: name, phase: phase, written: 10, expected: 100, speed: 2048,
                             waitsForSilentInstall: false)
    }

    func testRunningGroupNamesItsLeadAndIsPausable() {
        let id = UUID()
        let state = DownloadActivity.computeSnapshotState(
            active: [snapshot("job:\(id.uuidString)", .running, name: "First"), snapshot("tf:42", .running),
                     snapshot("job:\(UUID().uuidString)", .queued)], now: now)
        XCTAssertEqual(state.phase, 0)
        XCTAssertEqual(state.name, "First")
        XCTAssertEqual(state.leadKey, "job:\(id.uuidString)")
        XCTAssertTrue(state.pausable)
        XCTAssertEqual(state.count, 3)
    }

    func testWaitingGroupIsPausable() {
        let state = DownloadActivity.computeSnapshotState(active: [snapshot("tf:7", .queued)], now: now)
        XCTAssertEqual(state.phase, 3)
        XCTAssertEqual(state.leadKey, "tf:7")
        XCTAssertTrue(state.pausable)
    }

    func testPreparingPackageIsNotPausable() {
        let state = DownloadActivity.computeSnapshotState(active: [snapshot("job:\(UUID().uuidString)", .processing)], now: now)
        XCTAssertEqual(state.phase, 1)
        XCTAssertFalse(state.pausable, "nothing to pause while the package is being prepared")
    }

    func testPausedStateIsNotPausable() {
        let state = DownloadActivity.computePausedSnapshotState(paused: [snapshot("job:\(UUID().uuidString)", .paused)], now: now)
        XCTAssertEqual(state.phase, 7)
        XCTAssertFalse(state.pausable)
    }

    func testInstallAndFinishedPhasesDefaultToNotPausable() {
        for phase in [1, 2, 4, 5, 6, 7, 8] {
            let state = DownloadActivityAttributes.ContentState(phase: phase, name: "x", count: 1, written: 0,
                                                                expected: 0, updated: now, estimatedEnd: nil)
            XCTAssertFalse(state.pausable, "phase \(phase)")
        }
    }

    /// A state saved by the previous build (no leadKey / pausable) still
    /// decodes, with the button rule derived from its phase.
    func testOldContentStateJSONStillDecodes() throws {
        let old = #"{"phase":0,"name":"Old","count":1,"written":5,"expected":10,"updated":700000000}"#
        let state = try JSONDecoder().decode(DownloadActivityAttributes.ContentState.self, from: Data(old.utf8))
        XCTAssertNil(state.leadKey)
        XCTAssertTrue(state.pausable)
        XCTAssertEqual(state.speed, 0)
        let installing = #"{"phase":4,"name":"Old","count":1,"written":5,"expected":10,"updated":700000000}"#
        XCTAssertFalse(try JSONDecoder().decode(DownloadActivityAttributes.ContentState.self, from: Data(installing.utf8)).pausable)
    }

    func testNewFieldsRoundTrip() throws {
        let state = DownloadActivityAttributes.ContentState(phase: 3, name: "n", count: 2, written: 1, expected: 2,
                                                            updated: now, estimatedEnd: nil, leadKey: "tf:9", pausable: true)
        let back = try JSONDecoder().decode(DownloadActivityAttributes.ContentState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(back, state)
    }

    func testPauseTargetParsing() {
        let id = UUID()
        XCTAssertEqual(LiveActivityPauseTarget(key: "job:\(id.uuidString)"), .job(id))
        XCTAssertEqual(LiveActivityPauseTarget(key: "tf:1234"), .testFlight("1234"))
        XCTAssertNil(LiveActivityPauseTarget(key: "job:not-a-uuid"))
        XCTAssertNil(LiveActivityPauseTarget(key: "tf:"))
        XCTAssertNil(LiveActivityPauseTarget(key: ""))
        XCTAssertNil(LiveActivityPauseTarget(key: "other:1"))
    }

    /// The single-task intent pauses only the job it names.
    @MainActor
    func testPauseOneIntentPausesOnlyThatQueuedJob() async throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("LiveActivityIntent needs iOS 17") }
        let manager = AppContainer.shared.downloads
        await manager.loaded()
        let target = DownloadJob(app: StoreApp(id: "e2-a", name: "E2 A"), status: .queued)
        let other = DownloadJob(app: StoreApp(id: "e2-b", name: "E2 B"), status: .queued)
        guard manager.insertForTesting([target, other]) else { throw XCTSkip("download list is not writable in this host") }
        defer { manager.removeForTesting([target.id, other.id]) }
        _ = try await PauseDownloadLiveActivityIntent(key: "job:\(target.id.uuidString)").perform()
        XCTAssertEqual(manager.jobs.first { $0.id == target.id }?.status, .paused)
        XCTAssertEqual(manager.jobs.first { $0.id == other.id }?.status, .queued)
    }
}
