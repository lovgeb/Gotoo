# Gotoo 插件系统架构与开放社区规范（Plugin System & Open Community Spec）

> **定位**：在不牺牲一丝本地文件管理的确定性速度、系统安全边界与零第三方依赖纯净度的前提下，为 **Gotoo** 构建一套**普通开发者用 Web 前端 / JSON 即可上手**、**安全隔离不拖垮主程序**、**基于 GitHub 开放社区零运维分发**的可扩展插件平台。
>
> 本文档既是给产品与非插件开发者的**通俗概念导览**，也是下一阶段（P1 → P3）直接落地的**工程规范蓝图**。

---

## 一、给非插件开发者的通俗导览（3 分钟看懂插件系统）

如果你以前没做过插件系统，可以用 **「智能手机系统 + 小组件 + App Store」** 来理解 Gotoo 的插件体系：

| 日常概念 | 在 Gotoo 插件系统里的对应物 | 它的作用是什么？ |
|---|---|---|
| **手机操作系统**（iOS / macOS） | **Gotoo 宿主内核**（`GotooCore` + `GotooAI`） | 提供文件浏览、搜索、多窗格、预览、Ghost-Diff 审批与安全护栏等基础能力 |
| **桌面小组件位 / 锁屏壁纸位** | **界面扩展槽位（Slot）** | 主程序在界面上预先留出的「合法位置」，比如预览区背景层、预览区右下角 / 侧栏左下角伴侣位 |
| **壁纸包 / 桌面小组件** | **插件包（`.gotooplugin`）** | 开发者做好的功能包，比如「治愈系漫画背景」「AI 喝水/待办小助手」 |
| **App 说明书与权限弹窗** | **`manifest.json` + 权限沙盒** | 插件必须事先申报「我叫什么、占哪个槽位、需要哪些权限（如读当前路径、发通知）」，用户同意后才放行 |
| **App Store / Obsidian 插件市场** | **GitHub 开放社区（`gotoo-plugins`）** | 社区开发者把自己写的插件提交到公开 GitHub 仓库，自动体检通过后，所有用户在 Gotoo 设置里就能一键搜索、安装、更新 |

### 为什么不直接用 Swift `.dylib` 原生二进制插件？

很多 macOS 开发者第一反应会问：「Gotoo 本身是纯 Swift 写的，为什么不让第三方直接编译 `.dylib` 动态库加载进来？」答案非常现实：

| 对比维度 | Swift `.dylib` 动态库插件 | Gotoo 三层混合架构（JSON + `WKWebView` + MCP） |
|---|---|---|
| **安全性与稳定性** | 任何一行指针越界或强解包崩溃，**直接闪退整个 Gotoo**，可能中断正在进行的文件传输 | UI 微件运行在 Apple 系统自带 `WKWebView` 独立沙盒进程，微件崩溃**绝不连累主窗口** |
| **macOS 签名与公证** | 加载第三方未签名的二进制 `.dylib` 会被 macOS Gatekeeper / Hardened Runtime 拦截 | 仅加载静态资源、受限 HTML/JS 脚本与外置标准进程，**100% 兼容 Apple 公证签名** |
| **版本兼容成本** | Swift 每次版本升级或内部类改动都会破坏 ABI，导致老插件全部闪退 | 宿主只暴露稳定的 `window.gotoo` JSON 桥接协议，**宿主升级老插件依然稳如泰山** |
| **社区开发者门槛** | 开发者必须装完整 Xcode、配置工程架构、打通用架构包 | 写漫画背景只需 **几张图 + 1 个 JSON**；做 AI 角色/待办只需 **HTML/CSS/JS**；接外部工具只需 **标准 MCP** |
| **依赖纯净度** | 容易引入第三方运行时臃肿包 | **零第三方包依赖**，全部基于系统原生 `Foundation` + `WebKit` + `UserNotifications` |

---

## 二、三层混合插件引擎架构（Zero-Dependency Native Runtime）

