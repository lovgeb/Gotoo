import AppKit

/// Shared internal coordinator managing debounced live folder & command suggestions,
/// cooperative cancellation, keyboard selection, and popover presentation for
/// `PathBarView` and `StatusBarPathView`.
@MainActor
final class PathBarSuggestionCoordinator {

    let popoverPresenter = PathBarSuggestionPopoverPresenter()

    var debounceInterval: Duration = .milliseconds(45)
    var maxSuggestions = 10
    var homeDirectoryProvider: () -> URL = { FileManager.default.homeDirectoryForCurrentUser }
    var installedEditorsProvider: ((String?) -> [(name: String, path: String)])?
    var quickLaunchItemsProvider: () -> [QuickLaunchItem] = { AppState.shared.settings.quickLaunchItems }
    var customEditorPathProvider: () -> String? = { AppState.shared.settings.customEditorApp }
    var showHiddenFilesProvider: () -> Bool = { AppState.shared.settings.showHiddenFiles }

    private var refreshTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var cachedInstalledEditors: (customPath: String?, editors: [(name: String, path: String)])?
    private var hasExplicitSelection = false

    private(set) var suggestions: [PathBarSuggestionItem] = []
    private(set) var selectedIndex: Int = 0
    private(set) var isPresentingPopover = false

    var isShowingPopover: Bool {
        popoverPresenter.isShown && !suggestions.isEmpty
    }

    var selectedSuggestion: PathBarSuggestionItem? {
        guard isShowingPopover, selectedIndex >= 0, selectedIndex < suggestions.count else {
            return nil
        }
        return suggestions[selectedIndex]
    }

    func scheduleRefresh(
        rawInput: String,
        currentURL: URL?,
        isLocalLocation: Bool,
        anchorView: NSView,
        preferredEdge: NSRectEdge,
        onSelectItem: @escaping @MainActor (PathBarSuggestionItem) -> Void
    ) {
        generation &+= 1
        let token = generation
        refreshTask?.cancel()
        refreshTask = nil

        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            dismiss()
            return
        }

        // For non-local locations (cloud, remote, archive), only suggest local folders when
        // the user explicitly types an absolute or home-relative path. Never suggest commands.
        let isExplicitLocalPath = trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/")
        guard isLocalLocation || isExplicitLocalPath else {
            dismiss()
            return
        }

        let delay = debounceInterval
        let homeDir = homeDirectoryProvider()
        let quickItems = quickLaunchItemsProvider()
        let customEditorPath = customEditorPathProvider()
        let showHidden = showHiddenFilesProvider()
        let maxCount = max(1, maxSuggestions)
        let localBaseURL: URL? = isLocalLocation ? currentURL : nil

