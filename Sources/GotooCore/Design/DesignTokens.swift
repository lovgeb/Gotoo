import AppKit
import GotooAI

/// 外观模式：跟随系统 / 浅色 / 深色。
public enum AppearanceMode: String, CaseIterable, LegacyRawValueDecodable {
    case system
    case light
    case dark

    public static let legacyRawValues: [String: Self] = [
        "跟随系统": .system,
        "浅色": .light,
        "深色": .dark,
    ]

    public var localizedTitle: String {
        switch self {
        case .system: return GotooL10n.text("enum.appearanceMode.system", defaultValue: "Follow System")
        case .light: return GotooL10n.text("enum.appearanceMode.light", defaultValue: "Light")
        case .dark: return GotooL10n.text("enum.appearanceMode.dark", defaultValue: "Dark")
        }
    }

    @MainActor
    public func effectiveIsDark(systemAppearance: NSAppearance? = nil) -> Bool {
        switch self {
        case .light: return false
        case .dark: return true
        case .system:
            let app = systemAppearance ?? NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()
            return app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }
}

/// 语义指示徽标/圆点色调令牌，供工具栏、状态栏与侧栏统一复用。
public enum GotooIndicatorTone: String, Sendable, Equatable {
    case none
    case accent
    case success
    case warning
    case danger
    case neutral
}

/// 状态栏消息语义类别，用于区分普通操作、文件任务、远程连接、AI 自动化与插件提醒。
public enum StatusCategory: String, Sendable, Equatable {
    case general
    case fileOp
    case remoteServer
    case aiAutomation
    case plugin
}

/// 5 套内置三层语义设计令牌主题预设。
public enum ThemePreset: String, CaseIterable, LegacyRawValueDecodable {
    case classic
    case nordic
    case neutral
    case abyssal
    case ivory

    public static let legacyRawValues: [String: Self] = [
        "经典晴蓝": .classic,
        "北境蓝灰": .nordic,
        "纯净中性": .neutral,
        "深海青岚": .abyssal,
        "深渊青碧": .abyssal,
        "暖白象牙": .ivory,
    ]

    public var localizedTitle: String {
        switch self {
        case .classic: return GotooL10n.text("enum.themePreset.classic", defaultValue: "Classic Azure")
        case .nordic: return GotooL10n.text("enum.themePreset.nordic", defaultValue: "Nordic Slate")
        case .neutral: return GotooL10n.text("enum.themePreset.neutral", defaultValue: "Pure Neutral")
        case .abyssal: return GotooL10n.text("enum.themePreset.abyssal", defaultValue: "Abyssal Teal")
        case .ivory: return GotooL10n.text("enum.themePreset.ivory", defaultValue: "Warm Ivory")
        }
    }

    public var subtitle: String {
        switch self {
        case .classic: return GotooL10n.text("enum.themePreset.classic.subtitle", defaultValue: "Restrained surface hierarchy with crisp focus accents")
        case .nordic: return GotooL10n.text("enum.themePreset.nordic.subtitle", defaultValue: "Three-tier semantic palette · airy slate high contrast")
        case .neutral: return GotooL10n.text("enum.themePreset.neutral.subtitle", defaultValue: "4px precision grid · ultra-clean high-contrast neutrals")
        case .abyssal: return GotooL10n.text("enum.themePreset.abyssal.subtitle", defaultValue: "Deep-sea teal accents · calm translucent layers")
        case .ivory: return GotooL10n.text("enum.themePreset.ivory.subtitle", defaultValue: "Warm paper-like ivory · high-contrast reading surface")
        }
    }
}

/// 列表与侧栏密度刻度。
public enum DensityMode: String, CaseIterable, LegacyRawValueDecodable {
    case compact
    case comfortable
    case spacious

    public static let legacyRawValues: [String: Self] = [
        "紧凑": .compact,
        "标准": .comfortable,
        "宽松": .spacious,
    ]

    public var localizedTitle: String {
        switch self {
        case .compact: return GotooL10n.text("enum.densityMode.compact", defaultValue: "Compact")
        case .comfortable: return GotooL10n.text("enum.densityMode.comfortable", defaultValue: "Standard")
        case .spacious: return GotooL10n.text("enum.densityMode.spacious", defaultValue: "Spacious")
        }
    }

    public var listRowHeight: CGFloat {
        switch self {
        case .compact: return DesignTokens.minPointerTarget
        case .comfortable: return 26
        case .spacious: return 30
        }
    }

    public var sidebarRowHeight: CGFloat {
        switch self {
        case .compact: return 24
        case .comfortable: return 28
        case .spacious: return 32
        }
    }

    public var listFontSize: CGFloat {
        switch self {
        case .compact: return 12
        case .comfortable: return 13
        case .spacious: return 13.5
        }
    }

    public var iconSize: CGFloat {
        switch self {
        case .compact: return 15
        case .comfortable: return 16
        case .spacious: return 18
        }
    }

    public func effectiveListFontSize(for tier: TypographyTier) -> CGFloat {
        switch tier {
        case .standard:
            return listFontSize
        case .compact, .tight:
            return max(11.5, listFontSize - 1.0)
        }
    }

    public func effectiveListRowHeight(for tier: TypographyTier) -> CGFloat {
        switch tier {
        case .standard:
            return listRowHeight
        case .compact, .tight:
            return max(DesignTokens.minPointerTarget, listRowHeight - 2)
        }
    }

    public func effectiveSidebarRowHeight(for tier: TypographyTier) -> CGFloat {
        switch tier {
        case .standard:
            return sidebarRowHeight
        case .compact, .tight:
            return max(DesignTokens.minPointerTarget, sidebarRowHeight - 2)
        }
    }

    public func effectiveIconSize(for tier: TypographyTier) -> CGFloat {
        switch tier {
        case .standard:
            return iconSize
        case .compact, .tight:
            return max(14, iconSize - 1)
        }
    }

    public func scaledListRowHeight(for textScale: CGFloat, tier: TypographyTier = .standard) -> CGFloat {
        let base = effectiveListRowHeight(for: tier)
        let s = DesignTokens.clampedTextScale(textScale)
        return s <= 1.0 ? base : ceil(base * s)
    }

    public func scaledSidebarRowHeight(for textScale: CGFloat, tier: TypographyTier = .standard) -> CGFloat {
        let base = effectiveSidebarRowHeight(for: tier)
        let s = DesignTokens.clampedTextScale(textScale)
        return s <= 1.0 ? base : ceil(base * s)
    }

    @MainActor
    public func scaledListRowHeight(for tier: TypographyTier = .standard) -> CGFloat {
        scaledListRowHeight(for: DesignTokens.activeTextScale, tier: tier)
    }

    @MainActor
    public func scaledSidebarRowHeight(for tier: TypographyTier = .standard) -> CGFloat {
        scaledSidebarRowHeight(for: DesignTokens.activeTextScale, tier: tier)
    }
}

/// 三档自适应排版层级：覆盖桌面全屏、MacBook 14"/16" 1/4 屏以及底栏弹起后的局部紧凑卡片。
public enum TypographyTier: String, CaseIterable, Equatable, Sendable {
    case standard
    case compact
    case tight
}

/// 面向 Mac 14"/16" 1/4 屏（756×472 / 864×540 pt）与局部窄/矮面板的最小可读字体组合。
public struct TypographyScale: Equatable, Sendable {
    public let tier: TypographyTier

    public let heroTitleSize: CGFloat
    public let panelTitleSize: CGFloat
    public let bodySize: CGFloat
    public let sidebarItemSize: CGFloat
    public let controlSize: CGFloat
    public let chromeTabSize: CGFloat
    public let listMetaSize: CGFloat
    public let metaSize: CGFloat
    public let sectionSize: CGFloat
    public let groupHeaderSize: CGFloat
    public let codeSize: CGFloat
    public let microSize: CGFloat

    public let inspectorHeaderIconSize: CGFloat
    public let inspectorMetaKeyWidth: CGFloat
    public let inspectorActionBarHeight: CGFloat
    public let inspectorHeaderHeightEstimate: CGFloat
    public let inspectorMetaRowHeightEstimate: CGFloat

    @MainActor public var heroTitleFont: NSFont { DesignTokens.fontTitle(heroTitleSize) }
    @MainActor public var panelTitleFont: NSFont { DesignTokens.fontTitle(panelTitleSize) }
    @MainActor public var bodyFont: NSFont { DesignTokens.fontBody(bodySize) }
    @MainActor public var sidebarItemFont: NSFont { DesignTokens.fontBody(sidebarItemSize) }
    @MainActor public var controlFont: NSFont { DesignTokens.fontSmall(controlSize) }
    @MainActor public var controlMediumFont: NSFont { DesignTokens.fontMedium(controlSize) }
    @MainActor public var chromeTabRegularFont: NSFont { DesignTokens.fontSmall(chromeTabSize) }
    @MainActor public var chromeTabMediumFont: NSFont { DesignTokens.fontMedium(chromeTabSize) }
    @MainActor public var listMetaFont: NSFont { DesignTokens.fontMonoDigits(listMetaSize) }
    @MainActor public var metaFont: NSFont { DesignTokens.fontSmall(metaSize) }
    @MainActor public var metaMonoFont: NSFont { DesignTokens.fontMonoDigits(metaSize) }
    @MainActor public var sectionFont: NSFont { DesignTokens.fontSection(sectionSize) }
    @MainActor public var groupHeaderFont: NSFont { DesignTokens.fontSection(groupHeaderSize) }
    @MainActor public var codeFont: NSFont { DesignTokens.fontMonospace(codeSize) }
    @MainActor public var microFont: NSFont { DesignTokens.fontMicro(microSize) }
    @MainActor public var microMonoFont: NSFont { DesignTokens.fontMonoDigits(microSize, weight: .medium) }

    public static let standard = TypographyScale(
        tier: .standard,
        heroTitleSize: 15.0,
        panelTitleSize: 14.0,
        bodySize: 13.0,
        sidebarItemSize: 12.5,
        controlSize: 12.0,
        chromeTabSize: 11.5,
        listMetaSize: 11.5,
        metaSize: 11.0,
        sectionSize: 10.5,
        groupHeaderSize: 11.5,
        codeSize: 10.5,
        microSize: 10.0,
        inspectorHeaderIconSize: 28,
        inspectorMetaKeyWidth: 56,
        inspectorActionBarHeight: 26,
        inspectorHeaderHeightEstimate: 34,
        inspectorMetaRowHeightEstimate: 15
    )

    public static let compact = TypographyScale(
        tier: .compact,
        heroTitleSize: 13.0,
        panelTitleSize: 12.5,
        bodySize: 12.0,
        sidebarItemSize: 11.5,
        controlSize: 11.0,
        chromeTabSize: 11.0,
        listMetaSize: 10.5,
        metaSize: 10.5,
        sectionSize: 10.0,
        groupHeaderSize: 10.5,
        codeSize: 10.0,
        microSize: 9.5,
        inspectorHeaderIconSize: 24,
        inspectorMetaKeyWidth: 50,
        inspectorActionBarHeight: 24,
        inspectorHeaderHeightEstimate: 30,
        inspectorMetaRowHeightEstimate: 14.5
    )

    public static let tight = TypographyScale(
        tier: .tight,
        heroTitleSize: 12.5,
        panelTitleSize: 12.0,
        bodySize: 11.5,
        sidebarItemSize: 11.5,
        controlSize: 11.0,
        chromeTabSize: 10.5,
        listMetaSize: 10.5,
        metaSize: 10.0,
        sectionSize: 10.0,
        groupHeaderSize: 10.5,
        codeSize: 9.5,
        microSize: 9.5,
        inspectorHeaderIconSize: 22,
        inspectorMetaKeyWidth: 46,
        inspectorActionBarHeight: 24,
        inspectorHeaderHeightEstimate: 27,
        inspectorMetaRowHeightEstimate: 14
    )
}

/// 动效速度（快 / 自然 / 关，遵循系统减少动态效果设置）。
public enum MotionSpeed: String, CaseIterable, LegacyRawValueDecodable {
    case snappy
    case natural
    case off

