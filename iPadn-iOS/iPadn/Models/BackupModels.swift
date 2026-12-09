import Foundation
import SwiftUI
import UIKit

// Pure backup and navigation models, kept out of ToolStore.swift so the
// compiler type-checks a much smaller file per expression.

struct SearchHistoryItem: Codable, Identifiable {
    var id: String { term }
    var term: String
    var count: Int
    var lastUsed: Date
}

/// Settings, followed apps, and full portable Apple account sessions (including cookies,
/// tokens, passwords, device GUID, and StoreProof records) in one file,
/// to carry over before changing signing certificates or switching devices.
struct AppBackup: Codable {
    static let currentFormat = 3
    var format = AppBackup.currentFormat
    var app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    var created = Date()
    var settings: ToolSettings
    var favorites: [StoreApp]
    var watch: [String: WatchRecord]
    var keptVersions: [String: String]
    var searchHistory: [SearchHistoryItem]
    /// v2 legacy non-sensitive profiles (decoded for backwards compatibility).
    var accountProfiles: [AccountProfileEntry]? = nil
    /// v3 full portable Apple account entries including cookies, tokens, DSIDs, and passwords.
    var accountSessions: [AccountSessionEntry]? = nil
    var preferredActiveAccountID: String? = nil
    var deviceGUID: String? = nil
    var storeProofRecords: [String: StoreProofRecord]? = nil
    /// Optional custom account avatars (normalized account ID -> base64 PNG/JPEG).
    var accountAvatars: [String: String]? = nil

    var effectiveAccountEntries: [AccountSessionEntry] {
        if let sessions = accountSessions, !sessions.isEmpty {
            return sessions
        }
        if let profiles = accountProfiles, !profiles.isEmpty {
            return profiles.map(AccountSessionEntry.init(from:))
        }
        return []
    }

    var includesSensitiveCredentials: Bool {
        effectiveAccountEntries.contains(where: \.hasAnyCredential)
            || deviceGUID != nil
            || !(storeProofRecords?.isEmpty ?? true)
    }

    private enum CodingKeys: String, CodingKey {
        case format, app, created, settings, favorites, watch, keptVersions, searchHistory
        case accountProfiles, accountSessions, preferredActiveAccountID, deviceGUID, storeProofRecords, accountAvatars
    }

    init(
        format: Int = AppBackup.currentFormat,
        app: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        created: Date = Date(),
        settings: ToolSettings,
        favorites: [StoreApp],
        watch: [String: WatchRecord],
        keptVersions: [String: String],
        searchHistory: [SearchHistoryItem],
        accountProfiles: [AccountProfileEntry]? = nil,
        accountSessions: [AccountSessionEntry]? = nil,
        preferredActiveAccountID: String? = nil,
        deviceGUID: String? = nil,
        storeProofRecords: [String: StoreProofRecord]? = nil,
        accountAvatars: [String: String]? = nil
    ) {
        self.format = format
        self.app = app
        self.created = created
        self.settings = settings
        self.favorites = favorites
        self.watch = watch
        self.keptVersions = keptVersions
        self.searchHistory = searchHistory
        self.accountProfiles = accountProfiles
        self.accountSessions = accountSessions
        self.preferredActiveAccountID = preferredActiveAccountID
        self.deviceGUID = deviceGUID
        self.storeProofRecords = storeProofRecords
        self.accountAvatars = accountAvatars
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.format = try container.decode(Int.self, forKey: .format)
        self.app = try container.decodeIfPresent(String.self, forKey: .app) ?? ""
        self.created = try container.decodeIfPresent(Date.self, forKey: .created) ?? Date.distantPast
        self.settings = try container.decode(ToolSettings.self, forKey: .settings)
        self.favorites = try container.decodeIfPresent([StoreApp].self, forKey: .favorites) ?? []
        self.watch = try container.decodeIfPresent([String: WatchRecord].self, forKey: .watch) ?? [:]
        self.keptVersions = try container.decodeIfPresent([String: String].self, forKey: .keptVersions) ?? [:]
        self.searchHistory = try container.decodeIfPresent([SearchHistoryItem].self, forKey: .searchHistory) ?? []
        self.accountProfiles = try container.decodeIfPresent([AccountProfileEntry].self, forKey: .accountProfiles)
        self.accountSessions = try container.decodeIfPresent([AccountSessionEntry].self, forKey: .accountSessions)
        self.preferredActiveAccountID = try container.decodeIfPresent(String.self, forKey: .preferredActiveAccountID)
        self.deviceGUID = try container.decodeIfPresent(String.self, forKey: .deviceGUID)
        self.storeProofRecords = try container.decodeIfPresent([String: StoreProofRecord].self, forKey: .storeProofRecords)
        self.accountAvatars = try container.decodeIfPresent([String: String].self, forKey: .accountAvatars)
    }

