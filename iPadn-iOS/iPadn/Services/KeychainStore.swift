import Foundation
import Security

enum KeychainStore {
    private static var service: String {
        (Bundle.main.bundleIdentifier ?? "iPadn") + (LocalResources.isPreview ? ".preview.accounts" : ".accounts")
    }
    /// One Keychain item per Apple account, plus a tiny order index. A single
    /// corrupt account can no longer take down every saved account.
    private static let indexAccount = "acct-index"
    private static func accountKey(_ id: String) -> String { "acct:" + id }
    private static func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    private static func read(account: String) -> Data? {
        var request = query(account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }
    private static func write(account: String, data: Data) throws {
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
    private static func delete(account: String) {
        SecItemDelete(query(account: account) as CFDictionary)
    }
    /// The pre-split layout kept every account in one item. Make sure it is
    /// device-only too before it is migrated, and remove it once the per-account
    /// items exist.
    private static func tightenLegacyItem() {
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]
        let status = SecItemUpdate(query(account: LocalResources.accounts) as CFDictionary, attributes as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            AppLog.warn("legacy account keychain item could not be marked device-only (\(status))")
        }
    }

    private static func legacyAccounts() -> [AppleAccount]? {
        guard let data = read(account: LocalResources.accounts) else { return nil }
        return try? JSONDecoder().decode([AppleAccount].self, from: data)
    }
    static func load() throws -> [AppleAccount] {
        var order: [String] = []
        if let data = read(account: indexAccount),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            order = decoded
        }
        tightenLegacyItem()
        if order.isEmpty, let legacy = legacyAccounts() {
            // One-time migration from the single-item layout.
            order = legacy.map(\.id)
            do {
                try save(legacy)
            } catch {
                AppLog.error("keychain migration failed: \(error.localizedDescription)")
                return legacy
            }
            return legacy
        }
        // The aggregate item is no longer authoritative: drop it so old data
        // cannot be restored from a backup next to the per-account items.
        delete(account: LocalResources.accounts)
        var accounts: [AppleAccount] = []
        for id in order {
            guard let data = read(account: accountKey(id)) else { continue }
            do {
                accounts.append(try JSONDecoder().decode(AppleAccount.self, from: data))
            } catch {
                // Isolate the damaged account instead of failing every account.
                AppLog.error("keychain account \(AppLog.fingerprint(id)) unreadable: \(error.localizedDescription)")
            }
        }
        return accounts
    }
    static func save(_ accounts: [AppleAccount]) throws {
        let encoder = JSONEncoder()
        var kept = Set<String>()
        for account in accounts {
            let id = account.id
            kept.insert(id)
            try write(account: accountKey(id), data: try encoder.encode(account))
        }
        // Drop items for accounts removed since the last save.
        if let data = read(account: indexAccount),
           let previous = try? JSONDecoder().decode([String].self, from: data) {
            for id in previous where !kept.contains(id) { delete(account: accountKey(id)) }
        }
        if let data = try? encoder.encode(accounts.map(\.id)) {
            try write(account: indexAccount, data: data)
        }
        // The legacy aggregate item is no longer authoritative.
        delete(account: LocalResources.accounts)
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