```mermaid
flowchart TD
    Host["Gotoo 宿主应用 (AppKit + GotooAI + SettingsStore)"] --> Manager["PluginManager (P1 新增: 校验 / 启停 / 权限沙盒 / 更新)"]

    Manager --> L1["Layer 1: 声明式视觉与背景包 (JSON + PNG/WebP/SVG)"]
    Manager --> L2["Layer 2: WKWebView 沙盒微件 (HTML/CSS/JS/Canvas/Live2D)"]
    Manager --> L3["Layer 3: MCP & 命令扩展 (stdio/HTTP MCP + ⌘K 命令)"]

    L1 --> SlotBG["slot.preview.background (预览区背景画布槽)"]
    L2 <-->|"window.gotoo 强类型桥接 (权限门控)"| Bridge["GotooPluginBridge"]
    L2 --> SlotComp["slot.companion.adaptive (预览区 ↔ 右下角灵动伴侣槽)"]
    L2 --> SlotSide["slot.sidebar.footer (左下角可选停靠槽)"]
    L3 --> MCPHub["Gotoo MCP 聚合中枢 & ⌘K 命令面板"]

    Bridge --> ThemeAPI["主题 / 字体 / 密度感知"]
    Bridge --> ReminderAPI["NotificationSettings & 免打扰调度"]
    Bridge --> AIAPI["AIProviderRouter 轻量问答"]
    Bridge --> Ghost["任何磁盘写操作强制进 Ghost-Diff + PrivacyGuard"]
```

### 三层能力职责分工

1. **Layer 1 — 声明式视觉包（Declarative Visual Pack）**：
   - 不含任何可执行代码，仅通过 `manifest.json` + 静态插画/漫画资源定义外观规则。
   - 由宿主原生 `NSImageView` / Core Animation 直接渲染，**零 WebView 内存占用、零脚本风险**，最适合「治愈系漫画/插画预览背景」。
2. **Layer 2 — 原生 `WKWebView` 沙盒微件（Sandboxed Widget）**：
   - 使用系统内置 `WebKit`，透明背景融入当前 `ResolvedTheme`（自动同步浅色/深色/主题强调色/自定义字体）。
   - **能耗与帧率纪律**：当预览区隐藏、窗口失焦或系统进入低电量模式时，宿主自动向微件派发 `visibilitychange` 与节流事件，暂停多余动画；严格遵循 `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`。
   - **开发者调试友好**：在「偏好设置 → 开发者」开启 `允许 WKWebView 审查器` 后，可直接在微件右键使用 Safari Web Inspector 断点调试。
3. **Layer 3 — MCP 与命令扩展（MCP & Command Extensions）**：
   - 插件可在 `manifest.json` 中声明接入外部 MCP Server（例如本地日历、待办数据库、Notion、天气或团队内部工具）以及向 `⌘K` 命令面板注入快捷动作。
   - **安全铁律**：外部 MCP 工具返回的文件整理建议，绝不允许直接修改用户磁盘，必须统一通过 Gotoo 既有的 `gotoo_propose_file_plan` 通道进入 `GhostDiffWindow` 人工审阅确认。

---

## 三、核心界面扩展槽位 & 预览区右下角灵动布局改造规范

### 3.1 界面扩展槽位清单

| 槽位 ID | 位置与职责 | 适配形态 |
|---|---|---|
| `slot.preview.background` | **预览区背景层**（位于 `PreviewPanelView` 最底层，在空白态/文本卡/QuickLook 之下） | 治愈系漫画、插画、季节风景、柔和纸纹底图 |
| `slot.companion.adaptive` | **预览区灵动伴侣槽**（随预览区是否有内容自动切换居中形态与右下角停靠态） | AI 桌面角色、喝水/起身提醒气泡、快捷待办微卡 |
| `slot.sidebar.footer` | **左侧栏左下角可选停靠槽**（位于 `SidebarView` 底部筛选条上方，可选切换） | 喜欢常驻左下角的迷你 AI 角色头像与提醒角标 |
| `slot.commandPalette.actions` | **`⌘K` 命令面板动作扩展槽** | 快捷唤起「新建待办」「喝水打卡」「切换插画」等指令 |
| `slot.mcp.tools` | **MCP 工具聚合槽** | 向 AI 伴侣与 Gotoo Intent 提供跨软件读写工具 |

### 3.2 「预览区有内容 ↔ 无内容」灵动位移与底部精简重构（重点规范）

针对现有 [PreviewPanelView.swift](../Sources/GotooCore/Views/PreviewPanelView.swift) 的真实结构，在下一期（P1）接入插件槽位时执行以下界面优化：

