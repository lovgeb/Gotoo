import Foundation
import Security

/// 内部钥匙串通用读写封装（统一 `kSecClassGenericPassword` 的 CRUD 与访问属性策略）。
enum KeychainStore {
    struct Backend: Sendable {
        let update: @Sendable (CFDictionary, CFDictionary) -> OSStatus
        let add: @Sendable (CFDictionary) -> OSStatus
        let copyMatching: @Sendable (CFDictionary) -> (OSStatus, AnyObject?)
        let delete: @Sendable (CFDictionary) -> OSStatus

        static let live = Backend(
            update: { query, attributes in
                SecItemUpdate(query, attributes)
            },
            add: { attributes in
                SecItemAdd(attributes, nil)
            },
            copyMatching: { query in
                var result: AnyObject?
                let status = SecItemCopyMatching(query, &result)
                return (status, result)
            },
            delete: { query in
                SecItemDelete(query)
            }
        )
    }

    @discardableResult
    static func save(
        _ value: String,
        service: String,
        account: String,
        backend: Backend = .live
    ) -> Bool {
        let data = Data(value.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = backend.update(matchQuery as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess {
            return true
        }
        if status == errSecItemNotFound {
            var addQuery = matchQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return backend.add(addQuery as CFDictionary) == errSecSuccess
        }
        return false
    }

    static func load(
        service: String,
        account: String,
        backend: Backend = .live
    ) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        let (status, result) = backend.copyMatching(query as CFDictionary)
        guard status == errSecSuccess,
            let data = result as? Data
        else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func delete(
        service: String,
        account: String,
        backend: Backend = .live
    ) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        _ = backend.delete(query as CFDictionary)
    }
}
