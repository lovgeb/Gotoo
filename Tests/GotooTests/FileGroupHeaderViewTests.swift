import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("FileGroupHeaderView Tests", .serialized)
struct FileGroupHeaderViewTests {

    @MainActor
    private func makeHostedWindow(width: CGFloat = 680, height: CGFloat = 320) -> NSWindow {
        _ = NSApplication.shared
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        return win
    }

    @MainActor
    private func findFirst<T: NSView>(ofType type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for sub in view.subviews {
            if let found = findFirst(ofType: type, in: sub) { return found }
        }
        return nil
    }

    @MainActor
    private func makeSamplePDFEntry() -> FileEntry {
        FileEntry(
            url: URL(fileURLWithPath: "/tmp/sample.pdf"),
            isDirectory: false,
            fileSize: 1024,
            localizedKind: "Adobe PDF (.pdf)"
        )
    }

    @MainActor
    private func dequeueIconHeader(
        from iconsView: FileIconsView,
        collection: NSCollectionView,
        width: CGFloat
    ) -> FileGroupHeaderView? {
        let indexPath = IndexPath(item: 0, section: 0)
        let view: NSView
        if let live = collection.supplementaryView(
            forElementKind: NSCollectionView.elementKindSectionHeader,
            at: indexPath
        ) {
            view = live
        } else {
            view = iconsView.collectionView(
                collection,
                viewForSupplementaryElementOfKind: NSCollectionView.elementKindSectionHeader,
                at: indexPath
            )
            view.frame = NSRect(x: 0, y: 0, width: width, height: 30)
        }
        view.layoutSubtreeIfNeeded()
        return view as? FileGroupHeaderView
    }

    @MainActor
    @Test("List, icon, and column group headers use shared FileGroupHeaderView with non-clipping titles and expected margins")
    func allThreeModesRenderSharedHeaderWithoutClippingAndWithExpectedMargins() throws {
        let entry = makeSamplePDFEntry()
        let expectedListLeft = DesignTokens.listPillInset + DesignTokens.listInnerPadding
        let expectedListRight = DesignTokens.listPillInset

        // 1. FileListView
        let listWin = makeHostedWindow()
        defer { listWin.close() }
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        listWin.contentView?.addSubview(listView)
        listView.setEntries([entry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        listWin.layoutIfNeeded()
        listView.layoutSubtreeIfNeeded()

        let listTable = try #require(findFirst(ofType: NSTableView.self, in: listView))
        listTable.reloadData()
        listTable.layoutSubtreeIfNeeded()
        let listHeader = try #require(
            listTable.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileGroupHeaderView
        )
        listHeader.layoutSubtreeIfNeeded()

        let listNeededW =
            listHeader.titleLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 24)
            ).width ?? 0
        #expect(listHeader.titleLabel.stringValue == "Adobe PDF (.pdf)")
        #expect(listHeader.countLabel.stringValue == "1")
        #expect(listHeader.titleLabel.frame.width >= ceil(listNeededW))
        #expect(listHeader.titleLabel.frame.minX == expectedListLeft)
        #expect(listHeader.horizontalInsets == .list)
        if !listHeader.line.isHidden {
            #expect(abs((listHeader.bounds.width - listHeader.line.frame.maxX) - expectedListRight) < 0.01)
        }

        // 2. FileIconsView
        let iconWin = makeHostedWindow()
        defer { iconWin.close() }
        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        iconWin.contentView?.addSubview(iconsView)
        iconsView.setEntries([entry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        iconWin.layoutIfNeeded()
        iconsView.layoutSubtreeIfNeeded()

        let collection = try #require(findFirst(ofType: NSCollectionView.self, in: iconsView))
        collection.reloadData()
        collection.layoutSubtreeIfNeeded()
        let iconHeader = try #require(dequeueIconHeader(from: iconsView, collection: collection, width: 680))

        let iconNeededW =
            iconHeader.titleLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 24)
            ).width ?? 0
        #expect(iconHeader.titleLabel.stringValue == "Adobe PDF (.pdf)")
        #expect(iconHeader.countLabel.stringValue == "1")
        #expect(iconHeader.titleLabel.frame.width >= ceil(iconNeededW))
        #expect(iconHeader.titleLabel.frame.minX == 14)
        #expect(iconHeader.horizontalInsets == .icons)
        if !iconHeader.line.isHidden {
            #expect(abs((iconHeader.bounds.width - iconHeader.line.frame.maxX) - 14) < 0.01)
        }

