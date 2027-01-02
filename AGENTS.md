# Gotoo Workspace Rules

## 构建后自动启动新版应用

- 在 `Gotoo` 项目中完成代码修改并执行应用构建后，自动完成打包安装并启动新版应用，无需等待用户再次要求：
  1. 运行 `./scripts/build-app.sh release --install`（构建 Release 产物、退出旧实例并覆盖安装到 `/Applications/Gotoo.app`）。
  2. 运行 `open -a /Applications/Gotoo.app` 启动新版应用。
  3. 通过 `pgrep -fl "/Applications/Gotoo.app/Contents/MacOS/Gotoo"` 确认新进程已启动。
- 例外情况：仅当用户明确要求“只编译/只跑测试/不要启动应用”，或在无头快照回归模式下，才跳过自动启动。

## 悬浮提示与下拉选项展示快捷键

- 仅作用于本项目的 UI 交互规范：所有悬浮提示（Tooltip）与下拉菜单/浮层选项（`NSMenu`、自定义下拉面板、Popover），凡对应操作存在快捷键或键盘交互指令，应尽可能明确展示，便于用户识记与键盘操作。
- **悬浮提示（Tooltip）**：保留并展示清晰的操作名称 + 快捷键（例如 `后退 ⌘[` 或双行/徽标样式），不得无故剥离按钮或图标的快捷键提示；若快捷键属于 `ShortcutRegistry`，优先读取 `AppState.shared.binding(for:).displayString` 以同步用户自定义绑定。
- **下拉选项与浮层菜单**：
  - 原生 `NSMenuItem` 应尽量设置正确的 `keyEquivalent` / `keyEquivalentModifierMask`（或在上下文菜单/子菜单中右对齐展示标准 macOS 修饰符符号 `⌃` `⌥` `⇧` `⌘` `↵` `⌫`）。
  - 自定义下拉浮层（如工作区切换器、排序/视图/筛选面板等）应在选项右侧对齐展示对应快捷键，并在支持键盘导航/组合键操作（如 `↵`、`⇧↵`、`Esc`）时于底部提供轻量键盘提示栏。
- **一致性约束**：快捷键展示必须与主菜单及 `ShortcutRegistry` 的实际有效绑定保持一致，避免出现过期或冲突的按键文案。

## 图标与文字光学水平居中规范（防回归硬约束）

- **禁止使用的反模式**：
  - 严禁在自绘视图/按钮中手写 `(bounds.height - textSize.height) / 2` 作为文字垂直居中坐标（PingFang SC / SF Pro 字形墨迹中心与行框中心存在 ~0.5–1.5px 偏差，且在 `@2x` 下会与图标产生反向半像素取整阶梯）。
  - 严禁在非翻转坐标系（`isFlipped == false`）中直接传 `height: textSize.height + 1` 而未做顶部补偿（会导致 `maxY` 上移 `1pt`）。
  - 严禁硬编码文字/图标坐标（如 `y: 3, height: 15` 或 `rect.midY - 7.5`），严禁直接按 `styled.size` 绘制 SF Symbol（SF Symbol 含大量非对称透明留白）。
  - 严禁对同一组合按钮内的图标和文字分别独立做垂直居中取整。
- **强制使用的统一原语（见 `Sources/GotooCore/Views/Reuse.swift` & `docs/ui-design-spec.md` §7.5）**：
  - **图标 + 文字组合**：必须调用 `GotooTextMetrics.drawOpticallyCenteredIconAndText(...)`（内部先锚定文字实际墨迹中心 `renderedTextMidY`，再将 `GotooSymbolMetrics.drawCenteredSymbol` 直接对齐到 `renderedTextMidY`，水平方向基于 `GotooSymbolMetrics.inkBounds` + `GotooTextMetrics.opticalInkBounds` 联合居中）。
  - **独立自绘文本 + 同行图标**：必须先用 `let textMidY = GotooTextMetrics.drawOpticallyCenteredText(...)` 取得文字光学中线，再把同行图标（`GotooSymbolMetrics.drawCenteredSymbol`）居中对齐到 `textMidY`。
  - **单行 `NSTextField` 标签（与图标/按钮同排或居于胶囊内）**：严禁直接用普通 `NSTextField(labelWithString:)` 搭配 `(h - 15) / 2` 或 `floor((h - intrinsicHeight) / 2)`；必须使用 `NSTextField.gotooOpticallyCenteredLabel(...)`（内部装配 `OpticallyCenteredTextFieldCell`）并将控件纵框占满容器行高 `bounds.height`，同行 SF Symbol 必须使用 `GotooCenteredSymbolView`（占满同高）。
  - **单行可编辑输入框（搜索框/筛选框/胶囊输入）**：必须装配 `VerticallyCenteredTextFieldCell` / `VerticallyCenteredSecureTextFieldCell` 并占满行高，严禁开启 `usesSingleLineMode = true`（会导致自定义字体下占位字相对光标与输入文本垂直错层）。
