import AppKit

/// Shared search state synced across compact search popover hosts (`SidebarView` and `StatusBarView`).
@MainActor
internal struct CompactSearchState {
    var query: String = ""
    var scope: SearchScope = .currentFolder
    var isSearching: Bool = false
    var matchContent: Bool = false
    var hasActiveSmartFolder: Bool = false
    var searchBackend: PaneSearchBackend = .local
    var activeProjectHubName: String? = nil

    var hasActiveSearch: Bool {
        hasActiveSearch(effectiveQuery: query)
    }

    func hasActiveSearch(effectiveQuery: String) -> Bool {
        !effectiveQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || isSearching
            || matchContent
            || hasActiveSmartFolder
    }

    mutating func sync(
        query: String,
        scope: SearchScope,
        isSearching: Bool,
        matchContent: Bool,
        hasActiveSmartFolder: Bool,
        searchBackend: PaneSearchBackend,
        activeProjectHubName: String? = nil
    ) {
        self.query = query
        self.scope = searchBackend.normalizedScope(scope)
        self.isSearching = isSearching
        self.matchContent = searchBackend.allowsMatchContent ? matchContent : false
        self.hasActiveSmartFolder = hasActiveSmartFolder
        self.searchBackend = searchBackend
        let trimmedHubName = activeProjectHubName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.activeProjectHubName = (trimmedHubName?.isEmpty == false) ? trimmedHubName : nil
    }

    mutating func setQueryText(_ text: String, scope: SearchScope? = nil) {
        self.query = text
        if let scope {
            self.scope = searchBackend.normalizedScope(scope)
        }
    }

    mutating func clearForExit() {
        query = ""
        isSearching = false
        matchContent = false
        hasActiveSmartFolder = false
    }
}

/// Shared host managing compact search state, popover lifecycle, callback wiring, and theme/typography sync.
@MainActor
internal final class CompactSearchPopoverHost {

    struct Configuration {
        let placement: () -> CompactSearchPopoverController.Placement
        let shouldForwardFocus: () -> Bool
        let prepareQueryForPresentation: (() -> String)?
        let onApplyQueryText: (String, SearchScope) -> Void
        let onSearch: (String, SearchScope) -> Void
        let onExitSearch: () -> Void
        let onScopeChanged: (SearchScope) -> Void
        let onMatchContentChanged: (Bool) -> Void
        let onFocusChanged: (Bool) -> Void
        let onRefreshUI: () -> Void

        init(
            placement: @escaping () -> CompactSearchPopoverController.Placement,
            shouldForwardFocus: @escaping () -> Bool,
            prepareQueryForPresentation: (() -> String)? = nil,
            onApplyQueryText: @escaping (String, SearchScope) -> Void,
            onSearch: @escaping (String, SearchScope) -> Void,
            onExitSearch: @escaping () -> Void,
            onScopeChanged: @escaping (SearchScope) -> Void,
            onMatchContentChanged: @escaping (Bool) -> Void,
            onFocusChanged: @escaping (Bool) -> Void,
            onRefreshUI: @escaping () -> Void
        ) {
            self.placement = placement
            self.shouldForwardFocus = shouldForwardFocus
            self.prepareQueryForPresentation = prepareQueryForPresentation
            self.onApplyQueryText = onApplyQueryText
            self.onSearch = onSearch
            self.onExitSearch = onExitSearch
            self.onScopeChanged = onScopeChanged
            self.onMatchContentChanged = onMatchContentChanged
            self.onFocusChanged = onFocusChanged
            self.onRefreshUI = onRefreshUI
        }
    }

    private let configuration: Configuration

    private(set) var popover: CompactSearchPopoverController?
    var state = CompactSearchState()
    var typographyTier: TypographyTier = .standard {
        didSet {
            popover?.setTypographyTier(typographyTier)
        }
    }
    var searchDebounceInterval: TimeInterval = AppState.isRunningUnitTests ? 0 : 0.25 {
        didSet {
            popover?.searchDebounceInterval = searchDebounceInterval
        }
    }

