import Foundation

/// Resolved action produced by `PathBarCommandRouter` when the user submits input in the path bar.
public enum PathBarCommandRoute: Equatable, Sendable {
    case navigate(URL)
    case connectRemoteURI(ParsedRemoteURI)
    case openTerminal(targetDirectory: URL)
    case openEditor(command: String, editorName: String, appPath: String, targetURL: URL)
    case launchQuickLaunchItem(item: QuickLaunchItem, targetDirectory: URL)
    case error(message: String)
}

/// Ranked live command suggestion surfaced in the inline path-bar suggestion popover.
public struct PathBarCommandSuggestion: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case terminal
        case builtInEditor(appPath: String)
        case quickLaunch(QuickLaunchItem)
    }

    public let id: String
    public let command: String
    public let displayName: String
    public let subtitle: String
    public let symbolName: String
    public let badge: String
    public let score: Int
    public let kind: Kind

    public var completionText: String { command }

    public init(
        id: String,
        command: String,
        displayName: String,
        subtitle: String,
        symbolName: String,
        badge: String,
        score: Int,
        kind: Kind
    ) {
        self.id = id
        self.command = command
        self.displayName = displayName
        self.subtitle = subtitle
        self.symbolName = symbolName
        self.badge = badge
        self.score = score
        self.kind = kind
    }
}

/// Shared path-bar command parser, router, and command-prefix Tab completion helper
/// used by both `StatusBarPathView` and `PathBarView`.
public enum PathBarCommandRouter {

    private struct BuiltInEditorSpec: Sendable {
        let command: String
        let displayName: String
        let appBundleNames: [String]
    }

    private static let builtInEditors: [BuiltInEditorSpec] = [
        BuiltInEditorSpec(
            command: "code",
            displayName: "Visual Studio Code",
            appBundleNames: ["visual studio code.app", "visual studio code - insiders.app"]
        ),
        BuiltInEditorSpec(
            command: "cursor",
            displayName: "Cursor",
            appBundleNames: ["cursor.app"]
        ),
        BuiltInEditorSpec(
            command: "zed",
            displayName: "Zed",
            appBundleNames: ["zed.app", "zed preview.app"]
        ),
        BuiltInEditorSpec(
            command: "xed",
            displayName: "Xcode",
            appBundleNames: ["xcode.app"]
        ),
        BuiltInEditorSpec(
            command: "subl",
            displayName: "Sublime Text",
            appBundleNames: ["sublime text.app"]
        ),
    ]

