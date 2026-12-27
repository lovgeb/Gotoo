import AppKit
import Foundation

/// Core built-in file actions that can be pinned to the floating Quick Actions bar
/// and the top strip of `FileContextMenu`.
public enum CoreQuickActionID: String, CaseIterable, Codable, Sendable {
    case copy = "core.copy"
    case cut = "core.cut"
    case rename = "core.rename"
    case duplicate = "core.duplicate"
    case quickLook = "core.quickLook"
    case share = "core.share"
    case showInfo = "core.showInfo"
    case moveToTrash = "core.moveToTrash"

    public var localizedTitle: String {
        switch self {
        case .copy:
            return GotooL10n.text("contextMenu.copy", defaultValue: "Copy")
        case .cut:
            return GotooL10n.text("contextMenu.cut", defaultValue: "Cut")
        case .rename:
            return GotooL10n.text("contextMenu.rename", defaultValue: "Rename")
        case .duplicate:
            return GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate")
        case .quickLook:
            return GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look")
        case .share:
            return GotooL10n.text("contextMenu.share", defaultValue: "Share…")
        case .showInfo:
            return GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info")
        case .moveToTrash:
            return GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash")
        }
    }

    public var symbolName: String {
        switch self {
        case .copy:
            return "doc.on.doc"
        case .cut:
            return "scissors"
        case .rename:
            return "pencil"
        case .duplicate:
            return "plus.square.on.square"
        case .quickLook:
            return "eye"
        case .share:
            return "square.and.arrow.up"
        case .showInfo:
            return "info.circle"
        case .moveToTrash:
            return "trash"
        }
    }

    public var shortcutActionID: ShortcutActionID? {
        switch self {
        case .copy:
            return .copy
        case .cut:
            return .cut
        case .rename:
            return .rename
        case .duplicate:
            return .duplicate
        case .quickLook:
            return .quickLook
        case .share:
            return nil
        case .showInfo:
            return .showInfo
        case .moveToTrash:
            return .moveToTrash
        }
    }

    public var isDestructive: Bool {
        self == .moveToTrash
    }
}

/// Stable identifiers for top-level local selection entries in `FileContextMenu`.
public enum ContextMenuItemID: String, CaseIterable, Codable, Sendable {
    case open
    case quickLook
    case openWith
    case compare
    case rename
    case copy
    case cut
    case duplicate
    case showInfo
    case share
    case quickActions
    case trash
    case developerTools
    case archive
    case aiSmart
    case moreActions

    public var localizedTitle: String {
        switch self {
        case .open:
            return GotooL10n.text("contextMenu.open", defaultValue: "Open")
        case .quickLook:
            return GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look")
        case .openWith:
            return GotooL10n.text("contextMenu.openWith", defaultValue: "Open With")
        case .compare:
            return GotooL10n.text("contextMenu.compare", defaultValue: "Compare")
        case .rename:
            return GotooL10n.text("contextMenu.rename", defaultValue: "Rename")
        case .copy:
            return GotooL10n.text("contextMenu.copy", defaultValue: "Copy")
        case .cut:
            return GotooL10n.text("contextMenu.cut", defaultValue: "Cut")
        case .duplicate:
            return GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate")
        case .showInfo:
            return GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info")
        case .share:
            return GotooL10n.text("contextMenu.share", defaultValue: "Share…")
        case .quickActions:
            return GotooL10n.text("contextMenu.quickActions", defaultValue: "Quick Actions")
        case .trash:
            return GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash")
        case .developerTools:
            return GotooL10n.text("contextMenu.developerTools", defaultValue: "Developer Tools")
        case .archive:
            return GotooL10n.text("contextMenu.archiveSubmenu", defaultValue: "Compress & Extract")
        case .aiSmart:
            return GotooL10n.text("contextMenu.aiSmart", defaultValue: "AI Smart Actions")
        case .moreActions:
            return GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions")
        }
    }

    public var symbolName: String {
        switch self {
        case .open:
            return "arrow.up.right.square"
        case .quickLook:
            return "eye"
        case .openWith:
            return "app.badge"
        case .compare:
            return "square.split.2x1"
        case .rename:
            return "pencil"
        case .copy:
            return "doc.on.doc"
        case .cut:
            return "scissors"
        case .duplicate:
            return "plus.square.on.square"
        case .showInfo:
            return "info.circle"
        case .share:
            return "square.and.arrow.up"
        case .quickActions:
            return "bolt.circle"
        case .trash:
            return "trash"
        case .developerTools:
            return "chevron.left.forwardslash.chevron.right"
        case .archive:
            return "doc.zipper"
        case .aiSmart:
            return "sparkles"
        case .moreActions:
            return "ellipsis.circle"
        }
    }