1. **移除预览区底部冗余操作按钮栏占位**：
   - 当前 `PreviewPanelView` 底部 `actionBar` 包含 `打开 (⌘O)`、`预览 (Space)`、`简介 (⌘I)`、`哈希 (⌥⌘H)`、`查找相似` 五个常驻按钮。
   - 打开、快速查看、显示简介均为 macOS 用户早已熟知的快捷键（`⌘O` / `Space` / `⌘I`）及右键菜单高频动作，**在 P1 改造中移除底部 `openBtn` / `qlBtn` / `infoBtn` 常驻按钮占位**；高频进阶工具（计算哈希、查找相似文件）可收束至面板右上角极轻图标或保留右键菜单入口，将整个**预览区底部及右下角完整释放**。
2. **灵动自适应布局双态转换**：
   - **状态 A — 未选择文件（空态）**：
     - 治愈系漫画/插画背景以高清晰度铺满预览画布，随 `AppearanceMode` 自动切换昼/夜版插画，仅在文字区域衬托轻微柔光保证可读性；
     - AI 角色伴侣在预览区中央舒适展示（例如 `120 × 120pt` 角色立绘 + 温和问候语 / 今日待办摘要 / 喝水倒计时胶囊）。
   - **状态 B — 选中文件或目录（有内容态）**：
     - 治愈系背景自动平滑降低透明度（例如叠加主题色半透明蒙版 `alpha: 0.78–0.88`，可在插件设置调节），确保 QuickLook 缩略图、代码文本与元信息卡达到高对比度护眼标准；
     - AI 角色跟随 `AppState.shared.settings.motionSpeed` 弹性过渡（若开启系统 `Reduce Motion` 则直接无动画切换），平滑缩小并**位移停靠至预览窗格右下角**（如 `56 × 56pt` 悬浮小挂件，带轻量提醒角标）；
     - 鼠标悬停或点击右下角角色时，在角色上方弹出轻量气泡/待办浮层，不打断当前文件检查与标签编辑。

```text
  【状态 A：未选中文件（空态）】               【状态 B：选中文件（有内容态）】
┌───────────────────────────────┐         ┌───────────────────────────────┐
│                               │         │ [图标] report.pdf        [⋮] │
│     (治愈系漫画/插画完整铺底)   │         │ ┌───────────────────────────┐ │
│                               │         │ │                           │ │
│         ╭───────────╮         │         │ │   QuickLook / 代码预览     │ │
│         │  AI 角色   │         │  选中   │ │   (背景已柔和淡化至底纹)    │ │
│         │  居中陪伴   │         │ ─────▶  │ │                           │ │
│         ╰───────────╯         │         │ └───────────────────────────┘ │
│      「记得喝口温水呀 ☕」      │  位移   │ ┌───────────────────────────┐ │
│     [ 待办 2 项 ]  [ 休息 ]    │         │ │ 类型 · 大小 · 修改时间 · 路径│ │
│                               │         │ └───────────────────────────┘ │
│                               │         │ ● ● ● ● ● ● ● 清除    (🤖💬) │
└───────────────────────────────┘         └──────────────────────┬────────┘
                                                                 └─ 移除底部冗余「打开/预览/简介」按钮后，
                                                                    AI 伴侣优雅停靠预览窗格右下角
```

---

## 四、`.gotooplugin` 包规范、`manifest.json` Schema 与 `window.gotoo` Bridge API

### 4.1 安装目录与包结构

所有已安装插件存放于 `SettingsStore.defaultPluginsDirectory`：

```text
~/Library/Application Support/Gotoo/Plugins/
└── com.example.gotoo-companion/
    ├── manifest.json              # 插件唯一清单与能力声明（必需）
    ├── icon.png                   # 商店与列表图标（推荐 128×128 PNG）
    ├── ui/                        # Layer 2 WKWebView 入口资源（可选）
    │   ├── index.html
    │   ├── companion.js
    │   └── style.css
    ├── assets/                    # Layer 1 背景画稿或角色立绘/贴纸（可选）
    │   ├── day-comic.webp
    │   └── night-comic.webp
    └── locales/                   # 本地化文案（可选）
        └── zh-Hans.json
```

开发阶段无需打包，直接在 **「偏好设置 → 开发者 → 本地开发插件目录」** 添加工程目录路径即可热重载调试。

### 4.2 `manifest.json` 核心字段规范

