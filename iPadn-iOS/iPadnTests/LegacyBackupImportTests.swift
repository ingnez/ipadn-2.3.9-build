import XCTest
@testable import iPadn

/// Round 3 extra: files written by the shipped 2.3.9 (master) export must
/// still import with this branch's code. The fixtures below are literal JSON
/// in the shape master's `AppBackup.encoded()` writes (sorted keys, ISO 8601
/// dates) — including the plaintext-with-credentials export that master
/// allowed and this branch no longer offers. Decoding and the account merge
/// run through the real code; the Keychain write itself is not exercised.
final class LegacyBackupImportTests: XCTestCase {
    /// Format 3 as master exported it without a password: settings, followed
    /// apps with a price record, kept versions, history and a full session.
    private let masterPlaintextV3 = #"""
    {
      "accountSessions" : [
        {
          "cookie" : "mz_at0-8812345678=AwQAAAEB; mzf_in=371012; wosid=9Xk2",
          "dsid" : "8812345678",
          "firstName" : "Alice",
          "fullStoreFront" : "143465-19,29",
          "id" : "alice.legacy@example.com",
          "lastName" : "Li",
          "name" : "Alice Li",
          "password" : "legacy-Pa55word",
          "passwordToken" : "AAQ1yHjB2c3RvcmVUb2tlbi12YWx1ZQ==",
          "storeFront" : "143465"
        },
        {
          "cookie" : "",
          "dsid" : "",
          "fullStoreFront" : "",
          "id" : "bob.profile@example.com",
          "name" : "Bob",
          "password" : "",
          "passwordToken" : "",
          "storeFront" : "143441"
        }
      ],
      "app" : "2.3.9",
      "created" : "2026-11-30T12:34:56Z",
      "deviceGUID" : "a1b2c3d4e5f6",
      "favorites" : [
        {
          "bundleID" : "com.example.legacycam",
          "category" : "Photo & Video",
          "description" : "",
          "id" : "1234567890",
          "minimumOS" : "15.0",
          "name" : "旧时光相机",
          "price" : "¥6.00",
          "priceValue" : 6,
          "currency" : "CNY",
          "rating" : 4.5,
          "size" : 52428800,
          "version" : "3.2.1"
        }
      ],
      "format" : 3,
      "keptVersions" : {
        "1234567890" : "3.1.0"
      },
      "preferredActiveAccountID" : "alice.legacy@example.com",
      "searchHistory" : [
        {
          "count" : 3,
          "lastUsed" : "2026-11-29T08:00:00Z",
          "term" : "相机"
        }
      ],
      "settings" : {
        "accountNameOrder" : "familyFirst",
        "appLock" : false,
        "appLockDelay" : 60,
        "appUpdateCheck" : true,
        "appUpdateNotifications" : false,
        "appearance" : "dark",
        "appearanceSchema" : 2,
        "autoInstall" : true,
        "automaticInstallation" : true,
        "baseCurrency" : "USD",
        "compatibleDownloadMode" : true,
        "directTranslation" : true,
        "downloadLiveActivity" : false,
        "localInstallHost" : "ipadn.example.lan",
        "localInstallation" : true,
        "maxConcurrentDownloads" : 5,
        "maxQueuedDownloads" : 40,
        "nativeInstallation" : false,
        "notifications" : true,
        "plistServer" : "",
        "priceRegions" : ["CN", "US", "JP"],
        "prioritizeDelistedSearchResults" : false,
        "proMode" : true,
        "searchLimit" : 50,
        "searchRegions" : ["CN", "HK"],
        "showAppReviews" : false,
        "showAppScreenshots" : true,
        "showDiscover" : false,
        "showHistoryIcons" : true,
        "store" : {
          "country" : "US",
          "platform" : "ipad"
        },
        "targetPrices" : true,
        "updateNotifications" : false,
        "useSignerCache" : true,
        "versionSources" : [
          {
            "containerKey" : "data",
            "enabled" : true,
            "id" : "0B7E5D1C-3F4A-4E2B-9C8D-1A2B3C4D5E6F",
            "name" : "Bilin",
            "reverse" : false,
            "urlTemplate" : "https://apis.bilin.eu.org/history/{id}"
          }
        ],
        "versionSourcesSchema" : 2,
        "watchNotifications" : true,
        "wifiOnlyDownloads" : true
      },
      "storeProofRecords" : {
        "a1b2c3d4e5f6" : {
          "files" : {
            "adi.pb" : "AQIDBA=="
          },
          "identifier" : "0123456789abcdef",
          "updatedAt" : "2026-11-30T12:00:00Z"
        }
      },
      "watch" : {
        "1234567890|CN" : {
          "checked" : "2026-11-30T10:00:00Z",
          "country" : "CN",
          "currency" : "CNY",
          "delisted" : false,
          "history" : [
            { "date" : "2026-11-20T10:00:00Z", "price" : 12 },
            { "date" : "2026-11-30T10:00:00Z", "price" : 6 }
          ],
          "id" : "1234567890",
          "price" : 6,
          "started" : "2026-11-20T10:00:00Z",
          "target" : 8,
          "version" : "3.2.1"
        }
      }
    }
    """#

    /// Format 2: non-sensitive account profiles only.
    private let masterV2Profiles = #"""
    {
      "accountProfiles" : [
        { "fullStoreFront" : "143465-19,29", "id" : "carol@example.com", "name" : "Carol", "storeFront" : "143465" }
      ],
      "app" : "2.2.0",
      "created" : "2026-06-01T00:00:00Z",
      "favorites" : [],
      "format" : 2,
      "keptVersions" : {},
      "searchHistory" : [],
      "settings" : { "maxConcurrentDownloads" : 2, "baseCurrency" : "eur" },
      "watch" : {}
    }
    """#

    /// Format 1: settings only, the oldest shape (missing optional sections).
    private let masterV1Minimal = #"""
    { "format" : 1, "settings" : { "searchLimit" : 80, "appearance" : "light" } }
    """#

    func testMasterPlaintextV3RestoresSettingsFollowedAppsAndHistory() throws {
        let backup = try AppBackup.decode(Data(masterPlaintextV3.utf8))
        XCTAssertEqual(backup.format, 3)
        XCTAssertEqual(backup.app, "2.3.9")

        let settings = backup.settings
        XCTAssertEqual(settings.maxConcurrentDownloads, 5)
        XCTAssertEqual(settings.maxQueuedDownloads, 40)
        XCTAssertEqual(settings.searchLimit, 50)
        XCTAssertEqual(settings.store.country, "US")
        XCTAssertEqual(settings.store.platform, .iPadOS)
        XCTAssertEqual(settings.baseCurrency, "USD")
        XCTAssertEqual(settings.appearance, "dark")
        XCTAssertEqual(settings.accountNameOrder, .familyFirst)
        XCTAssertEqual(settings.appLockDelay, 60)
        XCTAssertTrue(settings.wifiOnlyDownloads)
        XCTAssertTrue(settings.autoInstall)
        XCTAssertTrue(settings.compatibleDownloadMode)
        XCTAssertTrue(settings.proMode)
        XCTAssertTrue(settings.directTranslation)
        XCTAssertFalse(settings.downloadLiveActivity)
        XCTAssertFalse(settings.showDiscover)
        XCTAssertFalse(settings.showAppReviews)
        XCTAssertFalse(settings.updateNotifications)
        XCTAssertFalse(settings.appUpdateNotifications)
        XCTAssertFalse(settings.prioritizeDelistedSearchResults)
        XCTAssertEqual(settings.priceRegions, ["CN", "US", "JP"])
        XCTAssertEqual(settings.searchRegions, ["CN", "HK"])
        XCTAssertEqual(settings.localInstallHost, ManifestBuilder.migratedLocalHost("ipadn.example.lan"))
        XCTAssertEqual(settings.versionSources.map(\.name), ["Bilin"])
        XCTAssertEqual(settings.versionSources.first?.id.uuidString, "0B7E5D1C-3F4A-4E2B-9C8D-1A2B3C4D5E6F")

        XCTAssertEqual(backup.favorites.map(\.id), ["1234567890"])
        XCTAssertEqual(backup.favorites.first?.name, "旧时光相机")
        XCTAssertEqual(backup.favorites.first?.priceValue, 6)
        let record = try XCTUnwrap(backup.watch["1234567890|CN"])
        XCTAssertEqual(record.history.map(\.price), [12, 6])
        XCTAssertEqual(record.target, 8)
        XCTAssertEqual(backup.keptVersions, ["1234567890": "3.1.0"])
        XCTAssertEqual(backup.searchHistory.map(\.term), ["相机"])
        XCTAssertEqual(backup.searchHistory.first?.count, 3)

        // The settings survive a re-export unchanged.
        let again = try AppBackup.decode(try backup.encoded())
        XCTAssertEqual(again.settings, settings)
    }

    func testMasterPlaintextV3RestoresFullAccountSessionsAndDeviceIdentity() throws {
        let backup = try AppBackup.decode(Data(masterPlaintextV3.utf8))
        XCTAssertTrue(backup.includesSensitiveCredentials)
        XCTAssertEqual(backup.preferredActiveAccountID, "alice.legacy@example.com")
        XCTAssertEqual(backup.deviceGUID, "A1B2C3D4E5F6")
        XCTAssertEqual(backup.storeProofRecords?["a1b2c3d4e5f6"]?.identifier, "0123456789abcdef")
        XCTAssertEqual(backup.storeProofRecords?["a1b2c3d4e5f6"]?.files["adi.pb"], "AQIDBA==")

        let entries = backup.effectiveAccountEntries
        XCTAssertEqual(entries.map(\.id), ["alice.legacy@example.com", "bob.profile@example.com"])

        // Import into a device with no accounts: everything arrives intact.
        let restored = AccountBackupService.merge(entries: entries, into: [], policy: .skipExisting)
        XCTAssertEqual(restored.addedIDs.count, 2)
        let alice = try XCTUnwrap(restored.mergedAccounts.first { $0.id == "alice.legacy@example.com" })
        XCTAssertEqual(alice.password, "legacy-Pa55word")
        XCTAssertEqual(alice.cookie, "mz_at0-8812345678=AwQAAAEB; mzf_in=371012; wosid=9Xk2")
        XCTAssertEqual(alice.dsid, "8812345678")
        XCTAssertEqual(alice.passwordToken, "AAQ1yHjB2c3RvcmVUb2tlbi12YWx1ZQ==")
        XCTAssertEqual(alice.storeFront, "143465")
        XCTAssertEqual(alice.fullStoreFront, "143465-19,29")
        XCTAssertEqual(alice.firstName, "Alice")
        XCTAssertEqual(alice.lastName, "Li")
        XCTAssertTrue(alice.hasValidSession)
        let bob = try XCTUnwrap(restored.mergedAccounts.first { $0.id == "bob.profile@example.com" })
        XCTAssertEqual(bob.storeFront, "143441")
        XCTAssertFalse(bob.hasValidSession, "a profile-only entry must not pass as signed in")

        // Import onto a device that already has Alice: her local session wins
        // under the default policy and is replaced only when asked.
        let local = AppleAccount(id: "ALICE.legacy@example.com", name: "Local", password: "local", cookie: "local=1",
                                 dsid: "1", passwordToken: "local-token", storeFront: "143441", fullStoreFront: "")
        let kept = AccountBackupService.merge(entries: entries, into: [local], policy: .skipExisting)
        XCTAssertEqual(kept.mergedAccounts.first?.passwordToken, "local-token")
        let replaced = AccountBackupService.merge(entries: entries, into: [local], policy: .overwriteExisting)
        XCTAssertEqual(replaced.mergedAccounts.first?.passwordToken, "AAQ1yHjB2c3RvcmVUb2tlbi12YWx1ZQ==")
    }

    func testOlderFormatsStillImport() throws {
        let v2 = try AppBackup.decode(Data(masterV2Profiles.utf8))
        XCTAssertEqual(v2.format, 2)
        XCTAssertEqual(v2.settings.maxConcurrentDownloads, 2)
        XCTAssertEqual(v2.settings.baseCurrency, "EUR")
        XCTAssertEqual(v2.effectiveAccountEntries.map(\.id), ["carol@example.com"])
        XCTAssertEqual(v2.effectiveAccountEntries.first?.storeFront, "143465")
        XCTAssertFalse(v2.includesSensitiveCredentials)

        let v1 = try AppBackup.decode(Data(masterV1Minimal.utf8))
        XCTAssertEqual(v1.format, 1)
        XCTAssertEqual(v1.settings.searchLimit, 80)
        XCTAssertEqual(v1.settings.appearance, "light")
        XCTAssertTrue(v1.favorites.isEmpty)
        XCTAssertTrue(v1.effectiveAccountEntries.isEmpty)
    }

    /// 2.4.0 C3: backups written before avatars existed carry no
    /// `accountAvatars` key and must still decode, with the field nil.
    func testBackupsWithoutAvatarFieldStillImport() throws {
        for fixture in [masterPlaintextV3, masterV2Profiles, masterV1Minimal] {
            XCTAssertFalse(fixture.contains("accountAvatars"))
            XCTAssertNil(try AppBackup.decode(Data(fixture.utf8)).accountAvatars)
        }
    }

    /// The same master file, encrypted by this branch's export, decrypts back
    /// to an identical backup (the path a user re-exporting would take).
    func testMasterBackupSurvivesEncryptionRoundTrip() throws {
        let plain = Data(masterPlaintextV3.utf8)
        let sealed = try BackupCrypto.encrypt(plain, password: "round3-legacy")
        let reopened = try AppBackup.decode(try BackupCrypto.decrypt(sealed, password: "round3-legacy"))
        let original = try AppBackup.decode(plain)
        XCTAssertEqual(reopened.settings, original.settings)
        XCTAssertEqual(reopened.effectiveAccountEntries, original.effectiveAccountEntries)
        XCTAssertEqual(reopened.deviceGUID, original.deviceGUID)
    }
}
