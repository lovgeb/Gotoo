import CryptoKit
import Foundation
import GotooAI

/// 插件加载来源（优先级：localDev > builtIn > installed）。
public enum PluginSource: String, Codable, Hashable, Sendable {
    case builtIn
    case installed
    case localDev

    public var displayTitle: String {
        switch self {
        case .builtIn:
            return GotooL10n.text("plugin.source.builtIn", defaultValue: "Built-in")
        case .installed:
            return GotooL10n.text("plugin.source.installed", defaultValue: "Installed")
        case .localDev:
            return GotooL10n.text("plugin.source.localDev", defaultValue: "Local Dev")
        }
    }

    internal var matchPriority: Int {
        switch self {
        case .localDev:
            return 3
        case .installed:
            return 2
        case .builtIn:
            return 1
        }
    }
}

/// 运行时已加载并校验通过的插件描述。
public struct LoadedPlugin: Identifiable, Equatable, Sendable {
    public var id: String { manifest.id }
    public let manifest: PluginManifest
    public let rootURL: URL
    public let source: PluginSource
    public let isEnabled: Bool
    public let loadedAt: Date
    public let revision: Int

    public var localizedName: String { manifest.localizedName() }
    public var localizedDescription: String? { manifest.localizedDescription() }
    public var tabTitle: String { manifest.resolvedTabTitle }
    public var resolvedSymbolName: String { manifest.resolvedSymbolName }
    public var hasRightPanelTab: Bool { manifest.hasRightPanelTab }

    public init(
        manifest: PluginManifest,
        rootURL: URL,
        source: PluginSource,
        isEnabled: Bool,
        loadedAt: Date = Date(),
        revision: Int = 1
    ) {
        self.manifest = manifest
        self.rootURL = rootURL
        self.source = source
        self.isEnabled = isEnabled
        self.loadedAt = loadedAt
        self.revision = revision
    }
}

/// 插件扫描与校验过程中的异常诊断条目。
public struct PluginLoadDiagnostic: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let path: String
    public let source: PluginSource
    public let message: String
    public let occurredAt: Date

    public init(
        id: UUID = UUID(),
        path: String,
        source: PluginSource,
        message: String,
        occurredAt: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.source = source
        self.message = message
        self.occurredAt = occurredAt
    }
}

/// 本地目录或归档包安装结果。
public struct PluginInstallResult: Equatable, Sendable {
    public let pluginID: String
    public let version: String
    public let destinationURL: URL
    public let replacedExisting: Bool
    public let sha256: String?

    public init(
        pluginID: String,
        version: String,
        destinationURL: URL,
        replacedExisting: Bool,
        sha256: String? = nil
    ) {
        self.pluginID = pluginID
        self.version = version
        self.destinationURL = destinationURL
        self.replacedExisting = replacedExisting
        self.sha256 = sha256
    }
}

/// 安装前对本地插件包执行安全校验与清单预检后的摘要。
public struct PluginInstallInspection: Equatable, Sendable {
    public let manifest: PluginManifest
    public let willReplaceExisting: Bool
    public let existingVersion: String?
    public let sha256: String?

    public init(
        manifest: PluginManifest,
        willReplaceExisting: Bool,
        existingVersion: String? = nil,
        sha256: String? = nil
    ) {
        self.manifest = manifest
        self.willReplaceExisting = willReplaceExisting
        self.existingVersion = existingVersion
        self.sha256 = sha256
    }
}

/// 插件生命周期管理器：负责发现、优先级去重、安全安装/卸载、持久化数据隔离与开发热重载。
@MainActor
public final class PluginManager {
    public static let shared = PluginManager()

    public private(set) var plugins: [LoadedPlugin] = []
    public private(set) var diagnostics: [PluginLoadDiagnostic] = []
    public private(set) var reloadGeneration: Int = 0

    public var enabledPlugins: [LoadedPlugin] {
        plugins.filter(\.isEnabled)
    }

    public var enabledRightPanelPlugins: [LoadedPlugin] {
        plugins.filter { $0.isEnabled && $0.hasRightPanelTab }
    }

    public let installedDirectoryURL: URL
    public let pluginDataDirectoryURL: URL
    public var builtInDirectoryURL: URL? {
        explicitBuiltInDirectory ?? Self.resolveDefaultBuiltInDirectory(fileManager: fileManager)
    }

    private let explicitBuiltInDirectory: URL?
    private let settingsProvider: @MainActor () -> PluginSystemSettings
    private let settingsUpdater: @MainActor ((inout PluginSystemSettings) -> Void) -> Void
    private let fileManager: FileManager

    private var observers: [UUID: @MainActor () -> Void] = [:]
    private var pluginRevisions: [String: Int] = [:]
    private var devWatchers: [String: DirectoryWatcher] = [:]
    nonisolated(unsafe) private var pendingHotReloadTask: Task<Void, Never>?