    public static let legacyRawValues: [String: Self] = [
        "迅捷": .snappy,
        "自然": .natural,
        "关闭": .off,
    ]

    public var localizedTitle: String {
        switch self {
        case .snappy: return GotooL10n.text("enum.motionSpeed.snappy", defaultValue: "Snappy")
        case .natural: return GotooL10n.text("enum.motionSpeed.natural", defaultValue: "Natural")
        case .off: return GotooL10n.text("enum.motionSpeed.off", defaultValue: "Off")
        }
    }

    public var baseDuration: TimeInterval {
        switch self {
        case .snappy: return 0.14
        case .natural: return 0.25
        case .off: return 0.0
        }
    }

    @MainActor
    public var effectiveDuration: TimeInterval {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            return 0.0
        }
        return baseDuration
    }
}

/// Gotoo 静态几何与排版令牌。
public enum DesignTokens {
    // MARK: - 窗口与栏宽尺度
    public static let defaultWindowSize = NSSize(width: 1240, height: 780)
    public static let minWindowSize = NSSize(width: 680, height: 420)
    public static let compactWindowWidthThreshold: CGFloat = 960
    public static let compactWindowHeightThreshold: CGFloat = 580

    public static let titleToolbarHeight: CGFloat = 40
    public static let trafficLightsClearance: CGFloat = 84
    public static let tabBarHeight: CGFloat = 32
    public static let paneHeaderHeight: CGFloat = 30
    public static let stashShelfHeight: CGFloat = 56
    public static let statusBarHeight: CGFloat = 26
    public static let paneCornerRadius: CGFloat = 10
    public static let paneGutter: CGFloat = 8
    public static let minPointerTargetSize: CGFloat = 24
    public static let compactControlGap: CGFloat = 4

    public static func clampedTextScale(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite else { return 1.0 }
        return min(2.0, max(1.0, scale))
    }

    public static func scaledDimension(_ base: CGFloat, for textScale: CGFloat) -> CGFloat {
        let s = clampedTextScale(textScale)
        return s <= 1.0 ? base : ceil(base * s)
    }

    @MainActor
    public static func scaledDimension(_ base: CGFloat) -> CGFloat {
        scaledDimension(base, for: activeTextScale)
    }

    public static func scaledRowHeight(_ base: CGFloat, for textScale: CGFloat) -> CGFloat {
        let s = clampedTextScale(textScale)
        return s <= 1.0 ? base : ceil(base * s)
    }

    @MainActor
    private static let registeredTableBaseRowHeights = NSMapTable<NSTableView, NSNumber>.weakToStrongObjects()

    @MainActor
    public static func scaledRowHeight(_ base: CGFloat) -> CGFloat {
        scaledRowHeight(base, for: activeTextScale)
    }

    /// 记录等高 `NSTableView` 的未缩放基准行高，并立即按当前字号缩放设置 `rowHeight`。
    @MainActor
    public static func configureScaledRowHeight(_ baseRowHeight: CGFloat, for tableView: NSTableView) {
        registeredTableBaseRowHeights.setObject(NSNumber(value: Double(baseRowHeight)), forKey: tableView)
        tableView.rowHeight = scaledRowHeight(baseRowHeight)
    }

    /// 读取已通过 `configureScaledRowHeight(_:for:)` 注册的基准行高。
    @MainActor
    public static func baseRowHeight(for tableView: NSTableView) -> CGFloat? {
        registeredTableBaseRowHeights.object(forKey: tableView).map { CGFloat($0.doubleValue) }
    }

    public static func scaledTitleToolbarHeight(for textScale: CGFloat) -> CGFloat {
        let s = clampedTextScale(textScale)
        return s <= 1.0 ? titleToolbarHeight : ceil(titleToolbarHeight * (1.0 + (s - 1.0) * 0.5))
    }

    public static func scaledTabBarHeight(for textScale: CGFloat) -> CGFloat {
        let s = clampedTextScale(textScale)
        return s <= 1.0 ? tabBarHeight : ceil(tabBarHeight * s)
    }

    public static func scaledStashShelfHeight(for textScale: CGFloat) -> CGFloat {
        let s = clampedTextScale(textScale)
        return s <= 1.0 ? stashShelfHeight : ceil(stashShelfHeight * s)
    }

    public static func scaledPaneHeaderHeight(for textScale: CGFloat) -> CGFloat {
        let s = clampedTextScale(textScale)
        return s <= 1.0 ? paneHeaderHeight : ceil(paneHeaderHeight * s)
    }

    public static func scaledStatusBarHeight(for textScale: CGFloat) -> CGFloat {
        let s = clampedTextScale(textScale)
        return s <= 1.0 ? statusBarHeight : ceil(statusBarHeight * s)
    }

    @MainActor public static var scaledTitleToolbarHeight: CGFloat { scaledTitleToolbarHeight(for: activeTextScale) }
    @MainActor public static var scaledTabBarHeight: CGFloat { scaledTabBarHeight(for: activeTextScale) }
    @MainActor public static var scaledStashShelfHeight: CGFloat { scaledStashShelfHeight(for: activeTextScale) }
    @MainActor public static var scaledPaneHeaderHeight: CGFloat { scaledPaneHeaderHeight(for: activeTextScale) }
    @MainActor public static var scaledStatusBarHeight: CGFloat { scaledStatusBarHeight(for: activeTextScale) }

    public static let sidebarDefaultWidth: CGFloat = 224
    public static let sidebarMinWidth: CGFloat = 180
    public static let sidebarOptimalMinWidth: CGFloat = 208
    public static let sidebarMaxWidth: CGFloat = 320
    public static let sidebarCompactRailWidth: CGFloat = 62
    public static let sidebarCompactRailSwitchThreshold: CGFloat = 132

    public static let previewDefaultWidth: CGFloat = 280
    public static let previewMinWidth: CGFloat = 220
    public static let previewCompactMinWidth: CGFloat = 208
    public static let previewCompactIconOnlyThreshold: CGFloat = 246
    public static let previewOptimalMinWidth: CGFloat = 246
    public static let previewMaxWidth: CGFloat = 460
    public static let centerMinWidth: CGFloat = 420
    public static let centerCompactMinWidth: CGFloat = 288
    public static let splitScreenAutoCompactMinWidth: CGFloat = 756
    public static let splitScreenAutoCompactMaxWidth: CGFloat = 1040

    // MARK: - 无障碍非色彩视觉提示令牌（WCAG 2.2 SC 1.4.1）

    public struct StatusSeverityCue: Equatable, Sendable {
        public let symbolName: String
        public let textPrefix: String
        public let accessibilityLabel: String

        public init(symbolName: String, textPrefix: String, accessibilityLabel: String) {
            self.symbolName = symbolName
            self.textPrefix = textPrefix
            self.accessibilityLabel = accessibilityLabel
        }
    }

    public struct TerminalStateCue: Equatable, Sendable {
        public let symbolName: String
        public let shortLabel: String
        public let tooltip: String
        public let accessibilityLabel: String

        public init(symbolName: String, shortLabel: String, tooltip: String, accessibilityLabel: String) {
            self.symbolName = symbolName
            self.shortLabel = shortLabel
            self.tooltip = tooltip
            self.accessibilityLabel = accessibilityLabel
        }
    }

    public static func statusCue(for severity: StatusSeverity) -> StatusSeverityCue {
        switch severity {
        case .info:
            return StatusSeverityCue(
                symbolName: "info.circle",
                textPrefix: "提示：",
                accessibilityLabel: "信息"
            )
        case .success:
            return StatusSeverityCue(
                symbolName: "checkmark.circle.fill",
                textPrefix: "成功：",
                accessibilityLabel: "成功"
            )
        case .error:
            return StatusSeverityCue(
                symbolName: "xmark.circle.fill",
                textPrefix: "错误：",
                accessibilityLabel: "错误"
            )
        }
    }

    public static func statusCue(for severity: StatusSeverity, category: StatusCategory) -> StatusSeverityCue {
        switch category {
        case .general, .fileOp:
            return statusCue(for: severity)
        case .remoteServer:
            switch severity {
            case .info:
                return StatusSeverityCue(
                    symbolName: "network",
                    textPrefix: "远程：",
                    accessibilityLabel: "远程连接信息"
                )
            case .success:
                return StatusSeverityCue(
                    symbolName: "bolt.horizontal.circle.fill",
                    textPrefix: "远程成功：",
                    accessibilityLabel: "远程连接成功"
                )
            case .error:
                return StatusSeverityCue(
                    symbolName: "wifi.exclamationmark",
                    textPrefix: "远程错误：",
                    accessibilityLabel: "远程连接错误"
                )
            }
        case .aiAutomation:
            switch severity {
            case .info:
                return StatusSeverityCue(
                    symbolName: "sparkles",
                    textPrefix: "AI：",
                    accessibilityLabel: "AI 自动化信息"
                )
            case .success:
                return StatusSeverityCue(
                    symbolName: "sparkles",
                    textPrefix: "AI 完成：",
                    accessibilityLabel: "AI 自动化完成"
                )
            case .error:
                return StatusSeverityCue(
                    symbolName: "exclamationmark.triangle.fill",
                    textPrefix: "AI 异常：",
                    accessibilityLabel: "AI 自动化异常"
                )
            }
        case .plugin:
            switch severity {
            case .info:
                return StatusSeverityCue(
                    symbolName: "puzzlepiece.extension",
                    textPrefix: "插件：",
                    accessibilityLabel: "插件提醒"
                )
            case .success:
                return StatusSeverityCue(
                    symbolName: "puzzlepiece.extension.fill",
                    textPrefix: "插件：",
                    accessibilityLabel: "插件提醒"
                )
            case .error:
                return StatusSeverityCue(
                    symbolName: "exclamationmark.triangle.fill",
                    textPrefix: "插件错误：",
                    accessibilityLabel: "插件错误"
                )
            }
        }
    }

    public static func terminalStateCue(isRunning: Bool, isRemote: Bool = false) -> TerminalStateCue {
        if isRunning {
            if isRemote {
                return TerminalStateCue(
                    symbolName: "network",
                    shortLabel: "远程运行中",
                    tooltip: "远程终端会话运行中",
                    accessibilityLabel: "远程终端会话运行中"
                )
            }
            return TerminalStateCue(
                symbolName: "play.circle.fill",
                shortLabel: "运行中",
                tooltip: "终端会话运行中",
                accessibilityLabel: "终端会话运行中"
            )
        }
        return TerminalStateCue(
            symbolName: "stop.circle.fill",
            shortLabel: "已结束",
            tooltip: "终端会话已结束",
            accessibilityLabel: "终端会话已结束"
        )
    }

    // MARK: - 可访问性最小点击目标
    public static let minPointerTarget: CGFloat = 24

    // MARK: - 统一边缘与内容导轨间距
    public static let windowEdgeMargin: CGFloat = 10
    public static let sidebarPillInset: CGFloat = 10
    public static let sidebarInnerPadding: CGFloat = 10
    public static let listPillInset: CGFloat = 8
    public static let listInnerPadding: CGFloat = 8

    // MARK: - 圆角刻度
    public static let radiusNone: CGFloat = 0
    public static let radiusMicro: CGFloat = 4
    public static let radiusControl: CGFloat = 6
    public static let radiusRow: CGFloat = 6
    public static let radiusPanel: CGFloat = 10
    public static let radiusCard: CGFloat = 12
    public static let radiusPill: CGFloat = 999

