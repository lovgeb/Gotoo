import CoreSpotlight
import Darwin
import Foundation
import GotooAI
import UniformTypeIdentifiers

/// CoreSpotlight domain identifiers owned by Gotoo.
public enum SpotlightDomain: String, CaseIterable, Hashable, Sendable {
    case workspaces = "com.gotoo.workspaces"
    case projectHubs = "com.gotoo.projectHubs"
    case bookmarkCollections = "com.gotoo.bookmarkCollections"
    case savedLinks = "com.gotoo.savedLinks"
}

/// Deterministic Spotlight unique identifier codec shared between indexing and continuation routing.
public enum SpotlightItemIdentifier: Equatable, Hashable, Sendable {
    case workspace(UUID)
    case projectHub(UUID)
    case bookmarkCollection(UUID)
    case savedLink(UUID)

    private static let workspacePrefix = "gotoo-workspace-"
    private static let projectHubPrefix = "gotoo-project-hub-"
    private static let bookmarkCollectionPrefix = "gotoo-bookmark-collection-"
    private static let savedLinkPrefix = "gotoo-saved-link-"

    public var uniqueIdentifier: String {
        switch self {
        case .workspace(let id):
            return "\(Self.workspacePrefix)\(id.uuidString)"
        case .projectHub(let id):
            return "\(Self.projectHubPrefix)\(id.uuidString)"
        case .bookmarkCollection(let id):
            return "\(Self.bookmarkCollectionPrefix)\(id.uuidString)"
        case .savedLink(let id):
            return "\(Self.savedLinkPrefix)\(id.uuidString)"
        }
    }

    public var domain: SpotlightDomain {
        switch self {
        case .workspace:
            return .workspaces
        case .projectHub:
            return .projectHubs
        case .bookmarkCollection:
            return .bookmarkCollections
        case .savedLink:
            return .savedLinks
        }
    }

    public static func parse(_ raw: String) -> SpotlightItemIdentifier? {
        if raw.hasPrefix(workspacePrefix),
            let id = UUID(uuidString: String(raw.dropFirst(workspacePrefix.count)))
        {
            return .workspace(id)
        }
        if raw.hasPrefix(projectHubPrefix),
            let id = UUID(uuidString: String(raw.dropFirst(projectHubPrefix.count)))
        {
            return .projectHub(id)
        }
        if raw.hasPrefix(bookmarkCollectionPrefix),
            let id = UUID(uuidString: String(raw.dropFirst(bookmarkCollectionPrefix.count)))
        {
            return .bookmarkCollection(id)
        }
        if raw.hasPrefix(savedLinkPrefix),
            let id = UUID(uuidString: String(raw.dropFirst(savedLinkPrefix.count)))
        {
            return .savedLink(id)
        }
        return nil
    }
}

/// Abstraction over CoreSpotlight's `CSSearchableIndex` for deterministic unit testing.
@MainActor
public protocol SpotlightSearchableIndex: AnyObject {
    func indexSearchableItems(_ items: [CSSearchableItem])
    func deleteSearchableItems(withIdentifiers identifiers: [String])
    func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String])
}

/// Production CoreSpotlight adapter backed by `CSSearchableIndex.default()`.
@MainActor
public final class CoreSpotlightSearchableIndex: SpotlightSearchableIndex {
    public init() {}

    public func indexSearchableItems(_ items: [CSSearchableItem]) {
        guard !items.isEmpty else { return }
        CSSearchableIndex.default().indexSearchableItems(items) { _ in }
    }

    public func deleteSearchableItems(withIdentifiers identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: identifiers) { _ in }
    }

    public func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) {
        guard !domainIdentifiers.isEmpty else { return }
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: domainIdentifiers) { _ in }
    }
}

/// Coordinates incremental per-domain CoreSpotlight indexing with debounced diffs,
/// localized metadata, archived-hub exclusion, PrivacyGuard filtering, and category toggles.
@MainActor
public final class SpotlightIndexCoordinator {

    private struct IndexedCandidate {
        let identifier: String
        let fingerprint: String
        let item: CSSearchableItem
    }

    private let searchableIndex: any SpotlightSearchableIndex
    private let isInjectedMockIndex: Bool
    private let debounceInterval: Duration
    private var indexedFingerprints: [SpotlightDomain: [String: String]] = [:]
    private var pendingDomains: Set<SpotlightDomain> = []
    private var pendingSettings: UserSettings?
    private var debounceTask: Task<Void, Never>?

    public init(
        searchableIndex: (any SpotlightSearchableIndex)? = nil,
        debounceInterval: Duration = .milliseconds(250)
    ) {
        if let searchableIndex {
            self.searchableIndex = searchableIndex
            self.isInjectedMockIndex = true
        } else {
            self.searchableIndex = CoreSpotlightSearchableIndex()
            self.isInjectedMockIndex = false
        }
        self.debounceInterval = debounceInterval
    }

    private var canWriteToSpotlight: Bool {
        if isInjectedMockIndex {
            return true
        }
        return ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil && !SettingsStore.isRunningUnitTests
    }

    public func trackedIdentifiers(for domain: SpotlightDomain) -> Set<String> {
        guard let keys = indexedFingerprints[domain]?.keys else { return [] }
        return Set(keys)
    }

    /// Synchronizes all four Spotlight domains immediately or via the debounce window.
    public func syncAll(from settings: UserSettings, immediate: Bool = false) {
        if immediate {
            cancelPendingSync()
            for domain in SpotlightDomain.allCases {
                applySync(for: domain, settings: settings)
            }
        } else {
            scheduleSync(for: Set(SpotlightDomain.allCases), settings: settings)
        }
    }

    /// Synchronizes a single domain immediately (for example, when re-enabling a category toggle).
    public func syncDomain(_ domain: SpotlightDomain, from settings: UserSettings, immediate: Bool = true) {
        if immediate {
            pendingDomains.remove(domain)
            applySync(for: domain, settings: settings)
        } else {
            scheduleSync(for: [domain], settings: settings)
        }
    }

    /// Immediately removes all CoreSpotlight items in a single disabled domain without affecting other domains.
    public func disableDomain(_ domain: SpotlightDomain) {
        pendingDomains.remove(domain)
        indexedFingerprints[domain] = nil
        guard canWriteToSpotlight else { return }
        searchableIndex.deleteSearchableItems(withDomainIdentifiers: [domain.rawValue])
    }

