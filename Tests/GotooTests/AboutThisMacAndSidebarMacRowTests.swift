import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("AboutThisMac and Sidebar Mac Row", .serialized)
struct AboutThisMacAndSidebarMacRowTests {

    private func makeSampleSnapshot(diskAvailableBytes: Int64 = 120_000_000_000) -> SystemDiagnosticsSnapshot {
        let packageReport = PackageInspectionReport(
            scannedAt: "2026-12-27T00:00:00Z",
            managers: [
                PackageManagerSummary(manager: .homebrew, available: true, packageCount: 42, totalSizeBytes: 500_000_000),
                PackageManagerSummary(manager: .npm, available: true, packageCount: 8, totalSizeBytes: 50_000_000),
                PackageManagerSummary(manager: .cargo, available: false, packageCount: 0, totalSizeBytes: 0),
            ],
            packages: (0..<50).map { idx in
                DeveloperPackageItem(
                    id: "pkg-\(idx)",
                    name: "tool-\(idx)",
                    manager: idx < 42 ? .homebrew : .npm,
                    version: "1.0.0",
                    uninstallCommand: "brew uninstall tool-\(idx)"
                )
            }
        )
        return SystemDiagnosticsSnapshot(
            hostName: "Alices-MacBook-Pro",
            userName: "alice",
            disk: DiskUsageSnapshot(
                volumeName: "Macintosh HD",
                totalBytes: 1_000_000_000_000,
                availableBytes: diskAvailableBytes
            ),
            battery: BatterySnapshot(
                hasBattery: true,
                chargePercent: 84,
                isCharging: true,
                isPluggedIn: true,
                conditionDescription: "Good",
                timeRemainingMinutes: 45
            ),
            memory: MemorySnapshot(
                physicalBytes: 32 * 1024 * 1024 * 1024,
                usedBytes: 18 * 1024 * 1024 * 1024,
                activeBytes: 10 * 1024 * 1024 * 1024,
                wiredBytes: 4 * 1024 * 1024 * 1024,
                compressedBytes: 4 * 1024 * 1024 * 1024,
                freeBytes: 14 * 1024 * 1024 * 1024,
                swapUsedBytes: 512 * 1024 * 1024,
                swapTotalBytes: 2 * 1024 * 1024 * 1024,
                pressureLevel: .normal
            ),
            chipThermal: ChipThermalSnapshot(
                chipName: "Apple M3 Max",
                modelIdentifier: "Mac15,9",
                totalCores: 14,
                performanceCores: 10,
                efficiencyCores: 4,
                thermalState: .nominal
            ),
            displays: [
                DisplaySnapshot(
                    name: "Built-in Liquid Retina XDR Display",
                    pixelWidth: 3456,
                    pixelHeight: 2234,
                    backingScaleFactor: 2.0,
                    refreshRateHz: 120,
                    isMain: true
                )
            ],
            security: SecuritySnapshot(
                fileVault: .enabled,
                firewall: .enabled,
                sip: .enabled,
                gatekeeper: .enabled
            ),
            software: SoftwareSnapshot(
                osVersionString: "Version 15.3 (Build 24D60)",
                kernelVersion: "24.3.0",
                packageReport: packageReport,
                isLoadingPackages: false
            )
        )
    }

    @Test("AboutMacLocationURL creates, parses, validates, and provides displayTitle")
    func aboutMacLocationURLRoundTripAndDisplayTitle() {
        let overview = AboutMacLocationURL.overviewURL
        #expect(overview.scheme == AboutMacLocationURL.scheme)
        #expect(overview.host == AboutMacLocationURL.overviewHost)
        #expect(AboutMacLocationURL.isAboutMacURL(overview) == true)
        #expect(AboutMacLocationURL.parse(overview) == "overview")

        let custom = AboutMacLocationURL.make(section: "Storage")
        #expect(AboutMacLocationURL.parse(custom) == "storage")
        #expect(AboutMacLocationURL.isAboutMacURL(URL(fileURLWithPath: "/Users")) == false)

        let tabItem = PaneTabItem(currentURL: overview)
        #expect(tabItem.displayTitle == AboutMacLocationURL.localizedTitle)

        let pane = PaneState(currentURL: overview)
        #expect(pane.isShowingAboutMac == true)
        #expect(pane.isShowingHome == false)

        let windowTab = WindowTab(layout: .single, panes: [pane], activePaneID: pane.id)
        #expect(windowTab.displayTitle == AboutMacLocationURL.localizedTitle)
    }

    @Test("DiskUsageSnapshot warning threshold triggers at 90% capacity or higher")
    func diskUsageWarningThresholdAtNinetyPercent() {
        let below = DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 1000, availableBytes: 110)
        #expect(below.usageFraction >= 0.88 && below.usageFraction < 0.90)
        #expect(below.isWarningThreshold == false)

