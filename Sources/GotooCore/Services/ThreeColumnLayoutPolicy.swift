import AppKit

/// Display state for collapsible side columns (left sidebar and right panel).
public enum ColumnDisplayState: String, Codable, Sendable, CaseIterable, Equatable {
    case hidden
    case compactMin
    case optimal
}

/// Window tiling / split classification inferred from window and screen visible dimensions.
public enum WindowSplitClassification: String, Sendable, Equatable {
    case standard
    case topBottomHalf
    case leftRightHalf
    case quarterTile
    case narrowCustom
}

/// Deterministic three-column responsive layout decision for a given window and screen geometry.
public struct ThreeColumnLayoutDecision: Sendable, Equatable {
    public let classification: WindowSplitClassification
    public let autoCompactWidthThreshold: CGFloat
    public let isCompactWindow: Bool
    public let autoCompactSideColumns: Bool
    public let leftState: ColumnDisplayState
    public let rightState: ColumnDisplayState
    public let effectiveCenterMinWidth: CGFloat
    public let effectiveRightMinWidth: CGFloat
}

/// Pure policy engine for three-column adaptive layout and MacBook / external monitor split-screen detection.
public enum ThreeColumnLayoutPolicy: Sendable {
    public static func autoCompactWidthThreshold(forScreenVisibleWidth screenVisibleWidth: CGFloat) -> CGFloat {
        guard screenVisibleWidth > 0 else {
            return DesignTokens.splitScreenAutoCompactMinWidth
        }
        return min(
            DesignTokens.splitScreenAutoCompactMaxWidth,
            max(DesignTokens.splitScreenAutoCompactMinWidth, ceil(screenVisibleWidth * 0.5))
        )
    }

    public static func evaluate(
        windowSize: NSSize,
        screenVisibleSize: NSSize,
        sidebarVisible: Bool,
        desktopSidebarCompactRail: Bool,
        rightPanelVisible: Bool,
        desktopRightCompactMin: Bool
    ) -> ThreeColumnLayoutDecision {
        let threshold = autoCompactWidthThreshold(forScreenVisibleWidth: screenVisibleSize.width)
        let isCompactWindow = windowSize.width > 0 && windowSize.width < DesignTokens.compactWindowWidthThreshold
        let isNarrowWidth = windowSize.width > 0 && windowSize.width <= threshold
        let halfHeightThreshold =
            screenVisibleSize.height > 0
            ? max(DesignTokens.minWindowSize.height, ceil(screenVisibleSize.height * 0.5))
            : 0
        let isHalfHeightOrLess = halfHeightThreshold > 0 && windowSize.height > 0 && windowSize.height <= halfHeightThreshold
        let screenHalfWidth = screenVisibleSize.width > 0 ? ceil(screenVisibleSize.width * 0.5) : threshold

        let classification: WindowSplitClassification
        if isNarrowWidth {
            if isHalfHeightOrLess {
                classification = .quarterTile
            } else if screenHalfWidth <= DesignTokens.splitScreenAutoCompactMaxWidth {
                classification = .leftRightHalf
            } else {
                classification = .narrowCustom
            }
        } else if isHalfHeightOrLess {
            classification = .topBottomHalf
        } else {
            classification = .standard
        }

        let autoCompact = isNarrowWidth
        let leftState: ColumnDisplayState =
            !sidebarVisible
            ? .hidden
            : ((autoCompact || desktopSidebarCompactRail) ? .compactMin : .optimal)
        let rightState: ColumnDisplayState =
            !rightPanelVisible
            ? .hidden
            : ((autoCompact || desktopRightCompactMin) ? .compactMin : .optimal)
        let effectiveCenterMinWidth = isCompactWindow ? DesignTokens.centerCompactMinWidth : DesignTokens.centerMinWidth
        let effectiveRightMinWidth = isCompactWindow ? DesignTokens.previewCompactMinWidth : DesignTokens.previewMinWidth

        return ThreeColumnLayoutDecision(
            classification: classification,
            autoCompactWidthThreshold: threshold,
            isCompactWindow: isCompactWindow,
            autoCompactSideColumns: autoCompact,
            leftState: leftState,
            rightState: rightState,
            effectiveCenterMinWidth: effectiveCenterMinWidth,
            effectiveRightMinWidth: effectiveRightMinWidth
        )
    }
}
