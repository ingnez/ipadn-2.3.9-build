import XCTest
import Security
@testable import iPadn

/// P0 (remaining-items plan 8.1): a Keychain read failure, such as
/// errSecInteractionNotAllowed before the first unlock after a reboot, must
/// surface as an error. It must never look like "no accounts", and nothing
/// may be deleted while the stored layout has not been read in full.
final class KeychainStoreGuardTests: XCTestCase {
    /// In-memory Keychain. `locked` makes every read and write fail the way
    /// the real Keychain does while the device is locked.
    final class MemoryKeychain: KeychainBackend {
        var items: [String: Data] = [:]
        var locked = false
        /// Accounts whose read fails even when unlocked.
        var unreadable: Set<String> = []
        /// Writes left before every further write fails (nil = unlimited).
        var writesBeforeFailure: Int?
        private(set) var deleted: [String] = []

        func read(account: String) throws -> Data? {
            if locked || unreadable.contains(account) { throw KeychainReadError(status: errSecInteractionNotAllowed) }
            return items[account]
        }
        func write(account: String, data: Data) throws {
            if locked { throw ToolError.message("locked") }
            if let left = writesBeforeFailure {
                guard left > 0 else { throw ToolError.message("disk full") }
                writesBeforeFailure = left - 1
            }
            items[account] = data
        }
        func delete(account: String) {
            deleted.append(account)
            if !locked { items[account] = nil }
        }
        func tighten(account: String) {}
    }

    private var keychain: MemoryKeychain!
    private var saved: KeychainBackend!

    override func setUp() {
        super.setUp()
        saved = KeychainStore.backend
        keychain = MemoryKeychain()
        KeychainStore.backend = keychain
    }

    override func tearDown() {
        KeychainStore.backend = saved
        super.tearDown()
    }

    private func account(_ id: String) -> AppleAccount {
        AppleAccount(id: id, name: id, password: "", cookie: "c", dsid: "1", passwordToken: "t",
                     storeFront: "143465", fullStoreFront: "143465-19,29")
    }

    private func seedNewLayout(_ ids: [String]) throws {
        let encoder = JSONEncoder()
        for id in ids { keychain.items[KeychainStore.accountKey(id)] = try encoder.encode(account(id)) }
        keychain.items[KeychainStore.indexAccount] = try encoder.encode(ids)
    }

    private func seedLegacy(_ ids: [String]) throws {
        keychain.items[LocalResources.accounts] = try JSONEncoder().encode(ids.map(account))
    }

