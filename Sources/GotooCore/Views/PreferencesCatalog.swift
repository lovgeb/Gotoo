import AppKit

/// 偏好设置强类型页面标识（对应 Rex 风格侧栏分区 + 顶部服务中枢状态卡）。
public enum PreferencesPageID: String, CaseIterable, Sendable {
    case serviceHub
    case general
    case locations
    case remoteHosts
    case interface
    case themes
    case terminal
    case shortcuts
    case quickActions
    case ai
    case plugins
    case notifications
    case developer

    /// 侧栏 4 大视觉分区（`.serviceHub` 独立呈现在顶部状态卡）。
    public static let sidebarGroups: [[PreferencesPageID]] = [
        [.general, .locations, .remoteHosts],
        [.interface, .themes],
        [.terminal, .shortcuts, .quickActions, .ai, .plugins, .notifications],
        [.developer],
    ]

    public var descriptor: PreferencesPageDescriptor {
        PreferencesPageDescriptor.all[self]!
    }

    public var title: String { descriptor.title }
    public var subtitle: String { descriptor.subtitle }
    public var symbolName: String { descriptor.symbolName }
}

public struct PreferencesPageDescriptor: Sendable {
    public let id: PreferencesPageID
    public let title: String
    public let subtitle: String
    public let symbolName: String

    public static let all: [PreferencesPageID: PreferencesPageDescriptor] = [
        .serviceHub: PreferencesPageDescriptor(
            id: .serviceHub,
            title: GotooL10n.text("prefs.page.serviceHub.title", defaultValue: "Service Hub"),
            subtitle: GotooL10n.text(
                "prefs.page.serviceHub.subtitle",
                defaultValue: "Overview of local AI semantic indexing, built-in Tailscale, Gotoo MCP, and plugin runtime status"
            ),
            symbolName: "server.rack"
        ),
        .general: PreferencesPageDescriptor(
            id: .general,
            title: GotooL10n.text("prefs.page.general.title", defaultValue: "General"),
            subtitle: GotooL10n.text(
                "prefs.page.general.subtitle",
                defaultValue: "Configure default file manager, file operation policies, auto-install, stash shelf, and default editor"
            ),
            symbolName: "gearshape"
        ),
        .locations: PreferencesPageDescriptor(
            id: .locations,
            title: GotooL10n.text("prefs.page.locations.title", defaultValue: "Locations & Workspaces"),
            subtitle: GotooL10n.text(
                "prefs.page.locations.subtitle",
                defaultValue: "Manage cloud and remote entries, workspace history, hide rules, new file templates, quick launches, and backups"
            ),
            symbolName: "square.stack.3d.up"
        ),
        .remoteHosts: PreferencesPageDescriptor(
            id: .remoteHosts,
            title: GotooL10n.text("prefs.page.remoteHosts.title", defaultValue: "Remote Hosts"),
            subtitle: GotooL10n.text(
                "prefs.page.remoteHosts.subtitle",
                defaultValue: "Configure built-in Tailscale node, Headscale control server, local host filtering, and SSH/SFTP options"
            ),
            symbolName: "globe"
        ),
        .interface: PreferencesPageDescriptor(
            id: .interface,
            title: GotooL10n.text("prefs.page.interface.title", defaultValue: "Interface & Browsing"),
            subtitle: GotooL10n.text(
                "prefs.page.interface.subtitle",
                defaultValue: "Configure default view, row density, motion speed, sorting and grouping, pane columns, and location highlights"
            ),
            symbolName: "macwindow"
        ),
        .themes: PreferencesPageDescriptor(
            id: .themes,
            title: GotooL10n.text("prefs.page.themes.title", defaultValue: "Themes & Fonts"),
            subtitle: GotooL10n.text(
                "prefs.page.themes.subtitle",
                defaultValue: "Customize 5 theme presets, light/dark materials, custom UI font, and file color rules"
            ),
            symbolName: "paintpalette"
        ),
        .terminal: PreferencesPageDescriptor(
            id: .terminal,
            title: GotooL10n.text("prefs.page.terminal.title", defaultValue: "Terminal"),
            subtitle: GotooL10n.text(
                "prefs.page.terminal.subtitle",
                defaultValue:
                    "Configure built-in and external terminal behavior, login shell, terminal font and size, command completion memory, and history import"
            ),
            symbolName: "terminal"
        ),
        .shortcuts: PreferencesPageDescriptor(
            id: .shortcuts,
            title: GotooL10n.text("prefs.page.shortcuts.title", defaultValue: "Shortcuts"),
            subtitle: GotooL10n.text(
                "prefs.page.shortcuts.subtitle",
                defaultValue: "Search commands, click a keycap to record custom shortcuts, and resolve conflicts"
            ),
            symbolName: "command"
        ),
        .quickActions: PreferencesPageDescriptor(
            id: .quickActions,
            title: GotooL10n.text("prefs.page.quickActions.title", defaultValue: "Quick Actions & Menu"),
            subtitle: GotooL10n.text(
                "prefs.page.quickActions.subtitle",
                defaultValue: "Pin up to 6 floating Quick Actions and customize right-click context menu visibility and order"
            ),
            symbolName: "bolt.circle"
        ),
        .ai: PreferencesPageDescriptor(
            id: .ai,
            title: GotooL10n.text("prefs.page.ai.title", defaultValue: "AI & Intelligence"),
            subtitle: GotooL10n.text(
                "prefs.page.ai.subtitle",
                defaultValue: "Control privacy boundaries, local or cloud engines, file semantic indexing, and external assistant access"
            ),
            symbolName: "sparkles"
        ),
        .plugins: PreferencesPageDescriptor(
            id: .plugins,
            title: GotooL10n.text("prefs.page.plugins.title", defaultValue: "Plugins & Community"),
            subtitle: GotooL10n.text(
                "prefs.page.plugins.subtitle",
                defaultValue: "Manage built-in and locally installed plugins, activation policies, and permissions"
            ),
            symbolName: "puzzlepiece.extension"
        ),
        .notifications: PreferencesPageDescriptor(
            id: .notifications,
            title: GotooL10n.text("prefs.page.notifications.title", defaultValue: "Notifications & Reminders"),
            subtitle: GotooL10n.text(
                "prefs.page.notifications.subtitle",
                defaultValue: "Configure task completion alerts, auto-install notices, plugin smart reminder delivery, and quiet hours"
            ),
            symbolName: "bell"
        ),
        .developer: PreferencesPageDescriptor(
            id: .developer,
            title: GotooL10n.text("prefs.page.developer.title", defaultValue: "Developer"),
            subtitle: GotooL10n.text(
                "prefs.page.developer.subtitle",
                defaultValue: "Enable plugin hot-reload dev mode, unpacked local folder debugging, WebView inspector, data folders, and diagnostics export"
            ),
            symbolName: "hammer"
        ),
    ]
}

