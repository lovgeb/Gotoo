import AppKit
import CryptoKit
import Darwin
import Foundation
import GotooAI
import WebKit

/// 宿主窗口向插件桥接暴露的受控能力协议。
@MainActor
public protocol PluginHostContext: AnyObject {
    func activeLocalDirectory() -> URL?
    func activeSelectedEntries() -> [FileEntry]
    func chooseFolder(defaultDirectory: URL?, title: String?) async -> URL?
    func revealFileInMiddlePane(at fileURL: URL)
    func showStatus(message: String, severity: StatusSeverity)
    func writeClipboardText(_ text: String)
    func notifyPluginReminder(
        pluginID: String,
        pluginName: String,
        title: String,
        body: String,
        revealURL: URL?,
        urgent: Bool
    ) -> PluginReminderDeliveryResult
    func pluginReminderPolicy() -> PluginReminderPolicySnapshot
    func launchTerminalCommand(
        in directory: URL,
        executablePath: String,
        displayTitle: String
    ) -> Result<String, PluginBridgeError>
}

extension PluginHostContext {
    public func launchTerminalCommand(
        in directory: URL,
        executablePath: String,
        displayTitle: String
    ) -> Result<String, PluginBridgeError> {
        .failure(
            PluginBridgeError(
                code: "host_unavailable",
                message: GotooL10n.text(
                    "plugin.agents.error.terminalHostUnavailable",
                    defaultValue: "Terminal host is unavailable in this window"
                )
            )
        )
    }
}

/// 插件上报的绑定文件脏状态快照。
public struct PluginDirtyState: Equatable, Sendable {
    public let isDirty: Bool
    public let dirtyFiles: [String]
    public let activeFilePath: String?
    public let activeFileName: String?

    public init(
        isDirty: Bool = false,
        dirtyFiles: [String] = [],
        activeFilePath: String? = nil,
        activeFileName: String? = nil
    ) {
        self.isDirty = isDirty
        self.dirtyFiles = dirtyFiles
        self.activeFilePath = activeFilePath
        self.activeFileName = activeFileName
    }
}

/// 插件桥接调用结构化错误。
public struct PluginBridgeError: Error, LocalizedError, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// `window.gotoo` 强类型权限门控桥接处理器（通道名 `gotooBridge`）。
@MainActor
public final class PluginBridgeHandler: NSObject, WKScriptMessageHandlerWithReply {
    nonisolated public static let channelName = "gotooBridge"
    nonisolated public static let maxStorageBytes = 4 * 1024 * 1024
    nonisolated public static let maxOpenFileBytes = 2 * 1024 * 1024
    nonisolated public static let maxSaveFileBytes = 10 * 1024 * 1024
    nonisolated public static let maxClipboardBytes = 2 * 1024 * 1024
    nonisolated public static let maxStatusMessageChars = 300
    nonisolated public static let allowedSaveExtensions: Set<String> = [
        "md",
        "txt",
        "csv",
        "tsv",
        "json",
        "soulver",
    ]
    nonisolated public static let preferredCompoundSaveSuffixes: [String] = [".calc.md"]

    internal struct OpenedFileEntry: Sendable {
        let canonicalURL: URL
        let fileName: String
        let directoryPath: String
        let content: String
        let readOnly: Bool
        let modifiedAt: String?
        let contentHash: String

        var payload: [String: Any] {
            [
                "path": canonicalURL.path,
                "fileName": fileName,
                "directory": directoryPath,
                "content": content,
                "readOnly": readOnly,
                "modifiedAt": modifiedAt ?? NSNull(),
                "contentHash": contentHash,
            ]
        }
    }

    private struct SaveFileRequest: Sendable {
        let pluginID: String
        let fileAssociations: [PluginFileAssociation]
        let content: String
        let validatedFileName: String
        let validatedStem: String
        let validatedExt: String
        let conflictPolicy: String
        let explicitDirectoryRaw: String?
        let hasExplicitDirectory: Bool
        let activeLocalDirectory: URL?
        let authorizedDirectories: Set<String>
        let authorizedEditableFilePaths: Set<String>
        let expectedModifiedAt: String?
        let expectedContentHash: String?
    }

    private struct SaveFileOutcome: Sendable {
        let canonicalFinalURL: URL
        let canonicalDirURL: URL
        let finalFileName: String
        let content: String
        let readOnly: Bool
        let modifiedAt: String
        let contentHash: String
        let renamedFromConflict: Bool
        let overwritten: Bool
    }

    nonisolated private static let blockedSystemDirectoryPrefixes: [String] = [
        "/system",
        "/usr",
        "/library",
        "/applications",
        "/etc",
        "/private/etc",
        "/var",
        "/private/var",
        "/bin",
        "/sbin",
        "/dev",
        "/cores",
    ]

    public let plugin: LoadedPlugin
    public weak var hostContext: (any PluginHostContext)?
    public let pluginDataDirectory: URL

    private let fileManager: FileManager
    private let kvStore: PluginKVStore
    private var currentTheme: ResolvedTheme
    private var currentSettings: UserSettings
    private var currentLocale: String
    private let reduceMotionProvider: @MainActor () -> Bool
    private var authorizedDirectories: Set<String> = []
    private var authorizedEditableFilePaths: Set<String> = []
    private var openedFilePayload: [String: Any]?
    private var openedFileCanonicalURL: URL?
    private var inFlightPackageInspections: [String: Task<PackageInspectionReport, Never>] = [:]
    private var lastPackageInspectionReport: PackageInspectionReport?
    public private(set) var dirtyState = PluginDirtyState()
    public var onDirtyStateChanged: ((PluginDirtyState) -> Void)?
    public var packagesInspectorForTesting: (@Sendable ([PackageManagerKind]) async -> PackageInspectionReport)?
    public var packagesExportSavePanelForTesting: (@MainActor (NSSavePanel) -> URL?)?
    public var localhostListerForTesting: (@Sendable () async -> [LocalhostServerItem])?
    public var localhostStopperForTesting: (@Sendable (Int32, Int?) async -> LocalhostStopResult)?
    public var localhostBrowserOpenerForTesting: (@MainActor (URL) -> Bool)?
    public var agentSetupCopierForTesting: (@Sendable (URL, URL, [String]?, Bool) -> Result<AgentSetupCopyResult, PluginBridgeError>)?
    public var agentConfigReaderForTesting: (@Sendable (URL, String) -> Result<AgentConfigReadResult, PluginBridgeError>)?
    public var agentConfigWriterForTesting: (@Sendable (URL, String, String) -> Result<AgentConfigWriteResult, PluginBridgeError>)?
    public var agentConfigUndoerForTesting: (@Sendable (URL, String) -> Result<AgentConfigUndoResult, PluginBridgeError>)?
    public var agentUsageInspectorForTesting: (@Sendable () -> AgentUsageReport)?
    public var agentLaunchOptionResolverForTesting: (@Sendable (AIAgentKind) -> AgentLaunchOption?)?
    public var agentTerminalLauncherForTesting: (@MainActor (URL, String, String) -> Result<String, PluginBridgeError>)?
    public var mcpServerSharerForTesting:
        (@Sendable (String, String, SystemIntegrationService.MCPClientKind, Bool) -> Result<MCPShareResult, PluginBridgeError>)?
    public var mcpShareUndoerForTesting: (@Sendable (String) -> Result<MCPShareUndoResult, PluginBridgeError>)?

    public var localeIdentifier: String { currentLocale }

    public init(
        plugin: LoadedPlugin,
        hostContext: (any PluginHostContext)?,
        pluginDataDirectory: URL,
        theme: ResolvedTheme? = nil,
        settings: UserSettings? = nil,
        locale: String? = nil,
        fileManager: FileManager = .default,
        reduceMotionProvider: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    ) {
        self.plugin = plugin
        self.hostContext = hostContext
        self.pluginDataDirectory = pluginDataDirectory
        self.currentTheme = theme ?? AppState.shared.resolvedTheme
        self.currentSettings = settings ?? AppState.shared.settings
        self.currentLocale = GotooL10n.normalizeLocaleIdentifier(locale ?? GotooL10n.currentLocaleIdentifier)
        self.fileManager = fileManager
        self.kvStore = PluginKVStoreRegistry.shared.store(for: pluginDataDirectory, pluginID: plugin.id)
        self.reduceMotionProvider = reduceMotionProvider
        super.init()
    }

    public func updateTheme(_ theme: ResolvedTheme, settings: UserSettings) {
        currentTheme = theme
        currentSettings = settings
    }

    public func updateLocale(_ locale: String) {
        currentLocale = GotooL10n.normalizeLocaleIdentifier(locale)
    }

    public func updatePluginSystemSettings(_ pluginSettings: PluginSystemSettings) {
        currentSettings.pluginSystem = pluginSettings
    }

    public func hasEffectivePermission(_ permission: PluginPermission) -> Bool {
        currentSettings.pluginSystem.isPermissionEffective(permission, for: plugin)
    }

    /// 登记宿主推送打开的单个安全文件并授予本次会话原地覆写资格（仅限该 canonical 路径）。
    public func registerHostOpenedFile(canonicalURL: URL, payload: [String: Any]) {
        guard hasEffectivePermission(.workspaceReadMetadata) else {
            return
        }
        let canonical = PrivacyGuard.canonicalFileURL(canonicalURL) ?? canonicalURL.standardizedFileURL
        guard !Self.isBlockedSystemDirectory(canonical), !PrivacyGuard.isSensitive(url: canonical) else {
            return
        }
        authorizedEditableFilePaths.insert(canonical.path)
        openedFileCanonicalURL = canonical
        openedFilePayload = payload
    }

    /// 返回当前由宿主推送或本插件最近保存/更新的文件载荷。
    public func currentOpenedFilePayload() -> [String: Any]? {
        guard hasEffectivePermission(.workspaceReadMetadata) else {
            return nil
        }
        return openedFilePayload
    }

    internal var currentOpenedFileCanonicalURL: URL? {
        openedFileCanonicalURL
    }

    internal func kvDiskReadCountForTesting() async -> Int {
        await kvStore.diskReadCountForTesting
    }

    /// 重新从磁盘刷新当前已打开文件载荷（用于外部变更重载或 WebContent 崩溃恢复）。
    @discardableResult
    public func refreshOpenedFilePayloadFromDisk() -> [String: Any]? {
        guard hasEffectivePermission(.workspaceReadMetadata) else {
            return nil
        }
        guard let canonicalURL = openedFileCanonicalURL else {
            return openedFilePayload
        }
        if let entry = Self.makeOpenedFileEntry(for: canonicalURL, fileManager: fileManager) {
            openedFileCanonicalURL = entry.canonicalURL
            openedFilePayload = entry.payload
            return entry.payload
        }
        return openedFilePayload
    }

    /// 异步从后台线程刷新当前已打开文件载荷，避免阻塞 `@MainActor`。
    @discardableResult
    public func refreshOpenedFilePayloadFromDiskAsync() async -> [String: Any]? {
        guard hasEffectivePermission(.workspaceReadMetadata) else {
            return nil
        }
        guard let canonicalURL = openedFileCanonicalURL else {
            return openedFilePayload
        }
        if let entry = await Self.makeOpenedFileEntryAsync(for: canonicalURL) {
            guard hasEffectivePermission(.workspaceReadMetadata) else {
                return nil
            }
            guard openedFileCanonicalURL == canonicalURL else {
                return openedFilePayload
            }
            openedFileCanonicalURL = entry.canonicalURL
            openedFilePayload = entry.payload
            return entry.payload
        }
        return openedFilePayload
    }

    /// 供宿主或单元测试显式同步插件脏状态。
    public func updateDirtyState(_ nextState: PluginDirtyState) {
        guard dirtyState != nextState else { return }
        dirtyState = nextState
        onDirtyStateChanged?(nextState)
    }

    nonisolated public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 主题快照与 CSS 变量

    public func currentThemePayload() -> [String: Any] {
        let reduceMotion = reduceMotionProvider() || currentSettings.motionSpeed == .off
        return Self.makeThemePayload(
            theme: currentTheme,
            settings: currentSettings,
            reduceMotion: reduceMotion
        )
    }