    public init(
        builtInDirectory: URL? = nil,
        installedDirectory: URL = SettingsStore.defaultPluginsDirectory,
        pluginDataDirectory: URL = SettingsStore.defaultPluginDataDirectory,
        settingsProvider: @escaping @MainActor () -> PluginSystemSettings = { AppState.shared.settings.pluginSystem },
        settingsUpdater: @escaping @MainActor ((inout PluginSystemSettings) -> Void) -> Void = { mutate in
            AppState.shared.updateSettings { settings in
                mutate(&settings.pluginSystem)
            }
        },
        fileManager: FileManager = .default
    ) {
        self.explicitBuiltInDirectory = builtInDirectory
        self.installedDirectoryURL = installedDirectory
        self.pluginDataDirectoryURL = pluginDataDirectory
        self.settingsProvider = settingsProvider
        self.settingsUpdater = settingsUpdater
        self.fileManager = fileManager
    }

    deinit {
        pendingHotReloadTask?.cancel()
    }

    public func plugin(id: String) -> LoadedPlugin? {
        plugins.first { $0.id == id }
    }

    internal func setPluginsForTesting(_ loadedPlugins: [LoadedPlugin]) {
        plugins = loadedPlugins
    }

    /// 按声明式 `fileAssociations` 查找匹配目标文件的已启用右栏插件：
    /// 优先最长命中后缀（如 `.calc.md` > `.md`），同长度按加载优先级（`localDev > installed > builtIn`）与列表顺序。
    public func pluginForFile(at url: URL, requireAutoOpen: Bool = true) -> LoadedPlugin? {
        guard url.isFileURL, !url.hasDirectoryPath else { return nil }
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return nil
        }
        let fileName = url.lastPathComponent
        guard !fileName.isEmpty else { return nil }

