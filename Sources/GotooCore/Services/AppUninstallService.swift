import AppKit
import Darwin
import Foundation
import GotooAI
import Security

/// Category of an associated application leftover located under user or system `Library`.
public enum AppTraceCategory: String, CaseIterable, Sendable {
    case applicationSupport
    case preferences
    case caches
    case containers
    case groupContainers
    case savedState
    case httpStorages
    case webKit
    case cookies
    case logs
    case launchAgents
    case launchDaemons
    case privilegedHelpers
    case applicationScripts
    case syncedPreferences

    public var localizedTitle: String {
        switch self {
        case .applicationSupport:
            return GotooL10n.text("appUninstall.category.applicationSupport", defaultValue: "Application Support")
        case .preferences:
            return GotooL10n.text("appUninstall.category.preferences", defaultValue: "Preferences")
        case .caches:
            return GotooL10n.text("appUninstall.category.caches", defaultValue: "Caches")
        case .containers:
            return GotooL10n.text("appUninstall.category.containers", defaultValue: "Sandbox Containers")
        case .groupContainers:
            return GotooL10n.text("appUninstall.category.groupContainers", defaultValue: "Group Containers")
        case .savedState:
            return GotooL10n.text("appUninstall.category.savedState", defaultValue: "Saved State")
        case .httpStorages:
            return GotooL10n.text("appUninstall.category.httpStorages", defaultValue: "HTTP Storages")
        case .webKit:
            return GotooL10n.text("appUninstall.category.webKit", defaultValue: "WebKit Data")
        case .cookies:
            return GotooL10n.text("appUninstall.category.cookies", defaultValue: "Cookies")
        case .logs:
            return GotooL10n.text("appUninstall.category.logs", defaultValue: "Logs")
        case .launchAgents:
            return GotooL10n.text("appUninstall.category.launchAgents", defaultValue: "Launch Agents")
        case .launchDaemons:
            return GotooL10n.text("appUninstall.category.launchDaemons", defaultValue: "Launch Daemons")
        case .privilegedHelpers:
            return GotooL10n.text("appUninstall.category.privilegedHelpers", defaultValue: "Privileged Helper Tools")
        case .applicationScripts:
            return GotooL10n.text("appUninstall.category.applicationScripts", defaultValue: "Application Scripts")
        case .syncedPreferences:
            return GotooL10n.text("appUninstall.category.syncedPreferences", defaultValue: "Synced Preferences")
        }
    }
}

/// Ownership scope of a discovered application trace item.
public enum AppTraceScope: String, Sendable {
    case user
    case system
}

/// A single leftover file or directory associated with an `.app` bundle.
public struct AppTraceItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let category: AppTraceCategory
    public let scope: AppTraceScope
    public let sizeBytes: Int64
    public let isSharedWithOtherApps: Bool
    public let sharedAppNames: [String]
    public let requiresAdmin: Bool
    public let allowDefaultSelection: Bool

    public var isSelectedByDefault: Bool {
        allowDefaultSelection && scope == .user && !isSharedWithOtherApps
    }

    public init(
        url: URL,
        category: AppTraceCategory,
        scope: AppTraceScope,
        sizeBytes: Int64,
        isSharedWithOtherApps: Bool = false,
        sharedAppNames: [String] = [],
        requiresAdmin: Bool? = nil,
        allowDefaultSelection: Bool = true
    ) {
        self.id = AppUninstallService.normalizedPathKey(for: url)
        self.url = url.standardizedFileURL
        self.category = category
        self.scope = scope
        self.sizeBytes = max(0, sizeBytes)
        self.isSharedWithOtherApps = isSharedWithOtherApps
        self.sharedAppNames = sharedAppNames
        self.requiresAdmin = requiresAdmin ?? (scope == .system)
        self.allowDefaultSelection = allowDefaultSelection
    }
}

/// Protection status preventing accidental or impossible app removal.
public enum AppBundleProtection: Equatable, Sendable {
    case none
    case systemIntegrityProtected
    case runningSelf
}

/// Extracted metadata and runtime state for a candidate `.app` bundle.
public struct AppBundleIdentity: Equatable, Sendable {
    public let appURL: URL
    public let displayName: String
    public let bundleName: String
    public let bundleIdentifier: String?
    public let version: String?
    public let executableName: String?
    public let appSizeBytes: Int64
    public let applicationGroupIDs: [String]
    public let embeddedHelperBundleIDs: [String]
    public let protection: AppBundleProtection
    public let isRunning: Bool
    public let runningProcessIDs: [pid_t]
    public let likelyRequiresPrivilegedRemoval: Bool
    public let hasValidCodeSignature: Bool

    public init(
        appURL: URL,
        displayName: String,
        bundleName: String,
        bundleIdentifier: String?,
        version: String?,
        executableName: String?,
        appSizeBytes: Int64,
        applicationGroupIDs: [String] = [],
        embeddedHelperBundleIDs: [String] = [],
        protection: AppBundleProtection = .none,
        isRunning: Bool = false,
        runningProcessIDs: [pid_t] = [],
        likelyRequiresPrivilegedRemoval: Bool = false,
        hasValidCodeSignature: Bool = true
    ) {
        self.appURL = appURL.standardizedFileURL
        self.displayName = displayName
        self.bundleName = bundleName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.executableName = executableName
        self.appSizeBytes = max(0, appSizeBytes)
        self.applicationGroupIDs = applicationGroupIDs
        self.embeddedHelperBundleIDs = embeddedHelperBundleIDs
        self.protection = protection
        self.isRunning = isRunning
        self.runningProcessIDs = runningProcessIDs
        self.likelyRequiresPrivilegedRemoval = likelyRequiresPrivilegedRemoval
        self.hasValidCodeSignature = hasValidCodeSignature
    }
}

/// Full uninstall plan presented to the user before removal begins.
public struct AppUninstallPlan: Equatable, Sendable {
    public let app: AppBundleIdentity
    public let traces: [AppTraceItem]
    public let hasFullDiskAccess: Bool

    public init(app: AppBundleIdentity, traces: [AppTraceItem], hasFullDiskAccess: Bool) {
        self.app = app
        self.traces = traces
        self.hasFullDiskAccess = hasFullDiskAccess
    }
}

/// Whether uninstall moves items to Trash or deletes them immediately.
public enum AppUninstallMode: String, Equatable, Sendable {
    case moveToTrash
    case deleteImmediately
}

/// Mechanism that successfully removed an item.
public enum AppUninstallRemovalMethod: String, Equatable, Sendable {
    case fileManager
    case finderAppleEvent
    case administratorPrivileges
}

/// Original-to-Trash mapping recorded when `FileManager.trashItem` succeeds (supports Undo).
public struct AppUninstallTrashedPair: Equatable, Sendable {
    public let original: URL
    public let trashed: URL

    public init(original: URL, trashed: URL) {
        self.original = original
        self.trashed = trashed
    }
}

/// Outcome of attempting to remove an individual target URL.
public struct AppUninstallItemOutcome: Equatable, Sendable {
    public let url: URL
    public let succeeded: Bool
    public let trashedURL: URL?
    public let method: AppUninstallRemovalMethod?
    public let errorMessage: String?
    public let needsAppManagementPermission: Bool
    public let needsAutomationPermission: Bool
    public let userCancelledAuth: Bool

    public init(
        url: URL,
        succeeded: Bool,
        trashedURL: URL? = nil,
        method: AppUninstallRemovalMethod? = nil,
        errorMessage: String? = nil,
        needsAppManagementPermission: Bool = false,
        needsAutomationPermission: Bool = false,
        userCancelledAuth: Bool = false
    ) {
        self.url = url
        self.succeeded = succeeded
        self.trashedURL = trashedURL
        self.method = method
        self.errorMessage = errorMessage
        self.needsAppManagementPermission = needsAppManagementPermission
        self.needsAutomationPermission = needsAutomationPermission
        self.userCancelledAuth = userCancelledAuth
    }
}

/// Aggregated result of uninstalling one app bundle and its selected leftover traces.
public struct AppUninstallResult: Equatable, Sendable {
    public let appURL: URL
    public let appDisplayName: String
    public let appRemoved: Bool
    public let appTrashedURL: URL?
    public let appRemovalMethod: AppUninstallRemovalMethod?
    public let removedTraceURLs: [URL]
    public let trashedPairs: [AppUninstallTrashedPair]
    public let failedItems: [AppUninstallItemOutcome]
    public let needsAppManagementPermission: Bool
    public let needsAutomationPermission: Bool
    public let userCancelled: Bool

    public var succeeded: Bool {
        appRemoved && failedItems.isEmpty && !userCancelled
    }

    public init(
        appURL: URL,
        appDisplayName: String,
        appRemoved: Bool,
        appTrashedURL: URL? = nil,
        appRemovalMethod: AppUninstallRemovalMethod? = nil,
        removedTraceURLs: [URL] = [],
        trashedPairs: [AppUninstallTrashedPair] = [],
        failedItems: [AppUninstallItemOutcome] = [],
        needsAppManagementPermission: Bool = false,
        needsAutomationPermission: Bool = false,
        userCancelled: Bool = false
    ) {
        self.appURL = appURL
        self.appDisplayName = appDisplayName
        self.appRemoved = appRemoved
        self.appTrashedURL = appTrashedURL
        self.appRemovalMethod = appRemovalMethod
        self.removedTraceURLs = removedTraceURLs
        self.trashedPairs = trashedPairs
        self.failedItems = failedItems
        self.needsAppManagementPermission = needsAppManagementPermission
        self.needsAutomationPermission = needsAutomationPermission
        self.userCancelled = userCancelled
    }
}

/// Outcome returned by Finder AppleEvent or Administrator Privileges execution.
public enum AppUninstallPrivilegedOutcome: Equatable, Sendable {
    case succeeded
    case userCancelled
    case automationDenied
    case permissionDenied
    case failed(String)
}

/// Injectable filesystem/runtime environment so unit tests never touch real `/Applications` or `~/Library`.
public struct AppUninstallEnvironment: Sendable {
    public let userHomeDirectory: URL
    public let systemLibraryDirectory: URL
    public let managedApplicationsDirectories: [URL]
    public let selfBundleURL: URL?
    public let selfBundleIdentifier: String?
    public let userTrashDirectory: URL
    public let ownerUID: uid_t
    public let ownerGID: gid_t
    public let hasFullDiskAccessProvider: @Sendable () -> Bool
    public let codeSignatureVerifier: @Sendable (URL) -> Bool