    public static func makeThemePayload(
        theme: ResolvedTheme,
        settings: UserSettings,
        reduceMotion: Bool
    ) -> [String: Any] {
        let accentHex = cssHexString(from: theme.accent, appearance: theme.appearance)
        let surfaceHex = cssHexString(from: theme.surfaceBackground, appearance: theme.appearance)
        let surfaceRaisedHex = cssHexString(from: theme.surfaceRaised, appearance: theme.appearance)
        let canvasHex = cssHexString(from: theme.canvasBackground, appearance: theme.appearance)
        let inkPrimaryHex = cssHexString(from: theme.inkPrimary, appearance: theme.appearance)
        let inkSecondaryHex = cssHexString(from: theme.inkSecondary, appearance: theme.appearance)
        let inkTertiaryHex = cssHexString(from: theme.inkTertiary, appearance: theme.appearance)
        let borderHex = cssHexString(from: theme.hairline, appearance: theme.appearance)
        let dangerHex = cssHexString(from: theme.danger, appearance: theme.appearance)
        let successHex = cssHexString(from: theme.success, appearance: theme.appearance)
        let controlBorderAccessibleHex = cssHexString(
            from: accessibleControlBorderColor(for: theme),
            appearance: theme.appearance
        )
        let accentChip = resolvedChipTokenPair(for: .accent, theme: theme)
        let dangerChip = resolvedChipTokenPair(for: .danger, theme: theme)
        let warningChip = resolvedChipTokenPair(for: .warning, theme: theme)
        let successChip = resolvedChipTokenPair(for: .success, theme: theme)

        let colors: [String: String] = [
            "windowBackground": cssHexString(from: theme.windowBackground, appearance: theme.appearance),
            "canvas": canvasHex,
            "surface": surfaceHex,
            "surfaceRaised": surfaceRaisedHex,
            "inputBackground": cssHexString(from: theme.inputBackground, appearance: theme.appearance),
            "hairline": borderHex,
            "border": borderHex,
            "strokeStrong": cssHexString(from: theme.strokeStrong, appearance: theme.appearance),
            "paneBorderOuter": cssHexString(from: theme.paneBorderOuter, appearance: theme.appearance),
            "paneInnerRim": cssHexString(from: theme.paneInnerRim, appearance: theme.appearance),
            "inkPrimary": inkPrimaryHex,
            "inkSecondary": inkSecondaryHex,
            "inkTertiary": inkTertiaryHex,
            "accent": accentHex,
            "accentSoft": cssHexString(from: theme.accentSoft, appearance: theme.appearance),
            "accentForeground": cssHexString(from: theme.accentForeground, appearance: theme.appearance),
            "controlBg": cssHexString(from: theme.controlBg, appearance: theme.appearance),
            "controlHover": cssHexString(from: theme.controlHover, appearance: theme.appearance),
            "controlPressed": cssHexString(from: theme.controlPressed, appearance: theme.appearance),
            "controlBorder": cssHexString(from: theme.controlBorder, appearance: theme.appearance),
            "controlBorderAccessible": controlBorderAccessibleHex,
            "rowHover": cssHexString(from: theme.rowHover, appearance: theme.appearance),
            "rowSelected": cssHexString(from: theme.rowSelected, appearance: theme.appearance),
            "danger": dangerHex,
            "dangerForeground": cssHexString(from: theme.dangerForeground, appearance: theme.appearance),
            "success": successHex,
            "warning": cssHexString(from: theme.warning, appearance: theme.appearance),
            "searchHit": cssHexString(from: theme.searchHit, appearance: theme.appearance),
            "chipAccentFg": accentChip.foreground,
            "chipAccentBg": accentChip.background,
            "chipDangerFg": dangerChip.foreground,
            "chipDangerBg": dangerChip.background,
            "chipWarningFg": warningChip.foreground,
            "chipWarningBg": warningChip.background,
            "chipSuccessFg": successChip.foreground,
            "chipSuccessBg": successChip.background,
        ]

        let uiFontFamily = buildCSSFontStack(
            preferred: settings.uiFontFamily,
            fallback: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'PingFang SC', sans-serif"
        )
        let monoFontFamily = buildCSSFontStack(
            preferred: settings.terminalFontFamily,
            fallback: "'SF Mono', ui-monospace, Menlo, Monaco, monospace"
        )

        return [
            "preset": theme.preset.rawValue,
            "isDark": theme.isDark,
            "isIncreasedContrast": theme.isIncreasedContrast,
            "differentiateWithoutColor": theme.differentiateWithoutColor,
            "textScale": UserSettings.clampTextScale(settings.textScale),
            "motionSpeed": settings.motionSpeed.rawValue,
            "reduceMotion": reduceMotion,
            "uiFontFamily": uiFontFamily,
            "monoFontFamily": monoFontFamily,
            "accentHex": accentHex,
            "surfaceHex": surfaceHex,
            "surfaceRaisedHex": surfaceRaisedHex,
            "canvasHex": canvasHex,
            "inkPrimaryHex": inkPrimaryHex,
            "inkSecondaryHex": inkSecondaryHex,
            "inkTertiaryHex": inkTertiaryHex,
            "borderHex": borderHex,
            "dangerHex": dangerHex,
            "successHex": successHex,
            "colors": colors,
        ]
    }

