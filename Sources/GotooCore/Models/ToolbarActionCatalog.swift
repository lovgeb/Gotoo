import CoreGraphics
import Foundation

/// Typed catalog of optional, user-customizable actions in the center strip of `ToolbarView`.
/// Locked right-panel switchers (`pluginBtn`, `terminalBtn`, `previewBtn`) and bottom-left search
/// are intentionally excluded to enforce `docs/stitch-ui-guardrails.md`.
public enum ToolbarActionID: String, CaseIterable, Codable, Hashable, Sendable {
    case layout
    case syncBrowsing
    case stash
    case share
    case airDrop
    case appearance
    case newFolder
    case moveToTrash
    case rename
    case compress
    case quickLook
    case getInfo
    case connectServer
    case showHiddenFiles
    case newTab
    case flatView

    /// Default Group B toolbar action arrangement matching Gotoo's classic layout.
    public static let defaultOrder: [ToolbarActionID] = [
        .layout,
        .syncBrowsing,
        .stash,
        .share,
        .appearance,
    ]

    /// Whether this action is part of the built-in workspace/chrome tool set (vs. a daily file action).
    public var isWorkspaceTool: Bool {
        switch self {
        case .layout, .syncBrowsing, .stash, .share, .appearance:
            return true
        case .airDrop, .newFolder, .moveToTrash, .rename, .compress, .quickLook, .getInfo, .connectServer, .showHiddenFiles, .newTab, .flatView:
            return false
        }
    }

    public var localizedTitle: String {
        switch self {
        case .layout:
            return GotooL10n.text("toolbar.action.layout", defaultValue: "Pane Layout")
        case .syncBrowsing:
            return GotooL10n.text("toolbar.action.syncBrowsing", defaultValue: "Sync Browsing")
        case .stash:
            return GotooL10n.text("toolbar.action.stash", defaultValue: "Stash Shelf")
        case .share:
            return GotooL10n.text("toolbar.share", defaultValue: "Share")
        case .airDrop:
            return GotooL10n.text("toolbar.action.airDrop", defaultValue: "AirDrop")
        case .appearance:
            return GotooL10n.text("toolbar.action.appearance", defaultValue: "Appearance")
        case .newFolder:
            return GotooL10n.text("toolbar.action.newFolder", defaultValue: "New Folder")
        case .moveToTrash:
            return GotooL10n.text("toolbar.action.moveToTrash", defaultValue: "Move to Trash")
        case .rename:
            return GotooL10n.text("toolbar.action.rename", defaultValue: "Rename")
        case .compress:
            return GotooL10n.text("toolbar.action.compress", defaultValue: "Compress")
        case .quickLook:
            return GotooL10n.text("toolbar.action.quickLook", defaultValue: "Quick Look")
        case .getInfo:
            return GotooL10n.text("toolbar.action.getInfo", defaultValue: "Get Info")
        case .connectServer:
            return GotooL10n.text("toolbar.action.connectServer", defaultValue: "Connect to Server")
        case .showHiddenFiles:
            return GotooL10n.text("toolbar.action.showHiddenFiles", defaultValue: "Show Hidden Files")
        case .newTab:
            return GotooL10n.text("toolbar.action.newTab", defaultValue: "New Tab")
        case .flatView:
            return GotooL10n.text("toolbar.action.flatView", defaultValue: "Flat View")
        }
    }

    public var symbolName: String {
        switch self {
        case .layout:
            return PaneLayout.vertical.symbol
        case .syncBrowsing:
            return "arrow.left.arrow.right"
        case .stash:
            return "tray.and.arrow.down"
        case .share:
            return "square.and.arrow.up"
        case .airDrop:
            return "airdrop"
        case .appearance:
            return "moon"
        case .newFolder:
            return "folder.badge.plus"
        case .moveToTrash:
            return "trash"
        case .rename:
            return "pencil"
        case .compress:
            return "archivebox"
        case .quickLook:
            return "eye"
        case .getInfo:
            return "info.circle"
        case .connectServer:
            return "network"
        case .showHiddenFiles:
            return "eye.slash"
        case .newTab:
            return "plus.square.on.square"
        case .flatView:
            return "list.bullet.indent"
        }
    }