    /// Whether the user is allowed to hide this entry in Settings.
    /// Destructive safety items (Move to Trash / Delete Immediately / Put Back) stay visible.
    public var isHideable: Bool {
        self != .trash
    }

    /// Default visual section group used to emit clean separators between sections.
    public var defaultSectionGroup: Int {
        switch self {
        case .open, .quickLook, .openWith, .compare:
            return 0
        case .rename, .copy, .cut, .duplicate, .showInfo, .share, .quickActions:
            return 1
        case .trash:
            return 2
        case .developerTools, .archive, .aiSmart, .moreActions:
            return 3
        }
    }
}

/// Option displayed in the Settings pinned Quick Actions picker and reorder list.
public struct PinnedQuickActionOption: Identifiable, Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case core(CoreQuickActionID)
        case service(QuickActionCategory)
    }

    public let id: String
    public let title: String
    public let symbolName: String
    public let source: Source

    public init(id: String, title: String, symbolName: String, source: Source) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.source = source
    }
}

/// Concrete pinned Quick Action ready for display in the floating bar or context menu strip.
public struct ResolvedPinnedQuickAction: Identifiable, Equatable, Sendable {
    public enum Payload: Equatable, Sendable {
        case core(CoreQuickActionID)
        case service(QuickActionDescriptor)
    }

    public let id: String
    public let title: String
    public let symbolName: String
    public let shortcutActionID: ShortcutActionID?
    public let isEnabled: Bool
    public let isDestructive: Bool
    public let payload: Payload

    public init(
        id: String,
        title: String,
        symbolName: String,
        shortcutActionID: ShortcutActionID?,
        isEnabled: Bool,
        isDestructive: Bool,
        payload: Payload
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.shortcutActionID = shortcutActionID
        self.isEnabled = isEnabled
        self.isDestructive = isDestructive
        self.payload = payload
    }

    public var contextAction: FileContextMenu.ContextAction {
        switch payload {
        case .core(let core):
            switch core {
            case .copy: return .copy
            case .cut: return .cut
            case .rename: return .rename
            case .duplicate: return .duplicate
            case .quickLook: return .quickLook
            case .share: return .share
            case .showInfo: return .showInfo
            case .moveToTrash: return .moveToTrash
            }
        case .service(let descriptor):
            return .quickAction(descriptor)
        }
    }
}

/// Resolves pinned Quick Actions and context menu customization rules against selections and settings.
public enum QuickActionsCatalog {

    /// Resolves up to `UserSettings.maxPinnedQuickActions` applicable pinned actions for a local selection.
    public static func resolvePinnedActions(
        pinnedIDs: [String],
        for entries: [FileEntry],
        directory: URL? = nil,
        serviceActions: [QuickActionDescriptor]
    ) -> [ResolvedPinnedQuickAction] {
        let localEntries = entries.filter { QuickActionsService.isLocalMaterializedEntry($0) }
        guard !localEntries.isEmpty else { return [] }

        let serviceByID = Dictionary(serviceActions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let single = entries.count == 1
        let isTrashSelection =
            (directory.map { FileService.isTrashDirectory($0) } ?? false)
            || entries.allSatisfy { !$0.isRemote && FileService.isTrashDirectory($0.url.deletingLastPathComponent()) }

        var resolved: [ResolvedPinnedQuickAction] = []
        var seen: Set<String> = []

        for rawID in pinnedIDs {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }

            if let core = CoreQuickActionID(rawValue: trimmed) {
                if core == .moveToTrash && isTrashSelection {
                    continue
                }
                if core == .rename && !single {
                    continue
                }
                resolved.append(
                    ResolvedPinnedQuickAction(
                        id: core.rawValue,
                        title: core.localizedTitle,
                        symbolName: core.symbolName,
                        shortcutActionID: core.shortcutActionID,
                        isEnabled: true,
                        isDestructive: core.isDestructive,
                        payload: .core(core)
                    )
                )
            } else if let descriptor = serviceByID[trimmed] {
                resolved.append(
                    ResolvedPinnedQuickAction(
                        id: descriptor.id,
                        title: descriptor.title,
                        symbolName: descriptor.symbolName,
                        shortcutActionID: nil,
                        isEnabled: true,
                        isDestructive: false,
                        payload: .service(descriptor)
                    )
                )
            }

            if resolved.count >= UserSettings.maxPinnedQuickActions {
                break
            }
        }

        return resolved
    }