```json
{
  "schemaVersion": 1,
  "id": "com.gotoo.companion-starter",
  "name": "Gotoo 伴侣（AI Companion）",
  "version": "1.0.0",
  "minGotooVersion": "1.2.0",
  "author": {
    "name": "Gotoo Community",
    "url": "https://github.com/gotoo-app/gotoo-plugins"
  },
  "description": "支持喝水/起身智能提醒、文件拖拽待办、角色外观自定义与 MCP 工具扩展的桌面伴侣。",
  "kind": ["widget", "mcp"],
  "slots": [
    "slot.companion.adaptive",
    "slot.sidebar.footer",
    "slot.commandPalette.actions"
  ],
  "widget": {
    "entry": "ui/index.html",
    "emptyStateSize": { "width": 220, "height": 190 },
    "dockedSize": { "width": 56, "height": 56 },
    "supportsDockingToggle": true
  },
  "permissions": [
    "theme.read",
    "workspace.read.metadata",
    "storage.local",
    "reminders.schedule",
    "ai.chat",
    "mcp.invoke"
  ],
  "settingsSchema": [
    {
      "key": "waterIntervalMinutes",
      "type": "number",
      "title": "喝水提醒间隔（分钟）",
      "default": 45,
      "min": 10,
      "max": 240
    },
    {
      "key": "standIntervalMinutes",
      "type": "number",
      "title": "起身活动间隔（分钟）",
      "default": 60,
      "min": 15,
      "max": 240
    },
    {
      "key": "personaTone",
      "type": "enum",
      "title": "性格语气",
      "options": ["gentle", "witty", "minimal"],
      "default": "gentle"
    }
  ]
}
```

### 4.3 权限模型（最小权限 + 永不越权）

| 权限标识 | 说明 | 风险等级 |
|---|---|---|
| `theme.read` | 读取当前主题色板（`accent` / `canvasBackground` / `isDark`）、字体与密度 | 极低（默认静默授予） |
| `workspace.read.metadata` | 读取当前活动路径与选中文件元数据（自动受 `PrivacyGuard` 过滤敏感文件） | 中（安装时明确提示） |
| `storage.local` | 在 `~/Library/Application Support/Gotoo/PluginData/<plugin-id>/` 读写插件专属 JSON/待办数据 | 低 |
| `reminders.schedule` | 注册或触发提醒；呈现方式与免打扰完全受 `NotificationSettings` 管控 | 低 |
| `ai.chat` | 通过 Gotoo 已配置的 `AIProviderRouter`（端侧/本地 Ollama/BYOK）发起受限轻量文本问答 | 中 |
| `mcp.invoke` | 调用已授权的外部 MCP 工具；任何文件写操作仍只能生成 `AIActionPlan` 送入 Ghost-Diff | 中高 |
| `network.outbound` | 微件发起外部网络请求（仅限声明的 HTTPS 域名白名单） | 高（显著警示） |

> **安全红线**：插件系统中**不存在**「静默删除/修改用户本地磁盘文件」的权限。任何试图修改用户文件系统的动作，只能提交结构化提案并拉起 Gotoo 原生 `GhostDiffWindow` 由用户亲自按键确认。

### 4.4 `window.gotoo` Bridge API（TypeScript 声明参考）

```ts
export interface GotooPluginBridge {
  readonly pluginId: string;
  readonly version: string;

  theme: {
    getCurrent(): Promise<{
      isDark: boolean;
      accentHex: string;
      surfaceHex: string;
      inkPrimaryHex: string;
      motionSpeed: "snappy" | "natural" | "off";
      reduceMotion: boolean;
    }>;
    onChange(cb: (theme: unknown) => void): () => void;
  };

  layout: {
    getSlotState(): Promise<{
      slot: "slot.companion.adaptive" | "slot.sidebar.footer";
      mode: "emptyHero" | "dockedCorner";
    }>;
    onSlotStateChange(cb: (state: { mode: "emptyHero" | "dockedCorner" }) => void): () => void;
    requestPopoverResize(width: number, height: number): void;
  };

  workspace: {
    getActiveSelection(): Promise<{
      activeDirectory: string;
      selectedFiles: Array<{ name: string; path: string; isDirectory: boolean; kind: string }>;
    }>;
    revealInGotoo(path: string): Promise<void>;
    proposeFilePlan(plan: { title: string; summary: string; operations: unknown[] }): Promise<void>;
  };

  storage: {
    get<T = unknown>(key: string): Promise<T | null>;
    set(key: string, value: unknown): Promise<void>;
  };

  reminders: {
    notify(payload: { title: string; body: string; urgent?: boolean }): Promise<{ delivered: boolean; reason?: string }>;
    getPolicy(): Promise<{ allowPluginReminders: boolean; style: string; inQuietHours: boolean }>;
  };

  ai: {
    complete(prompt: string, opts?: { maxTokens?: number }): Promise<{ text: string; provider: string }>;
  };

  mcp: {
    listTools(): Promise<Array<{ server: string; name: string; description: string }>>;
    callTool(server: string, tool: string, args: Record<string, unknown>): Promise<unknown>;
  };
}
```