    /// Resolves path-bar Return input into either a tool command route, a navigation URL, or a user-facing error.
    public static func resolve(
        rawInput: String,
        currentURL: URL?,
        activeServerID: UUID? = nil,
        isLocalLocation: Bool? = nil,
        installedEditors: [(name: String, path: String)]? = nil,
        customEditorPath: String? = nil,
        quickLaunchItems: [QuickLaunchItem] = [],
        itemExists: ((URL) -> (exists: Bool, isDirectory: Bool))? = nil
    ) -> PathBarCommandRoute? {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        if raw.hasPrefix("\(CloudLocationURL.scheme)://"), let cloudURL = URL(string: raw) {
            return .navigate(cloudURL)
        }
        if raw.hasPrefix("\(RemoteLocationURL.scheme)://"), let remoteURL = URL(string: raw) {
            return .navigate(remoteURL)
        }
        if raw.hasPrefix("\(ArchiveLocationURL.scheme)://"), let archiveURL = URL(string: raw) {
            return .navigate(archiveURL)
        }
        if raw.hasPrefix("\(HomeLocationURL.scheme)://"), let homeURL = URL(string: raw) {
            return .navigate(homeURL)
        }
        if raw.hasPrefix("\(AboutMacLocationURL.scheme)://"), let aboutURL = URL(string: raw) {
            return .navigate(aboutURL)
        }
        if raw.hasPrefix("\(BookmarksLocationURL.scheme)://"), let bookmarksURL = URL(string: raw) {
            return .navigate(bookmarksURL)
        }
        if let remoteResult = RemoteURIParser.parseIfRemoteURI(raw) {
            switch remoteResult {
            case .success(let parsed):
                return .connectRemoteURI(parsed)
            case .failure(let error):
                return .error(message: error.localizedMessage)
            }
        }
        if let serverID = activeServerID, raw.hasPrefix("/") {
            return .navigate(RemoteLocationURL.make(serverID: serverID, remotePath: raw))
        }

        let localAvailable: Bool
        if let isLocalLocation {
            localAvailable = isLocalLocation && (currentURL?.isFileURL == true)
        } else {
            localAvailable =
                activeServerID == nil
                && currentURL?.isFileURL == true
                && currentURL.map { CloudLocationURL.parse($0) == nil && RemoteLocationURL.parse($0) == nil && !ArchiveLocationURL.isArchiveURL($0) } == true
        }

        let probeExists: (URL) -> (exists: Bool, isDirectory: Bool) =
            itemExists ?? { url in
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                return (exists, isDir.boolValue)
            }

        // Explicit paths (absolute, home-relative, dot-relative) always navigate directly.
        if isExplicitPathExpression(raw) {
            return resolveAsNavigationURL(raw, currentURL: currentURL, isLocalLocation: localAvailable)
        }

        let (commandToken, argumentPart) = splitCommandAndArgument(raw)
        let normalizedCommand = commandToken.lowercased()

        let isTerminalCommand = normalizedCommand == "terminal"
        let matchedBuiltInEditor = builtInEditors.first(where: { $0.command == normalizedCommand })
        let matchedQuickLaunchItem = quickLaunchItems.first { item in
            item.isEnabled && item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedCommand
        }

        let isRecognizedCommand = isTerminalCommand || matchedBuiltInEditor != nil || matchedQuickLaunchItem != nil
        if !isRecognizedCommand {
            return resolveAsNavigationURL(raw, currentURL: currentURL, isLocalLocation: localAvailable)
        }

        // Disambiguation: when no explicit target argument is provided and a child directory
        // with the exact same name exists in the current local folder, navigate to that directory.
        if argumentPart == nil, localAvailable, let baseURL = currentURL {
            let candidateChild = baseURL.appendingPathComponent(raw).standardizedFileURL
            let childCheck = probeExists(candidateChild)
            if childCheck.exists && childCheck.isDirectory {
                return .navigate(candidateChild)
            }
        }

        guard localAvailable, let baseURL = currentURL else {
            return .error(
                message: GotooL10n.text(
                    "pathbar.command.localOnly",
                    defaultValue: "Path-bar commands can only run in a local folder"
                )
            )
        }

        let targetURL = resolveTargetURL(argument: argumentPart, relativeTo: baseURL)
        let targetCheck = probeExists(targetURL)

        if isTerminalCommand {
            guard targetCheck.exists && targetCheck.isDirectory else {
                return .error(
                    message: String(
                        format: GotooL10n.text(
                            "pathbar.command.directoryNotFound",
                            defaultValue: "Folder not found: %@"
                        ),
                        argumentPart ?? targetURL.path
                    )
                )
            }
            return .openTerminal(targetDirectory: targetURL)
        }

        if let editorSpec = matchedBuiltInEditor {
            guard targetCheck.exists else {
                return .error(
                    message: String(
                        format: GotooL10n.text(
                            "pathbar.command.targetNotFound",
                            defaultValue: "Path not found: %@"
                        ),
                        argumentPart ?? targetURL.path
                    )
                )
            }

            let editors = installedEditors ?? QuickLaunchService.detectInstalledEditors(including: customEditorPath)
            guard let matched = matchInstalledEditor(spec: editorSpec, installedEditors: editors) else {
                return .error(
                    message: String(
                        format: GotooL10n.text(
                            "pathbar.command.editorNotInstalled",
                            defaultValue: "%@ is not installed"
                        ),
                        editorSpec.displayName
                    )
                )
            }
            return .openEditor(
                command: editorSpec.command,
                editorName: matched.name,
                appPath: matched.path,
                targetURL: targetURL
            )
        }

        if let quickItem = matchedQuickLaunchItem {
            guard targetCheck.exists && targetCheck.isDirectory else {
                return .error(
                    message: String(
                        format: GotooL10n.text(
                            "pathbar.command.directoryNotFound",
                            defaultValue: "Folder not found: %@"
                        ),
                        argumentPart ?? targetURL.path
                    )
                )
            }
            return .launchQuickLaunchItem(item: quickItem, targetDirectory: targetURL)
        }

        return resolveAsNavigationURL(raw, currentURL: currentURL, isLocalLocation: localAvailable)
    }

