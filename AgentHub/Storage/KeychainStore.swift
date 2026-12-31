import CryptoKit
import Foundation
import Security

enum KeychainStoreError: LocalizedError {
    case encodingFailed
    case missingEntitlementFallbackUsed
    case unhandledStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "密钥编码失败。"
        case .missingEntitlementFallbackUsed:
            return "当前自签环境 Keychain 返回 -34018，已自动切换至沙盒本地加密兜底存储。"
        case .unhandledStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain 错误 (\(status))：\(message)"
            }
            return "Keychain 错误码：\(status)"
        }
    }
}

/// 自签安全 Keychain 存储：严禁设置 kSecAttrAccessGroup 以兼容免费 7 天签与 TrollStore。
/// 当极端重签环境返回 errSecMissingEntitlement (-34018) 时，自动降级至受 iOS 文件保护的沙盒加密存储，不写入 UserDefaults。
final class KeychainStore: @unchecked Sendable {
    static let shared = KeychainStore()

    private let service = "com.agenthub.ios.apikeys"
    private let lock = NSLock()

    private(set) var isUsingFallbackVault: Bool = false
    private(set) var lastStatusMessage: String?

    private init() {}

    @discardableResult
    func saveAPIKey(_ key: String, for profileID: UUID) throws -> Bool {
        let account = profileID.uuidString
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            deleteAPIKey(for: profileID)
            return true
        }

        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainStoreError.encodingFailed
        }

        lock.lock()
        defer { lock.unlock() }

        // 注意：绝不添加 kSecAttrAccessGroup，防止自签环境报 -34018
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }

        if status == errSecSuccess {
            isUsingFallbackVault = false
            lastStatusMessage = nil
            removeFromFallbackVault(account: account)
            return true
        }

        if status == errSecMissingEntitlement {
            isUsingFallbackVault = true
            lastStatusMessage = KeychainStoreError.missingEntitlementFallbackUsed.localizedDescription
            try saveToFallbackVault(account: account, value: trimmed)
            return false
        }

        // 其他非预期 Keychain 错误时也提供沙盒加密兜底，并记录诊断信息
        lastStatusMessage = KeychainStoreError.unhandledStatus(status).localizedDescription
        try saveToFallbackVault(account: account, value: trimmed)
        return false
    }

    func loadAPIKey(for profileID: UUID) -> String? {
        let account = profileID.uuidString

        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecSuccess,
           let data = result as? Data,
           let key = String(data: data, encoding: .utf8),
           !key.isEmpty {
            return key
        }

        if status == errSecMissingEntitlement {
            isUsingFallbackVault = true
            lastStatusMessage = KeychainStoreError.missingEntitlementFallbackUsed.localizedDescription
        }

        return loadFromFallbackVault(account: account)
    }

    func hasAPIKey(for profileID: UUID) -> Bool {
        guard let key = loadAPIKey(for: profileID) else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func deleteAPIKey(for profileID: UUID) {
        let account = profileID.uuidString

        lock.lock()
        defer { lock.unlock() }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        removeFromFallbackVault(account: account)
    }

    // MARK: - Local Encrypted Fallback Vault (Only used when Keychain returns -34018 or fails)

    private var vaultDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("AgentHub/Vault", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var vaultFileURL: URL {
        vaultDirectoryURL.appendingPathComponent(".keys.enc")
    }

    private var vaultKeyURL: URL {
        vaultDirectoryURL.appendingPathComponent(".master.key")
    }

    private func loadOrCreateMasterKey() throws -> SymmetricKey {
        if let keyData = try? Data(contentsOf: vaultKeyURL), keyData.count == 32 {
            return SymmetricKey(data: keyData)
        }
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        try raw.write(to: vaultKeyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = vaultKeyURL
        try? mutableURL.setResourceValues(resourceValues)
        return key
    }

    private func readFallbackDictionary() -> [String: String] {
        guard let encrypted = try? Data(contentsOf: vaultFileURL),
              let key = try? loadOrCreateMasterKey(),
              let sealedBox = try? AES.GCM.SealedBox(combined: encrypted),
              let decrypted = try? AES.GCM.open(sealedBox, using: key),
              let dict = try? JSONDecoder().decode([String: String].self, from: decrypted) else {
            return [:]
        }
        return dict
    }

    private func writeFallbackDictionary(_ dict: [String: String]) throws {
        let key = try loadOrCreateMasterKey()
        let plain = try JSONEncoder().encode(dict)
        let sealed = try AES.GCM.seal(plain, using: key)
        guard let combined = sealed.combined else {
            throw KeychainStoreError.encodingFailed
        }
        try combined.write(to: vaultFileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = vaultFileURL
        try? mutableURL.setResourceValues(resourceValues)
    }

    private func saveToFallbackVault(account: String, value: String) throws {
        var dict = readFallbackDictionary()
        dict[account] = value
        try writeFallbackDictionary(dict)
    }

    private func loadFromFallbackVault(account: String) -> String? {
        readFallbackDictionary()[account]
    }

    private func removeFromFallbackVault(account: String) {
        var dict = readFallbackDictionary()
        guard dict.removeValue(forKey: account) != nil else { return }
        try? writeFallbackDictionary(dict)
    }
}
