import Foundation
import Security

/// Installation TLS material is separate from Apple accounts and never stored in preferences.
enum InstallationCertificate {
    private struct Stored: Codable {
        let data: Data
        let password: String
        var localRoot: Data?
        var localIdentifier: UUID?
        /// PKCS#1 CA private key for a device-created (not imported) root, so the
        /// leaf can be renewed without a new trust profile. Never exported.
        var localCAKey: Data?
        /// When the local leaf was last signed, so renewal can happen before it
        /// expires instead of at the first failed install.
        var localIssuedAt: Date?
    }
    // Security identities/certificates are immutable here; each validation creates its own trust object.
    struct Identity: @unchecked Sendable {
        let identity: SecIdentity
        let certificates: [SecCertificate]
        let name: String
        func validateAsync(host: String) async throws {
            try await Task.detached(priority: .userInitiated) { try self.validate(host: host) }.value
        }
        func validate(host: String) throws {
            var trust: SecTrust?
            let policy = SecPolicyCreateSSL(true, host as CFString)
            guard SecTrustCreateWithCertificates(certificates as CFArray, policy, &trust) == errSecSuccess,
                  let trust else { throw ToolError.message(AppText.text("无法检查安装证书")) }
            SecTrustSetNetworkFetchAllowed(trust, false)
            var error: CFError?
            guard SecTrustEvaluateWithError(trust, &error) else {
                let code = error.map { CFErrorGetCode($0) } ?? 0
                if code == Int(errSecHostNameMismatch) || code == Int(errSecCertificateExpired) { throw CheckFailure.outdated }
                throw CheckFailure.untrusted
            }
        }
    }
    /// Why the system would refuse the certificate.
    enum CheckFailure: LocalizedError {
        /// Doesn't name the service address, or has expired: a new one is needed.
        case outdated
        /// Its CA isn't trusted on this device (yet).
        case untrusted
        var errorDescription: String? {
            switch self {
            case .outdated: return AppText.text("安装证书已过期或不包含服务地址，请重新创建或导入证书。")
            case .untrusted: return AppText.text("安装证书还没有被信任。请在「设置 › 通用 › 关于本机 › 证书信任设置」中开启对应 CA 的信任。")
            }
        }
    }
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "iPadn") + (LocalResources.isPreview ? ".preview.installation" : ".installation"),
         kSecAttrAccount as String: "local-tls"]
    }
    static func importPKCS12(_ data: Data, password: String) throws -> Identity {
        guard data.count <= 2 * 1024 * 1024 else { throw ToolError.message(AppText.text("证书文件超过 2 MB")) }
        var result: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]], let item = items.first,
              let value = item[kSecImportItemIdentity as String], CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
            throw ToolError.message(AppText.text("无法导入证书，请检查密码是否正确"))
        }
        let identity = value as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else {
            throw ToolError.message(AppText.text("证书无效"))
        }
        let rawChain = item[kSecImportItemCertChain as String] as? [SecCertificate]
        let chain = (rawChain?.isEmpty == false) ? rawChain! : [certificate]
        return Identity(identity: identity, certificates: chain, name: SecCertificateCopySubjectSummary(certificate) as String? ?? AppText.text("本地安装证书"))
    }
    #if DEBUG
    // Visual preview / UI tests run unsigned, where the simulator keychain
    // is unavailable (errSecMissingEntitlement). Keep their data in memory.
    private static var previewStorage: Data?
    #endif
    private static func stored() throws -> Stored? {
        #if DEBUG
        if LocalResources.isPreview { return try previewStorage.map { try JSONDecoder().decode(Stored.self, from: $0) } }
        #endif
        var request = query; request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw ToolError.message(AppText.text("无法读取安装证书（\(status)），请解锁设备后重试")) }
        return try JSONDecoder().decode(Stored.self, from: data)
    }
    static func load() throws -> Identity? {
        guard let saved = try stored() else { return nil }
        return try importPKCS12(saved.data, password: saved.password)
    }
    static func localProfile() throws -> Data? {
        guard let saved = try stored(), let root = saved.localRoot, let id = saved.localIdentifier else { return nil }
        return try LocalInstallationIdentityFactory.Material(pkcs12: saved.data, password: saved.password, rootCertificate: root, identifier: id).profile()
    }
    /// Serializes read-renew-write of the stored identity, so a background
    /// renewal can't overwrite a certificate created or imported meanwhile.
    private static let writeLock = NSRecursiveLock()
    static func save(data: Data, password: String, localRoot: Data? = nil, localIdentifier: UUID? = nil,
                     localCAKey: Data? = nil, localIssuedAt: Date? = nil) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        _ = try importPKCS12(data, password: password)
        if localCAKey == nil, let previous = try? stored(), previous.localIdentifier == localIdentifier,
           let carried = previous.localCAKey {
            // Keep an existing CA key when only the leaf is replaced.
            return try save(data: data, password: password, localRoot: localRoot, localIdentifier: localIdentifier,
                            localCAKey: carried, localIssuedAt: localIssuedAt ?? previous.localIssuedAt)
        }
        let encoded = try JSONEncoder().encode(Stored(data: data, password: password, localRoot: localRoot,
                                                      localIdentifier: localIdentifier, localCAKey: localCAKey,
                                                      localIssuedAt: localIssuedAt))
        #if DEBUG
        if LocalResources.isPreview { previewStorage = encoded; return }
        #endif
        let attributes: [String: Any] = [kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; attributes.forEach { item[$0.key] = $0.value }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw ToolError.message(AppText.text("无法保存安装证书（\(added)）")) }
        } else if status != errSecSuccess { throw ToolError.message(AppText.text("无法更新安装证书（\(status)）")) }
    }

    /// True when this device created the root CA and still holds its key.
    static var canRenewLeaf: Bool {
        (try? stored())?.localCAKey != nil
    }

    /// Re-signs the leaf certificate for the current host list using the stored CA
    /// key. The trusted root profile stays valid, so users do not reinstall it.
    @discardableResult
    static func renewLocalIdentity(extraHosts: [String] = []) throws -> Identity? {
        writeLock.lock(); defer { writeLock.unlock() }
        guard let saved = try stored(), let caKey = saved.localCAKey,
              let root = saved.localRoot, let id = saved.localIdentifier else { return nil }
        let material = try LocalInstallationIdentityFactory.renewServerIdentity(
            caKey: caKey, caCertificate: root, identifier: id, extraHosts: extraHosts)
        try save(data: material.pkcs12, password: material.password, localRoot: root,
                 localIdentifier: id, localCAKey: caKey, localIssuedAt: Date())
        return try importPKCS12(material.pkcs12, password: material.password)
    }

    /// True when the local leaf was signed long enough ago (or before this
    /// version recorded the date) that renewing now beats failing during an
    /// install. Leaves older than 11 months of their 12-month life are due.
    static func localRenewalDue(within days: Int = 30) -> Bool {
        guard let saved = try? stored(), saved.localCAKey != nil else { return false }
        guard let issued = saved.localIssuedAt else { return true }
        return Date().timeIntervalSince(issued) >= Double(365 - days) * 86_400
    }

    /// Renews the leaf from the stored CA key when it is nearly expired. Safe to
    /// call off the main thread at launch; returns true when a new leaf was
    /// written. The trusted root profile stays valid, so nothing is reinstalled.
    @discardableResult
    static func renewLocalIdentityIfDue(extraHosts: [String] = []) -> Bool {
        writeLock.lock(); defer { writeLock.unlock() }
        guard localRenewalDue() else { return false }
        do {
            let renewed = try renewLocalIdentity(extraHosts: extraHosts) != nil
            if renewed { AppLog.info("installation leaf renewed from stored CA key") }
            return renewed
        } catch {
            AppLog.warn("installation leaf renewal failed: \(error.localizedDescription)")
            return false
        }
    }

    /// When the current local leaf was signed, for the settings page.
    static var localIssuedAt: Date? { (try? stored())?.localIssuedAt }

    /// Host names to add to a device-created leaf for the configured install
    /// address. The default address is already in the built-in SAN list.
    static func extraHosts(for configuredHost: String) -> [String] {
        let host = configuredHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (host.isEmpty || host == ManifestBuilder.defaultLocalHost) ? [] : [host]
    }

    /// Whether the leaf in `pkcs12` is valid for `host` when chained to `root`
    /// (the device-created CA), independent of whether the user has trusted
    /// that CA yet. False for an expired leaf or a host missing from the SAN.
    static func leaf(_ pkcs12: Data, password: String, root: Data, covers host: String) -> Bool {
        guard let identity = try? importPKCS12(pkcs12, password: password),
              let anchor = SecCertificateCreateWithData(nil, root as CFData) else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(identity.certificates as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust else { return false }
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        SecTrustSetNetworkFetchAllowed(trust, false)
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// The install address changed (settings page, backup import, or an
    /// earlier version that never renewed): if this device created the CA and
    /// the current leaf does not cover the address, re-sign the leaf so it
    /// does. The trusted root profile stays valid. Imported certificates are
    /// left alone (no CA key). Returns true when a new leaf was written.
    @discardableResult
    static func renewLocalIdentityIfHostUncovered(_ configuredHost: String) -> Bool {
        writeLock.lock(); defer { writeLock.unlock() }
        guard let host = try? ManifestBuilder.localHost(configuredHost),
              let saved = try? stored(), saved.localCAKey != nil, let root = saved.localRoot,
              !leaf(saved.data, password: saved.password, root: root, covers: host) else { return false }
        do {
            let renewed = try renewLocalIdentity(extraHosts: extraHosts(for: host)) != nil
            if renewed { AppLog.info("installation leaf renewed for a changed install address") }
            return renewed
        } catch {
            AppLog.warn("installation leaf renewal for changed address failed: \(error.localizedDescription)")
            return false
        }
    }
}