    public static var live: AppUninstallEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        return AppUninstallEnvironment(
            userHomeDirectory: home,
            systemLibraryDirectory: URL(fileURLWithPath: "/Library", isDirectory: true),
            managedApplicationsDirectories: [
                URL(fileURLWithPath: "/Applications", isDirectory: true),
                home.appendingPathComponent("Applications", isDirectory: true),
                URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            ],
            selfBundleURL: Bundle.main.bundleURL.standardizedFileURL,
            selfBundleIdentifier: Bundle.main.bundleIdentifier,
            userTrashDirectory: FileService.defaultTrashURL().standardizedFileURL,
            ownerUID: getuid(),
            ownerGID: getgid(),
            hasFullDiskAccessProvider: { FileService.hasFullDiskAccess() },
            codeSignatureVerifier: { AppUninstallService.hasValidNonAdHocCodeSignature(at: $0) }
        )
    }

    public init(
        userHomeDirectory: URL,
        systemLibraryDirectory: URL = URL(fileURLWithPath: "/Library", isDirectory: true),
        managedApplicationsDirectories: [URL],
        selfBundleURL: URL? = nil,
        selfBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        userTrashDirectory: URL? = nil,
        ownerUID: uid_t = getuid(),
        ownerGID: gid_t = getgid(),
        hasFullDiskAccessProvider: @escaping @Sendable () -> Bool = { FileService.hasFullDiskAccess() },
        codeSignatureVerifier: @escaping @Sendable (URL) -> Bool = { AppUninstallService.hasValidNonAdHocCodeSignature(at: $0) }
    ) {
        let standardizedHome = userHomeDirectory.standardizedFileURL
        self.userHomeDirectory = standardizedHome
        self.systemLibraryDirectory = systemLibraryDirectory.standardizedFileURL
        self.managedApplicationsDirectories = managedApplicationsDirectories.map(\.standardizedFileURL)
        self.selfBundleURL = selfBundleURL?.standardizedFileURL
        self.selfBundleIdentifier = selfBundleIdentifier
        self.userTrashDirectory = (userTrashDirectory ?? standardizedHome.appendingPathComponent(".Trash", isDirectory: true)).standardizedFileURL
        self.ownerUID = ownerUID
        self.ownerGID = ownerGID
        self.hasFullDiskAccessProvider = hasFullDiskAccessProvider
        self.codeSignatureVerifier = codeSignatureVerifier
    }
}

/// Injectable backend isolating process, AppleEvent, and FileManager calls for unit testing.
public protocol AppUninstallBackend: Sendable {
    func trashItemWithFileManager(at url: URL) throws -> URL?
    func removeItemWithFileManager(at url: URL) throws
    func trashItemsViaFinderAppleEvent(_ urls: [URL]) -> AppUninstallPrivilegedOutcome
    func removeItemsWithAdminPrivileges(
        _ urls: [URL],
        bootoutLaunchDaemonPaths: [URL],
        mode: AppUninstallMode,
        userTrashDirectory: URL,
        ownerUID: uid_t,
        ownerGID: gid_t
    ) -> AppUninstallPrivilegedOutcome
    func bootoutUserLaunchAgent(at plistURL: URL, uid: uid_t)
    func runningProcessIDs(forBundleIdentifier bundleID: String?, appURL: URL) -> [pid_t]
    func terminateRunningApps(bundleIdentifier: String?, appURL: URL, force: Bool) -> Bool
}

/// Production backend backed by `FileManager`, `/usr/bin/osascript`, `/bin/launchctl`, and `NSRunningApplication`.
public struct SystemAppUninstallBackend: AppUninstallBackend, Sendable {
    public let environment: AppUninstallEnvironment

    public init(environment: AppUninstallEnvironment = .live) {
        self.environment = environment
    }

    public func trashItemWithFileManager(at url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    public func removeItemWithFileManager(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    public func trashItemsViaFinderAppleEvent(_ urls: [URL]) -> AppUninstallPrivilegedOutcome {
        guard !urls.isEmpty else { return .succeeded }
        guard let scriptSource = AppUninstallService.buildFinderTrashAppleScript(for: urls) else {
            return .failed(
                GotooL10n.text(
                    "appUninstall.error.invalidPathCharacters",
                    defaultValue: "One or more paths contain unsupported control characters and cannot be passed to Finder"
                )
            )
        }
        return Self.runOsascript(source: scriptSource, treatNotAuthorizedAsAutomationDenied: true)
    }

    public func removeItemsWithAdminPrivileges(
        _ urls: [URL],
        bootoutLaunchDaemonPaths: [URL],
        mode: AppUninstallMode,
        userTrashDirectory: URL,
        ownerUID: uid_t,
        ownerGID: gid_t
    ) -> AppUninstallPrivilegedOutcome {
        guard !urls.isEmpty else { return .succeeded }
        guard
            let shellCommand = AppUninstallService.buildPrivilegedRemovalShellCommand(
                urls: urls,
                bootoutLaunchDaemonPaths: bootoutLaunchDaemonPaths,
                mode: mode,
                userTrashDirectory: userTrashDirectory,
                ownerUID: ownerUID,
                ownerGID: ownerGID
            )
        else {
            return .failed(
                GotooL10n.text(
                    "appUninstall.error.invalidPathCharacters",
                    defaultValue: "One or more paths contain unsupported control characters and cannot be passed to Finder"
                )
            )
        }
        let escapedShellCommand = AppUninstallService.escapeAppleScriptString(shellCommand)
        let appleScript = "do shell script \"\(escapedShellCommand)\" with administrator privileges"
        return Self.runOsascript(source: appleScript, treatNotAuthorizedAsAutomationDenied: false)
    }

    public func bootoutUserLaunchAgent(at plistURL: URL, uid: uid_t) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(uid)", plistURL.path]
        _ = try? SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(
                standardInput: .nullDevice,
                timeout: SubprocessRunner.Timeout(duration: 5)
            )
        )
    }

    public func runningProcessIDs(forBundleIdentifier bundleID: String?, appURL: URL) -> [pid_t] {
        let runningApps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let snapshots = runningApps.map {
            AppUninstallService.RunningAppSnapshot(
                processIdentifier: $0.processIdentifier,
                bundleURL: $0.bundleURL,
                bundleIdentifier: $0.bundleIdentifier
            )
        }
        let pathMatches = AppUninstallService.matchingRunningProcessIDs(
            in: snapshots,
            targetAppURL: appURL,
            bundleIdentifier: nil,
            allowBundleIdentifierFallback: false
        )
        if !pathMatches.isEmpty {
            return pathMatches
        }
        guard bundleID != nil else { return [] }
        let allowFallback = AppUninstallService.canFallbackToBundleIdentifierForProcessMatching(
            bundleIdentifier: bundleID,
            appURL: appURL,
            environment: environment
        )
        return AppUninstallService.matchingRunningProcessIDs(
            in: snapshots,
            targetAppURL: appURL,
            bundleIdentifier: bundleID,
            allowBundleIdentifierFallback: allowFallback
        )
    }

    public func terminateRunningApps(bundleIdentifier: String?, appURL: URL, force: Bool) -> Bool {
        let runningApps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let snapshots = runningApps.map {
            AppUninstallService.RunningAppSnapshot(
                processIdentifier: $0.processIdentifier,
                bundleURL: $0.bundleURL,
                bundleIdentifier: $0.bundleIdentifier
            )
        }
        let pathMatches = AppUninstallService.matchingRunningProcessIDs(
            in: snapshots,
            targetAppURL: appURL,
            bundleIdentifier: nil,
            allowBundleIdentifierFallback: false
        )
        let targetPIDs: Set<pid_t>
        if !pathMatches.isEmpty {
            targetPIDs = Set(pathMatches)
        } else if bundleIdentifier != nil {
            let allowFallback = AppUninstallService.canFallbackToBundleIdentifierForProcessMatching(
                bundleIdentifier: bundleIdentifier,
                appURL: appURL,
                environment: environment
            )
            targetPIDs = Set(
                AppUninstallService.matchingRunningProcessIDs(
                    in: snapshots,
                    targetAppURL: appURL,
                    bundleIdentifier: bundleIdentifier,
                    allowBundleIdentifierFallback: allowFallback
                )
            )
        } else {
            targetPIDs = []
        }
        guard !targetPIDs.isEmpty else { return true }
        var matchedApps: [NSRunningApplication] = []
        var seenPIDs: Set<pid_t> = []
        for app in runningApps where targetPIDs.contains(app.processIdentifier) {
            if seenPIDs.insert(app.processIdentifier).inserted {
                matchedApps.append(app)
            }
        }
        guard !matchedApps.isEmpty else { return true }
        var allRequested = true
        for app in matchedApps {
            let ok = force ? app.forceTerminate() : app.terminate()
            if !ok {
                allRequested = false
            }
        }
        return allRequested
    }

    private static func runOsascript(
        source: String,
        treatNotAuthorizedAsAutomationDenied: Bool
    ) -> AppUninstallPrivilegedOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = []

        do {
            let result = try SubprocessRunner.run(
                process,
                options: SubprocessRunner.Options(
                    standardInput: .data(Data(source.utf8)),
                    timeout: SubprocessRunner.Timeout(duration: 180)
                )
            )
            if result.timedOut {
                return .failed(
                    GotooL10n.text(
                        "appUninstall.error.authTimedOut",
                        defaultValue: "The system authorization or Finder request timed out"
                    )
                )
            }
            if result.terminationStatus == 0 {
                return .succeeded
            }
            let detail = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return classifyOsascriptError(
                stderr: detail,
                status: result.terminationStatus,
                treatNotAuthorizedAsAutomationDenied: treatNotAuthorizedAsAutomationDenied
            )
        } catch {
            return .failed(UserFacingErrorMapper.map(error).message)
        }
    }

    internal static func classifyOsascriptError(
        stderr: String,
        status: Int32,
        treatNotAuthorizedAsAutomationDenied: Bool
    ) -> AppUninstallPrivilegedOutcome {
        let lower = stderr.lowercased()
        if stderr.contains("(-128)") || lower.contains("user canceled") || lower.contains("user cancelled") {
            return .userCancelled
        }
        if treatNotAuthorizedAsAutomationDenied,
            stderr.contains("(-1743)") || stderr.contains("(-1744)")
                || lower.contains("not authorized to send apple events")
        {
            return .automationDenied
        }
        if stderr.contains(AppUninstallService.privilegedItemErrorMarker) {
            return .failed(stderr)
        }
        if lower.contains("operation not permitted") || lower.contains("permission denied") || lower.contains("eperm") {
            return .permissionDenied
        }
        if !stderr.isEmpty {
            return .failed(stderr)
        }
        return .failed(
            String(
                format: GotooL10n.text("appUninstall.error.osascriptFailed", defaultValue: "System operation failed (exit code %lld)"),
                Int64(status)
            )
        )
    }
}

