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
    @Test("HomeStartView filter chip click hands off SearchQuery syntax")
    func homeStartViewFilterChipSearchHandoff() {
        let view = HomeStartView(frame: NSRect(x: 0, y: 0, width: 680, height: 600))
        var capturedQueries: [String] = []
        view.onPerformSearch = { query in
            capturedQueries.append(query)
        }

        guard let firstChip = view.filterChipButtonsForTesting.first else {
            Issue.record("Expected filter chip buttons in HomeStartView")
            return
        }
        firstChip.performClick(nil)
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
}