    // MARK: - 描边与阴影
    /// 默认模式下常规控件/胶囊/导航分组/分段选中态统一使用 `strokeHairline` (0.5pt) 细线，保持与浅底无框工具栏按钮的视觉一体性；
    /// `strokeRegular` (1.0pt) 仅用于系统「增强对比度」模式 (`isIncreasedContrast == true`)、焦点高亮环或错误警示卡片。
    /// 严禁在默认模式下将一般按钮、搜索框或分段控件描边提升至 >= 1.0pt。
    public static let strokeHairline: CGFloat = 0.5
    public static let strokeRegular: CGFloat = 1.0

    // MARK: - 排版刻度（支持系统已安装字体自定义）
    public static let preserveOwnFontIdentifier = NSUserInterfaceItemIdentifier("Gotoo.PreserveOwnFont")

    private enum FontRole: Int, Hashable {
        case ui
        case uiMonoDigits
        case monospace
    }

    private struct FontSpec: Hashable {
        let role: FontRole
        let pt10: Int
        let weightRaw: CGFloat
    }

    private struct FontIdentityKey: Hashable {
        let fontName: String
        let pt10: Int
        let weightRaw: CGFloat
        let hasTabularDigits: Bool
    }

    @MainActor public private(set) static var activeUIFontFamily: String = ""
    @MainActor public private(set) static var activeTerminalFontFamily: String = ""
    @MainActor public private(set) static var activeTextScale: CGFloat = 1.0
    @MainActor private static var resolvedFontCache: [FontSpec: NSFont] = [:]
    @MainActor private static var vendedFontSpecs: [FontIdentityKey: FontSpec] = [:]

    @MainActor
    public static func configureFonts(uiFontFamily: String, terminalFontFamily: String) {
        let normUI = uiFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        let normTerm = terminalFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normUI != activeUIFontFamily || normTerm != activeTerminalFontFamily else { return }
        activeUIFontFamily = normUI
        activeTerminalFontFamily = normTerm
        resolvedFontCache.removeAll(keepingCapacity: true)
    }

    @MainActor
    public static func configureTextScale(_ scale: CGFloat) {
        let clamped = clampedTextScale(scale)
        guard abs(clamped - activeTextScale) > 0.0001 else { return }
        activeTextScale = clamped
        resolvedFontCache.removeAll(keepingCapacity: true)
    }

    @MainActor
    private static func fontIdentityKey(for font: NSFont) -> FontIdentityKey {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let weightRaw = (traits?[.weight] as? CGFloat) ?? 0
        let features = font.fontDescriptor.object(forKey: .featureSettings) as? [[NSFontDescriptor.FeatureKey: Any]]
        let hasTabular =
            features?.contains { feat in
                (feat[.typeIdentifier] as? Int) == kNumberSpacingType && (feat[.selectorIdentifier] as? Int) == kMonospacedNumbersSelector
            } ?? false
        return FontIdentityKey(
            fontName: font.fontName,
            pt10: Int(round(font.pointSize * 10)),
            weightRaw: weightRaw,
            hasTabularDigits: hasTabular
        )
    }

    @MainActor
    private static func vendedFont(role: FontRole, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let pt10 = max(10, Int(round(size * 10)))
        let spec = FontSpec(role: role, pt10: pt10, weightRaw: weight.rawValue)
        if let hit = resolvedFontCache[spec] {
            return hit
        }
        let effectiveSize = size * activeTextScale
        let font: NSFont
        switch role {
        case .ui:
            font = SystemFontCatalog.resolveFont(
                familyName: activeUIFontFamily,
                size: effectiveSize,
                weight: weight,
                monospacedFallback: false,
                tabularDigits: false
            )
        case .uiMonoDigits:
            font = SystemFontCatalog.resolveFont(
                familyName: activeUIFontFamily,
                size: effectiveSize,
                weight: weight,
                monospacedFallback: false,
                tabularDigits: true
            )
        case .monospace:
            font = SystemFontCatalog.resolveFont(
                familyName: activeTerminalFontFamily,
                size: effectiveSize,
                weight: weight,
                monospacedFallback: true,
                tabularDigits: false
            )
        }
        if resolvedFontCache.count >= 512 {
            resolvedFontCache.removeAll(keepingCapacity: true)
        }
        resolvedFontCache[spec] = font
        if vendedFontSpecs.count >= 4096 {
            vendedFontSpecs.removeAll(keepingCapacity: true)
        }
        vendedFontSpecs[fontIdentityKey(for: font)] = spec
        return font
    }

    @MainActor
    public static func fontTitle(_ size: CGFloat = 15) -> NSFont {
        vendedFont(role: .ui, size: size, weight: .semibold)
    }

    @MainActor
    public static func fontBody(_ size: CGFloat = 13) -> NSFont {
        vendedFont(role: .ui, size: size, weight: .regular)
    }

    @MainActor
    public static func fontMedium(_ size: CGFloat = 13) -> NSFont {
        vendedFont(role: .ui, size: size, weight: .medium)
    }

    @MainActor
    public static func fontSection(_ size: CGFloat = 10.5) -> NSFont {
        vendedFont(role: .ui, size: size, weight: .semibold)
    }

    @MainActor
    public static func fontSmall(_ size: CGFloat = 11) -> NSFont {
        vendedFont(role: .ui, size: size, weight: .regular)
    }

    @MainActor
    public static func fontMicro(_ size: CGFloat = 10) -> NSFont {
        vendedFont(role: .ui, size: size, weight: .medium)
    }

    @MainActor
    public static func fontMonoDigits(_ size: CGFloat = 11.5, weight: NSFont.Weight = .regular) -> NSFont {
        vendedFont(role: .uiMonoDigits, size: size, weight: weight)
    }

    @MainActor
    public static func fontMonospace(_ size: CGFloat = 11.5, weight: NSFont.Weight = .regular) -> NSFont {
        vendedFont(role: .monospace, size: size, weight: weight)
    }

    @MainActor
    public static func remappedFont(from font: NSFont) -> NSFont {
        let key = fontIdentityKey(for: font)
        if let spec = vendedFontSpecs[key] {
            return vendedFont(role: spec.role, size: CGFloat(spec.pt10) / 10.0, weight: NSFont.Weight(rawValue: spec.weightRaw))
        }
        let isMono = font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace)
        let role: FontRole = isMono ? .monospace : (key.hasTabularDigits ? .uiMonoDigits : .ui)
        let weight = NSFont.Weight(rawValue: key.weightRaw)
        return vendedFont(role: role, size: font.pointSize, weight: weight)
    }

    /// 递归刷新视图树中由 `DesignTokens` 分发的控件字体，跳过 `preserveOwnFontIdentifier` 与终端画布自身视图。
    @MainActor
    public static func refreshFonts(in rootView: NSView) {
        if rootView.identifier == preserveOwnFontIdentifier || rootView is TerminalCanvasView {
            return
        }
        var didChangeFont = false

        if let tf = rootView as? NSTextField {
            if let cur = tf.font {
                let next = remappedFont(from: cur)
                if next != cur {
                    tf.font = next
                    didChangeFont = true
                }
            }
            if let ph = tf.placeholderAttributedString, ph.length > 0 {
                let mutable = NSMutableAttributedString(attributedString: ph)
                var changed = false
                mutable.enumerateAttribute(.font, in: NSRange(location: 0, length: mutable.length), options: []) { val, range, _ in
                    if let f = val as? NSFont {
                        let next = remappedFont(from: f)
                        if next != f {
                            mutable.addAttribute(.font, value: next, range: range)
                            changed = true
                        }
                    }
                }
                if changed {
                    tf.placeholderAttributedString = mutable
                    didChangeFont = true
                }
            }
        } else if let btn = rootView as? NSButton {
            if let cur = btn.font {
                let next = remappedFont(from: cur)
                if next != cur {
                    btn.font = next
                    didChangeFont = true
                }
            }
        } else if let tv = rootView as? NSTextView {
            if let cur = tv.font {
                let next = remappedFont(from: cur)
                if next != cur {
                    tv.font = next
                    didChangeFont = true
                }
            }
            if let typingFont = tv.typingAttributes[.font] as? NSFont {
                let next = remappedFont(from: typingFont)
                if next != typingFont {
                    tv.typingAttributes[.font] = next
                    didChangeFont = true
                }
            }
            if let storage = tv.textStorage, storage.length > 0 {
                storage.beginEditing()
                storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length), options: []) { val, range, _ in
                    if let f = val as? NSFont {
                        let next = remappedFont(from: f)
                        if next != f {
                            storage.addAttribute(.font, value: next, range: range)
                            didChangeFont = true
                        }
                    }
                }
                storage.endEditing()
            }
        } else if let cb = rootView as? GotooCheckBox {
            let next = remappedFont(from: cb.titleFont)
            if next != cb.titleFont {
                cb.titleFont = next
                didChangeFont = true
            }
        } else if let table = rootView as? NSTableView {
            if let baseHeight = baseRowHeight(for: table) {
                table.rowHeight = scaledRowHeight(baseHeight)
            }
            table.headerView?.needsDisplay = true
            let rowCount = table.numberOfRows
            if rowCount > 0 {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rowCount))
            }
            table.enumerateAvailableRowViews { rowView, _ in
                rowView.needsLayout = true
                for col in 0..<rowView.numberOfColumns {
                    (rowView.view(atColumn: col) as? NSView)?.needsLayout = true
                }
            }
            table.needsLayout = true
        }

        if let responsive = rootView as? any TextScaleResponsive {
            responsive.applyTextScale()
        }

        for sub in rootView.subviews {
            refreshFonts(in: sub)
        }
        if didChangeFont {
            rootView.invalidateIntrinsicContentSize()
            rootView.needsLayout = true
        }
        rootView.needsDisplay = true
    }

    public static func typography(for tier: TypographyTier) -> TypographyScale {
        switch tier {
        case .standard: return .standard
        case .compact: return .compact
        case .tight: return .tight
        }
    }
}

/// 顶栏与底栏按「中栏｜右栏」严格分区的几何边界（均在 `rightColumnView` 坐标系下）。
public struct ColumnBarSplitMetrics: Equatable, Sendable {
    public let centerMinX: CGFloat
    public let centerMaxX: CGFloat
    public let rightMinX: CGFloat?
    public let rightMaxX: CGFloat?

    public var hasRightColumn: Bool {
        rightMinX != nil && rightMaxX != nil
    }

    public init(centerMinX: CGFloat, centerMaxX: CGFloat, rightMinX: CGFloat?, rightMaxX: CGFloat?) {
        self.centerMinX = centerMinX
        self.centerMaxX = centerMaxX
        self.rightMinX = rightMinX
        self.rightMaxX = rightMaxX
    }
}

/// 窗格右下角与冗余状态过滤共享的项目计数格式化器。
@MainActor
public enum PaneItemCountFormatter {
    public static func format(totalCount: Int, selectedEntries: [FileEntry]) -> String {
        if selectedEntries.isEmpty {
            return "\(totalCount) 项"
        }
        let bytes = selectedEntries.compactMap(\.fileSize).reduce(0, +)
        if bytes > 0 {
            let sizeStr = FileSizeFormatter.formatCompact(bytes)
            return "\(totalCount) 项 · 已选 \(selectedEntries.count) 项 · \(sizeStr)"
        }
        return "\(totalCount) 项 · 已选 \(selectedEntries.count) 项"
    }
}

/// 所有响应文本缩放实时切换的视图、面板与窗口控制器统一协议。
@MainActor
public protocol TextScaleResponsive: AnyObject {
    func applyTextScale()
}

/// 所有响应主题实时切换的窗口控制器与组件统一协议。
@MainActor
public protocol GotooThemeable: AnyObject {
    func applyTheme()
}

@MainActor
public extension GotooThemeable {
    func registerForThemeUpdates() {
        GotooThemeRegistry.shared.register(self)
    }
}

/// 弱引用主题注册表：自动追踪活跃的次级 `GotooThemeable` 窗口控制器并在 `.theme` 变更时统一刷新主题与字体，不强引用已关闭窗口。
@MainActor
public final class GotooThemeRegistry {
    public static let shared = GotooThemeRegistry()

