import Darwin
import Foundation
import GotooAI
import os

/// Sendable JSON value representation for safely crossing actor and `BlockingIOExecutor` boundaries.
internal enum PluginStorageValue: Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case uint(UInt64)
    case double(Double)
    case string(String)
    case array([PluginStorageValue])
    case object([String: PluginStorageValue])

    init?(jsonObject: Any) {
        if jsonObject is NSNull {
            self = .null
            return
        }
        if let str = jsonObject as? String {
            self = .string(str)
            return
        }
        if let num = jsonObject as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                self = .bool(num.boolValue)
                return
            }
            let objCType = String(cString: num.objCType)
            switch objCType {
            case "d", "f":
                let doubleVal = num.doubleValue
                guard doubleVal.isFinite else { return nil }
                self = .double(doubleVal)
            case "Q", "L", "I", "S", "C":
                self = .uint(num.uint64Value)
            default:
                self = .int(num.int64Value)
            }
            return
        }
        if let array = jsonObject as? [Any] {
            var converted: [PluginStorageValue] = []
            converted.reserveCapacity(array.count)
            for item in array {
                guard let value = PluginStorageValue(jsonObject: item) else {
                    return nil
                }
                converted.append(value)
            }
            self = .array(converted)
            return
        }
        if let dict = jsonObject as? [String: Any] {
            var converted: [String: PluginStorageValue] = [:]
            converted.reserveCapacity(dict.count)
            for (key, rawValue) in dict {
                guard let value = PluginStorageValue(jsonObject: rawValue) else {
                    return nil
                }
                converted[key] = value
            }
            self = .object(converted)
            return
        }
        return nil
    }

    var foundationObject: Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int(let value):
            return NSNumber(value: value)
        case .uint(let value):
            return NSNumber(value: value)
        case .double(let value):
            return NSNumber(value: value)
        case .string(let value):
            return value
        case .array(let elements):
            return elements.map(\.foundationObject)
        case .object(let dictionary):
            var dict: [String: Any] = [:]
            dict.reserveCapacity(dictionary.count)
            for (key, value) in dictionary {
                dict[key] = value.foundationObject
            }
            return dict
        }
    }

    static func dictionary(fromFoundation dict: [String: Any]) -> [String: PluginStorageValue] {
        var result: [String: PluginStorageValue] = [:]
        result.reserveCapacity(dict.count)
        for (key, rawValue) in dict {
            if let converted = PluginStorageValue(jsonObject: rawValue) {
                result[key] = converted
            }
        }
        return result
    }

    static func foundationDictionary(from dict: [String: PluginStorageValue]) -> [String: Any] {
        var result: [String: Any] = [:]
        result.reserveCapacity(dict.count)
        for (key, value) in dict {
            result[key] = value.foundationObject
        }
        return result
    }
}

/// Process-wide registry ensuring all `PluginBridgeHandler` instances targeting the same
/// plugin data directory share a single serialized `PluginKVStore` actor.
internal final class PluginKVStoreRegistry: Sendable {
    static let shared = PluginKVStoreRegistry()

    private let stores = OSAllocatedUnfairLock(initialState: [String: PluginKVStore]())

    func store(for pluginDataDirectory: URL, pluginID: String) -> PluginKVStore {
        let key = pluginDataDirectory.standardizedFileURL.path
        return stores.withLock { stores in
            if let existing = stores[key] {
                return existing
            }
            let created = PluginKVStore(pluginID: pluginID, pluginDataDirectory: pluginDataDirectory)
            stores[key] = created
            return created
        }
    }
}

