# Gotoo Next (v0.3 → v1.0)：前卫 AI 原生本地文件工作台研究与开发规划

> **战略定位**：在不牺牲一丝本地掌控感与确定性速度的前提下，将 **Gotoo**（多窗格效率文件管理内核 × 克制分层原生美学）演进为 **「零锁死的后文件系统智能工作台（Post-Filesystem Tactile Workbench）」**——磁盘上依然是干净透明的 macOS APFS 文件夹，之上则是多模态语义理解、Ghost-Diff 可审批重构、第五空间语义视图，以及面向 Agent 时代的本地 MCP 中枢。

---

## 一、研究背景与现有基座评估

### 1.1 Gotoo v0.2 已验证的工程资产

与市面上绝大多数「先写了个 AI 外壳、却不会做文件管理」的轻量工具截然不同，Gotoo 已经拥有一套完整、零第三方依赖、纯 Swift 6 + AppKit 打造的工业级桌面底座（详见 [README.md](../README.md) 与 [Package.swift](../Package.swift)）：

| 已有底座模块 | 已落地能力 | 对未来 AI 演进的战略价值 |
|---|---|---|
| [DesignTokens.swift](../Sources/GotooCore/Design/DesignTokens.swift) | 5 套三层语义主题 × 浅/深/跟随系统、0.5pt 极细分隔线、三层低 alpha 状态派生、3 档密度与动效、Reduce Motion 遵循 | 保证 AI 能力以「克制、隐形、与原生材质同频」的质感融入界面，而不是粗糙套壳 |
| [FileBrowserView.swift](../Sources/GotooCore/Views/FileBrowserView.swift) & 四视图 | 列表 / 图标 / 画廊 / Miller 分栏四视图 + `/` 行内零 I/O 筛选 + `1/2/4` 多窗格 + 同步浏览 + 暂存架 Stash Shelf | 为 AI 整理后的跨目录校验、多选暂存与第 5 视图 `⌘5` 提供成熟的多窗格容器 |
| [SearchService.swift](../Sources/GotooCore/Services/SearchService.swift) & [CommandPaletteView.swift](../Sources/GotooCore/Views/CommandPaletteView.swift) | 查询语法解析、递归搜索、`NSMetadataQuery` 会话、`⌘K` 命令面板（Go to Anything） | 天然的 **Intent Omnibar（意图万能栏）** 与混合语义检索入口，无需新增冗余浮窗 |
| [FileService.swift](../Sources/GotooCore/Services/FileService.swift) & [TaskQueue.swift](../Sources/GotooCore/Services/TaskQueue.swift) | 256KB 流式逐字节复制、冲突对比解决窗、6 算法哈希、Finder 备注 xattr、POSIX 权限、可取消并发队列 | AI 生成的批量移动/重命名/去重计划，可直接复用到 **受控事务执行管线** 与冲突弹窗 |
| [ImageToolsService.swift](../Sources/GotooCore/Services/ImageToolsService.swift) & [BatchRenameWindow.swift](../Sources/GotooCore/Views/BatchRenameWindow.swift) | 硬件加速图像元数据/转换缩放、多模式批量重命名 + 重名检测 + [RenamePresetStore.swift](../Sources/GotooCore/Services/RenamePresetStore.swift) | 为「视觉近似去重」与「AI 语义重命名模板」提供直接的扩展界面与冲突护栏 |
| [DirectoryWatcher.swift](../Sources/GotooCore/Services/DirectoryWatcher.swift) & [UndoService.swift](../Sources/GotooCore/Services/UndoService.swift) | GCD 目录监听、单会话 Undo/Redo 栈 | 分别演进为 **Auto-Inbox 智能收件箱守护引擎** 与 **SQLite 持久化时间旅行事务日志** |
| [NetworkService.swift](../Sources/GotooCore/Services/NetworkService.swift) | WebDAV/SFTP 客户端 + 系统钥匙串凭据管理 `KeychainHelper` | `KeychainHelper` 可直接复用安全托管可选云端/BYOK API Key，远程挂载也纳入统一工作台 |

### 1.2 行业格局与竞品深度对比（2025–2026）

通过对 2025–2026 年 macOS AI 文件管理、桌面语义搜索与自动化产品的调研，目前赛道明显分裂为四种不完整的形态：

| 产品 / 范式 | 代表做法 | 核心短板（市场真实痛点） | 对 Gotoo 的启示 |
|---|---|---|---|
| **Sparkle (Every)** | 后台自动监测桌面/下载，按 AI 推断归入受控子文件夹 | 非完整文件浏览器；一旦误分类用户很难在多窗格中对比上下文并批量回滚 | **自动整理必须建立在可见的 Diff 与多窗格对照之上** |
| **LlamaFS** | 本地/Groq LLM 对目录树扫描后一次性生成新树，支持 watch 模式 | 偏开发者 CLI/概念原型；缺乏日常高密度浏览、预览、精细挑选与图形化冲突控制 | 将其「先建议目录拓扑、再确认迁移」思路升级为原生 Ghost-Diff UI |
| **DEVONthink** | 企业级文档数据库、AI 关联识别、智能分类 | **专有库/外部同步包心智沉重**，破坏标准 APFS 路径结构，不利于代码仓库、设计素材直连 | **坚持零锁死（Zero Lock-in）**：文件永远只存在原生普通文件夹里 |
| **Fenn** | Apple Silicon 本地多模态索引（PDF 页/图像/音视频/OCR） | 定位「搜索启动器」而非全能文件管理器；找到文件后仍需切回 Finder 进行后续重操作 | **搜到即操作**：语义搜索结果直接支持暂存、双栏对比、批量重命名与移动 |
| **Raycast AI** | 全局悬浮命令条 + 扩展生态 + 快速指令 | 面对数百个文件的目录整理、可视化去重、空间聚类、权限矩阵仍力不从心 | 学习其毫秒级快捷键响应与「统一入口」交互，拒绝模态弹窗堆砌 |
| **Sortio / Zush / Files Magic AI** | 右键/规则触发轻量 AI 重命名或按类型移动 | 重交互单一、缺少工作区/多标签/暂存架/哈希校验，易与系统自动化割裂 | 把 AI 重命名与整理深度植入 `⌘K`、批量重命名窗与智能收件箱 |
| **TidyMind（Apple MLX 路线）** | 完全基于本地 MLX 视觉-语言模型做离线整理 | 本地大模型体量大（数 GB 下载）、仅覆盖单一整理场景 | 分层推理：**系统内建 `Vision`/`NL`/`FoundationModels` 零下载零等待，大型本地模型可选插拔** |
| **传统规则自动归档工具** | 经典确定性文件夹监听与条件动作树 | 条件树配置繁琐、难理解发票/合同/截图等非结构化语义内容 | **自然语言编译为确定性规则 AST + 惰性 AI 兜底**，兼得低功耗与语义理解力 |

