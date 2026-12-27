import AppKit
import Darwin
import Foundation
import Testing
@testable import GotooCore

@Suite("AppUninstallService Tests", .serialized)
@MainActor
struct AppUninstallTests {

    private final class MockAppUninstallBackend: AppUninstallBackend, @unchecked Sendable {
        private let lock = NSLock()

        var trashHandler: ((URL) throws -> URL?)?
        var removeHandler: ((URL) throws -> Void)?
        var finderHandler: (([URL]) -> AppUninstallPrivilegedOutcome)?
        var adminHandler: (([URL], [URL], AppUninstallMode, URL, uid_t, gid_t) -> AppUninstallPrivilegedOutcome)?
        var runningPIDsHandler: ((String?, URL) -> [pid_t])?
        var terminateHandler: ((String?, URL, Bool) -> Bool)?

        private(set) var fmTrashedURLs: [URL] = []
        private(set) var fmRemovedURLs: [URL] = []
        private(set) var finderBatches: [[URL]] = []
        private(set) var adminBatches: [(urls: [URL], bootoutDaemons: [URL], mode: AppUninstallMode)] = []
        private(set) var bootoutUserAgents: [URL] = []
        private(set) var terminateCalls: [(bundleID: String?, appURL: URL, force: Bool)] = []

        func trashItemWithFileManager(at url: URL) throws -> URL? {
            let handler: ((URL) throws -> URL?)? = lock.withLock {
                fmTrashedURLs.append(url)
                return trashHandler
            }
            if let handler {
                return try handler(url)
            }
            let trashDest = url.deletingLastPathComponent().appendingPathComponent(".trashed-\(url.lastPathComponent)")
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.moveItem(at: url, to: trashDest)
            }
            return trashDest
        }

        func removeItemWithFileManager(at url: URL) throws {
            let handler: ((URL) throws -> Void)? = lock.withLock {
                fmRemovedURLs.append(url)
                return removeHandler
            }
            if let handler {
                try handler(url)
                return
            }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }

        func trashItemsViaFinderAppleEvent(_ urls: [URL]) -> AppUninstallPrivilegedOutcome {
            let handler: (([URL]) -> AppUninstallPrivilegedOutcome)? = lock.withLock {
                finderBatches.append(urls)
                return finderHandler
            }
            if let handler {
                return handler(urls)
            }
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
            return .succeeded
        }

        func removeItemsWithAdminPrivileges(
            _ urls: [URL],
            bootoutLaunchDaemonPaths: [URL],
            mode: AppUninstallMode,
            userTrashDirectory: URL,
            ownerUID: uid_t,
            ownerGID: gid_t
        ) -> AppUninstallPrivilegedOutcome {
            let handler: (([URL], [URL], AppUninstallMode, URL, uid_t, gid_t) -> AppUninstallPrivilegedOutcome)? = lock.withLock {
                adminBatches.append((urls: urls, bootoutDaemons: bootoutLaunchDaemonPaths, mode: mode))
                return adminHandler
            }
            if let handler {
                return handler(urls, bootoutLaunchDaemonPaths, mode, userTrashDirectory, ownerUID, ownerGID)
            }
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
            return .succeeded
        }

        func bootoutUserLaunchAgent(at plistURL: URL, uid: uid_t) {
            lock.withLock {
                bootoutUserAgents.append(plistURL)
            }
        }

        func runningProcessIDs(forBundleIdentifier bundleID: String?, appURL: URL) -> [pid_t] {
            let handler: ((String?, URL) -> [pid_t])? = lock.withLock { runningPIDsHandler }
            return handler?(bundleID, appURL) ?? []
        }