        // 3. FileColumnsView
        let colWin = makeHostedWindow()
        defer { colWin.close() }
        let columnsView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        colWin.contentView?.addSubview(columnsView)
        columnsView.setEntries([entry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        colWin.layoutIfNeeded()
        columnsView.layoutSubtreeIfNeeded()

        let columnTable = try #require(findFirst(ofType: NSTableView.self, in: columnsView))
        columnTable.reloadData()
        columnTable.layoutSubtreeIfNeeded()
        let columnHeader = try #require(
            columnTable.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileGroupHeaderView
        )
        columnHeader.layoutSubtreeIfNeeded()

        let columnNeededW =
            columnHeader.titleLabel.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 24)
            ).width ?? 0
        #expect(columnHeader.titleLabel.stringValue == "Adobe PDF (.pdf)")
        #expect(columnHeader.countLabel.stringValue == "1")
        #expect(columnHeader.titleLabel.frame.width >= ceil(columnNeededW))
        #expect(columnHeader.titleLabel.frame.minX == expectedListLeft)
        #expect(columnHeader.horizontalInsets == .list)
        if !columnHeader.line.isHidden {
            #expect(abs((columnHeader.bounds.width - columnHeader.line.frame.maxX) - expectedListRight) < 0.01)
        }
    }

    @MainActor
    @Test("List, icon, and column group headers match scale.groupHeaderFont and scale.microMonoFont across all typography tiers")
    func groupHeadersMatchTypographyScaleAcrossAllTiers() throws {
        let entry = makeSamplePDFEntry()
        let tiers: [TypographyTier] = [.standard, .compact, .tight]

        let listWin = makeHostedWindow()
        defer { listWin.close() }
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        listWin.contentView?.addSubview(listView)
        listView.setEntries([entry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)

        let iconWin = makeHostedWindow()
        defer { iconWin.close() }
        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        iconWin.contentView?.addSubview(iconsView)
        iconsView.setEntries([entry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)

        let colWin = makeHostedWindow()
        defer { colWin.close() }
        let columnsView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        colWin.contentView?.addSubview(columnsView)
        columnsView.setEntries([entry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)

        let listTable = try #require(findFirst(ofType: NSTableView.self, in: listView))
        let iconCollection = try #require(findFirst(ofType: NSCollectionView.self, in: iconsView))
        let colTable = try #require(findFirst(ofType: NSTableView.self, in: columnsView))

        for tier in tiers {
            let scale = DesignTokens.typography(for: tier)

            listView.setTypographyTier(tier)
            listWin.layoutIfNeeded()
            listTable.reloadData()
            listTable.layoutSubtreeIfNeeded()
            let listHeader = try #require(
                listTable.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileGroupHeaderView
            )
            #expect(listHeader.titleLabel.font?.pointSize == scale.groupHeaderFont.pointSize)
            #expect(listHeader.countLabel.font?.pointSize == scale.microMonoFont.pointSize)

            iconsView.setTypographyTier(tier)
            iconWin.layoutIfNeeded()
            iconCollection.reloadData()
            iconCollection.layoutSubtreeIfNeeded()
            let iconHeader = try #require(dequeueIconHeader(from: iconsView, collection: iconCollection, width: 680))
            #expect(iconHeader.titleLabel.font?.pointSize == scale.groupHeaderFont.pointSize)
            #expect(iconHeader.countLabel.font?.pointSize == scale.microMonoFont.pointSize)

            columnsView.setTypographyTier(tier)
            colWin.layoutIfNeeded()
            colTable.reloadData()
            colTable.layoutSubtreeIfNeeded()
            let colHeader = try #require(
                colTable.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FileGroupHeaderView
            )
            #expect(colHeader.titleLabel.font?.pointSize == scale.groupHeaderFont.pointSize)
            #expect(colHeader.countLabel.font?.pointSize == scale.microMonoFont.pointSize)
        }
    }

    @MainActor
    @Test("FileGroupHeaderView centers 15pt badge across supported heights and clears state in prepareForReuse")
    func badgeVerticalCenteringAndPrepareForReuse() {
        let header = FileGroupHeaderView(frame: NSRect(x: 0, y: 0, width: 320, height: 22))
        header.configure(title: "Documents", count: 42, typographyTier: .compact, horizontalInsets: .icons)

        #expect(header.titleLabel.stringValue == "Documents")
        #expect(header.titleLabel.toolTip == "Documents")
        #expect(header.countLabel.stringValue == "42")
        #expect(header.horizontalInsets == .icons)

        for height in [CGFloat(22), CGFloat(24), CGFloat(26), CGFloat(30)] {
            header.frame = NSRect(x: 0, y: 0, width: 320, height: height)
            header.layoutSubtreeIfNeeded()
            #expect(header.countBadge.frame.height == 15)
            let expectedY = round(((height - 15) / 2) * 2) / 2
            #expect(header.countBadge.frame.minY == expectedY)
            #expect(header.countBadge.frame.minY >= 0)
            #expect(header.countBadge.frame.maxY <= height)
        }

        header.prepareForReuse()
        #expect(header.titleLabel.stringValue == "")
        #expect(header.titleLabel.toolTip == nil)
        #expect(header.countLabel.stringValue == "")
    }
}