/// Service that inspects installed `.app` bundles, scans associated `Library` leftovers safely,
/// and removes apps using a 3-tier permission strategy:
/// 1) `FileManager.trashItem` / `removeItem`
/// 2) Finder AppleEvent (`tell application "Finder" to delete ...`)
/// 3) Administrator privileges (`osascript` `do shell script ... with administrator privileges`)
public final class AppUninstallService: Sendable {
    public static let shared = AppUninstallService()

    private static let sfRestrictedFlag: UInt32 = 0x0008_0000
    private static let maxSizeScanEntries = 25_000

    private static let genericNameStopwords: Set<String> = [
        "app", "application", "helper", "agent", "daemon", "service", "client",
        "manager", "launcher", "updater", "installer", "uninstaller", "plugin",
        "extension", "settings", "preferences", "utilities", "system", "apple",
        "macos", "default", "common", "shared", "data", "files", "tools",
        "pro", "lite", "free", "beta", "mac", "gotoo",
    ]

    internal static let privilegedItemErrorMarker = "GOTOO_ITEM_ERROR\t"

    private static let privilegedShellScript = """
        mode="$1"
        trash="$2"
        owner="$3"
        bcount="$4"
        shift 4
        i=0
        while [ "$i" -lt "$bcount" ]; do
            /bin/launchctl bootout system "$1" 2>/dev/null || true
            shift
            i=$((i + 1))
        done
        if [ "$mode" = "trash" ] && [ ! -d "$trash" ]; then
            /bin/mkdir -p -- "$trash" && /usr/sbin/chown "$owner" "$trash" 2>/dev/null || true
        fi
        status=0
        for p in "$@"; do
            [ -e "$p" ] || [ -L "$p" ] || continue
            if [ "$mode" = "trash" ]; then
                base="$(/usr/bin/basename -- "$p")"
                dest="$trash/$base"
                if [ -e "$dest" ] || [ -L "$dest" ]; then
                    n=2
                    while [ -e "$trash/$base $n" ] || [ -L "$trash/$base $n" ]; do
                        n=$((n + 1))
                    done
                    dest="$trash/$base $n"
                fi
                err="$(/bin/mv -- "$p" "$dest" 2>&1)"
                if [ $? -ne 0 ]; then
                    status=1
                    err="$(printf '%s' "$err" | /usr/bin/tr '\\r\\n\\t' '   ')"
                    printf 'GOTOO_ITEM_ERROR\\t%s\\t%s\\n' "$p" "$err" >&2
                else
                    /usr/sbin/chown -hR "$owner" "$dest" 2>/dev/null || true
                fi
            else
                err="$(/bin/rm -rf -- "$p" 2>&1)"
                if [ $? -ne 0 ]; then
                    status=1
                    err="$(printf '%s' "$err" | /usr/bin/tr '\\r\\n\\t' '   ')"
                    printf 'GOTOO_ITEM_ERROR\\t%s\\t%s\\n' "$p" "$err" >&2
                fi
            fi
        done
        exit "$status"
        """

    public let backend: any AppUninstallBackend
    public let environment: AppUninstallEnvironment

    public init(
        backend: (any AppUninstallBackend)? = nil,
        environment: AppUninstallEnvironment = .live
    ) {
        self.backend = backend ?? SystemAppUninstallBackend(environment: environment)
        self.environment = environment
    }

    // MARK: - Detection

