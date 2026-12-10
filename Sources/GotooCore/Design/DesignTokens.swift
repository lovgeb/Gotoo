import AppKit

/// 外观模式：跟随系统 / 浅色 / 深色。
public enum AppearanceMode: String, CaseIterable, Codable, Sendable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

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

/// 5 套内置三层语义设计令牌主题预设。
public enum ThemePreset: String, CaseIterable, Codable, Sendable {
    case classic = "经典晴蓝"
    case nordic = "北境蓝灰"
    case neutral = "纯净中性"
    case abyssal = "深海青岚"
    case ivory = "暖白象牙"

    public var subtitle: String {
        switch self {
        case .classic: return "克制表面分层与清晰焦点高亮"
        case .nordic: return "三层语义色板 · 通透蓝灰高对比"
        case .neutral: return "4px 精密网格 · 极净高对比中性色"
        case .abyssal: return "深海青绿强调 · 沉静通透层次"
        case .ivory: return "温润纸感暖白 · 高对比阅读表面"
        }
    }
}

/// 列表与侧栏密度刻度。
public enum DensityMode: String, CaseIterable, Codable, Sendable {
    case compact = "紧凑"
    case comfortable = "标准"
    case spacious = "宽松"

    public var listRowHeight: CGFloat {
        switch self {
        case .compact: return 22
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
}

/// 动效速度（快 / 自然 / 关，遵循系统减少动态效果设置）。
public enum MotionSpeed: String, CaseIterable, Codable, Sendable {
    case snappy = "迅捷"
    case natural = "自然"
    case off = "关闭"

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

    public static let titleToolbarHeight: CGFloat = 40
    public static let trafficLightsClearance: CGFloat = 84
    public static let tabBarHeight: CGFloat = 32
    public static let paneHeaderHeight: CGFloat = 30
    public static let stashShelfHeight: CGFloat = 56
    public static let statusBarHeight: CGFloat = 26
    public static let paneCornerRadius: CGFloat = 10
    public static let paneGutter: CGFloat = 8

    public static let sidebarDefaultWidth: CGFloat = 224
    public static let sidebarMinWidth: CGFloat = 180
    public static let sidebarMaxWidth: CGFloat = 320
    public static let sidebarCompactRailWidth: CGFloat = 62
    public static let sidebarCompactRailSwitchThreshold: CGFloat = 132

    public static let previewDefaultWidth: CGFloat = 280
    public static let previewMinWidth: CGFloat = 220
    public static let previewCompactMinWidth: CGFloat = 196
    public static let previewMaxWidth: CGFloat = 460
    public static let centerMinWidth: CGFloat = 420
    public static let centerCompactMinWidth: CGFloat = 300

    // MARK: - 4px 间距刻度
    public static let spacingXS: CGFloat = 4
    public static let spacingS: CGFloat = 8
    public static let spacingM: CGFloat = 12
    public static let spacingL: CGFloat = 16
    public static let spacingXL: CGFloat = 20
    public static let spacingXXL: CGFloat = 24

    // MARK: - 统一边缘与内容导轨间距
    public static let windowEdgeMargin: CGFloat = 10
    public static let sidebarPillInset: CGFloat = 10
    public static let sidebarInnerPadding: CGFloat = 10
    public static let listPillInset: CGFloat = 8
    public static let listInnerPadding: CGFloat = 8

    // MARK: - 圆角刻度
    public static let radiusControl: CGFloat = 6
    public static let radiusRow: CGFloat = 6
    public static let radiusPanel: CGFloat = 10
    public static let radiusCard: CGFloat = 12
    public static let radiusLarge: CGFloat = 16.5
    public static let radiusPill: CGFloat = 999

    // MARK: - 描边与阴影
    public static let strokeHairline: CGFloat = 0.5
    public static let strokeRegular: CGFloat = 1.0

    // MARK: - 排版刻度
    public static func fontTitle(_ size: CGFloat = 15) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .semibold)
    }

