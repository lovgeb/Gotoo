import AppKit
import Foundation
import XCTest
@testable import GotooAI
@testable import GotooCore

final class AccessibilityHelpersAndFormsTests: XCTestCase {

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
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let capsules = collectViews(ofType: GotooCapsuleTextField.self, in: root)
        let popups = collectViews(ofType: GotooPopUpButton.self, in: root)
        let tables = collectViews(ofType: NSTableView.self, in: root)
        let rawEditableFields = collectEditableRawTextFields(in: root)

        if requireAtLeastOneControl {
            XCTAssertGreaterThan(
                capsules.count + popups.count + tables.count + rawEditableFields.count,
                0,
                "\(context): expected at least one audited control",
                file: file,
                line: line
            )
        }

        for field in capsules {
            let label = field.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let innerLabel = field.textField.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(
                field.isAccessibilityElement(),
                "\(context): GotooCapsuleTextField wrapper must not be an accessibility element",
                file: file,
                line: line
            )
            XCTAssertFalse(
                label.isEmpty,
                "\(context): GotooCapsuleTextField (placeholder: \(field.placeholderString ?? "nil")) is missing accessibilityLabel",
                file: file,
                line: line
            )
            XCTAssertEqual(
                innerLabel,
                label,
                "\(context): inner textField accessibilityLabel should match wrapper forwarding",
                file: file,
                line: line
            )
        }

        for tf in rawEditableFields {
            let label = tf.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(
                label.isEmpty,
                "\(context): editable NSTextField (placeholder: \(tf.placeholderString ?? "nil")) is missing accessibilityLabel",
                file: file,
                line: line
            )
        }

        for pop in popups {
            let label = pop.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(
                label.isEmpty,
                "\(context): GotooPopUpButton (items: \(pop.items)) is missing accessibilityLabel",
                file: file,
                line: line
            )
            XCTAssertEqual(pop.accessibilityRole(), .popUpButton, file: file, line: line)
        }

