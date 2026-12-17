import AppKit
import Darwin
import Foundation
import Testing
@testable import GotooCore

@Suite("Directory Error, Permission State & Onboarding Tests", .serialized)
struct DirectoryErrorAndPermissionTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-perm-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("FileService.loadEntriesResult returns success([]) for genuinely empty directory")
    func loadEntriesResultEmptyDirectory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let result = FileService.loadEntriesResult(at: dir)
        switch result {
        case .success(let entries):
            #expect(entries.isEmpty)
        case .failure(let error):
            Issue.record("Expected empty success for readable empty directory, got \(error)")
        }
    }

    @Test("FileService.loadEntriesResult and loadEntriesResultAsync return permissionDenied for chmod 000 folder")
    func loadEntriesResultPermissionDenied() async throws {
        guard geteuid() != 0 else { return }
        let dir = try makeTempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)

        let syncResult = FileService.loadEntriesResult(at: dir)
        #expect(syncResult == .failure(.permissionDenied(path: dir.path)))

        let asyncResult = await FileService.loadEntriesResultAsync(at: dir)
        #expect(asyncResult == .failure(.permissionDenied(path: dir.path)))
    }

    @Test("FileService.loadEntriesResult returns notFound for missing path")
    func loadEntriesResultNotFound() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-missing-\(UUID().uuidString)", isDirectory: true)
        let result = FileService.loadEntriesResult(at: missing)
        #expect(result == .failure(.notFound(path: missing.path)))
    }

    @Test("FileService.classifyDirectoryError classifies NSFileReadNoPermissionError, EPERM, EACCES, and underlying errors")
    func classifyDirectoryErrors() {
        let path = "/tmp/restricted"

        let cocoaNoPerm = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        #expect(FileService.classifyDirectoryError(cocoaNoPerm, path: path) == .permissionDenied(path: path))

        let posixEperm = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        #expect(FileService.classifyDirectoryError(posixEperm, path: path) == .permissionDenied(path: path))

        let posixEacces = NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
        #expect(FileService.classifyDirectoryError(posixEacces, path: path) == .permissionDenied(path: path))

        let wrapped = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadUnknownError,
            userInfo: [NSUnderlyingErrorKey: posixEacces]
        )
        #expect(FileService.classifyDirectoryError(wrapped, path: path) == .permissionDenied(path: path))

        let noSuchFile = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)
        #expect(FileService.classifyDirectoryError(noSuchFile, path: path) == .notFound(path: path))

        let generic = NSError(
            domain: "GotooTestDomain",
            code: 99,
            userInfo: [NSLocalizedDescriptionKey: "I/O failure"]
        )
        #expect(FileService.classifyDirectoryError(generic, path: path) == .readFailed(path: path, message: "I/O failure"))
    }

    @Test("Full Disk Access System Settings URLs match macOS Privacy_AllFiles and fallback Privacy schemes")
    func fullDiskAccessURLScheme() {
        #expect(
            FileService.fullDiskAccessSettingsURL?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        )
        #expect(
            FileService.privacySettingsFallbackURL?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy"
        )
    }

    @Test("UserSettings decodes settings.json with or without legacy hasCompletedPermissionOnboarding cleanly")
    func userSettingsOnboardingFlagPersistence() throws {
        let fresh = UserSettings()
        #expect(fresh.hasCompletedPermissionOnboarding == false)

        let legacyOmittedJSON = Data(#"{"showHiddenFiles": true}"#.utf8)
        let decodedOmitted = try JSONDecoder().decode(UserSettings.self, from: legacyOmittedJSON)
        #expect(decodedOmitted.hasCompletedPermissionOnboarding == false)
        #expect(decodedOmitted.showHiddenFiles == true)

        let legacyPresentJSON = Data(#"{"showHiddenFiles": true, "hasCompletedPermissionOnboarding": true}"#.utf8)
        let decodedPresent = try JSONDecoder().decode(UserSettings.self, from: legacyPresentJSON)
        #expect(decodedPresent.hasCompletedPermissionOnboarding == true)
        #expect(decodedPresent.showHiddenFiles == true)

        var updated = UserSettings()
        updated.hasCompletedPermissionOnboarding = true
        let encoded = try JSONEncoder().encode(updated)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.hasCompletedPermissionOnboarding == true)
    }

    @Test("First launch opens Home directory directly with no modal permission sheet attached")
    @MainActor
    func firstLaunchOpensHomeWithoutModalSheet() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        #expect(state.settings.hasCompletedPermissionOnboarding == false)

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        controller.bootstrap()
        await controller.waitForPendingDirectoryLoads()

        let expectedHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let activePath = try #require(state.activePane?.currentURL.standardizedFileURL.path)
        #expect(activePath == expectedHome)
        #expect(controller.window?.attachedSheet == nil)
    }

    @Test("DirectoryLoadError.permissionDenied detail message uses plain language without signing jargon")
    func permissionDeniedDetailMessageUsesPlainLanguage() {
        let error = DirectoryLoadError.permissionDenied(path: "/tmp/Documents")
        let detail = error.detailMessage
        #expect(detail.contains("Documents"))

        let enDetail = GotooL10n.text("dirLoad.error.permissionDenied.detail", localeIdentifier: "en")
        let zhDetail = GotooL10n.text("dirLoad.error.permissionDenied.detail", localeIdentifier: "zh-Hans")
        #expect(enDetail.contains("automatically"))
        #expect(zhDetail.contains("自动刷新"))

        for copy in [detail, enDetail, zhDetail] {
            let lower = copy.lowercased()
            #expect(!lower.contains("ad-hoc"))
            #expect(!lower.contains("signature"))
            #expect(!copy.contains("签名"))
        }
    }

    @Test("MainWindowController.openPrivacyAndSecuritySettings falls back to Privacy URL when Privacy_AllFiles fails")
    @MainActor
    func openPrivacyAndSecuritySettingsFallsBackToPrivacyURL() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        defer {
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        var attemptedURLs: [String] = []
        controller.onOpenSystemSettingsURLForTesting = { url in
            attemptedURLs.append(url.absoluteString)
            return url.absoluteString.hasSuffix("?Privacy")
        }

        controller.openPrivacyAndSecuritySettings()
        #expect(
            attemptedURLs == [
                FileService.fullDiskAccessSettingsURLString,
                FileService.privacySettingsFallbackURLString,
            ]
        )
    }

    @Test("AppState preserves localLoadError across swap, duplicate, sync, and closed-tab snapshot")
    @MainActor
    func appStatePreservesLocalLoadError() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsURL = tempDir.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let tab = state.addTab(url: tempDir, layout: .vertical)
        let paneA = tab.panes[0].id
        let err = DirectoryLoadError.permissionDenied(path: "/tmp/locked")

        state.updatePane(id: paneA) { $0.localLoadError = err }
        #expect(state.activeTab?.panes[0].localLoadError == err)
        #expect(state.activeTab?.panes[1].localLoadError == nil)

        state.swapFirstTwoPanes()
        #expect(state.activeTab?.panes[0].localLoadError == nil)
        #expect(state.activeTab?.panes[1].localLoadError == err)

        state.setActivePane(id: tab.panes[1].id)
        state.syncActiveFolderToOtherPane()
        #expect(state.activeTab?.panes[0].localLoadError == err)

        let activeTabID = try #require(state.activeTabID)
        state.duplicateTab(id: activeTabID)
        #expect(state.activeTab?.panes[0].localLoadError == err)

        let dupTabID = try #require(state.activeTabID)
        state.closeTab(id: dupTabID)
        let restored = state.reopenLastClosedTab()
        #expect(restored?.panes[0].localLoadError == err)
    }

    @Test("FileBrowserView shows interactive error overlay across all five view modes while EmptyFolderView stays non-interactive")
    @MainActor
    func fileBrowserErrorOverlayAcrossAllViewModes() throws {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let lockedURL = URL(fileURLWithPath: "/tmp/locked-dir")
        let err = DirectoryLoadError.permissionDenied(path: lockedURL.path)

        var retryCount = 0
        var openSettingsCount = 0
        browser.onRetryLoad = { retryCount += 1 }
        browser.onOpenSystemSettings = { openSettingsCount += 1 }

        for mode in [ViewMode.list, .icons, .gallery, .columns, .spatial] {
            let pane = PaneState(currentURL: lockedURL, viewMode: mode, localLoadError: err)
            browser.update(pane: pane)
            browser.layoutSubtreeIfNeeded()
            #expect(browser.loadStateOverlay.isHidden == false)
            #expect(browser.loadStateOverlay.presentationStyle == .fullPaneError)
            #expect(browser.loadStateOverlay.displayedTitle == err.title)
            #expect(browser.loadStateOverlay.displayedMessage == err.detailMessage)
            #expect(browser.loadStateOverlay.displayedActions.contains(.openSystemSettings))
            #expect(browser.loadStateOverlay.displayedActions.contains(.retry))
        }

        let openSettingsBtn = try #require(browser.loadStateOverlay.actionButton(for: .openSystemSettings))
        let retryBtn = try #require(browser.loadStateOverlay.actionButton(for: .retry))
        openSettingsBtn.performClick(nil)
        retryBtn.performClick(nil)
        #expect(openSettingsCount == 1)
        #expect(retryCount == 1)

        let recovered = PaneState(currentURL: lockedURL, viewMode: .list, localLoadError: nil)
        browser.update(pane: recovered)
        #expect(browser.loadStateOverlay.isHidden == true)

        let emptyView = EmptyFolderView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        #expect(emptyView.hitTest(NSPoint(x: 150, y: 100)) == nil)
    }

    @Test("FileColumnsView displays per-column permission error for unreadable subfolder and clears on recovery")
    @MainActor
    func fileColumnsSubcolumnPermissionError() async throws {
        guard geteuid() != 0 else { return }
        let rootDir = try makeTempDir()
        let lockedChild = rootDir.appendingPathComponent("LockedSubfolder", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedChild, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedChild.path)
            try? FileManager.default.removeItem(at: rootDir)
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedChild.path)

        let columnsView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 720, height: 420))
        columnsView.currentDirectory = rootDir
        let rootEntries = FileService.loadEntries(at: rootDir)
        columnsView.setEntries(
            rootEntries,
            sortKey: .name,
            ascending: true,
            groupBy: .none,
            folderPlacement: .top,
            contextKey: rootDir.path
        )
        columnsView.selectURLsForTesting([lockedChild], inColumn: 0)

        for _ in 0..<40 {
            if columnsView.columnLoadErrorsForTesting.count >= 2 {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(columnsView.columnLoadErrorsForTesting.count == 2)
        #expect(columnsView.columnLoadErrorsForTesting[0] == nil)
        let expectedLockedPath = rootEntries.first?.url.path ?? lockedChild.path
        #expect(columnsView.columnLoadErrorsForTesting[1] == .permissionDenied(path: expectedLockedPath))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedChild.path)
        columnsView.reloadSubcolumnsWithPermissionErrors()

        for _ in 0..<40 {
            if columnsView.columnLoadErrorsForTesting.count >= 2 && columnsView.columnLoadErrorsForTesting[1] == nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(columnsView.columnLoadErrorsForTesting[1] == nil)
    }
}