        refreshTask = Task { @MainActor [weak self, weak anchorView] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, self.generation == token else { return }

            let computed = await self.computeSuggestions(
                trimmedInput: trimmed,
                baseURL: localBaseURL,
                isLocalLocation: isLocalLocation,
                homeDirectory: homeDir,
                quickLaunchItems: quickItems,
                customEditorPath: customEditorPath,
                showHiddenFiles: showHidden,
                limit: maxCount
            )
            guard !Task.isCancelled, self.generation == token else { return }

            self.suggestions = computed
            self.selectedIndex = 0
            self.hasExplicitSelection = false

            guard !computed.isEmpty, let anchorView else {
                self.popoverPresenter.close()
                return
            }

            self.isPresentingPopover = true
            defer { self.isPresentingPopover = false }
            self.popoverPresenter.presentOrUpdate(
                items: computed,
                selectedIndex: 0,
                relativeTo: anchorView,
                preferredEdge: preferredEdge,
                onSelectItem: onSelectItem
            )
        }
    }

    @discardableResult
    func moveSelection(delta: Int) -> Bool {
        guard isShowingPopover, !suggestions.isEmpty else { return false }
        let count = suggestions.count
        selectedIndex = (selectedIndex + delta % count + count) % count
        hasExplicitSelection = true
        popoverPresenter.activeController?.setSelectedIndex(selectedIndex)
        return true
    }

    func tabCompletionText(for currentInput: String) -> String? {
        guard isShowingPopover, !suggestions.isEmpty else { return nil }
        if hasExplicitSelection || suggestions.count == 1 {
            return suggestions[selectedIndex].completionText
        }

        let directoryCompletions = suggestions.compactMap { item -> String? in
            switch item.kind {
            case .directory, .commandArgument:
                return item.completionText
            case .command:
                return nil
            }
        }
        if directoryCompletions.count == suggestions.count, directoryCompletions.count > 1 {
            let common = Self.longestCommonPrefix(directoryCompletions)
            if common.count > currentInput.count {
                return common
            }
        }

        return suggestions[selectedIndex].completionText
    }

    static func resolveRoute(
        for item: PathBarSuggestionItem,
        currentURL: URL?,
        isLocalLocation: Bool
    ) -> PathBarCommandRoute? {
        switch item.kind {
        case .directory(let url):
            return .navigate(url)
        case .command(let cmd):
            guard isLocalLocation, let baseURL = currentURL?.standardizedFileURL else {
                return .error(
                    message: GotooL10n.text(
                        "pathbar.command.localOnly",
                        defaultValue: "Path-bar commands can only run in a local folder"
                    )
                )
            }
            switch cmd.kind {
            case .terminal:
                return .openTerminal(targetDirectory: baseURL)
            case .builtInEditor(let appPath):
                return .openEditor(
                    command: cmd.command,
                    editorName: cmd.displayName,
                    appPath: appPath,
                    targetURL: baseURL
                )
            case .quickLaunch(let quickItem):
                return .launchQuickLaunchItem(item: quickItem, targetDirectory: baseURL)
            }
        case .commandArgument(let command, let targetURL):
            guard isLocalLocation else {
                return .error(
                    message: GotooL10n.text(
                        "pathbar.command.localOnly",
                        defaultValue: "Path-bar commands can only run in a local folder"
                    )
                )
            }
            let settings = AppState.shared.settings
            return PathBarCommandRouter.resolve(
                rawInput: "\(command) \(targetURL.path)",
                currentURL: currentURL,
                isLocalLocation: true,
                customEditorPath: settings.customEditorApp,
                quickLaunchItems: settings.quickLaunchItems
            )
        }
    }

    func dismiss() {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        suggestions = []
        selectedIndex = 0
        hasExplicitSelection = false
        popoverPresenter.close()
    }

    func tearDown() {
        dismiss()
        cachedInstalledEditors = nil
    }

    func waitForPendingRefreshForTesting() async {
        await refreshTask?.value
    }

    // MARK: - Private Computation

    private func computeSuggestions(
        trimmedInput: String,
        baseURL: URL?,
        isLocalLocation: Bool,
        homeDirectory: URL,
        quickLaunchItems: [QuickLaunchItem],
        customEditorPath: String?,
        showHiddenFiles: Bool,
        limit: Int
    ) async -> [PathBarSuggestionItem] {
        // Check if input is "<recognizedCommand> <arg>" for command-argument directory suggestions.
        if isLocalLocation,
            let firstSpace = trimmedInput.firstIndex(where: { $0.isWhitespace })
        {
            let commandToken = String(trimmedInput[..<firstSpace])
            if PathBarCommandRouter.isRecognizedCommandName(commandToken, quickLaunchItems: quickLaunchItems) {
                let rawArg = String(trimmedInput[firstSpace...]).trimmingCharacters(in: .whitespaces)
                let dirResult = await PathCompletionEngine.completeDirectories(
                    input: rawArg,
                    baseDirectory: baseURL,
                    showHiddenFiles: showHiddenFiles,
                    homeDirectory: homeDirectory,
                    limit: limit
                )
                guard !Task.isCancelled else { return [] }
                return dirResult.candidates.compactMap { candidate -> PathBarSuggestionItem? in
                    guard case .localDirectory(let url) = candidate.destination else { return nil }
                    let argCompletion: String
                    if rawArg.hasPrefix("/") || rawArg.hasPrefix("~") {
                        argCompletion = candidate.completionPath
                    } else if let baseURL {
                        let basePath = baseURL.standardizedFileURL.path
                        let targetPath = url.standardizedFileURL.path
                        let prefix = basePath == "/" ? "/" : basePath + "/"
                        if targetPath.hasPrefix(prefix) {
                            let rel = String(targetPath.dropFirst(prefix.count))
                            argCompletion = rel.hasSuffix("/") ? rel : rel + "/"
                        } else {
                            argCompletion = candidate.completionPath
                        }
                    } else {
                        argCompletion = candidate.completionPath
                    }
                    return PathBarSuggestionItem(
                        id: "cmdarg:\(commandToken):\(url.path)",
                        title: candidate.title,
                        subtitle: candidate.subtitle,
                        completionText: "\(commandToken) \(argCompletion)",
                        symbolName: candidate.icon,
                        badge: candidate.badge,
                        score: candidate.score,
                        kind: .commandArgument(command: commandToken, targetURL: url)
                    )
                }
            }
            return []
        }

        // Compute command suggestions (if local & non-path token)
        var commandItems: [PathBarSuggestionItem] = []
        if isLocalLocation, !PathCompletionEngine.isPathInput(trimmedInput) {
            let editors = await loadInstalledEditors(customEditorPath: customEditorPath)
            guard !Task.isCancelled else { return [] }
            let cmdSuggestions = PathBarCommandRouter.suggestCommands(
                matching: trimmedInput,
                isLocalLocation: true,
                installedEditors: editors,
                customEditorPath: customEditorPath,
                quickLaunchItems: quickLaunchItems,
                limit: 6
            )
            commandItems = cmdSuggestions.map { cmd in
                PathBarSuggestionItem(
                    id: cmd.id,
                    title: cmd.command,
                    subtitle: cmd.subtitle,
                    completionText: cmd.completionText,
                    symbolName: cmd.symbolName,
                    badge: cmd.badge,
                    score: cmd.score,
                    kind: .command(cmd)
                )
            }
        }

        // Compute directory suggestions off @MainActor via PathCompletionEngine.completeDirectories
        let dirResult = await PathCompletionEngine.completeDirectories(
            input: trimmedInput,
            baseDirectory: baseURL,
            showHiddenFiles: showHiddenFiles,
            homeDirectory: homeDirectory,
            limit: limit
        )
        guard !Task.isCancelled else { return [] }

        let folderItems: [PathBarSuggestionItem] = dirResult.candidates.compactMap { candidate in
            guard case .localDirectory(let url) = candidate.destination else { return nil }
            return PathBarSuggestionItem(
                id: candidate.id,
                title: candidate.title,
                subtitle: candidate.subtitle,
                completionText: candidate.completionPath,
                symbolName: candidate.icon,
                badge: candidate.badge,
                score: candidate.score,
                kind: .directory(url)
            )
        }

        var merged = commandItems + folderItems
        merged.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        return Array(merged.prefix(limit))
    }

    private func loadInstalledEditors(customEditorPath: String?) async -> [(name: String, path: String)] {
        if let provider = installedEditorsProvider {
            return provider(customEditorPath)
        }
        if let cached = cachedInstalledEditors, cached.customPath == customEditorPath {
            return cached.editors
        }
        let detected = await BlockingIOExecutor.run(qos: .userInitiated) {
            QuickLaunchService.detectInstalledEditors(including: customEditorPath)
        }
        cachedInstalledEditors = (customPath: customEditorPath, editors: detected)
        return detected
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