    private struct WeakBox {
        weak var value: (any GotooThemeable)?
    }

    private var entries: [ObjectIdentifier: WeakBox] = [:]

    private init() {}

    public func register(_ target: any GotooThemeable) {
        compact()
        entries[ObjectIdentifier(target)] = WeakBox(value: target)
    }

    public func unregister(_ target: any GotooThemeable) {
        entries.removeValue(forKey: ObjectIdentifier(target))
    }

    public var activeTargets: [any GotooThemeable] {
        compact()
        return entries.values.compactMap(\.value)
    }

    public func applyThemeToAll(refreshFonts: Bool = true) {
        let targets = activeTargets
        for target in targets {
            target.applyTheme()
            if refreshFonts {
                if let wc = target as? NSWindowController,
                    let rootView = wc.window?.contentView
                {
                    DesignTokens.refreshFonts(in: rootView)
                } else if let win = target as? NSWindow,
                    let rootView = win.contentView
                {
                    DesignTokens.refreshFonts(in: rootView)
                } else if let vc = target as? NSViewController,
                    let rootView = vc.viewIfLoaded
                {
                    DesignTokens.refreshFonts(in: rootView)
                }
            }
        }
    }

    private func compact() {
        entries = entries.filter { $0.value.value != nil }
    }
}

/// 三层颜色派生后的完整主题色板。
public struct ResolvedTheme: Sendable {
    public let preset: ThemePreset
    public let isDark: Bool
    public let isIncreasedContrast: Bool
    public let differentiateWithoutColor: Bool

    public let windowBackground: NSColor
    public let sidebarBackground: NSColor
    public let sidebarBackgroundInactive: NSColor
    public let canvasBackground: NSColor
    public let surfaceBackground: NSColor
    public let surfaceRaised: NSColor
    public let inputBackground: NSColor
    public let toolbarBackground: NSColor
    public let tabBarBackground: NSColor
    public let statusBarBackground: NSColor

    public let hairline: NSColor
    public let strokeStrong: NSColor
    public let sheetInnerStroke: NSColor
    public let sheetOuterStroke: NSColor
    public let paneInactiveDim: NSColor
    public let paneBorderOuter: NSColor
    public let paneInnerRim: NSColor
    public let paneShadowOpacity: Float
    public let tabTrackBackground: NSColor
    /// 默认模式下 (`isIncreasedContrast == false`) 与 `controlBorder` 一样保持低透明度细腻边缘，
    /// 严禁强制套用 WCAG >= 3:1 深色外框；高对比度 (>= 3:1) 边框仅限系统「增强对比度」模式与 `accent` 焦点环。
    public let tabActiveBorder: NSColor

    public let inkPrimary: NSColor
    public let inkSecondary: NSColor
    public let inkTertiary: NSColor
    public let sidebarSectionTitle: NSColor

    public let accent: NSColor
    public let accentSoft: NSColor
    public let accentForeground: NSColor

    /// 交互控件状态均由前景色 + 低 alpha 派生（macOS 原生浅色扁平填充 + `strokeHairline` 细腻低透明描边）。
    /// 设计契约：默认模式下禁止对 `controlBorder` / `controlBorderHover` / `tabActiveBorder` 强制混合 >= 3:1 深色边框，
    /// 以免与工具栏浅底无框按钮产生割裂感；仅在 `isIncreasedContrast == true` 时启用强对比边框。
    public let controlBg: NSColor
    public let controlHover: NSColor
    public let controlPressed: NSColor
    public let controlBorder: NSColor
    public let controlBorderHover: NSColor
    public let controlBorderDisabled: NSColor

    public let sliderTrack: NSColor
    public let sliderTrackDisabled: NSColor
    public let progressTrack: NSColor
    public let sliderKnobFill: NSColor
    public let sliderKnobFillDisabled: NSColor
    public let sliderKnobStroke: NSColor
    public let shadowColor: NSColor

    public let rowHover: NSColor
    public let rowSelected: NSColor
    public let rowSelectedUnfocused: NSColor
    public let sidebarSelected: NSColor

    public let danger: NSColor
    public let dangerForeground: NSColor
    public let success: NSColor
    public let warning: NSColor
    public let searchHit: NSColor

