import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("HomeStartView and HomeLocationURL")
struct HomeStartViewTests {

    @Test("HomeLocationURL creates, parses, and validates virtual gotoo-home URLs")
    func homeLocationURLParsing() throws {
        let start = HomeLocationURL.startURL
        #expect(start.scheme == HomeLocationURL.scheme)
        #expect(start.host == HomeLocationURL.startHost)
        #expect(start.absoluteString == "gotoo-home://start")
        #expect(HomeLocationURL.isHomeURL(start) == true)
        #expect(HomeLocationURL.parse(start) == "start")

        let upperURL = try #require(URL(string: "GOTOO-HOME://START"))
        #expect(HomeLocationURL.isHomeURL(upperURL) == true)
        #expect(HomeLocationURL.parse(upperURL) == "start")

        let customSection = HomeLocationURL.make(section: "Overview")
        #expect(HomeLocationURL.parse(customSection) == "overview")

        let emptySection = HomeLocationURL.make(section: "   ")
        #expect(HomeLocationURL.parse(emptySection) == "start")

        let missingHost = try #require(URL(string: "gotoo-home://"))
        #expect(HomeLocationURL.isHomeURL(missingHost) == false)
        #expect(HomeLocationURL.parse(missingHost) == nil)

        let fileURL = URL(fileURLWithPath: "/tmp")
        #expect(HomeLocationURL.isHomeURL(fileURL) == false)
        #expect(HomeLocationURL.parse(fileURL) == nil)
    }

    @Test("PaneTabItem and WindowTab displayTitle resolve localized Home title")
    func displayTitleForHomeLocationURL() {
        let tabItem = PaneTabItem(currentURL: HomeLocationURL.startURL)
        #expect(tabItem.displayTitle == HomeLocationURL.localizedTitle)

        var customTabItem = PaneTabItem(currentURL: HomeLocationURL.startURL, customTitle: "Morning Triage")
        #expect(customTabItem.displayTitle == "Morning Triage")
        customTabItem.customTitle = ""
        #expect(customTabItem.displayTitle == HomeLocationURL.localizedTitle)

        let pane = PaneState(currentURL: HomeLocationURL.startURL)
        #expect(pane.isShowingHome == true)
        let windowTab = WindowTab(layout: .single, panes: [pane], activePaneID: pane.id)
        #expect(windowTab.displayTitle == HomeLocationURL.localizedTitle)
    }

    @Test("UserSettings defaults Home startup options to false and round-trips Codable")
    func userSettingsHomeDefaultsAndCodable() throws {
        let defaults = UserSettings()
        #expect(defaults.openHomeOnNewWindow == false)
        #expect(defaults.openHomeOnNewTab == false)
        #expect(defaults.showSidebar == true)
        #expect(defaults.showPreview == true)

        var optedIn = UserSettings()
        optedIn.openHomeOnNewWindow = true
        optedIn.openHomeOnNewTab = true
        let encoded = try JSONEncoder().encode(optedIn)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.openHomeOnNewWindow == true)
        #expect(decoded.openHomeOnNewTab == true)

