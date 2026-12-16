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
    case ai
    case plugins
    case notifications
    case developer

    /// 侧栏 4 大视觉分区（`.serviceHub` 独立呈现在顶部状态卡）。
    public static let sidebarGroups: [[PreferencesPageID]] = [
        [.general, .locations, .remoteHosts],
        [.interface, .themes],
        [.terminal, .shortcuts, .ai, .plugins, .notifications],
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
            title: "服务中枢",
            subtitle: "总览本地 AI 语义索引、内置 Tailscale、Gotoo MCP、插件运行时与本地数据诊断",
            symbolName: "server.rack"
        ),
        .general: PreferencesPageDescriptor(
            id: .general,
            title: "通用",
            subtitle: "配置默认文件管理应用、文件操作策略、自动安装、暂存架与默认编辑器",
            symbolName: "gearshape"
        ),
        .locations: PreferencesPageDescriptor(
            id: .locations,
            title: "位置与工作区",
            subtitle: "管理云盘与远程入口、工作区历史、隐藏规则、新建模板、快捷启动项与配置备份",
            symbolName: "square.stack.3d.up"
        ),
        .remoteHosts: PreferencesPageDescriptor(
            id: .remoteHosts,
            title: "远程主机",
            subtitle: "配置内置 Tailscale 节点、Headscale 控制服务器、本机识别与 SSH/SFTP 参数",
            symbolName: "globe"
        ),
        .interface: PreferencesPageDescriptor(
            id: .interface,
            title: "界面与浏览",
            subtitle: "设置默认视图、行高密度、动效节奏、排序分组、窗格栏与位置高亮",
            symbolName: "macwindow"
        ),
        .themes: PreferencesPageDescriptor(
            id: .themes,
            title: "主题与字体",
            subtitle: "定制 5 套主题配色预设、明暗材质、界面与终端自定义字体及文件规则着色",
            symbolName: "paintpalette"
        ),
        .terminal: PreferencesPageDescriptor(
            id: .terminal,
            title: "终端",
            subtitle: "配置内置与外部终端呈现方式、登录 Shell、字体字号、命令补全记忆与历史导入",
            symbolName: "terminal"
        ),
        .shortcuts: PreferencesPageDescriptor(
            id: .shortcuts,
            title: "快捷键",
            subtitle: "搜索命令、点击右侧键帽录制自定义快捷键并管理冲突",
            symbolName: "command"
        ),
        .ai: PreferencesPageDescriptor(
            id: .ai,
            title: "AI 与智能",
            subtitle: "控制隐私边界、本机或云端智能引擎、文件语义索引与外部助手接入",
            symbolName: "sparkles"
        ),
        .plugins: PreferencesPageDescriptor(
            id: .plugins,
            title: "插件与社区",
            subtitle: "管理内置与本地安装插件、启停策略、权限声明与 GitHub 开放社区注册表",
            symbolName: "puzzlepiece.extension"
        ),
        .notifications: PreferencesPageDescriptor(
            id: .notifications,
            title: "通知与提醒",
            subtitle: "配置任务完成提示、安装包自动安装、插件智能提醒呈现方式与免打扰时段",
            symbolName: "bell"
        ),
        .developer: PreferencesPageDescriptor(
            id: .developer,
            title: "开发者",
            subtitle: "启用插件热重载开发模式、本地未打包目录调试、WebView 审查器与 MCP 诊断",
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
    public static let entries: [PreferenceSearchEntry] = [
        // 服务中枢
        PreferenceSearchEntry(
            pageID: .serviceHub,
            sectionTitle: "运行总览",
            itemTitle: "本地核心服务状态总览",
            subtitle: "实时查看 AI 语义索引、内置 Tailscale、Gotoo MCP 与插件运行时状态",
            keywords: ["server", "service", "status", "服务", "中枢", "运行状态", "诊断", "插件状态"]
        ),
        PreferenceSearchEntry(
            pageID: .serviceHub,
            sectionTitle: "数据目录与 MCP 诊断",
            itemTitle: "配置与索引数据目录",
            subtitle: "一键在访达打开 Application Support 配置目录与本地语义索引目录",
            keywords: ["application support", "data", "index", "数据目录", "配置目录", "语义索引", "诊断"]
        ),
        PreferenceSearchEntry(
            pageID: .serviceHub,
            sectionTitle: "数据目录与 MCP 诊断",
            itemTitle: "MCP 待审队列与命令行诊断",
            subtitle: "在访达中检查 Ghost-Diff 待审 JSON 并复制 Gotoo MCP stdio 配置",
            keywords: ["mcp", "stdio", "ghost-diff", "pending", "待审", "诊断", "命令行"]
        ),

        // 分区 1：通用
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "系统集成与默认文件管理",
            itemTitle: "设为默认文件管理 App",
            subtitle: "同步配置全局 NSFileViewer 与文件夹默认打开方式，或恢复访达",
            keywords: ["general", "finder", "default", "访达", "默认文件管理器"]
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "操作与冲突策略",
            itemTitle: "悬停工具栏与底栏按钮自动展开菜单",
            subtitle: "控制工作区、排序、布局、主题、终端与任务队列按钮是否支持悬停自动弹出功能菜单",
            keywords: ["hover", "menu", "toolbar", "statusbar", "悬停", "菜单", "工具栏", "状态栏", "底栏"]
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "操作与冲突策略",
            itemTitle: "删除确认、拖拽移动与冲突处理",
            subtitle: "配置移到废纸篓弹窗确认、同磁盘移动、同名冲突策略",
            keywords: ["delete", "trash", "conflict", "删除", "废纸篓", "冲突", "拖拽"]
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "操作与冲突策略",
            itemTitle: "双击压缩包时在当前窗格内联浏览",
            subtitle: "控制双击 .zip / .tar / .7z / .rar 归档时是在窗格内以只读虚拟目录打开，还是交由系统归档工具",
            keywords: ["archive", "zip", "tar", "7z", "rar", "inline", "压缩包", "归档", "内联", "解压"]
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "安装包自动安装（DMG / ZIP / App）",
            itemTitle: "自动打开安装包并复制到「应用程序」",
            subtitle: "自动挂载 .dmg 复制 .app 并在完成后自动推出磁盘镜像",
            keywords: ["dmg", "zip", "app", "installer", "安装包", "自动安装", "推出"]
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "暂存架自动化",
            itemTitle: "下载目录新内容自动进入暂存架",
            subtitle: "配置隐藏倒计时、超时移出时长、智能归类策略与监控目录",
            keywords: ["stash", "downloads", "暂存架", "下载", "自动归类"]
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "任务队列与编辑器集成",
            itemTitle: "并发任务上限与默认编辑器应用",
            subtitle: "设置同时传输/压缩任务数及「在编辑器中打开」目标 .app",
            keywords: ["task", "queue", "editor", "vscode", "并发", "编辑器"]
        ),
        PreferenceSearchEntry(
            pageID: .general,
            sectionTitle: "无障碍语音播报",
            itemTitle: "播报非必要后台状态更新（VoiceOver）",
            subtitle: "控制是否静音目录简报、任务中间进度与后台低优先级语音播报",
            keywords: ["accessibility", "voiceover", "无障碍", "语音", "播报"]
        ),

        // 分区 1：位置与工作区
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: "侧栏分组显示与隐藏",
            itemTitle: "隐藏或显示侧栏「远程服务器」「Tailscale」分组",
            subtitle: "控制左侧边栏远程服务器、Tailscale、云端存储与磁盘卷分组的显示与隐藏",
            keywords: ["隐藏", "显示", "侧栏", "侧边栏", "远程服务器", "tailscale", "云端存储", "磁盘卷", "sidebar", "hide", "remote"]
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: "云端存储与远程连接",
            itemTitle: "云端网盘账号与远程文件服务器",
            subtitle: "管理 Google Drive / 123云盘账号及 SFTP / WebDAV 服务器",
            keywords: ["cloud", "google drive", "123", "sftp", "webdav", "云盘", "服务器"]
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: "工作区、书签与历史",
            itemTitle: "工作区、标签页组与最近访问历史",
            subtitle: "查看工作区/书签统计或清空最近访问路径记录",
            keywords: ["workspace", "bookmark", "recent", "工作区", "书签", "最近访问"]
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: "文件列表隐藏规则",
            itemTitle: "自定义隐藏通配符",
            subtitle: "支持 * 与 ? 通配符屏蔽临时文件或构建产物",
            keywords: ["hidden", "ignore", "pattern", "隐藏", "通配符"]
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: "新建文件模板（支持 $date(yyyy-MM-dd) 变量）",
            itemTitle: "管理新建文件模板",
            subtitle: "自定义右键新建文件名模板与脚本可执行权限",
            keywords: ["template", "new file", "新建", "模板"]
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: "快捷启动项（支持 $folder / $file / $stash_items 变量）",
            itemTitle: "自定义快捷启动命令与外部工具",
            subtitle: "绑定 Shell 命令或外部应用快速处理选中文件与目录",
            keywords: ["quick launch", "script", "快捷启动", "脚本"]
        ),
        PreferenceSearchEntry(
            pageID: .locations,
            sectionTitle: "配置备份与迁移",
            itemTitle: "JSON 配置档案导出与恢复",
            subtitle: "导出或导入外观、快捷键与工作区设置备份",
            keywords: ["backup", "export", "import", "json", "备份", "导出", "导入", "迁移"]
        ),

        // 分区 1：远程主机
        PreferenceSearchEntry(
            pageID: .remoteHosts,
            sectionTitle: "Tailscale 状态与连接模式",
            itemTitle: "Tailscale 运行状态与连接模式",
            subtitle: "切换自动、内置或系统 Tailscale 连接模式并查看当前运行状态",
            keywords: ["remote", "tailscale", "tsnet", "vpn", "远程主机", "组网"]
        ),
        PreferenceSearchEntry(
            pageID: .remoteHosts,
            sectionTitle: "内置 Tailscale 服务（不依赖独立 Tailscale.app）",
            itemTitle: "节点主机名、Headscale URL 与 Auth Key 注册",
            subtitle: "启用内置 Tailnet 节点、出站隧道、ACL 标签与免密注册",
            keywords: ["headscale", "hostname", "auth key", "acl", "内置服务", "节点"]
        ),
        PreferenceSearchEntry(
            pageID: .remoteHosts,
            sectionTitle: "本机与远程识别、系统客户端与 SSH",
            itemTitle: "本机过滤与 SSH 参数",
            subtitle: "自动过滤本机与 Colima/Lima 本地 VM、配置默认 SSH 用户名与 ~/.ssh/config 读取",
            keywords: ["ssh", "sftp", "ssh config", "username", "主机", "用户名", "本机"]
        ),

        // 分区 2：界面与浏览
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: "默认视图与节奏",
            itemTitle: "默认视图模式、列表密度与界面动效",
            subtitle: "控制新建窗格初始视图、紧凑/舒适/宽松密度与动效档位",
            keywords: ["interface", "view", "density", "motion", "视图", "密度", "动效"]
        ),
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: "排序与分组",
            itemTitle: "全局默认排序、分组与目录独立记忆",
            subtitle: "配置名称/修改时间/大小排序、文件夹置顶与按文件夹记住排序",
            keywords: ["sort", "group", "folder", "排序", "分组", "文件夹置顶"]
        ),
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: "文件列表与窗格栏",
            itemTitle: "隐藏文件、扩展名与自动列宽",
            subtitle: "控制点文件显示、扩展名展示与窄窗格自动隐藏次要列",
            keywords: ["extension", "column", "扩展名", "列头"]
        ),
        PreferenceSearchEntry(
            pageID: .interface,
            sectionTitle: "位置高亮与容量展示",
            itemTitle: "位置高亮样式与磁盘容量条",
            subtitle: "控制外接与云端窗格高亮边框样式及磁盘容量可视化风格",
            keywords: ["volumes", "space", "磁盘", "空间", "高亮", "容量"]
        ),

        // 分区 2：主题与字体
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: "主题预设",
            itemTitle: "5 套主题配色预设",
            subtitle: "在北欧冷灰、经典纸面、深海极夜等主题间切换",
            keywords: ["theme", "preset", "color", "主题", "配色", "色卡"]
        ),
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: "外观与材质",
            itemTitle: "浅色 / 深色 / 跟随系统与毛玻璃质感",
            subtitle: "配置系统外观同步及命令面板/审批浮层 Liquid Glass 效果",
            keywords: ["dark", "light", "appearance", "liquid glass", "暗色", "浅色", "毛玻璃"]
        ),
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: "字体自定义",
            itemTitle: "界面字体与终端字体选择（含实时预览）",
            subtitle: "自由选择系统已安装字体作为界面字体或等宽终端字体",
            keywords: ["font", "typography", "monospace", "字体", "界面字体", "终端字体", "等宽"]
        ),
        PreferenceSearchEntry(
            pageID: .themes,
            sectionTitle: "文件规则着色（仅列表视图）",
            itemTitle: "按扩展名或修改时间着色文件和文件夹",
            subtitle: "管理并新增文件列表颜色高亮规则",
            keywords: ["coloring", "rule", "highlight", "着色", "颜色规则"]
        ),

        // 分区 3：终端
        PreferenceSearchEntry(
            pageID: .terminal,
            sectionTitle: "终端集成与自定义",
            itemTitle: "终端呈现方式、Shell、跟随目录、字体大小与光标闪烁",
            subtitle: "选择内置右栏终端、外部终端应用或自定义启动命令，控制光标闪烁与字体",
            keywords: ["terminal", "shell", "zsh", "bash", "iterm", "ghostty", "cursor", "blink", "终端", "字号", "光标", "闪烁"]
        ),
        PreferenceSearchEntry(
            pageID: .terminal,
            sectionTitle: "命令记忆与自动补全",
            itemTitle: "终端幽灵补全、候选浮层与 Shell 历史导入",
            subtitle: "开启命令记忆补全、读取 ~/.zsh_history 或清空本地记忆库",
            keywords: ["autocomplete", "history", "memory", "自动补全", "命令记忆", "历史"]
        ),

        // 分区 3：快捷键
        PreferenceSearchEntry(
            pageID: .shortcuts,
            sectionTitle: "快捷键编辑器",
            itemTitle: "自定义命令快捷键与冲突管理",
            subtitle: "搜索并点击录制任意动作的快捷键，支持一键全部恢复默认",
            keywords: ["shortcut", "keybinding", "hotkey", "快捷键", "按键", "冲突"]
        ),

        // 分区 3：AI 与智能
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: "隐私边界与推理路由",
            itemTitle: "隐私路由边界与规划推理引擎",
            subtitle: "切换严格本地或授权云端，探测 Apple 端侧智能与本地模型",
            keywords: ["ai", "privacy", "apple intelligence", "本地推理", "隐私"]
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: "本地模型服务",
            itemTitle: "本地模型服务地址与模型名称",
            subtitle: "配置本机运行的 Ollama / MLX 模型服务地址与模型名",
            keywords: ["ollama", "mlx", "lm studio", "local llm", "openai", "本地模型"]
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: "自定义云端模型",
            itemTitle: "自带密钥的云端模型配置（系统钥匙串）",
            subtitle: "配置自定义云端服务地址、模型名与安全托管的访问密钥",
            keywords: ["byok", "openai", "api key", "keychain", "云端模型", "密钥"]
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: "目录智能摘要与本地索引",
            itemTitle: "目录智能摘要条、后台本地索引与屏蔽规则",
            subtitle: "管理本机全文与图片内容索引库，以及不参与分析的隐私路径",
            keywords: ["semantic", "index", "fts5", "sqlite", "vision", "ocr", "brief", "语义索引", "摘要", "屏蔽"]
        ),
        PreferenceSearchEntry(
            pageID: .ai,
            sectionTitle: "外部 AI 助手接入",
            itemTitle: "复制外部 AI 助手连接配置",
            subtitle: "生成适用于 Claude、Codex 等外部助手的安全连接配置",
            keywords: ["mcp", "stdio", "agent", "claude", "codex", "antigravity", "json", "oauth"]
        ),

        // 分区 3：插件与社区
        PreferenceSearchEntry(
            pageID: .plugins,
            sectionTitle: "插件系统与本地目录",
            itemTitle: "启用 Gotoo 插件系统与安装本地插件",
            subtitle: "管理插件总开关、社区源策略、本地插件安装与已加载插件启停",
            keywords: ["plugin", "extension", "calculator", "soulver", "插件", "扩展", "计算器", "灵算", "社区", "安装"]
        ),
        PreferenceSearchEntry(
            pageID: .plugins,
            sectionTitle: "已加载插件",
            itemTitle: "已加载插件列表与权限管理",
            subtitle: "查看内置、已安装与本地开发插件的版本、槽位与权限声明，并控制启停或卸载",
            keywords: ["plugin", "installed", "builtin", "permission", "calculator", "插件列表", "内置", "权限", "卸载", "计算器"]
        ),
        PreferenceSearchEntry(
            pageID: .plugins,
            sectionTitle: "GitHub 开放社区源",
            itemTitle: "社区注册表 URL (registry.json)",
            subtitle: "配置社区插件索引来源，支持一键恢复 Gotoo 官方开放社区源",
            keywords: ["github", "registry", "community", "store", "市场", "注册表", "社区源"]
        ),

        // 分区 3：通知与提醒
        PreferenceSearchEntry(
            pageID: .notifications,
            sectionTitle: "文件与任务通知",
            itemTitle: "文件任务完成与自动安装通知",
            subtitle: "控制批量传输完成与安装包自动安装结束后的系统通知提示",
            keywords: ["notification", "alert", "任务通知", "提醒"]
        ),
        PreferenceSearchEntry(
            pageID: .notifications,
            sectionTitle: "插件智能提醒路由",
            itemTitle: "允许插件发送定时与智能提醒及呈现方式",
            subtitle: "控制插件提醒通道（角色气泡、系统通知中心或静默角标）",
            keywords: ["reminder", "plugin", "bubble", "water", "stand", "todo", "插件提醒", "气泡", "喝水", "起身", "待办"]
        ),
        PreferenceSearchEntry(
            pageID: .notifications,
            sectionTitle: "免打扰时段",
            itemTitle: "免打扰开启与起止时间",
            subtitle: "在指定夜间或专注时段自动静音非紧急提醒",
            keywords: ["quiet", "dnd", "focus", "免打扰", "静音"]
        ),

        // 分区 4：开发者
        PreferenceSearchEntry(
            pageID: .developer,
            sectionTitle: "插件开发与调试",
            itemTitle: "开发者模式、WebView 审查器与详细日志",
            subtitle: "启用本地未打包插件热重载、Inspect Element 与运行时日志诊断",
            keywords: ["developer", "debug", "webview", "inspect", "hot reload", "开发者", "调试", "热重载", "审查器"]
        ),
        PreferenceSearchEntry(
            pageID: .developer,
            sectionTitle: "本地开发插件目录（热重载调试）",
            itemTitle: "挂载本地插件工程目录与立即重载",
            subtitle: "添加或移除本地未打包插件目录并在文件变更时热重载",
            keywords: ["dev plugin", "local plugin", "开发目录", "本地插件", "热重载"]
        ),
        PreferenceSearchEntry(
            pageID: .developer,
            sectionTitle: "数据目录与 MCP 诊断",
            itemTitle: "配置、插件数据、索引与 MCP 诊断",
            subtitle: "一键在访达打开配置/插件/插件数据/索引/MCP 待审目录并复制 MCP stdio 配置",
            keywords: ["application support", "mcp", "stdio", "data", "插件目录", "插件数据", "数据目录", "诊断"]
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
    public var statusSummaryText: String = "本地服务就绪" {
        didSet {
            statusLabel.stringValue = statusSummaryText
            toolTip = "服务中枢 · \(statusSummaryText)\n点击查看 AI 索引、Tailscale、MCP、插件运行时与本地数据诊断"
            if statusSummaryText != oldValue {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }
    }

    public let iconView = GotooCenteredSymbolView(
        symbol: PreferencesPageID.serviceHub.symbolName,
        pointSize: 16.0,
        weight: .medium,
        accessibilityLabel: "服务中枢"
    )
    public let statusIndicatorView = GotooCenteredSymbolView(
        symbol: "circle.fill",
        pointSize: 5.5,
        weight: .regular,
        accessibilityLabel: "服务状态"
    )
    private let titleLabel = NSTextField.gotooOpticallyCenteredLabel("服务中枢", font: DesignTokens.fontMedium(13))
    private let statusLabel = NSTextField.gotooOpticallyCenteredLabel("本地服务就绪", font: DesignTokens.fontSmall(11))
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
        toolTip = "服务中枢 · \(statusSummaryText)\n点击查看 AI 索引、Tailscale、MCP 与本地数据诊断"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("服务中枢")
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
        statusIndicatorView.accessibilityLabel = isServiceHealthy ? "服务正常" : "服务异常"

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
