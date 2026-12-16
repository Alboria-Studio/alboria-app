import Foundation
import Security

/// A Keychain operation that failed, with the Security framework's status.
struct KeychainError: Error, Equatable, CustomStringConvertible {
    let status: OSStatus

    var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
        return "Keychain error \(status): \(message)"
    }
}

/// One generic password in the login Keychain, read and written as bytes.
///
/// The App keeps its device credential here (SessionStore). The item is named by its service and its
/// account, and the store for the device credential (`deviceCredential`) puts the install's bundle
/// identifier in the account, so the DEV install and the published app never share an item, even on
/// the same Mac.
struct KeychainStore: Sendable {
    /// The item's service (what Keychain Access shows as its name).
    let service: String
    /// The item's account.
    let account: String

    /// The store of this install's device credential for the server at `api`. Each server has its
    /// own accounts, so a DEV install pointed at another server links a key of its own there.
    static func deviceCredential(identity: AppIdentity, api: APIConfig) -> KeychainStore {
        KeychainStore(service: "\(identity.displayName): Alboria device key",
                      account: "\(identity.bundleIdentifier) \(api.baseString)")
    }

    /// The item's bytes, or nil when there is no item.
    func read() throws(KeychainError) -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return result as? Data
    }

    /// Replaces the item's bytes, or adds the item. A new item is readable only once the Mac has been
    /// unlocked after starting, and never moves to another Mac with a backup or iCloud.
    func write(_ data: Data) throws(KeychainError) {
        let change = [kSecValueData as String: data] as CFDictionary
        var status = SecItemUpdate(baseQuery as CFDictionary, change)
        if status == errSecItemNotFound {
            var query = baseQuery
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            query[kSecAttrLabel as String] = service
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    /// Deletes the item; succeeds whether or not it existed.
    func delete() throws(KeychainError) {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
