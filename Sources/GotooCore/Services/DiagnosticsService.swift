import Foundation
import OSLog

/// 结构化日志与诊断包导出服务（基于 `os.Logger` 与 `OSLogStore`）。
public enum DiagnosticsService {
    public static let subsystem = "com.gotoo.app"

    public static let settingsLogger = Logger(subsystem: subsystem, category: "settings")
    public static let pluginLogger = Logger(subsystem: subsystem, category: "plugin")
    public static let diagnosticsLogger = Logger(subsystem: subsystem, category: "diagnostics")

    public static let documentationURLString = "https://github.com/lovgeb/Gotoo#readme"
    public static let issuesURLString = "https://github.com/lovgeb/Gotoo/issues/new/choose"

    public struct AppVersionInfo: Sendable, Equatable {
        public let shortVersion: String
        public let buildVersion: String

        public init(shortVersion: String, buildVersion: String) {
            self.shortVersion = shortVersion
            self.buildVersion = buildVersion
        }

        public var displayTitle: String {
            if shortVersion == "dev" && buildVersion == "dev" {
                return "Gotoo dev"
            }
            if buildVersion.isEmpty || buildVersion == shortVersion {
                return "Gotoo \(shortVersion)"
            }
            return "Gotoo \(shortVersion) (\(buildVersion))"
        }

        public var summaryLine: String {
            if shortVersion == "dev" && buildVersion == "dev" {
                return "dev"
            }
            if buildVersion.isEmpty || buildVersion == shortVersion {
                return shortVersion
            }
            return "\(shortVersion) (build \(buildVersion))"
        }
    }

    public struct RedactedSettingsMetadata: Codable, Sendable, Equatable {
        public let themePreset: String
        public let appearanceMode: String
        public let density: String
        public let textScale: Double
        public let motionSpeed: String
        public let defaultViewMode: String
        public let defaultSortKey: String
        public let defaultSortAscending: Bool
        public let defaultGroupBy: String
        public let folderPlacement: String
        public let showHiddenFiles: Bool
        public let showFileExtensions: Bool
        public let terminalLaunchMode: String
        public let tailscaleConnectionMode: String
        public let tailscaleEmbeddedEnabled: Bool
        public let maxConcurrentTasks: Int
        public let bookmarkCount: Int
        public let workspaceCount: Int
        public let tabGroupCount: Int
        public let savedServerCount: Int
        public let cloudAccountCount: Int
        public let cloudProviderTypes: [String]
        public let customShortcutCount: Int
        public let pluginSystemEnabled: Bool
        public let pluginDeveloperModeEnabled: Bool
        public let verbosePluginLogging: Bool
        public let localDevPluginCount: Int
        public let autoStashNewItems: Bool
        public let fileColoringEnabled: Bool

        public init(from settings: UserSettings) {
            self.themePreset = settings.themePreset.rawValue
            self.appearanceMode = settings.appearanceMode.rawValue
            self.density = settings.density.rawValue
            self.textScale = settings.textScale
            self.motionSpeed = settings.motionSpeed.rawValue
            self.defaultViewMode = settings.defaultViewMode.rawValue
            self.defaultSortKey = settings.defaultSortKey.rawValue
            self.defaultSortAscending = settings.defaultSortAscending
            self.defaultGroupBy = settings.defaultGroupBy.rawValue
            self.folderPlacement = settings.folderPlacement.rawValue
            self.showHiddenFiles = settings.showHiddenFiles
            self.showFileExtensions = settings.showFileExtensions
            self.terminalLaunchMode = settings.terminalLaunchMode.rawValue
            self.tailscaleConnectionMode = settings.tailscaleConnectionMode.rawValue
            self.tailscaleEmbeddedEnabled = settings.tailscaleEmbeddedEnabled
            self.maxConcurrentTasks = settings.maxConcurrentTasks
            self.bookmarkCount = settings.bookmarks.count
            self.workspaceCount = settings.workspaces.count
            self.tabGroupCount = settings.tabGroups.count
            self.savedServerCount = settings.savedServers.count
            self.cloudAccountCount = settings.cloudAccounts.count
            self.cloudProviderTypes = Array(Set(settings.cloudAccounts.map { $0.provider.rawValue })).sorted()
            self.customShortcutCount = settings.customShortcuts.count
            self.pluginSystemEnabled = settings.pluginSystem.enabled
            self.pluginDeveloperModeEnabled = settings.pluginSystem.developerModeEnabled
            self.verbosePluginLogging = settings.pluginSystem.verbosePluginLogging
            self.localDevPluginCount = settings.pluginSystem.localDevPluginPaths.count
            self.autoStashNewItems = settings.autoStashNewItems
            self.fileColoringEnabled = settings.fileColoringEnabled
        }
    }