> **核心结论（Gotoo 的不可替代护城河）**：
> 市场上 **没有任何一款产品** 同时具备：① **多窗格确定性重操作能力**、② **高克制原生界面工艺**、③ **零黑盒库的离线多模态智能与事务级回滚**、④ **面向上游 AI Agent（Claude / Codex / Antigravity）的开放视觉审批接口**。这正是 Gotoo Next 的战略切入点。

---

## 二、前卫高端设计哲学与交互语言（Avant-Garde Craft）

要做出「前卫、高端、面向未来」的产品，最容易犯的错误是在传统 Finder 上生硬拼接一个「右栏 AI 聊天机器人 + 炫彩渐变按钮」。Gotoo Next 确立五条不可妥协的设计原则：

### 2.1 原则一：Anti-Chatbox（环境式无声智能）
- **没有常驻 AI 对话框**：文件管理的高频心智是「看、选、比、移、改名」，不是和机器人寒暄。
- **能力隐于现有高频表面**：
  - `⌘K` **Intent Omnibar**：一个输入框同时承接文件跳转、命令执行、自然语言语义搜索、以及目录整理指令。
  - **行内幽灵预览（Inline Ghost Diff）**：AI 重命名与目录重构直接在文件行下方/右侧叠出高对比差异预览，而非吐一段 Markdown 让你自己去改。
  - **克制卡片 digest**：在右侧检查器与目录顶栏折叠条提供单行高信息密度摘要，不抢占文件内容主视线。

### 2.2 原则二：物理目录与语义视图彻底解耦（Zero Lock-in Dual Layer）
- **磁盘真相唯一**：无论 AI 生成了多少主题簇、视觉相似组或语义关系边，**磁盘上的目录树永远只由标准的 APFS 文件与文件夹组成**（索引数据库仅存放在 `~/Library/Application Support/Gotoo/Index/` 作为可随时重建的派生缓存）。
- **投影与物化分离**：用户可在不改动任何文件路径的前提下，通过语义视图按项目、主题或视觉相似度浏览文件；只有当用户显式按下 **「物化为文件夹」** 或 **「审批执行 Plan (`⌘⏎`)」** 时，变更才落盘。

### 2.3 原则三：Diff-First Human-in-the-Loop（Ghost State + Reach Test）
借鉴 Frontier UX 研究中的 **Proposed vs. Executed** 与 **Reach Test** 安全边界原则：
1. **不可变计划对象（`AIActionPlan`）**：任何 AI 建议与外部 MCP Agent 提交的文件整理，首先生成结构化 `AIActionPlan`，绝不直接调用 `FileManager.moveItem` 或删除 API。
2. **Ghost-Diff 审阅画布**：
   - 清晰列出 `原路径 → 目标路径`、操作类型徽章（移动 / 重命名 / 新建目录 / 放入废纸篓 / 打标签）、置信度与简短判断依据（例如 *「OCR 识别到发票日期 2026-08 与供应商 Acme」*）。
   - 每条变更均配有复选框（`Space` 快速勾选/取消）与目标冲突红黄提示，复查成本控制在 3 秒内。
3. **硬权限边界（Reach Test）**：
   - 删除操作 **强制默认「移到废纸篓」**，AI 与外部 Agent 均无权跳过废纸篓执行静默永久删除。
   - **默认阻断高敏凭证路径**（`.ssh`、`.gnupg`、钥匙串、`.env*`、`*secret*`、`id_rsa` 等及用户自定义 `.gotooignore`），既不上传外网模型，也不自动移动改名。

### 2.4 原则四：克制美学与前沿材质演进（Tactile Craft × Selective Liquid Glass）
- **主画布保持高信息信噪比**：列表、图标、Miller 分栏与文字检查器严格延续 [DesignTokens.swift](../Sources/GotooCore/Design/DesignTokens.swift) 的实色/低透明度背景、0.5pt `HairlineView` 与 5 套色板，确保长时间工作眼睛零疲劳。
- **浮层引入选择性 Liquid Glass（经本机 macOS SDK 实测验证）**：
  - 在 `AppKit` 头部 `<AppKit/NSGlassEffectView.h>` 中，Apple 从 **macOS 26.0** 起提供原生 **`NSGlassEffectView`**（含 `contentView`、`cornerRadius`、`tintColor`、`style: .regular / .clear`）及批量合流容器 **`NSGlassEffectContainerView`**（`spacing`），并在 **macOS 27.0** 增加了响应式交互光效属性 **`effectIsInteractive`**。
  - **使用纪律**：仅将 `NSGlassEffectView` 用于 **瞬时浮层与独立悬浮控件**——`⌘K` Intent Omnibar、Ghost-Diff Staging HUD 底部审批条、空间视图浮标工具组、以及悬浮态 Stash Shelf；配合 `#available(macOS 26.0, *)` 封装于 `DesignTokens`，在 macOS 14–15 或系统开启 `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency` 时无缝回退到双层描边高对比实色表面（12pt 圆角 + 0.5px 外描边 + 1px 内高光）。
- **微动效签名**：
  - **Neural Hairline Pulse**：AI 正在后台理解或检索时，顶部仅在工具栏下方亮起 `1.5pt` 极细主题强调色脉动微光线，完成后柔和消隐，杜绝旋转大菊花。
  - **物理阻尼过渡**：Ghost 行出现与确认执行采用弹性阻尼与 Gotoo 三档 `MotionSpeed`（Snappy 0.14s / Natural 0.25s / Off 0s），严格跟随系统「减少动态效果」。

---

## 三、面向未来的六大核心 AI 能力蓝图

