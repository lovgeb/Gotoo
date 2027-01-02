import AppKit
import GotooAI
import UniformTypeIdentifiers

/// 文件与文件夹完整上下文菜单。
@MainActor
public final class FileContextMenu: NSObject {

    public enum ContextAction {
        case open
        case openInNewTab
        case openInNewPaneTab
        case showPackageContents
        case showOriginal
        case installToApplications
        case uninstallApp
        case openWithApp(URL)
        case openWithOther
        case pinEditorAppForExtension(appURL: URL, fileExtension: String)
        case pinOtherEditorAppForExtension(fileExtension: String)
        case openInTerminal
        case openInEmbeddedTerminal
        case openInExternalTerminal
        case openInEditor
        case compareSelectedFiles
        case compareWithOtherPane
        case runQuickLaunch(UUID)
        case quickLook
        case viewAsHex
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
        case editSymlinkTarget
        case toggleExecutable
        case touchDate
        case newFolder
        case newFile
        case newFileFromTemplate(UUID)
        case newFolderWithSelection
        case addToStash
        case mergeFolders
        case flattenFolders
        case flatViewSelectedFolders
        case invertSelection
        case matchSelect
        case deselectByPattern
        case imageTransform(ImageTransform)
        case convertImages
        case setTag(String?)
        case editTags
        case chooseFolderSymbol
        case setFolderColor(String?)
        case resetFolderAppearance
        case compress
        case compressWithOptions
        case splitFile
        case combineFiles
        case browseArchive
        case openArchiveWithSystem
        case extract
        case extractToFolder
        case testArchiveIntegrity
        case archiveExtractSelectedHere
        case archiveExtractToOtherPane
        case archiveExtractToFolder
        case archiveCopyInternalPath
        case calculateHash
        case copyPath(PathCopyStyle)
        case copyListing(DirectoryListingFormat)
        case exportListing
        case copyWebURL
        case openWebURL
        case openEnclosingFolder
        case revealInFinder
        case share
        case airDrop
        case quickAction(QuickActionDescriptor)
        case refreshQuickActions
        case showInfo
        case putBack
        case moveToTrash
        case deleteDirectly
        case emptyTrash
        case refresh
        case addBookmark
        case editFolderNote
        case sortBy(SortKey)
        case setSortAscending(Bool)
        case setGroupBy(GroupByKey)
        case setFolderPlacement(FolderPlacement)
        case toggleRememberFolderSort
        case saveCurrentSortAsDefault
        case resetFolderSortToDefault
        case showViewOptions
        case toggleDualPane
        case detachPaneToTab
        case detachPaneToNewWindow
        case closePane
        case aiOrganizeFolder
        case tidyDownloads
        case aiFindSimilar
        case aiDedupeStudio
        case aiSemanticRename
        case aiIndexFolder
        case setAIPathPermission(URL, AIPathPermission?)
        case openAIPathPermissionPrefs
        case remoteDownload
        case remoteUpload
        case remoteNewFolder
        case remoteRename
        case remoteDelete
        case remoteChangePermissions
        case remoteCreateSymlink
        case remoteCompress(NetworkService.RemoteArchiveFormat)
        case remoteExtract
        case cloudDownloadNow
        case cloudRemoveDownload
        case cloudUpload
        case cloudNewFolder
        case cloudRename
        case cloudDuplicate
        case cloudTrash
        case cloudDelete
    }

    public var onAction: ((ContextAction) -> Void)?
    public var quickActionsProvider: (([FileEntry]) -> [QuickActionDescriptor]) = { entries in
        QuickActionsService.shared.availableActions(for: entries)
    }

    /// `NSMenuDelegate` controller bridging modal menu tracking to `QuickActionsStripView` keyboard navigation.
    @MainActor
    public final class QuickActionsMenuStripController: NSObject, NSMenuDelegate {
        public private(set) weak var stripMenuItem: NSMenuItem?
        public let stripView: QuickActionsStripView
        public var onDidClose: (() -> Void)?

        public init(
            stripMenuItem: NSMenuItem,
            stripView: QuickActionsStripView,
            onDidClose: (() -> Void)? = nil
        ) {
            self.stripMenuItem = stripMenuItem
            self.stripView = stripView
            self.onDidClose = onDidClose
            super.init()
        }

        public func menuWillOpen(_ menu: NSMenu) {
            stripView.beginMenuKeyboardTracking()
        }

        public func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
            let isTarget = item != nil && item === stripMenuItem
            stripView.setMenuHighlighted(isTarget)
        }

        public func menuDidClose(_ menu: NSMenu) {
            stripView.endMenuKeyboardTracking()
            onDidClose?()
        }