    /// Returns `true` for a real `.app` bundle directory (not a symlink/alias or nested helper inside another `.app`).
    public static func isUninstallableAppBundle(_ url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "app" else { return false }
        let standardized = url.standardizedFileURL
        guard !isNestedInsideAnotherAppBundle(standardized) else { return false }
        guard let rv = try? standardized.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey]) else {
            return false
        }
        return rv.isDirectory == true && rv.isSymbolicLink != true && rv.isAliasFile != true
    }

    /// Returns `true` when `url` is a real `.app` bundle located inside a managed Applications directory
    /// (`/Applications`, `~/Applications`, or `/System/Applications`), excluding nested helper `.app`s.
    public static func isInstalledAppBundle(_ url: URL, environment: AppUninstallEnvironment = .live) -> Bool {
        guard isUninstallableAppBundle(url) else { return false }
        let targetCanonical = canonicalPath(for: url)
        return environment.managedApplicationsDirectories.contains { dir in
            let dirCanonical = canonicalPath(for: dir)
            guard targetCanonical != dirCanonical else { return false }
            let prefix = dirCanonical.hasSuffix("/") ? dirCanonical : dirCanonical + "/"
            return targetCanonical.hasPrefix(prefix)
        }
    }

    /// Splits entries into installed `.app` bundles and all other entries while preserving relative order.
    public func partitionInstalledApps(from entries: [FileEntry]) -> (apps: [FileEntry], others: [FileEntry]) {
        var apps: [FileEntry] = []
        var others: [FileEntry] = []
        for entry in entries {
            if !entry.isRemote, !entry.isArchiveMember,
                Self.isInstalledAppBundle(entry.url, environment: environment)
            {
                apps.append(entry)
            } else {
                others.append(entry)
            }
        }
        return (apps, others)
    }

    // MARK: - Inspection & Scanning

    /// Builds an uninstall plan including app metadata, protection status, running state, and scanned leftovers.
    public func scanPlan(for appURL: URL) -> AppUninstallPlan {
        let context = BatchScanContext(environment: environment)
        let identity = inspectAppBundle(at: appURL, context: context)
        let traces = identity.protection == .none ? scanTraces(for: identity, context: context) : []
        return AppUninstallPlan(
            app: identity,
            traces: traces,
            hasFullDiskAccess: environment.hasFullDiskAccessProvider()
        )
    }

    public func scanPlans(for appURLs: [URL], includeTraces: Bool = true) -> [AppUninstallPlan] {
        scanPlansWithMetrics(for: appURLs, includeTraces: includeTraces).plans
    }

    internal struct BatchScanMetrics: Equatable, Sendable {
        let directoryEnumerationCount: Int
        let ownershipCatalogBuildCount: Int
        let validationPolicyBuildCount: Int
    }

    internal func scanPlansWithMetrics(
        for appURLs: [URL],
        includeTraces: Bool = true
    ) -> (plans: [AppUninstallPlan], metrics: BatchScanMetrics) {
        let hasFDA = environment.hasFullDiskAccessProvider()
        let context = BatchScanContext(environment: environment)
        var seen: Set<String> = []
        var plans: [AppUninstallPlan] = []
        for url in appURLs {
            let key = Self.normalizedPathKey(for: url)
            guard seen.insert(key).inserted else { continue }
            let identity = inspectAppBundle(at: url, context: context)
            let traces =
                (includeTraces && identity.protection == .none)
                ? scanTraces(for: identity, context: context)
                : []
            plans.append(AppUninstallPlan(app: identity, traces: traces, hasFullDiskAccess: hasFDA))
        }
        return (plans, context.metrics)
    }

    public func inspectAppBundle(at appURL: URL) -> AppBundleIdentity {
        inspectAppBundle(at: appURL, context: nil)
    }

    private func inspectAppBundle(at appURL: URL, context: BatchScanContext?) -> AppBundleIdentity {
        let standardized = appURL.standardizedFileURL
        let infoPlist = readInfoPlist(forAppAt: standardized)
        let fallbackName = standardized.deletingPathExtension().lastPathComponent

        let rawDisplayName = (infoPlist?["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBundleName = (infoPlist?["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleName = (rawBundleName?.isEmpty == false ? rawBundleName! : fallbackName)
        let displayName = (rawDisplayName?.isEmpty == false ? rawDisplayName! : bundleName)

        let rawBundleID = (infoPlist?["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleIdentifier = (rawBundleID?.isEmpty == false) ? rawBundleID : nil

        let shortVersion = (infoPlist?["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let buildVersion = (infoPlist?["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let version: String?
        if let shortVersion, !shortVersion.isEmpty {
            version = shortVersion
        } else if let buildVersion, !buildVersion.isEmpty {
            version = buildVersion
        } else {
            version = nil
        }

        let rawExec = (infoPlist?["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let executableName = (rawExec?.isEmpty == false) ? rawExec : nil

        let hasValidCodeSignature = environment.codeSignatureVerifier(standardized)
        let groupIDs = hasValidCodeSignature ? Self.extractApplicationGroupIDs(at: standardized) : []
        let helperIDs = Self.extractEmbeddedHelperBundleIDs(
            at: standardized,
            infoPlist: infoPlist,
            includePrivilegedExecutables: hasValidCodeSignature
        )
        let protection = detectProtection(for: standardized)
        let processMatchBundleID: String?
        if protection == .none,
            Self.canFallbackToBundleIdentifierForProcessMatching(
                bundleIdentifier: bundleIdentifier,
                appURL: standardized,
                hasValidCodeSignature: hasValidCodeSignature,
                environment: environment,
                context: context
            )
        {
            processMatchBundleID = bundleIdentifier
        } else {
            processMatchBundleID = nil
        }
        let runningPIDs =
            protection == .runningSelf
            ? [ProcessInfo.processInfo.processIdentifier]
            : backend.runningProcessIDs(forBundleIdentifier: processMatchBundleID, appURL: standardized)

        let likelyPrivileged = Self.isLikelyPrivilegedRemoval(at: standardized)
        let appSize = Self.calculateDirectorySize(at: standardized)

        return AppBundleIdentity(
            appURL: standardized,
            displayName: displayName,
            bundleName: bundleName,
            bundleIdentifier: bundleIdentifier,
            version: version,
            executableName: executableName,
            appSizeBytes: appSize,
            applicationGroupIDs: groupIDs,
            embeddedHelperBundleIDs: helperIDs,
            protection: protection,
            isRunning: !runningPIDs.isEmpty,
            runningProcessIDs: runningPIDs,
            likelyRequiresPrivilegedRemoval: likelyPrivileged,
            hasValidCodeSignature: hasValidCodeSignature
        )
    }

    public func scanTraces(for identity: AppBundleIdentity) -> [AppTraceItem] {
        scanTraces(for: identity, context: BatchScanContext(environment: environment))
    }

    private func scanTraces(for identity: AppBundleIdentity, context: BatchScanContext) -> [AppTraceItem] {
        let userLibrary = environment.userHomeDirectory.appendingPathComponent("Library", isDirectory: true)
        let systemLibrary = environment.systemLibraryDirectory
        let isTrustedSignature = identity.hasValidCodeSignature
        let excludedCanonicalPath = Self.canonicalPath(for: identity.appURL)
        let blockedBundleIDs = context.blockedBundleIDs()

        let primaryBundleID = Self.validBundleIDAnchor(identity.bundleIdentifier).flatMap {
            Self.isBlockedBundleIdentifier($0, blockedIdentifiers: blockedBundleIDs) ? nil : $0
        }
        let helperIDs = Set(
            identity.embeddedHelperBundleIDs.compactMap { raw -> String? in
                guard let valid = Self.validBundleIDAnchor(raw),
                    !Self.isBlockedBundleIdentifier(valid, blockedIdentifiers: blockedBundleIDs)
                else {
                    return nil
                }
                return valid
            }
        )
        var allBundleIDs = helperIDs
        if let primaryBundleID {
            allBundleIDs.insert(primaryBundleID)
        }
        let lowerBundleIDs = Set(allBundleIDs.map { $0.lowercased() })

        let exactNameAnchors: Set<String> =
            isTrustedSignature
            ? Self.buildNameAnchors(from: [identity.displayName, identity.bundleName], minimumLength: 4)
            : []
        let systemNameAnchors: Set<String> =
            isTrustedSignature
            ? Self.buildNameAnchors(from: [identity.displayName, identity.bundleName], minimumLength: 5)
            : []
        let declaredGroupIDsLower: Set<String> =
            isTrustedSignature
            ? Set(
                identity.applicationGroupIDs
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { $0.count >= 5 && !Self.isBlockedGroupIdentifier($0, blockedIdentifiers: blockedBundleIDs) }
            )
            : []

        var discovered: [AppTraceItem] = []
        var seenCanonicalPaths: Set<String> = []

        func record(url: URL, category: AppTraceCategory, scope: AppTraceScope, sharedAppNames: [String] = []) {
            if !isTrustedSignature && !sharedAppNames.isEmpty {
                return
            }
            let standardized = url.standardizedFileURL
            guard context.validationPolicy().validate(standardized, isPrimaryApp: false) else { return }
            let key = Self.normalizedPathKey(for: standardized)
            guard seenCanonicalPaths.insert(key).inserted else { return }
            let size = Self.calculateEntrySize(at: standardized)
            discovered.append(
                AppTraceItem(
                    url: standardized,
                    category: category,
                    scope: scope,
                    sizeBytes: size,
                    isSharedWithOtherApps: !sharedAppNames.isEmpty,
                    sharedAppNames: sharedAppNames,
                    requiresAdmin: scope == .system,
                    allowDefaultSelection: isTrustedSignature
                )
            )
        }

        func entries(in dir: URL) -> [URL] {
            context.entries(in: dir)
        }

        func sharedOwnersForIDOrName(_ name: String, idSet: Set<String>, nameSet: Set<String>) -> [String]? {
            let lower = name.lowercased()
            let matchedByID = idSet.contains(lower)
            let matchedByName = nameSet.contains(lower)
            guard matchedByID || matchedByName else { return nil }
            let catalog = context.ownershipCatalog()
            var owners: Set<String> = []
            owners.formUnion(catalog.bundleIDOwners(for: lower, excluding: excludedCanonicalPath))
            owners.formUnion(catalog.nameOwners(for: lower, excluding: excludedCanonicalPath))
            return owners.sorted()
        }

        func sharedOwnersForPlistPrefix(_ name: String, idSet: Set<String>) -> [String]? {
            let lower = name.lowercased()
            guard lower.hasSuffix(".plist") else { return nil }
            let stem = String(lower.dropLast(".plist".count))
            var matched = false
            for id in idSet {
                if stem == id || stem.hasPrefix(id + ".") {
                    matched = true
                    break
                }
            }
            guard matched else { return nil }
            let catalog = context.ownershipCatalog()
            return catalog.plistPrefixBundleIDOwners(stem: stem, excluding: excludedCanonicalPath).sorted()
        }

        // User ~/Library scans
        for (subpath, category) in [
            ("Application Support", AppTraceCategory.applicationSupport),
            ("Caches", AppTraceCategory.caches),
            ("Logs", AppTraceCategory.logs),
        ] {
            let dir = userLibrary.appendingPathComponent(subpath, isDirectory: true)
            for item in entries(in: dir) {
                if let sharedNames = sharedOwnersForIDOrName(
                    item.lastPathComponent,
                    idSet: lowerBundleIDs,
                    nameSet: exactNameAnchors
                ) {
                    record(url: item, category: category, scope: .user, sharedAppNames: sharedNames)
                }
            }
        }

        let userPrefsDir = userLibrary.appendingPathComponent("Preferences", isDirectory: true)
        for item in entries(in: userPrefsDir) {
            if let sharedNames = sharedOwnersForPlistPrefix(item.lastPathComponent, idSet: lowerBundleIDs) {
                record(url: item, category: .preferences, scope: .user, sharedAppNames: sharedNames)
            }
        }
        let byHostDir = userPrefsDir.appendingPathComponent("ByHost", isDirectory: true)
        for item in entries(in: byHostDir) {
            if let sharedNames = sharedOwnersForPlistPrefix(item.lastPathComponent, idSet: lowerBundleIDs) {
                record(url: item, category: .preferences, scope: .user, sharedAppNames: sharedNames)
            }
        }

        for (subpath, category) in [
            ("Containers", AppTraceCategory.containers),
            ("Application Scripts", AppTraceCategory.applicationScripts),
        ] {
            let dir = userLibrary.appendingPathComponent(subpath, isDirectory: true)
            for item in entries(in: dir) {
                let lower = item.lastPathComponent.lowercased()
                if lowerBundleIDs.contains(lower) {
                    let sharedNames = context.ownershipCatalog().bundleIDOwners(for: lower, excluding: excludedCanonicalPath)
                    record(url: item, category: category, scope: .user, sharedAppNames: sharedNames)
                }
            }
        }

        let groupContainersDir = userLibrary.appendingPathComponent("Group Containers", isDirectory: true)
        for item in entries(in: groupContainersDir) {
            let lowerName = item.lastPathComponent.lowercased()
            let matchedByEntitlement = declaredGroupIDsLower.contains(lowerName)
            let matchedBundleIDs = lowerBundleIDs.filter { id in
                lowerName == id || lowerName.hasSuffix("." + id)
            }
            guard matchedByEntitlement || !matchedBundleIDs.isEmpty else { continue }
            let catalog = context.ownershipCatalog()
            var sharedNames: Set<String> = Set(catalog.groupOwners(for: lowerName, excluding: excludedCanonicalPath))
            for id in matchedBundleIDs {
                sharedNames.formUnion(catalog.bundleIDOwners(for: id, excluding: excludedCanonicalPath))
            }
            record(url: item, category: .groupContainers, scope: .user, sharedAppNames: sharedNames.sorted())
        }

        let savedStateDir = userLibrary.appendingPathComponent("Saved Application State", isDirectory: true)
        for item in entries(in: savedStateDir) {
            let lower = item.lastPathComponent.lowercased()
            if lower.hasSuffix(".savedstate") {
                let stem = String(lower.dropLast(".savedstate".count))
                if let primaryBundleID, stem == primaryBundleID.lowercased() {
                    let sharedNames = context.ownershipCatalog().bundleIDOwners(for: stem, excluding: excludedCanonicalPath)
                    record(url: item, category: .savedState, scope: .user, sharedAppNames: sharedNames)
                }
            }
        }

        let httpStoragesDir = userLibrary.appendingPathComponent("HTTPStorages", isDirectory: true)
        for item in entries(in: httpStoragesDir) {
            let lower = item.lastPathComponent.lowercased()
            let matchedIDs = lowerBundleIDs.filter { id in
                lower == id || lower == id + ".binarycookies"
            }
            if !matchedIDs.isEmpty {
                let catalog = context.ownershipCatalog()
                var sharedNames: Set<String> = []
                for id in matchedIDs {
                    sharedNames.formUnion(catalog.bundleIDOwners(for: id, excluding: excludedCanonicalPath))
                }
                record(url: item, category: .httpStorages, scope: .user, sharedAppNames: sharedNames.sorted())
            }
        }

        let webKitDir = userLibrary.appendingPathComponent("WebKit", isDirectory: true)
        for item in entries(in: webKitDir) {
            let lower = item.lastPathComponent.lowercased()
            if lowerBundleIDs.contains(lower) {
                let sharedNames = context.ownershipCatalog().bundleIDOwners(for: lower, excluding: excludedCanonicalPath)
                record(url: item, category: .webKit, scope: .user, sharedAppNames: sharedNames)
            }
        }

        let cookiesDir = userLibrary.appendingPathComponent("Cookies", isDirectory: true)
        for item in entries(in: cookiesDir) {
            let lower = item.lastPathComponent.lowercased()
            let matchedIDs = lowerBundleIDs.filter { id in
                lower == id + ".binarycookies"
            }
            if !matchedIDs.isEmpty {
                let catalog = context.ownershipCatalog()
                var sharedNames: Set<String> = []
                for id in matchedIDs {
                    sharedNames.formUnion(catalog.bundleIDOwners(for: id, excluding: excludedCanonicalPath))
                }
                record(url: item, category: .cookies, scope: .user, sharedAppNames: sharedNames.sorted())
            }
        }

        let userLaunchAgentsDir = userLibrary.appendingPathComponent("LaunchAgents", isDirectory: true)
        for item in entries(in: userLaunchAgentsDir) {
            if let sharedNames = sharedOwnersForPlistPrefix(item.lastPathComponent, idSet: lowerBundleIDs) {
                record(url: item, category: .launchAgents, scope: .user, sharedAppNames: sharedNames)
            }
        }

        let syncedPrefsDir = userLibrary.appendingPathComponent("SyncedPreferences", isDirectory: true)
        for item in entries(in: syncedPrefsDir) {
            if let sharedNames = sharedOwnersForPlistPrefix(item.lastPathComponent, idSet: lowerBundleIDs) {
                record(url: item, category: .syncedPreferences, scope: .user, sharedAppNames: sharedNames)
            }
        }

        // System /Library scans (only for bundles with a valid non-ad-hoc code signature; always marked requiresAdmin)
        if isTrustedSignature {
            for (subpath, category) in [
                ("Application Support", AppTraceCategory.applicationSupport),
                ("Caches", AppTraceCategory.caches),
                ("Logs", AppTraceCategory.logs),
            ] {
                let dir = systemLibrary.appendingPathComponent(subpath, isDirectory: true)
                for item in entries(in: dir) {
                    if let sharedNames = sharedOwnersForIDOrName(
                        item.lastPathComponent,
                        idSet: lowerBundleIDs,
                        nameSet: systemNameAnchors
                    ) {
                        record(url: item, category: category, scope: .system, sharedAppNames: sharedNames)
                    }
                }
            }

            let systemPrefsDir = systemLibrary.appendingPathComponent("Preferences", isDirectory: true)
            for item in entries(in: systemPrefsDir) {
                if let sharedNames = sharedOwnersForPlistPrefix(item.lastPathComponent, idSet: lowerBundleIDs) {
                    record(url: item, category: .preferences, scope: .system, sharedAppNames: sharedNames)
                }
            }

            for (subpath, category) in [
                ("LaunchAgents", AppTraceCategory.launchAgents),
                ("LaunchDaemons", AppTraceCategory.launchDaemons),
            ] {
                let dir = systemLibrary.appendingPathComponent(subpath, isDirectory: true)
                for item in entries(in: dir) {
                    if let sharedNames = sharedOwnersForPlistPrefix(item.lastPathComponent, idSet: lowerBundleIDs) {
                        record(url: item, category: category, scope: .system, sharedAppNames: sharedNames)
                    }
                }
            }

            let privilegedHelpersDir = systemLibrary.appendingPathComponent("PrivilegedHelperTools", isDirectory: true)
            for item in entries(in: privilegedHelpersDir) {
                let lower = item.lastPathComponent.lowercased()
                if lowerBundleIDs.contains(lower) {
                    let sharedNames = context.ownershipCatalog().bundleIDOwners(for: lower, excluding: excludedCanonicalPath)
                    record(url: item, category: .privilegedHelpers, scope: .system, sharedAppNames: sharedNames)
                }
            }
        }

        return discovered.sorted { lhs, rhs in
            if lhs.scope != rhs.scope {
                return lhs.scope == .user
            }
            if lhs.sizeBytes != rhs.sizeBytes {
                return lhs.sizeBytes > rhs.sizeBytes
            }
            return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
        }
    }

    // MARK: - Tiered Removal Execution

    /// Executes 3-tier removal for the primary app bundle and user-selected leftover traces.
    public func uninstall(
        plan: AppUninstallPlan,
        selectedTraceURLs: [URL],
        mode: AppUninstallMode
    ) -> AppUninstallResult {
        let appURL = plan.app.appURL.standardizedFileURL
        let appName = plan.app.displayName

        switch plan.app.protection {
        case .systemIntegrityProtected:
            let message = GotooL10n.text(
                "appUninstall.error.sipProtected",
                defaultValue: "This app is protected by macOS System Integrity Protection and cannot be removed."
            )
            return AppUninstallResult(
                appURL: appURL,
                appDisplayName: appName,
                appRemoved: false,
                failedItems: [AppUninstallItemOutcome(url: appURL, succeeded: false, errorMessage: message)]
            )
        case .runningSelf:
            let message = GotooL10n.text(
                "appUninstall.error.cannotRemoveSelf",
                defaultValue: "Gotoo cannot uninstall itself while running."
            )
            return AppUninstallResult(
                appURL: appURL,
                appDisplayName: appName,
                appRemoved: false,
                failedItems: [AppUninstallItemOutcome(url: appURL, succeeded: false, errorMessage: message)]
            )
        case .none:
            break
        }

        let validationPolicy = SafeRemovalValidationPolicy(environment: environment)
        guard validationPolicy.validate(appURL, isPrimaryApp: true) else {
            let message = GotooL10n.text(
                "appUninstall.error.unsafeTarget",
                defaultValue: "The target path did not pass safety validation and was blocked."
            )
            return AppUninstallResult(
                appURL: appURL,
                appDisplayName: appName,
                appRemoved: false,
                failedItems: [AppUninstallItemOutcome(url: appURL, succeeded: false, errorMessage: message)]
            )
        }

        let traceByKey = Dictionary(uniqueKeysWithValues: plan.traces.map { ($0.id, $0) })
        var validTraces: [AppTraceItem] = []
        var seenTraceKeys: Set<String> = []
        for rawURL in selectedTraceURLs {
            let standardized = rawURL.standardizedFileURL
            let key = Self.normalizedPathKey(for: standardized)
            guard let item = traceByKey[key] else { continue }
            guard seenTraceKeys.insert(key).inserted else { continue }
            guard validationPolicy.validate(standardized, isPrimaryApp: false) else { continue }
            validTraces.append(item)
        }

        // Best-effort unload of user LaunchAgents prior to removal
        for trace in validTraces where trace.scope == .user && trace.category == .launchAgents {
            backend.bootoutUserLaunchAgent(at: trace.url, uid: environment.ownerUID)
        }

        let fm = FileManager.default
        let primaryKey = Self.normalizedPathKey(for: appURL)
        var directCandidates: [URL] = [appURL]
        var privilegedBatch: [URL] = []
        var bootoutDaemonPaths: [URL] = []

        for trace in validTraces {
            if trace.requiresAdmin || trace.scope == .system {
                privilegedBatch.append(trace.url)
                if trace.category == .launchDaemons {
                    bootoutDaemonPaths.append(trace.url)
                }
            } else {
                directCandidates.append(trace.url)
            }
        }

        var outcomesByKey: [String: AppUninstallItemOutcome] = [:]
        var trashedPairs: [AppUninstallTrashedPair] = []
        var permissionDeniedURLs: [URL] = []
        var needsAppManagement = false
        var needsAutomation = false

        // Tier 1: FileManager
        for url in directCandidates {
            let key = Self.normalizedPathKey(for: url)
            if !FileService.itemExistsAtPath(url.path, fm: fm) {
                outcomesByKey[key] = AppUninstallItemOutcome(url: url, succeeded: true, method: .fileManager)
                continue
            }
            do {
                switch mode {
                case .moveToTrash:
                    let trashedURL = try backend.trashItemWithFileManager(at: url)
                    if let trashedURL {
                        trashedPairs.append(AppUninstallTrashedPair(original: url, trashed: trashedURL))
                    }
                    outcomesByKey[key] = AppUninstallItemOutcome(
                        url: url,
                        succeeded: true,
                        trashedURL: trashedURL,
                        method: .fileManager
                    )
                case .deleteImmediately:
                    try backend.removeItemWithFileManager(at: url)
                    outcomesByKey[key] = AppUninstallItemOutcome(
                        url: url,
                        succeeded: true,
                        method: .fileManager
                    )
                }
            } catch {
                if Self.isPermissionError(error) {
                    permissionDeniedURLs.append(url)
                } else {
                    outcomesByKey[key] = AppUninstallItemOutcome(
                        url: url,
                        succeeded: false,
                        method: .fileManager,
                        errorMessage: UserFacingErrorMapper.map(error).message
                    )
                }
            }
        }

        // Tier 2: Finder AppleEvent (move to Trash only; preserves native auth & Put Back metadata)
        if mode == .moveToTrash, !permissionDeniedURLs.isEmpty {
            let finderOutcome = backend.trashItemsViaFinderAppleEvent(permissionDeniedURLs)
            switch finderOutcome {
            case .userCancelled:
                return buildResult(
                    appURL: appURL,
                    appName: appName,
                    primaryKey: primaryKey,
                    traceURLs: validTraces.map(\.url),
                    outcomesByKey: outcomesByKey,
                    trashedPairs: trashedPairs,
                    needsAppManagement: needsAppManagement,
                    needsAutomation: needsAutomation,
                    userCancelled: true
                )
            case .automationDenied:
                needsAutomation = true
                for url in permissionDeniedURLs {
                    if !FileService.itemExistsAtPath(url.path, fm: fm) {
                        outcomesByKey[Self.normalizedPathKey(for: url)] = AppUninstallItemOutcome(
                            url: url,
                            succeeded: true,
                            method: .finderAppleEvent
                        )
                    } else {
                        privilegedBatch.append(url)
                    }
                }
            case .succeeded, .permissionDenied, .failed:
                for url in permissionDeniedURLs {
                    if !FileService.itemExistsAtPath(url.path, fm: fm) {
                        outcomesByKey[Self.normalizedPathKey(for: url)] = AppUninstallItemOutcome(
                            url: url,
                            succeeded: true,
                            method: .finderAppleEvent
                        )
                    } else {
                        privilegedBatch.append(url)
                    }
                }
            }
        } else if mode == .deleteImmediately, !permissionDeniedURLs.isEmpty {
            privilegedBatch.append(contentsOf: permissionDeniedURLs)
        }

        // Deduplicate privileged batch while preserving order
        var uniquePrivileged: [URL] = []
        var seenPrivKeys: Set<String> = []
        for url in privilegedBatch {
            let key = Self.normalizedPathKey(for: url)
            if seenPrivKeys.insert(key).inserted {
                uniquePrivileged.append(url)
            }
        }

        // Tier 3: Single batched Administrator Privileges prompt
        if !uniquePrivileged.isEmpty {
            let adminOutcome = backend.removeItemsWithAdminPrivileges(
                uniquePrivileged,
                bootoutLaunchDaemonPaths: bootoutDaemonPaths,
                mode: mode,
                userTrashDirectory: environment.userTrashDirectory,
                ownerUID: environment.ownerUID,
                ownerGID: environment.ownerGID
            )

            if case .userCancelled = adminOutcome {
                return buildResult(
                    appURL: appURL,
                    appName: appName,
                    primaryKey: primaryKey,
                    traceURLs: validTraces.map(\.url),
                    outcomesByKey: outcomesByKey,
                    trashedPairs: trashedPairs,
                    needsAppManagement: needsAppManagement,
                    needsAutomation: needsAutomation,
                    userCancelled: true
                )
            }

            let fallbackMessage: String
            switch adminOutcome {
            case .succeeded:
                fallbackMessage = GotooL10n.text(
                    "appUninstall.error.itemStillExists",
                    defaultValue: "The item could not be removed and still exists on disk."
                )
            case .permissionDenied:
                fallbackMessage = GotooL10n.text(
                    "appUninstall.error.appManagementNeeded",
                    defaultValue: "macOS App Management permission is required to modify or remove this application."
                )
            case .automationDenied:
                fallbackMessage = GotooL10n.text(
                    "appUninstall.error.automationDenied",
                    defaultValue: "Finder Automation permission was denied."
                )
            case .failed(let detail):
                fallbackMessage = detail
            case .userCancelled:
                fallbackMessage = ""
            }

            let perItemErrors: [String: String]
            if case .failed(let detail) = adminOutcome {
                perItemErrors = Self.parsePrivilegedItemErrors(from: detail)
            } else {
                perItemErrors = [:]
            }

            for url in uniquePrivileged {
                let key = Self.normalizedPathKey(for: url)
                if !FileService.itemExistsAtPath(url.path, fm: fm) {
                    outcomesByKey[key] = AppUninstallItemOutcome(
                        url: url,
                        succeeded: true,
                        method: .administratorPrivileges
                    )
                } else {
                    let specificMessage = perItemErrors[key]
                    let itemMessage = specificMessage ?? fallbackMessage
                    let itemPermissionDenied =
                        adminOutcome == .permissionDenied
                        || Self.isPermissionDeniedMessage(itemMessage)
                    let isAppPermBlocked =
                        (key == primaryKey)
                        && (itemPermissionDenied
                            || (needsAutomation && adminOutcome != .succeeded))
                    if isAppPermBlocked {
                        needsAppManagement = true
                    }
                    outcomesByKey[key] = AppUninstallItemOutcome(
                        url: url,
                        succeeded: false,
                        method: .administratorPrivileges,
                        errorMessage: itemMessage,
                        needsAppManagementPermission: isAppPermBlocked,
                        needsAutomationPermission: needsAutomation
                    )
                }
            }
        }

        return buildResult(
            appURL: appURL,
            appName: appName,
            primaryKey: primaryKey,
            traceURLs: validTraces.map(\.url),
            outcomesByKey: outcomesByKey,
            trashedPairs: trashedPairs,
            needsAppManagement: needsAppManagement,
            needsAutomation: needsAutomation,
            userCancelled: false
        )
    }

    // MARK: - Path Validation & Escaping (Public for Testing)

    public static func validateSafeRemovalTarget(
        _ url: URL,
        isPrimaryApp: Bool,
        environment: AppUninstallEnvironment = .live
    ) -> Bool {
        SafeRemovalValidationPolicy(environment: environment).validate(url, isPrimaryApp: isPrimaryApp)
    }

    public static func buildFinderTrashAppleScript(for urls: [URL]) -> String? {
        guard !urls.isEmpty else { return nil }
        var lines = ["set targetItems to {}"]
        for url in urls {
            guard url.isFileURL else { return nil }
            let path = url.path
            guard !path.isEmpty,
                !containsControlCharacters(path),
                !url.absoluteString.localizedCaseInsensitiveContains("%00")
            else { return nil }
            let escaped = escapeAppleScriptString(path)
            lines.append("set end of targetItems to (POSIX file \"\(escaped)\" as alias)")
        }
        lines.append("tell application \"Finder\"")
        lines.append("    delete targetItems")
        lines.append("end tell")
        return lines.joined(separator: "\n")
    }

    public static func buildPrivilegedRemovalShellCommand(
        urls: [URL],
        bootoutLaunchDaemonPaths: [URL],
        mode: AppUninstallMode,
        userTrashDirectory: URL,
        ownerUID: uid_t,
        ownerGID: gid_t
    ) -> String? {
        guard !urls.isEmpty else { return nil }
        let allPaths = [userTrashDirectory.path] + bootoutLaunchDaemonPaths.map(\.path) + urls.map(\.path)
        for path in allPaths {
            guard !path.isEmpty, path.hasPrefix("/"), !containsControlCharacters(path) else {
                return nil
            }
        }
        let modeToken = mode == .moveToTrash ? "trash" : "delete"
        let ownerToken = "\(ownerUID):\(ownerGID)"
        var args: [String] = [
            "/bin/sh",
            "-c",
            posixSingleQuote(privilegedShellScript),
            "_",
            posixSingleQuote(modeToken),
            posixSingleQuote(userTrashDirectory.path),
            posixSingleQuote(ownerToken),
            posixSingleQuote(String(bootoutLaunchDaemonPaths.count)),
        ]
        for daemonURL in bootoutLaunchDaemonPaths {
            args.append(posixSingleQuote(daemonURL.path))
        }
        for targetURL in urls {
            args.append(posixSingleQuote(targetURL.path))
        }
        return args.joined(separator: " ")
    }

    public static func parsePrivilegedItemErrors(from detail: String) -> [String: String] {
        var result: [String: String] = [:]
        let lines = detail.components(separatedBy: CharacterSet.newlines)
        for rawLine in lines {
            guard let markerRange = rawLine.range(of: privilegedItemErrorMarker) else { continue }
            let payload = String(rawLine[markerRange.upperBound...])
            guard let tabIdx = payload.firstIndex(of: "\t") else { continue }
            let rawPath = String(payload[..<tabIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            var rawMsg = String(payload[payload.index(after: tabIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let suffixRange = rawMsg.range(of: #"\s+\(\d+\)$"#, options: .regularExpression) {
                rawMsg.removeSubrange(suffixRange)
                rawMsg = rawMsg.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !rawPath.isEmpty else { continue }
            let key = normalizedPathKey(for: URL(fileURLWithPath: rawPath))
            if !rawMsg.isEmpty {
                result[key] = rawMsg
            }
        }
        return result
    }

    internal static func isPermissionDeniedMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("operation not permitted")
            || lower.contains("permission denied")
            || lower.contains("eperm")
    }

    public static func posixSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func escapeAppleScriptString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    public static func isPermissionError(_ error: Error) -> Bool {
        var current: Error? = error
        var depth = 0
        while let err = current, depth < 6 {
            depth += 1
            let ns = err as NSError
            if ns.domain == NSCocoaErrorDomain {
                let code = CocoaError.Code(rawValue: ns.code)
                if code == .fileWriteNoPermission || code == .fileReadNoPermission {
                    return true
                }
            }
            if ns.domain == NSPOSIXErrorDomain {
                let code = POSIXErrorCode(rawValue: Int32(ns.code))
                if code == .EPERM || code == .EACCES {
                    return true
                }
            }
            current = ns.userInfo[NSUnderlyingErrorKey] as? Error
        }
        return false
    }

    public static func normalizedPathKey(for url: URL) -> String {
        let standardized = url.standardizedFileURL
        let parent = canonicalPath(for: standardized.deletingLastPathComponent())
        let leaf = standardized.lastPathComponent
        if parent == "/" {
            return "/" + leaf
        }
        return parent + "/" + leaf
    }

    public static func canonicalPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: - Private Helpers

    private func buildResult(
        appURL: URL,
        appName: String,
        primaryKey: String,
        traceURLs: [URL],
        outcomesByKey: [String: AppUninstallItemOutcome],
        trashedPairs: [AppUninstallTrashedPair],
        needsAppManagement: Bool,
        needsAutomation: Bool,
        userCancelled: Bool
    ) -> AppUninstallResult {
        let appOutcome = outcomesByKey[primaryKey]
        let appRemoved = appOutcome?.succeeded == true
        var removedTraces: [URL] = []
        var failedItems: [AppUninstallItemOutcome] = []

        if let appOutcome, !appOutcome.succeeded, !userCancelled {
            failedItems.append(appOutcome)
        }
        for traceURL in traceURLs {
            let key = Self.normalizedPathKey(for: traceURL)
            if let outcome = outcomesByKey[key] {
                if outcome.succeeded {
                    removedTraces.append(traceURL)
                } else if !userCancelled {
                    failedItems.append(outcome)
                }
            }
        }

        return AppUninstallResult(
            appURL: appURL,
            appDisplayName: appName,
            appRemoved: appRemoved,
            appTrashedURL: appOutcome?.trashedURL,
            appRemovalMethod: appOutcome?.method,
            removedTraceURLs: removedTraces,
            trashedPairs: trashedPairs,
            failedItems: failedItems,
            needsAppManagementPermission: needsAppManagement,
            needsAutomationPermission: needsAutomation,
            userCancelled: userCancelled
        )
    }

    private func detectProtection(for url: URL) -> AppBundleProtection {
        if let selfURL = environment.selfBundleURL,
            Self.canonicalPath(for: url) == Self.canonicalPath(for: selfURL)
        {
            return .runningSelf
        }
        if Self.isSystemIntegrityProtected(at: url) {
            return .systemIntegrityProtected
        }
        return .none
    }

    private static func isSystemIntegrityProtected(at url: URL) -> Bool {
        let canonical = canonicalPath(for: url)
        if canonical == "/System" || canonical.hasPrefix("/System/") {
            return true
        }
        var statBuf = stat()
        if lstat(url.path, &statBuf) == 0, (statBuf.st_flags & sfRestrictedFlag) != 0 {
            return true
        }
        if POSIXExtendedAttributes.size(named: "com.apple.rootless", atPath: url.path) >= 0 {
            return true
        }
        return false
    }

    private static func isLikelyPrivilegedRemoval(at url: URL) -> Bool {
        var statBuf = stat()
        if lstat(url.path, &statBuf) == 0, statBuf.st_uid == 0 {
            return true
        }
        return !FileManager.default.isDeletableFile(atPath: url.path)
    }

    private static func isSymlinkAtPath(_ path: String) -> Bool {
        var statBuf = stat()
        guard lstat(path, &statBuf) == 0 else { return false }
        return (statBuf.st_mode & S_IFMT) == S_IFLNK
    }

    private static func isNestedInsideAnotherAppBundle(_ url: URL) -> Bool {
        let parentComponents = url.deletingLastPathComponent().pathComponents
        return parentComponents.contains { $0.lowercased().hasSuffix(".app") }
    }

    private static func containsControlCharacters(_ string: String) -> Bool {
        string.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || scalar.value == 0x2028 || scalar.value == 0x2029
        }
    }

    // MARK: - Code Signature, Ownership & Process Matching Helpers

    internal struct RunningAppSnapshot: Equatable, Sendable {
        let processIdentifier: pid_t
        let bundleURL: URL?
        let bundleIdentifier: String?
    }

    private struct SafeRemovalValidationPolicy {
        let forbiddenExact: Set<String>
        let userLibraryPrefix: String
        let systemLibraryPrefix: String
        let selfBundleCanonical: String?

        init(environment: AppUninstallEnvironment) {
            let homeCanonical = AppUninstallService.canonicalPath(for: environment.userHomeDirectory)
            let userLibraryCanonical = AppUninstallService.canonicalPath(
                for: environment.userHomeDirectory.appendingPathComponent("Library", isDirectory: true)
            )
            let systemLibraryCanonical = AppUninstallService.canonicalPath(for: environment.systemLibraryDirectory)

            var forbidden: Set<String> = [
                "/",
                "/Applications",
                "/System",
                "/System/Applications",
                "/Library",
                "/Users",
                homeCanonical,
                AppUninstallService.canonicalPath(
                    for: environment.userHomeDirectory.appendingPathComponent("Applications", isDirectory: true)
                ),
                userLibraryCanonical,
                systemLibraryCanonical,
            ]
            let userCategories = [
                "Application Support", "Preferences", "Preferences/ByHost", "Caches",
                "Containers", "Group Containers", "Saved Application State",
                "HTTPStorages", "WebKit", "Cookies", "Logs", "LaunchAgents",
                "Application Scripts", "SyncedPreferences",
            ]
            for sub in userCategories {
                forbidden.insert(
                    AppUninstallService.canonicalPath(
                        for: environment.userHomeDirectory.appendingPathComponent("Library/\(sub)", isDirectory: true)
                    )
                )
            }
            let systemCategories = [
                "Application Support", "Preferences", "Caches", "Logs",
                "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools",
            ]
            for sub in systemCategories {
                forbidden.insert(
                    AppUninstallService.canonicalPath(
                        for: environment.systemLibraryDirectory.appendingPathComponent(sub, isDirectory: true)
                    )
                )
            }

            self.forbiddenExact = forbidden
            self.userLibraryPrefix =
                userLibraryCanonical.hasSuffix("/") ? userLibraryCanonical : userLibraryCanonical + "/"
            self.systemLibraryPrefix =
                systemLibraryCanonical.hasSuffix("/") ? systemLibraryCanonical : systemLibraryCanonical + "/"
            self.selfBundleCanonical = environment.selfBundleURL.map { AppUninstallService.canonicalPath(for: $0) }
        }

        func validate(_ url: URL, isPrimaryApp: Bool) -> Bool {
            guard url.isFileURL else { return false }
            let path = url.path
            guard !path.isEmpty, path.hasPrefix("/") else { return false }
            guard !AppUninstallService.containsControlCharacters(path),
                !url.absoluteString.localizedCaseInsensitiveContains("%00")
            else { return false }
            guard !url.pathComponents.contains("..") else { return false }

            let standardized = url.standardizedFileURL
            let canonical = AppUninstallService.canonicalPath(for: standardized)
            if forbiddenExact.contains(canonical) || forbiddenExact.contains(standardized.path) {
                return false
            }

            if isPrimaryApp {
                guard standardized.pathExtension.lowercased() == "app" else { return false }
                guard !AppUninstallService.isNestedInsideAnotherAppBundle(standardized) else { return false }
                guard !AppUninstallService.isSymlinkAtPath(standardized.path) else { return false }
                if AppUninstallService.isSystemIntegrityProtected(at: standardized) { return false }
                if let selfBundleCanonical, canonical == selfBundleCanonical {
                    return false
                }
                return true
            }

            // For trace items, resolve the parent directory only so leaf symlinks inside Library
            // can be removed without following them, while symlinked parent escapes are blocked.
            let parentURL = standardized.deletingLastPathComponent()
            let parentCanonical = AppUninstallService.canonicalPath(for: parentURL)
            return parentCanonical.hasPrefix(userLibraryPrefix) || parentCanonical.hasPrefix(systemLibraryPrefix)
        }
    }

    private struct OwnershipEntry {
        let canonicalPath: String
        let appLabel: String
    }

    private struct InstalledAppsOwnershipCatalog {
        let groupIDs: [String: [OwnershipEntry]]
        let bundleIDs: [String: [OwnershipEntry]]
        let names: [String: [OwnershipEntry]]

        func groupOwners(for lowerGroupID: String, excluding excludedCanonicalPath: String) -> [String] {
            ownerLabels(in: groupIDs[lowerGroupID], excluding: excludedCanonicalPath)
        }

        func bundleIDOwners(for lowerBundleID: String, excluding excludedCanonicalPath: String) -> [String] {
            ownerLabels(in: bundleIDs[lowerBundleID], excluding: excludedCanonicalPath)
        }

        func nameOwners(for lowerName: String, excluding excludedCanonicalPath: String) -> [String] {
            ownerLabels(in: names[lowerName], excluding: excludedCanonicalPath)
        }

        func plistPrefixBundleIDOwners(stem: String, excluding excludedCanonicalPath: String) -> Set<String> {
            var owners: Set<String> = []
            for (otherID, entries) in bundleIDs {
                if stem == otherID || stem.hasPrefix(otherID + ".") {
                    for entry in entries where entry.canonicalPath != excludedCanonicalPath {
                        owners.insert(entry.appLabel)
                    }
                }
            }
            return owners
        }

        func hasOtherBundleIDOwner(for lowerBundleID: String, excluding excludedCanonicalPath: String) -> Bool {
            guard let entries = bundleIDs[lowerBundleID] else { return false }
            return entries.contains { $0.canonicalPath != excludedCanonicalPath }
        }

        private func ownerLabels(in entries: [OwnershipEntry]?, excluding excludedCanonicalPath: String) -> [String] {
            guard let entries else { return [] }
            var labels: Set<String> = []
            for entry in entries where entry.canonicalPath != excludedCanonicalPath {
                labels.insert(entry.appLabel)
            }
            return labels.sorted()
        }
    }

    private final class BatchScanContext {
        let environment: AppUninstallEnvironment
        private var directoryEntriesCache: [URL: [URL]] = [:]
        private var cachedOwnershipCatalog: InstalledAppsOwnershipCatalog?
        private var cachedValidationPolicy: SafeRemovalValidationPolicy?
        private var cachedBlockedBundleIDs: Set<String>?
        private var directoryEnumerationCount = 0
        private var ownershipCatalogBuildCount = 0
        private var validationPolicyBuildCount = 0

        init(environment: AppUninstallEnvironment) {
            self.environment = environment
        }

        var metrics: BatchScanMetrics {
            BatchScanMetrics(
                directoryEnumerationCount: directoryEnumerationCount,
                ownershipCatalogBuildCount: ownershipCatalogBuildCount,
                validationPolicyBuildCount: validationPolicyBuildCount
            )
        }

        func entries(in dir: URL) -> [URL] {
            let key = dir.standardizedFileURL
            if let cached = directoryEntriesCache[key] {
                return cached
            }
            directoryEnumerationCount += 1
            let items =
                (try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
            directoryEntriesCache[key] = items
            return items
        }

        func ownershipCatalog() -> InstalledAppsOwnershipCatalog {
            if let cachedOwnershipCatalog {
                return cachedOwnershipCatalog
            }
            ownershipCatalogBuildCount += 1
            let built = AppUninstallService.buildInstalledAppsOwnershipCatalog(environment: environment)
            cachedOwnershipCatalog = built
            return built
        }

        func validationPolicy() -> SafeRemovalValidationPolicy {
            if let cachedValidationPolicy {
                return cachedValidationPolicy
            }
            validationPolicyBuildCount += 1
            let built = SafeRemovalValidationPolicy(environment: environment)
            cachedValidationPolicy = built
            return built
        }

        func blockedBundleIDs() -> Set<String> {
            if let cachedBlockedBundleIDs {
                return cachedBlockedBundleIDs
            }
            let built = AppUninstallService.blockedBundleIdentifiers(environment: environment)
            cachedBlockedBundleIDs = built
            return built
        }
    }

    /// Returns `true` when the `.app` bundle has a valid, non-ad-hoc code signature verified via Security.framework.
    public static func hasValidNonAdHocCodeSignature(at appURL: URL) -> Bool {
        validatedNonAdHocSigningInfo(at: appURL) != nil
    }

    internal static func matchingRunningProcessIDs(
        in runningApps: [RunningAppSnapshot],
        targetAppURL: URL,
        bundleIdentifier: String?,
        allowBundleIdentifierFallback: Bool
    ) -> [pid_t] {
        let targetCanonicalPath = canonicalPath(for: targetAppURL)
        var pathMatchedPIDs: Set<pid_t> = []
        for app in runningApps {
            guard let runningURL = app.bundleURL else { continue }
            if canonicalPath(for: runningURL) == targetCanonicalPath {
                pathMatchedPIDs.insert(app.processIdentifier)
            }
        }
        if !pathMatchedPIDs.isEmpty {
            return pathMatchedPIDs.sorted()
        }
        guard allowBundleIdentifierFallback,
            let trimmedID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmedID.isEmpty
        else {
            return []
        }
        let lowerTargetID = trimmedID.lowercased()
        var idMatchedPIDs: Set<pid_t> = []
        for app in runningApps {
            guard let runningID = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                !runningID.isEmpty,
                runningID.lowercased() == lowerTargetID
            else {
                continue
            }
            idMatchedPIDs.insert(app.processIdentifier)
        }
        return idMatchedPIDs.sorted()
    }

    internal static func canFallbackToBundleIdentifierForProcessMatching(
        bundleIdentifier: String?,
        appURL: URL,
        hasValidCodeSignature: Bool? = nil,
        environment: AppUninstallEnvironment = .live
    ) -> Bool {
        canFallbackToBundleIdentifierForProcessMatching(
            bundleIdentifier: bundleIdentifier,
            appURL: appURL,
            hasValidCodeSignature: hasValidCodeSignature,
            environment: environment,
            context: nil
        )
    }

    private static func canFallbackToBundleIdentifierForProcessMatching(
        bundleIdentifier: String?,
        appURL: URL,
        hasValidCodeSignature: Bool?,
        environment: AppUninstallEnvironment,
        context: BatchScanContext?
    ) -> Bool {
        let blockedIDs = context?.blockedBundleIDs() ?? blockedBundleIdentifiers(environment: environment)
        guard let trimmed = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            !isBlockedBundleIdentifier(trimmed, blockedIdentifiers: blockedIDs)
        else {
            return false
        }
        let standardized = appURL.standardizedFileURL
        let signatureValid = hasValidCodeSignature ?? environment.codeSignatureVerifier(standardized)
        guard signatureValid else { return false }
        let excludedCanonicalPath = canonicalPath(for: standardized)
        let catalog = context?.ownershipCatalog() ?? buildInstalledAppsOwnershipCatalog(environment: environment)
        return !catalog.hasOtherBundleIDOwner(for: trimmed.lowercased(), excluding: excludedCanonicalPath)
    }

    private static func validatedNonAdHocSigningInfo(at appURL: URL) -> [String: Any]? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
            let code = staticCode
        else {
            return nil
        }
        guard SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else {
            return nil
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
        guard status == errSecSuccess,
            let info = infoCF as? [String: Any]
        else {
            return nil
        }
        let flagsRaw = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if SecCodeSignatureFlags(rawValue: flagsRaw).contains(.adhoc) {
            return nil
        }
        guard let certificates = info[kSecCodeInfoCertificates as String] as? [Any], !certificates.isEmpty else {
            return nil
        }
        return info
    }

    private static func blockedBundleIdentifiers(environment: AppUninstallEnvironment) -> Set<String> {
        var blocked: Set<String> = []
        if let envSelfID = environment.selfBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
            !envSelfID.isEmpty
        {
            blocked.insert(envSelfID.lowercased())
        }
        if let selfURL = environment.selfBundleURL,
            let plist = readInfoPlistStatic(forAppAt: selfURL),
            let selfID = (plist["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !selfID.isEmpty
        {
            blocked.insert(selfID.lowercased())
        }
        return blocked
    }

    internal static func isBlockedBundleIdentifier(_ rawID: String, environment: AppUninstallEnvironment = .live) -> Bool {
        isBlockedBundleIdentifier(rawID, blockedIdentifiers: blockedBundleIdentifiers(environment: environment))
    }

    private static func isBlockedBundleIdentifier(_ rawID: String, blockedIdentifiers: Set<String>) -> Bool {
        let lower = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        if lower == "com.apple" || lower.hasPrefix("com.apple.") {
            return true
        }
        for blocked in blockedIdentifiers {
            if lower == blocked || lower.hasPrefix(blocked + ".") {
                return true
            }
        }
        return false
    }

    private static func isBlockedGroupIdentifier(_ rawGroupID: String, blockedIdentifiers: Set<String>) -> Bool {
        let lower = rawGroupID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        if lower.hasPrefix("com.apple.") || lower.contains(".com.apple.") {
            return true
        }
        for blocked in blockedIdentifiers {
            if lower == blocked || lower.hasSuffix("." + blocked) || lower.contains("." + blocked + ".") {
                return true
            }
        }
        return false
    }

    private func readInfoPlist(forAppAt url: URL) -> [String: Any]? {
        Self.readInfoPlistStatic(forAppAt: url)
    }

    private static func readInfoPlistStatic(forAppAt url: URL) -> [String: Any]? {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
            let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else {
            return nil
        }
        return obj
    }

    private static func extractApplicationGroupIDs(at appURL: URL) -> [String] {
        guard let info = validatedNonAdHocSigningInfo(at: appURL),
            let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
            let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else {
            return []
        }
        return groups.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Reads declared `application-groups` from signing metadata without performing a full sealed-resource
    /// validity check, so defensive cross-app ownership indexing stays fast and still protects ad-hoc apps.
    private static func extractDeclaredApplicationGroupIDs(at appURL: URL) -> [String] {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
            let code = staticCode
        else {
            return []
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
        guard status == errSecSuccess,
            let info = infoCF as? [String: Any],
            let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
            let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else {
            return []
        }
        return groups.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func extractEmbeddedHelperBundleIDs(
        at appURL: URL,
        infoPlist: [String: Any]?,
        includePrivilegedExecutables: Bool = true
    ) -> [String] {
        var ids: Set<String> = []
        let fm = FileManager.default
        let searchSubdirs = [
            "Contents/Library/LoginItems",
            "Contents/XPCServices",
            "Contents/Helpers",
            "Contents/Library/LaunchServices",
        ]
        for subdir in searchSubdirs {
            let dirURL = appURL.appendingPathComponent(subdir, isDirectory: true)
            guard
                let items = try? fm.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                continue
            }
            for item in items {
                let ext = item.pathExtension.lowercased()
                guard ext == "app" || ext == "xpc" else { continue }
                let rv = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard rv?.isSymbolicLink != true, rv?.isDirectory == true else { continue }
                let helperPlistURL = item.appendingPathComponent("Contents/Info.plist")
                if let data = try? Data(contentsOf: helperPlistURL),
                    let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                    let id = (dict["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !id.isEmpty
                {
                    ids.insert(id)
                }
            }
        }
        if includePrivilegedExecutables,
            let privilegedExecs = infoPlist?["SMPrivilegedExecutables"] as? [String: Any]
        {
            for key in privilegedExecs.keys {
                let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    ids.insert(trimmed)
                }
            }
        }
        return ids.sorted()
    }

    private static func buildInstalledAppsOwnershipCatalog(
        environment: AppUninstallEnvironment
    ) -> InstalledAppsOwnershipCatalog {
        let fm = FileManager.default
        var groupIDsMap: [String: [OwnershipEntry]] = [:]
        var bundleIDsMap: [String: [OwnershipEntry]] = [:]
        var namesMap: [String: [OwnershipEntry]] = [:]
        var seenApps: Set<String> = []

        func indexAppBundle(at item: URL) {
            let rv = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard rv?.isDirectory == true, rv?.isSymbolicLink != true else { return }
            let canonical = canonicalPath(for: item)
            guard seenApps.insert(canonical).inserted else { return }

            let plist = readInfoPlistStatic(forAppAt: item)
            let rawDisplayName = (plist?["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawBundleName = (plist?["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = item.deletingPathExtension().lastPathComponent
            let appLabel =
                (rawDisplayName?.isEmpty == false ? rawDisplayName! : nil)
                ?? (rawBundleName?.isEmpty == false ? rawBundleName! : nil)
                ?? fallbackName
            let entry = OwnershipEntry(canonicalPath: canonical, appLabel: appLabel)

            var appGroupIDs: Set<String> = []
            for groupID in extractDeclaredApplicationGroupIDs(at: item) {
                appGroupIDs.insert(groupID.lowercased())
            }
            for groupID in appGroupIDs {
                groupIDsMap[groupID, default: []].append(entry)
            }

            var appBundleIDs: Set<String> = []
            if let primaryID = validBundleIDAnchor(plist?["CFBundleIdentifier"] as? String) {
                appBundleIDs.insert(primaryID.lowercased())
            }
            for helperID in extractEmbeddedHelperBundleIDs(at: item, infoPlist: plist, includePrivilegedExecutables: true) {
                if let validHelperID = validBundleIDAnchor(helperID) {
                    appBundleIDs.insert(validHelperID.lowercased())
                }
            }
            for bundleID in appBundleIDs {
                bundleIDsMap[bundleID, default: []].append(entry)
            }

            let nameAnchors = buildNameAnchors(
                from: [rawDisplayName ?? "", rawBundleName ?? "", fallbackName],
                minimumLength: 4
            )
            for anchor in nameAnchors {
                namesMap[anchor, default: []].append(entry)
            }
        }

        for dir in environment.managedApplicationsDirectories {
            guard
                let items = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                continue
            }
            for item in items where item.pathExtension.lowercased() == "app" {
                indexAppBundle(at: item)
            }
        }

        if let selfURL = environment.selfBundleURL, selfURL.pathExtension.lowercased() == "app" {
            indexAppBundle(at: selfURL)
        }

        return InstalledAppsOwnershipCatalog(
            groupIDs: groupIDsMap,
            bundleIDs: bundleIDsMap,
            names: namesMap
        )
    }

    private static func validBundleIDAnchor(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            trimmed.count >= 5,
            trimmed.contains(".")
        else {
            return nil
        }
        return trimmed
    }

    private static func buildNameAnchors(from rawNames: [String], minimumLength: Int) -> Set<String> {
        var result: Set<String> = []
        for raw in rawNames {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            guard lower.count >= minimumLength, !genericNameStopwords.contains(lower) else { continue }
            result.insert(lower)
        }
        return result
    }

    private static func calculateEntrySize(at url: URL) -> Int64 {
        var statBuf = stat()
        guard lstat(url.path, &statBuf) == 0 else { return 0 }
        let fileType = statBuf.st_mode & S_IFMT
        if fileType == S_IFDIR {
            return calculateDirectorySize(at: url)
        }
        return max(0, Int64(statBuf.st_size))
    }

    private static func calculateDirectorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard
            let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: keys,
                options: [],
                errorHandler: { _, _ in true }
            )
        else {
            return 0
        }
        var total: Int64 = 0
        var scanned = 0
        while let child = enumerator.nextObject() as? URL {
            scanned += 1
            if scanned > maxSizeScanEntries { break }
            guard let rv = try? child.resourceValues(forKeys: Set(keys)) else { continue }
            if rv.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if rv.isRegularFile == true {
                if let alloc = rv.totalFileAllocatedSize {
                    total += Int64(alloc)
                } else if let fileSize = rv.fileSize {
                    total += Int64(fileSize)
                }
            }
        }
        return total
    }
}
