import Foundation
import Security
import Testing
@testable import GotooCore

// MARK: - Mock SecItem Backend

private final class MockKeychainBackend: @unchecked Sendable {
    struct ItemKey: Hashable, Sendable {
        let service: String
        let account: String
    }

    enum Operation: Equatable, Sendable {
        case update(service: String?, account: String?, secClass: String?, accessible: String?)
        case add(service: String?, account: String?, secClass: String?, accessible: String?)
        case copyMatching(service: String?, account: String?, secClass: String?, returnData: Bool?, matchLimit: String?)
        case delete(service: String?, account: String?, secClass: String?)
    }

    private let lock = NSLock()
    private var storage: [ItemKey: Data] = [:]
    private var _operations: [Operation] = []

    private var _updateStatusOverride: OSStatus?
    private var _addStatusOverride: OSStatus?
    private var _copyMatchingStatusOverride: OSStatus?
    private var _deleteStatusOverride: OSStatus?
    private var _returnNonDataResult = false

    var operations: [Operation] {
        lock.withLock { _operations }
    }

    func seed(rawData: Data, service: String, account: String) {
        lock.withLock {
            storage[ItemKey(service: service, account: account)] = rawData
        }
    }

    func setUpdateStatusOverride(_ status: OSStatus?) {
        lock.withLock { _updateStatusOverride = status }
    }

    func setAddStatusOverride(_ status: OSStatus?) {
        lock.withLock { _addStatusOverride = status }
    }

    func setCopyMatchingStatusOverride(_ status: OSStatus?) {
        lock.withLock { _copyMatchingStatusOverride = status }
    }

    func setDeleteStatusOverride(_ status: OSStatus?) {
        lock.withLock { _deleteStatusOverride = status }
    }

    func setReturnNonDataResult(_ enabled: Bool) {
        lock.withLock { _returnNonDataResult = enabled }
    }

    var backend: KeychainStore.Backend {
        KeychainStore.Backend(
            update: { [self] query, attributes in
                self.handleUpdate(query: query, attributes: attributes)
            },
            add: { [self] attributes in
                self.handleAdd(attributes: attributes)
            },
            copyMatching: { [self] query in
                self.handleCopyMatching(query: query)
            },
            delete: { [self] query in
                self.handleDelete(query: query)
            }
        )
    }

    private func handleUpdate(query: CFDictionary, attributes: CFDictionary) -> OSStatus {
        let queryDict = (query as NSDictionary) as? [String: Any] ?? [:]
        let attrsDict = (attributes as NSDictionary) as? [String: Any] ?? [:]
        let secClass = queryDict[kSecClass as String] as? String
        let service = queryDict[kSecAttrService as String] as? String
        let account = queryDict[kSecAttrAccount as String] as? String
        let accessible = attrsDict[kSecAttrAccessible as String] as? String
        let data = attrsDict[kSecValueData as String] as? Data

        return lock.withLock {
            _operations.append(
                .update(
                    service: service,
                    account: account,
                    secClass: secClass,
                    accessible: accessible
                ))
            if let override = _updateStatusOverride {
                return override
            }
            guard let service, let account, let data else {
                return errSecParam
            }
            let key = ItemKey(service: service, account: account)
            guard storage[key] != nil else {
                return errSecItemNotFound
            }
            storage[key] = data
            return errSecSuccess
        }
    }

    private func handleAdd(attributes: CFDictionary) -> OSStatus {
        let attrsDict = (attributes as NSDictionary) as? [String: Any] ?? [:]
        let secClass = attrsDict[kSecClass as String] as? String
        let service = attrsDict[kSecAttrService as String] as? String
        let account = attrsDict[kSecAttrAccount as String] as? String
        let accessible = attrsDict[kSecAttrAccessible as String] as? String
        let data = attrsDict[kSecValueData as String] as? Data

        return lock.withLock {
            _operations.append(
                .add(
                    service: service,
                    account: account,
                    secClass: secClass,
                    accessible: accessible
                ))
            if let override = _addStatusOverride {
                return override
            }
            guard let service, let account, let data else {
                return errSecParam
            }
            let key = ItemKey(service: service, account: account)
            if storage[key] != nil {
                return errSecDuplicateItem
            }
            storage[key] = data
            return errSecSuccess
        }
    }

