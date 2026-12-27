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

        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: false, isUnavailable: false)
                == "文稿"
        )
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: true, isUnavailable: false)
                == "文稿（已隐藏）"
        )
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: false, isUnavailable: true)
                == "文稿（不可用）"
        )
        #expect(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: true, isUnavailable: true)
                == "文稿（已隐藏、不可用）"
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

        let standardCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        standardCell.configure(node: hiddenNode, selected: false, isCompactRail: false)
        #expect(standardCell.accessibilityLabel() == "项目归档（已隐藏）")

        standardCell.configure(node: unavailableNode, selected: false, isCompactRail: false)
        #expect(standardCell.accessibilityLabel() == "外置硬盘（不可用）")

        standardCell.configure(node: bothNode, selected: false, isCompactRail: false)
        #expect(standardCell.accessibilityLabel() == "旧工作区（已隐藏、不可用）")

        let compactCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 48, height: 28))
        compactCell.configure(node: hiddenNode, selected: false, isCompactRail: true)
        #expect(compactCell.accessibilityLabel() == "项目归档（已隐藏）")

        compactCell.configure(node: unavailableNode, selected: false, isCompactRail: true)
        #expect(compactCell.accessibilityLabel() == "外置硬盘（不可用）")

        compactCell.configure(node: bothNode, selected: false, isCompactRail: true)
        #expect(compactCell.accessibilityLabel() == "旧工作区（已隐藏、不可用）")
    }
}