    /// Returns `true` if `token` is a recognized built-in command or enabled `QuickLaunchItem` name.
    public static func isRecognizedCommandName(
        _ token: String,
        quickLaunchItems: [QuickLaunchItem] = []
    ) -> Bool {
        let lower = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower == "terminal" { return true }
        if builtInEditors.contains(where: { $0.command == lower }) { return true }
        return quickLaunchItems.contains { item in
            item.isEnabled && item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower
        }
    }

    /// Ranks built-in commands (`terminal`, `code`, `cursor`, `zed`, `xed`, `subl`) and enabled
    /// `QuickLaunchItem` entries against the current inline path-bar input.
    ///
    /// Returns an empty list for non-local locations, explicit path expressions, or inputs containing
    /// path separators or whitespace.
    public static func suggestCommands(
        matching rawInput: String,
        isLocalLocation: Bool = true,
        installedEditors: [(name: String, path: String)]? = nil,
        customEditorPath: String? = nil,
        quickLaunchItems: [QuickLaunchItem] = [],
        limit: Int = 6
    ) -> [PathBarCommandSuggestion] {
        guard isLocalLocation else { return [] }
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            !isExplicitPathExpression(trimmed),
            !trimmed.contains("/"),
            !trimmed.contains(where: \.isWhitespace)
        else {
            return []
        }

        let commandBadge = GotooL10n.text("pathBar.suggestion.commandBadge", defaultValue: "Command")
        let terminalDisplayName = GotooL10n.text("pathBar.suggestion.terminalName", defaultValue: "Terminal")
        let terminalSubtitle = GotooL10n.text(
            "pathBar.suggestion.openTerminalSubtitle",
            defaultValue: "Open terminal in current folder"
        )
        let openInAppFormat = GotooL10n.text(
            "pathBar.suggestion.openInAppFormat",
            defaultValue: "Open current folder in %@"
        )

        var suggestions: [PathBarCommandSuggestion] = []
        var seenCommands: Set<String> = []

        if let terminalScore = bestCommandScore(query: trimmed, command: "terminal", displayName: terminalDisplayName) {
            seenCommands.insert("terminal")
            suggestions.append(
                PathBarCommandSuggestion(
                    id: "cmd:terminal",
                    command: "terminal",
                    displayName: terminalDisplayName,
                    subtitle: terminalSubtitle,
                    symbolName: "terminal",
                    badge: commandBadge,
                    score: terminalScore,
                    kind: .terminal
                )
            )
        }

        let editors = installedEditors ?? QuickLaunchService.detectInstalledEditors(including: customEditorPath)
        for spec in builtInEditors {
            guard let matched = matchInstalledEditor(spec: spec, installedEditors: editors) else { continue }
            guard let score = bestCommandScore(query: trimmed, command: spec.command, displayName: matched.name) else {
                continue
            }
            seenCommands.insert(spec.command.lowercased())
            suggestions.append(
                PathBarCommandSuggestion(
                    id: "cmd:editor:\(spec.command)",
                    command: spec.command,
                    displayName: matched.name,
                    subtitle: String(format: openInAppFormat, matched.name),
                    symbolName: "chevron.left.forwardslash.chevron.right",
                    badge: commandBadge,
                    score: score,
                    kind: .builtInEditor(appPath: matched.path)
                )
            )
        }

        for item in quickLaunchItems where item.isEnabled {
            let trimmedName = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }
            let lowerName = trimmedName.lowercased()
            guard !seenCommands.contains(lowerName) else { continue }
            guard let score = PathCompletionEngine.rankScore(query: trimmed, candidateName: trimmedName) else {
                continue
            }
            seenCommands.insert(lowerName)
            let symbol = item.symbolName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "bolt.fill" : item.symbolName
            suggestions.append(
                PathBarCommandSuggestion(
                    id: "cmd:quick:\(item.id.uuidString)",
                    command: trimmedName,
                    displayName: trimmedName,
                    subtitle: String(format: openInAppFormat, trimmedName),
                    symbolName: symbol,
                    badge: commandBadge,
                    score: score,
                    kind: .quickLaunch(item)
                )
            )
        }

