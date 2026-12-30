import Foundation
import GotooAI

/// 管理 Gotoo 全部 AI 内核生命周期（SQLite 存储、持久化事务时间轴、本地多模态索引库）。
@MainActor
public final class AIWorkspaceCoordinator {

    public enum StorageHealth: Sendable, Equatable {
        case healthy
        case degraded(reason: String)

        public var isDegraded: Bool {
            if case .degraded = self { return true }
            return false
        }

        public var errorMessage: String? {
            if case .degraded(let reason) = self { return reason }
            return nil
        }
    }

    private let databaseURL: URL
    public private(set) var database: SQLiteDatabase?
    public private(set) var journal: TransactionJournal?
    public private(set) var indexStore: SemanticIndexStore?
    public private(set) var inboxEngine: AutoInboxEngine?
    public private(set) var storageHealth: StorageHealth = .healthy
    public let router = AIProviderRouter()

    private var activeIndexTask: Task<Void, Never>?
    private var indexGeneration: UInt64 = 0
    private var activeInboxEvalTask: Task<Void, Never>?
    private var inboxEvalPending = false
    private var pendingInboxEvalDirectories: Set<String>?
    private var inboxWatchersByPath: [String: DirectoryWatcher] = [:]
    private var indexActivityObservers: [UUID: @MainActor (Bool) -> Void] = [:]

    public struct AutoExecutionSummary: Sendable, Equatable {
        public let succeededCount: Int
        public let skippedCount: Int
        public let errors: [String]
        public let pendingCount: Int

        public var hasActivity: Bool {
            succeededCount > 0 || skippedCount > 0 || !errors.isEmpty
        }

        public init(succeededCount: Int, skippedCount: Int, errors: [String], pendingCount: Int) {
            self.succeededCount = succeededCount
            self.skippedCount = skippedCount
            self.errors = errors
            self.pendingCount = pendingCount
        }
    }

    public struct AIOrganizeReadinessStatus: Sendable, Equatable {
        public let effectivePermission: AIPathPermission
        public let matchedRulePath: String?
        public let hasAppleIntelligence: Bool
        public let hasLocalModel: Bool
        public let hasCloudModel: Bool
        public let isProbing: Bool
        public let permissionBadgeText: String
        public let bannerMessage: String

        public var hasConfiguredAnyExternalModel: Bool {
            hasAppleIntelligence || hasLocalModel || hasCloudModel
        }

        public init(
            effectivePermission: AIPathPermission,
            matchedRulePath: String?,
            hasAppleIntelligence: Bool,
            hasLocalModel: Bool,
            hasCloudModel: Bool,
            isProbing: Bool,
            permissionBadgeText: String,
            bannerMessage: String
        ) {
            self.effectivePermission = effectivePermission
            self.matchedRulePath = matchedRulePath
            self.hasAppleIntelligence = hasAppleIntelligence
            self.hasLocalModel = hasLocalModel
            self.hasCloudModel = hasCloudModel
            self.isProbing = isProbing
            self.permissionBadgeText = permissionBadgeText
            self.bannerMessage = bannerMessage
        }
    }

    public var activeInboxWatcherCount: Int { inboxWatchersByPath.count }
    public var onInboxUpdated: ((Int) -> Void)?
    public var onAutoExecutionCompleted: ((AutoExecutionSummary) -> Void)?
    public var onStorageHealthChanged: ((StorageHealth) -> Void)?
    public var onAutoInboxExecutionFailed: ((String, AIPlanExecutor.ExecutionReport) -> Void)?

    public var watchedAutoInboxDirectories: Set<String> {
        Set(inboxWatchersByPath.keys)
    }

    internal var hasActiveInboxEvaluationForTesting: Bool {
        activeInboxEvalTask != nil || inboxEvalPending
    }

    internal func simulateInboxWatcherChangeForTesting(directory: String) {
        let normalized = URL(fileURLWithPath: directory).standardizedFileURL.path
        inboxWatchersByPath[normalized]?.onChange?()
    }

    @discardableResult
    public func addIndexActivityObserver(_ handler: @escaping @MainActor (Bool) -> Void) -> UUID {
        let id = UUID()
        indexActivityObservers[id] = handler
        return id
    }

    public func removeIndexActivityObserver(_ id: UUID) {
        indexActivityObservers.removeValue(forKey: id)
    }

    private func notifyIndexActivityChanged(_ active: Bool) {
        for observer in indexActivityObservers.values {
            observer(active)
        }
    }