---

## 五、GitHub 开放社区架构与开发者上传发布流程

对标 **Obsidian Community Plugins / Raycast Extensions** 模式，采用 **零运维成本的 GitHub 开放社区机制**，无需自建服务器与账号体系，开发者与用户均享最高透明度。

### 5.1 社区仓库结构（`gotoo-app/gotoo-plugins`）

```text
gotoo-plugins/
├── plugins.json                  # 社区人工/PR 维护的插件源条目列表
├── registry.json                 # GitHub Actions 自动编译生成的客户端索引（含 SHA-256）
├── schemas/
│   └── plugin-entry.schema.json  # PR 自动校验用 Schema
└── .github/workflows/
    ├── pr-check.yml              # PR 自动安检（下载校验、SHA-256、静态扫描、体积检查）
    └── build-registry.yml        # 合并后自动生成 registry.json 并部署 GitHub Pages 展示页
```

客户端默认索引源配置在 `UserSettings.pluginSystem.registryURL`：
`https://raw.githubusercontent.com/gotoo-app/gotoo-plugins/main/registry.json`（用户可在 **设置 → 插件与社区** 替换为自建镜像或企业内网源）。

### 5.2 `registry.json` 索引条目格式

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-12-12T10:00:00Z",
  "plugins": [
    {
      "id": "com.gotoo.healing-canvas",
      "name": "治愈画廊 (Healing Canvas)",
      "summary": "为预览区带来温暖治愈系漫画与插画背景，随明暗外观昼夜切换并自动护眼淡化。",
      "author": "Gotoo Community",
      "repo": "gotoo-app/plugin-healing-canvas",
      "categories": ["visual", "healing"],
      "screenshots": ["https://raw.githubusercontent.com/.../preview.png"],
      "latestVersion": "1.0.0",
      "downloadURL": "https://github.com/.../releases/download/v1.0.0/healing-canvas-1.0.0.gotooplugin.zip",
      "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "permissions": ["theme.read", "storage.local"],
      "minGotooVersion": "1.2.0",
      "verified": true
    }
  ]
}
```

### 5.3 开发者 4 步上传发布闭环

```mermaid
flowchart LR
    S1["1. 模板创建工程: manifest.json + ui/ + assets/"] --> S2["2. 本地挂载热重载: 设置 → 开发者 → 添加本地目录"]
    S2 --> S3["3. 发布 GitHub Release: 上传 *.gotooplugin.zip"]
    S3 --> S4["4. 提交 PR 至 gotoo-plugins: 登记仓库、版本号与 SHA-256"]
    S4 --> CI["GitHub Actions 自动安检: Schema · SHA-256 · 体积 · 危险API扫描"]
    CI -->|"Merge"| Pub["自动刷新 registry.json: 全球用户 App 内一键搜装与更新"]
```

### 5.4 客户端下载与解压安全防线

1. **HTTPS 强制校验**：仅允许从 `https://`（或明确在开发者模式挂载的本地目录）下载安装。
2. **SHA-256 逐字节核验**：下载完成先比对 `registry.json` 中的 `sha256`，不匹配直接丢弃并告警。
3. **防路径穿越解压**：直接复用 Gotoo 已有经过回归验证的 `ArchiveBrowseService.validateSafeExtraction(of:to:)`，拒绝一切 `../` Zip-Slip 与逃逸符号链接。
4. **安装前权限明示**：向用户展示权限清单与插件声明的槽位，点击确认后方才启用。

---

## 六、两大首批旗舰示范插件蓝图

### 6.1 示范插件 A：治愈画廊（Healing Canvas）