    /// Schedules a debounced incremental diff for the given domains.
    public func scheduleSync(for domains: Set<SpotlightDomain>, settings: UserSettings) {
        guard !domains.isEmpty else { return }
        guard canWriteToSpotlight else { return }
        pendingDomains.formUnion(domains)
        pendingSettings = settings
        debounceTask?.cancel()
        if debounceInterval == .zero {
            flushPendingSync()
            return
        }
        let delay = debounceInterval
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            self?.flushPendingSync()
        }
    }

    /// Immediately executes any pending debounced Spotlight diff.
    public func flushPendingSync() {
        debounceTask?.cancel()
        debounceTask = nil
        guard let settings = pendingSettings, !pendingDomains.isEmpty else { return }
        let domainsToSync = pendingDomains
        pendingDomains.removeAll()
        pendingSettings = nil
        for domain in SpotlightDomain.allCases where domainsToSync.contains(domain) {
            applySync(for: domain, settings: settings)
        }
    }

    public func cancelPendingSync() {
        debounceTask?.cancel()
        debounceTask = nil
        pendingDomains.removeAll()
        pendingSettings = nil
    }

    /// Convenience helper for syncing only workspaces immediately.
    public func syncWorkspaces(_ workspaces: [SavedWorkspace], enabled: Bool = true) {
        guard canWriteToSpotlight else { return }
        guard enabled else {
            disableDomain(.workspaces)
            return
        }
        let candidates = buildWorkspaceCandidates(workspaces)
        commitIncrementalDiff(domain: .workspaces, candidates: candidates)
    }

    private func applySync(for domain: SpotlightDomain, settings: UserSettings) {
        guard canWriteToSpotlight else { return }
        guard isDomainEnabled(domain, in: settings) else {
            disableDomain(domain)
            return
        }
        let candidates: [IndexedCandidate]
        switch domain {
        case .workspaces:
            candidates = buildWorkspaceCandidates(settings.workspaces)
        case .projectHubs:
            candidates = buildProjectHubCandidates(settings.projectHubs)
        case .bookmarkCollections:
            candidates = buildBookmarkCollectionCandidates(
                settings.bookmarkCollections,
                bookmarks: settings.bookmarks
            )
        case .savedLinks:
            candidates = buildSavedLinkCandidates(settings.bookmarks)
        }
        commitIncrementalDiff(domain: domain, candidates: candidates)
    }

    private func isDomainEnabled(_ domain: SpotlightDomain, in settings: UserSettings) -> Bool {
        switch domain {
        case .workspaces:
            return settings.spotlightIndexWorkspaces
        case .projectHubs:
            return settings.spotlightIndexProjectHubs
        case .bookmarkCollections:
            return settings.spotlightIndexBookmarkCollections
        case .savedLinks:
            return settings.spotlightIndexSavedLinks
        }
    }

    private func commitIncrementalDiff(domain: SpotlightDomain, candidates: [IndexedCandidate]) {
        let previous = indexedFingerprints[domain] ?? [:]
        var nextMap: [String: String] = [:]
        nextMap.reserveCapacity(candidates.count)
        var itemsToUpsert: [CSSearchableItem] = []

        for candidate in candidates {
            nextMap[candidate.identifier] = candidate.fingerprint
            if previous[candidate.identifier] != candidate.fingerprint {
                itemsToUpsert.append(candidate.item)
            }
        }

        let removedIDs = previous.keys.filter { nextMap[$0] == nil }.sorted()
        if !removedIDs.isEmpty {
            searchableIndex.deleteSearchableItems(withIdentifiers: removedIDs)
        }
        if !itemsToUpsert.isEmpty {
            searchableIndex.indexSearchableItems(itemsToUpsert)
        }
        indexedFingerprints[domain] = nextMap
    }

    private func buildWorkspaceCandidates(_ workspaces: [SavedWorkspace]) -> [IndexedCandidate] {
        let titleFormat = GotooL10n.text("spotlight.workspace.titleFormat", defaultValue: "Gotoo Workspace · %@")
        let descFormat = GotooL10n.text("spotlight.workspace.descriptionFormat", defaultValue: "Gotoo workspace with %lld tab(s)")
        let keywordLabel = GotooL10n.text("spotlight.workspace.keyword", defaultValue: "Workspace")

        return workspaces.map { ws in
            let id = SpotlightItemIdentifier.workspace(ws.id).uniqueIdentifier
            let title = String(format: titleFormat, ws.name)
            let description = String(format: descFormat, Int64(ws.tabs.count))
            let safeFolderKeywords = Self.sanitizedFolderKeywords(from: ws.tabs.flatMap(\.panePaths))
            let keywords = Self.deduplicatedKeywords(["Gotoo", keywordLabel, ws.name] + safeFolderKeywords)

            let attrs = CSSearchableItemAttributeSet(contentType: UTType.folder)
            attrs.title = title
            attrs.contentDescription = description
            attrs.keywords = keywords

            let item = CSSearchableItem(
                uniqueIdentifier: id,
                domainIdentifier: SpotlightDomain.workspaces.rawValue,
                attributeSet: attrs
            )
            let fingerprint = Self.makeFingerprint(title: title, description: description, keywords: keywords, urlString: nil)
            return IndexedCandidate(identifier: id, fingerprint: fingerprint, item: item)
        }
    }

    private func buildProjectHubCandidates(_ hubs: [ProjectHub]) -> [IndexedCandidate] {
        let titleFormat = GotooL10n.text("spotlight.projectHub.titleFormat", defaultValue: "Gotoo Project Hub · %@")
        let descFormat = GotooL10n.text("spotlight.projectHub.descriptionFormat", defaultValue: "Gotoo project hub with %lld item(s)")
        let keywordLabel = GotooL10n.text("spotlight.projectHub.keyword", defaultValue: "Project Hub")

        return hubs.compactMap { hub in
            guard !hub.isArchived else { return nil }
            let visibleItems = hub.items.filter { !Self.isSensitiveHubItem($0) }
            let id = SpotlightItemIdentifier.projectHub(hub.id).uniqueIdentifier
            let title = String(format: titleFormat, hub.name)
            let description = String(format: descFormat, Int64(visibleItems.count))
            let itemTitles = visibleItems.map(\.displayTitle)
            let keywords = Self.deduplicatedKeywords(["Gotoo", keywordLabel, hub.name] + itemTitles)

            let attrs = CSSearchableItemAttributeSet(contentType: UTType.folder)
            attrs.title = title
            attrs.contentDescription = description
            attrs.keywords = keywords

            let item = CSSearchableItem(
                uniqueIdentifier: id,
                domainIdentifier: SpotlightDomain.projectHubs.rawValue,
                attributeSet: attrs
            )
            let fingerprint = Self.makeFingerprint(title: title, description: description, keywords: keywords, urlString: nil)
            return IndexedCandidate(identifier: id, fingerprint: fingerprint, item: item)
        }
    }

    private func buildBookmarkCollectionCandidates(
        _ collections: [BookmarkCollection],
        bookmarks: [SavedBookmark]
    ) -> [IndexedCandidate] {
        let titleFormat = GotooL10n.text("spotlight.bookmarkCollection.titleFormat", defaultValue: "Gotoo Collection · %@")
        let descFormat = GotooL10n.text("spotlight.bookmarkCollection.descriptionFormat", defaultValue: "Gotoo bookmark collection with %lld item(s)")
        let keywordLabel = GotooL10n.text("spotlight.bookmarkCollection.keyword", defaultValue: "Collection")

        return collections.map { collection in
            let memberCount = bookmarks.filter { bookmark in
                guard bookmark.collectionID == collection.id else { return false }
                return !Self.isSensitiveLocalBookmark(bookmark)
            }.count
            let id = SpotlightItemIdentifier.bookmarkCollection(collection.id).uniqueIdentifier
            let title = String(format: titleFormat, collection.name)
            let description = String(format: descFormat, Int64(memberCount))
            let keywords = Self.deduplicatedKeywords(["Gotoo", keywordLabel, collection.name])

            let attrs = CSSearchableItemAttributeSet(contentType: UTType.content)
            attrs.title = title
            attrs.contentDescription = description
            attrs.keywords = keywords

            let item = CSSearchableItem(
                uniqueIdentifier: id,
                domainIdentifier: SpotlightDomain.bookmarkCollections.rawValue,
                attributeSet: attrs
            )
            let fingerprint = Self.makeFingerprint(title: title, description: description, keywords: keywords, urlString: nil)
            return IndexedCandidate(identifier: id, fingerprint: fingerprint, item: item)
        }
    }

    private func buildSavedLinkCandidates(_ bookmarks: [SavedBookmark]) -> [IndexedCandidate] {
        let descFormat = GotooL10n.text("spotlight.savedLink.descriptionFormat", defaultValue: "Saved link on %@")
        let keywordLabel = GotooL10n.text("spotlight.savedLink.keyword", defaultValue: "Saved Link")

        return bookmarks.compactMap { bookmark in
            guard bookmark.isWebLink,
                let url = bookmark.resolvedWebURL,
                LinkMetadataService.isSupportedWebURL(url)
            else {
                return nil
            }
            let id = SpotlightItemIdentifier.savedLink(bookmark.id).uniqueIdentifier
            let title = bookmark.displayTitle
            let host = bookmark.linkMetadata?.displayDomain ?? url.host ?? url.absoluteString
            let description = String(format: descFormat, host)
            let keywords = Self.deduplicatedKeywords(["Gotoo", keywordLabel, title, host] + bookmark.tags)

            let attrs = CSSearchableItemAttributeSet(contentType: UTType.url)
            attrs.title = title
            attrs.contentDescription = description
            attrs.url = url
            attrs.keywords = keywords

            let item = CSSearchableItem(
                uniqueIdentifier: id,
                domainIdentifier: SpotlightDomain.savedLinks.rawValue,
                attributeSet: attrs
            )
            let fingerprint = Self.makeFingerprint(
                title: title,
                description: description,
                keywords: keywords,
                urlString: url.absoluteString
            )
            return IndexedCandidate(identifier: id, fingerprint: fingerprint, item: item)
        }
    }

    private static func isSensitiveLocalPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/") else { return false }
        let fileURL = URL(fileURLWithPath: trimmed)
        return PrivacyGuard.isSensitive(url: fileURL)
    }

    private static func isSensitiveHubItem(_ item: ProjectHubItem) -> Bool {
        switch item.kind {
        case .folder, .file, .image, .document:
            return isSensitiveLocalPath(item.target)
        case .webLink, .cloudItem, .remoteItem:
            return false
        }
    }

    private static func isSensitiveLocalBookmark(_ bookmark: SavedBookmark) -> Bool {
        guard !bookmark.isWebLink else { return false }
        return isSensitiveLocalPath(bookmark.path)
    }

    private static func sanitizedFolderKeywords(from rawPaths: [String]) -> [String] {
        var result: [String] = []
        for path in rawPaths {
            guard path.hasPrefix("/") else { continue }
            guard !isSensitiveLocalPath(path) else { continue }
            let name = URL(fileURLWithPath: path).lastPathComponent
            if !name.isEmpty, name != "/" {
                result.append(name)
            }
        }
        return result
    }

    private static func deduplicatedKeywords(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for entry in raw {
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lowered = trimmed.lowercased()
            if seen.insert(lowered).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private static func makeFingerprint(
        title: String,
        description: String,
        keywords: [String],
        urlString: String?
    ) -> String {
        [title, description, keywords.joined(separator: "\u{1F}"), urlString ?? ""].joined(separator: "\u{1E}")
    }
}

/// 系统生态集成桥：
/// 1. 导出 Gotoo 活动工作区上下文供 MCP Agent 只读感知；
/// 2. 监听外部 MCP Agent 投递的待审计划目录并唤起 Ghost-Diff；
/// 3. 将工作区与高质量索引摘要同步至 macOS CoreSpotlight。
@MainActor
public final class SystemIntegrationService {

    public static let shared = SystemIntegrationService()

    public let spotlightCoordinator = SpotlightIndexCoordinator()

    private let plansWatcher = DirectoryWatcher()
    private var publishDebounceWork: DispatchWorkItem?
    public var onIncomingExternalPlan: ((AIActionPlan) -> Void)?

    private init() {}

    public func publishWorkspaceContext(
        activeDirectory: URL?,
        selection: [FileEntry],
        stash: [FileEntry],
        openDirectories: [URL]
    ) {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let snap = MCPServerBridge.WorkspaceContextSnapshot(
            updatedAt: Date(),
            activeDirectory: activeDirectory?.path ?? "",
            selectedPaths: selection.map { $0.url.path },
            stashPaths: stash.map { $0.url.path },
            openDirectories: openDirectories.map(\.path)
        )
        publishDebounceWork?.cancel()
        let work = DispatchWorkItem {
            DispatchQueue.global(qos: .utility).async {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted]
                enc.dateEncodingStrategy = .iso8601
                if let data = try? enc.encode(snap) {
                    try? FileManager.default.createDirectory(
                        at: MCPServerBridge.defaultSupportDirectory,
                        withIntermediateDirectories: true
                    )
                    try? data.write(to: MCPServerBridge.defaultContextURL, options: .atomic)
                }
            }
        }
        publishDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    public func startWatchingPendingMCPPlans() {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let dir = MCPServerBridge.defaultPendingPlansDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        plansWatcher.onChange = { [weak self] in
            self?.consumePendingPlans()
        }
        plansWatcher.watch(url: dir)
        consumePendingPlans()
    }

    public func consumePendingPlans() {
        let dir = MCPServerBridge.defaultPendingPlansDirectory
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var sawIncompleteRecentFile = false
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: file),
                let plan = try? decoder.decode(AIActionPlan.self, from: data)
            {
                try? fm.removeItem(at: file)
                onIncomingExternalPlan?(plan)
            } else {
                // 若文件在 2 秒内刚修改，可能外部进程仍在写入，延迟重试而不直接误删
                let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(mod) < 2.0 {
                    sawIncompleteRecentFile = true
                } else {
                    try? fm.removeItem(at: file)
                }
            }
        }
        if sawIncompleteRecentFile {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.consumePendingPlans()
            }
        }
    }

    public func indexWorkspacesInSpotlight(_ workspaces: [SavedWorkspace]) {
        spotlightCoordinator.syncWorkspaces(
            workspaces,
            enabled: AppState.shared.settings.spotlightIndexWorkspaces
        )
    }

    public enum MCPConfigFormat: String, Sendable, Equatable {
        case json
        case toml
    }

    public enum MCPClientKind: String, CaseIterable, Sendable, Equatable {
        case claudeDesktop
        case claudeCode
        case cursor
        case windsurf
        case codex
        case geminiCLI
        case copilot
        case openCode
        case antigravity

        public var displayName: String {
            switch self {
            case .claudeDesktop:
                return "Claude Desktop"
            case .claudeCode:
                return "Claude Code"
            case .cursor:
                return "Cursor"
            case .windsurf:
                return "Windsurf"
            case .codex:
                return "Codex"
            case .geminiCLI:
                return "Gemini CLI"
            case .copilot:
                return "GitHub Copilot"
            case .openCode:
                return "OpenCode"
            case .antigravity:
                return "Antigravity"
            }
        }

        public var configFormat: MCPConfigFormat {
            self == .codex ? .toml : .json
        }

        public var configRelativePath: String {
            switch self {
            case .claudeDesktop:
                return "Library/Application Support/Claude/claude_desktop_config.json"
            case .claudeCode:
                return ".claude.json"
            case .cursor:
                return ".cursor/mcp.json"
            case .windsurf:
                return ".codeium/windsurf/mcp_config.json"
            case .codex:
                return ".codex/config.toml"
            case .geminiCLI:
                return ".gemini/settings.json"
            case .copilot:
                return ".copilot/mcp-config.json"
            case .openCode:
                return ".config/opencode/opencode.json"
            case .antigravity:
                return ".gemini/antigravity/mcp_config.json"
            }
        }

        public func configFileURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
            homeDirectory.appendingPathComponent(configRelativePath, isDirectory: false).standardizedFileURL
        }

        fileprivate var appBundleNames: [String] {
            switch self {
            case .claudeDesktop:
                return ["Claude.app"]
            case .claudeCode:
                return []
            case .cursor:
                return ["Cursor.app"]
            case .windsurf:
                return ["Windsurf.app"]
            case .codex:
                return ["Codex.app"]
            case .geminiCLI:
                return []
            case .copilot:
                return []
            case .openCode:
                return []
            case .antigravity:
                return ["Antigravity.app"]
            }
        }

        fileprivate var homeMarkerRelativePaths: [String] {
            switch self {
            case .claudeDesktop:
                return ["Library/Application Support/Claude"]
            case .claudeCode:
                return [".claude"]
            case .cursor:
                return [".cursor"]
            case .windsurf:
                return [".codeium/windsurf"]
            case .codex:
                return [".codex"]
            case .geminiCLI:
                return [".gemini"]
            case .copilot:
                return [".copilot"]
            case .openCode:
                return [".config/opencode", ".local/share/opencode"]
            case .antigravity:
                return [".gemini/antigravity", ".antigravity"]
            }
        }

        fileprivate var cliBinaryNames: [String] {
            switch self {
            case .claudeDesktop:
                return []
            case .claudeCode:
                return ["claude"]
            case .cursor:
                return ["cursor"]
            case .windsurf:
                return ["windsurf"]
            case .codex:
                return ["codex"]
            case .geminiCLI:
                return ["gemini"]
            case .copilot:
                return ["copilot", "github-copilot-cli"]
            case .openCode:
                return ["opencode"]
            case .antigravity:
                return ["antigravity", "agy"]
            }
        }
    }

    public enum MCPClientConnectionState: String, Sendable, Equatable {
        case notInstalled
        case installed
        case connected
        case pathOutdated
    }

    public struct MCPClientStatus: Sendable, Equatable, Identifiable {
        public var id: String { client.rawValue }
        public let client: MCPClientKind
        public let state: MCPClientConnectionState
        public let configURL: URL
        public let configFileExists: Bool
        public let configuredCommand: String?
        public let configuredArgs: [String]
        public let expectedCommand: String

        public init(
            client: MCPClientKind,
            state: MCPClientConnectionState,
            configURL: URL,
            configFileExists: Bool,
            configuredCommand: String?,
            configuredArgs: [String],
            expectedCommand: String
        ) {
            self.client = client
            self.state = state
            self.configURL = configURL
            self.configFileExists = configFileExists
            self.configuredCommand = configuredCommand
            self.configuredArgs = configuredArgs
            self.expectedCommand = expectedCommand
        }
    }

    public enum MCPConfigMutationAction: String, Sendable, Equatable {
        case install
        case updatePath
        case uninstall
    }

    public struct MCPConfigMutationResult: Sendable, Equatable {
        public let client: MCPClientKind
        public let action: MCPConfigMutationAction
        public let configURL: URL
        public let backupURL: URL?
        public let updatedStatus: MCPClientStatus

        public init(
            client: MCPClientKind,
            action: MCPConfigMutationAction,
            configURL: URL,
            backupURL: URL?,
            updatedStatus: MCPClientStatus
        ) {
            self.client = client
            self.action = action
            self.configURL = configURL
            self.backupURL = backupURL
            self.updatedStatus = updatedStatus
        }
    }

    public enum MCPConfigMutationError: LocalizedError, Sendable, Equatable {
        case invalidTargetPath(String)
        case sensitiveTargetPath(String)
        case unreadableExistingConfig(String)
        case invalidJSONRoot(String)
        case invalidJSONServersContainer(String)
        case serializationFailed(String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidTargetPath(let path):
                return String(
                    format: GotooL10n.text(
                        "mcp.installer.error.invalidTargetPath",
                        defaultValue: "Target config path could not be validated safely: %@"
                    ),
                    path
                )
            case .sensitiveTargetPath(let path):
                return String(
                    format: GotooL10n.text(
                        "mcp.installer.error.sensitiveTargetPath",
                        defaultValue: "Target config path is protected by PrivacyGuard: %@"
                    ),
                    path
                )
            case .unreadableExistingConfig(let path):
                return String(
                    format: GotooL10n.text(
                        "mcp.installer.error.unreadableExistingConfig",
                        defaultValue: "Could not read existing MCP config file: %@"
                    ),
                    path
                )
            case .invalidJSONRoot(let path):
                return String(
                    format: GotooL10n.text(
                        "mcp.installer.error.invalidJSONRoot",
                        defaultValue: "Existing config file is not a valid JSON object: %@"
                    ),
                    path
                )
            case .invalidJSONServersContainer(let path):
                return String(
                    format: GotooL10n.text(
                        "mcp.installer.error.invalidJSONServersContainer",
                        defaultValue: "Existing mcpServers field is not a JSON object: %@"
                    ),
                    path
                )
            case .serializationFailed(let detail):
                return String(
                    format: GotooL10n.text(
                        "mcp.installer.error.serializationFailed",
                        defaultValue: "Could not serialize updated MCP config: %@"
                    ),
                    detail
                )
            case .writeFailed(let detail):
                return String(
                    format: GotooL10n.text(
                        "mcp.installer.error.writeFailed",
                        defaultValue: "Could not write MCP config file: %@"
                    ),
                    detail
                )
            }
        }
    }

    public struct MCPProbeResult: Sendable, Equatable {
        public let passed: Bool
        public let serverName: String?
        public let toolCount: Int
        public let executablePath: String
        public let isOutsideApplications: Bool
        public let detail: String

        public init(
            passed: Bool,
            serverName: String?,
            toolCount: Int,
            executablePath: String,
            isOutsideApplications: Bool,
            detail: String
        ) {
            self.passed = passed
            self.serverName = serverName
            self.toolCount = toolCount
            self.executablePath = executablePath
            self.isOutsideApplications = isOutsideApplications
            self.detail = detail
        }
    }

    public nonisolated static let expectedApplicationsPrefix = "/Applications/Gotoo.app/"
    private nonisolated static let maxReadableMCPConfigBytes = 2 * 1024 * 1024

    public nonisolated static func mcpExecutablePath(bundleExecutablePath: String? = Bundle.main.executablePath) -> String {
        if let raw = bundleExecutablePath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL.path
        }
        return "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
    }

    public nonisolated static func isExecutableInApplicationsApp(executablePath: String? = Bundle.main.executablePath) -> Bool {
        let resolved = mcpExecutablePath(bundleExecutablePath: executablePath)
        return resolved.hasPrefix(expectedApplicationsPrefix)
    }

    public nonisolated static func mcpConfigFileURL(
        for client: MCPClientKind,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        client.configFileURL(homeDirectory: homeDirectory)
    }

    /// 返回可在 Finder 中定位的目标（若配置文件已存在则返回该文件；否则返回最近存在的父目录，绝不创建或修改第三方配置文件）。
    public nonisolated static func revealTargetURLForMCPConfig(
        for client: MCPClientKind,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let fm = FileManager.default
        let configURL = client.configFileURL(homeDirectory: homeDirectory)
        if fm.fileExists(atPath: configURL.path) {
            return configURL
        }
        var cursor = configURL.deletingLastPathComponent()
        for _ in 0..<8 {
            if fm.fileExists(atPath: cursor.path) {
                return cursor
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return homeDirectory.standardizedFileURL
    }

    /// Format-aware MCP config snippet: valid TOML (`[mcp_servers.gotoo]`) for `.codex` and JSON `mcpServers` for the other 6 clients.
    public nonisolated static func mcpConfigSnippet(
        for client: MCPClientKind = .claudeDesktop,
        executablePath: String? = Bundle.main.executablePath
    ) -> String {
        let exePath = mcpExecutablePath(bundleExecutablePath: executablePath)
        if client.configFormat == .toml {
            let escapedPath = escapeTOMLBasicString(exePath)
            return """
                [mcp_servers.gotoo]
                command = "\(escapedPath)"
                args = ["--mcp-stdio"]
                """
        }
        var serverEntry: [String: Any] = [
            "command": exePath,
            "args": ["--mcp-stdio"],
        ]
        if client == .cursor {
            serverEntry["type"] = "stdio"
        }
        let obj: [String: Any] = [
            "mcpServers": [
                "gotoo": serverEntry
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
            let str = String(data: data, encoding: .utf8)
        {
            return str
        }
        return "{}"
    }

    public nonisolated static func mcpConfigSnippetJSON(
        for client: MCPClientKind = .claudeDesktop,
        executablePath: String? = Bundle.main.executablePath
    ) -> String {
        mcpConfigSnippet(for: client, executablePath: executablePath)
    }

    public nonisolated static func mcpHelpSummaryText(executablePath: String? = Bundle.main.executablePath) -> String {
        let exePath = mcpExecutablePath(bundleExecutablePath: executablePath)
        let pathWarning =
            isExecutableInApplicationsApp(executablePath: exePath)
            ? ""
            : "\n\nNote: Gotoo is currently running outside /Applications/Gotoo.app. Move Gotoo.app to /Applications for a stable MCP binary path."
        let clientLines = MCPClientKind.allCases.map { client -> String in
            let formatTag = client.configFormat == .toml ? "TOML" : "JSON"
            return "• \(client.displayName) (\(formatTag)): ~/\(client.configRelativePath)"
        }.joined(separator: "\n")
        return """
            Gotoo exposes a local-only Model Context Protocol (MCP) stdio server via:
            \(exePath) --mcp-stdio

            Available MCP Tools:
            • gotoo_search_semantic — Read-only search across your local semantic index (respecting .gotooignore and sensitive file exclusions).
            • gotoo_get_workspace_context — Read-only snapshot of active folder, selection, open tabs, and Stash Shelf.
            • gotoo_propose_file_plan — Stages proposed file operations inside configured Indexed Roots for human Ghost-Diff approval.

            Supported Client Config File Locations
            (use one-click Install/Update Path/Uninstall in Preferences with confirmation, or copy the format-aware snippet manually):
            \(clientLines)\(pathWarning)
            """
    }

    // MARK: - Read-Only Live MCP Client Detection

    /// Read-only live status detection for a single MCP client. Never creates, modifies, or deletes any third-party file or directory.
    public nonisolated static func detectMCPClientStatus(
        for client: MCPClientKind,
        executablePath: String? = Bundle.main.executablePath,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectories: [URL]? = nil,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> MCPClientStatus {
        let expectedCommand = mcpExecutablePath(bundleExecutablePath: executablePath)
        let configURL = client.configFileURL(homeDirectory: homeDirectory)
        let configExists = fileManager.fileExists(atPath: configURL.path)

        var configuredCommand: String?
        var configuredArgs: [String] = []
        var hasGotooEntry = false

        if configExists,
            let canonicalConfig = PrivacyGuard.canonicalFileURL(configURL),
            !PrivacyGuard.isSensitive(url: canonicalConfig),
            let existing = try? readRegularMCPConfigFile(at: canonicalConfig)
        {
            let data = existing.data
            let cards: [MCPServerCard]
            if client.configFormat == .toml {
                let text = String(data: data, encoding: .utf8) ?? ""
                cards = AIAgentWorkspaceInspectorService.parseMCPServersTOML(
                    text,
                    clientId: client.rawValue,
                    clientDisplayName: client.displayName,
                    scope: "global",
                    configPath: canonicalConfig.path
                )
            } else {
                cards = AIAgentWorkspaceInspectorService.parseMCPServersJSON(
                    data,
                    clientId: client.rawValue,
                    clientDisplayName: client.displayName,
                    scope: "global",
                    configPath: canonicalConfig.path
                )
            }
            if let gotooCard = cards.first(where: { $0.name == "gotoo" }) {
                hasGotooEntry = true
                configuredCommand = gotooCard.command
                configuredArgs = gotooCard.args
            }
        }

        let state: MCPClientConnectionState
        if hasGotooEntry {
            let normalizedConfigured = configuredCommand.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            if normalizedConfigured == expectedCommand && configuredArgs.contains("--mcp-stdio") {
                state = .connected
            } else {
                state = .pathOutdated
            }
        } else if configExists
            || isClientInstalledMarkerPresent(
                for: client,
                homeDirectory: homeDirectory,
                applicationsDirectories: applicationsDirectories,
                cliSearchDirectories: cliSearchDirectories,
                fileManager: fileManager
            )
        {
            state = .installed
        } else {
            state = .notInstalled
        }

        return MCPClientStatus(
            client: client,
            state: state,
            configURL: configURL,
            configFileExists: configExists,
            configuredCommand: configuredCommand,
            configuredArgs: configuredArgs,
            expectedCommand: expectedCommand
        )
    }

    /// Read-only live status detection for all 7 supported MCP clients.
    public nonisolated static func detectAllMCPClientStatuses(
        executablePath: String? = Bundle.main.executablePath,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectories: [URL]? = nil,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> [MCPClientStatus] {
        MCPClientKind.allCases.map { client in
            detectMCPClientStatus(
                for: client,
                executablePath: executablePath,
                homeDirectory: homeDirectory,
                applicationsDirectories: applicationsDirectories,
                cliSearchDirectories: cliSearchDirectories,
                fileManager: fileManager
            )
        }
    }

    private nonisolated static func isClientInstalledMarkerPresent(
        for client: MCPClientKind,
        homeDirectory: URL,
        applicationsDirectories: [URL]?,
        cliSearchDirectories: [URL]?,
        fileManager: FileManager
    ) -> Bool {
        let appDirs =
            applicationsDirectories
            ?? [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                homeDirectory.appendingPathComponent("Applications", isDirectory: true),
            ]
        for appDir in appDirs {
            for bundleName in client.appBundleNames {
                let bundlePath = appDir.appendingPathComponent(bundleName, isDirectory: true).path
                if fileManager.fileExists(atPath: bundlePath) {
                    return true
                }
            }
        }

        for relMarker in client.homeMarkerRelativePaths {
            let markerPath = homeDirectory.appendingPathComponent(relMarker).path
            if fileManager.fileExists(atPath: markerPath) {
                return true
            }
        }

        let cliDirs =
            cliSearchDirectories
            ?? [
                URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
                URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
                homeDirectory.appendingPathComponent(".local/bin", isDirectory: true),
            ]
        for cliDir in cliDirs {
            for binaryName in client.cliBinaryNames {
                let binaryPath = cliDir.appendingPathComponent(binaryName, isDirectory: false).path
                if fileManager.isExecutableFile(atPath: binaryPath) {
                    return true
                }
            }
        }

        return false
    }

    // MARK: - Consented Install, Update Path, and Uninstall

    public nonisolated static func installMCPClient(
        _ client: MCPClientKind,
        executablePath: String? = Bundle.main.executablePath,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectories: [URL]? = nil,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) throws -> MCPConfigMutationResult {
        try mutateMCPClientConfig(
            client: client,
            action: .install,
            executablePath: executablePath,
            homeDirectory: homeDirectory,
            applicationsDirectories: applicationsDirectories,
            cliSearchDirectories: cliSearchDirectories,
            fileManager: fileManager
        )
    }

    public nonisolated static func updateMCPClientPath(
        _ client: MCPClientKind,
        executablePath: String? = Bundle.main.executablePath,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectories: [URL]? = nil,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) throws -> MCPConfigMutationResult {
        try mutateMCPClientConfig(
            client: client,
            action: .updatePath,
            executablePath: executablePath,
            homeDirectory: homeDirectory,
            applicationsDirectories: applicationsDirectories,
            cliSearchDirectories: cliSearchDirectories,
            fileManager: fileManager
        )
    }

    public nonisolated static func uninstallMCPClient(
        _ client: MCPClientKind,
        executablePath: String? = Bundle.main.executablePath,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectories: [URL]? = nil,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) throws -> MCPConfigMutationResult {
        try mutateMCPClientConfig(
            client: client,
            action: .uninstall,
            executablePath: executablePath,
            homeDirectory: homeDirectory,
            applicationsDirectories: applicationsDirectories,
            cliSearchDirectories: cliSearchDirectories,
            fileManager: fileManager
        )
    }

    public nonisolated static func mutateMCPClientConfig(
        client: MCPClientKind,
        action: MCPConfigMutationAction,
        executablePath: String? = Bundle.main.executablePath,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        applicationsDirectories: [URL]? = nil,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) throws -> MCPConfigMutationResult {
        let exePath = mcpExecutablePath(bundleExecutablePath: executablePath)
        let targetURL = client.configFileURL(homeDirectory: homeDirectory)

        guard let canonicalHome = PrivacyGuard.canonicalFileURL(homeDirectory),
            let canonicalTarget = PrivacyGuard.canonicalFileURL(targetURL),
            isCanonicalPath(canonicalTarget, withinCanonicalDirectory: canonicalHome)
        else {
            throw MCPConfigMutationError.invalidTargetPath(targetURL.path)
        }

        if PrivacyGuard.isSensitive(url: canonicalTarget) {
            throw MCPConfigMutationError.sensitiveTargetPath(canonicalTarget.path)
        }

        let exists = fileManager.fileExists(atPath: canonicalTarget.path)
        if action == .uninstall && !exists {
            let status = detectMCPClientStatus(
                for: client,
                executablePath: exePath,
                homeDirectory: homeDirectory,
                applicationsDirectories: applicationsDirectories,
                cliSearchDirectories: cliSearchDirectories,
                fileManager: fileManager
            )
            return MCPConfigMutationResult(
                client: client,
                action: action,
                configURL: canonicalTarget,
                backupURL: nil,
                updatedStatus: status
            )
        }

        let existingData: Data?
        let targetPermissions: mode_t
        if exists {
            do {
                let existingFile = try readRegularMCPConfigFile(at: canonicalTarget)
                existingData = existingFile.data
                targetPermissions = existingFile.permissions
            } catch {
                throw MCPConfigMutationError.unreadableExistingConfig(canonicalTarget.path)
            }
        } else {
            existingData = nil
            targetPermissions = mode_t(0o600)
        }

        let updatedData: Data
        switch client.configFormat {
        case .toml:
            let existingText: String
            if let existingData {
                guard let decoded = String(data: existingData, encoding: .utf8) else {
                    throw MCPConfigMutationError.unreadableExistingConfig(canonicalTarget.path)
                }
                existingText = decoded
            } else {
                existingText = ""
            }
            let updatedText: String
            switch action {
            case .install, .updatePath:
                updatedText = mergeGotooIntoTOML(existingText, executablePath: exePath)
            case .uninstall:
                updatedText = removeGotooFromTOML(existingText)
            }
            updatedData = Data(updatedText.utf8)

        case .json:
            switch action {
            case .install, .updatePath:
                updatedData = try mergeGotooIntoJSON(
                    existingData,
                    client: client,
                    executablePath: exePath,
                    configPath: canonicalTarget.path
                )
            case .uninstall:
                updatedData = try removeGotooFromJSON(
                    existingData,
                    configPath: canonicalTarget.path
                )
            }
        }

        let parentDir = canonicalTarget.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parentDir.path) {
            do {
                try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            } catch {
                throw MCPConfigMutationError.writeFailed(error.localizedDescription)
            }
        }

        guard let revalidatedTarget = PrivacyGuard.canonicalFileURL(targetURL),
            isCanonicalPath(revalidatedTarget, withinCanonicalDirectory: canonicalHome),
            !PrivacyGuard.isSensitive(url: revalidatedTarget)
        else {
            throw MCPConfigMutationError.invalidTargetPath(targetURL.path)
        }

        var backupURL: URL?
        if let existingData {
            let candidateBackup = makeBackupFileURL(for: revalidatedTarget, fileManager: fileManager)
            do {
                try atomicWriteRegularFile(
                    data: existingData,
                    to: candidateBackup,
                    permissions: mode_t(0o600)
                )
                backupURL = candidateBackup
            } catch {
                throw MCPConfigMutationError.writeFailed(error.localizedDescription)
            }
        }

        do {
            try atomicWriteRegularFile(
                data: updatedData,
                to: revalidatedTarget,
                permissions: targetPermissions
            )
        } catch {
            throw MCPConfigMutationError.writeFailed(error.localizedDescription)
        }

        let updatedStatus = detectMCPClientStatus(
            for: client,
            executablePath: exePath,
            homeDirectory: homeDirectory,
            applicationsDirectories: applicationsDirectories,
            cliSearchDirectories: cliSearchDirectories,
            fileManager: fileManager
        )
        return MCPConfigMutationResult(
            client: client,
            action: action,
            configURL: revalidatedTarget,
            backupURL: backupURL,
            updatedStatus: updatedStatus
        )
    }

    private nonisolated static func readRegularMCPConfigFile(
        at canonicalURL: URL
    ) throws -> (data: Data, permissions: mode_t) {
        do {
            return try POSIXRegularFileIO.readRegularFileNoFollow(
                at: canonicalURL,
                maxBytes: maxReadableMCPConfigBytes
            )
        } catch {
            throw MCPConfigMutationError.unreadableExistingConfig(canonicalURL.path)
        }
    }

    private nonisolated static func atomicWriteRegularFile(
        data: Data,
        to targetURL: URL,
        permissions: mode_t
    ) throws {
        try POSIXRegularFileIO.atomicWriteRegularFile(
            data: data,
            to: targetURL,
            permissions: permissions,
            tempFilePrefix: ".\(targetURL.lastPathComponent).gotoo-tmp.",
            beforeRename: nil
        )
    }

    private nonisolated static func isCanonicalPath(_ candidate: URL, withinCanonicalDirectory root: URL) -> Bool {
        let rootPath = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        let candidatePath = candidate.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    private nonisolated static func makeBackupFileURL(for configURL: URL, fileManager: FileManager) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let dir = configURL.deletingLastPathComponent()
        let baseName = configURL.lastPathComponent

        var candidate = dir.appendingPathComponent("\(baseName).gotoo-backup-\(stamp).bak", isDirectory: false)
        var counter = 1
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName).gotoo-backup-\(stamp)-\(counter).bak", isDirectory: false)
            counter += 1
        }
        return candidate
    }

    // MARK: - Pure-Swift JSON Merging

    internal nonisolated static func mergeGotooIntoJSON(
        _ existingData: Data?,
        client: MCPClientKind,
        executablePath: String,
        configPath: String
    ) throws -> Data {
        var root: [String: Any]
        if let existingData, !existingData.isEmpty {
            guard let existingText = String(data: existingData, encoding: .utf8) else {
                throw MCPConfigMutationError.unreadableExistingConfig(configPath)
            }
            if !existingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
                    throw MCPConfigMutationError.invalidJSONRoot(configPath)
                }
                root = parsed
            } else {
                root = [:]
            }
        } else {
            root = [:]
        }

        let containerKey: String
        var servers: [String: Any]
        if let existingServers = root["mcpServers"] {
            guard let dict = existingServers as? [String: Any] else {
                throw MCPConfigMutationError.invalidJSONServersContainer(configPath)
            }
            containerKey = "mcpServers"
            servers = dict
        } else if let existingServers = root["servers"] {
            guard let dict = existingServers as? [String: Any] else {
                throw MCPConfigMutationError.invalidJSONServersContainer(configPath)
            }
            containerKey = "servers"
            servers = dict
        } else {
            containerKey = "mcpServers"
            servers = [:]
        }

        var gotooEntry = (servers["gotoo"] as? [String: Any]) ?? [:]
        gotooEntry["command"] = executablePath
        gotooEntry["args"] = ["--mcp-stdio"]
        if client == .cursor {
            gotooEntry["type"] = "stdio"
        }
        servers["gotoo"] = gotooEntry
        root[containerKey] = servers

        do {
            var encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            encoded.append(0x0A)
            return encoded
        } catch {
            throw MCPConfigMutationError.serializationFailed(error.localizedDescription)
        }
    }

    internal nonisolated static func removeGotooFromJSON(
        _ existingData: Data?,
        configPath: String
    ) throws -> Data {
        guard let existingData, !existingData.isEmpty else {
            return Data("{}\n".utf8)
        }
        guard let existingText = String(data: existingData, encoding: .utf8) else {
            throw MCPConfigMutationError.unreadableExistingConfig(configPath)
        }
        guard !existingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Data("{}\n".utf8)
        }

        guard var root = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            throw MCPConfigMutationError.invalidJSONRoot(configPath)
        }

        if let existingServers = root["mcpServers"] {
            guard var dict = existingServers as? [String: Any] else {
                throw MCPConfigMutationError.invalidJSONServersContainer(configPath)
            }
            dict.removeValue(forKey: "gotoo")
            root["mcpServers"] = dict
        } else if let existingServers = root["servers"] {
            guard var altServers = existingServers as? [String: Any] else {
                throw MCPConfigMutationError.invalidJSONServersContainer(configPath)
            }
            altServers.removeValue(forKey: "gotoo")
            root["servers"] = altServers
        }

        do {
            var encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            encoded.append(0x0A)
            return encoded
        } catch {
            throw MCPConfigMutationError.serializationFailed(error.localizedDescription)
        }
    }

    // MARK: - Pure-Swift Comment-Preserving TOML Merging

    internal nonisolated static func escapeTOMLBasicString(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.unicodeScalars.count)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x5C:
                out.append("\\\\")
            case 0x22:
                out.append("\\\"")
            case 0x08:
                out.append("\\b")
            case 0x09:
                out.append("\\t")
            case 0x0A:
                out.append("\\n")
            case 0x0C:
                out.append("\\f")
            case 0x0D:
                out.append("\\r")
            case 0x00...0x1F, 0x7F:
                out.append(String(format: "\\u%04X", scalar.value))
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    internal nonisolated static func mergeGotooIntoTOML(
        _ existingText: String,
        executablePath: String
    ) -> String {
        let escapedPath = escapeTOMLBasicString(executablePath)
        let commandLine = "command = \"\(escapedPath)\""
        let argsLine = "args = [\"--mcp-stdio\"]"

        let normalized = existingText.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "[mcp_servers.gotoo]\n\(commandLine)\n\(argsLine)\n"
        }

        var lines = normalized.components(separatedBy: "\n")
        if lines.last == "" {
            lines.removeLast()
        }

        var gotooHeaderIndex: Int?
        var gotooSectionEnd = lines.count

        for idx in lines.indices {
            guard let header = parseTOMLTableHeader(lines[idx]) else { continue }
            if gotooHeaderIndex == nil {
                if isGotooMainTOMLHeader(header) {
                    gotooHeaderIndex = idx
                }
            } else {
                gotooSectionEnd = idx
                break
            }
        }

        if let startIdx = gotooHeaderIndex {
            var updatedSection: [String] = [lines[startIdx]]
            var replacedCommand = false
            var replacedArgs = false
            var idx = startIdx + 1
            while idx < gotooSectionEnd {
                let rawLine = lines[idx]
                let stripped = stripTOMLInlineComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
                if let eqIdx = stripped.firstIndex(of: "=") {
                    let key = trimTOMLHeaderSegment(String(stripped[..<eqIdx]))
                    if key == "command" {
                        if !replacedCommand {
                            updatedSection.append(commandLine)
                            replacedCommand = true
                        }
                        idx += 1
                        continue
                    } else if key == "args" {
                        if !replacedArgs {
                            updatedSection.append(argsLine)
                            replacedArgs = true
                        }
                        // Skip any continuation lines if the existing args array spans multiple lines.
                        var bracketDepth = tomlBracketDelta(String(stripped[stripped.index(after: eqIdx)...]))
                        idx += 1
                        while bracketDepth > 0 && idx < gotooSectionEnd {
                            let nextStripped = stripTOMLInlineComment(lines[idx])
                            bracketDepth += tomlBracketDelta(nextStripped)
                            idx += 1
                        }
                        continue
                    }
                }
                updatedSection.append(rawLine)
                idx += 1
            }

            if !replacedCommand {
                updatedSection.insert(commandLine, at: 1)
            }
            if !replacedArgs {
                let insertPos = min(2, updatedSection.count)
                updatedSection.insert(argsLine, at: insertPos)
            }

            lines.replaceSubrange(startIdx..<gotooSectionEnd, with: updatedSection)
            return lines.joined(separator: "\n") + "\n"
        }

        if let lastLine = lines.last, !lastLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("")
        }
        lines.append("[mcp_servers.gotoo]")
        lines.append(commandLine)
        lines.append(argsLine)
        return lines.joined(separator: "\n") + "\n"
    }

    internal nonisolated static func removeGotooFromTOML(_ existingText: String) -> String {
        let normalized = existingText.replacingOccurrences(of: "\r\n", with: "\n")
        if normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ""
        }

        var lines = normalized.components(separatedBy: "\n")
        if lines.last == "" {
            lines.removeLast()
        }

        var output: [String] = []
        var idx = 0
        while idx < lines.count {
            if let header = parseTOMLTableHeader(lines[idx]), isGotooOrSubtableTOMLHeader(header) {
                var sectionEnd = idx + 1
                while sectionEnd < lines.count && parseTOMLTableHeader(lines[sectionEnd]) == nil {
                    sectionEnd += 1
                }
                // Preserve any trailing comment block immediately preceding the next section header.
                var preserveStart = sectionEnd
                if sectionEnd < lines.count {
                    var back = sectionEnd - 1
                    while back > idx {
                        let trimmed = lines[back].trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty || trimmed.hasPrefix("#") {
                            back -= 1
                        } else {
                            break
                        }
                    }
                    let firstTrailing = back + 1
                    var hasTrailingComment = false
                    for k in firstTrailing..<sectionEnd {
                        if lines[k].trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#") {
                            hasTrailingComment = true
                            break
                        }
                    }
                    if hasTrailingComment {
                        preserveStart = firstTrailing
                    }
                }
                // Avoid leaving duplicate blank lines where the removed section used to sit.
                while let prev = output.last, prev.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    output.removeLast()
                }
                if preserveStart < sectionEnd {
                    if !output.isEmpty {
                        output.append("")
                    }
                    var sliceStart = preserveStart
                    while sliceStart < sectionEnd && lines[sliceStart].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sliceStart += 1
                    }
                    output.append(contentsOf: lines[sliceStart..<sectionEnd])
                } else if !output.isEmpty && sectionEnd < lines.count {
                    output.append("")
                }
                idx = sectionEnd
                continue
            }
            output.append(lines[idx])
            idx += 1
        }

        while let first = output.first, first.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output.removeFirst()
        }
        while let last = output.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            output.removeLast()
        }
        if output.isEmpty {
            return ""
        }
        return output.joined(separator: "\n") + "\n"
    }

    private nonisolated static func parseTOMLTableHeader(_ rawLine: String) -> String? {
        let stripped = stripTOMLInlineComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
        guard stripped.hasPrefix("["), stripped.hasSuffix("]") else { return nil }
        if stripped.hasPrefix("[[") && stripped.hasSuffix("]]") {
            return String(stripped.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(stripped.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func isGotooMainTOMLHeader(_ header: String) -> Bool {
        let parts = header.split(separator: ".").map { trimTOMLHeaderSegment(String($0)) }
        return parts.count == 2 && parts[0] == "mcp_servers" && parts[1] == "gotoo"
    }

    private nonisolated static func isGotooOrSubtableTOMLHeader(_ header: String) -> Bool {
        let parts = header.split(separator: ".").map { trimTOMLHeaderSegment(String($0)) }
        return parts.count >= 2 && parts[0] == "mcp_servers" && parts[1] == "gotoo"
    }

    private nonisolated static func trimTOMLHeaderSegment(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2,
            (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))
        {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private nonisolated static func stripTOMLInlineComment(_ line: String) -> String {
        var inDoubleQuotes = false
        var inSingleQuotes = false
        var escaped = false
        for idx in line.indices {
            let ch = line[idx]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inDoubleQuotes {
                escaped = true
                continue
            }
            if ch == "\"" && !inSingleQuotes {
                inDoubleQuotes.toggle()
                continue
            }
            if ch == "'" && !inDoubleQuotes {
                inSingleQuotes.toggle()
                continue
            }
            if ch == "#" && !inDoubleQuotes && !inSingleQuotes {
                return String(line[..<idx])
            }
        }
        return line
    }

    private nonisolated static func tomlBracketDelta(_ text: String) -> Int {
        var inDoubleQuotes = false
        var inSingleQuotes = false
        var escaped = false
        var delta = 0
        for ch in text {
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inDoubleQuotes {
                escaped = true
                continue
            }
            if ch == "\"" && !inSingleQuotes {
                inDoubleQuotes.toggle()
                continue
            }
            if ch == "'" && !inDoubleQuotes {
                inSingleQuotes.toggle()
                continue
            }
            if !inDoubleQuotes && !inSingleQuotes {
                if ch == "[" {
                    delta += 1
                } else if ch == "]" {
                    delta -= 1
                }
            }
        }
        return delta
    }

    /// 实时自检 `--mcp-stdio`：向当前可执行文件发送 `initialize` 与 `tools/list`，并在超时（默认 2 秒）时强制终止子进程。
    public nonisolated static func probeMCPStdioHandshake(
        executablePath: String? = Bundle.main.executablePath,
        timeout: TimeInterval = 2.0
    ) async -> MCPProbeResult {
        let exePath = mcpExecutablePath(bundleExecutablePath: executablePath)
        let outsideApps = !isExecutableInApplicationsApp(executablePath: exePath)
        let boundedTimeout = max(0.2, min(timeout, 5.0))

        guard FileManager.default.isExecutableFile(atPath: exePath) else {
            return MCPProbeResult(
                passed: false,
                serverName: nil,
                toolCount: 0,
                executablePath: exePath,
                isOutsideApplications: outsideApps,
                detail: "Binary not executable: \(exePath)"
            )
        }

        let initReq =
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":"#
            + #"{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"gotoo-probe","version":"1.0"}}}"#
        let toolsReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#
        let payload = Data((initReq + "\n" + toolsReq + "\n").utf8)

        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: exePath),
            arguments: ["--mcp-stdio"],
            stdinData: payload,
            captureStdout: true,
            captureStderr: true,
            maxStdoutBytes: 65_536,
            timeoutSeconds: boundedTimeout,
            terminationGraceSeconds: 0.2
        )

        if result.timedOut {
            let secondsText = String(format: "%.1f", boundedTimeout)
            return MCPProbeResult(
                passed: false,
                serverName: nil,
                toolCount: 0,
                executablePath: exePath,
                isOutsideApplications: outsideApps,
                detail: "Timed out after \(secondsText)s"
            )
        }
        if let launchError = result.launchError {
            return MCPProbeResult(
                passed: false,
                serverName: nil,
                toolCount: 0,
                executablePath: exePath,
                isOutsideApplications: outsideApps,
                detail: launchError.localizedDescription
            )
        }

        return parseMCPProbeOutput(
            stdout: result.stdout,
            stderr: result.stderr,
            exitCode: result.terminationStatus,
            executablePath: exePath,
            isOutsideApplications: outsideApps
        )
    }

    internal nonisolated static func parseMCPProbeOutput(
        stdout: Data,
        stderr: Data,
        exitCode: Int32,
        executablePath: String,
        isOutsideApplications: Bool
    ) -> MCPProbeResult {
        let text = String(data: stdout, encoding: .utf8) ?? ""
        var serverName: String?
        var initOK = false
        var toolCount = 0
        var toolsOK = false

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                let data = trimmed.data(using: .utf8),
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let result = obj["result"] as? [String: Any]
            else {
                continue
            }
            let idVal = (obj["id"] as? Int) ?? (obj["id"] as? NSNumber)?.intValue
            if idVal == 1 {
                if let serverInfo = result["serverInfo"] as? [String: Any],
                    let name = serverInfo["name"] as? String
                {
                    serverName = name
                    initOK = true
                } else if result["protocolVersion"] is String {
                    initOK = true
                }
            } else if idVal == 2, let tools = result["tools"] as? [[String: Any]] {
                toolCount = tools.count
                toolsOK = toolCount > 0
            }
        }

        if initOK && toolsOK {
            return MCPProbeResult(
                passed: true,
                serverName: serverName ?? "gotoo-mcp",
                toolCount: toolCount,
                executablePath: executablePath,
                isOutsideApplications: isOutsideApplications,
                detail: "\(serverName ?? "gotoo-mcp") · \(toolCount) tools"
            )
        }

        let errSnippet = (String(data: stderr, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(120)
        let detail: String
        if !errSnippet.isEmpty {
            detail = "Exit \(exitCode): \(errSnippet)"
        } else {
            detail = "Handshake failed (exit \(exitCode), init=\(initOK), tools=\(toolCount))"
        }
        return MCPProbeResult(
            passed: false,
            serverName: serverName,
            toolCount: toolCount,
            executablePath: executablePath,
            isOutsideApplications: isOutsideApplications,
            detail: detail
        )
    }
}
