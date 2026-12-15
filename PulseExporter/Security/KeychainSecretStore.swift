import Foundation
import PulseExporterCore
import Security

/// Stores the authentication header value in the Keychain.
///
/// - Accessibility is `AfterFirstUnlockThisDeviceOnly`: readable by background delivery after the first unlock
///   following a reboot, never included in backups, never migrated to another device.
/// - Only the value is stored here; the header *name* is ordinary settings.
nonisolated final class KeychainSecretStore: SecretStore {
    private let service: String
    private let account: String

    init(service: String = (Bundle.main.bundleIdentifier ?? "PulseExporter") + ".endpoint", account: String = "credential") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read() throws(SecretStoreError) -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        case errSecInteractionNotAllowed:
            throw .interactionNotAllowed
        default:
            throw .unexpected(status)
        }
    }

    func write(_ value: String) throws(SecretStoreError) {
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add.merge(attributes) { $1 }
            status = SecItemAdd(add as CFDictionary, nil)
        }
        switch status {
        case errSecSuccess: return
        case errSecInteractionNotAllowed: throw .interactionNotAllowed
        default: throw .unexpected(status)
        }
    }

    func delete() throws(SecretStoreError) {
        let status = SecItemDelete(baseQuery as CFDictionary)
        switch status {
        case errSecSuccess, errSecItemNotFound: return
        case errSecInteractionNotAllowed: throw .interactionNotAllowed
        default: throw .unexpected(status)
        }
    }
}