    public var appearance: NSAppearance {
        NSAppearance(named: isDark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
    }

    public func indicatorColor(for tone: GotooIndicatorTone) -> NSColor {
        switch tone {
        case .none: return .clear
        case .accent: return accent
        case .success: return success
        case .warning: return warning
        case .danger: return danger
        case .neutral: return inkSecondary
        }
    }

    public func indicatorForegroundColor(for tone: GotooIndicatorTone) -> NSColor {
        switch tone {
        case .none: return inkPrimary
        case .accent: return accentForeground
        case .danger: return dangerForeground
        case .success, .warning: return isDark ? NSColor(hex: 0x081321) : .white
        case .neutral: return surfaceRaised
        }
    }

    public func overriding(
        preset: ThemePreset? = nil,
        isDark: Bool? = nil,
        isIncreasedContrast: Bool? = nil,
        differentiateWithoutColor: Bool? = nil,
        windowBackground: NSColor? = nil,
        sidebarBackground: NSColor? = nil,
        sidebarBackgroundInactive: NSColor? = nil,
        canvasBackground: NSColor? = nil,
        surfaceBackground: NSColor? = nil,
        surfaceRaised: NSColor? = nil,
        inputBackground: NSColor? = nil,
        toolbarBackground: NSColor? = nil,
        tabBarBackground: NSColor? = nil,
        statusBarBackground: NSColor? = nil,
        hairline: NSColor? = nil,
        strokeStrong: NSColor? = nil,
        sheetInnerStroke: NSColor? = nil,
        sheetOuterStroke: NSColor? = nil,
        paneInactiveDim: NSColor? = nil,
        paneBorderOuter: NSColor? = nil,
        paneInnerRim: NSColor? = nil,
        paneShadowOpacity: Float? = nil,
        tabTrackBackground: NSColor? = nil,
        tabActiveBorder: NSColor? = nil,
        inkPrimary: NSColor? = nil,
        inkSecondary: NSColor? = nil,
        inkTertiary: NSColor? = nil,
        sidebarSectionTitle: NSColor? = nil,
        accent: NSColor? = nil,
        accentSoft: NSColor? = nil,
        accentForeground: NSColor? = nil,
        controlBg: NSColor? = nil,
        controlHover: NSColor? = nil,
        controlPressed: NSColor? = nil,
        controlBorder: NSColor? = nil,
        controlBorderHover: NSColor? = nil,
        controlBorderDisabled: NSColor? = nil,
        sliderTrack: NSColor? = nil,
        sliderTrackDisabled: NSColor? = nil,
        progressTrack: NSColor? = nil,
        sliderKnobFill: NSColor? = nil,
        sliderKnobFillDisabled: NSColor? = nil,
        sliderKnobStroke: NSColor? = nil,
        shadowColor: NSColor? = nil,
        rowHover: NSColor? = nil,
        rowSelected: NSColor? = nil,
        rowSelectedUnfocused: NSColor? = nil,
        sidebarSelected: NSColor? = nil,
        danger: NSColor? = nil,
        dangerForeground: NSColor? = nil,
        success: NSColor? = nil,
        warning: NSColor? = nil,
        searchHit: NSColor? = nil
    ) -> ResolvedTheme {
        ResolvedTheme(
            preset: preset ?? self.preset,
            isDark: isDark ?? self.isDark,
            isIncreasedContrast: isIncreasedContrast ?? self.isIncreasedContrast,
            differentiateWithoutColor: differentiateWithoutColor ?? self.differentiateWithoutColor,
            windowBackground: windowBackground ?? self.windowBackground,
            sidebarBackground: sidebarBackground ?? self.sidebarBackground,
            sidebarBackgroundInactive: sidebarBackgroundInactive ?? self.sidebarBackgroundInactive,
            canvasBackground: canvasBackground ?? self.canvasBackground,
            surfaceBackground: surfaceBackground ?? self.surfaceBackground,
            surfaceRaised: surfaceRaised ?? self.surfaceRaised,
            inputBackground: inputBackground ?? self.inputBackground,
            toolbarBackground: toolbarBackground ?? self.toolbarBackground,
            tabBarBackground: tabBarBackground ?? self.tabBarBackground,
            statusBarBackground: statusBarBackground ?? self.statusBarBackground,
            hairline: hairline ?? self.hairline,
            strokeStrong: strokeStrong ?? self.strokeStrong,
            sheetInnerStroke: sheetInnerStroke ?? self.sheetInnerStroke,
            sheetOuterStroke: sheetOuterStroke ?? self.sheetOuterStroke,
            paneInactiveDim: paneInactiveDim ?? self.paneInactiveDim,
            paneBorderOuter: paneBorderOuter ?? self.paneBorderOuter,
            paneInnerRim: paneInnerRim ?? self.paneInnerRim,
            paneShadowOpacity: paneShadowOpacity ?? self.paneShadowOpacity,
            tabTrackBackground: tabTrackBackground ?? self.tabTrackBackground,
            tabActiveBorder: tabActiveBorder ?? self.tabActiveBorder,
            inkPrimary: inkPrimary ?? self.inkPrimary,
            inkSecondary: inkSecondary ?? self.inkSecondary,
            inkTertiary: inkTertiary ?? self.inkTertiary,
            sidebarSectionTitle: sidebarSectionTitle ?? self.sidebarSectionTitle,
            accent: accent ?? self.accent,
            accentSoft: accentSoft ?? self.accentSoft,
            accentForeground: accentForeground ?? self.accentForeground,
            controlBg: controlBg ?? self.controlBg,
            controlHover: controlHover ?? self.controlHover,
            controlPressed: controlPressed ?? self.controlPressed,
            controlBorder: controlBorder ?? self.controlBorder,
            controlBorderHover: controlBorderHover ?? self.controlBorderHover,
            controlBorderDisabled: controlBorderDisabled ?? self.controlBorderDisabled,
            sliderTrack: sliderTrack ?? self.sliderTrack,
            sliderTrackDisabled: sliderTrackDisabled ?? self.sliderTrackDisabled,
            progressTrack: progressTrack ?? self.progressTrack,
            sliderKnobFill: sliderKnobFill ?? self.sliderKnobFill,
            sliderKnobFillDisabled: sliderKnobFillDisabled ?? self.sliderKnobFillDisabled,
            sliderKnobStroke: sliderKnobStroke ?? self.sliderKnobStroke,
            shadowColor: shadowColor ?? self.shadowColor,
            rowHover: rowHover ?? self.rowHover,
            rowSelected: rowSelected ?? self.rowSelected,
            rowSelectedUnfocused: rowSelectedUnfocused ?? self.rowSelectedUnfocused,
            sidebarSelected: sidebarSelected ?? self.sidebarSelected,
            danger: danger ?? self.danger,
            dangerForeground: dangerForeground ?? self.dangerForeground,
            success: success ?? self.success,
            warning: warning ?? self.warning,
            searchHit: searchHit ?? self.searchHit
        )
    }

    public init(
        preset: ThemePreset,
        isDark: Bool,
        isIncreasedContrast: Bool = false,
        differentiateWithoutColor: Bool = false,
        windowBackground: NSColor,
        sidebarBackground: NSColor,
        sidebarBackgroundInactive: NSColor,
        canvasBackground: NSColor,
        surfaceBackground: NSColor,
        surfaceRaised: NSColor,
        inputBackground: NSColor? = nil,
        toolbarBackground: NSColor,
        tabBarBackground: NSColor,
        statusBarBackground: NSColor,
        hairline: NSColor,
        strokeStrong: NSColor,
        sheetInnerStroke: NSColor,
        sheetOuterStroke: NSColor,
        paneInactiveDim: NSColor,
        paneBorderOuter: NSColor,
        paneInnerRim: NSColor,
        paneShadowOpacity: Float,
        tabTrackBackground: NSColor,
        tabActiveBorder: NSColor,
        inkPrimary: NSColor,
        inkSecondary: NSColor,
        inkTertiary: NSColor,
        sidebarSectionTitle: NSColor,
        accent: NSColor,
        accentSoft: NSColor,
        accentForeground: NSColor,
        controlBg: NSColor,
        controlHover: NSColor,
        controlPressed: NSColor,
        controlBorder: NSColor? = nil,
        controlBorderHover: NSColor? = nil,
        controlBorderDisabled: NSColor? = nil,
        sliderTrack: NSColor? = nil,
        sliderTrackDisabled: NSColor? = nil,
        progressTrack: NSColor? = nil,
        sliderKnobFill: NSColor? = nil,
        sliderKnobFillDisabled: NSColor? = nil,
        sliderKnobStroke: NSColor? = nil,
        shadowColor: NSColor? = nil,
        rowHover: NSColor,
        rowSelected: NSColor,
        rowSelectedUnfocused: NSColor,
        sidebarSelected: NSColor,
        danger: NSColor,
        dangerForeground: NSColor? = nil,
        success: NSColor,
        warning: NSColor,
        searchHit: NSColor
    ) {
        let resolvedInputBg = inputBackground ?? (isDark ? controlBg : surfaceRaised)
        let resolvedControlBorder = controlBorder ?? (isDark ? hairline : inkPrimary.withAlphaComponent(0.13))
        let resolvedControlBorderHover = controlBorderHover ?? (isDark ? strokeStrong : inkPrimary.withAlphaComponent(0.18))
        let resolvedControlBorderDisabled = controlBorderDisabled ?? (isDark ? hairline.scalingAlpha(by: 0.65) : inkPrimary.withAlphaComponent(0.08))
        let resolvedSliderTrack = sliderTrack ?? inkPrimary.withAlphaComponent(isDark ? 0.22 : 0.16)
        let resolvedSliderTrackDisabled = sliderTrackDisabled ?? inkPrimary.withAlphaComponent(isDark ? 0.18 : 0.12)
        let baseProgressTrack = progressTrack ?? controlBg.composited(over: surfaceRaised)
        let resolvedProgressTrack = baseProgressTrack.blendedToEnsureContrast(
            over: surfaceRaised,
            minimumRatio: 3.0,
            target: inkPrimary.composited(over: surfaceRaised)
        )
        let resolvedSliderKnobFill = sliderKnobFill ?? (isDark ? inkPrimary : resolvedInputBg)
        let resolvedSliderKnobFillDisabled = sliderKnobFillDisabled ?? (isDark ? surfaceRaised : surfaceBackground)
        let resolvedSliderKnobStroke = sliderKnobStroke ?? inkPrimary.withAlphaComponent(isDark ? 0.35 : 0.24)
        let resolvedShadowColor = shadowColor ?? (isDark ? NSColor(hex: 0x000000) : inkPrimary.withAlphaComponent(1.0))
        let resolvedDangerForeground = dangerForeground ?? accentForeground

        self.preset = preset
        self.isDark = isDark
        self.isIncreasedContrast = isIncreasedContrast
        self.differentiateWithoutColor = differentiateWithoutColor
        self.windowBackground = windowBackground
        self.sidebarBackground = sidebarBackground
        self.sidebarBackgroundInactive = sidebarBackgroundInactive
        self.canvasBackground = canvasBackground
        self.surfaceBackground = surfaceBackground
        self.surfaceRaised = surfaceRaised
        self.inputBackground = resolvedInputBg
        self.toolbarBackground = toolbarBackground
        self.tabBarBackground = tabBarBackground
        self.statusBarBackground = statusBarBackground
        self.hairline = hairline
        self.strokeStrong = strokeStrong
        self.sheetInnerStroke = sheetInnerStroke
        self.sheetOuterStroke = sheetOuterStroke
        self.paneInactiveDim = paneInactiveDim
        self.paneBorderOuter = paneBorderOuter
        self.paneInnerRim = paneInnerRim
        self.paneShadowOpacity = paneShadowOpacity
        self.tabTrackBackground = tabTrackBackground
        self.tabActiveBorder = tabActiveBorder
        self.inkPrimary = inkPrimary
        self.inkSecondary = inkSecondary
        self.inkTertiary = inkTertiary
        self.sidebarSectionTitle = sidebarSectionTitle
        self.accent = accent
        self.accentSoft = accentSoft
        self.accentForeground = accentForeground
        self.controlBg = controlBg
        self.controlHover = controlHover
        self.controlPressed = controlPressed
        self.controlBorder = resolvedControlBorder
        self.controlBorderHover = resolvedControlBorderHover
        self.controlBorderDisabled = resolvedControlBorderDisabled
        self.sliderTrack = resolvedSliderTrack
        self.sliderTrackDisabled = resolvedSliderTrackDisabled
        self.progressTrack = resolvedProgressTrack
        self.sliderKnobFill = resolvedSliderKnobFill
        self.sliderKnobFillDisabled = resolvedSliderKnobFillDisabled
        self.sliderKnobStroke = resolvedSliderKnobStroke
        self.shadowColor = resolvedShadowColor
        self.rowHover = rowHover
        self.rowSelected = rowSelected
        self.rowSelectedUnfocused = rowSelectedUnfocused
        self.sidebarSelected = sidebarSelected
        self.danger = danger
        self.dangerForeground = resolvedDangerForeground
        self.success = success
        self.warning = warning
        self.searchHit = searchHit
    }

    @MainActor
    public static func resolve(preset: ThemePreset, appearanceMode: AppearanceMode) -> ResolvedTheme {
        let isDark = appearanceMode.effectiveIsDark()
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let differentiateWithoutColor = NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
        return resolve(
            preset: preset,
            isDark: isDark,
            increasedContrast: increasedContrast,
            differentiateWithoutColor: differentiateWithoutColor
        )
    }

    public static func resolve(
        preset: ThemePreset,
        isDark: Bool,
        increasedContrast: Bool = false,
        differentiateWithoutColor: Bool = false
    ) -> ResolvedTheme {
        let base: ResolvedTheme
        switch (preset, isDark) {
        case (.classic, false):
            let ink = NSColor(hex: 0x091321, alpha: 0.90)
            let accent = NSColor(hex: 0x1E6AE5)
            base = ResolvedTheme(
                preset: preset, isDark: false,
                windowBackground: NSColor(hex: 0xF2F4F7),
                sidebarBackground: NSColor(hex: 0xF2F4F7),
                sidebarBackgroundInactive: NSColor(hex: 0xF6F7F9),
                canvasBackground: NSColor(hex: 0xFFFFFF),
                surfaceBackground: NSColor(hex: 0xF8F9FB),
                surfaceRaised: NSColor(hex: 0xFFFFFF),
                inputBackground: NSColor(hex: 0xFCFDFE),
                toolbarBackground: NSColor(hex: 0xF2F4F7),
                tabBarBackground: NSColor(hex: 0xF2F4F7),
                statusBarBackground: NSColor(hex: 0xF2F4F7),
                hairline: NSColor(white: 0, alpha: 0.08),
                strokeStrong: NSColor(white: 0, alpha: 0.14),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.022),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.045,
                tabTrackBackground: ink.withAlphaComponent(0.05),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: NSColor(hex: 0x0D1521, alpha: 0.94),
                inkSecondary: NSColor(hex: 0x555E6B),
                inkTertiary: NSColor(hex: 0x676F7C),
                sidebarSectionTitle: NSColor(hex: 0x646C79),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.14),
                accentForeground: .white,
                controlBg: ink.withAlphaComponent(0.035),
                controlHover: ink.withAlphaComponent(0.07),
                controlPressed: ink.withAlphaComponent(0.11),
                rowHover: ink.withAlphaComponent(0.038),
                rowSelected: NSColor(hex: 0xCEE0FF),
                rowSelectedUnfocused: NSColor(hex: 0xE7EAED),
                sidebarSelected: NSColor(hex: 0xDDE0E5),
                danger: NSColor(hex: 0xCF222E),
                success: NSColor(hex: 0x1A7F37),
                warning: NSColor(hex: 0x9A6700),
                searchHit: NSColor(hex: 0xFFCC00, alpha: 0.38)
            )

        case (.classic, true):
            let ink = NSColor(hex: 0xF4F8FF, alpha: 0.94)
            let accent = NSColor(hex: 0x5B9AFF)
            base = ResolvedTheme(
                preset: preset, isDark: true,
                windowBackground: NSColor(hex: 0x1B1E22),
                sidebarBackground: NSColor(hex: 0x1B1E22),
                sidebarBackgroundInactive: NSColor(hex: 0x1F2225),
                canvasBackground: NSColor(hex: 0x262B32),
                surfaceBackground: NSColor(hex: 0x22262C),
                surfaceRaised: NSColor(hex: 0x30363E),
                toolbarBackground: NSColor(hex: 0x1B1E22),
                tabBarBackground: NSColor(hex: 0x1B1E22),
                statusBarBackground: NSColor(hex: 0x1B1E22),
                hairline: NSColor(white: 1, alpha: 0.08),
                strokeStrong: NSColor(white: 1, alpha: 0.16),
                sheetInnerStroke: NSColor(white: 1, alpha: 0.09),
                sheetOuterStroke: NSColor(white: 0, alpha: 0.85),
                paneInactiveDim: NSColor(white: 0, alpha: 0.14),
                paneBorderOuter: NSColor(white: 0, alpha: 0.52),
                paneInnerRim: NSColor(white: 1, alpha: 0.075),
                paneShadowOpacity: 0.22,
                tabTrackBackground: NSColor(white: 1, alpha: 0.05),
                tabActiveBorder: NSColor(white: 1, alpha: 0.11),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0xF4F8FF, alpha: 0.72),
                inkTertiary: NSColor(hex: 0xEFF6FF, alpha: 0.56),
                sidebarSectionTitle: NSColor(hex: 0x8D96A4),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.20),
                accentForeground: NSColor(hex: 0x081321),
                controlBg: ink.withAlphaComponent(0.05),
                controlHover: ink.withAlphaComponent(0.09),
                controlPressed: ink.withAlphaComponent(0.14),
                rowHover: ink.withAlphaComponent(0.045),
                rowSelected: NSColor(hex: 0x2B497E),
                rowSelectedUnfocused: NSColor(hex: 0x3D4249),
                sidebarSelected: NSColor(hex: 0x3A3C3F),
                danger: NSColor(hex: 0xFF6B63),
                success: NSColor(hex: 0x3FB950),
                warning: NSColor(hex: 0xD29922),
                searchHit: NSColor(hex: 0xFFD60A, alpha: 0.28)
            )

        case (.nordic, false):
            let ink = NSColor(hex: 0x202328)
            let accent = NSColor(hex: 0x0B60ED)
            base = ResolvedTheme(
                preset: preset, isDark: false,
                windowBackground: NSColor(hex: 0xEFF1F5),
                sidebarBackground: NSColor(hex: 0xEFF1F5),
                sidebarBackgroundInactive: NSColor(hex: 0xF3F5F8),
                canvasBackground: NSColor(hex: 0xFFFFFF),
                surfaceBackground: NSColor(hex: 0xF6F7F9),
                surfaceRaised: NSColor(hex: 0xFFFFFF),
                inputBackground: NSColor(hex: 0xFAFBFD),
                toolbarBackground: NSColor(hex: 0xEFF1F5),
                tabBarBackground: NSColor(hex: 0xEFF1F5),
                statusBarBackground: NSColor(hex: 0xEFF1F5),
                hairline: NSColor(hex: 0xDFE2E7),
                strokeStrong: NSColor(hex: 0xCFD2D6),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.022),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.045,
                tabTrackBackground: ink.withAlphaComponent(0.048),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x575D66),
                inkTertiary: NSColor(hex: 0x676D77),
                sidebarSectionTitle: NSColor(hex: 0x636973),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.13),
                accentForeground: .white,
                controlBg: ink.withAlphaComponent(0.03),
                controlHover: ink.withAlphaComponent(0.06),
                controlPressed: ink.withAlphaComponent(0.10),
                rowHover: ink.withAlphaComponent(0.04),
                rowSelected: accent.withAlphaComponent(0.15),
                rowSelectedUnfocused: ink.withAlphaComponent(0.075),
                sidebarSelected: ink.withAlphaComponent(0.085),
                danger: NSColor(hex: 0xC6242C),
                success: NSColor(hex: 0x14661E),
                warning: NSColor(hex: 0x995C00),
                searchHit: NSColor(hex: 0xFFCC00, alpha: 0.38)
            )

        case (.nordic, true):
            let ink = NSColor(hex: 0xE7EDF3)
            let accent = NSColor(hex: 0x5B95FF)
            base = ResolvedTheme(
                preset: preset, isDark: true,
                windowBackground: NSColor(hex: 0x0A0C10),
                sidebarBackground: NSColor(hex: 0x0A0C10),
                sidebarBackgroundInactive: NSColor(hex: 0x0E1117),
                canvasBackground: NSColor(hex: 0x11151C),
                surfaceBackground: NSColor(hex: 0x161B24),
                surfaceRaised: NSColor(hex: 0x1E2531),
                toolbarBackground: NSColor(hex: 0x0A0C10),
                tabBarBackground: NSColor(hex: 0x0A0C10),
                statusBarBackground: NSColor(hex: 0x0A0C10),
                hairline: NSColor(hex: 0x252D3A),
                strokeStrong: NSColor(hex: 0x3A4350),
                sheetInnerStroke: NSColor(white: 1, alpha: 0.08),
                sheetOuterStroke: NSColor(white: 0, alpha: 0.85),
                paneInactiveDim: NSColor(white: 0, alpha: 0.20),
                paneBorderOuter: NSColor(white: 0, alpha: 0.58),
                paneInnerRim: NSColor(white: 1, alpha: 0.075),
                paneShadowOpacity: 0.24,
                tabTrackBackground: NSColor(white: 1, alpha: 0.05),
                tabActiveBorder: NSColor(white: 1, alpha: 0.11),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x96A0AB),
                inkTertiary: NSColor(hex: 0x8D97A5),
                sidebarSectionTitle: NSColor(hex: 0x87919E),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.22),
                accentForeground: NSColor(hex: 0x08101C),
                controlBg: ink.withAlphaComponent(0.04),
                controlHover: ink.withAlphaComponent(0.08),
                controlPressed: ink.withAlphaComponent(0.13),
                rowHover: ink.withAlphaComponent(0.05),
                rowSelected: accent.withAlphaComponent(0.28),
                rowSelectedUnfocused: ink.withAlphaComponent(0.10),
                sidebarSelected: ink.withAlphaComponent(0.11),
                danger: NSColor(hex: 0xFF7368),
                success: NSColor(hex: 0x46BE3F),
                warning: NSColor(hex: 0xCF9923),
                searchHit: NSColor(hex: 0xFFD60A, alpha: 0.28)
            )

        case (.neutral, false):
            let ink = NSColor(hex: 0x1A1A1A)
            let accent = NSColor(hex: 0x006CE6)
            base = ResolvedTheme(
                preset: preset, isDark: false,
                windowBackground: NSColor(hex: 0xEFEFF2),
                sidebarBackground: NSColor(hex: 0xEFEFF2),
                sidebarBackgroundInactive: NSColor(hex: 0xF5F5F7),
                canvasBackground: NSColor(hex: 0xFFFFFF),
                surfaceBackground: NSColor(hex: 0xF9F9FB),
                surfaceRaised: NSColor(hex: 0xFFFFFF),
                toolbarBackground: NSColor(hex: 0xEFEFF2),
                tabBarBackground: NSColor(hex: 0xEFEFF2),
                statusBarBackground: NSColor(hex: 0xEFEFF2),
                hairline: NSColor(white: 0, alpha: 0.07),
                strokeStrong: NSColor(white: 0, alpha: 0.15),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.020),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.045,
                tabTrackBackground: ink.withAlphaComponent(0.045),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x58585C),
                inkTertiary: NSColor(hex: 0x68686E),
                sidebarSectionTitle: NSColor(hex: 0x636369),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.12),
                accentForeground: .white,
                controlBg: NSColor(white: 0, alpha: 0.045),
                controlHover: NSColor(white: 0, alpha: 0.08),
                controlPressed: NSColor(white: 0, alpha: 0.12),
                rowHover: NSColor(white: 0, alpha: 0.04),
                rowSelected: accent.withAlphaComponent(0.14),
                rowSelectedUnfocused: NSColor(white: 0, alpha: 0.07),
                sidebarSelected: NSColor(white: 0, alpha: 0.08),
                danger: NSColor(hex: 0xCF222E),
                success: NSColor(hex: 0x1A7F37),
                warning: NSColor(hex: 0x9A6700),
                searchHit: NSColor(hex: 0xFFCC00, alpha: 0.40)
            )

        case (.neutral, true):
            let ink = NSColor(hex: 0xEEEEEE)
            let accent = NSColor(hex: 0x4DA3FF)
            base = ResolvedTheme(
                preset: preset, isDark: true,
                windowBackground: NSColor(hex: 0x18181A),
                sidebarBackground: NSColor(hex: 0x18181A),
                sidebarBackgroundInactive: NSColor(hex: 0x1C1C1E),
                canvasBackground: NSColor(hex: 0x212124),
                surfaceBackground: NSColor(hex: 0x27272A),
                surfaceRaised: NSColor(hex: 0x343436),
                toolbarBackground: NSColor(hex: 0x18181A),
                tabBarBackground: NSColor(hex: 0x18181A),
                statusBarBackground: NSColor(hex: 0x18181A),
                hairline: NSColor(white: 1, alpha: 0.075),
                strokeStrong: NSColor(white: 1, alpha: 0.15),
                sheetInnerStroke: NSColor(white: 1, alpha: 0.09),
                sheetOuterStroke: NSColor(white: 0, alpha: 0.85),
                paneInactiveDim: NSColor(white: 0, alpha: 0.15),
                paneBorderOuter: NSColor(white: 0, alpha: 0.55),
                paneInnerRim: NSColor(white: 1, alpha: 0.075),
                paneShadowOpacity: 0.22,
                tabTrackBackground: NSColor(white: 1, alpha: 0.05),
                tabActiveBorder: NSColor(white: 1, alpha: 0.11),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0xA4A4AA),
                inkTertiary: NSColor(hex: 0x8E8E93),
                sidebarSectionTitle: NSColor(hex: 0x8E8E93),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.22),
                accentForeground: NSColor(hex: 0x0A1320),
                controlBg: NSColor(white: 1, alpha: 0.065),
                controlHover: NSColor(white: 1, alpha: 0.11),
                controlPressed: NSColor(white: 1, alpha: 0.16),
                rowHover: NSColor(white: 1, alpha: 0.05),
                rowSelected: accent.withAlphaComponent(0.26),
                rowSelectedUnfocused: NSColor(white: 1, alpha: 0.10),
                sidebarSelected: NSColor(white: 1, alpha: 0.11),
                danger: NSColor(hex: 0xFF6961),
                success: NSColor(hex: 0x3FB950),
                warning: NSColor(hex: 0xD29922),
                searchHit: NSColor(hex: 0xFFD60A, alpha: 0.30)
            )

        case (.abyssal, false):
            let ink = NSColor(hex: 0x132736)
            let accent = NSColor(hex: 0x087E68)
            base = ResolvedTheme(
                preset: preset, isDark: false,
                windowBackground: NSColor(hex: 0xE7F0F2),
                sidebarBackground: NSColor(hex: 0xE7F0F2),
                sidebarBackgroundInactive: NSColor(hex: 0xECF3F4),
                canvasBackground: NSColor(hex: 0xFFFFFF),
                surfaceBackground: NSColor(hex: 0xF4F9FA),
                surfaceRaised: NSColor(hex: 0xFFFFFF),
                inputBackground: NSColor(hex: 0xF9FCFD),
                toolbarBackground: NSColor(hex: 0xE7F0F2),
                tabBarBackground: NSColor(hex: 0xE7F0F2),
                statusBarBackground: NSColor(hex: 0xE7F0F2),
                hairline: NSColor(hex: 0xD2E0E3),
                strokeStrong: NSColor(hex: 0xB8CDD1),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.020),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.045,
                tabTrackBackground: ink.withAlphaComponent(0.05),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x475E6C),
                inkTertiary: NSColor(hex: 0x576D7B),
                sidebarSectionTitle: NSColor(hex: 0x536977),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.14),
                accentForeground: .white,
                controlBg: ink.withAlphaComponent(0.035),
                controlHover: ink.withAlphaComponent(0.065),
                controlPressed: ink.withAlphaComponent(0.105),
                rowHover: ink.withAlphaComponent(0.04),
                rowSelected: accent.withAlphaComponent(0.16),
                rowSelectedUnfocused: ink.withAlphaComponent(0.08),
                sidebarSelected: ink.withAlphaComponent(0.09),
                danger: NSColor(hex: 0xC9343A),
                success: NSColor(hex: 0x087E68),
                warning: NSColor(hex: 0x946100),
                searchHit: NSColor(hex: 0xFFCC00, alpha: 0.35)
            )

        case (.abyssal, true):
            let ink = NSColor(hex: 0xBCCCD8)
            let accent = NSColor(hex: 0x57E7C1)
            base = ResolvedTheme(
                preset: preset, isDark: true,
                windowBackground: NSColor(hex: 0x060E17),
                sidebarBackground: NSColor(hex: 0x060E17),
                sidebarBackgroundInactive: NSColor(hex: 0x08121E),
                canvasBackground: NSColor(hex: 0x0B141E),
                surfaceBackground: NSColor(hex: 0x101B27),
                surfaceRaised: NSColor(hex: 0x172331),
                toolbarBackground: NSColor(hex: 0x060E17),
                tabBarBackground: NSColor(hex: 0x060E17),
                statusBarBackground: NSColor(hex: 0x060E17),
                hairline: NSColor(hex: 0x26313D),
                strokeStrong: NSColor(hex: 0x3A4652),
                sheetInnerStroke: NSColor(white: 1, alpha: 0.08),
                sheetOuterStroke: NSColor(white: 0, alpha: 0.85),
                paneInactiveDim: NSColor(white: 0, alpha: 0.22),
                paneBorderOuter: NSColor(white: 0, alpha: 0.60),
                paneInnerRim: NSColor(white: 1, alpha: 0.075),
                paneShadowOpacity: 0.24,
                tabTrackBackground: NSColor(white: 1, alpha: 0.05),
                tabActiveBorder: NSColor(white: 1, alpha: 0.11),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x8697A4),
                inkTertiary: NSColor(hex: 0x748594),
                sidebarSectionTitle: NSColor(hex: 0x738696),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.18),
                accentForeground: NSColor(hex: 0x06101A),
                controlBg: ink.withAlphaComponent(0.045),
                controlHover: ink.withAlphaComponent(0.085),
                controlPressed: ink.withAlphaComponent(0.14),
                rowHover: ink.withAlphaComponent(0.06),
                rowSelected: NSColor(hex: 0x1A4C68),
                rowSelectedUnfocused: NSColor(hex: 0x183144),
                sidebarSelected: NSColor(hex: 0x173C52),
                danger: NSColor(hex: 0xE6706E),
                success: NSColor(hex: 0x5ACA98),
                warning: NSColor(hex: 0xD1B361),
                searchHit: NSColor(hex: 0x57E7C1, alpha: 0.22)
            )

        case (.ivory, false):
            let ink = NSColor(hex: 0x202328)
            let accent = NSColor(hex: 0x1D68E4)
            base = ResolvedTheme(
                preset: preset, isDark: false,
                windowBackground: NSColor(hex: 0xF2F0EC),
                sidebarBackground: NSColor(hex: 0xF2F0EC),
                sidebarBackgroundInactive: NSColor(hex: 0xF5F3EF),
                canvasBackground: NSColor(hex: 0xFFFFFF),
                surfaceBackground: NSColor(hex: 0xFAFBFD),
                surfaceRaised: NSColor(hex: 0xFFFFFF),
                inputBackground: NSColor(hex: 0xFCFBF8),
                toolbarBackground: NSColor(hex: 0xF2F0EC),
                tabBarBackground: NSColor(hex: 0xF2F0EC),
                statusBarBackground: NSColor(hex: 0xF2F0EC),
                hairline: NSColor(hex: 0xDFDDD8),
                strokeStrong: NSColor(hex: 0xD8D9DA),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.020),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.045,
                tabTrackBackground: ink.withAlphaComponent(0.048),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x585C62),
                inkTertiary: NSColor(hex: 0x676B71),
                sidebarSectionTitle: NSColor(hex: 0x65676B),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.13),
                accentForeground: .white,
                controlBg: ink.withAlphaComponent(0.03),
                controlHover: ink.withAlphaComponent(0.06),
                controlPressed: ink.withAlphaComponent(0.10),
                rowHover: ink.withAlphaComponent(0.04),
                rowSelected: NSColor(hex: 0xDCEAFF),
                rowSelectedUnfocused: NSColor(hex: 0xEAEAE8),
                sidebarSelected: NSColor(hex: 0xE5E3DE),
                danger: NSColor(hex: 0xB83D25),
                success: NSColor(hex: 0x348033),
                warning: NSColor(hex: 0x936700),
                searchHit: NSColor(hex: 0xFFCC00, alpha: 0.38)
            )

        case (.ivory, true):
            let ink = NSColor(hex: 0xEFECE6)
            let accent = NSColor(hex: 0x6CA4FF)
            base = ResolvedTheme(
                preset: preset, isDark: true,
                windowBackground: NSColor(hex: 0x1D1B19),
                sidebarBackground: NSColor(hex: 0x1D1B19),
                sidebarBackgroundInactive: NSColor(hex: 0x201E1C),
                canvasBackground: NSColor(hex: 0x272522),
                surfaceBackground: NSColor(hex: 0x2D2A27),
                surfaceRaised: NSColor(hex: 0x383431),
                toolbarBackground: NSColor(hex: 0x1D1B19),
                tabBarBackground: NSColor(hex: 0x1D1B19),
                statusBarBackground: NSColor(hex: 0x1D1B19),
                hairline: NSColor(white: 1, alpha: 0.09),
                strokeStrong: NSColor(white: 1, alpha: 0.17),
                sheetInnerStroke: NSColor(white: 1, alpha: 0.08),
                sheetOuterStroke: NSColor(white: 0, alpha: 0.85),
                paneInactiveDim: NSColor(white: 0, alpha: 0.16),
                paneBorderOuter: NSColor(white: 0, alpha: 0.55),
                paneInnerRim: NSColor(white: 1, alpha: 0.075),
                paneShadowOpacity: 0.22,
                tabTrackBackground: NSColor(white: 1, alpha: 0.05),
                tabActiveBorder: NSColor(white: 1, alpha: 0.11),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0xB3AEA4),
                inkTertiary: NSColor(hex: 0x979187),
                sidebarSectionTitle: NSColor(hex: 0x9A948A),
                accent: accent,
                accentSoft: accent.withAlphaComponent(0.22),
                accentForeground: NSColor(hex: 0x12100E),
                controlBg: ink.withAlphaComponent(0.05),
                controlHover: ink.withAlphaComponent(0.09),
                controlPressed: ink.withAlphaComponent(0.14),
                rowHover: ink.withAlphaComponent(0.05),
                rowSelected: accent.withAlphaComponent(0.25),
                rowSelectedUnfocused: NSColor(white: 1, alpha: 0.10),
                sidebarSelected: NSColor(white: 1, alpha: 0.11),
                danger: NSColor(hex: 0xF86B5E),
                success: NSColor(hex: 0x52C466),
                warning: NSColor(hex: 0xD9A434),
                searchHit: NSColor(hex: 0xFFD60A, alpha: 0.28)
            )
        }
        return base.applyingAccessibility(
            increasedContrast: increasedContrast,
            differentiateWithoutColor: differentiateWithoutColor
        )
    }

    private func applyingAccessibility(increasedContrast: Bool, differentiateWithoutColor: Bool) -> ResolvedTheme {
        guard increasedContrast || differentiateWithoutColor else { return self }
        if !increasedContrast {
            return overriding(
                isIncreasedContrast: false,
                differentiateWithoutColor: differentiateWithoutColor
            )
        }
        let sharpSecondary = inkSecondary.blended(withFraction: 0.45, of: inkPrimary) ?? inkPrimary
        let sharpTertiary = inkTertiary.blended(withFraction: 0.50, of: inkPrimary) ?? inkPrimary
        let sharpSection = sidebarSectionTitle.blended(withFraction: 0.45, of: inkPrimary) ?? inkPrimary
        let extremeTarget = isDark ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        func sharpenSemantic(_ color: NSColor) -> NSColor {
            let primaryBlended = color.blendedToEnsureContrast(
                over: canvasBackground,
                minimumRatio: 7.0,
                target: inkPrimary
            )
            if primaryBlended.wcagContrastRatio(over: canvasBackground) >= 7.0 {
                return primaryBlended
            }
            return primaryBlended.blendedToEnsureContrast(
                over: canvasBackground,
                minimumRatio: 7.0,
                target: extremeTarget
            )
        }
        let sharpAccent = sharpenSemantic(accent)
        let sharpDanger = sharpenSemantic(danger)
        let sharpSuccess = sharpenSemantic(success)
        let sharpWarning = sharpenSemantic(warning)
        let borderWhite: CGFloat = isDark ? 1 : 0
        return overriding(
            isIncreasedContrast: true,
            differentiateWithoutColor: differentiateWithoutColor,
            hairline: NSColor(white: borderWhite, alpha: isDark ? 0.42 : 0.44),
            strokeStrong: NSColor(white: borderWhite, alpha: isDark ? 0.56 : 0.48),
            sheetInnerStroke: NSColor(white: borderWhite, alpha: isDark ? 0.48 : 0.36),
            paneBorderOuter: NSColor(white: borderWhite, alpha: isDark ? 0.44 : 0.36),
            tabActiveBorder: NSColor(white: borderWhite, alpha: isDark ? 0.48 : 0.38),
            inkSecondary: sharpSecondary,
            inkTertiary: sharpTertiary,
            sidebarSectionTitle: sharpSection,
            accent: sharpAccent,
            controlBorder: NSColor(white: borderWhite, alpha: 0.44),
            controlBorderHover: NSColor(white: borderWhite, alpha: isDark ? 0.56 : 0.52),
            controlBorderDisabled: NSColor(white: borderWhite, alpha: 0.28),
            sliderKnobStroke: NSColor(white: borderWhite, alpha: 0.48),
            danger: sharpDanger,
            success: sharpSuccess,
            warning: sharpWarning
        )
    }

    public func surfaceColor(for surface: SemanticChipSurface) -> NSColor {
        switch surface {
        case .surfaceRaised:
            return surfaceRaised
        case .canvasBackground:
            return canvasBackground
        case .surfaceBackground:
            return surfaceBackground
        case .windowBackground:
            return windowBackground
        }
    }

    public func chipColors(
        for tone: SemanticChipTone,
        on surface: SemanticChipSurface = .surfaceRaised,
        showsDefaultHairline: Bool = false
    ) -> SemanticChipColors {
        chipColors(for: tone, over: surfaceColor(for: surface), showsDefaultHairline: showsDefaultHairline)
    }

    public func chipColors(
        for tone: SemanticChipTone,
        over surface: NSColor,
        showsDefaultHairline: Bool = false
    ) -> SemanticChipColors {
        let background: NSColor
        let rawForeground: NSColor
        switch tone {
        case .neutral:
            background = controlBg
            rawForeground = inkPrimary
        case .neutralSecondary:
            background = controlBg
            rawForeground = inkSecondary
        case .accent:
            background = accentSoft
            rawForeground = accent
        case .success:
            background = success.withAlphaComponent(isDark ? 0.18 : 0.12)
            rawForeground = success
        case .warning:
            background = warning.withAlphaComponent(isDark ? 0.18 : 0.12)
            rawForeground = warning
        case .danger:
            background = danger.withAlphaComponent(isDark ? 0.16 : 0.10)
            rawForeground = danger
        }

        let effectiveSurface = background.composited(over: surface)
        let minimumRatio: Double = isIncreasedContrast ? 7.0 : 4.5
        var foreground = rawForeground.blendedToEnsureContrast(
            over: effectiveSurface,
            minimumRatio: minimumRatio,
            target: inkPrimary
        )
        if foreground.wcagContrastRatio(over: effectiveSurface) < minimumRatio {
            let extremeTarget = isDark ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            foreground = foreground.blendedToEnsureContrast(
                over: effectiveSurface,
                minimumRatio: minimumRatio,
                target: extremeTarget
            )
        }

        let border: NSColor?
        let borderWidth: CGFloat
        if isIncreasedContrast {
            border = foreground.withAlphaComponent(isDark ? 0.78 : 0.72)
            borderWidth = DesignTokens.strokeRegular
        } else if showsDefaultHairline {
            switch tone {
            case .neutral, .neutralSecondary:
                border = hairline
            case .accent, .success, .warning, .danger:
                border = rawForeground.withAlphaComponent(isDark ? 0.28 : 0.22)
            }
            borderWidth = DesignTokens.strokeHairline
        } else {
            border = nil
            borderWidth = 0
        }

        return SemanticChipColors(
            background: background,
            foreground: foreground,
            border: border,
            borderWidth: borderWidth
        )
    }

    /// Returns `color` blended toward `inkPrimary` (and pure white/black if needed) so text
    /// achieves at least 4.5:1 WCAG contrast (or 7.0:1 in increased-contrast mode) over `background`.
    public func accessibleTextColor(_ color: NSColor, over background: NSColor) -> NSColor {
        let minimumRatio: Double = isIncreasedContrast ? 7.0 : 4.5
        var resolved = color.blendedToEnsureContrast(
            over: background,
            minimumRatio: minimumRatio,
            target: inkPrimary
        )
        if resolved.wcagContrastRatio(over: background) < minimumRatio {
            let extremeTarget =
                isDark
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
            resolved = resolved.blendedToEnsureContrast(
                over: background,
                minimumRatio: minimumRatio,
                target: extremeTarget
            )
        }
        return resolved
    }

    /// Semantic diff palette guaranteeing WCAG 2.2 >= 4.5:1 contrast (7.0:1 in increased contrast mode)
    /// for line numbers and diff markers over base and tinted diff row surfaces across all themes.
    public var diffColors: DiffThemeColors {
        let surface = surfaceBackground
        let removedBg = danger.withAlphaComponent(isDark ? 0.14 : 0.10)
        let addedBg = success.withAlphaComponent(isDark ? 0.14 : 0.10)
        let emptyBg = sidebarBackground.withAlphaComponent(0.55)
        let removedHighlight = danger.withAlphaComponent(isDark ? 0.25 : 0.22)
        let addedHighlight = success.withAlphaComponent(isDark ? 0.25 : 0.22)

        let effectiveAdded = addedBg.composited(over: surface)
        let effectiveRemoved = removedBg.composited(over: surface)
        let minimumRatio: Double = isIncreasedContrast ? 7.0 : 4.5
        let extremeTarget =
            isDark
            ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

        func ensureContrast(_ color: NSColor, over background: NSColor) -> NSColor {
            var resolved = color.blendedToEnsureContrast(
                over: background,
                minimumRatio: minimumRatio,
                target: inkPrimary
            )
            if resolved.wcagContrastRatio(over: background) < minimumRatio {
                resolved = resolved.blendedToEnsureContrast(
                    over: background,
                    minimumRatio: minimumRatio,
                    target: extremeTarget
                )
            }
            return resolved
        }

        let baseLineNumber = ensureContrast(inkSecondary, over: surface)
        let addedLineNumber = ensureContrast(inkSecondary, over: effectiveAdded)
        let removedLineNumber = ensureContrast(inkSecondary, over: effectiveRemoved)
        let addedMarker = ensureContrast(success, over: effectiveAdded)
        let removedMarker = ensureContrast(danger, over: effectiveRemoved)

        return DiffThemeColors(
            lineNumber: baseLineNumber,
            lineNumberOnAdded: addedLineNumber,
            lineNumberOnRemoved: removedLineNumber,
            addedBackground: addedBg,
            removedBackground: removedBg,
            emptyBackground: emptyBg,
            addedHighlight: addedHighlight,
            removedHighlight: removedHighlight,
            addedMarker: addedMarker,
            removedMarker: removedMarker,
            unchangedMarker: baseLineNumber
        )
    }
}

