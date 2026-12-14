# Security Policy / 安全策略

## Reporting a Vulnerability / 报告安全漏洞

请勿在公开 Issue 中直接披露安全漏洞细节。 / Please **do not** report security vulnerabilities through public GitHub Issues.

请通过 GitHub **Private Vulnerability Reporting** 提交：
- <https://github.com/lovgeb/Gotoo/security/advisories/new>

报告中请尽量包含：
- 受影响模块或文件路径（如 `GotooCore`、`GotooAI`、`MCP`、`Tools/gotoo-tsnet`）
- 复现步骤、环境信息（macOS 版本、构建提交号）与最小 PoC
- 潜在影响范围评估

### Response Timeline / 响应时间

- 我们会在 **72 小时内** 确认收到报告，并在 **7 天内** 给出初步评估与修复计划。
- 漏洞修复发布后，我们将在协调一致的前提下致谢报告者并发布安全公告。

## Supported Versions / 支持版本

| Version / 版本 | Supported / 是否支持 |
| --- | --- |
| `main` & Latest Release | ✅ Yes |
| Older releases | ❌ Please upgrade to latest |

## Scope / 重点保护范围

- 本地 AI 隐私边界与目录访问限制（`PrivacyGuard` / Ghost-Diff / MCP Server）
- 归档解压与下载文件隔离（`FileService` / `ArchiveBrowseService` / macOS Quarantine）
- 终端 PTY、SSH/SFTP 与快捷键启动参数拼接边界
- 嵌入式 Tailscale 辅助进程（`Tools/gotoo-tsnet`）与云盘 OAuth/HTTP 重定向安全
