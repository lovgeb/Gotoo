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
}