- **Retina `@2x` 像素级验收红线**：
  - 控件内部图标与文字中心偏差：`abs(iconMidY - textMidY) <= 0.5px`（`0.25pt`）。
  - 组合内容水平对称度：`abs(leftMarginPx - rightMarginPx) <= 2px`（`1pt`）。
  - 同排横向跨控件基线/光学中线（如底栏/标签栏/面包屑栏）：所有相邻图标与文字元素中线差 `<= 1.0px`（`0.5pt`）。
  - 新增或修改任何自绘图文控件时，必须在 `Tests/GotooTests/ComprehensiveOptimizationTests.swift` 中补充 2x 离屏光栅化像素回归断言。

## 控件边框与设计令牌防回归规范（硬约束）

- **默认模式严禁加重/加粗交互控件外框**：
  - 工具栏与次级功能区的轻量按钮默认采用「浅色底填充（`controlBg` / `accentSoft`）+ 无外框或细腻低透明微线」，所有非聚焦的常规交互控件在默认模式（`theme.isIncreasedContrast == false`）下**必须保持视觉一致性**，严禁为部分控件单独加上粗边框或高对比度深色描边，导致浅色底无框按钮与深框按钮并排割裂。
  - 严禁在默认模式下将 `DesignTokens.strokeRegular`（`1.0pt`）或 WCAG `>= 3.0:1` 深色/高不透明度边框套用到 `GotooPillButton`、`GotooSegmentedPill`、`ToolbarView`（`navGroupBg`）、`SidebarView`（`searchContainer`）、`TabBarView`、`PathBarView`、`GotooCapsuleSearchField`、`GotooCapsuleTextField`、`GotooPopUpButton`、`GotooToggleSwitch`、`GotooCheckBox` 或 `ConvertSliderCell`。
- **强对比与粗描边的唯一合法作用域**：
  - `>= 3.0:1` 强对比边界与 `1.0pt`（`DesignTokens.strokeRegular`）描边仅允许出现在系统「增强对比度」模式（`theme.isIncreasedContrast == true`）、当前键盘/输入焦点高亮环（`theme.accent`）以及全屏错误警示卡片中。
- **已明确拒绝的改动（禁止重复采纳）**：
  - Batch 3 曾尝试在默认模式下引入 `1.0pt` 与 `3:1` 深色控件边框，已于 `f01628d` 回退；Stitch Loop 建议 `72b2e799-363d-4b01-b6a5-a09dfc4c6291`（PR #117 `"Shared control borders fail 3:1 non-text contrast"`）在默认模式下强加 `controlBorder` / `strokeRegular` 亦已被人类明确拒绝并回退。后续任何自动建议不得再次引入默认模式加粗边框。

## 右侧栏切换与布局防回归规范（硬约束）

- **顶部工具栏为右侧栏唯一切换入口（严禁右栏重复分段选择器）**：
  - 顶部工具栏右上角按钮区（检查器 `previewBtn`、终端 `terminalBtn`、计算器及未来扩展右侧栏插件按钮 `pluginBtn` 等）即为右侧栏（`RightPanelContainerView`）的**唯一面板切换入口**。
  - **严禁在右侧栏顶部再次添加**分段选择器（`GotooSegmentedPill`）、二级标签切换条（曾存在后已彻底移除的 `RightPanelTabBarView`）或重复展示「检查器 / 计算器」等标题。`RightPanelContainerView` 内容容器必须始终占满右栏 100% 高度（详见 [docs/stitch-ui-guardrails.md](docs/stitch-ui-guardrails.md)）。
