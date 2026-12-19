import Darwin
import Foundation
import Testing
@testable import GotooCore

@Suite("AppUninstallService Tests")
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

    private func makeEnvironment(root: URL, selfBundleURL: URL? = nil, hasFDA: Bool = true) throws -> (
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
            userTrashDirectory: trashDir,
            hasFullDiskAccessProvider: { hasFDA }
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
        #expect(controller.decision == .appAndTraces([userCache.url]))

        let appOnlyController = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)
        appOnlyController.confirmAppOnlyAction()
        #expect(appOnlyController.decision == .appOnly)

        let cancelController = AppUninstallSheetController(plans: [plan], mode: .moveToTrash)
        cancelController.cancelAction()
        #expect(cancelController.decision == .cancel)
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
        AppUninstallSheetController.presentationHandlerForTesting = { plans, mode in
            observedPlans = plans
            #expect(mode == .moveToTrash)
            return .appAndTraces(plans.flatMap { $0.traces.filter(\.isSelectedByDefault).map(\.url) })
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
}