// MARK: - 跨页实时搜索索引

public struct PreferenceSearchEntry: Sendable, Equatable {
    public let pageID: PreferencesPageID
    public let sectionTitle: String
    public let itemTitle: String
    public let subtitle: String
    public let keywords: [String]

    public init(
        pageID: PreferencesPageID,
        sectionTitle: String,
        itemTitle: String,
        subtitle: String,
        keywords: [String] = []
    ) {
        self.pageID = pageID
        self.sectionTitle = sectionTitle
        self.itemTitle = itemTitle
        self.subtitle = subtitle
        self.keywords = keywords
    }
}

public enum PreferenceSearchIndex {
    private static func splitKeywords(_ raw: String) -> [String] {
        raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public static let entries: [PreferenceSearchEntry] = [
        // 服务中枢
        PreferenceSearchEntry(
            pageID: .serviceHub,
            sectionTitle: GotooL10n.text("prefs.section.serviceHub.overview", defaultValue: "Runtime Overview"),
            itemTitle: GotooL10n.text("prefs.search.serviceHub.overview.title", defaultValue: "Local Core Services Status Overview"),
            subtitle: GotooL10n.text(
                "prefs.search.serviceHub.overview.subtitle",
                defaultValue: "Monitor AI semantic indexing, built-in Tailscale, Gotoo MCP, and plugin runtime status in real time"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.serviceHub.overview.keywords",
                    defaultValue: "server,service,status,hub,plugin status"
                )
            )
        ),

        // 分区 1：通用
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.defaultFileManager", defaultValue: "System Integration & Default File Manager"),
            itemTitle: GotooL10n.text("prefs.search.general.defaultFileManager.title", defaultValue: "Set as Default File Manager"),
            subtitle: GotooL10n.text(
                "prefs.search.general.defaultFileManager.subtitle",
                defaultValue: "Sync global NSFileViewer and default folder handler settings, or restore Finder"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.defaultFileManager.keywords",
                    defaultValue: "general,finder,default,file manager"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.menuBar", defaultValue: "Menu Bar & Apple Shortcuts"),
            itemTitle: GotooL10n.text("prefs.search.general.menuBar.title", defaultValue: "Menu Bar Popover & Quick Access"),
            subtitle: GotooL10n.text(
                "prefs.search.general.menuBar.subtitle",
                defaultValue: "Toggle the opt-in menu bar icon, reorder Quick Access folders, and choose workspaces shown in the popover"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.menuBar.keywords",
                    defaultValue: "menubar,menu bar,status bar,popover,downloads,quick access,stash"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.menuBar", defaultValue: "Menu Bar & Apple Shortcuts"),
            itemTitle: GotooL10n.text("prefs.search.general.appleShortcuts.title", defaultValue: "Apple Shortcuts & Siri Actions"),
            subtitle: GotooL10n.text(
                "prefs.search.general.appleShortcuts.subtitle",
                defaultValue: "Open macOS Shortcuts to run non-destructive Gotoo workspace, folder, Stash, Dedupe Studio, Smart Clean, and bookmark actions"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.appleShortcuts.keywords",
                    defaultValue: "shortcuts,siri,appintents,automation,apple shortcuts,smart clean,bookmarks,links"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.spotlight", defaultValue: "Spotlight Search"),
            itemTitle: GotooL10n.text("prefs.general.spotlight.workspacesTitle", defaultValue: "Index Workspaces in Spotlight"),
            subtitle: GotooL10n.text(
                "prefs.general.spotlight.workspacesSub",
                defaultValue: "Search and launch saved Gotoo workspaces directly from macOS Spotlight"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.spotlightWorkspaces.keywords",
                    defaultValue: "spotlight,search,index,workspaces,launch"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.spotlight", defaultValue: "Spotlight Search"),
            itemTitle: GotooL10n.text("prefs.general.spotlight.projectHubsTitle", defaultValue: "Index Project Hubs in Spotlight"),
            subtitle: GotooL10n.text(
                "prefs.general.spotlight.projectHubsSub",
                defaultValue: "Search and open active Project Hubs from Spotlight (archived hubs are excluded)"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.spotlightProjectHubs.keywords",
                    defaultValue: "spotlight,search,index,project hubs,hubs"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.spotlight", defaultValue: "Spotlight Search"),
            itemTitle: GotooL10n.text("prefs.general.spotlight.bookmarkCollectionsTitle", defaultValue: "Index Bookmark Collections in Spotlight"),
            subtitle: GotooL10n.text(
                "prefs.general.spotlight.bookmarkCollectionsSub",
                defaultValue: "Search and jump straight to Gotoo bookmark collections from Spotlight"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.spotlightBookmarkCollections.keywords",
                    defaultValue: "spotlight,search,index,bookmarks,collections"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.spotlight", defaultValue: "Spotlight Search"),
            itemTitle: GotooL10n.text("prefs.general.spotlight.savedLinksTitle", defaultValue: "Index Saved Links in Spotlight"),
            subtitle: GotooL10n.text(
                "prefs.general.spotlight.savedLinksSub",
                defaultValue: "Search saved web bookmarks in Spotlight and open them in your default browser"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.spotlightSavedLinks.keywords",
                    defaultValue: "spotlight,search,index,saved links,web links,bookmarks,url"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.skipRules", defaultValue: "Transfer Skip Rules"),
            itemTitle: GotooL10n.text("prefs.search.general.skipRules.title", defaultValue: "Transfer Skip Rules & Presets"),
            subtitle: GotooL10n.text(
                "prefs.search.general.skipRules.subtitle",
                defaultValue: "Skip temporary files, build artifacts, metadata, or large files during local copy/move, remote transfers, archiving, and sync"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.skipRules.keywords",
                    defaultValue: "skip,ignore,exclude,filter,transfer,glob,regex,DS_Store,node_modules,git"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.transferMetadata", defaultValue: "Transfer Timestamps & Permissions"),
            itemTitle: GotooL10n.text("prefs.search.general.transferMetadata.title", defaultValue: "Preserve Timestamps, POSIX Permissions & Upload Modes"),
            subtitle: GotooL10n.text(
                "prefs.search.general.transferMetadata.subtitle",
                defaultValue: "Control modification time and POSIX permission preservation plus default octal upload modes for SFTP, FTP, and WebDAV"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.transferMetadata.keywords",
                    defaultValue: "timestamp,mtime,permission,chmod,octal,0644,0755,mfmt,sftp,ftp,webdav,metadata"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.operations", defaultValue: "Operations & Conflict Policy"),
            itemTitle: GotooL10n.text("prefs.search.general.toolbarCustomizer.title", defaultValue: "Customize Top Toolbar"),
            subtitle: GotooL10n.text(
                "prefs.search.general.toolbarCustomizer.subtitle",
                defaultValue: "Add, remove, reorder, or reset optional action buttons in the top toolbar"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.toolbarCustomizer.keywords",
                    defaultValue: "toolbar,customize,actions,buttons,new folder,trash,rename,compress"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.operations", defaultValue: "Operations & Conflict Policy"),
            itemTitle: GotooL10n.text("prefs.search.general.hoverMenus.title", defaultValue: "Auto-Expand Toolbar & Status Bar Menus on Hover"),
            subtitle: GotooL10n.text(
                "prefs.search.general.hoverMenus.subtitle",
                defaultValue: "Control whether workspace, sort, layout, theme, terminal, and task queue buttons open on hover"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.hoverMenus.keywords",
                    defaultValue: "hover,menu,toolbar,statusbar,bottom bar"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.operations", defaultValue: "Operations & Conflict Policy"),
            itemTitle: GotooL10n.text("prefs.search.general.deleteConflict.title", defaultValue: "Delete Confirmation, Drag Move & Conflict Handling"),
            subtitle: GotooL10n.text(
                "prefs.search.general.deleteConflict.subtitle",
                defaultValue: "Configure Trash confirmation dialogs, same-volume drag move, and duplicate name conflict policy"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.deleteConflict.keywords",
                    defaultValue: "delete,trash,conflict,drag"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.operations", defaultValue: "Operations & Conflict Policy"),
            itemTitle: GotooL10n.text("prefs.search.general.appUninstall.title", defaultValue: "Prompt to Clean Leftovers When Deleting Apps"),
            subtitle: GotooL10n.text(
                "prefs.search.general.appUninstall.subtitle",
                defaultValue:
                    "Automatically scan associated Library traces and ask whether to remove them together when deleting apps in Applications"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.appUninstall.keywords",
                    defaultValue: "uninstall,app,cleanup,traces,leftovers,applications,trash"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.startup", defaultValue: "Home Start View"),
            itemTitle: GotooL10n.text("prefs.general.startup.openHomeWindowTitle", defaultValue: "Open Home in New Windows"),
            subtitle: GotooL10n.text(
                "prefs.general.startup.openHomeWindowSub",
                defaultValue: "Start new windows on the Home surface when no workspace is active (disabled by default to keep folder startup)"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.homeStart.keywords",
                    defaultValue: "home,start,startup,new window,new tab,downloads,recents,disk"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.startup", defaultValue: "Home Start View"),
            itemTitle: GotooL10n.text("prefs.general.startup.openHomeTabTitle", defaultValue: "Open Home in New Tabs"),
            subtitle: GotooL10n.text(
                "prefs.general.startup.openHomeTabSub",
                defaultValue: "Open new tabs on the Home surface for quick search, recents, Downloads triage, and disk status"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.homeStart.keywords",
                    defaultValue: "home,start,startup,new window,new tab,downloads,recents,disk"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.operations", defaultValue: "Operations & Conflict Policy"),
            itemTitle: GotooL10n.text("prefs.search.general.inlineArchive.title", defaultValue: "Browse Archives Inline on Double-Click"),
            subtitle: GotooL10n.text(
                "prefs.search.general.inlineArchive.subtitle",
                defaultValue: "Choose whether double-clicking .zip / .tar / .7z / .rar opens as a read-only virtual folder or uses the system archiver"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.inlineArchive.keywords",
                    defaultValue: "archive,zip,tar,7z,rar,inline,extract"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.installer", defaultValue: "Auto-Install Packages (DMG / ZIP / App)"),
            itemTitle: GotooL10n.text("prefs.search.general.installer.title", defaultValue: "Automatically Open Installers & Copy to Applications"),
            subtitle: GotooL10n.text(
                "prefs.search.general.installer.subtitle",
                defaultValue: "Automatically mount .dmg images, copy .app bundles, and eject disk images when done"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.installer.keywords",
                    defaultValue: "dmg,zip,app,installer,auto install,eject"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.stash", defaultValue: "Stash Shelf Automation"),
            itemTitle: GotooL10n.text("prefs.search.general.stash.title", defaultValue: "Auto-Stash New Downloads"),
            subtitle: GotooL10n.text(
                "prefs.search.general.stash.subtitle",
                defaultValue: "Configure hide countdown, expiration duration, smart classification scope, and watched folders"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.stash.keywords",
                    defaultValue: "stash,downloads,auto classify"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.tasksAndEditor", defaultValue: "Task Queue & Editor Integration"),
            itemTitle: GotooL10n.text("prefs.search.general.tasksAndEditor.title", defaultValue: "Concurrent Task Limit & Default Editor App"),
            subtitle: GotooL10n.text(
                "prefs.search.general.tasksAndEditor.subtitle",
                defaultValue: "Set maximum simultaneous transfer/archive tasks and the target .app for Open in Editor"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.tasksAndEditor.keywords",
                    defaultValue: "task,queue,editor,vscode,concurrency"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: GotooL10n.text("prefs.section.general.accessibility", defaultValue: "Accessibility Announcements"),
            itemTitle: GotooL10n.text("prefs.search.general.accessibility.title", defaultValue: "Announce Non-Essential Background Status (VoiceOver)"),
            subtitle: GotooL10n.text(
                "prefs.search.general.accessibility.subtitle",
                defaultValue: "Control whether folder briefs, intermediate task progress, and low-priority announcements are muted"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.general.accessibility.keywords",
                    defaultValue: "accessibility,voiceover,speech,announcements"
                )
            )
        ),

        // 分区 1：位置与工作区
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.sidebarVisibility", defaultValue: "Sidebar Section Visibility"),
            itemTitle: GotooL10n.text(
                "prefs.search.locations.sidebarVisibility.title", defaultValue: "Show or Hide Sidebar Remote Servers & Tailscale Sections"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.sidebarVisibility.subtitle",
                defaultValue: "Control visibility of Remote Servers, Tailscale, Cloud Storage, and Volumes sections in the sidebar"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.sidebarVisibility.keywords",
                    defaultValue: "sidebar,hide,show,remote,tailscale,cloud,volumes"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.cloudAndRemote", defaultValue: "Cloud Storage & Remote Connections"),
            itemTitle: GotooL10n.text("prefs.search.locations.cloudAndRemote.title", defaultValue: "Cloud Drive Accounts & Remote File Servers"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.cloudAndRemote.subtitle",
                defaultValue: "Manage Google Drive / 123 Cloud Drive accounts and SFTP / WebDAV servers"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.cloudAndRemote.keywords",
                    defaultValue: "cloud,google drive,123,sftp,webdav,server"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.workspaces", defaultValue: "Workspaces, Bookmarks & History"),
            itemTitle: GotooL10n.text("prefs.search.locations.workspaces.title", defaultValue: "Workspaces, Tab Groups & Recent Path History"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.workspaces.subtitle",
                defaultValue: "View workspace and bookmark counts or clear recent visited path history"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.workspaces.keywords",
                    defaultValue: "workspace,bookmark,recent,history"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.hiddenPatterns", defaultValue: "File List Hide Rules"),
            itemTitle: GotooL10n.text("prefs.search.locations.hiddenPatterns.title", defaultValue: "Custom Hidden Wildcard Patterns"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.hiddenPatterns.subtitle",
                defaultValue: "Hide temporary files or build artifacts using * and ? wildcards"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.hiddenPatterns.keywords",
                    defaultValue: "hidden,ignore,pattern,wildcard"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.templates", defaultValue: "New File Templates (Supports $date(yyyy-MM-dd))"),
            itemTitle: GotooL10n.text("prefs.search.locations.templates.title", defaultValue: "Manage New File Templates"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.templates.subtitle",
                defaultValue: "Customize context-menu new file name templates and executable script permissions"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.templates.keywords",
                    defaultValue: "template,new file"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.quickLaunch", defaultValue: "Quick Launch (Supports $folder / $file / $stash_items)"),
            itemTitle: GotooL10n.text("prefs.search.locations.quickLaunch.title", defaultValue: "Custom Quick Launch Commands & External Tools"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.quickLaunch.subtitle",
                defaultValue: "Bind shell commands or external apps to process selected files and folders"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.quickLaunch.keywords",
                    defaultValue: "quick launch,script,command"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.backup", defaultValue: "Configuration Backup & Migration"),
            itemTitle: GotooL10n.text("prefs.search.locations.profileSync.title", defaultValue: "Cross-Mac Folder Sync (iCloud Drive)"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.profileSync.subtitle",
                defaultValue: "Automatically sync bookmarks, workspaces, saved servers, and sync presets across Macs using iCloud Drive or any synced folder"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.profileSync.keywords",
                    defaultValue: "icloud,sync,cross-mac,bookmarks,workspaces,servers,presets,dropbox,syncthing"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: GotooL10n.text("prefs.section.locations.backup", defaultValue: "Configuration Backup & Migration"),
            itemTitle: GotooL10n.text("prefs.search.locations.backup.title", defaultValue: "Export & Restore JSON Settings Profile"),
            subtitle: GotooL10n.text(
                "prefs.search.locations.backup.subtitle",
                defaultValue: "Export or import backups of appearance, shortcuts, and workspace settings"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.locations.backup.keywords",
                    defaultValue: "backup,export,import,json,migration"
                )
            )
        ),

        // 分区 1：远程主机
        PreferenceSearchEntry(
            pageID: .remoteHosts,
            sectionTitle: GotooL10n.text("prefs.section.remoteHosts.tailscaleStatus", defaultValue: "Tailscale Status & Connection Mode"),
            itemTitle: GotooL10n.text("prefs.search.remoteHosts.tailscaleStatus.title", defaultValue: "Tailscale Runtime Status & Connection Mode"),
            subtitle: GotooL10n.text(
                "prefs.search.remoteHosts.tailscaleStatus.subtitle",
                defaultValue: "Switch between Auto, Built-in, or System Tailscale mode and check runtime status"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.remoteHosts.tailscaleStatus.keywords",
                    defaultValue: "remote,tailscale,tsnet,vpn,hosts"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .remoteHosts,
            sectionTitle: GotooL10n.text("prefs.section.remoteHosts.embeddedTailscale", defaultValue: "Built-in Tailscale Service (No Tailscale.app Required)"),
            itemTitle: GotooL10n.text("prefs.search.remoteHosts.embeddedTailscale.title", defaultValue: "Node Hostname, Headscale URL & Auth Key Registration"),
            subtitle: GotooL10n.text(
                "prefs.search.remoteHosts.embeddedTailscale.subtitle",
                defaultValue: "Enable built-in Tailnet node, outbound tunnel, ACL tags, and passwordless registration"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.remoteHosts.embeddedTailscale.keywords",
                    defaultValue: "headscale,hostname,auth key,acl,node"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .remoteHosts,
            sectionTitle: GotooL10n.text("prefs.section.remoteHosts.localAndSSH", defaultValue: "Local Host Filtering, System Client & SSH"),
            itemTitle: GotooL10n.text("prefs.search.remoteHosts.localAndSSH.title", defaultValue: "Local Host Filtering & SSH Options"),
            subtitle: GotooL10n.text(
                "prefs.search.remoteHosts.localAndSSH.subtitle",
                defaultValue: "Filter local machine and Colima/Lima VMs, configure default SSH username and ~/.ssh/config loading"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.remoteHosts.localAndSSH.keywords",
                    defaultValue: "ssh,sftp,ssh config,username,host,local"
                )
            )
        ),

        // 分区 2：界面与浏览
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: GotooL10n.text("prefs.section.interface.viewAndMotion", defaultValue: "Default View & Motion"),
            itemTitle: GotooL10n.text("prefs.search.interface.viewAndMotion.title", defaultValue: "Default View Mode, List Density & UI Motion"),
            subtitle: GotooL10n.text(
                "prefs.search.interface.viewAndMotion.subtitle",
                defaultValue: "Configure initial pane view, Compact/Comfortable/Spacious density, and animation speed"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.interface.viewAndMotion.keywords",
                    defaultValue: "interface,view,density,motion,animation"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: GotooL10n.text("prefs.section.interface.viewAndMotion", defaultValue: "Default View & Motion"),
            itemTitle: GotooL10n.text("prefs.search.interface.textScale.title", defaultValue: "Global Interface Text Scale"),
            subtitle: GotooL10n.text(
                "prefs.search.interface.textScale.subtitle",
                defaultValue: "Adjust global UI text scale (100%–200%) or reset to default"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.interface.textScale.keywords",
                    defaultValue: "text scale,font size,zoom,scaling,accessibility,large text"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: GotooL10n.text("prefs.section.interface.sortAndGroup", defaultValue: "Sorting & Grouping"),
            itemTitle: GotooL10n.text("prefs.search.interface.sortAndGroup.title", defaultValue: "Default Sort, Grouping & Per-Folder Memory"),
            subtitle: GotooL10n.text(
                "prefs.search.interface.sortAndGroup.subtitle",
                defaultValue: "Configure Name/Date/Size sorting, folders on top, and per-folder sort memory"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.interface.sortAndGroup.keywords",
                    defaultValue: "sort,group,folder,folders on top"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: GotooL10n.text("prefs.section.interface.listAndColumns", defaultValue: "File List & Pane Columns"),
            itemTitle: GotooL10n.text("prefs.search.interface.listAndColumns.title", defaultValue: "Hidden Files, Extensions & Auto Column Width"),
            subtitle: GotooL10n.text(
                "prefs.search.interface.listAndColumns.subtitle",
                defaultValue: "Control dotfile visibility, filename extensions, and hiding secondary columns in narrow panes"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.interface.listAndColumns.keywords",
                    defaultValue: "extension,column,hidden files"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: GotooL10n.text("prefs.section.interface.locationAndSpace", defaultValue: "Location Highlight & Capacity Display"),
            itemTitle: GotooL10n.text("prefs.search.interface.locationAndSpace.title", defaultValue: "Location Highlight Style & Volume Space Bar"),
            subtitle: GotooL10n.text(
                "prefs.search.interface.locationAndSpace.subtitle",
                defaultValue: "Configure external/cloud pane highlight borders and disk space visualization style"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.interface.locationAndSpace.keywords",
                    defaultValue: "volumes,space,disk,highlight,capacity"
                )
            )
        ),

        // 分区 2：主题与字体
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: GotooL10n.text("prefs.section.themes.presets", defaultValue: "Theme Presets"),
            itemTitle: GotooL10n.text("prefs.search.themes.presets.title", defaultValue: "5 Theme Color Presets"),
            subtitle: GotooL10n.text(
                "prefs.search.themes.presets.subtitle",
                defaultValue: "Switch between Nordic Slate, Classic Paper, Abyssal Teal, and other curated themes"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.themes.presets.keywords",
                    defaultValue: "theme,preset,color,swatch"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: GotooL10n.text("prefs.section.themes.appearance", defaultValue: "Appearance & Material"),
            itemTitle: GotooL10n.text("prefs.search.themes.appearance.title", defaultValue: "Light / Dark / System & Translucent Glass"),
            subtitle: GotooL10n.text(
                "prefs.search.themes.appearance.subtitle",
                defaultValue: "Sync with system appearance and toggle Liquid Glass materials for overlays"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.themes.appearance.keywords",
                    defaultValue: "dark,light,appearance,liquid glass"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: GotooL10n.text("prefs.section.themes.fonts", defaultValue: "Custom Fonts"),
            itemTitle: GotooL10n.text("prefs.search.themes.fonts.title", defaultValue: "Interface Font Selection (Live Preview)"),
            subtitle: GotooL10n.text(
                "prefs.search.themes.fonts.subtitle",
                defaultValue: "Choose any installed system font for the interface"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.themes.fonts.keywords",
                    defaultValue: "font,typography,ui font,interface font"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: GotooL10n.text("prefs.section.themes.colorRules", defaultValue: "File Color Rules (List View Only)"),
            itemTitle: GotooL10n.text("prefs.search.themes.colorRules.title", defaultValue: "Color Files & Folders by Extension or Date"),
            subtitle: GotooL10n.text(
                "prefs.search.themes.colorRules.subtitle",
                defaultValue: "Manage and add color highlight rules for the file list"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.themes.colorRules.keywords",
                    defaultValue: "coloring,rule,highlight"
                )
            )
        ),

        // 分区 3：终端
        PreferenceSearchEntry(
            pageID: .terminal,
            sectionTitle: GotooL10n.text("prefs.section.terminal.integration", defaultValue: "Terminal Integration & Customization"),
            itemTitle: GotooL10n.text(
                "prefs.search.terminal.integration.title",
                defaultValue: "Terminal Mode, Shell, Follow Folder, Terminal Font, Size & Cursor Blink"
            ),
            subtitle: GotooL10n.text(
                "prefs.search.terminal.integration.subtitle",
                defaultValue: "Choose built-in right terminal, external terminal app, or custom command, plus cursor blink and font"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.terminal.integration.keywords",
                    defaultValue: "terminal,shell,zsh,bash,iterm,ghostty,cursor,blink,terminal font,monospace,font"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .terminal,
            sectionTitle: GotooL10n.text("prefs.section.terminal.autocomplete", defaultValue: "Command Memory & Autocomplete"),
            itemTitle: GotooL10n.text("prefs.search.terminal.autocomplete.title", defaultValue: "Ghost Completion, Suggestion Popover & Shell History Import"),
            subtitle: GotooL10n.text(
                "prefs.search.terminal.autocomplete.subtitle",
                defaultValue: "Enable command memory completion, import ~/.zsh_history, or clear local memory"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.terminal.autocomplete.keywords",
                    defaultValue: "autocomplete,history,memory"
                )
            )
        ),

        // 分区 3：快捷键
        PreferenceSearchEntry(
            pageID: .shortcuts,
            sectionTitle: GotooL10n.text("prefs.section.shortcuts.editor", defaultValue: "Shortcut Editor"),
            itemTitle: GotooL10n.text("prefs.search.shortcuts.editor.title", defaultValue: "Custom Command Shortcuts & Conflict Management"),
            subtitle: GotooL10n.text(
                "prefs.search.shortcuts.editor.subtitle",
                defaultValue: "Search and record custom shortcuts for any command, or reset all to defaults"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.shortcuts.editor.keywords",
                    defaultValue: "shortcut,keybinding,hotkey,conflict"
                )
            )
        ),

        // 分区 3：快捷操作与右键菜单
        PreferenceSearchEntry(
            pageID: .quickActions,
            sectionTitle: GotooL10n.text("prefs.section.quickActions.pinned", defaultValue: "Pinned Quick Actions"),
            itemTitle: GotooL10n.text("prefs.search.quickActions.pinned.title", defaultValue: "Floating Quick Actions Bar & Pinned Strip"),
            subtitle: GotooL10n.text(
                "prefs.search.quickActions.pinned.subtitle",
                defaultValue: "Pin up to 6 actions shown in the floating Quick Actions bar and at the top of the right-click menu"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.quickActions.pinned.keywords",
                    defaultValue: "quick actions,floating bar,press and hold,pin,actions,strip,automator,shortcuts"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .quickActions,
            sectionTitle: GotooL10n.text("prefs.section.quickActions.contextMenu", defaultValue: "Right-Click Context Menu"),
            itemTitle: GotooL10n.text("prefs.search.quickActions.contextMenu.title", defaultValue: "Context Menu Visibility & Item Order"),
            subtitle: GotooL10n.text(
                "prefs.search.quickActions.contextMenu.subtitle",
                defaultValue: "Hide or reorder right-click context menu items for local files, or reset to defaults"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.quickActions.contextMenu.keywords",
                    defaultValue: "context menu,right click,menu,hide,reorder,customize,reset"
                )
            )
        ),

        // 分区 3：AI 与智能
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: GotooL10n.text("prefs.section.ai.privacyAndRouting", defaultValue: "Privacy Boundary & Inference Routing"),
            itemTitle: GotooL10n.text("prefs.search.ai.privacyAndRouting.title", defaultValue: "Privacy Boundary & Planning Engine"),
            subtitle: GotooL10n.text(
                "prefs.search.ai.privacyAndRouting.subtitle",
                defaultValue: "Switch between strict local or authorized cloud, and probe Apple on-device and local models"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.ai.privacyAndRouting.keywords",
                    defaultValue: "ai,privacy,apple intelligence,local inference"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: GotooL10n.text("prefs.section.ai.pathPermissions", defaultValue: "Per-Path AI Permissions"),
            itemTitle: GotooL10n.text("prefs.search.ai.pathPermissions.title", defaultValue: "Per-Path AI Permissions"),
            subtitle: GotooL10n.text(
                "prefs.search.ai.pathPermissions.subtitle",
                defaultValue: "Specify which folders may use cloud AI endpoints and which are restricted to local AI only"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.ai.pathPermissions.keywords",
                    defaultValue: "ai,path,folder,permission,cloud,local only,privacy,exception"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: GotooL10n.text("prefs.section.ai.localRuntime", defaultValue: "Local Runtime"),
            itemTitle: GotooL10n.text("prefs.search.ai.localModel.title", defaultValue: "Local Model Service URL & Model Name"),
            subtitle: GotooL10n.text(
                "prefs.search.ai.localModel.subtitle",
                defaultValue: "Configure local Ollama / MLX model endpoint URL and model name"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.ai.localModel.keywords",
                    defaultValue: "ollama,mlx,lm studio,local llm,openai,local runtime,hardware,vram,metal,recommended models,download model"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: GotooL10n.text("prefs.section.ai.cloudModel", defaultValue: "Custom Cloud Model"),
            itemTitle: GotooL10n.text("prefs.search.ai.cloudModel.title", defaultValue: "Bring-Your-Own-Key Cloud Model Configuration (Keychain)"),
            subtitle: GotooL10n.text(
                "prefs.search.ai.cloudModel.subtitle",
                defaultValue: "Configure a custom cloud endpoint URL, model name, and securely stored API key"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.ai.cloudModel.keywords",
                    defaultValue: "byok,openai,api key,keychain,cloud model"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: GotooL10n.text("prefs.section.ai.briefAndIndex", defaultValue: "Folder Smart Brief & Local Index"),
            itemTitle: GotooL10n.text("prefs.search.ai.briefAndIndex.title", defaultValue: "Folder Smart Brief Bar, Background Indexing & Ignore Rules"),
            subtitle: GotooL10n.text(
                "prefs.search.ai.briefAndIndex.subtitle",
                defaultValue: "Manage the local text and image content index and private paths excluded from analysis"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.ai.briefAndIndex.keywords",
                    defaultValue: "semantic,index,fts5,sqlite,vision,ocr,brief,ignore"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: GotooL10n.text("prefs.section.ai.externalAssistant", defaultValue: "External AI Assistant Access"),
            itemTitle: GotooL10n.text("prefs.search.ai.externalAssistant.title", defaultValue: "Copy External AI Assistant Connection Config"),
            subtitle: GotooL10n.text(
                "prefs.search.ai.externalAssistant.subtitle",
                defaultValue: "Generate secure connection settings for external assistants such as Claude and Codex"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.ai.externalAssistant.keywords",
                    defaultValue: "mcp,stdio,agent,claude,codex,antigravity,json,oauth"
                )
            )
        ),

        // 分区 3：插件与社区
        PreferenceSearchEntry(
            pageID: .plugins,
            sectionTitle: GotooL10n.text("prefs.section.plugins.system", defaultValue: "Plugin System & Local Folder"),
            itemTitle: GotooL10n.text("prefs.search.plugins.system.title", defaultValue: "Enable Gotoo Plugin System & Install Local Plugins"),
            subtitle: GotooL10n.text(
                "prefs.search.plugins.system.subtitle",
                defaultValue: "Manage the master plugin switch, local installs, and loaded plugins"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.plugins.system.keywords",
                    defaultValue: "plugin,extension,calculator,soulver,install"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .plugins,
            sectionTitle: GotooL10n.text("prefs.section.plugins.loaded", defaultValue: "Loaded Plugins"),
            itemTitle: GotooL10n.text("prefs.search.plugins.loaded.title", defaultValue: "Loaded Plugin List & Permissions"),
            subtitle: GotooL10n.text(
                "prefs.search.plugins.loaded.subtitle",
                defaultValue: "Inspect versions, slots, and permissions of built-in, installed, and dev plugins, and toggle or uninstall"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.plugins.loaded.keywords",
                    defaultValue: "plugin,installed,builtin,permission,calculator,uninstall"
                )
            )
        ),

        // 分区 3：通知与提醒
        PreferenceSearchEntry(
            pageID: .notifications,
            sectionTitle: GotooL10n.text("prefs.section.notifications.tasks", defaultValue: "File & Task Notifications"),
            itemTitle: GotooL10n.text("prefs.search.notifications.tasks.title", defaultValue: "Task Completion & Auto-Install Notifications"),
            subtitle: GotooL10n.text(
                "prefs.search.notifications.tasks.subtitle",
                defaultValue: "Control notifications for long tasks, auto-installs, and foreground badge fallback (local moves stay silent)"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.notifications.tasks.keywords",
                    defaultValue: "notification,alert,reminder"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .notifications,
            sectionTitle: GotooL10n.text(
                "prefs.section.notifications.important",
                defaultValue: "Remote Connections, Servers & AI Automation"
            ),
            itemTitle: GotooL10n.text(
                "prefs.search.notifications.important.title",
                defaultValue: "Remote Connections, Servers & AI Automation Notifications"
            ),
            subtitle: GotooL10n.text(
                "prefs.search.notifications.important.subtitle",
                defaultValue: "Configure alerts vs silent numeric badges for SSH, Tailscale, remote servers, Auto-Inbox, and MCP plans"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.notifications.important.keywords",
                    defaultValue: "remote,server,ssh,tailscale,ai,inbox,mcp,badge,silent"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .notifications,
            sectionTitle: GotooL10n.text("prefs.section.notifications.pluginReminders", defaultValue: "Plugin Smart Reminder Routing"),
            itemTitle: GotooL10n.text("prefs.search.notifications.pluginReminders.title", defaultValue: "Allow Plugin Scheduled & Smart Reminders"),
            subtitle: GotooL10n.text(
                "prefs.search.notifications.pluginReminders.subtitle",
                defaultValue: "Choose how plugin reminders appear (character bubble, Notification Center, or silent badge)"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.notifications.pluginReminders.keywords",
                    defaultValue: "reminder,plugin,bubble,water,stand,todo"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .notifications,
            sectionTitle: GotooL10n.text("prefs.section.notifications.quietHours", defaultValue: "Quiet Hours"),
            itemTitle: GotooL10n.text("prefs.search.notifications.quietHours.title", defaultValue: "Enable Quiet Hours & Schedule"),
            subtitle: GotooL10n.text(
                "prefs.search.notifications.quietHours.subtitle",
                defaultValue: "Automatically silence non-urgent reminders during nighttime or focus hours"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.notifications.quietHours.keywords",
                    defaultValue: "quiet,dnd,focus,mute"
                )
            )
        ),

        // 分区 4：开发者
        PreferenceSearchEntry(
            pageID: .developer,
            sectionTitle: GotooL10n.text("prefs.section.developer.debugging", defaultValue: "Plugin Development & Debugging"),
            itemTitle: GotooL10n.text("prefs.search.developer.debugging.title", defaultValue: "Developer Mode, WebView Inspector & Verbose Logs"),
            subtitle: GotooL10n.text(
                "prefs.search.developer.debugging.subtitle",
                defaultValue: "Enable hot reload for unpacked local plugins, Inspect Element, and runtime log diagnostics"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.developer.debugging.keywords",
                    defaultValue: "developer,debug,webview,inspect,hot reload"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .developer,
            sectionTitle: GotooL10n.text("prefs.section.developer.localDirs", defaultValue: "Local Dev Plugin Folders (Hot Reload)"),
            itemTitle: GotooL10n.text("prefs.search.developer.localDirs.title", defaultValue: "Mount Local Plugin Project Folders & Reload"),
            subtitle: GotooL10n.text(
                "prefs.search.developer.localDirs.subtitle",
                defaultValue: "Add or remove unpacked local plugin folders and hot-reload on file changes"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.developer.localDirs.keywords",
                    defaultValue: "dev plugin,local plugin,hot reload"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .developer,
            sectionTitle: GotooL10n.text("prefs.section.serviceHub.dataAndMcp", defaultValue: "Data Folders & MCP Diagnostics"),
            itemTitle: GotooL10n.text("prefs.search.developer.dataAndMcp.title", defaultValue: "Config, Plugin Data, Index & MCP Pending Folders"),
            subtitle: GotooL10n.text(
                "prefs.search.developer.dataAndMcp.subtitle",
                defaultValue: "Open config, plugins, plugin data, semantic index, and MCP pending folders in Finder"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.developer.dataAndMcp.keywords",
                    defaultValue: "application support,mcp,stdio,ghost-diff,pending,data,plugin folder,index,diagnostics"
                )
            )
        ),
        PreferenceSearchEntry(
            pageID: .developer,
            sectionTitle: GotooL10n.text("prefs.section.serviceHub.dataAndMcp", defaultValue: "Data Folders & MCP Diagnostics"),
            itemTitle: GotooL10n.text("prefs.search.developer.diagnosticsExport.title", defaultValue: "System & Log Diagnostic Bundle Export"),
            subtitle: GotooL10n.text(
                "prefs.search.developer.diagnosticsExport.subtitle",
                defaultValue: "Export app version, macOS environment, recent logs, and redacted settings summary"
            ),
            keywords: splitKeywords(
                GotooL10n.text(
                    "prefs.search.developer.diagnosticsExport.keywords",
                    defaultValue: "diagnostics,diagnostic bundle,export,log,logs,bug report,support"
                )
            )
        ),
    ]

    public static func search(_ rawQuery: String) -> [PreferenceSearchEntry] {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let lower = q.lowercased()

        let scored: [(score: Int, index: Int, entry: PreferenceSearchEntry)] = entries.enumerated().compactMap { idx, entry in
            let titleLow = entry.itemTitle.lowercased()
            let secLow = entry.sectionTitle.lowercased()
            let pageLow = entry.pageID.title.lowercased()
            let subLow = entry.subtitle.lowercased()

            let score: Int
            if titleLow.hasPrefix(lower) {
                score = 100
            } else if titleLow.contains(lower) {
                score = 80
            } else if pageLow.contains(lower) || secLow.contains(lower) {
                score = 65
            } else if entry.keywords.contains(where: { $0.lowercased().contains(lower) }) {
                score = 50
            } else if subLow.contains(lower) {
                score = 30
            } else {
                return nil
            }
            return (score, idx, entry)
        }

        return
            scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.index < rhs.index
            }
            .map(\.entry)
    }
}

// MARK: - 顶部「服务中枢」状态卡

@MainActor
public final class PrefsServiceStatusCard: GotooFocusableView {
    public var onClick: (() -> Void)?
    public var isSelected: Bool = false { didSet { refreshColors() } }
    public var isServiceHealthy: Bool = true { didSet { refreshColors() } }
    public var statusSummaryText: String = GotooL10n.text("prefs.serviceHub.statusReady", defaultValue: "Local services ready") {
        didSet {
            statusLabel.stringValue = statusSummaryText
            toolTip = String(
                format: GotooL10n.text(
                    "prefs.serviceHub.cardTooltip",
                    defaultValue: "Service Hub · %@\nClick to view AI Index, Tailscale, MCP, and plugin runtime status"
                ),
                statusSummaryText
            )
            if statusSummaryText != oldValue {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    public let iconView = GotooCenteredSymbolView(
        symbol: PreferencesPageID.serviceHub.symbolName,
        pointSize: 16.0,
        weight: .medium,
        accessibilityLabel: GotooL10n.text("prefs.page.serviceHub.title", defaultValue: "Service Hub")
    )
    public let statusIndicatorView = GotooCenteredSymbolView(
        symbol: "circle.fill",
        pointSize: 5.5,
        weight: .regular,
        accessibilityLabel: GotooL10n.text("prefs.serviceHub.accessibility.status", defaultValue: "Service Status")
    )
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("prefs.page.serviceHub.title", defaultValue: "Service Hub"),
        font: DesignTokens.fontMedium(13)
    )
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel(
        GotooL10n.text("prefs.serviceHub.statusReady", defaultValue: "Local services ready"),
        font: DesignTokens.fontSmall(11),
        centerByInkContent: true
    )
    private var isHovered = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        titleLabel.lineBreakMode = .byTruncatingTail
        statusLabel.lineBreakMode = .byTruncatingTail
        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(statusIndicatorView)
        addSubview(statusLabel)
        toolTip = String(
            format: GotooL10n.text(
                "prefs.serviceHub.cardTooltip",
                defaultValue: "Service Hub · %@\nClick to view AI Index, Tailscale, MCP, and plugin runtime status"
            ),
            statusSummaryText
        )
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(GotooL10n.text("prefs.page.serviceHub.title", defaultValue: "Service Hub"))
        refreshColors()
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override var focusRingCornerRadius: CGFloat { 9 }

    public override func handleKeyboardPrimaryAction() -> Bool {
        onClick?()
        return true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        clearKeyboardFocusRing()
        onClick?()
    }

    public override func accessibilityValue() -> Any? {
        statusSummaryText
    }

    public override func isAccessibilitySelected() -> Bool {
        isSelected
    }

    public override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    public override func layout() {
        super.layout()
        let h = bounds.height
        // 左侧 SF Symbol 占满卡片高度并与下方侧栏图标中轴（窗口 x=27pt）垂直对齐
        iconView.frame = NSRect(x: 5, y: 0, width: 24, height: h)

        let textX: CGFloat = 35
        let titleH: CGFloat = 19
        let statusH: CGFloat = 17
        let bottomY = round(((h - (titleH + statusH)) / 2) * 2) / 2
        let statusY = bottomY
        let titleY = bottomY + statusH

        let indicatorW: CGFloat = isServiceHealthy ? 8 : 12
        statusIndicatorView.frame = NSRect(x: textX - 1, y: statusY, width: indicatorW, height: statusH)

        let statusTextX = textX + indicatorW + 3
        titleLabel.frame = NSRect(x: textX, y: titleY, width: max(40, bounds.width - textX - 10), height: titleH)
        statusLabel.frame = NSRect(x: statusTextX, y: statusY, width: max(40, bounds.width - statusTextX - 10), height: statusH)
    }

    public func refreshColors() {
        let theme = AppState.shared.resolvedTheme
        iconView.symbolName = PreferencesPageID.serviceHub.symbolName
        iconView.weight = isSelected ? .semibold : .medium
        iconView.tintColor =
            isServiceHealthy
            ? (isSelected ? theme.accent : theme.inkSecondary)
            : theme.warning

        statusIndicatorView.symbolName = isServiceHealthy ? "circle.fill" : "exclamationmark.circle.fill"
        statusIndicatorView.pointSize = isServiceHealthy ? 5.5 : 9.5
        statusIndicatorView.weight = isServiceHealthy ? .regular : .medium
        statusIndicatorView.tintColor = isServiceHealthy ? theme.success : theme.warning
        statusIndicatorView.accessibilityLabel =
            isServiceHealthy
            ? GotooL10n.text("prefs.serviceHub.accessibility.healthy", defaultValue: "Services Healthy")
            : GotooL10n.text("prefs.serviceHub.accessibility.unhealthy", defaultValue: "Service Attention Needed")

        titleLabel.textColor = theme.inkPrimary
        statusLabel.textColor = isSelected ? theme.inkPrimary.withAlphaComponent(0.78) : theme.inkSecondary
        needsLayout = true
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        let theme = AppState.shared.resolvedTheme
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: DesignTokens.radiusPanel, yRadius: DesignTokens.radiusPanel)
        if isSelected {
            theme.sidebarSelected.setFill()
            bgPath.fill()
        } else if isHovered {
            theme.rowHover.setFill()
            bgPath.fill()
        }
        drawKeyboardFocusRingIfNeeded()
    }
}