```mermaid
flowchart LR
    Input["多源输入与触发：⌘K 意图栏 / ⌘F 搜索 / 目录监听 / MCP Agent"] --> Engine["GotooAI 分层智能内核：Tier0 本地多模态 + Tier1 FoundationModels + Tier2 可选模型"]
    Engine -->|"检索与投影 (只读)"| Search["1. 多模态混合语义检索 · 4. 空间语义视图 ⌘5 & 文件夹简报"]
    Engine -->|"结构化变更建议 (AIActionPlan)"| Diff["2. Ghost-Diff 预演审批画布：置信度 + 冲突检查 + 逐条勾选"]
    Diff -->|"人类确认 ⌘⏎"| Exec["TaskQueue 事务执行 + 冲突对比弹窗"]
    Exec --> Journal["6. TransactionJournal 时间轴：SQLite 前后快照 + 一键批回滚"]
    Journal -.->|"一键撤回整批 AI 操作"| Exec
```

### 能力 1：多模态本地语义检索与混合排序（Local Hybrid Semantic Search）
升级现有 [SearchService.swift](../Sources/GotooCore/Services/SearchService.swift)，在保留原有 `>20MB` / `ext:pdf` / `kind:image` 结构化语法的极速响应基础上，融合内容理解：
- **索引多模态管线**：
  - 纯文本 / Markdown / 代码：按语法段落切块 + 路径与符号权重提取。
  - PDF 文档：`PDFKit` 提取分块文字；若为扫描版无文字层 PDF，自动交由 `Vision` `VNRecognizeTextRequest` 补齐 OCR。
  - 图片与屏幕截图：同时生成 **OCR 文字文本**（截屏里的报错信息、发票金额、对话截图秒搜）与 **视觉语义特征指纹**（`VNGenerateImageFeaturePrintRequest`）。
  - 系统元数据：完整索引 Finder 注释（`kMDItemFinderComment`）、彩色标签、EXIF 相机/时间元数据。
- **零外部库混合检索引擎**：
  - **稀疏关键词召回**：系统 `SQLite FTS5`（BM25，支持路径、文件名、代码标识符、OCR 文本精确命中）。
  - **稠密语义召回**：`NaturalLanguage` `NLContextualEmbedding`（文本语义）+ `Vision` 特征向量，存入 SQLite `BLOB`，通过 `Accelerate` `vDSP` 完成毫秒级批量余弦相似度计算。
  - **RRF（Reciprocal Rank Fusion）融合**：兼顾「记得文件名片断」和「只记得模糊场景（*‘上个月客户发的那份紫色封面方案 PDF’* / *‘带红色报错弹窗的终端截图’*）」。

### 能力 2：Intent Omnibar (`⌘K`) 与 Ghost-Diff 智能整理引擎
升级 [CommandPaletteView.swift](../Sources/GotooCore/Views/CommandPaletteView.swift) 为一体三态工作流：
1. **默认态（毫秒启动）**：动作命令 + 最近路径 + 文件名跳转，零 AI 延迟。
2. **语义检索态（输入描述句）**：实时下沉展示本地混合检索结果，回车打开 / `⇧⏎` 加入暂存架 / `⌘I` 预览。
3. **自然语言意图态（以动词指令或 `>` / `/` 或直接意图句触发）**：
   - 示例指令：
     - *「把 Downloads 里的 PDF 发票按年份和开票方重命名并归入 ~/Documents/Finance」*
     - *「把当前目录三个月未修改的设计草稿挑出来放到 _Archive 文件夹」*
     - *「将暂存架（Stash Shelf）里的文件按所属项目分成子目录」*
   - AI 引擎输出受约束的 `AIActionPlan` → 直接展开 **Ghost-Diff Staging Canvas**：预览每一项移动/重命名/新建目录效果，确认无误后通过 [TaskQueue.swift](../Sources/GotooCore/Services/TaskQueue.swift) 流式执行并自动记入事务日志，**`⌘Z` 一键整体撤回**。

### 能力 3：视觉去重工作室、语义批量重命名与 Living Folder Brief
1. **双层视觉与字节去重工作室**：
   - 基于 [FileService.swift](../Sources/GotooCore/Services/FileService.swift) 已有 6 算法哈希秒查「字节 100% 相同文件」，再叠加 `VNGenerateImageFeaturePrintRequest` 特征距离阈值（可调相似度滑块：`95%` 连拍废片 / `85%` 多分辨率导出 PNG 与 WebP 对比）。
   - 智能标出推荐保留项（最大像素 / 原始 RAW / 最早创建 / 含备注标签），其余勾选进 Ghost-Diff 移入废纸篓。
2. **AI 语义批量重命名**：
   - 在 [BatchRenameWindow.swift](../Sources/GotooCore/Views/BatchRenameWindow.swift) 与 [RenamePresetStore.swift](../Sources/GotooCore/Services/RenamePresetStore.swift) 新增第 8 种模式 **「AI 语义提取（Semantic Pattern）」**。
   - 用户填写目标命名模板（例如 `{date}_{vendor}_{docType}` 或 `{scene}_{subject}_{index}`），模型基于 OCR + EXIF + 原文件名补全占位符并在表格中实时双栏预览前后名称、检测重名冲突。
3. **Living Folder Brief（动态目录简报）**：
   - 在目录浏览区顶部提供极轻量的可折叠单行智能简报栏（可完全关闭），并在 [PreviewPanelView.swift](../Sources/GotooCore/Views/PreviewPanelView.swift) 多选/目录态中提供深度摘要：
   - 例如：*「含 42 份 Figma 导出图、3 份合同 PDF 与 1 个临时安装包 · 本周新增 6 项 · 发现 4 组视觉近似图片（点击查看）」*——**彻底基于本地统计 + 惰性缓存生成，绝不拖慢目录打开速度**。

### 能力 4：第五视图——空间语义聚类与关系星图（Spatial Semantic Canvas `⌘5`）
扩展 [Models.swift](../Sources/GotooCore/Models/Models.swift) 中的 `ViewMode` 增加第 5 种视图模式（`⌘5` 切换），在不移动任何磁盘文件的前提下提供两种可切换视角：
- **Smart Clusters（语义泳道画廊）**：
  - 将当前目录或全工作区混杂的几百个文件自动聚类为可读主题卡片组（例如「发票与报销」「UI 视觉稿」「Swift 模块」「待整理临时包」），每张聚类卡片显示缩略图叠层、数量与一键动作：**「加入暂存架」** 或 **「物化为真实子目录（经 Ghost-Diff）」**。
