import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import os

/// Pure value sRGB color triple safe to pass across Swift 6 concurrency domains.
public struct HomeBackgroundRGB: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = min(1, max(0, r))
        self.g = min(1, max(0, g))
        self.b = min(1, max(0, b))
    }

    public init(hex: UInt32) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1.0)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1.0)
    }

    public func blended(with other: HomeBackgroundRGB, fraction: Double) -> HomeBackgroundRGB {
        let t = min(1, max(0, fraction))
        return HomeBackgroundRGB(
            r: r * (1 - t) + other.r * t,
            g: g * (1 - t) + other.g * t,
            b: b * (1 - t) + other.b * t
        )
    }
}

/// Procedural linear gradient definition for a built-in Home background preset.
public struct HomeGradientSpec: Equatable, Sendable {
    public let stops: [HomeBackgroundRGB]
    public let angleDegrees: Double

    public init(stops: [HomeBackgroundRGB], angleDegrees: Double) {
        self.stops = stops
        self.angleDegrees = angleDegrees
    }

    public var averageRGB: HomeBackgroundRGB {
        guard !stops.isEmpty else { return HomeBackgroundRGB(r: 0.5, g: 0.5, b: 0.5) }
        var rSum = 0.0
        var gSum = 0.0
        var bSum = 0.0
        for stop in stops {
            rSum += stop.r
            gSum += stop.g
            bSum += stop.b
        }
        let count = Double(stops.count)
        return HomeBackgroundRGB(r: rSum / count, g: gSum / count, b: bSum / count)
    }
}

/// Sampled average and worst-case luminance RGB values from a backdrop image.
public struct HomeBackdropColorSample: Equatable, Sendable {
    public let averageRGB: HomeBackgroundRGB
    public let brightestRGB: HomeBackgroundRGB
    public let darkestRGB: HomeBackgroundRGB

    public init(
        averageRGB: HomeBackgroundRGB,
        brightestRGB: HomeBackgroundRGB,
        darkestRGB: HomeBackgroundRGB
    ) {
        self.averageRGB = averageRGB
        self.brightestRGB = brightestRGB
        self.darkestRGB = darkestRGB
    }
}

/// Downscaled, optionally blurred custom wallpaper image ready for rendering on `@MainActor`.
public struct HomeCustomImageResult: Sendable {
    public let cgImage: CGImage
    public let averageRGB: HomeBackgroundRGB
    public let brightestRGB: HomeBackgroundRGB
    public let darkestRGB: HomeBackgroundRGB

    public init(
        cgImage: CGImage,
        averageRGB: HomeBackgroundRGB,
        brightestRGB: HomeBackgroundRGB? = nil,
        darkestRGB: HomeBackgroundRGB? = nil
    ) {
        self.cgImage = cgImage
        self.averageRGB = averageRGB
        self.brightestRGB = brightestRGB ?? averageRGB
        self.darkestRGB = darkestRGB ?? averageRGB
    }
}

/// Contrast-resolved surface tokens for Home cards and chrome over the active backdrop.
public struct HomeSurfaceStyle: Sendable {
    public let usesFrostedCards: Bool
    public let isDarkBackdrop: Bool
    public let backdropLuminance: Double
    public let backdropRepresentativeColor: NSColor
    public let cardTintColor: NSColor
    public let cardEffectiveSurfaceColor: NSColor
    public let cardBorderColor: NSColor
    public let cardBorderWidth: CGFloat
    public let inkPrimary: NSColor
    public let inkSecondary: NSColor
    public let inkTertiary: NSColor
    public let accent: NSColor
    public let visualEffectMaterial: NSVisualEffectView.Material
    public let visualEffectAppearanceName: NSAppearance.Name
    public let surfaceTheme: ResolvedTheme
}

/// Contrast-resolved frosted backdrop tokens for `SidebarView` when matched to the Home background.
public struct SidebarBackdropStyle: Sendable {
    public let isMatched: Bool
    public let isDarkBackdrop: Bool
    public let backdropLuminance: Double
    public let visualEffectMaterial: NSVisualEffectView.Material
    public let visualEffectAppearanceName: NSAppearance.Name
    public let tintColor: NSColor
    public let effectiveSurfaceColor: NSColor
    public let bottomFadeScrimColor: NSColor
    public let inkPrimary: NSColor
    public let inkSecondary: NSColor
    public let inkTertiary: NSColor
    public let sectionTitleColor: NSColor
    public let accent: NSColor
    public let surfaceTheme: ResolvedTheme
}

/// Procedural CoreGraphics gradient definitions, off-main-thread custom image downscaling/blur,
/// and automatic WCAG contrast calculation for the Home start surface.
public enum HomeBackgroundRenderer {

    public static let defaultMaxCustomImagePixels: Int = 1920