    static func decode(_ rawData: Data) throws -> AppBackup {
        let data = AccountProfileBackup.stripUTF8BOM(from: rawData)
        guard data.count <= AccountProfileBackup.maxImportBytes else {
            throw ToolError.message(AppText.text("备份文件过大，请确认它是有效的 iPadn 备份文件。"))
        }
        if EncryptedBackupEnvelope.isEncryptedEnvelope(data) {
            throw AccountBackupError.encryptedPasswordRequired
        }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let kind = object["kind"] as? String, ["encrypted", "vault", "secrets"].contains(kind.lowercased()) {
                throw AccountBackupError.encryptedUnsupported
            }
            if object["sealedBox"] != nil || object["cipher"] != nil {
                throw AccountBackupError.encryptedUnsupported
            }
            if let rawFormat = object["format"] as? Int, rawFormat > currentFormat {
                throw ToolError.message(AppText.text("这个备份来自更新版本的 iPadn，请先更新 iPadn。"))
            }
        }
        let decoder = AccountProfileBackup.makeFlexibleJSONDecoder()
        var backup: AppBackup
        do {
            backup = try decoder.decode(AppBackup.self, from: data)
        } catch let backupError as AccountBackupError {
            throw backupError
        } catch {
            RequestFailureLog.record(nil, status: nil, error: error, stage: "backup-decode")
            throw ToolError.message(AppText.text("这不是有效的 iPadn 备份文件。"))
        }
        guard backup.format >= 1 else {
            throw ToolError.message(AppText.text("这不是有效的 iPadn 备份文件。"))
        }
        guard backup.format <= currentFormat else {
            throw ToolError.message(AppText.text("这个备份来自更新版本的 iPadn，请先更新 iPadn。"))
        }
        if let rawSessions = backup.accountSessions {
            let cleanSessions = try AccountBackupService.deduplicatedSessions(from: rawSessions)
            backup.accountSessions = cleanSessions.isEmpty ? nil : cleanSessions
        }
        if let rawProfiles = backup.accountProfiles {
            let clean = try AccountBackupService.deduplicatedEntries(from: rawProfiles)
            backup.accountProfiles = clean.isEmpty ? nil : clean
        }
        let trimmedActive = backup.preferredActiveAccountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        backup.preferredActiveAccountID = trimmedActive?.isEmpty == true ? nil : trimmedActive
        backup.deviceGUID = AccountBackupService.normalizedDeviceGUID(backup.deviceGUID)
        backup.storeProofRecords = AccountBackupService.sanitizedStoreProofRecords(backup.storeProofRecords)
        return backup
    }
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
    /// The backup's followed apps first, then the ones only this install has.
    static func merged(_ imported: [StoreApp], with existing: [StoreApp]) -> [StoreApp] {
        let ids = Set(imported.map(\.id))
        var seen = Set<String>()
        return (imported + existing.filter { !ids.contains($0.id) }).filter { seen.insert($0.id).inserted }
    }
}

extension AppBackup {
    /// Custom avatars belong to Apple accounts, so they travel only with a
    /// backup that also carries the accounts (`includeCredentials`). A
    /// credential-free export never reads the avatar store and writes no
    /// `accountAvatars` key. Returns nil when there is nothing to write.
    static func avatarsForExport(
        includeCredentials: Bool,
        accountIDs: [String],
        exporter: ([String]) -> [String: String]
    ) -> [String: String]? {
        guard includeCredentials, !accountIDs.isEmpty else { return nil }
        let avatars = exporter(accountIDs)
        return avatars.isEmpty ? nil : avatars
    }

