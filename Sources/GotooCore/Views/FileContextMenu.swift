import AppKit

/// 文件与文件夹完整上下文菜单。
@MainActor
public final class FileContextMenu: NSObject {

    public enum ContextAction {
        case open
        case openInNewTab
        case showPackageContents
        case showOriginal
        case installToApplications
        case openWithOther
        case openInTerminal
        case openInEmbeddedTerminal
        case openInExternalTerminal
        case openInEditor
        case runQuickLaunch(UUID)
        case quickLook
        case rename
        case batchRename
        case copy
        case cut
        case paste
        case copyTo
        case moveTo
        case copyToOtherPane
        case moveToOtherPane
        case duplicate
        case makeAlias
        case makeSymlink
        case makeHardlink
        case toggleExecutable
        case touchDate
        case newFolder
        case newFile
        case newFileFromTemplate(UUID)
        case newFolderWithSelection
        case addToStash
        case mergeFolders
        case flattenFolders
        case invertSelection
        case selectSameType
        case imageTransform(ImageTransform)
        case convertImages
        case setTag(String?)
        case editTags
        case compress
        case compressWithOptions
        case browseArchive
        case openArchiveWithSystem
        case extract
        case extractToFolder
        case archiveExtractSelectedHere
        case archiveExtractToOtherPane
        case archiveExtractToFolder
        case archiveCopyInternalPath
        case calculateHash
        case copyPath(PathCopyStyle)
        case openEnclosingFolder
        case revealInFinder
        case share
        case showInfo
        case putBack
        case moveToTrash
        case deleteDirectly
        case emptyTrash
        case refresh
        case addBookmark
        case sortBy(SortKey)
        case setSortAscending(Bool)
        case setGroupBy(GroupByKey)
        case setFolderPlacement(FolderPlacement)
        case toggleRememberFolderSort
        case saveCurrentSortAsDefault
        case resetFolderSortToDefault
        case toggleDualPane
        case detachPaneToTab
        case detachPaneToNewWindow
        case closePane
        case aiOrganizeFolder
        case aiFindSimilar
        case aiDedupeStudio
        case aiSemanticRename
        case aiIndexFolder
        case remoteDownload
        case remoteUpload
        case remoteNewFolder
        case remoteRename
        case remoteDelete
        case cloudDownloadNow
        case cloudRemoveDownload
        case cloudUpload
        case cloudNewFolder
        case cloudRename
        case cloudDuplicate
        case cloudTrash
        case cloudDelete
    }

    public typealias FileContextAction = ContextAction

    public var onAction: ((ContextAction) -> Void)?