    public struct LogCollectionResult: Sendable, Equatable {
        public let entries: [String]
        public let note: String?

        public init(entries: [String], note: String? = nil) {
            self.entries = entries
            self.note = note
        }
    }

    public struct DiagnosticsBundle: Codable, Sendable, Equatable {
        public let generatedAt: String
        public let appVersion: String
        public let buildVersion: String
        public let macOSVersion: String
        public let subsystem: String
        public let settingsMetadata: RedactedSettingsMetadata
        public let logCollectionNote: String?
        public let recentLogs: [String]
        public let recentProtocolTranscript: [String]

        public init(
            generatedAt: String,
            appVersion: String,
            buildVersion: String,
            macOSVersion: String,
            subsystem: String,
            settingsMetadata: RedactedSettingsMetadata,
            logCollectionNote: String?,
            recentLogs: [String],
            recentProtocolTranscript: [String] = []
        ) {
            self.generatedAt = generatedAt
            self.appVersion = appVersion
            self.buildVersion = buildVersion
            self.macOSVersion = macOSVersion
            self.subsystem = subsystem
            self.settingsMetadata = settingsMetadata
            self.logCollectionNote = logCollectionNote
            self.recentLogs = recentLogs
            self.recentProtocolTranscript = recentProtocolTranscript
        }

        private enum CodingKeys: String, CodingKey {
            case generatedAt, appVersion, buildVersion, macOSVersion, subsystem
            case settingsMetadata, logCollectionNote, recentLogs, recentProtocolTranscript
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            generatedAt = try c.decode(String.self, forKey: .generatedAt)
            appVersion = try c.decode(String.self, forKey: .appVersion)
            buildVersion = try c.decode(String.self, forKey: .buildVersion)
            macOSVersion = try c.decode(String.self, forKey: .macOSVersion)
            subsystem = try c.decode(String.self, forKey: .subsystem)
            settingsMetadata = try c.decode(RedactedSettingsMetadata.self, forKey: .settingsMetadata)
            logCollectionNote = try c.decodeIfPresent(String.self, forKey: .logCollectionNote)
            recentLogs = try c.decode([String].self, forKey: .recentLogs)
            recentProtocolTranscript = try c.decodeIfPresent([String].self, forKey: .recentProtocolTranscript) ?? []
        }
    }

    /// 仅当开启 `PluginSystemSettings.verbosePluginLogging` 时输出插件调试日志。
    public static func logPluginDebug(_ message: String, settings: PluginSystemSettings) {
        guard settings.verbosePluginLogging else { return }
        let sanitized = sanitizeLogMessage(message)
        pluginLogger.debug("\(sanitized, privacy: .public)")
    }

    public static func logSettingsRecovery(errorDescription: String, backupFileName: String?) {
        let safeBackup = backupFileName ?? "none"
        settingsLogger.error(
            "Failed to decode settings.json; restored defaults. backup=\(safeBackup, privacy: .public) error=\(errorDescription, privacy: .public)"
        )
    }