    func testLockedKeychainThrowsInsteadOfReturningNoAccounts() throws {
        try seedNewLayout(["a@example.com", "b@example.com"])
        keychain.locked = true
        XCTAssertThrowsError(try KeychainStore.load()) { error in
            XCTAssertEqual((error as? KeychainReadError)?.status, errSecInteractionNotAllowed, "\(error)")
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        XCTAssertTrue(keychain.deleted.isEmpty, "nothing may be deleted while locked: \(keychain.deleted)")
    }

    func testLockedKeychainKeepsTheUnmigratedLegacyItem() throws {
        try seedLegacy(["a@example.com"])
        keychain.locked = true
        XCTAssertThrowsError(try KeychainStore.load())
        XCTAssertFalse(keychain.deleted.contains(LocalResources.accounts))
        keychain.locked = false
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com"])
    }

    func testOneUnreadableAccountItemFailsTheLoadAndDeletesNothing() throws {
        try seedNewLayout(["a@example.com", "b@example.com"])
        try seedLegacy(["old@example.com"])
        keychain.unreadable = [KeychainStore.accountKey("b@example.com")]
        XCTAssertThrowsError(try KeychainStore.load())
        XCTAssertTrue(keychain.deleted.isEmpty)
        XCTAssertNotNil(keychain.items[LocalResources.accounts])
    }

    func testDamagedIndexThrows() throws {
        keychain.items[KeychainStore.indexAccount] = Data("not json".utf8)
        try seedLegacy(["a@example.com"])
        XCTAssertThrowsError(try KeychainStore.load())
        XCTAssertTrue(keychain.deleted.isEmpty)
    }

    func testEmptyKeychainIsNoAccountsWithoutError() throws {
        XCTAssertEqual(try KeychainStore.load().count, 0)
        XCTAssertTrue(keychain.deleted.isEmpty)
    }

    func testSaveWhileLockedThrowsAndDeletesNothing() throws {
        try seedNewLayout(["a@example.com", "b@example.com"])
        keychain.locked = true
        XCTAssertThrowsError(try KeychainStore.save([]))
        keychain.locked = false
        XCTAssertTrue(keychain.deleted.isEmpty)
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com", "b@example.com"])
    }

    /// The reported chain: load fails while locked, the device unlocks, a
    /// save of whatever is in memory runs. The accounts must survive because
    /// the caller never got an empty list to save.
    func testLockedLoadThenUnlockedReloadKeepsEveryAccount() throws {
        try seedNewLayout(["a@example.com", "b@example.com", "c@example.com"])
        keychain.locked = true
        var loaded: [AppleAccount] = []
        do { loaded = try KeychainStore.load(); XCTFail("expected a throw") } catch {}
        XCTAssertTrue(loaded.isEmpty)
        keychain.locked = false
        let reloaded = try KeychainStore.load()
        XCTAssertEqual(reloaded.map(\.id), ["a@example.com", "b@example.com", "c@example.com"])
        try KeychainStore.save(reloaded)
        XCTAssertEqual(try KeychainStore.load().count, 3)
    }

    func testLegacyMigrationRemovesTheAggregateOnlyAfterTheNewLayoutIsWritten() throws {
        try seedLegacy(["a@example.com", "b@example.com"])
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com", "b@example.com"])
        XCTAssertNil(keychain.items[LocalResources.accounts])
        XCTAssertNotNil(keychain.items[KeychainStore.indexAccount])
        XCTAssertNotNil(keychain.items[KeychainStore.accountKey("b@example.com")])
    }

    func testInterruptedMigrationKeepsTheLegacyItemAndRetries() throws {
        try seedLegacy(["a@example.com", "b@example.com"])
        keychain.writesBeforeFailure = 1 // first account written, second fails
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com", "b@example.com"])
        XCTAssertNotNil(keychain.items[LocalResources.accounts], "legacy item must survive a failed migration")
        XCTAssertNil(keychain.items[KeychainStore.indexAccount])
        keychain.writesBeforeFailure = nil
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com", "b@example.com"])
        XCTAssertNil(keychain.items[LocalResources.accounts])
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com", "b@example.com"])
    }

    func testDamagedAccountIsSkippedAndItsAppleIDIsNotLogged() throws {
        let secretID = "keychain.secret.person@example.org"
        try seedNewLayout(["a@example.com", secretID])
        keychain.items[KeychainStore.accountKey(secretID)] = Data("{broken".utf8)
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com"])
        AppLog.flushForTesting()
        let file = (try? String(contentsOf: AppLog.fileURL, encoding: .utf8)) ?? ""
        XCTAssertTrue(file.contains(AppLog.fingerprint(secretID)), "the fingerprint should be logged instead")
        XCTAssertFalse(file.contains(secretID))
        XCTAssertFalse(file.contains("keychain.secret.person"))
        // Log redaction would hide a raw address as [REDACTED] too, so check
        // the keychain line itself: it must carry the fingerprint, unmasked.
        let lines = file.split(separator: "\n").filter { $0.contains("keychain account") }
        XCTAssertFalse(lines.isEmpty, "expected a keychain account log line")
        XCTAssertTrue(lines.contains { $0.contains(AppLog.fingerprint(secretID)) }, "\(lines)")
        XCTAssertFalse(lines.contains { $0.contains("[REDACTED]") }, "\(lines)")
    }

    func testSaveRemovesOnlyAccountsDroppedFromTheList() throws {
        try seedNewLayout(["a@example.com", "b@example.com"])
        try KeychainStore.save([account("a@example.com")])
        XCTAssertNil(keychain.items[KeychainStore.accountKey("b@example.com")])
        XCTAssertNotNil(keychain.items[KeychainStore.accountKey("a@example.com")])
        XCTAssertEqual(try KeychainStore.load().map(\.id), ["a@example.com"])
    }
}
