import Foundation
import Security

enum SecretItem: String, Sendable {
    case hostID = "host-id"
    case registration
    /// Renews access without the browser. OpenAI replaces it at every use.
    case renewal
}

protocol SecretStore: Sendable {
    func contains(_ item: SecretItem) throws -> Bool
    func read(_ item: SecretItem) throws -> Data?
    func write(_ data: Data, _ item: SecretItem) throws
    func delete(_ item: SecretItem) throws
}

/// Uses the login keychain. The data protection keychain needs a provisioned entitlement,
/// which the ad hoc signed prototype does not have.
struct KeychainStore: SecretStore {
    private func query(_ item: SecretItem) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "app.volaire.mac.chatgpt",
            kSecAttrAccount: item.rawValue,
        ]
    }

    /// Asks for attributes only, which does not trigger a Keychain access prompt.
    func contains(_ item: SecretItem) throws -> Bool {
        var query = query(item)
        query[kSecReturnAttributes] = true
        var result: CFTypeRef?
        return try found(SecItemCopyMatching(query as CFDictionary, &result))
    }

    func read(_ item: SecretItem) throws -> Data? {
        var query = query(item)
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard try found(SecItemCopyMatching(query as CFDictionary, &result)) else { return nil }
        guard let data = result as? Data else { throw PlanSignInError.storage }
        return data
    }

    func write(_ data: Data, _ item: SecretItem) throws {
        let value = [kSecValueData: data]
        if try found(SecItemUpdate(query(item) as CFDictionary, value as CFDictionary)) { return }
        let added = query(item).merging(value) { $1 }
        guard SecItemAdd(added as CFDictionary, nil) == errSecSuccess else { throw PlanSignInError.storage }
    }

    func delete(_ item: SecretItem) throws {
        _ = try found(SecItemDelete(query(item) as CFDictionary))
    }

    private func found(_ status: OSStatus) throws -> Bool {
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        case errSecUserCanceled: throw PlanSignInError.storageDeclined
        default: throw PlanSignInError.storage
        }
    }
}