- **接入层**：Layer 1 声明式视觉包（可选附带轻量 Layer 2 设置面板）。
- **核心能力**：
  1. **内置昼夜治愈画集**：浅色模式下呈现暖光手绘咖啡屋/森林风漫画背景；切换深色模式自动过渡为星空灯火/夜读插画。
  2. **自适应对比度护眼**：未选文件时全幅清晰展示；选中任意文件进入预览检查器时，背景平滑降透并叠加柔和磨砂层（强度可调 `10% - 90%`），代码、PDF 与图像预览零干扰。
  3. **用户自有插画导入**：支持指定本地文件夹，随机或按时段轮换自己喜欢的动漫/治愈系图片。

### 6.2 示范插件 B：Gotoo 伴侣（AI Companion）

- **接入层**：Layer 2 `WKWebView` 沙盒微件 + Layer 3 MCP 扩展，覆盖用户期望的全部四项增值体验：
  1. **智能提醒（起身 / 喝水 / 护眼）**：
     - 独立后台计时与工作会话活跃度感知（操作文件时计时，离开电脑自动暂停）；
     - 触发提醒时，自动读取 **「偏好设置 → 通知与提醒」** 的策略：免打扰时段内静默，正常时段按用户选择的「角色气泡 + 系统通知 / 仅角色气泡 / 仅系统通知 / 仅角标」温和提示，点击「已喝水 💧」累计今日达成次数。
  2. **轻量待办（Todo + 文件关联）**：
     - 选中空态预览区直接展示今日待办卡片；在有内容态下点击右下角角色弹出紧凑待办列表；
     - 支持**将 Gotoo 里的文件直接拖拽到 AI 角色身上**，自动生成带 `file://` 路径的超链接待办（如 `📄 整理 Q4 合同归档.pdf`），点击待办即在 Gotoo 当前窗格定位并高亮该文件。
  3. **情绪价值（趣味展示 & 角色自定义）**：
     - **自定义外观**：支持一键切换内置治愈系宠物/极简几何精灵，或直接拖入用户自己的 PNG/GIF/SVG 立绘；
     - **性格与互动**：根据完成批量整理、清空废纸篓、深夜加班等上下文触发细腻鼓励台词与表情反馈；支持在「偏好设置」中一键开关或切至左下角/静默隐藏。
  4. **MCP 扩展接入**：
     - 伴侣气泡支持快捷 `@工具` 或配置外部 MCP Server（如读取今日系统日历日程、写入 Obsidian/Apple Notes 每日摘要、查询构建状态），让文件管理自然连接外部工作流；所有涉及修改磁盘文件的操作仍强制通过 `GhostDiffWindow` 审批。

---

## 七、分阶段工程落地路线图（P0 → P3）

| 阶段 | 核心目标 | 涉及模块与关键交付 | 验收标准 |
|---|---|---|---|
| **P0（本期已交付）** | 信息架构与规范定稿 | Rex 风格设置分区重构（含服务中枢 / 插件与社区 / 通知与提醒 / 开发者真实配置持久化）+ `docs/plugin-architecture-spec.md` | `swift test` 全绿，`@2x` 光学居中回归通过，新旧设置零丢失 |
| **P1（下期核心）** | 插件引擎内核与界面插槽 | 新增 `Sources/GotooPlugins/` (`PluginManifest`, `PluginManager`, `PluginWebViewHost`, `PluginBridgeHandler`, `PluginRegistryClient`)；重构 `PreviewPanelView` 移除底部冗余按钮占位并落地 `slot.preview.background` 与 `slot.companion.adaptive`；「插件与社区」页接入市场卡片与一键安装/更新 | 安装本地与社区测试插件无闪退；空态居中↔有内容位移右下角丝滑无重叠；Zip-Slip 与 SHA-256 校验单测通过 |
| **P2（示范插件）** | 首批高感知生态闭环 | 交付官方首批两款示范插件：**治愈画廊** + **Gotoo 伴侣（喝水起身提醒/拖拽待办/角色自定义/MCP 扩展）** | 浅/深色切换、免打扰时段、拖拽文件建待办、外部 MCP 调用全链路闭环 |
| **P3（开放社区）** | 生态上线 | 开源 `gotoo-app/gotoo-plugins` 仓库、上线 PR 自动安检 GitHub Actions 与 `create-gotoo-plugin` 模板脚手架 | 外部开发者按文档 10 分钟内完成首款插件从本地热重载到 PR 上架全流程 |