- **Local Relation Map（局部语义关联图谱）**：
  - 以当前选中文件为中心，连线展示语义最近邻、同一项目关联文档与视觉相似图像；支持 **`⌘+滚轮` 平滑缩放**、空格 Quick Look 与方向键在节点间漫游，专注「发现隐藏关联」而非制造花哨不可用的全盘大蜘蛛网。

### 能力 5：自然语言「智能收件箱」（Auto-Inbox / Declarative Watch Rules）
升级现有 [DirectoryWatcher.swift](../Sources/GotooCore/Services/DirectoryWatcher.swift)，用自然语言规则取代复杂嵌套表单：
- **声明式编写**：用户只需写一句话，例如：
  - *「监控 Downloads，遇到英文发票或收据 PDF 时，读取日期和商户名重命名为 `YYYY-MM-DD_商户_发票.pdf` 并待我确认移动到 `~/Documents/Receipts/YYYY/`」*
  - *「桌面超过 14 天未打开的屏幕截图，每晚建议归档至 `~/Pictures/Screenshots/YYYY-MM`」*
- **编译器式双轨执行（极低耗电）**：
  1. 规则保存时，LLM 先将其**编译为确定性规则 AST**（目录范围 + 扩展名/大小/年龄预过滤 + 目标路径模板）。
  2. 日常文件事件 99% 由确定性预过滤直接拦截，**零模型唤醒、零耗电**；仅当文件精准匹配触发条件且规则需要语义理解时，才在后台队列惰性唤醒本地提取与分类引擎。
  3. 默认进入侧栏 **「AI 收件箱（Pending Inbox）」** 徽章汇总待审批动作，支持「全部通过 / 仅此条跳过 / 转为低风险自动执行 + 可回滚」。

### 能力 6：事务级时间旅行撤销 & Agent 时代开放中枢（Gotoo MCP + App Intents）
1. **工作区操作时间轴（`TransactionJournal`）**：
   - 将 [UndoService.swift](../Sources/GotooCore/Services/UndoService.swift) 从内存单栈升级为 SQLite 持久化的事务日志：无论是一次 AI 归档了 200 个文件，还是外部 Agent 提交了一次目录重构，每一步均记录 `transaction_id`、操作前路径/权限/标签元数据、内容哈希校验，支持跨应用重启随时打开 **「操作时间轴」** 一键整批时间旅行撤回。
2. **内置纯 Swift `Gotoo MCP Server`（面向 Claude / Codex / Cursor / Antigravity）**：
   - 实现标准 **Model Context Protocol (JSON-RPC 2.0 over stdio / 本地 Unix Domain Socket)**，让 AI 编程助手与通用桌面 Agent 拥有「带视觉审批闸门的文件工作台」：
   - 暴露安全工具集：
     - `gotoo.search_semantic`：直接调用 Gotoo 已建好的多模态 OCR + 向量 + FTS5 本地索引秒级定位资料，避免 Agent 盲目全盘 grep。
     - `gotoo.get_workspace_context`：读取用户当前活动窗格路径、选中文件列表与 **Stash Shelf（暂存架）** 内容（人工框选好素材，外部 Agent 瞬间拿到精确上下文！）。
     - `gotoo.propose_file_plan`：外部 Agent 提出目录整理或批量改名计划时，不直接动手删改磁盘，而是**直接唤醒 Gotoo 的 Ghost-Diff Staging Canvas 交由用户一眼审阅并按下 `⌘⏎` 落盘**。
3. **macOS 系统深度融合（`AppIntents` + `CoreSpotlight`）**：
   - 暴露 App Intents 至系统「快捷指令（Shortcuts）」与 Spotlight：「在 Gotoo 中语义搜索…」「打开工作区…」「整理下载目录收件箱」。

---

## 四、纯 Swift 零依赖技术架构与本机 SDK 实测验证

### 4.1 本机环境与 Apple SDK 实测验证事实

规划严格基于在本机（**Apple M1 Max · 32 GB 统一内存 · macOS 27.3 Build 26C5056a · Apple Swift 6.4.2 Command Line Tools**）实际探测通过的系统框架与工具链能力：

| 层级 | 技术组件 / 系统框架 | 实测可用性结论与工程细节 |
|---|---|---|
| **Tier 0：全版本常驻多模态底座**（macOS 14.0+，100% 离线，零第三方库） | `Vision` (`VNRecognizeTextRequest`, `VNGenerateImageFeaturePrintRequest`)、`NaturalLanguage` (`NLContextualEmbedding`, `NLTagger`)、`PDFKit`、`ImageIO`、`Accelerate` (`vDSP`)、`libsqlite3` | 本机系统 `/usr/lib/libsqlite3` 已实测开启 **`ENABLE_FTS5`、`ENABLE_MATH_FUNCTIONS`、`ENABLE_RTREE`**；可直接实现 BM25 全文检索 + Float32 BLOB 向量 + SIMD 余弦相似度，零外部 SQLite 扩展依赖。 |
| **Tier 1：Apple 原生端侧智能**（`macOS 26.0+` / `27.0+`） | `FoundationModels.framework`（及 `27.0+` `_Vision_FoundationModels` / `_CoreSpotlight_FoundationModels`） | SDK swiftinterface 实测包含：`SystemLanguageModel`、`LanguageModelSession`、`Tool<Arguments, Output>`、`DynamicGenerationSchema`、`GenerationSchema`、`GeneratedContent`、`Attachment<ImageAttachmentContent>`、`PrivateCloudComputeLanguageModel`（27.0+），以及 `OCRTool`/`BarcodeReaderTool`（27.0+）。 |
| **关键构建环境避坑发现** | 纯 Apple Command Line Tools 6.4.2 宏插件路径校验 | 实测本机 `/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/` 未自带 `FoundationModelsMacros` 插件；因此 Gotoo 在 `FoundationModels` 封装层 **优先采用运行时 `DynamicGenerationSchema` + `GenerationSchema` + `GeneratedContent`** 约束 JSON 结构化输出，**规避 `@Generable` 宏在无 Xcode 的 CLT 环境下编译受阻**，保证 `./scripts/build-app.sh` 与 `swift test` 在任意环境零障碍构建！ |
| **Tier 2：可插拔本地开源模型 & BYOK** | 纯 Swift `URLSession` SSE 流式客户端 + `KeychainHelper` | 统一抽象 `LLMProvider`，优先支持本机 **`Ollama` / `LM Studio` / `mlx-lm` server（`127.0.0.1`）**，并可选配用户自有密钥的云端 OpenAI / Anthropic / Gemini（兼容旧系统 macOS 14–15 与复杂长上下文推理任务）。 |
| **视觉材质层** | AppKit `NSGlassEffectView` & `NSGlassEffectContainerView` | SDK `<AppKit/NSGlassEffectView.h>` 实测确认：`macOS 26.0+` 可用 `style (.regular/.clear)`、`cornerRadius`、`tintColor`、`contentView`，`macOS 27.0+` 可用 `effectIsInteractive`；封装后仅作用于浮层并自动向 macOS 14–15 及「降低透明度」降级。 |