    /// Returns all selectable Quick Actions for the Settings picker (core actions, built-in transforms,
    /// Create PDF, and cached Automator workflows / macOS Shortcuts).
    public static func allSelectableOptions(
        externalActions: (automator: [QuickActionDescriptor], shortcuts: [QuickActionDescriptor]) = QuickActionsService.shared.cachedExternalActions()
    ) -> [PinnedQuickActionOption] {
        var options: [PinnedQuickActionOption] = CoreQuickActionID.allCases.map { core in
            PinnedQuickActionOption(
                id: core.rawValue,
                title: core.localizedTitle,
                symbolName: core.symbolName,
                source: .core(core)
            )
        }

        for transform in ImageTransform.allCases {
            options.append(
                PinnedQuickActionOption(
                    id: "builtin.image.\(transform.rawValue)",
                    title: transform.localizedTitle,
                    symbolName: symbolName(for: transform),
                    source: .service(.builtIn)
                )
            )
        }

        options.append(
            PinnedQuickActionOption(
                id: "builtin.createPDF",
                title: GotooL10n.text(
                    "quickActions.createPDF",
                    defaultValue: "Create PDF",
                    comment: "Built-in Quick Action to create a PDF from selected images or PDFs"
                ),
                symbolName: "doc.richtext",
                source: .service(.builtIn)
            )
        )

        for workflow in externalActions.automator {
            options.append(
                PinnedQuickActionOption(
                    id: workflow.id,
                    title: workflow.title,
                    symbolName: workflow.symbolName,
                    source: .service(.automator)
                )
            )
        }

        for shortcut in externalActions.shortcuts {
            options.append(
                PinnedQuickActionOption(
                    id: shortcut.id,
                    title: shortcut.title,
                    symbolName: shortcut.symbolName,
                    source: .service(.shortcut)
                )
            )
        }

        return options
    }

    /// Resolves a display option for a saved pinned ID, including external actions not currently in cache.
    public static func displayOption(
        for id: String,
        options: [PinnedQuickActionOption]? = nil
    ) -> PinnedQuickActionOption {
        let catalog = options ?? allSelectableOptions()
        if let found = catalog.first(where: { $0.id == id }) {
            return found
        }
        if id.hasPrefix("automator.") {
            let rawPath = String(id.dropFirst("automator.".count))
            let title = URL(fileURLWithPath: rawPath).deletingPathExtension().lastPathComponent
            return PinnedQuickActionOption(
                id: id,
                title: title.isEmpty ? id : title,
                symbolName: "gearshape.2",
                source: .service(.automator)
            )
        }
        if id.hasPrefix("shortcut.") {
            let name = String(id.dropFirst("shortcut.".count))
            return PinnedQuickActionOption(
                id: id,
                title: name.isEmpty ? id : name,
                symbolName: "square.2.layers.3d",
                source: .service(.shortcut)
            )
        }
        return PinnedQuickActionOption(
            id: id,
            title: id,
            symbolName: "bolt.circle",
            source: .service(.builtIn)
        )
    }

    /// Returns all `ContextMenuItemID` values in the user's effective display order,
    /// appending any newly introduced cases in their default order.
    public static func resolvedContextMenuOrder(savedOrder: [String]) -> [ContextMenuItemID] {
        var result: [ContextMenuItemID] = []
        var seen: Set<ContextMenuItemID> = []

        for raw in savedOrder {
            if let item = ContextMenuItemID(rawValue: raw), seen.insert(item).inserted {
                result.append(item)
            }
        }
        for item in ContextMenuItemID.allCases where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    /// Returns whether a top-level context menu item should be shown for the given hidden set.
    public static func isContextMenuItemVisible(_ id: ContextMenuItemID, hiddenIDs: Set<String>) -> Bool {
        guard id.isHideable else { return true }
        return !hiddenIDs.contains(id.rawValue)
    }

    private static func symbolName(for transform: ImageTransform) -> String {
        switch transform {
        case .rotateLeft90: return "rotate.left"
        case .rotateRight90: return "rotate.right"
        case .flipHorizontal: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .flipVertical: return "arrow.up.and.down.righttriangle.up.righttriangle.down"
        }
    }
}
