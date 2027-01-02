import AppKit
import Foundation

/// 可用户自定义绑定的核心快捷命令枚举（对应主菜单项与命令面板）。
public enum ShortcutActionID: String, CaseIterable, Codable, Sendable {
    case openPreferences
    case newWindow
    case newTab
    case newPaneTab
    case reopenClosedTab
    case closeTab
    case closeWindow
    case nextTab
    case previousTab
    case nextPaneTab
    case previousPaneTab
    case togglePinPaneTab
    case toggleLockPaneTab
    case duplicatePaneTab
    case nextWorkspace
    case previousWorkspace
    case switchWorkspace1
    case switchWorkspace2
    case switchWorkspace3
    case switchWorkspace4
    case switchWorkspace5
    case switchWorkspace6
    case switchWorkspace7
    case switchWorkspace8
    case switchWorkspace9
    case newFolder
    case newFile
    case newFolderWithSelection
    case openSelected
    case quickLook
    case systemQuickLook
    case showQuickActionsBar
    case airDrop
    case showInfo
    case showInspector
    case showOriginal
    case makeSymlink
    case makeHardlink
    case editSymlinkTarget
    case convertMedia
    case emptyTrash
    case undo
    case redo
    case cut
    case copy
    case paste
    case moveHere
    case duplicate
    case rename
    case batchRename
    case putBack
    case moveToTrash
    case deleteDirectly
    case selectAll
    case invertSelection
    case selectSameType
    case matchSelect
    case deselectByPattern
    case quickFilter
    case focusSearch
    case viewList
    case viewIcons
    case viewGallery
    case viewColumns
    case viewSpatial
    case toggleFlatView
    case toggleFlatViewSelected
    case showViewOptions
    case sortByName
    case sortByKind
    case sortByDate
    case sortBySize
    case toggleSortDirection
    case toggleGroupByKind
    case groupByNone
    case groupByKind
    case groupByDateAdded
    case cycleLayout
    case cyclePane
    case swapPanes
    case syncPaneFolder
    case copyToOtherPane
    case moveToOtherPane
    case maximizePane
    case toggleSyncBrowsing
    case toggleSidebar
    case togglePreview
    case toggleRightPlugin
    case toggleRightTerminal
    case toggleStash
    case toggleHidden
    case toggleDarkMode
    case goBack
    case goForward
    case goUp
    case goHome
    case openBookmarks
    case openDirectoryHotlist
    case goDesktop
    case goDocuments
    case goDownloads
    case goApplications
    case goUtilities
    case goComputer
    case refresh
    case focusPath
    case goToFolder
    case zoomIn
    case zoomOut
    case zoomReset
    case zoomInText
    case zoomOutText
    case resetTextSize
    case connectServer
    case connectCloudDrive
    case commandPalette
    case showTasks
    case openTerminal
    case newTerminalSession
    case closeTerminalSession
    case sshQuickConnect
    case calcHash
    case folderSync
    case ejectAllAppDiskImages
    case aiOrganize
    case aiDedupe
    case aiAutoInbox
    case aiTimeline
    case tidyDownloads
    case smartClean
}

/// 快捷键预设方案（Gotoo 默认 vs Finder 兼容）。
public enum ShortcutPreset: String, CaseIterable, Codable, Sendable {
    case gotooDefault
    case finderCompatible

    public var localizedTitle: String {
        switch self {
        case .gotooDefault:
            return GotooL10n.text("shortcuts.preset.gotooDefault", defaultValue: "Gotoo Default")
        case .finderCompatible:
            return GotooL10n.text("shortcuts.preset.finderCompatible", defaultValue: "Finder Compatible")
        }
    }

    public var overrides: [ShortcutActionID: KeyBinding] {
        switch self {
        case .gotooDefault:
            return [:]
        case .finderCompatible:
            return [
                .duplicate: KeyBinding(key: "d", modifiers: [.command]),
                .goDesktop: KeyBinding(key: "d", modifiers: [.command, .shift]),
                .connectServer: KeyBinding(key: "k", modifiers: [.command, .shift]),
                .cycleLayout: KeyBinding(key: "b", modifiers: [.command, .option]),
                .openBookmarks: KeyBinding(key: "b", modifiers: [.command, .option, .shift]),
                .toggleDarkMode: KeyBinding(key: "d", modifiers: [.command, .option, .shift]),
            ]
        }
    }
}

/// 持久化按键组合，支持编解码与实时菜单同步。
public struct KeyBinding: Codable, Hashable, Sendable {
    public var keyEquivalent: String
    public var modifierFlagsRaw: UInt