### 4.2 总体分层架构与核心数据流

```mermaid
flowchart TD
    subgraph UI["UI 层 (Sources/GotooCore/Views & Design)"]
        Omnibar["⌘K Intent Omnibar (NSGlassEffectView / 双层实色表面)"]
        GhostDiff["Ghost-Diff Staging Canvas (Proposed vs Executed)"]
        Spatial["⌘5 空间语义视图 (Clusters / Relation Map)"]
        Inbox["侧栏 AI 收件箱 & Living Folder Brief"]
        Timeline["事务操作时间轴 & 视觉去重工作室"]
    end

    subgraph Core["确定性控制层 (Sources/GotooCore/Services)"]
        AppState["AppState / MainWindowController"]
        TaskQ["TaskQueue + 冲突解决弹窗"]
        Journal["TransactionJournal (持久化 Undo/时间旅行)"]
        Watcher["DirectoryWatcher + 规则编译器"]
        MCP["Gotoo MCP Server (stdio / Unix Socket) + AppIntents"]
    end

    subgraph AI["独立智能内核模块 (Sources/GotooAI)"]
        Router["AIProviderRouter + PrivacyGuard"]
        Indexer["IncrementalIndexer (thermalState / 低电量感知)"]
        Store["SQLite3 Store (FTS5 + Float32 Vector + vDSP SIMD)"]
        T0["Tier 0: Vision OCR / FeaturePrint / NLContextualEmbedding / PDFKit"]
        T1["Tier 1: Apple FoundationModels (DynamicGenerationSchema)"]
        T2["Tier 2: URLSession Local Ollama / MLX / BYOK Cloud"]
    end

    Omnibar --> Router
    Omnibar --> Store
    Spatial --> Store
    Inbox --> Watcher
    Watcher --> Router
    MCP --> Store
    MCP --> GhostDiff

    Router --> T0
    Router --> T1
    Router --> T2
    Indexer --> T0
    Indexer --> Store

    Router -->|"生成不可变 AIActionPlan"| GhostDiff
    GhostDiff -->|"人类审批 ⌘⏎"| TaskQ
    TaskQ --> Journal
    Timeline --> Journal
```

#### Ghost-Diff 事务审批与时间旅行撤销时序

```mermaid
sequenceDiagram
    actor User as 用户 / 外部 MCP Agent
    participant UI as Gotoo Intent / Ghost-Diff UI
    participant Router as AIProviderRouter & PrivacyGuard
    participant Queue as TaskQueue & FileService
    participant DB as TransactionJournal (SQLite)

    User->>UI: 输入整理意图 或 Agent 调用 propose_file_plan
    UI->>Router: 传入受限上下文 (路径/OCR/元数据，剔除敏感文件)
    Router-->>UI: 返回只读结构化 AIActionPlan (含置信度与冲突预检)
    UI->>User: 展示 Ghost-Diff 幽灵预览 (默认不改磁盘)
    User->>UI: Space 微调勾选条目后按 ⌘⏎ 确认执行
    UI->>Queue: 分派事务批次至 TaskQueue
    Queue->>DB: 写入事务前快照 (Before -> After 映射 + 哈希)
    Queue->>Queue: 流式移动/重命名/废纸篓 (遇冲突弹现有对比窗)
    Queue->>DB: 标记事务状态为 Committed
    User->>DB: 随时按下 ⌘Z 或打开时间轴一键时间旅行撤回整批
```

### 4.3 SwiftPM 模块边界与核心协议设计

建议升级 [Package.swift](../Package.swift)，保持 **零外部 package dependencies**，拆分纯测试库 **`GotooAI`**（仅依赖系统 `-lsqlite3` 与苹果框架），供 `GotooCore` 调用：

```text
Sources/
├── GotooAI/                                  # [新增] 独立 AI 与索引内核库（可脱离 AppKit 单独单元测试）
│   ├── Models/
│   │   ├── AIActionPlan.swift                # 不可变建议计划、OperationKind、置信度、冲突标记
│   │   ├── IndexedDocument.swift             # 文件节点索引元数据、分块记录、语义簇 DTO
│   │   └── WatchRuleAST.swift                # 声明式规则 AST 与编译结果模型
│   ├── Privacy/
│   │   └── PrivacyGuard.swift                # 目录白名单、.gotooignore 解析、凭证文件名硬屏蔽
│   ├── Index/
│   │   ├── SQLiteDatabase.swift              # 轻量线程安全 libsqlite3 封装 (WAL + FTS5)
│   │   ├── VectorMath.swift                  # Accelerate vDSP 余弦相似度 + 归一化辅助
│   │   ├── ContentExtractor.swift            # PDFKit + Vision OCR + FeaturePrint + NLContextualEmbedding
│   │   └── SemanticIndexStore.swift          # actor: 增量扫描、热/电量节流、混合 RRF 检索
│   ├── Providers/
│   │   ├── AIProviderProtocol.swift          # 统一推理协议 (可用性探测/能力声明/结构化计划生成)
│   │   ├── AppleFoundationProvider.swift     # #available(macOS 26, *) DynamicGenerationSchema 适配
│   │   ├── OpenAICompatibleProvider.swift    # 纯 Swift URLSession 客户端 (Ollama / MLX / Cloud)
│   │   └── AIProviderRouter.swift            # Tier0 -> Tier1 -> Tier2 智能路由与超时回退
│   ├── Journal/
│   │   └── TransactionJournal.swift          # SQLite 持久化事务日志与逆向回滚计划生成器
│   └── MCP/
│       └── MCPServerBridge.swift             # 纯 Swift JSON-RPC 2.0 MCP Server (stdio / Unix Socket)
├── GotooCore/                                # 现有主核心（渐进对接 GotooAI 与新增 UI）
│   ├── Design/
│   │   ├── DesignTokens.swift                # 新增 NSGlassEffectView 跨版本浮层封装 + NeuralPulse 令牌
│   ├── Views/
│   │   ├── GhostDiffWindow.swift             # [新增] Ghost-Diff Staging Canvas 审阅面板与行组件
│   │   ├── SpatialCanvasView.swift           # [新增] ⌘5 第五视图（Smart Clusters & Relation Map）
│   │   ├── DedupeStudioWindow.swift          # [新增] 字节 + 视觉双层去重工作室
│   │   ├── TransactionTimelineWindow.swift   # [新增] 操作时间轴与批回滚窗口
│   │   └── AutoInboxRulesWindow.swift        # [新增] 自然语言收件箱规则与待审列表
└── Tests/
    ├── GotooAITests/                         # [新增] 纯逻辑、SQLite FTS5/向量、规则AST、MCP协议单测
    └── GotooTests/                           # 扩展多窗格/视图模式/Diff UI/Undo 集成测试
```

