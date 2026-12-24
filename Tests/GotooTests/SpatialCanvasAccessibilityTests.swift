import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Spatial Canvas Accessibility Tests", .serialized)
@MainActor
struct SpatialCanvasAccessibilityTests {

    private final class RecordedAnnouncement {
        let message: String
        let priority: NSAccessibilityPriorityLevel
        let element: Any?

        init(message: String, priority: NSAccessibilityPriorityLevel, element: Any?) {
            self.message = message
            self.priority = priority
            self.element = element
        }
    }

    private final class MockAnnouncementPoster: AccessibilityAnnouncementPosting {
        var posted: [RecordedAnnouncement] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            posted.append(RecordedAnnouncement(message: message, priority: priority, element: element))
        }
    }

    private final class NoOpWork: AccessibilityScheduledWork {
        func cancel() {}
    }

    private final class ImmediateScheduler: AccessibilityAnnouncementScheduling {
        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            action()
            return NoOpWork()
        }
    }

    private func makeTempDir(prefix: String = "gotoo-spatial-a11y") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSampleEntries(in dir: URL, count: Int = 6) throws -> [FileEntry] {
        var urls: [URL] = []
        for idx in 0..<count {
            let fileURL = dir.appendingPathComponent("report_\(idx).pdf")
            try Data("sample-content-\(idx)".utf8).write(to: fileURL)
            urls.append(fileURL)
        }
        return FileService.loadEntries(at: dir)
    }

    private func makeKeyEvent(keyCode: UInt16, characters: String = "\r", modifiers: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )
    }

    // MARK: - 1. GotooAccessibilityProxyElement customActions & RelationMapCanvasView accessibilityChildren

    @Test("GotooAccessibilityProxyElement exposes optional customActions and defaults to nil")
    func proxyElementCustomActionsHook() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        let defaultProxy = GotooAccessibilityProxyElement(
            hostView: host,
            role: .button,
            localFrame: { host.bounds },
            label: { "Default" }
        )
        #expect(defaultProxy.accessibilityCustomActions() == nil)

        @MainActor
        final class BoolBox {
            var value = false
        }

        let invoked = BoolBox()
        let actionProxy = GotooAccessibilityProxyElement(
            hostView: host,
            role: .button,
            localFrame: { host.bounds },
            label: { "Actionable" },
            customActions: {
                [
                    NSAccessibilityCustomAction(name: "Run") {
                        MainActor.assumeIsolated {
                            invoked.value = true
                            return true
                        }
                    }
                ]
            }
        )
        let actions = actionProxy.accessibilityCustomActions() ?? []
        #expect(actions.count == 1)
        #expect(actions[0].name == "Run")
        let handled = actions[0].handler?() ?? false
        #expect(handled == true)
        #expect(invoked.value == true)
    }

    @Test("RelationMapCanvasView.accessibilityChildren exposes panPadContainer even when focus is nil and provides focus/open custom actions")
    func relationMapAccessibilityChildrenAndCustomActions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeSampleEntries(in: dir, count: 4)

        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        canvas.setSubmode(.relationMap)
        canvas.layoutSubtreeIfNeeded()

        let relationCanvas = canvas.relationCanvasForTesting
        let panPad = relationCanvas.panPadContainerForTesting

        // When focus is nil but panPadContainer is visible, panPadContainer must still be exposed.
        #expect(panPad.isHidden == false)
        let emptyChildren = relationCanvas.accessibilityChildren() ?? []
        let containsPanPadWhenEmpty = emptyChildren.contains { ($0 as AnyObject) === panPad }
        #expect(containsPanPadWhenEmpty == true)

        // Populate entries and verify node proxies + panPadContainer + custom actions.
        var openedEntries: [FileEntry] = []
        var requestedRelationTargets: [URL] = []
        canvas.onOpen = { openedEntries.append($0) }
        canvas.onRequestRelations = { entry, _ in requestedRelationTargets.append(entry.url) }

        canvas.setEntries(entries, directory: dir)
        canvas.layoutSubtreeIfNeeded()

        let populatedChildren = relationCanvas.accessibilityChildren() ?? []
        let containsPanPadWhenPopulated = populatedChildren.contains { ($0 as AnyObject) === panPad }
        #expect(containsPanPadWhenPopulated == true)

        let proxies = populatedChildren.compactMap { $0 as? GotooAccessibilityProxyElement }
        #expect(proxies.count >= 2)

        let openTitle = GotooL10n.text("menu.file.open", defaultValue: "Open")
        let focusTitle = GotooL10n.text("spatial.relation.action.focus", defaultValue: "Focus on item")

        // Focus proxy has Open action
        let focusActions = proxies[0].accessibilityCustomActions() ?? []
        let focusOpenAction = focusActions.first { $0.name == openTitle }
        #expect(focusOpenAction != nil)
        #expect(focusOpenAction?.handler?() == true)
        #expect(openedEntries.count == 1)

        // Neighbor proxy has Focus and Open actions
        let neighborActions = proxies[1].accessibilityCustomActions() ?? []
        let neighborFocusAction = neighborActions.first { $0.name == focusTitle }
        let neighborOpenAction = neighborActions.first { $0.name == openTitle }
        #expect(neighborFocusAction != nil)
        #expect(neighborOpenAction != nil)

        #expect(neighborOpenAction?.handler?() == true)
        #expect(openedEntries.count == 2)

        let beforeFocusRequests = requestedRelationTargets.count
        #expect(neighborFocusAction?.handler?() == true)
        #expect(requestedRelationTargets.count == beforeFocusRequests + 1)
    }

    // MARK: - 2. RelationMapCanvasView Keyboard Focus Ring & Default Contrast Hairline Borders

    @Test("RelationMapCanvasView toggles keyboard focus ring on responder changes and preserves 0.5pt unfocused card border")
    func relationMapKeyboardFocusRingAndBorders() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeSampleEntries(in: dir, count: 3)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        defer { window.orderOut(nil) }

        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        window.contentView = canvas
        canvas.setSubmode(.relationMap)
        canvas.layoutSubtreeIfNeeded()

        let relationCanvas = canvas.relationCanvasForTesting
        #expect(relationCanvas.requiresFullKeyboardAccess == false)
        #expect(relationCanvas.acceptsFirstResponder == true)
        #expect(relationCanvas.showsKeyboardFocusRing == false)

        // Keyboard focus (no mouse click event) enables focus ring state
        let became = window.makeFirstResponder(relationCanvas)
        #expect(became == true)
        #expect(relationCanvas.showsKeyboardFocusRing == true)

        // Drawing in empty focus state with keyboard focus must not crash
        relationCanvas.displayIfNeeded()

        // Drawing with populated nodes while focused must not crash
        canvas.setEntries(entries, directory: dir)
        canvas.layoutSubtreeIfNeeded()
        relationCanvas.displayIfNeeded()

        // Mouse click focus clearing removes spurious keyboard ring
        relationCanvas.clearKeyboardFocusRing()
        #expect(relationCanvas.showsKeyboardFocusRing == false)

        // Re-focus via keyboard then resign responder clears ring
        _ = window.makeFirstResponder(nil)
        _ = window.makeFirstResponder(relationCanvas)
        #expect(relationCanvas.showsKeyboardFocusRing == true)
        _ = window.makeFirstResponder(nil)
        #expect(relationCanvas.showsKeyboardFocusRing == false)

        // Default contrast mode preserves 0.5pt hairline borders on unfocused cards
        if !AppState.shared.resolvedTheme.isIncreasedContrast {
            #expect(relationCanvas.unfocusedCardBorderWidthForTesting == DesignTokens.strokeHairline)
        }
    }

    // MARK: - 3. ClusterItemButton Immediate Keyboard Open & >= 24pt Pointer Targets

    @Test("ClusterItemButton opens immediately on Return and VoiceOver custom action while keeping single-click select and >= 24pt targets")
    func clusterKeyboardActivationAndPointerTargetSizes() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeSampleEntries(in: dir, count: 6)

        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 720, height: 520))
        var selectedBatches: [[FileEntry]] = []
        var openedEntries: [FileEntry] = []
        canvas.onSelectionChanged = { selectedBatches.append($0) }
        canvas.onOpen = { openedEntries.append($0) }

        canvas.setStorageDegradedNotice("索引降级")
        canvas.setEntries(entries, directory: dir)
        canvas.layoutSubtreeIfNeeded()

        let retryBtn = canvas.storageRetryButtonForTesting
        #expect(retryBtn.frame.height >= DesignTokens.minPointerTargetSize)

        let cards = canvas.clusterCardViewsForTesting
        #expect(!cards.isEmpty)
        guard let card = cards.first else { return }
        card.layoutSubtreeIfNeeded()

        #expect(card.stashButtonForTesting.frame.height >= DesignTokens.minPointerTargetSize)
        if !card.materializeButtonForTesting.isHidden {
            #expect(card.materializeButtonForTesting.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(card.stashButtonForTesting.frame.maxX <= card.materializeButtonForTesting.frame.minX)
        }

        let rows = card.rowButtonsForTesting
        #expect(rows.count == 5)
        for row in rows {
            #expect(row.frame.height >= DesignTokens.minPointerTargetSize)
        }
        // Consecutive rows must have non-overlapping vertical pitch (non-flipped: upper row minY >= lower row maxY)
        for idx in 0..<(rows.count - 1) {
            #expect(rows[idx].frame.minY >= rows[idx + 1].frame.maxY)
        }

        // Single button click (without double-click mouse event) selects without opening
        let firstRow = rows[0]
        if let action = firstRow.action, let target = firstRow.target as? NSObject {
            _ = target.perform(action, with: firstRow)
        }
        #expect(selectedBatches.count == 1)
        #expect(openedEntries.isEmpty)

        // Pressing Return immediately opens the entry without doubleClickInterval timing
        if let returnEvent = makeKeyEvent(keyCode: 36, characters: "\r") {
            firstRow.keyDown(with: returnEvent)
        }
        #expect(openedEntries.count == 1)

        // Pressing Keypad Enter also opens immediately
        if let enterEvent = makeKeyEvent(keyCode: 76, characters: "\r") {
            firstRow.keyDown(with: enterEvent)
        }
        #expect(openedEntries.count == 2)

        // VoiceOver custom action opens the row
        let openTitle = GotooL10n.text("menu.file.open", defaultValue: "Open")
        let rowActions = firstRow.accessibilityCustomActions() ?? []
        let openAction = rowActions.first { $0.name == openTitle }
        #expect(openAction != nil)
        #expect(openAction?.handler?() == true)
        #expect(openedEntries.count == 3)
    }

    // MARK: - 4. TextScaleResponsive Scaling at 150% and 200% Without Clipping or Overlap

    @Test("SpatialCanvasView conforms to TextScaleResponsive and scales header, notice bar, and clusters at 150% and 200% in narrow panes")
    func textScaleResponsiveAndNarrowPaneLayout() throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let entries = try makeSampleEntries(in: dir, count: 6)

        DesignTokens.configureTextScale(1.0)
        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 340, height: 640))
        #expect(canvas is any TextScaleResponsive)

        canvas.setStorageDegradedNotice("SQLite 初始化失败，已降级为内存模式")
        canvas.setEntries(entries, directory: dir)
        canvas.layoutSubtreeIfNeeded()

        let baseHeaderH = canvas.headerBarForTesting.frame.height
        let baseNoticeH = canvas.storageNoticeBarForTesting.frame.height
        let baseCardH = canvas.clusterCardViewsForTesting.first?.preferredHeight ?? 0
        let baseRowH = canvas.clusterCardViewsForTesting.first?.rowButtonsForTesting.first?.frame.height ?? 0

        for scale in [CGFloat(1.5), CGFloat(2.0)] {
            DesignTokens.configureTextScale(scale)
            DesignTokens.refreshFonts(in: canvas)
            canvas.layoutSubtreeIfNeeded()

            let headerH = canvas.headerBarForTesting.frame.height
            let noticeH = canvas.storageNoticeBarForTesting.frame.height
            let retryBtn = canvas.storageRetryButtonForTesting
            let noticeLbl = canvas.storageNoticeLabelForTesting

            #expect(headerH > baseHeaderH)
            #expect(noticeH > baseNoticeH)
            #expect(retryBtn.frame.height >= DesignTokens.minPointerTargetSize)
            #expect(retryBtn.frame.height >= ceil(retryBtn.intrinsicContentSize.height))
            #expect(noticeLbl.frame.maxX <= retryBtn.frame.minX)

            if let card = canvas.clusterCardViewsForTesting.first {
                card.layoutSubtreeIfNeeded()
                #expect(card.preferredHeight > baseCardH)
                #expect(card.titleLabelForTesting.frame.height >= ceil(card.titleLabelForTesting.intrinsicContentSize.height))
                #expect(card.subtitleLabelForTesting.frame.height >= ceil(card.subtitleLabelForTesting.intrinsicContentSize.height))
                if let firstRow = card.rowButtonsForTesting.first {
                    #expect(firstRow.frame.height > baseRowH)
                    #expect(firstRow.frame.height >= DesignTokens.minPointerTargetSize)
                }
                if !card.materializeButtonForTesting.isHidden {
                    #expect(card.stashButtonForTesting.frame.maxX <= card.materializeButtonForTesting.frame.minX)
                    #expect(card.stashButtonForTesting.frame.height >= DesignTokens.minPointerTargetSize)
                    #expect(card.materializeButtonForTesting.frame.height >= DesignTokens.minPointerTargetSize)
                }
            }
        }
    }

    // MARK: - 5. Degraded Storage Notice Announcements via AccessibilityAnnouncementService

    @Test("setStorageDegradedNotice posts high-priority announcements once per distinct message and stays silent on duplicate or nil clear")
    func storageDegradedNoticeAnnouncements() {
        let poster = MockAnnouncementPoster()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: ImmediateScheduler(),
            nowProvider: { Date(timeIntervalSince1970: 1_700_000_000) },
            deduplicationWindow: 0
        )

        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        canvas.announcementService = service

        // First non-empty notice posts a .high priority announcement
        canvas.setStorageDegradedNotice("磁盘已满")
        #expect(canvas.isStorageNoticeHiddenForTesting == false)
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .high)
        #expect(poster.posted[0].message.contains("磁盘已满"))

        // Duplicate identical notice is suppressed
        canvas.setStorageDegradedNotice("磁盘已满")
        #expect(poster.posted.count == 1)

        // Clearing to nil or whitespace hides bar without posting
        canvas.setStorageDegradedNotice(nil)
        #expect(canvas.isStorageNoticeHiddenForTesting == true)
        #expect(poster.posted.count == 1)

        canvas.setStorageDegradedNotice("   ")
        #expect(canvas.isStorageNoticeHiddenForTesting == true)
        #expect(poster.posted.count == 1)

        // New distinct message posts a new .high priority announcement
        canvas.setStorageDegradedNotice("数据库损坏")
        #expect(canvas.isStorageNoticeHiddenForTesting == false)
        #expect(poster.posted.count == 2)
        #expect(poster.posted[1].priority == .high)
        #expect(poster.posted[1].message.contains("数据库损坏"))
    }
}
