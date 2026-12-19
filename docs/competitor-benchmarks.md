# Gotoo Competitor UX Benchmarks (For Stitch Loop & Coding Agents)

> Permanent, codebase-verified competitor benchmark matrix for **Gotoo** (`Sources/GotooCore`, `Sources/GotooAI`). Automated suggestions (including Stitch Loop proposals, PRs, and code reviews) **MUST** use this document to avoid re-proposing already-shipped features and to stay within Gotoo's open-source, macOS 14+, pure Swift 6 / AppKit guardrails.

---

## 1. Benchmark Sources & Loop Ownership

**中文规范**
- **现代 macOS UX 标杆（本独立 Loop 专属）**：**FileOS**
  - 官网：[https://fileosmac.com/](https://fileosmac.com/)
  - 用户指南：[https://fileosmac.com/docs/](https://fileosmac.com/docs/)
  - 更新日志：[https://fileosmac.com/changelog/](https://fileosmac.com/changelog/)
- **传统双栏与远程传输标杆（保留在 `Achieve Competitor Parity` Loop）**：`ForkLift 4`、`macOS Finder`、`Transmit`、`Cyberduck`、`FileZilla`。
- **分工目标**：`Benchmark FileOS UX` 聚焦现代桌面 UX 质感、高频微交互、安全整理与开发者/AI 工作流融合；传统协议、带宽限速、远端权限/书签迁移等仍由 `Achieve Competitor Parity` 负责。

**English Specification**
- **Modern macOS UX Benchmark (owned by `Benchmark FileOS UX`)**: **FileOS**
  - Website: https://fileosmac.com/
  - Docs: https://fileosmac.com/docs/
  - Changelog: https://fileosmac.com/changelog/
- **Traditional Dual-Pane & Remote Transfer Benchmarks (owned by `Achieve Competitor Parity`)**: `ForkLift 4`, `macOS Finder`, `Transmit`, `Cyberduck`, `FileZilla`.
- **Separation of Scope**: `Benchmark FileOS UX` focuses on modern macOS desktop UX polish, everyday ergonomics, preview-first/Undo cleanup, and developer/AI workspace integration; remote transfer protocols, bandwidth limits, and server bookmark imports remain under `Achieve Competitor Parity`.

---

## 2. Already Shipped in Gotoo (Do NOT Re-Propose as Missing)

**中文规范**
- 以下能力已在代码库落地，禁止重复提案为「缺失功能」；若确有体验缺陷，应以具体源码路径提出局部打磨方案。

**English Specification**
- The following capabilities are already implemented in Gotoo. Do **NOT** propose them as missing features; only suggest targeted UX polish grounded in exact source paths if a concrete papercut exists.

| Capability | Verified Source Files |
| :--- | :--- |
| 1–4 split panes, synced browsing, folder comparison/sync | `Sources/GotooCore/MainWindowController.swift`, `Sources/GotooCore/Views/FolderSyncWindow.swift`, `Sources/GotooCore/Services/SyncCompareService.swift` |
| Five view modes (`⌘1`–`⌘5`) incl. Miller Columns & Spatial Semantic Canvas | `Sources/GotooCore/Views/FileBrowserView.swift`, `Sources/GotooCore/Views/FileColumnsView.swift`, `Sources/GotooCore/Views/SpatialCanvasView.swift` |
| Offline multimodal semantic search & bottom-left search entry | `Sources/GotooAI/Index/SemanticIndexStore.swift`, `Sources/GotooAI/Index/ContentExtractor.swift`, `Sources/GotooCore/Views/CompactSearchPopover.swift` |
| Reversible AI staging (Ghost-Diff) & atomic transaction undo | `Sources/GotooCore/Views/GhostDiffWindow.swift`, `Sources/GotooAI/Journal/TransactionJournal.swift`, `Sources/GotooCore/Services/UndoService.swift` |
| Natural-language folder automation (Auto-Inbox) | `Sources/GotooCore/Views/AutoInboxRulesWindow.swift`, `Sources/GotooAI/Inbox/AutoInboxEngine.swift`, `Sources/GotooAI/Inbox/WatchRuleCompiler.swift` |
| Smart Deduplication Studio & App uninstaller with leftover cleanup | `Sources/GotooCore/Views/DedupeStudioWindow.swift`, `Sources/GotooAI/Index/DedupeAnalyzer.swift`, `Sources/GotooCore/Services/AppUninstallService.swift`, `Sources/GotooCore/Views/AppUninstallSheetController.swift` |
| Window/tab layout workspaces & pinned tabs | `Sources/GotooCore/Views/WorkspaceSwitcherView.swift`, `Sources/GotooCore/Views/TabBarView.swift` |
| Editable `⌘L` path bar, Quick Look + inline text/code inspector, Finder tags & POSIX permissions | `Sources/GotooCore/Views/PathBarView.swift`, `Sources/GotooCore/Views/PreviewPanelView.swift`, `Sources/GotooCore/Views/FinderTagEditorView.swift` |
| File group headers, staging shelf, embedded terminal, quick-launch external editors/terminals | `Sources/GotooCore/Views/FileGroupHeaderView.swift`, `Sources/GotooCore/Views/StashShelfView.swift`, `Sources/GotooCore/Views/EmbeddedTerminalView.swift`, `Sources/GotooCore/Services/QuickLaunchService.swift` |
| Pure Swift `--mcp-stdio` MCP server & WebView plugin host (`soulver-calculator`) | `Sources/GotooAI/MCP/MCPServerBridge.swift`, `Sources/GotooCore/Plugins/PluginManager.swift`, `Sources/GotooCore/BuiltInPlugins/soulver-calculator/` |

---

## 3. Partial — High-Value UX Polish Opportunities (Benchmark vs. FileOS)

**中文规范**
- 以下领域 Gotoo 已有基础实现，但与 FileOS 的现代桌面体验仍有可落地的单 PR 打磨空间：

**English Specification**
- Gotoo has partial foundations in the following areas where cohesive, single-PR UX improvements can match or surpass FileOS:

1. **PathBar Developer Ergonomics (`Sources/GotooCore/Views/PathBarView.swift`)**
   - Add `Tab` path auto-completion when editing paths via `⌘L`.
   - Add a read-only Git branch + uncommitted changes badge in the path bar (never runs fetch/pull/mutating commands).
   - Support typing quick tool commands (`code .`, `cursor .`, `zed`, `terminal`, etc.) directly into `⌘L` using existing `QuickLaunchService.swift`.
2. **One-Click Downloads Tidy (`Sources/GotooAI/Inbox/AutoInboxEngine.swift`, `Sources/GotooCore/Views/GhostDiffWindow.swift`)**
   - Provide an effortless one-click **Tidy Downloads** action grouping loose files by kind with a preview plan (reusing Ghost-Diff / Undo) while automatically skipping active downloads and files arrived `< 2` minutes ago.
   - Polish instant `None / Kind / Date` view-grouping toggle responsiveness.
3. **Smart Clean / Storage Recovery (`Sources/GotooCore/Views/DedupeStudioWindow.swift`, `Sources/GotooCore/Services/AppUninstallService.swift`)**
   - Add a visual disk-usage breakdown bar and categorized storage recovery (**Safe to clear** vs. **Your call**).
   - Surface safe developer caches (`Xcode DerivedData`, `npm`/`Homebrew` caches) and redundant `.dmg` installers for already-installed apps, routing removals to Trash with `⌘Z` Undo.
4. **Dual-Pane Transfer Ergonomics (`Sources/GotooCore/MainWindowController.swift`, `Sources/GotooCore/Services/ShortcutRegistry.swift`)**
   - Add `F5` Copy / `F6` Move to the opposite pane (configurable via `ShortcutRegistry`).
   - Show a subtle, discoverable footer shortcut hint bar when multiple panes are active.
5. **Markdown Preview / Edit / Split (`Sources/GotooCore/Views/PreviewPanelView.swift`)**
   - Upgrade Markdown inspection from raw read-only text to a `Preview / Edit / Split` toggle with a lightweight heading outline (`On This Page`), respecting the right-panel `< 246pt` icon-only guardrail.
6. **Tabs & Per-Folder Notes (`Sources/GotooCore/Views/TabBarView.swift`)**
   - Add custom tab rename and subtle color tinting alongside existing tab pinning.
   - Support lightweight per-folder sticky notes displayed cleanly without cluttering the toolbar.
7. **Search Result Context & Actionable Empty States (`Sources/GotooCore/Views/CompactSearchPopover.swift`, `Sources/GotooCore/Views/CommandPaletteView.swift`, `Sources/GotooCore/Views/PaneLoadStateOverlayView.swift`)**
   - Show matched text line snippets in content search results.
   - Provide context-aware empty states explaining *why* a view is empty and offering the direct next action: empty folder (`New Folder` / `New File` / `Paste`), hidden-files-only folder (`Show Hidden Files`), empty search (`Search This Mac`), and empty Trash.
8. **List / Icon / Column Micro-Interactions (`Sources/GotooCore/Views/FileListView.swift`, `Sources/GotooCore/Views/FileIconsView.swift`, `Sources/GotooCore/Views/FileColumnsView.swift`, `Sources/GotooCore/Services/DragDropHelper.swift`)**
   - Consistent type-to-select jumping across List, Icon, and Column views (repeat key cycles matches).
   - Spring-loaded folder hover illumination and timed auto-open during drag-and-drop.

---

## 4. Gap — High-Value New Inspiration (Carefully Scoped)

**中文规范**
- 以下能力为 Gotoo 当前尚无对应形态的现代工作流灵感，建议以**可选模块或内置插件**形式渐进引入，避免破坏默认三栏工作台：

**English Specification**
- Net-new concepts inspired by FileOS; introduce incrementally as **opt-in views or built-in plugins** so Gotoo's default 3-column workflow stays uncluttered:

1. **Cross-Location Virtual Project Hubs & URL Bookmarks**
   - Virtual project collections gathering folders and files from local disk, iCloud Drive, and external volumes onto one page without moving or copying files on disk.
   - Lightweight URL Bookmarks collection (`⌘V` paste-to-save link with title, tags, and collections).
2. **Developer & AI Workspace Panels** *(ideal fit for Gotoo's WebView plugin host & MCP architecture)*
   - **Installed Packages** overview (Homebrew, npm, pip, Cargo, Go package sizes and dependency origin: explicit vs. transitive).
   - **AI Agents & Localhost** panel (active `localhost` dev servers + per-project local MCP / agent configuration summary).
3. **Optional Unified Home / Start View**
   - Opt-in start surface combining quick search, smart recents (`Added this week`, `Screenshots`, `Large files`, `PDFs`), a `Downloads Inbox` tidy card, and a `Disk Space` summary card. Must remain strictly opt-in and never replace or break Gotoo's default 3-column expansion.

---

## 5. Explicitly Out of Scope & Non-Negotiable Guardrails (DO NOT PROPOSE)

**中文规范**
- **严禁商业化与付费墙**：Gotoo 为 MIT 开源免费软件，禁止提出订阅、买断、License Key 激活、试用限制、退款流或付费转化建议。
- **严禁提高最低系统版本**：Gotoo 支持 **macOS 14.0+**（`Package.swift`）；严禁将最低版本升至 macOS 15+，新 API 必须使用 `@available` / `#available` 保护。
- **严禁 SwiftUI 重写或引入第三方 SwiftPM 依赖**：核心代码必须保持 **纯 Swift 6 + AppKit**（仅链接系统 `sqlite3`）。
- **必须遵守 UI 护栏（详见 [docs/stitch-ui-guardrails.md](stitch-ui-guardrails.md) 与 `AGENTS.md`）**：
  - 顶部工具栏右上角为右侧栏唯一切换入口，严禁在 `RightPanelContainerView` 内添加分段选择器或标签条。
  - 窗口文件检索固定在左下角（`SidebarView` / `CompactSearchPopoverController` / `StatusBarView`），严禁迁回右上角 `ToolbarView`。
  - 默认对比度模式仅使用 `0.5pt` 微线（`DesignTokens.strokeHairline`），严禁添加 `1.0pt` 或 `>= 3:1` 静态深色边框。
  - 右栏保持硬性最小宽度（`220pt` / `208pt`）与 `< 246pt` 纯图标适配；默认三栏展开与分屏自动紧凑逻辑不得回退。
  - 所有自绘图文必须遵循光学居中原语（`GotooTextMetrics` / `GotooSymbolMetrics` / `NSTextField.gotooOpticallyCenteredLabel`）与 `Localizable.xcstrings` 本地化规范。
- **暂缓强侵入全局浮层与硬件耦合功能**：如需要辅助功能权限的全局刘海浮层（Notch Drop Shelf）或 USB iPhone 照片导入流程，除非用户单独明确立项，否则不纳入自动提案。

**English Specification**
- **No monetization / paywall / licensing / activation / refunds**: Gotoo is MIT open-source and free.
- **No macOS 15+ minimum requirement**: Gotoo targets **macOS 14.0+** (`Package.swift`); gate newer APIs with `@available` / `#available`.
- **No SwiftUI rewrite or third-party SwiftPM dependencies**: Keep the codebase pure **Swift 6 + AppKit**, linking only system `sqlite3`.
- **Strict compliance with [docs/stitch-ui-guardrails.md](stitch-ui-guardrails.md) & `AGENTS.md`**:
  - Top-right `ToolbarView` is the SOLE right-panel switcher (never add internal segmented controls or tab bars inside `RightPanelContainerView`).
  - Window file search stays anchored at bottom-left (`SidebarView` / `CompactSearchPopoverController` / `StatusBarView`), never moved back to top-right `ToolbarView`.
  - Default contrast mode uses `0.5pt` hairline borders (`DesignTokens.strokeHairline`), never `1.0pt` or `>= 3:1` dark static strokes on unfocused controls.
  - Right panel enforces `220pt`/`208pt` min width and `< 246pt` icon-only adaptation; default 3-column expansion and split-screen auto-compact stay intact.
  - Optical icon/text centering via `GotooTextMetrics` / `GotooSymbolMetrics` / `NSTextField.gotooOpticallyCenteredLabel` and `Localizable.xcstrings` localization guardrails.
- **Defer intrusive global overlays and hardware-coupled flows**: Do not propose global Notch Drop Shelf overlays (requiring system Accessibility permissions) or USB iPhone photo transfer workflows unless explicitly requested separately.

---

## 6. Maintenance Rule

**中文规范**
- 每当某个借鉴项合并落地后，应及时将其从第 3/4 节移入第 2 节 `Already Shipped`，并重新上传本文件至 Stitch Loop `Context → Files`，防止后续轮次重复产出同类建议。

**English Specification**
- Whenever a benchmarked item ships in Gotoo, move it from Section 3 or 4 into Section 2 (`Already Shipped`) and re-upload this file to Stitch Loop `Context → Files` so future loop runs keep advancing to deeper gaps.
