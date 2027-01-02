import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

@Suite("Accessibility Helpers and Forms Tests", .serialized)
struct AccessibilityHelpersAndFormsTests {

    @MainActor
    private func collectViews<T: NSView>(ofType type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let matched = root as? T {
            result.append(matched)
        }
        for subview in root.subviews {
            result.append(contentsOf: collectViews(ofType: type, in: subview))
        }
        return result
    }

    @MainActor
    private func collectEditableRawTextFields(in root: NSView, insideCapsule: Bool = false) -> [NSTextField] {
        var result: [NSTextField] = []
        let nowInsideCapsule = insideCapsule || (root is GotooCapsuleTextField) || (root is GotooCapsuleSearchField)
        if !nowInsideCapsule, let tf = root as? NSTextField, tf.isEditable {
            result.append(tf)
        }
        for subview in root.subviews {
            result.append(contentsOf: collectEditableRawTextFields(in: subview, insideCapsule: nowInsideCapsule))
        }
        return result
    }

    @MainActor
    private func assertAllControlsLabeled(
        in root: NSView,
        context: String,
        requireAtLeastOneControl: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let capsules = collectViews(ofType: GotooCapsuleTextField.self, in: root)
        let popups = collectViews(ofType: GotooPopUpButton.self, in: root)
        let tables = collectViews(ofType: NSTableView.self, in: root)
        let rawEditableFields = collectEditableRawTextFields(in: root)

        if requireAtLeastOneControl {
            #expect(
                capsules.count + popups.count + tables.count + rawEditableFields.count > 0,
                "\(context): expected at least one audited control",
                sourceLocation: sourceLocation
            )
        }