- **窗口文件搜索固定左下角（严禁迁回右上角工具栏）**：
  - 窗口文件检索入口固定位于窗口左下角：`SidebarView` 底部常态展示搜索图标按钮，点击原地展开轻量搜索框（带 `ext: kind: -排除` 语法提示）；当左栏处于 `62pt` 紧凑图标栏或窄于 `132pt` 时弹出 `CompactSearchPopoverController` 浮层执行检索；当左栏隐藏（`!sidebarVisible`）时由 `StatusBarView` 左下角回退搜索图标按钮向上弹出 `CompactSearchPopoverController`。
  - **严禁在右上角 `ToolbarView` 放置常驻搜索框**，以确保顶部右侧预留充足的检查器 / 终端 / 计算器 / 未来扩展按钮空间且在最小右栏宽度下零重叠。
- **右侧栏硬性最小宽度与窄宽纯图标适配**：
  - 右侧栏受硬性最小宽度保护（常规窗口 `DesignTokens.previewMinWidth = 220pt`，紧凑窗口 `DesignTokens.previewCompactMinWidth = 208pt`），窗口缩放与拖拽分栏条时均不得压缩至阈值以下。
  - 在窄宽态（`< 246pt`）下，检查器（`PreviewPanelView` 操作栏及 `clearTagBtn` / `downloadPreviewBtn`）、内置计算器插件（`soulver-calculator` 通过 `.app-shell.tier-icon-only`）及未来所有右侧栏插件控件**必须仅显示图标、隐藏文字标签**并保留完整 Tooltip 提示，禁止文字截断或溢出重叠。
- **默认三栏展开与双侧栏三态自适应（硬约束）**：
  - 默认启动及新装配置下，左中右三栏默认全部展开（`showSidebar = true`、`showPreview = true`、桌面态默认最佳宽度）。
  - 左右双栏统一支持三态（`ColumnDisplayState`：`hidden` / `compactMin` / `optimal`），中栏自适应填充剩余可用宽度。
  - 当窗口内容宽度 `<= min(1040, max(756, ceil(screenVisibleWidth * 0.5)))`（覆盖 MacBook 1/2 左右分屏、1/4 角落分屏以及大屏窄分屏，不含上下半屏与 27"+ 外接屏 `1240pt` 默认启动）时，已展开的左侧栏自动切至 `62pt` 紧凑图标栏（`.compactMin`）、已展开的右侧栏自动切至最小宽（`.compactMin`：`208pt`/`220pt`），隐藏栏保持隐藏，同时保留桌面宽度记忆与偏好不被覆盖；窗口恢复宽于阈值时自动还原。

---

## Repository Targets & Overview

Shared instructions and local verification commands for contributors and coding agents working on **Gotoo** (matches `.github/workflows/ci.yml`).

> Note: `AGENTS.md` is tracked in Git. Keep personal, untracked workspace notes in a gitignored file such as `TODO.md`.

- **Swift Package (`Package.swift`)**: Swift 6.0 / AppKit (macOS 14.0+), zero external Swift dependencies (links system `sqlite3`).
  - Products: `GotooAI` (`Sources/GotooAI`), `GotooCore` (`Sources/GotooCore`), `Gotoo` (`Sources/GotooApp`), `GotooDropletLauncher` (`Sources/GotooDropletLauncher`)
  - Test targets: `GotooAITests` (`Tests/GotooAITests/`), `GotooTests` (`Tests/GotooTests/`)
- **Go Helper (`Tools/gotoo-tsnet/`)**: Go 1.27.4+ module (`gotoo-tsnet`) providing the bundled Tailscale `tsnet` helper binary and unit tests (`Tools/gotoo-tsnet/main_test.go`).
- **Plugin JS Tests (`Tests/PluginJSTests/`)**: Node.js 22 `node:test` unit tests (zero external npm dependencies) covering the built-in plugins (`ai-agents`, `dev-packages`, and `soulver-calculator` under `Sources/GotooCore/BuiltInPlugins/`).
- **Packaging Script (`scripts/build-app.sh`)**: Bash script that builds Swift targets, validates all bundled built-in plugin manifests in `Gotoo_GotooCore.bundle`, builds/bundles `gotoo-tsnet`, generates/copies icons, and signs `dist/Gotoo.app`.

## Local Build & Verification Commands

Run the relevant checks below before committing or opening a pull request.

### 1. Swift (`Package.swift`)

Prerequisites: macOS with Xcode or Apple Command Line Tools providing the Swift 6 toolchain and macOS 26+ SDK (`swift --version`; minimum deployment target remains macOS 14.0).

