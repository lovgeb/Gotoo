# Gotoo — 纯 Swift macOS 原生智能文件工作台

**Gotoo** 是一款使用 **纯 Swift 6 + AppKit** 打造的 macOS 原生本地文件管理器与智能工作台——零第三方依赖，支持 macOS 14.0+，融合高效多窗格工作流、克制分层美学与本地优先的 AI 语义能力。

---

## 快速开始

```bash
# 运行全部单元测试（macOS Command Line Tools 环境下加载 TestingMacros 插件）
swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing

# 运行内置 Tailscale 助手（Go 模块）的单元测试与静态检查
(cd Tools/gotoo-tsnet && go test ./... && go vet ./...)

# 构建带 ad-hoc 签名与图标的 Release 应用包 -> dist/Gotoo.app
./scripts/build-app.sh release

# 构建并安装到 /Applications/Gotoo.app
./scripts/build-app.sh release --install

# 启动纯 Swift MCP stdio 服务（供 Claude Desktop / Cursor / Windsurf 等外部智能体接入）
./dist/Gotoo.app/Contents/MacOS/Gotoo --mcp-stdio

# 运行无头 GUI 视觉回归与状态检查
GOTOO_SNAPSHOT=/tmp/gotoo-verify/s ./dist/Gotoo.app/Contents/MacOS/Gotoo
```

### 代码规范与 Pre-commit 检查

提交前建议启用 `pre-commit`（需本机已安装 `pre-commit`、`swiftlint`、`go`、`golangci-lint`、`shellcheck`）：

```bash
# 安装 Git pre-commit 钩子
pre-commit install

# 全仓库运行所有格式与静态检查（与 CI `.github/workflows/lint.yml` 一致）
pre-commit run --all-files
```

完整的本地构建、测试与分语言 Lint 检查命令（涵盖 Swift、Go 与 Shell 脚本）请参阅 [AGENTS.md](AGENTS.md)。

---

## 核心特性