#### 核心 Swift 6 类型草案（严格 `Sendable` 与隔离边界）

```swift
// Sources/GotooAI/Models/AIActionPlan.swift
public enum AIFileOperationKind: String, Codable, Sendable {
    case createDirectory
    case move
    case rename
    case moveToTrash          // 强约束：AI 永不提供永久删除选项
    case updateFinderComment
    case updateFinderTags
}

public struct AIFileOperation: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let kind: AIFileOperationKind
    public let sourceURL: URL?
    public let destinationURL: URL?
    public let commentOrTags: [String]
    public let rationale: String          // 简短人类可读依据（< 60 字）
    public let confidence: Double         // 0.0 ... 1.0
    public let hasConflict: Bool
    public var isApproved: Bool           // Ghost-Diff Canvas 中可逐条切换
}

public struct AIActionPlan: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let origin: PlanOrigin         // .intentOmnibar / .autoInbox / .mcpAgent(name) / .dedupeStudio
    public let summary: String
    public let createdAt: Date
    public var operations: [AIFileOperation]
}
```

### 4.4 本地 SQLite 存储 Schema 设计（零第三方插件）

索引库默认开启 `PRAGMA journal_mode = WAL;` 与 `PRAGMA synchronous = NORMAL;`，全部持久化至 `~/Library/Application Support/Gotoo/Index/gotoo-ai.sqlite`：

```sql
-- 1. 文件主表（inode + mtime + size 支撑快速增量差异判断）
CREATE TABLE indexed_files (
    file_id         INTEGER PRIMARY KEY AUTOINCREMENT,
    path            TEXT NOT NULL UNIQUE,
    inode           INTEGER NOT NULL,
    parent_path     TEXT NOT NULL,
    file_name       TEXT NOT NULL,
    ext             TEXT NOT NULL,
    size_bytes      INTEGER NOT NULL,
    modified_at     REAL NOT NULL,
    content_hash    TEXT,               -- SHA-256 前缀/全文校验（复用现有流式逻辑）
    kind            TEXT NOT NULL,      -- code / doc / pdf / image / audio / archive / other
    ocr_text        TEXT,
    summary_brief   TEXT,               -- 缓存单句语义摘要
    indexed_at      REAL NOT NULL
);

-- 2. FTS5 全文倒排索引（文件名 + 路径词元 + OCR + 文本片段 + Finder 备注）
CREATE VIRTUAL TABLE files_fts USING fts5(
    file_name,
    path_tokens,
    extracted_text,
    finder_comment,
    content='', tokenize='unicode61 remove_diacritics 2'
);

-- 3. 稠密向量表（Float32 小端归一化 BLOB + Accelerate vDSP 批量点积）
CREATE TABLE file_embeddings (
    file_id         INTEGER NOT NULL,
    chunk_index     INTEGER NOT NULL,
    model_id        TEXT NOT NULL,      -- 例如 'apple-nl-contextual-zh-en-v1'
    dim             INTEGER NOT NULL,
    vector_blob     BLOB NOT NULL,
    PRIMARY KEY (file_id, chunk_index, model_id)
);

-- 4. Vision 视觉特征表（VNFeaturePrintObservation 归档数据，供视觉检索与连拍去重）
CREATE TABLE visual_prints (
    file_id         INTEGER PRIMARY KEY,
    revision        INTEGER NOT NULL,
    pixel_width     INTEGER NOT NULL,
    pixel_height    INTEGER NOT NULL,
    print_blob      BLOB NOT NULL
);

-- 5. 事务日志与时间旅行回滚表（替代单层内存 Undo）
CREATE TABLE transactions (
    tx_id           TEXT PRIMARY KEY,
    origin          TEXT NOT NULL,      -- manual / intent / inbox / mcp:<client>
    title           TEXT NOT NULL,
    created_at      REAL NOT NULL,
    status          TEXT NOT NULL       -- committed / rolled_back / partial
);

CREATE TABLE transaction_ops (
    op_id           INTEGER PRIMARY KEY AUTOINCREMENT,
    tx_id           TEXT NOT NULL REFERENCES transactions(tx_id) ON DELETE CASCADE,
    seq             INTEGER NOT NULL,
    op_kind         TEXT NOT NULL,
    src_path        TEXT,
    dst_path        TEXT,
    trashed_path    TEXT,               -- 记录实际废纸篓落地路径，保证可逆恢复
    prev_metadata   TEXT                -- JSON: 原 Finder 标签 / 备注
);

-- 6. 智能收件箱规则与审阅队列
CREATE TABLE watch_rules (
    rule_id         TEXT PRIMARY KEY,
    name            TEXT NOT NULL,
    natural_prompt  TEXT NOT NULL,
    compiled_ast    TEXT NOT NULL,      -- JSON 确定性过滤树
    watch_dir       TEXT NOT NULL,
    execution_mode  TEXT NOT NULL,      -- review_first / auto_with_journal
    enabled         INTEGER NOT NULL DEFAULT 1
);
```

### 4.5 能耗、散热与隐私治理准则
1. **热状态与电池节流**：后台增量索引监听 `ProcessInfo.processInfo.thermalState` 与电源状态：
   - `.nominal` 接电源时全速并发（最多 CPU 核心数 1/2 线程）；
   - 使用电池时降至单队列低优先级 `TaskPriority.utility`；
   - `.serious` / `.critical` 时自动暂停后台 OCR 与重度向量抽取，绝不影响用户前端切目录与预览帧率。
