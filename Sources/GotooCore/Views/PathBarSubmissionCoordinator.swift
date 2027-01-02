import AppKit

/// Shared internal coordinator managing edited-path routing, asynchronous local destination
/// validation, missing-path recovery popovers, and missing-folder creation for path bar views.
@MainActor
final class PathBarSubmissionCoordinator {

    let recoveryPopoverPresenter = PathRecoveryPopoverPresenter()
    var homeDirectoryProvider: () -> URL = { FileManager.default.homeDirectoryForCurrentUser }
    var announcementService: AccessibilityAnnouncementService = .shared

    private var pathValidationTask: Task<Void, Never>?
    private var pathValidationToken: UInt64 = 0
    private(set) var isPresentingRecoveryPopover = false

    var isRecoveryPopoverActive: Bool {
        isPresentingRecoveryPopover || recoveryPopoverPresenter.isShown
    }

    func isLocalFileNavigationTarget(_ url: URL) -> Bool {
        url.isFileURL
            && CloudLocationURL.parse(url) == nil
            && RemoteLocationURL.parse(url) == nil
            && !ArchiveLocationURL.isArchiveURL(url)
            && HomeLocationURL.parse(url) == nil
            && AboutMacLocationURL.parse(url) == nil
    }

    static func dispatchRoute(
        _ route: PathBarCommandRoute,
        onCommandRoute: ((PathBarCommandRoute) -> Void)?,
        onNavigate: ((URL) -> Void)?
    ) {
        if let onCommandRoute {
            onCommandRoute(route)
        } else if case .navigate(let targetURL) = route {
            onNavigate?(targetURL)
        }
    }

    func cancelPendingValidation() {
        pathValidationToken &+= 1
        pathValidationTask?.cancel()
        pathValidationTask = nil
        recoveryPopoverPresenter.close(restoreFocus: false)
    }

    func tearDown() {
        cancelPendingValidation()
    }

    func submit(
        rawInput: String,
        currentURL: URL?,
        activeServerID: UUID?,
        isLocalLocation: Bool,
        anchorView: NSView,
        preferredEdge: NSRectEdge,
        customEditorPath: String? = nil,
        quickLaunchItems: [QuickLaunchItem]? = nil,
        showHiddenFiles: Bool? = nil,
        onEndEditing: @escaping @MainActor () -> Void,
        onUpdateInputText: @escaping @MainActor (String) -> Void,
        onDispatchRoute: @escaping @MainActor (PathBarCommandRoute) -> Void
    ) {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelPendingValidation()
        guard !raw.isEmpty else {
            onEndEditing()
            return
        }

        let settings = AppState.shared.settings
        let resolvedCustomEditorPath = customEditorPath ?? settings.customEditorApp
        let resolvedQuickLaunchItems = quickLaunchItems ?? settings.quickLaunchItems
        let resolvedShowHiddenFiles = showHiddenFiles ?? settings.showHiddenFiles

        guard
            let route = PathBarCommandRouter.resolve(
                rawInput: raw,
                currentURL: currentURL,
                activeServerID: activeServerID,
                isLocalLocation: isLocalLocation,
                customEditorPath: resolvedCustomEditorPath,
                quickLaunchItems: resolvedQuickLaunchItems
            )
        else {
            onEndEditing()
            return
        }

        if case .navigate(let targetURL) = route, isLocalFileNavigationTarget(targetURL) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: targetURL.path, isDirectory: &isDir) {
                onEndEditing()
                onDispatchRoute(route)
                return
            }

            pathValidationToken &+= 1
            let token = pathValidationToken
            let baseDir = currentURL
            let homeDir = homeDirectoryProvider()
            let rawHadTilde = raw == "~" || raw.hasPrefix("~/")