    public init(databaseURL: URL = SQLiteDatabase.defaultDatabaseURL) {
        self.databaseURL = databaseURL
        _ = openStorage()
    }

    @discardableResult
    public func retryStorageInitialization() -> Bool {
        let ok = openStorage()
        onStorageHealthChanged?(storageHealth)
        return ok
    }

    private func openStorage() -> Bool {
        do {
            let db = try SQLiteDatabase(url: databaseURL)
            self.database = db
            self.journal = TransactionJournal(database: db)
            self.indexStore = SemanticIndexStore(database: db)
            self.inboxEngine = AutoInboxEngine(database: db)
            self.storageHealth = .healthy
            return true
        } catch {
            self.database = nil
            self.journal = nil
            self.indexStore = nil
            self.inboxEngine = nil
            self.storageHealth = .degraded(reason: Self.plainLanguageStorageError(error))
            return false
        }
    }

    private static func plainLanguageStorageError(_ error: Error) -> String {
        let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            return "本地语义索引数据库无法打开，请检查目录读写权限后重试"
        }
        if raw.count > 120 {
            return String(raw.prefix(120)) + "…"
        }
        return raw
    }

    public var isSnapshotMode: Bool {
        ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] != nil
    }

    public func scheduleBackgroundIndex(for directory: URL, settings: AISettings, force: Bool = false) {
        guard directory.isFileURL else { return }
        guard let indexStore else { return }
        guard !isSnapshotMode || force else { return }
        guard settings.backgroundIndexingEnabled || force else { return }
        guard force || PrivacyGuard.shouldIndex(url: directory, settings: settings) else { return }

        activeIndexTask?.cancel()
        indexGeneration &+= 1
        let gen = indexGeneration
        notifyIndexActivityChanged(true)
        activeIndexTask = Task.detached(priority: .utility) { [weak self] in
            _ = await indexStore.indexDirectory(
                directory,
                settings: settings,
                recursive: force,
                maxFiles: force ? 1200 : 280,
                respectAllowedRoots: !force
            )
            await MainActor.run {
                guard let self, self.indexGeneration == gen else { return }
                self.notifyIndexActivityChanged(false)
            }
        }
    }

    public func searchSemantic(query: String, scopeDirectory: URL? = nil, limit: Int = 30) async -> [SearchHit] {
        guard let indexStore else { return [] }
        return await indexStore.search(query: query, scopeDirectory: scopeDirectory, limit: limit)
    }

    public func computeFolderBrief(for directory: URL, urls: [URL]) async -> FolderBrief? {
        guard directory.isFileURL, let indexStore else { return nil }
        let fileURLs = urls.filter(\.isFileURL)
        return await indexStore.computeFolderBrief(for: directory, fileURLs: fileURLs)
    }

    public func findSimilarImages(to url: URL, limit: Int = 20) async -> [SearchHit] {
        guard url.isFileURL, let indexStore else { return [] }
        return await indexStore.findSimilarImages(to: url, limit: limit)
    }

    public func clusterFiles(urls: [URL]) async -> [SemanticCluster] {
        guard let indexStore else { return [] }
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return [] }
        return await indexStore.clusterFiles(fileURLs: fileURLs)
    }

    public func findRelatedFiles(to url: URL, inDirectory dir: URL?, limit: Int = 10) async -> [RelationEdge] {
        guard url.isFileURL, let indexStore else { return [] }
        let localDir = dir.flatMap { $0.isFileURL ? $0 : nil }
        return await indexStore.findRelatedFiles(to: url, inDirectory: localDir, limit: limit)
    }

    public func buildContextSummaries(urls: [URL]) async -> [FileContextSummary] {
        let stdURLs = urls.filter(\.isFileURL).map(\.standardizedFileURL)
        let stdPaths = stdURLs.map(\.path)
        let cached = await indexStore?.indexedInfoMap(for: stdPaths) ?? [:]
        return await Task.detached(priority: .userInitiated) {
            stdURLs.map { std in
                let vals = try? std.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .tagNamesKey])
                let isDir = vals?.isDirectory ?? false
                let info = cached[std.path]
                return FileContextSummary(
                    path: std.path,
                    name: std.lastPathComponent,
                    isDirectory: isDir,
                    kind: info?.kind ?? ContentExtractor.classifyKind(for: std, isDirectory: isDir),
                    sizeBytes: Int64(vals?.fileSize ?? 0),
                    modifiedAt: vals?.contentModificationDate ?? Date(),
                    ocrSnippet: info?.ocr ?? info?.brief,
                    tags: vals?.tagNames ?? []
                )
            }
        }.value
    }

    public func planOrganization(
        intent: String,
        targetDirectory: URL,
        urls: [URL],
        origin: PlanOrigin = .intentOmnibar,
        settings: AISettings
    ) async -> AIActionPlan {
        let summaries = await buildContextSummaries(urls: urls)
        let req = AIPlanningRequest(
            intent: intent,
            targetDirectory: targetDirectory,
            files: summaries,
            origin: origin
        )
        let cloudKey = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
        return await router.planOrganization(request: req, settings: settings, cloudAPIKey: cloudKey)
    }

    public func suggestSemanticRenames(
        urls: [URL],
        pattern: String,
        settings: AISettings
    ) async -> AIRenameResult {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else {
            return AIRenameResult(suggestions: [])
        }
        // 先补充 OCR 文本以确保图像/PDF 语义准确
        if let indexStore {
            _ = await indexStore.indexFiles(urls: Array(fileURLs.prefix(30)), settings: settings)
        }
        let summaries = await buildContextSummaries(urls: fileURLs)
        let cloudKey = KeychainHelper.loadPassword(account: "gotoo-ai-cloud-key")
        return await router.suggestRenames(files: summaries, pattern: pattern, settings: settings, cloudAPIKey: cloudKey)
    }

    public func indexedDocumentCount() async -> Int {
        guard let indexStore else { return 0 }
        return await indexStore.indexedDocumentCount()
    }

    @discardableResult
    public func clearSemanticIndex() async -> Bool {
        guard let indexStore else { return false }
        do {
            try await indexStore.clearAll()
            return true
        } catch {
            return false
        }
    }

    public static func quickOrganizeReadiness(
        for directory: URL?,
        settings: AISettings,
        cloudAPIKey: String?
    ) -> AIOrganizeReadinessStatus {
        let resolution: PrivacyGuard.AIPathPermissionResolution
        if let directory, directory.isFileURL {
            resolution = PrivacyGuard.effectivePathPermissionDetail(for: directory, settings: settings)
        } else {
            let fallbackPerm: AIPathPermission = (settings.privacyMode == .hybridOptIn) ? .allowCloud : .localOnly
            resolution = PrivacyGuard.AIPathPermissionResolution(permission: fallbackPerm, matchedRulePath: nil, isFromPathRule: false)
        }
        let permBadge = AIPathPermissionFormatter.summaryText(
            for: AIPathPermissionFormatter.resolve(for: directory, resolution: resolution, settings: settings)
        )
        let trimmedKey = (cloudAPIKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCloudCandidate =
            (resolution.permission == .allowCloud) && !trimmedKey.isEmpty && !settings.cloudBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasLocalCandidate =
            !settings.ollamaBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL) || resolution.permission == .allowCloud)

        let msg: String
        if !hasLocalCandidate && !hasCloudCandidate {
            msg = "未检测到本地或云端模型 · \(permBadge) · 将使用内置规则引擎整理"
        } else {
            msg = "正在检测可用 AI 模型… · \(permBadge)"
        }
        return AIOrganizeReadinessStatus(
            effectivePermission: resolution.permission,
            matchedRulePath: resolution.matchedRulePath,
            hasAppleIntelligence: false,
            hasLocalModel: false,
            hasCloudModel: false,
            isProbing: true,
            permissionBadgeText: permBadge,
            bannerMessage: msg
        )
    }

    public func probeOrganizeReadiness(
        for directory: URL?,
        settings: AISettings,
        cloudAPIKey: String?
    ) async -> AIOrganizeReadinessStatus {
        let resolution: PrivacyGuard.AIPathPermissionResolution
        if let directory, directory.isFileURL {
            resolution = PrivacyGuard.effectivePathPermissionDetail(for: directory, settings: settings)
        } else {
            let fallbackPerm: AIPathPermission = (settings.privacyMode == .hybridOptIn) ? .allowCloud : .localOnly
            resolution = PrivacyGuard.AIPathPermissionResolution(permission: fallbackPerm, matchedRulePath: nil, isFromPathRule: false)
        }
        let permBadge = AIPathPermissionFormatter.summaryText(
            for: AIPathPermissionFormatter.resolve(for: directory, resolution: resolution, settings: settings)
        )

        let appleAvail = await AppleFoundationProvider().availability()
        let hasApple = appleAvail.isAvailable

        var hasLocal = false
        let isLocalHost = PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL)
        if isLocalHost || resolution.permission == .allowCloud {
            let localOpenAI = OpenAICompatibleProvider(
                providerID: "local-openai",
                displayName: "本地模型",
                isCloud: !isLocalHost,
                baseURL: settings.ollamaBaseURL,
                modelName: settings.ollamaModel,
                apiKey: nil
            )
            let localAvail = isLocalHost ? await localOpenAI.availability() : await localOpenAI.probeRemoteAvailability()
            hasLocal = localAvail.isAvailable
        }

        var hasCloud = false
        let trimmedKey = (cloudAPIKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if resolution.permission == .allowCloud, !trimmedKey.isEmpty {
            let cloudOpenAI = OpenAICompatibleProvider(
                providerID: "cloud-byok",
                displayName: "云端模型",
                isCloud: true,
                baseURL: settings.cloudBaseURL,
                modelName: settings.cloudModel,
                apiKey: trimmedKey
            )
            let cloudAvail = await cloudOpenAI.probeRemoteAvailability()
            hasCloud = cloudAvail.isAvailable
        }

        let bannerMessage: String
        if !hasApple && !hasLocal && !hasCloud {
            if resolution.permission == .localOnly {
                bannerMessage = "未配置或未连接本地模型 · \(permBadge) · 将使用内置规则引擎整理"
            } else {
                bannerMessage = "尚未配置本地或云端模型 · \(permBadge) · 将使用内置规则引擎整理"
            }
        } else {
            var readyNames: [String] = []
            if hasApple {
                readyNames.append("Apple 端侧智能")
            }
            if hasLocal {
                readyNames.append("本地模型 (\(settings.ollamaModel))")
            }
            if hasCloud {
                readyNames.append("云端模型 (\(settings.cloudModel))")
            }
            bannerMessage = "已就绪：\(readyNames.joined(separator: " / ")) · \(permBadge)"
        }

        return AIOrganizeReadinessStatus(
            effectivePermission: resolution.permission,
            matchedRulePath: resolution.matchedRulePath,
            hasAppleIntelligence: hasApple,
            hasLocalModel: hasLocal,
            hasCloudModel: hasCloud,
            isProbing: false,
            permissionBadgeText: permBadge,
            bannerMessage: bannerMessage
        )
    }

    public func probeEngineStatus(settings: AISettings, cloudAPIKey: String?) async -> String {
        let appleAvail = await AppleFoundationProvider().availability()
        let appleStatus = appleAvail.isAvailable ? "Apple 智能就绪" : "Apple 智能未开启"

        let allowRemoteEndpoint = settings.privacyMode == .hybridOptIn || settings.hasAllowCloudPathRules
        let localStatus: String
        let isLocalHost = PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL)
        if !isLocalHost && !allowRemoteEndpoint {
            localStatus = "本地模型已拦截（仅限本地模式不允许连接外部地址）"
        } else {
            let localOpenAI = OpenAICompatibleProvider(
                providerID: "local-openai",
                displayName: "本地模型",
                isCloud: !isLocalHost,
                baseURL: settings.ollamaBaseURL,
                modelName: settings.ollamaModel,
                apiKey: nil
            )
            let localAvail = isLocalHost ? await localOpenAI.availability() : await localOpenAI.probeRemoteAvailability()
            if localAvail.isAvailable {
                localStatus =
                    isLocalHost
                    ? "Ollama 已连接 (\(settings.ollamaModel))"
                    : "远程兼容模型已连接 (\(settings.ollamaModel))"
            } else {
                localStatus =
                    isLocalHost
                    ? "Ollama 不可用（\(localAvail.reason)）"
                    : "远程兼容模型不可用（\(localAvail.reason)）"
            }
        }

        var parts = [appleStatus, localStatus]
        if allowRemoteEndpoint {
            let cloudOpenAI = OpenAICompatibleProvider(
                providerID: "cloud-byok",
                displayName: "云端模型",
                isCloud: true,
                baseURL: settings.cloudBaseURL,
                modelName: settings.cloudModel,
                apiKey: cloudAPIKey
            )
            let cloudAvail = await cloudOpenAI.probeRemoteAvailability()
            if cloudAvail.isAvailable {
                parts.append("云端模型已连接 (\(settings.cloudModel))")
            } else {
                let cleanReason = cloudAvail.reason
                    .replacingOccurrences(of: " (BYOK)", with: "")
                    .replacingOccurrences(of: "BYOK", with: "自定义云端")
                parts.append("云端模型不可用（\(cleanReason)）")
            }
        }
        parts.append("内置规则引擎就绪")
        return parts.joined(separator: " · ")
    }

    public func refreshAutoInboxWatchers(settings: AISettings, evaluateNewlyWatched: Bool = false) {
        guard !isSnapshotMode, let inboxEngine else { return }

        let rules = ((try? inboxEngine.listRules()) ?? []).filter(\.isEnabled)
        let enabledPaths = Set(rules.map { URL(fileURLWithPath: $0.watchDirectory).standardizedFileURL.path })
        let previousPaths = Set(inboxWatchersByPath.keys)

        for obsoletePath in previousPaths.subtracting(enabledPaths) {
            inboxWatchersByPath[obsoletePath]?.stop()
            inboxWatchersByPath.removeValue(forKey: obsoletePath)
        }

        var newlyWatchedPaths: Set<String> = []
        for dirPath in enabledPaths {
            if let existing = inboxWatchersByPath[dirPath] {
                existing.onChange = { [weak self] in
                    self?.evaluateEnabledRules(settings: settings, onlyDirectories: [dirPath])
                }
                if !existing.isWatching {
                    existing.watch(url: URL(fileURLWithPath: dirPath))
                }
            } else {
                let watcher = DirectoryWatcher()
                watcher.onChange = { [weak self] in
                    self?.evaluateEnabledRules(settings: settings, onlyDirectories: [dirPath])
                }
                watcher.watch(url: URL(fileURLWithPath: dirPath))
                inboxWatchersByPath[dirPath] = watcher
                newlyWatchedPaths.insert(dirPath)
            }
        }
        onInboxUpdated?(inboxEngine.pendingCount())
        if evaluateNewlyWatched && !newlyWatchedPaths.isEmpty {
            evaluateEnabledRules(settings: settings, onlyDirectories: newlyWatchedPaths)
        }
    }

    public func evaluateEnabledRules(settings: AISettings, onlyDirectories: Set<String>? = nil) {
        guard let inboxEngine else { return }
        let normalizedFilter = onlyDirectories.map { Set($0.map { URL(fileURLWithPath: $0).standardizedFileURL.path }) }
        if activeInboxEvalTask != nil {
            if !inboxEvalPending {
                inboxEvalPending = true
                pendingInboxEvalDirectories = normalizedFilter
            } else if let existing = pendingInboxEvalDirectories, let next = normalizedFilter {
                pendingInboxEvalDirectories = existing.union(next)
            } else {
                pendingInboxEvalDirectories = nil
            }
            return
        }
        let currentJournal = self.journal
        activeInboxEvalTask = Task.detached(priority: .utility) { [weak self] in
            let rules = ((try? inboxEngine.listRules()) ?? []).filter { rule in
                guard rule.isEnabled else { return false }
                if let normalizedFilter {
                    let ruleDir = URL(fileURLWithPath: rule.watchDirectory).standardizedFileURL.path
                    return normalizedFilter.contains(ruleDir)
                }
                return true
            }
            var totalSucceeded = 0
            var totalSkipped = 0
            var totalErrors: [String] = []
            var failures: [(ruleName: String, report: AIPlanExecutor.ExecutionReport)] = []
            for rule in rules {
                let res = await inboxEngine.evaluateRule(rule, settings: settings)
                for autoPlan in res.autoPlans {
                    let report = AIPlanExecutor.execute(plan: autoPlan, journal: currentJournal, settings: settings)
                    totalSucceeded += report.succeededCount
                    totalSkipped += report.skippedCount
                    totalErrors.append(contentsOf: report.errors)
                    if !report.errors.isEmpty {
                        failures.append((ruleName: rule.name, report: report))
                    }
                }
            }
            let count = inboxEngine.pendingCount()
            let summary = AutoExecutionSummary(
                succeededCount: totalSucceeded,
                skippedCount: totalSkipped,
                errors: totalErrors,
                pendingCount: count
            )
            let recordedFailures = failures
            await MainActor.run {
                guard let self else { return }
                self.onInboxUpdated?(count)
                if summary.hasActivity {
                    self.onAutoExecutionCompleted?(summary)
                }
                for failure in recordedFailures {
                    self.onAutoInboxExecutionFailed?(failure.ruleName, failure.report)
                }
                self.activeInboxEvalTask = nil
                if self.inboxEvalPending {
                    let nextDirs = self.pendingInboxEvalDirectories
                    self.inboxEvalPending = false
                    self.pendingInboxEvalDirectories = nil
                    self.evaluateEnabledRules(settings: settings, onlyDirectories: nextDirs)
                }
            }
        }
    }
}
