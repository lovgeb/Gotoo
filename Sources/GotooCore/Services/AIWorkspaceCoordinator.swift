import Foundation
import GotooAI

/// 管理 Gotoo 全部 AI 内核生命周期（SQLite 存储、持久化事务时间轴、本地多模态索引库）。
@MainActor
public final class AIWorkspaceCoordinator {

    public let database: SQLiteDatabase?
    public let journal: TransactionJournal?
    public let indexStore: SemanticIndexStore?
    public let inboxEngine: AutoInboxEngine?
    public let router = AIProviderRouter()

    private var activeIndexTask: Task<Void, Never>?
    private var indexGeneration: UInt64 = 0
    private var activeInboxEvalTask: Task<Void, Never>?
    private var inboxEvalPending = false
    private var inboxWatchers: [DirectoryWatcher] = []
    private var indexActivityObservers: [UUID: @MainActor (Bool) -> Void] = [:]
    public var onIndexActivityChanged: ((Bool) -> Void)?
    public var onInboxUpdated: ((Int) -> Void)?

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
        onIndexActivityChanged?(active)
        for observer in indexActivityObservers.values {
            observer(active)
        }
    }

    public init(databaseURL: URL = SQLiteDatabase.defaultDatabaseURL) {
        if let db = try? SQLiteDatabase(url: databaseURL) {
            self.database = db
            self.journal = TransactionJournal(database: db)
            self.indexStore = SemanticIndexStore(database: db)
            self.inboxEngine = AutoInboxEngine(database: db)
        } else {
            self.database = nil
            self.journal = nil
            self.indexStore = nil
            self.inboxEngine = nil
        }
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
    ) async -> [AIRenameSuggestion] {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return [] }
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

    public func probeEngineStatus(settings: AISettings, cloudAPIKey: String?) async -> String {
        let appleAvail = await AppleFoundationProvider().availability()
        let appleStatus = appleAvail.isAvailable ? "Apple 智能就绪" : "Apple 智能未开启"

        let localStatus: String
        let isLocalHost = PrivacyGuard.isLoopbackEndpoint(settings.ollamaBaseURL)
        if !isLocalHost && settings.privacyMode == .strictLocal {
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
            let localAvail = await localOpenAI.availability()
            if localAvail.isAvailable {
                localStatus =
                    isLocalHost
                    ? "本地模型已连接 (\(settings.ollamaModel))"
                    : "自定义模型服务已连接 (\(settings.ollamaModel))"
            } else {
                localStatus = isLocalHost ? "本地模型未连接" : "自定义模型服务未连接"
            }
        }

        var parts = [appleStatus, localStatus]
        if settings.privacyMode == .hybridOptIn {
            let hasKey = (cloudAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            parts.append(hasKey ? "云端模型已配置 (\(settings.cloudModel))" : "云端模型未填写密钥")
        }
        parts.append("内置规则引擎就绪")
        return parts.joined(separator: " · ")
    }

    public func refreshAutoInboxWatchers(settings: AISettings) {
        guard !isSnapshotMode, let inboxEngine else { return }
        inboxWatchers.forEach { $0.stop() }
        inboxWatchers.removeAll()

        let rules = ((try? inboxEngine.listRules()) ?? []).filter(\.isEnabled)
        let dirs = Array(Set(rules.map(\.watchDirectory)))
        for dirPath in dirs {
            let watcher = DirectoryWatcher()
            watcher.onChange = { [weak self] in
                self?.evaluateEnabledRules(settings: settings)
            }
            watcher.watch(url: URL(fileURLWithPath: dirPath))
            inboxWatchers.append(watcher)
        }
        onInboxUpdated?(inboxEngine.pendingCount())
    }

    public func evaluateEnabledRules(settings: AISettings) {
        guard let inboxEngine else { return }
        if activeInboxEvalTask != nil {
            inboxEvalPending = true
            return
        }
        activeInboxEvalTask = Task.detached(priority: .utility) { [weak self] in
            let rules = ((try? inboxEngine.listRules()) ?? []).filter(\.isEnabled)
            for rule in rules {
                let res = await inboxEngine.evaluateRule(rule, settings: settings)
                for autoPlan in res.autoPlans {
                    _ = AIPlanExecutor.execute(plan: autoPlan, journal: self?.journal, settings: settings)
                }
            }
            let count = inboxEngine.pendingCount()
            await MainActor.run {
                guard let self else { return }
                self.onInboxUpdated?(count)
                self.activeInboxEvalTask = nil
                if self.inboxEvalPending {
                    self.inboxEvalPending = false
                    self.evaluateEnabledRules(settings: settings)
                }
            }
        }
    }
}
