import AppKit
import Foundation
import os

/// Result of resolving which external editor app should open a file.
public struct ExternalEditorResolution: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case fileTypeRule(ruleID: UUID, matchedExtension: String)
        case customDefault
        case detectedDefault
    }

    public let applicationURL: URL?
    public let source: Source
    public let missingRuleAppPaths: [String]

    public init(
        applicationURL: URL?,
        source: Source,
        missingRuleAppPaths: [String] = []
    ) {
        self.applicationURL = applicationURL
        self.source = source
        self.missingRuleAppPaths = missingRuleAppPaths
    }
}

/// Resolves per-extension editor rules with fallback to `customEditorApp` and `QuickLaunchService.defaultEditorPath()`.
public enum ExternalEditorResolver {
    public struct LaunchBatch: Equatable, Sendable {
        public let applicationURL: URL
        public let fileURLs: [URL]

        public init(applicationURL: URL, fileURLs: [URL]) {
            self.applicationURL = applicationURL
            self.fileURLs = fileURLs
        }
    }

    public static func normalizedExtension(for fileURL: URL) -> String {
        guard !fileURL.hasDirectoryPath else { return "" }
        return FileTypeEditorRule.normalizeExtension(fileURL.pathExtension)
    }

    public static func normalizedExtension(forFileName fileName: String) -> String {
        FileTypeEditorRule.normalizeExtension((fileName as NSString).pathExtension)
    }