            pathValidationTask = Task { @MainActor [weak self, weak anchorView] in
                let validation = await PathCompletionEngine.validateLocalDestination(
                    for: raw,
                    baseDirectory: baseDir,
                    homeDirectory: homeDir,
                    showHiddenFiles: resolvedShowHiddenFiles
                )
                guard !Task.isCancelled, let self, self.pathValidationToken == token else { return }
                switch validation {
                case .validDirectory(let validURL):
                    onEndEditing()
                    onDispatchRoute(.navigate(validURL))
                case .notADirectory(let fileURL):
                    onEndEditing()
                    onDispatchRoute(.navigate(fileURL))
                case .notFound(let displayPath, let diagnosis):
                    guard let diagnosis else {
                        onEndEditing()
                        onDispatchRoute(route)
                        return
                    }
                    guard let anchorView else { return }
                    self.presentRecoveryPopover(
                        diagnosis: diagnosis,
                        displayPath: displayPath,
                        homeDirectory: homeDir,
                        preferTilde: rawHadTilde,
                        anchorView: anchorView,
                        preferredEdge: preferredEdge,
                        currentURL: currentURL,
                        activeServerID: activeServerID,
                        isLocalLocation: isLocalLocation,
                        customEditorPath: customEditorPath,
                        quickLaunchItems: quickLaunchItems,
                        showHiddenFiles: showHiddenFiles,
                        onEndEditing: onEndEditing,
                        onUpdateInputText: onUpdateInputText,
                        onDispatchRoute: onDispatchRoute
                    )
                }
            }
            return
        }

        onEndEditing()
        onDispatchRoute(route)
    }

    static func recoveryAnnouncementMessage(
        for diagnosis: PathCompletionEngine.MissingSegmentDiagnosis,
        homeDirectory: URL,
        preferTilde: Bool = true
    ) -> String {
        let formattedParent = PathCompletionEngine.formatPath(
            diagnosis.existingParentURL,
            homeDirectory: homeDirectory,
            preferTilde: preferTilde,
            appendTrailingSlash: false
        )
        let suggestedName = PathRecoveryPopoverController.suggestedDisplayLabel(for: diagnosis)

        if let suggestedName, diagnosis.canCreateFolder {
            return String(
                format: GotooL10n.text(
                    "pathRecovery.announcement.missingWithSuggestionAndCreate",
                    defaultValue: "“%@” not found in %@. Did you mean %@? Or create this folder."
                ),
                diagnosis.missingSegment,
                formattedParent,
                suggestedName
            )
        }
        if let suggestedName {
            return String(
                format: GotooL10n.text(
                    "pathRecovery.announcement.missingWithSuggestion",
                    defaultValue: "“%@” not found in %@. Did you mean %@?"
                ),
                diagnosis.missingSegment,
                formattedParent,
                suggestedName
            )
        }
        if diagnosis.canCreateFolder {
            return String(
                format: GotooL10n.text(
                    "pathRecovery.announcement.missingWithCreate",
                    defaultValue: "“%@” not found in %@. Create this folder is available."
                ),
                diagnosis.missingSegment,
                formattedParent
            )
        }
        return String(
            format: GotooL10n.text(
                "pathRecovery.announcement.missingUnavailable",
                defaultValue: "“%@” not found in %@. Cannot create folder in this location."
            ),
            diagnosis.missingSegment,
            formattedParent
        )
    }

    private func presentRecoveryPopover(
        diagnosis: PathCompletionEngine.MissingSegmentDiagnosis,
        displayPath: String,
        homeDirectory: URL,
        preferTilde: Bool,
        anchorView: NSView,
        preferredEdge: NSRectEdge,
        currentURL: URL?,
        activeServerID: UUID?,
        isLocalLocation: Bool,
        customEditorPath: String?,
        quickLaunchItems: [QuickLaunchItem]?,
        showHiddenFiles: Bool?,
        onEndEditing: @escaping @MainActor () -> Void,
        onUpdateInputText: @escaping @MainActor (String) -> Void,
        onDispatchRoute: @escaping @MainActor (PathBarCommandRoute) -> Void
    ) {
        isPresentingRecoveryPopover = true
        defer { isPresentingRecoveryPopover = false }
        recoveryPopoverPresenter.present(
            diagnosis: diagnosis,
            displayPath: displayPath,
            homeDirectory: homeDirectory,
            relativeTo: anchorView,
            preferredEdge: preferredEdge,
            onSelectSuggestion: { [weak self, weak anchorView] suggestedURL in
                guard let self, let anchorView else { return }
                let formatted = PathCompletionEngine.formatPath(
                    suggestedURL,
                    homeDirectory: homeDirectory,
                    preferTilde: preferTilde,
                    appendTrailingSlash: false
                )
                onUpdateInputText(formatted)
                self.submit(
                    rawInput: suggestedURL.path,
                    currentURL: currentURL,
                    activeServerID: activeServerID,
                    isLocalLocation: isLocalLocation,
                    anchorView: anchorView,
                    preferredEdge: preferredEdge,
                    customEditorPath: customEditorPath,
                    quickLaunchItems: quickLaunchItems,
                    showHiddenFiles: showHiddenFiles,
                    onEndEditing: onEndEditing,
                    onUpdateInputText: onUpdateInputText,
                    onDispatchRoute: onDispatchRoute
                )
            },
            onCreateFolder: { [weak self] targetURL in
                self?.createMissingFolderAndNavigate(
                    to: targetURL,
                    onEndEditing: onEndEditing,
                    onDispatchRoute: onDispatchRoute
                )
            }
        )
        let announcement = Self.recoveryAnnouncementMessage(
            for: diagnosis,
            homeDirectory: homeDirectory,
            preferTilde: true
        )
        announcementService.announce(
            announcement,
            priority: .high,
            channel: .status,
            element: anchorView.window ?? anchorView
        )
    }

    private func createMissingFolderAndNavigate(
        to targetURL: URL,
        onEndEditing: @escaping @MainActor () -> Void,
        onDispatchRoute: @escaping @MainActor (PathBarCommandRoute) -> Void
    ) {
        pathValidationToken &+= 1
        let token = pathValidationToken
        pathValidationTask?.cancel()
        pathValidationTask = Task { @MainActor [weak self] in
            do {
                let createdURL = try await PathCompletionEngine.createMissingDirectory(at: targetURL)
                guard !Task.isCancelled, let self, self.pathValidationToken == token else { return }
                onEndEditing()
                onDispatchRoute(.navigate(createdURL))
            } catch {
                guard !Task.isCancelled, let self, self.pathValidationToken == token else { return }
                let msg = String(
                    format: GotooL10n.text(
                        "pathRecovery.error.createFailedFormat",
                        defaultValue: "Could not create folder: %@"
                    ),
                    error.localizedDescription
                )
                onDispatchRoute(.error(message: msg))
            }
        }
    }

    func waitForPendingValidationForTesting() async {
        await pathValidationTask?.value
    }
}
