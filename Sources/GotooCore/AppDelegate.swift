import AppKit
import UniformTypeIdentifiers

/// 可测试模块入口：由 GotooApp 的 @main 调用。
@MainActor
public enum GotooLauncher {
    private static var retainedDelegate: AppDelegate?

    public static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

/// 应用委托：标准 macOS 菜单栏、无冲突快捷键、文本输入响应链透传。
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {

    private let state = AppState.shared
    private var mainController: MainWindowController?
    private var shortcutMenuItems: [ShortcutActionID: NSMenuItem] = [:]
    private var shortcutsObserverID: UUID?
    private let sortSubMenu = NSMenu(title: "排序方式")
    private let groupSubMenu = NSMenu(title: "分组显示")
    private var sortKeyMenuItems: [(SortKey, NSMenuItem)] = []
    private var sortAscMenuItem: NSMenuItem?
    private var sortDescMenuItem: NSMenuItem?
    private var folderPlacementMenuItems: [(FolderPlacement, NSMenuItem)] = []
    private var rememberFolderSortMenuItem: NSMenuItem?
    private var resetFolderSortMenuItem: NSMenuItem?
    private var groupByMenuItems: [(GroupByKey, NSMenuItem)] = []
    private let themeSubMenu = NSMenu(title: "主题与外观")
    private var themePresetMenuItems: [(ThemePreset, NSMenuItem)] = []
    private var appearanceMenuItems: [(AppearanceMode, NSMenuItem)] = []
    private let layoutSubMenu = NSMenu(title: "窗格布局")
    private var layoutMenuItems: [(PaneLayout, NSMenuItem)] = []
    private let sidebarSectionsSubMenu = NSMenu(title: "侧栏分组")
    private var sidebarSectionMenuItems: [(SidebarToggleableSection, NSMenuItem)] = []
    private var showHiddenSidebarItemsMenuItem: NSMenuItem?
    private var unhideAllSidebarItemsMenuItem: NSMenuItem?
    private var systemAppearanceObservation: NSKeyValueObservation?
    private var pendingExternalOpenURLs: [URL] = []
    private var pendingExternalRevealURLs: [URL] = []

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleRevealAppleEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kAEMiscStandards),
            andEventID: AEEventID(kAEMakeObjectsVisible)
        )
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        state.syncAppearanceOnLaunch()
        systemAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in
                AppState.shared.refreshSystemAppearanceIfNeeded()
            }
        }
        let controller = MainWindowController()
        mainController = controller
        NotificationService.shared.registerDelegate()
        NotificationService.shared.onActivateRevealURL = { [weak self] url in
            guard let self, let mainController = self.mainController else { return }
            mainController.openExternalURLs([url], preferCurrentPaneIfSingleLaunch: true)
        }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.bootstrap()

        buildMainMenu()
        shortcutsObserverID = state.observe(.shortcuts) { [weak self] in
            self?.applyShortcuts(from: AppState.shared.settings)
        }

        if !pendingExternalOpenURLs.isEmpty {
            let urls = pendingExternalOpenURLs
            pendingExternalOpenURLs.removeAll()
            controller.openExternalURLs(urls, preferCurrentPaneIfSingleLaunch: true)
        }
        if !pendingExternalRevealURLs.isEmpty {
            let urls = pendingExternalRevealURLs
            pendingExternalRevealURLs.removeAll()
            controller.revealExternalURLs(urls)
        }

        if let snapshotPrefix = ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] {
            DebugCapture.runVerificationAndCapture(controller: controller, prefix: snapshotPrefix)
        } else {
            NSApp.activate()
            presentSettingsRecoveryAlertIfNeeded()
            if Self.shouldPresentPermissionOnboarding(
                hasCompletedOnboarding: state.settings.hasCompletedPermissionOnboarding,
                hasFullDiskAccess: FileService.hasFullDiskAccess()
            ) {
                controller.presentPermissionOnboardingSheet()
            }
        }
    }

    public static func shouldPresentPermissionOnboarding(
        hasCompletedOnboarding: Bool,
        hasFullDiskAccess: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["GOTOO_SNAPSHOT"] != nil || environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        return !hasCompletedOnboarding && !hasFullDiskAccess
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    public func applicationWillTerminate(_ notification: Notification) {
        ArchivePreviewCache.shared.clearAll()
        TailscaleEmbeddedManager.shared.shutdownSync()
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            mainController?.showWindow(nil)
            mainController?.window?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return }
        if let mainController {
            mainController.openExternalURLs(fileURLs)
        } else {
            pendingExternalOpenURLs.append(contentsOf: fileURLs)
        }
    }

    @objc private func handleRevealAppleEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let directObj = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return }
        let urls = Self.extractFileURLs(from: directObj)
        guard !urls.isEmpty else { return }
        if let mainController {
            mainController.revealExternalURLs(urls)
        } else {
            pendingExternalRevealURLs.append(contentsOf: urls)
        }
    }

    public static func extractFileURLs(from descriptor: NSAppleEventDescriptor) -> [URL] {
        var candidates: [NSAppleEventDescriptor] = []
        if descriptor.descriptorType == DescType(typeAEList) {
            let count = descriptor.numberOfItems
            if count > 0 {
                for idx in 1...count {
                    if let item = descriptor.atIndex(idx) {
                        candidates.append(item)
                    }
                }
            }
        } else {
            candidates.append(descriptor)
        }

        var seenPaths = Set<String>()
        var urls: [URL] = []
        for item in candidates {
            let resolvedURL: URL? = {
                if let url = item.fileURLValue {
                    return url
                }
                if let coerced = item.coerce(toDescriptorType: DescType(typeFileURL))?.fileURLValue {
                    return coerced
                }
                if let str = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                    str.hasPrefix("/")
                {
                    return URL(fileURLWithPath: str)
                }
                return nil
            }()
            guard let resolvedURL, resolvedURL.isFileURL else { continue }
            let standardized = resolvedURL.standardizedFileURL
            if seenPaths.insert(standardized.path).inserted {
                urls.append(standardized)
            }
        }
        return urls
    }

    // MARK: - 菜单构建（统一使用小写 keyEquivalent + 显式 modifierMask）

    @discardableResult
    public func buildMainMenuForTesting() -> NSMenu {
        let app = NSApplication.shared
        buildMainMenu()
        return app.mainMenu ?? NSMenu()
    }

    private func buildMainMenu() {
        let app = NSApplication.shared
        shortcutMenuItems.removeAll()
        let mainMenu = NSMenu()

        // 0. App 菜单
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Gotoo")
        appMenu.addItem(makeItem("关于 Gotoo", #selector(showAbout)))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("偏好设置…", #selector(openPreferences), key: ",", mods: [.command], actionID: .openPreferences))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("清倒废纸篓…", #selector(emptyTrash), key: "\u{8}", mods: [.command, .shift], actionID: .emptyTrash))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("隐藏 Gotoo", #selector(NSApplication.hide(_:)), key: "h", mods: [.command], target: app))
        appMenu.addItem(makeItem("隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), key: "h", mods: [.command, .option], target: app))
        appMenu.addItem(makeItem("显示全部", #selector(NSApplication.unhideAllApplications(_:)), target: app))
        appMenu.addItem(.separator())
        appMenu.addItem(makeItem("退出 Gotoo", #selector(NSApplication.terminate(_:)), key: "q", mods: [.command], target: app))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 1. 文件菜单
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        fileMenu.addItem(makeItem("新建标签页", #selector(newTab), key: "t", mods: [.command], actionID: .newTab))
        fileMenu.addItem(makeItem("重新打开关闭的标签页", #selector(reopenClosedTab), key: "t", mods: [.command, .shift], actionID: .reopenClosedTab))
        fileMenu.addItem(makeItem("关闭标签页", #selector(closeTab), key: "w", mods: [.command], actionID: .closeTab))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("新建文件夹", #selector(newFolder), key: "n", mods: [.command, .shift], actionID: .newFolder))
        fileMenu.addItem(makeItem("新建文件…", #selector(newFile), key: "n", mods: [.command, .option], actionID: .newFile))
        fileMenu.addItem(makeItem("用所选新建文件夹", #selector(newFolderWithSelection), key: "n", mods: [.command, .control], actionID: .newFolderWithSelection))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("打开", #selector(openSelected), key: "o", mods: [.command], actionID: .openSelected))
        fileMenu.addItem(makeItem("快速查看", #selector(quickLook), key: " ", mods: [], actionID: .quickLook))
        fileMenu.addItem(makeItem("显示简介", #selector(showInfo), key: "i", mods: [.command], actionID: .showInfo))
        fileMenu.addItem(makeItem("显示原身", #selector(showOriginal), key: "l", mods: [.control, .command], actionID: .showOriginal))
        fileMenu.addItem(makeItem("共享…", #selector(shareSelected)))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("压缩为 ZIP", #selector(compressSelected)))
        fileMenu.addItem(makeItem("压缩选项…", #selector(compressWithOptions)))
        fileMenu.addItem(makeItem("解压所选", #selector(extractSelected)))
        fileMenu.addItem(makeItem("解压到指定文件夹…", #selector(extractToFolder)))
        fileMenu.addItem(.separator())
        fileMenu.addItem(makeItem("自动安装到「应用程序」", #selector(installSelectedPackages)))
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // 2. 编辑菜单（若焦点在文本框则透传系统文本编辑）
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(makeItem("撤销", #selector(smartUndo), key: "z", mods: [.command], actionID: .undo))
        editMenu.addItem(makeItem("重做", #selector(smartRedo), key: "z", mods: [.command, .shift], actionID: .redo))
        editMenu.addItem(.separator())
        editMenu.addItem(makeItem("剪切", #selector(smartCut), key: "x", mods: [.command], actionID: .cut))
        editMenu.addItem(makeItem("拷贝", #selector(smartCopy), key: "c", mods: [.command], actionID: .copy))
        editMenu.addItem(makeItem("粘贴", #selector(smartPaste), key: "v", mods: [.command], actionID: .paste))
        editMenu.addItem(makeItem("移动项目至此", #selector(moveHere), key: "v", mods: [.command, .option], actionID: .moveHere))
        editMenu.addItem(makeItem("制作副本", #selector(duplicateSelected), key: "b", mods: [.command, .option], actionID: .duplicate))
        editMenu.addItem(.separator())
        editMenu.addItem(makeItem("重命名", #selector(renameSelected)))
        editMenu.addItem(makeItem("批量重命名…", #selector(batchRename), key: "r", mods: [.command, .option], actionID: .batchRename))
        editMenu.addItem(makeItem("放回原处", #selector(putBackFromTrash), key: "\u{8}", mods: [.command, .control], actionID: .putBack))
        editMenu.addItem(makeItem("移到废纸篓", #selector(moveToTrash), key: "\u{8}", mods: [.command], actionID: .moveToTrash))
        editMenu.addItem(makeItem("立即删除…", #selector(deleteDirectly), key: "\u{8}", mods: [.command, .option], actionID: .deleteDirectly))
        editMenu.addItem(.separator())
        editMenu.addItem(makeItem("全部选中", #selector(smartSelectAll), key: "a", mods: [.command], actionID: .selectAll))
        editMenu.addItem(makeItem("取消选择", #selector(deselectAll)))
        editMenu.addItem(makeItem("反向选择", #selector(invertSelection), key: "a", mods: [.command, .option, .shift], actionID: .invertSelection))
        editMenu.addItem(makeItem("选中同类文件", #selector(selectSameType), key: "e", mods: [.command, .option], actionID: .selectSameType))
        editMenu.addItem(makeItem("按条件选择…", #selector(matchSelect), key: "f", mods: [.command, .option], actionID: .matchSelect))
        editMenu.addItem(makeItem("行内快速筛选", #selector(openQuickFilter), key: "/", mods: [], actionID: .quickFilter))
        editMenu.addItem(makeItem("聚焦搜索框", #selector(focusSearch), key: "f", mods: [.command], actionID: .focusSearch))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 3. 视图菜单
        let viewMenuItem = NSMenuItem()
        let viewMenu = NSMenu(title: "视图")
        let viewActions: [ShortcutActionID] = [.viewList, .viewIcons, .viewGallery, .viewColumns, .viewSpatial]
        for (idx, mode) in ViewMode.allCases.enumerated() {
            let item = makeItem("\(mode.rawValue)视图", #selector(switchView(_:)), key: "\(idx + 1)", mods: [.command], actionID: viewActions[safe: idx])
            item.tag = idx
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("放大图标", #selector(zoomInIcons), key: "=", mods: [.command], actionID: .zoomIn))
        viewMenu.addItem(makeItem("缩小图标", #selector(zoomOutIcons), key: "-", mods: [.command], actionID: .zoomOut))
        viewMenu.addItem(makeItem("重置图标大小", #selector(resetIconZoom), key: "0", mods: [.command], actionID: .zoomReset))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("放大文字", #selector(zoomInText), key: "=", mods: [.command]))
        viewMenu.addItem(makeItem("缩小文字", #selector(zoomOutText), key: "-", mods: [.command]))
        viewMenu.addItem(makeItem("实际大小", #selector(resetTextSize), key: "0", mods: [.command]))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("切换窗格布局", #selector(cycleLayout), key: "d", mods: [.command], actionID: .cycleLayout))
        layoutSubMenu.removeAllItems()
        layoutMenuItems.removeAll()
        layoutSubMenu.delegate = self
        for layout in PaneLayout.allCases {
            if layout == .leftOneRightTwo {
                layoutSubMenu.addItem(.separator())
            }
            let li = makeItem(layout.displayName, #selector(selectPaneLayout(_:)))
            li.representedObject = layout.rawValue
            if let img = GotooSymbolMetrics.configuredImage(
                layout.symbol,
                pointSize: 13,
                weight: .medium,
                accessibilityDescription: layout.rawValue
            ) {
                img.isTemplate = true
                li.image = img
            }
            layoutMenuItems.append((layout, li))
            layoutSubMenu.addItem(li)
        }
        let layoutMenuItem = NSMenuItem(title: "窗格布局", action: nil, keyEquivalent: "")
        layoutMenuItem.submenu = layoutSubMenu
        viewMenu.addItem(layoutMenuItem)
        viewMenu.addItem(makeItem("切换活动窗格", #selector(cyclePane), key: "\t", mods: [.control], actionID: .cyclePane))
        viewMenu.addItem(makeItem("交换双窗格目录", #selector(swapPanes), key: "\\", mods: [.command], actionID: .swapPanes))
        viewMenu.addItem(makeItem("同步目录到另一窗格", #selector(syncPaneFolder), key: "=", mods: [.command, .option], actionID: .syncPaneFolder))
        viewMenu.addItem(makeItem("最大化 / 还原窗格", #selector(maximizePane), key: "m", mods: [.command, .shift], actionID: .maximizePane))
        viewMenu.addItem(makeItem("双窗格同步浏览", #selector(toggleSyncBrowsing), key: "d", mods: [.command, .option], actionID: .toggleSyncBrowsing))
        viewMenu.addItem(.separator())
        viewMenu.addItem(makeItem("显示/隐藏侧栏", #selector(toggleSidebar), key: "s", mods: [.command, .option], actionID: .toggleSidebar))
        sidebarSectionsSubMenu.removeAllItems()
        sidebarSectionMenuItems.removeAll()
        sidebarSectionsSubMenu.autoenablesItems = false
        sidebarSectionsSubMenu.delegate = self
        for sec in SidebarToggleableSection.allCases {
            let item = makeItem(sec.displayTitle, #selector(toggleSidebarSectionMenuItem(_:)))
            item.representedObject = sec.rawValue
            sidebarSectionMenuItems.append((sec, item))
            sidebarSectionsSubMenu.addItem(item)
        }
        sidebarSectionsSubMenu.addItem(.separator())
        let showHiddenItem = makeItem("显示隐藏项", #selector(toggleShowHiddenSidebarItems))
        showHiddenSidebarItemsMenuItem = showHiddenItem
        sidebarSectionsSubMenu.addItem(showHiddenItem)
        let unhideAllItem = makeItem("恢复全部隐藏项", #selector(unhideAllSidebarItems))
        unhideAllSidebarItemsMenuItem = unhideAllItem
        sidebarSectionsSubMenu.addItem(unhideAllItem)
        let sidebarSectionsMenuItem = NSMenuItem(title: "侧栏分组", action: nil, keyEquivalent: "")
        sidebarSectionsMenuItem.submenu = sidebarSectionsSubMenu
        viewMenu.addItem(sidebarSectionsMenuItem)
        viewMenu.addItem(makeItem("显示/隐藏预览检查器", #selector(togglePreview), key: "p", mods: [.command, .shift], actionID: .togglePreview))
        viewMenu.addItem(makeItem("显示/隐藏右栏终端", #selector(toggleRightTerminal), key: "`", mods: [.control, .shift], actionID: .toggleRightTerminal))
        viewMenu.addItem(makeItem("显示/隐藏暂存架", #selector(toggleStash), key: "s", mods: [.command, .shift], actionID: .toggleStash))
        viewMenu.addItem(makeItem("显示/隐藏隐藏文件", #selector(toggleHidden), key: ".", mods: [.command, .shift], actionID: .toggleHidden))
        viewMenu.addItem(.separator())

        sortSubMenu.removeAllItems()
        sortKeyMenuItems.removeAll()
        folderPlacementMenuItems.removeAll()
        groupByMenuItems.removeAll()
        sortSubMenu.autoenablesItems = false
        sortSubMenu.delegate = self

        let sortActionMap: [SortKey: ShortcutActionID] = [
            .name: .sortByName,
            .kind: .sortByKind,
            .date: .sortByDate,
            .size: .sortBySize,
        ]
        for key in SortKey.allCases {
            let item = makeItem(key.rawValue, #selector(sortByMenuItem(_:)), actionID: sortActionMap[key])
            item.representedObject = key.rawValue
            item.image = NSImage(systemSymbolName: key.symbolName, accessibilityDescription: key.rawValue)
            sortKeyMenuItems.append((key, item))
            sortSubMenu.addItem(item)
        }
        sortSubMenu.addItem(.separator())
        let ascItem = makeItem(SortKey.name.ascendingLabel, #selector(sortDirectionMenuItem(_:)))
        ascItem.tag = 1
        sortAscMenuItem = ascItem
        sortSubMenu.addItem(ascItem)

        let descItem = makeItem(SortKey.name.descendingLabel, #selector(sortDirectionMenuItem(_:)))
        descItem.tag = 0
        sortDescMenuItem = descItem
        sortSubMenu.addItem(descItem)

        sortSubMenu.addItem(makeItem("反转排序方向", #selector(toggleSortDirection), key: "r", mods: [.control, .command], actionID: .toggleSortDirection))
        sortSubMenu.addItem(.separator())

        let placeParent = NSMenuItem(title: "文件夹位置", action: nil, keyEquivalent: "")
        let placeSub = NSMenu(title: "文件夹位置")
        for fp in FolderPlacement.allCases {
            let fi = makeItem(fp.rawValue, #selector(folderPlacementMenuItem(_:)))
            fi.representedObject = fp.rawValue
            folderPlacementMenuItems.append((fp, fi))
            placeSub.addItem(fi)
        }
        placeParent.submenu = placeSub
        sortSubMenu.addItem(placeParent)

        sortSubMenu.addItem(.separator())
        let remItem = makeItem("按文件夹记住排序", #selector(toggleRememberFolderSort))
        rememberFolderSortMenuItem = remItem
        sortSubMenu.addItem(remItem)
        sortSubMenu.addItem(makeItem("将当前排序设为全局默认", #selector(saveCurrentSortAsDefault)))
        let resetSortItem = makeItem("恢复此目录为默认排序", #selector(resetFolderSortToDefault))
        resetFolderSortMenuItem = resetSortItem
        sortSubMenu.addItem(resetSortItem)

        let sortMenuItem = NSMenuItem(title: "排序方式", action: nil, keyEquivalent: "")
        sortMenuItem.submenu = sortSubMenu
        viewMenu.addItem(sortMenuItem)

        groupSubMenu.removeAllItems()
        groupSubMenu.delegate = self
        for g in GroupByKey.allCases {
            let gi = makeItem(g.rawValue, #selector(groupByMenuItem(_:)))
            gi.representedObject = g.rawValue
            gi.image = NSImage(systemSymbolName: g.symbolName, accessibilityDescription: g.rawValue)
            groupByMenuItems.append((g, gi))
            groupSubMenu.addItem(gi)
        }
        groupSubMenu.addItem(.separator())
        groupSubMenu.addItem(makeItem("按类型分组 / 取消分组", #selector(toggleGroupByKind), key: "g", mods: [.control, .command], actionID: .toggleGroupByKind))

        let groupMenuItem = NSMenuItem(title: "分组显示", action: nil, keyEquivalent: "")
        groupMenuItem.submenu = groupSubMenu
        viewMenu.addItem(groupMenuItem)

        viewMenu.addItem(.separator())

        let darkItem = makeItem("切换深色模式", #selector(toggleDarkMode), key: "d", mods: [.command, .shift], actionID: .toggleDarkMode)
        viewMenu.addItem(darkItem)

        let themeMenuItem = NSMenuItem(title: "主题与外观", action: nil, keyEquivalent: "")
        themeSubMenu.delegate = self
        themeSubMenu.removeAllItems()
        themePresetMenuItems.removeAll()
        appearanceMenuItems.removeAll()
        for (idx, preset) in ThemePreset.allCases.enumerated() {
            let ti = makeItem(preset.rawValue, #selector(selectThemePreset(_:)))
            ti.tag = idx
            themeSubMenu.addItem(ti)
            themePresetMenuItems.append((preset, ti))
        }
        themeSubMenu.addItem(.separator())
        for (idx, appMode) in AppearanceMode.allCases.enumerated() {
            let ai = makeItem("外观：\(appMode.rawValue)", #selector(selectAppearance(_:)))
            ai.tag = idx
            themeSubMenu.addItem(ai)
            appearanceMenuItems.append((appMode, ai))
        }
        themeMenuItem.submenu = themeSubMenu
        viewMenu.addItem(themeMenuItem)

        viewMenuItem.submenu = viewMenu
        mainMenu.addItem(viewMenuItem)

        // 4. 前往菜单
        let goMenuItem = NSMenuItem()
        let goMenu = NSMenu(title: "前往")
        goMenu.addItem(makeItem("后退", #selector(goBack), key: "[", mods: [.command], actionID: .goBack))
        goMenu.addItem(makeItem("前进", #selector(goForward), key: "]", mods: [.command], actionID: .goForward))
        goMenu.addItem(makeItem("上一级目录", #selector(goUp), key: "\u{F700}", mods: [.command], actionID: .goUp))
        goMenu.addItem(makeItem("刷新", #selector(refresh), key: "r", mods: [.command], actionID: .refresh))
        goMenu.addItem(.separator())
        goMenu.addItem(makeItem("个人主目录", #selector(goHome), key: "h", mods: [.command, .shift], actionID: .goHome))
        goMenu.addItem(makeItem("桌面", #selector(goDesktop), key: "d", mods: [.control, .command], actionID: .goDesktop))
        goMenu.addItem(makeItem("文稿", #selector(goDocuments), key: "o", mods: [.command, .shift], actionID: .goDocuments))
        goMenu.addItem(makeItem("下载", #selector(goDownloads), key: "l", mods: [.command, .option], actionID: .goDownloads))
        goMenu.addItem(makeItem("应用程序", #selector(goApplications), key: "a", mods: [.command, .shift], actionID: .goApplications))
        goMenu.addItem(makeItem("实用工具", #selector(goUtilities), key: "u", mods: [.command, .shift], actionID: .goUtilities))
        goMenu.addItem(makeItem("电脑", #selector(goComputer), key: "c", mods: [.command, .shift], actionID: .goComputer))
        goMenu.addItem(makeItem("废纸篓", #selector(goTrash)))
        goMenu.addItem(.separator())
        goMenu.addItem(makeItem("编辑路径", #selector(focusPath), key: "l", mods: [.command], actionID: .focusPath))
        goMenu.addItem(makeItem("前往路径…", #selector(focusPath), key: "g", mods: [.command, .shift]))
        goMenu.addItem(makeItem("连接服务器…", #selector(connectServer), key: "k", mods: [.command, .shift], actionID: .connectServer))
        goMenu.addItem(makeItem("连接云盘…", #selector(connectCloudDrive), key: "k", mods: [.command, .option, .shift], actionID: .connectCloudDrive))
        goMenu.addItem(makeItem("推出临时磁盘", #selector(ejectAllAppDiskImages), key: "e", mods: [.command, .shift], actionID: .ejectAllAppDiskImages))
        goMenu.addItem(makeItem("命令面板 (Go to Anything)", #selector(openPalette), key: "k", mods: [.command], actionID: .commandPalette))
        goMenuItem.submenu = goMenu
        mainMenu.addItem(goMenuItem)

        // 5. 工具菜单
        let toolsMenuItem = NSMenuItem()
        let toolsMenu = NSMenu(title: "工具")
        toolsMenu.addItem(makeItem("在当前目录打开终端", #selector(openTerminal), key: "`", mods: [.control], actionID: .openTerminal))
        toolsMenu.addItem(makeItem("新建终端标签", #selector(newTerminalSession), key: "t", mods: [.control, .shift], actionID: .newTerminalSession))
        toolsMenu.addItem(makeItem("关闭终端标签", #selector(closeTerminalSession), key: "w", mods: [.control, .shift], actionID: .closeTerminalSession))
        toolsMenu.addItem(makeItem("SSH 快速连接…", #selector(sshQuickConnect), key: "s", mods: [.control, .shift], actionID: .sshQuickConnect))
        toolsMenu.addItem(makeItem("在外部终端中打开当前目录", #selector(openExternalTerminal)))
        toolsMenu.addItem(makeItem("刷新 Tailscale 服务器列表", #selector(refreshTailscale)))
        toolsMenu.addItem(.separator())
        toolsMenu.addItem(makeItem("任务队列", #selector(showTasks), key: "l", mods: [.command, .shift], actionID: .showTasks))
        toolsMenu.addItem(makeItem("计算文件哈希值…", #selector(calcHash), key: "h", mods: [.command, .option], actionID: .calcHash))
        toolsMenu.addItem(makeItem("转换图片格式与尺寸…", #selector(convertImages)))
        toolsMenu.addItem(makeItem("向左旋转选中图片 90°", #selector(rotateImageLeft)))
        toolsMenu.addItem(makeItem("向右旋转选中图片 90°", #selector(rotateImageRight)))
        toolsMenu.addItem(makeItem("双窗格同步选择…", #selector(syncSelect)))
        toolsMenu.addItem(makeItem("文件夹同步工作室…", #selector(showFolderSync), key: "s", mods: [.command, .option, .shift], actionID: .folderSync))
        toolsMenu.addItem(.separator())
        toolsMenu.addItem(makeItem("AI 整理当前目录…", #selector(aiOrganizeFolder), key: "o", mods: [.command, .option], actionID: .aiOrganize))
        toolsMenu.addItem(makeItem("视觉与字节去重工作室…", #selector(aiDedupeStudio), key: "u", mods: [.command, .option], actionID: .aiDedupe))
        toolsMenu.addItem(makeItem("AI 智能收件箱 (Auto-Inbox)…", #selector(aiAutoInbox), key: "i", mods: [.command, .option], actionID: .aiAutoInbox))
        toolsMenu.addItem(makeItem("操作时间轴（时间旅行撤销）…", #selector(aiTimeline), key: "t", mods: [.command, .option], actionID: .aiTimeline))
        toolsMenu.addItem(.separator())
        toolsMenu.addItem(makeItem("保存当前为工作区…", #selector(saveWorkspace)))
        toolsMenu.addItem(makeItem("保存当前标签页组…", #selector(saveTabGroup)))
        toolsMenuItem.submenu = toolsMenu
        mainMenu.addItem(toolsMenuItem)

        // 6. 窗口菜单
        let winMenuItem = NSMenuItem()
        let winMenu = NSMenu(title: "窗口")
        winMenu.addItem(makeItem("最小化", #selector(NSWindow.performMiniaturize(_:)), key: "m", mods: [.command], target: nil))
        winMenu.addItem(makeItem("缩放", #selector(NSWindow.performZoom(_:)), target: nil))
        winMenu.addItem(.separator())
        winMenu.addItem(makeItem("下一个标签页", #selector(nextTab), key: "]", mods: [.command, .shift], actionID: .nextTab))
        winMenu.addItem(makeItem("上一个标签页", #selector(previousTab), key: "[", mods: [.command, .shift], actionID: .previousTab))
        winMenu.addItem(.separator())
        winMenu.addItem(makeItem("前置全部窗口", #selector(NSApplication.arrangeInFront(_:)), target: app))
        winMenuItem.submenu = winMenu
        mainMenu.addItem(winMenuItem)
        app.windowsMenu = winMenu

        // 7. 帮助菜单
        let helpMenuItem = NSMenuItem()
        let helpMenu = NSMenu(title: "帮助")
        helpMenu.addItem(makeItem("Gotoo 使用文档", #selector(openDocumentation)))
        helpMenu.addItem(makeItem("反馈问题（GitHub Issues）…", #selector(openGitHubIssues)))
        helpMenu.addItem(.separator())
        helpMenu.addItem(makeItem("导出诊断信息…", #selector(exportDiagnostics)))
        helpMenu.addItem(makeItem("打开数据目录", #selector(openDataDirectory)))
        helpMenuItem.submenu = helpMenu
        mainMenu.addItem(helpMenuItem)
        app.helpMenu = helpMenu

        app.mainMenu = mainMenu
        applyShortcuts(from: state.settings)
    }

    public func applyShortcuts(from settings: UserSettings) {
        for (actionID, item) in shortcutMenuItems {
            let binding = ShortcutRegistry.effectiveBinding(for: actionID, custom: settings.customShortcuts)
            item.keyEquivalent = binding.menuKeyEquivalent
            item.keyEquivalentModifierMask = binding.modifierFlags
        }
    }

    private func makeItem(
        _ title: String,
        _ action: Selector,
        key: String = "",
        mods: NSEvent.ModifierFlags = [],
        target: AnyObject? = nil,
        actionID: ShortcutActionID? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = target ?? self
        if target == nil && action == #selector(NSWindow.performMiniaturize(_:)) { item.target = nil }
        if target == nil && action == #selector(NSWindow.performZoom(_:)) { item.target = nil }
        if let actionID {
            shortcutMenuItems[actionID] = item
        }
        return item
    }

    // MARK: - 文本输入响应链检查

    private var isTerminalFocused: Bool {
        NSApp.keyWindow?.firstResponder is TerminalCanvasView
    }

    private var isEditingText: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        return responder is NSTextView || responder is NSTextField || responder is TerminalCanvasView
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        let settings = state.settings
        let activePane = state.activePane
        let currentSort = activePane?.sortKey ?? settings.defaultSortKey
        let currentAsc = activePane?.sortAscending ?? settings.defaultSortAscending
        let currentGroup = activePane?.groupBy ?? settings.defaultGroupBy

        if menu === sortSubMenu {
            for (k, item) in sortKeyMenuItems {
                item.state = (k == currentSort) ? .on : .off
            }
            sortAscMenuItem?.title = currentSort.ascendingLabel
            sortAscMenuItem?.state = currentAsc ? .on : .off
            sortDescMenuItem?.title = currentSort.descendingLabel
            sortDescMenuItem?.state = !currentAsc ? .on : .off
            for (fp, item) in folderPlacementMenuItems {
                item.state = (fp == settings.folderPlacement) ? .on : .off
            }
            rememberFolderSortMenuItem?.state = settings.rememberFolderSort ? .on : .off
            if let pane = activePane {
                resetFolderSortMenuItem?.isEnabled = settings.hasCustomSortPreference(for: pane.currentURL)
            } else {
                resetFolderSortMenuItem?.isEnabled = false
            }
        } else if menu === groupSubMenu {
            for (g, item) in groupByMenuItems {
                item.state = (g == currentGroup) ? .on : .off
            }
        } else if menu === layoutSubMenu {
            let currentLayout = state.activeTab?.layout
            for (layout, item) in layoutMenuItems {
                item.state = (layout == currentLayout) ? .on : .off
            }
        } else if menu === themeSubMenu {
            for (preset, item) in themePresetMenuItems {
                item.state = (preset == settings.themePreset) ? .on : .off
            }
            for (appMode, item) in appearanceMenuItems {
                item.state = (appMode == settings.appearanceMode) ? .on : .off
            }
        } else if menu === sidebarSectionsSubMenu {
            for (sec, item) in sidebarSectionMenuItems {
                item.state = state.isSidebarSectionVisible(sec) ? .on : .off
            }
            let hiddenCount = state.settings.hiddenSidebarItemIDs.count
            showHiddenSidebarItemsMenuItem?.title = hiddenCount > 0 ? "显示隐藏项 (\(hiddenCount))" : "显示隐藏项"
            showHiddenSidebarItemsMenuItem?.state = state.settings.showHiddenSidebarItems ? .on : .off
            unhideAllSidebarItemsMenuItem?.title = hiddenCount > 0 ? "恢复全部隐藏项 (\(hiddenCount))" : "恢复全部隐藏项"
            unhideAllSidebarItemsMenuItem?.isEnabled = hiddenCount > 0
        }
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let action = menuItem.action else { return true }
        if action == #selector(toggleDarkMode) {
            menuItem.title = state.resolvedTheme.isDark ? "切换为浅色模式" : "切换为深色模式"
            return true
        }

        let editing = isEditingText
        let pane = state.activePane
        let sel = pane?.selectedEntries ?? []
        let hasSel = !sel.isEmpty

        if action == #selector(smartUndo) {
            if editing && !isTerminalFocused {
                menuItem.title = "撤销"
                return true
            }
            if isTerminalFocused {
                menuItem.title = "撤销"
                return false
            }
            if let title = state.undoService.nextUndoTitle {
                menuItem.title = "撤销「\(title)」"
            } else {
                menuItem.title = "撤销"
            }
            return state.undoService.canUndo
        }
        if action == #selector(smartRedo) {
            if editing && !isTerminalFocused {
                menuItem.title = "重做"
                return true
            }
            if isTerminalFocused {
                menuItem.title = "重做"
                return false
            }
            if let title = state.undoService.nextRedoTitle {
                menuItem.title = "重做「\(title)」"
            } else {
                menuItem.title = "重做"
            }
            return state.undoService.canRedo
        }

        if isTerminalFocused {
            let terminalBlockedActions: Set<Selector> = [
                #selector(putBackFromTrash),
                #selector(moveToTrash),
                #selector(deleteDirectly),
                #selector(smartCut),
                #selector(moveHere),
                #selector(duplicateSelected),
                #selector(renameSelected),
                #selector(batchRename),
            ]
            if terminalBlockedActions.contains(action) {
                return false
            }
            if action == #selector(smartCopy) {
                return (NSApp.keyWindow?.firstResponder as? TerminalCanvasView)?.hasSelection ?? false
            }
            if action == #selector(smartPaste) {
                return NSPasteboard.general.string(forType: .string)?.isEmpty == false
            }
        }

        if action == #selector(smartCopy) || action == #selector(smartCut) || action == #selector(smartSelectAll) {
            if editing { return true }
            if action == #selector(smartSelectAll) {
                return !(pane?.entries.isEmpty ?? true)
            }
            return hasSel
        }
        if action == #selector(smartPaste) {
            if editing { return true }
            return state.clipboardService.hasItems
        }

        if action == #selector(quickLook) || action == #selector(openQuickFilter) {
            if editing { return false }
            if let keyWin = NSApp.keyWindow {
                if let mainWin = mainController?.window, keyWin !== mainWin || keyWin.attachedSheet != nil {
                    return false
                }
                if let resp = keyWin.firstResponder,
                    resp is NSButton || resp is NSPopUpButton || resp is NSSearchField || resp is NSComboBox
                {
                    return false
                }
            }
            if action == #selector(quickLook) { return hasSel }
            return pane != nil
        }

        switch action {
        case #selector(showInfo):
            menuItem.title = sel.count > 1 ? "显示多项简介 (\(sel.count))" : "显示简介"
            if !sel.isEmpty { return true }
            return pane?.currentURL.isFileURL == true && pane?.activeServerID == nil && pane?.activeCloudAccountID == nil
        case #selector(putBackFromTrash):
            guard hasSel, pane?.activeServerID == nil, pane?.activeCloudAccountID == nil else { return false }
            return sel.allSatisfy { !$0.isRemote && FileService.isTrashDirectory($0.url.deletingLastPathComponent()) }
        case #selector(moveToTrash):
            guard hasSel else { return false }
            if pane?.activeServerID != nil || pane?.activeCloudAccountID != nil { return true }
            return sel.contains { $0.isRemote || !FileService.isTrashDirectory($0.url.deletingLastPathComponent()) }
        case #selector(openSelected),
            #selector(deleteDirectly),
            #selector(newFolderWithSelection),
            #selector(compressSelected),
            #selector(compressWithOptions),
            #selector(deselectAll),
            #selector(invertSelection),
            #selector(selectSameType),
            #selector(duplicateSelected),
            #selector(batchRename):
            if action == #selector(batchRename) { return sel.count > 1 }
            return hasSel
        case #selector(renameSelected):
            return sel.count == 1
        case #selector(shareSelected):
            return sel.contains { !$0.isRemote && $0.url.isFileURL }
        case #selector(showOriginal):
            guard sel.count == 1, let first = sel.first, !first.isRemote else { return false }
            return first.isSymlink || FileService.isAliasFile(at: first.url)
        case #selector(extractSelected), #selector(extractToFolder):
            return sel.contains { $0.isArchive && !$0.isRemote }
        case #selector(installSelectedPackages):
            return sel.contains { entry in
                guard !entry.isRemote, entry.url.isFileURL else { return false }
                guard AppInstallerService.isInstallablePackage(entry.url) else { return false }
                if AppInstallerService.isAppBundleURL(entry.url),
                    AppInstallerService.isURL(entry.url, insideDirectory: AppInstallerService.defaultApplicationsDirectory)
                {
                    return false
                }
                return true
            }
        case #selector(calcHash):
            return sel.count == 1 && !sel[0].isDirectory && !sel[0].isRemote
        case #selector(convertImages), #selector(rotateImageLeft), #selector(rotateImageRight):
            return sel.contains { $0.isImage && !$0.isRemote }
        case #selector(moveHere):
            return state.clipboardService.hasItems
        case #selector(emptyTrash):
            return FileService.hasTrashItems()
        case #selector(goBack):
            return pane?.canGoBack == true
        case #selector(goForward):
            return pane?.canGoForward == true
        case #selector(goUp):
            guard let pane else { return false }
            if pane.activeCloudAccountID != nil { return pane.cloudBreadcrumbs.count > 1 }
            if pane.activeServerID != nil { return (pane.remotePath ?? "/") != "/" }
            return pane.currentURL.path != "/"
        case #selector(reopenClosedTab):
            return !state.closedTabs.isEmpty
        case #selector(nextTab), #selector(previousTab):
            return state.tabs.count > 1
        case #selector(closeTerminalSession):
            return mainController?.canCloseEmbeddedTerminalTab == true
        case #selector(zoomInIcons), #selector(zoomOutIcons), #selector(resetIconZoom):
            return pane?.viewMode == .icons
        case #selector(zoomInText):
            return state.settings.textScale < 2.0 - 0.001
        case #selector(zoomOutText):
            return state.settings.textScale > 1.0 + 0.001
        case #selector(resetTextSize):
            return abs(state.settings.textScale - 1.0) > 0.001
        default:
            return true
        }
    }

    @objc private func smartUndo() {
        if isEditingText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil); return }
        mainController?.undoLastFileOp()
    }
    @objc private func smartRedo() {
        if isEditingText { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil); return }
        mainController?.redoLastFileOp()
    }
    @objc private func smartCopy() {
        if isEditingText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil); return }
        mainController?.copySelected()
    }
    @objc private func smartCut() {
        if isEditingText { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil); return }
        mainController?.cutSelected()
    }
    @objc private func smartPaste() {
        if isEditingText { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil); return }
        mainController?.pasteHere(forceMove: false)
    }
    @objc private func smartSelectAll() {
        if isEditingText { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil); return }
        mainController?.selectAllEntries()
    }

    // MARK: - 菜单动作转发

    @objc private func openPreferences() { mainController?.showPreferences() }
    @objc private func newTab() { mainController?.newTab() }
    @objc private func reopenClosedTab() { mainController?.reopenClosedTab() }
    @objc private func closeTab() { mainController?.closeCurrentTab() }
    @objc private func nextTab() { mainController?.selectNextTab() }
    @objc private func previousTab() { mainController?.selectPreviousTab() }
    @objc private func newFolder() { mainController?.newFolder() }
    @objc private func newFile() { mainController?.newFile() }
    @objc private func newFolderWithSelection() { mainController?.newFolderWithSelection() }
    @objc private func openSelected() { mainController?.openSelectedEntries() }
    @objc private func quickLook() { mainController?.toggleQuickLookPanel() }
    @objc private func showInfo() { mainController?.showInfoDialog() }
    @objc private func showOriginal() { mainController?.showOriginal() }
    @objc private func shareSelected() { mainController?.shareSelected() }
    @objc private func emptyTrash() { mainController?.emptyTrash() }
    @objc private func compressSelected() {
        if let sel = state.activePane?.selectedEntries { mainController?.compressEntries(sel) }
    }
    @objc private func compressWithOptions() { mainController?.compressWithOptions() }
    @objc private func extractSelected() { mainController?.extractSelected() }
    @objc private func extractToFolder() { mainController?.extractToFolder() }
    @objc private func installSelectedPackages() { mainController?.installSelectedPackages() }
    @objc private func moveHere() { mainController?.pasteHere(forceMove: true) }
    @objc private func duplicateSelected() { mainController?.duplicateSelected() }
    @objc private func renameSelected() { mainController?.renameSelected() }
    @objc private func batchRename() { mainController?.showBatchRename() }
    @objc private func putBackFromTrash() { mainController?.putBackSelectedTrashItems() }
    @objc private func moveToTrash() { mainController?.moveToTrash() }
    @objc private func deleteDirectly() { mainController?.deleteDirectly() }
    @objc private func deselectAll() { mainController?.deselectAllEntries() }
    @objc private func invertSelection() { mainController?.invertSelection() }
    @objc private func selectSameType() { mainController?.selectSameType() }
    @objc private func openQuickFilter() { mainController?.openQuickFilter() }
    @objc private func matchSelect() { mainController?.showMatchSelect() }
    @objc private func focusSearch() { mainController?.focusSearchField() }
    @objc private func switchView(_ sender: NSMenuItem) {
        if let m = ViewMode.allCases[safe: sender.tag] { mainController?.setViewMode(m) }
    }
    @objc private func zoomInIcons() { mainController?.zoomInIcons() }
    @objc private func zoomOutIcons() { mainController?.zoomOutIcons() }
    @objc private func resetIconZoom() { mainController?.resetIconZoom() }
    @objc private func zoomInText() { state.zoomInTextScale() }
    @objc private func zoomOutText() { state.zoomOutTextScale() }
    @objc private func resetTextSize() { state.resetTextScale() }
    @objc private func cycleLayout() { mainController?.cyclePaneLayout() }
    @objc private func selectPaneLayout(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let layout = PaneLayout(rawValue: raw) {
            mainController?.setPaneLayout(layout)
        }
    }
    @objc private func cyclePane() { mainController?.cycleActivePane() }
    @objc private func swapPanes() { mainController?.swapDualPanes() }
    @objc private func syncPaneFolder() { mainController?.syncFolderToOtherPane() }
    @objc private func maximizePane() { mainController?.toggleMaximizeActivePane() }
    @objc private func toggleSyncBrowsing() { state.toggleSyncBrowsing() }
    @objc private func toggleSidebar() { mainController?.toggleSidebar() }
    @objc private func toggleSidebarSectionMenuItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
            let sec = SidebarToggleableSection(rawValue: raw)
        else { return }
        let visible = state.toggleSidebarSection(sec)
        state.setStatus("\(visible ? "已显示" : "已隐藏")侧栏「\(sec.displayTitle)」分组", severity: .info)
    }
    @objc private func toggleShowHiddenSidebarItems() {
        state.toggleShowHiddenSidebarItems()
    }
    @objc private func unhideAllSidebarItems() {
        state.unhideAllSidebarItems()
    }
    @objc private func togglePreview() { mainController?.togglePreview() }
    @objc private func toggleRightTerminal() { mainController?.toggleRightTerminal() }
    @objc private func toggleStash() { mainController?.toggleStashShelf() }
    @objc private func toggleHidden() { state.toggleShowHiddenFiles() }
    @objc private func sortByMenuItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let key = SortKey(rawValue: raw) {
            mainController?.sortBy(key)
        }
    }
    @objc private func sortDirectionMenuItem(_ sender: NSMenuItem) {
        mainController?.setSortAscending(sender.tag == 1)
    }
    @objc private func toggleSortDirection() { mainController?.toggleSortDirection() }
    @objc private func folderPlacementMenuItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let fp = FolderPlacement(rawValue: raw) {
            mainController?.setFolderPlacement(fp)
        }
    }
    @objc private func groupByMenuItem(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let g = GroupByKey(rawValue: raw) {
            mainController?.setGroupBy(g)
        }
    }
    @objc private func toggleGroupByKind() { mainController?.toggleGroupByKind() }
    @objc private func toggleRememberFolderSort() { mainController?.toggleRememberFolderSort() }
    @objc private func saveCurrentSortAsDefault() { mainController?.saveCurrentSortAsDefault() }
    @objc private func resetFolderSortToDefault() { mainController?.resetFolderSortToDefault() }
    @objc private func selectThemePreset(_ sender: NSMenuItem) {
        if let p = ThemePreset.allCases[safe: sender.tag] { state.applyTheme(preset: p) }
    }
    @objc private func selectAppearance(_ sender: NSMenuItem) {
        if let a = AppearanceMode.allCases[safe: sender.tag] { state.applyTheme(appearance: a) }
    }
    @objc private func toggleDarkMode() { state.toggleDarkMode() }
    @objc private func goBack() { mainController?.goBack() }
    @objc private func goForward() { mainController?.goForward() }
    @objc private func goUp() { mainController?.goUp() }
    @objc private func goHome() { mainController?.goHome() }
    @objc private func goDesktop() { mainController?.goDesktop() }
    @objc private func goDocuments() { mainController?.goDocuments() }
    @objc private func goDownloads() { mainController?.goDownloads() }
    @objc private func goApplications() { mainController?.goApplications() }
    @objc private func goUtilities() { mainController?.goUtilities() }
    @objc private func goComputer() { mainController?.goComputer() }
    @objc private func goTrash() { mainController?.goTrash() }
    @objc private func refresh() { mainController?.refresh() }
    @objc private func focusPath() { mainController?.focusPathEditor() }
    @objc private func connectServer() { mainController?.showConnectServer() }
    @objc private func connectCloudDrive() { mainController?.openConnectCloudDrive() }
    @objc private func ejectAllAppDiskImages() { mainController?.ejectAllAppDiskImages() }
    @objc private func openPalette() { mainController?.openPalette() }
    @objc private func openTerminal() { mainController?.invokeTerminalInCurrentFolder(toggleIfAlreadyActive: true) }
    @objc private func newTerminalSession() { mainController?.openNewEmbeddedTerminalTab() }
    @objc private func closeTerminalSession() { mainController?.closeCurrentEmbeddedTerminalTab() }
    @objc private func sshQuickConnect() { mainController?.showSSHQuickConnectDialog() }
    @objc private func openExternalTerminal() { mainController?.openExternalTerminal() }
    @objc private func refreshTailscale() { mainController?.refreshTailscaleServers() }
    @objc private func showTasks() { mainController?.showTaskList() }
    @objc private func calcHash() { mainController?.showHashWindow() }
    @objc private func convertImages() { mainController?.showConvertImages() }
    @objc private func rotateImageLeft() { mainController?.transformSelectedImages(.rotateLeft90) }
    @objc private func rotateImageRight() { mainController?.transformSelectedImages(.rotateRight90) }
    @objc private func syncSelect() { mainController?.showSyncSelect() }
    @objc private func showFolderSync() { mainController?.showFolderSync() }
    @objc private func aiOrganizeFolder() { mainController?.promptAIOrganizeActiveFolder() }
    @objc private func aiDedupeStudio() { mainController?.toggleBottomAIPanel(.dedupe) }
    @objc private func aiAutoInbox() { mainController?.toggleBottomAIPanel(.inbox) }
    @objc private func aiTimeline() { mainController?.toggleBottomAIPanel(.timeline) }
    @objc private func saveWorkspace() { mainController?.promptSaveWorkspace() }
    @objc private func saveTabGroup() { mainController?.promptSaveTabGroup() }

    @objc private func openDocumentation() {
        if let url = URL(string: DiagnosticsService.documentationURLString) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openGitHubIssues() {
        if let url = URL(string: DiagnosticsService.issuesURLString) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.title = "导出 Gotoo 诊断信息"
        panel.nameFieldStringValue = DiagnosticsService.defaultExportFilename()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        do {
            try DiagnosticsService.exportDiagnosticsBundle(settings: state.settings, to: destinationURL)
            NSWorkspace.shared.activateFileViewerSelecting([destinationURL])
            state.setStatus("已导出诊断信息：\(destinationURL.lastPathComponent)", severity: .success)
        } catch {
            DiagnosticsService.diagnosticsLogger.error("Diagnostics export failed: \(error.localizedDescription, privacy: .public)")
            let errText = error.localizedDescription
            Task { @MainActor [weak self] in
                let host = self?.mainController?.window ?? NSApp.keyWindow ?? NSApp.mainWindow
                _ = await WindowSheetCoordinator.confirm(
                    in: host,
                    title: "导出诊断信息失败",
                    message: errText,
                    confirmTitle: "好",
                    cancelTitle: "关闭",
                    style: .warning
                )
            }
        }
    }

    @objc private func openDataDirectory() {
        let dir = SettingsStore.defaultDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    private func presentSettingsRecoveryAlertIfNeeded() {
        guard let failure = state.consumeSettingsLoadFailure() else { return }
        let hostWindow = mainController?.window ?? NSApp.keyWindow ?? NSApp.mainWindow
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "配置文件解析失败，已恢复默认设置"
        alert.window.appearance = state.resolvedTheme.appearance
        if let backupURL = failure.backupURL {
            alert.informativeText = """
                读取 settings.json 时发生错误，Gotoo 已使用默认配置启动，并将损坏文件备份为：
                \(backupURL.lastPathComponent)

                你可以查看备份文件以手动恢复自定义配置。
                """
            alert.addButton(withTitle: "好")
            alert.addButton(withTitle: "在访达中显示备份")
            alert.addButton(withTitle: "打开配置目录")
            if let hostWindow {
                alert.beginSheetModal(for: hostWindow) { [weak self] response in
                    if response == .alertSecondButtonReturn {
                        NSWorkspace.shared.activateFileViewerSelecting([backupURL])
                    } else if response == .alertThirdButtonReturn {
                        self?.openDataDirectory()
                    }
                }
            } else {
                state.setStatus("配置文件解析失败，已备份为 \(backupURL.lastPathComponent)", severity: .error)
            }
        } else {
            alert.informativeText = "读取 settings.json 时发生错误，Gotoo 已使用默认配置启动。你可以打开配置目录检查配置文件。"
            alert.addButton(withTitle: "好")
            alert.addButton(withTitle: "打开配置目录")
            if let hostWindow {
                alert.beginSheetModal(for: hostWindow) { [weak self] response in
                    if response == .alertSecondButtonReturn {
                        self?.openDataDirectory()
                    }
                }
            } else {
                state.setStatus("配置文件解析失败，已恢复默认设置", severity: .error)
            }
        }
    }

    @objc private func showAbout() {
        let versionInfo = DiagnosticsService.appVersionInfo()
        let copyableInfo = DiagnosticsService.aboutCopyableSummary()
        let creditsText = """
            \(copyableInfo)

            纯 Swift 6 + AppKit 打造的本地优先智能文件工作台。

            核心能力：多窗格工作区 / 5 种视图模式（含 ⌘5 空间语义星图）/ 暂存架 / 流式传输队列 / WebDAV & SFTP + Apple Vision/NL/FoundationModels 本地多模态语义索引、Ghost-Diff 可审批重构、自然语言智能收件箱、视觉去重、事务级时间旅行撤销与 Gotoo MCP Server。
            界面工艺：克制分层设计令牌 + macOS 26+ 选择性 Liquid Glass 浮层。
            """
        let credits = NSAttributedString(
            string: creditsText,
            attributes: [
                .font: DesignTokens.fontSmall(11),
                .foregroundColor: AppState.shared.resolvedTheme.inkSecondary,
            ]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Gotoo",
            .applicationVersion: versionInfo.displayTitle,
            .credits: credits,
        ])
    }
}