    public func buildMenu(
        for entries: [FileEntry],
        directory: URL?,
        hasClipboard: Bool,
        hasOtherPane: Bool,
        isRemoteDirectory: Bool = false,
        isCloudDirectory: Bool = false,
        isArchiveDirectory: Bool = false,
        pane: PaneState? = nil
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let hasSel = !entries.isEmpty
        let single = entries.count == 1
        let effectiveCloudDir = isCloudDirectory || (directory?.scheme?.lowercased() == CloudLocationURL.scheme)
        let isRemoteContext = !effectiveCloudDir && (isRemoteDirectory || (entries.first?.isRemote == true))
        let isArchiveContext =
            !effectiveCloudDir
            && !isRemoteContext
            && (isArchiveDirectory
                || (directory.map(ArchiveLocationURL.isArchiveURL) ?? false)
                || (entries.first?.isArchiveMember == true))

        if effectiveCloudDir {
            if hasSel {
                let openTitle = (single && entries[0].isDirectory) ? "打开云端文件夹" : "打开"
                add(menu, openTitle, #selector(actOpen), enabled: true, actionID: .openSelected)

                let canDownloadNow = entries.contains { $0.isDirectory || $0.cloudSyncState != .materialized }
                let canRemoveDownload = entries.contains { !$0.isDirectory && $0.cloudSyncState == .materialized }
                if canDownloadNow {
                    add(menu, "立即下载到本地", #selector(actCloudDownloadNow), enabled: true)
                }
                if canRemoveDownload {
                    add(menu, "移除本地下载", #selector(actCloudRemoveDownload), enabled: true)
                }

                menu.addItem(.separator())
                add(menu, "重命名…", #selector(actCloudRename), enabled: single)
                add(menu, "制作副本", #selector(actCloudDuplicate), enabled: true, actionID: .duplicate)
                let cloudTrashItem = add(menu, "移到云端废纸篓", #selector(actCloudTrash), enabled: true)
                let cloudDeleteItem = add(menu, "永久删除…", #selector(actCloudDelete), enabled: true)
                configureOptionAlternate(cloudDeleteItem, for: cloudTrashItem)

                menu.addItem(.separator())
                let copyPathItem = NSMenuItem(title: "复制路径", action: nil, keyEquivalent: "")
                let copyPathSub = NSMenu()
                copyPathSub.autoenablesItems = false
                add(copyPathSub, "复制文件名", #selector(actCopyFilename), enabled: true)
                add(copyPathSub, "复制云端 URL", #selector(actCopyURL), enabled: true)
                copyPathItem.submenu = copyPathSub
                menu.addItem(copyPathItem)
                menu.addItem(.separator())
            }
            add(menu, "上传文件到此云端文件夹…", #selector(actCloudUpload), enabled: true)
            add(menu, "新建云端文件夹…", #selector(actCloudNewFolder), enabled: true)
            add(menu, "刷新", #selector(actRefresh), enabled: true, actionID: .refresh)
            if !hasSel {
                addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            }
            sanitizeSeparators(in: menu)
            return menu
        }

        if isRemoteContext {
            if hasSel {
                if single && entries[0].isDirectory {
                    add(menu, "打开远程目录", #selector(actOpen), enabled: true, actionID: .openSelected)
                }
                add(menu, "打开所在文件夹", #selector(actOpenEnclosingFolder), enabled: single)
                let downloadTitle = entries.count > 1 ? "下载 \(entries.count) 项到本地…" : "下载到本地…"
                add(menu, downloadTitle, #selector(actRemoteDownload), enabled: true)
                add(menu, "重命名远程项目…", #selector(actRemoteRename), enabled: single)
                let deleteTitle = entries.count > 1 ? "删除 \(entries.count) 个远程项目…" : "删除远程项目…"
                add(menu, deleteTitle, #selector(actRemoteDelete), enabled: true)
                menu.addItem(.separator())
            }
            add(menu, "上传本地文件到此远程目录…", #selector(actRemoteUpload), enabled: true)
            add(menu, "新建远程文件夹…", #selector(actRemoteNewFolder), enabled: true)
            add(menu, "刷新", #selector(actRefresh), enabled: true, actionID: .refresh)
            if !hasSel {
                addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            }
            sanitizeSeparators(in: menu)
            return menu
        }

        if isArchiveContext {
            if hasSel {
                let openTitle = entries.count > 1 ? "打开 \(entries.count) 个项目" : "打开"
                add(menu, openTitle, #selector(actOpen), enabled: true, actionID: .openSelected)
                add(menu, "快速查看", #selector(actQuickLook), enabled: true, actionID: .quickLook)
                menu.addItem(.separator())
                add(menu, "解压所选到此处", #selector(actArchiveExtractSelectedHere), enabled: true)
                if hasOtherPane {
                    add(menu, "解压到另一窗格", #selector(actArchiveExtractToOtherPane), enabled: true)
                }
                add(menu, "解压到指定文件夹…", #selector(actArchiveExtractToFolder), enabled: true)
                menu.addItem(.separator())
                let copyPathItem = NSMenuItem(title: "复制路径", action: nil, keyEquivalent: "")
                let copyPathSub = NSMenu()
                copyPathSub.autoenablesItems = false
                add(copyPathSub, "复制归档内路径", #selector(actArchiveCopyInternalPath), enabled: true)
                add(copyPathSub, "复制文件名", #selector(actCopyFilename), enabled: true)
                copyPathItem.submenu = copyPathSub
                menu.addItem(copyPathItem)
                menu.addItem(.separator())
                add(menu, "重命名", #selector(actRename), enabled: false)
                add(menu, "移到废纸篓", #selector(actTrash), enabled: false, actionID: .moveToTrash)
                add(menu, "立即删除…", #selector(actDeleteDirect), enabled: false, actionID: .deleteDirectly)
            } else {
                add(menu, "新建文件夹", #selector(actNewFolder), enabled: false, actionID: .newFolder)
                add(menu, "粘贴", #selector(actPaste), enabled: false, actionID: .paste)
                menu.addItem(.separator())
                add(menu, "解压全部到此处", #selector(actArchiveExtractSelectedHere), enabled: true)
                if hasOtherPane {
                    add(menu, "解压全部到另一窗格", #selector(actArchiveExtractToOtherPane), enabled: true)
                }
                add(menu, "解压全部到指定文件夹…", #selector(actArchiveExtractToFolder), enabled: true)
                menu.addItem(.separator())
                add(menu, "刷新", #selector(actRefresh), enabled: true, actionID: .refresh)
                addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            }
            sanitizeSeparators(in: menu)
            return menu
        }

        if hasSel {
            let openTitle = entries.count > 1 ? "打开 \(entries.count) 个项目" : "打开"
            add(menu, openTitle, #selector(actOpen), enabled: true, actionID: .openSelected)
            if single && entries[0].isPackage {
                add(menu, "显示包内容", #selector(actShowPackageContents), enabled: true)
            }
            if single && (entries[0].isSymlink || FileService.isAliasFile(at: entries[0].url)) {
                add(menu, "显示原身", #selector(actShowOriginal), enabled: true, actionID: .showOriginal)
            }
            let hasInstallablePackage = entries.contains { entry in
                guard !entry.isRemote, entry.url.isFileURL else { return false }
                guard AppInstallerService.isInstallablePackage(entry.url) else { return false }
                if AppInstallerService.isAppBundleURL(entry.url),
                    AppInstallerService.isURL(entry.url, insideDirectory: AppInstallerService.defaultApplicationsDirectory)
                {
                    return false
                }
                return true
            }
            if hasInstallablePackage {
                add(menu, "自动安装到「应用程序」", #selector(actInstallToApplications), enabled: true)
            }
            if single && entries[0].isDirectory {
                add(menu, "在新标签页中打开", #selector(actOpenNewTab), enabled: true)
            }
            add(menu, "快速查看", #selector(actQuickLook), enabled: true, actionID: .quickLook)

            let hasCloudOnly = entries.contains { !$0.isRemote && $0.cloudSyncState == .cloudOnly }
            let hasMaterialized = entries.contains { !$0.isRemote && $0.cloudSyncState == .materialized }
            if hasCloudOnly {
                add(menu, "立即下载到本地", #selector(actCloudDownloadNow), enabled: true)
            }
            if hasMaterialized {
                add(menu, "移除本地下载", #selector(actCloudRemoveDownload), enabled: true)
            }

            let canOpenWith = entries.allSatisfy { !$0.isEffectiveFolder && !$0.isRemote }
            if canOpenWith {
                let openWithItem = NSMenuItem(title: "打开方式", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false
                let appURLs = commonApplicationsToOpen(entries)
                if appURLs.isEmpty {
                    let none = NSMenuItem(title: "无推荐应用", action: nil, keyEquivalent: "")
                    none.isEnabled = false
                    sub.addItem(none)
                } else {
                    for appURL in appURLs.prefix(12) {
                        let name = appURL.deletingPathExtension().lastPathComponent
                        let ai = NSMenuItem(title: name, action: #selector(actOpenWithApp(_:)), keyEquivalent: "")
                        ai.target = self
                        ai.representedObject = entries.map(\.url) + [appURL]
                        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
                        icon.size = NSSize(width: 16, height: 16)
                        ai.image = icon
                        sub.addItem(ai)
                    }
                }
                sub.addItem(.separator())
                add(sub, "其他应用…", #selector(actOpenWithOther), enabled: true)
                openWithItem.submenu = sub
                menu.addItem(openWithItem)
            }

            menu.addItem(.separator())
            add(menu, "重命名", #selector(actRename), enabled: single, key: "\r", mods: [])
            if entries.count > 1 {
                add(menu, "批量重命名…", #selector(actBatchRename), enabled: true, actionID: .batchRename)
            }
            add(menu, "拷贝", #selector(actCopy), enabled: true, actionID: .copy)
            add(menu, "剪切", #selector(actCut), enabled: true, actionID: .cut)
            add(menu, "制作副本", #selector(actDuplicate), enabled: true, actionID: .duplicate)
            add(menu, single ? "显示简介" : "显示多项简介 (\(entries.count))", #selector(actShowInfo), enabled: true, actionID: .showInfo)

            menu.addItem(.separator())
            let isTrashSelection =
                (directory.map { FileService.isTrashDirectory($0) } ?? false)
                || entries.allSatisfy { !$0.isRemote && FileService.isTrashDirectory($0.url.deletingLastPathComponent()) }
            if isTrashSelection {
                add(menu, "放回原处", #selector(actPutBack), enabled: true, actionID: .putBack)
                add(menu, "立即删除…", #selector(actDeleteDirect), enabled: true, actionID: .deleteDirectly)
                add(menu, "清倒废纸篓…", #selector(actEmptyTrash), enabled: true, actionID: .emptyTrash)
            } else {
                let trashItem = add(menu, "移到废纸篓", #selector(actTrash), enabled: true, actionID: .moveToTrash)
                let deleteItem = add(menu, "立即删除…", #selector(actDeleteDirect), enabled: true, actionID: .deleteDirectly)
                configureOptionAlternate(deleteItem, for: trashItem)
            }

            menu.addItem(.separator())
            addDeveloperToolsSubmenu(
                to: menu,
                isDirectoryTarget: single && entries[0].isDirectory,
                isBackground: false,
                enabled: true
            )
            addArchiveSubmenu(to: menu, entries: entries, single: single)
            addAISmartSubmenu(to: menu, entries: entries, single: single, enabled: true)
            addMoreActionsSubmenu(to: menu, entries: entries, single: single, hasOtherPane: hasOtherPane)
        } else {
            add(menu, "新建文件夹", #selector(actNewFolder), enabled: directory != nil, actionID: .newFolder)
            addNewFileSubmenu(to: menu, enabled: directory != nil)
            add(menu, "粘贴", #selector(actPaste), enabled: directory != nil && hasClipboard, actionID: .paste)
            if let dir = directory, FileService.isTrashDirectory(dir) {
                add(menu, "清倒废纸篓…", #selector(actEmptyTrash), enabled: true, actionID: .emptyTrash)
            }

            menu.addItem(.separator())
            addSortSubmenu(to: menu, directory: directory, pane: pane)
            add(menu, "刷新", #selector(actRefresh), enabled: true, actionID: .refresh)
            add(menu, "切换多窗格布局", #selector(actToggleDualPane), enabled: true, actionID: .cycleLayout)
            addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            menu.addItem(.separator())
            add(menu, "反向选择", #selector(actInvertSelection), enabled: directory != nil, actionID: .invertSelection)
            add(menu, "添加当前目录到书签", #selector(actAddBookmark), enabled: directory != nil)

            menu.addItem(.separator())
            addDeveloperToolsSubmenu(
                to: menu,
                isDirectoryTarget: true,
                isBackground: true,
                enabled: directory != nil
            )
            addAISmartSubmenu(to: menu, entries: [], single: false, enabled: directory != nil)
        }
        sanitizeSeparators(in: menu)
        return menu
    }

    private static var openWithCache: [String: (timestamp: TimeInterval, apps: [URL])] = [:]

    private func commonApplicationsToOpen(_ entries: [FileEntry]) -> [URL] {
        guard let first = entries.first else { return [] }
        let primary = cachedApplicationsToOpen(first.url)
        guard entries.count > 1 else { return primary }
        var seenExts: Set<String> = [first.fileExtension.lowercased()]
        var common = Set(primary.map { $0.standardizedFileURL.path })
        for e in entries.dropFirst() {
            let ext = e.fileExtension.lowercased()
            if seenExts.insert(ext).inserted {
                let paths = Set(cachedApplicationsToOpen(e.url).map { $0.standardizedFileURL.path })
                common.formIntersection(paths)
            }
        }
        return primary.filter { common.contains($0.standardizedFileURL.path) }
    }

    private func cachedApplicationsToOpen(_ url: URL) -> [URL] {
        let key = url.pathExtension.isEmpty ? "__noext__" : url.pathExtension.lowercased()
        let now = ProcessInfo.processInfo.systemUptime
        if let hit = Self.openWithCache[key], (now - hit.timestamp) < 15 {
            return hit.apps
        }
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
        Self.openWithCache[key] = (now, apps)
        return apps
    }

    private func tintedCircle(color: NSColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        return NSImage(size: size, flipped: false) { _ in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 10, height: 10)).fill()
            return true
        }
    }

    @discardableResult
    private func add(
        _ menu: NSMenu,
        _ title: String,
        _ sel: Selector,
        enabled: Bool,
        actionID: ShortcutActionID? = nil,
        key: String = "",
        mods: NSEvent.ModifierFlags = []
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        item.isEnabled = enabled
        if let actionID {
            item.applyShortcut(actionID)
        }
        menu.addItem(item)
        return item
    }

    private func configureOptionAlternate(_ alternate: NSMenuItem, for primary: NSMenuItem) {
        if primary.keyEquivalent.isEmpty && alternate.keyEquivalent.isEmpty {
            alternate.keyEquivalentModifierMask = primary.keyEquivalentModifierMask.union(.option)
            alternate.isAlternate = true
            return
        }
        let matchesBaseWithOption =
            alternate.keyEquivalent == primary.keyEquivalent
            && !primary.keyEquivalentModifierMask.contains(.option)
            && alternate.keyEquivalentModifierMask == primary.keyEquivalentModifierMask.union(.option)
        if matchesBaseWithOption {
            alternate.isAlternate = true
        }
    }

    private func sanitizeSeparators(in menu: NSMenu) {
        while let first = menu.items.first, first.isSeparatorItem {
            menu.removeItem(at: 0)
        }
        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(at: menu.items.count - 1)
        }
        var index = 1
        while index < menu.items.count {
            if menu.items[index].isSeparatorItem && menu.items[index - 1].isSeparatorItem {
                menu.removeItem(at: index)
            } else {
                index += 1
            }
        }
        for item in menu.items {
            if let submenu = item.submenu {
                sanitizeSeparators(in: submenu)
            }
        }
    }

    private func addDeveloperToolsSubmenu(
        to menu: NSMenu,
        isDirectoryTarget: Bool,
        isBackground: Bool,
        enabled: Bool
    ) {
        let devItem = NSMenuItem(title: "开发者工具", action: nil, keyEquivalent: "")
        let devSub = NSMenu()
        devSub.autoenablesItems = false
        let embeddedMode = AppState.shared.settings.terminalLaunchMode == .embedded

        if isBackground {
            add(devSub, "在终端中打开当前目录", #selector(actOpenTerminal), enabled: enabled, actionID: .openTerminal)
            if embeddedMode {
                add(devSub, "在外部终端中打开当前目录", #selector(actOpenExternalTerminal), enabled: enabled)
            } else {
                add(devSub, "在右栏内置终端打开当前目录", #selector(actOpenEmbeddedTerminal), enabled: enabled, actionID: .toggleRightTerminal)
            }
            add(devSub, "在编辑器中打开当前目录", #selector(actOpenEditor), enabled: enabled)
        } else if isDirectoryTarget {
            add(devSub, "在终端中打开", #selector(actOpenTerminal), enabled: enabled, actionID: .openTerminal)
            if embeddedMode {
                add(devSub, "在外部终端中打开", #selector(actOpenExternalTerminal), enabled: enabled)
            } else {
                add(devSub, "在右栏内置终端打开", #selector(actOpenEmbeddedTerminal), enabled: enabled, actionID: .toggleRightTerminal)
            }
            add(devSub, "在编辑器中打开", #selector(actOpenEditor), enabled: enabled)
        } else {
            add(devSub, "在终端中打开所在目录", #selector(actOpenTerminal), enabled: enabled, actionID: .openTerminal)
            if embeddedMode {
                add(devSub, "在外部终端中打开所在目录", #selector(actOpenExternalTerminal), enabled: enabled)
            } else {
                add(devSub, "在右栏内置终端打开所在目录", #selector(actOpenEmbeddedTerminal), enabled: enabled, actionID: .toggleRightTerminal)
            }
            add(devSub, "在编辑器中打开", #selector(actOpenEditor), enabled: enabled)
        }

        let beforeQuickLaunch = devSub.items.count
        addQuickLaunchSubmenu(to: devSub)
        if devSub.items.count > beforeQuickLaunch {
            devSub.insertItem(.separator(), at: beforeQuickLaunch)
        }

        devItem.submenu = devSub
        menu.addItem(devItem)
    }

    private func addArchiveSubmenu(to menu: NSMenu, entries: [FileEntry], single: Bool) {
        let archiveItem = NSMenuItem(title: "归档与压缩", action: nil, keyEquivalent: "")
        let archiveSub = NSMenu()
        archiveSub.autoenablesItems = false
        add(archiveSub, "压缩为 ZIP", #selector(actCompress), enabled: true)
        add(archiveSub, "压缩选项…", #selector(actCompressOpts), enabled: true)
        if single && entries[0].isArchive {
            archiveSub.addItem(.separator())
            add(
                archiveSub,
                "浏览压缩包内容…",
                #selector(actBrowseArchive),
                enabled: !entries[0].isRemote && ArchiveBrowseService.isSupportedArchive(entries[0].url)
            )
            add(
                archiveSub,
                "用系统归档工具打开",
                #selector(actOpenArchiveWithSystem),
                enabled: !entries[0].isRemote
            )
            add(archiveSub, "解压到此处", #selector(actExtract), enabled: true)
            add(archiveSub, "解压到指定文件夹…", #selector(actExtractToFolder), enabled: true)
        }
        archiveItem.submenu = archiveSub
        menu.addItem(archiveItem)
    }

    private func addAISmartSubmenu(to menu: NSMenu, entries: [FileEntry], single: Bool, enabled: Bool) {
        let aiItem = NSMenuItem(title: "AI 智能", action: nil, keyEquivalent: "")
        let aiSub = NSMenu()
        aiSub.autoenablesItems = false
        if entries.isEmpty {
            add(aiSub, "AI 整理当前目录…", #selector(actAIOrganize), enabled: enabled, actionID: .aiOrganize)
            add(aiSub, "视觉与字节去重工作室…", #selector(actAIDedupe), enabled: enabled, actionID: .aiDedupe)
            add(aiSub, "立即更新当前目录语义索引", #selector(actAIIndexFolder), enabled: enabled)
        } else {
            add(aiSub, "整理所选或当前目录…", #selector(actAIOrganize), enabled: true, actionID: .aiOrganize)
            if single && entries[0].isImage {
                add(aiSub, "查找视觉相似图片", #selector(actAIFindSimilar), enabled: true)
            } else {
                add(aiSub, "查找语义关联文件", #selector(actAIFindSimilar), enabled: single)
            }
            add(aiSub, "视觉与字节去重工作室…", #selector(actAIDedupe), enabled: true, actionID: .aiDedupe)
            add(aiSub, "AI 语义批量重命名…", #selector(actAISemanticRename), enabled: true)
            add(aiSub, "立即更新本地语义索引", #selector(actAIIndexFolder), enabled: true)
        }
        aiItem.submenu = aiSub
        menu.addItem(aiItem)
    }

    private func addMoreActionsSubmenu(to menu: NSMenu, entries: [FileEntry], single: Bool, hasOtherPane: Bool) {
        let moreItem = NSMenuItem(title: "更多操作", action: nil, keyEquivalent: "")
        let moreSub = NSMenu()
        moreSub.autoenablesItems = false

        add(moreSub, "复制到…", #selector(actCopyTo), enabled: true)
        add(moreSub, "移动到…", #selector(actMoveTo), enabled: true)
        if hasOtherPane {
            add(moreSub, "复制到另一窗格", #selector(actCopyOtherPane), enabled: true)
            add(moreSub, "移动到另一窗格", #selector(actMoveOtherPane), enabled: true)
        }
        add(moreSub, "用所选新建文件夹", #selector(actNewFolderWithSel), enabled: true, actionID: .newFolderWithSelection)
        add(moreSub, "添加到暂存架", #selector(actAddToStash), enabled: true)

        moreSub.addItem(.separator())
        let tagItem = NSMenuItem(title: "标签", action: nil, keyEquivalent: "")
        let tagSub = NSMenu()
        tagSub.autoenablesItems = false
        let localEntries = entries.filter { !$0.isRemote && $0.url.isFileURL }
        let hasLocalEntries = !localEntries.isEmpty
        for pair in FileService.standardTagPalette {
            let ti = NSMenuItem(title: pair.name, action: #selector(actSetTag(_:)), keyEquivalent: "")
            ti.target = self
            ti.representedObject = pair.name
            ti.isEnabled = hasLocalEntries
            ti.image = tintedCircle(color: pair.color)
            switch FileService.tagState(for: pair.name, in: localEntries) {
            case .on: ti.state = .on
            case .mixed: ti.state = .mixed
            case .off: ti.state = .off
            }
            tagSub.addItem(ti)
        }
        let selectedCustomTags = localEntries.flatMap(\.tagNames).filter { !FileService.isStandardColorOnlyTag($0) }
        let catalogCustomTags = AppState.shared.tagCatalog.filter { !$0.isStandardColor }.map(\.name)
        var mergedCustomTags: [String] = []
        for name in selectedCustomTags + catalogCustomTags {
            guard let normalized = FileService.normalizedTagName(name) else { continue }
            if !mergedCustomTags.contains(where: { FileService.tagsMatch($0, normalized) }) {
                mergedCustomTags.append(normalized)
            }
        }
        if !mergedCustomTags.isEmpty {
            tagSub.addItem(.separator())
            for customName in mergedCustomTags.prefix(12) {
                let ti = NSMenuItem(title: customName, action: #selector(actSetTag(_:)), keyEquivalent: "")
                ti.target = self
                ti.representedObject = customName
                ti.isEnabled = hasLocalEntries
                ti.image = tintedCircle(color: FileService.finderTagColor(for: customName))
                switch FileService.tagState(for: customName, in: localEntries) {
                case .on: ti.state = .on
                case .mixed: ti.state = .mixed
                case .off: ti.state = .off
                }
                tagSub.addItem(ti)
            }
        }
        tagSub.addItem(.separator())
        let editTagsItem = NSMenuItem(title: "标签…", action: #selector(actEditTags), keyEquivalent: "")
        editTagsItem.target = self
        editTagsItem.isEnabled = hasLocalEntries
        tagSub.addItem(editTagsItem)

        let clearTag = NSMenuItem(title: "清除标签", action: #selector(actClearTag), keyEquivalent: "")
        clearTag.target = self
        clearTag.isEnabled = hasLocalEntries && localEntries.contains { !$0.tagNames.isEmpty }
        tagSub.addItem(clearTag)
        tagItem.submenu = tagSub
        moreSub.addItem(tagItem)

        let linkMenuItem = NSMenuItem(title: "链接与属性", action: nil, keyEquivalent: "")
        let linkMenu = NSMenu()
        linkMenu.autoenablesItems = false
        add(linkMenu, "制作替身 (Alias)", #selector(actMakeAlias), enabled: single)
        add(linkMenu, "制作符号链接 (Symlink)", #selector(actMakeSymlink), enabled: single)
        add(linkMenu, "制作硬链接 (Hardlink)", #selector(actMakeHardlink), enabled: single && !entries[0].isDirectory)
        linkMenu.addItem(.separator())
        add(linkMenu, "切换可执行权限 (chmod +x/-x)", #selector(actToggleExec), enabled: single && !entries[0].isDirectory)
        add(linkMenu, "更新修改时间为当前", #selector(actTouchDate), enabled: true)
        if entries.filter(\.isDirectory).count >= 2 {
            linkMenu.addItem(.separator())
            add(linkMenu, "合并所选文件夹…", #selector(actMergeFolders), enabled: true)
        }
        if entries.contains(where: \.isDirectory) {
            add(linkMenu, "解散文件夹 (扁平化)", #selector(actFlattenFolders), enabled: true)
        }
        linkMenuItem.submenu = linkMenu
        moreSub.addItem(linkMenuItem)

        if entries.contains(where: { $0.isImage && !$0.isRemote }) {
            let imgItem = NSMenuItem(title: "图像处理", action: nil, keyEquivalent: "")
            let imgSub = NSMenu()
            imgSub.autoenablesItems = false
            add(imgSub, "转换格式与尺寸…", #selector(actConvertImages), enabled: true)
            imgSub.addItem(.separator())
            for tr in ImageTransform.allCases {
                let ti = NSMenuItem(title: tr.rawValue, action: #selector(actImageTransform(_:)), keyEquivalent: "")
                ti.target = self
                ti.representedObject = tr.rawValue
                imgSub.addItem(ti)
            }
            imgItem.submenu = imgSub
            moreSub.addItem(imgItem)
        }

        let copyPathItem = NSMenuItem(title: "复制路径", action: nil, keyEquivalent: "")
        let copyPathSub = NSMenu()
        copyPathSub.autoenablesItems = false
        add(copyPathSub, "复制路径 (POSIX)", #selector(actCopyPosix), enabled: true)
        add(copyPathSub, "复制终端转义路径", #selector(actCopyShell), enabled: true)
        add(copyPathSub, "复制文件名", #selector(actCopyFilename), enabled: true)
        add(copyPathSub, "复制 File URL", #selector(actCopyURL), enabled: true)
        copyPathItem.submenu = copyPathSub
        moreSub.addItem(copyPathItem)

        add(moreSub, "计算哈希值 (MD5 / SHA / CRC32)…", #selector(actCalcHash), enabled: single && !entries[0].isDirectory, actionID: .calcHash)

        moreSub.addItem(.separator())
        add(moreSub, "在访达中显示", #selector(actReveal), enabled: true)
        add(moreSub, "共享…", #selector(actShare), enabled: true)

        moreItem.submenu = moreSub
        menu.addItem(moreItem)
    }

    private func addSortSubmenu(to menu: NSMenu, directory: URL?, pane: PaneState?) {
        let activePane = pane ?? AppState.activeWindowState.activePane
        let settings = AppState.shared.settings
        let currentSort = activePane?.sortKey ?? settings.defaultSortKey
        let currentAsc = activePane?.sortAscending ?? settings.defaultSortAscending
        let currentGroup = activePane?.groupBy ?? settings.defaultGroupBy

        let sortItem = NSMenuItem(title: "排序方式", action: nil, keyEquivalent: "")
        let sortSub = NSMenu()
        sortSub.autoenablesItems = false

        let primarySortKeys: [SortKey] = [.name, .kind, .date, .size]
        let sortShortcutMap: [SortKey: ShortcutActionID] = [
            .name: .sortByName,
            .kind: .sortByKind,
            .date: .sortByDate,
            .size: .sortBySize,
        ]
        for key in primarySortKeys {
            let si = makeSortKeyMenuItem(key: key, currentSort: currentSort, shortcut: sortShortcutMap[key])
            sortSub.addItem(si)
        }

        sortSub.addItem(.separator())
        let ascItem = NSMenuItem(title: currentSort.ascendingLabel, action: #selector(actSortDirection(_:)), keyEquivalent: "")
        ascItem.target = self
        ascItem.tag = 1
        ascItem.state = currentAsc ? .on : .off
        sortSub.addItem(ascItem)

        let descItem = NSMenuItem(title: currentSort.descendingLabel, action: #selector(actSortDirection(_:)), keyEquivalent: "")
        descItem.target = self
        descItem.tag = 0
        descItem.state = !currentAsc ? .on : .off
        sortSub.addItem(descItem)

        let reverseDirItem = NSMenuItem(title: "反转排序方向", action: #selector(actSortReverseDirection), keyEquivalent: "")
        reverseDirItem.target = self
        reverseDirItem.applyShortcut(.toggleSortDirection)
        sortSub.addItem(reverseDirItem)

        sortSub.addItem(.separator())
        let groupParent = NSMenuItem(title: "分组显示", action: nil, keyEquivalent: "")
        let groupSub = NSMenu()
        groupSub.autoenablesItems = false
        for g in GroupByKey.allCases {
            let gi = NSMenuItem(title: g.rawValue, action: #selector(actGroupBy(_:)), keyEquivalent: "")
            gi.target = self
            gi.representedObject = g.rawValue
            gi.image = NSImage(systemSymbolName: g.symbolName, accessibilityDescription: g.rawValue)
            if g == .kind { gi.applyShortcut(.toggleGroupByKind) }
            if g == currentGroup { gi.state = .on }
            groupSub.addItem(gi)
        }
        groupParent.submenu = groupSub
        sortSub.addItem(groupParent)

        let placeParent = NSMenuItem(title: "文件夹位置", action: nil, keyEquivalent: "")
        let placeSub = NSMenu()
        placeSub.autoenablesItems = false
        for fp in FolderPlacement.allCases {
            let fi = NSMenuItem(title: fp.rawValue, action: #selector(actFolderPlacement(_:)), keyEquivalent: "")
            fi.target = self
            fi.representedObject = fp.rawValue
            if fp == settings.folderPlacement { fi.state = .on }
            placeSub.addItem(fi)
        }
        placeParent.submenu = placeSub
        sortSub.addItem(placeParent)

        sortSub.addItem(.separator())
        let moreSortItem = NSMenuItem(title: "更多排序选项", action: nil, keyEquivalent: "")
        let moreSortSub = NSMenu()
        moreSortSub.autoenablesItems = false
        for key in SortKey.allCases where !primarySortKeys.contains(key) {
            let si = makeSortKeyMenuItem(key: key, currentSort: currentSort, shortcut: nil)
            moreSortSub.addItem(si)
        }
        moreSortSub.addItem(.separator())

        let rememberItem = NSMenuItem(title: "按文件夹记住排序", action: #selector(actToggleRememberFolderSort), keyEquivalent: "")
        rememberItem.target = self
        rememberItem.state = settings.rememberFolderSort ? .on : .off
        moreSortSub.addItem(rememberItem)

        let saveDefItem = NSMenuItem(title: "将当前排序设为全局默认", action: #selector(actSaveSortAsDefault), keyEquivalent: "")
        saveDefItem.target = self
        moreSortSub.addItem(saveDefItem)

        let resetItem = NSMenuItem(title: "恢复此目录为默认排序", action: #selector(actResetFolderSort), keyEquivalent: "")
        resetItem.target = self
        resetItem.isEnabled = directory.map { settings.hasCustomSortPreference(for: $0) } ?? false
        moreSortSub.addItem(resetItem)

        moreSortItem.submenu = moreSortSub
        sortSub.addItem(moreSortItem)

        sortItem.submenu = sortSub
        menu.addItem(sortItem)
    }

    private func makeSortKeyMenuItem(
        key: SortKey,
        currentSort: SortKey,
        shortcut: ShortcutActionID?
    ) -> NSMenuItem {
        let si = NSMenuItem(title: key.localizedTitle, action: #selector(actSort(_:)), keyEquivalent: "")
        si.target = self
        si.representedObject = key.rawValue
        si.image = NSImage(systemSymbolName: key.symbolName, accessibilityDescription: key.rawValue)
        if let shortcut { si.applyShortcut(shortcut) }
        if key == currentSort { si.state = .on }
        return si
    }

    private func addNewFileSubmenu(to menu: NSMenu, enabled: Bool) {
        let templates = AppState.shared.settings.newFileTemplates.filter(\.isEnabled)
        let rootItem = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
        rootItem.isEnabled = enabled
        let sub = NSMenu()
        sub.autoenablesItems = false
        for tpl in templates {
            let item = NSMenuItem(title: tpl.name, action: #selector(actNewFileTemplate(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tpl.id.uuidString
            item.isEnabled = enabled
            sub.addItem(item)
        }
        if !templates.isEmpty {
            sub.addItem(.separator())
        }
        add(sub, "自定义空白文件…", #selector(actNewFile), enabled: enabled, actionID: .newFile)
        rootItem.submenu = sub
        menu.addItem(rootItem)
    }

    private func addQuickLaunchSubmenu(to menu: NSMenu) {
        let items = AppState.shared.settings.quickLaunchItems.filter(\.isEnabled)
        guard !items.isEmpty else { return }
        let rootItem = NSMenuItem(title: "快捷启动", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        for item in items {
            let mi = NSMenuItem(title: "\(item.name) (\(item.kind.localizedTitle))", action: #selector(actRunQuickLaunch(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = item.id.uuidString
            sub.addItem(mi)
        }
        rootItem.submenu = sub
        menu.addItem(rootItem)
    }

    @objc private func actOpen() { onAction?(.open) }
    @objc private func actOpenNewTab() { onAction?(.openInNewTab) }
    @objc private func actShowPackageContents() { onAction?(.showPackageContents) }
    @objc private func actShowOriginal() { onAction?(.showOriginal) }
    @objc private func actInstallToApplications() { onAction?(.installToApplications) }
    @objc private func actOpenWithOther() { onAction?(.openWithOther) }
    @objc private func actOpenTerminal() { onAction?(.openInTerminal) }
    @objc private func actOpenEmbeddedTerminal() { onAction?(.openInEmbeddedTerminal) }
    @objc private func actOpenExternalTerminal() { onAction?(.openInExternalTerminal) }
    @objc private func actOpenEditor() { onAction?(.openInEditor) }
    @objc private func actNewFileTemplate(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) {
            onAction?(.newFileFromTemplate(id))
        }
    }
    @objc private func actRunQuickLaunch(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) {
            onAction?(.runQuickLaunch(id))
        }
    }
    @objc private func actQuickLook() { onAction?(.quickLook) }
    @objc private func actOpenWithApp(_ sender: NSMenuItem) {
        guard let urls = sender.representedObject as? [URL], urls.count >= 2,
            let appURL = urls.last
        else { return }
        let fileURLs = Array(urls.dropLast())
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(fileURLs, withApplicationAt: appURL, configuration: cfg)
    }
    @objc private func actRename() { onAction?(.rename) }
    @objc private func actBatchRename() { onAction?(.batchRename) }
    @objc private func actNewFolderWithSel() { onAction?(.newFolderWithSelection) }
    @objc private func actAddToStash() { onAction?(.addToStash) }
    @objc private func actCopy() { onAction?(.copy) }
    @objc private func actCut() { onAction?(.cut) }
    @objc private func actPaste() { onAction?(.paste) }
    @objc private func actCopyTo() { onAction?(.copyTo) }
    @objc private func actMoveTo() { onAction?(.moveTo) }
    @objc private func actCopyOtherPane() { onAction?(.copyToOtherPane) }
    @objc private func actMoveOtherPane() { onAction?(.moveToOtherPane) }
    @objc private func actDuplicate() { onAction?(.duplicate) }
    @objc private func actMakeAlias() { onAction?(.makeAlias) }
    @objc private func actMakeSymlink() { onAction?(.makeSymlink) }
    @objc private func actMakeHardlink() { onAction?(.makeHardlink) }
    @objc private func actToggleExec() { onAction?(.toggleExecutable) }
    @objc private func actTouchDate() { onAction?(.touchDate) }
    @objc private func actMergeFolders() { onAction?(.mergeFolders) }
    @objc private func actFlattenFolders() { onAction?(.flattenFolders) }
    @objc private func actSetTag(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { onAction?(.setTag(name)) }
    }
    @objc private func actEditTags() { onAction?(.editTags) }
    @objc private func actClearTag() { onAction?(.setTag(nil)) }
    @objc private func actCompress() { onAction?(.compress) }
    @objc private func actCompressOpts() { onAction?(.compressWithOptions) }
    @objc private func actBrowseArchive() { onAction?(.browseArchive) }
    @objc private func actOpenArchiveWithSystem() { onAction?(.openArchiveWithSystem) }
    @objc private func actExtract() { onAction?(.extract) }
    @objc private func actExtractToFolder() { onAction?(.extractToFolder) }
    @objc private func actArchiveExtractSelectedHere() { onAction?(.archiveExtractSelectedHere) }
    @objc private func actArchiveExtractToOtherPane() { onAction?(.archiveExtractToOtherPane) }
    @objc private func actArchiveExtractToFolder() { onAction?(.archiveExtractToFolder) }
    @objc private func actArchiveCopyInternalPath() { onAction?(.archiveCopyInternalPath) }
    @objc private func actInvertSelection() { onAction?(.invertSelection) }
    @objc private func actSelectSameType() { onAction?(.selectSameType) }
    @objc private func actConvertImages() { onAction?(.convertImages) }
    @objc private func actImageTransform(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let tr = ImageTransform(rawValue: raw) {
            onAction?(.imageTransform(tr))
        }
    }
    @objc private func actRemoteDownload() { onAction?(.remoteDownload) }
    @objc private func actRemoteUpload() { onAction?(.remoteUpload) }
    @objc private func actRemoteNewFolder() { onAction?(.remoteNewFolder) }
    @objc private func actRemoteRename() { onAction?(.remoteRename) }
    @objc private func actRemoteDelete() { onAction?(.remoteDelete) }
    @objc private func actCloudDownloadNow() { onAction?(.cloudDownloadNow) }
    @objc private func actCloudRemoveDownload() { onAction?(.cloudRemoveDownload) }
    @objc private func actCloudUpload() { onAction?(.cloudUpload) }
    @objc private func actCloudNewFolder() { onAction?(.cloudNewFolder) }
    @objc private func actCloudRename() { onAction?(.cloudRename) }
    @objc private func actCloudDuplicate() { onAction?(.cloudDuplicate) }
    @objc private func actCloudTrash() { onAction?(.cloudTrash) }
    @objc private func actCloudDelete() { onAction?(.cloudDelete) }
    @objc private func actCalcHash() { onAction?(.calculateHash) }
    @objc private func actCopyPosix() { onAction?(.copyPath(.posix)) }
    @objc private func actCopyShell() { onAction?(.copyPath(.shellEscaped)) }
    @objc private func actCopyFilename() { onAction?(.copyPath(.filename)) }
    @objc private func actCopyURL() { onAction?(.copyPath(.fileURL)) }
    @objc private func actOpenEnclosingFolder() { onAction?(.openEnclosingFolder) }
    @objc private func actReveal() { onAction?(.revealInFinder) }
    @objc private func actShare() { onAction?(.share) }
    @objc private func actShowInfo() { onAction?(.showInfo) }
    @objc private func actPutBack() { onAction?(.putBack) }
    @objc private func actTrash() { onAction?(.moveToTrash) }
    @objc private func actDeleteDirect() { onAction?(.deleteDirectly) }
    @objc private func actEmptyTrash() { onAction?(.emptyTrash) }
    @objc private func actNewFolder() { onAction?(.newFolder) }
    @objc private func actNewFile() { onAction?(.newFile) }
    @objc private func actRefresh() { onAction?(.refresh) }
    @objc private func actAddBookmark() { onAction?(.addBookmark) }
    @objc private func actToggleDualPane() { onAction?(.toggleDualPane) }
    @objc private func actDetachPaneToTab() { onAction?(.detachPaneToTab) }
    @objc private func actDetachPaneToNewWindow() { onAction?(.detachPaneToNewWindow) }
    @objc private func actClosePane() { onAction?(.closePane) }

    private func addMultiPaneBlankAreaItems(to menu: NSMenu, hasOtherPane: Bool) {
        guard hasOtherPane else { return }
        menu.addItem(.separator())
        add(menu, "拆分为独立标签页", #selector(actDetachPaneToTab), enabled: true)
        add(menu, "移至新窗口", #selector(actDetachPaneToNewWindow), enabled: true)
        add(menu, "关闭当前窗格", #selector(actClosePane), enabled: true, actionID: .closeTab)
    }
    @objc private func actAIOrganize() { onAction?(.aiOrganizeFolder) }
    @objc private func actAIFindSimilar() { onAction?(.aiFindSimilar) }
    @objc private func actAIDedupe() { onAction?(.aiDedupeStudio) }
    @objc private func actAISemanticRename() { onAction?(.aiSemanticRename) }
    @objc private func actAIIndexFolder() { onAction?(.aiIndexFolder) }
    @objc private func actSort(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let k = SortKey(rawValue: raw) {
            onAction?(.sortBy(k))
        }
    }
    @objc private func actSortDirection(_ sender: NSMenuItem) {
        onAction?(.setSortAscending(sender.tag == 1))
    }
    @objc private func actSortReverseDirection() {
        let asc = !(AppState.activeWindowState.activePane?.sortAscending ?? true)
        onAction?(.setSortAscending(asc))
    }
    @objc private func actGroupBy(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let g = GroupByKey(rawValue: raw) {
            onAction?(.setGroupBy(g))
        }
    }
    @objc private func actFolderPlacement(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let fp = FolderPlacement(rawValue: raw) {
            onAction?(.setFolderPlacement(fp))
        }
    }
    @objc private func actToggleRememberFolderSort() { onAction?(.toggleRememberFolderSort) }
    @objc private func actSaveSortAsDefault() { onAction?(.saveCurrentSortAsDefault) }
    @objc private func actResetFolderSort() { onAction?(.resetFolderSortToDefault) }
}
