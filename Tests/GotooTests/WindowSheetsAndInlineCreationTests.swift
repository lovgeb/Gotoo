import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Window Sheets, Inline Creation, and Status Undo Tests", .serialized)
struct WindowSheetsAndInlineCreationTests {

    @Test("UserSettings defaults confirmDelete to false while preserving explicit true")
    func confirmDeleteDefaultAndDecoding() throws {
        let defaults = UserSettings()
        #expect(defaults.confirmDelete == false)

        let emptyJSON = Data("{}".utf8)
        let decodedEmpty = try JSONDecoder().decode(UserSettings.self, from: emptyJSON)
        #expect(decodedEmpty.confirmDelete == false)

        let explicitTrueJSON = Data(#"{"confirmDelete": true}"#.utf8)
        let decodedTrue = try JSONDecoder().decode(UserSettings.self, from: explicitTrueJSON)
        #expect(decodedTrue.confirmDelete == true)
    }

    @Test("AppState.setStatus attaches StatusAction and auto-clears on next status or clearStatusAction")
    @MainActor
    func appStateStatusActionLifecycle() {
        let state = AppState.shared
        var invoked = false
        state.setStatus(
            "已移到废纸篓：2 项",
            severity: .success,
            action: StatusAction(title: "撤销") {
                invoked = true
            }
        )
        #expect(state.statusMessage == "已移到废纸篓：2 项")
        #expect(state.statusSeverity == .success)
        #expect(state.statusAction?.title == "撤销")

        state.setStatus("下一条状态消息", severity: .info)
        #expect(state.statusAction == nil)
        #expect(invoked == false)

        state.setStatus(
            "已移到废纸篓：1 项",
            severity: .success,
            action: StatusAction(title: "撤销") {
                invoked = true
            }
        )
        #expect(state.statusAction?.title == "撤销")
        state.clearStatusAction()
        #expect(state.statusAction == nil)
    }

    @Test("StatusBarView renders inline Undo pill without overlap and auto-clears on click or next status")
    @MainActor
    func statusBarInlineActionPill() {
        let state = AppState.shared
        let bar = StatusBarView(frame: NSRect(x: 0, y: 0, width: 960, height: 26))
        var undoCalledCount = 0

        let action = StatusAction(title: "撤销") {
            undoCalledCount += 1
        }
        state.setStatus("已移到废纸篓：2 项", severity: .success, action: action)
        bar.update(
            pane: nil,
            statusText: state.statusMessage,
            activeTasks: 0,
            totalTasks: 0,
            showHidden: false,
            statusAction: state.statusAction
        )
        bar.layoutSubtreeIfNeeded()

        #expect(bar.visibleMessageActionTitleForTesting == "撤销")
        #expect(bar.visibleMessageActionButtonFrame.width >= 40)
        #expect(bar.visibleMessageFrame.width > 0)
        #expect(bar.visibleMessageActionButtonFrame.minX >= bar.visibleMessageFrame.maxX)

        // Clicking the Undo pill invokes the action and immediately hides the pill.
        bar.clickStatusActionForTesting()
        bar.layoutSubtreeIfNeeded()
        #expect(undoCalledCount == 1)
        #expect(state.statusAction == nil)
        #expect(bar.visibleMessageActionTitleForTesting.isEmpty)
        #expect(bar.visibleMessageActionButtonFrame == .zero)

        // Re-attaching an action then updating with a new status without action clears the pill.
        let secondAction = StatusAction(title: "撤销") { undoCalledCount += 1 }
        bar.update(
            pane: nil,
            statusText: "已移到废纸篓：1 项",
            activeTasks: 0,
            totalTasks: 0,
            showHidden: false,
            statusAction: secondAction
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.visibleMessageActionTitleForTesting == "撤销")

        bar.update(
            pane: nil,
            statusText: "已刷新",
            activeTasks: 0,
            totalTasks: 0,
            showHidden: false,
            statusAction: nil
        )
        bar.layoutSubtreeIfNeeded()
        #expect(bar.visibleMessageActionTitleForTesting.isEmpty)
        #expect(bar.visibleMessageActionButtonFrame == .zero)
    }

    @Test("TextPromptSheetController uses GotooCapsuleTextField, themed appearance, and Return/Escape shortcuts")
    @MainActor
    func textPromptSheetControllerThemeAndShortcuts() {
        let controller = TextPromptSheetController(
            title: "保存当前工作区",
            message: "为当前工作区命名",
            initialValue: "我的工作区",
            confirmTitle: "保存",
            cancelTitle: "取消"
        )
        #expect(controller.window?.appearance == AppState.shared.resolvedTheme.appearance)
        #expect(controller.inputField.stringValue == "我的工作区")
        #expect(controller.confirmButton.keyEquivalent == "\r")
        #expect(controller.cancelButton.keyEquivalent == "\u{1b}")
        #expect(controller.confirmButton.isEnabled == true)

        controller.inputField.stringValue = "  产品设计  "
        controller.confirmAction()
        #expect(controller.submittedText == "产品设计")

        let cancelController = TextPromptSheetController(
            title: "保存标签页组",
            message: "输入名称",
            initialValue: "日常浏览"
        )
        cancelController.cancelOperation(nil)
        #expect(cancelController.submittedText == nil)
    }

    @Test("WindowSheetCoordinator confirm and promptText support async hooks and safe nil-window fallback")
    @MainActor
    func windowSheetCoordinatorHooks() async {
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            WindowSheetCoordinator.promptTextHandlerForTesting = nil
        }

        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, confirmTitle, _, style, isDestructive in
            #expect(title == "永久删除")
            #expect(confirmTitle == "立即删除")
            #expect(style == .critical)
            #expect(isDestructive == true)
            return true
        }
        let confirmed = await WindowSheetCoordinator.confirm(
            in: nil,
            title: "永久删除",
            message: "此操作不可恢复。",
            confirmTitle: "立即删除",
            cancelTitle: "取消",
            style: .critical,
            isDestructive: true
        )
        #expect(confirmed == true)