    public var shortcutActionID: ShortcutActionID? {
        switch self {
        case .layout:
            return .cycleLayout
        case .syncBrowsing:
            return .toggleSyncBrowsing
        case .stash:
            return .toggleStash
        case .share:
            return nil
        case .airDrop:
            return .airDrop
        case .appearance:
            return .toggleDarkMode
        case .newFolder:
            return .newFolder
        case .moveToTrash:
            return .moveToTrash
        case .rename:
            return .rename
        case .compress:
            return nil
        case .quickLook:
            return .quickLook
        case .getInfo:
            return .showInfo
        case .connectServer:
            return .connectServer
        case .showHiddenFiles:
            return .toggleHidden
        case .newTab:
            return .newTab
        case .flatView:
            return .toggleFlatView
        }
    }

    /// Normalizes a raw persisted list of action identifiers:
    /// - Drops unknown identifiers safely.
    /// - Deduplicates while preserving user-specified order.
    /// - Preserves an explicitly empty array `[]` (user hid all optional buttons).
    /// - Falls back to `defaultOrder` when a non-empty raw array contained only unknown identifiers.
    public static func normalize(rawIDs: [String]) -> [ToolbarActionID] {
        if rawIDs.isEmpty {
            return []
        }
        var seen = Set<ToolbarActionID>()
        var resolved: [ToolbarActionID] = []
        for raw in rawIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = ToolbarActionID(rawValue: trimmed) else { continue }
            if seen.insert(id).inserted {
                resolved.append(id)
            }
        }
        return resolved.isEmpty ? defaultOrder : resolved
    }

    /// Deduplicates an ordered list of typed action IDs while preserving order.
    public static func deduplicated(_ ids: [ToolbarActionID]) -> [ToolbarActionID] {
        var seen = Set<ToolbarActionID>()
        var result: [ToolbarActionID] = []
        for id in ids where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }
}

/// Snapshot of active-pane selection and workspace capabilities driving custom toolbar button states.
public struct ToolbarSelectionState: Equatable, Sendable {
    public var canCreateFolder: Bool
    public var canTrashSelection: Bool
    public var canRenameSelection: Bool
    public var canCompressSelection: Bool
    public var canQuickLookSelection: Bool
    public var canGetInfoSelection: Bool
    public var canShareSelection: Bool
    public var canAirDropSelection: Bool
    public var showHiddenFiles: Bool
    public var canToggleFlatView: Bool
    public var isFlatViewActive: Bool

    public init(
        canCreateFolder: Bool = true,
        canTrashSelection: Bool = false,
        canRenameSelection: Bool = false,
        canCompressSelection: Bool = false,
        canQuickLookSelection: Bool = false,
        canGetInfoSelection: Bool = false,
        canShareSelection: Bool = false,
        canAirDropSelection: Bool = false,
        showHiddenFiles: Bool = false,
        canToggleFlatView: Bool = false,
        isFlatViewActive: Bool = false
    ) {
        self.canCreateFolder = canCreateFolder
        self.canTrashSelection = canTrashSelection
        self.canRenameSelection = canRenameSelection
        self.canCompressSelection = canCompressSelection
        self.canQuickLookSelection = canQuickLookSelection
        self.canGetInfoSelection = canGetInfoSelection
        self.canShareSelection = canShareSelection
        self.canAirDropSelection = canAirDropSelection
        self.showHiddenFiles = showHiddenFiles
        self.canToggleFlatView = canToggleFlatView
        self.isFlatViewActive = isFlatViewActive
    }
}

/// Responsive layout result for the customizable Group B toolbar strip.
public struct ToolbarActionLayoutPlan: Equatable, Sendable {
    public let tier: Int
    public let usesCompactViewMode: Bool
    public let visibleActionIDs: [ToolbarActionID]
    public let overflowActionIDs: [ToolbarActionID]
    public let showsOverflowButton: Bool

