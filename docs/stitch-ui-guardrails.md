# Gotoo UI Architecture Guardrails (For Stitch Loop & Coding Agents)

> Permanent human-approved design and layout rules for **Gotoo** (`Sources/GotooCore`). Automated suggestions (including Stitch Loop proposals, PRs, and code reviews) **MUST NOT** violate or revert these architectural decisions.

---

## 1. No Redundant Switcher / Tab Header Inside the Right Panel

**中文规范**
- 顶部工具栏右上角按钮区（检查器 `previewBtn`、嵌入式终端 `terminalBtn`、计算器及未来扩展右侧栏插件按钮 `pluginBtn` 等）是右侧栏（`RightPanelContainerView`）的**唯一面板切换入口**。
- **严禁在右侧栏顶部再次添加**分段选择器（`GotooSegmentedPill`）、二级标签切换条（曾存在后已彻底移除的 `RightPanelTabBarView`）或显示「检查器 / 计算器 / 终端」等切换标题栏。
- 右侧栏内容视图（`PreviewPanelView`、`EmbeddedTerminalPanelView`、`PluginWebViewHost` 等插件界面）必须始终占满 `RightPanelContainerView` 100% 的高度。

**English Specification**
- The top-right `ToolbarView` action cluster (Inspector, Terminal, Calculator, and all future right-panel plugin buttons) is the **SOLE switcher** for the right panel (`RightPanelContainerView`).
- **NEVER** add an internal segmented control, tab bar, header bar, or title switcher displaying labels such as "Inspector / Calculator / Terminal" inside `RightPanelContainerView`.
- Right-panel content views (`PreviewPanelView`, `EmbeddedTerminalPanelView`, `PluginWebViewHost`, and future right-panel extensions) must occupy 100% of the container height.

---

## 2. Window File Search Anchored at Bottom-Left (Never in Top-Right Toolbar)

**中文规范**
- 窗口文件检索入口固定位于**窗口左下角**，为右上角工具栏按钮群组与未来扩展按钮留出充足空间，杜绝顶部按钮与搜索框重叠：
  - **展开侧栏态（`SidebarView` 非紧凑模式）**：底部常态显示搜索触发按钮，点击后原地展开搜索框（内含 `ext: kind: -排除` 语法提示）。
  - **紧凑侧栏态（`62pt` 图标栏或窄于 `132pt`）**：点击左下角搜索按钮弹出独立检索浮层 `CompactSearchPopoverController`（支持范围切换、正文匹配与快捷语法标签）。
  - **隐藏侧栏态（`!sidebarVisible`）**：由底部状态栏（`StatusBarView`）左下角显示回退搜索图标按钮，点击向上弹出 `CompactSearchPopoverController`。
- **严禁在顶部工具栏右上角重新加入搜索框**，也不再保留旧版侧栏过滤入口（`filterTriggerBtn` / `SidebarCompactFilterPopoverController`）。

**English Specification**
- Window file search is permanently anchored at the **bottom-left** of the window so top-right `ToolbarView` buttons remain uncrowded and overlap-free:
  - **Expanded sidebar**: Footer shows a compact search trigger button that expands inline on click (preserving `ext: kind: -exclude` syntax help).
  - **Compact sidebar (`62pt` rail / `< 132pt`)**: Opens the floating `CompactSearchPopoverController` beside the sidebar with scope pills, content matching toggle, and quick syntax chips.
  - **Hidden sidebar (`!sidebarVisible`)**: Falls back to a search icon trigger at the bottom-left of `StatusBarView` opening `CompactSearchPopoverController` above the anchor.
- **NEVER** move search back into the top-right `ToolbarView`.

---

## 3. Right Panel Minimum Width & Narrow Icon-Only Adaptation

**中文规范**
- 右侧栏受硬性最小宽度保护：常规窗口最小 `220pt`（`DesignTokens.previewMinWidth`），紧凑窗口最小 `208pt`（`DesignTokens.previewCompactMinWidth`），拖拽分栏与窗口缩小时均不可低于该值。
- 当右栏宽度 `< 246pt`（窄宽紧凑阈值）时，**所有右栏视图必须切换为纯图标模式**：
  - 检查器（`PreviewPanelView`）：操作栏（哈希/压缩/重命名/找相似等）及 `clearTagBtn`、`downloadPreviewBtn` 仅显示图标、隐藏文字并保留完整 Tooltip。
  - 计算器内置插件（`soulver-calculator`）：根容器 `.app-shell` 自动激活 `.tier-icon-only`，隐藏文件夹名、预览文件名、只读标记、`保存` 文案与汇总模式文字标签（保留 `#total-mode-symbol` 符号与脏状态圆点 `#file-dirty-dot`），确保窄宽下零横向溢出与重叠。
  - 未来所有右栏插件与内置面板亦须遵循同一「最小宽度下隐藏文字、仅保留图标与悬浮提示」规范。