        var bestMatch: (plugin: LoadedPlugin, suffixLength: Int, sourcePriority: Int)?
        for candidate in enabledRightPanelPlugins {
            guard candidate.manifest.hasPermission(.workspaceReadMetadata) else {
                continue
            }
            var longestSuffixLength = 0
            for association in candidate.manifest.fileAssociations {
                if requireAutoOpen && !association.autoOpenOnSelect {
                    continue
                }
                if let matched = association.matchedSuffix(forFileName: fileName),
                    matched.count > longestSuffixLength
                {
                    longestSuffixLength = matched.count
                }
            }
            guard longestSuffixLength > 0 else { continue }
            let sourcePriority = candidate.source.matchPriority
            if let current = bestMatch {
                if longestSuffixLength > current.suffixLength
                    || (longestSuffixLength == current.suffixLength && sourcePriority > current.sourcePriority)
                {
                    bestMatch = (candidate, longestSuffixLength, sourcePriority)
                }
            } else {
                bestMatch = (candidate, longestSuffixLength, sourcePriority)
            }
        }
        return bestMatch?.plugin
    }

    @discardableResult
    public func observe(_ handler: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    public func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func notifyObservers() {
        let snapshot = Array(observers.values)
        for handler in snapshot {
            handler()
        }
    }

    /// 定位默认内置插件目录：依次检查 `Bundle.module`、`Bundle.main` 与打包后的 `Gotoo_GotooCore.bundle`。
    public static func resolveDefaultBuiltInDirectory(fileManager: FileManager = .default) -> URL? {
        if let moduleURL = Bundle.module.url(forResource: "BuiltInPlugins", withExtension: nil),
            isExistingDirectory(moduleURL, fileManager: fileManager)
        {
            return moduleURL
        }
        if let mainURL = Bundle.main.url(forResource: "BuiltInPlugins", withExtension: nil),
            isExistingDirectory(mainURL, fileManager: fileManager)
        {
            return mainURL
        }
        if let resourceRoot = Bundle.main.resourceURL {
            let bundleURL = resourceRoot.appendingPathComponent("Gotoo_GotooCore.bundle", isDirectory: true)
            if let coreBundle = Bundle(url: bundleURL),
                let bundledURL = coreBundle.url(forResource: "BuiltInPlugins", withExtension: nil),
                isExistingDirectory(bundledURL, fileManager: fileManager)
            {
                return bundledURL
            }
            let direct = bundleURL.appendingPathComponent("BuiltInPlugins", isDirectory: true)
            if isExistingDirectory(direct, fileManager: fileManager) {
                return direct
            }
        }
        return nil
    }

    private static func isExistingDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// 重新扫描全部插件源并按 `localDev > builtIn > installed` 优先级去重加载。
    public func reloadAll() {
        reloadGeneration += 1
        let settings = settingsProvider()
        let now = Date()

        var loadedByID: [String: LoadedPlugin] = [:]
        var builtInIDs: Set<String> = []
        var collectedDiagnostics: [PluginLoadDiagnostic] = []
        var watchedDirectories: [URL] = []

        func ingestPluginRoot(_ candidateURL: URL, source: PluginSource) {
            guard let canonicalRoot = PrivacyGuard.canonicalFileURL(candidateURL) else {
                let err = PluginValidationError.symlinkEscape(candidateURL.path)
                collectedDiagnostics.append(
                    PluginLoadDiagnostic(
                        path: candidateURL.path,
                        source: source,
                        message: UserFacingErrorMapper.map(err).inlineSummary,
                        occurredAt: now
                    )
                )
                return
            }

            if source == .installed {
                if case .failure(let containmentError) = Self.verifyDirectoryContainment(rootURL: canonicalRoot, fileManager: fileManager) {
                    collectedDiagnostics.append(
                        PluginLoadDiagnostic(
                            path: canonicalRoot.path,
                            source: source,
                            message: UserFacingErrorMapper.map(containmentError).inlineSummary,
                            occurredAt: now
                        )
                    )
                    return
                }
            }

            switch PluginManifest.loadAndValidate(from: canonicalRoot, fileManager: fileManager) {
            case .success(let manifest):
                let normalizedID = manifest.id.lowercased()
                if source == .builtIn {
                    builtInIDs.insert(normalizedID)
                }
                if source == .installed,
                    PluginManifest.isReservedNamespacePluginID(manifest.id) || builtInIDs.contains(normalizedID)
                {
                    let err = PluginValidationError.reservedPluginID(manifest.id)
                    collectedDiagnostics.append(
                        PluginLoadDiagnostic(
                            path: canonicalRoot.path,
                            source: source,
                            message: UserFacingErrorMapper.map(err).inlineSummary,
                            occurredAt: now
                        )
                    )
                    DiagnosticsService.logPluginDebug(
                        "Rejected installed plugin \(manifest.id) using reserved built-in/official ID at \(canonicalRoot.path)",
                        settings: settings
                    )
                    return
                }
                if loadedByID[manifest.id] != nil {
                    DiagnosticsService.logPluginDebug(
                        "Skipping lower-priority \(source.rawValue) plugin \(manifest.id) at \(canonicalRoot.path)",
                        settings: settings
                    )
                    return
                }
                let nextRevision = (pluginRevisions[manifest.id] ?? 0) + 1
                pluginRevisions[manifest.id] = nextRevision
                let loaded = LoadedPlugin(
                    manifest: manifest,
                    rootURL: canonicalRoot,
                    source: source,
                    isEnabled: settings.isPluginEnabled(manifest.id),
                    loadedAt: now,
                    revision: nextRevision
                )
                loadedByID[manifest.id] = loaded
                DiagnosticsService.logPluginDebug(
                    "Loaded plugin \(manifest.id)@\(manifest.version) source=\(source.rawValue) enabled=\(loaded.isEnabled) rev=\(nextRevision)",
                    settings: settings
                )
            case .failure(let error):
                collectedDiagnostics.append(
                    PluginLoadDiagnostic(
                        path: canonicalRoot.path,
                        source: source,
                        message: UserFacingErrorMapper.map(error).inlineSummary,
                        occurredAt: now
                    )
                )
                DiagnosticsService.logPluginDebug(
                    "Failed to load \(source.rawValue) plugin at \(canonicalRoot.path): \(error.localizedDescription)",
                    settings: settings
                )
            }
        }

        // 1. 本地开发目录（最高优先级，仅开发者模式启用时生效）
        if settings.developerModeEnabled {
            for rawPath in settings.localDevPluginPaths {
                let devURL = URL(fileURLWithPath: rawPath, isDirectory: true)
                guard Self.isExistingDirectory(devURL, fileManager: fileManager) else {
                    collectedDiagnostics.append(
                        PluginLoadDiagnostic(
                            path: rawPath,
                            source: .localDev,
                            message: String(
                                format: GotooL10n.text(
                                    "plugin.manager.error.devDirMissing",
                                    defaultValue: "Local dev plugin directory does not exist: %@"
                                ),
                                rawPath
                            ),
                            occurredAt: now
                        )
                    )
                    continue
                }
                watchedDirectories.append(devURL)
                let directManifest = devURL.appendingPathComponent("manifest.json")
                if fileManager.fileExists(atPath: directManifest.path) {
                    ingestPluginRoot(devURL, source: .localDev)
                    let uiDir = devURL.appendingPathComponent("ui", isDirectory: true)
                    if Self.isExistingDirectory(uiDir, fileManager: fileManager) {
                        watchedDirectories.append(uiDir)
                    }
                } else {
                    let subdirs = immediatePluginSubdirectories(in: devURL)
                    if subdirs.isEmpty {
                        ingestPluginRoot(devURL, source: .localDev)
                    } else {
                        for sub in subdirs {
                            ingestPluginRoot(sub, source: .localDev)
                            watchedDirectories.append(sub)
                            let uiDir = sub.appendingPathComponent("ui", isDirectory: true)
                            if Self.isExistingDirectory(uiDir, fileManager: fileManager) {
                                watchedDirectories.append(uiDir)
                            }
                        }
                    }
                }
            }
        }

        // 2. 内置插件目录（优先于已安装插件，防止第三方包劫持内置 ID）
        if let builtInDir = builtInDirectoryURL, Self.isExistingDirectory(builtInDir, fileManager: fileManager) {
            for sub in immediatePluginSubdirectories(in: builtInDir) {
                ingestPluginRoot(sub, source: .builtIn)
            }
        }

        // 3. 已安装插件目录
        if Self.isExistingDirectory(installedDirectoryURL, fileManager: fileManager) {
            for sub in immediatePluginSubdirectories(in: installedDirectoryURL) {
                ingestPluginRoot(sub, source: .installed)
            }
        }

        plugins = loadedByID.values.sorted { lhs, rhs in
            let nameOrder = lhs.localizedName.localizedStandardCompare(rhs.localizedName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
        diagnostics = collectedDiagnostics

        syncDevWatchers(enabled: settings.developerModeEnabled, directories: watchedDirectories)
        notifyObservers()
    }

    private func immediatePluginSubdirectories(in parentURL: URL) -> [URL] {
        guard
            let items = try? fileManager.contentsOfDirectory(
                at: parentURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        return
            items
            .filter { url in
                let name = url.lastPathComponent
                guard !name.hasPrefix("."), name != "__MACOSX" else { return false }
                return Self.isExistingDirectory(url, fileManager: fileManager)
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func syncDevWatchers(enabled: Bool, directories: [URL]) {
        guard enabled else {
            pendingHotReloadTask?.cancel()
            pendingHotReloadTask = nil
            for watcher in devWatchers.values {
                watcher.stop()
            }
            devWatchers.removeAll()
            return
        }

        var desiredByPath: [String: URL] = [:]
        for dir in directories {
            let stdPath = dir.standardizedFileURL.path
            desiredByPath[stdPath] = dir
        }

        for existingPath in Array(devWatchers.keys) where desiredByPath[existingPath] == nil {
            devWatchers[existingPath]?.stop()
            devWatchers.removeValue(forKey: existingPath)
        }

        for (path, url) in desiredByPath where devWatchers[path] == nil {
            let watcher = DirectoryWatcher()
            watcher.onChange = { [weak self] in
                self?.scheduleDebouncedHotReload()
            }
            watcher.watch(url: url)
            devWatchers[path] = watcher
        }
    }

    private func scheduleDebouncedHotReload() {
        pendingHotReloadTask?.cancel()
        pendingHotReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            self.pendingHotReloadTask = nil
            self.reloadAll()
        }
    }

    public func setPluginSystemEnabled(_ isEnabled: Bool) {
        settingsUpdater { settings in
            settings.enabled = isEnabled
        }
        reloadAll()
    }

    public func setPluginEnabled(_ pluginID: String, enabled isEnabled: Bool) {
        settingsUpdater { settings in
            settings.setPluginEnabled(pluginID, isEnabled: isEnabled)
        }
        reloadAll()
    }

    public func setDeveloperModeEnabled(_ isEnabled: Bool) {
        settingsUpdater { settings in
            settings.developerModeEnabled = isEnabled
        }
        reloadAll()
    }

    /// 构造插件持久化数据目录的回退路径（保持内置插件 `PluginData/<plugin-id>/` 不变，已安装与本地开发插件独立命名空间隔离）。
    public static func fallbackPluginDataDirectory(
        baseURL: URL = SettingsStore.defaultPluginDataDirectory,
        pluginID: String,
        source: PluginSource
    ) -> URL {
        switch source {
        case .builtIn:
            return baseURL.appendingPathComponent(pluginID, isDirectory: true)
        case .installed:
            return
                baseURL
                .appendingPathComponent("installed", isDirectory: true)
                .appendingPathComponent(pluginID, isDirectory: true)
        case .localDev:
            return
                baseURL
                .appendingPathComponent("local-dev", isDirectory: true)
                .appendingPathComponent(pluginID, isDirectory: true)
        }
    }

    /// 返回并确保指定插件的持久化数据目录存在且不越界：
    /// `.builtIn` 保留 `PluginData/<plugin-id>/` 以兼容升级前数据，`.installed` 隔离于 `PluginData/installed/<plugin-id>/`。
    public func pluginDataDirectory(for pluginID: String, source: PluginSource = .installed) throws -> URL {
        guard PluginManifest.isValidPluginID(pluginID) else {
            throw PluginValidationError.invalidPluginID(pluginID)
        }
        try fileManager.createDirectory(at: pluginDataDirectoryURL, withIntermediateDirectories: true)
        guard let canonicalRoot = PrivacyGuard.canonicalFileURL(pluginDataDirectoryURL) else {
            throw PluginValidationError.symlinkEscape(pluginDataDirectoryURL.path)
        }
        let namespaceBase: URL
        switch source {
        case .builtIn:
            namespaceBase = canonicalRoot
        case .installed:
            namespaceBase = canonicalRoot.appendingPathComponent("installed", isDirectory: true)
        case .localDev:
            namespaceBase = canonicalRoot.appendingPathComponent("local-dev", isDirectory: true)
        }
        if source != .builtIn {
            try fileManager.createDirectory(at: namespaceBase, withIntermediateDirectories: true)
        }
        guard let canonicalNamespaceBase = PrivacyGuard.canonicalFileURL(namespaceBase),
            PluginManifest.isPath(canonicalNamespaceBase, containedWithin: canonicalRoot)
        else {
            throw PluginValidationError.symlinkEscape(namespaceBase.path)
        }
        let target = canonicalNamespaceBase.appendingPathComponent(pluginID, isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        guard let canonicalTarget = PrivacyGuard.canonicalFileURL(target),
            PluginManifest.isPath(canonicalTarget, containedWithin: canonicalNamespaceBase)
        else {
            throw PluginValidationError.symlinkEscape(target.path)
        }
        return canonicalTarget
    }

    public func pluginDataDirectory(for plugin: LoadedPlugin) throws -> URL {
        try pluginDataDirectory(for: plugin.id, source: plugin.source)
    }

    private func discoveredBuiltInPluginIDs() -> Set<String> {
        var ids: Set<String> = []
        guard let builtInDir = builtInDirectoryURL, Self.isExistingDirectory(builtInDir, fileManager: fileManager) else {
            return ids
        }
        for sub in immediatePluginSubdirectories(in: builtInDir) {
            guard let canonicalRoot = PrivacyGuard.canonicalFileURL(sub) else { continue }
            if case .success(let manifest) = PluginManifest.loadAndValidate(from: canonicalRoot, fileManager: fileManager) {
                ids.insert(manifest.id.lowercased())
            }
        }
        return ids
    }

    /// 检查给定插件 ID 是否被内置插件或官方 `com.gotoo.*` 命名空间保留，不允许 `.installed` 安装或覆盖。
    public func isReservedInstalledPluginID(_ pluginID: String) -> Bool {
        let lowered = pluginID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if PluginManifest.isReservedNamespacePluginID(lowered) {
            return true
        }
        if plugins.contains(where: { $0.source == .builtIn && $0.id.lowercased() == lowered }) {
            return true
        }
        return discoveredBuiltInPluginIDs().contains(lowered)
    }

    private struct StagedPluginPackage {
        let stagingRoot: URL
        let pluginRoot: URL
        let manifest: PluginManifest
        let sha256: String?
    }

    private func stageAndValidatePluginPackage(
        from sourceURL: URL,
        expectedSHA256: String?
    ) -> Result<StagedPluginPackage, PluginValidationError> {
        guard sourceURL.isFileURL else {
            return .failure(
                .unsupportedPackageFormat(
                    GotooL10n.text("plugin.manager.error.localOnly", defaultValue: "Only local files or directories are supported")
                )
            )
        }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            return .failure(
                .installFailed(
                    String(
                        format: GotooL10n.text("plugin.manager.error.sourceNotFound", defaultValue: "Source path does not exist: %@"),
                        sourceURL.path
                    )
                )
            )
        }

        do {
            try fileManager.createDirectory(at: installedDirectoryURL, withIntermediateDirectories: true)
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Failed to create installed plugins directory: \(error.localizedDescription, privacy: .public)"
            )
            return .failure(
                .ioError(
                    UserFacingErrorMapper.map(
                        error,
                        action: GotooL10n.text("plugin.manager.action.createPluginDir", defaultValue: "Create plugins folder")
                    ).inlineSummary
                )
            )
        }

        let stagingRoot: URL
        do {
            stagingRoot = try ArchiveBrowseService.makeStagingDirectory(appropriateFor: installedDirectoryURL)
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Failed to create plugin staging directory: \(error.localizedDescription, privacy: .public)"
            )
            return .failure(
                .ioError(
                    UserFacingErrorMapper.map(
                        error,
                        action: GotooL10n.text("plugin.manager.action.createStagingDir", defaultValue: "Create temporary install folder")
                    ).inlineSummary
                )
            )
        }

        var transferOwnership = false
        defer {
            if !transferOwnership {
                try? fileManager.removeItem(at: stagingRoot)
            }
        }

        let stagedPluginRoot: URL
        var computedSHA256: String?

        if isDir.boolValue {
            if let expectedSHA256, !expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .failure(
                    .unsupportedPackageFormat(
                        GotooL10n.text("plugin.manager.error.sha256ArchivesOnly", defaultValue: "SHA-256 verification applies only to archive files")
                    )
                )
            }
            guard let canonicalSource = PrivacyGuard.canonicalFileURL(sourceURL) else {
                return .failure(.symlinkEscape(sourceURL.path))
            }
            if case .failure(let containmentError) = Self.verifyDirectoryContainment(rootURL: canonicalSource, fileManager: fileManager) {
                return .failure(containmentError)
            }
            let copiedDir = stagingRoot.appendingPathComponent("plugin-copy", isDirectory: true)
            do {
                try fileManager.copyItem(at: canonicalSource, to: copiedDir)
            } catch {
                DiagnosticsService.pluginLogger.error(
                    "Failed to copy plugin directory from \(canonicalSource.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
                )
                return .failure(
                    .installFailed(
                        UserFacingErrorMapper.map(
                            error,
                            action: GotooL10n.text("plugin.manager.action.copyPluginDir", defaultValue: "Copy plugin folder")
                        ).inlineSummary
                    )
                )
            }
            if case .failure(let containmentError) = Self.verifyDirectoryContainment(rootURL: copiedDir, fileManager: fileManager) {
                return .failure(containmentError)
            }
            stagedPluginRoot = copiedDir
        } else {
            let lowerName = sourceURL.lastPathComponent.lowercased()
            guard lowerName.hasSuffix(".zip") else {
                return .failure(
                    .unsupportedPackageFormat(
                        GotooL10n.text(
                            "plugin.manager.error.supportedFormats",
                            defaultValue: "Only plugin directories, .gotooplugin, or .zip archives are supported"
                        )
                    )
                )
            }

            let actualSHA: String
            do {
                actualSHA = try Self.computeSHA256(of: sourceURL)
            } catch {
                DiagnosticsService.pluginLogger.error(
                    "Failed to compute plugin archive SHA-256: \(error.localizedDescription, privacy: .public)"
                )
                return .failure(
                    .ioError(
                        UserFacingErrorMapper.map(
                            error,
                            action: GotooL10n.text("plugin.manager.action.verifyPackage", defaultValue: "Verify plugin package")
                        ).inlineSummary
                    )
                )
            }
            computedSHA256 = actualSHA

            if let expectedRaw = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !expectedRaw.isEmpty {
                guard actualSHA == expectedRaw else {
                    return .failure(.checksumMismatch(expected: expectedRaw, actual: actualSHA))
                }
            }

            let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
            do {
                try fileManager.createDirectory(at: extractDir, withIntermediateDirectories: true)
            } catch {
                DiagnosticsService.pluginLogger.error(
                    "Failed to create plugin extraction directory: \(error.localizedDescription, privacy: .public)"
                )
                return .failure(
                    .ioError(
                        UserFacingErrorMapper.map(
                            error,
                            action: GotooL10n.text("plugin.manager.action.prepareExtractDir", defaultValue: "Prepare extraction folder")
                        ).inlineSummary
                    )
                )
            }

            if case .failure(let safetyErr) = ArchiveBrowseService.validateSafeExtraction(
                of: sourceURL,
                to: extractDir,
                allowSymlinks: false
            ) {
                return .failure(.unsafeArchive(safetyErr.message))
            }

            if case .failure(let unzipErr) = Self.extractZipArchive(sourceURL, to: extractDir) {
                return .failure(unzipErr)
            }

            if case .failure(let containmentErr) = ArchiveBrowseService.verifyExtractedContainment(in: extractDir) {
                return .failure(.symlinkEscape(containmentErr.message))
            }
            if case .failure(let containmentErr) = Self.verifyDirectoryContainment(rootURL: extractDir, fileManager: fileManager) {
                return .failure(containmentErr)
            }

            switch resolveExtractedPluginRoot(in: extractDir) {
            case .success(let foundRoot):
                stagedPluginRoot = foundRoot
            case .failure(let err):
                return .failure(err)
            }
        }

        let manifest: PluginManifest
        switch PluginManifest.loadAndValidate(from: stagedPluginRoot, fileManager: fileManager) {
        case .success(let validated):
            manifest = validated
        case .failure(let err):
            return .failure(err)
        }

        transferOwnership = true
        return .success(
            StagedPluginPackage(
                stagingRoot: stagingRoot,
                pluginRoot: stagedPluginRoot,
                manifest: manifest,
                sha256: computedSHA256
            )
        )
    }

    /// 以流式分块计算任意本地文件的 SHA-256（小写十六进制）。
    public nonisolated static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty {
                break
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 预检本地插件目录或归档包，校验安全边界、保留 ID 与是否将覆盖已有插件，供安装前确认弹窗展示。
    public func inspectPluginPackage(
        at sourceURL: URL,
        expectedSHA256: String? = nil
    ) -> Result<PluginInstallInspection, PluginValidationError> {
        let staged: StagedPluginPackage
        switch stageAndValidatePluginPackage(from: sourceURL, expectedSHA256: expectedSHA256) {
        case .success(let pkg):
            staged = pkg
        case .failure(let err):
            return .failure(err)
        }
        defer { try? fileManager.removeItem(at: staged.stagingRoot) }

        if isReservedInstalledPluginID(staged.manifest.id) {
            return .failure(.reservedPluginID(staged.manifest.id))
        }

        guard let canonicalInstalledDir = PrivacyGuard.canonicalFileURL(installedDirectoryURL) else {
            return .failure(.symlinkEscape(installedDirectoryURL.path))
        }
        let destinationURL = canonicalInstalledDir.appendingPathComponent(staged.manifest.id, isDirectory: true)
        guard PluginManifest.isPath(destinationURL, containedWithin: canonicalInstalledDir) else {
            return .failure(.unsafeRelativePath(staged.manifest.id))
        }

        let willReplaceExisting = fileManager.fileExists(atPath: destinationURL.path)
        var existingVersion: String?
        if willReplaceExisting {
            if case .success(let existingManifest) = PluginManifest.loadAndValidate(from: destinationURL, fileManager: fileManager) {
                existingVersion = existingManifest.version
            } else {
                existingVersion = plugin(id: staged.manifest.id)?.manifest.version
            }
        }

        return .success(
            PluginInstallInspection(
                manifest: staged.manifest,
                willReplaceExisting: willReplaceExisting,
                existingVersion: existingVersion,
                sha256: staged.sha256
            )
        )
    }

    /// 安全安装本地未打包插件目录（含 `.gotooplugin`）或 `.zip`/`.gotooplugin.zip` 归档。
    /// 默认拒绝覆盖已安装插件（需显式传入 `allowReplace: true`）并拒绝保留的内置或 `com.gotoo.*` ID。
    public func installPlugin(
        from sourceURL: URL,
        expectedSHA256: String? = nil,
        allowReplace: Bool = false,
        approvedPermissions: [PluginPermission]? = nil
    ) -> Result<PluginInstallResult, PluginValidationError> {
        let staged: StagedPluginPackage
        switch stageAndValidatePluginPackage(from: sourceURL, expectedSHA256: expectedSHA256) {
        case .success(let pkg):
            staged = pkg
        case .failure(let err):
            return .failure(err)
        }
        defer { try? fileManager.removeItem(at: staged.stagingRoot) }

        let manifest = staged.manifest
        if isReservedInstalledPluginID(manifest.id) {
            return .failure(.reservedPluginID(manifest.id))
        }

        guard let canonicalInstalledDir = PrivacyGuard.canonicalFileURL(installedDirectoryURL) else {
            return .failure(.symlinkEscape(installedDirectoryURL.path))
        }
        let destinationURL = canonicalInstalledDir.appendingPathComponent(manifest.id, isDirectory: true)
        guard PluginManifest.isPath(destinationURL, containedWithin: canonicalInstalledDir) else {
            return .failure(.unsafeRelativePath(manifest.id))
        }

        let replacedExisting = fileManager.fileExists(atPath: destinationURL.path)
        if replacedExisting && !allowReplace {
            return .failure(.pluginAlreadyInstalled(manifest.id))
        }
        do {
            if replacedExisting {
                _ = try fileManager.replaceItemAt(destinationURL, withItemAt: staged.pluginRoot)
            } else {
                try fileManager.moveItem(at: staged.pluginRoot, to: destinationURL)
            }
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Failed to install plugin \(manifest.id, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return .failure(
                .installFailed(
                    UserFacingErrorMapper.map(
                        error,
                        action: GotooL10n.text("prefs.plugins.action.install", defaultValue: "Install plugin")
                    ).inlineSummary
                )
            )
        }

        if let approvedPermissions {
            settingsUpdater { settings in
                settings.setApprovedPermissions(approvedPermissions, for: manifest.id)
            }
        }

        reloadAll()

        return .success(
            PluginInstallResult(
                pluginID: manifest.id,
                version: manifest.version,
                destinationURL: destinationURL,
                replacedExisting: replacedExisting,
                sha256: staged.sha256
            )
        )
    }

    /// 仅允许卸载位于 `installedDirectoryURL` 中的 `.installed` 插件。
    public func uninstallPlugin(id: String) -> Result<Void, PluginValidationError> {
        guard PluginManifest.isValidPluginID(id) else {
            return .failure(.invalidPluginID(id))
        }

        guard let canonicalInstalledDir = PrivacyGuard.canonicalFileURL(installedDirectoryURL) else {
            if let existing = plugin(id: id) {
                return .failure(uninstallRestrictionError(for: existing))
            }
            return .failure(.pluginNotFound(id))
        }

        let targetURL = canonicalInstalledDir.appendingPathComponent(id, isDirectory: true)
        guard PluginManifest.isPath(targetURL, containedWithin: canonicalInstalledDir) else {
            return .failure(.unsafeRelativePath(id))
        }

        guard fileManager.fileExists(atPath: targetURL.path) else {
            if let existing = plugin(id: id) {
                return .failure(uninstallRestrictionError(for: existing))
            }
            return .failure(.pluginNotFound(id))
        }

        do {
            try fileManager.removeItem(at: targetURL)
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Failed to uninstall plugin \(id, privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return .failure(
                .ioError(
                    UserFacingErrorMapper.map(
                        error,
                        action: GotooL10n.text("prefs.plugins.action.uninstall", defaultValue: "Uninstall plugin")
                    ).inlineSummary
                )
            )
        }

        settingsUpdater { settings in
            settings.revokeApprovedPermissions(for: id)
        }

        reloadAll()
        return .success(())
    }

    private func uninstallRestrictionError(for loaded: LoadedPlugin) -> PluginValidationError {
        switch loaded.source {
        case .builtIn:
            return .uninstallNotAllowed(
                String(
                    format: GotooL10n.text("plugin.manager.error.cannotUninstallBuiltIn", defaultValue: "Cannot uninstall built-in plugin \"%@\""),
                    loaded.localizedName
                )
            )
        case .localDev:
            return .uninstallNotAllowed(
                GotooL10n.text(
                    "plugin.manager.error.cannotUninstallLocalDev",
                    defaultValue: "Remove mounted local dev plugins in Developer Settings"
                )
            )
        case .installed:
            return .pluginNotFound(loaded.id)
        }
    }

    private func resolveExtractedPluginRoot(in extractDir: URL) -> Result<URL, PluginValidationError> {
        let directManifest = extractDir.appendingPathComponent("manifest.json")
        if fileManager.fileExists(atPath: directManifest.path) {
            return .success(extractDir)
        }
        let candidates = immediatePluginSubdirectories(in: extractDir)
        if candidates.count == 1,
            let only = candidates.first,
            fileManager.fileExists(atPath: only.appendingPathComponent("manifest.json").path)
        {
            return .success(only)
        }
        return .failure(
            .manifestNotFound(
                GotooL10n.text("plugin.manager.error.archiveMissingManifest", defaultValue: "No valid top-level manifest.json found in archive")
            )
        )
    }

    /// 递归检查目录中全部节点（含隐藏文件与符号链接），防止符号链接越界或断裂链接逃逸。
    public static func verifyDirectoryContainment(
        rootURL: URL,
        fileManager: FileManager = .default
    ) -> Result<Void, PluginValidationError> {
        guard let canonicalRoot = PrivacyGuard.canonicalFileURL(rootURL) else {
            return .failure(.symlinkEscape(rootURL.path))
        }
        guard
            let enumerator = fileManager.enumerator(
                at: canonicalRoot,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
                options: []
            )
        else {
            return .failure(
                .ioError(
                    String(
                        format: GotooL10n.text("plugin.manager.error.cannotEnumerateDir", defaultValue: "Unable to enumerate plugin directory: %@"),
                        canonicalRoot.path
                    )
                )
            )
        }

        while let next = enumerator.nextObject() as? URL {
            guard let resolved = PrivacyGuard.canonicalFileURL(next),
                PluginManifest.isPath(resolved, containedWithin: canonicalRoot)
            else {
                return .failure(.symlinkEscape(next.path))
            }
        }
        return .success(())
    }

    private static func extractZipArchive(_ archiveURL: URL, to destination: URL) -> Result<Void, PluginValidationError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xf", archiveURL.path, "-C", destination.path]
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        process.environment = env

        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Failed to launch tar for plugin archive: \(error.localizedDescription, privacy: .public)"
            )
            return .failure(
                .installFailed(
                    UserFacingErrorMapper.map(
                        error,
                        action: GotooL10n.text("plugin.manager.action.extractArchive", defaultValue: "Extract plugin archive")
                    ).inlineSummary
                )
            )
        }

        let errData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errMsg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackMsg = String(
                format: GotooL10n.text("plugin.manager.error.unzipFailed", defaultValue: "unzip extraction failed (exit code %lld)"),
                Int64(process.terminationStatus)
            )
            return .failure(.installFailed(errMsg.isEmpty ? fallbackMsg : errMsg))
        }
        return .success(())
    }
}