/// Serialized per-plugin KV store actor with metadata-validated in-memory caching.
/// All blocking filesystem and JSON work executes on `BlockingIOExecutor`.
internal actor PluginKVStore {
    private struct FileMetadata: Equatable, Sendable {
        let exists: Bool
        let inode: UInt64
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int

        static let missing = FileMetadata(exists: false, inode: 0, size: 0, mtimeSec: 0, mtimeNsec: 0)
    }

    private struct ReadOutcome: Sendable {
        let kvURL: URL
        let metadata: FileMetadata
        let values: [String: PluginStorageValue]?
        let didReadDisk: Bool
    }

    private struct WriteOutcome: Sendable {
        let kvURL: URL
        let metadata: FileMetadata
        let values: [String: PluginStorageValue]
        let didReadDisk: Bool
    }

    private let pluginID: String
    private let pluginDataDirectory: URL

    private var cachedKVURL: URL?
    private var cachedMetadata: FileMetadata?
    private var cachedValues: [String: PluginStorageValue]?
    internal private(set) var diskReadCountForTesting: Int = 0

    // Non-reentrant FIFO serialization across `BlockingIOExecutor` suspension points.
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(pluginID: String, pluginDataDirectory: URL) {
        self.pluginID = pluginID
        self.pluginDataDirectory = pluginDataDirectory
    }

    func get(key: String) async -> Result<PluginStorageValue?, PluginBridgeError> {
        await acquireLock()
        defer { releaseLock() }

        let currentKVURL = cachedKVURL
        let currentMetadata = cachedMetadata
        let hasCache = cachedValues != nil
        let pluginID = self.pluginID
        let dataDir = self.pluginDataDirectory

        let ioResult: Result<ReadOutcome, PluginBridgeError> = await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager()
            let kvURL: URL
            switch Self.resolveStorageFileURL(pluginID: pluginID, pluginDataDirectory: dataDir, fileManager: fm) {
            case .success(let resolved):
                kvURL = resolved
            case .failure(let error):
                return .failure(error)
            }

            let diskMetadata = Self.statMetadata(at: kvURL)
            if hasCache, currentKVURL == kvURL, currentMetadata == diskMetadata {
                return .success(ReadOutcome(kvURL: kvURL, metadata: diskMetadata, values: nil, didReadDisk: false))
            }

            guard diskMetadata.exists else {
                return .success(ReadOutcome(kvURL: kvURL, metadata: .missing, values: [:], didReadDisk: false))
            }

            switch Self.readStorageDictionary(from: kvURL, pluginID: pluginID) {
            case .success(let parsed):
                return .success(ReadOutcome(kvURL: kvURL, metadata: diskMetadata, values: parsed, didReadDisk: true))
            case .failure(let error):
                return .failure(error)
            }
        }

        switch ioResult {
        case .failure(let error):
            return .failure(error)
        case .success(let outcome):
            cachedKVURL = outcome.kvURL
            cachedMetadata = outcome.metadata
            if let loadedValues = outcome.values {
                cachedValues = loadedValues
            }
            if outcome.didReadDisk {
                diskReadCountForTesting += 1
            }
            return .success(cachedValues?[key])
        }
    }

    func set(key: String, value: PluginStorageValue?) async -> Result<Void, PluginBridgeError> {
        await acquireLock()
        defer { releaseLock() }

        let currentKVURL = cachedKVURL
        let currentMetadata = cachedMetadata
        let currentValues = cachedValues
        let pluginID = self.pluginID
        let dataDir = self.pluginDataDirectory

        let ioResult: Result<WriteOutcome, PluginBridgeError> = await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager()
            let kvURL: URL
            switch Self.resolveStorageFileURL(pluginID: pluginID, pluginDataDirectory: dataDir, fileManager: fm) {
            case .success(let resolved):
                kvURL = resolved
            case .failure(let error):
                return .failure(error)
            }

            let diskMetadata = Self.statMetadata(at: kvURL)
            var updated: [String: PluginStorageValue]
            var didReadDisk = false

            if let existingCache = currentValues, currentKVURL == kvURL, currentMetadata == diskMetadata {
                updated = existingCache
            } else if !diskMetadata.exists {
                updated = [:]
            } else {
                switch Self.readStorageDictionary(from: kvURL, pluginID: pluginID) {
                case .success(let parsed):
                    updated = parsed
                    didReadDisk = true
                case .failure(let error):
                    return .failure(error)
                }
            }

            if let value {
                updated[key] = value
            } else {
                updated.removeValue(forKey: key)
            }

            switch Self.writeStorageDictionary(updated, to: kvURL, pluginID: pluginID) {
            case .success:
                let newMetadata = Self.statMetadata(at: kvURL)
                return .success(
                    WriteOutcome(
                        kvURL: kvURL,
                        metadata: newMetadata,
                        values: updated,
                        didReadDisk: didReadDisk
                    )
                )
            case .failure(let error):
                return .failure(error)
            }
        }

        switch ioResult {
        case .failure(let error):
            return .failure(error)
        case .success(let outcome):
            cachedKVURL = outcome.kvURL
            cachedMetadata = outcome.metadata
            cachedValues = outcome.values
            if outcome.didReadDisk {
                diskReadCountForTesting += 1
            }
            return .success(())
        }
    }

    func remove(key: String) async -> Result<Void, PluginBridgeError> {
        await set(key: key, value: nil)
    }

    // MARK: - FIFO Serialization

    private func acquireLock() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseLock() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isBusy = false
        }
    }

    // MARK: - Off-Main-Actor Disk Helpers

    private static func statMetadata(at url: URL) -> FileMetadata {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else {
            return .missing
        }
        return FileMetadata(
            exists: true,
            inode: UInt64(st.st_ino),
            size: Int64(st.st_size),
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }

    private static func resolveStorageFileURL(
        pluginID: String,
        pluginDataDirectory: URL,
        fileManager: FileManager
    ) -> Result<URL, PluginBridgeError> {
        do {
            try fileManager.createDirectory(at: pluginDataDirectory, withIntermediateDirectories: true)
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Plugin \(pluginID, privacy: .public) storage directory error: \(error.localizedDescription, privacy: .public)"
            )
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("plugin.bridge.action.prepareStorageDir", defaultValue: "Prepare plugin storage folder")
            )
            return .failure(PluginBridgeError(code: "io_error", message: mapped.inlineSummary))
        }
        guard let canonicalDir = PrivacyGuard.canonicalFileURL(pluginDataDirectory) else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text("plugin.bridge.error.resolveDataDirFailed", defaultValue: "Unable to resolve plugin data directory")
                )
            )
        }
        let kvURL = canonicalDir.appendingPathComponent("kv.json", isDirectory: false)
        guard let canonicalKV = PrivacyGuard.canonicalFileURL(kvURL),
            PluginManifest.isPath(canonicalKV, containedWithin: canonicalDir)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text("plugin.bridge.error.storagePathEscape", defaultValue: "Plugin storage path is out of bounds")
                )
            )
        }
        return .success(canonicalKV)
    }

    private static func readStorageDictionary(
        from kvURL: URL,
        pluginID: String
    ) -> Result<[String: PluginStorageValue], PluginBridgeError> {
        do {
            let data = try Data(contentsOf: kvURL)
            guard !data.isEmpty else { return .success([:]) }
            let obj = try JSONSerialization.jsonObject(with: data, options: [])
            guard let dict = obj as? [String: Any] else {
                return .success([:])
            }
            return .success(PluginStorageValue.dictionary(fromFoundation: dict))
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Plugin \(pluginID, privacy: .public) storage read error: \(error.localizedDescription, privacy: .public)"
            )
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("plugin.bridge.action.readStorage", defaultValue: "Read plugin storage")
            )
            return .failure(PluginBridgeError(code: "io_error", message: mapped.inlineSummary))
        }
    }

    private static func writeStorageDictionary(
        _ dict: [String: PluginStorageValue],
        to kvURL: URL,
        pluginID: String
    ) -> Result<Void, PluginBridgeError> {
        let foundationDict = PluginStorageValue.foundationDictionary(from: dict)
        guard JSONSerialization.isValidJSONObject(foundationDict) else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.storageUnsupportedJSON", defaultValue: "Storage value contains unsupported JSON types")
                )
            )
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: foundationDict, options: [.sortedKeys])
            guard data.count <= PluginBridgeHandler.maxStorageBytes else {
                return .failure(
                    PluginBridgeError(
                        code: "storage_limit_exceeded",
                        message: GotooL10n.text("plugin.bridge.error.storageLimitExceeded", defaultValue: "Plugin local storage exceeds the 4 MB limit")
                    )
                )
            }
            try data.write(to: kvURL, options: .atomic)
            return .success(())
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Plugin \(pluginID, privacy: .public) storage write error: \(error.localizedDescription, privacy: .public)"
            )
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("plugin.bridge.action.writeStorage", defaultValue: "Write plugin storage")
            )
            return .failure(PluginBridgeError(code: "io_error", message: mapped.inlineSummary))
        }
    }
}