        let exact = DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 1000, availableBytes: 100)
        #expect(exact.usageFraction == 0.90)
        #expect(exact.isWarningThreshold == true)

        let above = DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 1000, availableBytes: 40)
        #expect(above.usageFraction == 0.96)
        #expect(above.isWarningThreshold == true)
    }

    @Test("SystemDiagnosticsSnapshot redacts user and Mac names to you@this-mac and omits serial numbers")
    func diagnosticsPlainTextRedactionAndPrivacy() {
        let snapshot = makeSampleSnapshot()

        let unredacted = snapshot.formattedPlainText(hideNames: false)
        #expect(unredacted.contains("alice@Alices-MacBook-Pro"))
        #expect(unredacted.contains("Apple M3 Max"))
        #expect(unredacted.contains("Homebrew: 42"))
        #expect(unredacted.contains("npm: 8"))
        #expect(!unredacted.lowercased().contains("serial"))

        let redacted = snapshot.formattedPlainText(hideNames: true)
        #expect(redacted.contains("you@this-mac"))
        #expect(!redacted.contains("alice"))
        #expect(!redacted.contains("Alices-MacBook-Pro"))
        #expect(redacted.contains("Apple M3 Max"))
        #expect(!redacted.lowercased().contains("serial"))
    }

    @Test("SystemDiagnosticsService read-only security parsers handle enabled, disabled, and unavailable output")
    func securityStatusParsers() {
        #expect(SystemDiagnosticsService.parseFileVaultStatus("FileVault is On.") == .enabled)
        #expect(SystemDiagnosticsService.parseFileVaultStatus("FileVault is Off.") == .disabled)
        #expect(SystemDiagnosticsService.parseFileVaultStatus("Permission denied") == .unavailable)

        #expect(SystemDiagnosticsService.parseFirewallStatus("Firewall is enabled. (State = 1)") == .enabled)
        #expect(SystemDiagnosticsService.parseFirewallStatus("Firewall is disabled. (State = 0)") == .disabled)
        #expect(SystemDiagnosticsService.parseFirewallStatus("") == .unavailable)

        #expect(SystemDiagnosticsService.parseSIPStatus("System Integrity Protection status: enabled.") == .enabled)
        #expect(SystemDiagnosticsService.parseSIPStatus("System Integrity Protection status: disabled.") == .disabled)
        #expect(SystemDiagnosticsService.parseSIPStatus("unknown") == .unavailable)

        #expect(SystemDiagnosticsService.parseGatekeeperStatus("assessments enabled") == .enabled)
        #expect(SystemDiagnosticsService.parseGatekeeperStatus("assessments disabled") == .disabled)
        #expect(SystemDiagnosticsService.parseGatekeeperStatus("error") == .unavailable)
    }

    @MainActor
    @Test("SidebarView positions Mac row directly above bottom-left search footer in expanded and compact-rail modes")
    func sidebarMacRowExpandedAndCompactRailGeometry() {
        _ = NSApplication.shared
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarDefaultWidth, height: 520))

        let warningSummary = SidebarMacSummary(
            hostName: "Test-Mac",
            hasBattery: true,
            disk: DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000, availableBytes: 80_000_000_000),
            memoryPressure: .warning,
            battery: BatterySnapshot(hasBattery: true, chargePercent: 75, isCharging: false, isPluggedIn: false),
            thermalState: .nominal
        )
        sidebar.updateMacSummary(warningSummary)
        sidebar.layoutSubtreeIfNeeded()

        let macRow = sidebar.macStatusRowForTesting
        let searchTrigger = sidebar.searchTriggerButtonForTesting
        let scrollView = sidebar.scrollViewForTesting

        #expect(macRow.isCompactMode == false)
        #expect(macRow.frame.minY >= searchTrigger.frame.maxY)
        #expect(!macRow.frame.intersects(searchTrigger.frame))
        #expect(!macRow.frame.intersects(scrollView.frame))
        #expect(scrollView.frame.minY >= macRow.frame.maxY)

        // 90%+ capacity turns fill bar to theme.warning with 0.5pt hairline border in default contrast mode
        let theme = AppState.shared.resolvedTheme
        #expect(macRow.barFillForTesting.backgroundColor == theme.warning)
        if !theme.isIncreasedContrast {
            #expect(macRow.barTrackForTesting.borderWidth == DesignTokens.strokeHairline)
        }

        // Expanding inline search must not overlap or clip the Mac row
        sidebar.openSearchFromTriggerForTesting()
        sidebar.layoutSubtreeIfNeeded()
        let searchContainer = sidebar.searchContainerForTesting
        #expect(searchContainer.isHidden == false)
        #expect(!searchContainer.frame.intersects(macRow.frame))
        #expect(macRow.frame.minY >= searchContainer.frame.maxY)

        // Compact-rail (62pt) mode switches Mac row to compact icon + mini bar above compact search trigger
        sidebar.frame = NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 520)
        sidebar.setCompactRail(true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(macRow.isCompactMode == true)
        #expect(macRow.nameLabelForTesting.isHidden == true)
        #expect(macRow.freeSpaceLabelForTesting.isHidden == true)
        #expect(macRow.iconViewForTesting.isHidden == false)
        #expect(macRow.frame.minY >= sidebar.searchTriggerButtonForTesting.frame.maxY)
        #expect(!macRow.frame.intersects(sidebar.searchTriggerButtonForTesting.frame))
        #expect(!macRow.frame.intersects(scrollView.frame))
    }

    @MainActor
    @Test("FileBrowserView hosts AboutThisMacView with seven sections, Hide Names redaction, and Free Up Space wiring")
    func fileBrowserAboutThisMacIntegrationAndActions() {
        _ = NSApplication.shared
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 820, height: 640))
        let aboutPane = PaneState(currentURL: AboutMacLocationURL.overviewURL)
        browser.update(pane: aboutPane)
        browser.layoutSubtreeIfNeeded()

        #expect(browser.isShowingAboutThisMacView == true)
        #expect(browser.aboutThisMacView.isHidden == false)
        #expect(browser.homeStartView.isHidden == true)
        #expect(browser.listView.isHidden == true)

        let snapshot = makeSampleSnapshot(diskAvailableBytes: 50_000_000_000)
        browser.aboutThisMacView.applySnapshot(snapshot)
        browser.aboutThisMacView.layoutSubtreeIfNeeded()

        #expect(browser.aboutThisMacView.sectionCardsForTesting.count == 7)
        #expect(browser.aboutThisMacView.identityTextForTesting.contains("alice@Alices-MacBook-Pro"))

        let theme = AppState.shared.resolvedTheme
        #expect(browser.aboutThisMacView.diskBarFillForTesting.backgroundColor == theme.warning)
        if !theme.isIncreasedContrast {
            #expect(browser.aboutThisMacView.diskBarTrackForTesting.borderWidth == DesignTokens.strokeHairline)
        }

        // Toggle Hide Names -> you@this-mac in UI and clipboard output
        browser.aboutThisMacView.toggleHideNamesForTesting()
        #expect(browser.aboutThisMacView.isHidingNames == true)
        #expect(browser.aboutThisMacView.identityTextForTesting.contains("you@this-mac"))
        #expect(!browser.aboutThisMacView.identityTextForTesting.contains("alice"))

        var copiedText = ""
        browser.onAboutMacCopiedText = { copiedText = $0 }
        let exported = browser.aboutThisMacView.triggerCopyAsTextForTesting()
        #expect(exported.contains("you@this-mac"))
        #expect(!exported.contains("alice"))
        #expect(copiedText == exported)

        // Free Up Space button triggers Smart Clean callback
        var smartCleanOpened = false
        browser.onOpenSmartClean = { smartCleanOpened = true }
        browser.aboutThisMacView.triggerFreeUpSpaceForTesting()
        #expect(smartCleanOpened == true)
    }

    @MainActor
    @Test("PathBarCommandRouter routes gotoo-about-mac URL and AppDelegate exposes About This Mac menu item")
    func pathBarRouterAndAppMenuEntryPoint() {
        let action = PathBarCommandRouter.resolve(rawInput: AboutMacLocationURL.overviewURL.absoluteString, currentURL: nil)
        #expect(action == .navigate(AboutMacLocationURL.overviewURL))

        let delegate = AppDelegate()
        let mainMenu = delegate.buildMainMenuForTesting()
        let appSubmenu = mainMenu.items.first?.submenu
        let hasAboutThisMac =
            appSubmenu?.items.contains {
                $0.title == GotooL10n.text("menu.app.aboutThisMac", defaultValue: "About This Mac")
            } ?? false
        #expect(hasAboutThisMac == true)
    }

    @MainActor
    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var messages: [(message: String, priority: NSAccessibilityPriorityLevel)] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            messages.append((message, priority))
        }
    }

    @MainActor
    private final class ManualAnnouncementScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(action: @escaping @MainActor @Sendable () -> Void) {
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        private var entries: [Entry] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(action: action)
            entries.append(entry)
            return entry
        }

        func flushAll() {
            let pending = entries
            entries.removeAll()
            for entry in pending where !entry.isCancelled {
                entry.action()
            }
        }
    }

    @MainActor
    private final class KeyableTestWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    @MainActor
    private func makeHostWindow(contentView: NSView, width: CGFloat = 820, height: CGFloat = 640) -> NSWindow {
        let win = KeyableTestWindow(
            contentRect: NSRect(x: 120, y: 120, width: width, height: height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        contentView.frame = NSRect(x: 0, y: 0, width: width, height: height)
        win.contentView = contentView
        win.orderFront(nil)
        return win
    }

    private func makeKeyEvent(
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        keyCode: UInt16
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ))
    }

    private func makeMouseExitEvent() throws -> NSEvent {
        try #require(
            NSEvent.enterExitEvent(
                with: .mouseExited,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                trackingNumber: 0,
                userData: nil
            ))
    }

    @MainActor
    @Test("SidebarMacRowView opens summary popover on focus/secondary key, dismisses on Escape without moving focus, and keeps Space/Return primary")
    func sidebarMacRowKeyboardFocusSecondaryActionAndEscape() throws {
        _ = NSApplication.shared
        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        let prevEvent = GotooKeyboardNavigation.currentEventOverrideForTesting
        defer {
            GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA
            GotooKeyboardNavigation.currentEventOverrideForTesting = prevEvent
        }
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true
        GotooKeyboardNavigation.currentEventOverrideForTesting = try makeKeyEvent(characters: "\t", keyCode: 48)

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 220))
        let row = SidebarMacRowView(frame: NSRect(x: 10, y: 10, width: 220, height: SidebarMacRowView.expandedHeight))
        row.popoverAnimatesForTesting = false
        container.addSubview(row)
        let window = makeHostWindow(contentView: container, width: 260, height: 220)
        defer {
            row.dismissSummaryPopover()
            window.close()
        }

        // Keyboard focus opens the summary popover
        let focused = window.makeFirstResponder(row)
        #expect(focused == true)
        #expect(row.showsKeyboardFocusRing == true)
        #expect(row.isPopoverShownForTesting == true)

        // Escape on the row closes the popover without moving focus and suppresses auto-reopen
        let escEvent = try makeKeyEvent(characters: "\u{1B}", keyCode: 53)
        row.keyDown(with: escEvent)
        #expect(row.isPopoverShownForTesting == false)
        #expect(window.firstResponder === row)
        #expect(row.isPopoverSuppressedByEscapeForTesting == true)

        // Secondary keyboard action (Down Arrow) explicitly re-opens the popover
        let downEvent = try makeKeyEvent(keyCode: 125)
        row.keyDown(with: downEvent)
        #expect(row.isPopoverShownForTesting == true)
        #expect(row.isPopoverSuppressedByEscapeForTesting == false)

        // Escape / cancelOperation on the popover controller closes it without moving focus
        row.triggerPopoverCancelOperationForTesting()
        #expect(row.isPopoverShownForTesting == false)
        #expect(window.firstResponder === row)
        #expect(row.isPopoverSuppressedByEscapeForTesting == true)

        // Space and Return remain bound to onOpenAboutThisMac
        var openCount = 0
        row.onOpenAboutThisMac = { openCount += 1 }
        row.keyDown(with: try makeKeyEvent(characters: " ", keyCode: 49))
        row.keyDown(with: try makeKeyEvent(characters: "\r", keyCode: 36))
        #expect(openCount == 2)

        // Leaving and re-entering focus clears suppression and re-opens popover
        _ = window.makeFirstResponder(nil)
        #expect(row.isPopoverSuppressedByEscapeForTesting == false)
        #expect(window.makeFirstResponder(row) == true)
        #expect(row.isPopoverShownForTesting == true)
    }

    @MainActor
    @Test("SidebarMacRowView keeps summary popover open while pointer rests on popover and closes once pointer leaves")
    func sidebarMacRowPointerHoverPersistenceOnPopover() async throws {
        _ = NSApplication.shared
        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA }
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 220))
        let row = SidebarMacRowView(frame: NSRect(x: 10, y: 10, width: 220, height: SidebarMacRowView.expandedHeight))
        row.popoverAnimatesForTesting = false
        container.addSubview(row)
        let window = makeHostWindow(contentView: container, width: 260, height: 220)
        defer {
            row.dismissSummaryPopover()
            window.close()
        }

        // Open popover via secondary action without keeping focus on row
        let downEvent = try makeKeyEvent(keyCode: 125)
        #expect(row.handleKeyboardSecondaryAction(event: downEvent) == true)
        #expect(row.isPopoverShownForTesting == true)
        row.popoverRootViewForTesting?.updateTrackingAreas()
        let hasPopoverTrackingArea = !(row.popoverRootViewForTesting?.trackingAreas.isEmpty ?? true)
        #expect(hasPopoverTrackingArea == true)

        // Simulate pointer moving from row onto popover -> mouseExited on row must not dismiss
        row.mouseExited(with: try makeMouseExitEvent())
        row.simulatePopoverPointerPresenceForTesting(true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(row.isPopoverShownForTesting == true)

        // Once pointer leaves popover, dismissal completes
        row.simulatePopoverPointerPresenceForTesting(false)
        for _ in 0..<25 where row.isPopoverShownForTesting {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(row.isPopoverShownForTesting == false)
    }

    @MainActor
    @Test("SidebarMacRowView, popover, and SidebarView scale cleanly at 200% text scale while preserving footer and 62pt compact rail")
    func sidebarMacRowAndPopoverTextScale200Percent() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: DesignTokens.sidebarDefaultWidth, height: 540))
        let window = makeHostWindow(contentView: sidebar, width: DesignTokens.sidebarDefaultWidth, height: 540)
        defer {
            sidebar.macStatusRowForTesting.dismissSummaryPopover()
            window.close()
        }
        sidebar.layoutSubtreeIfNeeded()

        let macRow = sidebar.macStatusRowForTesting
        macRow.popoverAnimatesForTesting = false
        #expect((macRow as AnyObject) is any TextScaleResponsive)
        #expect(macRow.frame.height == SidebarMacRowView.expandedHeight)

        let downEvent = try makeKeyEvent(keyCode: 125)
        _ = macRow.handleKeyboardSecondaryAction(event: downEvent)
        let basePopoverSize = try #require(macRow.popoverContentSizeForTesting)

        DesignTokens.configureTextScale(2.0)
        DesignTokens.refreshFonts(in: sidebar)
        sidebar.layoutSubtreeIfNeeded()

        #expect(macRow.frame.height == SidebarMacRowView.scaledExpandedHeight(for: 2.0))
        #expect(macRow.frame.height > SidebarMacRowView.expandedHeight)
        #expect(macRow.frame.minY >= sidebar.searchTriggerButtonForTesting.frame.maxY)
        #expect(!macRow.frame.intersects(sidebar.searchTriggerButtonForTesting.frame))
        #expect(!macRow.frame.intersects(sidebar.scrollViewForTesting.frame))

        let scaledPopoverSize = try #require(macRow.popoverContentSizeForTesting)
        #expect(scaledPopoverSize.height > basePopoverSize.height)
        #expect(scaledPopoverSize.width > basePopoverSize.width)

        // Compact 62pt rail preserves non-overlapping layout at 200% scale
        sidebar.frame = NSRect(x: 0, y: 0, width: DesignTokens.sidebarCompactRailWidth, height: 540)
        sidebar.setCompactRail(true)
        sidebar.layoutSubtreeIfNeeded()
        #expect(macRow.isCompactMode == true)
        #expect(macRow.frame.height == SidebarMacRowView.scaledCompactHeight(for: 2.0))
        #expect(macRow.frame.minY >= sidebar.searchTriggerButtonForTesting.frame.maxY)
        #expect(!macRow.frame.intersects(sidebar.searchTriggerButtonForTesting.frame))
        #expect(!macRow.frame.intersects(sidebar.scrollViewForTesting.frame))
    }

    @MainActor
    @Test("AboutThisMacView accepts first responder, scrolls via keyboard keys, and builds visual-order GotooKeyViewLoop")
    func aboutThisMacFocusScrollingAndKeyViewLoop() throws {
        _ = NSApplication.shared
        let prevFKA = GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting
        defer { GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = prevFKA }
        GotooKeyboardNavigation.fullKeyboardAccessOverrideForTesting = true

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 760, height: 260))
        let window = makeHostWindow(contentView: browser, width: 760, height: 260)
        defer { window.close() }

        browser.update(pane: PaneState(currentURL: AboutMacLocationURL.overviewURL))
        let aboutView = browser.aboutThisMacView
        aboutView.applySnapshot(makeSampleSnapshot())
        browser.layoutSubtreeIfNeeded()

        // FileBrowserView.focusContentView hands off first responder to AboutThisMacView
        #expect(aboutView.acceptsFirstResponder == true)
        #expect(aboutView.canBecomeKeyView == true)
        browser.focusContentView()
        #expect(window.firstResponder === aboutView)

        // Key-view loop follows visual order in Mac Pass mode
        aboutView.setLayoutMode(.macPass)
        #expect(aboutView.nextKeyView === aboutView.layoutModePillForTesting)
        #expect(aboutView.layoutModePillForTesting.nextKeyView === aboutView.hideNamesButtonForTesting)
        #expect(aboutView.hideNamesButtonForTesting.nextKeyView === aboutView.copyAsTextButtonForTesting)
        #expect(aboutView.copyAsTextButtonForTesting.nextKeyView === aboutView.refreshButtonForTesting)
        #expect(aboutView.refreshButtonForTesting.nextKeyView === aboutView.copyPictureButtonForTesting)
        #expect(aboutView.copyPictureButtonForTesting.nextKeyView === aboutView.savePNGButtonForTesting)
        #expect(aboutView.savePNGButtonForTesting.nextKeyView === aboutView.shareButtonForTesting)
        #expect(aboutView.shareButtonForTesting.nextKeyView === aboutView)

        // Switching to Classic mode preserves visual-order key-view loop through header and Free Up Space
        aboutView.setLayoutMode(.classic)
        #expect(aboutView.nextKeyView === aboutView.layoutModePillForTesting)
        #expect(aboutView.layoutModePillForTesting.nextKeyView === aboutView.hideNamesButtonForTesting)
        #expect(aboutView.hideNamesButtonForTesting.nextKeyView === aboutView.copyAsTextButtonForTesting)
        #expect(aboutView.copyAsTextButtonForTesting.nextKeyView === aboutView.refreshButtonForTesting)
        #expect(aboutView.refreshButtonForTesting.nextKeyView === aboutView.freeUpSpaceButtonForTesting)
        #expect(aboutView.freeUpSpaceButtonForTesting.nextKeyView === aboutView)

        // Keyboard scrolling via Down, Up, Page Down, Page Up, Space, Shift+Space, End, and Home
        let clipView = aboutView.scrollViewForTesting.contentView
        #expect(clipView.bounds.origin.y == 0)

        aboutView.keyDown(with: try makeKeyEvent(keyCode: 125))  // Down Arrow
        let afterDown = clipView.bounds.origin.y
        #expect(afterDown > 0)

        aboutView.keyDown(with: try makeKeyEvent(keyCode: 126))  // Up Arrow
        #expect(clipView.bounds.origin.y < afterDown)

        aboutView.keyDown(with: try makeKeyEvent(keyCode: 121))  // Page Down
        let afterPageDown = clipView.bounds.origin.y
        #expect(afterPageDown > 0)

        aboutView.keyDown(with: try makeKeyEvent(keyCode: 116))  // Page Up
        #expect(clipView.bounds.origin.y < afterPageDown)

        aboutView.keyDown(with: try makeKeyEvent(characters: " ", keyCode: 49))  // Space
        let afterSpace = clipView.bounds.origin.y
        #expect(afterSpace > 0)

        aboutView.keyDown(with: try makeKeyEvent(characters: " ", modifiers: [.shift], keyCode: 49))  // Shift+Space
        #expect(clipView.bounds.origin.y < afterSpace)

        aboutView.keyDown(with: try makeKeyEvent(keyCode: 119))  // End
        let afterEnd = clipView.bounds.origin.y
        #expect(afterEnd > 0)

        aboutView.keyDown(with: try makeKeyEvent(keyCode: 115))  // Home
        #expect(clipView.bounds.origin.y == 0)
    }

    @MainActor
    @Test("AboutThisMacView exposes card .group landmarks, associated key-value labels, and 200% text-scale layout")
    func aboutThisMacLandmarksLabelsAndTextScale200Percent() {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let aboutView = AboutThisMacView(frame: NSRect(x: 0, y: 0, width: 820, height: 640))
        aboutView.applySnapshot(makeSampleSnapshot())
        aboutView.layoutSubtreeIfNeeded()

        #expect((aboutView as AnyObject) is any TextScaleResponsive)

        // All 8 cards (header + 7 sections) expose .group roles and localized titles
        let allCards = [aboutView.headerCardForTesting] + aboutView.sectionCardsForTesting
        #expect(allCards.count == 8)
        for card in allCards {
            #expect(card.isAccessibilityElement() == true)
            #expect(card.accessibilityRole() == .group)
            let label = card.accessibilityLabel() ?? ""
            #expect(!label.isEmpty)
        }

        // Every key-value row pairs its keyLabel with valueLabel via accessibilityTitleUIElement
        let pairs = aboutView.keyValueRowFieldsForTesting
        #expect(!pairs.isEmpty)
        for pair in pairs {
            let linked = (pair.value.accessibilityTitleUIElement() as AnyObject?) === pair.key
            #expect(linked == true)
            #expect(pair.value.accessibilityLabel() == pair.key.stringValue)
        }

        let baseHeaderH = aboutView.headerCardForTesting.frame.height
        let baseTitleH = aboutView.headerTitleLabelForTesting.frame.height
        let baseIdentityH = aboutView.headerIdentityLabelForTesting.frame.height
        let baseSectionHeights = aboutView.sectionCardsForTesting.map(\.frame.height)

        DesignTokens.configureTextScale(2.0)
        DesignTokens.refreshFonts(in: aboutView)
        aboutView.layoutSubtreeIfNeeded()

        #expect(aboutView.headerTitleLabelForTesting.frame.height >= 44)
        #expect(aboutView.headerTitleLabelForTesting.frame.height > baseTitleH)
        #expect(aboutView.headerIdentityLabelForTesting.frame.height >= 36)
        #expect(aboutView.headerIdentityLabelForTesting.frame.height > baseIdentityH)
        #expect(aboutView.headerCardForTesting.frame.height > baseHeaderH)

        let scaledSectionHeights = aboutView.sectionCardsForTesting.map(\.frame.height)
        for (baseH, scaledH) in zip(baseSectionHeights, scaledSectionHeights) {
            #expect(scaledH > baseH)
        }
    }

    @MainActor
    @Test("AboutThisMacView posts non-focus-stealing announcements on async load only when attached and visible")
    func aboutThisMacAsyncLoadAnnouncements() throws {
        _ = NSApplication.shared
        let poster = MockAnnouncementPoster()
        let scheduler = ManualAnnouncementScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            deduplicationWindow: 0
        )

        let aboutView = AboutThisMacView(frame: NSRect(x: 0, y: 0, width: 820, height: 640))
        aboutView.announcementService = service

        // Detached view must not announce
        let initialSnapshot = makeSampleSnapshot()
        aboutView.applySnapshot(initialSnapshot)
        scheduler.flushAll()
        #expect(poster.messages.isEmpty)

        // Attach to window while hidden -> must still not announce
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 640))
        let otherResponder = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        host.addSubview(otherResponder)
        host.addSubview(aboutView)
        aboutView.isHidden = true
        let window = makeHostWindow(contentView: host, width: 820, height: 640)
        defer { window.close() }

        _ = window.makeFirstResponder(otherResponder)
        aboutView.applySnapshot(initialSnapshot)
        scheduler.flushAll()
        #expect(poster.messages.isEmpty)

        // Unhide and apply snapshot -> announces without stealing focus from otherResponder
        aboutView.isHidden = false
        aboutView.applySnapshot(initialSnapshot)
        scheduler.flushAll()
        #expect(poster.messages.count == 1)
        let firstAnnouncement = try #require(poster.messages.first)
        #expect(firstAnnouncement.message.contains("Apple M3 Max"))
        #expect(firstAnnouncement.priority == .medium)
        #expect(window.firstResponder !== aboutView)

        // In-progress CLI package scan does not announce prematurely
        let scanningSoftware = SoftwareSnapshot(
            osVersionString: initialSnapshot.software.osVersionString,
            kernelVersion: initialSnapshot.software.kernelVersion,
            packageReport: nil,
            isLoadingPackages: true
        )
        aboutView.updateSoftware(scanningSoftware)
        scheduler.flushAll()
        #expect(poster.messages.count == 1)

        // Completed CLI package scan announces package total without stealing focus
        aboutView.updateSoftware(initialSnapshot.software)
        scheduler.flushAll()
        #expect(poster.messages.count == 2)
        let secondAnnouncement = try #require(poster.messages.last)
        #expect(secondAnnouncement.message.contains("50"))
        #expect(secondAnnouncement.priority == .medium)
        #expect(window.firstResponder !== aboutView)
    }

    @Test("SystemDiagnosticsSnapshot.checkupItems prioritizes critical and warning findings ahead of healthy items")
    func checkupItemsPrioritizesCriticalAndWarningAheadOfHealthy() {
        let healthySnapshot = makeSampleSnapshot(diskAvailableBytes: 250_000_000_000)
        let healthyItems = healthySnapshot.checkupItems()
        #expect(!healthyItems.isEmpty)
        let allHealthy = healthyItems.allSatisfy { $0.severity == .healthy }
        #expect(allHealthy == true)
        let hasFreeUpActionWhenHealthy = healthyItems.contains { $0.action == .freeUpSpace }
        #expect(hasFreeUpActionWhenHealthy == false)

        let urgentSnapshot = SystemDiagnosticsSnapshot(
            hostName: "Alices-MacBook-Pro",
            userName: "alice",
            disk: DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000, availableBytes: 70_000_000_000),
            battery: BatterySnapshot(hasBattery: true, chargePercent: 84, isCharging: true, isPluggedIn: true, conditionDescription: "Good"),
            memory: MemorySnapshot(
                physicalBytes: 32 * 1024 * 1024 * 1024,
                usedBytes: 30 * 1024 * 1024 * 1024,
                activeBytes: 18 * 1024 * 1024 * 1024,
                wiredBytes: 6 * 1024 * 1024 * 1024,
                compressedBytes: 6 * 1024 * 1024 * 1024,
                freeBytes: 2 * 1024 * 1024 * 1024,
                swapUsedBytes: 4 * 1024 * 1024 * 1024,
                swapTotalBytes: 4 * 1024 * 1024 * 1024,
                pressureLevel: .critical
            ),
            chipThermal: ChipThermalSnapshot(
                chipName: "Apple M3 Max",
                modelIdentifier: "Mac15,9",
                totalCores: 14,
                performanceCores: 10,
                efficiencyCores: 4,
                thermalState: .serious
            ),
            displays: [],
            security: SecuritySnapshot(fileVault: .disabled, firewall: .enabled, sip: .enabled, gatekeeper: .enabled),
            software: SoftwareSnapshot(osVersionString: "Version 15.3", kernelVersion: "24.3.0")
        )

        let urgentItems = urgentSnapshot.checkupItems()
        #expect(urgentItems.count == 5)
        // Severities must be strictly non-decreasing: critical (0) <= warning (1) <= healthy (2)
        for idx in 1..<urgentItems.count {
            #expect(urgentItems[idx - 1].severity <= urgentItems[idx].severity)
        }
        #expect(urgentItems.first?.category == .memory)
        #expect(urgentItems.first?.severity == .critical)
        #expect(urgentItems.last?.category == .battery)
        #expect(urgentItems.last?.severity == .healthy)

        let diskItem = urgentItems.first { $0.category == .startupDisk }
        #expect(diskItem?.severity == .warning)
        #expect(diskItem?.action == .freeUpSpace)

        let thermalItem = urgentItems.first { $0.category == .thermal }
        #expect(thermalItem?.severity == .warning)

        let securityItem = urgentItems.first { $0.category == .security }
        #expect(securityItem?.severity == .warning)
        #expect(securityItem?.detail.contains("FileVault") == true)
    }

    @MainActor
    @Test("MacPassCardRenderer produces valid @2x PNG data in light and dark themes with Hide Names redaction")
    func macPassCardRendererProduces2xPNGForLightAndDarkThemesWithRedaction() throws {
        _ = NSApplication.shared
        let snapshot = makeSampleSnapshot(diskAvailableBytes: 50_000_000_000)
        let lightTheme = ResolvedTheme.resolve(preset: .nordic, isDark: false)
        let darkTheme = ResolvedTheme.resolve(preset: .nordic, isDark: true)

        let lightRendered = try #require(MacPassCardRenderer.render(snapshot: snapshot, hideNames: false, theme: lightTheme))
        let darkRendered = try #require(MacPassCardRenderer.render(snapshot: snapshot, hideNames: false, theme: darkTheme))
        let redactedRendered = try #require(MacPassCardRenderer.render(snapshot: snapshot, hideNames: true, theme: lightTheme))

        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(lightRendered.pngData.prefix(8) == pngSignature)
        #expect(darkRendered.pngData.prefix(8) == pngSignature)
        #expect(redactedRendered.pngData.prefix(8) == pngSignature)

        #expect(lightRendered.pixelWidth == 1360)
        #expect(lightRendered.pixelHeight == 840)
        #expect(darkRendered.pixelWidth == 1360)
        #expect(darkRendered.pixelHeight == 840)

        #expect(lightRendered.pngData != darkRendered.pngData)
        #expect(lightRendered.pngData != redactedRendered.pngData)

        let unredactedFilename = MacPassCardRenderer.suggestedFilename(for: snapshot, hideNames: false)
        let redactedFilename = MacPassCardRenderer.suggestedFilename(for: snapshot, hideNames: true)
        #expect(unredactedFilename == "mac-pass-alices-macbook-pro.png")
        #expect(redactedFilename == "mac-pass-this-mac.png")
        #expect(!unredactedFilename.lowercased().contains("serial"))
        #expect(!redactedFilename.lowercased().contains("alice"))
    }

    @MainActor
    @Test("AboutThisMacView switches between Mac Pass and Classic, exports PNG via Copy/Save/Share, and persists layout mode")
    func aboutThisMacLayoutSwitcherExportActionsAndPersistence() throws {
        _ = NSApplication.shared
        let prevMode = AppState.shared.settings.aboutMacLayoutMode
        defer { AppState.shared.updateSettings { $0.aboutMacLayoutMode = prevMode } }

        // UserSettings Codable persistence for aboutMacLayoutMode
        var settings = UserSettings()
        #expect(settings.aboutMacLayoutMode == .macPass)
        settings.aboutMacLayoutMode = .classic
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.aboutMacLayoutMode == .classic)

        AppState.shared.updateSettings { $0.aboutMacLayoutMode = .macPass }
        let aboutView = AboutThisMacView(frame: NSRect(x: 0, y: 0, width: 920, height: 680))
        let urgentSnapshot = makeSampleSnapshot(diskAvailableBytes: 45_000_000_000)
        aboutView.applySnapshot(urgentSnapshot)
        aboutView.layoutSubtreeIfNeeded()

        #expect(aboutView.layoutMode == .macPass)
        #expect(aboutView.macPassContainerCardForTesting.isHidden == false)
        #expect(aboutView.checkupCardForTesting.isHidden == false)
        #expect(aboutView.sectionCardsForTesting.allSatisfy { $0.isHidden })

        // Checkup Free Up Space action is shown when disk >= 90% and wired to Smart Clean
        let checkupFreeBtn = try #require(aboutView.checkupFreeUpSpaceButtonForTesting)
        var smartCleanCalls = 0
        aboutView.onOpenSmartClean = { smartCleanCalls += 1 }
        checkupFreeBtn.performClick(nil)
        #expect(smartCleanCalls == 1)

        // Copy Picture writes PNG to NSPasteboard.general and invokes onCopiedPicture
        var copiedPictureBytes = 0
        aboutView.onCopiedPicture = { copiedPictureBytes = $0.count }
        let pastedPNG = try #require(aboutView.triggerCopyPictureForTesting())
        #expect(pastedPNG.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        #expect(copiedPictureBytes == pastedPNG.count)

        // Save as PNG writes PNG file and invokes onSavedPNG
        let saveURL = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-test-mac-pass-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: saveURL) }
        var savedURL: URL?
        aboutView.onSavedPNG = { savedURL = $0 }
        aboutView.savePanelHandlerForTesting = { _, suggestedName in
            #expect(suggestedName.hasSuffix(".png"))
            return saveURL
        }
        aboutView.triggerSavePNGForTesting()
        #expect(savedURL == saveURL)
        let savedData = try Data(contentsOf: saveURL)
        #expect(savedData.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))

        // Share creates NSSharingServicePicker anchored to shareButton and cleans up temp PNG after dismissal
        var sharedAnchorView: NSView?
        var sharedTempURL: URL?
        aboutView.sharePickerPresenterForTesting = { _, _, anchorView, tempURL in
            sharedAnchorView = anchorView
            sharedTempURL = tempURL
        }
        aboutView.triggerShareForTesting()
        #expect(sharedAnchorView === aboutView.shareButtonForTesting)
        let tempURL = try #require(sharedTempURL)
        #expect(FileManager.default.fileExists(atPath: tempURL.path) == true)
        aboutView.simulateSharePickerDismissedForTesting()
        #expect(FileManager.default.fileExists(atPath: tempURL.path) == false)

        // Switch to Classic mode via header switcher callback
        var reportedMode: AboutMacLayoutMode?
        aboutView.onLayoutModeChanged = { reportedMode = $0 }
        aboutView.setLayoutMode(.classic, notify: true)
        #expect(reportedMode == .classic)
        #expect(aboutView.layoutMode == .classic)
        #expect(aboutView.macPassContainerCardForTesting.isHidden == true)
        #expect(aboutView.checkupCardForTesting.isHidden == true)
        let allClassicVisible = aboutView.sectionCardsForTesting.allSatisfy { !$0.isHidden }
        #expect(allClassicVisible == true)
    }

    @MainActor
    @Test("AboutMacPassCanvasView exposes image role, localized Mac Pass label, loading value, full summary, and Hide Names redaction")
    func aboutMacPassCanvasVoiceOverSemanticsAndRedaction() throws {
        _ = NSApplication.shared
        let aboutView = AboutThisMacView(frame: NSRect(x: 0, y: 0, width: 920, height: 680))
        let canvas = aboutView.macPassCanvasViewForTesting

        #expect(canvas.isAccessibilityElement() == true)
        #expect(canvas.accessibilityRole() == .image)
        #expect(canvas.accessibilityLabel() == GotooL10n.text("aboutMac.layout.macPass", defaultValue: "Mac Pass"))
        #expect(canvas.accessibilityValue() as? String == GotooL10n.text("aboutMac.loading", defaultValue: "Loading diagnostics…"))

        let snapshot = makeSampleSnapshot(diskAvailableBytes: 250_000_000_000)
        aboutView.applySnapshot(snapshot)

        let expectedFull = MacPassCardRenderer.accessibilitySummary(snapshot: snapshot, hideNames: false)
        let fullValue = try #require(canvas.accessibilityValue() as? String)
        #expect(fullValue == expectedFull)
        #expect(fullValue.contains("Alices-MacBook-Pro"))
        #expect(fullValue.contains("alice@Alices-MacBook-Pro"))
        #expect(fullValue.contains("Mac15,9"))
        #expect(fullValue.contains("Apple M3 Max"))
        #expect(fullValue.contains("3456 × 2234 @2x"))
        #expect(fullValue.contains("Version 15.3"))
        #expect(fullValue.contains(GotooL10n.text("aboutMac.checkup.allHealthy", defaultValue: "All Checks Healthy")))
        #expect(!fullValue.lowercased().contains("serial"))

        aboutView.toggleHideNamesForTesting()
        let expectedRedacted = MacPassCardRenderer.accessibilitySummary(snapshot: snapshot, hideNames: true)
        let redactedValue = try #require(canvas.accessibilityValue() as? String)
        #expect(redactedValue == expectedRedacted)
        #expect(redactedValue.contains("this-mac"))
        #expect(redactedValue.contains("you@this-mac"))
        #expect(!redactedValue.contains("alice"))
        #expect(!redactedValue.contains("Alices-MacBook-Pro"))
        #expect(!redactedValue.lowercased().contains("serial"))
    }

    @MainActor
    @Test("AboutMacCheckupRowView exposes severity icon VoiceOver labels and achieves WCAG AA/AAA contrast across light and dark themes")
    func aboutMacCheckupSeverityAccessibilityAndContrast() throws {
        _ = NSApplication.shared

        // Decorative GotooCenteredSymbolView stays silent; labeled view exposes .image role and label
        let decorative = GotooCenteredSymbolView(symbol: "cpu", pointSize: 13)
        #expect(decorative.isAccessibilityElement() == false)
        decorative.accessibilityLabel = "Processor"
        #expect(decorative.isAccessibilityElement() == true)
        #expect(decorative.accessibilityRole() == .image)
        #expect((decorative as NSView).accessibilityLabel() == "Processor")
        decorative.accessibilityLabel = nil
        #expect(decorative.isAccessibilityElement() == false)

        let healthySnapshot = makeSampleSnapshot(diskAvailableBytes: 250_000_000_000)
        let warningSnapshot = makeSampleSnapshot(diskAvailableBytes: 50_000_000_000)
        let criticalSnapshot = SystemDiagnosticsSnapshot(
            hostName: "Alices-MacBook-Pro",
            userName: "alice",
            disk: DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 1_000_000_000_000, availableBytes: 70_000_000_000),
            battery: BatterySnapshot(hasBattery: true, chargePercent: 84, isCharging: true, isPluggedIn: true, conditionDescription: "Good"),
            memory: MemorySnapshot(
                physicalBytes: 32 * 1024 * 1024 * 1024,
                usedBytes: 30 * 1024 * 1024 * 1024,
                activeBytes: 18 * 1024 * 1024 * 1024,
                wiredBytes: 6 * 1024 * 1024 * 1024,
                compressedBytes: 6 * 1024 * 1024 * 1024,
                freeBytes: 2 * 1024 * 1024 * 1024,
                swapUsedBytes: 4 * 1024 * 1024 * 1024,
                swapTotalBytes: 4 * 1024 * 1024 * 1024,
                pressureLevel: .critical
            ),
            chipThermal: ChipThermalSnapshot(
                chipName: "Apple M3 Max",
                modelIdentifier: "Mac15,9",
                totalCores: 14,
                performanceCores: 10,
                efficiencyCores: 4,
                thermalState: .serious
            ),
            displays: [],
            security: SecuritySnapshot(fileVault: .disabled, firewall: .enabled, sip: .enabled, gatekeeper: .enabled),
            software: SoftwareSnapshot(osVersionString: "Version 15.3", kernelVersion: "24.3.0")
        )

        let aboutView = AboutThisMacView(frame: NSRect(x: 0, y: 0, width: 920, height: 680))
        aboutView.applySnapshot(criticalSnapshot)

        let rows = aboutView.checkupRowAccessibilityInfoForTesting
        let severities = Set(rows.map(\.severity))
        #expect(severities.contains(.critical))
        #expect(severities.contains(.warning))
        #expect(severities.contains(.healthy))

        for row in rows {
            #expect(row.iconView.isAccessibilityElement() == true)
            #expect(row.iconView.accessibilityRole() == .image)
            #expect(row.iconView.accessibilityLabel() == row.severity.localizedTitle)
        }

        let themes: [(theme: ResolvedTheme, minimumRatio: Double)] = [
            (ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: false), 4.5),
            (ResolvedTheme.resolve(preset: .classic, isDark: true, increasedContrast: false), 4.5),
            (ResolvedTheme.resolve(preset: .classic, isDark: false, increasedContrast: true), 7.0),
            (ResolvedTheme.resolve(preset: .classic, isDark: true, increasedContrast: true), 7.0),
        ]

        for entry in themes {
            let expectedBorderWidth = entry.theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline

            for badgeSnapshot in [healthySnapshot, warningSnapshot, criticalSnapshot] {
                aboutView.applySnapshot(badgeSnapshot)
                aboutView.applyCheckupThemeForTesting(entry.theme)
                let chip = aboutView.checkupBadgeChipColorsForTesting
                let badgeSurface = chip.background.composited(over: entry.theme.surfaceBackground)
                #expect(chip.foreground.wcagContrastRatio(over: badgeSurface) >= entry.minimumRatio)
                #expect(chip.borderWidth == expectedBorderWidth)
            }

            aboutView.applySnapshot(criticalSnapshot)
            aboutView.applyCheckupThemeForTesting(entry.theme)
            for row in aboutView.checkupRowAccessibilityInfoForTesting {
                let detailColor = try #require(row.detailLabel.textColor)
                #expect(detailColor.wcagContrastRatio(over: row.effectiveSurface) >= entry.minimumRatio)
                #expect(row.iconTintColor.wcagContrastRatio(over: row.effectiveSurface) >= entry.minimumRatio)
            }
        }
    }
}