        WindowSheetCoordinator.promptTextHandlerForTesting = { title, _, initial, _, _, _ in
            #expect(title == "保存预置")
            #expect(initial == "")
            return "  我的预置  "
        }
        let text = await WindowSheetCoordinator.promptText(
            in: nil,
            title: "保存预置",
            message: "输入预置名称",
            initialValue: ""
        )
        #expect(text == "我的预置")
    }

    @MainActor
    private final class SerializationProbe {
        var events: [String] = []
        var firstEnteredContinuation: CheckedContinuation<Void, Never>?
        var releaseFirstContinuation: CheckedContinuation<Void, Never>?
    }

    @Test("WindowSheetCoordinator open/save panel hooks support confirm, cancel, theme appearance, and hidden-window fallback")
    @MainActor
    func windowSheetCoordinatorFilePanelHooks() async {
        defer {
            WindowSheetCoordinator.openPanelHandlerForTesting = nil
            WindowSheetCoordinator.savePanelHandlerForTesting = nil
        }

        let hiddenWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        hiddenWindow.isReleasedWhenClosed = false
        let expectedDir = URL(fileURLWithPath: "/tmp/gotoo-open-panel-test", isDirectory: true)
        let expectedSave = URL(fileURLWithPath: "/tmp/gotoo-save-panel-test.json")

        WindowSheetCoordinator.openPanelHandlerForTesting = { panel, hostWindow in
            #expect(panel.title == "选择目标目录")
            #expect(panel.canChooseDirectories == true)
            #expect(panel.canChooseFiles == false)
            #expect(panel.appearance == AppState.shared.resolvedTheme.appearance)
            #expect(hostWindow !== hiddenWindow)
            return [expectedDir]
        }

        let openPanel = NSOpenPanel()
        openPanel.title = "选择目标目录"
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        let picked = await WindowSheetCoordinator.presentSingleOpenPanel(openPanel, in: hiddenWindow)
        #expect(picked == expectedDir)

        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in nil }
        let cancelledOpen = await WindowSheetCoordinator.presentOpenPanel(NSOpenPanel(), in: nil)
        #expect(cancelledOpen == nil)

        WindowSheetCoordinator.openPanelHandlerForTesting = { _, _ in [] }
        let emptyOpen = await WindowSheetCoordinator.presentOpenPanel(NSOpenPanel(), in: nil)
        #expect(emptyOpen == nil)

        WindowSheetCoordinator.savePanelHandlerForTesting = { panel, hostWindow in
            #expect(panel.nameFieldStringValue == "diagnostics.json")
            #expect(panel.appearance == AppState.shared.resolvedTheme.appearance)
            #expect(hostWindow !== hiddenWindow)
            return expectedSave
        }

        let savePanel = NSSavePanel()
        savePanel.nameFieldStringValue = "diagnostics.json"
        let saved = await WindowSheetCoordinator.presentSavePanel(savePanel, in: hiddenWindow)
        #expect(saved == expectedSave)

        WindowSheetCoordinator.savePanelHandlerForTesting = { _, _ in nil }
        let cancelledSave = await WindowSheetCoordinator.presentSavePanel(NSSavePanel(), in: nil)
        #expect(cancelledSave == nil)
    }

    @Test("WindowSheetCoordinator serializes concurrent sheet presentations per host window")
    @MainActor
    func windowSheetCoordinatorSerializesPerWindow() async {
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        hostWindow.isReleasedWhenClosed = false

        let probe = SerializationProbe()

        let firstTask = Task { @MainActor in
            await WindowSheetCoordinator.withSerializedSheetPresentation(for: hostWindow) {
                probe.events.append("first-start")
                probe.firstEnteredContinuation?.resume()
                probe.firstEnteredContinuation = nil
                await withCheckedContinuation { continuation in
                    probe.releaseFirstContinuation = continuation
                }
                probe.events.append("first-end")
            }
        }

        await withCheckedContinuation { continuation in
            if probe.events.contains("first-start") {
                continuation.resume()
            } else {
                probe.firstEnteredContinuation = continuation
            }
        }

        let secondTask = Task { @MainActor in
            await WindowSheetCoordinator.withSerializedSheetPresentation(for: hostWindow) {
                probe.events.append("second-start")
                probe.events.append("second-end")
            }
        }

        await Task.yield()
        #expect(probe.events == ["first-start"])

        probe.releaseFirstContinuation?.resume()
        probe.releaseFirstContinuation = nil

        await firstTask.value
        await secondTask.value
        #expect(probe.events == ["first-start", "first-end", "second-start", "second-end"])
    }

    @Test("WindowSheetCoordinator.presentAlert supports custom buttons hook and nil-window fallback")
    @MainActor
    func windowSheetCoordinatorPresentAlertHookAndNilFallback() async {
        defer {
            WindowSheetCoordinator.alertHandlerForTesting = nil
            WindowSheetCoordinator.suppressHostWindowLookupForTesting = false
        }

        var capturedButtons: [String] = []
        var capturedStyle: NSAlert.Style?
        WindowSheetCoordinator.alertHandlerForTesting = { title, _, buttons, style in
            #expect(title == "Settings Recovery")
            capturedButtons = buttons
            capturedStyle = style
            return .alertSecondButtonReturn
        }

        let response = await WindowSheetCoordinator.presentAlert(
            in: nil,
            title: "Settings Recovery",
            message: "Choose an action.",
            buttons: ["OK", "Reveal Backup", "Open Data Folder"],
            style: .warning
        )
        #expect(response == .alertSecondButtonReturn)
        #expect(capturedButtons == ["OK", "Reveal Backup", "Open Data Folder"])
        #expect(capturedStyle == .warning)

        WindowSheetCoordinator.alertHandlerForTesting = nil
        WindowSheetCoordinator.suppressHostWindowLookupForTesting = true
        let hiddenWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        hiddenWindow.isReleasedWhenClosed = false
        let nilResponse = await WindowSheetCoordinator.presentAlert(
            in: hiddenWindow,
            title: "Hidden Host",
            message: "No visible window."
        )
        #expect(nilResponse == nil)
    }

    @Test("DiffToolService.presentMissingToolAlert routes through WindowSheetCoordinator and falls back to status banner when no window is visible")
    @MainActor
    func diffToolMissingAlertRoutingAndStatusFallback() async {
        let state = AppState.shared
        defer {
            WindowSheetCoordinator.alertHandlerForTesting = nil
            WindowSheetCoordinator.suppressHostWindowLookupForTesting = false
            state.clearStatusAction()
        }

        var openSettingsCount = 0
        WindowSheetCoordinator.alertHandlerForTesting = { title, _, buttons, style in
            #expect(title == GotooL10n.text("diffTool.alert.missingTitle", defaultValue: "No External Diff Tool Configured"))
            #expect(buttons.count == 2)
            #expect(style == .informational)
            return .alertFirstButtonReturn
        }
        DiffToolService.presentMissingToolAlert(window: nil) {
            openSettingsCount += 1
        }
        await Task.yield()
        #expect(openSettingsCount == 1)

        // When no visible host window exists and no test hook is installed, degrade to an actionable status banner.
        WindowSheetCoordinator.alertHandlerForTesting = nil
        WindowSheetCoordinator.suppressHostWindowLookupForTesting = true
        state.setStatus("", severity: .info)
        var fallbackActionInvoked = false
        DiffToolService.presentMissingToolAlert(window: nil) {
            fallbackActionInvoked = true
        }
        #expect(state.statusMessage == GotooL10n.text("diffTool.alert.missingTitle", defaultValue: "No External Diff Tool Configured"))
        #expect(state.statusAction?.title == GotooL10n.text("diffTool.alert.openSettings", defaultValue: "Open General Settings…"))
        state.statusAction?.handler()
        #expect(fallbackActionInvoked == true)
    }

    @Test("Static audit: Sources/GotooCore has zero .runModal( calls and no direct beginSheetModal/beginSheet outside WindowSheetCoordinator.swift")
    func staticAuditNoRunModalOrDirectSheetsOutsideCoordinator() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let gotooCoreRoot = repoRoot.appendingPathComponent("Sources/GotooCore", isDirectory: true)
        let coordinatorRelativePath = "Sources/GotooCore/Views/WindowSheetCoordinator.swift"

        guard
            let enumerator = FileManager.default.enumerator(
                at: gotooCoreRoot,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        else {
            Issue.record("Failed to enumerate Sources/GotooCore")
            return
        }

        var violations: [String] = []
        let repoPrefix = repoRoot.path.hasSuffix("/") ? repoRoot.path : repoRoot.path + "/"

        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "swift" else { continue }
            let relativePath =
                fileURL.path.hasPrefix(repoPrefix)
                ? String(fileURL.path.dropFirst(repoPrefix.count))
                : fileURL.path
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            let isCoordinator = (relativePath == coordinatorRelativePath)

            for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") {
                    continue
                }
                let lineNumber = index + 1
                if line.contains(".runModal(") {
                    violations.append("\(relativePath):\(lineNumber): forbidden .runModal(")
                }
                if !isCoordinator && line.contains("beginSheetModal(") {
                    violations.append("\(relativePath):\(lineNumber): direct beginSheetModal( outside WindowSheetCoordinator.swift")
                }
                if !isCoordinator && line.contains("beginSheet(") {
                    violations.append("\(relativePath):\(lineNumber): direct beginSheet( outside WindowSheetCoordinator.swift")
                }
            }
        }

        #expect(violations.isEmpty, "Found forbidden modal/sheet calls:\n\(violations.joined(separator: "\n"))")
    }
}
