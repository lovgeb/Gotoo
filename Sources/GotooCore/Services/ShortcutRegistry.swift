import AppKit
import Foundation

/// 可用户自定义绑定的核心快捷命令枚举（对应主菜单项与命令面板）。
public enum ShortcutActionID: String, CaseIterable, Codable, Sendable {
    case openPreferences
    case newWindow
    case newTab
    case reopenClosedTab
    case closeTab
    case nextTab
    case previousTab
    case newFolder
    case newFile
    case newFolderWithSelection
    case openSelected
    case quickLook
    case showInfo
    case showOriginal
    case emptyTrash
    case undo
    case redo
    case cut
    case copy
    case paste
    case moveHere
    case duplicate
    case batchRename
    case putBack
    case moveToTrash
    case deleteDirectly
    case selectAll
    case invertSelection
    case selectSameType
    case matchSelect
    case quickFilter
    case focusSearch
    case viewList
    case viewIcons
    case viewGallery
    case viewColumns
    case viewSpatial
    case sortByName
    case sortByKind
    case sortByDate
    case sortBySize
    case toggleSortDirection
    case toggleGroupByKind
    case cycleLayout
    case cyclePane
    case swapPanes
    case syncPaneFolder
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
    case goDesktop
    case goDocuments
    case goDownloads
    case goApplications
    case goUtilities
    case goComputer
    case refresh
    case focusPath
    case zoomIn
    case zoomOut
    case zoomReset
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