    private func handleCopyMatching(query: CFDictionary) -> (OSStatus, AnyObject?) {
        let queryDict = (query as NSDictionary) as? [String: Any] ?? [:]
        let secClass = queryDict[kSecClass as String] as? String
        let service = queryDict[kSecAttrService as String] as? String
        let account = queryDict[kSecAttrAccount as String] as? String
        let returnData = queryDict[kSecReturnData as String] as? Bool
        let matchLimit = queryDict[kSecMatchLimit as String] as? String

        return lock.withLock {
            _operations.append(
                .copyMatching(
                    service: service,
                    account: account,
                    secClass: secClass,
                    returnData: returnData,
                    matchLimit: matchLimit
                ))
            if let override = _copyMatchingStatusOverride {
                return (override, nil)
            }
            guard let service, let account else {
                return (errSecParam, nil)
            }
            guard let data = storage[ItemKey(service: service, account: account)] else {
                return (errSecItemNotFound, nil)
            }
            if _returnNonDataResult {
                return (errSecSuccess, "not-data" as NSString)
            }
            return (errSecSuccess, data as NSData)
        }
    }

    private func handleDelete(query: CFDictionary) -> OSStatus {
        let queryDict = (query as NSDictionary) as? [String: Any] ?? [:]
        let secClass = queryDict[kSecClass as String] as? String
        let service = queryDict[kSecAttrService as String] as? String
        let account = queryDict[kSecAttrAccount as String] as? String

        return lock.withLock {
            _operations.append(
                .delete(
                    service: service,
                    account: account,
                    secClass: secClass
                ))
            if let override = _deleteStatusOverride {
                return override
            }
            guard let service, let account else {
                return errSecParam
            }
            let removed = storage.removeValue(forKey: ItemKey(service: service, account: account))
            return removed != nil ? errSecSuccess : errSecItemNotFound
        }
    }
}

// MARK: - KeychainStore Tests

@Suite("KeychainStore Tests")
struct KeychainStoreTests {