        for field in capsules {
            let label = field.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let innerLabel = field.textField.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(
                !field.isAccessibilityElement(),
                "\(context): GotooCapsuleTextField wrapper must not be an accessibility element",
                sourceLocation: sourceLocation
            )
            #expect(
                !label.isEmpty,
                "\(context): GotooCapsuleTextField (placeholder: \(field.placeholderString ?? "nil")) is missing accessibilityLabel",
                sourceLocation: sourceLocation
            )
            #expect(
                innerLabel == label,
                "\(context): inner textField accessibilityLabel should match wrapper forwarding",
                sourceLocation: sourceLocation
            )
        }

        for tf in rawEditableFields {
            let label = tf.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(
                !label.isEmpty,
                "\(context): editable NSTextField (placeholder: \(tf.placeholderString ?? "nil")) is missing accessibilityLabel",
                sourceLocation: sourceLocation
            )
        }

        for pop in popups {
            let label = pop.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(
                !label.isEmpty,
                "\(context): GotooPopUpButton (items: \(pop.items)) is missing accessibilityLabel",
                sourceLocation: sourceLocation
            )
            #expect(pop.accessibilityRole() == .popUpButton, sourceLocation: sourceLocation)
        }

        for table in tables {
            let label = table.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(
                !label.isEmpty,
                "\(context): NSTableView is missing accessibilityLabel",
                sourceLocation: sourceLocation
            )
        }
    }

    @MainActor
    @Test("GotooCapsuleTextField forwards accessibility for plain and secure variants")
    func testCapsuleTextFieldForwardsAccessibilityForPlainAndSecureVariants() {
        let plain = GotooCapsuleTextField(secure: false, frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        let plainTitle = NSTextField(labelWithString: "主机地址")
        #expect(!plain.isAccessibilityElement())

        plain.setAccessibilityLabel("主机地址")
        plain.setAccessibilityTitleUIElement(plainTitle)
        plain.setAccessibilityHelp("输入服务器域名或 IP")

        #expect(plain.accessibilityLabel() == "主机地址")
        #expect(plain.textField.accessibilityLabel() == "主机地址")
        #expect((plain.accessibilityTitleUIElement() as? NSObject) === plainTitle)
        #expect((plain.textField.accessibilityTitleUIElement() as? NSObject) === plainTitle)
        #expect(plain.accessibilityHelp() == "输入服务器域名或 IP")
        #expect(plain.textField.accessibilityHelp() == "输入服务器域名或 IP")

        plain.isEnabled = false
        #expect(plain.textField.isEnabled, "Visual WCAG AA contrast requires inner NSTextField.isEnabled == true")
        #expect(!plain.isAccessibilityEnabled())
        #expect(!plain.textField.isAccessibilityEnabled())
        plain.isEnabled = true
        #expect(plain.isAccessibilityEnabled())
        #expect(plain.textField.isAccessibilityEnabled())

        let secure = GotooCapsuleTextField(secure: true, frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        let secureTitle = NSTextField(labelWithString: "密码")
        #expect(!secure.isAccessibilityElement())
        #expect(secure.textField is NSSecureTextField)

        secure.stringValue = "SuperSecret123!"
        secure.setAccessibilityLabel("密码")
        secure.setAccessibilityTitleUIElement(secureTitle)
        secure.setAccessibilityHelp("密码将安全保存在系统钥匙串")

        #expect(secure.accessibilityLabel() == "密码")
        #expect(secure.textField.accessibilityLabel() == "密码")
        #expect((secure.accessibilityTitleUIElement() as? NSObject) === secureTitle)
        #expect((secure.textField.accessibilityTitleUIElement() as? NSObject) === secureTitle)
        #expect(secure.accessibilityHelp() == "密码将安全保存在系统钥匙串")
        #expect(secure.textField.accessibilityHelp() == "密码将安全保存在系统钥匙串")
        #expect(!(secure.accessibilityLabel() ?? "").contains("SuperSecret123!"))
        #expect(!(secure.accessibilityHelp() ?? "").contains("SuperSecret123!"))

        secure.isEnabled = false
        #expect(secure.textField.isEnabled)
        #expect(!secure.isAccessibilityEnabled())
        #expect(!secure.textField.isAccessibilityEnabled())
    }

    @MainActor
    @Test("GotooPopUpButton resolves title UI element and explicit accessibilityLabel")
    func testPopUpButtonResolvesTitleUIElementAndExplicitLabel() {
        let pop = GotooPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26))
        pop.setItems(["WebDAV", "SFTP", "SMB"], selectedIndex: 1)

        #expect(pop.isAccessibilityElement())
        #expect(pop.accessibilityRole() == .popUpButton)
        #expect(pop.accessibilityValue() as? String == "SFTP")

        let titleLabel = NSTextField(labelWithString: "协议")
        pop.setAccessibilityTitleUIElement(titleLabel)
        #expect(pop.accessibilityLabel() == "协议")

        pop.setAccessibilityLabel("远程连接协议")
        #expect(pop.accessibilityLabel() == "远程连接协议")
    }

    @MainActor
    @Test("Shared accessibility helpers associate labels, label tables, and format sidebar item labels")
    func testSharedAccessibilityHelpers() {
        let label = NSTextField(labelWithString: "连接名称")
        let field = GotooCapsuleTextField(frame: .zero)
        GotooAccessibilityHelpers.associateLabel(label, with: field)

        #expect((field.accessibilityTitleUIElement() as? NSObject) === label)
        #expect(field.accessibilityLabel() == "连接名称")
        #expect(field.textField.accessibilityLabel() == "连接名称")

        let table = NSTableView(frame: .zero)
        GotooAccessibilityHelpers.labelTable(table, label: "快捷键列表", help: "按回车编辑快捷键")
        #expect(table.accessibilityLabel() == "快捷键列表")
        #expect(table.accessibilityHelp() == "按回车编辑快捷键")

        let hiddenState = GotooL10n.text("a11y.state.hidden", defaultValue: "Hidden")
        let unavailableState = GotooL10n.text("a11y.state.unavailable", defaultValue: "Unavailable")
        let listSep = GotooL10n.text("common.listSeparator", defaultValue: ", ")
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: false, isUnavailable: false)
                == "文稿"
        )
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: true, isUnavailable: false)
                == GotooL10n.format("a11y.sidebarItemWithStateFormat", defaultValue: "%@ (%@)", "文稿", hiddenState)
        )
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: false, isUnavailable: true)
                == GotooL10n.format("a11y.sidebarItemWithStateFormat", defaultValue: "%@ (%@)", "文稿", unavailableState)
        )
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: true, isUnavailable: true)
                == GotooL10n.format(
                    "a11y.sidebarItemWithStateFormat",
                    defaultValue: "%@ (%@)",
                    "文稿",
                    "\(hiddenState)\(listSep)\(unavailableState)"
                )
        )
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(
                baseTitle: "dev-box",
                isHiddenItem: false,
                isUnavailable: true,
                isTailscaleRow: true
            ) == "dev-box"
        )
    }

    @MainActor
    @Test("Preferences window labels all setting rows, standalone fields, and tables")
    func testPreferencesWindowLabelsAllSettingRowsStandaloneFieldsAndTables() {
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }

        #expect(
            prefs.sidebarTableForTesting.accessibilityLabel()
                == GotooL10n.text("prefs.accessibility.categoryList", defaultValue: "Settings Categories")
        )

        for page in PreferencesPageID.allCases {
            prefs.showPage(page)
            guard let contentView = prefs.window?.contentView else {
                Issue.record("Missing contentView for preferences page \(page)")
                continue
            }
            assertAllControlsLabeled(in: contentView, context: "Preferences.\(page.rawValue)")
        }
    }

    @MainActor
    @Test("Auxiliary forms and tables expose programmatic accessibility names")
    func testAuxiliaryFormsAndTablesExposeProgrammaticNames() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-forms-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("sample.txt")
        try Data("hello".utf8).write(to: sampleFile)
        let sampleEntry = FileService.makeEntry(for: sampleFile)

        let prompt = TextPromptSheetController(title: "保存预置", message: "请输入预置名称")
        defer { prompt.close() }
        assertAllControlsLabeled(
            in: try #require(prompt.window?.contentView),
            context: "TextPromptSheetController",
            requireAtLeastOneControl: true
        )
        #expect(prompt.inputField.accessibilityLabel() == "保存预置")
        #expect(prompt.inputField.accessibilityHelp() == "请输入预置名称")

        let hashWC = FileHashWindowController(url: sampleFile)
        defer { hashWC.close() }
        assertAllControlsLabeled(
            in: try #require(hashWC.window?.contentView),
            context: "FileHashWindowController",
            requireAtLeastOneControl: true
        )

        let matchWC = MatchSelectWindowController()
        defer { matchWC.close() }
        assertAllControlsLabeled(
            in: try #require(matchWC.window?.contentView),
            context: "MatchSelectWindowController",
            requireAtLeastOneControl: true
        )

        let syncSelectWC = SyncSelectWindowController()
        defer { syncSelectWC.close() }
        assertAllControlsLabeled(
            in: try #require(syncSelectWC.window?.contentView),
            context: "SyncSelectWindowController",
            requireAtLeastOneControl: true
        )

        let compressWC = CompressOptionsWindowController(defaultName: "archive")
        defer { compressWC.close() }
        assertAllControlsLabeled(
            in: try #require(compressWC.window?.contentView),
            context: "CompressOptionsWindowController",
            requireAtLeastOneControl: true
        )

        let serverWC = ConnectServerWindowController()
        defer { serverWC.close() }
        assertAllControlsLabeled(
            in: try #require(serverWC.window?.contentView),
            context: "ConnectServerWindowController",
            requireAtLeastOneControl: true
        )

        let sshWC = SSHQuickConnectWindowController()
        defer { sshWC.close() }
        assertAllControlsLabeled(
            in: try #require(sshWC.window?.contentView),
            context: "SSHQuickConnectWindowController",
            requireAtLeastOneControl: true
        )

        let renameWC = BatchRenameWindowController(entries: [sampleEntry])
        defer { renameWC.close() }
        assertAllControlsLabeled(
            in: try #require(renameWC.window?.contentView),
            context: "BatchRenameWindowController",
            requireAtLeastOneControl: true
        )

        let cloudWC = CloudDriveWindowController()
        defer { cloudWC.close() }
        assertAllControlsLabeled(
            in: try #require(cloudWC.window?.contentView),
            context: "CloudDriveWindowController",
            requireAtLeastOneControl: true
        )

        let infoWC = FileInfoWindowController(entry: sampleEntry)
        defer { infoWC.close() }
        assertAllControlsLabeled(
            in: try #require(infoWC.window?.contentView),
            context: "FileInfoWindowController",
            requireAtLeastOneControl: true
        )

        let convertWC = ConvertImageWindowController(entries: [sampleEntry])
        defer { convertWC.close() }
        assertAllControlsLabeled(
            in: try #require(convertWC.window?.contentView),
            context: "ConvertImageWindowController",
            requireAtLeastOneControl: true
        )

        let folderSyncWC = FolderSyncWindowController(leftURL: tempDir, rightURL: tempDir)
        defer { folderSyncWC.close() }
        assertAllControlsLabeled(
            in: try #require(folderSyncWC.window?.contentView),
            context: "FolderSyncWindowController",
            requireAtLeastOneControl: true
        )

        let taskListWC = TaskListWindowController()
        defer { taskListWC.close() }
        assertAllControlsLabeled(
            in: try #require(taskListWC.window?.contentView),
            context: "TaskListWindowController",
            requireAtLeastOneControl: true
        )

        let archiveWC = ArchiveInspectorWindowController(archiveURL: sampleFile)
        defer { archiveWC.close() }
        assertAllControlsLabeled(
            in: try #require(archiveWC.window?.contentView),
            context: "ArchiveInspectorWindowController",
            requireAtLeastOneControl: true
        )

        let palette = CommandPaletteView()
        defer { palette.close() }
        assertAllControlsLabeled(
            in: try #require(palette.contentView),
            context: "CommandPaletteView",
            requireAtLeastOneControl: true
        )
        #expect(
            palette.tableForTesting.accessibilityLabel()
                == GotooL10n.text("commandPalette.table.a11y", defaultValue: "Command Palette Results")
        )

        let fontPicker = FontPickerPopoverController(mode: .ui, selectedFamily: "")
        fontPicker.loadViewIfNeeded()
        assertAllControlsLabeled(
            in: fontPicker.view,
            context: "FontPickerPopoverController",
            requireAtLeastOneControl: true
        )

        let db = try SQLiteDatabase(url: tempDir.appendingPathComponent("a11y.sqlite"))
        let inboxWC = AutoInboxRulesWindowController(engine: AutoInboxEngine(database: db), embedded: true)
        assertAllControlsLabeled(in: inboxWC.rootView, context: "AutoInboxRulesWindowController", requireAtLeastOneControl: true)

        let dedupeWC = DedupeStudioWindowController(directory: tempDir, precomputedGroups: [], embedded: true)
        assertAllControlsLabeled(in: dedupeWC.rootView, context: "DedupeStudioWindowController", requireAtLeastOneControl: true)

        let timelineWC = TransactionTimelineWindowController(journal: TransactionJournal(database: db), embedded: true)
        assertAllControlsLabeled(in: timelineWC.rootView, context: "TransactionTimelineWindowController", requireAtLeastOneControl: true)
    }

    @MainActor
    @Test("SidebarCellView announces hidden and unavailable states in compact and standard modes")
    func testSidebarCellViewAnnouncesHiddenAndUnavailableStatesInCompactAndStandardModes() {
        let hiddenNode = SidebarNode(
            id: "fav-hidden",
            kind: .location,
            title: "项目归档",
            iconName: "folder",
            isUnavailable: false,
            isHiddenItem: true
        )
        let unavailableNode = SidebarNode(
            id: "fav-unavailable",
            kind: .location,
            title: "外置硬盘",
            iconName: "externaldrive",
            isUnavailable: true,
            isHiddenItem: false
        )
        let bothNode = SidebarNode(
            id: "fav-both",
            kind: .location,
            title: "旧工作区",
            iconName: "folder",
            isUnavailable: true,
            isHiddenItem: true
        )

        let hiddenState = GotooL10n.text("a11y.state.hidden", defaultValue: "Hidden")
        let unavailableState = GotooL10n.text("a11y.state.unavailable", defaultValue: "Unavailable")
        let listSep = GotooL10n.text("common.listSeparator", defaultValue: ", ")
        let expectedHidden = GotooL10n.format("a11y.sidebarItemWithStateFormat", defaultValue: "%@ (%@)", "项目归档", hiddenState)
        let expectedUnavailable = GotooL10n.format("a11y.sidebarItemWithStateFormat", defaultValue: "%@ (%@)", "外置硬盘", unavailableState)
        let expectedBoth = GotooL10n.format(
            "a11y.sidebarItemWithStateFormat",
            defaultValue: "%@ (%@)",
            "旧工作区",
            "\(hiddenState)\(listSep)\(unavailableState)"
        )

        let standardCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        standardCell.configure(node: hiddenNode, selected: false, isCompactRail: false)
        #expect(standardCell.accessibilityLabel() == expectedHidden)

        standardCell.configure(node: unavailableNode, selected: false, isCompactRail: false)
        #expect(standardCell.accessibilityLabel() == expectedUnavailable)

        standardCell.configure(node: bothNode, selected: false, isCompactRail: false)
        #expect(standardCell.accessibilityLabel() == expectedBoth)

        let compactCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 48, height: 28))
        compactCell.configure(node: hiddenNode, selected: false, isCompactRail: true)
        #expect(compactCell.accessibilityLabel() == expectedHidden)

        compactCell.configure(node: unavailableNode, selected: false, isCompactRail: true)
        #expect(compactCell.accessibilityLabel() == expectedUnavailable)

        compactCell.configure(node: bothNode, selected: false, isCompactRail: true)
        #expect(compactCell.accessibilityLabel() == expectedBoth)
    }

    @MainActor
    private final class MockFontPickerPoster: AccessibilityAnnouncementPosting {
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
    private final class ManualFontPickerScheduler: AccessibilityAnnouncementScheduling {
        private final class Entry: AccessibilityScheduledWork {
            let id = UUID()
            let fireAt: Date
            let action: @MainActor @Sendable () -> Void
            var isCancelled = false

            init(fireAt: Date, action: @escaping @MainActor @Sendable () -> Void) {
                self.fireAt = fireAt
                self.action = action
            }

            func cancel() {
                isCancelled = true
            }
        }

        var now: Date = Date(timeIntervalSince1970: 1_700_000_000)
        private var entries: [Entry] = []

        func schedule(
            after delay: TimeInterval,
            action: @escaping @MainActor @Sendable () -> Void
        ) -> AccessibilityScheduledWork {
            let entry = Entry(fireAt: now.addingTimeInterval(max(0, delay)), action: action)
            entries.append(entry)
            return entry
        }

        func advance(by seconds: TimeInterval) {
            let target = now.addingTimeInterval(max(0, seconds))
            while true {
                let due =
                    entries
                    .filter { !$0.isCancelled && $0.fireAt <= target }
                    .sorted { $0.fireAt < $1.fireAt }
                guard let next = due.first else { break }
                entries.removeAll { $0.id == next.id }
                now = next.fireAt
                next.action()
            }
            now = target
            entries.removeAll { $0.isCancelled }
        }
    }

    @MainActor
    @Test("FontPickerPopoverController announces keyboard navigation and search counts, exposes row press, and updates preview strip accessibility")
    func testFontPickerVoiceOverAnnouncementsRowPressAndPreviewStrip() throws {
        _ = NSApplication.shared
        #expect(AccessibilityAnnouncementChannel.fontPicker.defaultDebounceInterval == 0.20)

        let poster = MockFontPickerPoster()
        let scheduler = ManualFontPickerScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { scheduler.now },
            deduplicationWindow: 0,
            isLowPriorityEnabled: { true }
        )

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        hostWindow.orderFront(nil)
        defer { hostWindow.orderOut(nil) }

        let anchor = GotooFontPickerButton(mode: .ui, frame: NSRect(x: 200, y: 500, width: 220, height: 26))
        hostWindow.contentView?.addSubview(anchor)

        let popover = FontPickerPopoverController(mode: .ui, selectedFamily: "")
        popover.announcementService = service
        defer { popover.closePopover() }

        // Initial queries before presentation must remain silent
        popover.applySearchQueryForTesting("")
        scheduler.advance(by: 0.5)
        #expect(poster.posted.isEmpty)

        // Presenting does not emit duplicate initial search announcements
        popover.present(from: anchor)
        #expect(popover.isShown)
        scheduler.advance(by: 0.5)
        #expect(poster.posted.isEmpty)

        // Search count announcement respects 0.20s debounce
        let sampleOption = try #require(popover.filteredOptionsForTesting.dropFirst().first)
        popover.applySearchQueryForTesting(sampleOption.familyName)
        scheduler.advance(by: 0.19)
        #expect(poster.posted.isEmpty)
        scheduler.advance(by: 0.02)
        #expect(poster.posted.count == 1)
        #expect(poster.posted.last?.priority == .medium)

        // Empty search state announcement includes query
        let missingQuery = "GotooNonExistentFontFamilyXYZ"
        popover.applySearchQueryForTesting(missingQuery)
        scheduler.advance(by: 0.25)
        #expect(poster.posted.count == 2)
        #expect(poster.posted.last?.message.contains(missingQuery) == true)

        // Restore full list and test keyboard Down/Up highlight announcements
        popover.applySearchQueryForTesting("")
        scheduler.advance(by: 0.25)
        let baselineCount = poster.posted.count
        let panel = try #require(popover.panelForTesting)
        let totalOptions = popover.filteredOptionsForTesting.count
        #expect(totalOptions >= 2)

        let downEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: "\u{F701}",
                charactersIgnoringModifiers: "\u{F701}",
                isARepeat: false,
                keyCode: 125
            ))
        panel.sendEvent(downEvent)
        #expect(popover.highlightedIndexForTesting == 1)
        scheduler.advance(by: 0.25)
        #expect(poster.posted.count == baselineCount + 1)
        let downMessage = try #require(poster.posted.last?.message)
        #expect(downMessage.contains(popover.filteredOptionsForTesting[1].displayName))
        #expect(downMessage.contains("2 of \(totalOptions)"))

        let upEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: "\u{F700}",
                charactersIgnoringModifiers: "\u{F700}",
                isARepeat: false,
                keyCode: 126
            ))
        panel.sendEvent(upEvent)
        #expect(popover.highlightedIndexForTesting == 0)
        scheduler.advance(by: 0.25)
        #expect(poster.posted.count == baselineCount + 2)
        let upMessage = try #require(poster.posted.last?.message)
        #expect(upMessage.contains(popover.filteredOptionsForTesting[0].displayName))
        #expect(upMessage.contains("Selected"))
        #expect(upMessage.contains("1 of \(totalOptions)"))

        // FontOptionRowCell exposes combined accessibility metadata and press activation
        var activatedFamily: String?
        popover.onSelectFont = { activatedFamily = $0 }
        let rowCell = try #require(
            popover.tableViewForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true) as? FontOptionRowCell
        )
        #expect(rowCell.isAccessibilityElement())
        #expect(rowCell.accessibilityRole() == .button)
        #expect(rowCell.isAccessibilitySelected())
        let rowLabel = try #require(rowCell.accessibilityLabel())
        #expect(rowLabel.contains(popover.filteredOptionsForTesting[0].displayName))
        #expect(rowLabel.contains("Selected"))

        // Pending announcement is cancelled when closing the popover
        panel.sendEvent(downEvent)
        let countBeforeClose = poster.posted.count
        #expect(rowCell.accessibilityPerformPress())
        #expect(activatedFamily == popover.filteredOptionsForTesting[0].familyName)
        #expect(!popover.isShown)
        scheduler.advance(by: 0.5)
        #expect(poster.posted.count == countBeforeClose)

        // GotooFontPreviewStripView exposes mode, font title, point size, and sample text
        let uiPreview = GotooFontPreviewStripView(mode: .ui, familyName: "", fontSize: 13, frame: NSRect(x: 0, y: 0, width: 400, height: 32))
        #expect(uiPreview.isAccessibilityElement())
        #expect(uiPreview.accessibilityRole() == .staticText)
        #expect(uiPreview.accessibilityLabel() == GotooL10n.text("fontPicker.preview.uiLabel", defaultValue: "Interface Font Preview"))
        let uiValue1 = try #require(uiPreview.accessibilityValue() as? String)
        #expect(uiValue1.contains(SystemFontCatalog.displayTitle(for: "", isTerminal: false)))
        #expect(uiValue1.contains("13 pt"))
        #expect(uiValue1.contains("AaBbCc"))

        uiPreview.familyName = sampleOption.familyName
        uiPreview.fontSize = 15
        let uiValue2 = try #require(uiPreview.accessibilityValue() as? String)
        #expect(uiValue2.contains(SystemFontCatalog.displayTitle(for: sampleOption.familyName, isTerminal: false)))
        #expect(uiValue2.contains("15 pt"))

        let terminalPreview = GotooFontPreviewStripView(mode: .terminal, familyName: "", fontSize: 12, frame: NSRect(x: 0, y: 0, width: 400, height: 32))
        #expect(terminalPreview.isAccessibilityElement())
        #expect(terminalPreview.accessibilityRole() == .staticText)
        #expect(terminalPreview.accessibilityLabel() == GotooL10n.text("fontPicker.preview.terminalLabel", defaultValue: "Terminal Font Preview"))
        let termValue = try #require(terminalPreview.accessibilityValue() as? String)
        #expect(termValue.contains("12 pt"))
        #expect(termValue.contains("$ ls -la"))
    }

    @MainActor
    @Test("Populated AutoInboxRulesWindowController exposes contextual row labels, 24pt+ targets, 200% reflow, and empty-prompt error")
    func populatedAutoInboxAccessibilityAndScaling() async throws {
        _ = NSApplication.shared
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }
        DesignTokens.configureTextScale(1.0)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-a11y-inbox-populated-\(UUID().uuidString)", isDirectory: true)
        let watchDir = tempDir.appendingPathComponent("Watch", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let invoiceFile = watchDir.appendingPathComponent("AWS_Invoice_2025.pdf")
        try Data("pdf".utf8).write(to: invoiceFile)

        let db = try SQLiteDatabase(url: tempDir.appendingPathComponent("a11y-populated.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let rule = WatchRuleCompiler.compile(
            prompt: "Archive PDF invoices in \(watchDir.path) by year to \(tempDir.path)/Finance/{YYYY}",
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule)
        _ = await engine.evaluateRule(rule)

        let panel = BottomAIPanelView(frame: NSRect(x: 0, y: 0, width: 760, height: BottomAIPanelView.defaultHeight))
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: BottomAIPanelView.defaultHeight),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.contentView = panel

        let inboxWC = AutoInboxRulesWindowController(engine: engine, embedded: true)
        let poster = MockFontPickerPoster()
        inboxWC.announcementService = AccessibilityAnnouncementService(poster: poster)
        panel.setMode(.inbox)
        panel.mountContentView(inboxWC.rootView, for: .inbox)
        panel.mountHeaderAccessory(inboxWC.embeddedHeaderAccessoryView, for: .inbox)
        inboxWC.applyScanErrorsForTesting(["Sample scan failure"], pending: 1)
        panel.layoutSubtreeIfNeeded()

        // 1. Audit populated Pending tab labels and >= 24pt targets
        assertAllControlsLabeled(in: inboxWC.rootView, context: "Populated AutoInbox Pending", requireAtLeastOneControl: true)
        let pendingCell = try #require(
            inboxWC.pendingTableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true)
        )
        pendingCell.layoutSubtreeIfNeeded()
        let pendingButtons = collectViews(ofType: GotooPillButton.self, in: pendingCell)
        #expect(pendingButtons.count == 2)
        for btn in pendingButtons {
            let label = btn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(label.contains("AWS_Invoice_2025.pdf"))
            #expect(btn.frame.width >= DesignTokens.minPointerTarget)
            #expect(btn.frame.height >= DesignTokens.minPointerTarget)
        }

        // 2. Audit populated Rules tab labels and >= 24pt targets
        inboxWC.switchTab(1)
        inboxWC.editRuleRowForTesting(0)
        panel.layoutSubtreeIfNeeded()

        let headerAndInputControls: [NSView] = [
            inboxWC.scanErrorsBtnForTesting,
            inboxWC.scanNowIconBtnForTesting,
            inboxWC.dismissAllIconBtnForTesting,
            inboxWC.approveAllBtnForTesting,
            inboxWC.tabSegForTesting,
            inboxWC.execModePopForTesting,
            inboxWC.cancelEditBtnForTesting,
            inboxWC.addRuleBtnForTesting,
        ]
        for control in headerAndInputControls {
            #expect(control.frame.height >= DesignTokens.minPointerTarget)
            if control === inboxWC.scanNowIconBtnForTesting || control === inboxWC.dismissAllIconBtnForTesting {
                #expect(control.frame.width >= DesignTokens.minPointerTarget)
            }
        }

        let ruleCell = try #require(
            inboxWC.rulesTableForTesting.view(atColumn: 0, row: 0, makeIfNecessary: true)
        )
        ruleCell.layoutSubtreeIfNeeded()
        let toggles = collectViews(ofType: GotooToggleSwitch.self, in: ruleCell)
        #expect(toggles.count == 1)
        let toggle = try #require(toggles.first)
        #expect(toggle.frame.width >= 36)
        #expect(toggle.frame.height >= DesignTokens.minPointerTarget)
        let expectedRuleName = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let toggleLabel = toggle.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(!toggleLabel.isEmpty)
        #expect(toggleLabel.contains(expectedRuleName))

        let ruleButtons = collectViews(ofType: GotooPillButton.self, in: ruleCell)
        #expect(ruleButtons.count == 3)
        for btn in ruleButtons {
            let label = btn.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(!label.isEmpty)
            #expect(label.contains(expectedRuleName))
            #expect(btn.frame.width >= DesignTokens.minPointerTarget)
            #expect(btn.frame.height >= DesignTokens.minPointerTarget)
        }

        // 3. Empty prompt submission shows inline error, announces .high, and keeps focus in promptField
        inboxWC.setPromptTextForTesting("   ")
        let countBeforeEmptySubmit = poster.posted.count
        inboxWC.triggerAddRuleForTesting()
        #expect(!inboxWC.astPreviewStripForTesting.isHidden)
        #expect(
            inboxWC.astPreviewTextForTesting
                == GotooL10n.text(
                    "autoInbox.error.emptyPrompt",
                    defaultValue: "Enter a rule description before adding a rule"
                )
        )
        #expect(inboxWC.promptFieldForTesting.showsValidationError == true)
        #expect(poster.posted.count == countBeforeEmptySubmit + 1)
        #expect(poster.posted.last?.priority == .high)
        let activeResponder = hostWindow.firstResponder
        let focusedPrompt =
            (activeResponder === inboxWC.promptFieldForTesting.textField)
            || ((activeResponder as? NSTextView)?.delegate as? NSTextField === inboxWC.promptFieldForTesting.textField)
        #expect(focusedPrompt)

        // 4. 200% text scale refreshes fonts, target heights, wrapping, and vertical preset stacking
        let baseAstFontPt = inboxWC.astPreviewLabelForTesting.font?.pointSize ?? 0
        DesignTokens.configureTextScale(2.0)
        panel.applyTextScale()
        inboxWC.applyTextScale()
        panel.frame = NSRect(x: 0, y: 0, width: 480, height: BottomAIPanelView.defaultHeight)
        panel.layoutSubtreeIfNeeded()

        #expect((inboxWC.astPreviewLabelForTesting.font?.pointSize ?? 0) > baseAstFontPt)
        #expect(inboxWC.astPreviewLabelForTesting.lineBreakMode == .byWordWrapping)
        #expect(inboxWC.astPreviewLabelForTesting.maximumNumberOfLines == 0)
        #expect(inboxWC.emptyRulesPresetStackForTesting.orientation == .vertical)
        #expect(inboxWC.tabSegForTesting.frame.height >= DesignTokens.scaledDimension(DesignTokens.minPointerTarget))
        #expect(inboxWC.execModePopForTesting.frame.height >= DesignTokens.scaledDimension(DesignTokens.minPointerTarget))
        #expect(inboxWC.addRuleBtnForTesting.frame.height >= DesignTokens.scaledDimension(DesignTokens.minPointerTarget))
    }
}