public struct DiffThemeColors: Sendable {
    public let lineNumber: NSColor
    public let lineNumberOnAdded: NSColor
    public let lineNumberOnRemoved: NSColor
    public let addedBackground: NSColor
    public let removedBackground: NSColor
    public let emptyBackground: NSColor
    public let addedHighlight: NSColor
    public let removedHighlight: NSColor
    public let addedMarker: NSColor
    public let removedMarker: NSColor
    public let unchangedMarker: NSColor

    public init(
        lineNumber: NSColor,
        lineNumberOnAdded: NSColor,
        lineNumberOnRemoved: NSColor,
        addedBackground: NSColor,
        removedBackground: NSColor,
        emptyBackground: NSColor,
        addedHighlight: NSColor,
        removedHighlight: NSColor,
        addedMarker: NSColor,
        removedMarker: NSColor,
        unchangedMarker: NSColor
    ) {
        self.lineNumber = lineNumber
        self.lineNumberOnAdded = lineNumberOnAdded
        self.lineNumberOnRemoved = lineNumberOnRemoved
        self.addedBackground = addedBackground
        self.removedBackground = removedBackground
        self.emptyBackground = emptyBackground
        self.addedHighlight = addedHighlight
        self.removedHighlight = removedHighlight
        self.addedMarker = addedMarker
        self.removedMarker = removedMarker
        self.unchangedMarker = unchangedMarker
    }
}

