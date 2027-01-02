import AppKit
import CoreGraphics
import Foundation

/// Deterministic offscreen CoreGraphics renderer for the shareable Mac Pass card.
///
/// Privacy & visual guarantees:
/// - Renders at Retina `@2x` (`1360 × 840` px for `680 × 420` pt logical canvas).
/// - Strictly honors `hideNames` (`you@this-mac` / `this-mac`) and never renders hardware serial numbers.
/// - Uses `GotooTextMetrics` and `GotooSymbolMetrics` for all text and SF Symbol optical alignment.
/// - Preserves `DesignTokens.strokeHairline` (`0.5pt`) in default contrast mode and `DesignTokens.strokeRegular` (`1.0pt`) in increased contrast mode.
@MainActor
public enum MacPassCardRenderer {
    public static let logicalSize = NSSize(width: 680, height: 420)
    public static let scaleFactor: CGFloat = 2.0

    public struct RenderedPass {
        public let image: NSImage
        public let pngData: Data
        public let pixelWidth: Int
        public let pixelHeight: Int

        public init(image: NSImage, pngData: Data, pixelWidth: Int, pixelHeight: Int) {
            self.image = image
            self.pngData = pngData
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
        }
    }

    public static func suggestedFilename(for snapshot: SystemDiagnosticsSnapshot, hideNames: Bool) -> String {
        let rawHost = snapshot.displayHostName(hideNames: hideNames).lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitizedScalars = rawHost.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(sanitizedScalars)
            .split(separator: "-", omittingEmptySubsequences: true)
            .joined(separator: "-")
        let stem = collapsed.isEmpty ? SystemDiagnosticsSnapshot.redactedHostName : collapsed
        return "mac-pass-\(stem).png"
    }

    /// Builds a VoiceOver-friendly text summary of the Mac Pass card matching the rendered header,
    /// six hardware tiles, and prioritized checkup status while honoring `hideNames` and omitting serial numbers.
    public static func accessibilitySummary(snapshot: SystemDiagnosticsSnapshot, hideNames: Bool) -> String {
        let hostTitle = snapshot.displayHostName(hideNames: hideNames)
        let identitySubtitle = "\(snapshot.displayIdentity(hideNames: hideNames)) · \(snapshot.chipThermal.modelIdentifier)"
        let tileSummaries = buildTileSpecs(snapshot: snapshot).map { spec in
            "\(spec.label): \(spec.primaryValue), \(spec.secondaryValue)"
        }
        let status = checkupStatus(for: snapshot)
        return ([hostTitle, identitySubtitle] + tileSummaries + [status.title]).joined(separator: ". ")
    }

    public static func render(
        snapshot: SystemDiagnosticsSnapshot,
        hideNames: Bool,
        theme: ResolvedTheme
    ) -> RenderedPass? {
        let size = logicalSize
        let pixelW = Int(round(size.width * scaleFactor))
        let pixelH = Int(round(size.height * scaleFactor))
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelW,
                pixelsHigh: pixelH,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        else {
            return nil
        }
        rep.size = size

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        let cg = ctx.cgContext
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)

