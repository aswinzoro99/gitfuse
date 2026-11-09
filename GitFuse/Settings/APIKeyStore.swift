import Foundation
import Security

/// The Gemini API key, in the login Keychain (never in UserDefaults, the Command log or a repository).
///
/// The app is signed "to run locally" for now, so after an update macOS may ask once whether GitFuse may read the
/// key ("Always Allow").
enum APIKeyStore {
    private static let service = "com.aswinranjith.GitFuse"
    private static let account = "gemini-api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read() -> String? {
        var item: CFTypeRef?
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// Saves (or replaces) the key. Returns false when the Keychain refused.
    @discardableResult
    static func save(_ key: String) -> Bool {
        let data = Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrLabel as String] = "GitFuse Gemini API key"
        item[kSecAttrDescription as String] = "Used by GitFuse's Prefill to write commit messages"
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }

    static var hasKey: Bool { read() != nil }
}