    /// Largest JSON plaintext that `importBackup` still accepts once written.
    /// Encrypted files are a pretty-printed envelope whose `payload` is the
    /// base64 of plaintext + 28 bytes (GCM nonce and tag); base64 grows 4/3 and
    /// JSONEncoder escapes "/" (about 1 in 64 characters of random bytes, budgeted
    /// here as 1 in 32), plus at most a few hundred bytes for the other fields.
    static func maxPlaintextBytes(encrypted: Bool, importLimit: Int = AccountProfileBackup.maxImportBytes) -> Int {
        guard encrypted else { return importLimit }
        let payloadCharacters = max(0, importLimit - 4096) * 32 / 33
        return max(0, payloadCharacters / 4 * 3 - 28)
    }

    /// Encodes the backup so the written file stays importable: when it is over
    /// `maxPlaintextBytes`, the largest custom avatars are dropped first (they are
    /// the only optional bulk) and the rest is kept. Throws `fileTooLarge` rather
    /// than return a backup this app would refuse to import.
    func encodedFittingImportLimit(maxPlaintextBytes: Int) throws -> (data: Data, droppedAvatarCount: Int) {
        var candidate = self
        var data = try candidate.encoded()
        var dropped = 0
        while data.count > maxPlaintextBytes, var avatars = candidate.accountAvatars, !avatars.isEmpty {
            var excess = data.count - maxPlaintextBytes
            let largestFirst = avatars.sorted { lhs, rhs in
                lhs.value.utf8.count != rhs.value.utf8.count
                    ? lhs.value.utf8.count > rhs.value.utf8.count
                    : lhs.key < rhs.key
            }
            for (key, value) in largestFirst where excess > 0 {
                avatars.removeValue(forKey: key)
                excess -= key.utf8.count + value.utf8.count
                dropped += 1
            }
            candidate.accountAvatars = avatars.isEmpty ? nil : avatars
            data = try candidate.encoded()
        }
        guard data.count <= maxPlaintextBytes else { throw AccountBackupError.fileTooLarge }
        return (data, dropped)
    }
}

struct UnifiedBackupPreview: Equatable {
    enum Source: Equatable {
        case unified
        case legacyAccountsOnly
    }

    let data: Data
    let source: Source
    let created: Date
    let favoritesCount: Int
    let accountEntries: [AccountSessionEntry]
    let newAccountEntries: [AccountSessionEntry]
    let existingAccountEntries: [AccountSessionEntry]
    let deviceGUID: String?
    let hasStoreProofs: Bool
    let wasEncrypted: Bool

    var includesSettingsAndFollowed: Bool { source == .unified }
    var duplicateAccountCount: Int { existingAccountEntries.count }
    var includesSensitiveCredentials: Bool {
        accountEntries.contains(where: \.hasAnyCredential) || deviceGUID != nil || hasStoreProofs
    }
    var credentialReadyCount: Int { accountEntries.filter(\.hasValidSession).count }
}

enum BackupInspectResult: Equatable {
    case ready(UnifiedBackupPreview)
    case needsPassword(Data)
}

struct UndoNotice: Identifiable {
    /// How long the undo stays offered.
    static let duration: TimeInterval = 5
    var id = UUID()
    var revision = 1
    var created = Date()
    let message: String
    let restore: (UndoNotice) -> Void
}

/// Stable identity of a bottom-bar page. `TabView` and `NavigationSplitView`
/// bind directly to `TabID`, while `selection` stays derived from the active
/// `tabOrder` for vector-icon indexing and legacy integer callers.
enum TabID: String, CaseIterable, Hashable, Sendable {
    case search, downloads, packages, purchased, accounts
}

enum AccountRoute: Hashable, Codable {
    case login
    case reauthenticate(String)
    case installedApps
    case wifiTransfer
    case testFlight
    case settings(SettingsView.Page)
    case searchRegions
    case installation
    case credentials
    case storage
    case versionSource(UUID)
    case appUpdate
    case support
}

struct ExternalDownloadPrompt: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var displayURL: String {
        let raw = url.absoluteString
        return raw.count > 160 ? String(raw.prefix(157)) + "…" : raw
    }
}