```bash
# Build all Swift targets and test targets once (matches CI)
swift build --build-tests

# Or build just library/executable targets
swift build
swift build --product GotooAI

# Run Swift unit tests per suite without rebuilding (matches CI)
swift test --skip-build --no-parallel --filter GotooAITests
swift test --skip-build --no-parallel --filter GotooTests

# Or run all Swift unit tests together with full Xcode
swift test --no-parallel

# Run Swift unit tests under macOS Command Line Tools (loads TestingMacros plugin)
swift test --no-parallel -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

- **Command Line Tools note**: If you use standalone macOS Command Line Tools without full Xcode, pass the `-plugin-path` flag above so Swift Testing resolves `TestingMacros` (combine with `--no-parallel --filter GotooAITests` or `--no-parallel --filter GotooTests` to run a single suite).

### 2. Go (`Tools/gotoo-tsnet/`)

Prerequisites: Go 1.27.4+ (`go version`).

```bash
cd Tools/gotoo-tsnet
go test -race -v ./...
go vet ./...
gofmt -l .
GOOS=darwin go build ./...
```

- **Formatting check**: `gofmt -l .` prints paths of any unformatted `.go` files. Empty output means formatting is clean; format with `gofmt -w .` if needed.

### 3. Shell Scripts (`scripts/build-app.sh`)

```bash
# Syntax check
bash -n scripts/build-app.sh

# Static analysis / lint check
shellcheck scripts/build-app.sh
```

### 4. App Bundle Build (macOS)

```bash
# Build release .app bundle into dist/Gotoo.app (manual/local workflow, not run in CI)
./scripts/build-app.sh release