    public static func appVersionInfo(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> AppVersionInfo {
        let rawShort = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBuild = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shortVersion = (rawShort?.isEmpty == false) ? (rawShort ?? "dev") : "dev"
        let buildVersion = (rawBuild?.isEmpty == false) ? (rawBuild ?? shortVersion) : shortVersion
        return AppVersionInfo(shortVersion: shortVersion, buildVersion: buildVersion)
    }

    public static func macOSVersionSummary() -> String {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
            let arch = "arm64 (Apple Silicon)"
        #elseif arch(x86_64)
            let arch = "x86_64 (Intel)"
        #else
            let arch = "unknown"
        #endif
        return "macOS \(osVersion) [\(arch)]"
    }

    public static func aboutCopyableSummary(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> String {
        let version = appVersionInfo(infoDictionary: infoDictionary)
        return "Gotoo: \(version.summaryLine)\nSystem: \(macOSVersionSummary())"
    }

    public static func sanitizeLogMessage(_ raw: String) -> String {
        var result = raw
        let replacements: [(pattern: String, template: String)] = [
            (#"(?i)Bearer\s+[A-Za-z0-9._~+/=-]+"#, "Bearer [REDACTED]"),
            (#"(?i)Basic\s+[A-Za-z0-9+/=]+"#, "Basic [REDACTED]"),
            (#"(?i)\b(set-cookie|cookie)\b\s*:\s*[^\r\n]+"#, "$1: [REDACTED]"),
            (#"(?i)\b(x-api-key|api-key)\b\s*[:=]\s*[^\s,;\"'\]\}]+"#, "$1=[REDACTED]"),
            (#"(?i)\b(token|access_token|refresh_token|password|passwd|secret|api_key|apikey|authorization)\b\s*[:=]\s*[^\s,;\"'\]\}]+"#, "$1=[REDACTED]"),
            (#"([a-zA-Z][a-zA-Z0-9+.-]*://)[^\s/@]+@[^\s/]+"#, "$1[REDACTED]"),
            (#"/Users/[^\s\"',;\]\)]+"#, "<redacted-path>"),
            (#"/Volumes/[^\s\"',;\]\)]+"#, "<redacted-volume-path>"),
        ]
        for rule in replacements {
            result = result.replacingOccurrences(
                of: rule.pattern,
                with: rule.template,
                options: .regularExpression
            )
        }
        return result
    }

    public static func collectRecentLogEntries(since interval: TimeInterval = 3600, maxEntries: Int = 200) -> LogCollectionResult {
        guard maxEntries > 0 else {
            return LogCollectionResult(entries: [], note: nil)
        }
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let startDate = Date().addingTimeInterval(-max(1, interval))
            let position = store.position(date: startDate)
            let rawEntries = try store.getEntries(at: position)
            let iso = ISO8601DateFormatter()
            var formatted: [String] = []
            for entry in rawEntries {
                guard let logEntry = entry as? OSLogEntryLog else { continue }
                guard logEntry.subsystem == subsystem else { continue }
                let ts = iso.string(from: logEntry.date)
                let level = logLevelLabel(logEntry.level)
                let message = sanitizeLogMessage(logEntry.composedMessage)
                formatted.append("[\(ts)] [\(level)] [\(logEntry.category)] \(message)")
            }
            if formatted.count > maxEntries {
                formatted = Array(formatted.suffix(maxEntries))
            }
            return LogCollectionResult(entries: formatted, note: nil)
        } catch {
            return LogCollectionResult(
                entries: [],
                note: "OSLogStore unavailable: \(error.localizedDescription)"
            )
        }
    }

    public static func buildDiagnosticsBundle(
        settings: UserSettings,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        includeOSLogs: Bool = true,
        now: Date = Date(),
        protocolTranscriptLines: [String]? = nil
    ) -> DiagnosticsBundle {
        let version = appVersionInfo(infoDictionary: infoDictionary)
        let iso = ISO8601DateFormatter()
        let logResult =
            includeOSLogs
            ? collectRecentLogEntries()
            : LogCollectionResult(entries: [], note: "OSLog collection skipped")
        let transcriptLines = (protocolTranscriptLines ?? ProtocolTranscriptStore.shared.recentFormattedLines(limit: 200))
            .map { sanitizeLogMessage($0) }
        return DiagnosticsBundle(
            generatedAt: iso.string(from: now),
            appVersion: version.shortVersion,
            buildVersion: version.buildVersion,
            macOSVersion: macOSVersionSummary(),
            subsystem: subsystem,
            settingsMetadata: RedactedSettingsMetadata(from: settings),
            logCollectionNote: logResult.note,
            recentLogs: logResult.entries,
            recentProtocolTranscript: transcriptLines
        )
    }

    @discardableResult
    public static func exportDiagnosticsBundle(
        settings: UserSettings,
        to destinationURL: URL,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        includeOSLogs: Bool = true,
        now: Date = Date()
    ) throws -> URL {
        let bundle = buildDiagnosticsBundle(
            settings: settings,
            infoDictionary: infoDictionary,
            includeOSLogs: includeOSLogs,
            now: now
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(bundle)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: destinationURL, options: .atomic)
        diagnosticsLogger.info("Exported diagnostics bundle")
        return destinationURL
    }

    public static func defaultExportFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "gotoo-diagnostics-\(formatter.string(from: date)).json"
    }

    private static func logLevelLabel(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .undefined: return "undefined"
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        @unknown default: return "unknown"
        }
    }
}