public enum SemanticChipTone: Sendable, CaseIterable {
    case neutral
    case neutralSecondary
    case accent
    case success
    case warning
    case danger
}

public enum SemanticChipSurface: Sendable, CaseIterable {
    case surfaceRaised
    case canvasBackground
    case surfaceBackground
    case windowBackground
}

public struct SemanticChipColors: Sendable {
    public let background: NSColor
    public let foreground: NSColor
    public let border: NSColor?
    public let borderWidth: CGFloat

    public init(background: NSColor, foreground: NSColor, border: NSColor?, borderWidth: CGFloat) {
        self.background = background
        self.foreground = foreground
        self.border = border
        self.borderWidth = borderWidth
    }
}

public extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    func scalingAlpha(by factor: CGFloat) -> NSColor {
        withAlphaComponent(alphaComponent * factor)
    }

    private var srgbComponents: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let c = usingColorSpace(.sRGB) ?? self
        return (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
    }

    private func srgbRelativeLuminance() -> Double {
        func linear(_ x: CGFloat) -> Double {
            let v = Double(max(0, min(1, x)))
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let c = srgbComponents
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    func composited(over background: NSColor) -> NSColor {
        let f = srgbComponents
        let b = background.srgbComponents
        let a = f.a
        return NSColor(
            srgbRed: f.r * a + b.r * (1 - a),
            green: f.g * a + b.g * (1 - a),
            blue: f.b * a + b.b * (1 - a),
            alpha: 1.0
        )
    }

    func wcagContrastRatio(over background: NSColor) -> Double {
        let bg = background.usingColorSpace(.sRGB) ?? background
        let fg = composited(over: bg)
        let l1 = fg.srgbRelativeLuminance()
        let l2 = bg.srgbRelativeLuminance()
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func blendedToEnsureContrast(over background: NSColor, minimumRatio: Double = 4.5, target: NSColor) -> NSColor {
        if wcagContrastRatio(over: background) >= minimumRatio {
            return self
        }
        for step in 1...10 {
            let frac = CGFloat(step) * 0.1
            let candidate = blended(withFraction: frac, of: target) ?? target
            if candidate.wcagContrastRatio(over: background) >= minimumRatio {
                return candidate
            }
        }
        return target
    }
}

/// 跨版本浮层表面：macOS 26+ 使用选择性原生 `NSGlassEffectView`（遵循「降低透明度」设置与偏好开关），
/// 旧系统或无障碍模式优雅降级为双层描边高对比实色表面。
@MainActor
public final class FloatingSurfaceView: NSView {
    public let innerContentView = NSView(frame: .zero)
    private let fallbackSurface = NSView(frame: .zero)
    private var glassHostView: NSView?

    public var cornerRadius: CGFloat = DesignTokens.radiusCard {
        didSet { updateCorners() }
    }
    public var isInteractiveGlass: Bool = false
    public private(set) var isUsingLiquidGlass: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        fallbackSurface.wantsLayer = true
        innerContentView.wantsLayer = true
        addSubview(fallbackSurface)
        fallbackSurface.addSubview(innerContentView)
        innerContentView.autoresizingMask = [.width, .height]
        fallbackSurface.autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        fallbackSurface.frame = bounds
        if let glassHostView, !glassHostView.isHidden {
            glassHostView.frame = bounds
            glassHostView.layoutSubtreeIfNeeded()
        } else {
            innerContentView.frame = fallbackSurface.bounds
        }
    }

    private func updateCorners() {
        fallbackSurface.layer?.cornerRadius = cornerRadius
        if #available(macOS 26.0, *), let gv = glassHostView as? NSGlassEffectView {
            gv.cornerRadius = cornerRadius
        }
    }

    public func applyAppearance(theme: ResolvedTheme, useLiquidGlass: Bool) {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast || theme.isIncreasedContrast
        let isSnapshot = ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] != nil
        let enableGlass = useLiquidGlass && !reduceTransparency && !increaseContrast && !isSnapshot
        isUsingLiquidGlass = false

        if #available(macOS 26.0, *), enableGlass {
            let gv: NSGlassEffectView
            if let existing = glassHostView as? NSGlassEffectView {
                gv = existing
            } else {
                gv = NSGlassEffectView(frame: bounds)
                gv.autoresizingMask = [.width, .height]
                addSubview(gv)
                glassHostView = gv
            }
            gv.isHidden = false
            gv.style = .regular
            gv.cornerRadius = cornerRadius
            gv.tintColor = theme.surfaceRaised.withAlphaComponent(theme.isDark ? 0.32 : 0.42)
            if #available(macOS 27.0, *) {
                let selector = NSSelectorFromString("setEffectIsInteractive:")
                if gv.responds(to: selector) {
                    gv.setValue(isInteractiveGlass, forKey: "effectIsInteractive")
                }
            }
            let isHostedInGlass = (gv.contentView === innerContentView) && innerContentView.isDescendant(of: gv)
            if !isHostedInGlass {
                if gv.contentView === innerContentView {
                    gv.contentView = nil
                }
                innerContentView.removeFromSuperview()
                gv.contentView = innerContentView
            }
            fallbackSurface.isHidden = true
            isUsingLiquidGlass = true
            gv.frame = bounds
            gv.layoutSubtreeIfNeeded()
            return
        }

        if #available(macOS 26.0, *), let gv = glassHostView as? NSGlassEffectView {
            gv.isHidden = true
            if gv.contentView === innerContentView {
                gv.contentView = nil
            }
        } else {
            glassHostView?.isHidden = true
        }
        fallbackSurface.isHidden = false
        if innerContentView.superview !== fallbackSurface {
            innerContentView.removeFromSuperview()
            innerContentView.translatesAutoresizingMaskIntoConstraints = true
            innerContentView.autoresizingMask = [.width, .height]
            fallbackSurface.addSubview(innerContentView)
        }
        fallbackSurface.layer?.cornerRadius = cornerRadius
        fallbackSurface.layer?.backgroundColor = theme.surfaceRaised.cgColor
        fallbackSurface.layer?.borderWidth = increaseContrast ? 1.5 : 1.0
        fallbackSurface.layer?.borderColor =
            (increaseContrast
            ? theme.strokeStrong
            : (theme.isDark ? theme.sheetInnerStroke : theme.strokeStrong)).cgColor
        fallbackSurface.frame = bounds
        innerContentView.frame = fallbackSurface.bounds
    }
}