        suggestions.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.command.localizedStandardCompare(rhs.command) == .orderedAscending
        }

        return Array(suggestions.prefix(max(1, limit)))
    }

    private static func bestCommandScore(query: String, command: String, displayName: String) -> Int? {
        let cmdScore = PathCompletionEngine.rankScore(query: query, candidateName: command)
        let nameScore = PathCompletionEngine.rankScore(query: query, candidateName: displayName)
        switch (cmdScore, nameScore) {
        case (let c?, let n?):
            return max(c + 20, n)
        case (let c?, nil):
            return c + 20
        case (nil, let n?):
            return n
        case (nil, nil):
            return nil
        }
    }

    /// Completes a relative child directory after a recognized command prefix (for example `zed Sou` -> `zed Sources/`).
    public static func completeCommandArgument(
        in input: String,
        baseURL: URL?,
        quickLaunchItems: [QuickLaunchItem] = []
    ) -> String? {
        guard let baseURL, baseURL.isFileURL else { return nil }
        let leadingTrimmed = input.drop(while: { $0.isWhitespace })
        guard let firstSpace = leadingTrimmed.firstIndex(where: { $0.isWhitespace }) else {
            return nil
        }

        let commandToken = String(leadingTrimmed[..<firstSpace])
        guard isRecognizedCommandName(commandToken, quickLaunchItems: quickLaunchItems) else {
            return nil
        }

        let argSubstring = leadingTrimmed[firstSpace...].drop(while: { $0.isWhitespace })
        let rawArg = String(argSubstring)

        // If the user typed an absolute or home-relative argument, complete directly without MainActor hop.
        if rawArg.hasPrefix("/") || rawArg.hasPrefix("~") {
            guard
                let completedPath = completeAbsoluteOrHomePathPrefix(
                    rawArg,
                    includeHiddenFiles: false,
                    allowDotPrefixedHiddenFiles: false
                )
            else { return nil }
            return "\(commandToken) \(completedPath)"
        }

        let fm = FileManager.default
        let searchDir: URL
        let prefix: String
        let relativeParent: String

        if rawArg.isEmpty {
            searchDir = baseURL.standardizedFileURL
            prefix = ""
            relativeParent = ""
        } else if rawArg.hasSuffix("/") {
            searchDir = baseURL.appendingPathComponent(rawArg).standardizedFileURL
            prefix = ""
            relativeParent = rawArg
        } else {
            let nsArg = rawArg as NSString
            let parent = nsArg.deletingLastPathComponent
            let last = nsArg.lastPathComponent
            if parent.isEmpty || parent == "." {
                searchDir = baseURL.standardizedFileURL
                relativeParent = ""
            } else {
                searchDir = baseURL.appendingPathComponent(parent).standardizedFileURL
                relativeParent = parent.hasSuffix("/") ? parent : parent + "/"
            }
            prefix = last
        }

        let candidates =
            (try? fm.contentsOfDirectory(
                at: searchDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ))?.filter { url in
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { return false }
                if prefix.isEmpty { return true }
                return url.lastPathComponent.lowercased().hasPrefix(prefix.lowercased())
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []

        guard !candidates.isEmpty else { return nil }
        let names = candidates.map(\.lastPathComponent)
        let common = longestCommonPrefix(names)
        guard !common.isEmpty else { return nil }

        var completedArg = relativeParent + common
        if candidates.count == 1 && !completedArg.hasSuffix("/") {
            completedArg += "/"
        }
        return "\(commandToken) \(completedArg)"
    }

    // MARK: - Helpers

    private static func isExplicitPathExpression(_ raw: String) -> Bool {
        raw.hasPrefix("/")
            || raw.hasPrefix("~")
            || raw == "."
            || raw == ".."
            || raw.hasPrefix("./")
            || raw.hasPrefix("../")
    }

    private static func splitCommandAndArgument(_ raw: String) -> (command: String, argument: String?) {
        guard let spaceIdx = raw.firstIndex(where: { $0.isWhitespace }) else {
            return (raw, nil)
        }
        let cmd = String(raw[..<spaceIdx])
        let arg = raw[spaceIdx...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (cmd, arg.isEmpty ? nil : unquoteArgument(arg))
    }

    private static func unquoteArgument(_ raw: String) -> String {
        guard raw.count >= 2 else { return raw }
        if (raw.first == "\"" && raw.last == "\"") || (raw.first == "'" && raw.last == "'") {
            return String(raw.dropFirst().dropLast())
        }
        return raw
    }

    private static func resolveTargetURL(argument: String?, relativeTo baseURL: URL) -> URL {
        guard let argument, !argument.isEmpty, argument != "." else {
            return baseURL.standardizedFileURL
        }
        let expanded = (argument as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return baseURL.appendingPathComponent(expanded).standardizedFileURL
    }

    private static func resolveAsNavigationURL(
        _ raw: String,
        currentURL: URL?,
        isLocalLocation: Bool
    ) -> PathBarCommandRoute? {
        let expanded = (raw as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return nil }
        let targetURL: URL
        if expanded.hasPrefix("/") {
            targetURL = URL(fileURLWithPath: expanded).standardizedFileURL
        } else if isLocalLocation, let baseURL = currentURL {
            targetURL = baseURL.appendingPathComponent(expanded).standardizedFileURL
        } else {
            targetURL = URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return .navigate(targetURL)
    }

    private static func matchInstalledEditor(
        spec: BuiltInEditorSpec,
        installedEditors: [(name: String, path: String)]
    ) -> (name: String, path: String)? {
        for editor in installedEditors {
            let bundleFileName = URL(fileURLWithPath: editor.path).lastPathComponent.lowercased()
            if spec.appBundleNames.contains(bundleFileName) {
                return editor
            }
            if editor.name.lowercased() == spec.displayName.lowercased() {
                return editor
            }
        }
        return nil
    }

    internal static func completeAbsoluteOrHomePathPrefix(
        _ input: String,
        includeHiddenFiles: Bool = false,
        allowDotPrefixedHiddenFiles: Bool = false
    ) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let hadTilde = trimmed.hasPrefix("~")
        let hadTrailingSlash = trimmed.hasSuffix("/")
        let expanded = (trimmed as NSString).expandingTildeInPath
        let fm = FileManager.default

        let searchDir: URL
        let prefix: String
        if hadTrailingSlash || expanded.hasSuffix("/") {
            searchDir = URL(fileURLWithPath: expanded)
            prefix = ""
        } else {
            let url = URL(fileURLWithPath: expanded)
            searchDir = url.deletingLastPathComponent()
            prefix = url.lastPathComponent
        }

        let allowHidden = includeHiddenFiles || (allowDotPrefixedHiddenFiles && prefix.hasPrefix("."))
        let enumerationOptions: FileManager.DirectoryEnumerationOptions = allowHidden ? [] : [.skipsHiddenFiles]

        let candidates =
            (try? fm.contentsOfDirectory(
                at: searchDir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: enumerationOptions
            ))?.filter { url in
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                guard isDir else { return false }
                let name = url.lastPathComponent
                if !allowHidden && name.hasPrefix(".") { return false }
                if prefix.isEmpty { return true }
                return name.lowercased().hasPrefix(prefix.lowercased())
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []

        guard !candidates.isEmpty else { return nil }
        let matchedNames = candidates.map(\.lastPathComponent)
        let common = longestCommonPrefix(matchedNames)
        guard !common.isEmpty else { return nil }

        let targetURL = searchDir.appendingPathComponent(common)
        var outPath = targetURL.path
        if candidates.count == 1 && !outPath.hasSuffix("/") {
            outPath += "/"
        }
        if hadTilde {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            if outPath.hasPrefix(home) {
                outPath = "~" + String(outPath.dropFirst(home.count))
            }
        }
        return outPath
    }

    private static func longestCommonPrefix(_ strings: [String]) -> String {
        guard let first = strings.first else { return "" }
        var prefix = first
        for s in strings.dropFirst() {
            while !s.lowercased().hasPrefix(prefix.lowercased()) && !prefix.isEmpty {
                prefix.removeLast()
            }
        }
        return prefix
    }
}