    private static let allowedMask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    public var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifierFlagsRaw).intersection(Self.allowedMask)
    }

    public var menuKeyEquivalent: String {
        if modifierFlags.contains(.shift) && keyEquivalent == "`" {
            return "~"
        }
        return keyEquivalent
    }

    public init(key: String, modifiers: NSEvent.ModifierFlags = []) {
        self.keyEquivalent = key.lowercased()
        self.modifierFlagsRaw = modifiers.intersection(Self.allowedMask).rawValue
    }

    public var displayString: String {
        let mods = modifierFlags
        var prefix = ""
        if mods.contains(.control) { prefix += "⌃" }
        if mods.contains(.option) { prefix += "⌥" }
        if mods.contains(.shift) { prefix += "⇧" }
        if mods.contains(.command) { prefix += "⌘" }
        return prefix + Self.readableKeyName(keyEquivalent)
    }

    public static func readableKeyName(_ key: String) -> String {
        switch key {
        case " ": return "Space"
        case "\u{8}", "\u{7F}": return "⌫"
        case "\t": return "⇥"
        case "\u{F700}": return "↑"
        case "\u{F701}": return "↓"
        case "\u{F702}": return "←"
        case "\u{F703}": return "→"
        case "\u{F704}": return "F1"
        case "\u{F705}": return "F2"
        case "\u{F706}": return "F3"
        case "\u{F707}": return "F4"
        case "\u{F708}": return "F5"
        case "\u{F709}": return "F6"
        case "\u{F70A}": return "F7"
        case "\u{F70B}": return "F8"
        case "\u{F70C}": return "F9"
        case "\u{F70D}": return "F10"
        case "\u{F70E}": return "F11"
        case "\u{F70F}": return "F12"
        default: return key.uppercased()
        }
    }

    /// 从键盘事件解析有效的快捷键绑定；拒绝裸字母、Return、Esc 或仅修饰键。
    public static func from(event: NSEvent) -> KeyBinding? {
        if event.keyCode == 53 || event.keyCode == 36 || event.keyCode == 76 {
            return nil
        }
        let mods = event.modifierFlags.intersection(allowedMask)
        let key: String
        switch event.keyCode {
        case 51: key = "\u{8}"
        case 48: key = "\t"
        case 126: key = "\u{F700}"
        case 125: key = "\u{F701}"
        case 123: key = "\u{F702}"
        case 124: key = "\u{F703}"
        default:
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
            guard let first = chars.first, !first.isNewline else { return nil }
            key = String(first)
        }
        let hasPrimaryModifier = mods.contains(.command) || mods.contains(.option) || mods.contains(.control)
        let isSpecialSingleKey = (key == "/" || key == " ") || (key.unicodeScalars.first?.value ?? 0) >= 0xF704
        guard hasPrimaryModifier || (mods.isEmpty && isSpecialSingleKey) else {
            return nil
        }
        return KeyBinding(key: key, modifiers: mods)
    }

    public func matches(event: NSEvent) -> Bool {
        guard !keyEquivalent.isEmpty else { return false }
        let mods = event.modifierFlags.intersection(Self.allowedMask)
        guard mods == modifierFlags else { return false }

        switch event.keyCode {
        case 51:
            return keyEquivalent == "\u{8}" || keyEquivalent == "\u{7F}"
        case 48:
            return keyEquivalent == "\t"
        case 126:
            return keyEquivalent == "\u{F700}"
        case 125:
            return keyEquivalent == "\u{F701}"
        case 123:
            return keyEquivalent == "\u{F702}"
        case 124:
            return keyEquivalent == "\u{F703}"
        case 50:
            return keyEquivalent == "`" || keyEquivalent == "~"
        default:
            let chars = (event.charactersIgnoringModifiers ?? "").lowercased()
            return !chars.isEmpty && (chars == keyEquivalent || chars == menuKeyEquivalent)
        }
    }
}

public struct ShortcutDescriptor: Sendable {
    public let action: ShortcutActionID
    public let title: String
    public let category: String
    public let defaultBinding: KeyBinding
}

/// 集中维护全部可自定义快捷键，提供冲突检测与有效绑定解析。
public enum ShortcutRegistry {

    private static let catFile = GotooL10n.text("shortcuts.category.file", defaultValue: "File")
    private static let catEdit = GotooL10n.text("shortcuts.category.edit", defaultValue: "Edit")
    private static let catSelection = GotooL10n.text("shortcuts.category.selection", defaultValue: "Selection")
    private static let catView = GotooL10n.text("shortcuts.category.view", defaultValue: "View")
    private static let catSort = GotooL10n.text("shortcuts.category.sort", defaultValue: "Sort")
    private static let catPanes = GotooL10n.text("shortcuts.category.panes", defaultValue: "Panes")
    private static let catInterface = GotooL10n.text("shortcuts.category.interface", defaultValue: "Interface")
    private static let catNavigation = GotooL10n.text("shortcuts.category.navigation", defaultValue: "Navigation")
    private static let catTools = GotooL10n.text("shortcuts.category.tools", defaultValue: "Tools")
    private static let catAI = GotooL10n.text("shortcuts.category.ai", defaultValue: "AI Engine")