2. **明确目录授权模型**：索引默认仅启用用户勾选的「常用工作区」（如桌面、下载、文稿及收藏文件夹），系统目录、构建产物目录（`DerivedData`、`node_modules`、`.git`、`.build`）默认自动排除。
3. **隐私分级路由**：
   - `PrivacyMode.strictLocal`（默认）：严禁任何文件内容与目录结构离开本机（仅运行 Tier 0 + Tier 1 端侧模型 + `127.0.0.1` Ollama/MLX）。
   - `PrivacyMode.hybridOptIn`：仅在用户明确允许的目录中，且剔除敏感凭证文件后，允许调用配置的 BYOK 云端模型，并在 Ghost-Diff 旁以徽章明示「本条由外部/云端模型建议」。

---

## 五、分阶段开发实施计划（M0 → M5）

| 阶段 | 核心主题 | 预计周期 | 依赖底座 | 关键用户可感知价值 |
|---|---|---|---|---|
| **M0** | 信任底座、Ghost-Diff 与 Liquid Glass 浮层 | 1–2 周 | v0.2 | 操作历史跨重启一键整批回滚 + 任何批操作先看 Diff 再落盘 |
| **M1** | Tier 0 零依赖本地多模态语义检索 | 2–3 周 | M0 | 自然语言搜发票/文档/截图文字/相似画风图，100% 离线毫秒级 |
| **M2** | 分层 AI 路由 × Intent 整理 × 去重与重命名 | 2–3 周 | M0 + M1 | `⌘K` 一句话整理文件夹、语义批量重命名、视觉去重与目录简报 |
| **M3** | 第五视图 `⌘5`：空间语义聚类与关联星图 | 2–3 周 | M1 | 不改物理文件夹即可按项目/主题三维聚类，支持 `⌘+滚轮` 漫游 |
| **M4** | 自然语言智能收件箱（Auto-Inbox） | 2 周 | M0 + M2 | 一句话替代繁琐条件规则配置，全自动沉淀至待审收件箱 |
| **M5** | Gotoo MCP Server × App Intents × 性能抛光 | 2 周 | M0 ~ M4 | Claude / Codex / Cursor 等 Agent 与 Gotoo 共享上下文并通过 Diff 协作 |

### M0：信任底座与视觉材质升级（1–2 周）
- **工程任务**：
  1. 在 [Package.swift](../Package.swift) 建立 `GotooAI` target 与 `GotooAITests`，接入系统 `sqlite3`。
  2. 实现 `TransactionJournal` 并接管 [UndoService.swift](../Sources/GotooCore/Services/UndoService.swift)，新增 `TransactionTimelineWindow.swift` 支持按批次时间旅行回滚；所有删档路径经废纸篓可追溯还原。
  3. 设计 `AIActionPlan` 与通用组件 **`GhostDiffWindow.swift`**（支持 `Before → After` 行内标红/标绿对比、`Space` 单条开关、`⌘⏎` 提交、[TaskQueue.swift](../Sources/GotooCore/Services/TaskQueue.swift) 执行接入）。
  4. 在 [DesignTokens.swift](../Sources/GotooCore/Design/DesignTokens.swift) 封装跨系统材质容器：macOS 26+ 使用 `NSGlassEffectView` / `NSGlassEffectContainerView` 渲染浮层，旧系统与无障碍模式优雅降级为双层描边实色材质，并新增 `NeuralHairlinePulse` 进度控件。
  5. 实现 `PrivacyGuard` 与偏好设置中的「AI 与索引隐私」面板（自定义 `.gotooignore`、索引根目录管理、严禁删除护栏）。
- **验收标准 & 测试**：
  - 模拟 100 文件并发移动后触发 `⌘Z` 与应用重启后时间轴回滚，磁盘文件与元数据 100% 还原。
  - 敏感测试集（`.env`、`id_rsa`、`.git`）100% 被 `PrivacyGuard` 拦截，不进入索引也不传给规划器。
  - 无头快照验证 Ghost-Diff 弹窗在浅色/深色主题下的对比度与可读性。

### M1：Tier 0 零依赖本地多模态语义检索（2–3 周）
- **工程任务**：
  1. 实现 `ContentExtractor`（并发控制下的 `PDFKit`、`Vision` 中英日多语言 OCR、`VNGenerateImageFeaturePrintRequest`、`NLContextualEmbedding`）。
  2. 实现 `SemanticIndexStore`（SQLite FTS5 + Float32 BLOB 向量库 + `Accelerate vDSP` SIMD 余弦检索 + RRF 融合排序 + 后台温控节流调度）。
  3. 监听 [DirectoryWatcher.swift](../Sources/GotooCore/Services/DirectoryWatcher.swift) 事件完成单文件增量更新。
  4. 升级 [SearchService.swift](../Sources/GotooCore/Services/SearchService.swift)、[CommandPaletteView.swift](../Sources/GotooCore/Views/CommandPaletteView.swift) 与右键菜单「查找视觉相似图片 / 语义相关文件」。
- **验收标准 & 测试**：
  - 10,000 个混合文件（代码/PDF/截图）在 M 系列 Mac 上首建文本+元索引内存峰值 `< 250 MB`；单次混合语义检索耗时 `< 40 ms`。
  - 测试集命中精度：对截图内中英文 OCR 片段、模糊语义描述、同一构图不同分辨率 PNG 图片的 Top-5 召回测试稳定通过。

### M2：分层 AI 路由 × Intent 整理 × 去重与重命名（2–3 周）
- **工程任务**：
  1. 实现 `AIProviderRouter`：
     - `AppleFoundationProvider`（`#available(macOS 26.0, *)` 下调用 `SystemLanguageModel.default`，用 `DynamicGenerationSchema` + `GenerationSchema` 约束 `AIActionPlan` 输出，不依赖 CLT 缺失的宏插件）。
     - `OpenAICompatibleProvider`（支持本地 Ollama / MLX Server 及通过 `KeychainHelper` 托管密钥的云端模型 SSE/JSON 请求）。
  2. 实现 **Intent Omnibar 模式**：支持将当前目录/选中文件/暂存架内容（摘要上下文）交由路由生成整理方案，无缝弹出 Ghost-Diff 审阅。
  3. 新增 `DedupeStudioWindow.swift`：结合 6 算法字节哈希 + `VNGenerateImageFeaturePrintRequest` 视觉距离，提供对比滑块与一键建议保留策略。
  4. 扩展 [BatchRenameWindow.swift](../Sources/GotooCore/Views/BatchRenameWindow.swift) 加入「AI 语义提取模式」；在目录视图与检查器接入惰性缓存的 **Living Folder Brief**。