    public var hasGroupBContent: Bool {
        !visibleActionIDs.isEmpty || showsOverflowButton
    }

    public static func stripWidth(forButtonCount count: Int, buttonWidth: CGFloat = 26, spacing: CGFloat = 3) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * buttonWidth + CGFloat(count - 1) * spacing
    }

    /// Computes which customized actions fit inline and which spill into `overflowBtn`
    /// while guaranteeing zero overlap with navigation controls and the locked top-right switcher cluster.
    public static func compute(
        availableWidth: CGFloat,
        eligibleActionIDs: [ToolbarActionID],
        viewModeSegWidth: CGFloat,
        compactViewModeWidth: CGFloat = 26,
        sortWidth: CGFloat = 26,
        viewSortGap: CGFloat = 4,
        separatorWidth: CGFloat = 13,
        rightClusterReservedWidth: CGFloat = 0,
        buttonWidth: CGFloat = 26,
        buttonSpacing: CGFloat = 3
    ) -> ToolbarActionLayoutPlan {
        let groupASegWidth = viewModeSegWidth + viewSortGap + sortWidth
        let groupACompactWidth = compactViewModeWidth + viewSortGap + sortWidth

        if eligibleActionIDs.isEmpty {
            let tier1Required = rightClusterReservedWidth + groupASegWidth
            let tier = availableWidth >= tier1Required ? 1 : 2
            return ToolbarActionLayoutPlan(
                tier: tier,
                usesCompactViewMode: tier != 1,
                visibleActionIDs: [],
                overflowActionIDs: [],
                showsOverflowButton: false
            )
        }

        let fullGroupBWidth = stripWidth(forButtonCount: eligibleActionIDs.count, buttonWidth: buttonWidth, spacing: buttonSpacing)
        let tier1Required = rightClusterReservedWidth + separatorWidth + fullGroupBWidth + groupASegWidth
        if availableWidth >= tier1Required {
            return ToolbarActionLayoutPlan(
                tier: 1,
                usesCompactViewMode: false,
                visibleActionIDs: eligibleActionIDs,
                overflowActionIDs: [],
                showsOverflowButton: false
            )
        }

        let tier2Required = rightClusterReservedWidth + separatorWidth + fullGroupBWidth + groupACompactWidth
        if availableWidth >= tier2Required {
            return ToolbarActionLayoutPlan(
                tier: 2,
                usesCompactViewMode: true,
                visibleActionIDs: eligibleActionIDs,
                overflowActionIDs: [],
                showsOverflowButton: false
            )
        }

        // Spill excess items into overflowBtn; reserve minimal breathing room beside navGroupBg in Tier 3.
        let fixedOverhead = rightClusterReservedWidth + separatorWidth + groupACompactWidth
        let tier3BreathingGap: CGFloat = 12
        let groupBBudget = availableWidth - fixedOverhead - tier3BreathingGap
        let maxVisibleBeforeOverflow = max(0, eligibleActionIDs.count - 1)
        let step = buttonWidth + buttonSpacing
        let fittingVisibleCount: Int
        if groupBBudget >= buttonWidth + step && maxVisibleBeforeOverflow > 0 {
            let rawCount = Int(floor((groupBBudget - buttonWidth) / step))
            fittingVisibleCount = max(0, min(maxVisibleBeforeOverflow, rawCount))
        } else {
            fittingVisibleCount = 0
        }

        if fittingVisibleCount >= 1 {
            return ToolbarActionLayoutPlan(
                tier: 3,
                usesCompactViewMode: true,
                visibleActionIDs: Array(eligibleActionIDs.prefix(fittingVisibleCount)),
                overflowActionIDs: Array(eligibleActionIDs.dropFirst(fittingVisibleCount)),
                showsOverflowButton: true
            )
        }

        return ToolbarActionLayoutPlan(
            tier: 4,
            usesCompactViewMode: true,
            visibleActionIDs: [],
            overflowActionIDs: eligibleActionIDs,
            showsOverflowButton: true
        )
    }
}
