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

    @Test("Full Disk Access System Settings URL matches macOS Privacy_AllFiles scheme")
    func fullDiskAccessURLScheme() {
        #expect(
            FileService.fullDiskAccessSettingsURL?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        )
    }

    @Test("UserSettings.hasCompletedPermissionOnboarding defaults to false and round-trips via JSON")
    func userSettingsOnboardingFlagPersistence() throws {
        let fresh = UserSettings()
        #expect(fresh.hasCompletedPermissionOnboarding == false)

        let legacyJSON = Data("{}".utf8)
        let decodedLegacy = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(decodedLegacy.hasCompletedPermissionOnboarding == false)

        var updated = UserSettings()
        updated.hasCompletedPermissionOnboarding = true
        let encoded = try JSONEncoder().encode(updated)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.hasCompletedPermissionOnboarding == true)
    }

    @Test("AppDelegate.shouldPresentPermissionOnboarding respects snapshot/test env, completion flag, and FDA state")
    @MainActor
    func onboardingPresentationGuard() {
        #expect(
            AppDelegate.shouldPresentPermissionOnboarding(
                hasCompletedOnboarding: false,
                hasFullDiskAccess: false,
                environment: [:]
            ) == true
        )
        #expect(
            AppDelegate.shouldPresentPermissionOnboarding(
                hasCompletedOnboarding: true,
                hasFullDiskAccess: false,
                environment: [:]
            ) == false
        )
        #expect(
            AppDelegate.shouldPresentPermissionOnboarding(
                hasCompletedOnboarding: false,
                hasFullDiskAccess: true,
                environment: [:]
            ) == false
        )
        #expect(
            AppDelegate.shouldPresentPermissionOnboarding(
                hasCompletedOnboarding: false,
                hasFullDiskAccess: false,
                environment: ["GOTOO_SNAPSHOT": "test"]
            ) == false
        )
        #expect(
            AppDelegate.shouldPresentPermissionOnboarding(
                hasCompletedOnboarding: false,
                hasFullDiskAccess: false,
                environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]
            ) == false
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
