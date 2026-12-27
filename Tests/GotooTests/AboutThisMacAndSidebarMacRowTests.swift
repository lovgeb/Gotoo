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
}