    public static let allDescriptors: [ShortcutDescriptor] = [
        // 文件与新建
        ShortcutDescriptor(action: .newWindow, title: "新建窗口", category: "文件", defaultBinding: KeyBinding(key: "n", modifiers: [.command])),
        ShortcutDescriptor(action: .newTab, title: "新建标签页", category: "文件", defaultBinding: KeyBinding(key: "t", modifiers: [.command])),
        ShortcutDescriptor(action: .reopenClosedTab, title: "重新打开关闭的标签页", category: "文件", defaultBinding: KeyBinding(key: "t", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .closeTab, title: "关闭当前窗格 / 标签页", category: "文件", defaultBinding: KeyBinding(key: "w", modifiers: [.command])),
        ShortcutDescriptor(action: .nextTab, title: "下一个标签页", category: "文件", defaultBinding: KeyBinding(key: "]", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .previousTab, title: "上一个标签页", category: "文件", defaultBinding: KeyBinding(key: "[", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .newFolder, title: "新建文件夹", category: "文件", defaultBinding: KeyBinding(key: "n", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .newFile, title: "新建文件", category: "文件", defaultBinding: KeyBinding(key: "n", modifiers: [.command, .option])),
        ShortcutDescriptor(
            action: .newFolderWithSelection, title: "用所选新建文件夹", category: "文件", defaultBinding: KeyBinding(key: "n", modifiers: [.command, .control])),
        ShortcutDescriptor(action: .openSelected, title: "打开所选项目", category: "文件", defaultBinding: KeyBinding(key: "o", modifiers: [.command])),
        ShortcutDescriptor(action: .quickLook, title: "快速查看", category: "文件", defaultBinding: KeyBinding(key: " ", modifiers: [])),
        ShortcutDescriptor(action: .showInfo, title: "显示文件简介", category: "文件", defaultBinding: KeyBinding(key: "i", modifiers: [.command])),
        ShortcutDescriptor(action: .showOriginal, title: "显示原身", category: "文件", defaultBinding: KeyBinding(key: "l", modifiers: [.control, .command])),
        ShortcutDescriptor(action: .emptyTrash, title: "清倒废纸篓", category: "文件", defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .openPreferences, title: "偏好设置", category: "文件", defaultBinding: KeyBinding(key: ",", modifiers: [.command])),

        // 编辑与选择
        ShortcutDescriptor(action: .undo, title: "撤销文件操作", category: "编辑", defaultBinding: KeyBinding(key: "z", modifiers: [.command])),
        ShortcutDescriptor(action: .redo, title: "重做文件操作", category: "编辑", defaultBinding: KeyBinding(key: "z", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .cut, title: "剪切", category: "编辑", defaultBinding: KeyBinding(key: "x", modifiers: [.command])),
        ShortcutDescriptor(action: .copy, title: "拷贝", category: "编辑", defaultBinding: KeyBinding(key: "c", modifiers: [.command])),
        ShortcutDescriptor(action: .paste, title: "粘贴", category: "编辑", defaultBinding: KeyBinding(key: "v", modifiers: [.command])),
        ShortcutDescriptor(action: .moveHere, title: "移动项目至此", category: "编辑", defaultBinding: KeyBinding(key: "v", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .duplicate, title: "制作副本", category: "编辑", defaultBinding: KeyBinding(key: "b", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .batchRename, title: "批量重命名", category: "编辑", defaultBinding: KeyBinding(key: "r", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .putBack, title: "放回原处", category: "编辑", defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command, .control])),
        ShortcutDescriptor(action: .moveToTrash, title: "移到废纸篓", category: "编辑", defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command])),
        ShortcutDescriptor(action: .deleteDirectly, title: "立即删除", category: "编辑", defaultBinding: KeyBinding(key: "\u{8}", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .selectAll, title: "全部选中", category: "选择", defaultBinding: KeyBinding(key: "a", modifiers: [.command])),
        ShortcutDescriptor(
            action: .invertSelection, title: "反向选择", category: "选择", defaultBinding: KeyBinding(key: "a", modifiers: [.command, .option, .shift])),
        ShortcutDescriptor(action: .selectSameType, title: "选中同类文件", category: "选择", defaultBinding: KeyBinding(key: "e", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .matchSelect, title: "按条件选择", category: "选择", defaultBinding: KeyBinding(key: "f", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .quickFilter, title: "行内快速筛选", category: "选择", defaultBinding: KeyBinding(key: "/", modifiers: [])),
        ShortcutDescriptor(action: .focusSearch, title: "聚焦搜索框", category: "选择", defaultBinding: KeyBinding(key: "f", modifiers: [.command])),

        // 视图与工作区窗格
        ShortcutDescriptor(action: .viewList, title: "列表视图", category: "视图", defaultBinding: KeyBinding(key: "1", modifiers: [.command])),
        ShortcutDescriptor(action: .viewIcons, title: "图标视图", category: "视图", defaultBinding: KeyBinding(key: "2", modifiers: [.command])),
        ShortcutDescriptor(action: .viewGallery, title: "画廊视图", category: "视图", defaultBinding: KeyBinding(key: "3", modifiers: [.command])),
        ShortcutDescriptor(action: .viewColumns, title: "分栏视图", category: "视图", defaultBinding: KeyBinding(key: "4", modifiers: [.command])),
        ShortcutDescriptor(action: .viewSpatial, title: "空间视图", category: "视图", defaultBinding: KeyBinding(key: "5", modifiers: [.command])),
        ShortcutDescriptor(action: .zoomIn, title: "放大图标", category: "视图", defaultBinding: KeyBinding(key: "=", modifiers: [.command])),
        ShortcutDescriptor(action: .zoomOut, title: "缩小图标", category: "视图", defaultBinding: KeyBinding(key: "-", modifiers: [.command])),
        ShortcutDescriptor(action: .zoomReset, title: "重置图标大小", category: "视图", defaultBinding: KeyBinding(key: "0", modifiers: [.command])),
        ShortcutDescriptor(action: .sortByName, title: "按名称排序", category: "排序", defaultBinding: KeyBinding(key: "1", modifiers: [.control, .command])),
        ShortcutDescriptor(action: .sortByKind, title: "按类型排序", category: "排序", defaultBinding: KeyBinding(key: "2", modifiers: [.control, .command])),
        ShortcutDescriptor(action: .sortByDate, title: "按修改时间排序", category: "排序", defaultBinding: KeyBinding(key: "3", modifiers: [.control, .command])),
        ShortcutDescriptor(action: .sortBySize, title: "按大小排序", category: "排序", defaultBinding: KeyBinding(key: "4", modifiers: [.control, .command])),
        ShortcutDescriptor(
            action: .toggleSortDirection, title: "反转排序方向", category: "排序", defaultBinding: KeyBinding(key: "r", modifiers: [.control, .command])),
        ShortcutDescriptor(
            action: .toggleGroupByKind, title: "按类型分组 / 取消分组", category: "排序", defaultBinding: KeyBinding(key: "g", modifiers: [.control, .command])),
        ShortcutDescriptor(action: .cycleLayout, title: "切换窗格布局", category: "窗格", defaultBinding: KeyBinding(key: "d", modifiers: [.command])),
        ShortcutDescriptor(action: .cyclePane, title: "切换活动窗格", category: "窗格", defaultBinding: KeyBinding(key: "\t", modifiers: [.control])),
        ShortcutDescriptor(action: .swapPanes, title: "交换双窗格目录", category: "窗格", defaultBinding: KeyBinding(key: "\\", modifiers: [.command])),
        ShortcutDescriptor(action: .syncPaneFolder, title: "同步目录到另一窗格", category: "窗格", defaultBinding: KeyBinding(key: "=", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .maximizePane, title: "最大化 / 还原窗格", category: "窗格", defaultBinding: KeyBinding(key: "m", modifiers: [.command, .shift])),
        ShortcutDescriptor(
            action: .toggleSyncBrowsing, title: "双窗格同步浏览", category: "窗格", defaultBinding: KeyBinding(key: "d", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .toggleSidebar, title: "显示/隐藏侧栏", category: "界面", defaultBinding: KeyBinding(key: "s", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .togglePreview, title: "显示/隐藏预览检查器", category: "界面", defaultBinding: KeyBinding(key: "p", modifiers: [.command, .shift])),
        ShortcutDescriptor(
            action: .toggleRightPlugin, title: "显示/隐藏右栏插件", category: "界面", defaultBinding: KeyBinding(key: "p", modifiers: [.command, .option])),
        ShortcutDescriptor(
            action: .toggleRightTerminal, title: "显示/隐藏右栏终端", category: "界面", defaultBinding: KeyBinding(key: "`", modifiers: [.control, .shift])),
        ShortcutDescriptor(action: .toggleStash, title: "显示/隐藏暂存架", category: "界面", defaultBinding: KeyBinding(key: "s", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .toggleHidden, title: "显示/隐藏隐藏文件", category: "界面", defaultBinding: KeyBinding(key: ".", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .toggleDarkMode, title: "切换深色 / 浅色模式", category: "界面", defaultBinding: KeyBinding(key: "d", modifiers: [.command, .shift])),

        // 导航与工具
        ShortcutDescriptor(action: .goBack, title: "后退", category: "导航", defaultBinding: KeyBinding(key: "[", modifiers: [.command])),
        ShortcutDescriptor(action: .goForward, title: "前进", category: "导航", defaultBinding: KeyBinding(key: "]", modifiers: [.command])),
        ShortcutDescriptor(action: .goUp, title: "上一级目录", category: "导航", defaultBinding: KeyBinding(key: "\u{F700}", modifiers: [.command])),
        ShortcutDescriptor(action: .goHome, title: "个人主目录", category: "导航", defaultBinding: KeyBinding(key: "h", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .goDesktop, title: "桌面", category: "导航", defaultBinding: KeyBinding(key: "d", modifiers: [.control, .command])),
        ShortcutDescriptor(action: .goDocuments, title: "文稿", category: "导航", defaultBinding: KeyBinding(key: "o", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .goDownloads, title: "下载", category: "导航", defaultBinding: KeyBinding(key: "l", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .goApplications, title: "应用程序", category: "导航", defaultBinding: KeyBinding(key: "a", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .goUtilities, title: "实用工具", category: "导航", defaultBinding: KeyBinding(key: "u", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .goComputer, title: "电脑 (根目录)", category: "导航", defaultBinding: KeyBinding(key: "c", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .refresh, title: "刷新", category: "导航", defaultBinding: KeyBinding(key: "r", modifiers: [.command])),
        ShortcutDescriptor(action: .focusPath, title: "编辑路径", category: "导航", defaultBinding: KeyBinding(key: "l", modifiers: [.command])),
        ShortcutDescriptor(action: .connectServer, title: "连接服务器", category: "导航", defaultBinding: KeyBinding(key: "k", modifiers: [.command, .shift])),
        ShortcutDescriptor(
            action: .connectCloudDrive, title: "连接云盘…", category: "导航", defaultBinding: KeyBinding(key: "k", modifiers: [.command, .option, .shift])),
        ShortcutDescriptor(action: .commandPalette, title: "命令面板 (Omnibar)", category: "导航", defaultBinding: KeyBinding(key: "k", modifiers: [.command])),
        ShortcutDescriptor(action: .showTasks, title: "任务队列", category: "工具", defaultBinding: KeyBinding(key: "l", modifiers: [.command, .shift])),
        ShortcutDescriptor(action: .openTerminal, title: "在当前目录打开终端", category: "工具", defaultBinding: KeyBinding(key: "`", modifiers: [.control])),
        ShortcutDescriptor(action: .newTerminalSession, title: "新建终端标签", category: "工具", defaultBinding: KeyBinding(key: "t", modifiers: [.control, .shift])),
        ShortcutDescriptor(
            action: .closeTerminalSession, title: "关闭终端标签", category: "工具", defaultBinding: KeyBinding(key: "w", modifiers: [.control, .shift])),
        ShortcutDescriptor(action: .sshQuickConnect, title: "SSH 快速连接…", category: "工具", defaultBinding: KeyBinding(key: "s", modifiers: [.control, .shift])),
        ShortcutDescriptor(action: .calcHash, title: "计算文件哈希值", category: "工具", defaultBinding: KeyBinding(key: "h", modifiers: [.command, .option])),
        ShortcutDescriptor(
            action: .folderSync, title: "文件夹同步工作室…", category: "工具", defaultBinding: KeyBinding(key: "s", modifiers: [.command, .option, .shift])),
        ShortcutDescriptor(
            action: .ejectAllAppDiskImages, title: "推出临时磁盘", category: "工具", defaultBinding: KeyBinding(key: "e", modifiers: [.command, .shift])),

        // GotooAI
        ShortcutDescriptor(action: .aiOrganize, title: "AI 整理当前目录", category: "AI 引擎", defaultBinding: KeyBinding(key: "o", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .aiDedupe, title: "视觉与字节去重工作室", category: "AI 引擎", defaultBinding: KeyBinding(key: "u", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .aiAutoInbox, title: "AI 智能收件箱", category: "AI 引擎", defaultBinding: KeyBinding(key: "i", modifiers: [.command, .option])),
        ShortcutDescriptor(action: .aiTimeline, title: "操作时间轴（时间旅行）", category: "AI 引擎", defaultBinding: KeyBinding(key: "t", modifiers: [.command, .option])),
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
                category: "其他",
                defaultBinding: KeyBinding(key: "", modifiers: [])
            )
    }

    public static func defaultBinding(for action: ShortcutActionID) -> KeyBinding {
        descriptor(for: action).defaultBinding
    }

    public static func effectiveBinding(for action: ShortcutActionID, custom: [String: KeyBinding]) -> KeyBinding {
        custom[action.rawValue] ?? defaultBinding(for: action)
    }

    public static func isCustomized(_ action: ShortcutActionID, custom: [String: KeyBinding]) -> Bool {
        guard let bound = custom[action.rawValue] else { return false }
        return bound != defaultBinding(for: action)
    }

    public static func findConflict(
        for candidate: KeyBinding,
        excluding action: ShortcutActionID,
        custom: [String: KeyBinding]
    ) -> ShortcutActionID? {
        guard !candidate.keyEquivalent.isEmpty else { return nil }
        for desc in allDescriptors where desc.action != action {
            if effectiveBinding(for: desc.action, custom: custom) == candidate {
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
