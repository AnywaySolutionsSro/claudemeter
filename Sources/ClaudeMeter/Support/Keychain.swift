import Foundation
import Security

enum KeychainError: Error, LocalizedError {
    case notFound
    case unexpectedStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .notFound:
            return "No saved login found. Click Connect to sign in."
        case let .unexpectedStatus(status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
            return "Keychain access failed: \(message). Allow access when macOS prompts."
        }
    }
}

/// Read/write a generic-password Keychain item by service name. Items are created by this
/// app, so they read back without a prompt (the ACL follows the code signature).
struct Keychain {
    let service: String

    /// Store this item in the **data-protection** keychain rather than the legacy
    /// file-based login keychain.
    ///
    /// Only `AdminKeyStore` asks for it, and only as a first try: Developer ID builds
    /// lack the entitlement (-34018), so the admin key — like the OAuth and ChatGPT
    /// tokens — ends up in the legacy login keychain, a reviewed and accepted trade-off
    /// (see CLAUDE.md, "API spend"). The two keychains are separate stores, so this must
    /// be consistent across every query for an item or it becomes invisible to its own
    /// accessors.
    var dataProtection = false

    private var scopeAttributes: [String: Any] {
        guard dataProtection else { return [:] }
        return [
            kSecUseDataProtectionKeychain as String: true,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
    }

    /// The item's secret.
    func read(account: String? = nil) throws -> Data {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        query.merge(scopeAttributes) { current, _ in current }

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status != errSecItemNotFound else { throw KeychainError.notFound }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError.unexpectedStatus(status)
        }
        return data
    }

    /// Does an item exist, without reading its secret?
    ///
    /// Returning the value (`kSecReturnData`) is authorization-gated and makes macOS prompt
    /// for the login password when the ACL doesn't already trust this binary. A
    /// **metadata-only** query is not gated, so existence checks — which views ask for
    /// constantly — must never request the data.
    func exists(account: String?) -> Bool {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: false,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        query.merge(scopeAttributes) { current, _ in current }
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Update the existing item in place, or add it. Matching on service + account keeps
    /// one item per credential (every service here is ClaudeMeter's own).
    func write(_ data: Data, account: String?) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        query.merge(scopeAttributes) { current, _ in current }

        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)

        if status == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.unexpectedStatus(addStatus) }
        } else {
            guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        }
    }

    func delete(account: String?) throws {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        query.merge(scopeAttributes) { current, _ in current }

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