        func terminateRunningApps(bundleIdentifier: String?, appURL: URL, force: Bool) -> Bool {
            let handler: ((String?, URL, Bool) -> Bool)? = lock.withLock {
                terminateCalls.append((bundleID: bundleIdentifier, appURL: appURL, force: force))
                return terminateHandler
            }
            return handler?(bundleIdentifier, appURL, force) ?? true
        }
    }

    private func makeTempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-app-uninstall-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeEnvironment(
        root: URL,
        selfBundleURL: URL? = nil,
        selfBundleIdentifier: String? = nil,
        hasFDA: Bool = true,
        codeSignatureVerifier: @escaping @Sendable (URL) -> Bool = { _ in true }
    ) throws -> (
        env: AppUninstallEnvironment,
        appsDir: URL,
        homeDir: URL,
        userLib: URL,
        sysLib: URL,
        trashDir: URL
    ) {
        let fm = FileManager.default
        let appsDir = root.appendingPathComponent("Applications", isDirectory: true)
        let homeDir = root.appendingPathComponent("Home", isDirectory: true)
        let userAppsDir = homeDir.appendingPathComponent("Applications", isDirectory: true)
        let userLib = homeDir.appendingPathComponent("Library", isDirectory: true)
        let sysLib = root.appendingPathComponent("SystemLibrary", isDirectory: true)
        let trashDir = homeDir.appendingPathComponent(".Trash", isDirectory: true)

        for dir in [appsDir, userAppsDir, userLib, sysLib, trashDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let env = AppUninstallEnvironment(
            userHomeDirectory: homeDir,
            systemLibraryDirectory: sysLib,
            managedApplicationsDirectories: [appsDir, userAppsDir],
            selfBundleURL: selfBundleURL,
            selfBundleIdentifier: selfBundleIdentifier,
            userTrashDirectory: trashDir,
            hasFullDiskAccessProvider: { hasFDA },
            codeSignatureVerifier: codeSignatureVerifier
        )
        return (env, appsDir, homeDir, userLib, sysLib, trashDir)
    }

    @discardableResult
    private func createSyntheticApp(
        in directory: URL,
        fileName: String,
        bundleID: String,
        displayName: String,
        bundleName: String? = nil,
        version: String = "2.4.1",
        executable: String? = nil,
        privilegedExecutables: [String: String] = [:],
        embeddedHelperBundleID: String? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let appURL = directory.appendingPathComponent(fileName, isDirectory: true)
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contentsURL, withIntermediateDirectories: true)

        var plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": displayName,
            "CFBundleName": bundleName ?? displayName,
            "CFBundleShortVersionString": version,
            "CFBundlePackageType": "APPL",
        ]
        if let executable {
            plist["CFBundleExecutable"] = executable
        }
        if !privilegedExecutables.isEmpty {
            plist["SMPrivilegedExecutables"] = privilegedExecutables
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contentsURL.appendingPathComponent("Info.plist"))

        if let embeddedHelperBundleID {
            let helperApp = contentsURL.appendingPathComponent("Library/LoginItems/Helper.app/Contents", isDirectory: true)
            try fm.createDirectory(at: helperApp, withIntermediateDirectories: true)
            let helperPlist: [String: Any] = [
                "CFBundleIdentifier": embeddedHelperBundleID,
                "CFBundleName": "Helper",
            ]
            let helperData = try PropertyListSerialization.data(fromPropertyList: helperPlist, format: .xml, options: 0)
            try helperData.write(to: helperApp.appendingPathComponent("Info.plist"))
        }

        return appURL
    }

    private func writePayload(at url: URL, bytes: Int = 128) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: url)
    }

    // MARK: - 1. Bundle Identity & Protection

    @Test("Inspects Info.plist metadata, embedded helper bundle IDs, SMPrivilegedExecutables, and running-self protection")
    func inspectsAppIdentityAndProtection() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "SampleTool.app",
            bundleID: "com.example.sampletool",
            displayName: "SampleTool",
            version: "3.1.0",
            executable: "SampleToolBin",
            privilegedExecutables: ["com.example.sampletool.helper": "anchor apple generic"],
            embeddedHelperBundleID: "com.example.sampletool.loginitem"
        )
        try writePayload(at: appURL.appendingPathComponent("Contents/MacOS/SampleToolBin"), bytes: 2048)

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let identity = service.inspectAppBundle(at: appURL)

        #expect(identity.displayName == "SampleTool")
        #expect(identity.bundleIdentifier == "com.example.sampletool")
        #expect(identity.version == "3.1.0")
        #expect(identity.executableName == "SampleToolBin")
        #expect(identity.embeddedHelperBundleIDs.contains("com.example.sampletool.helper"))
        #expect(identity.embeddedHelperBundleIDs.contains("com.example.sampletool.loginitem"))
        #expect(identity.protection == .none)
        #expect(identity.appSizeBytes >= 2048)
        #expect(AppUninstallService.isInstalledAppBundle(appURL, environment: env))

        // Running-self protection
        let (selfEnv, selfApps, _, _, _, _) = try makeEnvironment(root: root, selfBundleURL: appURL)
        let selfService = AppUninstallService(backend: MockAppUninstallBackend(), environment: selfEnv)
        #expect(selfService.inspectAppBundle(at: appURL).protection == .runningSelf)
        #expect(AppUninstallService.isInstalledAppBundle(appURL, environment: selfEnv))
        _ = selfApps

        // Nested helper .app is excluded
        let nestedHelper = appURL.appendingPathComponent("Contents/Library/LoginItems/Helper.app")
        #expect(!AppUninstallService.isInstalledAppBundle(nestedHelper, environment: env))

        // SIP path detection on /System/Applications
        let sipURL = URL(fileURLWithPath: "/System/Applications/Calculator.app", isDirectory: true)
        #expect(service.inspectAppBundle(at: sipURL).protection == .systemIntegrityProtected)
    }

    // MARK: - 2. Trace Scanning

    @Test("Scans user and system Library categories safely without matching short or stopword names")
    func scansLibraryTracesWithPreciseAnchors() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "NovaEdit.app",
            bundleID: "com.example.novaedit",
            displayName: "NovaEdit",
            bundleName: "Pro",
            privilegedExecutables: ["com.example.novaedit.privhelper": "anchor"],
            embeddedHelperBundleID: "com.example.novaedit.agent"
        )

        // User Library matches
        try writePayload(at: userLib.appendingPathComponent("Application Support/NovaEdit/state.db"), bytes: 256)
        try writePayload(at: userLib.appendingPathComponent("Preferences/com.example.novaedit.plist"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Preferences/ByHost/com.example.novaedit.12345.plist"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Caches/com.example.novaedit/cache.bin"), bytes: 512)
        try writePayload(at: userLib.appendingPathComponent("Containers/com.example.novaedit/Data/file.txt"), bytes: 128)
        try writePayload(at: userLib.appendingPathComponent("Group Containers/TEAMID.com.example.novaedit/shared.dat"), bytes: 128)
        try writePayload(at: userLib.appendingPathComponent("Saved Application State/com.example.novaedit.savedState/window.data"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("HTTPStorages/com.example.novaedit/httpstorages.sqlite"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("WebKit/com.example.novaedit/WebsiteData/x"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Cookies/com.example.novaedit.binarycookies"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Logs/NovaEdit/app.log"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("LaunchAgents/com.example.novaedit.agent.plist"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Application Scripts/com.example.novaedit/script.scpt"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("SyncedPreferences/com.example.novaedit.plist"), bytes: 64)

        // Decoys that must NEVER match (stopword "Pro" or unrelated app sharing vendor prefix "com.example")
        try writePayload(at: userLib.appendingPathComponent("Application Support/Pro/important.db"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Preferences/com.example.otherapp.plist"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Caches/com.example/data"), bytes: 64)

        // System Library matches
        try writePayload(at: sysLib.appendingPathComponent("Application Support/com.example.novaedit/config.json"), bytes: 64)
        try writePayload(at: sysLib.appendingPathComponent("Caches/com.example.novaedit/sys.cache"), bytes: 64)
        try writePayload(at: sysLib.appendingPathComponent("Logs/NovaEdit/daemon.log"), bytes: 64)
        try writePayload(at: sysLib.appendingPathComponent("Preferences/com.example.novaedit.plist"), bytes: 64)
        try writePayload(at: sysLib.appendingPathComponent("LaunchAgents/com.example.novaedit.agent.plist"), bytes: 64)
        try writePayload(at: sysLib.appendingPathComponent("LaunchDaemons/com.example.novaedit.privhelper.plist"), bytes: 64)
        try writePayload(at: sysLib.appendingPathComponent("PrivilegedHelperTools/com.example.novaedit.privhelper"), bytes: 64)

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let plan = service.scanPlan(for: appURL)
        let paths = Set(plan.traces.map { $0.url.path })

        #expect(!paths.contains(where: { $0.hasSuffix("/Pro") }))
        #expect(!paths.contains(where: { $0.contains("otherapp") }))
        #expect(!paths.contains(where: { $0.hasSuffix("/Caches/com.example") }))

        let userItems = plan.traces.filter { $0.scope == .user }
        let systemItems = plan.traces.filter { $0.scope == .system }
        #expect(userItems.count == 14)
        #expect(systemItems.count == 7)
        #expect(userItems.allSatisfy { $0.isSelectedByDefault })
        #expect(systemItems.allSatisfy { !$0.isSelectedByDefault && $0.requiresAdmin })

        let sharedTrace = AppTraceItem(
            url: userLib.appendingPathComponent("Group Containers/TEAM.shared"),
            category: .groupContainers,
            scope: .user,
            sizeBytes: 100,
            isSharedWithOtherApps: true,
            sharedAppNames: ["SiblingApp"]
        )
        #expect(!sharedTrace.isSelectedByDefault)
    }

    // MARK: - 3. Path Validation

    @Test("Blocks unsafe roots, control chars, NULs, symlink parent escapes, and non-app primary targets")
    func validatesSafeRemovalTargets() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, homeDir, userLib, sysLib, _) = try makeEnvironment(root: root)
        let validApp = try createSyntheticApp(
            in: appsDir,
            fileName: "SafeApp.app",
            bundleID: "com.example.safeapp",
            displayName: "SafeApp"
        )
        #expect(AppUninstallService.validateSafeRemovalTarget(validApp, isPrimaryApp: true, environment: env))

        let nonAppDir = appsDir.appendingPathComponent("RegularFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: nonAppDir, withIntermediateDirectories: true)
        #expect(!AppUninstallService.validateSafeRemovalTarget(nonAppDir, isPrimaryApp: true, environment: env))

        let forbiddenRoots = [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System"),
            URL(fileURLWithPath: "/Library"),
            homeDir,
            userLib,
            userLib.appendingPathComponent("Caches"),
            sysLib,
            sysLib.appendingPathComponent("LaunchDaemons"),
            URL(fileURLWithPath: "/Applications/Evil\nName.app"),
            URL(fileURLWithPath: "/tmp/../Applications/Foo.app"),
        ]
        for url in forbiddenRoots {
            #expect(!AppUninstallService.validateSafeRemovalTarget(url, isPrimaryApp: false, environment: env))
            #expect(!AppUninstallService.validateSafeRemovalTarget(url, isPrimaryApp: true, environment: env))
        }

        // Symlinked parent directory escaping outside Library must be rejected
        let externalDir = root.appendingPathComponent("ExternalSecrets", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let cachesDir = userLib.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        let escapedParent = cachesDir.appendingPathComponent("EscapedParent", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: escapedParent, withDestinationURL: externalDir)
        let escapedChild = escapedParent.appendingPathComponent("secret.txt")
        #expect(!AppUninstallService.validateSafeRemovalTarget(escapedChild, isPrimaryApp: false, environment: env))
    }

    // MARK: - 4. Tiered Removal & Escaping

    @Test("Tier 1 FileManager success records Undo pairs and skips Finder and Admin")
    func tier1FileManagerSuccess() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "CleanMe.app",
            bundleID: "com.example.cleanme",
            displayName: "CleanMe"
        )
        let cacheURL = userLib.appendingPathComponent("Caches/com.example.cleanme")
        try writePayload(at: cacheURL.appendingPathComponent("data.bin"))

        let backend = MockAppUninstallBackend()
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)

        let result = service.uninstall(plan: plan, selectedTraceURLs: [cacheURL], mode: .moveToTrash)
        #expect(result.succeeded)
        #expect(result.appRemovalMethod == .fileManager)
        #expect(result.removedTraceURLs.count == 1)
        #expect(result.trashedPairs.count == 2)
        #expect(backend.finderBatches.isEmpty)
        #expect(backend.adminBatches.isEmpty)
    }

    @Test("Tier 1 permission error falls back to Tier 2 Finder AppleEvent")
    func tier2FinderFallback() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "ProtectedApp.app",
            bundleID: "com.example.protected",
            displayName: "ProtectedApp"
        )
        let backend = MockAppUninstallBackend()
        backend.trashHandler = { _ in throw CocoaError(.fileWriteNoPermission) }
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)

        let result = service.uninstall(plan: plan, selectedTraceURLs: [], mode: .moveToTrash)
        #expect(result.succeeded)
        #expect(result.appRemovalMethod == .finderAppleEvent)
        #expect(backend.finderBatches.count == 1)
        #expect(backend.adminBatches.isEmpty)
    }

    @Test("Tier 2 Automation denied escalates to Tier 3 Admin privileges and succeeds")
    func tier3AdminEscalationAfterAutomationDenied() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "RootOwned.app",
            bundleID: "com.example.rootowned",
            displayName: "RootOwned"
        )
        let backend = MockAppUninstallBackend()
        backend.trashHandler = { _ in throw POSIXError(.EPERM) }
        backend.finderHandler = { _ in .automationDenied }
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)

        let result = service.uninstall(plan: plan, selectedTraceURLs: [], mode: .moveToTrash)
        #expect(result.succeeded)
        #expect(result.appRemovalMethod == .administratorPrivileges)
        #expect(result.needsAutomationPermission)
        #expect(backend.adminBatches.count == 1)
    }

    @Test("Tier 2 user cancel stops immediately without escalating to Admin")
    func tier2UserCancelAbortsWithoutAdmin() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "CancelApp.app",
            bundleID: "com.example.cancel",
            displayName: "CancelApp"
        )
        let backend = MockAppUninstallBackend()
        backend.trashHandler = { _ in throw CocoaError(.fileWriteNoPermission) }
        backend.finderHandler = { _ in .userCancelled }
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)

        let result = service.uninstall(plan: plan, selectedTraceURLs: [], mode: .moveToTrash)
        #expect(result.userCancelled)
        #expect(!result.appRemoved)
        #expect(backend.adminBatches.isEmpty)
        #expect(FileManager.default.fileExists(atPath: appURL.path))
    }

    @Test("System LaunchDaemons and root app batch into a single Admin call with bootout paths")
    func batchesSystemDaemonsIntoSingleAdminCall() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, sysLib, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "DaemonApp.app",
            bundleID: "com.example.daemonapp",
            displayName: "DaemonApp"
        )
        let daemonURL = sysLib.appendingPathComponent("LaunchDaemons/com.example.daemonapp.helper.plist")
        try writePayload(at: daemonURL)

        let backend = MockAppUninstallBackend()
        backend.trashHandler = { _ in throw POSIXError(.EACCES) }
        backend.finderHandler = { _ in .automationDenied }
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)

        let result = service.uninstall(plan: plan, selectedTraceURLs: [daemonURL], mode: .moveToTrash)
        #expect(result.succeeded)
        #expect(backend.adminBatches.count == 1)
        #expect(backend.adminBatches[0].urls.count == 2)
        #expect(backend.adminBatches[0].bootoutDaemons == [daemonURL.standardizedFileURL])
    }

    @Test("Flags needsAppManagementPermission when app still exists after Tier 3 permission denied")
    func flagsAppManagementPermissionWhenBlocked() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "BlockedApp.app",
            bundleID: "com.example.blocked",
            displayName: "BlockedApp"
        )
        let backend = MockAppUninstallBackend()
        backend.trashHandler = { _ in throw POSIXError(.EPERM) }
        backend.finderHandler = { _ in .permissionDenied }
        backend.adminHandler = { _, _, _, _, _, _ in .permissionDenied }
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)

        let result = service.uninstall(plan: plan, selectedTraceURLs: [], mode: .moveToTrash)
        #expect(!result.succeeded)
        #expect(!result.appRemoved)
        #expect(result.needsAppManagementPermission)
    }

    @Test("Escapes spaces, quotes, backslashes, and shell metacharacters in AppleScript and shell commands")
    func escapesSpecialCharactersSafely() {
        let tricky = URL(fileURLWithPath: "/Applications/Bob's \"App\" \\ $(id) `uname`.app")
        let script = AppUninstallService.buildFinderTrashAppleScript(for: [tricky])
        #expect(script != nil)
        #expect(script?.contains("\\\\") == true)
        #expect(script?.contains("\\\"") == true)
        #expect(script?.contains("tell application \"Finder\"") == true)

        let shellCmd = AppUninstallService.buildPrivilegedRemovalShellCommand(
            urls: [tricky],
            bootoutLaunchDaemonPaths: [],
            mode: .moveToTrash,
            userTrashDirectory: URL(fileURLWithPath: "/Users/test/.Trash"),
            ownerUID: 501,
            ownerGID: 20
        )
        #expect(shellCmd != nil)
        #expect(shellCmd?.contains("'\\''") == true)
        #expect(shellCmd?.contains("$(id)") == true)
        #expect(shellCmd?.contains("/bin/sh -c") == true)

        // Control chars must be rejected
        let bad = URL(fileURLWithPath: "/Applications/Bad\nApp.app")
        #expect(AppUninstallService.buildFinderTrashAppleScript(for: [bad]) == nil)
        #expect(
            AppUninstallService.buildPrivilegedRemovalShellCommand(
                urls: [bad],
                bootoutLaunchDaemonPaths: [],
                mode: .deleteImmediately,
                userTrashDirectory: URL(fileURLWithPath: "/Users/test/.Trash"),
                ownerUID: 501,
                ownerGID: 20
            ) == nil
        )

        #expect(
            SystemAppUninstallBackend.classifyOsascriptError(
                stderr: "execution error: User canceled. (-128)",
                status: 1,
                treatNotAuthorizedAsAutomationDenied: true
            ) == .userCancelled
        )
        #expect(
            SystemAppUninstallBackend.classifyOsascriptError(
                stderr: "Not authorized to send Apple events to Finder. (-1743)",
                status: 1,
                treatNotAuthorizedAsAutomationDenied: true
            ) == .automationDenied
        )
        #expect(
            SystemAppUninstallBackend.classifyOsascriptError(
                stderr: "Operation not permitted",
                status: 1,
                treatNotAuthorizedAsAutomationDenied: false
            ) == .permissionDenied
        )
    }

    // MARK: - 5 & 6. Settings & URL Helper

    @Test("UserSettings.promptAppUninstallCleanup defaults true, round-trips JSON, and handles legacy JSON")
    func settingsRoundTripAndDefault() throws {
        let defaultSettings = UserSettings()
        #expect(defaultSettings.promptAppUninstallCleanup == true)

        var disabled = UserSettings()
        disabled.promptAppUninstallCleanup = false
        let encoded = try JSONEncoder().encode(disabled)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.promptAppUninstallCleanup == false)

        let legacyJSON = Data("{\"confirmDelete\":true}".utf8)
        let legacyDecoded = try JSONDecoder().decode(UserSettings.self, from: legacyJSON)
        #expect(legacyDecoded.confirmDelete == true)
        #expect(legacyDecoded.promptAppUninstallCleanup == true)
    }

    @Test("App Management System Settings URL matches Privacy_AppBundles")
    func appManagementURLMatchesExpectedScheme() {
        #expect(
            FileService.appManagementSettingsURLString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles"
        )
        #expect(FileService.appManagementSettingsURL?.absoluteString == FileService.appManagementSettingsURLString)
    }

    // MARK: - 7. Sheet Controller & MainWindowController Integration

    @Test("AppUninstallSheetController manages default selection, toggle, user-only, deselect, and decisions")
    func sheetControllerSelectionAndDecisions() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "SheetApp.app",
            bundleID: "com.example.sheetapp",
            displayName: "SheetApp"
        )
        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.sheetapp"),
            category: .caches,
            scope: .user,
            sizeBytes: 1024
        )
        let sharedGroup = AppTraceItem(
            url: userLib.appendingPathComponent("Group Containers/TEAM.shared"),
            category: .groupContainers,
            scope: .user,
            sizeBytes: 2048,
            isSharedWithOtherApps: true,
            sharedAppNames: ["OtherApp"]
        )
        let sysDaemon = AppTraceItem(
            url: sysLib.appendingPathComponent("LaunchDaemons/com.example.sheetapp.plist"),
            category: .launchDaemons,
            scope: .system,
            sizeBytes: 512
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "SheetApp",
            bundleName: "SheetApp",
            bundleIdentifier: "com.example.sheetapp",
            version: "1.0",
            executableName: "SheetApp",
            appSizeBytes: 4096
        )
        let plan = AppUninstallPlan(app: identity, traces: [userCache, sharedGroup, sysDaemon], hasFullDiskAccess: false)

        let controller = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)
        #expect(controller.selectedTraceURLs == [userCache.url])

        controller.toggleTrace(id: sysDaemon.id)
        #expect(controller.selectedTraceURLs.count == 2)

        controller.selectUserTraces()
        #expect(controller.selectedTraceURLs == [userCache.url])

        controller.deselectAllTraces()
        #expect(controller.selectedTraceURLs.isEmpty)

        controller.toggleTrace(id: userCache.id)
        controller.confirmAppAndTracesAction()
        #expect(controller.decision == .appAndTraces([userCache.url], accompanyingNonAppURLs: []))

        let appOnlyController = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)
        appOnlyController.confirmAppOnlyAction()
        #expect(appOnlyController.decision == .appOnly(accompanyingNonAppURLs: []))

        let cancelController = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)
        cancelController.cancelAction()
        #expect(cancelController.decision == .cancel)
    }

    @Test("AppUninstallSheetController discloses co-selected non-app items, toggles selection, and updates copy")
    func sheetControllerMixedSelectionDisclosure() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "MixedApp.app",
            bundleID: "com.example.mixed",
            displayName: "MixedApp"
        )
        let folderURL = appsDir.appendingPathComponent("ProjectFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let noteURL = appsDir.appendingPathComponent("Notes.txt")
        try writePayload(at: noteURL, bytes: 2048)

        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.mixed"),
            category: .caches,
            scope: .user,
            sizeBytes: 1024
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "MixedApp",
            bundleName: "MixedApp",
            bundleIdentifier: "com.example.mixed",
            version: "1.0",
            executableName: "MixedApp",
            appSizeBytes: 4096
        )
        let plan = AppUninstallPlan(app: identity, traces: [userCache], hasFullDiskAccess: true)
        let nonAppEntries = [FileService.makeEntry(for: folderURL), FileService.makeEntry(for: noteURL)]

        let controller = AppUninstallSheetController(
            plans: [plan],
            accompanyingNonAppEntries: nonAppEntries,
            mode: .moveToTrash
        )
        #expect(controller.selectedAccompanyingNonAppURLs.count == 2)
        #expect(controller.selectedAccompanyingNonAppByteCount >= 2048)
        #expect(controller.titleLabel.stringValue.contains("MixedApp"))
        #expect(controller.nonAppSummaryLabel.stringValue.contains("2"))
        #expect(controller.appOnlyButton.title.contains("2"))

        let folderKey = AppUninstallService.normalizedPathKey(for: folderURL)
        controller.toggleAccompanyingNonApp(id: folderKey)
        #expect(controller.selectedAccompanyingNonAppURLs == [noteURL.standardizedFileURL])
        #expect(controller.appOnlyButton.title.contains("1"))

        controller.confirmAppAndTracesAction()
        #expect(
            controller.decision
                == .appAndTraces([userCache.url], accompanyingNonAppURLs: [noteURL.standardizedFileURL])
        )
    }

    @Test("AppUninstallSheetController disables Return keyEquivalent and glyph in deleteImmediately mode")
    func sheetControllerDeleteImmediatelyKeyEquivalentSafety() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "DangerApp.app",
            bundleID: "com.example.danger",
            displayName: "DangerApp"
        )
        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.danger"),
            category: .caches,
            scope: .user,
            sizeBytes: 512
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "DangerApp",
            bundleName: "DangerApp",
            bundleIdentifier: "com.example.danger",
            version: "1.0",
            executableName: "DangerApp",
            appSizeBytes: 2048
        )
        let planWithTraces = AppUninstallPlan(app: identity, traces: [userCache], hasFullDiskAccess: true)
        let planWithoutTraces = AppUninstallPlan(app: identity, traces: [], hasFullDiskAccess: true)

        let deleteWithTraces = AppUninstallSheetController(plans: [planWithTraces], mode: .deleteImmediately)
        #expect(deleteWithTraces.confirmCleanButton.keyEquivalent.isEmpty)
        #expect(deleteWithTraces.confirmCleanButton.toolTip?.contains("↵") != true)
        #expect(deleteWithTraces.cancelButton.keyEquivalent == "\u{1b}")

        let deleteWithoutTraces = AppUninstallSheetController(plans: [planWithoutTraces], mode: .deleteImmediately)
        #expect(deleteWithoutTraces.confirmCleanButton.keyEquivalent.isEmpty)
        #expect(deleteWithoutTraces.confirmCleanButton.toolTip?.contains("↵") != true)
        #expect(deleteWithoutTraces.cancelButton.keyEquivalent == "\u{1b}")

        let trashController = AppUninstallSheetController(plans: [planWithTraces], mode: .moveToTrash)
        #expect(trashController.confirmCleanButton.keyEquivalent == "\r")
        #expect(trashController.confirmCleanButton.toolTip?.contains("↵") == true)
    }

    @Test("AppUninstallSheetController scales row heights and vertical layout via DesignTokens.scaledDimension")
    func sheetControllerScaledRowHeights() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "ScaleApp.app",
            bundleID: "com.example.scale",
            displayName: "ScaleApp"
        )
        let noteURL = appsDir.appendingPathComponent("Readme.md")
        try writePayload(at: noteURL, bytes: 256)
        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.scale"),
            category: .caches,
            scope: .user,
            sizeBytes: 128
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "ScaleApp",
            bundleName: "ScaleApp",
            bundleIdentifier: "com.example.scale",
            version: "1.0",
            executableName: "ScaleApp",
            appSizeBytes: 1024
        )
        let plan = AppUninstallPlan(app: identity, traces: [userCache], hasFullDiskAccess: true)
        let nonAppEntries = [FileService.makeEntry(for: noteURL)]

        DesignTokens.configureTextScale(1.0)
        let defaultController = AppUninstallSheetController(
            plans: [plan],
            accompanyingNonAppEntries: nonAppEntries,
            mode: .moveToTrash
        )
        let defaultTraceRowHeight = defaultController.traceRowHeight
        let defaultNonAppRowHeight = defaultController.nonAppRowHeight
        #expect(defaultTraceRowHeight == DesignTokens.scaledDimension(48, for: 1.0))
        #expect(defaultNonAppRowHeight == DesignTokens.scaledDimension(48, for: 1.0))

        DesignTokens.configureTextScale(1.5)
        let scaledController = AppUninstallSheetController(
            plans: [plan],
            accompanyingNonAppEntries: nonAppEntries,
            mode: .moveToTrash
        )
        let expectedScaledHeight = DesignTokens.scaledDimension(48, for: 1.5)
        #expect(scaledController.traceRowHeight == expectedScaledHeight)
        #expect(scaledController.traceRowHeight > defaultTraceRowHeight)
        #expect(scaledController.nonAppRowHeight == expectedScaledHeight)
        #expect(scaledController.nonAppRowHeight > defaultNonAppRowHeight)

        let traceMetrics = try #require(scaledController.traceRowMetricsForTesting)
        #expect(traceMetrics.rowHeight == expectedScaledHeight)
        #expect(traceMetrics.titleFrame.maxY <= traceMetrics.pathFrame.minY)
        #expect(traceMetrics.pathFrame.maxY <= traceMetrics.rowHeight)

        let nonAppMetrics = try #require(scaledController.nonAppRowMetricsForTesting)
        #expect(nonAppMetrics.rowHeight == expectedScaledHeight)
        #expect(nonAppMetrics.titleFrame.maxY <= nonAppMetrics.pathFrame.minY)
        #expect(nonAppMetrics.pathFrame.maxY <= nonAppMetrics.rowHeight)
    }

    @Test("Tier 3 privileged shell script continues past failures and parses per-item error messages")
    func tier3PrivilegedScriptContinuationAndPerItemErrors() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, sysLib, trashDir) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "Tier3App.app",
            bundleID: "com.example.tier3",
            displayName: "Tier3App"
        )
        let daemon1 = sysLib.appendingPathComponent("LaunchDaemons/com.example.tier3.a.plist")
        let daemon2 = sysLib.appendingPathComponent("LaunchDaemons/com.example.tier3.b.plist")
        try writePayload(at: daemon1, bytes: 64)
        try writePayload(at: daemon2, bytes: 64)

        let shellCmd = try #require(
            AppUninstallService.buildPrivilegedRemovalShellCommand(
                urls: [appURL, daemon1, daemon2],
                bootoutLaunchDaemonPaths: [daemon1, daemon2],
                mode: .moveToTrash,
                userTrashDirectory: trashDir,
                ownerUID: 501,
                ownerGID: 20
            )
        )
        #expect(!shellCmd.contains("|| exit 1"))
        #expect(shellCmd.contains("GOTOO_ITEM_ERROR"))

        let stderr =
            "execution error: GOTOO_ITEM_ERROR\t\(appURL.path)\tmv: Operation not permitted\r"
            + "GOTOO_ITEM_ERROR\t\(daemon2.path)\tmv: Resource busy (1)"
        let classified = SystemAppUninstallBackend.classifyOsascriptError(
            stderr: stderr,
            status: 1,
            treatNotAuthorizedAsAutomationDenied: false
        )
        #expect(classified == .failed(stderr))

        let parsed = AppUninstallService.parsePrivilegedItemErrors(from: stderr)
        #expect(parsed[AppUninstallService.normalizedPathKey(for: appURL)] == "mv: Operation not permitted")
        #expect(parsed[AppUninstallService.normalizedPathKey(for: daemon2)] == "mv: Resource busy")

        let backend = MockAppUninstallBackend()
        backend.trashHandler = { _ in
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EACCES.rawValue))
        }
        backend.finderHandler = { _ in .automationDenied }
        backend.adminHandler = { _, _, _, _, _, _ in
            try? FileManager.default.removeItem(at: daemon1)
            return .failed(stderr)
        }
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)
        let result = service.uninstall(plan: plan, selectedTraceURLs: [daemon1, daemon2], mode: .moveToTrash)

        #expect(!result.appRemoved)
        #expect(result.needsAppManagementPermission)
        #expect(result.removedTraceURLs.contains(daemon1.standardizedFileURL))
        let appFailure = result.failedItems.first { AppUninstallService.normalizedPathKey(for: $0.url) == AppUninstallService.normalizedPathKey(for: appURL) }
        let daemon2Failure = result.failedItems.first {
            AppUninstallService.normalizedPathKey(for: $0.url) == AppUninstallService.normalizedPathKey(for: daemon2)
        }
        #expect(appFailure?.errorMessage == "mv: Operation not permitted")
        #expect(daemon2Failure?.errorMessage == "mv: Resource busy")
    }

    private func allDescendants(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for sub in root.subviews {
            result.append(contentsOf: allDescendants(in: sub))
        }
        return result
    }

    @Test("AppUninstallSheetController enforces visual keyViewLoopRoots and safe initial focus")
    func sheetControllerFocusOrderWithTracesAndEmptyList() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "FocusApp.app",
            bundleID: "com.example.focusapp",
            displayName: "FocusApp"
        )
        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.focusapp"),
            category: .caches,
            scope: .user,
            sizeBytes: 1024
        )
        let sysDaemon = AppTraceItem(
            url: sysLib.appendingPathComponent("LaunchDaemons/com.example.focusapp.plist"),
            category: .launchDaemons,
            scope: .system,
            sizeBytes: 512
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "FocusApp",
            bundleName: "FocusApp",
            bundleIdentifier: "com.example.focusapp",
            version: "1.0",
            executableName: "FocusApp",
            appSizeBytes: 4096
        )
        let planWithTraces = AppUninstallPlan(
            app: identity,
            traces: [userCache, sysDaemon],
            hasFullDiskAccess: false
        )

        let controller = AppUninstallSheetController(plans: [planWithTraces], mode: .moveToTrash)
        let roots = controller.keyViewLoopRoots()
        #expect(roots.count == 7)

        let loop = controller.rebuildKeyViewLoop()
        let openSettingsTitle = GotooL10n.text("appUninstall.sheet.openSettings", defaultValue: "Open Settings")
        let selectUserTitle = GotooL10n.text("appUninstall.sheet.selectUserTraces", defaultValue: "Select User Traces")
        let deselectAllTitle = GotooL10n.text("appUninstall.sheet.deselectAll", defaultValue: "Deselect All")
        let cancelTitle = GotooL10n.text("common.cancel", defaultValue: "Cancel")
        let appOnlyTitle = GotooL10n.text("appUninstall.sheet.moveAppOnly", defaultValue: "Move App Only")

        let fdaIndex = loop.firstIndex { ($0 as? NSButton)?.title == openSettingsTitle }
        let selectUserIndex = loop.firstIndex { ($0 as? NSButton)?.title == selectUserTitle }
        let deselectIndex = loop.firstIndex { ($0 as? NSButton)?.title == deselectAllTitle }
        let firstCheckboxIndex = loop.firstIndex { $0 is GotooCheckBox }
        let lastCheckboxIndex = loop.lastIndex { $0 is GotooCheckBox }
        let cancelIndex = loop.firstIndex { ($0 as? NSButton)?.title == cancelTitle }
        let appOnlyIndex = loop.firstIndex { ($0 as? NSButton)?.title == appOnlyTitle }

        let resolvedFda = try #require(fdaIndex)
        let resolvedSelectUser = try #require(selectUserIndex)
        let resolvedDeselect = try #require(deselectIndex)
        let resolvedFirstCheckbox = try #require(firstCheckboxIndex)
        let resolvedLastCheckbox = try #require(lastCheckboxIndex)
        let resolvedCancel = try #require(cancelIndex)
        let resolvedAppOnly = try #require(appOnlyIndex)

        #expect(resolvedFda < resolvedSelectUser)
        #expect(resolvedSelectUser < resolvedDeselect)
        #expect(resolvedDeselect < resolvedFirstCheckbox)
        #expect(resolvedLastCheckbox < resolvedCancel)
        #expect(resolvedCancel < resolvedAppOnly)
        #expect(resolvedAppOnly < loop.count - 1)

        let preferredWithTraces = try #require(controller.preferredInitialFirstResponder())
        #expect((preferredWithTraces as? NSButton)?.title == selectUserTitle)
        #expect(controller.window?.initialFirstResponder === preferredWithTraces)

        // Empty trace list skips hidden trace controls and focuses Cancel
        let emptyPlan = AppUninstallPlan(app: identity, traces: [], hasFullDiskAccess: true)
        let emptyController = AppUninstallSheetController(plans: [emptyPlan], mode: .moveToTrash)
        let emptyRoots = emptyController.keyViewLoopRoots()
        #expect(emptyRoots.count == 2)
        let emptyLoop = emptyController.rebuildKeyViewLoop()
        #expect(emptyLoop.count == 2)
        let preferredEmpty = try #require(emptyController.preferredInitialFirstResponder())
        #expect((preferredEmpty as? NSButton)?.title == cancelTitle)
        #expect(emptyController.window?.initialFirstResponder === preferredEmpty)
    }

    @Test("AppUninstallSheetController renders GotooStatusBadge for Shared and System Admin traces")
    func sheetControllerUsesStatusBadgesForSharedAndSystemTraces() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "BadgeApp.app",
            bundleID: "com.example.badgeapp",
            displayName: "BadgeApp"
        )
        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.badgeapp"),
            category: .caches,
            scope: .user,
            sizeBytes: 1024
        )
        let sharedGroup = AppTraceItem(
            url: userLib.appendingPathComponent("Group Containers/TEAM.shared"),
            category: .groupContainers,
            scope: .user,
            sizeBytes: 2048,
            isSharedWithOtherApps: true,
            sharedAppNames: ["OtherApp"]
        )
        let sysDaemon = AppTraceItem(
            url: sysLib.appendingPathComponent("LaunchDaemons/com.example.badgeapp.plist"),
            category: .launchDaemons,
            scope: .system,
            sizeBytes: 512
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "BadgeApp",
            bundleName: "BadgeApp",
            bundleIdentifier: "com.example.badgeapp",
            version: "1.0",
            executableName: "BadgeApp",
            appSizeBytes: 4096
        )
        let plan = AppUninstallPlan(app: identity, traces: [userCache, sharedGroup, sysDaemon], hasFullDiskAccess: true)
        let controller = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)
        let content = try #require(controller.window?.contentView)

        let badges = allDescendants(in: content).compactMap { $0 as? GotooStatusBadge }
        #expect(badges.count == 3)

        let visibleBadgeTexts = badges.filter { !$0.isHidden }.map(\.text)
        let expectedShared = GotooL10n.text("appUninstall.sheet.badgeShared", defaultValue: "Shared")
        let expectedSystem = GotooL10n.text("appUninstall.sheet.badgeSystemAdmin", defaultValue: "System · Admin")
        #expect(visibleBadgeTexts.count == 2)
        #expect(visibleBadgeTexts.contains(expectedShared))
        #expect(visibleBadgeTexts.contains(expectedSystem))
    }

    @Test("AppUninstallSheetController conforms to TextScaleResponsive and expands rows and notices at 200% scale")
    func sheetControllerScalesAt200PercentAndRegistersForThemeUpdates() throws {
        _ = NSApplication.shared
        let prevScale = AppState.shared.settings.textScale
        defer { AppState.shared.applyTextScale(prevScale) }
        AppState.shared.applyTextScale(1.0)

        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "ScaleApp.app",
            bundleID: "com.example.scaleapp",
            displayName: "ScaleApp"
        )
        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.scaleapp"),
            category: .caches,
            scope: .user,
            sizeBytes: 1024
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "ScaleApp",
            bundleName: "ScaleApp",
            bundleIdentifier: "com.example.scaleapp",
            version: "1.0",
            executableName: "ScaleApp",
            appSizeBytes: 4096,
            isRunning: true
        )
        let plan = AppUninstallPlan(app: identity, traces: [userCache], hasFullDiskAccess: false)
        let controller = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)

        let responsive: any TextScaleResponsive = controller
        _ = responsive
        let isRegisteredForTheme = GotooThemeRegistry.shared.activeTargets.contains { $0 === controller }
        #expect(isRegisteredForTheme)

        let window = try #require(controller.window)
        let content = try #require(window.contentView)
        let noticeContainer = try #require(controller.keyViewLoopRoots().first)
        let noticeLabel = try #require(
            allDescendants(in: noticeContainer).compactMap { $0 as? NSTextField }.first
        )
        let firstCheckbox = try #require(allDescendants(in: content).compactMap { $0 as? GotooCheckBox }.first)
        let rowView = try #require(firstCheckbox.superview)

        #expect(noticeLabel.maximumNumberOfLines == 0)
        #expect(noticeLabel.lineBreakMode == .byWordWrapping)
        #expect(rowView is any TextScaleResponsive)
        #expect(rowView.frame.height == 48)

        let noticeHeight100 = noticeContainer.frame.height
        let sheetHeight100 = content.bounds.height
        let minHeight100 = window.minSize.height

        AppState.shared.applyTextScale(2.0)
        controller.applyTextScale()

        #expect(rowView.frame.height == DesignTokens.scaledRowHeight(48))
        #expect(rowView.frame.height == 96)
        #expect(noticeContainer.frame.height > noticeHeight100)
        #expect(content.bounds.height > sheetHeight100)
        #expect(window.minSize.height > minHeight100)
    }

    @Test("AppUninstallSheetController hides decorative icons and exposes full VoiceOver trace metadata")
    func sheetControllerVoiceOverMetadataAndHiddenDecorativeIcons() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appURL1 = try createSyntheticApp(
            in: appsDir,
            fileName: "AlphaApp.app",
            bundleID: "com.example.alpha",
            displayName: "AlphaApp"
        )
        let appURL2 = try createSyntheticApp(
            in: appsDir,
            fileName: "BetaApp.app",
            bundleID: "com.example.beta",
            displayName: "BetaApp"
        )
        let sharedGroup = AppTraceItem(
            url: userLib.appendingPathComponent("Group Containers/TEAM.shared"),
            category: .groupContainers,
            scope: .user,
            sizeBytes: 2048,
            isSharedWithOtherApps: true,
            sharedAppNames: ["PartnerApp", "HelperApp"]
        )
        let sysDaemon = AppTraceItem(
            url: sysLib.appendingPathComponent("LaunchDaemons/com.example.beta.plist"),
            category: .launchDaemons,
            scope: .system,
            sizeBytes: 512
        )
        let id1 = AppBundleIdentity(
            appURL: appURL1,
            displayName: "AlphaApp",
            bundleName: "AlphaApp",
            bundleIdentifier: "com.example.alpha",
            version: "1.0",
            executableName: "AlphaApp",
            appSizeBytes: 4096,
            isRunning: true
        )
        let id2 = AppBundleIdentity(
            appURL: appURL2,
            displayName: "BetaApp",
            bundleName: "BetaApp",
            bundleIdentifier: "com.example.beta",
            version: "1.0",
            executableName: "BetaApp",
            appSizeBytes: 2048
        )
        let plan1 = AppUninstallPlan(app: id1, traces: [sharedGroup], hasFullDiskAccess: false)
        let plan2 = AppUninstallPlan(app: id2, traces: [sysDaemon], hasFullDiskAccess: true)

        let controller = AppUninstallSheetController(plans: [plan1, plan2], mode: .moveToTrash)
        let content = try #require(controller.window?.contentView)
        let descendants = allDescendants(in: content)

        let imageViews = descendants.compactMap { $0 as? NSImageView }
        #expect(!imageViews.isEmpty)
        for imageView in imageViews {
            #expect(imageView.isAccessibilityElement() == false)
        }

        let symbolViews = descendants.compactMap { $0 as? GotooCenteredSymbolView }
        #expect(!symbolViews.isEmpty)
        for symbolView in symbolViews {
            #expect(symbolView.isAccessibilityElement() == false)
        }

        let checkboxes = descendants.compactMap { $0 as? GotooCheckBox }
        #expect(checkboxes.count == 2)

        let sharedLabel = try #require(checkboxes[0].accessibilityLabel())
        let sharedHelp = try #require(checkboxes[0].accessibilityHelp())
        let expectedSharedBadge = GotooL10n.text("appUninstall.sheet.badgeShared", defaultValue: "Shared")
        let expectedSharedSize = ByteCountFormatter.string(fromByteCount: sharedGroup.sizeBytes, countStyle: .file)

        #expect(sharedLabel.hasPrefix(expectedSharedBadge))
        #expect(sharedLabel.contains(expectedSharedSize))
        #expect(sharedLabel.contains("AlphaApp"))
        #expect(sharedLabel.contains(sharedGroup.category.localizedTitle))
        #expect(sharedLabel.contains(sharedGroup.url.lastPathComponent))
        #expect(!sharedLabel.contains("PartnerApp"))
        #expect(sharedHelp.contains("PartnerApp, HelperApp"))

        let sysLabel = try #require(checkboxes[1].accessibilityLabel())
        let sysHelp = try #require(checkboxes[1].accessibilityHelp())
        let expectedSystemBadge = GotooL10n.text("appUninstall.sheet.badgeSystemAdmin", defaultValue: "System · Admin")
        let expectedAuthHint = GotooL10n.text("appUninstall.sheet.mayRequestAuth", defaultValue: "Admin auth may be requested")
        #expect(sysLabel.hasPrefix(expectedSystemBadge))
        #expect(sysLabel.contains("BetaApp"))
        #expect(sysLabel.contains(sysDaemon.url.lastPathComponent))
        #expect(sysHelp.contains(expectedAuthHint))
    }

    @Test("AppUninstallSheetController announces debounced selection totals via AccessibilityAnnouncementService")
    func sheetControllerDebouncesSelectionAnnouncements() throws {
        final class MockPoster: AccessibilityAnnouncementPosting {
            var posted: [(message: String, priority: NSAccessibilityPriorityLevel, element: Any?)] = []

            func postAnnouncement(
                _ message: String,
                priority: NSAccessibilityPriorityLevel,
                element: Any?
            ) {
                posted.append((message, priority, element))
            }
        }

        final class ManualScheduler: AccessibilityAnnouncementScheduling {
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

            var now = Date(timeIntervalSince1970: 1_700_000_000)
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

        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (_, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "AnnounceApp.app",
            bundleID: "com.example.announce",
            displayName: "AnnounceApp"
        )
        let userCache = AppTraceItem(
            url: userLib.appendingPathComponent("Caches/com.example.announce"),
            category: .caches,
            scope: .user,
            sizeBytes: 1024
        )
        let sysDaemon = AppTraceItem(
            url: sysLib.appendingPathComponent("LaunchDaemons/com.example.announce.plist"),
            category: .launchDaemons,
            scope: .system,
            sizeBytes: 512
        )
        let identity = AppBundleIdentity(
            appURL: appURL,
            displayName: "AnnounceApp",
            bundleName: "AnnounceApp",
            bundleIdentifier: "com.example.announce",
            version: "1.0",
            executableName: "AnnounceApp",
            appSizeBytes: 4096
        )
        let plan = AppUninstallPlan(app: identity, traces: [userCache, sysDaemon], hasFullDiskAccess: true)

        let poster = MockPoster()
        let scheduler = ManualScheduler()
        let service = AccessibilityAnnouncementService(
            poster: poster,
            scheduler: scheduler,
            nowProvider: { scheduler.now },
            isLowPriorityEnabled: { true }
        )

        let controller = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)
        controller.announcementService = service
        #expect(poster.posted.isEmpty)

        // Rapid mutations coalesce within the 0.25s fileTools debounce window
        controller.toggleTrace(id: sysDaemon.id)
        controller.deselectAllTraces()
        #expect(poster.posted.isEmpty)

        scheduler.advance(by: 0.3)
        #expect(poster.posted.count == 1)
        #expect(poster.posted[0].priority == .medium)
        let firstElementIsWindow = (poster.posted[0].element as? NSWindow) === controller.window
        #expect(firstElementIsWindow)
        let zeroSummary = String(
            format: GotooL10n.text(
                "appUninstall.sheet.tracesSummaryFormat",
                defaultValue: "%lld associated traces found · %lld selected (%@)"
            ),
            Int64(2),
            Int64(0),
            ByteCountFormatter.string(fromByteCount: 0, countStyle: .file)
        )
        #expect(poster.posted[0].message == zeroSummary)

        controller.selectUserTraces()
        scheduler.advance(by: 0.3)
        #expect(poster.posted.count == 2)
        let oneSummary = String(
            format: GotooL10n.text(
                "appUninstall.sheet.tracesSummaryFormat",
                defaultValue: "%lld associated traces found · %lld selected (%@)"
            ),
            Int64(2),
            Int64(1),
            ByteCountFormatter.string(fromByteCount: userCache.sizeBytes, countStyle: .file)
        )
        #expect(poster.posted[1].message == oneSummary)
    }

    @Test("MainWindowController intercepts installed .app moveToTrash and runs selected trace cleanup")
    func mainWindowControllerInterceptsAppDeletion() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "InterceptApp.app",
            bundleID: "com.example.intercept",
            displayName: "InterceptApp"
        )
        let cacheURL = userLib.appendingPathComponent("Caches/com.example.intercept")
        try writePayload(at: cacheURL.appendingPathComponent("cache.dat"), bytes: 256)

        let settingsURL = root.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        state.updateSettings { $0.promptAppUninstallCleanup = true }

        let backend = MockAppUninstallBackend()
        let service = AppUninstallService(backend: backend, environment: env)

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        controller.appUninstallService = service

        var observedPlans: [AppUninstallPlan] = []
        AppUninstallSheetController.presentationHandlerForTesting = { plans, nonApps, mode in
            observedPlans = plans
            #expect(nonApps.isEmpty)
            #expect(mode == .moveToTrash)
            return .appAndTraces(
                plans.flatMap { $0.traces.filter(\.isSelectedByDefault).map(\.url) },
                accompanyingNonAppURLs: nonApps.map(\.url)
            )
        }
        defer {
            AppUninstallSheetController.presentationHandlerForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let entry = FileService.makeEntry(for: appURL)
        let task = controller.moveToTrash(entries: [entry])
        await task?.value

        #expect(observedPlans.count == 1)
        #expect(observedPlans[0].traces.count == 1)
        #expect(!FileManager.default.fileExists(atPath: appURL.path))
        #expect(!FileManager.default.fileExists(atPath: cacheURL.path))
    }

    @Test("MainWindowController forwards co-selected non-app items to sheet and only deletes confirmed ones")
    func mainWindowControllerMixedSelectionConfirmation() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "MixedDelete.app",
            bundleID: "com.example.mixeddelete",
            displayName: "MixedDelete"
        )
        let cacheURL = userLib.appendingPathComponent("Caches/com.example.mixeddelete")
        try writePayload(at: cacheURL.appendingPathComponent("cache.dat"), bytes: 128)
        let keepFileURL = appsDir.appendingPathComponent("KeepMe.txt")
        let removeFileURL = appsDir.appendingPathComponent("RemoveMe.txt")
        try writePayload(at: keepFileURL, bytes: 64)
        try writePayload(at: removeFileURL, bytes: 64)

        let settingsURL = root.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        state.updateSettings { $0.promptAppUninstallCleanup = true }

        let backend = MockAppUninstallBackend()
        let service = AppUninstallService(backend: backend, environment: env)

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        controller.appUninstallService = service

        var observedNonAppURLs: [URL] = []
        AppUninstallSheetController.presentationHandlerForTesting = { plans, nonApps, mode in
            observedNonAppURLs = nonApps.map(\.url)
            #expect(mode == .deleteImmediately)
            return .appAndTraces(
                plans.flatMap { $0.traces.filter(\.isSelectedByDefault).map(\.url) },
                accompanyingNonAppURLs: [removeFileURL]
            )
        }
        defer {
            AppUninstallSheetController.presentationHandlerForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let entries = [
            FileService.makeEntry(for: appURL),
            FileService.makeEntry(for: keepFileURL),
            FileService.makeEntry(for: removeFileURL),
        ]
        let task = controller.deleteDirectly(entries: entries)
        await task?.value

        #expect(observedNonAppURLs.count == 2)
        #expect(!FileManager.default.fileExists(atPath: appURL.path))
        #expect(!FileManager.default.fileExists(atPath: cacheURL.path))
        #expect(!FileManager.default.fileExists(atPath: removeFileURL.path))
        #expect(FileManager.default.fileExists(atPath: keepFileURL.path))
        #expect(state.statusSeverity == .success)
        #expect(
            state.statusMessage
                == String(
                    format: GotooL10n.text(
                        "appUninstall.status.succeededWithTracesAndNonApp",
                        defaultValue: "Removed %lld app(s), %lld leftover item(s), and %lld other item(s)"
                    ),
                    Int64(1),
                    Int64(1),
                    Int64(1)
                )
        )
    }

    @Test("MainWindowController exposes cancellable status-bar progress during quit polling")
    func mainWindowControllerCancellableQuitPolling() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, _, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "BusyApp.app",
            bundleID: "com.example.busy",
            displayName: "BusyApp"
        )

        let settingsURL = root.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        state.updateSettings { $0.promptAppUninstallCleanup = true }

        let backend = MockAppUninstallBackend()
        backend.runningPIDsHandler = { _, _ in [4242] }
        let service = AppUninstallService(backend: backend, environment: env)

        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        controller.appUninstallService = service

        var observedQuitStatus = false
        var observedCancelAction = false
        let token = state.observe(.status) {
            if state.statusMessage.contains("BusyApp"), let action = state.statusAction {
                observedQuitStatus = true
                if action.title == GotooL10n.text("common.cancel", defaultValue: "Cancel") {
                    observedCancelAction = true
                    action.handler()
                }
            }
        }
        AppUninstallSheetController.presentationHandlerForTesting = { _, nonApps, _ in
            .appOnly(accompanyingNonAppURLs: nonApps.map(\.url))
        }
        defer {
            state.removeObserver(token)
            AppUninstallSheetController.presentationHandlerForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let task = controller.uninstallApps(entries: [FileService.makeEntry(for: appURL)], mode: .moveToTrash)
        await task.value

        #expect(observedQuitStatus)
        #expect(observedCancelAction)
        #expect(FileManager.default.fileExists(atPath: appURL.path))
        #expect(state.statusMessage == GotooL10n.text("appUninstall.status.cancelled", defaultValue: "Uninstall cancelled"))
    }

    @Test("MainWindowController serializes App Management alert and retains Undo on partial failures")
    func mainWindowControllerPartialFailureAlertAndUndoRetention() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "PartialApp.app",
            bundleID: "com.example.partial",
            displayName: "PartialApp"
        )
        let cacheURL = userLib.appendingPathComponent("Caches/com.example.partial")
        try writePayload(at: cacheURL.appendingPathComponent("cache.dat"), bytes: 128)
        let daemonURL = sysLib.appendingPathComponent("LaunchDaemons/com.example.partial.plist")
        try writePayload(at: daemonURL, bytes: 64)

        let settingsURL = root.appendingPathComponent("settings.json")
        let state = AppState(settingsURL: settingsURL, monitorVolumes: false)
        state.updateSettings { $0.promptAppUninstallCleanup = true }

        let backend = MockAppUninstallBackend()
        let appKey = AppUninstallService.normalizedPathKey(for: appURL)
        let daemonKey = AppUninstallService.normalizedPathKey(for: daemonURL)
        backend.trashHandler = { url in
            let key = AppUninstallService.normalizedPathKey(for: url)
            if key == appKey || key == daemonKey {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EACCES.rawValue))
            }
            let trashDest = url.deletingLastPathComponent().appendingPathComponent(".trashed-\(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: trashDest)
            return trashDest
        }
        backend.finderHandler = { _ in .automationDenied }
        backend.adminHandler = { _, _, _, _, _, _ in
            .failed(
                "GOTOO_ITEM_ERROR\t\(appURL.path)\tmv: Operation not permitted\n"
                    + "GOTOO_ITEM_ERROR\t\(daemonURL.path)\tmv: Resource busy"
            )
        }

        let service = AppUninstallService(backend: backend, environment: env)
        let controller = MainWindowController(state: state)
        controller.previewPanel.disableLiveQuickLookView = true
        controller.appUninstallService = service

        var observedConfirmTitle: String?
        var observedConfirmMessage: String?
        WindowSheetCoordinator.confirmHandlerForTesting = { title, message, _, _, _, _ in
            observedConfirmTitle = title
            observedConfirmMessage = message
            return false
        }
        AppUninstallSheetController.presentationHandlerForTesting = { plans, nonApps, _ in
            .appAndTraces(
                plans.flatMap { $0.traces.map(\.url) },
                accompanyingNonAppURLs: nonApps.map(\.url)
            )
        }
        defer {
            WindowSheetCoordinator.confirmHandlerForTesting = nil
            AppUninstallSheetController.presentationHandlerForTesting = nil
            controller.terminalPanel.terminateSession()
            controller.window?.orderOut(nil)
        }

        let task = controller.uninstallApps(entries: [FileService.makeEntry(for: appURL)], mode: .moveToTrash)
        await task.value

        #expect(observedConfirmTitle == GotooL10n.text("appUninstall.permission.title", defaultValue: "App Management Permission Required"))
        #expect(observedConfirmMessage?.contains("PartialApp") == true)
        #expect(observedConfirmMessage?.contains("com.example.partial.plist") == true)
        #expect(observedConfirmMessage?.contains("Resource busy") == true)
        #expect(state.statusSeverity == .error)
        #expect(state.statusAction?.title == GotooL10n.text("common.undo", defaultValue: "Undo"))
    }

    // MARK: - 8. Code Signature Verification & Cross-App Ownership Protection

    @Test("Unsigned bundle ignores SMPrivilegedExecutables, skips name and system traces, and leaves user traces unchecked")
    func unsignedBundleRestrictsDiscoveryAndDisablesDefaultSelection() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, sysLib, _) = try makeEnvironment(
            root: root,
            codeSignatureVerifier: { AppUninstallService.hasValidNonAdHocCodeSignature(at: $0) }
        )
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "OpenTool.app",
            bundleID: "org.opensource.opentool",
            displayName: "OpenTool",
            privilegedExecutables: ["org.opensource.opentool.privhelper": "anchor apple generic"]
        )

        let userCache = userLib.appendingPathComponent("Caches/org.opensource.opentool")
        let userPref = userLib.appendingPathComponent("Preferences/org.opensource.opentool.plist")
        let userNameSupport = userLib.appendingPathComponent("Application Support/OpenTool")
        let sysCache = sysLib.appendingPathComponent("Caches/org.opensource.opentool")
        let sysDaemon = sysLib.appendingPathComponent("LaunchDaemons/org.opensource.opentool.privhelper.plist")
        let sysHelper = sysLib.appendingPathComponent("PrivilegedHelperTools/org.opensource.opentool.privhelper")

        try writePayload(at: userCache.appendingPathComponent("cache.bin"))
        try writePayload(at: userPref)
        try writePayload(at: userNameSupport.appendingPathComponent("config.json"))
        try writePayload(at: sysCache.appendingPathComponent("sys.bin"))
        try writePayload(at: sysDaemon)
        try writePayload(at: sysHelper)

        let backend = MockAppUninstallBackend()
        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: appURL)

        #expect(!plan.app.hasValidCodeSignature)
        #expect(!plan.app.embeddedHelperBundleIDs.contains("org.opensource.opentool.privhelper"))

        let tracePaths = Set(plan.traces.map(\.url.path))
        #expect(tracePaths.contains(userCache.standardizedFileURL.path))
        #expect(tracePaths.contains(userPref.standardizedFileURL.path))
        #expect(!tracePaths.contains(userNameSupport.standardizedFileURL.path))
        #expect(!tracePaths.contains(sysCache.standardizedFileURL.path))
        #expect(!tracePaths.contains(sysDaemon.standardizedFileURL.path))
        #expect(!tracePaths.contains(sysHelper.standardizedFileURL.path))
        #expect(plan.traces.allSatisfy { $0.scope == .user })
        #expect(plan.traces.allSatisfy { !$0.isSelectedByDefault && !$0.allowDefaultSelection })

        // Uninstalling the unsigned .app bundle itself still works safely
        let result = service.uninstall(plan: plan, selectedTraceURLs: [], mode: .moveToTrash)
        #expect(result.succeeded)
        #expect(result.appRemoved)
        #expect(FileManager.default.fileExists(atPath: userCache.path))
    }

    @Test("Crafted unsigned app spoofing another installed app cannot target victim traces, helpers, or processes")
    func craftedUnsignedAppSpoofingInstalledVictimCannotTargetVictimDataOrProcesses() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, homeDir, userLib, sysLib, _) = try makeEnvironment(
            root: root,
            codeSignatureVerifier: { AppUninstallService.hasValidNonAdHocCodeSignature(at: $0) }
        )
        let userAppsDir = homeDir.appendingPathComponent("Applications", isDirectory: true)

        _ = try createSyntheticApp(
            in: appsDir,
            fileName: "VictimApp.app",
            bundleID: "com.victim.app",
            displayName: "VictimApp",
            privilegedExecutables: ["com.victim.app.helper": "anchor apple generic"],
            embeddedHelperBundleID: "com.victim.app.agent"
        )
        let spoofURL = try createSyntheticApp(
            in: userAppsDir,
            fileName: "FakeVictim.app",
            bundleID: "com.victim.app",
            displayName: "VictimApp",
            bundleName: "VictimApp",
            privilegedExecutables: ["com.victim.app.helper": "anchor apple generic"],
            embeddedHelperBundleID: "com.victim.app.agent"
        )

        try writePayload(at: userLib.appendingPathComponent("Application Support/VictimApp/vault.db"))
        try writePayload(at: userLib.appendingPathComponent("Preferences/com.victim.app.plist"))
        try writePayload(at: userLib.appendingPathComponent("Caches/com.victim.app/data.bin"))
        try writePayload(at: userLib.appendingPathComponent("LaunchAgents/com.victim.app.agent.plist"))
        try writePayload(at: sysLib.appendingPathComponent("LaunchDaemons/com.victim.app.helper.plist"))
        try writePayload(at: sysLib.appendingPathComponent("PrivilegedHelperTools/com.victim.app.helper"))

        let backend = MockAppUninstallBackend()
        var observedBundleIDs: [String?] = []
        backend.runningPIDsHandler = { bundleID, _ in
            observedBundleIDs.append(bundleID)
            return []
        }

        let service = AppUninstallService(backend: backend, environment: env)
        let plan = service.scanPlan(for: spoofURL)

        #expect(!plan.app.hasValidCodeSignature)
        #expect(plan.traces.isEmpty)
        #expect(observedBundleIDs.count == 1)
        #expect(observedBundleIDs[0] == nil)
    }

    @Test("Blocks com.apple.* and Gotoo own bundle identifier from trace matching and process fallback")
    func blocksAppleAndGotooSelfBundleIdentifiers() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let preAppsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: preAppsDir, withIntermediateDirectories: true)
        let gotooURL = try createSyntheticApp(
            in: preAppsDir,
            fileName: "Gotoo.app",
            bundleID: "com.gotoo.app",
            displayName: "Gotoo"
        )

        let (env, appsDir, _, userLib, sysLib, _) = try makeEnvironment(
            root: root,
            selfBundleURL: gotooURL,
            selfBundleIdentifier: "com.gotoo.app",
            codeSignatureVerifier: { _ in true }
        )

        let spoofAppleURL = try createSyntheticApp(
            in: appsDir,
            fileName: "SpoofApple.app",
            bundleID: "com.apple.Safari",
            displayName: "SpoofApple",
            privilegedExecutables: ["com.apple.Safari.helper": "anchor"]
        )
        let spoofGotooURL = try createSyntheticApp(
            in: appsDir,
            fileName: "SpoofGotoo.app",
            bundleID: "com.gotoo.app",
            displayName: "SpoofGotoo",
            privilegedExecutables: ["com.gotoo.app.helper": "anchor"]
        )

        try writePayload(at: userLib.appendingPathComponent("Caches/com.apple.Safari/cache.bin"))
        try writePayload(at: userLib.appendingPathComponent("Preferences/com.apple.Safari.plist"))
        try writePayload(at: sysLib.appendingPathComponent("LaunchDaemons/com.apple.Safari.helper.plist"))
        try writePayload(at: userLib.appendingPathComponent("Caches/com.gotoo.app/cache.bin"))
        try writePayload(at: userLib.appendingPathComponent("Preferences/com.gotoo.app.plist"))
        try writePayload(at: sysLib.appendingPathComponent("LaunchDaemons/com.gotoo.app.helper.plist"))

        #expect(AppUninstallService.isBlockedBundleIdentifier("com.apple.Safari", environment: env))
        #expect(AppUninstallService.isBlockedBundleIdentifier("com.gotoo.app", environment: env))
        #expect(AppUninstallService.isBlockedBundleIdentifier("com.gotoo.app.helper", environment: env))

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        #expect(service.scanPlan(for: spoofAppleURL).traces.isEmpty)
        #expect(service.scanPlan(for: spoofGotooURL).traces.isEmpty)
        #expect(
            !AppUninstallService.canFallbackToBundleIdentifierForProcessMatching(
                bundleIdentifier: "com.apple.Safari",
                appURL: spoofAppleURL,
                hasValidCodeSignature: true,
                environment: env
            )
        )
        #expect(
            !AppUninstallService.canFallbackToBundleIdentifierForProcessMatching(
                bundleIdentifier: "com.gotoo.app",
                appURL: spoofGotooURL,
                hasValidCodeSignature: true,
                environment: env
            )
        )
    }

    @Test("Side-by-side signed installs mark shared traces with isSharedWithOtherApps and disable default selection")
    func sideBySideSignedInstallsMarkSharedTraces() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, homeDir, userLib, _, _) = try makeEnvironment(
            root: root,
            codeSignatureVerifier: { _ in true }
        )
        let userAppsDir = homeDir.appendingPathComponent("Applications", isDirectory: true)

        let primaryURL = try createSyntheticApp(
            in: appsDir,
            fileName: "DualApp.app",
            bundleID: "com.example.dualapp",
            displayName: "DualApp"
        )
        _ = try createSyntheticApp(
            in: userAppsDir,
            fileName: "DualApp Beta.app",
            bundleID: "com.example.dualapp",
            displayName: "DualApp Beta"
        )

        try writePayload(at: userLib.appendingPathComponent("Application Support/DualApp/state.db"))
        try writePayload(at: userLib.appendingPathComponent("Preferences/com.example.dualapp.plist"))
        try writePayload(at: userLib.appendingPathComponent("Caches/com.example.dualapp/cache.bin"))
        try writePayload(at: userLib.appendingPathComponent("LaunchAgents/com.example.dualapp.plist"))

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let plan = service.scanPlan(for: primaryURL)

        #expect(plan.traces.count == 4)
        let bundleIDTraces = plan.traces.filter { $0.category != .applicationSupport }
        #expect(bundleIDTraces.count == 3)
        #expect(bundleIDTraces.allSatisfy { $0.isSharedWithOtherApps && !$0.isSelectedByDefault })
        #expect(bundleIDTraces.allSatisfy { $0.sharedAppNames.contains("DualApp Beta") })
    }

    @Test("Process matching prefers canonical bundleURL path and restricts bundleIdentifier fallback")
    func processMatchingPrefersBundlePathAndRestrictsFallback() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, homeDir, _, _, _) = try makeEnvironment(
            root: root,
            codeSignatureVerifier: { _ in true }
        )
        let userAppsDir = homeDir.appendingPathComponent("Applications", isDirectory: true)

        let primaryURL = try createSyntheticApp(
            in: appsDir,
            fileName: "UniqueApp.app",
            bundleID: "com.example.uniqueapp",
            displayName: "UniqueApp"
        )
        let otherCopyURL = userAppsDir.appendingPathComponent("OtherUniqueApp.app", isDirectory: true)

        let snapshots = [
            AppUninstallService.RunningAppSnapshot(
                processIdentifier: 101,
                bundleURL: primaryURL,
                bundleIdentifier: "com.example.uniqueapp"
            ),
            AppUninstallService.RunningAppSnapshot(
                processIdentifier: 202,
                bundleURL: otherCopyURL,
                bundleIdentifier: "com.example.uniqueapp"
            ),
        ]

        // Path match takes precedence and does not include processes from another bundle path
        let pathOnly = AppUninstallService.matchingRunningProcessIDs(
            in: snapshots,
            targetAppURL: primaryURL,
            bundleIdentifier: "com.example.uniqueapp",
            allowBundleIdentifierFallback: true
        )
        #expect(pathOnly == [101])

        // Without path match, bundle ID fallback is blocked when allowBundleIdentifierFallback is false
        let noPathSnapshots = [snapshots[1]]
        let blockedFallback = AppUninstallService.matchingRunningProcessIDs(
            in: noPathSnapshots,
            targetAppURL: primaryURL,
            bundleIdentifier: "com.example.uniqueapp",
            allowBundleIdentifierFallback: false
        )
        #expect(blockedFallback.isEmpty)

        // When allowed (verified unique app), fallback matches by bundle ID
        let allowedFallback = AppUninstallService.matchingRunningProcessIDs(
            in: noPathSnapshots,
            targetAppURL: primaryURL,
            bundleIdentifier: "com.example.uniqueapp",
            allowBundleIdentifierFallback: true
        )
        #expect(allowedFallback == [202])

        // Policy check: allowed for unique signed app, denied when unsigned or shared with another installed app
        #expect(
            AppUninstallService.canFallbackToBundleIdentifierForProcessMatching(
                bundleIdentifier: "com.example.uniqueapp",
                appURL: primaryURL,
                hasValidCodeSignature: true,
                environment: env
            )
        )
        #expect(
            !AppUninstallService.canFallbackToBundleIdentifierForProcessMatching(
                bundleIdentifier: "com.example.uniqueapp",
                appURL: primaryURL,
                hasValidCodeSignature: false,
                environment: env
            )
        )

        _ = try createSyntheticApp(
            in: userAppsDir,
            fileName: "OtherUniqueApp.app",
            bundleID: "com.example.uniqueapp",
            displayName: "OtherUniqueApp"
        )
        #expect(
            !AppUninstallService.canFallbackToBundleIdentifierForProcessMatching(
                bundleIdentifier: "com.example.uniqueapp",
                appURL: primaryURL,
                hasValidCodeSignature: true,
                environment: env
            )
        )
    }

    @Test("Default SystemAppUninstallBackend receives custom environment passed to AppUninstallService")
    func defaultBackendReceivesInjectedEnvironment() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, _, _, _, _, _) = try makeEnvironment(root: root)
        let service = AppUninstallService(environment: env)
        let systemBackend = try #require(service.backend as? SystemAppUninstallBackend)
        #expect(systemBackend.environment.userHomeDirectory == env.userHomeDirectory)
        #expect(systemBackend.environment.managedApplicationsDirectories == env.managedApplicationsDirectories)
    }

    // MARK: - Batch Scan Caching & App-Only Trace Skipping

    @Test("Multi-app scanPlans matches single-app scanPlan results and enumerates Library directories once")
    func batchScanPlansMatchesSingleAppScanPlan() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, homeDir, userLib, sysLib, _) = try makeEnvironment(root: root)
        let userAppsDir = homeDir.appendingPathComponent("Applications", isDirectory: true)

        let alphaURL = try createSyntheticApp(
            in: appsDir,
            fileName: "BatchAlpha.app",
            bundleID: "com.example.batchalpha",
            displayName: "BatchAlpha",
            embeddedHelperBundleID: "com.example.batchalpha.helper"
        )
        let betaURL = try createSyntheticApp(
            in: appsDir,
            fileName: "BatchBeta.app",
            bundleID: "com.example.batchbeta",
            displayName: "BatchBeta"
        )
        let gammaURL = try createSyntheticApp(
            in: userAppsDir,
            fileName: "BatchGamma.app",
            bundleID: "com.example.batchgamma",
            displayName: "BatchGamma"
        )

        try writePayload(at: userLib.appendingPathComponent("Application Support/BatchAlpha/state.db"), bytes: 512)
        try writePayload(at: userLib.appendingPathComponent("Caches/com.example.batchalpha/cache.bin"), bytes: 256)
        try writePayload(at: userLib.appendingPathComponent("Preferences/com.example.batchalpha.plist"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("Preferences/ByHost/com.example.batchalpha.1234.plist"), bytes: 64)
        try writePayload(at: userLib.appendingPathComponent("LaunchAgents/com.example.batchalpha.helper.plist"), bytes: 96)
        try writePayload(at: sysLib.appendingPathComponent("Application Support/BatchAlpha/sys.dat"), bytes: 128)
        try writePayload(at: sysLib.appendingPathComponent("PrivilegedHelperTools/com.example.batchalpha.helper"), bytes: 128)

        try writePayload(at: userLib.appendingPathComponent("Containers/com.example.batchbeta/data.bin"), bytes: 320)
        try writePayload(at: userLib.appendingPathComponent("Saved Application State/com.example.batchbeta.savedState/window.dat"), bytes: 128)
        try writePayload(at: userLib.appendingPathComponent("HTTPStorages/com.example.batchbeta.binarycookies"), bytes: 96)
        try writePayload(at: userLib.appendingPathComponent("WebKit/com.example.batchbeta/storage.db"), bytes: 192)

        try writePayload(at: userLib.appendingPathComponent("Logs/BatchGamma/app.log"), bytes: 144)
        try writePayload(at: userLib.appendingPathComponent("Cookies/com.example.batchgamma.binarycookies"), bytes: 48)
        try writePayload(at: userLib.appendingPathComponent("SyncedPreferences/com.example.batchgamma.plist"), bytes: 64)
        try writePayload(at: sysLib.appendingPathComponent("LaunchDaemons/com.example.batchgamma.daemon.plist"), bytes: 80)

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let appURLs = [alphaURL, betaURL, gammaURL]

        let singlePlans = appURLs.map { service.scanPlan(for: $0) }
        let (batchPlans, metrics) = service.scanPlansWithMetrics(for: appURLs)

        #expect(batchPlans == singlePlans)
        #expect(batchPlans[0].traces.count == 7)
        #expect(batchPlans[1].traces.count == 4)
        #expect(batchPlans[2].traces.count == 4)
        #expect(metrics.directoryEnumerationCount == 21)
        #expect(metrics.ownershipCatalogBuildCount == 1)
        #expect(metrics.validationPolicyBuildCount == 1)
    }

    @Test("Batch scan of two apps sharing a Group Container reports each other while excluding self")
    func batchScanSharedGroupContainerExcludesSelf() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, homeDir, userLib, _, _) = try makeEnvironment(root: root)
        let userAppsDir = homeDir.appendingPathComponent("Applications", isDirectory: true)

        let alphaURL = try createSyntheticApp(
            in: appsDir,
            fileName: "SuiteAlpha.app",
            bundleID: "com.example.sharedsuite",
            displayName: "SuiteAlpha"
        )
        let betaURL = try createSyntheticApp(
            in: userAppsDir,
            fileName: "SuiteBeta.app",
            bundleID: "com.example.sharedsuite",
            displayName: "SuiteBeta"
        )

        let groupURL = userLib.appendingPathComponent("Group Containers/TEAMID.com.example.sharedsuite")
        try writePayload(at: groupURL.appendingPathComponent("shared.sqlite"), bytes: 256)

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let plans = service.scanPlans(for: [alphaURL, betaURL])

        #expect(plans.count == 2)
        let alphaGroupTrace = try #require(plans[0].traces.first { $0.category == .groupContainers })
        let betaGroupTrace = try #require(plans[1].traces.first { $0.category == .groupContainers })

        #expect(alphaGroupTrace.isSharedWithOtherApps)
        #expect(!alphaGroupTrace.isSelectedByDefault)
        #expect(alphaGroupTrace.sharedAppNames == ["SuiteBeta"])

        #expect(betaGroupTrace.isSharedWithOtherApps)
        #expect(!betaGroupTrace.isSelectedByDefault)
        #expect(betaGroupTrace.sharedAppNames == ["SuiteAlpha"])

        #expect(plans == [service.scanPlan(for: alphaURL), service.scanPlan(for: betaURL)])
    }

    @Test("Batch scan skips Library directory cache and ownership catalog when all apps are protected")
    func batchScanSkipsCachesWhenAllAppsProtected() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let selfAppDir = root.appendingPathComponent("SelfContainer", isDirectory: true)
        let selfAppURL = try createSyntheticApp(
            in: selfAppDir,
            fileName: "Gotoo.app",
            bundleID: "com.gotoo.app",
            displayName: "Gotoo"
        )
        let (env, _, _, userLib, _, _) = try makeEnvironment(
            root: root,
            selfBundleURL: selfAppURL,
            selfBundleIdentifier: "com.gotoo.app"
        )
        try writePayload(at: userLib.appendingPathComponent("Caches/com.gotoo.app/cache.bin"), bytes: 128)

        let sipURL = URL(fileURLWithPath: "/System/Applications/Calculator.app", isDirectory: true)
        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let (plans, metrics) = service.scanPlansWithMetrics(for: [selfAppURL, sipURL])

        #expect(plans.count == 2)
        #expect(plans[0].app.protection == .runningSelf)
        #expect(plans[1].app.protection == .systemIntegrityProtected)
        #expect(plans.allSatisfy { $0.traces.isEmpty })
        #expect(metrics.directoryEnumerationCount == 0)
        #expect(metrics.ownershipCatalogBuildCount == 0)
        #expect(metrics.validationPolicyBuildCount == 0)
    }

    @Test("scanPlans with includeTraces false returns empty traces and skips Library walks")
    func scanPlansSkipsTracesWhenIncludeTracesIsFalse() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, sysLib, _) = try makeEnvironment(root: root)
        let appA = try createSyntheticApp(
            in: appsDir,
            fileName: "AppOnlyA.app",
            bundleID: "com.example.apponlya",
            displayName: "AppOnlyA"
        )
        let appB = try createSyntheticApp(
            in: appsDir,
            fileName: "AppOnlyB.app",
            bundleID: "com.example.apponlyb",
            displayName: "AppOnlyB"
        )

        try writePayload(at: userLib.appendingPathComponent("Application Support/AppOnlyA/data.bin"), bytes: 256)
        try writePayload(at: userLib.appendingPathComponent("Caches/com.example.apponlyb/cache.bin"), bytes: 256)
        try writePayload(at: sysLib.appendingPathComponent("Preferences/com.example.apponlya.plist"), bytes: 64)

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let (appOnlyPlans, appOnlyMetrics) = service.scanPlansWithMetrics(for: [appA, appB], includeTraces: false)
        let fullPlans = service.scanPlans(for: [appA, appB], includeTraces: true)

        #expect(appOnlyPlans.count == 2)
        #expect(appOnlyPlans.allSatisfy { $0.traces.isEmpty })
        #expect(appOnlyMetrics.directoryEnumerationCount == 0)
        #expect(appOnlyMetrics.validationPolicyBuildCount == 0)
        #expect(appOnlyPlans.map(\.app) == fullPlans.map(\.app))
        #expect(!fullPlans[0].traces.isEmpty)
        #expect(!fullPlans[1].traces.isEmpty)
    }

    @Test("Precomputed validation policy preserves leaf symlink allowance and symlinked parent escape blocking")
    func validationPolicyPreservesSymlinkEdgeCases() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, _, userLib, _, _) = try makeEnvironment(root: root)
        let appURL = try createSyntheticApp(
            in: appsDir,
            fileName: "SymlinkCheck.app",
            bundleID: "com.example.symlinkcheck",
            displayName: "SymlinkCheck"
        )

        let externalDir = root.appendingPathComponent("ExternalTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let cachesDir = userLib.appendingPathComponent("Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cachesDir, withIntermediateDirectories: true)

        // Leaf symlink directly inside ~/Library/Caches must remain removable
        let leafSymlink = cachesDir.appendingPathComponent("com.example.symlinkcheck")
        try FileManager.default.createSymbolicLink(at: leafSymlink, withDestinationURL: externalDir)
        #expect(AppUninstallService.validateSafeRemovalTarget(leafSymlink, isPrimaryApp: false, environment: env))

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let plans = service.scanPlans(for: [appURL])
        #expect(plans.count == 1)
        #expect(plans[0].traces.contains { $0.url.lastPathComponent == "com.example.symlinkcheck" && $0.category == .caches })

        // Symlinked parent directory escaping outside Library must remain blocked
        let escapedParent = cachesDir.appendingPathComponent("EscapedParent", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: escapedParent, withDestinationURL: externalDir)
        let escapedChild = escapedParent.appendingPathComponent("com.example.symlinkcheck.plist")
        #expect(!AppUninstallService.validateSafeRemovalTarget(escapedChild, isPrimaryApp: false, environment: env))
    }

    @Test("Multi-app synthetic fixture benchmark verifies batch scan reuses shared directory and ownership state")
    func multiAppBatchScanBenchmark() throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let (env, appsDir, homeDir, userLib, sysLib, _) = try makeEnvironment(root: root)
        let userAppsDir = homeDir.appendingPathComponent("Applications", isDirectory: true)
        let appCount = 12
        var appURLs: [URL] = []

        for index in 0..<appCount {
            let targetDir = index.isMultiple(of: 2) ? appsDir : userAppsDir
            let bundleID = "com.example.benchapp\(index)"
            let name = "BenchApp\(index)"
            let appURL = try createSyntheticApp(
                in: targetDir,
                fileName: "\(name).app",
                bundleID: bundleID,
                displayName: name
            )
            appURLs.append(appURL)

            try writePayload(at: userLib.appendingPathComponent("Application Support/\(name)/state.db"), bytes: 64)
            try writePayload(at: userLib.appendingPathComponent("Caches/\(bundleID)/cache.bin"), bytes: 64)
            try writePayload(at: userLib.appendingPathComponent("Preferences/\(bundleID).plist"), bytes: 64)
            try writePayload(at: sysLib.appendingPathComponent("Preferences/\(bundleID).plist"), bytes: 64)
        }

        let service = AppUninstallService(backend: MockAppUninstallBackend(), environment: env)
        let clock = ContinuousClock()

        var singlePlans: [AppUninstallPlan] = []
        let singleDuration = clock.measure {
            singlePlans = appURLs.map { service.scanPlan(for: $0) }
        }

        var batchPlans: [AppUninstallPlan] = []
        var batchMetrics = AppUninstallService.BatchScanMetrics(
            directoryEnumerationCount: 0,
            ownershipCatalogBuildCount: 0,
            validationPolicyBuildCount: 0
        )
        let batchDuration = clock.measure {
            let result = service.scanPlansWithMetrics(for: appURLs)
            batchPlans = result.plans
            batchMetrics = result.metrics
        }

        #expect(batchPlans == singlePlans)
        #expect(batchDuration >= .zero)
        #expect(singleDuration >= .zero)
        #expect(batchMetrics.directoryEnumerationCount == 21)
        #expect(batchMetrics.ownershipCatalogBuildCount == 1)
        #expect(batchMetrics.validationPolicyBuildCount == 1)
    }
}