        let minimalJSON = Data("{}".utf8)
        let decodedMinimal = try JSONDecoder().decode(UserSettings.self, from: minimalJSON)
        #expect(decodedMinimal.openHomeOnNewWindow == false)
        #expect(decodedMinimal.openHomeOnNewTab == false)
    }

    @MainActor
    @Test("AppState addTab and addPaneTab route to HomeLocationURL only when opted in and no explicit URL overrides")
    func appStateOptInHomeTabRouting() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-home-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let state = AppState(
            settingsURL: tempDir.appendingPathComponent("settings.json"),
            monitorVolumes: false
        )
        #expect(state.settings.openHomeOnNewWindow == false)
        #expect(state.settings.openHomeOnNewTab == false)

        let defaultTab = state.addTab()
        #expect(defaultTab.activePane?.isShowingHome == false)

        state.updateSettings { $0.openHomeOnNewTab = true }
        let optedInTab = state.addTab()
        #expect(optedInTab.activePane?.currentURL == HomeLocationURL.startURL)
        #expect(optedInTab.activePane?.isShowingHome == true)

        let explicitURL = URL(fileURLWithPath: "/tmp")
        let explicitTab = state.addTab(url: explicitURL)
        #expect(explicitTab.activePane?.currentURL == explicitURL)
        #expect(explicitTab.activePane?.isShowingHome == false)

        if let paneID = explicitTab.activePane?.id {
            let newPaneTab = state.addPaneTab(inPane: paneID, url: nil, activate: true)
            #expect(newPaneTab?.currentURL == HomeLocationURL.startURL)
        }
    }

    @MainActor
    @Test("HomeStartView reflows cleanly at narrow and wide widths with zero overflow and contrast-aware borders")
    func homeStartViewResponsiveLayoutAndBorders() {
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 320, height: 640))
        let downloadsEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/quarterly-report-with-a-very-long-filename-2026.pdf"),
            name: "quarterly-report-with-a-very-long-filename-2026.pdf",
            isDirectory: false,
            fileSize: 2_450_000,
            modificationDate: Date()
        )
        let recentFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/notes.md"),
            name: "notes.md",
            isDirectory: false,
            fileSize: 4096,
            modificationDate: Date()
        )
        let startupVolume = VolumeInfo(
            id: "vol-macintosh-hd",
            name: "Macintosh HD",
            url: URL(fileURLWithPath: "/"),
            volumeUUID: "test-uuid",
            isStartupDisk: true,
            isInternal: true,
            isEjectable: false,
            isRemovable: false,
            isReadOnly: false,
            fileSystem: "APFS",
            totalBytes: 512_000_000_000,
            availableBytes: 180_000_000_000
        )
        let snapshot = HomeStartSnapshot(
            recentFolders: [URL(fileURLWithPath: "/tmp")],
            recentFiles: [recentFile],
            downloadsItems: [downloadsEntry],
            volumes: [startupVolume]
        )
        view.applySnapshot(snapshot)

        let defaultTheme = ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: false)
        view.applyTheme(defaultTheme)
        for card in view.cardsForTesting {
            #expect(card.borderWidth == DesignTokens.strokeHairline)
        }

        let highContrastTheme = ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: true)
        view.applyTheme(highContrastTheme)
        for card in view.cardsForTesting {
            #expect(card.borderWidth == DesignTokens.strokeRegular)
        }

        for narrowWidth: CGFloat in [288, 320, 440] {
            view.frame = NSRect(x: 0, y: 0, width: narrowWidth, height: 640)
            view.layoutSubtreeIfNeeded()
            #expect(view.isTwoColumnLayoutForTesting == false)
            for card in view.cardsForTesting {
                #expect(card.frame.minX >= 0)
                #expect(card.frame.maxX <= narrowWidth + 0.5)
                #expect(card.frame.width > 0)
                for child in card.subviews {
                    #expect(child.frame.maxX <= card.bounds.width + 0.5)
                }
            }
        }

        view.frame = NSRect(x: 0, y: 0, width: 840, height: 640)
        view.layoutSubtreeIfNeeded()
        #expect(view.isTwoColumnLayoutForTesting == true)
        for card in view.cardsForTesting {
            #expect(card.frame.minX >= 0)
            #expect(card.frame.maxX <= 840 + 0.5)
        }
    }

    @MainActor
    @Test("HomeStartView filter chip click triggers inline search and View All Results hands off SearchQuery syntax")
    func homeStartViewFilterChipSearchHandoff() {
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 680, height: 600))
        var inlineQueries: [String] = []
        var capturedQueries: [String] = []
        view.inlineSearchHandlerForTesting = { query, _, completion in
            inlineQueries.append(query)
            completion([])
        }
        view.onPerformSearch = { query in
            capturedQueries.append(query)
        }

        guard let firstChip = view.filterChipButtonsForTesting.first else {
            Issue.record("Expected filter chip buttons in HomeStartView")
            return
        }
        firstChip.performClick(nil)
        #expect(inlineQueries == ["kind:image"])
        #expect(view.isInlineSearchActive == true)
        #expect(view.searchFieldForTesting.stringValue == "kind:image")
        #expect(capturedQueries.isEmpty)

        view.viewAllResultsButtonForTesting.performClick(nil)
        #expect(capturedQueries == ["kind:image"])
    }

    @MainActor
    @Test("FileBrowserView shows HomeStartView for HomeLocationURL and hides it for folder or search state")
    func fileBrowserViewHomeVisibility() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))

        let homePane = PaneState(currentURL: HomeLocationURL.startURL)
        browser.update(pane: homePane)
        #expect(browser.isShowingHomeStartView == true)
        #expect(browser.homeStartView.isHidden == false)
        #expect(browser.listView.isHidden == true)

        var searchingHomePane = homePane
        searchingHomePane.isSearching = true
        searchingHomePane.searchQuery = "kind:image"
        browser.update(pane: searchingHomePane)
        #expect(browser.isShowingHomeStartView == false)
        #expect(browser.homeStartView.isHidden == true)
        #expect(browser.listView.isHidden == false)

        let folderPane = PaneState(currentURL: URL(fileURLWithPath: "/tmp"))
        browser.update(pane: folderPane)
        #expect(browser.isShowingHomeStartView == false)
        #expect(browser.homeStartView.isHidden == true)
        #expect(browser.listView.isHidden == false)
    }

    @Test("UserSettings persists Home widget visibility, pinnedFolderPath, and HomeBackgroundConfig with backward-compatible defaults")
    func userSettingsHomeCustomizationCodableAndBackwardCompatibility() throws {
        let minimal = try JSONDecoder().decode(UserSettings.self, from: Data("{}".utf8))
        #expect(minimal.openHomeOnNewWindow == false)
        #expect(minimal.openHomeOnNewTab == false)
        #expect(minimal.homeShowSmartRecents == true)
        #expect(minimal.homeShowDownloadsInbox == true)
        #expect(minimal.homeShowDiskSpace == true)
        #expect(minimal.homeShowPinnedFolder == true)
        #expect(minimal.homePinnedFolderPath.isEmpty)
        #expect(minimal.homeBackground.mode == .none)
        #expect(minimal.homeBackground.preset == .aurora)

        var custom = UserSettings()
        custom.homeCustomization = HomeCustomizationSettings(
            showSmartRecents: false,
            showDownloadsInbox: true,
            showDiskSpace: false,
            showPinnedFolder: true,
            pinnedFolderPath: "/tmp/projects",
            background: HomeBackgroundConfig(
                mode: .customImage,
                preset: .duskHorizon,
                customImagePath: "/tmp/wallpaper.png",
                blurRadius: 99,
                tintOpacity: 5.0
            )
        )
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.homeShowSmartRecents == false)
        #expect(decoded.homeShowDownloadsInbox == true)
        #expect(decoded.homeShowDiskSpace == false)
        #expect(decoded.homeShowPinnedFolder == true)
        #expect(decoded.homePinnedFolderPath == "/tmp/projects")
        #expect(decoded.homeBackground.mode == .customImage)
        #expect(decoded.homeBackground.preset == .duskHorizon)
        #expect(decoded.homeBackground.customImagePath == "/tmp/wallpaper.png")
        #expect(decoded.homeBackground.blurRadius == 24)
        #expect(decoded.homeBackground.tintOpacity == 0.65)
    }

    @MainActor
    @Test("HomeStartView and HomeCustomizePopoverController toggle widgets, reflow cleanly at 320pt and 980pt, and reset defaults")
    func homeStartViewWidgetVisibilityReflowAndPopover() {
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 980, height: 700))
        var persistedChanges: [HomeCustomizationSettings] = []
        view.onCustomizationChanged = { persistedChanges.append($0) }

        view.customizeButtonForTesting.performClick(nil)
        guard let controller = view.customizePopoverPresenterForTesting.activeController else {
            Issue.record("Expected HomeCustomizePopoverController to be created")
            return
        }

        // Toggle Disk Space and Smart Recents off via popover switches
        _ = controller.diskSwitchForTesting.accessibilityPerformPress()
        _ = controller.recentsSwitchForTesting.accessibilityPerformPress()
        #expect(view.customization.showDiskSpace == false)
        #expect(view.customization.showSmartRecents == false)
        #expect(persistedChanges.count == 2)

        for width: CGFloat in [320, 980] {
            view.frame = NSRect(x: 0, y: 0, width: width, height: 700)
            view.layoutSubtreeIfNeeded()

            #expect(view.diskCardForTesting.isHidden == true)
            #expect(view.recentsCardForTesting.isHidden == true)
            #expect(view.downloadsCardForTesting.isHidden == false)
            #expect(view.pinnedFolderCardForTesting.isHidden == false)

            let visibleCards = view.cardsForTesting
            #expect(visibleCards.count == 3)
            for idx in 0..<visibleCards.count {
                let card = visibleCards[idx]
                #expect(card.frame.width > 0)
                #expect(card.frame.height > 0)
                #expect(card.frame.minX >= 0)
                #expect(card.frame.maxX <= width + 0.5)
                for otherIdx in (idx + 1)..<visibleCards.count {
                    #expect(!card.frame.intersects(visibleCards[otherIdx].frame))
                }
            }
        }

        // Reset restores all widgets and None background
        controller.resetButtonForTesting.performClick(nil)
        #expect(view.customization == .defaults)
        view.layoutSubtreeIfNeeded()
        #expect(view.diskCardForTesting.isHidden == false)
        #expect(view.recentsCardForTesting.isHidden == false)
    }

    @MainActor
    private func waitUntil(
        timeoutMilliseconds: Int = 500,
        condition: () -> Bool
    ) async -> Bool {
        let maxAttempts = max(1, timeoutMilliseconds / 5)
        for _ in 0..<maxAttempts {
            if condition() {
                return true
            }
            await Task.yield()
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @MainActor
    private func pumpMainRunLoop(seconds: TimeInterval = 0.05) {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(seconds))
    }

    @MainActor
    @Test("HomeCustomizePopoverController pins popover behavior during open panels and applies or cancels cleanly")
    func homeCustomizePopoverModalPickerOpenAndCancelBehavior() async {
        defer {
            WindowSheetCoordinator.openPanelHandlerForTesting = nil
        }

        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 980, height: 700))
        var persistedChanges: [HomeCustomizationSettings] = []
        view.onCustomizationChanged = { persistedChanges.append($0) }

        view.customizeButtonForTesting.performClick(nil)
        let presenter = view.customizePopoverPresenterForTesting
        guard let controller = presenter.activeController, let popover = presenter.activePopover else {
            Issue.record("Expected HomeCustomizePopoverController and NSPopover to be created")
            return
        }
        #expect(popover.behavior == .transient)

        let pinnedURL = URL(fileURLWithPath: "/tmp/gotoo-pinned-open-popover", isDirectory: true)
        var observedBehaviorDuringPanel: NSPopover.Behavior?
        WindowSheetCoordinator.openPanelHandlerForTesting = { panel, _ in
            #expect(panel.canChooseDirectories == true)
            #expect(panel.canChooseFiles == false)
            observedBehaviorDuringPanel = presenter.activePopover?.behavior
            return [pinnedURL]
        }

        controller.choosePinnedFolderButtonForTesting.performClick(nil)
        #expect(presenter.activePopover?.behavior == .applicationDefined)
        let pinnedApplied = await waitUntil {
            persistedChanges.count == 1 && presenter.activePopover?.behavior == .transient
        }
        #expect(pinnedApplied == true)
        #expect(observedBehaviorDuringPanel == .applicationDefined)
        #expect(presenter.activePopover?.behavior == .transient)
        #expect(view.customization.pinnedFolderPath == pinnedURL.standardizedFileURL.path)
        #expect(view.customization.showPinnedFolder == true)
        #expect(controller.customization.pinnedFolderPath == pinnedURL.standardizedFileURL.path)

        let imageURL = URL(fileURLWithPath: "/tmp/gotoo-custom-bg-open-popover.png")
        observedBehaviorDuringPanel = nil
        WindowSheetCoordinator.openPanelHandlerForTesting = { panel, _ in
            #expect(panel.canChooseDirectories == false)
            #expect(panel.canChooseFiles == true)
            observedBehaviorDuringPanel = presenter.activePopover?.behavior
            return [imageURL]
        }

        controller.customImageButtonForTesting.performClick(nil)
        #expect(presenter.activePopover?.behavior == .applicationDefined)
        let imageApplied = await waitUntil {
            persistedChanges.count == 2 && presenter.activePopover?.behavior == .transient
        }
        #expect(imageApplied == true)
        #expect(observedBehaviorDuringPanel == .applicationDefined)
        #expect(presenter.activePopover?.behavior == .transient)
        #expect(view.customization.background.mode == .customImage)
        #expect(view.customization.background.customImagePath == imageURL.standardizedFileURL.path)
        #expect(controller.customization.background.customImagePath == imageURL.standardizedFileURL.path)

        let customizationBeforeCancel = view.customization
        observedBehaviorDuringPanel = nil
        var cancelPanelCalls = 0
        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in
            cancelPanelCalls += 1
            observedBehaviorDuringPanel = presenter.activePopover?.behavior
            return nil
        }

        controller.choosePinnedFolderButtonForTesting.performClick(nil)
        #expect(presenter.activePopover?.behavior == .applicationDefined)
        let cancelFinished = await waitUntil {
            cancelPanelCalls == 1 && presenter.activePopover?.behavior == .transient
        }
        #expect(cancelFinished == true)
        #expect(observedBehaviorDuringPanel == .applicationDefined)
        #expect(presenter.activePopover?.behavior == .transient)
        #expect(view.customization == customizationBeforeCancel)
        #expect(persistedChanges.count == 2)

        controller.customImageButtonForTesting.performClick(nil)
        let secondCancelFinished = await waitUntil {
            cancelPanelCalls == 2 && presenter.activePopover?.behavior == .transient
        }
        #expect(secondCancelFinished == true)
        #expect(presenter.activePopover?.behavior == .transient)
        #expect(view.customization == customizationBeforeCancel)
    }

    @MainActor
    @Test("HomeCustomizePopoverController delivers Pinned Folder and Custom Image selections when popoverDidClose fires before picker returns")
    func homeCustomizePopoverDeliversPickerSelectionsAfterPopoverDidClose() async {
        defer {
            WindowSheetCoordinator.openPanelHandlerForTesting = nil
        }

        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 980, height: 700))
        var persistedChanges: [HomeCustomizationSettings] = []
        view.onCustomizationChanged = { persistedChanges.append($0) }
        let presenter = view.customizePopoverPresenterForTesting

        let pinnedURL = URL(fileURLWithPath: "/tmp/gotoo-pinned-after-close", isDirectory: true)
        var observedBehaviorBeforeClose: NSPopover.Behavior?
        weak var weakPinnedController: HomeCustomizePopoverController?
        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in
            observedBehaviorBeforeClose = presenter.activePopover?.behavior
            autoreleasepool {
                presenter.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: nil))
            }
            // AppKit retains NSViewController briefly across pending preferredContentSize RunLoop transactions.
            self.pumpMainRunLoop()
            return [pinnedURL]
        }

        autoreleasepool {
            view.customizeButtonForTesting.performClick(nil)
            guard let controller = presenter.activeController else {
                Issue.record("Expected HomeCustomizePopoverController to be created")
                return
            }
            weakPinnedController = controller
            controller.choosePinnedFolderButtonForTesting.performClick(nil)
        }

        let pinnedDelivered = await waitUntil { persistedChanges.count == 1 }
        pumpMainRunLoop()
        #expect(pinnedDelivered == true)
        #expect(observedBehaviorBeforeClose == .applicationDefined)
        #expect(presenter.activePopover == nil)
        #expect(presenter.activeController == nil)
        #expect(weakPinnedController == nil)
        #expect(view.customization.pinnedFolderPath == pinnedURL.standardizedFileURL.path)
        #expect(view.customization.showPinnedFolder == true)

        let imageURL = URL(fileURLWithPath: "/tmp/gotoo-custom-bg-after-close.png")
        var observedImageBehaviorBeforeClose: NSPopover.Behavior?
        weak var weakImageController: HomeCustomizePopoverController?
        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in
            observedImageBehaviorBeforeClose = presenter.activePopover?.behavior
            autoreleasepool {
                presenter.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: nil))
            }
            self.pumpMainRunLoop()
            return [imageURL]
        }

        autoreleasepool {
            view.customizeButtonForTesting.performClick(nil)
            guard let controller = presenter.activeController else {
                Issue.record("Expected HomeCustomizePopoverController to be created")
                return
            }
            weakImageController = controller
            controller.customImageButtonForTesting.performClick(nil)
        }

        let imageDelivered = await waitUntil { persistedChanges.count == 2 }
        pumpMainRunLoop()
        #expect(imageDelivered == true)
        #expect(observedImageBehaviorBeforeClose == .applicationDefined)
        #expect(presenter.activePopover == nil)
        #expect(presenter.activeController == nil)
        #expect(weakImageController == nil)
        #expect(view.customization.background.mode == .customImage)
        #expect(view.customization.background.customImagePath == imageURL.standardizedFileURL.path)
        #expect(view.customization.pinnedFolderPath == pinnedURL.standardizedFileURL.path)
    }

    @MainActor
    @Test("HomeStartDataService loads Pinned Folder off main thread and handles missing folders cleanly")
    func homeStartDataServicePinnedFolderLoadingAndFallback() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-pinned-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let subDir = tempDir.appendingPathComponent("DesignSpecs", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let docFile = tempDir.appendingPathComponent("roadmap.md")
        try Data("# Roadmap".utf8).write(to: docFile)
        let ignoredTemp = tempDir.appendingPathComponent("archive.crdownload")
        try Data("partial".utf8).write(to: ignoredTemp)

        let snapshot = await HomeStartDataService.loadLocalModules(
            recentLocationPaths: [],
            downloadsDirectory: tempDir,
            pinnedFolderPath: tempDir.path,
            maxPinnedItems: 8
        )
        #expect(snapshot.pinnedFolderStatus == .ready)
        #expect(snapshot.pinnedFolderURL?.standardizedFileURL == tempDir.standardizedFileURL)
        #expect(snapshot.pinnedFolderItems.count == 2)
        #expect(snapshot.pinnedFolderItems.first?.name == "DesignSpecs")
        let hasIgnored = snapshot.pinnedFolderItems.contains { $0.name == "archive.crdownload" }
        #expect(hasIgnored == false)

        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 720, height: 640))
        view.applySnapshot(snapshot)
        view.layoutSubtreeIfNeeded()
        #expect(view.pinnedRowsForTesting.count == 2)
        #expect(view.pinnedOpenFolderButtonForTesting.isHidden == false)

        let missingPath = tempDir.appendingPathComponent("does-not-exist").path
        let missingResult = await HomeStartDataService.loadPinnedFolder(path: missingPath)
        #expect(missingResult.status == .missing)
        #expect(missingResult.items.isEmpty)

        let missingSnapshot = HomeStartSnapshot(
            pinnedFolderURL: missingResult.url,
            pinnedFolderItems: missingResult.items,
            pinnedFolderStatus: missingResult.status
        )
        view.applySnapshot(missingSnapshot)
        view.layoutSubtreeIfNeeded()
        #expect(view.pinnedRowsForTesting.isEmpty)
        #expect(view.pinnedChooseFolderButtonForTesting.isHidden == false)
    }

    @MainActor
    @Test("HomeStartView live inline search bounds results, preserves Home visibility, supports keyboard navigation, and hands off full search")
    func homeStartViewLiveInlineSearchKeyboardAndHandoff() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 800, height: 640))
        let homePane = PaneState(currentURL: HomeLocationURL.startURL)
        browser.update(pane: homePane)
        let view = browser.homeStartView

        let sampleEntries: [FileEntry] = (0..<20).map { idx in
            FileEntry(
                url: URL(fileURLWithPath: "/tmp/report-\(idx).pdf"),
                name: "report-\(idx).pdf",
                isDirectory: false,
                fileSize: Int64(1024 * (idx + 1)),
                modificationDate: Date()
            )
        }

        var receivedLimit: Int?
        var openedEntries: [FileEntry] = []
        var quickLookEntries: [FileEntry] = []
        var fullSearchQueries: [String] = []

        view.inlineSearchHandlerForTesting = { _, limit, completion in
            receivedLimit = limit
            completion(sampleEntries)
        }
        view.onOpenEntry = { openedEntries.append($0) }
        view.onQuickLookEntry = { quickLookEntries.append($0) }
        view.onPerformSearch = { fullSearchQueries.append($0) }

        view.searchFieldForTesting.stringValue = "report"
        view.searchFieldForTesting.onTextChanged?("report")
        view.layoutSubtreeIfNeeded()

        #expect(receivedLimit == HomeStartView.maxInlineSearchResults)
        #expect(view.isInlineSearchActive == true)
        #expect(view.inlineSearchResults.count == HomeStartView.maxInlineSearchResults)
        #expect(view.inlineSearchRowsForTesting.count == HomeStartView.maxInlineSearchResults)
        #expect(browser.isShowingHomeStartView == true)
        #expect(view.recentsCardForTesting.isHidden == true)

        // Up/Down selection
        #expect(view.selectedInlineResultIndex == 0)
        #expect(view.searchFieldForTesting.onCommandSelector?(#selector(NSResponder.moveDown(_:))) == true)
        #expect(view.selectedInlineResultIndex == 1)
        #expect(view.searchFieldForTesting.onCommandSelector?(#selector(NSResponder.moveUp(_:))) == true)
        #expect(view.selectedInlineResultIndex == 0)

        // Quick Look selected entry
        #expect(view.quickLookSelectedInlineResult() == true)
        #expect(quickLookEntries.map(\.name) == ["report-0.pdf"])

        // Return opens selected entry without leaving Home
        #expect(view.searchFieldForTesting.onCommandSelector?(#selector(NSResponder.insertNewline(_:))) == true)
        #expect(openedEntries.map(\.name) == ["report-0.pdf"])
        #expect(fullSearchQueries.isEmpty)

        // View All Results hands off to full search
        view.viewAllResultsButtonForTesting.performClick(nil)
        #expect(fullSearchQueries == ["report"])

        // Escape clears inline search and restores Home cards
        #expect(view.searchFieldForTesting.onCommandSelector?(#selector(NSResponder.cancelOperation(_:))) == true)
        view.layoutSubtreeIfNeeded()
        #expect(view.isInlineSearchActive == false)
        #expect(view.searchFieldForTesting.stringValue.isEmpty)
        #expect(view.recentsCardForTesting.isHidden == false)
    }

    @MainActor
    @Test("HomeStartView background presets and custom images pass WCAG text contrast, preserve 0.5pt hairline borders, and fall back when missing")
    func homeStartViewBackgroundThemesContrastAndCustomImageFallback() throws {
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 840, height: 640))
        let themes: [ResolvedTheme] = [
            ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: false),
            ResolvedTheme.resolve(preset: .nordic, isDark: true, increasedContrast: false),
            ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: true),
            ResolvedTheme.resolve(preset: .nordic, isDark: true, increasedContrast: true),
        ]

        // Verify all 6 procedural gradient presets across Light, Dark, and Increased Contrast modes
        for preset in HomeBackgroundPreset.allCases {
            var settings = HomeCustomizationSettings.defaults
            settings.background = HomeBackgroundConfig(mode: .gradient, preset: preset)
            view.applyCustomization(settings)

            for theme in themes {
                view.applyTheme(theme)
                let style = view.surfaceStyle
                #expect(style.usesFrostedCards == true)
                let expectedBorder = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
                #expect(style.cardBorderWidth == expectedBorder)
                for card in view.cardsForTesting {
                    #expect(card.borderWidth == expectedBorder)
                }
                #expect(style.inkPrimary.wcagContrastRatio(over: style.cardEffectiveSurfaceColor) >= 4.5)
                #expect(style.inkSecondary.wcagContrastRatio(over: style.cardEffectiveSurfaceColor) >= 4.5)
                #expect(style.inkTertiary.wcagContrastRatio(over: style.cardEffectiveSurfaceColor) >= 4.5)
            }
        }

        // Verify custom image loading, contrast safety, and graceful fallback when deleted
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bg-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageURL = tempDir.appendingPathComponent("wallpaper.png")
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 32,
                pixelsHigh: 32,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.12, green: 0.18, blue: 0.28, alpha: 1.0).setFill()
        NSRect(x: 0, y: 0, width: 32, height: 32).fill()
        NSGraphicsContext.restoreGraphicsState()
        let pngData = try #require(rep.representation(using: .png, properties: [:]))
        try pngData.write(to: imageURL)

        var customSettings = HomeCustomizationSettings.defaults
        customSettings.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: imageURL.path,
            blurRadius: 6,
            tintOpacity: 0.25
        )
        view.applyCustomization(customSettings)
        view.reloadCustomBackgroundSynchronouslyForTesting()
        #expect(view.isCustomBackgroundLoadedForTesting == true)
        #expect(view.surfaceStyle.usesFrostedCards == true)
        #expect(
            view.surfaceStyle.inkPrimary.wcagContrastRatio(over: view.surfaceStyle.cardEffectiveSurfaceColor) >= 4.5
        )

        // Delete image and verify graceful fallback to None
        try FileManager.default.removeItem(at: imageURL)
        view.reloadCustomBackgroundSynchronouslyForTesting()
        #expect(view.isCustomBackgroundLoadedForTesting == false)
        #expect(view.surfaceStyle.usesFrostedCards == false)
    }

    @MainActor
    @Test("Home controls and rows adapt polarity to backdrop surfaceTheme across presets, custom wallpapers, and contrast modes")
    func homeStartViewControlsAndRowsAdaptToBackdropPolarity() throws {
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 840, height: 640))
        let downloadsEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/backdrop-test-download.pdf"),
            name: "backdrop-test-download.pdf",
            isDirectory: false,
            fileSize: 1_024_000,
            modificationDate: Date()
        )
        let recentFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/backdrop-test-notes.md"),
            name: "backdrop-test-notes.md",
            isDirectory: false,
            fileSize: 2048,
            modificationDate: Date()
        )
        let volume = VolumeInfo(
            id: "vol-backdrop-test",
            name: "Macintosh HD",
            url: URL(fileURLWithPath: "/"),
            volumeUUID: "backdrop-test-uuid",
            isStartupDisk: true,
            isInternal: true,
            isEjectable: false,
            isRemovable: false,
            isReadOnly: false,
            fileSystem: "APFS",
            totalBytes: 512_000_000_000,
            availableBytes: 256_000_000_000
        )
        view.applySnapshot(
            HomeStartSnapshot(
                recentFolders: [URL(fileURLWithPath: "/tmp")],
                recentFiles: [recentFile],
                downloadsItems: [downloadsEntry],
                volumes: [volume]
            )
        )

        func assertControlAndRowPolarity(
            expectedIsDark: Bool,
            expectedIncreasedContrast: Bool
        ) {
            let expectedBorderWidth =
                expectedIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
            let expectedAppearance: NSAppearance.Name = expectedIsDark ? .darkAqua : .aqua

            #expect(view.surfaceStyle.surfaceTheme.isDark == expectedIsDark)
            #expect(view.surfaceStyle.surfaceTheme.isIncreasedContrast == expectedIncreasedContrast)
            #expect(view.surfaceStyle.cardBorderWidth == expectedBorderWidth)

            let homeButtons: [GotooPillButton] =
                [
                    view.customizeButtonForTesting,
                    view.viewAllResultsButtonForTesting,
                    view.downloadsOpenFolderButtonForTesting,
                    view.pinnedOpenFolderButtonForTesting,
                    view.pinnedChooseFolderButtonForTesting,
                ] + view.filterChipButtonsForTesting
            for button in homeButtons {
                #expect(button.themeOverride?.isDark == expectedIsDark)
                #expect(button.themeOverride?.isIncreasedContrast == expectedIncreasedContrast)
                #expect(button.borderWidthForTesting == expectedBorderWidth)
            }

            let searchField = view.searchFieldForTesting
            #expect(searchField.themeOverride?.isDark == expectedIsDark)
            #expect(searchField.themeOverride?.isIncreasedContrast == expectedIncreasedContrast)
            #expect(searchField.bgView.borderWidth == expectedBorderWidth)
            #expect(searchField.clearButtonForTesting.themeOverride?.isDark == expectedIsDark)
            #expect(searchField.textFieldForTesting.appearance?.name == expectedAppearance)
            #expect(searchField.textFieldForTesting.placeholderAttributedString != nil)

            for row in view.recentFolderRowsForTesting + view.recentFileRowsForTesting {
                #expect(row.effectiveThemeForTesting.isDark == expectedIsDark)
            }
            for row in view.downloadRowsForTesting {
                #expect(row.effectiveThemeForTesting.isDark == expectedIsDark)
                for actionButton in row.actionButtonsForTesting {
                    #expect(actionButton.themeOverride?.isDark == expectedIsDark)
                    #expect(actionButton.borderWidthForTesting == expectedBorderWidth)
                }
            }
            for row in view.volumeRowsForTesting {
                #expect(row.effectiveThemeForTesting.isDark == expectedIsDark)
                #expect(row.borderWidthForTesting == expectedBorderWidth)
            }
        }

        // 1. Dark Mode + light presets -> light surfaceTheme
        let darkBase = ResolvedTheme.resolve(preset: .nordic, isDark: true, increasedContrast: false)
        let darkHighContrast = ResolvedTheme.resolve(preset: .nordic, isDark: true, increasedContrast: true)
        for lightPreset: HomeBackgroundPreset in [.nordicMist, .warmSand] {
            var settings = HomeCustomizationSettings.defaults
            settings.background = HomeBackgroundConfig(mode: .gradient, preset: lightPreset)
            view.applyCustomization(settings)

            view.applyTheme(darkBase)
            assertControlAndRowPolarity(expectedIsDark: false, expectedIncreasedContrast: false)

            view.applyTheme(darkHighContrast)
            assertControlAndRowPolarity(expectedIsDark: false, expectedIncreasedContrast: true)
        }

        // 2. Light Mode + dark presets -> dark surfaceTheme
        let lightBase = ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: false)
        let lightHighContrast = ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: true)
        for darkPreset: HomeBackgroundPreset in [.aurora, .duskHorizon, .coastalPine, .midnightIndigo] {
            var settings = HomeCustomizationSettings.defaults
            settings.background = HomeBackgroundConfig(mode: .gradient, preset: darkPreset)
            view.applyCustomization(settings)

            view.applyTheme(lightBase)
            assertControlAndRowPolarity(expectedIsDark: true, expectedIncreasedContrast: false)

            view.applyTheme(lightHighContrast)
            assertControlAndRowPolarity(expectedIsDark: true, expectedIncreasedContrast: true)
        }

        // 3. mode == .none matches baseTheme with zero polarity change
        var noneSettings = HomeCustomizationSettings.defaults
        noneSettings.background = HomeBackgroundConfig(mode: .none)
        view.applyCustomization(noneSettings)
        view.applyTheme(lightBase)
        #expect(view.surfaceStyle.usesFrostedCards == false)
        assertControlAndRowPolarity(expectedIsDark: false, expectedIncreasedContrast: false)
        view.applyTheme(darkBase)
        #expect(view.surfaceStyle.usesFrostedCards == false)
        assertControlAndRowPolarity(expectedIsDark: true, expectedIncreasedContrast: false)

        // 4. Custom wallpaper luminance overrides opposing system appearance
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-wallpaper-polarity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func writeSolidPNG(named fileName: String, color: NSColor) throws -> URL {
            let url = tempDir.appendingPathComponent(fileName)
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: 24,
                    pixelsHigh: 24,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .calibratedRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            color.setFill()
            NSRect(x: 0, y: 0, width: 24, height: 24).fill()
            NSGraphicsContext.restoreGraphicsState()
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: url)
            return url
        }

        let brightURL = try writeSolidPNG(
            named: "bright.png",
            color: NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1.0)
        )
        var brightSettings = HomeCustomizationSettings.defaults
        brightSettings.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: brightURL.path,
            blurRadius: 0,
            tintOpacity: 0.15
        )
        view.applyCustomization(brightSettings)
        view.reloadCustomBackgroundSynchronouslyForTesting()
        view.applyTheme(darkBase)
        #expect(view.isCustomBackgroundLoadedForTesting == true)
        assertControlAndRowPolarity(expectedIsDark: false, expectedIncreasedContrast: false)

        let darkURL = try writeSolidPNG(
            named: "dark.png",
            color: NSColor(srgbRed: 0.08, green: 0.10, blue: 0.16, alpha: 1.0)
        )
        var darkImageSettings = HomeCustomizationSettings.defaults
        darkImageSettings.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: darkURL.path,
            blurRadius: 0,
            tintOpacity: 0.15
        )
        view.applyCustomization(darkImageSettings)
        view.reloadCustomBackgroundSynchronouslyForTesting()
        view.applyTheme(lightBase)
        #expect(view.isCustomBackgroundLoadedForTesting == true)
        assertControlAndRowPolarity(expectedIsDark: true, expectedIncreasedContrast: false)

        // 5. Standalone controls keep nil themeOverride by default
        let standaloneButton = GotooPillButton(title: "Standalone", style: .neutral)
        standaloneButton.applyTheme()
        #expect(standaloneButton.themeOverride == nil)

        let standaloneSearch = GotooCapsuleSearchField(frame: .zero)
        standaloneSearch.applyTheme()
        #expect(standaloneSearch.themeOverride == nil)
        #expect(standaloneSearch.textFieldForTesting.appearance == nil)
    }

    @MainActor
    private func writeSolidTestPNG(to url: URL, color: NSColor, size: Int = 64) throws {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: size,
                pixelsHigh: size,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSGraphicsContext.restoreGraphicsState()
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    @MainActor
    @Test("HomeBackgroundRenderer reuses decoded wallpaper across blur changes and invalidates cache on file edit or deletion")
    func homeBackgroundRendererCachesDecodedImageAcrossBlurChangesAndInvalidatesOnEditOrDelete() throws {
        HomeBackgroundRenderer.clearCustomImageCacheForTesting()
        defer { HomeBackgroundRenderer.clearCustomImageCacheForTesting() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bg-cache-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageURL = tempDir.appendingPathComponent("wallpaper.png")
        try writeSolidTestPNG(
            to: imageURL,
            color: NSColor(srgbRed: 0.10, green: 0.16, blue: 0.28, alpha: 1.0)
        )

        let unblurred = try #require(HomeBackgroundRenderer.loadCustomImageSync(path: imageURL.path, blurRadius: 0))
        #expect(HomeBackgroundRenderer.relativeLuminance(of: unblurred.averageRGB) < 0.2)
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 1)
        #expect(HomeBackgroundRenderer.customImageBlurCountForTesting == 0)

        for blur: Double in [4, 8, 12] {
            let blurred = HomeBackgroundRenderer.loadCustomImageSync(path: imageURL.path, blurRadius: blur)
            #expect(blurred != nil)
        }
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 1)
        #expect(HomeBackgroundRenderer.customImageBlurCountForTesting == 3)

        // Repeated request at an already-rendered blur radius hits the blurred result cache.
        let cachedBlur = HomeBackgroundRenderer.loadCustomImageSync(path: imageURL.path, blurRadius: 8)
        #expect(cachedBlur != nil)
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 1)
        #expect(HomeBackgroundRenderer.customImageBlurCountForTesting == 3)

        // Editing the wallpaper at the same path invalidates both decoded and blurred caches.
        try writeSolidTestPNG(
            to: imageURL,
            color: NSColor(srgbRed: 0.94, green: 0.92, blue: 0.78, alpha: 1.0),
            size: 72
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(5)],
            ofItemAtPath: imageURL.path
        )
        let edited = try #require(HomeBackgroundRenderer.loadCustomImageSync(path: imageURL.path, blurRadius: 8))
        #expect(HomeBackgroundRenderer.relativeLuminance(of: edited.averageRGB) > 0.5)
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 2)
        #expect(HomeBackgroundRenderer.customImageBlurCountForTesting == 4)

        // Deleting the file invalidates the cache and returns nil for graceful fallback to None.
        try FileManager.default.removeItem(at: imageURL)
        #expect(HomeBackgroundRenderer.loadCustomImageSync(path: imageURL.path, blurRadius: 8) == nil)
    }

    @MainActor
    @Test("HomeBackgroundRenderer.loadCustomImage exits early when task is already cancelled")
    func homeBackgroundRendererLoadCustomImageRespectsTaskCancellation() async throws {
        HomeBackgroundRenderer.clearCustomImageCacheForTesting()
        defer { HomeBackgroundRenderer.clearCustomImageCacheForTesting() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bg-cancel-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageURL = tempDir.appendingPathComponent("wallpaper.png")
        try writeSolidTestPNG(
            to: imageURL,
            color: NSColor(srgbRed: 0.20, green: 0.30, blue: 0.45, alpha: 1.0)
        )

        let cancelledResult: HomeCustomImageResult? = await withTaskGroup(of: HomeCustomImageResult?.self) { group in
            group.cancelAll()
            group.addTask {
                await HomeBackgroundRenderer.loadCustomImage(path: imageURL.path, blurRadius: 8)
            }
            return await group.next() ?? nil
        }

        #expect(cancelledResult == nil)
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 0)
        #expect(HomeBackgroundRenderer.customImageBlurCountForTesting == 0)
    }

    @MainActor
    @Test("HomeCustomizePopoverController rounds blur slider values and skips unchanged rounded ticks")
    func homeCustomizePopoverBlurSliderSkipsUnchangedRoundedTicks() throws {
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 980, height: 700))
        var initial = HomeCustomizationSettings.defaults
        initial.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: "/tmp/gotoo-blur-slider-test.png",
            blurRadius: 4,
            tintOpacity: 0.18
        )
        view.applyCustomization(initial)

        var persistedChanges: [HomeCustomizationSettings] = []
        view.onCustomizationChanged = { persistedChanges.append($0) }

        view.customizeButtonForTesting.performClick(nil)
        let controller = try #require(view.customizePopoverPresenterForTesting.activeController)
        let slider = controller.blurSliderForTesting

        slider.doubleValue = 4.2
        #expect(slider.sendAction(slider.action, to: slider.target))
        #expect(persistedChanges.isEmpty)

        slider.doubleValue = 4.4
        #expect(slider.sendAction(slider.action, to: slider.target))
        #expect(persistedChanges.isEmpty)

        slider.doubleValue = 4.6
        #expect(slider.sendAction(slider.action, to: slider.target))
        #expect(persistedChanges.count == 1)
        #expect(persistedChanges.last?.background.blurRadius == 5)
        #expect(view.customization.background.blurRadius == 5)

        slider.doubleValue = 5.3
        #expect(slider.sendAction(slider.action, to: slider.target))
        #expect(persistedChanges.count == 1)

        slider.doubleValue = 0.2
        #expect(slider.sendAction(slider.action, to: slider.target))
        #expect(persistedChanges.count == 2)
        #expect(persistedChanges.last?.background.blurRadius == 0)
        #expect(view.customization.background.blurRadius == 0)
    }

    @MainActor
    @Test("HomeStartView coalesces rapid blur drags and reuses a single disk decode across split panes")
    func homeStartViewCoalescesRapidBlurDragsAndReusesSingleDecodeAcrossSplitPanes() async throws {
        HomeBackgroundRenderer.clearCustomImageCacheForTesting()
        defer { HomeBackgroundRenderer.clearCustomImageCacheForTesting() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bg-split-drag-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let imageAURL = tempDir.appendingPathComponent("wallpaper-a.png")
        let imageBURL = tempDir.appendingPathComponent("wallpaper-b.png")
        try writeSolidTestPNG(
            to: imageAURL,
            color: NSColor(srgbRed: 0.14, green: 0.24, blue: 0.36, alpha: 1.0)
        )
        try writeSolidTestPNG(
            to: imageBURL,
            color: NSColor(srgbRed: 0.85, green: 0.80, blue: 0.72, alpha: 1.0)
        )

        let paneA = HomeStartView(frame: NSRect(x: 0, y: 0, width: 640, height: 500))
        let paneB = HomeStartView(frame: NSRect(x: 0, y: 0, width: 640, height: 500))

        var settings = HomeCustomizationSettings.defaults
        settings.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: imageAURL.path,
            blurRadius: 0,
            tintOpacity: 0.2
        )

        paneA.applyCustomization(settings)
        let paneALoaded = await waitUntil(timeoutMilliseconds: 1500) {
            paneA.isCustomBackgroundLoadedForTesting
                && paneA.loadedCustomBackgroundCacheKeyForTesting == "\(imageAURL.path)|0"
        }
        #expect(paneALoaded == true)

        paneB.applyCustomization(settings)
        let paneBLoaded = await waitUntil(timeoutMilliseconds: 1500) {
            paneB.isCustomBackgroundLoadedForTesting
                && paneB.loadedCustomBackgroundCacheKeyForTesting == "\(imageAURL.path)|0"
        }
        #expect(paneBLoaded == true)
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 1)
        #expect(HomeBackgroundRenderer.customImageBlurCountForTesting == 0)

        // Rapidly drag blur from 1 to 12 across both split panes; debounce coalesces intermediate steps.
        for step in 1...12 {
            var dragged = settings
            dragged.background.blurRadius = Double(step)
            paneA.applyCustomization(dragged)
            paneB.applyCustomization(dragged)
        }
        // Duplicate rounded blur key while pending should not restart work.
        var duplicateTick = settings
        duplicateTick.background.blurRadius = 12.2
        paneA.applyCustomization(duplicateTick)
        paneB.applyCustomization(duplicateTick)

        let finalKey = "\(imageAURL.path)|12"
        let dragSettled = await waitUntil(timeoutMilliseconds: 1500) {
            paneA.loadedCustomBackgroundCacheKeyForTesting == finalKey
                && paneB.loadedCustomBackgroundCacheKeyForTesting == finalKey
        }
        #expect(dragSettled == true)
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 1)
        #expect(HomeBackgroundRenderer.customImageBlurCountForTesting <= 2)

        // Selecting a different image path loads immediately without waiting for blur debounce.
        var pathChanged = settings
        pathChanged.background.customImagePath = imageBURL.path
        pathChanged.background.blurRadius = 0
        paneA.applyCustomization(pathChanged)
        let switchedPath = await waitUntil(timeoutMilliseconds: 1500) {
            paneA.loadedCustomBackgroundCacheKeyForTesting == "\(imageBURL.path)|0"
        }
        #expect(switchedPath == true)
        #expect(HomeBackgroundRenderer.customImageDecodeCountForTesting == 2)

        // Falling back to None clears custom background immediately.
        var noneSettings = pathChanged
        noneSettings.background.mode = .none
        paneA.applyCustomization(noneSettings)
        #expect(paneA.isCustomBackgroundLoadedForTesting == false)
    }

    @MainActor
    private final class MockHomeAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append((message: message, priority: priority))
        }
    }

    @MainActor
    private final class ImmediateHomeAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class NoOpWork: AccessibilityScheduledWork {
            func cancel() {}
        }

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            action()
            return NoOpWork()
        }
    }

    @MainActor
    private func writeSplitContrastTestPNG(
        to url: URL,
        leftColor: NSColor,
        rightColor: NSColor,
        leftFraction: CGFloat = 0.5,
        size: Int = 64
    ) throws {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: size,
                pixelsHigh: size,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .calibratedRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let splitX = Int((CGFloat(size) * leftFraction).rounded())
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        leftColor.setFill()
        NSRect(x: 0, y: 0, width: splitX, height: size).fill()
        rightColor.setFill()
        NSRect(x: splitX, y: 0, width: size - splitX, height: size).fill()
        NSGraphicsContext.restoreGraphicsState()
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
    }

    @MainActor
    @Test("HomeBackgroundRenderer enforces >= 4.5:1 contrast over bright and dark regions of 50/50 split custom photos at 0% and 18% tint")
    func homeBackgroundRendererWorstCaseSplitPhotoContrast() throws {
        HomeBackgroundRenderer.clearCustomImageCacheForTesting()
        defer { HomeBackgroundRenderer.clearCustomImageCacheForTesting() }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-bg-split-contrast-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let splitImageURL = tempDir.appendingPathComponent("split-bw.png")
        try writeSplitContrastTestPNG(
            to: splitImageURL,
            leftColor: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
            rightColor: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        )

        let loaded = try #require(HomeBackgroundRenderer.loadCustomImageSync(path: splitImageURL.path, blurRadius: 0))
        #expect(HomeBackgroundRenderer.relativeLuminance(of: loaded.brightestRGB) > 0.9)
        #expect(HomeBackgroundRenderer.relativeLuminance(of: loaded.darkestRGB) < 0.05)

        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 840, height: 640))
        let themes: [ResolvedTheme] = [
            ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: false),
            ResolvedTheme.resolve(preset: .nordic, isDark: true, increasedContrast: false),
            ResolvedTheme.resolve(preset: .nordic, isDark: false, increasedContrast: true),
            ResolvedTheme.resolve(preset: .nordic, isDark: true, increasedContrast: true),
        ]

        for tintOpacity: Double in [0.0, 0.18] {
            var settings = HomeCustomizationSettings.defaults
            settings.background = HomeBackgroundConfig(
                mode: .customImage,
                customImagePath: splitImageURL.path,
                blurRadius: 0,
                tintOpacity: tintOpacity
            )
            view.applyCustomization(settings)
            view.reloadCustomBackgroundSynchronouslyForTesting()
            #expect(view.isCustomBackgroundLoadedForTesting == true)

            let scrimColor = HomeBackgroundRGB(r: 0, g: 0, b: 0)
            let brightAfterScrim = loaded.brightestRGB.blended(with: scrimColor, fraction: tintOpacity).nsColor
            let darkAfterScrim = loaded.darkestRGB.blended(with: scrimColor, fraction: tintOpacity).nsColor

            for theme in themes {
                view.applyTheme(theme)
                let style = view.surfaceStyle
                let expectedBorder = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
                #expect(style.cardBorderWidth == expectedBorder)
                for card in view.cardsForTesting {
                    #expect(card.borderWidth == expectedBorder)
                }

                let cardOverBright = style.cardTintColor.composited(over: brightAfterScrim)
                let cardOverDark = style.cardTintColor.composited(over: darkAfterScrim)
                let minPrimary = theme.isIncreasedContrast ? 7.0 : 4.5

                #expect(style.inkPrimary.wcagContrastRatio(over: cardOverBright) >= minPrimary)
                #expect(style.inkSecondary.wcagContrastRatio(over: cardOverBright) >= 4.5)
                #expect(style.inkTertiary.wcagContrastRatio(over: cardOverBright) >= 4.5)
                #expect(style.inkPrimary.wcagContrastRatio(over: cardOverDark) >= minPrimary)
                #expect(style.inkSecondary.wcagContrastRatio(over: cardOverDark) >= 4.5)
                #expect(style.inkTertiary.wcagContrastRatio(over: cardOverDark) >= 4.5)
            }
        }

        // Source-compatible overload without worst-case parameters still resolves cleanly.
        let legacyStyle = HomeBackgroundRenderer.resolveSurfaceStyle(
            baseTheme: themes[0],
            config: HomeBackgroundConfig(mode: .customImage, customImagePath: splitImageURL.path, blurRadius: 0, tintOpacity: 0),
            customImageLoaded: true,
            customAverageRGB: loaded.averageRGB
        )
        #expect(legacyStyle.usesFrostedCards == true)
        #expect(legacyStyle.inkTertiary.wcagContrastRatio(over: legacyStyle.cardEffectiveSurfaceColor) >= 4.5)
    }

    @MainActor
    @Test("HomeCustomizePopoverController conforms to TextScaleResponsive, scales cleanly to 200% without clipping, and clamps to small screens")
    func homeCustomizePopoverTextScaleResponsiveWithoutClipping() throws {
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }
        AppState.shared.applyTextScale(1.0)

        var settings = HomeCustomizationSettings.defaults
        settings.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: "/tmp/gotoo-scale-test.png",
            blurRadius: 24,
            tintOpacity: 0.65
        )
        let controller = HomeCustomizePopoverController(customization: settings)
        controller.screenVisibleFrameOverrideForTesting = NSRect(x: 0, y: 0, width: 1440, height: 900)
        #expect((controller as AnyObject) is any TextScaleResponsive)
        _ = controller.view

        let sizeAt1x = controller.preferredContentSize

        AppState.shared.applyTextScale(2.0)
        controller.applyTextScale()
        let sizeAt2x = controller.preferredContentSize

        #expect(sizeAt2x.width > sizeAt1x.width)
        #expect(sizeAt2x.height > sizeAt1x.height)

        let labelsToCheck: [NSTextField] =
            [
                controller.headerLabelForTesting,
                controller.widgetsSectionLabelForTesting,
                controller.backgroundSectionLabelForTesting,
                controller.blurTitleLabelForTesting,
                controller.blurValueLabelForTesting,
                controller.tintTitleLabelForTesting,
                controller.tintValueLabelForTesting,
            ] + controller.rowLabelsForTesting

        for label in labelsToCheck {
            let intrinsic = label.intrinsicContentSize
            #expect(label.frame.width + 1.0 >= intrinsic.width)
            #expect(label.frame.height + 1.0 >= intrinsic.height)
        }

        let chooseBtn = controller.choosePinnedFolderButtonForTesting
        #expect(chooseBtn.frame.width + 1.0 >= chooseBtn.intrinsicContentSize.width)
        #expect(chooseBtn.frame.height + 1.0 >= chooseBtn.intrinsicContentSize.height)

        let noneBtn = controller.noneBackgroundButtonForTesting
        let customBtn = controller.customImageButtonForTesting
        #expect(noneBtn.frame.width + 1.0 >= noneBtn.intrinsicContentSize.width)
        #expect(customBtn.frame.width + 1.0 >= customBtn.intrinsicContentSize.width)
        #expect(!noneBtn.frame.intersects(customBtn.frame))

        let resetBtn = controller.resetButtonForTesting
        #expect(resetBtn.frame.width + 1.0 >= resetBtn.intrinsicContentSize.width)
        #expect(resetBtn.frame.height + 1.0 >= resetBtn.intrinsicContentSize.height)

        // Clamps popover width on small screens without overflowing visible frame.
        controller.screenVisibleFrameOverrideForTesting = NSRect(x: 0, y: 0, width: 420, height: 640)
        controller.applyTextScale()
        #expect(controller.preferredContentSize.width <= 420 - 24)
    }

    @MainActor
    @Test("HomeCustomizePopoverPresenter builds key-view loop, updates loop on slider toggle, and restores focus to anchor view")
    func homeCustomizePopoverKeyViewLoopAndFocusRestoration() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 900, height: 680))
        window.contentView = view
        window.layoutIfNeeded()

        let presenter = view.customizePopoverPresenterForTesting
        let anchorButton = view.customizeButtonForTesting

        presenter.present(
            customization: HomeCustomizationSettings.defaults,
            relativeTo: anchorButton,
            preferredEdge: .maxY
        ) { updated in
            view.applyCustomization(updated)
        }

        let controller = try #require(presenter.activeController)
        let loopWithoutSliders = controller.rebuildKeyViewLoop(assignInitialFocus: false)
        let hasRecents = loopWithoutSliders.contains(where: { $0 === controller.recentsSwitchForTesting })
        let hasReset = loopWithoutSliders.contains(where: { $0 === controller.resetButtonForTesting })
        let hasBlurHidden = loopWithoutSliders.contains(where: { $0 === controller.blurSliderForTesting })
        let hasTintHidden = loopWithoutSliders.contains(where: { $0 === controller.tintSliderForTesting })
        #expect(hasRecents == true)
        #expect(hasReset == true)
        #expect(hasBlurHidden == false)
        #expect(hasTintHidden == false)
        #expect(loopWithoutSliders.first === controller.recentsSwitchForTesting)
        #expect(loopWithoutSliders.last === controller.resetButtonForTesting)

        // Verify swatch buttons appear between customImageButton and resetButton in visual order.
        let customIdx = try #require(loopWithoutSliders.firstIndex(where: { $0 === controller.customImageButtonForTesting }))
        let firstSwatchIdx = try #require(
            loopWithoutSliders.firstIndex(where: { $0 === controller.presetSwatchButtonsForTesting.first })
        )
        let resetIdx = try #require(loopWithoutSliders.firstIndex(where: { $0 === controller.resetButtonForTesting }))
        #expect(customIdx < firstSwatchIdx)
        #expect(firstSwatchIdx < resetIdx)

        // Enabling custom image shows blur/tint sliders and updates the key-view loop.
        var withImage = HomeCustomizationSettings.defaults
        withImage.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: "/tmp/gotoo-loop-test.png",
            blurRadius: 6,
            tintOpacity: 0.25
        )
        controller.updateCustomization(withImage)
        let loopWithSliders = GotooKeyViewLoop.focusableViews(in: controller.view)
        let hasBlurShown = loopWithSliders.contains(where: { $0 === controller.blurSliderForTesting })
        let hasTintShown = loopWithSliders.contains(where: { $0 === controller.tintSliderForTesting })
        #expect(hasBlurShown == true)
        #expect(hasTintShown == true)
        #expect(controller.blurSliderForTesting.nextKeyView === controller.tintSliderForTesting)
        #expect(controller.tintSliderForTesting.nextKeyView === controller.resetButtonForTesting)
        #expect(controller.resetButtonForTesting.nextKeyView === controller.recentsSwitchForTesting)

        // Closing via popoverDidClose restores focus to anchorButton when attached to a window.
        _ = window.makeFirstResponder(nil)
        presenter.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: nil))
        #expect(window.firstResponder === anchorButton)

        // Re-present and close via close() also restores focus.
        presenter.present(
            customization: HomeCustomizationSettings.defaults,
            relativeTo: anchorButton,
            preferredEdge: .maxY
        ) { _ in }
        _ = window.makeFirstResponder(nil)
        presenter.close()
        #expect(window.firstResponder === anchorButton)

        // Unattached anchor skips focus restoration safely.
        let detachedAnchor = GotooPillButton(title: "Detached", style: .neutral)
        presenter.present(
            customization: HomeCustomizationSettings.defaults,
            relativeTo: detachedAnchor,
            preferredEdge: .maxY
        ) { _ in }
        presenter.close()
        #expect(presenter.activePopover == nil)
        #expect(presenter.activeController == nil)
    }

    @MainActor
    @Test("HomeCustomizePopoverController exposes slider value descriptions, contextual folder label, swatch toggle semantics, and status announcements")
    func homeCustomizePopoverVoiceOverSemanticsAndAnnouncements() async throws {
        defer {
            WindowSheetCoordinator.openPanelHandlerForTesting = nil
        }

        let poster = MockHomeAnnouncementPoster()
        let scheduler = ImmediateHomeAnnouncementScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0
        )

        var initial = HomeCustomizationSettings.defaults
        initial.background = HomeBackgroundConfig(
            mode: .customImage,
            customImagePath: "/tmp/gotoo-a11y-bg.png",
            blurRadius: 8,
            tintOpacity: 0.25
        )
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 840, height: 640))
        view.applyCustomization(initial)

        let presenter = view.customizePopoverPresenterForTesting
        presenter.present(
            customization: initial,
            relativeTo: view.customizeButtonForTesting,
            preferredEdge: .maxY
        ) { updated in
            view.applyCustomization(updated)
        }
        let controller = try #require(presenter.activeController)
        controller.announcementService = service

        // 1. Slider value descriptions
        #expect(controller.blurSliderForTesting.accessibilityValueDescription() == "8pt")
        #expect(controller.tintSliderForTesting.accessibilityValueDescription() == "25%")

        controller.blurSliderForTesting.doubleValue = 12
        _ = controller.blurSliderForTesting.sendAction(
            controller.blurSliderForTesting.action,
            to: controller.blurSliderForTesting.target
        )
        controller.tintSliderForTesting.doubleValue = 0.40
        _ = controller.tintSliderForTesting.sendAction(
            controller.tintSliderForTesting.action,
            to: controller.tintSliderForTesting.target
        )
        #expect(controller.blurSliderForTesting.accessibilityValueDescription() == "12pt")
        #expect(controller.tintSliderForTesting.accessibilityValueDescription() == "40%")

        // 2. Contextual choosePinnedFolderButton accessibility label (unset -> pinned folder name)
        let unsetLabel = try #require(controller.choosePinnedFolderButtonForTesting.accessibilityLabel())
        #expect(unsetLabel.contains("Not set"))

        // 3. Swatch .toggle subrole and .valueChanged notification
        let swatches = controller.presetSwatchButtonsForTesting
        #expect(!swatches.isEmpty)
        for swatch in swatches {
            #expect(swatch.accessibilitySubrole() == .toggle)
        }
        var postedNotifications: [NSAccessibility.Notification] = []
        swatches[0].onAccessibilityNotificationPostedForTesting = { postedNotifications.append($0) }
        #expect(swatches[0].handleKeyboardPrimaryAction() == true)
        #expect(swatches[0].isSelectedPreset == true)
        #expect(postedNotifications == [.valueChanged])

        // 4. Status announcements for pinned folder, custom image, and reset
        let pinnedURL = URL(fileURLWithPath: "/tmp/Projects", isDirectory: true)
        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in [pinnedURL] }
        controller.choosePinnedFolderButtonForTesting.performClick(nil)
        let pinnedAnnounced = await waitUntil {
            poster.posted.contains(where: { $0.message.contains("Projects") })
        }
        #expect(pinnedAnnounced == true)
        let pinnedLabel = try #require(controller.choosePinnedFolderButtonForTesting.accessibilityLabel())
        #expect(pinnedLabel.contains("Projects"))

        let imageURL = URL(fileURLWithPath: "/tmp/mountain-wallpaper.png")
        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in [imageURL] }
        controller.customImageButtonForTesting.performClick(nil)
        let imageAnnounced = await waitUntil {
            poster.posted.contains(where: { $0.message.contains("mountain-wallpaper.png") })
        }
        #expect(imageAnnounced == true)

        controller.resetButtonForTesting.performClick(nil)
        let hasResetAnnouncement = poster.posted.contains(where: {
            $0.message.localizedCaseInsensitiveContains("reset")
        })
        #expect(hasResetAnnouncement == true)

        // 5. Announcement still delivered when popoverDidClose fires before picker returns
        let afterCloseURL = URL(fileURLWithPath: "/tmp/AfterCloseFolder", isDirectory: true)
        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in
            presenter.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: nil))
            return [afterCloseURL]
        }
        controller.choosePinnedFolderButtonForTesting.performClick(nil)
        let afterCloseAnnounced = await waitUntil {
            poster.posted.contains(where: { $0.message.contains("AfterCloseFolder") })
        }
        #expect(afterCloseAnnounced == true)
    }
}