/// 1.5pt 极细神经微光线：AI 后台分析或语义规划进行中平滑扫光，闲置完全隐藏。
@MainActor
public final class NeuralHairlinePulseView: NSView {
    public static let flashSuppressionDelay: TimeInterval = 0.40

    private let barLayer = CALayer()
    public private(set) var isActive: Bool = false
    public var announcementService: AccessibilityAnnouncementService = .shared
    private var pendingStartWork: AccessibilityScheduledWork?
    private var didAnnounceActiveStart: Bool = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        barLayer.opacity = 0
        layer?.addSublayer(barLayer)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layout() {
        super.layout()
        let h = max(1.5, bounds.height)
        barLayer.frame = CGRect(x: 0, y: 0, width: max(48, bounds.width * 0.28), height: h)
        if isActive {
            configure(active: true, theme: AppState.shared.resolvedTheme, motionSpeed: AppState.shared.settings.motionSpeed)
        }
    }

    public func configure(active: Bool, theme: ResolvedTheme, motionSpeed: MotionSpeed) {
        let wasActive = isActive
        isActive = active
        barLayer.backgroundColor = theme.accent.cgColor
        barLayer.removeAllAnimations()

        updateActivityAnnouncements(wasActive: wasActive, isNowActive: active)

        guard active else {
            barLayer.opacity = 0
            isHidden = true
            return
        }

        isHidden = false
        barLayer.opacity = 0.92
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || motionSpeed == .off
        guard !reduceMotion, bounds.width > 40 else {
            barLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(1.5, bounds.height))
            return
        }

        let pulseW = max(64, bounds.width * 0.25)
        barLayer.frame = CGRect(x: -pulseW, y: 0, width: pulseW, height: max(1.5, bounds.height))
        let anim = CABasicAnimation(keyPath: "position.x")
        anim.fromValue = -pulseW * 0.5
        anim.toValue = bounds.width + pulseW * 0.5
        anim.duration = motionSpeed == .snappy ? 1.15 : 1.65
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        barLayer.add(anim, forKey: "neuralSweep")
    }

    private func updateActivityAnnouncements(wasActive: Bool, isNowActive: Bool) {
        if !wasActive && isNowActive {
            pendingStartWork?.cancel()
            didAnnounceActiveStart = false
            pendingStartWork = announcementService.schedule(after: Self.flashSuppressionDelay) { [weak self] in
                guard let self, self.isActive else { return }
                self.pendingStartWork = nil
                self.didAnnounceActiveStart = true
                self.announcementService.announce(
                    "AI 后台分析已开始",
                    priority: .low,
                    channel: .aiActivity,
                    debounceInterval: 0,
                    element: self.window
                )
            }
        } else if wasActive && !isNowActive {
            pendingStartWork?.cancel()
            pendingStartWork = nil
            if didAnnounceActiveStart {
                didAnnounceActiveStart = false
                announcementService.announce(
                    "AI 后台分析已完成",
                    priority: .low,
                    channel: .aiActivity,
                    debounceInterval: 0,
                    element: window
                )
            }
        }
    }
}