    private static func accessibleControlBorderColor(for theme: ResolvedTheme) -> NSColor {
        if theme.isDark {
            return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: theme.isIncreasedContrast ? 0.56 : 0.42)
        }
        return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: theme.isIncreasedContrast ? 0.48 : 0.44)
    }

    private static func quantizedSRGBColor(_ color: NSColor, appearance: NSAppearance? = nil) -> NSColor {
        var resolved: NSColor?
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB)
            }
        } else {
            resolved = color.usingColorSpace(.sRGB)
        }
        let srgb = resolved ?? color.usingColorSpace(.sRGB) ?? color
        let r = round(max(0, min(1, srgb.redComponent)) * 255.0) / 255.0
        let g = round(max(0, min(1, srgb.greenComponent)) * 255.0) / 255.0
        let b = round(max(0, min(1, srgb.blueComponent)) * 255.0) / 255.0
        let a = round(max(0, min(1, srgb.alphaComponent)) * 255.0) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func resolvedChipTokenPair(
        for tone: SemanticChipTone,
        theme: ResolvedTheme
    ) -> (foreground: String, background: String) {
        let raisedChip = theme.chipColors(for: tone, on: .surfaceRaised)
        let surfaceChip = theme.chipColors(for: tone, on: .surfaceBackground)
        let background = raisedChip.background
        let quantizedBg = quantizedSRGBColor(background, appearance: theme.appearance)
        let surfaces = [theme.surfaceRaised, theme.surfaceBackground, theme.canvasBackground]
        let minimumRatio: Double = theme.isIncreasedContrast ? 7.0 : 4.5

        func worstCaseContrast(for candidate: NSColor) -> Double {
            let quantizedFg = quantizedSRGBColor(candidate, appearance: theme.appearance)
            let ratios = surfaces.map { surface in
                let effectiveSurface = quantizedBg.composited(over: surface)
                return quantizedFg.wcagContrastRatio(over: effectiveSurface)
            }
            return ratios.min() ?? 0
        }

        var foreground =
            worstCaseContrast(for: raisedChip.foreground) >= worstCaseContrast(for: surfaceChip.foreground)
            ? raisedChip.foreground
            : surfaceChip.foreground

        if worstCaseContrast(for: foreground) < minimumRatio {
            let extremeTarget =
                theme.isDark
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            let worstSurface =
                surfaces.min { lhs, rhs in
                    foreground.wcagContrastRatio(over: quantizedBg.composited(over: lhs))
                        < foreground.wcagContrastRatio(over: quantizedBg.composited(over: rhs))
                } ?? theme.surfaceRaised
            let effectiveWorst = quantizedBg.composited(over: worstSurface)
            foreground = foreground.blendedToEnsureContrast(
                over: effectiveWorst,
                minimumRatio: minimumRatio + 0.1,
                target: extremeTarget
            )
        }

        return (
            foreground: cssHexString(from: foreground, appearance: theme.appearance),
            background: cssHexString(from: background, appearance: theme.appearance)
        )
    }

    public static func cssHexString(from color: NSColor, appearance: NSAppearance? = nil) -> String {
        var resolved: NSColor?
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                resolved = color.usingColorSpace(.sRGB)
            }
        } else {
            resolved = color.usingColorSpace(.sRGB)
        }
        let srgb = resolved ?? color.usingColorSpace(.sRGB) ?? color
        let r = Int(round(max(0, min(1, srgb.redComponent)) * 255.0))
        let g = Int(round(max(0, min(1, srgb.greenComponent)) * 255.0))
        let b = Int(round(max(0, min(1, srgb.blueComponent)) * 255.0))
        let a = Int(round(max(0, min(1, srgb.alphaComponent)) * 255.0))
        if a >= 255 {
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        return String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }

    private static func buildCSSFontStack(preferred: String, fallback: String) -> String {
        let cleaned =
            preferred
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: ";", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        guard !cleaned.isEmpty else { return fallback }
        return "\"\(cleaned)\", \(fallback)"
    }

    public static let accessibilityBaseStyleID = "gotoo-plugin-a11y-base"

    public static let accessibilityBaseCSS = """
        :root {
          --gotoo-target-min: 24px;
          --gotoo-control-min-height: max(24px, calc(26px * var(--gotoo-text-scale, 1)));
          --gotoo-font-size-xs: calc(10px * var(--gotoo-text-scale, 1));
          --gotoo-font-size-sm: calc(11px * var(--gotoo-text-scale, 1));
          --gotoo-font-size-md: calc(12px * var(--gotoo-text-scale, 1));
        }
        :where(button, [role="button"], [role="menuitem"], [role="menuitemcheckbox"], [role="menuitemradio"]) {
          min-width: var(--gotoo-target-min);
          min-height: var(--gotoo-target-min);
        }
        :where(:root[data-gotoo-reduce-motion="true"] *, :root[data-gotoo-reduce-motion="true"] *::before, :root[data-gotoo-reduce-motion="true"] *::after) {
          animation-duration: 0.01ms !important;
          animation-iteration-count: 1 !important;
          transition-duration: 0.01ms !important;
          transition: none !important;
          animation: none !important;
          scroll-behavior: auto !important;
        }
        @media (prefers-reduced-motion: reduce) {
          :where(*, *::before, *::after) {
            animation-duration: 0.01ms !important;
            animation-iteration-count: 1 !important;
            transition-duration: 0.01ms !important;
            transition: none !important;
            animation: none !important;
            scroll-behavior: auto !important;
          }
        }
        """

    /// 构造注入 `.atDocumentStart` 的冻结 `window.gotoo` Bridge 与初始 `--gotoo-*` CSS 变量脚本。
    public func makeBootstrapScriptSource() -> String {
        let pluginIDLiteral = Self.jsonLiteral(plugin.id)
        let versionLiteral = Self.jsonLiteral(plugin.manifest.version)
        let channelLiteral = Self.jsonLiteral(Self.channelName)
        let initialLocaleLiteral = Self.jsonLiteral(currentLocale)
        let a11yStyleIDLiteral = Self.jsonLiteral(Self.accessibilityBaseStyleID)
        let a11yBaseCSSLiteral = Self.jsonLiteral(Self.accessibilityBaseCSS)
        let initialThemeLiteral: String
        if hasEffectivePermission(.themeRead) {
            initialThemeLiteral = Self.jsonObjectLiteral(currentThemePayload()) ?? "null"
        } else {
            initialThemeLiteral = "null"
        }
        let hasThemePermission = hasEffectivePermission(.themeRead) ? "true" : "false"
        let hasWorkspaceMetaPermission = hasEffectivePermission(.workspaceReadMetadata) ? "true" : "false"

        return """
            (function() {
              if (window.gotoo) { return; }
              const CHANNEL = \(channelLiteral);
              const CAN_READ_THEME = \(hasThemePermission);
              const CAN_READ_WORKSPACE = \(hasWorkspaceMetaPermission);
              const A11Y_STYLE_ID = \(a11yStyleIDLiteral);
              const A11Y_BASE_CSS = \(a11yBaseCSSLiteral);
              const themeListeners = new Set();
              const localeListeners = new Set();
              const selectionListeners = new Set();
              const openFileListeners = new Set();
              let lifecycleHandlers = { flushDirty: null, saveDirty: null, discardDirty: null };
              let currentLocale = \(initialLocaleLiteral);
              let lastOpenedFile = null;

              function ensureAccessibilityBaseStylesheet() {
                if (!document || typeof document.createElement !== "function") { return; }
                let styleEl = typeof document.getElementById === "function" ? document.getElementById(A11Y_STYLE_ID) : null;
                if (!styleEl) {
                  styleEl = document.createElement("style");
                  styleEl.id = A11Y_STYLE_ID;
                  styleEl.textContent = A11Y_BASE_CSS;
                }
                const target = document.head || document.documentElement;
                if (!target) { return; }
                if (document.head && styleEl.parentNode !== document.head) {
                  document.head.insertBefore(styleEl, document.head.firstChild);
                } else if (!styleEl.parentNode) {
                  target.appendChild(styleEl);
                }
              }

              function normalizeLocale(raw) {
                if (typeof raw !== "string") { return "en"; }
                const cleaned = raw.trim().replace(/_/g, "-").toLowerCase();
                if (!cleaned) { return "en"; }
                return (cleaned === "zh" || cleaned.startsWith("zh-")) ? "zh-Hans" : "en";
              }

              function applyLocaleDOM(locale) {
                const resolved = normalizeLocale(locale);
                currentLocale = resolved;
                const root = document.documentElement;
                if (root) {
                  root.lang = resolved;
                  if (root.dataset) {
                    root.dataset.gotooLocale = resolved;
                  }
                }
              }

              ensureAccessibilityBaseStylesheet();
              applyLocaleDOM(currentLocale);
              if (document && typeof document.addEventListener === "function") {
                document.addEventListener("DOMContentLoaded", function() {
                  ensureAccessibilityBaseStylesheet();
                  applyLocaleDOM(currentLocale);
                }, { once: true });
              }

              function applyThemeCSS(theme) {
                if (!theme || typeof theme !== "object") { return; }
                const root = document.documentElement;
                if (!root) { return; }
                const style = root.style;
                const colors = theme.colors || {};
                const vars = {
                  "--gotoo-preset": theme.preset || "",
                  "--gotoo-canvas": theme.canvasHex || colors.canvas || "",
                  "--gotoo-surface": theme.surfaceHex || colors.surface || "",
                  "--gotoo-surface-raised": theme.surfaceRaisedHex || colors.surfaceRaised || "",
                  "--gotoo-input-bg": colors.inputBackground || theme.surfaceRaisedHex || "",
                  "--gotoo-window-bg": colors.windowBackground || theme.surfaceHex || "",
                  "--gotoo-ink-primary": theme.inkPrimaryHex || colors.inkPrimary || "",
                  "--gotoo-ink-secondary": theme.inkSecondaryHex || colors.inkSecondary || "",
                  "--gotoo-ink-tertiary": theme.inkTertiaryHex || colors.inkTertiary || "",
                  "--gotoo-accent": theme.accentHex || colors.accent || "",
                  "--gotoo-accent-soft": colors.accentSoft || "",
                  "--gotoo-accent-foreground": colors.accentForeground || "",
                  "--gotoo-border": theme.borderHex || colors.border || "",
                  "--gotoo-hairline": theme.borderHex || colors.hairline || "",
                  "--gotoo-stroke-strong": colors.strokeStrong || "",
                  "--gotoo-control-bg": colors.controlBg || "",
                  "--gotoo-control-hover": colors.controlHover || "",
                  "--gotoo-control-pressed": colors.controlPressed || "",
                  "--gotoo-control-border": colors.controlBorder || "",
                  "--gotoo-control-border-accessible": colors.controlBorderAccessible || "",
                  "--gotoo-row-hover": colors.rowHover || "",
                  "--gotoo-row-selected": colors.rowSelected || "",
                  "--gotoo-danger": theme.dangerHex || colors.danger || "",
                  "--gotoo-danger-foreground": colors.dangerForeground || "",
                  "--gotoo-success": theme.successHex || colors.success || "",
                  "--gotoo-warning": colors.warning || "",
                  "--gotoo-chip-accent-fg": colors.chipAccentFg || "",
                  "--gotoo-chip-accent-bg": colors.chipAccentBg || "",
                  "--gotoo-chip-danger-fg": colors.chipDangerFg || "",
                  "--gotoo-chip-danger-bg": colors.chipDangerBg || "",
                  "--gotoo-chip-warning-fg": colors.chipWarningFg || "",
                  "--gotoo-chip-warning-bg": colors.chipWarningBg || "",
                  "--gotoo-chip-success-fg": colors.chipSuccessFg || "",
                  "--gotoo-chip-success-bg": colors.chipSuccessBg || "",
                  "--gotoo-font-ui": theme.uiFontFamily || "",
                  "--gotoo-font-mono": theme.monoFontFamily || "",
                  "--gotoo-text-scale": String(theme.textScale || 1)
                };
                for (const key in vars) {
                  if (Object.prototype.hasOwnProperty.call(vars, key) && vars[key] !== "") {
                    style.setProperty(key, vars[key]);
                  }
                }
                style.colorScheme = theme.isDark ? "dark" : "light";
                if (root.dataset) {
                  root.dataset.gotooTheme = theme.isDark ? "dark" : "light";
                  root.dataset.gotooPreset = theme.preset || "";
                  root.dataset.gotooContrast = theme.isIncreasedContrast ? "high" : "normal";
                  root.dataset.gotooReduceMotion = theme.reduceMotion ? "true" : "false";
                }
              }

              function invoke(method, params) {
                const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[CHANNEL];
                if (!handler || typeof handler.postMessage !== "function") {
                  return Promise.reject(new Error("Gotoo bridge unavailable"));
                }
                return handler.postMessage({ method: method, params: params || {} });
              }

              const initialTheme = \(initialThemeLiteral);
              if (initialTheme) {
                applyThemeCSS(initialTheme);
              }

              const hostDispatch = Object.freeze({
                theme: function(payload) {
                  if (!CAN_READ_THEME) { return; }
                  applyThemeCSS(payload);
                  themeListeners.forEach(function(cb) {
                    try { cb(payload); } catch (_) {}
                  });
                },
                locale: function(nextLocale) {
                  if (typeof nextLocale !== "string" || !nextLocale.trim()) { return; }
                  applyLocaleDOM(nextLocale);
                  localeListeners.forEach(function(cb) {
                    try { cb(currentLocale); } catch (_) {}
                  });
                  try {
                    window.dispatchEvent(new CustomEvent("gotoo-locale", { detail: { locale: currentLocale } }));
                  } catch (_) {}
                },
                selection: function(payload) {
                  if (!CAN_READ_WORKSPACE) { return; }
                  selectionListeners.forEach(function(cb) {
                    try { cb(payload); } catch (_) {}
                  });
                },
                openFile: function(payload) {
                  if (!CAN_READ_WORKSPACE) { return; }
                  lastOpenedFile = (payload && typeof payload === "object") ? payload : null;
                  if (lastOpenedFile === null) { return; }
                  openFileListeners.forEach(function(cb) {
                    try { cb(lastOpenedFile); } catch (_) {}
                  });
                },
                visibility: function(visible) {
                  try {
                    window.dispatchEvent(new CustomEvent("gotoo-visibility", { detail: { visible: Boolean(visible) } }));
                  } catch (_) {}
                },
                shortcut: function(detail) {
                  try {
                    window.dispatchEvent(new CustomEvent("gotoo-shortcut", { detail: detail, cancelable: true }));
                  } catch (_) {}
                },
                flushDirty: function() {
                  if (typeof lifecycleHandlers.flushDirty === "function") {
                    try {
                      return Promise.resolve(lifecycleHandlers.flushDirty());
                    } catch (err) {
                      return Promise.reject(err);
                    }
                  }
                  return Promise.resolve({ ok: true });
                },
                saveDirty: function() {
                  if (typeof lifecycleHandlers.saveDirty === "function") {
                    try {
                      return Promise.resolve(lifecycleHandlers.saveDirty());
                    } catch (err) {
                      return Promise.reject(err);
                    }
                  }
                  return Promise.resolve({ saved: true, conflict: false });
                },
                discardDirty: function() {
                  if (typeof lifecycleHandlers.discardDirty === "function") {
                    try {
                      return Promise.resolve(lifecycleHandlers.discardDirty());
                    } catch (err) {
                      return Promise.reject(err);
                    }
                  }
                  return Promise.resolve({ ok: true });
                }
              });

              Object.defineProperty(window, "__gotooHostDispatch", {
                value: hostDispatch,
                enumerable: false,
                writable: false,
                configurable: false
              });

              const api = Object.freeze({
                pluginId: \(pluginIDLiteral),
                version: \(versionLiteral),
                get locale() {
                  return currentLocale;
                },
                i18n: Object.freeze({
                  getLocale: function() {
                    return currentLocale;
                  },
                  onChange: function(cb) {
                    if (typeof cb !== "function") {
                      return function() {};
                    }
                    localeListeners.add(cb);
                    return function() { localeListeners.delete(cb); };
                  }
                }),
                theme: Object.freeze({
                  getCurrent: function() {
                    return invoke("theme.getCurrent", {}).then(function(theme) {
                      if (theme) { applyThemeCSS(theme); }
                      return theme;
                    });
                  },
                  onChange: function(cb) {
                    if (!CAN_READ_THEME || typeof cb !== "function") {
                      return function() {};
                    }
                    themeListeners.add(cb);
                    return function() { themeListeners.delete(cb); };
                  }
                }),
                storage: Object.freeze({
                  get: function(key) {
                    return invoke("storage.get", { key: key }).then(function(res) {
                      if (res && Object.prototype.hasOwnProperty.call(res, "value")) {
                        return res.value;
                      }
                      return null;
                    });
                  },
                  set: function(key, value) {
                    return invoke("storage.set", { key: key, value: value === undefined ? null : value });
                  },
                  remove: function(key) {
                    return invoke("storage.remove", { key: key });
                  }
                }),
                workspace: Object.freeze({
                  getActiveDirectory: function() {
                    return invoke("workspace.getActiveDirectory", {});
                  },
                  getActiveSelection: function() {
                    return invoke("workspace.getActiveSelection", {});
                  },
                  onSelectionChange: function(cb) {
                    if (!CAN_READ_WORKSPACE || typeof cb !== "function") {
                      return function() {};
                    }
                    selectionListeners.add(cb);
                    return function() { selectionListeners.delete(cb); };
                  },
                  getOpenedFile: function(options) {
                    const normalized = (options && typeof options === "object") ? options : {};
                    return invoke("workspace.getOpenedFile", normalized).then(function(res) {
                      if (res && Object.prototype.hasOwnProperty.call(res, "file")) {
                        return res.file;
                      }
                      return (res && typeof res.path === "string") ? res : null;
                    });
                  },
                  setDirtyState: function(state) {
                    const normalized = (state && typeof state === "object") ? state : { isDirty: Boolean(state) };
                    return invoke("workspace.setDirtyState", normalized);
                  },
                  registerLifecycleHandlers: function(handlers) {
                    if (!handlers || typeof handlers !== "object") { return; }
                    lifecycleHandlers = {
                      flushDirty: typeof handlers.flushDirty === "function" ? handlers.flushDirty : lifecycleHandlers.flushDirty,
                      saveDirty: typeof handlers.saveDirty === "function" ? handlers.saveDirty : lifecycleHandlers.saveDirty,
                      discardDirty: typeof handlers.discardDirty === "function" ? handlers.discardDirty : lifecycleHandlers.discardDirty
                    };
                  },
                  onOpenFile: function(cb) {
                    if (!CAN_READ_WORKSPACE || typeof cb !== "function") {
                      return function() {};
                    }
                    openFileListeners.add(cb);
                    if (lastOpenedFile !== null) {
                      const snapshot = lastOpenedFile;
                      Promise.resolve().then(function() {
                        if (openFileListeners.has(cb) && lastOpenedFile === snapshot) {
                          try { cb(snapshot); } catch (_) {}
                        }
                      });
                    }
                    return function() { openFileListeners.delete(cb); };
                  },
                  chooseFolder: function(options) {
                    const normalized = typeof options === "string" ? { defaultPath: options } : (options || {});
                    return invoke("workspace.chooseFolder", normalized);
                  },
                  saveFile: function(options) {
                    return invoke("workspace.saveFile", options || {});
                  },
                  revealInGotoo: function(pathOrOptions) {
                    const normalized = typeof pathOrOptions === "string" ? { path: pathOrOptions } : (pathOrOptions || {});
                    return invoke("workspace.revealInGotoo", normalized);
                  }
                }),
                clipboard: Object.freeze({
                  writeText: function(text) {
                    return invoke("clipboard.writeText", { text: String(text === undefined || text === null ? "" : text) });
                  }
                }),
                ui: Object.freeze({
                  showStatus: function(messageOrOptions, severity) {
                    if (messageOrOptions && typeof messageOrOptions === "object") {
                      return invoke("ui.showStatus", messageOrOptions);
                    }
                    const payload = { message: String(messageOrOptions === undefined || messageOrOptions === null ? "" : messageOrOptions) };
                    if (severity !== undefined) {
                      payload.severity = String(severity);
                    }
                    return invoke("ui.showStatus", payload);
                  }
                }),
                reminders: Object.freeze({
                  getPolicy: function() {
                    return invoke("reminders.getPolicy", {});
                  },
                  notify: function(options) {
                    return invoke("reminders.notify", options || {});
                  }
                }),
                packages: Object.freeze({
                  inspect: function(options) {
                    return invoke("packages.inspect", options || {});
                  },
                  exportList: function(options) {
                    return invoke("packages.exportList", options || {});
                  }
                }),
                localhost: Object.freeze({
                  list: function(options) {
                    return invoke("localhost.list", options || {});
                  },
                  stop: function(options) {
                    return invoke("localhost.stop", options || {});
                  },
                  openBrowser: function(options) {
                    const normalized = typeof options === "string" ? { url: options } : (options || {});
                    return invoke("localhost.openBrowser", normalized);
                  }
                }),
                agents: Object.freeze({
                  inspect: function(options) {
                    return invoke("agents.inspect", options || {});
                  },
                  usage: function(options) {
                    return invoke("agents.usage", options || {});
                  },
                  copySetup: function(options) {
                    return invoke("agents.copySetup", options || {});
                  },
                  readConfig: function(options) {
                    const normalized = typeof options === "string" ? { relativePath: options } : (options || {});
                    return invoke("agents.readConfig", normalized);
                  },
                  writeConfig: function(options) {
                    return invoke("agents.writeConfig", options || {});
                  },
                  undoConfigWrite: function(options) {
                    const normalized = typeof options === "string" ? { writeId: options } : (options || {});
                    return invoke("agents.undoConfigWrite", normalized);
                  },
                  launch: function(options) {
                    return invoke("agents.launch", options || {});
                  },
                  shareMCP: function(options) {
                    return invoke("agents.shareMCP", options || {});
                  },
                  undoMCPShare: function(options) {
                    return invoke("agents.undoMCPShare", options || {});
                  }
                })
              });

              Object.defineProperty(window, "gotoo", {
                value: api,
                enumerable: true,
                writable: false,
                configurable: false
              });
            })();
            """
    }

    public static func jsonLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
            let text = String(data: data, encoding: .utf8),
            text.count >= 2
        else {
            return "\"\""
        }
        return String(text.dropFirst().dropLast())
    }

    public static func jsonObjectLiteral(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
            let text = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return text
    }

    // MARK: - 选区序列化（经 PrivacyGuard 敏感路径过滤）

    public static func makeDirectoryPayload(for directoryURL: URL?, fileManager: FileManager = .default) -> [String: Any]? {
        guard let directoryURL, directoryURL.isFileURL else { return nil }
        guard let canonical = PrivacyGuard.canonicalFileURL(directoryURL) else { return nil }
        guard !PrivacyGuard.isSensitive(url: canonical) else { return nil }
        let isWritable = fileManager.isWritableFile(atPath: canonical.path)
        return [
            "path": canonical.path,
            "name": canonical.lastPathComponent,
            "isWritable": isWritable,
        ]
    }

    public static func makeSelectionPayload(
        activeDirectory: URL?,
        selectedEntries: [FileEntry],
        fileManager: FileManager = .default
    ) -> [String: Any] {
        let dirPayload: Any = makeDirectoryPayload(for: activeDirectory, fileManager: fileManager) ?? NSNull()
        var filteredFiles: [[String: Any]] = []
        for entry in selectedEntries {
            if entry.url.isFileURL {
                guard let canonical = PrivacyGuard.canonicalFileURL(entry.url),
                    !PrivacyGuard.isSensitive(url: entry.url),
                    !PrivacyGuard.isSensitive(url: canonical)
                else {
                    continue
                }
                filteredFiles.append([
                    "name": entry.name,
                    "path": canonical.path,
                    "isDirectory": entry.isDirectory,
                    "kind": entry.localizedKind,
                ])
            } else {
                filteredFiles.append([
                    "name": entry.name,
                    "path": entry.url.absoluteString,
                    "isDirectory": entry.isDirectory,
                    "kind": entry.localizedKind,
                ])
            }
        }
        return [
            "activeDirectory": dirPayload,
            "selectedFiles": filteredFiles,
        ]
    }

    // MARK: - 受控文件读取载荷（仅限宿主推送关联文件）

    nonisolated internal static func loadOpenedFileEntry(
        for fileURL: URL,
        fileManager: FileManager = FileManager()
    ) -> OpenedFileEntry? {
        guard fileURL.isFileURL else { return nil }
        guard let canonicalURL = PrivacyGuard.canonicalFileURL(fileURL) else { return nil }
        guard !PrivacyGuard.isSensitive(url: fileURL), !PrivacyGuard.isSensitive(url: canonicalURL) else { return nil }
        guard !isBlockedSystemDirectory(fileURL), !isBlockedSystemDirectory(canonicalURL) else { return nil }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: canonicalURL.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        guard let attrs = try? fileManager.attributesOfItem(atPath: canonicalURL.path) else {
            return nil
        }
        if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
            return nil
        }
        if let fileSize = attrs[.size] as? NSNumber, fileSize.int64Value > Int64(maxOpenFileBytes) {
            return nil
        }
        guard let data = try? Data(contentsOf: canonicalURL), data.count <= maxOpenFileBytes else {
            return nil
        }
        guard let content = String(data: data, encoding: .utf8) else {
            return nil
        }

        let parentURL = canonicalURL.deletingLastPathComponent()
        let canonicalParent = PrivacyGuard.canonicalFileURL(parentURL) ?? parentURL
        guard !isBlockedSystemDirectory(canonicalParent) else { return nil }

        let readOnly = !fileManager.isWritableFile(atPath: canonicalURL.path)
        let contentHash = sha256Hex(of: data)
        let modifiedAt: String?
        if let modDate = attrs[.modificationDate] as? Date {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            modifiedAt = formatter.string(from: modDate)
        } else {
            modifiedAt = nil
        }

        return OpenedFileEntry(
            canonicalURL: canonicalURL,
            fileName: canonicalURL.lastPathComponent,
            directoryPath: canonicalParent.path,
            content: content,
            readOnly: readOnly,
            modifiedAt: modifiedAt,
            contentHash: contentHash
        )
    }

    internal static func makeOpenedFileEntry(
        for fileURL: URL,
        fileManager: FileManager = .default
    ) -> OpenedFileEntry? {
        loadOpenedFileEntry(for: fileURL, fileManager: fileManager)
    }

    internal static func makeOpenedFileEntryAsync(for fileURL: URL) async -> OpenedFileEntry? {
        guard !Task.isCancelled else { return nil }
        let entry = await BlockingIOExecutor.run(qos: .userInitiated) {
            Self.loadOpenedFileEntry(for: fileURL, fileManager: FileManager())
        }
        guard !Task.isCancelled else { return nil }
        return entry
    }

    public static func makeOpenedFilePayload(
        for fileURL: URL,
        fileManager: FileManager = .default
    ) -> [String: Any]? {
        makeOpenedFileEntry(for: fileURL, fileManager: fileManager)?.payload
    }

    // MARK: - 文件名与目录安全护栏

    /// 规范化 macOS APFS Data 卷前缀 `/System/Volumes/Data/...`，避免前缀绕过或误伤用户目录。
    nonisolated public static func normalizedSystemBoundaryPath(for path: String) -> String {
        let lower = path.lowercased()
        let dataPrefix = "/system/volumes/data"
        if lower == dataPrefix {
            return "/"
        }
        if lower.hasPrefix(dataPrefix + "/") {
            return String(path.dropFirst(dataPrefix.count))
        }
        return path
    }

    /// 拒绝写入系统敏感目录（`/System`、`/usr`、`/Library`、`/Applications`、`/etc`、`/private/var` 等）及 `PrivacyGuard` 敏感路径。
    nonisolated public static func isBlockedSystemDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return true }
        guard let canonical = PrivacyGuard.canonicalFileURL(url) else { return true }
        if PrivacyGuard.isSensitive(url: url) || PrivacyGuard.isSensitive(url: canonical) {
            return true
        }

        let candidatePaths = [
            normalizedSystemBoundaryPath(for: url.standardizedFileURL.path),
            normalizedSystemBoundaryPath(for: canonical.path),
        ]

        for candidate in candidatePaths {
            let trimmed = candidate.hasSuffix("/") && candidate.count > 1 ? String(candidate.dropLast()) : candidate
            let lower = trimmed.lowercased()
            if lower.isEmpty || lower == "/" {
                return true
            }
            for blocked in blockedSystemDirectoryPrefixes {
                if lower == blocked || lower.hasPrefix(blocked + "/") {
                    return true
                }
            }
        }
        return false
    }

    /// 严格校验单文件名：拒绝路径分隔符、`..`、NUL、控制字符、隐藏点文件与非白名单扩展名。
    nonisolated public static func validateSafeFileName(_ rawName: String) -> Result<(fileName: String, stem: String, ext: String), PluginBridgeError> {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.emptyFileName", defaultValue: "File name cannot be empty")
                )
            )
        }
        if trimmed.contains("/")
            || trimmed.contains("\\")
            || trimmed.contains(":")
            || trimmed.contains("\0")
            || trimmed.contains("..")
        {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: String(
                        format: GotooL10n.text("plugin.bridge.error.illegalPathChars", defaultValue: "File name contains illegal path characters: %@"),
                        trimmed
                    )
                )
            )
        }
        for scalar in trimmed.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7F {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text("plugin.bridge.error.controlChars", defaultValue: "File name contains illegal control characters")
                )
            )
        }
        if trimmed.hasPrefix(".") {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: String(
                        format: GotooL10n.text("plugin.bridge.error.hiddenDotFile", defaultValue: "Saving hidden dotfiles is not allowed: %@"),
                        trimmed
                    )
                )
            )
        }
        if trimmed.utf8.count > 200 {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.fileNameTooLong", defaultValue: "File name is too long (limit: 200 bytes)")
                )
            )
        }

        let ext = (trimmed as NSString).pathExtension.lowercased()
        let stem = (trimmed as NSString).deletingPathExtension
        guard !stem.isEmpty, !ext.isEmpty else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text("plugin.bridge.error.missingStemOrExt", defaultValue: "File name must include a base name and valid extension")
                )
            )
        }
        guard allowedSaveExtensions.contains(ext) else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.bridge.error.disallowedExtension",
                            defaultValue: "Saving .%@ files is not allowed (only .md/.txt/.csv/.tsv/.json/.soulver)"
                        ),
                        ext
                    )
                )
            )
        }
        return .success((fileName: trimmed, stem: stem, ext: ext))
    }

    // MARK: - 统一请求分发（直接供 WKScriptMessageHandlerWithReply 与单元测试复用）

    public func handleRequest(method: String, params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        DiagnosticsService.logPluginDebug(
            "Bridge request plugin=\(plugin.id) method=\(method)",
            settings: currentSettings.pluginSystem
        )

        switch method {
        case "theme.getCurrent":
            return requirePermission(.themeRead).map { currentThemePayload() }

        case "storage.get":
            switch requirePermission(.storageLocal) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleStorageGet(params: params)
            }

        case "storage.set":
            switch requirePermission(.storageLocal) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleStorageSet(params: params)
            }

        case "storage.remove":
            switch requirePermission(.storageLocal) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleStorageRemove(params: params)
            }

        case "workspace.getActiveDirectory":
            return requirePermission(.workspaceReadMetadata).map { handleGetActiveDirectory() }

        case "workspace.getActiveSelection":
            return requirePermission(.workspaceReadMetadata).map { handleGetActiveSelection() }

        case "workspace.getOpenedFile":
            switch requirePermission(.workspaceReadMetadata) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return .success(await handleGetOpenedFile(params: params))
            }

        case "workspace.setDirtyState":
            return .success(handleSetDirtyState(params: params))

        case "workspace.chooseFolder":
            switch requirePermission(.workspaceChooseFolder) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleChooseFolder(params: params)
            }

        case "workspace.saveFile":
            switch requirePermission(.workspaceSaveFile) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleSaveFile(params: params)
            }

        case "workspace.revealInGotoo":
            return requireAnyPermission([.workspaceReadMetadata, .workspaceSaveFile]).flatMap {
                handleRevealInGotoo(params: params)
            }

        case "clipboard.writeText":
            return requirePermission(.clipboardWrite).flatMap { handleClipboardWrite(params: params) }

        case "ui.showStatus":
            return requirePermission(.uiStatus).flatMap { handleShowStatus(params: params) }

        case "reminders.getPolicy":
            return requirePermission(.remindersSchedule).flatMap { handleRemindersGetPolicy() }

        case "reminders.notify":
            return requirePermission(.remindersSchedule).flatMap { handleRemindersNotify(params: params) }

        case "packages.inspect":
            switch requirePermission(.systemPackagesRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handlePackagesInspect(params: params)
            }

        case "packages.exportList":
            switch requirePermission(.systemPackagesRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handlePackagesExportList(params: params)
            }

        case "localhost.list":
            switch requirePermission(.systemLocalhostRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleLocalhostList()
            }

        case "localhost.stop":
            switch requirePermission(.systemLocalhostStop) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleLocalhostStop(params: params)
            }

        case "localhost.openBrowser":
            switch requirePermission(.systemLocalhostRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleLocalhostOpenBrowser(params: params)
            }

        case "agents.inspect":
            switch requirePermission(.agentsConfigRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsInspect(params: params)
            }

        case "agents.usage":
            switch requirePermission(.agentsConfigRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsUsage()
            }

        case "agents.copySetup":
            switch requirePermission(.agentsConfigRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                switch requirePermission(.workspaceChooseFolder) {
                case .failure(let error):
                    return .failure(error)
                case .success:
                    return await handleAgentsCopySetup(params: params)
                }
            }

        case "agents.launch":
            switch requirePermission(.agentsLaunch) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsLaunch(params: params)
            }

        case "agents.shareMCP":
            switch requirePermission(.agentsConfigWrite) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsShareMCP(params: params)
            }

        case "agents.undoMCPShare":
            switch requirePermission(.agentsConfigWrite) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsUndoMCPShare(params: params)
            }

        case "agents.readConfig":
            switch requirePermission(.agentsConfigRead) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsReadConfig(params: params)
            }

        case "agents.writeConfig":
            switch requirePermission(.agentsConfigWrite) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsWriteConfig(params: params)
            }

        case "agents.undoConfigWrite":
            switch requirePermission(.agentsConfigWrite) {
            case .failure(let error):
                return .failure(error)
            case .success:
                return await handleAgentsUndoConfigWrite(params: params)
            }

        default:
            return .failure(
                PluginBridgeError(
                    code: "unsupported_method",
                    message: String(
                        format: GotooL10n.text("plugin.bridge.error.unsupportedMethod", defaultValue: "Unsupported bridge method: %@"),
                        method
                    )
                )
            )
        }
    }

    private func requirePermission(_ permission: PluginPermission) -> Result<Void, PluginBridgeError> {
        guard plugin.manifest.hasPermission(permission) else {
            return .failure(
                PluginBridgeError(
                    code: "permission_denied",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.bridge.error.missingPermission",
                            defaultValue: "Plugin \"%@\" does not declare permission: %@"
                        ),
                        plugin.id,
                        permission.rawValue
                    )
                )
            )
        }
        guard hasEffectivePermission(permission) else {
            return .failure(
                PluginBridgeError(
                    code: "permission_denied",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.bridge.error.unapprovedPermission",
                            defaultValue: "Plugin \"%@\" does not have user approval for permission: %@"
                        ),
                        plugin.id,
                        permission.rawValue
                    )
                )
            )
        }
        return .success(())
    }

    private func requireAnyPermission(_ permissions: [PluginPermission]) -> Result<Void, PluginBridgeError> {
        if permissions.contains(where: { hasEffectivePermission($0) }) {
            return .success(())
        }
        let joined = permissions.map(\.rawValue).joined(separator: " / ")
        if permissions.contains(where: { plugin.manifest.hasPermission($0) }) {
            return .failure(
                PluginBridgeError(
                    code: "permission_denied",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.bridge.error.unapprovedAnyPermission",
                            defaultValue: "Plugin \"%@\" requires user approval for one of: %@"
                        ),
                        plugin.id,
                        joined
                    )
                )
            )
        }
        return .failure(
            PluginBridgeError(
                code: "permission_denied",
                message: String(
                    format: GotooL10n.text(
                        "plugin.bridge.error.missingAnyPermission",
                        defaultValue: "Plugin \"%@\" lacks required permission (requires one of: %@)"
                    ),
                    plugin.id,
                    joined
                )
            )
        )
    }

    // MARK: - Storage 实现

    private func validatedStorageKey(from params: [String: Any]) -> Result<String, PluginBridgeError> {
        guard let rawKey = params["key"] as? String else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.missingStorageKey", defaultValue: "Missing storage key")
                )
            )
        }
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.count <= 256 else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.bridge.error.invalidStorageKeyLength",
                        defaultValue: "Invalid storage key length (must be 1–256 characters)"
                    )
                )
            )
        }
        return .success(key)
    }

    private func handleStorageGet(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        let key: String
        switch validatedStorageKey(from: params) {
        case .success(let validKey):
            key = validKey
        case .failure(let error):
            return .failure(error)
        }
        let result = await kvStore.get(key: key)
        return result.map { storedValue in
            ["value": storedValue?.foundationObject ?? NSNull()]
        }
    }

    private func handleStorageSet(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        let key: String
        switch validatedStorageKey(from: params) {
        case .success(let validKey):
            key = validKey
        case .failure(let error):
            return .failure(error)
        }
        let rawValue = params["value"] ?? NSNull()
        let storageValue: PluginStorageValue?
        if rawValue is NSNull {
            storageValue = nil
        } else {
            guard JSONSerialization.isValidJSONObject(["v": rawValue]),
                let converted = PluginStorageValue(jsonObject: rawValue)
            else {
                return .failure(
                    PluginBridgeError(
                        code: "invalid_params",
                        message: GotooL10n.text("plugin.bridge.error.storageInvalidJSON", defaultValue: "Storage value must be a valid JSON type")
                    )
                )
            }
            storageValue = converted
        }
        let result = await kvStore.set(key: key, value: storageValue)
        return result.map { ["ok": true] }
    }

    private func handleStorageRemove(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        let key: String
        switch validatedStorageKey(from: params) {
        case .success(let validKey):
            key = validKey
        case .failure(let error):
            return .failure(error)
        }
        let result = await kvStore.remove(key: key)
        return result.map { ["ok": true] }
    }

    // MARK: - Workspace 实现

    private func handleGetActiveDirectory() -> [String: Any] {
        let activeDir = hostContext?.activeLocalDirectory()
        if let payload = Self.makeDirectoryPayload(for: activeDir, fileManager: fileManager) {
            return payload
        }
        return [
            "path": NSNull(),
            "name": NSNull(),
            "isWritable": false,
        ]
    }

    private func handleGetActiveSelection() -> [String: Any] {
        let activeDir = hostContext?.activeLocalDirectory()
        let selected = hostContext?.activeSelectedEntries() ?? []
        return Self.makeSelectionPayload(activeDirectory: activeDir, selectedEntries: selected, fileManager: fileManager)
    }

    private func handleGetOpenedFile(params: [String: Any]) async -> [String: Any] {
        let shouldRefresh = (params["refresh"] as? Bool) ?? false
        if shouldRefresh {
            let refreshed = await refreshOpenedFilePayloadFromDiskAsync()
            return ["file": refreshed ?? NSNull()]
        }
        return ["file": openedFilePayload ?? NSNull()]
    }

    private func handleSetDirtyState(params: [String: Any]) -> [String: Any] {
        let isDirty = (params["isDirty"] as? Bool) ?? false
        let rawDirtyFiles = (params["dirtyFiles"] as? [String]) ?? []
        let dirtyFiles =
            rawDirtyFiles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let activeFilePath = (params["activeFilePath"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let activeFileName = (params["activeFileName"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nextState = PluginDirtyState(
            isDirty: isDirty,
            dirtyFiles: dirtyFiles,
            activeFilePath: activeFilePath?.isEmpty == true ? nil : activeFilePath,
            activeFileName: activeFileName?.isEmpty == true ? nil : activeFileName
        )
        updateDirtyState(nextState)
        return ["ok": true]
    }

    private func handleChooseFolder(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let hostContext else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text("plugin.bridge.error.hostUnavailable", defaultValue: "Host window is unavailable")
                )
            )
        }

        var defaultURL: URL?
        if let rawDefault = params["defaultPath"] as? String {
            let trimmed = rawDefault.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let expanded = (trimmed as NSString).expandingTildeInPath
                let candidate = URL(fileURLWithPath: expanded, isDirectory: true)
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir),
                    isDir.boolValue,
                    !Self.isBlockedSystemDirectory(candidate)
                {
                    defaultURL = candidate
                }
            }
        }

        let title = (params["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chosen = await hostContext.chooseFolder(defaultDirectory: defaultURL, title: title?.isEmpty == true ? nil : title) else {
            return .success([
                "path": NSNull(),
                "cancelled": true,
            ])
        }

        guard let canonical = PrivacyGuard.canonicalFileURL(chosen), !Self.isBlockedSystemDirectory(canonical) else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.bridge.error.disallowedFolder",
                        defaultValue: "System or sensitive directories cannot be selected as a save location"
                    )
                )
            )
        }

        authorizedDirectories.insert(canonical.path)
        return .success([
            "path": canonical.path,
            "cancelled": false,
        ])
    }

    private func handleSaveFile(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let suggestedRaw = params["suggestedFileName"] as? String else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.missingSuggestedFileName", defaultValue: "Missing suggestedFileName")
                )
            )
        }
        guard let content = params["content"] as? String else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.missingContent", defaultValue: "Missing content")
                )
            )
        }

        let validatedName: (fileName: String, stem: String, ext: String)
        switch Self.validateSafeFileName(suggestedRaw) {
        case .success(let ok):
            validatedName = ok
        case .failure(let err):
            return .failure(err)
        }

        let conflictPolicy = ((params["conflictPolicy"] as? String) ?? "rename")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard conflictPolicy == "rename" || conflictPolicy == "overwrite" || conflictPolicy == "fail" else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: String(
                        format: GotooL10n.text("plugin.bridge.error.unsupportedConflictPolicy", defaultValue: "Unsupported conflictPolicy: %@"),
                        conflictPolicy
                    )
                )
            )
        }

        let explicitDirectoryRaw = (params["directory"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicitDirectory = explicitDirectoryRaw.map { !$0.isEmpty } ?? false
        let expectedModifiedAt = (params["expectedModifiedAt"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedContentHash = (params["expectedContentHash"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let shouldReveal = (params["revealInMiddlePane"] as? Bool) ?? true

        let saveRequest = SaveFileRequest(
            pluginID: plugin.id,
            fileAssociations: plugin.manifest.fileAssociations,
            content: content,
            validatedFileName: validatedName.fileName,
            validatedStem: validatedName.stem,
            validatedExt: validatedName.ext,
            conflictPolicy: conflictPolicy,
            explicitDirectoryRaw: explicitDirectoryRaw,
            hasExplicitDirectory: hasExplicitDirectory,
            activeLocalDirectory: hostContext?.activeLocalDirectory(),
            authorizedDirectories: authorizedDirectories,
            authorizedEditableFilePaths: authorizedEditableFilePaths,
            expectedModifiedAt: expectedModifiedAt,
            expectedContentHash: expectedContentHash
        )

        let ioResult: Result<SaveFileOutcome, PluginBridgeError> = await BlockingIOExecutor.run(qos: .userInitiated) {
            Self.executeSaveFileOffMain(request: saveRequest, fileManager: FileManager())
        }

        let outcome: SaveFileOutcome
        switch ioResult {
        case .success(let saved):
            outcome = saved
        case .failure(let error):
            return .failure(error)
        }

        authorizedEditableFilePaths.insert(outcome.canonicalFinalURL.path)
        openedFileCanonicalURL = outcome.canonicalFinalURL
        openedFilePayload = [
            "path": outcome.canonicalFinalURL.path,
            "fileName": outcome.finalFileName,
            "directory": outcome.canonicalDirURL.path,
            "content": outcome.content,
            "readOnly": outcome.readOnly,
            "modifiedAt": outcome.modifiedAt,
            "contentHash": outcome.contentHash,
        ]

        var revealed = false
        if shouldReveal, let hostContext {
            hostContext.revealFileInMiddlePane(at: outcome.canonicalFinalURL)
            revealed = true
        }

        return .success([
            "saved": true,
            "path": outcome.canonicalFinalURL.path,
            "fileName": outcome.finalFileName,
            "directory": outcome.canonicalDirURL.path,
            "modifiedAt": outcome.modifiedAt,
            "contentHash": outcome.contentHash,
            "renamedFromConflict": outcome.renamedFromConflict,
            "overwritten": outcome.overwritten,
            "revealed": revealed,
        ])
    }

    nonisolated private static func executeSaveFileOffMain(
        request: SaveFileRequest,
        fileManager: FileManager
    ) -> Result<SaveFileOutcome, PluginBridgeError> {
        let contentData = Data(request.content.utf8)
        guard contentData.count <= maxSaveFileBytes else {
            return .failure(
                PluginBridgeError(
                    code: "file_too_large",
                    message: GotooL10n.text("plugin.bridge.error.contentTooLarge", defaultValue: "Saved content exceeds the 10 MB limit")
                )
            )
        }

        let defaultDocumentsDir = defaultDocumentsDirectoryURL(fileManager: fileManager)
        let rawDirectoryURL: URL
        if let rawDir = request.explicitDirectoryRaw, !rawDir.isEmpty {
            let expanded = (rawDir as NSString).expandingTildeInPath
            rawDirectoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        } else if let activeDir = request.activeLocalDirectory {
            rawDirectoryURL = activeDir
        } else {
            rawDirectoryURL = defaultDocumentsDir
        }

        guard let canonicalDir = PrivacyGuard.canonicalFileURL(rawDirectoryURL) else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text("plugin.bridge.error.cannotCanonicalizeDir", defaultValue: "Unable to canonicalize target save directory")
                )
            )
        }
        guard !isBlockedSystemDirectory(rawDirectoryURL), !isBlockedSystemDirectory(canonicalDir) else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text("plugin.bridge.error.blockedSaveDir", defaultValue: "Refused to save file into a system or sensitive directory")
                )
            )
        }
        guard
            isAuthorizedSaveDirectory(
                canonicalDir,
                request: request,
                defaultDocumentsDir: defaultDocumentsDir
            )
        else {
            return .failure(
                PluginBridgeError(
                    code: "directory_not_authorized",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.bridge.error.directoryNotAuthorized",
                            defaultValue: "Target save directory is not authorized for this session. Please authorize it by choosing a folder first: %@"
                        ),
                        canonicalDir.path
                    )
                )
            )
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: canonicalDir.path, isDirectory: &isDir), isDir.boolValue else {
            return .failure(
                PluginBridgeError(
                    code: "io_error",
                    message: String(
                        format: GotooL10n.text("plugin.bridge.error.saveDirNotFound", defaultValue: "Target save directory does not exist: %@"),
                        canonicalDir.path
                    )
                )
            )
        }
        guard fileManager.isWritableFile(atPath: canonicalDir.path) else {
            return .failure(
                PluginBridgeError(
                    code: "io_error",
                    message: String(
                        format: GotooL10n.text("plugin.bridge.error.saveDirNotWritable", defaultValue: "Target save directory is not writable: %@"),
                        canonicalDir.path
                    )
                )
            )
        }

        var finalFileName = request.validatedFileName
        var finalURL = canonicalDir.appendingPathComponent(finalFileName, isDirectory: false)
        var renamedFromConflict = false
        var overwritten = false

        if nodeExists(at: finalURL, fileManager: fileManager) {
            if request.conflictPolicy == "fail" {
                return .failure(
                    PluginBridgeError(
                        code: "file_exists",
                        message: String(
                            format: GotooL10n.text("plugin.bridge.error.fileExists", defaultValue: "Target file already exists: %@"),
                            finalFileName
                        )
                    )
                )
            }
            if request.conflictPolicy == "overwrite" {
                var targetIsDir: ObjCBool = false
                if fileManager.fileExists(atPath: finalURL.path, isDirectory: &targetIsDir), targetIsDir.boolValue {
                    return .failure(
                        PluginBridgeError(
                            code: "unsafe_path",
                            message: String(
                                format: GotooL10n.text("plugin.bridge.error.cannotOverwriteDir", defaultValue: "Cannot overwrite directory with same name: %@"),
                                finalFileName
                            )
                        )
                    )
                }
                guard let canonicalExistingURL = PrivacyGuard.canonicalFileURL(finalURL),
                    PluginManifest.isPath(canonicalExistingURL, containedWithin: canonicalDir),
                    !PrivacyGuard.isSensitive(url: canonicalExistingURL),
                    !isBlockedSystemDirectory(canonicalExistingURL)
                else {
                    return .failure(
                        PluginBridgeError(
                            code: "unsafe_path",
                            message: GotooL10n.text(
                                "plugin.bridge.error.targetPathBlocked",
                                defaultValue: "Target file path is out of bounds or blocked by privacy rules"
                            )
                        )
                    )
                }
                guard request.authorizedEditableFilePaths.contains(canonicalExistingURL.path) else {
                    return .failure(
                        PluginBridgeError(
                            code: "overwrite_not_authorized",
                            message: String(
                                format: GotooL10n.text(
                                    "plugin.bridge.error.overwriteNotAuthorized",
                                    defaultValue: "In-place overwrite is not authorized; only files opened or created in this session can be updated: %@"
                                ),
                                finalFileName
                            )
                        )
                    )
                }
                guard fileManager.isWritableFile(atPath: canonicalExistingURL.path) else {
                    return .failure(
                        PluginBridgeError(
                            code: "io_error",
                            message: String(
                                format: GotooL10n.text(
                                    "plugin.bridge.error.targetReadOnly",
                                    defaultValue: "Target file is read-only and cannot be saved in place: %@"
                                ),
                                finalFileName
                            )
                        )
                    )
                }
                let hasExpectedModifiedAt = request.expectedModifiedAt?.isEmpty == false
                let hasExpectedContentHash = request.expectedContentHash?.isEmpty == false
                if hasExpectedModifiedAt || hasExpectedContentHash {
                    let diskAttrs = try? fileManager.attributesOfItem(atPath: canonicalExistingURL.path)
                    let diskModifiedAt: String?
                    if let modDate = diskAttrs?[.modificationDate] as? Date {
                        let formatter = ISO8601DateFormatter()
                        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                        diskModifiedAt = formatter.string(from: modDate)
                    } else {
                        diskModifiedAt = nil
                    }
                    let diskContentHash: String?
                    if let diskData = try? Data(contentsOf: canonicalExistingURL) {
                        diskContentHash = sha256Hex(of: diskData)
                    } else {
                        diskContentHash = nil
                    }
                    let hashMismatch = hasExpectedContentHash && diskContentHash != request.expectedContentHash
                    let modifiedAtMismatch = hasExpectedModifiedAt && diskModifiedAt != request.expectedModifiedAt
                    if hashMismatch || modifiedAtMismatch {
                        return .failure(
                            PluginBridgeError(
                                code: "file_conflict",
                                message: String(
                                    format: GotooL10n.text(
                                        "plugin.bridge.error.fileConflict",
                                        defaultValue: "File was modified externally; save aborted to prevent overwriting: %@"
                                    ),
                                    finalFileName
                                )
                            )
                        )
                    }
                }
                overwritten = true
            } else {
                let renameParts = splitForConflictRename(
                    validated: (fileName: request.validatedFileName, stem: request.validatedStem, ext: request.validatedExt),
                    fileAssociations: request.fileAssociations
                )
                var foundFreeSlot = false
                for suffix in 2...9999 {
                    let nextName = "\(renameParts.stem) (\(suffix))\(renameParts.suffixWithDot)"
                    let nextURL = canonicalDir.appendingPathComponent(nextName, isDirectory: false)
                    if !nodeExists(at: nextURL, fileManager: fileManager) {
                        finalFileName = nextName
                        finalURL = nextURL
                        renamedFromConflict = true
                        foundFreeSlot = true
                        break
                    }
                }
                guard foundFreeSlot else {
                    return .failure(
                        PluginBridgeError(
                            code: "file_exists",
                            message: GotooL10n.text(
                                "plugin.bridge.error.tooManyConflicts",
                                defaultValue: "Too many filename conflicts to auto-rename and save"
                            )
                        )
                    )
                }
            }
        }

        guard let canonicalFinalURL = PrivacyGuard.canonicalFileURL(finalURL),
            PluginManifest.isPath(canonicalFinalURL, containedWithin: canonicalDir),
            !PrivacyGuard.isSensitive(url: canonicalFinalURL)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.bridge.error.targetPathBlocked",
                        defaultValue: "Target file path is out of bounds or blocked by privacy rules"
                    )
                )
            )
        }

        do {
            try contentData.write(to: canonicalFinalURL, options: .atomic)
        } catch {
            DiagnosticsService.pluginLogger.error(
                "Plugin \(request.pluginID, privacy: .public) file save error: \(error.localizedDescription, privacy: .public)"
            )
            let mapped = UserFacingErrorMapper.map(
                error,
                action: GotooL10n.text("plugin.bridge.action.saveFile", defaultValue: "Save file")
            )
            return .failure(PluginBridgeError(code: "io_error", message: mapped.inlineSummary))
        }

        let savedContentHash = sha256Hex(of: contentData)
        let savedAttrs = try? fileManager.attributesOfItem(atPath: canonicalFinalURL.path)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let savedModifiedAt: String
        if let modDate = savedAttrs?[.modificationDate] as? Date {
            savedModifiedAt = formatter.string(from: modDate)
        } else {
            savedModifiedAt = formatter.string(from: Date())
        }
        let readOnly = !fileManager.isWritableFile(atPath: canonicalFinalURL.path)

        return .success(
            SaveFileOutcome(
                canonicalFinalURL: canonicalFinalURL,
                canonicalDirURL: canonicalDir,
                finalFileName: finalFileName,
                content: request.content,
                readOnly: readOnly,
                modifiedAt: savedModifiedAt,
                contentHash: savedContentHash,
                renamedFromConflict: renamedFromConflict,
                overwritten: overwritten
            )
        )
    }

    nonisolated private static func defaultDocumentsDirectoryURL(fileManager: FileManager) -> URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Documents", isDirectory: true)
    }

    nonisolated private static func isAuthorizedSaveDirectory(
        _ canonicalDir: URL,
        request: SaveFileRequest,
        defaultDocumentsDir: URL
    ) -> Bool {
        if request.authorizedDirectories.contains(canonicalDir.path) {
            return true
        }
        if let activeDir = request.activeLocalDirectory,
            let canonicalActiveDir = PrivacyGuard.canonicalFileURL(activeDir),
            canonicalActiveDir.path == canonicalDir.path
        {
            return true
        }
        if !request.hasExplicitDirectory,
            let canonicalDocumentsDir = PrivacyGuard.canonicalFileURL(defaultDocumentsDir),
            canonicalDocumentsDir.path == canonicalDir.path
        {
            return true
        }
        if request.conflictPolicy == "overwrite" {
            let candidateFileURL = canonicalDir.appendingPathComponent(request.validatedFileName, isDirectory: false)
            if let canonicalFileURL = PrivacyGuard.canonicalFileURL(candidateFileURL),
                canonicalFileURL.deletingLastPathComponent().path == canonicalDir.path,
                request.authorizedEditableFilePaths.contains(canonicalFileURL.path)
            {
                return true
            }
        }
        return false
    }

    nonisolated private static func splitForConflictRename(
        validated: (fileName: String, stem: String, ext: String),
        fileAssociations: [PluginFileAssociation]
    ) -> (stem: String, suffixWithDot: String) {
        var compoundCandidates = Set(preferredCompoundSaveSuffixes)
        for association in fileAssociations {
            for suffix in association.suffixes where suffix.filter({ $0 == "." }).count >= 2 {
                compoundCandidates.insert(suffix)
            }
        }
        let sortedCandidates = compoundCandidates.sorted {
            if $0.count != $1.count {
                return $0.count > $1.count
            }
            return $0 < $1
        }
        let lowerName = validated.fileName.lowercased()
        for candidate in sortedCandidates {
            if lowerName.hasSuffix(candidate), validated.fileName.count > candidate.count {
                let splitIndex = validated.fileName.index(validated.fileName.endIndex, offsetBy: -candidate.count)
                let compoundStem = String(validated.fileName[..<splitIndex])
                let compoundSuffix = String(validated.fileName[splitIndex...])
                if !compoundStem.isEmpty {
                    return (stem: compoundStem, suffixWithDot: compoundSuffix)
                }
            }
        }
        return (stem: validated.stem, suffixWithDot: ".\(validated.ext)")
    }

    private func handleRevealInGotoo(params: [String: Any]) -> Result<[String: Any], PluginBridgeError> {
        guard let hostContext else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text("plugin.bridge.error.hostUnavailable", defaultValue: "Host window is unavailable")
                )
            )
        }
        guard let rawPath = params["path"] as? String else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.missingPath", defaultValue: "Missing path")
                )
            )
        }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.emptyPath", defaultValue: "path cannot be empty")
                )
            )
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let rawURL = URL(fileURLWithPath: expanded)
        guard let canonical = PrivacyGuard.canonicalFileURL(rawURL),
            !PrivacyGuard.isSensitive(url: rawURL),
            !PrivacyGuard.isSensitive(url: canonical)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text("plugin.bridge.error.revealSensitivePath", defaultValue: "Refused to reveal a protected sensitive path")
                )
            )
        }
        guard fileManager.fileExists(atPath: canonical.path) else {
            return .failure(
                PluginBridgeError(
                    code: "io_error",
                    message: GotooL10n.text("plugin.bridge.error.revealTargetNotFound", defaultValue: "Target file or directory does not exist")
                )
            )
        }
        hostContext.revealFileInMiddlePane(at: canonical)
        return .success(["ok": true])
    }

    nonisolated private static func nodeExists(at url: URL, fileManager: FileManager) -> Bool {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            return true
        }
        return fileManager.fileExists(atPath: url.path)
    }

    // MARK: - Clipboard / UI / Reminders 实现

    private func handleClipboardWrite(params: [String: Any]) -> Result<[String: Any], PluginBridgeError> {
        guard let hostContext else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text("plugin.bridge.error.hostUnavailable", defaultValue: "Host window is unavailable")
                )
            )
        }
        guard let text = params["text"] as? String else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.missingText", defaultValue: "Missing text")
                )
            )
        }
        guard text.utf8.count <= Self.maxClipboardBytes else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.clipboardTooLarge", defaultValue: "Clipboard text exceeds the 2 MB limit")
                )
            )
        }
        hostContext.writeClipboardText(text)
        return .success(["ok": true])
    }

    private func handleShowStatus(params: [String: Any]) -> Result<[String: Any], PluginBridgeError> {
        guard let hostContext else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text("plugin.bridge.error.hostUnavailable", defaultValue: "Host window is unavailable")
                )
            )
        }
        guard let rawMessage = params["message"] as? String else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.missingMessage", defaultValue: "Missing message")
                )
            )
        }
        let cleaned = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text("plugin.bridge.error.emptyStatusMessage", defaultValue: "Status bar message cannot be empty")
                )
            )
        }
        let clamped = String(cleaned.prefix(Self.maxStatusMessageChars))
        let severityRaw = ((params["severity"] as? String) ?? "info").lowercased()
        let severity: StatusSeverity
        switch severityRaw {
        case "success":
            severity = .success
        case "error":
            severity = .error
        default:
            severity = .info
        }
        hostContext.showStatus(message: clamped, severity: severity)
        return .success(["ok": true])
    }

    private func handleRemindersGetPolicy() -> Result<[String: Any], PluginBridgeError> {
        guard let hostContext else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text("plugin.bridge.error.hostUnavailable", defaultValue: "Host window is unavailable")
                )
            )
        }
        let policy = hostContext.pluginReminderPolicy()
        return .success([
            "allowPluginReminders": policy.allowPluginReminders,
            "style": policy.style.rawValue,
            "inQuietHours": policy.inQuietHours,
        ])
    }

    private func handleRemindersNotify(params: [String: Any]) -> Result<[String: Any], PluginBridgeError> {
        guard let hostContext else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text("plugin.bridge.error.hostUnavailable", defaultValue: "Host window is unavailable")
                )
            )
        }
        let title = (params["title"] as? String) ?? ""
        let body = (params["body"] as? String) ?? ""
        let urgent = (params["urgent"] as? Bool) ?? false

        var revealURL: URL?
        if let rawReveal = params["revealPath"] as? String, !rawReveal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (rawReveal.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            let candidate = URL(fileURLWithPath: expanded)
            guard let canonical = PrivacyGuard.canonicalFileURL(candidate),
                !PrivacyGuard.isSensitive(url: candidate),
                !PrivacyGuard.isSensitive(url: canonical)
            else {
                return .failure(
                    PluginBridgeError(
                        code: "unsafe_path",
                        message: GotooL10n.text(
                            "plugin.bridge.error.reminderSensitivePath",
                            defaultValue: "Reminder reveal path is blocked by privacy rules"
                        )
                    )
                )
            }
            revealURL = canonical
        }

        let result = hostContext.notifyPluginReminder(
            pluginID: plugin.id,
            pluginName: plugin.localizedName,
            title: title,
            body: body,
            revealURL: revealURL,
            urgent: urgent
        )
        return .success([
            "delivered": result.delivered,
            "reason": result.reason ?? NSNull(),
        ])
    }

    // MARK: - Developer Packages / Localhost / AI Agents RPC 实现

    private static func normalizedPackageManagersKey(_ managers: [PackageManagerKind]) -> String {
        let effective = managers.isEmpty ? PackageManagerKind.allCases : managers
        return Set(effective).map(\.rawValue).sorted().joined(separator: ",")
    }

    private func handlePackagesInspect(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        let rawManagers = (params["managers"] as? [String]) ?? []
        let managers = rawManagers.compactMap { PackageManagerKind(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        let key = Self.normalizedPackageManagersKey(managers)

        let task: Task<PackageInspectionReport, Never>
        if let existing = inFlightPackageInspections[key] {
            task = existing
        } else {
            let mock = packagesInspectorForTesting
            let createdTask = Task<PackageInspectionReport, Never> { [weak self] in
                defer {
                    self?.inFlightPackageInspections.removeValue(forKey: key)
                }
                if let mock {
                    return await mock(managers)
                }
                return await DeveloperPackageInspectorService.inspect(managers: managers)
            }
            inFlightPackageInspections[key] = createdTask
            task = createdTask
        }

        let report = await task.value
        lastPackageInspectionReport = report
        return .success(report.toBridgePayload())
    }

    private func handlePackagesExportList(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        let forceRefresh = (params["refresh"] as? Bool) ?? false
        let report: PackageInspectionReport
        if !forceRefresh, let cached = lastPackageInspectionReport {
            report = cached
        } else {
            let inspectResult = await handlePackagesInspect(params: [:])
            switch inspectResult {
            case .failure(let error):
                return .failure(error)
            case .success:
                guard let latest = lastPackageInspectionReport else {
                    return .failure(
                        PluginBridgeError(
                            code: "export_failed",
                            message: GotooL10n.text(
                                "plugin.bridge.error.packagesExportUnavailable",
                                defaultValue: "No package inspection report is available to export"
                            )
                        )
                    )
                }
                report = latest
            }
        }

        let content = DeveloperPackageInspectorService.formatSetupList(from: report)
        let hasHomebrewExports = report.packages.contains {
            $0.manager == .homebrew && ($0.installReason == "explicit" || $0.installReason == "cask")
        }
        let requestedName = (params["defaultFileName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultFileName: String
        if requestedName == "Brewfile" || requestedName == "packages-list.txt" {
            defaultFileName = requestedName!
        } else {
            defaultFileName = hasHomebrewExports ? "Brewfile" : "packages-list.txt"
        }

        let action = (params["action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "save"
        if action == "format" {
            return .success([
                "saved": false,
                "cancelled": false,
                "defaultFileName": defaultFileName,
                "content": content,
            ])
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultFileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = GotooL10n.text(
            "packages.export.panelTitle",
            defaultValue: "Save Package List"
        )
        panel.prompt = GotooL10n.text(
            "packages.export.panelPrompt",
            defaultValue: "Save"
        )
        panel.message = GotooL10n.text(
            "packages.export.panelMessage",
            defaultValue: "Export installed packages as a Brewfile and setup list."
        )
        if let activeDir = hostContext?.activeLocalDirectory() {
            panel.directoryURL = activeDir
        }

        let chosenURL: URL?
        if let testHook = packagesExportSavePanelForTesting {
            chosenURL = testHook(panel)
        } else {
            chosenURL = await WindowSheetCoordinator.presentSavePanel(panel, in: nil)
        }

        guard let destinationURL = chosenURL else {
            return .success([
                "saved": false,
                "cancelled": true,
            ])
        }

        let parentDir = destinationURL.deletingLastPathComponent()
        if Self.isBlockedSystemDirectory(destinationURL)
            || Self.isBlockedSystemDirectory(parentDir)
            || PrivacyGuard.isSensitive(url: destinationURL)
        {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.bridge.error.blockedSaveDir",
                        defaultValue: "Refused to save file into a system or sensitive directory"
                    )
                )
            )
        }

        let payloadData = Data(content.utf8)
        let writeError: Error? = await BlockingIOExecutor.run(qos: .userInitiated) {
            do {
                try payloadData.write(to: destinationURL, options: [.atomic])
                return nil
            } catch {
                return error
            }
        }
        if let writeError {
            return .failure(
                PluginBridgeError(
                    code: "write_failed",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.bridge.error.packagesExportWriteFailed",
                            defaultValue: "Failed to save package list: %@"
                        ),
                        writeError.localizedDescription
                    )
                )
            )
        }

        if (params["reveal"] as? Bool) == true {
            hostContext?.revealFileInMiddlePane(at: destinationURL)
        }

        return .success([
            "saved": true,
            "cancelled": false,
            "path": destinationURL.path,
            "fileName": destinationURL.lastPathComponent,
            "byteCount": payloadData.count,
        ])
    }

    private func handleLocalhostList() async -> Result<[String: Any], PluginBridgeError> {
        let servers: [LocalhostServerItem]
        if let mock = localhostListerForTesting {
            servers = await mock()
        } else {
            servers = await AIAgentWorkspaceInspectorService.listLocalhostServers()
        }
        return .success(["servers": servers.map { $0.toBridgeDictionary() }])
    }

    private func handleLocalhostStop(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        let confirmed = (params["confirmed"] as? Bool) ?? false
        guard confirmed else {
            return .failure(
                PluginBridgeError(
                    code: "confirmation_required",
                    message: GotooL10n.text(
                        "plugin.bridge.error.localhostStopConfirmationRequired",
                        defaultValue: "Explicit user confirmation is required before stopping a localhost server"
                    )
                )
            )
        }

        let pidValue: Int32?
        if let intPid = params["pid"] as? Int {
            pidValue = Int32(exactly: intPid)
        } else if let numPid = params["pid"] as? NSNumber {
            pidValue = Int32(exactly: numPid.intValue)
        } else {
            pidValue = nil
        }

        guard let pid = pidValue, pid > 1 else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.bridge.error.invalidPid",
                        defaultValue: "Missing or invalid process ID"
                    )
                )
            )
        }

        let expectedPort: Int?
        if let intPort = params["port"] as? Int {
            expectedPort = intPort
        } else if let numPort = params["port"] as? NSNumber {
            expectedPort = numPort.intValue
        } else {
            expectedPort = nil
        }

        let stopResult: LocalhostStopResult
        if let mock = localhostStopperForTesting {
            stopResult = await mock(pid, expectedPort)
        } else {
            stopResult = await AIAgentWorkspaceInspectorService.stopLocalhostServer(pid: pid, expectedPort: expectedPort)
        }

        guard stopResult.stopped else {
            return .failure(PluginBridgeError(code: "stop_rejected", message: stopResult.message))
        }
        return .success(stopResult.toBridgePayload())
    }

    private func handleLocalhostOpenBrowser(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let rawURL = (params["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawURL.isEmpty
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidLocalhostUrl",
                        defaultValue: "Only active http://localhost:<port> or http://127.0.0.1:<port> URLs can be opened"
                    )
                )
            )
        }

        let activeServers: [LocalhostServerItem]
        if let mock = localhostListerForTesting {
            activeServers = await mock()
        } else {
            activeServers = await AIAgentWorkspaceInspectorService.listLocalhostServers()
        }

        let validated: URL
        switch AIAgentWorkspaceInspectorService.validatedLocalhostBrowserURL(from: rawURL, activeServers: activeServers) {
        case .failure(let error):
            return .failure(error)
        case .success(let url):
            validated = url
        }

        let opened: Bool
        if let openerMock = localhostBrowserOpenerForTesting {
            opened = openerMock(validated)
        } else {
            opened = NSWorkspace.shared.open(validated)
        }

        guard opened else {
            return .failure(
                PluginBridgeError(
                    code: "io_error",
                    message: GotooL10n.text(
                        "plugin.agents.error.openBrowserFailed",
                        defaultValue: "Unable to open localhost URL in the default browser"
                    )
                )
            )
        }

        return .success([
            "opened": true,
            "url": validated.absoluteString,
        ])
    }

    private func handleAgentsInspect(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        let includeGlobalMCP = (params["includeGlobalMCP"] as? Bool) ?? true
        let includeUsage = (params["includeUsage"] as? Bool) ?? true
        let activeDir = hostContext?.activeLocalDirectory()
        let usageMock = agentUsageInspectorForTesting
        let report = await BlockingIOExecutor.run(qos: .userInitiated) {
            let base = AIAgentWorkspaceInspectorService.inspectWorkspace(
                workspaceDirectory: activeDir,
                includeGlobalMCP: includeGlobalMCP,
                includeUsage: includeUsage && usageMock == nil
            )
            if includeUsage, let usageMock {
                return AgentWorkspaceInspectionReport(
                    scannedAt: base.scannedAt,
                    workspacePath: base.workspacePath,
                    workspaceName: base.workspaceName,
                    configs: base.configs,
                    mcpServers: base.mcpServers,
                    usage: usageMock(),
                    launchableAgents: base.launchableAgents,
                    shareTargets: base.shareTargets
                )
            }
            return base
        }
        return .success(report.toBridgePayload())
    }

    private func handleAgentsUsage() async -> Result<[String: Any], PluginBridgeError> {
        let usageMock = agentUsageInspectorForTesting
        let usage = await BlockingIOExecutor.run(qos: .userInitiated) {
            if let usageMock {
                return usageMock()
            }
            return AIAgentWorkspaceInspectorService.inspectLocalUsage()
        }
        return .success(usage.toBridgeDictionary())
    }

    private func handleAgentsLaunch(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let rawAgent = (params["agent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            let agent = AIAgentKind(rawValue: rawAgent)
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidAgent",
                        defaultValue: "Unsupported or missing AI agent identifier"
                    )
                )
            )
        }

        guard let activeDir = hostContext?.activeLocalDirectory() else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text(
                        "plugin.bridge.error.noActiveWorkspace",
                        defaultValue: "No active local workspace folder is open"
                    )
                )
            )
        }

        guard let canonicalDir = PrivacyGuard.canonicalFileURL(activeDir),
            !PrivacyGuard.isSensitive(url: activeDir),
            !PrivacyGuard.isSensitive(url: canonicalDir),
            !TerminalService.containsASCIIControlCharacters(canonicalDir.path)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.unsafeLaunchPath",
                        defaultValue: "Working directory or executable path contains unsafe control characters"
                    )
                )
            )
        }

        let resolverMock = agentLaunchOptionResolverForTesting
        let option = await BlockingIOExecutor.run(qos: .userInitiated) {
            if let resolverMock {
                return resolverMock(agent)
            }
            return AIAgentWorkspaceInspectorService.resolveLaunchOption(for: agent)
        }

        guard let option else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidAgent",
                        defaultValue: "Unsupported or missing AI agent identifier"
                    )
                )
            )
        }

        guard option.installed, let executablePath = option.executablePath else {
            let notInstalledMessage = String(
                format: GotooL10n.text(
                    "plugin.agents.status.cliNotInstalled",
                    defaultValue: "%@ CLI (%@) is not installed"
                ),
                option.displayName,
                option.binaryName
            )
            return .success(
                AgentLaunchResult(
                    launched: false,
                    installed: false,
                    agent: option.agent,
                    displayName: option.displayName,
                    binaryName: option.binaryName,
                    executablePath: nil,
                    workingDirectory: canonicalDir.path,
                    installCommand: option.installCommand,
                    message: notInstalledMessage
                ).toBridgePayload()
            )
        }

        let launchOutcome: Result<String, PluginBridgeError>
        if let launcherMock = agentTerminalLauncherForTesting {
            launchOutcome = launcherMock(canonicalDir, executablePath, option.displayName)
        } else if let hostContext {
            launchOutcome = hostContext.launchTerminalCommand(
                in: canonicalDir,
                executablePath: executablePath,
                displayTitle: option.displayName
            )
        } else {
            launchOutcome = .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text(
                        "plugin.agents.error.terminalHostUnavailable",
                        defaultValue: "Terminal host is unavailable in this window"
                    )
                )
            )
        }

        switch launchOutcome {
        case .failure(let error):
            return .failure(error)
        case .success(let message):
            return .success(
                AgentLaunchResult(
                    launched: true,
                    installed: true,
                    agent: option.agent,
                    displayName: option.displayName,
                    binaryName: option.binaryName,
                    executablePath: executablePath,
                    workingDirectory: canonicalDir.path,
                    installCommand: option.installCommand,
                    message: message
                ).toBridgePayload()
            )
        }
    }

    private func handleAgentsShareMCP(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let serverName = (params["serverName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !serverName.isEmpty
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidServerName",
                        defaultValue: "Invalid MCP server name"
                    )
                )
            )
        }
        guard let sourceConfigPath = (params["sourceConfigPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !sourceConfigPath.isEmpty
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidSharePath",
                        defaultValue: "MCP configuration path could not be validated"
                    )
                )
            )
        }
        guard let targetClientRaw = (params["targetClientId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            let targetClient = SystemIntegrationService.MCPClientKind(rawValue: targetClientRaw)
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidTargetClient",
                        defaultValue: "Unsupported target MCP client"
                    )
                )
            )
        }
        let overwrite = (params["overwrite"] as? Bool) ?? false
        let activeDir = hostContext?.activeLocalDirectory()
        let shareMock = mcpServerSharerForTesting

        let result: Result<MCPShareResult, PluginBridgeError>
        if let shareMock {
            result = shareMock(serverName, sourceConfigPath, targetClient, overwrite)
        } else {
            result = await BlockingIOExecutor.run(qos: .userInitiated) {
                AIAgentWorkspaceInspectorService.shareMCPServer(
                    serverName: serverName,
                    sourceConfigPath: sourceConfigPath,
                    targetClient: targetClient,
                    overwrite: overwrite,
                    workspaceDirectory: activeDir
                )
            }
        }
        return result.map { $0.toBridgePayload() }
    }

    private func handleAgentsUndoMCPShare(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let shareId = (params["shareId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !shareId.isEmpty
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.undoNotFound",
                        defaultValue: "Undo snapshot is no longer available"
                    )
                )
            )
        }
        let undoMock = mcpShareUndoerForTesting
        let result: Result<MCPShareUndoResult, PluginBridgeError>
        if let undoMock {
            result = undoMock(shareId)
        } else {
            result = await BlockingIOExecutor.run(qos: .userInitiated) {
                AIAgentWorkspaceInspectorService.undoMCPShare(shareId: shareId)
            }
        }
        return result.map { $0.toBridgePayload() }
    }

    private func handleAgentsReadConfig(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let activeDir = hostContext?.activeLocalDirectory() else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text(
                        "plugin.bridge.error.noActiveWorkspace",
                        defaultValue: "No active local workspace folder is open"
                    )
                )
            )
        }
        guard let relativePath = (params["relativePath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !relativePath.isEmpty
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.missingConfigPath",
                        defaultValue: "Missing or invalid configuration file path"
                    )
                )
            )
        }

        let readerMock = agentConfigReaderForTesting
        let result: Result<AgentConfigReadResult, PluginBridgeError>
        if let readerMock {
            result = readerMock(activeDir, relativePath)
        } else {
            result = await BlockingIOExecutor.run(qos: .userInitiated) {
                AIAgentWorkspaceInspectorService.readWorkspaceConfig(
                    relativePath: relativePath,
                    in: activeDir
                )
            }
        }
        return result.map { $0.toBridgePayload() }
    }

    private func handleAgentsWriteConfig(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let activeDir = hostContext?.activeLocalDirectory() else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text(
                        "plugin.bridge.error.noActiveWorkspace",
                        defaultValue: "No active local workspace folder is open"
                    )
                )
            )
        }
        guard let relativePath = (params["relativePath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !relativePath.isEmpty,
            let content = params["content"] as? String
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.missingConfigPath",
                        defaultValue: "Missing or invalid configuration file path"
                    )
                )
            )
        }

        let writerMock = agentConfigWriterForTesting
        let result: Result<AgentConfigWriteResult, PluginBridgeError>
        if let writerMock {
            result = writerMock(activeDir, relativePath, content)
        } else {
            result = await BlockingIOExecutor.run(qos: .userInitiated) {
                AIAgentWorkspaceInspectorService.writeWorkspaceConfig(
                    relativePath: relativePath,
                    content: content,
                    in: activeDir
                )
            }
        }
        return result.map { $0.toBridgePayload() }
    }

    private func handleAgentsUndoConfigWrite(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let activeDir = hostContext?.activeLocalDirectory() else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text(
                        "plugin.bridge.error.noActiveWorkspace",
                        defaultValue: "No active local workspace folder is open"
                    )
                )
            )
        }
        guard let writeId = (params["writeId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !writeId.isEmpty
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.undoNotFound",
                        defaultValue: "Undo snapshot is no longer available"
                    )
                )
            )
        }

        let undoMock = agentConfigUndoerForTesting
        let result: Result<AgentConfigUndoResult, PluginBridgeError>
        if let undoMock {
            result = undoMock(activeDir, writeId)
        } else {
            result = await BlockingIOExecutor.run(qos: .userInitiated) {
                AIAgentWorkspaceInspectorService.undoWorkspaceConfigWrite(
                    writeId: writeId,
                    in: activeDir
                )
            }
        }
        return result.map { $0.toBridgePayload() }
    }

    private func handleAgentsCopySetup(params: [String: Any]) async -> Result<[String: Any], PluginBridgeError> {
        guard let sourceDir = hostContext?.activeLocalDirectory() else {
            return .failure(
                PluginBridgeError(
                    code: "host_unavailable",
                    message: GotooL10n.text(
                        "plugin.bridge.error.noActiveWorkspace",
                        defaultValue: "No active local workspace folder is open"
                    )
                )
            )
        }
        guard let rawDest = (params["destinationDirectory"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawDest.isEmpty
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.bridge.error.missingDestinationDir",
                        defaultValue: "Missing destinationDirectory"
                    )
                )
            )
        }

        let expanded = (rawDest as NSString).expandingTildeInPath
        let destURL = URL(fileURLWithPath: expanded, isDirectory: true)
        guard let canonicalDest = PrivacyGuard.canonicalFileURL(destURL),
            !Self.isBlockedSystemDirectory(destURL),
            !Self.isBlockedSystemDirectory(canonicalDest)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.bridge.error.disallowedFolder",
                        defaultValue: "System or sensitive directories cannot be selected as a save location"
                    )
                )
            )
        }

        guard authorizedDirectories.contains(canonicalDest.path) else {
            return .failure(
                PluginBridgeError(
                    code: "directory_not_authorized",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.bridge.error.directoryNotAuthorized",
                            defaultValue: "Target save directory is not authorized for this session. Please authorize it by choosing a folder first: %@"
                        ),
                        canonicalDest.path
                    )
                )
            )
        }

        let requestedPaths = params["relativePaths"] as? [String]
        let overwrite = (params["overwrite"] as? Bool) ?? false

        let result: Result<AgentSetupCopyResult, PluginBridgeError>
        if let mock = agentSetupCopierForTesting {
            result = mock(sourceDir, canonicalDest, requestedPaths, overwrite)
        } else {
            result = await BlockingIOExecutor.run(qos: .userInitiated) {
                AIAgentWorkspaceInspectorService.copyAgentSetup(
                    from: sourceDir,
                    to: canonicalDest,
                    relativePaths: requestedPaths,
                    overwrite: overwrite
                )
            }
        }
        return result.map { $0.toBridgePayload() }
    }

    // MARK: - WKScriptMessageHandlerWithReply

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        guard message.name == Self.channelName else {
            replyHandler(nil, "Unknown bridge channel")
            return
        }
        guard message.frameInfo.isMainFrame,
            let sourceURL = message.frameInfo.request.url,
            sourceURL.scheme?.lowercased() == PluginSchemeHandler.scheme,
            sourceURL.host?.lowercased() == plugin.id.lowercased()
        else {
            replyHandler(nil, "Unauthorized frame origin")
            return
        }
        guard let body = message.body as? [String: Any],
            let method = body["method"] as? String,
            !method.isEmpty
        else {
            replyHandler(nil, "Invalid bridge request payload")
            return
        }
        let params = (body["params"] as? [String: Any]) ?? [:]
        Task { @MainActor in
            let result = await self.handleRequest(method: method, params: params)
            switch result {
            case .success(let payload):
                replyHandler(payload, nil)
            case .failure(let error):
                replyHandler(nil, "\(error.code): \(error.message)")
            }
        }
    }
}
