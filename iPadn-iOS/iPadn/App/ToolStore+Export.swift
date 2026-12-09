import Foundation
import UIKit
#if canImport(TestFlightKit)
import TestFlightKit
#endif

/// File-size phase of the ToolStore split (evaluation A1): backup export and
/// the diagnostics report moved out of the class body, so a change to either
/// no longer re-type-checks the 3,000-line file. Behaviour is unchanged: same
/// methods, same access, same output.
extension ToolStore {
    /// Writes settings, followed apps with their price records, kept
    /// versions, recent searches, and optionally full Apple account sessions (including cookies/tokens/passwords),
    /// device GUID, StoreProof records and custom account avatars to a file (password-encrypted with AES-256-GCM when required or supplied).
    func exportBackup(
        password: String? = nil,
        includeCredentials: Bool = true,
        allowPlaintextCredentials: Bool = false
    ) async throws -> URL {
        let flushedAccounts = includeCredentials ? apple.flushedAccountsForBackup() : []
        let sessions = includeCredentials ? AccountBackupService.sessions(from: flushedAccounts) : []
        let proofs = includeCredentials ? StoreProofStore.load().filter { !$0.value.identifier.isEmpty } : [:]
        let effectivePassword = (password?.isEmpty == false) ? password : nil
        let containsAccountCredentials = sessions.contains(where: \.hasAnyCredential)
        if includeCredentials && containsAccountCredentials && effectivePassword == nil && !allowPlaintextCredentials {
            throw AccountBackupError.emptyPassword
        }
        let avatars = AppBackup.avatarsForExport(
            includeCredentials: includeCredentials,
            accountIDs: flushedAccounts.map(\.id)
        ) { AccountAvatarStore.shared.exportEncodedAvatars(for: $0) }
        let backup = AppBackup(
            settings: settings,
            favorites: favorites,
            watch: watch,
            keptVersions: keptVersions,
            searchHistory: searchHistory,
            accountSessions: sessions.isEmpty ? nil : sessions,
            preferredActiveAccountID: sessions.isEmpty ? nil : apple.activeID,
            deviceGUID: includeCredentials ? apple.guid : nil,
            storeProofRecords: proofs.isEmpty ? nil : proofs,
            accountAvatars: avatars
        )
        // Avatars can push an encrypted backup past the 16 MB import limit
        // (8 MB of images is ~15.4 MB once base64-encoded twice); never write a
        // file that this app would then refuse to import.
        let fitted = try backup.encodedFittingImportLimit(
            maxPlaintextBytes: AppBackup.maxPlaintextBytes(encrypted: effectivePassword != nil)
        )
        if fitted.droppedAvatarCount > 0 {
            AppLog.warn("Backup export: left out \(fitted.droppedAvatarCount) custom avatar(s) to stay under the import size limit")
        }
        let plainData = fitted.data
        return try await Task.detached(priority: .userInitiated) {
            let outputData: Data
            if let effectivePassword {
                outputData = try BackupCrypto.encrypt(plainData, password: effectivePassword)
            } else {
                outputData = plainData
            }
            guard outputData.count <= AccountProfileBackup.maxImportBytes else {
                throw AccountBackupError.fileTooLarge
            }
            let day = Date().formatted(.iso8601.year().month().day())
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("iPadn-Backup-\(day)-\(UUID().uuidString.prefix(8)).json")
            try outputData.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return url
        }.value
    }

    func previewBackup(data rawData: Data) throws -> BackupInspectResult {
        let data = AccountProfileBackup.stripUTF8BOM(from: rawData)
        guard data.count <= AccountProfileBackup.maxImportBytes else {
            throw AccountBackupError.fileTooLarge
        }
        if EncryptedBackupEnvelope.isEncryptedEnvelope(data) {
            return .needsPassword(data)
        }
        return .ready(try inspectPlainBackup(data: data, wasEncrypted: false))
    }

    func decryptAndPreviewBackup(data: Data, password: String) async throws -> UnifiedBackupPreview {
        let decrypted = try await Task.detached(priority: .userInitiated) {
            try BackupCrypto.decrypt(data, password: password)
        }.value
        return try inspectPlainBackup(data: AccountProfileBackup.stripUTF8BOM(from: decrypted), wasEncrypted: true)
    }