- **验收标准 & 测试**：
  - 集成测试覆盖：结构化输出 JSON 解析失败重试与降级、冲突重名自动避让、无可用 LLM 时回退至确定性规则整理。
  - 截图回归扩展覆盖去重工作室、AI 批量重命名与 Living Folder Brief 浅/深色态。

### M3：第五视图——空间语义聚类与关系星图 `⌘5`（2–3 周）
- **工程任务**：
  1. 在 [Models.swift](../Sources/GotooCore/Models/Models.swift) 新增 `ViewMode.spatial` 与快捷键 `⌘5`。
  2. 打造 `SpatialCanvasView.swift`（基于高效图元复用与 Core Animation 图层）：提供 **Smart Clusters（主题语义泳道）** 与 **Relation Map（焦点语义邻域图）** 两种子态。
  3. 交互规范：支持 `⌘+滚轮` 缩放、键盘方向键漫游、`Space` Quick Look、拖拽框选直入 Stash Shelf，以及点击「将此簇物化为文件夹」直达 Ghost-Diff。
- **验收标准 & 测试**：
  - 1,000+ 节点同屏流畅缩放/平移不掉帧（60fps 目标），且内存安全释放。
  - 无头快照验证 `⌘5` 空间视图下各主题配色与 `Reduce Motion` 兼容性。

### M4：自然语言智能收件箱（2 周）
- **工程任务**：
  1. 设计 `WatchRuleAST` 与自然语言规则编译器（将用户自然语言规则一次性编译为低功耗触发条件 + 动作模板）。
  2. 新增 `AutoInboxRulesWindow.swift` 与侧栏「AI 收件箱」节点及待审批数量徽章；支持每条规则切换 `审阅后执行` 或 `自动执行 + 事务记账`。
- **验收标准 & 测试**：
  - 单元测试验证常见规则编译准确性（扩展名、正则、大小、时间窗与路径占位符 `{YYYY}/{MM}`）及防死循环守护（移动目标目录不重复触发自身规则）。

### M5：Gotoo MCP Server × 系统集成 × 发布抛光（2 周）
- **工程任务**：
  1. 实现纯 Swift 零依赖 `MCPServerBridge.swift`（支持 CLI `--mcp-stdio` 子命令或本地受权限保护的 Unix Socket IPC 桥接至运行中的 `Gotoo.app`）。
  2. 暴露 MCP Resources / Tools：`gotoo.search_semantic`、`gotoo.get_workspace_context`（含活动窗格与 Stash Shelf）、`gotoo.propose_file_plan`（向 App 推送待审 Ghost-Diff）。
  3. 对接 `AppIntents`（快捷指令 / Siri）与可选 `CoreSpotlight` 索引增强。
  4. 完善自动化测试（`GotooAITests` + `GotooTests`）、扩展 `DebugCapture.swift` 至 `18+` 张全套 UI 回归截图，发布 v1.0 文档。

---

## 六、关键风险矩阵与降级方案

| 风险类别 | 具体隐患 | 工程防线与降级策略 |
|---|---|---|
| **系统与构建兼容性风险** | macOS 14/15 用户无 `FoundationModels` 与 `NSGlassEffectView`；仅 CLT 环境缺 `FoundationModelsMacros` 插件 | 所有 OS 26/27 API 严格包在 `#available(macOS 26.0, *)` 内；结构化生成采用运行时 `DynamicGenerationSchema`；老系统自动降级至 **Tier 0 + 本地 Ollama/MLX** 与 **双层描边实色表面**。 |
| **中英文混合语义检索精度** | 纯向量检索易在精确代码文件名、发票单号上「发散失准」 | **FTS5 BM25 精确召回 + 向量语义召回 + 路径深度/访问新鲜度加权**（RRF 混合排序），文件名和精确数字匹配永远优先置顶。 |
| **大模型幻觉导致误操作** | 模型编造不存在路径、误删文件、生成非法文件名或循环覆盖 | ① 结构化输出后置 **路径真实性与重名预检器**；② **Diff-First 强制人工确认**；③ AI 工具协议从语法层面禁止永久删除，只允许进废纸篓；④ 每批执行进入 `TransactionJournal` 支持整批逆转。 |
| **大目录索引功耗与卡顿** | 用户把整个 `/Users` 或十万级仓库加入索引导致风扇狂转、掉电 | 默认只索引高价值工作目录，自动跳过构建缓存；`thermalState` 与低电量动态节流；全文与向量分块设单文件体积上限与增量 `inode+mtime` 跳过。 |
| **外部 MCP Agent 越权** | 外部编程助手通过 MCP 试图访问敏感凭证或未经同意大改用户桌面 | MCP 默认只开放白名单工作区与只读检索；任何写变更只能通过 `propose_file_plan` 投递为待审批 Ghost-Diff，须用户在 Gotoo 窗口内物理确认执行。 |

---

## 七、推荐落地节奏：首个高性价比 MVP 切片（v0.3）

在正式启动编码时，**建议先用 `M0 + M1 核心切片` 作为 v0.3 首个上线目标**，理由如下：
1. **100% 本地零配置可用**：不依赖用户先装 Ollama 也不花一分云端 API 钱，在 macOS 14–27 上开机即用 `Vision` OCR、`VNGenerateImageFeaturePrintRequest`、`NLContextualEmbedding` 与 `SQLite FTS5`。
2. **最高频刚需先闭环**：升级 `⌘K` / `⌘F` 支持搜截图文字、PDF 扫描件与模糊语义描述，同时上线持久化事务时间轴与 Ghost-Diff 基础骨架——用户第一天就能感受到「比 Finder 和普通多栏管理器高出一个维度」。
3. **平滑接棒 M2**：`GotooAI` 内核与 Ghost-Diff UI 就绪后，下一步直接接入 `FoundationModels` / Ollama 实现自然语言整理与视觉去重工作室，架构零返工。