    public static func resolve(
        forExtension rawExtension: String,
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ExternalEditorResolution {
        let ext = FileTypeEditorRule.normalizeExtension(rawExtension)
        var missingRulePaths: [String] = []

        if !ext.isEmpty {
            for rule in rules where rule.isEnabled {
                let normalizedRuleExts = FileTypeEditorRule.normalizeExtensions(rule.extensions)
                guard normalizedRuleExts.contains(ext) else { continue }
                let trimmedPath = rule.applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedPath.isEmpty else { continue }
                let expandedPath = (trimmedPath as NSString).expandingTildeInPath
                if fileExists(expandedPath) {
                    return ExternalEditorResolution(
                        applicationURL: URL(fileURLWithPath: expandedPath),
                        source: .fileTypeRule(ruleID: rule.id, matchedExtension: ext),
                        missingRuleAppPaths: missingRulePaths
                    )
                }
                if !missingRulePaths.contains(trimmedPath) {
                    missingRulePaths.append(trimmedPath)
                }
            }
        }

        let trimmedCustom = customEditorApp.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let expandedCustom = (trimmedCustom as NSString).expandingTildeInPath
            if fileExists(expandedCustom) {
                return ExternalEditorResolution(
                    applicationURL: URL(fileURLWithPath: expandedCustom),
                    source: .customDefault,
                    missingRuleAppPaths: missingRulePaths
                )
            }
        }

        let fallbackPath = defaultEditorPathProvider()
        let expandedFallback = (fallbackPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let fallbackURL =
            (!expandedFallback.isEmpty && fileExists(expandedFallback))
            ? URL(fileURLWithPath: expandedFallback)
            : nil
        return ExternalEditorResolution(
            applicationURL: fallbackURL,
            source: .detectedDefault,
            missingRuleAppPaths: missingRulePaths
        )
    }

    public static func resolve(
        for fileURL: URL,
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ExternalEditorResolution {
        resolve(
            forExtension: normalizedExtension(for: fileURL),
            rules: rules,
            customEditorApp: customEditorApp,
            defaultEditorPathProvider: defaultEditorPathProvider,
            fileExists: fileExists
        )
    }

    public static func resolve(
        for entry: FileEntry,
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ExternalEditorResolution {
        let rawExt: String
        if entry.isEffectiveFolder {
            rawExt = ""
        } else if !entry.fileExtension.isEmpty {
            rawExt = entry.fileExtension
        } else {
            rawExt = (entry.name as NSString).pathExtension
        }
        return resolve(
            forExtension: rawExt,
            rules: rules,
            customEditorApp: customEditorApp,
            defaultEditorPathProvider: defaultEditorPathProvider,
            fileExists: fileExists
        )
    }

    /// Groups file URLs by resolved editor application URL while preserving first-seen app order and file order.
    public static func groupFilesByEditor(
        urls: [URL],
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> (batches: [LaunchBatch], missingRuleAppPaths: [String]) {
        var batches: [LaunchBatch] = []
        var indexByAppPath: [String: Int] = [:]
        var missingPaths: [String] = []
        var seenMissing: Set<String> = []

        for fileURL in urls {
            let resolution = resolve(
                for: fileURL,
                rules: rules,
                customEditorApp: customEditorApp,
                defaultEditorPathProvider: defaultEditorPathProvider,
                fileExists: fileExists
            )
            for missing in resolution.missingRuleAppPaths where seenMissing.insert(missing).inserted {
                missingPaths.append(missing)
            }
            guard let appURL = resolution.applicationURL else { continue }
            let key = appURL.standardizedFileURL.path
            if let idx = indexByAppPath[key] {
                batches[idx] = LaunchBatch(
                    applicationURL: batches[idx].applicationURL,
                    fileURLs: batches[idx].fileURLs + [fileURL]
                )
            } else {
                indexByAppPath[key] = batches.count
                batches.append(LaunchBatch(applicationURL: appURL, fileURLs: [fileURL]))
            }
        }
        return (batches, missingPaths)
    }
}

/// Context passed to `QuickLaunchService` carrying active-pane, opposite-pane, and stash state.
public struct QuickLaunchContext: Sendable {
    public var activeFolder: URL
    public var activeSelection: [FileEntry]
    public var targetFolder: URL?
    public var targetSelection: [FileEntry]
    public var stash: [FileEntry]
    public var oppositePaneUnavailableIsRemote: Bool

    public init(
        activeFolder: URL,
        activeSelection: [FileEntry] = [],
        targetFolder: URL? = nil,
        targetSelection: [FileEntry] = [],
        stash: [FileEntry] = [],
        oppositePaneUnavailableIsRemote: Bool = false
    ) {
        self.activeFolder = activeFolder
        self.activeSelection = activeSelection
        self.targetFolder = targetFolder
        self.targetSelection = targetSelection
        self.stash = stash
        self.oppositePaneUnavailableIsRemote = oppositePaneUnavailableIsRemote
    }
}

/// Captured execution result for a `.shellCommand` Quick Launch item run via `AsyncProcessRunner`.
public struct QuickLaunchShellResult: Equatable, Sendable {
    public let command: String
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let cancelled: Bool
    public let truncated: Bool
    public let launchErrorMessage: String?

    public init(
        command: String,
        exitCode: Int32,
        stdout: String,
        stderr: String,
        timedOut: Bool = false,
        cancelled: Bool = false,
        truncated: Bool = false,
        launchErrorMessage: String? = nil
    ) {
        self.command = command
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.cancelled = cancelled
        self.truncated = truncated
        self.launchErrorMessage = launchErrorMessage
    }

    public var isSuccess: Bool { launchErrorMessage == nil && !timedOut && !cancelled && exitCode == 0 }

    /// Concise single-line excerpt from stderr (or stdout if stderr is empty) for status bar error reporting.
    public var stderrExcerpt: String {
        let primary = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = primary.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : primary
        guard !source.isEmpty else { return "" }
        let lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let firstLine = lines.first(where: { !$0.isEmpty }) ?? ""
        if firstLine.count > 160 {
            return String(firstLine.prefix(160)) + "…"
        }
        return firstLine
    }
}

/// Describes a conflict when assigning a keyboard shortcut to a `QuickLaunchItem`.
public enum QuickLaunchShortcutConflict: Equatable, Sendable {
    case shortcutAction(ShortcutActionID)
    case quickLaunchItem(id: UUID, name: String)
}

/// 编辑器探测与「快捷启动」引擎（应用启动 + 命令行脚本 + 上下文变量替换）。
public enum QuickLaunchService {

    private static let candidateEditors: [(name: String, path: String)] = [
        ("Cursor", "/Applications/Cursor.app"),
        ("Visual Studio Code", "/Applications/Visual Studio Code.app"),
        ("Zed", "/Applications/Zed.app"),
        ("Xcode", "/Applications/Xcode.app"),
        ("Nova", "/Applications/Nova.app"),
        ("Sublime Text", "/Applications/Sublime Text.app"),
        ("CotEditor", "/Applications/CotEditor.app"),
        ("BBEdit", "/Applications/BBEdit.app"),
        ("文本编辑 (TextEdit)", "/System/Applications/TextEdit.app"),
    ]

    private struct CachedEditor: Sendable {
        let name: String
        let path: String
    }

    private struct InstalledEditorsCacheEntry: Sendable {
        let timestamp: TimeInterval
        let editors: [CachedEditor]
    }

    private struct DisplayNameCacheEntry: Sendable {
        let timestamp: TimeInterval
        let name: String
    }

    private struct CacheState: Sendable {
        var installedEditors: [String: InstalledEditorsCacheEntry] = [:]
        var displayNames: [String: DisplayNameCacheEntry] = [:]
        var detectInstalledEditorsCallCount = 0
        var detectInstalledEditorsCacheMissCount = 0
        var displayNameCacheMissCount = 0
    }

    private static let installedEditorsCacheTTL: TimeInterval = 30
    private static let displayNameCacheTTL: TimeInterval = 60
    private static let maxInstalledEditorsCacheEntries = 32
    private static let maxDisplayNameCacheEntries = 128
    private static let cacheState = OSAllocatedUnfairLock(initialState: CacheState())

    /// Clears all in-memory editor discovery and app display-name caches.
    public static func resetCaches() {
        cacheState.withLock { state in
            state = CacheState()
        }
    }

    public static var detectInstalledEditorsCallCountForTesting: Int {
        cacheState.withLock { $0.detectInstalledEditorsCallCount }
    }

    public static var detectInstalledEditorsCacheMissCountForTesting: Int {
        cacheState.withLock { $0.detectInstalledEditorsCacheMissCount }
    }

    public static var displayNameCacheMissCountForTesting: Int {
        cacheState.withLock { $0.displayNameCacheMissCount }
    }

    public static func displayNameForApp(at path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let cacheKey = url.standardizedFileURL.path
        let now = ProcessInfo.processInfo.systemUptime

        if let cached = cacheState.withLock({ state -> String? in
            if let hit = state.displayNames[cacheKey], (now - hit.timestamp) < displayNameCacheTTL {
                return hit.name
            }
            return nil
        }) {
            return cached
        }

        let resolvedName: String = {
            let infoPlistURL =
                url
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("Info.plist", isDirectory: false)
            if let data = try? Data(contentsOf: infoPlistURL),
                let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
            {
                if let displayName = plist["CFBundleDisplayName"] as? String,
                    !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return displayName
                }
                if let bundleName = plist["CFBundleName"] as? String,
                    !bundleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return bundleName
                }
            }
            let base = url.deletingPathExtension().lastPathComponent
            return base.isEmpty ? url.lastPathComponent : base
        }()

        cacheState.withLock { state in
            state.displayNameCacheMissCount += 1
            if state.displayNames.count >= maxDisplayNameCacheEntries {
                state.displayNames = state.displayNames.filter { (now - $0.value.timestamp) < displayNameCacheTTL }
                if state.displayNames.count >= maxDisplayNameCacheEntries,
                    let oldestKey = state.displayNames.min(by: { $0.value.timestamp < $1.value.timestamp })?.key
                {
                    state.displayNames.removeValue(forKey: oldestKey)
                }
            }
            state.displayNames[cacheKey] = DisplayNameCacheEntry(timestamp: now, name: resolvedName)
        }
        return resolvedName
    }

    public static func detectInstalledEditors(including customPath: String? = nil) -> [(name: String, path: String)] {
        let trimmedCustom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let expandedCustom = trimmedCustom.isEmpty ? "" : (trimmedCustom as NSString).expandingTildeInPath
        let cacheKey = expandedCustom.isEmpty ? "" : URL(fileURLWithPath: expandedCustom).standardizedFileURL.path
        let now = ProcessInfo.processInfo.systemUptime

        if let cached = cacheState.withLock({ state -> [CachedEditor]? in
            state.detectInstalledEditorsCallCount += 1
            if let hit = state.installedEditors[cacheKey], (now - hit.timestamp) < installedEditorsCacheTTL {
                return hit.editors
            }
            return nil
        }) {
            return cached.map { ($0.name, $0.path) }
        }

        let fm = FileManager.default
        var found = candidateEditors.filter { fm.fileExists(atPath: $0.path) }
        if found.isEmpty {
            found.append(("文本编辑 (TextEdit)", "/System/Applications/TextEdit.app"))
        }
        if !expandedCustom.isEmpty,
            fm.fileExists(atPath: expandedCustom)
        {
            let alreadyIncluded = found.contains {
                URL(fileURLWithPath: $0.path).standardizedFileURL.path == cacheKey
            }
            if !alreadyIncluded {
                found.append(("\(displayNameForApp(at: expandedCustom)) (自定义)", expandedCustom))
            }
        }

        let cachedEntries = found.map { CachedEditor(name: $0.name, path: $0.path) }
        cacheState.withLock { state in
            state.detectInstalledEditorsCacheMissCount += 1
            if state.installedEditors.count >= maxInstalledEditorsCacheEntries {
                state.installedEditors = state.installedEditors.filter { (now - $0.value.timestamp) < installedEditorsCacheTTL }
                if state.installedEditors.count >= maxInstalledEditorsCacheEntries,
                    let oldestKey = state.installedEditors.min(by: { $0.value.timestamp < $1.value.timestamp })?.key
                {
                    state.installedEditors.removeValue(forKey: oldestKey)
                }
            }
            state.installedEditors[cacheKey] = InstalledEditorsCacheEntry(timestamp: now, editors: cachedEntries)
        }
        return found
    }

    public static func defaultEditorPath() -> String {
        detectInstalledEditors().first?.path ?? "/System/Applications/TextEdit.app"
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static let oppositePaneTokens: [String] = [
        "$target_folder",
        "$target_files",
        "$target_file",
        "$target_name",
    ]

    public static let supportedVariablesSummary: String =
        "$folder $file $files $name $stem $ext $target_folder $target_file $target_files $target_name $stash_items"

    /// Returns true if the template references any opposite-pane macro token.
    public static func containsOppositePaneToken(_ raw: String) -> Bool {
        var index = raw.startIndex
        while index < raw.endIndex {
            if raw[index] == "$" {
                let tail = raw[index...]
                if oppositePaneTokens.contains(where: { tail.hasPrefix($0) }) {
                    return true
                }
            }
            index = raw.index(after: index)
        }
        return false
    }

    /// Returns true if the Quick Launch item's target or arguments reference any opposite-pane macro token.
    public static func requiresOppositePane(_ item: QuickLaunchItem) -> Bool {
        containsOppositePaneToken(item.target) || containsOppositePaneToken(item.arguments)
    }

    /// Expands active-pane, opposite-pane, stem/ext, and stash macros in a single lexical pass.
    public static func expandVariables(
        _ raw: String,
        context: QuickLaunchContext,
        shellEscape: Bool
    ) -> String {
        let fmt: (String) -> String = { s in shellEscape ? shellQuote(s) : s }
        let localSelection = context.activeSelection.filter { !$0.isRemote && $0.url.isFileURL }
        let firstURL = localSelection.first?.url ?? context.activeFolder
        let firstName = localSelection.first?.name ?? context.activeFolder.lastPathComponent
        let filesJoined = (localSelection.isEmpty ? [context.activeFolder] : localSelection.map(\.url))
            .map { fmt($0.path) }
            .joined(separator: " ")
        let stashJoined = context.stash.filter { !$0.isRemote && $0.url.isFileURL }
            .map { fmt($0.url.path) }
            .joined(separator: " ")
        let folderValue = fmt(context.activeFolder.path)
        let fileValue = fmt(firstURL.path)
        let nameValue = fmt(firstName)

        let stemRaw = (firstName as NSString).deletingPathExtension
        let extRaw = (firstName as NSString).pathExtension
        let stemValue = fmt(stemRaw)
        let extValue = extRaw.isEmpty ? "" : fmt(extRaw)

        let targetFolderValue: String
        let targetFileValue: String
        let targetFilesValue: String
        let targetNameValue: String
        if let targetFolder = context.targetFolder, targetFolder.isFileURL {
            let localTargetSelection = context.targetSelection.filter { !$0.isRemote && $0.url.isFileURL }
            let firstTargetURL = localTargetSelection.first?.url ?? targetFolder
            let firstTargetName = localTargetSelection.first?.name ?? targetFolder.lastPathComponent
            targetFolderValue = fmt(targetFolder.path)
            targetFileValue = fmt(firstTargetURL.path)
            targetFilesValue = (localTargetSelection.isEmpty ? [targetFolder] : localTargetSelection.map(\.url))
                .map { fmt($0.path) }
                .joined(separator: " ")
            targetNameValue = fmt(firstTargetName)
        } else {
            targetFolderValue = ""
            targetFileValue = ""
            targetFilesValue = ""
            targetNameValue = ""
        }

        let replacements: [(token: String, value: String)] = [
            ("$target_folder", targetFolderValue),
            ("$target_files", targetFilesValue),
            ("$target_file", targetFileValue),
            ("$target_name", targetNameValue),
            ("$stash_items", stashJoined),
            ("$folder", folderValue),
            ("$files", filesJoined),
            ("$file", fileValue),
            ("$name", nameValue),
            ("$stem", stemValue),
            ("$ext", extValue),
        ]

        var result = ""
        result.reserveCapacity(raw.count)
        var index = raw.startIndex
        while index < raw.endIndex {
            if raw[index] == "$" {
                let tail = raw[index...]
                if let match = replacements.first(where: { tail.hasPrefix($0.token) }) {
                    result.append(match.value)
                    index = raw.index(index, offsetBy: match.token.count)
                    continue
                }
            }
            result.append(raw[index])
            index = raw.index(after: index)
        }
        return result
    }

    /// Expands variables for active-pane context (convenience overload preserving existing call sites).
    public static func expandVariables(
        _ raw: String,
        folder: URL,
        selection: [FileEntry],
        stash: [FileEntry],
        shellEscape: Bool
    ) -> String {
        expandVariables(
            raw,
            context: QuickLaunchContext(
                activeFolder: folder,
                activeSelection: selection,
                stash: stash
            ),
            shellEscape: shellEscape
        )
    }

    private enum ApplicationArgSegment {
        case literal(String)
        case expandable(String)
    }

    private struct ApplicationArgToken {
        var segments: [ApplicationArgSegment] = []
        var wasQuoted = false
    }

    /// Splits a raw application argument template respecting quotes and backslash escapes before
    /// expanding macros in a single lexical pass, keeping spaces inside expanded paths intact and
    /// expanding standalone multi-path macros (`$files`, `$target_files`, `$stash_items`) into
    /// separate argument array elements.
    public static func expandApplicationArguments(
        _ raw: String,
        context: QuickLaunchContext
    ) -> [String] {
        let localSelection = context.activeSelection.filter { !$0.isRemote && $0.url.isFileURL }
        let firstURL = localSelection.first?.url ?? context.activeFolder
        let firstName = localSelection.first?.name ?? context.activeFolder.lastPathComponent
        let filesPaths = (localSelection.isEmpty ? [context.activeFolder] : localSelection.map(\.url)).map(\.path)
        let stashPaths = context.stash.filter { !$0.isRemote && $0.url.isFileURL }.map(\.url.path)

        let stemRaw = (firstName as NSString).deletingPathExtension
        let extRaw = (firstName as NSString).pathExtension

        let targetFolderValue: String
        let targetFileValue: String
        let targetFilesPaths: [String]
        let targetNameValue: String
        if let targetFolder = context.targetFolder, targetFolder.isFileURL {
            let localTargetSelection = context.targetSelection.filter { !$0.isRemote && $0.url.isFileURL }
            let firstTargetURL = localTargetSelection.first?.url ?? targetFolder
            let firstTargetName = localTargetSelection.first?.name ?? targetFolder.lastPathComponent
            targetFolderValue = targetFolder.path
            targetFileValue = firstTargetURL.path
            targetFilesPaths = (localTargetSelection.isEmpty ? [targetFolder] : localTargetSelection.map(\.url)).map(\.path)
            targetNameValue = firstTargetName
        } else {
            targetFolderValue = ""
            targetFileValue = ""
            targetFilesPaths = []
            targetNameValue = ""
        }

        let singleReplacements: [(token: String, value: String)] = [
            ("$target_folder", targetFolderValue),
            ("$target_files", targetFilesPaths.joined(separator: " ")),
            ("$target_file", targetFileValue),
            ("$target_name", targetNameValue),
            ("$stash_items", stashPaths.joined(separator: " ")),
            ("$folder", context.activeFolder.path),
            ("$files", filesPaths.joined(separator: " ")),
            ("$file", firstURL.path),
            ("$name", firstName),
            ("$stem", stemRaw),
            ("$ext", extRaw),
        ]

        let multiPathMacros: [String: [String]] = [
            "$files": filesPaths,
            "$target_files": targetFilesPaths,
            "$stash_items": stashPaths,
        ]

        func expandSinglePass(_ text: String) -> String {
            var out = ""
            out.reserveCapacity(text.count)
            var idx = text.startIndex
            while idx < text.endIndex {
                if text[idx] == "$" {
                    let tail = text[idx...]
                    if let match = singleReplacements.first(where: { tail.hasPrefix($0.token) }) {
                        out.append(match.value)
                        idx = text.index(idx, offsetBy: match.token.count)
                        continue
                    }
                }
                out.append(text[idx])
                idx = text.index(after: idx)
            }
            return out
        }

        // Tokenize raw template before expanding macros
        var tokens: [ApplicationArgToken] = []
        var current = ApplicationArgToken()
        var hasCurrentToken = false
        var currentLiteral = ""
        var currentExpandable = ""

        func flushLiteral() {
            if !currentLiteral.isEmpty {
                current.segments.append(.literal(currentLiteral))
                currentLiteral = ""
            }
        }

        func flushExpandable() {
            if !currentExpandable.isEmpty {
                current.segments.append(.expandable(currentExpandable))
                currentExpandable = ""
            }
        }

        func finishToken() {
            flushLiteral()
            flushExpandable()
            if hasCurrentToken {
                tokens.append(current)
                current = ApplicationArgToken()
                hasCurrentToken = false
            }
        }

        var inSingleQuote = false
        var inDoubleQuote = false
        var index = raw.startIndex
        while index < raw.endIndex {
            let ch = raw[index]
            if inSingleQuote {
                if ch == "'" {
                    flushLiteral()
                    inSingleQuote = false
                } else {
                    currentLiteral.append(ch)
                }
                index = raw.index(after: index)
                continue
            }

            if inDoubleQuote {
                if ch == "\"" {
                    flushExpandable()
                    inDoubleQuote = false
                    index = raw.index(after: index)
                    continue
                }
                if ch == "\\" {
                    let nextIdx = raw.index(after: index)
                    if nextIdx < raw.endIndex {
                        let escaped = raw[nextIdx]
                        if escaped == "\"" || escaped == "\\" || escaped == "$" {
                            flushExpandable()
                            currentLiteral.append(escaped)
                            index = raw.index(after: nextIdx)
                            continue
                        }
                    }
                }
                flushLiteral()
                currentExpandable.append(ch)
                index = raw.index(after: index)
                continue
            }

            // Unquoted state
            if ch.isWhitespace {
                finishToken()
                index = raw.index(after: index)
                continue
            }

            hasCurrentToken = true
            if ch == "'" {
                flushExpandable()
                current.wasQuoted = true
                inSingleQuote = true
                index = raw.index(after: index)
                continue
            }
            if ch == "\"" {
                flushLiteral()
                current.wasQuoted = true
                inDoubleQuote = true
                index = raw.index(after: index)
                continue
            }
            if ch == "\\" {
                let nextIdx = raw.index(after: index)
                flushExpandable()
                if nextIdx < raw.endIndex {
                    currentLiteral.append(raw[nextIdx])
                    index = raw.index(after: nextIdx)
                } else {
                    currentLiteral.append("\\")
                    index = nextIdx
                }
                continue
            }

            flushLiteral()
            currentExpandable.append(ch)
            index = raw.index(after: index)
        }
        finishToken()

        var expandedArgs: [String] = []
        expandedArgs.reserveCapacity(tokens.count)
        for token in tokens {
            if !token.wasQuoted,
                token.segments.count == 1,
                case .expandable(let rawMacro) = token.segments[0],
                let multiPaths = multiPathMacros[rawMacro]
            {
                expandedArgs.append(contentsOf: multiPaths)
                continue
            }

            var value = ""
            for segment in token.segments {
                switch segment {
                case .literal(let lit):
                    value.append(lit)
                case .expandable(let exp):
                    value.append(expandSinglePass(exp))
                }
            }
            expandedArgs.append(value)
        }

        return expandedArgs
    }

    @discardableResult
    public static func openInEditor(urls: [URL], configuredPath: String) -> Bool {
        let fm = FileManager.default
        let expandedConfigured = (configuredPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let resolvedPath =
            (!expandedConfigured.isEmpty && fm.fileExists(atPath: expandedConfigured))
            ? expandedConfigured
            : defaultEditorPath()
        let appURL = URL(fileURLWithPath: resolvedPath)
        guard !urls.isEmpty else { return false }
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: cfg)
        return true
    }

    /// Resolves per-extension editor rules for each URL, groups URLs by resolved app, and launches each app batch.
    @discardableResult
    public static func openInEditors(
        urls: [URL],
        rules: [FileTypeEditorRule],
        customEditorApp: String
    ) -> (launchedCount: Int, missingRuleAppPaths: [String]) {
        guard !urls.isEmpty else { return (0, []) }
        let grouped = ExternalEditorResolver.groupFilesByEditor(
            urls: urls,
            rules: rules,
            customEditorApp: customEditorApp
        )
        var launchedCount = 0
        for batch in grouped.batches where !batch.fileURLs.isEmpty {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open(batch.fileURLs, withApplicationAt: batch.applicationURL, configuration: cfg)
            launchedCount += batch.fileURLs.count
        }
        return (launchedCount, grouped.missingRuleAppPaths)
    }

    /// Validates and builds the expanded shell command string for a `.shellCommand` Quick Launch item.
    public static func buildShellCommand(
        for item: QuickLaunchItem,
        context: QuickLaunchContext
    ) -> Result<String, FileOpError> {
        let trimmedTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "quickLaunch.error.emptyTarget",
                            defaultValue: "Quick Launch item \"%@\" has no configured target path or command."
                        ),
                        item.name
                    )
                )
            )
        }
        if requiresOppositePane(item) && context.targetFolder == nil {
            let message =
                context.oppositePaneUnavailableIsRemote
                ? GotooL10n.text(
                    "quickLaunch.error.oppositePaneRemote",
                    defaultValue: "This Quick Launch command requires a local folder in the opposite pane (remote or archive panes are not supported)."
                )
                : GotooL10n.text(
                    "quickLaunch.error.oppositePaneMissing",
                    defaultValue: "This Quick Launch command requires an open opposite local pane."
                )
            return .failure(FileOpError(message: message))
        }

        let expandedTarget = expandVariables(trimmedTarget, context: context, shellEscape: true)
        let trimmedArgs = item.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let expandedArgs = trimmedArgs.isEmpty ? "" : " " + expandVariables(trimmedArgs, context: context, shellEscape: true)
        return .success(expandedTarget + expandedArgs)
    }

    /// Launches an `.application` Quick Launch item with active/opposite-pane context.
    public static func launchApplication(
        _ item: QuickLaunchItem,
        context: QuickLaunchContext
    ) -> Result<String, FileOpError> {
        let trimmedTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "quickLaunch.error.emptyTarget",
                            defaultValue: "Quick Launch item \"%@\" has no configured target path or command."
                        ),
                        item.name
                    )
                )
            )
        }
        if requiresOppositePane(item) && context.targetFolder == nil {
            let message =
                context.oppositePaneUnavailableIsRemote
                ? GotooL10n.text(
                    "quickLaunch.error.oppositePaneRemote",
                    defaultValue: "This Quick Launch command requires a local folder in the opposite pane (remote or archive panes are not supported)."
                )
                : GotooL10n.text(
                    "quickLaunch.error.oppositePaneMissing",
                    defaultValue: "This Quick Launch command requires an open opposite local pane."
                )
            return .failure(FileOpError(message: message))
        }

        let appPath = (trimmedTarget as NSString).expandingTildeInPath
        let appURL = URL(fileURLWithPath: appPath)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "quickLaunch.error.appNotFound",
                            defaultValue: "Application not found: %@"
                        ),
                        appURL.path
                    )
                )
            )
        }
        let localTargets = context.activeSelection.filter { !$0.isRemote && $0.url.isFileURL }.map(\.url)
        let openURLs = localTargets.isEmpty ? [context.activeFolder] : localTargets
        let cfg = NSWorkspace.OpenConfiguration()
        let expandedArgs = expandApplicationArguments(item.arguments, context: context)
        if !expandedArgs.isEmpty {
            cfg.arguments = expandedArgs
        }
        NSWorkspace.shared.open(openURLs, withApplicationAt: appURL, configuration: cfg)
        return .success(
            String(
                format: GotooL10n.text("quickLaunch.status.launchedApp", defaultValue: "Launched \"%@\""),
                item.name
            )
        )
    }

    /// Executes a `.shellCommand` Quick Launch item asynchronously via `AsyncProcessRunner` with bounded buffers and timeout.
    public static func runShellCommand(
        _ item: QuickLaunchItem,
        context: QuickLaunchContext,
        maxOutputBytes: Int = 512 * 1024,
        timeoutSeconds: TimeInterval = 60
    ) async -> QuickLaunchShellResult {
        switch buildShellCommand(for: item, context: context) {
        case .failure(let err):
            return QuickLaunchShellResult(
                command: "",
                exitCode: -1,
                stdout: "",
                stderr: "",
                timedOut: false,
                cancelled: false,
                truncated: false,
                launchErrorMessage: err.message
            )
        case .success(let command):
            let boundedBytes = max(1024, maxOutputBytes)
            let procResult = await AsyncProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/zsh"),
                arguments: ["-lc", command],
                currentDirectoryURL: context.activeFolder,
                captureStdout: true,
                captureStderr: true,
                useNullStdin: true,
                maxStdoutBytes: boundedBytes,
                timeoutSeconds: timeoutSeconds
            )
            let stderrTruncated = procResult.stderr.count > boundedBytes
            let boundedStderr = stderrTruncated ? procResult.stderr.prefix(boundedBytes) : procResult.stderr[...]
            let stdoutText = String(decoding: procResult.stdout, as: UTF8.self)
            let stderrText = String(decoding: boundedStderr, as: UTF8.self)
            let launchErrMsg = procResult.launchError.map {
                FileOpError.from($0, action: GotooL10n.text("quickLaunch.action.runCommand", defaultValue: "Run Quick Launch command")).message
            }
            return QuickLaunchShellResult(
                command: command,
                exitCode: procResult.terminationStatus,
                stdout: stdoutText,
                stderr: stderrText,
                timedOut: procResult.timedOut,
                cancelled: procResult.cancelled,
                truncated: procResult.truncatedStdout || stderrTruncated,
                launchErrorMessage: launchErrMsg
            )
        }
    }

    /// Checks whether a candidate `KeyBinding` conflicts with `ShortcutRegistry` or another `QuickLaunchItem`.
    public static func findShortcutConflict(
        for candidate: KeyBinding,
        excludingItemID: UUID?,
        quickLaunchItems: [QuickLaunchItem],
        preset: ShortcutPreset = .gotooDefault,
        customShortcuts: [String: KeyBinding] = [:]
    ) -> QuickLaunchShortcutConflict? {
        guard !candidate.keyEquivalent.isEmpty else { return nil }
        for desc in ShortcutRegistry.allDescriptors {
            if ShortcutRegistry.effectiveBinding(for: desc.action, preset: preset, custom: customShortcuts) == candidate {
                return .shortcutAction(desc.action)
            }
        }
        for item in quickLaunchItems where item.id != excludingItemID {
            if item.shortcut == candidate {
                return .quickLaunchItem(id: item.id, name: item.name)
            }
        }
        return nil
    }
}
