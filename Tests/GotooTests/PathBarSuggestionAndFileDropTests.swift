import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Path Bar Suggestions & File-Drop Reveal Tests")
@MainActor
struct PathBarSuggestionAndFileDropTests {

    private final class MockDraggingInfo: NSObject, NSDraggingInfo {
        private let ownedPasteboard: NSPasteboard
        private let operationMask: NSDragOperation
        private let location: NSPoint

        convenience init(urls: [URL], mask: NSDragOperation = [.copy, .move, .link], location: NSPoint = .zero) {
            self.init(objects: urls as [NSURL], mask: mask, location: location)
        }

        init(objects: [any NSPasteboardWriting], mask: NSDragOperation = [.copy, .move, .link], location: NSPoint = .zero) {
            let pb = NSPasteboard.withUniqueName()
            if !objects.isEmpty {
                pb.writeObjects(objects)
            }
            self.ownedPasteboard = pb
            self.operationMask = mask
            self.location = location
            super.init()
        }

        deinit {
            ownedPasteboard.releaseGlobally()
        }

        var draggingPasteboard: NSPasteboard { ownedPasteboard }
        var draggingSourceOperationMask: NSDragOperation { operationMask }
        var draggingLocation: NSPoint { location }

        var draggingDestinationWindow: NSWindow? { nil }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 0 }
        var draggingFormation: NSDraggingFormation {
            get { .default }
            set {}
        }
        var animatesToDestination: Bool {
            get { false }
            set {}
        }
        var numberOfValidItemsForDrop: Int {
            get { 1 }
            set {}
        }
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func enumerateDraggingItems(
            options enumOpts: NSDraggingItemEnumerationOptions,
            for view: NSView?,
            classes classArray: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any],
            using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
        func resetSpringLoading() {}
    }

    private func makeTempWorkspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-pathbar-suggestions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDummyTextView() -> NSTextView {
        NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
    }

    // MARK: - 1. Command Suggestion Ranking

    @Test("PathBarCommandRouter.suggestCommands ranks built-in commands and enabled QuickLaunchItems and ignores non-local or path inputs")
    func commandSuggestionRankingAndFiltering() {
        let installedEditors: [(name: String, path: String)] = [
            ("Visual Studio Code", "/Applications/Visual Studio Code.app"),
            ("Cursor", "/Applications/Cursor.app"),
            ("Zed", "/Applications/Zed.app"),
        ]
        let quickItems = [
            QuickLaunchItem(name: "Codex", kind: .application, target: "/Applications/Codex.app", isEnabled: true),
            QuickLaunchItem(name: "CodeRunner", kind: .application, target: "/Applications/CodeRunner.app", isEnabled: false),
            QuickLaunchItem(name: "code", kind: .application, target: "/Applications/CustomCode.app", isEnabled: true),
        ]

        let codeMatches = PathBarCommandRouter.suggestCommands(
            matching: "cod",
            isLocalLocation: true,
            installedEditors: installedEditors,
            quickLaunchItems: quickItems
        )
        #expect(codeMatches.map(\.command).contains("code"))
        #expect(codeMatches.map(\.command).contains("Codex"))
        #expect(!codeMatches.map(\.command).contains("CodeRunner"))
        #expect(codeMatches.filter { $0.command.lowercased() == "code" }.count == 1)
        #expect(codeMatches.first?.command == "code")

        let terminalMatches = PathBarCommandRouter.suggestCommands(
            matching: "ter",
            isLocalLocation: true,
            installedEditors: installedEditors,
            quickLaunchItems: quickItems
        )
        #expect(terminalMatches.first?.command == "terminal")
        #expect(terminalMatches.first?.kind == .terminal)

        // Uninstalled editor (subl / xed) should not appear
        let uninstalledMatches = PathBarCommandRouter.suggestCommands(
            matching: "subl",
            isLocalLocation: true,
            installedEditors: installedEditors,
            quickLaunchItems: []
        )
        #expect(uninstalledMatches.isEmpty)

        // Non-local locations must never return shell/app commands
        let nonLocalMatches = PathBarCommandRouter.suggestCommands(
            matching: "ter",
            isLocalLocation: false,
            installedEditors: installedEditors,
            quickLaunchItems: quickItems
        )
        #expect(nonLocalMatches.isEmpty)

        // Explicit path inputs and inputs with slashes/spaces return empty
        #expect(PathBarCommandRouter.suggestCommands(matching: "~/code", isLocalLocation: true, installedEditors: installedEditors).isEmpty)
        #expect(PathBarCommandRouter.suggestCommands(matching: "/usr", isLocalLocation: true, installedEditors: installedEditors).isEmpty)
        #expect(PathBarCommandRouter.suggestCommands(matching: "code .", isLocalLocation: true, installedEditors: installedEditors).isEmpty)
    }

    // MARK: - 2. Asynchronous Cancellation & Debouncing

    @Test("PathBarSuggestionCoordinator cancels stale debounced requests on rapid keystrokes")
    func suggestionCoordinatorCancelsStaleRequests() async throws {
        let root = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let alphaDir = root.appendingPathComponent("Alpha", isDirectory: true)
        let betaDir = root.appendingPathComponent("Beta", isDirectory: true)
        try FileManager.default.createDirectory(at: alphaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: betaDir, withIntermediateDirectories: true)

        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        let coordinator = PathBarSuggestionCoordinator()
        coordinator.debounceInterval = .milliseconds(30)
        coordinator.installedEditorsProvider = { _ in [] }
        coordinator.quickLaunchItemsProvider = { [] }

        coordinator.scheduleRefresh(
            rawInput: root.path + "/Al",
            currentURL: root,
            isLocalLocation: true,
            anchorView: anchor,
            preferredEdge: .minY,
            onSelectItem: { _ in }
        )
        coordinator.scheduleRefresh(
            rawInput: root.path + "/Be",
            currentURL: root,
            isLocalLocation: true,
            anchorView: anchor,
            preferredEdge: .minY,
            onSelectItem: { _ in }
        )

        await coordinator.waitForPendingRefreshForTesting()
        #expect(coordinator.isShowingPopover == true)
        #expect(coordinator.suggestions.count == 1)
        #expect(coordinator.suggestions.first?.title == "Beta")

        coordinator.dismiss()
        #expect(coordinator.isShowingPopover == false)
        #expect(coordinator.suggestions.isEmpty)
    }

    // MARK: - 3. Keyboard Navigation, Tab Completion, Click Selection & Recovery Handoff

    @Test("PathBarView shows live suggestions, navigates with arrows/Tab/Return/Escape, and hands off missing paths to recovery popover")
    func pathBarViewLiveSuggestionsAndRecoveryHandoff() async throws {
        let root = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let docsDir = root.appendingPathComponent("Documents", isDirectory: true)
        let downloadsDir = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 420, height: 28))
        pathBar.homeDirectoryProvider = { root }
        pathBar.suggestionDebounceIntervalForTesting = .zero
        pathBar.installedEditorsProviderForTesting = { _ in
            [("Visual Studio Code", "/Applications/Visual Studio Code.app")]
        }
        pathBar.quickLaunchItemsProviderForTesting = { [] }
        pathBar.setURL(root)

        var dispatchedRoutes: [PathBarCommandRoute] = []
        pathBar.onCommandRoute = { dispatchedRoutes.append($0) }

        let textView = makeDummyTextView()

        // Live folder suggestions + arrow selection + Return activation
        pathBar.beginEditing()
        pathBar.textFieldForTesting.stringValue = root.path + "/Do"
        pathBar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pathBar.textFieldForTesting))
        await pathBar.waitForPendingSuggestionsForTesting()

        let controller = try #require(pathBar.suggestionPopoverPresenterForTesting.activeController)
        #expect(controller.itemsForTesting.count == 2)
        #expect(controller.selectedIndexForTesting == 0)
        #expect(controller.footerHintTextForTesting.contains("Tab"))
        #expect(controller.footerHintTextForTesting.contains("Esc"))

        // Down arrow moves selection from index 0 -> 1
        #expect(pathBar.control(pathBar.textFieldForTesting, textView: textView, doCommandBy: #selector(NSResponder.moveDown(_:))) == true)
        #expect(controller.selectedIndexForTesting == 1)

        // Up arrow moves selection back 1 -> 0
        #expect(pathBar.control(pathBar.textFieldForTesting, textView: textView, doCommandBy: #selector(NSResponder.moveUp(_:))) == true)
        #expect(controller.selectedIndexForTesting == 0)

        // Tab completes highlighted item
        #expect(pathBar.control(pathBar.textFieldForTesting, textView: textView, doCommandBy: #selector(NSResponder.insertTab(_:))) == true)
        #expect(pathBar.textFieldForTesting.stringValue.hasSuffix("Documents/"))

        // Return activates highlighted item
        #expect(pathBar.control(pathBar.textFieldForTesting, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
        #expect(dispatchedRoutes.last == .navigate(docsDir.standardizedFileURL))
        #expect(pathBar.suggestionPopoverPresenterForTesting.isShown == false)
        #expect(pathBar.isEditingForTesting == false)

        // Command suggestion click activation
        pathBar.beginEditing()
        pathBar.textFieldForTesting.stringValue = "cod"
        pathBar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pathBar.textFieldForTesting))
        await pathBar.waitForPendingSuggestionsForTesting()

        let cmdController = try #require(pathBar.suggestionPopoverPresenterForTesting.activeController)
        #expect(cmdController.itemsForTesting.first?.title == "code")
        cmdController.triggerRowClickForTesting(at: 0)
        #expect(
            dispatchedRoutes.last
                == .openEditor(
                    command: "code",
                    editorName: "Visual Studio Code",
                    appPath: "/Applications/Visual Studio Code.app",
                    targetURL: root.standardizedFileURL
                )
        )
        #expect(pathBar.suggestionPopoverPresenterForTesting.isShown == false)

        // Escape dismisses suggestion popover and exits editing
        pathBar.beginEditing()
        pathBar.textFieldForTesting.stringValue = "ter"
        pathBar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pathBar.textFieldForTesting))
        await pathBar.waitForPendingSuggestionsForTesting()
        #expect(pathBar.suggestionPopoverPresenterForTesting.isShown == true)

        #expect(pathBar.control(pathBar.textFieldForTesting, textView: textView, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true)
        #expect(pathBar.suggestionPopoverPresenterForTesting.isShown == false)
        #expect(pathBar.isEditingForTesting == false)

        // Submitting a missing path closes suggestions and hands off to PathRecoveryPopoverPresenter
        pathBar.beginEditing()
        pathBar.textFieldForTesting.stringValue = root.appendingPathComponent("Docuemnts").path
        pathBar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pathBar.textFieldForTesting))
        await pathBar.waitForPendingSuggestionsForTesting()
        #expect(pathBar.suggestionPopoverPresenterForTesting.isShown == false)

        #expect(pathBar.control(pathBar.textFieldForTesting, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
        await pathBar.waitForPendingPathValidationForTesting()
        #expect(pathBar.recoveryPopoverPresenterForTesting.isShown == true)
        pathBar.endEditing()
    }

    @Test("StatusBarPathView supports live command and folder suggestions with keyboard navigation and dismisses on path change")
    func statusBarPathViewLiveSuggestions() async throws {
        let root = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let srcDir = root.appendingPathComponent("Sources", isDirectory: true)
        let otherDir = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)

        let statusPath = StatusBarPathView(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        statusPath.homeDirectoryProvider = { root }
        statusPath.suggestionDebounceIntervalForTesting = .zero
        statusPath.installedEditorsProviderForTesting = { _ in
            [("Zed", "/Applications/Zed.app")]
        }
        statusPath.quickLaunchItemsProviderForTesting = { [] }
        statusPath.configure(
            with: PanePathDisplayInfo(
                url: root,
                displayPath: root.path,
                editablePath: root.path,
                locationSymbol: "folder.fill"
            )
        )

        var dispatchedRoutes: [PathBarCommandRoute] = []
        statusPath.onCommandRoute = { dispatchedRoutes.append($0) }

        let textView = makeDummyTextView()
        statusPath.beginPathEditing()
        statusPath.pathTextFieldForTesting.stringValue = "ze"
        statusPath.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: statusPath.pathTextFieldForTesting))
        await statusPath.waitForPendingSuggestionsForTesting()

        let controller = try #require(statusPath.suggestionPopoverPresenterForTesting.activeController)
        #expect(controller.itemsForTesting.first?.title == "zed")

        #expect(statusPath.control(statusPath.pathTextFieldForTesting, textView: textView, doCommandBy: #selector(NSResponder.insertNewline(_:))) == true)
        #expect(
            dispatchedRoutes.last
                == .openEditor(
                    command: "zed",
                    editorName: "Zed",
                    appPath: "/Applications/Zed.app",
                    targetURL: root.standardizedFileURL
                )
        )
        #expect(statusPath.suggestionPopoverPresenterForTesting.isShown == false)

        // Changing location dismisses open suggestions
        statusPath.beginPathEditing()
        statusPath.pathTextFieldForTesting.stringValue = root.path + "/Sou"
        statusPath.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: statusPath.pathTextFieldForTesting))
        await statusPath.waitForPendingSuggestionsForTesting()
        #expect(statusPath.suggestionPopoverPresenterForTesting.isShown == true)

        statusPath.configure(
            with: PanePathDisplayInfo(
                url: otherDir,
                displayPath: otherDir.path,
                editablePath: otherDir.path,
                locationSymbol: "folder.fill"
            )
        )
        #expect(statusPath.suggestionPopoverPresenterForTesting.isShown == false)
    }

    // MARK: - 4. Single-File & Folder Drop Classification and Reveal

    @Test("PathBarBreadcrumbHelper classifies single local directory vs regular file drops and rejects invalid payloads")
    func dropClassificationHelper() throws {
        let root = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let folderURL = root.appendingPathComponent("Folder", isDirectory: true)
        let fileURL = root.appendingPathComponent("README.md")
        let missingURL = root.appendingPathComponent("DoesNotExist.txt")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try "hello".write(to: fileURL, atomically: true, encoding: .utf8)

        #expect(
            PathBarBreadcrumbHelper.singlePathBarDropTarget(urls: [folderURL], itemCheck: PathBarBreadcrumbHelper.localItemExistence)
                == .navigateFolder(folderURL)
        )
        #expect(
            PathBarBreadcrumbHelper.validateSinglePathBarDrop(urls: [folderURL], itemCheck: PathBarBreadcrumbHelper.localItemExistence) == .link
        )

        #expect(
            PathBarBreadcrumbHelper.singlePathBarDropTarget(urls: [fileURL], itemCheck: PathBarBreadcrumbHelper.localItemExistence)
                == .revealFile(fileURL)
        )
        #expect(
            PathBarBreadcrumbHelper.validateSinglePathBarDrop(urls: [fileURL], itemCheck: PathBarBreadcrumbHelper.localItemExistence) == .link
        )

        // Missing file, multi-item payload, and non-file URL are rejected
        #expect(
            PathBarBreadcrumbHelper.singlePathBarDropTarget(urls: [missingURL], itemCheck: PathBarBreadcrumbHelper.localItemExistence) == nil
        )
        #expect(
            PathBarBreadcrumbHelper.validateSinglePathBarDrop(urls: [folderURL, fileURL], itemCheck: PathBarBreadcrumbHelper.localItemExistence) == []
        )
        if let webURL = URL(string: "https://example.com/file.txt") {
            #expect(
                PathBarBreadcrumbHelper.validateSinglePathBarDrop(urls: [webURL], itemCheck: PathBarBreadcrumbHelper.localItemExistence) == []
            )
        }
    }

    @Test("PathBarView, StatusBarPathView, and StatusBarView accept single regular file drops and invoke onRevealFile")
    func pathBarsRevealDroppedRegularFileAndNavigateDroppedFolder() throws {
        let root = try makeTempWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }

        let folderURL = root.appendingPathComponent("Project", isDirectory: true)
        let fileURL = root.appendingPathComponent("notes.txt")
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try "sample".write(to: fileURL, atomically: true, encoding: .utf8)

        let fileDrag = MockDraggingInfo(urls: [fileURL])
        let folderDrag = MockDraggingInfo(urls: [folderURL])

        // PathBarView
        let pathBar = PathBarView(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
        var pathBarNavigated: [URL] = []
        var pathBarRevealed: [URL] = []
        pathBar.onNavigate = { pathBarNavigated.append($0) }
        pathBar.onRevealFile = { pathBarRevealed.append($0) }

        #expect(pathBar.draggingEntered(fileDrag) == .link)
        #expect(pathBar.performDragOperation(fileDrag) == true)
        #expect(pathBarRevealed.map(\.standardizedFileURL) == [fileURL.standardizedFileURL])
        #expect(pathBarNavigated.isEmpty)

        #expect(pathBar.draggingEntered(folderDrag) == .link)
        #expect(pathBar.performDragOperation(folderDrag) == true)
        #expect(pathBarNavigated.map(\.standardizedFileURL) == [folderURL.standardizedFileURL])

        // StatusBarView forwarding to StatusBarPathView
        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 800, height: 28))
        var statusNavigated: [URL] = []
        var statusRevealed: [URL] = []
        statusBar.onNavigate = { statusNavigated.append($0) }
        statusBar.onRevealFile = { statusRevealed.append($0) }

        let statusPath = statusBar.pathBarViewForTesting
        #expect(statusPath.draggingEntered(fileDrag) == .link)
        #expect(statusPath.performDragOperation(fileDrag) == true)
        #expect(statusRevealed.map(\.standardizedFileURL) == [fileURL.standardizedFileURL])
        #expect(statusNavigated.isEmpty)

        #expect(statusPath.draggingEntered(folderDrag) == .link)
        #expect(statusPath.performDragOperation(folderDrag) == true)
        #expect(statusNavigated.map(\.standardizedFileURL) == [folderURL.standardizedFileURL])
    }
}