    public static func gradientSpec(for preset: HomeBackgroundPreset) -> HomeGradientSpec {
        switch preset {
        case .aurora:
            return HomeGradientSpec(
                stops: [
                    HomeBackgroundRGB(hex: 0x0D1F33),
                    HomeBackgroundRGB(hex: 0x164E63),
                    HomeBackgroundRGB(hex: 0x1E3A5F),
                ],
                angleDegrees: 135
            )
        case .nordicMist:
            return HomeGradientSpec(
                stops: [
                    HomeBackgroundRGB(hex: 0xE6EEF5),
                    HomeBackgroundRGB(hex: 0xDCE7F2),
                    HomeBackgroundRGB(hex: 0xEEF3F8),
                ],
                angleDegrees: 145
            )
        case .duskHorizon:
            return HomeGradientSpec(
                stops: [
                    HomeBackgroundRGB(hex: 0x2B1D3D),
                    HomeBackgroundRGB(hex: 0x5B2C4F),
                    HomeBackgroundRGB(hex: 0x9A4E55),
                ],
                angleDegrees: 130
            )
        case .coastalPine:
            return HomeGradientSpec(
                stops: [
                    HomeBackgroundRGB(hex: 0x122B29),
                    HomeBackgroundRGB(hex: 0x1F4B44),
                    HomeBackgroundRGB(hex: 0x2F6659),
                ],
                angleDegrees: 140
            )
        case .warmSand:
            return HomeGradientSpec(
                stops: [
                    HomeBackgroundRGB(hex: 0xF5EDE2),
                    HomeBackgroundRGB(hex: 0xEEDFC9),
                    HomeBackgroundRGB(hex: 0xE7D5BC),
                ],
                angleDegrees: 150
            )
        case .midnightIndigo:
            return HomeGradientSpec(
                stops: [
                    HomeBackgroundRGB(hex: 0x101426),
                    HomeBackgroundRGB(hex: 0x1B254B),
                    HomeBackgroundRGB(hex: 0x283566),
                ],
                angleDegrees: 125
            )
        }
    }