# Cross-compile release .app bundle for a specific target architecture (arm64 or x86_64; also supports GOTOO_ARCH)
./scripts/build-app.sh release --arch arm64
```

### 5. Localization

```bash
# Verify localization catalogs, migrated files, and persisted enum raw values
python3 scripts/check-localization.py
```

### 6. Plugin JS (`Tests/PluginJSTests/`)

Prerequisites: Node.js 22 (`node --version`), zero external npm dependencies.

```bash
# Run built-in plugin JavaScript tests (ai-agents, dev-packages, and soulver-calculator)
node --test Tests/PluginJSTests/*.test.mjs
```

## Guidelines

- Keep `Package.swift` free of third-party SwiftPM runtime dependencies (system `sqlite3` only) and keep code pure Swift 6 / AppKit.
- Do not modify or weaken existing tests in `Tests/GotooAITests/`, `Tests/GotooTests/`, `Tests/PluginJSTests/`, or `Tools/gotoo-tsnet/main_test.go` to mask failures.
- Never commit secrets, API keys, certificates, personal home paths (`/Users/<name>/...`), or real host/IP credentials.
- Do not disable core linter safety rules, skip pre-commit hooks, or mask command failures with `|| true`, `continue-on-error: true`, or unchecked stderr redirection.
- Security-sensitive changes (file operations, archive extraction, shell/PTY invocation, network redirects, MCP root containment) must include unit tests.

## Local Pre-Commit Setup

Install the pinned `pre-commit` version from `.github/requirements-lint.txt` and register the hook once after cloning so every `git commit` validates staged files in strict mode:

```bash
python3 -m pip install -r .github/requirements-lint.txt
pre-commit install
```

Run all hooks across the entire repository:

```bash
pre-commit run --all-files
```

## Exact Lint & Format Commands (Matching `.github/workflows/lint.yml`)

### Swift (macOS / Swift 6 toolchain + SwiftLint)

CI pins SwiftLint `0.65.1` by immutable container digest (`sha256:f47e083201e47a136cda5ae847595bfe00226c444ca226fa74fa5dc648a9b057`, `.github/workflows/lint.yml`); match this version locally to avoid rule drift (and update both `SWIFTLINT_VERSION` and `SWIFTLINT_DIGEST` together on upgrades).

```bash
swiftlint lint --strict --config .swiftlint.yml Package.swift Sources Tests scripts/generate-icon.swift
swift format lint --strict --configuration .swift-format --recursive Package.swift Sources Tests scripts/generate-icon.swift
```

To auto-format Swift files in place before committing:

```bash
swift format --in-place --configuration .swift-format --recursive Package.swift Sources Tests scripts/generate-icon.swift
```

### Go (`Tools/gotoo-tsnet/`)

```bash
(cd Tools/gotoo-tsnet && unformatted="$(gofmt -l .)" && [ -z "$unformatted" ])
(cd Tools/gotoo-tsnet && go vet ./...)
(cd Tools/gotoo-tsnet && golangci-lint run --config ../../.golangci.yml ./...)
```

### Bash (`scripts/`)

```bash
shellcheck -x --severity=warning scripts/*.sh
```

### Localization

```bash
python3 scripts/check-localization.py
```

### Ruleset Gate-Name Parity

```bash
./scripts/check-ruleset-gate-parity.sh
```

### Pre-Commit Config Validation

```bash
pre-commit validate-config .pre-commit-config.yaml
```

## Required Branch-Protection Gate Checks (`main`)

The canonical required status checks for `main` (GitHub repository ruleset `29447647`, "Protect main branch") are the two always-run aggregator jobs:

- **`ci-gate`** (`.github/workflows/ci.yml`, `name: ci-gate`): Aggregates `changes`, `go`, `swift`, `prune-swift-cache`, and `plugin-js`. Allows path-filtered or event-filtered skips on `go`, `swift`, `prune-swift-cache`, and `plugin-js` while failing closed on any `failure` or `cancelled` result (or non-`success` `changes` result).
- **`lint-gate`** (`.github/workflows/lint.yml`, `name: lint-gate`): Aggregates `hygiene-and-shell`, `go-lint`, and `swift-lint` (including the strict `./scripts/check-ruleset-gate-parity.sh` check inside `hygiene-and-shell`). Fails closed whenever any upstream lint job does not succeed (`failure`, `cancelled`, or unexpected `skipped`).

### Maintenance & Rollout Rules

- **Match exact context names**: Ruleset `29447647` must reference the exact GitHub Actions job `name:` values (`ci-gate` and `lint-gate`).
- **Keep gates in sync with workflow edits**: When adding, renaming, or adding path filters to jobs in `.github/workflows/ci.yml` or `.github/workflows/lint.yml`, update `ci-gate` or `lint-gate` in the same pull request so branch protection requires no ruleset changes. Gate-name drift is blocked locally by the `check-ruleset-gate-parity` pre-commit hook (`.pre-commit-config.yaml`) and in CI by `lint-gate` (`hygiene-and-shell`).
- **Ruleset rollout order & operational sequence (`RULESET_AUDIT_TOKEN`, `RULESET_AUDIT_PHASE`, ruleset `29447647`)**:
  1. Configure the read-only repository secret `RULESET_AUDIT_TOKEN` (`Administration: Read`) on `lovgeb/Gotoo`.
  2. **Phase 1 activation**: Run `./scripts/verify-main-ruleset.sh apply --phase phase1` (then `verify --phase phase1`) to require `lint-gate` on ruleset `29447647`, leave `vars.RULESET_AUDIT_PHASE` unset or set it to `phase1`, and trigger `workflow_dispatch` on `.github/workflows/ruleset-audit.yml` to confirm a green live audit.
  3. **Phase 2 promotion** (once `Swift (Build & Test)` passes reliably on `main` and pull requests): Run `./scripts/verify-main-ruleset.sh apply --phase phase2` to add `ci-gate` alongside `lint-gate`, set the repository variable `RULESET_AUDIT_PHASE` to `phase2`, and trigger `workflow_dispatch` with `inputs.phase=phase2` to confirm green verification.
- **Ruleset audit phase override (`RULESET_AUDIT_PHASE`)**: Scheduled runs of `.github/workflows/ruleset-audit.yml` (`live-ruleset-audit`) resolve the audit phase in order `inputs.phase` → `vars.RULESET_AUDIT_PHASE` → `phase1` and fail closed on any value outside `phase1` or `phase2`. Maintainers can promote scheduled audits to `phase2` by updating the repository variable `RULESET_AUDIT_PHASE` without editing workflow files, and can test `phase2` readiness before promotion via `workflow_dispatch` with `inputs.phase=phase2` (which overrides `vars.RULESET_AUDIT_PHASE` for that single run).
- **macOS runner pool override (`SWIFT_MACOS_RUNNER`)**: `.github/workflows/ci.yml` (`Swift (Build & Test)`) and `.github/workflows/release.yml` (`Build & Package (arm64)`) default to `macos-26-intel` (with explicit `--arch arm64` cross-compilation for releases). Maintainers can set the optional GitHub Actions repository variable `SWIFT_MACOS_RUNNER` (for example, to `macos-26`) to switch Swift CI and release jobs to another macOS runner image without editing workflow files.
- **CI path filtering (`Tests/PluginJSTests/`)**: Changes restricted to `Tests/PluginJSTests/` trigger `plugin-js` (`ubuntu-latest`) and `ci-gate` while skipping the macOS `swift` job (`Swift (Build & Test)`). Changes under `Sources/GotooCore/BuiltInPlugins/` continue to trigger both `plugin-js` and `swift`.
- **CI concurrency & cancellation**: `.github/workflows/ci.yml` cancels superseded in-progress or pending runs on `pull_request` events and on `push` events to `refs/heads/main`, while `workflow_call` invocations (such as `.github/workflows/release.yml`) run to completion without canceling.

### Ruleset Update & Verification Commands (`scripts/verify-main-ruleset.sh`)

Prerequisites: `gh` CLI authenticated with repository administration access and `jq`.

- **Required GitHub permissions / scopes**:
  - `verify` / `plan` (read-only `GET /repos/lovgeb/Gotoo/rulesets/29447647`): repository read/admin access (`Administration: Read` on a fine-grained PAT, or `repo` scope via `gh auth login`).
  - `apply` (`PUT /repos/lovgeb/Gotoo/rulesets/29447647`): repository **Admin** role with `Administration: Read and write` on a fine-grained PAT, or a classic PAT / `gh auth login` token with `repo` scope belonging to a repository administrator.

The script fetches the live ruleset and merges `required_status_checks` into the existing `rules` array so baseline rules (`deletion`, `non_fast_forward`, and `pull_request`) are always preserved.

```bash
# Phase 1: Require lint-gate only (do not require ci-gate yet)
./scripts/verify-main-ruleset.sh plan --phase phase1
./scripts/verify-main-ruleset.sh apply --phase phase1
./scripts/verify-main-ruleset.sh verify --phase phase1

# Phase 2: Promote ci-gate alongside lint-gate once Swift (Build & Test) is stable
./scripts/verify-main-ruleset.sh plan --phase phase2
./scripts/verify-main-ruleset.sh apply --phase phase2
./scripts/verify-main-ruleset.sh verify --phase phase2
```

### Automated Ruleset Drift Audit & Gate-Name Parity (`.github/workflows/ruleset-audit.yml`)

- **Workflow triggers & jobs**:
  - `gate-name-parity` (**secret-free**): Runs on daily `schedule` and `workflow_dispatch` in `.github/workflows/ruleset-audit.yml`. Pull-request enforcement runs inside `lint-gate` (`hygiene-and-shell` in `.github/workflows/lint.yml`) and via the local `check-ruleset-gate-parity` hook in `.pre-commit-config.yaml`, avoiding duplicate advisory checks on pull requests while blocking gate-name drift before merge.
  - `live-ruleset-audit`: Runs on daily `schedule` and manual `workflow_dispatch`. Resolves `PHASE` in order `inputs.phase` → `vars.RULESET_AUDIT_PHASE` → `phase1`, rejects any value outside `phase1` or `phase2` with exit code `1`, and runs `./scripts/verify-main-ruleset.sh verify --phase "${PHASE}"` against live ruleset `29447647` to detect configuration drift.
- **Required read-only secret (`RULESET_AUDIT_TOKEN`)**:
  - Configure repository secret `RULESET_AUDIT_TOKEN` with a fine-grained PAT or GitHub App token scoped to `lovgeb/Gotoo` granting **only** `Administration: Read` (`administration: read`).
  - Never store an admin write token in CI secrets; `live-ruleset-audit` is strictly read-only and fails closed if `RULESET_AUDIT_TOKEN` is missing.
- **Local gate-name parity check**:

```bash
./scripts/check-ruleset-gate-parity.sh
pre-commit run check-ruleset-gate-parity --all-files
```

### Automated Actions Cache Cleanup (`.github/workflows/cache-cleanup.yml`)

- **Workflow triggers & permissions**:
  - `pull_request` (`types: [closed]`): Deletes GitHub Actions caches scoped to `refs/pull/<number>/merge` when a pull request is closed or merged.
  - Daily `schedule` and manual `workflow_dispatch`: Prunes superseded `-swift-` caches (both legacy `-swift-` and older `-swift-v2-` entries) while retaining the 2 newest `refs/heads/main` `-swift-v2-` caches.
  - Runs on `ubuntu-latest` with `actions: write` scoped strictly to the cleanup job (the macOS `swift` job in `.github/workflows/ci.yml` never receives `actions: write`).
- **Manual cache quota recovery command**:

```bash
gh workflow run cache-cleanup.yml --ref main
```
