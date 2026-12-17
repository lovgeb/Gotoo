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

## 4. Half-Screen Auto-Compact Left Sidebar

**中文规范**
- 当窗口宽度满足 `windowWidth <= max(756, ceil(screenVisibleWidth * 0.5))`（含窗口移动至其他显示器或屏幕参数变化）时，左侧边栏（`SidebarView`）自动切换为 `62pt` 紧凑图标栏模式（`isCompactRail`），保证中心浏览区与右侧栏可用空间。
- 自动紧凑模式**不得覆盖**用户持久化的桌面展开宽度 `sidebarWidth` 或 `sidebarCompactRail` 设置；当窗口重新大于半屏阈值时，自动还原到桌面侧栏状态。

**English Specification**
- When `windowWidth <= max(756, ceil(screenVisibleWidth * 0.5))` (checked on resize, screen move, and screen parameter changes), `SidebarView` automatically collapses into `62pt` compact icon-rail mode (`isCompactRail`).
- Auto-compact state must NOT overwrite persisted desktop `sidebarWidth` or `sidebarCompactRail` settings, and restores automatically once the window expands past the half-screen threshold.

---

## 5. Hairline Borders Only in Default Contrast Mode

**中文规范**
- 默认模式（`!theme.isIncreasedContrast`）下，常规非聚焦交互控件维持柔和填充与低对比细腻微线（`DesignTokens.strokeHairline`, `0.5pt`），**严禁引入 `1.0pt`（`DesignTokens.strokeRegular`）或 WCAG `>= 3.0:1` 深色静态描边**。
- `strokeRegular` 与高对比描边仅允许用于系统「增强对比度」模式（`isIncreasedContrast == true`）、焦点高亮环（`1.5pt` `theme.accent`）以及错误警示卡片。

**English Specification**
- In default contrast mode (`!theme.isIncreasedContrast`), unfocused interactive controls keep soft fills and `0.5pt` hairline micro-strokes (`DesignTokens.strokeHairline`). **NEVER** apply `1.0pt` (`DesignTokens.strokeRegular`) or `>= 3.0:1` high-contrast borders to unfocused controls in default mode.
