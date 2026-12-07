import Foundation
import Security

/// Storage behind `KeychainStore`. The real one talks to the Security
/// framework; tests inject an in-memory one to simulate a locked device.
protocol KeychainBackend {
    /// `nil` only when the item does not exist. Any other failure (for example
    /// errSecInteractionNotAllowed before the first unlock) throws.
    func read(account: String) throws -> Data?
    func write(account: String, data: Data) throws
    func delete(account: String)
    /// Marks the pre-split aggregate item device-only, best effort.
    func tighten(account: String)
}

struct KeychainReadError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? { AppText.text("无法读取账号钥匙串（\(status)），请解锁设备后重试") }
}

struct SystemKeychainBackend: KeychainBackend {
    private var service: String {
        (Bundle.main.bundleIdentifier ?? "iPadn") + (LocalResources.isPreview ? ".preview.accounts" : ".accounts")
    }
    private func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    func read(account: String) throws -> Data? {
        var request = query(account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainReadError(status: status) }
        return data
    }
    func write(account: String, data: Data) throws {
        // ThisDeviceOnly + no iCloud Keychain sync: account cookies and tokens
        // must never travel to another device through a backup or keychain sync.
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]
        let status = SecItemUpdate(query(account: account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account: account); attributes.forEach { item[$0.key] = $0.value }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw ToolError.message(AppText.text("无法保存账号钥匙串（\(added)）")) }
        } else if status != errSecSuccess {
            throw ToolError.message(AppText.text("无法更新账号钥匙串（\(status)）"))
        }
    }
    func delete(account: String) {
        SecItemDelete(query(account: account) as CFDictionary)
    }
    func tighten(account: String) {
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]
        let status = SecItemUpdate(query(account: account) as CFDictionary, attributes as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            AppLog.warn("legacy account keychain item could not be marked device-only (\(status))")
        }
    }
}

enum KeychainStore {
    /// Replaced only by tests.
    nonisolated(unsafe) static var backend: KeychainBackend = SystemKeychainBackend()

    /// One Keychain item per Apple account, plus a tiny order index. A single
    /// corrupt account can no longer take down every saved account.
    static let indexAccount = "acct-index"
    static func accountKey(_ id: String) -> String { "acct:" + id }

    /// Throws whenever the Keychain cannot be read (device locked, item
    /// unreadable, index damaged). It never answers "no accounts" for a read
    /// failure and never deletes anything unless the new layout was read in
    /// full: an empty answer here is later saved over the real accounts.
    static func load() throws -> [AppleAccount] {
        let decoder = JSONDecoder()
        var order: [String] = []
        if let data = try backend.read(account: indexAccount) {
            do { order = try decoder.decode([String].self, from: data) }
            catch {
                AppLog.error("keychain account index unreadable: \(error.localizedDescription)")
                throw ToolError.message(AppText.text("本机账号记录无法读取，原记录已保留。请在设置中导出诊断信息。"))
            }
        }
        backend.tighten(account: LocalResources.accounts)
        if order.isEmpty {
            guard let data = try backend.read(account: LocalResources.accounts) else { return [] }
            let legacy: [AppleAccount]
            do { legacy = try decoder.decode([AppleAccount].self, from: data) }
            catch {
                AppLog.error("legacy account store unreadable: \(error.localizedDescription)")
                throw ToolError.message(AppText.text("本机账号记录无法读取，原记录已保留。请在设置中导出诊断信息。"))
            }
            // One-time migration from the single-item layout. The legacy item
            // is removed by `save` only after every new item and the index
            // were written; if that fails it is still there next launch.
            do {
                try save(legacy)
            } catch {
                AppLog.error("keychain migration failed: \(error.localizedDescription)")
            }
            return legacy
        }
        var accounts: [AppleAccount] = []
        for id in order {
            guard let data = try backend.read(account: accountKey(id)) else {
                AppLog.warn("keychain account \(AppLog.fingerprint(id)) missing from the index")
                continue
            }
            do {
                accounts.append(try decoder.decode(AppleAccount.self, from: data))
            } catch {
                // Isolate the damaged account instead of failing every account.
                AppLog.error("keychain account \(AppLog.fingerprint(id)) unreadable: \(error.localizedDescription)")
            }
        }
        // The index and every listed item were read: the aggregate item is no
        // longer authoritative, drop it so old data cannot come back from a
        // backup next to the per-account items.
        backend.delete(account: LocalResources.accounts)
        return accounts
    }
    static func save(_ accounts: [AppleAccount]) throws {
        let encoder = JSONEncoder()
        // Read the previous index first: if the Keychain cannot be read, stop
        // before writing anything rather than guess which items to remove.
        let previousData = try backend.read(account: indexAccount)
        var kept = Set<String>()
        for account in accounts {
            let id = account.id
            kept.insert(id)
            try backend.write(account: accountKey(id), data: try encoder.encode(account))
        }
        try backend.write(account: indexAccount, data: try encoder.encode(accounts.map(\.id)))
        // Drop items for accounts removed since the last save.
        if let previousData, let previous = try? JSONDecoder().decode([String].self, from: previousData) {
            for id in previous where !kept.contains(id) { backend.delete(account: accountKey(id)) }
        }
        // The legacy aggregate item is no longer authoritative.
        backend.delete(account: LocalResources.accounts)
    }
}

enum StoreProofStore {
    private static let maxEntries = 8
    private static var service: String {
        (Bundle.main.bundleIdentifier ?? "iPadn") + (LocalResources.isPreview ? ".preview.storeproof" : ".storeproof")
    }
    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "store-proof-v1"]
    }
    static func load() -> [String: StoreProofRecord] {
        var request = query()
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let decoded = try? JSONDecoder().decode([String: StoreProofRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }
    static func save(_ records: [String: StoreProofRecord]) {
        let trimmed: [String: StoreProofRecord]
        if records.count > maxEntries {
            let kept = records.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(maxEntries)
            trimmed = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        } else {
            trimmed = records
        }
        guard let data = try? JSONEncoder().encode(trimmed) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]
        let status = SecItemUpdate(query() as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(); attributes.forEach { item[$0.key] = $0.value }
            _ = SecItemAdd(item as CFDictionary, nil)
        }
    }
}