    var isShown: Bool { popover?.isShown == true }
    var recentlyDismissed: Bool { popover?.recentlyDismissed == true }
    var hasActiveSearch: Bool { state.hasActiveSearch }

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    @discardableResult
    func ensurePopover() -> CompactSearchPopoverController {
        if let existing = popover {
            return existing
        }
        let pop = CompactSearchPopoverController()
        pop.setTypographyTier(typographyTier)
        pop.searchDebounceInterval = searchDebounceInterval
        pop.onQueryChanged = { [weak self] query, scope in
            guard let self else { return }
            self.configuration.onApplyQueryText(query, scope)
            self.configuration.onSearch(query, scope)
        }
        pop.onSubmitSearch = { [weak self] query, scope in
            guard let self else { return }
            self.configuration.onApplyQueryText(query, scope)
            self.configuration.onSearch(query, scope)
        }
        pop.onExitSearch = { [weak self] in
            self?.configuration.onExitSearch()
        }
        pop.onScopeChanged = { [weak self] scope in
            guard let self else { return }
            self.state.scope = scope
            self.configuration.onScopeChanged(scope)
        }
        pop.onMatchContentChanged = { [weak self] matchContent in
            guard let self else { return }
            self.state.matchContent = matchContent
            self.configuration.onMatchContentChanged(matchContent)
        }
        pop.onFocusChanged = { [weak self] focused in
            guard let self, self.configuration.shouldForwardFocus() else { return }
            self.configuration.onFocusChanged(focused)
        }
        pop.onPopoverClosed = { [weak self] in
            self?.configuration.onRefreshUI()
        }
        popover = pop
        return pop
    }

    func handleTriggerClick(from anchorView: NSView) {
        if popover?.isShown == true {
            popover?.closePopover(reason: .userKeyboard)
            return
        }
        if popover?.recentlyDismissed == true {
            return
        }
        present(from: anchorView)
    }

    func present(from anchorView: NSView) {
        let pop = ensurePopover()
        pop.setTypographyTier(typographyTier)
        pop.searchDebounceInterval = searchDebounceInterval
        let query = configuration.prepareQueryForPresentation?() ?? state.query
        pop.present(
            from: anchorView,
            placement: configuration.placement(),
            query: query,
            scope: state.scope,
            matchContent: state.matchContent,
            searchBackend: state.searchBackend,
            activeProjectHubName: state.activeProjectHubName
        )
        configuration.onRefreshUI()
    }

    func syncSearchState(
        query: String,
        scope: SearchScope,
        isSearching: Bool,
        matchContent: Bool,
        hasActiveSmartFolder: Bool,
        searchBackend: PaneSearchBackend,
        activeProjectHubName: String? = nil
    ) {
        state.sync(
            query: query,
            scope: scope,
            isSearching: isSearching,
            matchContent: matchContent,
            hasActiveSmartFolder: hasActiveSmartFolder,
            searchBackend: searchBackend,
            activeProjectHubName: activeProjectHubName
        )
        if popover?.isShown == true {
            popover?.updateState(
                query: query,
                scope: state.scope,
                matchContent: state.matchContent,
                searchBackend: searchBackend,
                activeProjectHubName: state.activeProjectHubName
            )
        }
    }

    func setSearchQueryText(_ text: String, scope: SearchScope? = nil) {
        state.setQueryText(text, scope: scope)
        if popover?.isShown == true {
            popover?.updateState(
                query: text,
                scope: state.scope,
                matchContent: state.matchContent,
                searchBackend: state.searchBackend,
                activeProjectHubName: state.activeProjectHubName
            )
        }
    }

    func clearForExit() {
        state.clearForExit()
        dismissIfShown(reason: .userKeyboard)
    }

    func setTypographyTier(_ tier: TypographyTier) {
        typographyTier = tier
    }

    func applyThemeAndRefreshFonts() {
        if let pop = popover {
            pop.applyTheme()
            if let popView = pop.viewIfLoaded {
                DesignTokens.refreshFonts(in: popView)
            }
        }
    }

    func dismissIfShown(reason: FloatingPopoverPanelHost.DismissReason = .hostWindowEvent) {
        if popover?.isShown == true {
            popover?.closePopover(reason: reason)
        }
    }

    func closePopover(reason: FloatingPopoverPanelHost.DismissReason = .hostWindowEvent) {
        popover?.closePopover(reason: reason)
    }

    func handleViewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            popover?.closePopover()
        }
    }

    func handleViewDidHide() {
        popover?.closePopover()
    }
}