**English Specification**
- The right panel enforces hard minimum widths (`220pt` in standard windows, `208pt` in compact windows) across both window resizes and split-divider drags.
- Whenever right-panel width is `< 246pt`, **all right-panel views MUST switch to icon-only chrome with tooltips**:
  - `PreviewPanelView`: action buttons, `clearTagBtn`, and `downloadPreviewBtn` switch to icon-only (`compactIconOnly = true`) with full tooltips.
  - `soulver-calculator` plugin: `.app-shell.tier-icon-only` hides folder/file labels, read-only badge text, `"Save"` label text, and `#total-mode-label` while preserving `#total-mode-symbol` and `#file-dirty-dot` with zero horizontal overflow.
  - Future right-panel plugins must adopt the same narrow icon-only behavior.

---

## 4. Default Three-Column Expansion & Smart Split-Screen Auto-Compact Side Columns

**中文规范**
- 默认启动及新装配置下，左、中、右三栏默认全部展开（`showSidebar = true`、`showPreview = true`），左右两栏均支持统一三态（`ColumnDisplayState`：隐藏 `hidden` / 最小宽 `compactMin` / 默认最佳宽 `optimal`），中栏根据左右两栏宽度自适应调整。
- 当窗口内容宽度满足 `windowWidth <= min(1040, max(756, ceil(screenVisibleWidth * 0.5)))`（覆盖 MacBook 1/2 左右分屏与 1/4 角落分屏，含窗口移动至其他显示器或屏幕参数变化；不误伤上下半屏或 2560pt/3440pt 大屏默认 `1240pt` 启动）时：
  - 已展开的左侧栏（`SidebarView`）自动切换为 `62pt` 紧凑图标栏（`.compactMin`）；
  - 已展开的右侧栏（`RightPanelContainerView`）自动切换为最小宽（`.compactMin`：紧凑窗口 `208pt`、常规窗口 `220pt`），所有右栏视图切换纯图标紧凑态；
  - 处于隐藏态的栏保持隐藏不强行弹出；在分屏态下新打开右栏面板亦默认以 `.compactMin` 展开以保障中栏空间。
- 自动分屏紧凑模式**不得覆盖**用户持久化的桌面宽度与模式偏好（`sidebarWidth`、`sidebarCompactRail`、`previewWidth`、`previewCompactWidth`）；当窗口重新大于分屏阈值时，左右两栏自动还原至桌面态。

**English Specification**
- Fresh installs and default launches expand all three columns (left sidebar, center workspace, right panel) at optimal widths (`showSidebar = true`, `showPreview = true`). Both side columns share a unified three-state model (`ColumnDisplayState`: `hidden`, `compactMin`, `optimal`) while the center column adapts dynamically.
- When `windowWidth <= min(1040, max(756, ceil(screenVisibleWidth * 0.5)))` (covering MacBook 1/2 left/right split and 1/4 corner split across resize, screen move, and screen profile changes, without false-triggering on top/bottom half splits or default `1240pt` launches on large 2560pt/3440pt monitors):
  - An expanded left sidebar collapses into `62pt` compact icon-rail mode (`.compactMin`);
  - An expanded right panel switches to `.compactMin` (`208pt` / `220pt`) with icon-only header/action chrome;
  - Hidden side columns stay hidden, and newly opened right-panel modes during split-screen open at `.compactMin`.
- Auto-compact state must NOT overwrite persisted desktop `sidebarWidth`, `sidebarCompactRail`, `previewWidth`, or `previewCompactWidth` settings, and restores automatically once the window expands past the threshold.

---

## 5. Hairline Borders Only in Default Contrast Mode

**中文规范**
- 默认模式（`!theme.isIncreasedContrast`）下，常规非聚焦交互控件维持柔和填充与低对比细腻微线（`DesignTokens.strokeHairline`, `0.5pt`），**严禁引入 `1.0pt`（`DesignTokens.strokeRegular`）或 WCAG `>= 3.0:1` 深色静态描边**。
- `strokeRegular` 与高对比描边仅允许用于系统「增强对比度」模式（`isIncreasedContrast == true`）、焦点高亮环（`1.5pt` `theme.accent`）以及错误警示卡片。

**English Specification**
- In default contrast mode (`!theme.isIncreasedContrast`), unfocused interactive controls keep soft fills and `0.5pt` hairline micro-strokes (`DesignTokens.strokeHairline`). **NEVER** apply `1.0pt` (`DesignTokens.strokeRegular`) or `>= 3.0:1` high-contrast borders to unfocused controls in default mode.