### 1. 高效多窗格与工作区工作流
- **五种视图模式 (`⌘1`–`⌘5`)**：列表、图标网格、画廊胶片条、Miller 分栏（`←/→` 全键盘导航、祖先路径高亮、末列图像元数据卡）以及 **空间语义画布 (`⌘5`)**；支持原地文本重命名浮层与 `/` 行内快速筛选条。
- **1 / 2 / 3 / 4 灵活分屏窗格**：单窗格、垂直双栏、水平双栏、三分屏（上一下二 / 上二下一）、四分屏，支持独立路径恢复、`⌃Tab` 循环焦点、`⌘\` 交换双窗格、`⌥⌘=` 同步目录、双窗格同步浏览与选择对比。
- **工作区记忆与切换**：标题栏交通灯右侧提供「工作区」悬浮管理面板，完整记忆标签页、分栏布局、侧栏/检查器/终端/暂存架状态与窗口尺寸；支持名称/路径实时搜索、自定义图标保存，以及一键**恢复变动**。
- **高阶工具集 & 快捷键自定义**：冲突可视化对比弹窗、256KB 流式复制/移动/远程传输队列、批量重命名 (`⌥⌘R`)、6 算法哈希校验 (`⌥⌘H`)、图像转换/缩放/旋转、ZIP/TAR.GZ 归档免解压浏览、WebDAV / SFTP（`~/.ssh/` 私钥选择与 `0600` 权限检查）、云端网盘集成、Finder 备注与 POSIX 权限矩阵检查器 (`⌘I`)，以及交互式快捷键录制器。
- **5 套三层语义主题预设**：`经典晴蓝`、`北境蓝灰`（默认）、`纯净中性`、`深海青岚`、`暖白象牙`，均支持浅色 / 深色 / 跟随系统，并适配 3 档密度、3 档动效与系统减少动态效果，在 macOS 26+/27+ 自动启用 `NSGlassEffectView` 浮层材质。

### 2. 本地优先的 AI 能力矩阵 (M0–M5)
- **M0 信任底座与原子回滚**：`PrivacyGuard` 敏感凭证/越界校验、`.gotooignore` 规则、`SQLiteDatabase`（WAL + FTS5 + Float32 向量 BLOB）与 `TransactionJournal` 事务审计日志，配合 **Ghost-Diff 审阅画布 (`⌘⇧G`)** 与 **AI 事务时间线 (`⌥⌘T`)**，所有文件改动均可预览并一键回滚。
- **M1 本地多模态语义检索**：基于 `PDFKit` + `Vision` OCR / 图像特征指纹 + `NaturalLanguage` 跨语言嵌入 + `Accelerate` `vDSP` 余弦检索与 RRF 混合排序，全离线毫秒级检索，支持温控与低电量节流。
- **M2 分层 AI 路由与智能工具**：离线确定性规划 (`DeterministicPlanner`) → Apple 端侧 `FoundationModels` (`DynamicGenerationSchema`) → 可选本地 Ollama / MLX 或 BYOK OpenAI 兼容接口；内置智能去重工作室 (`⌥⌘U`)、AI 语义重命名与动态目录简报栏。
- **M3 空间语义画布 (`⌘5`)**：在不改动磁盘路径的前提下提供「智能聚类」与「关联星图」双视角，支持一键暂存或经 Ghost-Diff 物化为子目录。
- **M4 自然语言自动收件箱 (`⌥⌘I`)**：`WatchRuleCompiler` + `AutoInboxEngine` 将自然语言描述编译为条件规则，支持先审后行或自动执行并记账。
- **M5 MCP Server (`--mcp-stdio`)**：纯 Swift JSON-RPC 2.0 服务端，暴露 `gotoo_search_semantic`、`gotoo_get_workspace_context`、`gotoo_propose_file_plan` 等工具，让外部 AI Agent 的整理提案进入 Gotoo Ghost-Diff 等待用户确认。

---

## 模块结构

- [Package.swift](Package.swift)：SwiftPM 清单（零外部依赖，仅链接系统 `sqlite3`）
- `Sources/GotooAI/`：独立 AI 与索引内核（模型、隐私守卫、SQLite/向量索引、事务日志、推理路由、自动收件箱、MCP 桥接）
- `Sources/GotooCore/`：AppKit 桌面界面核心（设计令牌、主窗口与多窗格控制器、工作区切换器、文件/网络/云盘服务与各类视图窗口）
- `Sources/GotooApp/`：应用入口（支持 `--mcp-stdio` 无窗口模式）
- `Tests/`：`GotooTests` 与 `GotooAITests` 单元测试套件
- `Tools/gotoo-tsnet/`：内置 Tailscale (`tsnet`) 辅助服务（Go 1.27.4+ 模块与单元测试）
- `scripts/`：[build-app.sh](scripts/build-app.sh)、[generate-icon.swift](scripts/generate-icon.swift)
- `docs/`：[AI 演进规划 (M0–M5)](docs/ai-future-roadmap.md)

---

## 发布与校验 (Releases & Verification)

### 触发自动发布
本项目通过 [`.github/workflows/release.yml`](.github/workflows/release.yml) 自动构建、打包、生成 `SHA256SUMS.txt` 与 SLSA 构建来源证明（Build Provenance），并发布到 GitHub Releases：

```bash
# 推送语义化版本标签（支持预发布标签，如 v1.2.0-rc.1）
git tag v1.2.0
git push origin v1.2.0
```

也可在 GitHub Actions 页面通过 **Run workflow (`workflow_dispatch`)** 手动重新触发已有语义化版本标签的发布流程；触发时请将 **Use workflow from** 切换到目标发布标签（例如 `v1.2.0`），或使用 CLI `gh workflow run release.yml --ref v1.2.0 -f tag=v1.2.0`，以确保 `GITHUB_SHA`、`GITHUB_REF` 与 SLSA 构建来源证明绑定到该标签提交。

### 可选 Apple Developer ID 签名与公证 Secrets
在仓库的 **Settings → Secrets and variables → Actions** 中配置以下 Secrets 时，发布流水线会自动使用 Developer ID 硬化运行时签名（先签 `Contents/Helpers/gotoo-tsnet`，再签 `Gotoo.app`），并通过 `xcrun notarytool` 提交 Apple 公证与 `xcrun stapler` 装订票据：

- `APPLE_CERT_P12_BASE64`：Base64 编码的 Developer ID Application `.p12` 证书
- `APPLE_CERT_PASSWORD`：`.p12` 证书导出密码
- `APPLE_SIGNING_IDENTITY`：签名身份名称（例如 `Developer ID Application: Your Name (TEAMID)`）
- `APPLE_NOTARY_KEY_ID`：App Store Connect API Key ID
- `APPLE_NOTARY_ISSUER_ID`：App Store Connect API Issuer ID
- `APPLE_NOTARY_PRIVATE_KEY`：App Store Connect `.p8` 私钥（支持原始 PEM 或 Base64 编码）

若未配置上述 Secrets，流水线会自动回退至 ad-hoc 签名（`GOTOO_SIGN_IDENTITY=-`），跳过 Apple 公证，并在 Release 说明中标明 ad-hoc 签名状态。

### 下载校验
从 GitHub Releases 下载 `Gotoo-<version>-macos-<arch>.zip` 与 `SHA256SUMS.txt` 后，可使用以下命令校验文件完整性与构建来源：

```bash
# 1. 校验 SHA-256 摘要
shasum -a 256 -c SHA256SUMS.txt

# 2. 校验 GitHub SLSA 构建来源证明
gh attestation verify Gotoo-<version>-macos-<arch>.zip --repo lovgeb/Gotoo
```

---

## 开源许可

本项目采用 [MIT License](LICENSE) 开源。
