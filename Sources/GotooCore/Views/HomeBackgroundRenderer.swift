import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO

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

/// Downscaled, optionally blurred custom wallpaper image ready for rendering on `@MainActor`.
public struct HomeCustomImageResult: Sendable {
    public let cgImage: CGImage
    public let averageRGB: HomeBackgroundRGB

    public init(cgImage: CGImage, averageRGB: HomeBackgroundRGB) {
        self.cgImage = cgImage
        self.averageRGB = averageRGB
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

    /// Resolves frosted card materials, contrast-safe ink colors, and hairline/increased-contrast borders.
    public static func resolveSurfaceStyle(
        baseTheme: ResolvedTheme,
        config: HomeBackgroundConfig,
        customImageLoaded: Bool,
        customAverageRGB: HomeBackgroundRGB?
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

        let cardAlpha: CGFloat
        if baseTheme.isIncreasedContrast {
            cardAlpha = isDarkBackdrop ? 0.88 : 0.90
        } else {
            cardAlpha = isDarkBackdrop ? 0.68 : 0.76
        }

        let cardTintBase = isDarkBackdrop ? NSColor(hex: 0x151A24) : NSColor(hex: 0xFFFFFF)
        let cardTintColor = cardTintBase.withAlphaComponent(cardAlpha)
        let effectiveCardBg = cardTintColor.composited(over: backdropColor)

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

    /// Loads, validates, downscales, and optionally blurs a local custom image off the main thread.
    /// Returns `nil` if the file is missing, is a directory, or cannot be decoded as an image.
    public static func loadCustomImage(
        path: String,
        blurRadius: Double,
        maxPixelSize: Int = defaultMaxCustomImagePixels
    ) async -> HomeCustomImageResult? {
        let clampedBlur = HomeBackgroundConfig.clampBlurRadius(blurRadius)
        let clampedMaxPixels = max(64, maxPixelSize)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = loadCustomImageSync(
                    path: path,
                    blurRadius: clampedBlur,
                    maxPixelSize: clampedMaxPixels
                )
                continuation.resume(returning: result)
            }
        }
    }

    public nonisolated static func loadCustomImageSync(
        path: String,
        blurRadius: Double = 0,
        maxPixelSize: Int = defaultMaxCustomImagePixels
    ) -> HomeCustomImageResult? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        guard url.isFileURL else { return nil }

        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue, fm.isReadableFile(atPath: url.path) else {
            return nil
        }

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        guard let downscaled = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbOptions as CFDictionary) else {
            return nil
        }

        let finalImage: CGImage
        let clampedBlur = HomeBackgroundConfig.clampBlurRadius(blurRadius)
        if clampedBlur > 0.5, let blurred = applyGaussianBlur(to: downscaled, radius: clampedBlur) {
            finalImage = blurred
        } else {
            finalImage = downscaled
        }

        let avg = averageRGB(of: finalImage)
        return HomeCustomImageResult(cgImage: finalImage, averageRGB: avg)
    }

    private nonisolated static func applyGaussianBlur(to cgImage: CGImage, radius: Double) -> CGImage? {
        let ciImage = CIImage(cgImage: cgImage)
        let extent = ciImage.extent
        guard !extent.isEmpty else { return nil }
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ciImage.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(output, from: extent)
    }

    /// Samples a downscaled 8×8 sRGB representation of a `CGImage` to compute average color for contrast decisions.
    public nonisolated static func averageRGB(of cgImage: CGImage) -> HomeBackgroundRGB {
        let sampleSize = 8
        let bytesPerPixel = 4
        let bytesPerRow = sampleSize * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * bytesPerPixel)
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
            return HomeBackgroundRGB(r: 0.5, g: 0.5, b: 0.5)
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var rTotal = 0.0
        var gTotal = 0.0
        var bTotal = 0.0
        let count = Double(sampleSize * sampleSize)
        for idx in 0..<(sampleSize * sampleSize) {
            let base = idx * bytesPerPixel
            rTotal += Double(pixels[base]) / 255.0
            gTotal += Double(pixels[base + 1]) / 255.0
            bTotal += Double(pixels[base + 2]) / 255.0
        }
        return HomeBackgroundRGB(r: rTotal / count, g: gTotal / count, b: bTotal / count)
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

    /// Renders a small preview swatch image for the Customize popover.
    public static func renderPresetSwatchImage(_ preset: HomeBackgroundPreset, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            if let ctx = NSGraphicsContext.current?.cgContext {
                drawGradient(preset: preset, in: ctx, rect: rect)
            }
            return true
        }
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
            ctx.interpolationQuality = .high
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
