#if os(iOS)
import Foundation
import Security

/// Renewal credentials stay on this device and outside backups and diagnostics.
nonisolated struct RenewalSecretStore: Sendable {
    private let service: String

    init(bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "Mixtape") {
        service = bundleIdentifier + ".renewal.v1"
    }

    func read(_ key: String) throws -> Data? {
        var attributes = query(key)
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw StorageError.unavailable }
        return result as? Data
    }

    func write(_ data: Data, key: String) throws {
        let values = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ] as [String: Any]
        let status = SecItemUpdate(query(key) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query(key)
            values.forEach { attributes[$0.key] = $0.value }
            let result = SecItemAdd(attributes as CFDictionary, nil)
            guard result == errSecSuccess else { throw StorageError.unavailable }
        } else if status != errSecSuccess {
            throw StorageError.unavailable
        }
    }

    func delete(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.unavailable }
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key,
         kSecAttrSynchronizable as String: false]
    }

    enum StorageError: Error { case unavailable }
}
#endif