    public static func relativeLuminance(of rgb: HomeBackgroundRGB) -> Double {
        func linear(_ value: Double) -> Double {
            let clamped = min(1, max(0, value))
            return clamped <= 0.03928 ? clamped / 12.92 : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
    }

    public static func relativeLuminance(of color: NSColor) -> Double {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        return relativeLuminance(
            of: HomeBackgroundRGB(
                r: Double(srgb.redComponent),
                g: Double(srgb.greenComponent),
                b: Double(srgb.blueComponent)
            )
        )
    }

    /// Computes the representative sRGB color of the active background (including custom image tint scrim).
    public static func effectiveBackdropRGB(
        for config: HomeBackgroundConfig,
        customImageLoaded: Bool,
        customAverageRGB: HomeBackgroundRGB?
    ) -> HomeBackgroundRGB? {
        switch config.mode {
        case .none:
            return nil
        case .gradient:
            return gradientSpec(for: config.preset).averageRGB
        case .customImage:
            guard customImageLoaded, let average = customAverageRGB else { return nil }
            let scrimOpacity = HomeBackgroundConfig.clampTintOpacity(config.tintOpacity)
            let isDarkImage = relativeLuminance(of: average) < 0.45
            let scrimColor = isDarkImage ? HomeBackgroundRGB(r: 0, g: 0, b: 0) : HomeBackgroundRGB(r: 1, g: 1, b: 1)
            return average.blended(with: scrimColor, fraction: scrimOpacity)
        }
    }

    private static func effectiveBackdropExtremes(
        for config: HomeBackgroundConfig,
        customImageLoaded: Bool,
        customAverageRGB: HomeBackgroundRGB?,
        customBrightestRGB: HomeBackgroundRGB?,
        customDarkestRGB: HomeBackgroundRGB?
    ) -> (brightest: HomeBackgroundRGB, darkest: HomeBackgroundRGB)? {
        switch config.mode {
        case .none:
            return nil
        case .gradient:
            let stops = gradientSpec(for: config.preset).stops
            guard let first = stops.first else { return nil }
            var brightest = first
            var darkest = first
            var maxLum = relativeLuminance(of: first)
            var minLum = maxLum
            for stop in stops.dropFirst() {
                let lum = relativeLuminance(of: stop)
                if lum > maxLum {
                    maxLum = lum
                    brightest = stop
                }
                if lum < minLum {
                    minLum = lum
                    darkest = stop
                }
            }
            return (brightest, darkest)
        case .customImage:
            guard customImageLoaded, let average = customAverageRGB else { return nil }
            let scrimOpacity = HomeBackgroundConfig.clampTintOpacity(config.tintOpacity)
            let isDarkImage = relativeLuminance(of: average) < 0.45
            let scrimColor = isDarkImage ? HomeBackgroundRGB(r: 0, g: 0, b: 0) : HomeBackgroundRGB(r: 1, g: 1, b: 1)
            let brightest = (customBrightestRGB ?? average).blended(with: scrimColor, fraction: scrimOpacity)
            let darkest = (customDarkestRGB ?? average).blended(with: scrimColor, fraction: scrimOpacity)
            return (brightest, darkest)
        }
    }

    /// Resolves frosted card materials, contrast-safe ink colors, and hairline/increased-contrast borders.
    public static func resolveSurfaceStyle(
        baseTheme: ResolvedTheme,
        config: HomeBackgroundConfig,
        customImageLoaded: Bool,
        customAverageRGB: HomeBackgroundRGB?,
        customBrightestRGB: HomeBackgroundRGB? = nil,
        customDarkestRGB: HomeBackgroundRGB? = nil
    ) -> HomeSurfaceStyle {
        let cardBorderWidth = baseTheme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        guard
            let backdropRGB = effectiveBackdropRGB(
                for: config,
                customImageLoaded: customImageLoaded,
                customAverageRGB: customAverageRGB
            )
        else {
            let canvasLum = relativeLuminance(of: baseTheme.canvasBackground)
            return HomeSurfaceStyle(
                usesFrostedCards: false,
                isDarkBackdrop: baseTheme.isDark,
                backdropLuminance: canvasLum,
                backdropRepresentativeColor: baseTheme.canvasBackground,
                cardTintColor: baseTheme.surfaceBackground,
                cardEffectiveSurfaceColor: baseTheme.surfaceBackground,
                cardBorderColor: baseTheme.isIncreasedContrast ? baseTheme.strokeStrong : baseTheme.hairline,
                cardBorderWidth: cardBorderWidth,
                inkPrimary: baseTheme.inkPrimary,
                inkSecondary: baseTheme.inkSecondary,
                inkTertiary: baseTheme.inkTertiary,
                accent: baseTheme.accent,
                visualEffectMaterial: .contentBackground,
                visualEffectAppearanceName: baseTheme.isDark ? .darkAqua : .aqua,
                surfaceTheme: baseTheme
            )
        }

        let backdropLum = relativeLuminance(of: backdropRGB)
        let isDarkBackdrop = backdropLum < 0.42
        let backdropColor = backdropRGB.nsColor

        let extremes = effectiveBackdropExtremes(
            for: config,
            customImageLoaded: customImageLoaded,
            customAverageRGB: customAverageRGB,
            customBrightestRGB: customBrightestRGB,
            customDarkestRGB: customDarkestRGB
        )
        let brightestBackdropRGB = extremes?.brightest ?? backdropRGB
        let darkestBackdropRGB = extremes?.darkest ?? backdropRGB
        let worstCaseBackdropRGB = isDarkBackdrop ? brightestBackdropRGB : darkestBackdropRGB
        let luminanceSpread = max(
            0.0,
            relativeLuminance(of: brightestBackdropRGB) - relativeLuminance(of: darkestBackdropRGB)
        )

        let cardAlpha: CGFloat
        if baseTheme.isIncreasedContrast {
            cardAlpha = isDarkBackdrop ? 0.88 : 0.90
        } else {
            let baseAlpha: CGFloat = isDarkBackdrop ? 0.68 : 0.76
            let maxVarianceBoost: CGFloat = isDarkBackdrop ? 0.16 : 0.12
            let normalizedSpread = min(1.0, max(0.0, (luminanceSpread - 0.20) / 0.65))
            cardAlpha = min(
                isDarkBackdrop ? 0.86 : 0.88,
                baseAlpha + CGFloat(normalizedSpread) * maxVarianceBoost
            )
        }

        let cardTintBase = isDarkBackdrop ? NSColor(hex: 0x151A24) : NSColor(hex: 0xFFFFFF)
        let cardTintColor = cardTintBase.withAlphaComponent(cardAlpha)
        let effectiveCardBg = cardTintColor.composited(over: worstCaseBackdropRGB.nsColor)

        let targetInk = isDarkBackdrop ? NSColor(hex: 0xF8FAFC) : NSColor(hex: 0x111827)
        let primarySeed = isDarkBackdrop ? NSColor(hex: 0xF3F6FA) : NSColor(hex: 0x131922)
        let secondarySeed = isDarkBackdrop ? NSColor(hex: 0xCBD5E1) : NSColor(hex: 0x374151)
        let tertiarySeed = isDarkBackdrop ? NSColor(hex: 0x9CA3AF) : NSColor(hex: 0x4B5563)

        let minPrimaryRatio = baseTheme.isIncreasedContrast ? 7.0 : 4.5
        let minSecondaryRatio = baseTheme.isIncreasedContrast ? 4.5 : 4.5
        let inkPrimary = primarySeed.blendedToEnsureContrast(
            over: effectiveCardBg,
            minimumRatio: minPrimaryRatio,
            target: targetInk
        )
        let inkSecondary = secondarySeed.blendedToEnsureContrast(
            over: effectiveCardBg,
            minimumRatio: minSecondaryRatio,
            target: targetInk
        )
        let inkTertiary = tertiarySeed.blendedToEnsureContrast(
            over: effectiveCardBg,
            minimumRatio: 4.5,
            target: targetInk
        )
        let polarityTheme = ResolvedTheme.resolve(
            preset: baseTheme.preset,
            isDark: isDarkBackdrop,
            increasedContrast: baseTheme.isIncreasedContrast,
            differentiateWithoutColor: baseTheme.differentiateWithoutColor
        )
        let accent = polarityTheme.accent.blendedToEnsureContrast(
            over: effectiveCardBg,
            minimumRatio: 3.0,
            target: targetInk
        )
        let surfaceTheme = ResolvedTheme(
            preset: polarityTheme.preset,
            isDark: polarityTheme.isDark,
            isIncreasedContrast: polarityTheme.isIncreasedContrast,
            differentiateWithoutColor: polarityTheme.differentiateWithoutColor,
            windowBackground: polarityTheme.windowBackground,
            sidebarBackground: polarityTheme.sidebarBackground,
            sidebarBackgroundInactive: polarityTheme.sidebarBackgroundInactive,
            canvasBackground: polarityTheme.canvasBackground,
            surfaceBackground: polarityTheme.surfaceBackground,
            surfaceRaised: polarityTheme.surfaceRaised,
            inputBackground: polarityTheme.inputBackground,
            toolbarBackground: polarityTheme.toolbarBackground,
            tabBarBackground: polarityTheme.tabBarBackground,
            statusBarBackground: polarityTheme.statusBarBackground,
            hairline: polarityTheme.hairline,
            strokeStrong: polarityTheme.strokeStrong,
            sheetInnerStroke: polarityTheme.sheetInnerStroke,
            sheetOuterStroke: polarityTheme.sheetOuterStroke,
            paneInactiveDim: polarityTheme.paneInactiveDim,
            paneBorderOuter: polarityTheme.paneBorderOuter,
            paneInnerRim: polarityTheme.paneInnerRim,
            paneShadowOpacity: polarityTheme.paneShadowOpacity,
            tabTrackBackground: polarityTheme.tabTrackBackground,
            tabActiveBorder: polarityTheme.tabActiveBorder,
            inkPrimary: inkPrimary,
            inkSecondary: inkSecondary,
            inkTertiary: inkTertiary,
            sidebarSectionTitle: polarityTheme.sidebarSectionTitle,
            accent: accent,
            accentSoft: polarityTheme.accentSoft,
            accentForeground: polarityTheme.accentForeground,
            controlBg: polarityTheme.controlBg,
            controlHover: polarityTheme.controlHover,
            controlPressed: polarityTheme.controlPressed,
            controlBorder: polarityTheme.controlBorder,
            controlBorderHover: polarityTheme.controlBorderHover,
            controlBorderDisabled: polarityTheme.controlBorderDisabled,
            sliderTrack: polarityTheme.sliderTrack,
            sliderTrackDisabled: polarityTheme.sliderTrackDisabled,
            progressTrack: polarityTheme.progressTrack,
            sliderKnobFill: polarityTheme.sliderKnobFill,
            sliderKnobFillDisabled: polarityTheme.sliderKnobFillDisabled,
            sliderKnobStroke: polarityTheme.sliderKnobStroke,
            shadowColor: polarityTheme.shadowColor,
            rowHover: polarityTheme.rowHover,
            rowSelected: polarityTheme.rowSelected,
            rowSelectedUnfocused: polarityTheme.rowSelectedUnfocused,
            sidebarSelected: polarityTheme.sidebarSelected,
            danger: polarityTheme.danger,
            dangerForeground: polarityTheme.dangerForeground,
            success: polarityTheme.success,
            warning: polarityTheme.warning,
            searchHit: polarityTheme.searchHit
        )

        let borderColor: NSColor
        if baseTheme.isIncreasedContrast {
            borderColor = (isDarkBackdrop ? NSColor.white : NSColor.black).withAlphaComponent(0.65)
        } else {
            borderColor = (isDarkBackdrop ? NSColor.white : NSColor.black).withAlphaComponent(isDarkBackdrop ? 0.16 : 0.11)
        }

        return HomeSurfaceStyle(
            usesFrostedCards: true,
            isDarkBackdrop: isDarkBackdrop,
            backdropLuminance: backdropLum,
            backdropRepresentativeColor: backdropColor,
            cardTintColor: cardTintColor,
            cardEffectiveSurfaceColor: effectiveCardBg,
            cardBorderColor: borderColor,
            cardBorderWidth: cardBorderWidth,
            inkPrimary: inkPrimary,
            inkSecondary: inkSecondary,
            inkTertiary: inkTertiary,
            accent: accent,
            visualEffectMaterial: isDarkBackdrop ? .hudWindow : .popover,
            visualEffectAppearanceName: isDarkBackdrop ? .darkAqua : .aqua,
            surfaceTheme: surfaceTheme
        )
    }

    /// Resolves frosted material, translucent tint, bottom fade scrim, and WCAG-verified ink tokens for `SidebarView`.
    /// Falls back cleanly to static `baseTheme.sidebarBackground` / `sidebarBackgroundInactive` when matching is disabled
    /// or when no active Home background is resolved.
    public static func resolveSidebarBackdropStyle(
        baseTheme: ResolvedTheme,
        config: HomeBackgroundConfig,
        customImageLoaded: Bool,
        customAverageRGB: HomeBackgroundRGB?,
        customBrightestRGB: HomeBackgroundRGB? = nil,
        customDarkestRGB: HomeBackgroundRGB? = nil,
        isWindowActive: Bool = true
    ) -> SidebarBackdropStyle {
        let fallbackBg = isWindowActive ? baseTheme.sidebarBackground : baseTheme.sidebarBackgroundInactive
        guard
            config.matchSidebar,
            let backdropRGB = effectiveBackdropRGB(
                for: config,
                customImageLoaded: customImageLoaded,
                customAverageRGB: customAverageRGB
            )
        else {
            return SidebarBackdropStyle(
                isMatched: false,
                isDarkBackdrop: baseTheme.isDark,
                backdropLuminance: relativeLuminance(of: fallbackBg),
                visualEffectMaterial: .sidebar,
                visualEffectAppearanceName: baseTheme.isDark ? .darkAqua : .aqua,
                tintColor: fallbackBg,
                effectiveSurfaceColor: fallbackBg,
                bottomFadeScrimColor: fallbackBg,
                inkPrimary: baseTheme.inkPrimary,
                inkSecondary: baseTheme.inkSecondary,
                inkTertiary: baseTheme.inkTertiary,
                sectionTitleColor: baseTheme.sidebarSectionTitle,
                accent: baseTheme.accent,
                surfaceTheme: baseTheme
            )
        }

        let backdropLum = relativeLuminance(of: backdropRGB)
        let isDarkBackdrop = backdropLum < 0.42
        let extremes = effectiveBackdropExtremes(
            for: config,
            customImageLoaded: customImageLoaded,
            customAverageRGB: customAverageRGB,
            customBrightestRGB: customBrightestRGB,
            customDarkestRGB: customDarkestRGB
        )
        let brightestBackdropRGB = extremes?.brightest ?? backdropRGB
        let darkestBackdropRGB = extremes?.darkest ?? backdropRGB
        let worstCaseBackdropRGB = isDarkBackdrop ? brightestBackdropRGB : darkestBackdropRGB
        let luminanceSpread = max(
            0.0,
            relativeLuminance(of: brightestBackdropRGB) - relativeLuminance(of: darkestBackdropRGB)
        )

        let tintAlpha: CGFloat
        if baseTheme.isIncreasedContrast {
            tintAlpha = isDarkBackdrop ? 0.88 : 0.90
        } else {
            let baseAlpha: CGFloat = isDarkBackdrop ? 0.70 : 0.76
            let maxVarianceBoost: CGFloat = isDarkBackdrop ? 0.14 : 0.12
            let normalizedSpread = min(1.0, max(0.0, (luminanceSpread - 0.20) / 0.65))
            tintAlpha = min(
                isDarkBackdrop ? 0.86 : 0.88,
                baseAlpha + CGFloat(normalizedSpread) * maxVarianceBoost
            )
        }

        let surfaceAnchor = isDarkBackdrop ? HomeBackgroundRGB(hex: 0x111621) : HomeBackgroundRGB(hex: 0xF7F9FC)
        let tintBaseRGB = backdropRGB.blended(with: surfaceAnchor, fraction: isDarkBackdrop ? 0.56 : 0.62)
        let tintColor = tintBaseRGB.nsColor.withAlphaComponent(tintAlpha)
        let effectiveSurface = tintColor.composited(over: worstCaseBackdropRGB.nsColor)
        let bottomFadeScrimColor = tintColor.composited(over: backdropRGB.nsColor)

        let targetInk = isDarkBackdrop ? NSColor(hex: 0xF8FAFC) : NSColor(hex: 0x111827)
        let primarySeed = isDarkBackdrop ? NSColor(hex: 0xF3F6FA) : NSColor(hex: 0x131922)
        let secondarySeed = isDarkBackdrop ? NSColor(hex: 0xCBD5E1) : NSColor(hex: 0x374151)
        let tertiarySeed = isDarkBackdrop ? NSColor(hex: 0x9CA3AF) : NSColor(hex: 0x4B5563)

        let minPrimaryRatio = baseTheme.isIncreasedContrast ? 7.0 : 4.5
        let inkPrimary = primarySeed.blendedToEnsureContrast(
            over: effectiveSurface,
            minimumRatio: minPrimaryRatio,
            target: targetInk
        )
        let inkSecondary = secondarySeed.blendedToEnsureContrast(
            over: effectiveSurface,
            minimumRatio: 4.5,
            target: targetInk
        )
        let inkTertiary = tertiarySeed.blendedToEnsureContrast(
            over: effectiveSurface,
            minimumRatio: 4.5,
            target: targetInk
        )
        let sectionTitleColor = tertiarySeed.blendedToEnsureContrast(
            over: effectiveSurface,
            minimumRatio: 4.5,
            target: targetInk
        )

        let polarityTheme = ResolvedTheme.resolve(
            preset: baseTheme.preset,
            isDark: isDarkBackdrop,
            increasedContrast: baseTheme.isIncreasedContrast,
            differentiateWithoutColor: baseTheme.differentiateWithoutColor
        )
        let accent = polarityTheme.accent.blendedToEnsureContrast(
            over: effectiveSurface,
            minimumRatio: 3.0,
            target: targetInk
        )
        let surfaceTheme = ResolvedTheme(
            preset: polarityTheme.preset,
            isDark: polarityTheme.isDark,
            isIncreasedContrast: polarityTheme.isIncreasedContrast,
            differentiateWithoutColor: polarityTheme.differentiateWithoutColor,
            windowBackground: polarityTheme.windowBackground,
            sidebarBackground: effectiveSurface,
            sidebarBackgroundInactive: effectiveSurface,
            canvasBackground: polarityTheme.canvasBackground,
            surfaceBackground: polarityTheme.surfaceBackground,
            surfaceRaised: polarityTheme.surfaceRaised,
            inputBackground: polarityTheme.inputBackground,
            toolbarBackground: polarityTheme.toolbarBackground,
            tabBarBackground: polarityTheme.tabBarBackground,
            statusBarBackground: polarityTheme.statusBarBackground,
            hairline: polarityTheme.hairline,
            strokeStrong: polarityTheme.strokeStrong,
            sheetInnerStroke: polarityTheme.sheetInnerStroke,
            sheetOuterStroke: polarityTheme.sheetOuterStroke,
            paneInactiveDim: polarityTheme.paneInactiveDim,
            paneBorderOuter: polarityTheme.paneBorderOuter,
            paneInnerRim: polarityTheme.paneInnerRim,
            paneShadowOpacity: polarityTheme.paneShadowOpacity,
            tabTrackBackground: polarityTheme.tabTrackBackground,
            tabActiveBorder: polarityTheme.tabActiveBorder,
            inkPrimary: inkPrimary,
            inkSecondary: inkSecondary,
            inkTertiary: inkTertiary,
            sidebarSectionTitle: sectionTitleColor,
            accent: accent,
            accentSoft: polarityTheme.accentSoft,
            accentForeground: polarityTheme.accentForeground,
            controlBg: polarityTheme.controlBg,
            controlHover: polarityTheme.controlHover,
            controlPressed: polarityTheme.controlPressed,
            controlBorder: polarityTheme.controlBorder,
            controlBorderHover: polarityTheme.controlBorderHover,
            controlBorderDisabled: polarityTheme.controlBorderDisabled,
            sliderTrack: polarityTheme.sliderTrack,
            sliderTrackDisabled: polarityTheme.sliderTrackDisabled,
            progressTrack: polarityTheme.progressTrack,
            sliderKnobFill: polarityTheme.sliderKnobFill,
            sliderKnobFillDisabled: polarityTheme.sliderKnobFillDisabled,
            sliderKnobStroke: polarityTheme.sliderKnobStroke,
            shadowColor: polarityTheme.shadowColor,
            rowHover: polarityTheme.rowHover,
            rowSelected: polarityTheme.rowSelected,
            rowSelectedUnfocused: polarityTheme.rowSelectedUnfocused,
            sidebarSelected: polarityTheme.sidebarSelected,
            danger: polarityTheme.danger,
            dangerForeground: polarityTheme.dangerForeground,
            success: polarityTheme.success,
            warning: polarityTheme.warning,
            searchHit: polarityTheme.searchHit
        )

        return SidebarBackdropStyle(
            isMatched: true,
            isDarkBackdrop: isDarkBackdrop,
            backdropLuminance: backdropLum,
            visualEffectMaterial: isDarkBackdrop ? .hudWindow : .popover,
            visualEffectAppearanceName: isDarkBackdrop ? .darkAqua : .aqua,
            tintColor: tintColor,
            effectiveSurfaceColor: effectiveSurface,
            bottomFadeScrimColor: bottomFadeScrimColor,
            inkPrimary: inkPrimary,
            inkSecondary: inkSecondary,
            inkTertiary: inkTertiary,
            sectionTitleColor: sectionTitleColor,
            accent: accent,
            surfaceTheme: surfaceTheme
        )
    }

    private struct SharedCIContextBox: @unchecked Sendable {
        let context = CIContext(options: [.useSoftwareRenderer: false])
    }

    private struct DecodedImageCacheKey: Hashable, Sendable {
        let path: String
        let maxPixelSize: Int
        let modificationTimestamp: TimeInterval
        let fileSize: UInt64
    }

    private struct BlurredImageCacheKey: Hashable, Sendable {
        let decodedKey: DecodedImageCacheKey
        let roundedBlurRadius: Int
        let imageStyle: HomeBackgroundImageStyle
    }

    private struct CachedDecodedImage: Sendable {
        let cgImage: CGImage
        var lastAccessTick: UInt64
    }

    private struct CachedBlurredImage: Sendable {
        let result: HomeCustomImageResult
        var lastAccessTick: UInt64
    }

    private struct CustomImageCacheState: Sendable {
        var decodedImages: [DecodedImageCacheKey: CachedDecodedImage] = [:]
        var blurredImages: [BlurredImageCacheKey: CachedBlurredImage] = [:]
        var accessTick: UInt64 = 0
        var decodeCount: Int = 0
        var blurCount: Int = 0
        var mosaicCount: Int = 0

        mutating func nextTick() -> UInt64 {
            accessTick &+= 1
            return accessTick
        }

        mutating func evictEntries(forPath path: String) {
            decodedImages = decodedImages.filter { $0.key.path != path }
            blurredImages = blurredImages.filter { $0.key.decodedKey.path != path }
        }

        mutating func evictStaleEntries(for decodedKey: DecodedImageCacheKey) {
            decodedImages = decodedImages.filter { $0.key.path != decodedKey.path || $0.key == decodedKey }
            blurredImages = blurredImages.filter { $0.key.decodedKey.path != decodedKey.path || $0.key.decodedKey == decodedKey }
        }

        mutating func trimDecodedCache(maxEntries: Int) {
            while decodedImages.count > maxEntries {
                guard let oldestKey = decodedImages.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key else {
                    break
                }
                decodedImages.removeValue(forKey: oldestKey)
            }
        }

        mutating func trimBlurredCache(maxEntries: Int) {
            while blurredImages.count > maxEntries {
                guard let oldestKey = blurredImages.min(by: { $0.value.lastAccessTick < $1.value.lastAccessTick })?.key else {
                    break
                }
                blurredImages.removeValue(forKey: oldestKey)
            }
        }
    }

    private static let sharedCIContextBox = SharedCIContextBox()
    private static let maxCachedDecodedImages: Int = 4
    private static let maxCachedBlurredImages: Int = 8
    private static let customImageCache = OSAllocatedUnfairLock(initialState: CustomImageCacheState())

    internal nonisolated static func clearCustomImageCacheForTesting() {
        customImageCache.withLock { state in
            state.decodedImages.removeAll()
            state.blurredImages.removeAll()
            state.accessTick = 0
            state.decodeCount = 0
            state.blurCount = 0
            state.mosaicCount = 0
        }
    }

    internal nonisolated static var customImageDecodeCountForTesting: Int {
        customImageCache.withLock { $0.decodeCount }
    }

    internal nonisolated static var customImageBlurCountForTesting: Int {
        customImageCache.withLock { $0.blurCount }
    }

    internal nonisolated static var customImageMosaicCountForTesting: Int {
        customImageCache.withLock { $0.mosaicCount }
    }

    /// Loads, validates, downscales, and optionally applies mosaic and/or blur to a local custom image off the main thread.
    /// Returns `nil` if the file is missing, is a directory, or cannot be decoded as an image.
    public static func loadCustomImage(
        path: String,
        blurRadius: Double,
        imageStyle: HomeBackgroundImageStyle = .photo,
        maxPixelSize: Int = defaultMaxCustomImagePixels
    ) async -> HomeCustomImageResult? {
        guard !Task.isCancelled else { return nil }
        let clampedBlur = HomeBackgroundConfig.clampBlurRadius(blurRadius)
        let clampedMaxPixels = max(64, maxPixelSize)
        let worker = Task.detached(priority: .userInitiated) {
            loadCustomImageInternal(
                path: path,
                blurRadius: clampedBlur,
                imageStyle: imageStyle,
                maxPixelSize: clampedMaxPixels,
                checkCancellation: true
            )
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    public nonisolated static func loadCustomImageSync(
        path: String,
        blurRadius: Double = 0,
        imageStyle: HomeBackgroundImageStyle = .photo,
        maxPixelSize: Int = defaultMaxCustomImagePixels
    ) -> HomeCustomImageResult? {
        loadCustomImageInternal(
            path: path,
            blurRadius: blurRadius,
            imageStyle: imageStyle,
            maxPixelSize: maxPixelSize,
            checkCancellation: false
        )
    }

    private nonisolated static func loadCustomImageInternal(
        path: String,
        blurRadius: Double,
        imageStyle: HomeBackgroundImageStyle,
        maxPixelSize: Int,
        checkCancellation: Bool
    ) -> HomeCustomImageResult? {
        if checkCancellation && Task.isCancelled {
            return nil
        }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard url.isFileURL else { return nil }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue, fm.isReadableFile(atPath: url.path) else {
            customImageCache.withLock { state in
                state.evictEntries(forPath: url.path)
            }
            return nil
        }

        let clampedMaxPixels = max(64, maxPixelSize)
        let clampedBlur = HomeBackgroundConfig.clampBlurRadius(blurRadius)
        let roundedBlur = clampedBlur > 0.5 ? Int(clampedBlur.rounded()) : 0

        let attributes = try? fm.attributesOfItem(atPath: url.path)
        let modificationTimestamp = (attributes?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let fileSize = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0

        let decodedKey = DecodedImageCacheKey(
            path: url.path,
            maxPixelSize: clampedMaxPixels,
            modificationTimestamp: modificationTimestamp,
            fileSize: fileSize
        )
        let blurredKey = BlurredImageCacheKey(
            decodedKey: decodedKey,
            roundedBlurRadius: roundedBlur,
            imageStyle: imageStyle
        )

        if let cachedResult = customImageCache.withLock({ state -> HomeCustomImageResult? in
            guard var entry = state.blurredImages[blurredKey] else { return nil }
            entry.lastAccessTick = state.nextTick()
            state.blurredImages[blurredKey] = entry
            return entry.result
        }) {
            return cachedResult
        }

        if checkCancellation && Task.isCancelled {
            return nil
        }

        let downscaled: CGImage
        if let cachedDecoded = customImageCache.withLock({ state -> CGImage? in
            guard var entry = state.decodedImages[decodedKey] else { return nil }
            entry.lastAccessTick = state.nextTick()
            state.decodedImages[decodedKey] = entry
            return entry.cgImage
        }) {
            downscaled = cachedDecoded
        } else {
            let sourceOptions: [CFString: Any] = [
                kCGImageSourceShouldCache: false
            ]
            guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
                customImageCache.withLock { state in
                    state.evictEntries(forPath: url.path)
                }
                return nil
            }

            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: clampedMaxPixels,
            ]
            guard let decoded = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbOptions as CFDictionary) else {
                customImageCache.withLock { state in
                    state.evictEntries(forPath: url.path)
                }
                return nil
            }

            downscaled = decoded
            customImageCache.withLock { state in
                state.decodeCount += 1
                state.evictStaleEntries(for: decodedKey)
                let tick = state.nextTick()
                state.decodedImages[decodedKey] = CachedDecodedImage(cgImage: decoded, lastAccessTick: tick)
                state.trimDecodedCache(maxEntries: maxCachedDecodedImages)
            }
        }

        if checkCancellation && Task.isCancelled {
            return nil
        }

        var processedImage = downscaled
        if imageStyle == .mosaic {
            let tileScale = mosaicTileScale(for: processedImage)
            if let mosaicked = applyMosaic(to: processedImage, tileScale: tileScale) {
                processedImage = mosaicked
            }
            customImageCache.withLock { state in
                state.mosaicCount += 1
            }
        }
        if checkCancellation && Task.isCancelled {
            return nil
        }

        let finalImage: CGImage
        if roundedBlur > 0 {
            let blurred = applyGaussianBlur(to: processedImage, radius: Double(roundedBlur))
            customImageCache.withLock { state in
                state.blurCount += 1
            }
            finalImage = blurred ?? processedImage
        } else {
            finalImage = processedImage
        }

        if checkCancellation && Task.isCancelled {
            return nil
        }

        let stats = sampleRGBStats(of: finalImage)
        let result = HomeCustomImageResult(
            cgImage: finalImage,
            averageRGB: stats.averageRGB,
            brightestRGB: stats.brightestRGB,
            darkestRGB: stats.darkestRGB
        )
        customImageCache.withLock { state in
            state.evictStaleEntries(for: decodedKey)
            let tick = state.nextTick()
            state.blurredImages[blurredKey] = CachedBlurredImage(result: result, lastAccessTick: tick)
            state.trimBlurredCache(maxEntries: maxCachedBlurredImages)
        }
        return result
    }

    private nonisolated static func mosaicTileScale(for cgImage: CGImage) -> Double {
        let minDimension = Double(min(cgImage.width, cgImage.height))
        let target = (minDimension / 24.0).rounded()
        return max(12.0, min(48.0, target))
    }

    private nonisolated static func applyMosaic(to cgImage: CGImage, tileScale: Double) -> CGImage? {
        let ciImage = CIImage(cgImage: cgImage)
        let extent = ciImage.extent
        guard !extent.isEmpty else { return nil }
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(max(4.0, tileScale), forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        return sharedCIContextBox.context.createCGImage(output, from: extent)
    }

    private nonisolated static func applyGaussianBlur(to cgImage: CGImage, radius: Double) -> CGImage? {
        let ciImage = CIImage(cgImage: cgImage)
        let extent = ciImage.extent
        guard !extent.isEmpty else { return nil }
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        return sharedCIContextBox.context.createCGImage(output, from: extent)
    }

    /// Samples a downscaled 8×8 sRGB representation of a `CGImage` to compute average, brightest, and darkest tile colors.
    public nonisolated static func sampleRGBStats(of cgImage: CGImage) -> HomeBackdropColorSample {
        let sampleSize = 8
        let bytesPerPixel = 4
        let bytesPerRow = sampleSize * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * bytesPerPixel)
        let fallback = HomeBackgroundRGB(r: 0.5, g: 0.5, b: 0.5)
        guard
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: &pixels,
                width: sampleSize,
                height: sampleSize,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return HomeBackdropColorSample(
                averageRGB: fallback,
                brightestRGB: fallback,
                darkestRGB: fallback
            )
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var rTotal = 0.0
        var gTotal = 0.0
        var bTotal = 0.0
        var brightest = fallback
        var darkest = fallback
        var maxLum = -1.0
        var minLum = 2.0
        let count = Double(sampleSize * sampleSize)
        for idx in 0..<(sampleSize * sampleSize) {
            let base = idx * bytesPerPixel
            let tile = HomeBackgroundRGB(
                r: Double(pixels[base]) / 255.0,
                g: Double(pixels[base + 1]) / 255.0,
                b: Double(pixels[base + 2]) / 255.0
            )
            rTotal += tile.r
            gTotal += tile.g
            bTotal += tile.b
            let lum = relativeLuminance(of: tile)
            if lum > maxLum {
                maxLum = lum
                brightest = tile
            }
            if lum < minLum {
                minLum = lum
                darkest = tile
            }
        }
        let average = HomeBackgroundRGB(r: rTotal / count, g: gTotal / count, b: bTotal / count)
        return HomeBackdropColorSample(
            averageRGB: average,
            brightestRGB: brightest,
            darkestRGB: darkest
        )
    }

    /// Samples a downscaled 8×8 sRGB representation of a `CGImage` to compute average color for contrast decisions.
    public nonisolated static func averageRGB(of cgImage: CGImage) -> HomeBackgroundRGB {
        sampleRGBStats(of: cgImage).averageRGB
    }

    /// Draws a procedural CoreGraphics gradient into a `CGContext` covering `rect`.
    public static func drawGradient(preset: HomeBackgroundPreset, in context: CGContext, rect: CGRect) {
        let spec = gradientSpec(for: preset)
        guard !spec.stops.isEmpty, rect.width > 0, rect.height > 0 else { return }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let cgColors = spec.stops.map(\.cgColor) as CFArray
        var locations: [CGFloat] = []
        if spec.stops.count == 1 {
            locations = [0]
        } else {
            let denom = CGFloat(spec.stops.count - 1)
            for idx in 0..<spec.stops.count {
                locations.append(CGFloat(idx) / denom)
            }
        }
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: cgColors, locations: &locations) else {
            return
        }

        let radians = spec.angleDegrees * .pi / 180.0
        let dx = cos(radians)
        let dy = sin(radians)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let halfDiagonal = hypot(rect.width, rect.height) * 0.5
        let start = CGPoint(x: center.x - CGFloat(dx) * halfDiagonal, y: center.y - CGFloat(dy) * halfDiagonal)
        let end = CGPoint(x: center.x + CGFloat(dx) * halfDiagonal, y: center.y + CGFloat(dy) * halfDiagonal)
        context.drawLinearGradient(
            gradient,
            start: start,
            end: end,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
}

/// Full-bleed Home canvas backdrop view rendering `None`, procedural CoreGraphics gradients,
/// or a downscaled custom local image with aspect-fill and optional tint scrim.
@MainActor
internal final class HomeBackdropView: NSView {

    var config = HomeBackgroundConfig() {
        didSet { needsDisplay = true }
    }
    var customImage: CGImage? {
        didSet { needsDisplay = true }
    }
    var customImageIsDark: Bool = true {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        switch config.mode {
        case .none:
            return
        case .gradient:
            HomeBackgroundRenderer.drawGradient(preset: config.preset, in: ctx, rect: bounds)
        case .customImage:
            guard let cgImage = customImage else { return }
            let drawRect = aspectFillRect(
                imageSize: CGSize(width: cgImage.width, height: cgImage.height),
                in: bounds
            )
            ctx.saveGState()
            ctx.clip(to: bounds)
            ctx.interpolationQuality = (config.imageStyle == .mosaic && config.blurRadius <= 0.5) ? .none : .high
            ctx.draw(cgImage, in: drawRect)
            let scrimOpacity = CGFloat(HomeBackgroundConfig.clampTintOpacity(config.tintOpacity))
            if scrimOpacity > 0.001 {
                let scrimColor = (customImageIsDark ? NSColor.black : NSColor.white).withAlphaComponent(scrimOpacity)
                ctx.setFillColor(scrimColor.cgColor)
                ctx.fill(bounds)
            }
            ctx.restoreGState()
        }
    }

    private func aspectFillRect(imageSize: CGSize, in container: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return container
        }
        let scale = max(container.width / imageSize.width, container.height / imageSize.height)
        let scaledW = imageSize.width * scale
        let scaledH = imageSize.height * scale
        let originX = container.midX - scaledW * 0.5
        let originY = container.midY - scaledH * 0.5
        return CGRect(x: originX, y: originY, width: scaledW, height: scaledH)
    }
}
