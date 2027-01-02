import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Inline Rename Guardrails Tests", .serialized)
struct InlineRenameGuardrailsTests {

    private func makeTempDir(_ prefix: String = "gotoo-rename-guard") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("FileService.rename rejects slash and colon with clear validation message")
    func renameRejectsColonAndSlash() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: fileURL)

        switch FileService.rename(url: fileURL, to: "notes:2026.txt") {
        case .success:
            Issue.record("Expected colon rename to fail")
        case .failure(let err):
            #expect(err.message.contains(":"))
            #expect(err.message.contains("/"))
        }

        switch FileService.rename(url: fileURL, to: "sub/notes.txt") {
        case .success:
            Issue.record("Expected slash rename to fail")
        case .failure(let err):
            #expect(err.message.contains(":"))
            #expect(err.message.contains("/"))
        }

        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test("FileService.renameGuardrailPrompts detects extension changes, additions, removals, packages, folders, and leading dots")
    func renameGuardrailPolicyEvaluation() {
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "report.txt",
                targetName: "report.md",
                isEffectiveFolder: false
            ) == [.extensionChange(oldExtension: "txt", newExtension: "md")]
        )

        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "README",
                targetName: "README.md",
                isEffectiveFolder: false
            ) == [.extensionAddition(newExtension: "md")]
        )

        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "report.txt",
                targetName: "report",
                isEffectiveFolder: false
            ) == [.extensionRemoval(oldExtension: "txt")]
        )

        // Case-only extension edits are ignored.
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "report.txt",
                targetName: "report.TXT",
                isEffectiveFolder: false
            ).isEmpty
        )

        // Plain folders ignore extension changes, while packages do not.
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "Docs.2026",
                targetName: "Docs.2027",
                isEffectiveFolder: true
            ).isEmpty
        )
        let packageEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/MyApp.app", isDirectory: true),
            isDirectory: true,
            isPackage: true
        )
        #expect(
            FileService.renameGuardrailPrompts(for: packageEntry, targetName: "MyApp.pkg")
                == [.extensionChange(oldExtension: "app", newExtension: "pkg")]
        )

        // Leading-dot transitions apply to visible items and folders, but not already-hidden items.
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "notes",
                targetName: ".notes",
                isEffectiveFolder: false
            ) == [.leadingDot(itemName: ".notes")]
        )
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "Docs",
                targetName: ".Docs",
                isEffectiveFolder: true
            ) == [.leadingDot(itemName: ".Docs")]
        )
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: ".env",
                targetName: ".env.local",
                isEffectiveFolder: false
            ) == [.extensionAddition(newExtension: "local")]
        )

        // Combined leading dot + extension change emits prompts in fixed order: leadingDot first, then extension.
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "report.txt",
                targetName: ".report.md",
                isEffectiveFolder: false
            ) == [
                .leadingDot(itemName: ".report.md"),
                .extensionChange(oldExtension: "txt", newExtension: "md"),
            ]
        )

        // Pending new-file format seed skips extension check while still guarding leading dot.
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "untitled.txt",
                targetName: "untitled.rtf",
                isEffectiveFolder: false,
                skipExtensionCheck: true
            ).isEmpty
        )
        #expect(
            FileService.renameGuardrailPrompts(
                currentName: "untitled.txt",
                targetName: ".untitled.rtf",
                isEffectiveFolder: false,
                skipExtensionCheck: true
            ) == [.leadingDot(itemName: ".untitled.rtf")]
        )
    }

    @MainActor
    @Test("MainWindowController inline rename prompts on extension change and honors cancel vs confirm")
    func mainWindowControllerExtensionChangeGuardrail() async throws {
        _ = NSApplication.shared
        let origConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirm }

        let dir = try makeTempDir("gotoo-mwc-ext-guard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("draft.txt")
        try Data("hello".utf8).write(to: fileURL)

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let paneID = try #require(state.activePane?.id)
        controller.navigatePane(paneID, to: dir)
        try await Task.sleep(for: .milliseconds(80))

        let entry = FileService.makeEntry(for: fileURL)

        // 1. Cancel extension change -> file stays intact, no undo recorded.
        var capturedButtons: [(confirm: String, cancel: String)] = []
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, confirmTitle, cancelTitle, style, isDestructive in
            #expect(style == .warning)
            #expect(isDestructive == false)
            capturedButtons.append((confirm: confirmTitle, cancel: cancelTitle))
            return false
        }

        await controller.commitInlineRenameWithGuardrailsForTesting(entry: entry, to: "draft.md", paneID: paneID)
        #expect(capturedButtons.count == 1)
        #expect(capturedButtons.first?.confirm.contains(".md") == true)
        #expect(capturedButtons.first?.cancel.contains(".txt") == true)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("draft.md").path))
        #expect(state.undoService.canUndo == false)

        // 2. Confirm extension change -> file renamed and undo recorded.
        WindowSheetCoordinator.confirmHandlerForTesting = { _, _, _, _, _, _ in true }
        await controller.commitInlineRenameWithGuardrailsForTesting(entry: entry, to: "draft.md", paneID: paneID)
        let renamedURL = dir.appendingPathComponent("draft.md")
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(FileManager.default.fileExists(atPath: renamedURL.path))
        #expect(state.undoService.canUndo == true)
    }

    @MainActor
    @Test("MainWindowController inline rename prompts in fixed order for leading dot + extension change and blocks colons")
    func mainWindowControllerLeadingDotCombinedAndColonGuardrails() async throws {
        _ = NSApplication.shared
        let origConfirm = WindowSheetCoordinator.confirmHandlerForTesting
        defer { WindowSheetCoordinator.confirmHandlerForTesting = origConfirm }

        let dir = try makeTempDir("gotoo-mwc-dot-colon-guard")
        defer { try? FileManager.default.removeItem(at: dir) }

        let subDir = dir.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let fileURL = subDir.appendingPathComponent("report.txt")
        try Data("data".utf8).write(to: fileURL)

        let settingsURL = dir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let paneID = try #require(state.activePane?.id)
        controller.navigatePane(paneID, to: dir)
        try await Task.sleep(for: .milliseconds(80))

        let entry = FileService.makeEntry(for: fileURL)

        // 1. Colon in name is rejected before any confirmation sheet appears.
        var promptTitles: [String] = []
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, _, _ in
            promptTitles.append(title)
            return true
        }
        await controller.commitInlineRenameWithGuardrailsForTesting(entry: entry, to: "bad:name.md", paneID: paneID, columnDepth: 1)
        #expect(promptTitles.isEmpty)
        #expect(state.statusSeverity == .error)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        // 2. Combined leading dot + extension change aborts on first cancel without showing second sheet.
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, _, _ in
            promptTitles.append(title)
            return false
        }
        await controller.commitInlineRenameWithGuardrailsForTesting(entry: entry, to: ".report.md", paneID: paneID, columnDepth: 1)
        #expect(promptTitles.count == 1)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(state.undoService.canUndo == false)

        // 3. Approving both prompts in column depth > 0 commits the rename and records undo.
        promptTitles.removeAll()
        WindowSheetCoordinator.confirmHandlerForTesting = { title, _, _, _, _, _ in
            promptTitles.append(title)
            return true
        }
        await controller.commitInlineRenameWithGuardrailsForTesting(entry: entry, to: ".report.md", paneID: paneID, columnDepth: 1)
        #expect(promptTitles.count == 2)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        #expect(FileManager.default.fileExists(atPath: subDir.appendingPathComponent(".report.md").path))
        #expect(state.undoService.canUndo == true)
    }
}