        drawPass(
            snapshot: snapshot,
            hideNames: hideNames,
            theme: theme,
            in: NSRect(origin: .zero, size: size),
            backingScale: scaleFactor,
            isFlipped: true
        )

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return RenderedPass(image: image, pngData: pngData, pixelWidth: pixelW, pixelHeight: pixelH)
    }

    public static func renderPNGData(
        snapshot: SystemDiagnosticsSnapshot,
        hideNames: Bool,
        theme: ResolvedTheme
    ) -> Data? {
        render(snapshot: snapshot, hideNames: hideNames, theme: theme)?.pngData
    }

    /// Draws the Mac Pass card into the current graphics context, scaling smoothly to `rect`
    /// while preserving the canonical `680 × 420` layout proportions.
    public static func drawPass(
        snapshot: SystemDiagnosticsSnapshot,
        hideNames: Bool,
        theme: ResolvedTheme,
        in rect: NSRect,
        backingScale: CGFloat = 2.0,
        isFlipped: Bool = true
    ) {
        guard rect.width > 1, rect.height > 1, let cg = NSGraphicsContext.current?.cgContext else {
            return
        }

        let scaleX = rect.width / logicalSize.width
        let scaleY = rect.height / logicalSize.height

        cg.saveGState()
        defer { cg.restoreGState() }

        cg.translateBy(x: rect.minX, y: rect.minY)
        cg.scaleBy(x: scaleX, y: scaleY)

        let canvas = NSRect(origin: .zero, size: logicalSize)
        let cardRadius: CGFloat = 18
        let borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let borderColor = theme.isIncreasedContrast ? theme.strokeStrong : theme.hairline

        // Card base fill + subtle directional accent wash
        let cardPath = NSBezierPath(roundedRect: canvas, xRadius: cardRadius, yRadius: cardRadius)
        cg.saveGState()
        cardPath.addClip()
        theme.surfaceBackground.setFill()
        canvas.fill()

        let washStart = theme.accent.withAlphaComponent(theme.isDark ? 0.14 : 0.08).cgColor
        let washMid = theme.surfaceBackground.withAlphaComponent(0.0).cgColor
        let washEnd = theme.canvasBackground.withAlphaComponent(theme.isDark ? 0.35 : 0.45).cgColor
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [washStart, washMid, washEnd] as CFArray,
            locations: [0.0, 0.48, 1.0]
        ) {
            cg.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: canvas.width, y: canvas.height),
                options: []
            )
        }
        cg.restoreGState()

        // Outer hairline / increased-contrast stroke
        let strokeInset = borderWidth / 2
        let strokePath = NSBezierPath(
            roundedRect: canvas.insetBy(dx: strokeInset, dy: strokeInset),
            xRadius: cardRadius,
            yRadius: cardRadius
        )
        strokePath.lineWidth = borderWidth
        borderColor.setStroke()
        strokePath.stroke()

        let pad: CGFloat = 24
        let effectiveScale = max(backingScale, max(scaleX, scaleY) * backingScale)

        // Header band
        let badgeSide: CGFloat = 46
        let badgeRect = NSRect(x: pad, y: pad, width: badgeSide, height: badgeSide)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: 12, yRadius: 12)
        theme.accentSoft.setFill()
        badgePath.fill()
        let badgeStroke = NSBezierPath(
            roundedRect: badgeRect.insetBy(dx: strokeInset, dy: strokeInset),
            xRadius: 12,
            yRadius: 12
        )
        badgeStroke.lineWidth = borderWidth
        borderColor.setStroke()
        badgeStroke.stroke()

        GotooSymbolMetrics.drawCenteredSymbol(
            snapshot.battery.hasBattery ? "laptopcomputer" : "desktopcomputer",
            pointSize: 22,
            weight: .medium,
            tint: theme.accent,
            in: badgeRect,
            backingScale: effectiveScale,
            isFlipped: isFlipped
        )

        // Top-right Mac Pass pill badge
        let passBadgeTitle = GotooL10n.text("aboutMac.layout.macPass", defaultValue: "Mac Pass")
        let passBadgeFont = DesignTokens.fontSmall(11)
        let passBadgeAttrs: [NSAttributedString.Key: Any] = [
            .font: passBadgeFont,
            .foregroundColor: theme.accent,
        ]
        let passTextW = ceil((passBadgeTitle as NSString).size(withAttributes: passBadgeAttrs).width)
        let passPillW = max(92, passTextW + 34)
        let passPillH: CGFloat = 26
        let passPillRect = NSRect(
            x: canvas.width - pad - passPillW,
            y: pad + floor((badgeSide - passPillH) / 2),
            width: passPillW,
            height: passPillH
        )
        let passPillPath = NSBezierPath(roundedRect: passPillRect, xRadius: passPillH / 2, yRadius: passPillH / 2)
        theme.accentSoft.setFill()
        passPillPath.fill()
        let passPillStroke = NSBezierPath(
            roundedRect: passPillRect.insetBy(dx: strokeInset, dy: strokeInset),
            xRadius: passPillH / 2,
            yRadius: passPillH / 2
        )
        passPillStroke.lineWidth = borderWidth
        borderColor.setStroke()
        passPillStroke.stroke()

        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: "person.text.rectangle",
            symbolPointSize: 11,
            symbolWeight: .medium,
            title: passBadgeTitle,
            attributes: passBadgeAttrs,
            tint: theme.accent,
            in: passPillRect,
            horizontalInset: 8,
            spacing: 5,
            isFlipped: isFlipped,
            backingScale: effectiveScale
        )

        // Host title & identity subtitle
        let titleX = badgeRect.maxX + 14
        let titleW = max(120, passPillRect.minX - titleX - 12)
        let hostTitle = snapshot.displayHostName(hideNames: hideNames)
        let identitySubtitle = "\(snapshot.displayIdentity(hideNames: hideNames)) · \(snapshot.chipThermal.modelIdentifier)"

        GotooTextMetrics.drawOpticallyCenteredText(
            hostTitle,
            attributes: [
                .font: DesignTokens.fontTitle(19),
                .foregroundColor: theme.inkPrimary,
            ],
            in: NSRect(x: titleX, y: pad, width: titleW, height: 26),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: effectiveScale
        )
        GotooTextMetrics.drawOpticallyCenteredText(
            identitySubtitle,
            attributes: [
                .font: DesignTokens.fontMonoDigits(11.5),
                .foregroundColor: theme.inkSecondary,
            ],
            in: NSRect(x: titleX, y: pad + 26, width: titleW, height: 18),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: effectiveScale
        )

        // Divider hairline
        let dividerY = badgeRect.maxY + 16
        let dividerRect = NSRect(x: pad, y: dividerY, width: canvas.width - pad * 2, height: DesignTokens.strokeHairline)
        theme.hairline.setFill()
        dividerRect.fill()

        // 2 × 3 spec tiles
        let tiles = buildTiles(snapshot: snapshot, theme: theme)
        let gridTop = dividerY + 16
        let colGap: CGFloat = 12
        let rowGap: CGFloat = 12
        let cols = 3
        let tileW = floor((canvas.width - pad * 2 - colGap * CGFloat(cols - 1)) / CGFloat(cols))
        let tileH: CGFloat = 112

        for (index, tile) in tiles.enumerated() {
            let row = index / cols
            let col = index % cols
            let tileRect = NSRect(
                x: pad + CGFloat(col) * (tileW + colGap),
                y: gridTop + CGFloat(row) * (tileH + rowGap),
                width: tileW,
                height: tileH
            )
            drawTile(tile, in: tileRect, theme: theme, borderWidth: borderWidth, borderColor: borderColor, backingScale: effectiveScale, isFlipped: isFlipped)
        }

        // Footer strip: prioritized Checkup badge + privacy note
        let footerY = gridTop + 2 * tileH + rowGap + 16
        let footerH: CGFloat = 28
        let status = checkupStatus(for: snapshot)
        let statusChip = theme.chipColors(
            for: status.tone,
            on: .surfaceBackground,
            showsDefaultHairline: true
        )

        let statusFont = DesignTokens.fontMedium(11)
        let statusAttrs: [NSAttributedString.Key: Any] = [
            .font: statusFont,
            .foregroundColor: statusChip.foreground,
        ]
        let statusTextW = ceil((status.title as NSString).size(withAttributes: statusAttrs).width)
        let statusPillW = min(260, max(124, statusTextW + 34))
        let statusPillRect = NSRect(x: pad, y: footerY, width: statusPillW, height: footerH)
        let statusBg = NSBezierPath(roundedRect: statusPillRect, xRadius: footerH / 2, yRadius: footerH / 2)
        statusChip.background.setFill()
        statusBg.fill()
        if let border = statusChip.border, statusChip.borderWidth > 0 {
            let statusStrokeInset = statusChip.borderWidth / 2
            let statusStroke = NSBezierPath(
                roundedRect: statusPillRect.insetBy(dx: statusStrokeInset, dy: statusStrokeInset),
                xRadius: footerH / 2,
                yRadius: footerH / 2
            )
            statusStroke.lineWidth = statusChip.borderWidth
            border.setStroke()
            statusStroke.stroke()
        }

        GotooTextMetrics.drawOpticallyCenteredIconAndText(
            symbolName: status.severity.symbolName,
            symbolPointSize: 11,
            symbolWeight: .medium,
            title: status.title,
            attributes: statusAttrs,
            tint: statusChip.foreground,
            in: statusPillRect,
            horizontalInset: 8,
            spacing: 5,
            isFlipped: isFlipped,
            backingScale: effectiveScale
        )

        let privacyNote = GotooL10n.text("aboutMac.macPass.privacyFooter", defaultValue: "No Serial Number · Gotoo")
        let noteX = statusPillRect.maxX + 12
        let noteW = max(120, canvas.width - pad - noteX)
        GotooTextMetrics.drawOpticallyCenteredText(
            privacyNote,
            attributes: [
                .font: DesignTokens.fontSmall(10.5),
                .foregroundColor: theme.inkTertiary,
            ],
            in: NSRect(x: noteX, y: footerY, width: noteW, height: footerH),
            alignment: .right,
            isFlipped: isFlipped,
            backingScale: effectiveScale
        )
    }

    // MARK: - Private Tile Layout

    private enum TileTone {
        case accent
        case success
        case warning
        case danger

        func color(in theme: ResolvedTheme) -> NSColor {
            switch self {
            case .accent: return theme.accent
            case .success: return theme.success
            case .warning: return theme.warning
            case .danger: return theme.danger
            }
        }
    }

    private struct PassTileSpec {
        let symbol: String
        let label: String
        let primaryValue: String
        let secondaryValue: String
        let tone: TileTone
        let progressFraction: Double?
    }

    private struct PassTile {
        let symbol: String
        let label: String
        let primaryValue: String
        let secondaryValue: String
        let accentTint: NSColor
        let progressFraction: Double?
    }

    private struct CheckupStatus {
        let severity: SystemCheckupSeverity
        let tone: SemanticChipTone
        let title: String
    }

    private static func checkupStatus(for snapshot: SystemDiagnosticsSnapshot) -> CheckupStatus {
        let checkup = snapshot.checkupItems()
        let urgentCount = checkup.filter { $0.severity != .healthy }.count
        let highestSeverity = checkup.first?.severity ?? .healthy
        if urgentCount == 0 {
            return CheckupStatus(
                severity: .healthy,
                tone: .success,
                title: GotooL10n.text("aboutMac.checkup.allHealthy", defaultValue: "All Checks Healthy")
            )
        }
        let tone: SemanticChipTone = highestSeverity == .critical ? .danger : .warning
        let title = String(
            format: GotooL10n.text("aboutMac.checkup.needsAttentionCount", defaultValue: "%d Needs Attention"),
            urgentCount
        )
        return CheckupStatus(severity: highestSeverity, tone: tone, title: title)
    }

    private static func buildTileSpecs(snapshot: SystemDiagnosticsSnapshot) -> [PassTileSpec] {
        // 1. Chip
        let chip = snapshot.chipThermal
        let coresSummary: String
        if let perf = chip.performanceCores, let eff = chip.efficiencyCores {
            coresSummary = "\(chip.totalCores) cores (\(perf)P · \(eff)E) · \(chip.thermalState.localizedTitle)"
        } else {
            coresSummary = "\(chip.totalCores) cores · \(chip.thermalState.localizedTitle)"
        }
        let chipTone: TileTone =
            switch chip.thermalState {
            case .critical: .danger
            case .serious: .warning
            case .nominal, .fair: .accent
            }

        // 2. Memory
        let mem = snapshot.memory
        let ramTotal = ByteCountFormatter.string(fromByteCount: mem.physicalBytes, countStyle: .memory)
        let ramUsed = ByteCountFormatter.string(fromByteCount: mem.usedBytes, countStyle: .memory)
        let memTone: TileTone =
            switch mem.pressureLevel {
            case .critical: .danger
            case .warning: .warning
            case .normal: .accent
            }

        // 3. Startup Disk
        let disk = snapshot.disk
        let diskAvail = ByteCountFormatter.string(fromByteCount: disk.availableBytes, countStyle: .file)
        let diskTotal = ByteCountFormatter.string(fromByteCount: disk.totalBytes, countStyle: .file)
        let diskPercent = Int((disk.usageFraction * 100).rounded())
        let diskTone: TileTone =
            disk.usageFraction >= 0.95 ? .danger : (disk.isWarningThreshold ? .warning : .accent)

        // 4. Display
        let primaryDisplay = snapshot.displays.first(where: \.isMain) ?? snapshot.displays.first
        let displayValue: String
        let displaySub: String
        if let display = primaryDisplay {
            let scale = display.backingScaleFactor > 1.0 ? " @\(Int(display.backingScaleFactor.rounded()))x" : ""
            displayValue = "\(display.pixelWidth) × \(display.pixelHeight)\(scale)"
            let refresh = display.refreshRateHz.map { "\($0)Hz" } ?? ""
            let extra = snapshot.displays.count > 1 ? " · +\(snapshot.displays.count - 1)" : ""
            displaySub = refresh.isEmpty ? display.name : "\(display.name) · \(refresh)\(extra)"
        } else {
            displayValue = GotooL10n.text("aboutMac.displays.none", defaultValue: "None detected")
            displaySub = GotooL10n.text("aboutMac.section.displays", defaultValue: "Displays")
        }

        // 5. macOS / Software
        let sw = snapshot.software
        let kernelSub = sw.kernelVersion.isEmpty ? GotooL10n.text("aboutMac.section.software", defaultValue: "Software") : "Darwin \(sw.kernelVersion)"

        // 6. Security & Power
        let sec = snapshot.security
        let enabledCount = [sec.fileVault, sec.firewall, sec.sip, sec.gatekeeper].filter { $0 == .enabled }.count
        let disabledCount = [sec.fileVault, sec.firewall, sec.sip, sec.gatekeeper].filter { $0 == .disabled }.count
        let secTone: TileTone = sec.sip == .disabled ? .danger : (disabledCount > 0 ? .warning : .success)
        let secValue: String
        if disabledCount > 0 {
            secValue = String(
                format: GotooL10n.text("aboutMac.macPass.securityDisabledCount", defaultValue: "%d Disabled"),
                disabledCount
            )
        } else {
            secValue = String(
                format: GotooL10n.text("aboutMac.macPass.securityEnabledCount", defaultValue: "%d/4 Enabled"),
                enabledCount
            )
        }
        let powerSub: String
        if snapshot.battery.hasBattery {
            let pct = snapshot.battery.chargePercent.map { "\($0)%" } ?? "—"
            let state =
                snapshot.battery.isCharging
                ? GotooL10n.text("aboutMac.battery.charging", defaultValue: "Charging")
                : (snapshot.battery.isPluggedIn
                    ? GotooL10n.text("aboutMac.battery.pluggedIn", defaultValue: "Plugged In")
                    : GotooL10n.text("aboutMac.battery.onBattery", defaultValue: "On Battery"))
            powerSub = "\(pct) · \(state)"
        } else {
            powerSub = GotooL10n.text("aboutMac.battery.acPower", defaultValue: "AC Power")
        }

        return [
            PassTileSpec(
                symbol: "cpu",
                label: GotooL10n.text("aboutMac.chip.processor", defaultValue: "Chip"),
                primaryValue: chip.chipName,
                secondaryValue: coresSummary,
                tone: chipTone,
                progressFraction: nil
            ),
            PassTileSpec(
                symbol: "memorychip",
                label: GotooL10n.text("aboutMac.section.memory", defaultValue: "Memory & Swap"),
                primaryValue: ramTotal,
                secondaryValue: "\(ramUsed) · \(mem.pressureLevel.localizedTitle)",
                tone: memTone,
                progressFraction: mem.usageFraction
            ),
            PassTileSpec(
                symbol: "internaldrive",
                label: GotooL10n.text("aboutMac.section.startupDisk", defaultValue: "Startup Disk"),
                primaryValue: "\(diskAvail) / \(diskTotal)",
                secondaryValue: "\(disk.volumeName) · \(diskPercent)%",
                tone: diskTone,
                progressFraction: disk.usageFraction
            ),
            PassTileSpec(
                symbol: "display",
                label: GotooL10n.text("aboutMac.section.displays", defaultValue: "Displays"),
                primaryValue: displayValue,
                secondaryValue: displaySub,
                tone: .accent,
                progressFraction: nil
            ),
            PassTileSpec(
                symbol: "shippingbox",
                label: GotooL10n.text("aboutMac.software.macOS", defaultValue: "macOS"),
                primaryValue: sw.osVersionString,
                secondaryValue: kernelSub,
                tone: .accent,
                progressFraction: nil
            ),
            PassTileSpec(
                symbol: "lock.shield",
                label: GotooL10n.text("aboutMac.section.security", defaultValue: "Security"),
                primaryValue: secValue,
                secondaryValue: powerSub,
                tone: secTone,
                progressFraction: nil
            ),
        ]
    }

    private static func buildTiles(snapshot: SystemDiagnosticsSnapshot, theme: ResolvedTheme) -> [PassTile] {
        buildTileSpecs(snapshot: snapshot).map { spec in
            PassTile(
                symbol: spec.symbol,
                label: spec.label,
                primaryValue: spec.primaryValue,
                secondaryValue: spec.secondaryValue,
                accentTint: spec.tone.color(in: theme),
                progressFraction: spec.progressFraction
            )
        }
    }

    private static func drawTile(
        _ tile: PassTile,
        in rect: NSRect,
        theme: ResolvedTheme,
        borderWidth: CGFloat,
        borderColor: NSColor,
        backingScale: CGFloat,
        isFlipped: Bool
    ) {
        let radius: CGFloat = 12
        let bgPath = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        theme.canvasBackground.withAlphaComponent(theme.isDark ? 0.55 : 0.72).setFill()
        bgPath.fill()

        let inset = borderWidth / 2
        let strokePath = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
        strokePath.lineWidth = borderWidth
        borderColor.setStroke()
        strokePath.stroke()

        let pad: CGFloat = 12
        let innerW = max(40, rect.width - pad * 2)
        let headerH: CGFloat = 18

        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: DesignTokens.fontSmall(11),
            .foregroundColor: theme.inkSecondary,
        ]
        let labelMidY = GotooTextMetrics.drawOpticallyCenteredText(
            tile.label,
            attributes: headerAttrs,
            in: NSRect(x: rect.minX + pad + 18, y: rect.minY + pad, width: max(20, innerW - 18), height: headerH),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: backingScale
        )
        GotooSymbolMetrics.drawCenteredSymbol(
            tile.symbol,
            pointSize: 11.5,
            weight: .medium,
            tint: tile.accentTint,
            in: NSRect(x: rect.minX + pad, y: labelMidY - 7, width: 14, height: 14),
            backingScale: backingScale,
            isFlipped: isFlipped
        )

        GotooTextMetrics.drawOpticallyCenteredText(
            tile.primaryValue,
            attributes: [
                .font: DesignTokens.fontTitle(13.5),
                .foregroundColor: theme.inkPrimary,
            ],
            in: NSRect(x: rect.minX + pad, y: rect.minY + pad + headerH + 8, width: innerW, height: 22),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: backingScale
        )

        let secondaryY = rect.minY + pad + headerH + 34
        GotooTextMetrics.drawOpticallyCenteredText(
            tile.secondaryValue,
            attributes: [
                .font: DesignTokens.fontMonoDigits(10.5),
                .foregroundColor: theme.inkSecondary,
            ],
            in: NSRect(x: rect.minX + pad, y: secondaryY, width: innerW, height: 16),
            alignment: .left,
            isFlipped: isFlipped,
            backingScale: backingScale
        )

        if let fraction = tile.progressFraction {
            let clamped = CGFloat(min(1.0, max(0.0, fraction)))
            let barH: CGFloat = 5
            let barY = rect.maxY - pad - barH
            let trackRect = NSRect(x: rect.minX + pad, y: barY, width: innerW, height: barH)
            let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: barH / 2, yRadius: barH / 2)
            theme.progressTrack.setFill()
            trackPath.fill()

            if clamped > 0 {
                let fillW = max(barH, floor(innerW * clamped))
                let fillRect = NSRect(x: trackRect.minX, y: barY, width: fillW, height: barH)
                let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: barH / 2, yRadius: barH / 2)
                tile.accentTint.setFill()
                fillPath.fill()
            }
        }
    }
}