    private func inspectPlainBackup(data rawData: Data, wasEncrypted: Bool) throws -> UnifiedBackupPreview {
        let data = AccountProfileBackup.stripUTF8BOM(from: rawData)
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           (object["schema"] as? String) == AccountProfileBackup.schemaIdentifier {
            let legacyAccounts = try AccountBackupService.preview(data: data, existing: apple.accounts)
            let entries = legacyAccounts.backup.accounts.map(AccountSessionEntry.init(from:))
            let split = AccountBackupService.partition(entries, existing: apple.accounts)
            return UnifiedBackupPreview(
                data: data,
                source: .legacyAccountsOnly,
                created: legacyAccounts.backup.created,
                favoritesCount: 0,
                accountEntries: entries,
                newAccountEntries: split.new,
                existingAccountEntries: split.existing,
                deviceGUID: nil,
                hasStoreProofs: false,
                wasEncrypted: wasEncrypted
            )
        }
        let backup = try AppBackup.decode(data)
        let entries = backup.effectiveAccountEntries
        let split = AccountBackupService.partition(entries, existing: apple.accounts)
        return UnifiedBackupPreview(
            data: data,
            source: .unified,
            created: backup.created,
            favoritesCount: backup.favorites.count,
            accountEntries: entries,
            newAccountEntries: split.new,
            existingAccountEntries: split.existing,
            deviceGUID: backup.deviceGUID,
            hasStoreProofs: !(backup.storeProofRecords?.isEmpty ?? true),
            wasEncrypted: wasEncrypted
        )
    }

    func exportDiagnostics() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("iPadn-Diagnostics.txt")
        let data = Data(diagnosticsText().utf8)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }
    /// Copies the diagnostics, for when the share sheet can't open
    /// (inside LiveContainer, for example).
    func copyDiagnostics() {
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: diagnosticsText()]], options: [.localOnly: true])
        infoMessage = AppText.text("已复制到剪贴板")
    }
    func diagnosticsText() -> String {
        let secrets = apple.accounts.flatMap { [$0.id, $0.dsid, $0.password, $0.passwordToken] }.filter { $0.count >= 4 }
        func cleanLines(_ raw: String) -> String {
            raw.components(separatedBy: .newlines)
                .map { DiagnosticRedactor.sanitize($0, secrets: secrets) }
                .joined(separator: "\n")
        }
        let installLog = InstallLog.shared.text.isEmpty ? "(empty)" : cleanLines(InstallLog.shared.text)
        let installMode: String = settings.nativeInstallation ? "native" : (settings.automaticInstallation ? "one-tap" : (settings.localInstallation ? "local certificate" : "proxy"))
        let appVersion: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let signingSummary: String = {
            let groupFlag = SigningCapability.state.isAvailable ? "yes" : "no"
            guard let profile = SigningCapability.profile else {
                return "none, app-group=\(groupFlag)"
            }
            let remaining: String
            if let days = profile.daysRemaining {
                remaining = days < 0 ? "expired" : "\(days)d"
            } else {
                remaining = "unknown"
            }
            return "expires=\(remaining), get-task-allow=\(profile.getTaskAllow ? "yes" : "no"), enterprise=\(profile.provisionsAllDevices ? "yes" : "no"), app-group=\(groupFlag)"
        }()
        let lines: [String] = [
            "iPadn " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""), "Platform: \(settings.store.platform.title)", "Region: \(settings.store.country)",
            "Jobs: \(downloads.jobs.count)", "Concurrent limit: \(settings.maxConcurrentDownloads)",
            "Version sources: \(settings.versionSources.filter(\.enabled).count)",
            "Task states: " + downloads.jobs.map { "\($0.id.uuidString.prefix(8)): \($0.status.rawValue)" }.joined(separator: ", "),
            "Installation: " + installMode,
            "Native installer: " + (NativeInstaller.isAvailable ? "linked" : "not linked") + ", pairing file: " + (NativeInstaller.hasPairingFile ? "yes" : "no"),
            "Signing profile: " + signingSummary,
            "Runs inside LiveContainer: " + (InstallLog.insideLiveContainer ? "yes" : "no"),
            "Proxy or VPN on: " + (LocalHostRecord.proxyOrVPNActive ? "yes" : "no"),
            "iOS " + UIDevice.current.systemVersion,
            "Last login (metadata only):", cleanLines(apple.loginDiagnostic),
            "Last update check (metadata only):", cleanLines(appUpdateDiagnostic),
            "Recent request failures (metadata only):", cleanLines(RequestFailureLog.text),
            "Crash & hang diagnostics (MetricKit / launch sentinel):", cleanLines(CrashDiagnosticsMonitor.shared.diagnosticsSummary()),
            "Installation server log:", installLog,
            "Recent app log (last 120 lines):", cleanLines(AppLog.recent(lines: 120)),
            "Contains no credentials, cookies, Apple account names or download URLs."
        ]
        return lines.joined(separator: "\n")
    }
}