        @discardableResult
        public func handleKeyDown(_ event: NSEvent) -> Bool {
            stripView.handleMenuKeyDown(event)
        }
    }

    /// Moves all items and `autoenablesItems` from a built menu into a host `NSMenu`,
    /// returning any attached `QuickActionsMenuStripController` so the host `NSMenuDelegate`
    /// can forward `menuWillOpen`, `menu(_:willHighlight:)`, and `menuDidClose`.
    @discardableResult
    public static func transferItems(
        from built: NSMenu,
        to target: NSMenu
    ) -> QuickActionsMenuStripController? {
        let stripController = built.delegate as? QuickActionsMenuStripController
        built.delegate = nil
        target.autoenablesItems = built.autoenablesItems
        let items = built.items
        built.removeAllItems()
        for item in items {
            target.addItem(item)
        }
        return stripController
    }

    @MainActor
    private final class LazySubmenuDelegate: NSObject, NSMenuDelegate {
        private let onPopulate: @MainActor (NSMenu) -> Void
        private var hasPopulated = false

        init(onPopulate: @escaping @MainActor (NSMenu) -> Void) {
            self.onPopulate = onPopulate
            super.init()
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            guard !hasPopulated else { return }
            hasPopulated = true
            onPopulate(menu)
        }
    }

    private var activeStripMenuController: QuickActionsMenuStripController?
    private var activeLazySubmenuDelegates: [LazySubmenuDelegate] = []

    public var activeStripMenuControllerForTesting: QuickActionsMenuStripController? {
        activeStripMenuController
    }

    public func buildMenu(
        for entries: [FileEntry],
        directory: URL?,
        hasClipboard: Bool,
        hasOtherPane: Bool,
        canCompareWithOtherPane: Bool = false,
        isRemoteDirectory: Bool = false,
        isCloudDirectory: Bool = false,
        isArchiveDirectory: Bool = false,
        supportsRemoteSSH: Bool = false,
        pane: PaneState? = nil,
        remoteServerKind: ServerProtocolKind? = nil,
        settings: UserSettings? = nil,
        hasWebURLMapping: Bool = false
    ) -> NSMenu {
        activeStripMenuController = nil
        activeLazySubmenuDelegates.removeAll(keepingCapacity: true)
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
                let openTitle =
                    (single && entries[0].isDirectory)
                    ? GotooL10n.text("contextMenu.openCloudFolder", defaultValue: "Open Cloud Folder")
                    : GotooL10n.text("contextMenu.open", defaultValue: "Open")
                add(menu, openTitle, #selector(actOpen), enabled: true, actionID: .openSelected)
                if entries.allSatisfy({ !$0.isEffectiveFolder }) {
                    addOpenWithSubmenu(to: menu, entries: entries)
                    add(menu, GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor"), #selector(actOpenEditor), enabled: true)
                }

                let canDownloadNow = entries.contains { $0.isDirectory || $0.cloudSyncState != .materialized }
                let canRemoveDownload = entries.contains { !$0.isDirectory && $0.cloudSyncState == .materialized }
                if canDownloadNow {
                    add(menu, GotooL10n.text("contextMenu.cloudDownloadNow", defaultValue: "Download Now"), #selector(actCloudDownloadNow), enabled: true)
                }
                if canRemoveDownload {
                    add(
                        menu,
                        GotooL10n.text("contextMenu.cloudRemoveDownload", defaultValue: "Remove Download"),
                        #selector(actCloudRemoveDownload),
                        enabled: true
                    )
                }

                menu.addItem(.separator())
                add(menu, GotooL10n.text("contextMenu.copy", defaultValue: "Copy"), #selector(actCopy), enabled: true, actionID: .copy)
                add(menu, GotooL10n.text("contextMenu.cut", defaultValue: "Cut"), #selector(actCut), enabled: true, actionID: .cut)
                add(menu, GotooL10n.text("contextMenu.renameEllipsis", defaultValue: "Rename…"), #selector(actCloudRename), enabled: single)
                add(menu, GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate"), #selector(actCloudDuplicate), enabled: true, actionID: .duplicate)
                let cloudTrashItem = add(
                    menu,
                    GotooL10n.text("contextMenu.cloudTrash", defaultValue: "Move to Cloud Trash"),
                    #selector(actCloudTrash),
                    enabled: true
                )
                let cloudDeleteItem = add(
                    menu,
                    GotooL10n.text("contextMenu.deletePermanentlyEllipsis", defaultValue: "Delete Permanently…"),
                    #selector(actCloudDelete),
                    enabled: true
                )
                configureOptionAlternate(cloudDeleteItem, for: cloudTrashItem)

                menu.addItem(.separator())
                let copyPathItem = NSMenuItem(
                    title: GotooL10n.text("contextMenu.copyPath", defaultValue: "Copy Path"),
                    action: nil,
                    keyEquivalent: ""
                )
                let copyPathSub = NSMenu()
                copyPathSub.autoenablesItems = false
                add(copyPathSub, GotooL10n.text("contextMenu.copyFilename", defaultValue: "Copy Filename"), #selector(actCopyFilename), enabled: true)
                add(copyPathSub, GotooL10n.text("contextMenu.copyCloudURL", defaultValue: "Copy Cloud URL"), #selector(actCopyURL), enabled: true)
                copyPathItem.submenu = copyPathSub
                menu.addItem(copyPathItem)
                addListingExportItems(to: menu)
                add(
                    menu,
                    GotooL10n.text("contextMenu.calcHash", defaultValue: "Calculate Hash (MD5 / SHA / CRC32)…"),
                    #selector(actCalcHash),
                    enabled: entries.contains(where: \.isHashableItem),
                    actionID: .calcHash
                )
                menu.addItem(.separator())
            }
            add(menu, GotooL10n.text("contextMenu.paste", defaultValue: "Paste"), #selector(actPaste), enabled: hasClipboard, actionID: .paste)
            add(
                menu,
                GotooL10n.text("contextMenu.cloudUpload", defaultValue: "Upload Files to This Cloud Folder…"),
                #selector(actCloudUpload),
                enabled: true
            )
            add(menu, GotooL10n.text("contextMenu.cloudNewFolder", defaultValue: "New Cloud Folder…"), #selector(actCloudNewFolder), enabled: true)
            add(menu, GotooL10n.text("contextMenu.refresh", defaultValue: "Refresh"), #selector(actRefresh), enabled: true, actionID: .refresh)
            if !hasSel {
                menu.addItem(.separator())
                addListingExportItems(to: menu)
                addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            }
            sanitizeSeparators(in: menu)
            return menu
        }

        if isRemoteContext {
            let inferredScheme = (directory?.scheme ?? entries.first?.url.scheme ?? "").lowercased()
            let isSFTPContext = remoteServerKind == .sftp || (remoteServerKind == nil && inferredScheme == "sftp")
            let isFTPContext =
                remoteServerKind == .ftp
                || (remoteServerKind == nil && (inferredScheme == "ftp" || inferredScheme == "ftps"))
            let supportsRemotePermissions = isSFTPContext || isFTPContext

            if hasSel {
                if single && entries[0].isDirectory {
                    add(
                        menu,
                        GotooL10n.text("contextMenu.openRemoteFolder", defaultValue: "Open Remote Folder"),
                        #selector(actOpen),
                        enabled: true,
                        actionID: .openSelected
                    )
                }
                if entries.allSatisfy({ !$0.isEffectiveFolder }) {
                    addOpenWithSubmenu(to: menu, entries: entries)
                    add(menu, GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor"), #selector(actOpenEditor), enabled: true)
                }
                add(
                    menu,
                    GotooL10n.text("contextMenu.openEnclosingFolder", defaultValue: "Open Enclosing Folder"),
                    #selector(actOpenEnclosingFolder),
                    enabled: single
                )
                let downloadTitle =
                    entries.count > 1
                    ? String(
                        format: GotooL10n.text("contextMenu.remoteDownloadMultiple", defaultValue: "Download %lld Items to Local…"),
                        Int64(entries.count)
                    )
                    : GotooL10n.text("contextMenu.remoteDownload", defaultValue: "Download to Local…")
                add(menu, downloadTitle, #selector(actRemoteDownload), enabled: true)
                menu.addItem(.separator())
                add(menu, GotooL10n.text("contextMenu.copy", defaultValue: "Copy"), #selector(actCopy), enabled: true, actionID: .copy)
                add(menu, GotooL10n.text("contextMenu.cut", defaultValue: "Cut"), #selector(actCut), enabled: true, actionID: .cut)
                add(menu, GotooL10n.text("contextMenu.remoteRename", defaultValue: "Rename Remote Item…"), #selector(actRemoteRename), enabled: single)
                let deleteTitle =
                    entries.count > 1
                    ? String(
                        format: GotooL10n.text("contextMenu.remoteDeleteMultiple", defaultValue: "Delete %lld Remote Items…"),
                        Int64(entries.count)
                    )
                    : GotooL10n.text("contextMenu.remoteDelete", defaultValue: "Delete Remote Item…")
                add(menu, deleteTitle, #selector(actRemoteDelete), enabled: true)
                menu.addItem(.separator())

                add(
                    menu,
                    GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info"),
                    #selector(actShowInfo),
                    enabled: true,
                    actionID: .showInfo
                )
                add(
                    menu,
                    GotooL10n.text("contextMenu.remoteChangePermissions", defaultValue: "Change Permissions…"),
                    #selector(actRemoteChangePermissions),
                    enabled: single && supportsRemotePermissions
                )
                if isSFTPContext {
                    add(
                        menu,
                        GotooL10n.text("contextMenu.remoteCreateSymlink", defaultValue: "Create Symlink…"),
                        #selector(actRemoteCreateSymlink),
                        enabled: true
                    )
                    let archiveItem = NSMenuItem(
                        title: GotooL10n.text("contextMenu.remoteArchive", defaultValue: "Remote Archive"),
                        action: nil,
                        keyEquivalent: ""
                    )
                    let archiveSub = NSMenu()
                    archiveSub.autoenablesItems = false
                    add(
                        archiveSub,
                        GotooL10n.text("contextMenu.remoteCompressTarGz", defaultValue: "Compress on Server (.tar.gz)…"),
                        #selector(actRemoteCompressTarGz),
                        enabled: true
                    )
                    add(
                        archiveSub,
                        GotooL10n.text("contextMenu.remoteCompressZip", defaultValue: "Compress on Server (.zip)…"),
                        #selector(actRemoteCompressZip),
                        enabled: true
                    )
                    if single && !entries[0].isDirectory && NetworkService.isSupportedRemoteArchive(name: entries[0].name) {
                        archiveSub.addItem(.separator())
                        add(
                            archiveSub,
                            GotooL10n.text("contextMenu.remoteExtract", defaultValue: "Extract on Server"),
                            #selector(actRemoteExtract),
                            enabled: true
                        )
                    }
                    archiveItem.submenu = archiveSub
                    menu.addItem(archiveItem)
                }

                let copyPathItem = NSMenuItem(
                    title: GotooL10n.text("contextMenu.copyPath", defaultValue: "Copy Path"),
                    action: nil,
                    keyEquivalent: ""
                )
                let copyPathSub = NSMenu()
                copyPathSub.autoenablesItems = false
                add(copyPathSub, GotooL10n.text("contextMenu.copyFilename", defaultValue: "Copy Filename"), #selector(actCopyFilename), enabled: true)
                add(
                    copyPathSub,
                    GotooL10n.text("contextMenu.copyRemotePath", defaultValue: "Copy Remote Path"),
                    #selector(actCopyPosix),
                    enabled: true
                )
                add(
                    copyPathSub,
                    GotooL10n.text("contextMenu.copyRemoteURL", defaultValue: "Copy Remote URL"),
                    #selector(actCopyURL),
                    enabled: true
                )
                if hasWebURLMapping {
                    copyPathSub.addItem(.separator())
                    add(
                        copyPathSub,
                        GotooL10n.text("contextMenu.copyWebURL", defaultValue: "Copy Web URL"),
                        #selector(actCopyWebURL),
                        enabled: true
                    )
                    add(
                        copyPathSub,
                        GotooL10n.text("contextMenu.openWebURL", defaultValue: "Open Web URL"),
                        #selector(actOpenWebURL),
                        enabled: true
                    )
                }
                copyPathItem.submenu = copyPathSub
                menu.addItem(copyPathItem)
                addListingExportItems(to: menu)
                add(
                    menu,
                    GotooL10n.text("contextMenu.calcHash", defaultValue: "Calculate Hash (MD5 / SHA / CRC32)…"),
                    #selector(actCalcHash),
                    enabled: entries.contains(where: \.isHashableItem),
                    actionID: .calcHash
                )
                menu.addItem(.separator())
            }
            add(menu, GotooL10n.text("contextMenu.paste", defaultValue: "Paste"), #selector(actPaste), enabled: hasClipboard, actionID: .paste)
            add(
                menu,
                GotooL10n.text("contextMenu.remoteUpload", defaultValue: "Upload Local Files to This Remote Folder…"),
                #selector(actRemoteUpload),
                enabled: true
            )
            add(menu, GotooL10n.text("contextMenu.remoteNewFolder", defaultValue: "New Remote Folder…"), #selector(actRemoteNewFolder), enabled: true)
            if !hasSel && isSFTPContext {
                add(
                    menu,
                    GotooL10n.text("contextMenu.remoteCreateSymlink", defaultValue: "Create Symlink…"),
                    #selector(actRemoteCreateSymlink),
                    enabled: true
                )
            }
            add(menu, GotooL10n.text("contextMenu.refresh", defaultValue: "Refresh"), #selector(actRefresh), enabled: true, actionID: .refresh)
            if !hasSel {
                menu.addItem(.separator())
                addListingExportItems(to: menu)
            }
            if supportsRemoteSSH {
                menu.addItem(.separator())
                let embeddedMode = AppState.shared.settings.terminalLaunchMode == .embedded
                add(
                    menu,
                    GotooL10n.text("contextMenu.openInTerminal", defaultValue: "Open in Terminal"),
                    #selector(actOpenTerminal),
                    enabled: true,
                    actionID: .openTerminal
                )
                if embeddedMode {
                    add(
                        menu,
                        GotooL10n.text("contextMenu.openInExternalTerminal", defaultValue: "Open in External Terminal"),
                        #selector(actOpenExternalTerminal),
                        enabled: true
                    )
                } else {
                    add(
                        menu,
                        GotooL10n.text("contextMenu.openInEmbeddedTerminal", defaultValue: "Open in Right Terminal"),
                        #selector(actOpenEmbeddedTerminal),
                        enabled: true,
                        actionID: .toggleRightTerminal
                    )
                }
            }
            if !hasSel {
                addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            }
            sanitizeSeparators(in: menu)
            return menu
        }

        if isArchiveContext {
            let archiveURLForContext =
                directory.flatMap(ArchiveLocationURL.parse)?.archiveURL
                ?? entries.first.flatMap { ArchiveLocationURL.parse($0.url)?.archiveURL }
            let isWritableArchive = archiveURLForContext.map(ArchiveBrowseService.isWritableArchive) ?? false
            if hasSel {
                let openTitle =
                    entries.count > 1
                    ? String(
                        format: GotooL10n.text("contextMenu.openMultiple", defaultValue: "Open %lld Items"),
                        Int64(entries.count)
                    )
                    : GotooL10n.text("contextMenu.open", defaultValue: "Open")
                add(menu, openTitle, #selector(actOpen), enabled: true, actionID: .openSelected)
                add(menu, GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look"), #selector(actQuickLook), enabled: true, actionID: .quickLook)
                menu.addItem(.separator())
                add(
                    menu,
                    GotooL10n.text("contextMenu.archiveExtractSelectedHere", defaultValue: "Extract Selected Here"),
                    #selector(actArchiveExtractSelectedHere),
                    enabled: true
                )
                if hasOtherPane {
                    add(
                        menu,
                        GotooL10n.text("contextMenu.archiveExtractToOtherPane", defaultValue: "Extract to Other Pane"),
                        #selector(actArchiveExtractToOtherPane),
                        enabled: true
                    )
                }
                add(
                    menu,
                    GotooL10n.text("contextMenu.archiveExtractToFolder", defaultValue: "Extract to Folder…"),
                    #selector(actArchiveExtractToFolder),
                    enabled: true
                )
                menu.addItem(.separator())
                let copyPathItem = NSMenuItem(
                    title: GotooL10n.text("contextMenu.copyPath", defaultValue: "Copy Path"),
                    action: nil,
                    keyEquivalent: ""
                )
                let copyPathSub = NSMenu()
                copyPathSub.autoenablesItems = false
                add(
                    copyPathSub,
                    GotooL10n.text("contextMenu.archiveCopyInternalPath", defaultValue: "Copy Archive Path"),
                    #selector(actArchiveCopyInternalPath),
                    enabled: true
                )
                add(copyPathSub, GotooL10n.text("contextMenu.copyFilename", defaultValue: "Copy Filename"), #selector(actCopyFilename), enabled: true)
                copyPathItem.submenu = copyPathSub
                menu.addItem(copyPathItem)
                addListingExportItems(to: menu)
                menu.addItem(.separator())
                add(
                    menu,
                    GotooL10n.text("contextMenu.rename", defaultValue: "Rename"),
                    #selector(actRename),
                    enabled: isWritableArchive && entries.count == 1
                )
                add(menu, GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash"), #selector(actTrash), enabled: false, actionID: .moveToTrash)
                add(
                    menu,
                    GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately…"),
                    #selector(actDeleteDirect),
                    enabled: isWritableArchive,
                    actionID: .deleteDirectly
                )
            } else {
                add(
                    menu,
                    GotooL10n.text("contextMenu.newFolder", defaultValue: "New Folder"),
                    #selector(actNewFolder),
                    enabled: isWritableArchive,
                    actionID: .newFolder
                )
                add(menu, GotooL10n.text("contextMenu.paste", defaultValue: "Paste"), #selector(actPaste), enabled: false, actionID: .paste)
                menu.addItem(.separator())
                add(
                    menu,
                    GotooL10n.text("contextMenu.archiveExtractAllHere", defaultValue: "Extract All Here"),
                    #selector(actArchiveExtractSelectedHere),
                    enabled: true
                )
                if hasOtherPane {
                    add(
                        menu,
                        GotooL10n.text("contextMenu.archiveExtractAllToOtherPane", defaultValue: "Extract All to Other Pane"),
                        #selector(actArchiveExtractToOtherPane),
                        enabled: true
                    )
                }
                add(
                    menu,
                    GotooL10n.text("contextMenu.archiveExtractAllToFolder", defaultValue: "Extract All to Folder…"),
                    #selector(actArchiveExtractToFolder),
                    enabled: true
                )
                menu.addItem(.separator())
                addListingExportItems(to: menu)
                menu.addItem(.separator())
                add(menu, GotooL10n.text("contextMenu.refresh", defaultValue: "Refresh"), #selector(actRefresh), enabled: true, actionID: .refresh)
                addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            }
            sanitizeSeparators(in: menu)
            return menu
        }

        if hasSel {
            let effectiveSettings = settings ?? AppState.shared.settings
            let localMaterializedEntries = entries.filter { QuickActionsService.isLocalMaterializedEntry($0) }
            let hasLocalMaterialized = !localMaterializedEntries.isEmpty
            let hasAirDropEligible = !QuickActionsService.airDropEligibleURLs(from: entries).isEmpty

            if hasLocalMaterialized {
                let serviceActions = quickActionsProvider(localMaterializedEntries)
                let pinnedActions = QuickActionsCatalog.resolvePinnedActions(
                    pinnedIDs: effectiveSettings.pinnedQuickActionIDs,
                    for: entries,
                    directory: directory,
                    serviceActions: serviceActions
                )
                if !pinnedActions.isEmpty {
                    let stripMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                    stripMenuItem.identifier = NSUserInterfaceItemIdentifier("quickActionsStrip")
                    let stripView = QuickActionsStripView(actions: pinnedActions, showNumberHintInTooltip: false)
                    stripView.onSelectAction = { [weak self, weak stripMenuItem] selected in
                        stripMenuItem?.menu?.cancelTracking()
                        self?.onAction?(selected.contextAction)
                    }
                    stripMenuItem.view = stripView
                    let controller = QuickActionsMenuStripController(
                        stripMenuItem: stripMenuItem,
                        stripView: stripView
                    )
                    controller.onDidClose = { [weak self, weak controller] in
                        guard let self, let controller else { return }
                        if self.activeStripMenuController === controller {
                            self.activeStripMenuController = nil
                        }
                    }
                    activeStripMenuController = controller
                    menu.delegate = controller
                    menu.addItem(stripMenuItem)
                    menu.addItem(.separator())
                }
            }

            func buildBlock(_ build: (NSMenu) -> Void) -> [NSMenuItem] {
                let staging = NSMenu()
                staging.autoenablesItems = false
                build(staging)
                let collected = staging.items
                staging.removeAllItems()
                return collected
            }

            var blocks: [ContextMenuItemID: [NSMenuItem]] = [:]

            blocks[.open] = buildBlock { target in
                let openTitle =
                    entries.count > 1
                    ? String(
                        format: GotooL10n.text("contextMenu.openMultiple", defaultValue: "Open %lld Items"),
                        Int64(entries.count)
                    )
                    : GotooL10n.text("contextMenu.open", defaultValue: "Open")
                add(target, openTitle, #selector(actOpen), enabled: true, actionID: .openSelected)
                if single && entries[0].isPackage {
                    add(
                        target,
                        GotooL10n.text("contextMenu.showPackageContents", defaultValue: "Show Package Contents"),
                        #selector(actShowPackageContents),
                        enabled: true
                    )
                }
                if single && (entries[0].isSymlink || FileService.isAliasFile(at: entries[0].url)) {
                    add(
                        target,
                        GotooL10n.text("contextMenu.showOriginal", defaultValue: "Show Original"),
                        #selector(actShowOriginal),
                        enabled: true,
                        actionID: .showOriginal
                    )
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
                    add(
                        target,
                        GotooL10n.text("contextMenu.installToApplications", defaultValue: "Auto-Install to Applications"),
                        #selector(actInstallToApplications),
                        enabled: true
                    )
                }
                let hasUninstallableApp = entries.contains { entry in
                    guard !entry.isRemote, !entry.isArchiveMember, entry.url.isFileURL else { return false }
                    return AppUninstallService.isInstalledAppBundle(entry.url)
                }
                if hasUninstallableApp {
                    add(
                        target,
                        GotooL10n.text("contextMenu.uninstallApp", defaultValue: "Uninstall & Clean Leftovers…"),
                        #selector(actUninstallApp),
                        enabled: true
                    )
                }
                if single && entries[0].isDirectory {
                    add(target, GotooL10n.text("contextMenu.openInNewTab", defaultValue: "Open in New Tab"), #selector(actOpenNewTab), enabled: true)
                    add(
                        target,
                        GotooL10n.text("contextMenu.openInNewPaneTab", defaultValue: "Open in New Pane Tab"),
                        #selector(actOpenNewPaneTab),
                        enabled: true
                    )
                }
                if !entries.isEmpty && entries.allSatisfy(FolderAppearanceService.isLocalFolderCandidate) {
                    addFolderAppearanceItems(to: target, entries: entries)
                }
            }

            blocks[.quickLook] = buildBlock { target in
                add(target, GotooL10n.text("contextMenu.quickLook", defaultValue: "Quick Look"), #selector(actQuickLook), enabled: true, actionID: .quickLook)
                if single,
                    let entry = entries.first,
                    !entry.isRemote,
                    !entry.isArchiveMember,
                    !entry.isEffectiveFolder,
                    !entry.isDirectory,
                    !entry.isSymlink,
                    entry.cloudSyncState != .cloudOnly,
                    entry.url.isFileURL
                {
                    add(
                        target,
                        GotooL10n.text("contextMenu.viewAsHex", defaultValue: "View as Hex"),
                        #selector(actViewAsHex),
                        enabled: true
                    )
                }
            }

            let cloudSyncItems = buildBlock { target in
                let hasCloudOnly = entries.contains { !$0.isRemote && $0.cloudSyncState == .cloudOnly }
                let hasMaterialized = entries.contains { !$0.isRemote && $0.cloudSyncState == .materialized }
                if hasCloudOnly {
                    add(target, GotooL10n.text("contextMenu.cloudDownloadNow", defaultValue: "Download Now"), #selector(actCloudDownloadNow), enabled: true)
                }
                if hasMaterialized {
                    add(
                        target,
                        GotooL10n.text("contextMenu.cloudRemoveDownload", defaultValue: "Remove Download"),
                        #selector(actCloudRemoveDownload),
                        enabled: true
                    )
                }
            }

            let canOpenWith = entries.allSatisfy { !$0.isEffectiveFolder }
            if canOpenWith {
                blocks[.openWith] = buildBlock { target in
                    addOpenWithSubmenu(to: target, entries: entries)
                }
            }

            let allLocalRegularFiles = entries.allSatisfy {
                !$0.isRemote && !$0.isArchiveMember && !$0.isEffectiveFolder && $0.url.isFileURL
            }
            if entries.count == 2 && allLocalRegularFiles {
                blocks[.compare] = buildBlock { target in
                    add(
                        target,
                        GotooL10n.text("contextMenu.compare", defaultValue: "Compare"),
                        #selector(actCompareSelectedFiles),
                        enabled: true
                    )
                }
            } else if single && allLocalRegularFiles && hasOtherPane && canCompareWithOtherPane {
                blocks[.compare] = buildBlock { target in
                    add(
                        target,
                        GotooL10n.text("contextMenu.compareWithOtherPane", defaultValue: "Compare with Other Pane"),
                        #selector(actCompareWithOtherPane),
                        enabled: true
                    )
                }
            }

            blocks[.rename] = buildBlock { target in
                add(target, GotooL10n.text("contextMenu.rename", defaultValue: "Rename"), #selector(actRename), enabled: single, key: "\r", mods: [])
                if entries.count > 1 {
                    add(
                        target,
                        GotooL10n.text("contextMenu.batchRename", defaultValue: "Batch Rename…"),
                        #selector(actBatchRename),
                        enabled: BatchRenameService.canBatchRename(entries),
                        actionID: .batchRename
                    )
                }
            }

            blocks[.copy] = buildBlock { target in
                add(target, GotooL10n.text("contextMenu.copy", defaultValue: "Copy"), #selector(actCopy), enabled: true, actionID: .copy)
            }

            blocks[.cut] = buildBlock { target in
                add(target, GotooL10n.text("contextMenu.cut", defaultValue: "Cut"), #selector(actCut), enabled: true, actionID: .cut)
            }

            blocks[.duplicate] = buildBlock { target in
                add(target, GotooL10n.text("contextMenu.duplicate", defaultValue: "Duplicate"), #selector(actDuplicate), enabled: true, actionID: .duplicate)
            }

            blocks[.showInfo] = buildBlock { target in
                add(
                    target,
                    single
                        ? GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info")
                        : String(
                            format: GotooL10n.text("contextMenu.showMultipleInfo", defaultValue: "Get Info (%lld Items)"),
                            Int64(entries.count)
                        ),
                    #selector(actShowInfo),
                    enabled: true,
                    actionID: .showInfo
                )
            }

            blocks[.share] = buildBlock { target in
                add(
                    target,
                    GotooL10n.text("contextMenu.share", defaultValue: "Share…"),
                    #selector(actShare),
                    enabled: hasLocalMaterialized
                )
                add(
                    target,
                    GotooL10n.text("contextMenu.airDrop", defaultValue: "AirDrop…"),
                    #selector(actAirDrop),
                    enabled: hasAirDropEligible,
                    actionID: .airDrop
                )
            }

            if hasLocalMaterialized {
                blocks[.quickActions] = buildBlock { target in
                    addQuickActionsSubmenu(to: target, entries: localMaterializedEntries)
                }
            }

            blocks[.trash] = buildBlock { target in
                let isTrashSelection =
                    (directory.map { FileService.isTrashDirectory($0) } ?? false)
                    || entries.allSatisfy { !$0.isRemote && FileService.isTrashDirectory($0.url.deletingLastPathComponent()) }
                if isTrashSelection {
                    add(target, GotooL10n.text("contextMenu.putBack", defaultValue: "Put Back"), #selector(actPutBack), enabled: true, actionID: .putBack)
                    add(
                        target,
                        GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately…"),
                        #selector(actDeleteDirect),
                        enabled: true,
                        actionID: .deleteDirectly
                    )
                    add(
                        target,
                        GotooL10n.text("contextMenu.emptyTrash", defaultValue: "Empty Trash…"),
                        #selector(actEmptyTrash),
                        enabled: true,
                        actionID: .emptyTrash
                    )
                } else {
                    let trashItem = add(
                        target,
                        GotooL10n.text("contextMenu.moveToTrash", defaultValue: "Move to Trash"),
                        #selector(actTrash),
                        enabled: true,
                        actionID: .moveToTrash
                    )
                    let deleteItem = add(
                        target,
                        GotooL10n.text("contextMenu.deleteImmediately", defaultValue: "Delete Immediately…"),
                        #selector(actDeleteDirect),
                        enabled: true,
                        actionID: .deleteDirectly
                    )
                    configureOptionAlternate(deleteItem, for: trashItem)
                }
            }

            blocks[.developerTools] = buildBlock { target in
                addDeveloperToolsSubmenu(
                    to: target,
                    isDirectoryTarget: single && entries[0].isDirectory,
                    isBackground: false,
                    enabled: true
                )
            }

            blocks[.archive] = buildBlock { target in
                addArchiveSubmenu(to: target, entries: entries, single: single)
            }
            if entries.contains(where: \.isConvertibleMedia) {
                add(
                    menu,
                    GotooL10n.text("contextMenu.convertMedia", defaultValue: "Convert…"),
                    #selector(actConvertImages),
                    enabled: true,
                    actionID: .convertMedia
                )
            }

            blocks[.aiSmart] = buildBlock { target in
                addAISmartSubmenu(to: target, entries: entries, directory: directory, single: single, enabled: true)
            }

            blocks[.moreActions] = buildBlock { target in
                addMoreActionsSubmenu(to: target, entries: entries, single: single, hasOtherPane: hasOtherPane)
            }

            let orderedIDs = QuickActionsCatalog.resolvedContextMenuOrder(savedOrder: effectiveSettings.contextMenuItemOrder)
            let hiddenSet = Set(effectiveSettings.hiddenContextMenuItemIDs)
            var lastSectionGroup: Int?
            var insertedCloudSync = false

            for itemID in orderedIDs {
                guard QuickActionsCatalog.isContextMenuItemVisible(itemID, hiddenIDs: hiddenSet) else {
                    continue
                }
                guard let items = blocks[itemID], !items.isEmpty else { continue }

                if let prevGroup = lastSectionGroup, prevGroup != itemID.defaultSectionGroup {
                    menu.addItem(.separator())
                }
                for (idx, item) in items.enumerated() {
                    if idx == 0 && item.identifier == nil {
                        item.identifier = NSUserInterfaceItemIdentifier(itemID.rawValue)
                    }
                    menu.addItem(item)
                }
                if itemID == .quickLook && !cloudSyncItems.isEmpty && !insertedCloudSync {
                    for cloudItem in cloudSyncItems {
                        menu.addItem(cloudItem)
                    }
                    insertedCloudSync = true
                }
                lastSectionGroup = itemID.defaultSectionGroup
            }

            if !cloudSyncItems.isEmpty && !insertedCloudSync {
                menu.addItem(.separator())
                for cloudItem in cloudSyncItems {
                    menu.addItem(cloudItem)
                }
            }
        } else {
            add(
                menu, GotooL10n.text("contextMenu.newFolder", defaultValue: "New Folder"), #selector(actNewFolder), enabled: directory != nil,
                actionID: .newFolder)
            addNewFileSubmenu(to: menu, enabled: directory != nil)
            add(
                menu, GotooL10n.text("contextMenu.paste", defaultValue: "Paste"), #selector(actPaste), enabled: directory != nil && hasClipboard,
                actionID: .paste)
            if let dir = directory, FileService.isTrashDirectory(dir) {
                add(
                    menu, GotooL10n.text("contextMenu.emptyTrash", defaultValue: "Empty Trash…"), #selector(actEmptyTrash), enabled: true, actionID: .emptyTrash
                )
            }

            menu.addItem(.separator())
            addSortSubmenu(to: menu, directory: directory, pane: pane)
            add(menu, GotooL10n.text("contextMenu.refresh", defaultValue: "Refresh"), #selector(actRefresh), enabled: true, actionID: .refresh)
            add(
                menu,
                GotooL10n.text("contextMenu.cycleLayout", defaultValue: "Cycle Pane Layout"),
                #selector(actToggleDualPane),
                enabled: true,
                actionID: .cycleLayout
            )
            addMultiPaneBlankAreaItems(to: menu, hasOtherPane: hasOtherPane)
            menu.addItem(.separator())
            add(
                menu,
                GotooL10n.text("contextMenu.invertSelection", defaultValue: "Invert Selection"),
                #selector(actInvertSelection),
                enabled: directory != nil,
                actionID: .invertSelection
            )
            add(
                menu,
                GotooL10n.text("contextMenu.matchSelect", defaultValue: "Match & Select…"),
                #selector(actMatchSelect),
                enabled: directory != nil,
                actionID: .matchSelect
            )
            add(
                menu,
                GotooL10n.text("contextMenu.deselectByPattern", defaultValue: "Deselect by Pattern…"),
                #selector(actDeselectByPattern),
                enabled: directory != nil,
                actionID: .deselectByPattern
            )
            menu.addItem(.separator())
            addListingExportItems(to: menu)

            menu.addItem(.separator())
            addDeveloperToolsSubmenu(
                to: menu,
                isDirectoryTarget: true,
                isBackground: true,
                enabled: directory != nil
            )
            addAISmartSubmenu(to: menu, entries: [], directory: directory, single: false, enabled: directory != nil)
            let moreItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions"),
                action: nil,
                keyEquivalent: ""
            )
            let moreSub = NSMenu()
            moreSub.autoenablesItems = false
            add(
                moreSub,
                GotooL10n.text("contextMenu.addBookmark", defaultValue: "Add Current Folder to Bookmarks"),
                #selector(actAddBookmark),
                enabled: directory != nil
            )
            add(
                moreSub,
                GotooL10n.text("contextMenu.folderNote", defaultValue: "Folder Note…"),
                #selector(actEditFolderNote),
                enabled: directory?.isFileURL == true
            )
            moreItem.submenu = moreSub
            menu.addItem(moreItem)
        }
        sanitizeSeparators(in: menu)
        return menu
    }

    private static let openWithCacheTTL: TimeInterval = 15
    private static let maxOpenWithCacheEntries = 64
    private static var openWithCache: [String: (timestamp: TimeInterval, apps: [URL])] = [:]

    private static let appIconCacheTTL: TimeInterval = 300
    private static let maxAppIconCacheEntries = 64
    private static var appIconCache: [String: (timestamp: TimeInterval, image: NSImage)] = [:]

    public static func resetOpenWithCachesForTesting() {
        openWithCache.removeAll()
        appIconCache.removeAll()
    }

    private func cachedAppIcon(forPath path: String) -> NSImage {
        let key = URL(fileURLWithPath: path).standardizedFileURL.path
        let now = ProcessInfo.processInfo.systemUptime
        if let hit = Self.appIconCache[key], (now - hit.timestamp) < Self.appIconCacheTTL {
            return hit.image
        }
        let icon = NSWorkspace.shared.icon(forFile: path)
        let resized = (icon.copy() as? NSImage) ?? icon
        resized.size = NSSize(width: 16, height: 16)
        if Self.appIconCache.count >= Self.maxAppIconCacheEntries {
            Self.appIconCache = Self.appIconCache.filter { (now - $0.value.timestamp) < Self.appIconCacheTTL }
            if Self.appIconCache.count >= Self.maxAppIconCacheEntries,
                let oldestKey = Self.appIconCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key
            {
                Self.appIconCache.removeValue(forKey: oldestKey)
            }
        }
        Self.appIconCache[key] = (now, resized)
        return resized
    }

    private struct PinEditorAppPayload {
        let appURL: URL
        let fileExtension: String
    }

    private func singleSharedExtension(for entries: [FileEntry]) -> String? {
        let files = entries.filter { !$0.isEffectiveFolder }
        guard !files.isEmpty else { return nil }
        var shared: String?
        for entry in files {
            let raw = entry.fileExtension.isEmpty ? (entry.name as NSString).pathExtension : entry.fileExtension
            let normalized = FileTypeEditorRule.normalizeExtension(raw)
            guard !normalized.isEmpty else { return nil }
            if let existing = shared {
                guard existing == normalized else { return nil }
            } else {
                shared = normalized
            }
        }
        return shared
    }

    private func candidateAppsForPinning(recommended: [URL]) -> [URL] {
        var result: [URL] = []
        var seenPaths: Set<String> = []
        for url in recommended.prefix(12) {
            let stdPath = url.standardizedFileURL.path
            if seenPaths.insert(stdPath).inserted {
                result.append(url)
            }
        }
        let installedEditors = QuickLaunchService.detectInstalledEditors(including: AppState.shared.settings.customEditorApp)
        for editor in installedEditors {
            let url = URL(fileURLWithPath: editor.path)
            let stdPath = url.standardizedFileURL.path
            if seenPaths.insert(stdPath).inserted {
                result.append(url)
            }
        }
        return result
    }

    private func addOpenWithSubmenu(to menu: NSMenu, entries: [FileEntry]) {
        let openWithItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.openWith", defaultValue: "Open With"),
            action: nil,
            keyEquivalent: ""
        )
        let sub = NSMenu()
        sub.autoenablesItems = false
        let delegate = LazySubmenuDelegate { [weak self] submenu in
            self?.populateOpenWithSubmenu(submenu, entries: entries)
        }
        sub.delegate = delegate
        activeLazySubmenuDelegates.append(delegate)
        openWithItem.submenu = sub
        menu.addItem(openWithItem)
    }

    private func populateOpenWithSubmenu(_ sub: NSMenu, entries: [FileEntry]) {
        let appURLs = commonApplicationsToOpen(entries)
        if appURLs.isEmpty {
            let none = NSMenuItem(
                title: GotooL10n.text("contextMenu.noRecommendedApps", defaultValue: "No Recommended Apps"),
                action: nil,
                keyEquivalent: ""
            )
            none.isEnabled = false
            sub.addItem(none)
        } else {
            for appURL in appURLs.prefix(12) {
                let name = appURL.deletingPathExtension().lastPathComponent
                let ai = NSMenuItem(title: name, action: #selector(actOpenWithApp(_:)), keyEquivalent: "")
                ai.target = self
                ai.representedObject = appURL
                ai.image = cachedAppIcon(forPath: appURL.path)
                sub.addItem(ai)
            }
        }
        sub.addItem(.separator())
        add(sub, GotooL10n.text("contextMenu.otherAppEllipsis", defaultValue: "Other…"), #selector(actOpenWithOther), enabled: true)

        if let pinExt = singleSharedExtension(for: entries) {
            sub.addItem(.separator())
            let pinTitle = String(
                format: GotooL10n.text(
                    "contextMenu.alwaysOpenExtensionInEditorWith",
                    defaultValue: "Always Open \".%@\" in Editor With"
                ),
                pinExt
            )
            let pinRoot = NSMenuItem(title: pinTitle, action: nil, keyEquivalent: "")
            let pinSub = NSMenu()
            pinSub.autoenablesItems = false
            let pinDelegate = LazySubmenuDelegate { [weak self] submenu in
                self?.populatePinEditorSubmenu(submenu, pinExt: pinExt, recommended: appURLs)
            }
            pinSub.delegate = pinDelegate
            activeLazySubmenuDelegates.append(pinDelegate)
            pinRoot.submenu = pinSub
            sub.addItem(pinRoot)
        }
    }

    private func populatePinEditorSubmenu(_ pinSub: NSMenu, pinExt: String, recommended: [URL]) {
        let currentPinnedPath: String? = {
            let rules = AppState.shared.settings.fileTypeEditorRules
            guard let matched = rules.first(where: { $0.matches(fileExtension: pinExt) }) else { return nil }
            let expanded = (matched.applicationPath as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }()

        let pinCandidates = candidateAppsForPinning(recommended: recommended)
        for appURL in pinCandidates {
            let name = QuickLaunchService.displayNameForApp(at: appURL.path)
            let item = NSMenuItem(title: name, action: #selector(actPinEditorAppForExtension(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = PinEditorAppPayload(appURL: appURL, fileExtension: pinExt)
            item.image = cachedAppIcon(forPath: appURL.path)
            if let currentPinnedPath, appURL.standardizedFileURL.path == currentPinnedPath {
                item.state = .on
            }
            pinSub.addItem(item)
        }
        if !pinCandidates.isEmpty {
            pinSub.addItem(.separator())
        }
        let pinOther = NSMenuItem(
            title: GotooL10n.text("contextMenu.otherAppEllipsis", defaultValue: "Other…"),
            action: #selector(actPinOtherEditorAppForExtension(_:)),
            keyEquivalent: ""
        )
        pinOther.target = self
        pinOther.representedObject = pinExt
        pinSub.addItem(pinOther)
    }

    private func commonApplicationsToOpen(_ entries: [FileEntry]) -> [URL] {
        guard let first = entries.first else { return [] }
        let primary = cachedApplicationsToOpen(first)
        guard entries.count > 1 else { return primary }
        var seenExts: Set<String> = [first.fileExtension.lowercased()]
        var common = Set(primary.map { $0.standardizedFileURL.path })
        for e in entries.dropFirst() {
            let ext = e.fileExtension.lowercased()
            if seenExts.insert(ext).inserted {
                let paths = Set(cachedApplicationsToOpen(e).map { $0.standardizedFileURL.path })
                common.formIntersection(paths)
            }
        }
        return primary.filter { common.contains($0.standardizedFileURL.path) }
    }

    private func cachedApplicationsToOpen(_ entry: FileEntry) -> [URL] {
        let isLocalFile = !entry.isRemote && entry.url.isFileURL
        let rawExt = (entry.fileExtension.isEmpty ? entry.url.pathExtension : entry.fileExtension).lowercased()
        let extKey = rawExt.isEmpty ? "__noext__" : rawExt
        let key = isLocalFile ? "local:\(extKey)" : "remote:\(extKey)"
        let now = ProcessInfo.processInfo.systemUptime
        if let hit = Self.openWithCache[key], (now - hit.timestamp) < Self.openWithCacheTTL {
            return hit.apps
        }
        let apps: [URL]
        if isLocalFile {
            apps = NSWorkspace.shared.urlsForApplications(toOpen: entry.url)
        } else {
            let contentType: UTType = rawExt.isEmpty ? .plainText : (UTType(filenameExtension: rawExt) ?? .plainText)
            var resolved = NSWorkspace.shared.urlsForApplications(toOpen: contentType)
            if resolved.isEmpty && contentType != .plainText {
                resolved = NSWorkspace.shared.urlsForApplications(toOpen: .plainText)
            }
            if resolved.isEmpty {
                resolved = QuickLaunchService.detectInstalledEditors(including: AppState.shared.settings.customEditorApp)
                    .map { URL(fileURLWithPath: $0.path) }
            }
            apps = resolved
        }
        if Self.openWithCache.count >= Self.maxOpenWithCacheEntries {
            Self.openWithCache = Self.openWithCache.filter { (now - $0.value.timestamp) < Self.openWithCacheTTL }
            if Self.openWithCache.count >= Self.maxOpenWithCacheEntries,
                let oldestKey = Self.openWithCache.min(by: { $0.value.timestamp < $1.value.timestamp })?.key
            {
                Self.openWithCache.removeValue(forKey: oldestKey)
            }
        }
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
        let devItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.developerTools", defaultValue: "Developer Tools"),
            action: nil,
            keyEquivalent: ""
        )
        let devSub = NSMenu()
        devSub.autoenablesItems = false
        let embeddedMode = AppState.shared.settings.terminalLaunchMode == .embedded

        if isBackground {
            add(
                devSub,
                GotooL10n.text("contextMenu.openCurrentInTerminal", defaultValue: "Open Current Folder in Terminal"),
                #selector(actOpenTerminal),
                enabled: enabled,
                actionID: .openTerminal
            )
            if embeddedMode {
                add(
                    devSub,
                    GotooL10n.text("contextMenu.openCurrentInExternalTerminal", defaultValue: "Open Current Folder in External Terminal"),
                    #selector(actOpenExternalTerminal),
                    enabled: enabled
                )
            } else {
                add(
                    devSub,
                    GotooL10n.text("contextMenu.openCurrentInEmbeddedTerminal", defaultValue: "Open Current Folder in Right Terminal"),
                    #selector(actOpenEmbeddedTerminal),
                    enabled: enabled,
                    actionID: .toggleRightTerminal
                )
            }
            add(
                devSub,
                GotooL10n.text("contextMenu.openCurrentInEditor", defaultValue: "Open Current Folder in Editor"),
                #selector(actOpenEditor),
                enabled: enabled
            )
        } else if isDirectoryTarget {
            add(
                devSub,
                GotooL10n.text("contextMenu.openInTerminal", defaultValue: "Open in Terminal"),
                #selector(actOpenTerminal),
                enabled: enabled,
                actionID: .openTerminal
            )
            if embeddedMode {
                add(
                    devSub,
                    GotooL10n.text("contextMenu.openInExternalTerminal", defaultValue: "Open in External Terminal"),
                    #selector(actOpenExternalTerminal),
                    enabled: enabled
                )
            } else {
                add(
                    devSub,
                    GotooL10n.text("contextMenu.openInEmbeddedTerminal", defaultValue: "Open in Right Terminal"),
                    #selector(actOpenEmbeddedTerminal),
                    enabled: enabled,
                    actionID: .toggleRightTerminal
                )
            }
            add(devSub, GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor"), #selector(actOpenEditor), enabled: enabled)
        } else {
            add(
                devSub,
                GotooL10n.text("contextMenu.openEnclosingInTerminal", defaultValue: "Open Enclosing Folder in Terminal"),
                #selector(actOpenTerminal),
                enabled: enabled,
                actionID: .openTerminal
            )
            if embeddedMode {
                add(
                    devSub,
                    GotooL10n.text("contextMenu.openEnclosingInExternalTerminal", defaultValue: "Open Enclosing Folder in External Terminal"),
                    #selector(actOpenExternalTerminal),
                    enabled: enabled
                )
            } else {
                add(
                    devSub,
                    GotooL10n.text("contextMenu.openEnclosingInEmbeddedTerminal", defaultValue: "Open Enclosing Folder in Right Terminal"),
                    #selector(actOpenEmbeddedTerminal),
                    enabled: enabled,
                    actionID: .toggleRightTerminal
                )
            }
            add(devSub, GotooL10n.text("contextMenu.openInEditor", defaultValue: "Open in Editor"), #selector(actOpenEditor), enabled: enabled)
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
        let archiveItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.archive", defaultValue: "Archive & Compress"),
            action: nil,
            keyEquivalent: ""
        )
        let archiveSub = NSMenu()
        archiveSub.autoenablesItems = false
        add(archiveSub, GotooL10n.text("contextMenu.compressToZip", defaultValue: "Compress to ZIP"), #selector(actCompress), enabled: true)
        add(archiveSub, GotooL10n.text("contextMenu.compressOptions", defaultValue: "Compression Options…"), #selector(actCompressOpts), enabled: true)
        let canSplit = single && FileSplitCombineService.isSplittableEntry(entries[0])
        let canCombine = FileSplitCombineService.isCombinableSelection(entries)
        if canSplit || canCombine {
            archiveSub.addItem(.separator())
            if canSplit {
                add(
                    archiveSub,
                    GotooL10n.text("contextMenu.splitFile", defaultValue: "Split File…"),
                    #selector(actSplitFile),
                    enabled: true
                )
            }
            if canCombine {
                add(
                    archiveSub,
                    GotooL10n.text("contextMenu.combineFiles", defaultValue: "Combine Files…"),
                    #selector(actCombineFiles),
                    enabled: true
                )
            }
        }
        let showSingleArchiveItems = single && entries[0].isArchive
        let hasLocalArchive = entries.contains { $0.isArchive && !$0.isRemote && $0.url.isFileURL }
        if showSingleArchiveItems || hasLocalArchive {
            archiveSub.addItem(.separator())
            if showSingleArchiveItems {
                add(
                    archiveSub,
                    GotooL10n.text("contextMenu.browseArchive", defaultValue: "Browse Archive Contents…"),
                    #selector(actBrowseArchive),
                    enabled: !entries[0].isRemote && ArchiveBrowseService.isSupportedArchive(entries[0].url)
                )
                add(
                    archiveSub,
                    GotooL10n.text("contextMenu.openArchiveWithSystem", defaultValue: "Open with System Archive Utility"),
                    #selector(actOpenArchiveWithSystem),
                    enabled: !entries[0].isRemote
                )
            }
            if hasLocalArchive {
                add(archiveSub, GotooL10n.text("contextMenu.extractHere", defaultValue: "Extract Here"), #selector(actExtract), enabled: true)
                add(
                    archiveSub,
                    GotooL10n.text("contextMenu.archiveExtractToFolder", defaultValue: "Extract to Folder…"),
                    #selector(actExtractToFolder),
                    enabled: true
                )
                add(
                    archiveSub,
                    GotooL10n.text("contextMenu.testArchiveIntegrity", defaultValue: "Test Archive Integrity"),
                    #selector(actTestArchiveIntegrity),
                    enabled: true
                )
            }
        }
        archiveItem.submenu = archiveSub
        menu.addItem(archiveItem)
    }

    private func addAISmartSubmenu(to menu: NSMenu, entries: [FileEntry], directory: URL?, single: Bool, enabled: Bool) {
        let aiItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.aiSmart", defaultValue: "AI Intelligence"),
            action: nil,
            keyEquivalent: ""
        )
        let aiSub = NSMenu()
        aiSub.autoenablesItems = false
        if entries.isEmpty {
            add(
                aiSub,
                GotooL10n.text("contextMenu.aiOrganizeCurrent", defaultValue: "AI Organize Current Folder…"),
                #selector(actAIOrganize),
                enabled: enabled,
                actionID: .aiOrganize
            )
            add(
                aiSub,
                GotooL10n.text("contextMenu.tidyDownloads", defaultValue: "Tidy Downloads…"),
                #selector(actTidyDownloads),
                enabled: enabled,
                actionID: .tidyDownloads
            )
            add(
                aiSub,
                GotooL10n.text("contextMenu.aiDedupeStudio", defaultValue: "Visual & Byte Dedupe Studio…"),
                #selector(actAIDedupe),
                enabled: enabled,
                actionID: .aiDedupe
            )
            add(
                aiSub,
                GotooL10n.text("contextMenu.aiIndexCurrentFolder", defaultValue: "Update Semantic Index for Current Folder"),
                #selector(actAIIndexFolder),
                enabled: enabled
            )
        } else {
            add(
                aiSub,
                GotooL10n.text("contextMenu.aiOrganizeSelectionOrCurrent", defaultValue: "Organize Selection or Current Folder…"),
                #selector(actAIOrganize),
                enabled: true,
                actionID: .aiOrganize
            )
            if single && entries[0].isImage {
                add(
                    aiSub,
                    GotooL10n.text("contextMenu.aiFindSimilarImages", defaultValue: "Find Visually Similar Images"),
                    #selector(actAIFindSimilar),
                    enabled: true
                )
            } else {
                add(
                    aiSub,
                    GotooL10n.text("contextMenu.aiFindRelatedFiles", defaultValue: "Find Semantically Related Files"),
                    #selector(actAIFindSimilar),
                    enabled: single
                )
            }
            add(
                aiSub,
                GotooL10n.text("contextMenu.aiDedupeStudio", defaultValue: "Visual & Byte Dedupe Studio…"),
                #selector(actAIDedupe),
                enabled: true,
                actionID: .aiDedupe
            )
            add(
                aiSub,
                GotooL10n.text("contextMenu.aiSemanticRename", defaultValue: "AI Semantic Batch Rename…"),
                #selector(actAISemanticRename),
                enabled: true
            )
            add(
                aiSub,
                GotooL10n.text("contextMenu.aiIndexLocal", defaultValue: "Update Local Semantic Index Now"),
                #selector(actAIIndexFolder),
                enabled: true
            )
        }

        let targetFolderURL: URL? = {
            if single, let first = entries.first, first.isDirectory, !first.isRemote, !first.isArchiveMember, first.url.isFileURL {
                return first.url.standardizedFileURL
            }
            if entries.isEmpty || !entries.contains(where: { $0.isRemote || $0.isArchiveMember }),
                let directory, directory.isFileURL, !ArchiveLocationURL.isArchiveURL(directory)
            {
                return directory.standardizedFileURL
            }
            return nil
        }()
        if let targetFolderURL {
            aiSub.addItem(.separator())
            let permItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.aiPathPermission", defaultValue: "Path AI Permission"),
                action: nil,
                keyEquivalent: ""
            )
            let permSub = NSMenu()
            permSub.autoenablesItems = false
            let aiSettings = AppState.shared.settings.ai
            let explicitRule = aiSettings.explicitPathPermissionRule(forPath: targetFolderURL.path)
            let effectiveDetails = AIPathPermissionFormatter.resolve(for: targetFolderURL, settings: aiSettings)
            let fallbackDetails = AIPathPermissionFormatter.fallback(for: targetFolderURL, settings: aiSettings)

            let summaryItem = NSMenuItem(
                title: AIPathPermissionFormatter.effectiveMenuHeaderTitle(for: effectiveDetails),
                action: nil,
                keyEquivalent: ""
            )
            summaryItem.isEnabled = false
            permSub.addItem(summaryItem)
            permSub.addItem(.separator())

            let allowCloudItem = add(
                permSub,
                AIPathPermissionFormatter.policyTitle(for: .allowCloud),
                #selector(actSetAIPathAllowCloud(_:)),
                enabled: enabled
            )
            allowCloudItem.representedObject = targetFolderURL
            allowCloudItem.state = (explicitRule?.permission == .allowCloud) ? .on : .off

            let localOnlyItem = add(
                permSub,
                AIPathPermissionFormatter.policyTitle(for: .localOnly),
                #selector(actSetAIPathLocalOnly(_:)),
                enabled: enabled
            )
            localOnlyItem.representedObject = targetFolderURL
            localOnlyItem.state = (explicitRule?.permission == .localOnly) ? .on : .off

            let fallbackItem = add(
                permSub,
                AIPathPermissionFormatter.fallbackMenuItemTitle(for: fallbackDetails),
                #selector(actClearAIPathPermission(_:)),
                enabled: enabled
            )
            fallbackItem.representedObject = targetFolderURL
            fallbackItem.state = (explicitRule == nil) ? .on : .off

            permSub.addItem(.separator())
            add(
                permSub,
                GotooL10n.text("contextMenu.aiPathPermission.manage", defaultValue: "Manage All Path AI Rules…"),
                #selector(actOpenAIPathPermissionPrefs),
                enabled: true
            )
            permItem.submenu = permSub
            aiSub.addItem(permItem)
        }

        aiItem.submenu = aiSub
        menu.addItem(aiItem)
    }

    private func addMoreActionsSubmenu(to menu: NSMenu, entries: [FileEntry], single: Bool, hasOtherPane: Bool) {
        let moreItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.moreActions", defaultValue: "More Actions"),
            action: nil,
            keyEquivalent: ""
        )
        let moreSub = NSMenu()
        moreSub.autoenablesItems = false

        add(moreSub, GotooL10n.text("contextMenu.copyTo", defaultValue: "Copy To…"), #selector(actCopyTo), enabled: true)
        add(moreSub, GotooL10n.text("contextMenu.moveTo", defaultValue: "Move To…"), #selector(actMoveTo), enabled: true)
        if hasOtherPane {
            add(
                moreSub,
                GotooL10n.text("contextMenu.copyToOtherPane", defaultValue: "Copy to Other Pane"),
                #selector(actCopyOtherPane),
                enabled: true,
                actionID: .copyToOtherPane
            )
            add(
                moreSub,
                GotooL10n.text("contextMenu.moveToOtherPane", defaultValue: "Move to Other Pane"),
                #selector(actMoveOtherPane),
                enabled: true,
                actionID: .moveToOtherPane
            )
        }
        add(
            moreSub,
            GotooL10n.text("contextMenu.newFolderWithSelection", defaultValue: "New Folder with Selection"),
            #selector(actNewFolderWithSel),
            enabled: true,
            actionID: .newFolderWithSelection
        )
        add(moreSub, GotooL10n.text("contextMenu.addToStash", defaultValue: "Add to File Stash"), #selector(actAddToStash), enabled: true)

        moreSub.addItem(.separator())
        let tagItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.tags", defaultValue: "Tags"),
            action: nil,
            keyEquivalent: ""
        )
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
                let colorIndex = localEntries.compactMap { $0.tagColorIndex(for: customName) }.first
                ti.image = tintedCircle(color: FileService.finderTagColor(for: customName, colorIndex: colorIndex))
                switch FileService.tagState(for: customName, in: localEntries) {
                case .on: ti.state = .on
                case .mixed: ti.state = .mixed
                case .off: ti.state = .off
                }
                tagSub.addItem(ti)
            }
        }
        tagSub.addItem(.separator())
        let editTagsItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.tagsEllipsis", defaultValue: "Tags…"),
            action: #selector(actEditTags),
            keyEquivalent: ""
        )
        editTagsItem.target = self
        editTagsItem.isEnabled = hasLocalEntries
        tagSub.addItem(editTagsItem)

        let clearTag = NSMenuItem(
            title: GotooL10n.text("contextMenu.clearTags", defaultValue: "Clear Tags"),
            action: #selector(actClearTag),
            keyEquivalent: ""
        )
        clearTag.target = self
        clearTag.isEnabled = hasLocalEntries && localEntries.contains { !$0.tagNames.isEmpty }
        tagSub.addItem(clearTag)
        tagItem.submenu = tagSub
        moreSub.addItem(tagItem)

        let linkMenuItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.linksAndAttributes", defaultValue: "Links & Attributes"),
            action: nil,
            keyEquivalent: ""
        )
        let linkMenu = NSMenu()
        linkMenu.autoenablesItems = false
        let hasRegularLocalFile = localEntries.contains { !$0.isDirectory }
        add(linkMenu, GotooL10n.text("contextMenu.makeAlias", defaultValue: "Make Alias"), #selector(actMakeAlias), enabled: hasLocalEntries)
        add(
            linkMenu,
            GotooL10n.text("contextMenu.makeSymlinkEllipsis", defaultValue: "Make Symlink…"),
            #selector(actMakeSymlink),
            enabled: hasLocalEntries,
            actionID: .makeSymlink
        )
        add(
            linkMenu,
            GotooL10n.text("contextMenu.makeHardlinkEllipsis", defaultValue: "Make Hardlink…"),
            #selector(actMakeHardlink),
            enabled: hasRegularLocalFile,
            actionID: .makeHardlink
        )
        if single, let first = entries.first, !first.isRemote, !first.isArchiveMember, first.url.isFileURL, first.isSymlink {
            let retargetTitle =
                first.isBrokenSymlink
                ? GotooL10n.text("contextMenu.repairBrokenSymlink", defaultValue: "Repair Broken Symlink…")
                : GotooL10n.text("contextMenu.editSymlinkTarget", defaultValue: "Edit Symlink Target…")
            add(
                linkMenu,
                retargetTitle,
                #selector(actEditSymlinkTarget),
                enabled: true,
                actionID: .editSymlinkTarget
            )
        }
        linkMenu.addItem(.separator())
        add(
            linkMenu,
            GotooL10n.text("contextMenu.toggleExecutable", defaultValue: "Toggle Executable Permission (chmod +x/-x)"),
            #selector(actToggleExec),
            enabled: single && !entries[0].isDirectory
        )
        add(linkMenu, GotooL10n.text("contextMenu.touchDate", defaultValue: "Touch Modified Date to Now"), #selector(actTouchDate), enabled: true)
        if entries.filter(\.isDirectory).count >= 2 {
            linkMenu.addItem(.separator())
            add(linkMenu, GotooL10n.text("contextMenu.mergeFolders", defaultValue: "Merge Selected Folders…"), #selector(actMergeFolders), enabled: true)
        }
        if entries.contains(where: { $0.isDirectory && !$0.isPackage && !$0.isRemote && $0.url.isFileURL }) {
            add(
                linkMenu,
                GotooL10n.text("contextMenu.flatViewSelectedFolders", defaultValue: "Flat View for Selected Folders"),
                #selector(actFlatViewSelectedFolders),
                enabled: true,
                actionID: .toggleFlatViewSelected
            )
        }
        if entries.contains(where: \.isDirectory) {
            add(linkMenu, GotooL10n.text("contextMenu.flattenFolders", defaultValue: "Flatten Folders"), #selector(actFlattenFolders), enabled: true)
        }
        linkMenuItem.submenu = linkMenu
        moreSub.addItem(linkMenuItem)

        if entries.contains(where: { $0.isImage && !$0.isRemote }) {
            let imgItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.imageProcessing", defaultValue: "Image Processing"),
                action: nil,
                keyEquivalent: ""
            )
            let imgSub = NSMenu()
            imgSub.autoenablesItems = false
            add(
                imgSub,
                GotooL10n.text("contextMenu.convertMedia", defaultValue: "Convert…"),
                #selector(actConvertImages),
                enabled: true,
                actionID: .convertMedia
            )
            imgSub.addItem(.separator())
            for tr in ImageTransform.allCases {
                let ti = NSMenuItem(title: tr.localizedTitle, action: #selector(actImageTransform(_:)), keyEquivalent: "")
                ti.target = self
                ti.representedObject = tr.rawValue
                imgSub.addItem(ti)
            }
            imgItem.submenu = imgSub
            moreSub.addItem(imgItem)
        }

        let copyPathItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.copyPath", defaultValue: "Copy Path"),
            action: nil,
            keyEquivalent: ""
        )
        let copyPathSub = NSMenu()
        copyPathSub.autoenablesItems = false
        add(copyPathSub, GotooL10n.text("contextMenu.copyPathPosix", defaultValue: "Copy Full Path"), #selector(actCopyPosix), enabled: true)
        add(copyPathSub, GotooL10n.text("contextMenu.copyPathShell", defaultValue: "Copy Shell-Escaped Path"), #selector(actCopyShell), enabled: true)
        add(copyPathSub, GotooL10n.text("contextMenu.copyFilename", defaultValue: "Copy Filename"), #selector(actCopyFilename), enabled: true)
        add(copyPathSub, GotooL10n.text("contextMenu.copyFileURL", defaultValue: "Copy File URL"), #selector(actCopyURL), enabled: true)
        copyPathItem.submenu = copyPathSub
        moreSub.addItem(copyPathItem)
        addListingExportItems(to: moreSub)

        add(
            moreSub,
            GotooL10n.text("contextMenu.calcHash", defaultValue: "Calculate Hash (MD5 / SHA / CRC32)…"),
            #selector(actCalcHash),
            enabled: entries.contains(where: \.isHashableItem),
            actionID: .calcHash
        )

        moreSub.addItem(.separator())
        add(moreSub, GotooL10n.text("contextMenu.revealInFinder", defaultValue: "Reveal in Finder"), #selector(actReveal), enabled: true)

        moreItem.submenu = moreSub
        menu.addItem(moreItem)
    }

    public func buildQuickActionsMenu(for entries: [FileEntry], triggerRefresh: Bool = true) -> NSMenu {
        if triggerRefresh {
            QuickActionsService.shared.refreshExternalActionsAsync()
        }
        let sub = NSMenu(
            title: GotooL10n.text("contextMenu.quickActions", defaultValue: "Quick Actions")
        )
        sub.autoenablesItems = false

        let localEntries = entries.filter { QuickActionsService.isLocalMaterializedEntry($0) }
        guard !localEntries.isEmpty else {
            let emptyItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.quickActionsNone", defaultValue: "No Quick Actions Available"),
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            sub.addItem(emptyItem)
            return sub
        }

        let actions = quickActionsProvider(localEntries)
        let builtIns = actions.filter { $0.category == .builtIn }
        let automators = actions.filter { $0.category == .automator }
        let shortcuts = actions.filter { $0.category == .shortcut }

        func appendSection(_ items: [QuickActionDescriptor]) {
            guard !items.isEmpty else { return }
            if !sub.items.isEmpty {
                sub.addItem(.separator())
            }
            for descriptor in items {
                let item = NSMenuItem(title: descriptor.title, action: #selector(actQuickAction(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = descriptor
                if let img = NSImage(systemSymbolName: descriptor.symbolName, accessibilityDescription: descriptor.title) {
                    img.size = NSSize(width: 14, height: 14)
                    item.image = img
                }
                sub.addItem(item)
            }
        }

        appendSection(builtIns)
        appendSection(automators)
        appendSection(shortcuts)

        if sub.items.isEmpty {
            let emptyItem = NSMenuItem(
                title: GotooL10n.text("contextMenu.quickActionsNone", defaultValue: "No Quick Actions Available"),
                action: nil,
                keyEquivalent: ""
            )
            emptyItem.isEnabled = false
            sub.addItem(emptyItem)
        }

        return sub
    }

    private func addQuickActionsSubmenu(to menu: NSMenu, entries: [FileEntry]) {
        let qaItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.quickActions", defaultValue: "Quick Actions"),
            action: nil,
            keyEquivalent: ""
        )
        qaItem.submenu = buildQuickActionsMenu(for: entries, triggerRefresh: true)
        menu.addItem(qaItem)
    }

    private func addSortSubmenu(to menu: NSMenu, directory: URL?, pane: PaneState?) {
        let activePane = pane ?? AppState.activeWindowState.activePane
        let settings = AppState.shared.settings
        let currentSort = activePane?.sortKey ?? settings.defaultSortKey
        let currentAsc = activePane?.sortAscending ?? settings.defaultSortAscending
        let currentGroup = activePane?.groupBy ?? settings.defaultGroupBy

        let sortItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.sortBy", defaultValue: "Sort By"),
            action: nil,
            keyEquivalent: ""
        )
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

        let reverseDirItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.reverseSortDirection", defaultValue: "Reverse Sort Direction"),
            action: #selector(actSortReverseDirection),
            keyEquivalent: ""
        )
        reverseDirItem.target = self
        reverseDirItem.applyShortcut(.toggleSortDirection)
        sortSub.addItem(reverseDirItem)

        sortSub.addItem(.separator())
        let groupParent = NSMenuItem(
            title: GotooL10n.text("contextMenu.groupBy", defaultValue: "Group By"),
            action: nil,
            keyEquivalent: ""
        )
        let groupSub = NSMenu()
        groupSub.autoenablesItems = false
        for g in GroupByKey.allCases {
            let gi = NSMenuItem(title: g.localizedTitle, action: #selector(actGroupBy(_:)), keyEquivalent: "")
            gi.target = self
            gi.representedObject = g.rawValue
            gi.image = NSImage(systemSymbolName: g.symbolName, accessibilityDescription: g.localizedTitle)
            switch g {
            case .none: gi.applyShortcut(.groupByNone)
            case .kind: gi.applyShortcut(.groupByKind)
            case .dateAdded: gi.applyShortcut(.groupByDateAdded)
            default: break
            }
            if g == currentGroup { gi.state = .on }
            groupSub.addItem(gi)
        }
        groupParent.submenu = groupSub
        sortSub.addItem(groupParent)

        let placeParent = NSMenuItem(
            title: GotooL10n.text("contextMenu.folderPlacement", defaultValue: "Folder Placement"),
            action: nil,
            keyEquivalent: ""
        )
        let placeSub = NSMenu()
        placeSub.autoenablesItems = false
        for fp in FolderPlacement.allCases {
            let fi = NSMenuItem(title: fp.localizedTitle, action: #selector(actFolderPlacement(_:)), keyEquivalent: "")
            fi.target = self
            fi.representedObject = fp.rawValue
            if fp == settings.folderPlacement { fi.state = .on }
            placeSub.addItem(fi)
        }
        placeParent.submenu = placeSub
        sortSub.addItem(placeParent)

        sortSub.addItem(.separator())
        let moreSortItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.moreSortOptions", defaultValue: "More Sort Options"),
            action: nil,
            keyEquivalent: ""
        )
        let moreSortSub = NSMenu()
        moreSortSub.autoenablesItems = false
        for key in SortKey.allCases where !primarySortKeys.contains(key) {
            let si = makeSortKeyMenuItem(key: key, currentSort: currentSort, shortcut: nil)
            moreSortSub.addItem(si)
        }
        moreSortSub.addItem(.separator())

        let rememberItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.rememberFolderSort", defaultValue: "Remember Sort per Folder"),
            action: #selector(actToggleRememberFolderSort),
            keyEquivalent: ""
        )
        rememberItem.target = self
        rememberItem.state = settings.rememberFolderSort ? .on : .off
        moreSortSub.addItem(rememberItem)

        let saveDefItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.saveSortAsDefault", defaultValue: "Set Current Sort as Global Default"),
            action: #selector(actSaveSortAsDefault),
            keyEquivalent: ""
        )
        saveDefItem.target = self
        moreSortSub.addItem(saveDefItem)

        let resetItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.resetFolderSort", defaultValue: "Reset Folder to Default Sort"),
            action: #selector(actResetFolderSort),
            keyEquivalent: ""
        )
        resetItem.target = self
        resetItem.isEnabled = directory.map { settings.hasCustomSortPreference(for: $0) } ?? false
        moreSortSub.addItem(resetItem)

        moreSortItem.submenu = moreSortSub
        sortSub.addItem(moreSortItem)

        sortSub.addItem(.separator())
        add(
            sortSub,
            GotooL10n.text("contextMenu.showViewOptions", defaultValue: "Show View Options"),
            #selector(actShowViewOptions),
            enabled: directory != nil,
            actionID: .showViewOptions
        )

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
        si.image = NSImage(systemSymbolName: key.symbolName, accessibilityDescription: key.localizedTitle)
        if let shortcut { si.applyShortcut(shortcut) }
        if key == currentSort { si.state = .on }
        return si
    }

    private func addNewFileSubmenu(to menu: NSMenu, enabled: Bool) {
        let templates = AppState.shared.settings.newFileTemplates.filter(\.isEnabled)
        let rootItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.newFile", defaultValue: "New File"),
            action: nil,
            keyEquivalent: ""
        )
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
        add(
            sub,
            GotooL10n.text("contextMenu.customBlankFile", defaultValue: "Custom Blank File…"),
            #selector(actNewFile),
            enabled: enabled,
            actionID: .newFile
        )
        rootItem.submenu = sub
        menu.addItem(rootItem)
    }

    private func addQuickLaunchSubmenu(to menu: NSMenu) {
        let items = AppState.shared.settings.quickLaunchItems.filter(\.isEnabled)
        guard !items.isEmpty else { return }
        let rootItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.quickLaunch", defaultValue: "Quick Launch"),
            action: nil,
            keyEquivalent: ""
        )
        let sub = NSMenu()
        sub.autoenablesItems = false
        for item in items {
            let mi = NSMenuItem(title: "\(item.name) (\(item.kind.localizedTitle))", action: #selector(actRunQuickLaunch(_:)), keyEquivalent: "")
            if let shortcut = item.shortcut, !shortcut.keyEquivalent.isEmpty {
                mi.keyEquivalent = shortcut.menuKeyEquivalent
                mi.keyEquivalentModifierMask = shortcut.modifierFlags
            }
            mi.target = self
            mi.representedObject = item.id.uuidString
            sub.addItem(mi)
        }
        rootItem.submenu = sub
        menu.addItem(rootItem)
    }

    @objc private func actOpen() { onAction?(.open) }
    @objc private func actOpenNewTab() { onAction?(.openInNewTab) }
    @objc private func actOpenNewPaneTab() { onAction?(.openInNewPaneTab) }
    @objc private func actShowPackageContents() { onAction?(.showPackageContents) }
    @objc private func actShowOriginal() { onAction?(.showOriginal) }
    @objc private func actInstallToApplications() { onAction?(.installToApplications) }
    @objc private func actUninstallApp() { onAction?(.uninstallApp) }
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
    @objc private func actViewAsHex() { onAction?(.viewAsHex) }
    @objc private func actOpenWithApp(_ sender: NSMenuItem) {
        if let appURL = sender.representedObject as? URL {
            onAction?(.openWithApp(appURL))
            return
        }
        if let urls = sender.representedObject as? [URL], let appURL = urls.last {
            onAction?(.openWithApp(appURL))
        }
    }
    @objc private func actPinEditorAppForExtension(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? PinEditorAppPayload else { return }
        onAction?(.pinEditorAppForExtension(appURL: payload.appURL, fileExtension: payload.fileExtension))
    }
    @objc private func actPinOtherEditorAppForExtension(_ sender: NSMenuItem) {
        guard let fileExtension = sender.representedObject as? String, !fileExtension.isEmpty else { return }
        onAction?(.pinOtherEditorAppForExtension(fileExtension: fileExtension))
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
    @objc private func actEditSymlinkTarget() { onAction?(.editSymlinkTarget) }
    @objc private func actToggleExec() { onAction?(.toggleExecutable) }
    @objc private func actTouchDate() { onAction?(.touchDate) }
    @objc private func actMergeFolders() { onAction?(.mergeFolders) }
    @objc private func actFlattenFolders() { onAction?(.flattenFolders) }
    @objc private func actFlatViewSelectedFolders() { onAction?(.flatViewSelectedFolders) }
    @objc private func actSetTag(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String { onAction?(.setTag(name)) }
    }
    @objc private func actEditTags() { onAction?(.editTags) }
    @objc private func actClearTag() { onAction?(.setTag(nil)) }
    @objc private func actChooseFolderSymbol() { onAction?(.chooseFolderSymbol) }
    @objc private func actResetFolderAppearance() { onAction?(.resetFolderAppearance) }
    @objc private func actSetFolderColor(_ sender: NSMenuItem) {
        let hex = sender.representedObject as? String
        onAction?(.setFolderColor(hex))
    }

    private func makeFolderColorSwatchImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 12, height: 12)
        let img = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    private func makeFolderColorSubmenuItem(commonColorHex: String?) -> NSMenuItem {
        let title = GotooL10n.text("contextMenu.folderColor", defaultValue: "Folder Color")
        let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        for opt in LocationColorPalette.options {
            let item = NSMenuItem(title: opt.name, action: #selector(actSetFolderColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = opt.hex
            if let color = LocationColorPalette.nsColor(fromHex: opt.hex) {
                item.image = makeFolderColorSwatchImage(color: color)
            }
            if commonColorHex?.caseInsensitiveCompare(opt.hex) == .orderedSame {
                item.state = .on
            }
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let defaultItem = NSMenuItem(
            title: GotooL10n.text("folderPicker.color.default", defaultValue: "Default"),
            action: #selector(actSetFolderColor(_:)),
            keyEquivalent: ""
        )
        defaultItem.target = self
        defaultItem.representedObject = nil
        if commonColorHex == nil {
            defaultItem.state = .on
        }
        sub.addItem(defaultItem)
        root.submenu = sub
        return root
    }

    private func addFolderAppearanceItems(to menu: NSMenu, entries: [FileEntry]) {
        let overrides = entries.map { FolderAppearanceService.readOverride(for: $0.url) }
        let hasAnyOverride = overrides.contains { $0 != nil }
        let firstHex = overrides.first??.colorHex
        let commonColorHex: String? =
            if let firstHex,
                overrides.allSatisfy({ ($0?.colorHex)?.caseInsensitiveCompare(firstHex) == .orderedSame })
            {
                firstHex
            } else {
                nil
            }

        menu.addItem(.separator())
        add(
            menu,
            GotooL10n.text("contextMenu.chooseFolderSymbol", defaultValue: "Choose Symbol…"),
            #selector(actChooseFolderSymbol),
            enabled: true
        )

        let colorRowItem = NSMenuItem()
        let colorRowView = FolderColorMenuRowView(
            frame: NSRect(x: 0, y: 0, width: 268, height: 48),
            selectedHex: commonColorHex
        )
        colorRowView.onSelectHex = { [weak self, weak menu] hex in
            menu?.cancelTracking()
            self?.onAction?(.setFolderColor(hex))
        }
        colorRowItem.view = colorRowView
        menu.addItem(colorRowItem)
        menu.addItem(makeFolderColorSubmenuItem(commonColorHex: commonColorHex))

        if hasAnyOverride {
            add(
                menu,
                GotooL10n.text("contextMenu.resetFolderAppearance", defaultValue: "Back to Automatic Symbol"),
                #selector(actResetFolderAppearance),
                enabled: true
            )
        }
        menu.addItem(.separator())
    }
    @objc private func actCompress() { onAction?(.compress) }
    @objc private func actCompressOpts() { onAction?(.compressWithOptions) }
    @objc private func actSplitFile() { onAction?(.splitFile) }
    @objc private func actCombineFiles() { onAction?(.combineFiles) }
    @objc private func actBrowseArchive() { onAction?(.browseArchive) }
    @objc private func actOpenArchiveWithSystem() { onAction?(.openArchiveWithSystem) }
    @objc private func actExtract() { onAction?(.extract) }
    @objc private func actExtractToFolder() { onAction?(.extractToFolder) }
    @objc private func actTestArchiveIntegrity() { onAction?(.testArchiveIntegrity) }
    @objc private func actArchiveExtractSelectedHere() { onAction?(.archiveExtractSelectedHere) }
    @objc private func actArchiveExtractToOtherPane() { onAction?(.archiveExtractToOtherPane) }
    @objc private func actArchiveExtractToFolder() { onAction?(.archiveExtractToFolder) }
    @objc private func actArchiveCopyInternalPath() { onAction?(.archiveCopyInternalPath) }
    @objc private func actInvertSelection() { onAction?(.invertSelection) }
    @objc private func actMatchSelect() { onAction?(.matchSelect) }
    @objc private func actDeselectByPattern() { onAction?(.deselectByPattern) }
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
    @objc private func actRemoteChangePermissions() { onAction?(.remoteChangePermissions) }
    @objc private func actRemoteCreateSymlink() { onAction?(.remoteCreateSymlink) }
    @objc private func actRemoteCompressTarGz() { onAction?(.remoteCompress(.tarGz)) }
    @objc private func actRemoteCompressZip() { onAction?(.remoteCompress(.zip)) }
    @objc private func actRemoteExtract() { onAction?(.remoteExtract) }
    @objc private func actCloudDownloadNow() { onAction?(.cloudDownloadNow) }
    @objc private func actCloudRemoveDownload() { onAction?(.cloudRemoveDownload) }
    @objc private func actCloudUpload() { onAction?(.cloudUpload) }
    @objc private func actCloudNewFolder() { onAction?(.cloudNewFolder) }
    @objc private func actCloudRename() { onAction?(.cloudRename) }
    @objc private func actCloudDuplicate() { onAction?(.cloudDuplicate) }
    @objc private func actCloudTrash() { onAction?(.cloudTrash) }
    @objc private func actCloudDelete() { onAction?(.cloudDelete) }
    @objc private func actCalcHash() { onAction?(.calculateHash) }
    @objc private func actCompareSelectedFiles() { onAction?(.compareSelectedFiles) }
    @objc private func actCompareWithOtherPane() { onAction?(.compareWithOtherPane) }
    @objc private func actCopyPosix() { onAction?(.copyPath(.posix)) }
    @objc private func actCopyShell() { onAction?(.copyPath(.shellEscaped)) }
    @objc private func actCopyFilename() { onAction?(.copyPath(.filename)) }
    @objc private func actCopyURL() { onAction?(.copyPath(.fileURL)) }
    @objc private func actCopyListingTSV() { onAction?(.copyListing(.tsv)) }
    @objc private func actCopyListingCSV() { onAction?(.copyListing(.csv)) }
    @objc private func actCopyListingMarkdown() { onAction?(.copyListing(.markdown)) }
    @objc private func actCopyListingPlainText() { onAction?(.copyListing(.plainText)) }
    @objc private func actExportListing() { onAction?(.exportListing) }

    private func addListingExportItems(to menu: NSMenu) {
        let copyDetailsItem = NSMenuItem(
            title: GotooL10n.text("contextMenu.copyDetails", defaultValue: "Copy Details"),
            action: nil,
            keyEquivalent: ""
        )
        let copyDetailsSub = NSMenu()
        copyDetailsSub.autoenablesItems = false
        add(copyDetailsSub, DirectoryListingFormat.tsv.localizedTitle, #selector(actCopyListingTSV), enabled: true)
        add(copyDetailsSub, DirectoryListingFormat.csv.localizedTitle, #selector(actCopyListingCSV), enabled: true)
        add(copyDetailsSub, DirectoryListingFormat.markdown.localizedTitle, #selector(actCopyListingMarkdown), enabled: true)
        add(copyDetailsSub, DirectoryListingFormat.plainText.localizedTitle, #selector(actCopyListingPlainText), enabled: true)
        copyDetailsItem.submenu = copyDetailsSub
        menu.addItem(copyDetailsItem)
        add(
            menu,
            GotooL10n.text("contextMenu.exportListing", defaultValue: "Export Listing…"),
            #selector(actExportListing),
            enabled: true
        )
    }
    @objc private func actCopyWebURL() { onAction?(.copyWebURL) }
    @objc private func actOpenWebURL() { onAction?(.openWebURL) }
    @objc private func actOpenEnclosingFolder() { onAction?(.openEnclosingFolder) }
    @objc private func actReveal() { onAction?(.revealInFinder) }
    @objc private func actShare() { onAction?(.share) }
    @objc private func actAirDrop() { onAction?(.airDrop) }
    @objc private func actQuickAction(_ sender: NSMenuItem) {
        if let descriptor = sender.representedObject as? QuickActionDescriptor {
            onAction?(.quickAction(descriptor))
        }
    }
    @objc private func actShowInfo() { onAction?(.showInfo) }
    @objc private func actPutBack() { onAction?(.putBack) }
    @objc private func actTrash() { onAction?(.moveToTrash) }
    @objc private func actDeleteDirect() { onAction?(.deleteDirectly) }
    @objc private func actEmptyTrash() { onAction?(.emptyTrash) }
    @objc private func actNewFolder() { onAction?(.newFolder) }
    @objc private func actNewFile() { onAction?(.newFile) }
    @objc private func actRefresh() { onAction?(.refresh) }
    @objc private func actAddBookmark() { onAction?(.addBookmark) }
    @objc private func actEditFolderNote() { onAction?(.editFolderNote) }
    @objc private func actToggleDualPane() { onAction?(.toggleDualPane) }
    @objc private func actDetachPaneToTab() { onAction?(.detachPaneToTab) }
    @objc private func actDetachPaneToNewWindow() { onAction?(.detachPaneToNewWindow) }
    @objc private func actClosePane() { onAction?(.closePane) }

    private func addMultiPaneBlankAreaItems(to menu: NSMenu, hasOtherPane: Bool) {
        guard hasOtherPane else { return }
        menu.addItem(.separator())
        add(
            menu,
            GotooL10n.text("contextMenu.detachPaneToTab", defaultValue: "Split into Standalone Tab"),
            #selector(actDetachPaneToTab),
            enabled: true
        )
        add(
            menu,
            GotooL10n.text("contextMenu.detachPaneToNewWindow", defaultValue: "Move to New Window"),
            #selector(actDetachPaneToNewWindow),
            enabled: true
        )
        add(
            menu,
            GotooL10n.text("contextMenu.closePane", defaultValue: "Close Current Pane"),
            #selector(actClosePane),
            enabled: true,
            actionID: .closeTab
        )
    }
    @objc private func actAIOrganize() { onAction?(.aiOrganizeFolder) }
    @objc private func actTidyDownloads() { onAction?(.tidyDownloads) }
    @objc private func actAIFindSimilar() { onAction?(.aiFindSimilar) }
    @objc private func actAIDedupe() { onAction?(.aiDedupeStudio) }
    @objc private func actAISemanticRename() { onAction?(.aiSemanticRename) }
    @objc private func actAIIndexFolder() { onAction?(.aiIndexFolder) }
    @objc private func actSetAIPathAllowCloud(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            onAction?(.setAIPathPermission(url, .allowCloud))
        }
    }
    @objc private func actSetAIPathLocalOnly(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            onAction?(.setAIPathPermission(url, .localOnly))
        }
    }
    @objc private func actClearAIPathPermission(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL {
            onAction?(.setAIPathPermission(url, nil))
        }
    }
    @objc private func actOpenAIPathPermissionPrefs() { onAction?(.openAIPathPermissionPrefs) }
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
    @objc private func actShowViewOptions() { onAction?(.showViewOptions) }
}