    public static let allDescriptors: [ShortcutDescriptor] = [
        // 文件与新建
        ShortcutDescriptor(
            action: .newWindow,
            title: GotooL10n.text("shortcuts.action.newWindow", defaultValue: "New Window"),
            category: catFile,
            defaultBinding: KeyBinding(key: "n", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .newTab,
            title: GotooL10n.text("shortcuts.action.newTab", defaultValue: "New Tab"),
            category: catFile,
            defaultBinding: KeyBinding(key: "t", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .reopenClosedTab,
            title: GotooL10n.text("shortcuts.action.reopenClosedTab", defaultValue: "Reopen Closed Tab"),
            category: catFile,
            defaultBinding: KeyBinding(key: "t", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .closeTab,
            title: GotooL10n.text("shortcuts.action.closeTab", defaultValue: "Close Current Pane / Tab"),
            category: catFile,
            defaultBinding: KeyBinding(key: "w", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .closeWindow,
            title: GotooL10n.text("shortcuts.action.closeWindow", defaultValue: "Close Window"),
            category: catFile,
            defaultBinding: KeyBinding(key: "w", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .nextTab,
            title: GotooL10n.text("shortcuts.action.nextTab", defaultValue: "Next Tab"),
            category: catFile,
            defaultBinding: KeyBinding(key: "]", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .previousTab,
            title: GotooL10n.text("shortcuts.action.previousTab", defaultValue: "Previous Tab"),
            category: catFile,
            defaultBinding: KeyBinding(key: "[", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .newFolder,
            title: GotooL10n.text("shortcuts.action.newFolder", defaultValue: "New Folder"),
            category: catFile,
            defaultBinding: KeyBinding(key: "n", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .newFile,
            title: GotooL10n.text("shortcuts.action.newFile", defaultValue: "New File"),
            category: catFile,
            defaultBinding: KeyBinding(key: "n", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .newFolderWithSelection,
            title: GotooL10n.text("shortcuts.action.newFolderWithSelection", defaultValue: "New Folder with Selection"),
            category: catFile,
            defaultBinding: KeyBinding(key: "n", modifiers: [.command, .control])
        ),
        ShortcutDescriptor(
            action: .openSelected,
            title: GotooL10n.text("shortcuts.action.openSelected", defaultValue: "Open Selected Items"),
            category: catFile,
            defaultBinding: KeyBinding(key: "o", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .quickLook,
            title: GotooL10n.text("shortcuts.action.quickLook", defaultValue: "Quick Look"),
            category: catFile,
            defaultBinding: KeyBinding(key: " ", modifiers: [])
        ),
        ShortcutDescriptor(
            action: .systemQuickLook,
            title: GotooL10n.text("shortcuts.action.systemQuickLook", defaultValue: "System Quick Look"),
            category: catFile,
            defaultBinding: KeyBinding(key: "y", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .showQuickActionsBar,
            title: GotooL10n.text("shortcuts.action.showQuickActionsBar", defaultValue: "Show Quick Actions Bar"),
            category: catFile,
            defaultBinding: KeyBinding(key: ".", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .airDrop,
            title: GotooL10n.text("shortcuts.action.airDrop", defaultValue: "AirDrop…"),
            category: catFile,
            defaultBinding: KeyBinding(key: "r", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .showInfo,
            title: GotooL10n.text("shortcuts.action.showInfo", defaultValue: "Get Info"),
            category: catFile,
            defaultBinding: KeyBinding(key: "i", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .showInspector,
            title: GotooL10n.text("shortcuts.action.showInspector", defaultValue: "Show Inspector"),
            category: catFile,
            defaultBinding: KeyBinding(key: "i", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .showOriginal,
            title: GotooL10n.text("shortcuts.action.showOriginal", defaultValue: "Show Original"),
            category: catFile,
            defaultBinding: KeyBinding(key: "l", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .makeSymlink,
            title: GotooL10n.text("shortcuts.action.makeSymlink", defaultValue: "Make Symlink…"),
            category: catFile,
            defaultBinding: KeyBinding(key: "l", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .makeHardlink,
            title: GotooL10n.text("shortcuts.action.makeHardlink", defaultValue: "Make Hardlink…"),
            category: catFile,
            defaultBinding: KeyBinding(key: "h", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .editSymlinkTarget,
            title: GotooL10n.text("shortcuts.action.editSymlinkTarget", defaultValue: "Edit Symlink Target…"),
            category: catFile,
            defaultBinding: KeyBinding(key: "l", modifiers: [.control, .shift])
        ),
        ShortcutDescriptor(
            action: .convertMedia,
            title: GotooL10n.text("shortcuts.action.convertMedia", defaultValue: "Convert & Shrink…"),
            category: catFile,
            defaultBinding: KeyBinding(key: "c", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .emptyTrash,
            title: GotooL10n.text("shortcuts.action.emptyTrash", defaultValue: "Empty Trash"),
            category: catFile,
            defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .openPreferences,
            title: GotooL10n.text("shortcuts.action.openPreferences", defaultValue: "Settings"),
            category: catFile,
            defaultBinding: KeyBinding(key: ",", modifiers: [.command])
        ),

        // 编辑与选择
        ShortcutDescriptor(
            action: .undo,
            title: GotooL10n.text("shortcuts.action.undo", defaultValue: "Undo File Operation"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "z", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .redo,
            title: GotooL10n.text("shortcuts.action.redo", defaultValue: "Redo File Operation"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "z", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .cut,
            title: GotooL10n.text("shortcuts.action.cut", defaultValue: "Cut"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "x", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .copy,
            title: GotooL10n.text("shortcuts.action.copy", defaultValue: "Copy"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "c", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .paste,
            title: GotooL10n.text("shortcuts.action.paste", defaultValue: "Paste"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "v", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .moveHere,
            title: GotooL10n.text("shortcuts.action.moveHere", defaultValue: "Move Items Here"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "v", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .duplicate,
            title: GotooL10n.text("shortcuts.action.duplicate", defaultValue: "Duplicate"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "b", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .rename,
            title: GotooL10n.text("shortcuts.action.rename", defaultValue: "Rename"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "\u{F705}", modifiers: [])
        ),
        ShortcutDescriptor(
            action: .batchRename,
            title: GotooL10n.text("shortcuts.action.batchRename", defaultValue: "Batch Rename"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "r", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .putBack,
            title: GotooL10n.text("shortcuts.action.putBack", defaultValue: "Put Back"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command, .control])
        ),
        ShortcutDescriptor(
            action: .moveToTrash,
            title: GotooL10n.text("shortcuts.action.moveToTrash", defaultValue: "Move to Trash"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .deleteDirectly,
            title: GotooL10n.text("shortcuts.action.deleteDirectly", defaultValue: "Delete Immediately"),
            category: catEdit,
            defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .selectAll,
            title: GotooL10n.text("shortcuts.action.selectAll", defaultValue: "Select All"),
            category: catSelection,
            defaultBinding: KeyBinding(key: "a", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .invertSelection,
            title: GotooL10n.text("shortcuts.action.invertSelection", defaultValue: "Invert Selection"),
            category: catSelection,
            defaultBinding: KeyBinding(key: "a", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .selectSameType,
            title: GotooL10n.text("shortcuts.action.selectSameType", defaultValue: "Select Same Type"),
            category: catSelection,
            defaultBinding: KeyBinding(key: "e", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .matchSelect,
            title: GotooL10n.text("shortcuts.action.matchSelect", defaultValue: "Match & Select"),
            category: catSelection,
            defaultBinding: KeyBinding(key: "f", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .deselectByPattern,
            title: GotooL10n.text("shortcuts.action.deselectByPattern", defaultValue: "Deselect by Pattern"),
            category: catSelection,
            defaultBinding: KeyBinding(key: "f", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .quickFilter,
            title: GotooL10n.text("shortcuts.action.quickFilter", defaultValue: "Inline Quick Filter"),
            category: catSelection,
            defaultBinding: KeyBinding(key: "/", modifiers: [])
        ),
        ShortcutDescriptor(
            action: .focusSearch,
            title: GotooL10n.text("shortcuts.action.focusSearch", defaultValue: "Focus Search Field"),
            category: catSelection,
            defaultBinding: KeyBinding(key: "f", modifiers: [.command])
        ),

        // 视图与工作区窗格
        ShortcutDescriptor(
            action: .viewList,
            title: GotooL10n.text("shortcuts.action.viewList", defaultValue: "List View"),
            category: catView,
            defaultBinding: KeyBinding(key: "1", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .viewIcons,
            title: GotooL10n.text("shortcuts.action.viewIcons", defaultValue: "Icon View"),
            category: catView,
            defaultBinding: KeyBinding(key: "2", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .viewGallery,
            title: GotooL10n.text("shortcuts.action.viewGallery", defaultValue: "Gallery View"),
            category: catView,
            defaultBinding: KeyBinding(key: "3", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .viewColumns,
            title: GotooL10n.text("shortcuts.action.viewColumns", defaultValue: "Column View"),
            category: catView,
            defaultBinding: KeyBinding(key: "4", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .viewSpatial,
            title: GotooL10n.text("shortcuts.action.viewSpatial", defaultValue: "Spatial View"),
            category: catView,
            defaultBinding: KeyBinding(key: "5", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .toggleFlatView,
            title: GotooL10n.text("shortcuts.action.toggleFlatView", defaultValue: "Flat View"),
            category: catView,
            defaultBinding: KeyBinding(key: "b", modifiers: [.control])
        ),
        ShortcutDescriptor(
            action: .toggleFlatViewSelected,
            title: GotooL10n.text("shortcuts.action.toggleFlatViewSelected", defaultValue: "Flat View for Selected Folders"),
            category: catView,
            defaultBinding: KeyBinding(key: "b", modifiers: [.control, .shift])
        ),
        ShortcutDescriptor(
            action: .showViewOptions,
            title: GotooL10n.text("shortcuts.action.showViewOptions", defaultValue: "Show View Options"),
            category: catView,
            defaultBinding: KeyBinding(key: "j", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .zoomIn,
            title: GotooL10n.text("shortcuts.action.zoomIn", defaultValue: "Zoom In Icons"),
            category: catView,
            defaultBinding: KeyBinding(key: "=", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .zoomOut,
            title: GotooL10n.text("shortcuts.action.zoomOut", defaultValue: "Zoom Out Icons"),
            category: catView,
            defaultBinding: KeyBinding(key: "-", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .zoomReset,
            title: GotooL10n.text("shortcuts.action.zoomReset", defaultValue: "Reset Icon Size"),
            category: catView,
            defaultBinding: KeyBinding(key: "0", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .zoomInText,
            title: GotooL10n.text("shortcuts.action.zoomInText", defaultValue: "Larger Text"),
            category: catView,
            defaultBinding: KeyBinding(key: "=", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .zoomOutText,
            title: GotooL10n.text("shortcuts.action.zoomOutText", defaultValue: "Smaller Text"),
            category: catView,
            defaultBinding: KeyBinding(key: "-", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .resetTextSize,
            title: GotooL10n.text("shortcuts.action.resetTextSize", defaultValue: "Actual Text Size"),
            category: catView,
            defaultBinding: KeyBinding(key: "0", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .sortByName,
            title: GotooL10n.text("shortcuts.action.sortByName", defaultValue: "Sort by Name"),
            category: catSort,
            defaultBinding: KeyBinding(key: "1", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .sortByKind,
            title: GotooL10n.text("shortcuts.action.sortByKind", defaultValue: "Sort by Kind"),
            category: catSort,
            defaultBinding: KeyBinding(key: "2", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .sortByDate,
            title: GotooL10n.text("shortcuts.action.sortByDate", defaultValue: "Sort by Date Modified"),
            category: catSort,
            defaultBinding: KeyBinding(key: "3", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .sortBySize,
            title: GotooL10n.text("shortcuts.action.sortBySize", defaultValue: "Sort by Size"),
            category: catSort,
            defaultBinding: KeyBinding(key: "4", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .toggleSortDirection,
            title: GotooL10n.text("shortcuts.action.toggleSortDirection", defaultValue: "Reverse Sort Order"),
            category: catSort,
            defaultBinding: KeyBinding(key: "r", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .toggleGroupByKind,
            title: GotooL10n.text("shortcuts.action.toggleGroupByKind", defaultValue: "Group / Ungroup by Kind"),
            category: catSort,
            defaultBinding: KeyBinding(key: "g", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .groupByNone,
            title: GotooL10n.text("shortcuts.action.groupByNone", defaultValue: "Group by None"),
            category: catSort,
            defaultBinding: KeyBinding(key: "0", modifiers: [.control, .option, .command])
        ),
        ShortcutDescriptor(
            action: .groupByKind,
            title: GotooL10n.text("shortcuts.action.groupByKind", defaultValue: "Group by Kind"),
            category: catSort,
            defaultBinding: KeyBinding(key: "1", modifiers: [.control, .option, .command])
        ),
        ShortcutDescriptor(
            action: .groupByDateAdded,
            title: GotooL10n.text("shortcuts.action.groupByDateAdded", defaultValue: "Group by Date Added"),
            category: catSort,
            defaultBinding: KeyBinding(key: "2", modifiers: [.control, .option, .command])
        ),
        ShortcutDescriptor(
            action: .cycleLayout,
            title: GotooL10n.text("shortcuts.action.cycleLayout", defaultValue: "Cycle Pane Layout"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "d", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .cyclePane,
            title: GotooL10n.text("shortcuts.action.cyclePane", defaultValue: "Switch Active Pane"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "\t", modifiers: [.control])
        ),
        ShortcutDescriptor(
            action: .swapPanes,
            title: GotooL10n.text("shortcuts.action.swapPanes", defaultValue: "Swap Dual Pane Folders"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "\\", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .syncPaneFolder,
            title: GotooL10n.text("shortcuts.action.syncPaneFolder", defaultValue: "Sync Folder to Other Pane"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "=", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .copyToOtherPane,
            title: GotooL10n.text("shortcuts.action.copyToOtherPane", defaultValue: "Copy to Other Pane"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "\u{F708}", modifiers: [])
        ),
        ShortcutDescriptor(
            action: .moveToOtherPane,
            title: GotooL10n.text("shortcuts.action.moveToOtherPane", defaultValue: "Move to Other Pane"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "\u{F709}", modifiers: [])
        ),
        ShortcutDescriptor(
            action: .maximizePane,
            title: GotooL10n.text("shortcuts.action.maximizePane", defaultValue: "Maximize / Restore Pane"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "m", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .toggleSyncBrowsing,
            title: GotooL10n.text("shortcuts.action.toggleSyncBrowsing", defaultValue: "Dual Pane Sync Browsing"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "d", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .newPaneTab,
            title: GotooL10n.text("shortcuts.action.newPaneTab", defaultValue: "New Tab in Active Pane"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "t", modifiers: [.control, .command])
        ),
        ShortcutDescriptor(
            action: .nextPaneTab,
            title: GotooL10n.text("shortcuts.action.nextPaneTab", defaultValue: "Next Pane Tab"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "]", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .previousPaneTab,
            title: GotooL10n.text("shortcuts.action.previousPaneTab", defaultValue: "Previous Pane Tab"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "[", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .togglePinPaneTab,
            title: GotooL10n.text("shortcuts.action.togglePinPaneTab", defaultValue: "Pin / Unpin Active Pane Tab"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "p", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .toggleLockPaneTab,
            title: GotooL10n.text("shortcuts.action.toggleLockPaneTab", defaultValue: "Lock / Unlock Active Pane Tab"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "l", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .duplicatePaneTab,
            title: GotooL10n.text("shortcuts.action.duplicatePaneTab", defaultValue: "Duplicate Active Pane Tab"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "t", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .previousWorkspace,
            title: GotooL10n.text("shortcuts.action.previousWorkspace", defaultValue: "Previous Workspace"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "[", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .nextWorkspace,
            title: GotooL10n.text("shortcuts.action.nextWorkspace", defaultValue: "Next Workspace"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "]", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace1,
            title: GotooL10n.text("shortcuts.action.switchWorkspace1", defaultValue: "Switch to Workspace 1"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "1", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace2,
            title: GotooL10n.text("shortcuts.action.switchWorkspace2", defaultValue: "Switch to Workspace 2"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "2", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace3,
            title: GotooL10n.text("shortcuts.action.switchWorkspace3", defaultValue: "Switch to Workspace 3"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "3", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace4,
            title: GotooL10n.text("shortcuts.action.switchWorkspace4", defaultValue: "Switch to Workspace 4"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "4", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace5,
            title: GotooL10n.text("shortcuts.action.switchWorkspace5", defaultValue: "Switch to Workspace 5"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "5", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace6,
            title: GotooL10n.text("shortcuts.action.switchWorkspace6", defaultValue: "Switch to Workspace 6"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "6", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace7,
            title: GotooL10n.text("shortcuts.action.switchWorkspace7", defaultValue: "Switch to Workspace 7"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "7", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace8,
            title: GotooL10n.text("shortcuts.action.switchWorkspace8", defaultValue: "Switch to Workspace 8"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "8", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .switchWorkspace9,
            title: GotooL10n.text("shortcuts.action.switchWorkspace9", defaultValue: "Switch to Workspace 9"),
            category: catPanes,
            defaultBinding: KeyBinding(key: "9", modifiers: [.control, .option])
        ),
        ShortcutDescriptor(
            action: .toggleSidebar,
            title: GotooL10n.text("shortcuts.action.toggleSidebar", defaultValue: "Show / Hide Sidebar"),
            category: catInterface,
            defaultBinding: KeyBinding(key: "s", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .togglePreview,
            title: GotooL10n.text("shortcuts.action.togglePreview", defaultValue: "Show / Hide Preview Inspector"),
            category: catInterface,
            defaultBinding: KeyBinding(key: "p", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .toggleRightPlugin,
            title: GotooL10n.text("shortcuts.action.toggleRightPlugin", defaultValue: "Show / Hide Right Plugin Panel"),
            category: catInterface,
            defaultBinding: KeyBinding(key: "p", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .toggleRightTerminal,
            title: GotooL10n.text("shortcuts.action.toggleRightTerminal", defaultValue: "Show / Hide Right Terminal"),
            category: catInterface,
            defaultBinding: KeyBinding(key: "`", modifiers: [.control, .shift])
        ),
        ShortcutDescriptor(
            action: .toggleStash,
            title: GotooL10n.text("shortcuts.action.toggleStash", defaultValue: "Show / Hide Stash Shelf"),
            category: catInterface,
            defaultBinding: KeyBinding(key: "s", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .toggleHidden,
            title: GotooL10n.text("shortcuts.action.toggleHidden", defaultValue: "Show / Hide Hidden Files"),
            category: catInterface,
            defaultBinding: KeyBinding(key: ".", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .toggleDarkMode,
            title: GotooL10n.text("shortcuts.action.toggleDarkMode", defaultValue: "Toggle Dark / Light Mode"),
            category: catInterface,
            defaultBinding: KeyBinding(key: "d", modifiers: [.command, .shift])
        ),

        // 导航与工具
        ShortcutDescriptor(
            action: .goBack,
            title: GotooL10n.text("shortcuts.action.goBack", defaultValue: "Back"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "[", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .goForward,
            title: GotooL10n.text("shortcuts.action.goForward", defaultValue: "Forward"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "]", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .goUp,
            title: GotooL10n.text("shortcuts.action.goUp", defaultValue: "Enclosing Folder"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "\u{F700}", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .goHome,
            title: GotooL10n.text("shortcuts.action.goHome", defaultValue: "Home"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "h", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .openBookmarks,
            title: GotooL10n.text("shortcuts.action.openBookmarks", defaultValue: "Bookmarks"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "b", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .openDirectoryHotlist,
            title: GotooL10n.text("shortcuts.action.openDirectoryHotlist", defaultValue: "Directory Hotlist…"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "d", modifiers: [.control])
        ),
        ShortcutDescriptor(
            action: .goDesktop,
            title: GotooL10n.text("shortcuts.action.goDesktop", defaultValue: "Desktop"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "d", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .goDocuments,
            title: GotooL10n.text("shortcuts.action.goDocuments", defaultValue: "Documents"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "o", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .goDownloads,
            title: GotooL10n.text("shortcuts.action.goDownloads", defaultValue: "Downloads"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "l", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .goApplications,
            title: GotooL10n.text("shortcuts.action.goApplications", defaultValue: "Applications"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "a", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .goUtilities,
            title: GotooL10n.text("shortcuts.action.goUtilities", defaultValue: "Utilities"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "u", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .goComputer,
            title: GotooL10n.text("shortcuts.action.goComputer", defaultValue: "Computer (Root)"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "c", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .refresh,
            title: GotooL10n.text("shortcuts.action.refresh", defaultValue: "Refresh"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "r", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .focusPath,
            title: GotooL10n.text("shortcuts.action.focusPath", defaultValue: "Edit Path"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "l", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .goToFolder,
            title: GotooL10n.text("shortcuts.action.goToFolder", defaultValue: "Go to Folder…"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "g", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .connectServer,
            title: GotooL10n.text("shortcuts.action.connectServer", defaultValue: "Connect to Server"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "k", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .connectCloudDrive,
            title: GotooL10n.text("shortcuts.action.connectCloudDrive", defaultValue: "Connect Cloud Drive…"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "k", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .commandPalette,
            title: GotooL10n.text("shortcuts.action.commandPalette", defaultValue: "Command Palette (Omnibar)"),
            category: catNavigation,
            defaultBinding: KeyBinding(key: "k", modifiers: [.command])
        ),
        ShortcutDescriptor(
            action: .smartClean,
            title: GotooL10n.text("shortcuts.action.smartClean", defaultValue: "Smart Clean"),
            category: catTools,
            defaultBinding: KeyBinding(key: "k", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .showTasks,
            title: GotooL10n.text("shortcuts.action.showTasks", defaultValue: "Task Queue"),
            category: catTools,
            defaultBinding: KeyBinding(key: "l", modifiers: [.command, .shift])
        ),
        ShortcutDescriptor(
            action: .openTerminal,
            title: GotooL10n.text("shortcuts.action.openTerminal", defaultValue: "Open Terminal Here"),
            category: catTools,
            defaultBinding: KeyBinding(key: "`", modifiers: [.control])
        ),
        ShortcutDescriptor(
            action: .newTerminalSession,
            title: GotooL10n.text("shortcuts.action.newTerminalSession", defaultValue: "New Terminal Tab"),
            category: catTools,
            defaultBinding: KeyBinding(key: "t", modifiers: [.control, .shift])
        ),
        ShortcutDescriptor(
            action: .closeTerminalSession,
            title: GotooL10n.text("shortcuts.action.closeTerminalSession", defaultValue: "Close Terminal Tab"),
            category: catTools,
            defaultBinding: KeyBinding(key: "w", modifiers: [.control, .shift])
        ),
        ShortcutDescriptor(
            action: .sshQuickConnect,
            title: GotooL10n.text("shortcuts.action.sshQuickConnect", defaultValue: "SSH Quick Connect…"),
            category: catTools,
            defaultBinding: KeyBinding(key: "s", modifiers: [.control, .shift])
        ),
        ShortcutDescriptor(
            action: .calcHash,
            title: GotooL10n.text("shortcuts.action.calcHash", defaultValue: "Calculate File Hash"),
            category: catTools,
            defaultBinding: KeyBinding(key: "h", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .folderSync,
            title: GotooL10n.text("shortcuts.action.folderSync", defaultValue: "Folder Sync Studio…"),
            category: catTools,
            defaultBinding: KeyBinding(key: "s", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .ejectAllAppDiskImages,
            title: GotooL10n.text("shortcuts.action.ejectAllAppDiskImages", defaultValue: "Eject Temporary Disk Images"),
            category: catTools,
            defaultBinding: KeyBinding(key: "e", modifiers: [.command, .shift])
        ),

        // GotooAI
        ShortcutDescriptor(
            action: .aiOrganize,
            title: GotooL10n.text("shortcuts.action.aiOrganize", defaultValue: "AI Organize Current Folder"),
            category: catAI,
            defaultBinding: KeyBinding(key: "o", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .aiDedupe,
            title: GotooL10n.text("shortcuts.action.aiDedupe", defaultValue: "Visual & Byte Dedupe Studio"),
            category: catAI,
            defaultBinding: KeyBinding(key: "u", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .aiAutoInbox,
            title: GotooL10n.text("shortcuts.action.aiAutoInbox", defaultValue: "AI Auto Inbox"),
            category: catAI,
            defaultBinding: KeyBinding(key: "i", modifiers: [.command, .option, .shift])
        ),
        ShortcutDescriptor(
            action: .aiTimeline,
            title: GotooL10n.text("shortcuts.action.aiTimeline", defaultValue: "Activity Timeline (Time Travel)"),
            category: catAI,
            defaultBinding: KeyBinding(key: "t", modifiers: [.command, .option])
        ),
        ShortcutDescriptor(
            action: .tidyDownloads,
            title: GotooL10n.text("shortcuts.action.tidyDownloads", defaultValue: "Tidy Downloads…"),
            category: catAI,
            defaultBinding: KeyBinding(key: "t", modifiers: [.command, .option, .shift])
        ),
    ]

    private static let descriptorMap: [ShortcutActionID: ShortcutDescriptor] = Dictionary(
        allDescriptors.map { ($0.action, $0) },
        uniquingKeysWith: { first, _ in first }
    )

    public static func descriptor(for action: ShortcutActionID) -> ShortcutDescriptor {
        descriptorMap[action]
            ?? ShortcutDescriptor(
                action: action,
                title: action.rawValue,
                category: GotooL10n.text("shortcuts.category.other", defaultValue: "Other"),
                defaultBinding: KeyBinding(key: "", modifiers: [])
            )
    }

    public static func defaultBinding(for action: ShortcutActionID, preset: ShortcutPreset = .gotooDefault) -> KeyBinding {
        preset.overrides[action] ?? descriptor(for: action).defaultBinding
    }

    public static func effectiveBinding(
        for action: ShortcutActionID,
        preset: ShortcutPreset = .gotooDefault,
        custom: [String: KeyBinding]
    ) -> KeyBinding {
        custom[action.rawValue] ?? defaultBinding(for: action, preset: preset)
    }

    public static func isCustomized(
        _ action: ShortcutActionID,
        preset: ShortcutPreset = .gotooDefault,
        custom: [String: KeyBinding]
    ) -> Bool {
        guard let bound = custom[action.rawValue] else { return false }
        return bound != defaultBinding(for: action, preset: preset)
    }

    public static func findConflict(
        for candidate: KeyBinding,
        excluding action: ShortcutActionID,
        preset: ShortcutPreset = .gotooDefault,
        custom: [String: KeyBinding]
    ) -> ShortcutActionID? {
        guard !candidate.keyEquivalent.isEmpty else { return nil }
        for desc in allDescriptors where desc.action != action {
            if effectiveBinding(for: desc.action, preset: preset, custom: custom) == candidate {
                return desc.action
            }
        }
        return nil
    }
}

public extension NSMenuItem {
    @MainActor
    func applyShortcut(_ actionID: ShortcutActionID) {
        let binding = AppState.shared.binding(for: actionID)
        guard !binding.keyEquivalent.isEmpty else { return }
        self.keyEquivalent = binding.menuKeyEquivalent
        self.keyEquivalentModifierMask = binding.modifierFlags
    }
}