    @Test("Save falls back to SecItemAdd on errSecItemNotFound with expected attributes")
    func saveFallsBackToAddWhenNotFound() {
        let mock = MockKeychainBackend()

        let saved = KeychainStore.save(
            "initial-secret",
            service: KeychainHelper.service,
            account: "server-1",
            backend: mock.backend
        )

        #expect(saved)
        #expect(
            mock.operations == [
                .update(
                    service: "com.gotoo.app.server",
                    account: "server-1",
                    secClass: kSecClassGenericPassword as String,
                    accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
                ),
                .add(
                    service: "com.gotoo.app.server",
                    account: "server-1",
                    secClass: kSecClassGenericPassword as String,
                    accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
                ),
            ])
        #expect(KeychainStore.load(service: KeychainHelper.service, account: "server-1", backend: mock.backend) == "initial-secret")
    }

    @Test("Save updates existing item without calling SecItemAdd")
    func saveUpdatesExistingItem() {
        let mock = MockKeychainBackend()
        mock.seed(rawData: Data("old-secret".utf8), service: KeychainHelper.service, account: "server-1")

        let saved = KeychainStore.save(
            "updated-secret",
            service: KeychainHelper.service,
            account: "server-1",
            backend: mock.backend
        )

        #expect(saved)
        #expect(
            mock.operations == [
                .update(
                    service: "com.gotoo.app.server",
                    account: "server-1",
                    secClass: kSecClassGenericPassword as String,
                    accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
                )
            ])
        #expect(KeychainStore.load(service: KeychainHelper.service, account: "server-1", backend: mock.backend) == "updated-secret")
    }

    @Test("Save returns false without calling SecItemAdd when SecItemUpdate fails")
    func saveFailsWhenUpdateReturnsError() {
        let mock = MockKeychainBackend()
        mock.setUpdateStatusOverride(errSecInteractionNotAllowed)

        let saved = KeychainStore.save(
            "secret",
            service: KeychainHelper.service,
            account: "server-1",
            backend: mock.backend
        )

        #expect(!saved)
        #expect(
            mock.operations == [
                .update(
                    service: "com.gotoo.app.server",
                    account: "server-1",
                    secClass: kSecClassGenericPassword as String,
                    accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
                )
            ])
    }

    @Test("Save returns false when SecItemAdd fallback fails")
    func saveFailsWhenAddFallbackFails() {
        let mock = MockKeychainBackend()
        mock.setAddStatusOverride(errSecDuplicateItem)

        let saved = KeychainStore.save(
            "secret",
            service: KeychainHelper.service,
            account: "server-1",
            backend: mock.backend
        )

        #expect(!saved)
        #expect(mock.operations.count == 2)
    }

    @Test("Load returns UTF-8 string on hit and nil on miss")
    func loadHitAndMiss() {
        let mock = MockKeychainBackend()
        #expect(KeychainStore.load(service: KeychainCloudSecretStore.serviceName, account: "missing", backend: mock.backend) == nil)

        mock.seed(rawData: Data("密码-token-🔐".utf8), service: KeychainCloudSecretStore.serviceName, account: "drive-token")
        let loaded = KeychainStore.load(service: KeychainCloudSecretStore.serviceName, account: "drive-token", backend: mock.backend)

        #expect(loaded == "密码-token-🔐")
        #expect(
            mock.operations.last
                == .copyMatching(
                    service: "com.gotoo.app.cloud",
                    account: "drive-token",
                    secClass: kSecClassGenericPassword as String,
                    returnData: true,
                    matchLimit: kSecMatchLimitOne as String
                ))
    }

    @Test("Load returns nil for invalid UTF-8 data or non-Data payload")
    func loadInvalidPayloadsReturnNil() {
        let mock = MockKeychainBackend()
        mock.seed(rawData: Data([0xFF, 0xFE, 0xFD]), service: KeychainHelper.service, account: "corrupt")
        #expect(KeychainStore.load(service: KeychainHelper.service, account: "corrupt", backend: mock.backend) == nil)

        mock.seed(rawData: Data("valid".utf8), service: KeychainHelper.service, account: "wrong-type")
        mock.setReturnNonDataResult(true)
        #expect(KeychainStore.load(service: KeychainHelper.service, account: "wrong-type", backend: mock.backend) == nil)
    }

    @Test("Delete sends expected query and ignores Keychain status codes")
    func deleteRemovesItemAndIgnoresStatus() {
        let mock = MockKeychainBackend()
        mock.seed(rawData: Data("secret".utf8), service: KeychainHelper.service, account: "server-1")

        KeychainStore.delete(service: KeychainHelper.service, account: "server-1", backend: mock.backend)

        #expect(
            mock.operations == [
                .delete(
                    service: "com.gotoo.app.server",
                    account: "server-1",
                    secClass: kSecClassGenericPassword as String
                )
            ])
        #expect(KeychainStore.load(service: KeychainHelper.service, account: "server-1", backend: mock.backend) == nil)

        mock.setDeleteStatusOverride(errSecItemNotFound)
        KeychainStore.delete(service: KeychainHelper.service, account: "server-1", backend: mock.backend)
    }

    @Test("Service names isolate server and cloud credentials for identical accounts")
    func serviceIsolationBetweenServerAndCloud() {
        let mock = MockKeychainBackend()
        let cloudStore = KeychainCloudSecretStore(backend: mock.backend)

        #expect(KeychainHelper.service == "com.gotoo.app.server")
        #expect(KeychainCloudSecretStore.serviceName == "com.gotoo.app.cloud")

        #expect(KeychainStore.save("server-pass", service: KeychainHelper.service, account: "shared-id", backend: mock.backend))
        #expect(cloudStore.saveSecret("cloud-token", key: "shared-id"))

        #expect(KeychainStore.load(service: KeychainHelper.service, account: "shared-id", backend: mock.backend) == "server-pass")
        #expect(cloudStore.loadSecret(key: "shared-id") == "cloud-token")

        cloudStore.deleteSecret(key: "shared-id")

        #expect(cloudStore.loadSecret(key: "shared-id") == nil)
        #expect(KeychainStore.load(service: KeychainHelper.service, account: "shared-id", backend: mock.backend) == "server-pass")
    }
}
