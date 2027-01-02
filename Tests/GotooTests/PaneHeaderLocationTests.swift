import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("PaneHeaderBar Multi-Pane Location Label Tests", .serialized)
@MainActor
struct PaneHeaderLocationTests {

    @Test("compactLocationTitle resolves leaf names across local, remote, cloud, and archive paths")
    func compactLocationTitleResolution() {
        let localURL = URL(fileURLWithPath: "/tmp/workspace/Reports")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "/tmp/workspace/Reports", url: localURL) == "Reports")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "/tmp/workspace/Reports/", url: localURL) == "Reports")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "/", url: URL(fileURLWithPath: "/")) == "/")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "", url: localURL) == "Reports")

        // SFTP / FTP server paths
        let remoteURL = URL(string: "gotoo-remote://server/var/www/app")!
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "Prod:/var/www/app", url: remoteURL) == "app")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "Prod:/var/www/app/", url: remoteURL) == "app")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "Prod:/", url: remoteURL) == "Prod")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "/var/www/app", url: remoteURL) == "app")

        // Cloud drive breadcrumbs and fallback URLs
        let cloudURL = URL(string: "gotoo-cloud://gdrive/account/folder")!
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "Google Drive / Projects / Q4", url: cloudURL) == "Q4")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "Google Drive", url: cloudURL) == "Google Drive")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "gotoo-cloud://gdrive/account/Shared", url: cloudURL) == "Shared")

        // Read-only archive paths
        let archiveURL = ArchiveLocationURL.make(archiveURL: URL(fileURLWithPath: "/tmp/release.zip"), internalPath: "docs/assets")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "release.zip", url: archiveURL) == "release.zip")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "release.zip / docs/assets", url: archiveURL) == "assets")
        #expect(PaneHeaderBar.compactLocationTitle(displayPath: "release.zip / docs/assets/", url: archiveURL) == "assets")
    }

    @Test("Single-pane mode hides location indicator while multi-pane mode shows icon, folder name, tooltip, and active contrast")
    func singlePaneUnchangedAndMultiPaneLocationVisible() {
        _ = NSApplication.shared
        let theme = AppState.shared.resolvedTheme
        let leftURL = URL(fileURLWithPath: "/tmp/source-project/Alpha")
        let rightURL = URL(fileURLWithPath: "/tmp/destination-project/Beta")

        // Single-pane mode keeps location indicator hidden
        let singleBar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.paneHeaderHeight))
        singleBar.configure(
            url: leftURL,
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: false,
            isMaximized: false,
            syncOn: false,
            hasSelection: false,
            displayPath: leftURL.standardizedFileURL.path,
            locationSymbol: "folder",
            itemSummary: "12 项",
            canShowAIOrganize: true
        )
        singleBar.layoutSubtreeIfNeeded()
        #expect(singleBar.visibleLocationIconFrame == .zero)
        #expect(singleBar.visibleLocationLabelFrame == .zero)
        #expect(singleBar.visibleLocationTextForTesting.isEmpty)
        #expect(abs(singleBar.visibleStatsLabelFrame.minX - (DesignTokens.listPillInset + DesignTokens.listInnerPadding)) <= 1.0)

        // Multi-pane active pane: shows location indicator alongside transfer buttons
        let activeBar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.paneHeaderHeight))
        activeBar.configure(
            url: leftURL,
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false,
            hasSelection: true,
            displayPath: leftURL.standardizedFileURL.path,
            locationSymbol: "folder",
            itemSummary: "已选 2 项",
            canShowAIOrganize: true
        )
        activeBar.layoutSubtreeIfNeeded()
        #expect(activeBar.visibleLocationIconFrame.width > 0)
        #expect(activeBar.visibleLocationLabelFrame.width > 0)
        #expect(activeBar.visibleLocationTextForTesting == "Alpha")
        #expect(activeBar.locationSymbolForTesting == "folder")
        #expect(activeBar.locationTooltipForTesting == leftURL.standardizedFileURL.path)
        #expect(activeBar.locationIconViewForTesting.toolTip == leftURL.standardizedFileURL.path)
        #expect(activeBar.copyOtherButtonFrameForTesting.width >= DesignTokens.minPointerTarget)
        #expect(activeBar.moveOtherButtonFrameForTesting.width >= DesignTokens.minPointerTarget)
        #expect(activeBar.locationLabelForTesting.textColor == theme.inkPrimary)
        #expect((activeBar.locationLabelForTesting.layer?.borderWidth ?? 0) <= DesignTokens.strokeHairline)
        #expect((activeBar.locationIconViewForTesting.layer?.borderWidth ?? 0) <= DesignTokens.strokeHairline)

        // Multi-pane inactive pane: shows muted location indicator and full tooltip without transfer buttons
        let inactiveBar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 420, height: DesignTokens.paneHeaderHeight))
        inactiveBar.configure(
            url: rightURL,
            canBack: false,
            canForward: false,
            isActive: false,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false,
            hasSelection: false,
            displayPath: rightURL.standardizedFileURL.path,
            locationSymbol: "folder",
            itemSummary: "8 项",
            canShowAIOrganize: true
        )
        inactiveBar.layoutSubtreeIfNeeded()
        #expect(inactiveBar.visibleLocationIconFrame.width > 0)
        #expect(inactiveBar.visibleLocationLabelFrame.width > 0)
        #expect(inactiveBar.visibleLocationTextForTesting == "Beta")
        #expect(inactiveBar.locationTooltipForTesting == rightURL.standardizedFileURL.path)
        #expect(inactiveBar.copyOtherButtonFrameForTesting == .zero)
        #expect(inactiveBar.moveOtherButtonFrameForTesting == .zero)
        #expect(inactiveBar.locationLabelForTesting.textColor == theme.inkSecondary)
        #expect(inactiveBar.accessibilityLabel() == GotooL10n.text("paneHeader.a11y.statusBar", defaultValue: "Pane Status Bar"))
    }

    @Test("PaneView multi-pane configuration resolves local, remote, cloud, and archive symbols and preserves accessibility")
    func multiPaneAllLocationTypesViaPaneView() {
        _ = NSApplication.shared

        // 1. Local pane
        let localURL = URL(fileURLWithPath: "/tmp/local-docs/Notes")
        let localPane = PaneState(currentURL: localURL)
        let localView = PaneView(paneID: localPane.id)
        localView.frame = NSRect(x: 0, y: 0, width: 380, height: 280)
        localView.configure(pane: localPane, isActive: false, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        localView.layoutSubtreeIfNeeded()
        #expect(localView.header.visibleLocationTextForTesting == "Notes")
        #expect(localView.header.locationSymbolForTesting == "folder")
        #expect(localView.header.locationTooltipForTesting == localURL.standardizedFileURL.path)
        #expect(localView.accessibilityLabel()?.contains(localURL.standardizedFileURL.path) == true)

        // 2. Remote SFTP/FTP server pane
        let serverID = UUID()
        let remotePane = PaneState(
            currentURL: URL(string: "gotoo-remote://\(serverID.uuidString)/var/www/releases")!,
            activeServerID: serverID,
            remotePath: "/var/www/releases"
        )
        let remoteView = PaneView(paneID: remotePane.id)
        remoteView.frame = NSRect(x: 0, y: 0, width: 380, height: 280)
        remoteView.configure(pane: remotePane, isActive: false, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        remoteView.layoutSubtreeIfNeeded()
        #expect(remoteView.header.visibleLocationTextForTesting == "releases")
        #expect(remoteView.header.locationSymbolForTesting == "server.rack")
        #expect(remoteView.header.locationTooltipForTesting == "/var/www/releases")

        // 3. Cloud drive pane
        let cloudAccountID = UUID()
        let cloudPane = PaneState(
            currentURL: CloudLocationURL.make(provider: .googleDrive, accountID: cloudAccountID, remoteID: "q4"),
            activeCloudAccountID: cloudAccountID,
            cloudFolderID: "q4",
            cloudBreadcrumbs: [
                CloudBreadcrumb(id: "root", name: "Google Drive"),
                CloudBreadcrumb(id: "proj", name: "Projects"),
                CloudBreadcrumb(id: "q4", name: "Q4"),
            ]
        )
        let cloudView = PaneView(paneID: cloudPane.id)
        cloudView.frame = NSRect(x: 0, y: 0, width: 380, height: 280)
        cloudView.configure(pane: cloudPane, isActive: false, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        cloudView.layoutSubtreeIfNeeded()
        #expect(cloudView.header.visibleLocationTextForTesting == "Q4")
        #expect(cloudView.header.locationSymbolForTesting == "icloud.fill")
        #expect(cloudView.header.locationTooltipForTesting == "Google Drive / Projects / Q4")

        // 4. Writable ZIP archive pane
        let archiveFile = URL(fileURLWithPath: "/tmp/release.zip")
        let archivePane = PaneState(
            currentURL: ArchiveLocationURL.make(archiveURL: archiveFile, internalPath: "docs/assets"),
            activeArchiveURL: archiveFile,
            archiveInternalPath: "docs/assets"
        )
        let archiveView = PaneView(paneID: archivePane.id)
        archiveView.frame = NSRect(x: 0, y: 0, width: 380, height: 280)
        archiveView.configure(pane: archivePane, isActive: false, showHeader: true, isMultiPane: true, isMaximized: false, syncOn: false)
        archiveView.layoutSubtreeIfNeeded()
        #expect(archiveView.header.visibleLocationTextForTesting == "assets")
        #expect(archiveView.header.locationSymbolForTesting == "doc.zipper")
        #expect(archiveView.header.locationTooltipForTesting == "release.zip / docs/assets")
        #expect(archiveView.header.isShowingWritableArchiveBadge == true)
        #expect(archiveView.header.isShowingReadOnlyArchiveBadge == false)
    }

    @Test("Multi-pane narrow-width layout prevents overlaps and keeps location label visible as stats and organize collapse")
    func narrowWidthLayoutPriorityAndZeroOverlap() {
        _ = NSApplication.shared
        let longFolderURL = URL(fileURLWithPath: "/tmp/workspace/VeryLongProjectDestinationFolder2026")
        let bar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 440, height: DesignTokens.paneHeaderHeight))

        let widths: [CGFloat] = [440, 320, 260, 230, 190, 160]
        for isActive in [true, false] {
            for width in widths {
                bar.frame = NSRect(x: 0, y: 0, width: width, height: DesignTokens.paneHeaderHeight)
                bar.configure(
                    url: longFolderURL,
                    canBack: false,
                    canForward: false,
                    isActive: isActive,
                    isMultiPane: true,
                    isMaximized: false,
                    syncOn: false,
                    hasSelection: isActive,
                    displayPath: longFolderURL.standardizedFileURL.path,
                    locationSymbol: "folder",
                    itemSummary: "24 项",
                    canShowAIOrganize: true
                )
                bar.layoutSubtreeIfNeeded()

                let frames: [NSRect] = [
                    bar.visibleLocationIconFrame,
                    bar.visibleLocationLabelFrame,
                    bar.visibleStatsLabelFrame,
                    bar.visibleAIOrganizeButtonFrame,
                    bar.copyOtherButtonFrameForTesting,
                    bar.moveOtherButtonFrameForTesting,
                    bar.splitLayoutButtonForTesting.isHidden ? .zero : bar.splitLayoutButtonForTesting.frame,
                    bar.maxButtonFrameForTesting,
                    bar.closeButtonFrameForTesting,
                ].filter { $0.width > 0 && $0.height > 0 }

                // Every visible subview stays inside bounds and never overlaps another visible subview
                for idx in frames.indices {
                    let f = frames[idx]
                    #expect(f.minX >= 0)
                    #expect(f.maxX <= width + 0.5)
                    for otherIdx in (idx + 1)..<frames.count {
                        #expect(!f.intersects(frames[otherIdx]))
                    }
                }

                // Ordering invariant when both location and stats are visible
                if bar.visibleLocationLabelFrame.width > 0 && bar.visibleStatsLabelFrame.width > 0 {
                    #expect(bar.visibleLocationIconFrame.maxX < bar.visibleLocationLabelFrame.minX)
                    #expect(bar.visibleLocationLabelFrame.maxX < bar.visibleStatsLabelFrame.minX)
                }
            }
        }

        // At narrow active split width (230pt), organize collapses to icon-only, stats hides, and location label stays visible
        bar.frame = NSRect(x: 0, y: 0, width: 230, height: DesignTokens.paneHeaderHeight)
        bar.configure(
            url: longFolderURL,
            canBack: false,
            canForward: false,
            isActive: true,
            isMultiPane: true,
            isMaximized: false,
            syncOn: false,
            hasSelection: true,
            displayPath: longFolderURL.standardizedFileURL.path,
            locationSymbol: "folder",
            itemSummary: "24 项",
            canShowAIOrganize: true
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.aiOrganizeButtonForTesting.compactIconOnly == true)
        #expect(bar.visibleStatsLabelFrame == .zero)
        #expect(bar.visibleLocationIconFrame.width > 0)
        #expect(bar.visibleLocationLabelFrame.width > 0)
        #expect(bar.visibleLocationLabelFrame.maxX < bar.visibleAIOrganizeButtonFrame.minX)
    }

    @Test("PaneHeaderBar multi-pane location icon and label preserve Retina 2x optical alignment")
    func multiPaneLocationRetina2xOpticalAlignment() throws {
        func verticalSpan2x(in rep: NSBitmapImageRep, xMinPt: CGFloat, xMaxPt: CGFloat, yPadPt: CGFloat = 4, bgPt: NSPoint) throws -> (
            minY: Double, maxY: Double, midY: Double
        ) {
            let scale = Double(rep.pixelsHigh) / Double(rep.size.height)
            let data = try #require(rep.bitmapData)
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            let bx = min(rep.pixelsWide - 1, max(0, Int(round(bgPt.x * scale))))
            let by = min(rep.pixelsHigh - 1, max(0, Int(round(bgPt.y * scale))))
            let bgOff = by * bpr + bx * spp
            let bgR = Int(data[bgOff])
            let bgG = Int(data[bgOff + 1])
            let bgB = Int(data[bgOff + 2])

            let xLo = max(0, Int(floor(xMinPt * scale)))
            let xHi = min(rep.pixelsWide - 1, Int(ceil(xMaxPt * scale)))
            let yLo = max(0, Int(floor(yPadPt * scale)))
            let yHi = min(rep.pixelsHigh - 1, rep.pixelsHigh - 1 - Int(floor(yPadPt * scale)))
            var lo = Int.max
            var hi = Int.min
            for x in xLo...xHi {
                for y in yLo...yHi {
                    let off = y * bpr + x * spp
                    let diff = abs(Int(data[off]) - bgR) + abs(Int(data[off + 1]) - bgG) + abs(Int(data[off + 2]) - bgB)
                    if diff > 90 && data[off + 3] > 60 {
                        lo = min(lo, y)
                        hi = max(hi, y)
                    }
                }
            }
            #expect(lo <= hi)
            let normLo = Double(lo) / (scale / 2.0)
            let normHi = Double(hi) / (scale / 2.0)
            return (normLo, normHi, (normLo + normHi) / 2.0)
        }

        let headerBar = PaneHeaderBar(frame: NSRect(x: 0, y: 0, width: 520, height: DesignTokens.paneHeaderHeight))
        let testURL = URL(fileURLWithPath: "/tmp/workspace/Reports")

        for tier in [TypographyTier.standard, TypographyTier.compact] {
            headerBar.setTypographyTier(tier)
            headerBar.configure(
                url: testURL,
                canBack: false,
                canForward: false,
                isActive: true,
                isMultiPane: true,
                isMaximized: false,
                syncOn: false,
                hasSelection: false,
                displayPath: testURL.standardizedFileURL.path,
                locationSymbol: "folder",
                itemSummary: "18 项",
                canShowAIOrganize: true
            )
            headerBar.layoutSubtreeIfNeeded()

            let win = NSWindow(contentRect: headerBar.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = headerBar
            headerBar.layoutSubtreeIfNeeded()

            let rep = try #require(headerBar.bitmapImageRepForCachingDisplay(in: headerBar.bounds))
            headerBar.cacheDisplay(in: headerBar.bounds, to: rep)

            let iconF = headerBar.visibleLocationIconFrame
            let locF = headerBar.visibleLocationLabelFrame
            let statsF = headerBar.visibleStatsLabelFrame
            let iconSpan = try verticalSpan2x(in: rep, xMinPt: iconF.minX, xMaxPt: iconF.maxX, yPadPt: 5, bgPt: NSPoint(x: 4, y: 15))
            let locSpan = try verticalSpan2x(in: rep, xMinPt: locF.minX, xMaxPt: locF.maxX, yPadPt: 5, bgPt: NSPoint(x: 4, y: 15))
            let statsSpan = try verticalSpan2x(in: rep, xMinPt: statsF.minX, xMaxPt: statsF.maxX, yPadPt: 5, bgPt: NSPoint(x: 4, y: 15))
            #expect(abs(iconSpan.midY - locSpan.midY) <= 1.0)
            #expect(abs(locSpan.midY - statsSpan.midY) <= 1.0)
        }
    }
}
