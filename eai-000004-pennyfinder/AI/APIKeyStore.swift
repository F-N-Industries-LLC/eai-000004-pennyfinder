import Foundation
import Security

/// The user's own Anthropic API key, kept in the Keychain and nowhere else.
///
/// It is never written to the app's saved files, to preferences, to a log, or into a backup
/// another device could restore: the Keychain item is for this device only and only readable
/// while the phone is unlocked. The app sends it to one place, `api.anthropic.com`, as the
/// header that signs the user's own requests.
enum APIKeyStore {
    private static var service: String {
        (Bundle.main.bundleIdentifier ?? "centseeker") + ".anthropic"
    }

    private static let account = "api-key"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func read() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let data = found as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    static var hasKey: Bool { read() != nil }

    /// Saves the key, replacing any saved before. False when the Keychain refused it.
    @discardableResult
    static func save(_ key: String) -> Bool {
        let key = clean(key)
        guard !key.isEmpty, let data = key.data(using: .utf8) else { return false }
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }

    /// A pasted key with the spaces and line breaks a copy can pick up taken off.
    static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What is wrong with a key as typed, before anything is sent anywhere. Nil when it looks
    /// like a key; only Anthropic can say whether it works.
    static func problem(with text: String) -> String? {
        let key = clean(text)
        if key.isEmpty { return "Paste your key first." }
        if key.contains(where: \.isWhitespace) { return "A key has no spaces or line breaks in it. Copy it again." }
        if key.hasPrefix("sk-ant-admin") {
            return "That is an Admin key, which can't run requests. Create a regular API key in the Claude Console."
        }
        if !key.hasPrefix("sk-ant-") { return "Anthropic keys start with “sk-ant-”. Check that you copied the whole key." }
        if key.count < 40 { return "That key looks cut short. Copy it again." }
        return nil
    }

    /// The key with all but its last four characters hidden, for showing which one is saved.
    static func masked(_ key: String) -> String {
        "sk-ant-…" + key.suffix(4)
    }
}
