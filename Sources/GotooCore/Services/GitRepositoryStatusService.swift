import Foundation

/// Category of an uncommitted working-tree or index entry reported by Git.
public enum GitFileChangeKind: String, Sendable, Equatable, Hashable {
    case modified
    case untracked
    case deleted
}

/// Single read-only file change entry parsed from `git status --porcelain=v2`.
public struct GitChangedFile: Sendable, Equatable, Hashable {
    public let path: String
    public let originalPath: String?
    public let kind: GitFileChangeKind
    public let statusCode: String

    public init(
        path: String,
        originalPath: String? = nil,
        kind: GitFileChangeKind,
        statusCode: String
    ) {
        self.path = path
        self.originalPath = originalPath
        self.kind = kind
        self.statusCode = statusCode
    }
}

/// Resolved local Git repository root and `.git` metadata directory (including linked worktrees).
public struct GitRepositoryLocation: Sendable, Equatable, Hashable {
    public let repositoryRoot: URL
    public let gitDirectory: URL
    public let isWorktree: Bool

    public init(repositoryRoot: URL, gitDirectory: URL, isWorktree: Bool) {
        self.repositoryRoot = repositoryRoot
        self.gitDirectory = gitDirectory
        self.isWorktree = isWorktree
    }
}

/// Read-only snapshot of a local Git repository's active branch and uncommitted changes.
public struct GitRepositoryStatus: Sendable, Equatable, Hashable {
    public static let defaultMaxFilesPerCategory = 200

    public let repositoryRoot: URL
    public let branchName: String
    public let isDetachedHead: Bool
    public let aheadCount: Int
    public let behindCount: Int
    public let modifiedFiles: [GitChangedFile]
    public let untrackedFiles: [GitChangedFile]
    public let deletedFiles: [GitChangedFile]
    public let totalModifiedCount: Int
    public let totalUntrackedCount: Int
    public let totalDeletedCount: Int
    public let isTruncated: Bool
    public let isFallbackHeadOnly: Bool

    public init(
        repositoryRoot: URL,
        branchName: String,
        isDetachedHead: Bool = false,
        aheadCount: Int = 0,
        behindCount: Int = 0,
        modifiedFiles: [GitChangedFile] = [],
        untrackedFiles: [GitChangedFile] = [],
        deletedFiles: [GitChangedFile] = [],
        totalModifiedCount: Int? = nil,
        totalUntrackedCount: Int? = nil,
        totalDeletedCount: Int? = nil,
        isTruncated: Bool = false,
        isFallbackHeadOnly: Bool = false
    ) {
        self.repositoryRoot = repositoryRoot
        self.branchName = branchName
        self.isDetachedHead = isDetachedHead
        self.aheadCount = max(0, aheadCount)
        self.behindCount = max(0, behindCount)
        self.modifiedFiles = modifiedFiles
        self.untrackedFiles = untrackedFiles
        self.deletedFiles = deletedFiles
        self.totalModifiedCount = max(modifiedFiles.count, totalModifiedCount ?? modifiedFiles.count)
        self.totalUntrackedCount = max(untrackedFiles.count, totalUntrackedCount ?? untrackedFiles.count)
        self.totalDeletedCount = max(deletedFiles.count, totalDeletedCount ?? deletedFiles.count)
        self.isTruncated = isTruncated
        self.isFallbackHeadOnly = isFallbackHeadOnly
    }

    public var uncommittedCount: Int {
        totalModifiedCount + totalUntrackedCount + totalDeletedCount
    }

    public var isDirty: Bool {
        uncommittedCount > 0
    }

    public var chipTitle: String {
        isDirty ? "\(branchName) · \(uncommittedCount)" : branchName
    }
}