    public static func fontBody(_ size: CGFloat = 13) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .regular)
    }

    public static func fontMedium(_ size: CGFloat = 13) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .medium)
    }

    public static func fontSection(_ size: CGFloat = 10.5) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .semibold)
    }

    public static func fontSmall(_ size: CGFloat = 11) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .regular)
    }

    public static func fontMicro(_ size: CGFloat = 10) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .medium)
    }

    public static func fontMonoDigits(_ size: CGFloat = 11.5, weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

/// 三层颜色派生后的完整主题色板。
public struct ResolvedTheme: Sendable {
    public let preset: ThemePreset
    public let isDark: Bool
    public let isIncreasedContrast: Bool

    public let windowBackground: NSColor
    public let sidebarBackground: NSColor
    public let sidebarBackgroundInactive: NSColor
    public let canvasBackground: NSColor
    public let surfaceBackground: NSColor
    public let surfaceRaised: NSColor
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
    public let tabActiveBorder: NSColor

    public let inkPrimary: NSColor
    public let inkSecondary: NSColor
    public let inkTertiary: NSColor
    public let sidebarSectionTitle: NSColor

    public let accent: NSColor
    public let accentSoft: NSColor
    public let accentForeground: NSColor

    // 交互控件状态均由前景色 + 低 alpha 派生
    public let controlBg: NSColor
    public let controlHover: NSColor
    public let controlPressed: NSColor

    public let rowHover: NSColor
    public let rowSelected: NSColor
    public let rowSelectedUnfocused: NSColor
    public let sidebarSelected: NSColor

    public let danger: NSColor
    public let success: NSColor
    public let warning: NSColor
    public let searchHit: NSColor

    public var appearance: NSAppearance {
        NSAppearance(named: isDark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
    }

    public init(
        preset: ThemePreset,
        isDark: Bool,
        isIncreasedContrast: Bool = false,
        windowBackground: NSColor,
        sidebarBackground: NSColor,
        sidebarBackgroundInactive: NSColor,
        canvasBackground: NSColor,
        surfaceBackground: NSColor,
        surfaceRaised: NSColor,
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
        rowHover: NSColor,
        rowSelected: NSColor,
        rowSelectedUnfocused: NSColor,
        sidebarSelected: NSColor,
        danger: NSColor,
        success: NSColor,
        warning: NSColor,
        searchHit: NSColor
    ) {
        self.preset = preset
        self.isDark = isDark
        self.isIncreasedContrast = isIncreasedContrast
        self.windowBackground = windowBackground
        self.sidebarBackground = sidebarBackground
        self.sidebarBackgroundInactive = sidebarBackgroundInactive
        self.canvasBackground = canvasBackground
        self.surfaceBackground = surfaceBackground
        self.surfaceRaised = surfaceRaised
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
        self.rowHover = rowHover
        self.rowSelected = rowSelected
        self.rowSelectedUnfocused = rowSelectedUnfocused
        self.sidebarSelected = sidebarSelected
        self.danger = danger
        self.success = success
        self.warning = warning
        self.searchHit = searchHit
    }

    @MainActor
    public static func resolve(preset: ThemePreset, appearanceMode: AppearanceMode) -> ResolvedTheme {
        let isDark = appearanceMode.effectiveIsDark()
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return resolve(preset: preset, isDark: isDark, increasedContrast: increasedContrast)
    }

    public static func resolve(preset: ThemePreset, isDark: Bool, increasedContrast: Bool = false) -> ResolvedTheme {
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
                toolbarBackground: NSColor(hex: 0xF2F4F7),
                tabBarBackground: NSColor(hex: 0xF2F4F7),
                statusBarBackground: NSColor(hex: 0xF2F4F7),
                hairline: NSColor(white: 0, alpha: 0.08),
                strokeStrong: NSColor(white: 0, alpha: 0.14),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.025),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.065,
                tabTrackBackground: ink.withAlphaComponent(0.05),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x091321, alpha: 0.72),
                inkTertiary: NSColor(hex: 0x091321, alpha: 0.60),
                sidebarSectionTitle: NSColor(hex: 0x636973),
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
                paneShadowOpacity: 0.28,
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
                toolbarBackground: NSColor(hex: 0xEFF1F5),
                tabBarBackground: NSColor(hex: 0xEFF1F5),
                statusBarBackground: NSColor(hex: 0xEFF1F5),
                hairline: NSColor(hex: 0xDFE2E7),
                strokeStrong: NSColor(hex: 0xCFD2D6),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.024),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.065,
                tabTrackBackground: ink.withAlphaComponent(0.048),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x5E6268),
                inkTertiary: NSColor(hex: 0x666A70),
                sidebarSectionTitle: NSColor(hex: 0x63676E),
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
                paneShadowOpacity: 0.30,
                tabTrackBackground: NSColor(white: 1, alpha: 0.05),
                tabActiveBorder: NSColor(white: 1, alpha: 0.11),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x96A0AB),
                inkTertiary: NSColor(hex: 0x7D8793),
                sidebarSectionTitle: NSColor(hex: 0x7A8490),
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
                paneInactiveDim: NSColor(white: 0, alpha: 0.022),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.06,
                tabTrackBackground: ink.withAlphaComponent(0.045),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x5C5C5E),
                inkTertiary: NSColor(hex: 0x68686D),
                sidebarSectionTitle: NSColor(hex: 0x636366),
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
                paneShadowOpacity: 0.28,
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
                toolbarBackground: NSColor(hex: 0xE7F0F2),
                tabBarBackground: NSColor(hex: 0xE7F0F2),
                statusBarBackground: NSColor(hex: 0xE7F0F2),
                hairline: NSColor(hex: 0xD2E0E3),
                strokeStrong: NSColor(hex: 0xB8CDD1),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.022),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.065,
                tabTrackBackground: ink.withAlphaComponent(0.05),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x455E6E),
                inkTertiary: NSColor(hex: 0x526A79),
                sidebarSectionTitle: NSColor(hex: 0x526B7A),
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
                paneShadowOpacity: 0.32,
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
                toolbarBackground: NSColor(hex: 0xF2F0EC),
                tabBarBackground: NSColor(hex: 0xF2F0EC),
                statusBarBackground: NSColor(hex: 0xF2F0EC),
                hairline: NSColor(hex: 0xDFDDD8),
                strokeStrong: NSColor(hex: 0xD8D9DA),
                sheetInnerStroke: NSColor.clear,
                sheetOuterStroke: NSColor(white: 0, alpha: 0.12),
                paneInactiveDim: NSColor(white: 0, alpha: 0.022),
                paneBorderOuter: NSColor(white: 0, alpha: 0.08),
                paneInnerRim: NSColor(white: 1, alpha: 0.65),
                paneShadowOpacity: 0.065,
                tabTrackBackground: ink.withAlphaComponent(0.048),
                tabActiveBorder: NSColor(white: 0, alpha: 0.09),
                inkPrimary: ink,
                inkSecondary: NSColor(hex: 0x575C63),
                inkTertiary: NSColor(hex: 0x676A6F),
                sidebarSectionTitle: NSColor(hex: 0x66645F),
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
                paneShadowOpacity: 0.28,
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
        return increasedContrast ? base.withIncreasedContrast() : base
    }

    private func withIncreasedContrast() -> ResolvedTheme {
        let sharpSecondary = inkSecondary.blended(withFraction: 0.45, of: inkPrimary) ?? inkPrimary
        let sharpTertiary = inkTertiary.blended(withFraction: 0.50, of: inkPrimary) ?? inkPrimary
        let sharpSection = sidebarSectionTitle.blended(withFraction: 0.45, of: inkPrimary) ?? inkPrimary
        let borderWhite: CGFloat = isDark ? 1 : 0
        return ResolvedTheme(
            preset: preset,
            isDark: isDark,
            isIncreasedContrast: true,
            windowBackground: windowBackground,
            sidebarBackground: sidebarBackground,
            sidebarBackgroundInactive: sidebarBackgroundInactive,
            canvasBackground: canvasBackground,
            surfaceBackground: surfaceBackground,
            surfaceRaised: surfaceRaised,
            toolbarBackground: toolbarBackground,
            tabBarBackground: tabBarBackground,
            statusBarBackground: statusBarBackground,
            hairline: NSColor(white: borderWhite, alpha: isDark ? 0.36 : 0.30),
            strokeStrong: NSColor(white: borderWhite, alpha: isDark ? 0.56 : 0.48),
            sheetInnerStroke: NSColor(white: borderWhite, alpha: isDark ? 0.48 : 0.36),
            sheetOuterStroke: sheetOuterStroke,
            paneInactiveDim: paneInactiveDim,
            paneBorderOuter: NSColor(white: borderWhite, alpha: isDark ? 0.44 : 0.36),
            paneInnerRim: paneInnerRim,
            paneShadowOpacity: paneShadowOpacity,
            tabTrackBackground: tabTrackBackground,
            tabActiveBorder: NSColor(white: borderWhite, alpha: isDark ? 0.48 : 0.38),
            inkPrimary: inkPrimary,
            inkSecondary: sharpSecondary,
            inkTertiary: sharpTertiary,
            sidebarSectionTitle: sharpSection,
            accent: accent,
            accentSoft: accentSoft,
            accentForeground: accentForeground,
            controlBg: controlBg,
            controlHover: controlHover,
            controlPressed: controlPressed,
            rowHover: rowHover,
            rowSelected: rowSelected,
            rowSelectedUnfocused: rowSelectedUnfocused,
            sidebarSelected: sidebarSelected,
            danger: danger,
            success: success,
            warning: warning,
            searchHit: searchHit
        )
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
            innerContentView.frame = glassHostView.bounds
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
                gv.effectIsInteractive = isInteractiveGlass
            }
            if innerContentView.superview !== gv.contentView {
                innerContentView.removeFromSuperview()
                gv.contentView = innerContentView
            }
            fallbackSurface.isHidden = true
            isUsingLiquidGlass = true
            gv.frame = bounds
            innerContentView.frame = gv.bounds
            return
        }

        glassHostView?.isHidden = true
        fallbackSurface.isHidden = false
        if innerContentView.superview !== fallbackSurface {
            innerContentView.removeFromSuperview()
            fallbackSurface.addSubview(innerContentView)
        }
        fallbackSurface.layer?.cornerRadius = cornerRadius
        fallbackSurface.layer?.backgroundColor = theme.surfaceRaised.cgColor
        fallbackSurface.layer?.borderWidth = increaseContrast ? 1.5 : 1.0
        fallbackSurface.layer?.borderColor = (increaseContrast
            ? theme.strokeStrong
            : (theme.isDark ? theme.sheetInnerStroke : theme.strokeStrong)).cgColor
        fallbackSurface.frame = bounds
        innerContentView.frame = fallbackSurface.bounds
    }
}

/// 1.5pt 极细神经微光线：AI 后台分析或语义规划进行中平滑扫光，闲置完全隐藏。
@MainActor
public final class NeuralHairlinePulseView: NSView {
    private let barLayer = CALayer()
    public private(set) var isActive: Bool = false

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
        isActive = active
        barLayer.backgroundColor = theme.accent.cgColor
        barLayer.removeAllAnimations()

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
}
