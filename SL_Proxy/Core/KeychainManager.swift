import Foundation
import Security

/// Thin wrapper over the iOS Keychain (`kSecClassGenericPassword`) for the SailorsLoot account
/// token. Tokens and credentials never go into UserDefaults.
///
/// Items use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: readable by the background engine
/// after the first unlock, never synced to iCloud Keychain and never restored onto another device.
enum KeychainManager {
    private static let service = "com.slproxy.sailorsloot-account"

    enum Key {
        static let token = "api.token"
        static let username = "api.username"
    }

    private static func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    #if targetEnvironment(macCatalyst)
    // Mac build: no Keychain. The Mac app is signed ad-hoc (no paid Apple Developer account), and
    // for such an app the modern (data-protection) Keychain is refused outright while the legacy
    // login keychain opens a system access prompt on the main thread. The login screen froze on
    // that prompt ("Application Not Responding"). The revocable login token therefore lives in a
    // 0600 file in the user's own Application Support folder. The password is never stored.
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("SL_Proxy", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return directory.appendingPathComponent("account.json")
    }

    private static func load() -> [String: String] {
        guard let data = try? Data(contentsOf: fileURL),
              let values = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return values
    }

    private static func save(_ values: [String: String]) -> Bool {
        guard let data = try? JSONEncoder().encode(values) else { return false }
        do {
            try data.write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        var values = load()
        values[key] = value
        return save(values)
    }

    static func get(_ key: String) -> String? {
        load()[key]
    }

    @discardableResult
    static func delete(_ key: String) -> Bool {
        var values = load()
        values.removeValue(forKey: key)
        return save(values)
    }
    #else
    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        SecItemDelete(baseQuery(key) as CFDictionary)
        var query = baseQuery(key)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func get(_ key: String) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(_ key: String) -> Bool {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    #endif
}
