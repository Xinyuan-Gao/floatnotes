import Foundation
import Security

enum AIKeychain {
    struct CredentialError: LocalizedError {
        var errorDescription: String? { "无法读取或保存 API Key，请检查钥匙串访问权限。" }
    }

    private static let testFilePath = ProcessInfo.processInfo.environment["FLOATNOTES_AI_KEYCHAIN_TEST_FILE"]
    private static let testFileLock = NSLock()
    private static let service = (Bundle.main.bundleIdentifier ?? "com.xy.floatnotes") + ".ai"

    static func load(for origin: String) throws -> String {
        if let testFilePath {
            return try testFileLock.withLock {
                try testCredentials(at: testFileURL(testFilePath))[origin] ?? ""
            }
        }
        var query = item(for: origin)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw CredentialError()
        }
        return key
    }

    static func save(_ value: String, for origin: String) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let testFilePath {
            try testFileLock.withLock {
                let url = try testFileURL(testFilePath)
                var credentials = try testCredentials(at: url)
                credentials[origin] = value.isEmpty ? nil : value
                do {
                    try JSONEncoder().encode(credentials).write(to: url, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                } catch { throw CredentialError() }
            }
            return
        }

        let query = item(for: origin)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialError() }
            return
        }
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

    private static func item(for origin: String) -> [String: Any] {
        // 按协议、主机和端口独立存放，切换服务商时不会跨地址使用凭据。
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: origin]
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