        for table in tables {
            let label = table.accessibilityLabel()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(
                label.isEmpty,
                "\(context): NSTableView is missing accessibilityLabel",
                file: file,
                line: line
            )
        }
    }

    @MainActor
    func testCapsuleTextFieldForwardsAccessibilityForPlainAndSecureVariants() {
        let plain = GotooCapsuleTextField(secure: false, frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        let plainTitle = NSTextField(labelWithString: "主机地址")
        XCTAssertFalse(plain.isAccessibilityElement())

        plain.setAccessibilityLabel("主机地址")
        plain.setAccessibilityTitleUIElement(plainTitle)
        plain.setAccessibilityHelp("输入服务器域名或 IP")

        XCTAssertEqual(plain.accessibilityLabel(), "主机地址")
        XCTAssertEqual(plain.textField.accessibilityLabel(), "主机地址")
        XCTAssertTrue((plain.accessibilityTitleUIElement() as? NSObject) === plainTitle)
        XCTAssertTrue((plain.textField.accessibilityTitleUIElement() as? NSObject) === plainTitle)
        XCTAssertEqual(plain.accessibilityHelp(), "输入服务器域名或 IP")
        XCTAssertEqual(plain.textField.accessibilityHelp(), "输入服务器域名或 IP")

        plain.isEnabled = false
        XCTAssertTrue(plain.textField.isEnabled, "Visual WCAG AA contrast requires inner NSTextField.isEnabled == true")
        XCTAssertFalse(plain.isAccessibilityEnabled())
        XCTAssertFalse(plain.textField.isAccessibilityEnabled())
        plain.isEnabled = true
        XCTAssertTrue(plain.isAccessibilityEnabled())
        XCTAssertTrue(plain.textField.isAccessibilityEnabled())

        let secure = GotooCapsuleTextField(secure: true, frame: NSRect(x: 0, y: 0, width: 220, height: 28))
        let secureTitle = NSTextField(labelWithString: "密码")
        XCTAssertFalse(secure.isAccessibilityElement())
        XCTAssertTrue(secure.textField is NSSecureTextField)

        secure.stringValue = "SuperSecret123!"
        secure.setAccessibilityLabel("密码")
        secure.setAccessibilityTitleUIElement(secureTitle)
        secure.setAccessibilityHelp("密码将安全保存在系统钥匙串")

        XCTAssertEqual(secure.accessibilityLabel(), "密码")
        XCTAssertEqual(secure.textField.accessibilityLabel(), "密码")
        XCTAssertTrue((secure.accessibilityTitleUIElement() as? NSObject) === secureTitle)
        XCTAssertTrue((secure.textField.accessibilityTitleUIElement() as? NSObject) === secureTitle)
        XCTAssertEqual(secure.accessibilityHelp(), "密码将安全保存在系统钥匙串")
        XCTAssertEqual(secure.textField.accessibilityHelp(), "密码将安全保存在系统钥匙串")
        XCTAssertFalse((secure.accessibilityLabel() ?? "").contains("SuperSecret123!"))
        XCTAssertFalse((secure.accessibilityHelp() ?? "").contains("SuperSecret123!"))

        secure.isEnabled = false
        XCTAssertTrue(secure.textField.isEnabled)
        XCTAssertFalse(secure.isAccessibilityEnabled())
        XCTAssertFalse(secure.textField.isAccessibilityEnabled())
    }

    @MainActor
    func testPopUpButtonResolvesTitleUIElementAndExplicitLabel() {
        let pop = GotooPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26))
        pop.setItems(["WebDAV", "SFTP", "SMB"], selectedIndex: 1)

        XCTAssertTrue(pop.isAccessibilityElement())
        XCTAssertEqual(pop.accessibilityRole(), .popUpButton)
        XCTAssertEqual(pop.accessibilityValue() as? String, "SFTP")

        let titleLabel = NSTextField(labelWithString: "协议")
        pop.setAccessibilityTitleUIElement(titleLabel)
        XCTAssertEqual(pop.accessibilityLabel(), "协议")

        pop.setAccessibilityLabel("远程连接协议")
        XCTAssertEqual(pop.accessibilityLabel(), "远程连接协议")
    }

    @MainActor
    func testSharedAccessibilityHelpers() {
        let label = NSTextField(labelWithString: "连接名称")
        let field = GotooCapsuleTextField(frame: .zero)
        GotooAccessibilityHelpers.associateLabel(label, with: field)

        XCTAssertTrue((field.accessibilityTitleUIElement() as? NSObject) === label)
        XCTAssertEqual(field.accessibilityLabel(), "连接名称")
        XCTAssertEqual(field.textField.accessibilityLabel(), "连接名称")

        let table = NSTableView(frame: .zero)
        GotooAccessibilityHelpers.labelTable(table, label: "快捷键列表", help: "按回车编辑快捷键")
        XCTAssertEqual(table.accessibilityLabel(), "快捷键列表")
        XCTAssertEqual(table.accessibilityHelp(), "按回车编辑快捷键")

        XCTAssertEqual(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: false, isUnavailable: false),
            "文稿"
        )
        XCTAssertEqual(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: true, isUnavailable: false),
            "文稿（已隐藏）"
        )
        XCTAssertEqual(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: false, isUnavailable: true),
            "文稿（不可用）"
        )
        XCTAssertEqual(
            GotooAccessibilityHelpers.sidebarItemLabel(baseTitle: "文稿", isHiddenItem: true, isUnavailable: true),
            "文稿（已隐藏、不可用）"
        )
        XCTAssertEqual(
            GotooAccessibilityHelpers.sidebarItemLabel(
                baseTitle: "dev-box",
                isHiddenItem: false,
                isUnavailable: true,
                isTailscaleRow: true
            ),
            "dev-box"
        )
    }

    @MainActor
    func testPreferencesWindowLabelsAllSettingRowsStandaloneFieldsAndTables() {
        let prefs = PreferencesWindowController(restoreLastCategory: false)
        defer { prefs.close() }

        XCTAssertEqual(
            prefs.sidebarTableForTesting.accessibilityLabel(),
            GotooL10n.text("prefs.accessibility.categoryList", defaultValue: "Settings Categories")
        )

        for page in PreferencesPageID.allCases {
            prefs.showPage(page)
            guard let contentView = prefs.window?.contentView else {
                XCTFail("Missing contentView for preferences page \(page)")
                continue
            }
            assertAllControlsLabeled(in: contentView, context: "Preferences.\(page.rawValue)")
        }
    }

    @MainActor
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
            in: try XCTUnwrap(prompt.window?.contentView),
            context: "TextPromptSheetController",
            requireAtLeastOneControl: true
        )
        XCTAssertEqual(prompt.inputField.accessibilityLabel(), "保存预置")
        XCTAssertEqual(prompt.inputField.accessibilityHelp(), "请输入预置名称")

        let hashWC = FileHashWindowController(url: sampleFile)
        defer { hashWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(hashWC.window?.contentView),
            context: "FileHashWindowController",
            requireAtLeastOneControl: true
        )

        let matchWC = MatchSelectWindowController()
        defer { matchWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(matchWC.window?.contentView),
            context: "MatchSelectWindowController",
            requireAtLeastOneControl: true
        )

        let syncSelectWC = SyncSelectWindowController()
        defer { syncSelectWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(syncSelectWC.window?.contentView),
            context: "SyncSelectWindowController",
            requireAtLeastOneControl: true
        )

        let compressWC = CompressOptionsWindowController(defaultName: "archive")
        defer { compressWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(compressWC.window?.contentView),
            context: "CompressOptionsWindowController",
            requireAtLeastOneControl: true
        )

        let serverWC = ConnectServerWindowController()
        defer { serverWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(serverWC.window?.contentView),
            context: "ConnectServerWindowController",
            requireAtLeastOneControl: true
        )

        let sshWC = SSHQuickConnectWindowController()
        defer { sshWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(sshWC.window?.contentView),
            context: "SSHQuickConnectWindowController",
            requireAtLeastOneControl: true
        )

        let renameWC = BatchRenameWindowController(entries: [sampleEntry])
        defer { renameWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(renameWC.window?.contentView),
            context: "BatchRenameWindowController",
            requireAtLeastOneControl: true
        )

        let cloudWC = CloudDriveWindowController()
        defer { cloudWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(cloudWC.window?.contentView),
            context: "CloudDriveWindowController",
            requireAtLeastOneControl: true
        )

        let infoWC = FileInfoWindowController(entry: sampleEntry)
        defer { infoWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(infoWC.window?.contentView),
            context: "FileInfoWindowController",
            requireAtLeastOneControl: true
        )

        let convertWC = ConvertImageWindowController(entries: [sampleEntry])
        defer { convertWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(convertWC.window?.contentView),
            context: "ConvertImageWindowController",
            requireAtLeastOneControl: true
        )

        let folderSyncWC = FolderSyncWindowController(leftURL: tempDir, rightURL: tempDir)
        defer { folderSyncWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(folderSyncWC.window?.contentView),
            context: "FolderSyncWindowController",
            requireAtLeastOneControl: true
        )

        let taskListWC = TaskListWindowController()
        defer { taskListWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(taskListWC.window?.contentView),
            context: "TaskListWindowController",
            requireAtLeastOneControl: true
        )

        let archiveWC = ArchiveInspectorWindowController(archiveURL: sampleFile)
        defer { archiveWC.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(archiveWC.window?.contentView),
            context: "ArchiveInspectorWindowController",
            requireAtLeastOneControl: true
        )

        let palette = CommandPaletteView()
        defer { palette.close() }
        assertAllControlsLabeled(
            in: try XCTUnwrap(palette.contentView),
            context: "CommandPaletteView",
            requireAtLeastOneControl: true
        )
        XCTAssertEqual(palette.tableForTesting.accessibilityLabel(), "命令面板结果列表")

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
        XCTAssertEqual(standardCell.accessibilityLabel(), "项目归档（已隐藏）")

        standardCell.configure(node: unavailableNode, selected: false, isCompactRail: false)
        XCTAssertEqual(standardCell.accessibilityLabel(), "外置硬盘（不可用）")

        standardCell.configure(node: bothNode, selected: false, isCompactRail: false)
        XCTAssertEqual(standardCell.accessibilityLabel(), "旧工作区（已隐藏、不可用）")

        let compactCell = SidebarCellView(frame: NSRect(x: 0, y: 0, width: 48, height: 28))
        compactCell.configure(node: hiddenNode, selected: false, isCompactRail: true)
        XCTAssertEqual(compactCell.accessibilityLabel(), "项目归档（已隐藏）")

        compactCell.configure(node: unavailableNode, selected: false, isCompactRail: true)
        XCTAssertEqual(compactCell.accessibilityLabel(), "外置硬盘（不可用）")

        compactCell.configure(node: bothNode, selected: false, isCompactRail: true)
        XCTAssertEqual(compactCell.accessibilityLabel(), "旧工作区（已隐藏、不可用）")
    }
}