/// Actor-isolated, strictly read-only Git repository status service with short-lived per-repository caching.
///
/// Only local file URLs are inspected. Before spawning `git`, the service verifies that neither the repository
/// nor its `.git` metadata is quarantined and that `.git/config` contains no `include`/`includeIf` directives
/// or executable keys. All subprocess calls disable external config, fsmonitor, pagers, and submodule execution
/// and never mutate the index, working tree, or remotes.
public actor GitRepositoryStatusService {

    public static let shared = GitRepositoryStatusService()

    /// Maximum `.git/config` byte size accepted before falling back to reading `.git/HEAD` directly.
    public nonisolated static let maxSafeConfigBytes = 64 * 1024

    /// Hardened read-only arguments passed to `git` when querying repository status.
    internal nonisolated static let hardenedGitStatusArguments: [String] = [
        "--no-pager",
        "-c", "core.pager=cat",
        "-c", "core.editor=false",
        "-c", "core.sshCommand=false",
        "-c", "core.hooksPath=/dev/null",
        "-c", "core.fsmonitor=false",
        "-c", "core.fsmonitorHookVersion=0",
        "-c", "status.submoduleSummary=false",
        "--no-optional-locks",
        "status",
        "--porcelain=v2",
        "--branch",
        "--ignore-submodules=all",
    ]

    /// Minimal isolated environment passed to `git` so system/global config files are not evaluated.
    internal nonisolated static let hardenedGitStatusEnvironment: [String: String] = [
        "GIT_OPTIONAL_LOCKS": "0",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": "/dev/null",
        "LC_ALL": "C",
    ]

    private nonisolated static let forbiddenCoreKeys: Set<String> = [
        "fsmonitor"
    ]

    private nonisolated static let safeBooleanConfigValues: Set<String> = [
        "", "true", "false", "1", "0", "yes", "no", "on", "off",
    ]

    private nonisolated static let allowedGitLFSFilterCommands: [String: Set<String>] = [
        "clean": ["git-lfs clean -- %f"],
        "smudge": ["git-lfs smudge -- %f"],
        "process": ["git-lfs filter-process"],
    ]

    private nonisolated static let forbiddenFilterKeys: Set<String> = [
        "clean",
        "smudge",
        "process",
    ]

    private nonisolated static let forbiddenDiffKeys: Set<String> = [
        "textconv",
        "external",
    ]

    internal nonisolated static let defaultMaxDiscoveryCacheEntries = 256

    private struct CacheEntry: Sendable {
        let status: GitRepositoryStatus
        let fetchedAt: Date
    }

    private struct DiscoveryCacheEntry: Sendable {
        let location: GitRepositoryLocation?
        let fetchedAt: Date
    }

    private struct InFlightOperation<Value: Sendable> {
        let id: UInt64
        var waiters: [UInt64: CheckedContinuation<Value, Never>]
        let task: Task<Void, Never>
    }

    private let cacheTTL: TimeInterval
    private let commandTimeout: TimeInterval
    private let maxFilesPerCategory: Int
    private let maxStdoutBytes: Int
    private let maxDiscoveryCacheEntries: Int
    private let gitExecutableOverride: String?
    private let discoverRepositoryHandler: @Sendable (URL) -> GitRepositoryLocation?
    private let isSafeToInvokeGitHandler: @Sendable (GitRepositoryLocation) -> Bool
    private let readHeadFallbackHandler: @Sendable (URL, URL) -> GitRepositoryStatus?
    private var cache: [String: CacheEntry] = [:]
    private var discoveryCache: [String: DiscoveryCacheEntry] = [:]
    private var inFlightDiscoveries: [String: InFlightOperation<GitRepositoryLocation?>] = [:]
    private var inFlightStatusFetches: [String: InFlightOperation<GitRepositoryStatus?>] = [:]
    private var nextOperationID: UInt64 = 0
    private var nextWaiterID: UInt64 = 0
    private var invalidationGeneration: UInt64 = 0

    public init(
        cacheTTL: TimeInterval = 5.0,
        commandTimeout: TimeInterval = 1.5,
        maxFilesPerCategory: Int = GitRepositoryStatus.defaultMaxFilesPerCategory,
        maxStdoutBytes: Int = 512 * 1024,
        gitExecutablePath: String? = nil
    ) {
        self.cacheTTL = max(0, cacheTTL)
        self.commandTimeout = max(0.2, commandTimeout)
        self.maxFilesPerCategory = max(1, maxFilesPerCategory)
        self.maxStdoutBytes = max(4096, maxStdoutBytes)
        self.maxDiscoveryCacheEntries = Self.defaultMaxDiscoveryCacheEntries
        self.gitExecutableOverride = gitExecutablePath
        self.discoverRepositoryHandler = { Self.discoverRepository(for: $0) }
        self.isSafeToInvokeGitHandler = { Self.isSafeToInvokeGit(for: $0) }
        self.readHeadFallbackHandler = { Self.readHeadFallback(gitDirectory: $0, repositoryRoot: $1) }
    }

    internal init(
        cacheTTL: TimeInterval = 5.0,
        commandTimeout: TimeInterval = 1.5,
        maxFilesPerCategory: Int = GitRepositoryStatus.defaultMaxFilesPerCategory,
        maxStdoutBytes: Int = 512 * 1024,
        maxDiscoveryCacheEntries: Int = GitRepositoryStatusService.defaultMaxDiscoveryCacheEntries,
        gitExecutablePath: String? = nil,
        discoverRepositoryHandler: @escaping @Sendable (URL) -> GitRepositoryLocation?,
        isSafeToInvokeGitHandler: (@Sendable (GitRepositoryLocation) -> Bool)? = nil,
        readHeadFallbackHandler: (@Sendable (URL, URL) -> GitRepositoryStatus?)? = nil
    ) {
        self.cacheTTL = max(0, cacheTTL)
        self.commandTimeout = max(0.2, commandTimeout)
        self.maxFilesPerCategory = max(1, maxFilesPerCategory)
        self.maxStdoutBytes = max(4096, maxStdoutBytes)
        self.maxDiscoveryCacheEntries = max(1, maxDiscoveryCacheEntries)
        self.gitExecutableOverride = gitExecutablePath
        self.discoverRepositoryHandler = discoverRepositoryHandler
        self.isSafeToInvokeGitHandler = isSafeToInvokeGitHandler ?? { Self.isSafeToInvokeGit(for: $0) }
        self.readHeadFallbackHandler = readHeadFallbackHandler ?? { Self.readHeadFallback(gitDirectory: $0, repositoryRoot: $1) }
    }

    /// Clears cached status and path discovery entries for a specific repository root or all repositories when `nil`.
    public func invalidate(repositoryRoot: URL? = nil) {
        invalidationGeneration &+= 1
        if let repositoryRoot {
            let rootPath = repositoryRoot.standardizedFileURL.path
            cache.removeValue(forKey: rootPath)
            discoveryCache = discoveryCache.filter { path, entry in
                if let cachedRoot = entry.location?.repositoryRoot.standardizedFileURL.path, cachedRoot == rootPath {
                    return false
                }
                if Self.isPath(path, insideRepositoryRootPath: rootPath) {
                    return false
                }
                return true
            }
        } else {
            cache.removeAll()
            discoveryCache.removeAll()
        }
    }

    /// Returns cached status if still fresh for `url`'s enclosing repository, without spawning any process.
    public func cachedStatus(for url: URL, now: Date = Date()) -> GitRepositoryStatus? {
        guard url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path
        let location: GitRepositoryLocation?
        if let cachedDiscovery = validCachedDiscovery(forPath: path, now: now) {
            location = cachedDiscovery
        } else {
            location = discoverRepositoryHandler(url)
        }
        guard let location else { return nil }
        return validCachedStatus(for: location.repositoryRoot, now: now)
    }

    /// Resolves read-only Git status for a local file URL, returning `nil` for non-local or non-Git locations.
    public func status(for url: URL, forceRefresh: Bool = false) async -> GitRepositoryStatus? {
        guard !Task.isCancelled, url.isFileURL else { return nil }
        guard let location = await discoverLocation(for: url, forceRefresh: forceRefresh) else { return nil }
        guard !Task.isCancelled else { return nil }

        let now = Date()
        if !forceRefresh, let cached = validCachedStatus(for: location.repositoryRoot, now: now) {
            return cached
        }

        return await fetchStatus(for: location)
    }

    internal var discoveryCacheCountForTesting: Int {
        discoveryCache.count
    }

    internal nonisolated static func isURL(_ url: URL, insideRepositoryRoot repositoryRoot: URL) -> Bool {
        guard url.isFileURL, repositoryRoot.isFileURL else { return false }
        return isPath(url.standardizedFileURL.path, insideRepositoryRootPath: repositoryRoot.standardizedFileURL.path)
    }

    private nonisolated static func isPath(_ path: String, insideRepositoryRootPath rootPath: String) -> Bool {
        if path == rootPath {
            return true
        }
        let normalizedRoot = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return path.hasPrefix(normalizedRoot)
    }

    private func discoverLocation(for url: URL, forceRefresh: Bool) async -> GitRepositoryLocation? {
        let standardizedURL = url.standardizedFileURL
        let path = standardizedURL.path
        if !forceRefresh, let cached = validCachedDiscovery(forPath: path, now: Date()) {
            return cached
        }

        nextWaiterID &+= 1
        let waiterID = nextWaiterID

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                if !forceRefresh, let cached = validCachedDiscovery(forPath: path, now: Date()) {
                    continuation.resume(returning: cached)
                    return
                }
                if var existing = inFlightDiscoveries[path] {
                    existing.waiters[waiterID] = continuation
                    inFlightDiscoveries[path] = existing
                    return
                }

                nextOperationID &+= 1
                let operationID = nextOperationID
                let generation = invalidationGeneration
                let discoveryHandler = discoverRepositoryHandler
                let task = Task { [weak self] in
                    let location = await BlockingIOExecutor.run(qos: .userInitiated) {
                        discoveryHandler(standardizedURL)
                    }
                    await self?.finishDiscovery(
                        path: path,
                        operationID: operationID,
                        generation: generation,
                        location: location,
                        wasCancelled: Task.isCancelled
                    )
                }
                inFlightDiscoveries[path] = InFlightOperation(
                    id: operationID,
                    waiters: [waiterID: continuation],
                    task: task
                )
            }
        } onCancel: {
            Task {
                await self.cancelDiscoveryWaiter(path: path, waiterID: waiterID)
            }
        }
    }

    private func finishDiscovery(
        path: String,
        operationID: UInt64,
        generation: UInt64,
        location: GitRepositoryLocation?,
        wasCancelled: Bool
    ) {
        guard let operation = inFlightDiscoveries[path], operation.id == operationID else { return }
        inFlightDiscoveries.removeValue(forKey: path)
        if !wasCancelled && invalidationGeneration == generation {
            storeCachedDiscovery(location, forPath: path, at: Date())
        }
        let result = wasCancelled ? nil : location
        for continuation in operation.waiters.values {
            continuation.resume(returning: result)
        }
    }

    private func cancelDiscoveryWaiter(path: String, waiterID: UInt64) {
        guard var operation = inFlightDiscoveries[path],
            let continuation = operation.waiters.removeValue(forKey: waiterID)
        else {
            return
        }
        continuation.resume(returning: nil)
        if operation.waiters.isEmpty {
            inFlightDiscoveries.removeValue(forKey: path)
            operation.task.cancel()
        } else {
            inFlightDiscoveries[path] = operation
        }
    }

    private func fetchStatus(for location: GitRepositoryLocation) async -> GitRepositoryStatus? {
        let rootPath = location.repositoryRoot.standardizedFileURL.path
        nextWaiterID &+= 1
        let waiterID = nextWaiterID

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                if var existing = inFlightStatusFetches[rootPath] {
                    existing.waiters[waiterID] = continuation
                    inFlightStatusFetches[rootPath] = existing
                    return
                }

                nextOperationID &+= 1
                let operationID = nextOperationID
                let generation = invalidationGeneration
                let gitOverride = gitExecutableOverride
                let maxFiles = maxFilesPerCategory
                let maxStdout = maxStdoutBytes
                let timeout = commandTimeout
                let isSafeHandler = isSafeToInvokeGitHandler
                let headFallbackHandler = readHeadFallbackHandler
                let task = Task { [weak self] in
                    let fetched = await Self.executeStatusFetch(
                        for: location,
                        gitExecutableOverride: gitOverride,
                        maxFilesPerCategory: maxFiles,
                        maxStdoutBytes: maxStdout,
                        commandTimeout: timeout,
                        isSafeToInvokeGitHandler: isSafeHandler,
                        readHeadFallbackHandler: headFallbackHandler
                    )
                    await self?.finishStatusFetch(
                        rootPath: rootPath,
                        repositoryRoot: location.repositoryRoot,
                        operationID: operationID,
                        generation: generation,
                        status: fetched,
                        wasCancelled: Task.isCancelled
                    )
                }
                inFlightStatusFetches[rootPath] = InFlightOperation(
                    id: operationID,
                    waiters: [waiterID: continuation],
                    task: task
                )
            }
        } onCancel: {
            Task {
                await self.cancelStatusFetchWaiter(rootPath: rootPath, waiterID: waiterID)
            }
        }
    }

    private func finishStatusFetch(
        rootPath: String,
        repositoryRoot: URL,
        operationID: UInt64,
        generation: UInt64,
        status: GitRepositoryStatus?,
        wasCancelled: Bool
    ) {
        guard let operation = inFlightStatusFetches[rootPath], operation.id == operationID else { return }
        inFlightStatusFetches.removeValue(forKey: rootPath)
        let result = wasCancelled ? nil : status
        if let result, invalidationGeneration == generation {
            storeCachedStatus(result, for: repositoryRoot, at: Date())
        }
        for continuation in operation.waiters.values {
            continuation.resume(returning: result)
        }
    }

    private func cancelStatusFetchWaiter(rootPath: String, waiterID: UInt64) {
        guard var operation = inFlightStatusFetches[rootPath],
            let continuation = operation.waiters.removeValue(forKey: waiterID)
        else {
            return
        }
        continuation.resume(returning: nil)
        if operation.waiters.isEmpty {
            inFlightStatusFetches.removeValue(forKey: rootPath)
            operation.task.cancel()
        } else {
            inFlightStatusFetches[rootPath] = operation
        }
    }

    private nonisolated static func executeStatusFetch(
        for location: GitRepositoryLocation,
        gitExecutableOverride: String?,
        maxFilesPerCategory: Int,
        maxStdoutBytes: Int,
        commandTimeout: TimeInterval,
        isSafeToInvokeGitHandler: @escaping @Sendable (GitRepositoryLocation) -> Bool,
        readHeadFallbackHandler: @escaping @Sendable (URL, URL) -> GitRepositoryStatus?
    ) async -> GitRepositoryStatus? {
        guard !Task.isCancelled else { return nil }

        let gitURL: URL? = await BlockingIOExecutor.run(qos: .userInitiated) {
            guard isSafeToInvokeGitHandler(location) else { return nil }
            return Self.resolveGitExecutableURL(overridePath: gitExecutableOverride)
        }

        guard !Task.isCancelled else { return nil }

        if let gitURL {
            let result = await AsyncProcessRunner.run(
                executableURL: gitURL,
                arguments: Self.hardenedGitStatusArguments,
                environment: Self.hardenedGitStatusEnvironment,
                currentDirectoryURL: location.repositoryRoot,
                useNullStdin: true,
                maxStdoutBytes: maxStdoutBytes,
                timeoutSeconds: commandTimeout
            )

            if Task.isCancelled || result.cancelled {
                return nil
            }

            if result.launchError == nil, !result.timedOut, result.terminationStatus == 0 {
                let output = String(decoding: result.stdout, as: UTF8.self)
                return Self.parsePorcelainV2(
                    output,
                    repositoryRoot: location.repositoryRoot,
                    maxFilesPerCategory: maxFilesPerCategory,
                    outputWasTruncated: result.truncatedStdout
                )
            }
        }

        guard !Task.isCancelled else { return nil }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            readHeadFallbackHandler(location.gitDirectory, location.repositoryRoot)
        }
    }

    private func validCachedDiscovery(forPath path: String, now: Date) -> GitRepositoryLocation?? {
        guard cacheTTL > 0 else { return nil }
        guard let entry = discoveryCache[path] else { return nil }
        if now.timeIntervalSince(entry.fetchedAt) < cacheTTL {
            return .some(entry.location)
        }
        discoveryCache.removeValue(forKey: path)
        return nil
    }

    private func storeCachedDiscovery(_ location: GitRepositoryLocation?, forPath path: String, at timestamp: Date) {
        guard cacheTTL > 0 else { return }
        if discoveryCache[path] == nil && discoveryCache.count >= maxDiscoveryCacheEntries {
            discoveryCache = discoveryCache.filter { _, entry in
                timestamp.timeIntervalSince(entry.fetchedAt) < cacheTTL
            }
            if discoveryCache.count >= maxDiscoveryCacheEntries,
                let oldestKey = discoveryCache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key
            {
                discoveryCache.removeValue(forKey: oldestKey)
            }
        }
        discoveryCache[path] = DiscoveryCacheEntry(location: location, fetchedAt: timestamp)
    }

    private func validCachedStatus(for repositoryRoot: URL, now: Date) -> GitRepositoryStatus? {
        guard cacheTTL > 0 else { return nil }
        let key = repositoryRoot.standardizedFileURL.path
        guard let entry = cache[key] else { return nil }
        if now.timeIntervalSince(entry.fetchedAt) < cacheTTL {
            return entry.status
        }
        cache.removeValue(forKey: key)
        return nil
    }

    private func storeCachedStatus(_ status: GitRepositoryStatus, for repositoryRoot: URL, at timestamp: Date) {
        guard cacheTTL > 0 else { return }
        if cache.count >= 64 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[repositoryRoot.standardizedFileURL.path] = CacheEntry(status: status, fetchedAt: timestamp)
    }

    // MARK: - Pure Discovery, Fallback & Parsing Helpers

    /// Discovers the enclosing local `.git` directory or linked worktree `gitdir:` target.
    /// Returns `nil` for non-file URLs (cloud, remote, archive) or paths outside a Git repository.
    public nonisolated static func discoverRepository(for url: URL) -> GitRepositoryLocation? {
        guard url.isFileURL else { return nil }
        let fm = FileManager.default
        let standardized = url.standardizedFileURL

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir) else { return nil }
        var current = isDir.boolValue ? standardized : standardized.deletingLastPathComponent().standardizedFileURL

        while true {
            let dotGit = current.appendingPathComponent(".git", isDirectory: false)
            var dotGitIsDir: ObjCBool = false
            if fm.fileExists(atPath: dotGit.path, isDirectory: &dotGitIsDir) {
                if dotGitIsDir.boolValue {
                    return GitRepositoryLocation(
                        repositoryRoot: current.standardizedFileURL,
                        gitDirectory: dotGit.standardizedFileURL,
                        isWorktree: false
                    )
                }
                if let resolvedGitDir = resolveGitDirPointerFile(at: dotGit, relativeTo: current, fileManager: fm) {
                    return GitRepositoryLocation(
                        repositoryRoot: current.standardizedFileURL,
                        gitDirectory: resolvedGitDir,
                        isWorktree: true
                    )
                }
            }

            let currentPath = current.path
            if currentPath == "/" || currentPath.isEmpty {
                return nil
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == currentPath || parent.path.isEmpty {
                return nil
            }
            current = parent
        }
    }

    /// Returns `true` only when the repository, its `.git` metadata, and its `.git/config` are not quarantined
    /// and `.git/config` passes read-only static safety validation.
    public nonisolated static func isSafeToInvokeGit(for location: GitRepositoryLocation) -> Bool {
        let fm = FileManager.default
        var quarantinePaths: [URL] = [
            location.repositoryRoot,
            location.gitDirectory,
        ]
        var configFilesToValidate: [URL] = []

        if location.isWorktree {
            quarantinePaths.append(location.repositoryRoot.appendingPathComponent(".git", isDirectory: false))
        }

        let localConfigURL = location.gitDirectory.appendingPathComponent("config", isDirectory: false)
        let commonDirFileURL = location.gitDirectory.appendingPathComponent("commondir", isDirectory: false)

        if location.isWorktree, fm.fileExists(atPath: commonDirFileURL.path) {
            quarantinePaths.append(commonDirFileURL)
            guard
                let commonDir = resolveCommonDirectory(
                    from: commonDirFileURL,
                    gitDirectory: location.gitDirectory,
                    fileManager: fm
                )
            else {
                return false
            }
            let commonConfigURL = commonDir.appendingPathComponent("config", isDirectory: false)
            quarantinePaths.append(commonDir)
            quarantinePaths.append(commonConfigURL)
            configFilesToValidate.append(commonConfigURL)

            if fm.fileExists(atPath: localConfigURL.path) {
                quarantinePaths.append(localConfigURL)
                configFilesToValidate.append(localConfigURL)
            }
        } else {
            quarantinePaths.append(localConfigURL)
            configFilesToValidate.append(localConfigURL)
        }

        let worktreeConfigURL = location.gitDirectory.appendingPathComponent("config.worktree", isDirectory: false)
        if fm.fileExists(atPath: worktreeConfigURL.path) {
            quarantinePaths.append(worktreeConfigURL)
            configFilesToValidate.append(worktreeConfigURL)
        }

        for pathURL in quarantinePaths where hasQuarantineAttributeIncludingResolvedTarget(at: pathURL) {
            return false
        }

        for configURL in configFilesToValidate where !isSafeGitConfigFile(at: configURL) {
            return false
        }

        return true
    }

    /// Validates that a `.git/config` file is a readable regular file within `maxBytes` and contains
    /// no `include`/`includeIf` sections or executable configuration keys.
    public nonisolated static func isSafeGitConfigFile(
        at configURL: URL,
        maxBytes: Int = maxSafeConfigBytes
    ) -> Bool {
        let resolvedURL = configURL.resolvingSymlinksInPath()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolvedURL.path),
            let fileType = attrs[.type] as? FileAttributeType,
            fileType == .typeRegular,
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
            fileSize >= 0,
            fileSize <= Int64(maxBytes)
        else {
            return false
        }

        guard let data = try? Data(contentsOf: resolvedURL),
            data.count <= maxBytes,
            let content = String(data: data, encoding: .utf8)
        else {
            return false
        }

        return isSafeGitConfigContent(content)
    }

    /// Parses `.git/config` text in Swift and returns `false` if it defines `include`/`includeIf` sections,
    /// executable configuration keys, or malformed structure.
    public nonisolated static func isSafeGitConfigContent(_ content: String) -> Bool {
        var normalized = content
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        normalized = normalized.replacingOccurrences(of: "\r\n", with: "\n")
        normalized = normalized.replacingOccurrences(of: "\r", with: "\n")

        let logicalLines = joinContinuedConfigLines(normalized)
        var currentSection: String?
        var currentSubsection: String?

        for line in logicalLines {
            var remaining = line[...]
            while true {
                remaining = remaining.drop { $0 == " " || $0 == "\t" }
                guard let first = remaining.first, first != "#", first != ";" else {
                    break
                }

                if first == "[" {
                    guard let (sectionName, subsectionName, rest) = parseConfigSectionHeader(from: remaining) else {
                        return false
                    }
                    if sectionName == "include" || sectionName == "includeif" {
                        return false
                    }
                    currentSection = sectionName
                    currentSubsection = subsectionName
                    remaining = rest
                    continue
                }

                guard let section = currentSection else {
                    return false
                }

                let keyToken = remaining.prefix { ch in
                    ch != "=" && ch != "#" && ch != ";" && ch != " " && ch != "\t"
                }
                let key = keyToken.lowercased()
                guard !key.isEmpty else {
                    return false
                }
                let afterKey = remaining.dropFirst(keyToken.count).drop { $0 == " " || $0 == "\t" }
                let rawValue: String?
                if afterKey.first == "=" {
                    rawValue = parseConfigValue(from: afterKey.dropFirst())
                } else {
                    rawValue = nil
                }
                if isForbiddenGitConfigKey(
                    section: section,
                    subsection: currentSubsection,
                    key: key,
                    value: rawValue
                ) {
                    return false
                }
                break
            }
        }

        return true
    }

    /// Reads `.git/HEAD` directly when the `git` CLI is unavailable, unsafe, or times out.
    public nonisolated static func readHeadFallback(
        gitDirectory: URL,
        repositoryRoot: URL
    ) -> GitRepositoryStatus? {
        let headURL = gitDirectory.appendingPathComponent("HEAD", isDirectory: false)
        guard let rawContent = try? String(contentsOf: headURL, encoding: .utf8) else {
            return nil
        }
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("ref:") {
            let refPart = trimmed.dropFirst("ref:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !refPart.isEmpty else { return nil }
            let branch: String
            if refPart.hasPrefix("refs/heads/") {
                branch = String(refPart.dropFirst("refs/heads/".count))
            } else if refPart.hasPrefix("refs/tags/") {
                branch = String(refPart.dropFirst("refs/tags/".count))
            } else {
                branch = refPart
            }
            guard !branch.isEmpty else { return nil }
            return GitRepositoryStatus(
                repositoryRoot: repositoryRoot.standardizedFileURL,
                branchName: branch,
                isDetachedHead: false,
                isFallbackHeadOnly: true
            )
        }

        let shortSHA = String(trimmed.prefix(7))
        return GitRepositoryStatus(
            repositoryRoot: repositoryRoot.standardizedFileURL,
            branchName: shortSHA,
            isDetachedHead: true,
            isFallbackHeadOnly: true
        )
    }

    /// Parses read-only `git status --porcelain=v2 --branch` output into a capped `GitRepositoryStatus`.
    public nonisolated static func parsePorcelainV2(
        _ output: String,
        repositoryRoot: URL,
        maxFilesPerCategory: Int = GitRepositoryStatus.defaultMaxFilesPerCategory,
        outputWasTruncated: Bool = false
    ) -> GitRepositoryStatus {
        let limit = max(1, maxFilesPerCategory)
        var branchHead: String?
        var branchOID: String?
        var aheadCount = 0
        var behindCount = 0

        var modifiedFiles: [GitChangedFile] = []
        var untrackedFiles: [GitChangedFile] = []
        var deletedFiles: [GitChangedFile] = []
        var totalModifiedCount = 0
        var totalUntrackedCount = 0
        var totalDeletedCount = 0
        var isTruncated = outputWasTruncated

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine
            guard !line.isEmpty else { continue }

            if line.hasPrefix("# branch.head ") {
                branchHead = String(line.dropFirst("# branch.head ".count))
            } else if line.hasPrefix("# branch.oid ") {
                branchOID = String(line.dropFirst("# branch.oid ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let abText = line.dropFirst("# branch.ab ".count)
                for token in abText.split(separator: " ") {
                    if token.hasPrefix("+"), let value = Int(token.dropFirst()) {
                        aheadCount = max(0, value)
                    } else if token.hasPrefix("-"), let value = Int(token.dropFirst()) {
                        behindCount = max(0, value)
                    }
                }
            } else if line.hasPrefix("1 ") {
                let parts = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard parts.count == 9 else { continue }
                let xy = String(parts[1])
                let path = unquoteGitPath(String(parts[8]))
                let kind = classifyPorcelainXY(xy)
                let code = compactStatusCode(from: xy)
                appendEntry(
                    GitChangedFile(path: path, kind: kind, statusCode: code),
                    limit: limit,
                    modified: &modifiedFiles,
                    untracked: &untrackedFiles,
                    deleted: &deletedFiles,
                    totalModified: &totalModifiedCount,
                    totalUntracked: &totalUntrackedCount,
                    totalDeleted: &totalDeletedCount,
                    isTruncated: &isTruncated
                )
            } else if line.hasPrefix("2 ") {
                let parts = line.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                guard parts.count == 10 else { continue }
                let xy = String(parts[1])
                let pathPayload = String(parts[9])
                let pathPieces = pathPayload.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                let currentPath = unquoteGitPath(String(pathPieces[0]))
                let originalPath = pathPieces.count > 1 ? unquoteGitPath(String(pathPieces[1])) : nil
                let code = compactStatusCode(from: xy)
                appendEntry(
                    GitChangedFile(path: currentPath, originalPath: originalPath, kind: .modified, statusCode: code),
                    limit: limit,
                    modified: &modifiedFiles,
                    untracked: &untrackedFiles,
                    deleted: &deletedFiles,
                    totalModified: &totalModifiedCount,
                    totalUntracked: &totalUntrackedCount,
                    totalDeleted: &totalDeletedCount,
                    isTruncated: &isTruncated
                )
            } else if line.hasPrefix("u ") {
                let parts = line.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard parts.count == 11 else { continue }
                let xy = String(parts[1])
                let path = unquoteGitPath(String(parts[10]))
                appendEntry(
                    GitChangedFile(path: path, kind: .modified, statusCode: xy.isEmpty ? "U" : xy),
                    limit: limit,
                    modified: &modifiedFiles,
                    untracked: &untrackedFiles,
                    deleted: &deletedFiles,
                    totalModified: &totalModifiedCount,
                    totalUntracked: &totalUntrackedCount,
                    totalDeleted: &totalDeletedCount,
                    isTruncated: &isTruncated
                )
            } else if line.hasPrefix("? ") {
                let path = unquoteGitPath(String(line.dropFirst(2)))
                appendEntry(
                    GitChangedFile(path: path, kind: .untracked, statusCode: "?"),
                    limit: limit,
                    modified: &modifiedFiles,
                    untracked: &untrackedFiles,
                    deleted: &deletedFiles,
                    totalModified: &totalModifiedCount,
                    totalUntracked: &totalUntrackedCount,
                    totalDeleted: &totalDeletedCount,
                    isTruncated: &isTruncated
                )
            }
        }

        let isDetached: Bool
        let resolvedBranch: String
        if let branchHead, branchHead != "(detached)", !branchHead.isEmpty {
            isDetached = false
            resolvedBranch = branchHead
        } else {
            isDetached = true
            if let branchOID, branchOID != "(initial)", !branchOID.isEmpty {
                resolvedBranch = String(branchOID.prefix(7))
            } else {
                resolvedBranch = "HEAD"
            }
        }

        return GitRepositoryStatus(
            repositoryRoot: repositoryRoot.standardizedFileURL,
            branchName: resolvedBranch,
            isDetachedHead: isDetached,
            aheadCount: aheadCount,
            behindCount: behindCount,
            modifiedFiles: modifiedFiles,
            untrackedFiles: untrackedFiles,
            deletedFiles: deletedFiles,
            totalModifiedCount: totalModifiedCount,
            totalUntrackedCount: totalUntrackedCount,
            totalDeletedCount: totalDeletedCount,
            isTruncated: isTruncated,
            isFallbackHeadOnly: false
        )
    }

    private nonisolated static func resolveGitExecutableURL(overridePath: String?) -> URL? {
        let fm = FileManager.default
        if let overridePath {
            let trimmed = overridePath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, fm.isExecutableFile(atPath: trimmed) else { return nil }
            return URL(fileURLWithPath: trimmed)
        }
        let candidates = [
            "/usr/bin/git",
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private nonisolated static func resolveGitDirPointerFile(
        at dotGitFile: URL,
        relativeTo repositoryRoot: URL,
        fileManager: FileManager
    ) -> URL? {
        guard let content = try? String(contentsOf: dotGitFile, encoding: .utf8) else {
            return nil
        }
        for line in content.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.lowercased().hasPrefix("gitdir:") else { continue }
            let rawPath = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPath.isEmpty else { return nil }
            let candidateURL: URL
            if rawPath.hasPrefix("/") {
                candidateURL = URL(fileURLWithPath: rawPath).standardizedFileURL
            } else {
                candidateURL = URL(fileURLWithPath: rawPath, relativeTo: repositoryRoot).standardizedFileURL
            }
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: candidateURL.path, isDirectory: &isDir), isDir.boolValue {
                return candidateURL
            }
            return nil
        }
        return nil
    }

    private nonisolated static func hasQuarantineAttributeIncludingResolvedTarget(at url: URL) -> Bool {
        if FileQuarantine.hasQuarantineAttribute(at: url) {
            return true
        }
        let resolved = url.resolvingSymlinksInPath()
        if resolved.standardizedFileURL.path != url.standardizedFileURL.path {
            return FileQuarantine.hasQuarantineAttribute(at: resolved)
        }
        return false
    }

    private nonisolated static func resolveCommonDirectory(
        from commonDirFile: URL,
        gitDirectory: URL,
        fileManager: FileManager
    ) -> URL? {
        guard let content = try? String(contentsOf: commonDirFile, encoding: .utf8) else {
            return nil
        }
        let rawPath = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else { return nil }

        let candidateURL: URL
        if rawPath.hasPrefix("/") {
            candidateURL = URL(fileURLWithPath: rawPath).standardizedFileURL
        } else {
            candidateURL = URL(fileURLWithPath: rawPath, relativeTo: gitDirectory).standardizedFileURL
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: candidateURL.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        return candidateURL
    }

    private nonisolated static func joinContinuedConfigLines(_ text: String) -> [String] {
        var logicalLines: [String] = []
        var buffer = ""
        var continuing = false

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !continuing {
                let trimmedLead = rawLine.drop { $0 == " " || $0 == "\t" }
                if trimmedLead.isEmpty || trimmedLead.first == "#" || trimmedLead.first == ";" {
                    continue
                }
                if hasOddTrailingBackslashes(rawLine) {
                    buffer = String(rawLine.dropLast())
                    continuing = true
                } else {
                    logicalLines.append(String(rawLine))
                }
            } else {
                if hasOddTrailingBackslashes(rawLine) {
                    buffer.append(contentsOf: rawLine.dropLast())
                } else {
                    buffer.append(contentsOf: rawLine)
                    logicalLines.append(buffer)
                    buffer = ""
                    continuing = false
                }
            }
        }

        if continuing {
            logicalLines.append(buffer)
        }
        return logicalLines
    }

    private nonisolated static func hasOddTrailingBackslashes(_ line: Substring) -> Bool {
        var count = 0
        for ch in line.reversed() {
            if ch == "\\" {
                count += 1
            } else {
                break
            }
        }
        return count % 2 == 1
    }

    private nonisolated static func parseConfigSectionHeader(
        from slice: Substring
    ) -> (sectionName: String, subsectionName: String?, rest: Substring)? {
        guard slice.first == "[" else { return nil }
        var index = slice.index(after: slice.startIndex)
        let bodyStart = index
        var inQuotes = false
        var escaped = false

        while index < slice.endIndex {
            let ch = slice[index]
            if escaped {
                escaped = false
            } else if ch == "\\" && inQuotes {
                escaped = true
            } else if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "]" && !inQuotes {
                let headerBody = slice[bodyStart..<index]
                let trimmedBody = headerBody.drop { $0 == " " || $0 == "\t" }
                let sectionToken = trimmedBody.prefix { ch in
                    ch != " " && ch != "\t" && ch != "\"" && ch != "."
                }
                let sectionName = sectionToken.lowercased()
                guard !sectionName.isEmpty else { return nil }
                let afterSection = trimmedBody.dropFirst(sectionToken.count).drop { $0 == " " || $0 == "\t" }
                let subsectionName: String?
                if afterSection.first == "\"", afterSection.last == "\"", afterSection.count >= 2 {
                    subsectionName = String(afterSection.dropFirst().dropLast())
                } else if afterSection.first == "." {
                    subsectionName = String(afterSection.dropFirst()).trimmingCharacters(in: .whitespaces)
                } else {
                    subsectionName = nil
                }
                let rest = slice[slice.index(after: index)...]
                return (sectionName, subsectionName, rest)
            }
            index = slice.index(after: index)
        }

        return nil
    }

    private nonisolated static func parseConfigValue(from slice: Substring) -> String {
        var result = ""
        var inQuotes = false
        var escaped = false
        for ch in slice {
            if escaped {
                result.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if !inQuotes && (ch == "#" || ch == ";") {
                break
            }
            result.append(ch)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func isForbiddenGitConfigKey(
        section: String,
        subsection: String?,
        key: String,
        value: String?
    ) -> Bool {
        switch section {
        case "core":
            guard forbiddenCoreKeys.contains(key) else { return false }
            if key == "fsmonitor" {
                let normalized = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !safeBooleanConfigValues.contains(normalized)
            }
            return true
        case "filter":
            guard forbiddenFilterKeys.contains(key) else { return false }
            if subsection == "lfs",
                let allowed = allowedGitLFSFilterCommands[key],
                let value
            {
                return !allowed.contains(value)
            }
            return true
        case "diff":
            return forbiddenDiffKeys.contains(key)
        default:
            return false
        }
    }

    private nonisolated static func classifyPorcelainXY(_ xy: String) -> GitFileChangeKind {
        let chars = Array(xy)
        let staged = chars.first ?? "."
        let unstaged = chars.count > 1 ? chars[1] : "."
        if staged == "D" || unstaged == "D" {
            return .deleted
        }
        return .modified
    }

    private nonisolated static func compactStatusCode(from xy: String) -> String {
        let filtered = xy.filter { $0 != "." }
        return filtered.isEmpty ? "M" : String(filtered)
    }

    private nonisolated static func appendEntry(
        _ entry: GitChangedFile,
        limit: Int,
        modified: inout [GitChangedFile],
        untracked: inout [GitChangedFile],
        deleted: inout [GitChangedFile],
        totalModified: inout Int,
        totalUntracked: inout Int,
        totalDeleted: inout Int,
        isTruncated: inout Bool
    ) {
        switch entry.kind {
        case .modified:
            totalModified += 1
            if modified.count < limit {
                modified.append(entry)
            } else {
                isTruncated = true
            }
        case .untracked:
            totalUntracked += 1
            if untracked.count < limit {
                untracked.append(entry)
            } else {
                isTruncated = true
            }
        case .deleted:
            totalDeleted += 1
            if deleted.count < limit {
                deleted.append(entry)
            } else {
                isTruncated = true
            }
        }
    }

    private nonisolated static func unquoteGitPath(_ raw: String) -> String {
        guard raw.count >= 2, raw.first == "\"", raw.last == "\"" else {
            return raw
        }
        let inner = raw.dropFirst().dropLast()
        var result = ""
        result.reserveCapacity(inner.count)
        var index = inner.startIndex
        while index < inner.endIndex {
            let ch = inner[index]
            if ch == "\\", inner.index(after: index) < inner.endIndex {
                let nextIndex = inner.index(after: index)
                let escaped = inner[nextIndex]
                switch escaped {
                case "n":
                    result.append("\n")
                case "t":
                    result.append("\t")
                case "\\":
                    result.append("\\")
                case "\"":
                    result.append("\"")
                default:
                    result.append(escaped)
                }
                index = inner.index(after: nextIndex)
            } else {
                result.append(ch)
                index = inner.index(after: index)
            }
        }
        return result
    }
}
