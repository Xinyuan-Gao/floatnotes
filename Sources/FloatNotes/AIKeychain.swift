import Foundation
import Security

enum AIKeychain {
    struct CredentialError: LocalizedError {
        var errorDescription: String? { L10n.text("无法读取或保存 API Key，请检查钥匙串访问权限。") }
    }

    private static let activeAccount = "active"
    private static let testFilePath = ProcessInfo.processInfo.environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"]
    private static let lock = NSLock()
    private final class Revision: @unchecked Sendable { var value: UInt64 = 0 }
    private static let credentialRevision = Revision()
    static var revision: UInt64 { lock.withLock { credentialRevision.value } }
    private static let service = (Bundle.main.bundleIdentifier ?? "com.xy.floatnotes") + ".ai"

    static func load(legacyOrigin: String?, migrateLegacyCredential: Bool = true) throws -> String {
        try lock.withLock {
            // 已保存的空值表示用户主动清空，避免再次迁回旧版凭据。
            if let active = try load(account: activeAccount) { return active }
            guard let legacyOrigin, let key = try load(account: legacyOrigin), !key.isEmpty else { return "" }
            if migrateLegacyCredential { try save(key, account: activeAccount) }
            return key
        }
    }

    static func save(_ value: String) throws {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        try lock.withLock {
            try save(key, account: activeAccount)
            credentialRevision.value &+= 1
        }
        NotificationCenter.default.post(name: AIClient.configurationDidChange, object: nil)
    }

    private static func load(account: String) throws -> String? {
        if let testFilePath {
            return try testCredentials(at: testFileURL(testFilePath))[account]
        }
        var query = item(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw CredentialError()
        }
        return key
    }

    private static func save(_ value: String, account: String) throws {
        if let testFilePath {
            let url = try testFileURL(testFilePath)
            var credentials = try testCredentials(at: url)
            credentials[account] = value
            do {
                try JSONEncoder().encode(credentials).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch { throw CredentialError() }
            return
        }

        let query = item(for: account)
        let data = Data(value.utf8)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            guard SecItemAdd(newItem as CFDictionary, nil) == errSecSuccess else { throw CredentialError() }
        } else if status != errSecSuccess {
            throw CredentialError()
        }
    }

    private static func item(for account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private static func testFileURL(_ path: String) throws -> URL {
        guard path.hasPrefix("/"), !path.hasSuffix("/") else { throw CredentialError() }
        return URL(fileURLWithPath: path)
    }

    private static func testCredentials(at url: URL) throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        do {
            return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        } catch { throw CredentialError() }
    }
}
