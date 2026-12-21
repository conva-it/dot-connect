import Foundation
import Security

protocol CredentialVault {
    func add(_ payload: Data, id: UUID) throws
    func read(id: UUID) throws -> Data
    func remove(id: UUID) throws
}

/// A new generic password item per revision. No shared access group, app
/// credentials, legacy account identifiers, shell invocations or cloud sync.
struct LocalKeychain: CredentialVault {
    // Keep the optional integration bundle separate even if an interrupted
    // smoke test leaves a synthetic entry in the local Keychain.
    private static let service = Bundle.main.bundleIdentifier == "it.convallaria.dotconnect.integration"
        ? "it.convallaria.dotconnect.integration.mail.v1"
        : "it.convallaria.dotconnect.mail.v1"

    private func query(_ id: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: id.uuidString,
            kSecAttrSynchronizable as String: false
        ]
    }

    func add(_ payload: Data, id: UUID) throws {
        var item = query(id)
        item[kSecValueData as String] = payload
        item[kSecAttrLabel as String] = "Dot Connect · Mail account"
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw AccountStoreError.keychain
        }
    }

    func read(id: UUID) throws -> Data {
        var item = query(id)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { throw AccountStoreError.keychain }
        return data
    }

    func remove(id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AccountStoreError.keychain
        }
    }
}
