import CoreSpotlight
import Foundation
import GotooAI
import UniformTypeIdentifiers

/// 系统生态集成桥：
/// 1. 导出 Gotoo 活动工作区上下文供 MCP Agent 只读感知；
/// 2. 监听外部 MCP Agent 投递的待审计划目录并唤起 Ghost-Diff；
/// 3. 将工作区与高质量索引摘要同步至 macOS CoreSpotlight。
@MainActor
public final class SystemIntegrationService {

    public static let shared = SystemIntegrationService()

    private let plansWatcher = DirectoryWatcher()
    private var publishDebounceWork: DispatchWorkItem?
    public var onIncomingExternalPlan: ((AIActionPlan) -> Void)?

    private init() {}

    public func publishWorkspaceContext(
        activeDirectory: URL?,
        selection: [FileEntry],
        stash: [FileEntry],
        openDirectories: [URL]
    ) {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let snap = MCPServerBridge.WorkspaceContextSnapshot(
            updatedAt: Date(),
            activeDirectory: activeDirectory?.path ?? "",
            selectedPaths: selection.map { $0.url.path },
            stashPaths: stash.map { $0.url.path },
            openDirectories: openDirectories.map(\.path)
        )
        publishDebounceWork?.cancel()
        let work = DispatchWorkItem {
            DispatchQueue.global(qos: .utility).async {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted]
                enc.dateEncodingStrategy = .iso8601
                if let data = try? enc.encode(snap) {
                    try? FileManager.default.createDirectory(
                        at: MCPServerBridge.defaultSupportDirectory,
                        withIntermediateDirectories: true
                    )
                    try? data.write(to: MCPServerBridge.defaultContextURL, options: .atomic)
                }
            }
        }
        publishDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    public func startWatchingPendingMCPPlans() {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let dir = MCPServerBridge.defaultPendingPlansDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        plansWatcher.onChange = { [weak self] in
            self?.consumePendingPlans()
        }
        plansWatcher.watch(url: dir)
        consumePendingPlans()
    }

    public func consumePendingPlans() {
        let dir = MCPServerBridge.defaultPendingPlansDirectory
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var sawIncompleteRecentFile = false
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where file.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: file),
                let plan = try? decoder.decode(AIActionPlan.self, from: data)
            {
                try? fm.removeItem(at: file)
                onIncomingExternalPlan?(plan)
            } else {
                // 若文件在 2 秒内刚修改，可能外部进程仍在写入，延迟重试而不直接误删
                let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(mod) < 2.0 {
                    sawIncompleteRecentFile = true
                } else {
                    try? fm.removeItem(at: file)
                }
            }
        }
        if sawIncompleteRecentFile {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.consumePendingPlans()
            }
        }
    }

    public func indexWorkspacesInSpotlight(_ workspaces: [SavedWorkspace]) {
        guard ProcessInfo.processInfo.environment["GOTOO_SNAPSHOT"] == nil else { return }
        let items: [CSSearchableItem] = workspaces.map { ws in
            let attrs = CSSearchableItemAttributeSet(contentType: UTType.folder)
            attrs.title = "Gotoo 工作区 · \(ws.name)"
            attrs.contentDescription = "包含 \(ws.tabs.count) 个标签页的 Gotoo 多窗格工作区"
            attrs.keywords = ["Gotoo", "Workspace", ws.name]
            return CSSearchableItem(
                uniqueIdentifier: "gotoo-workspace-\(ws.id.uuidString)",
                domainIdentifier: "com.gotoo.workspaces",
                attributeSet: attrs
            )
        }
        CSSearchableIndex.default().indexSearchableItems(items) { _ in }
    }

    public enum MCPClientKind: String, CaseIterable, Sendable, Equatable {
        case claudeDesktop
        case claudeCode
        case cursor
        case windsurf
        case codex
        case geminiCLI
        case copilot

        public var displayName: String {
            switch self {
            case .claudeDesktop:
                return "Claude Desktop"
            case .claudeCode:
                return "Claude Code"
            case .cursor:
                return "Cursor"
            case .windsurf:
                return "Windsurf"
            case .codex:
                return "Codex"
            case .geminiCLI:
                return "Gemini CLI"
            case .copilot:
                return "GitHub Copilot"
            }
        }

        public var configRelativePath: String {
            switch self {
            case .claudeDesktop:
                return "Library/Application Support/Claude/claude_desktop_config.json"
            case .claudeCode:
                return ".claude.json"
            case .cursor:
                return ".cursor/mcp.json"
            case .windsurf:
                return ".codeium/windsurf/mcp_config.json"
            case .codex:
                return ".codex/config.toml"
            case .geminiCLI:
                return ".gemini/settings.json"
            case .copilot:
                return ".copilot/mcp-config.json"
            }
        }

        public func configFileURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
            homeDirectory.appendingPathComponent(configRelativePath, isDirectory: false).standardizedFileURL
        }
    }

    public struct MCPProbeResult: Sendable, Equatable {
        public let passed: Bool
        public let serverName: String?
        public let toolCount: Int
        public let executablePath: String
        public let isOutsideApplications: Bool
        public let detail: String

        public init(
            passed: Bool,
            serverName: String?,
            toolCount: Int,
            executablePath: String,
            isOutsideApplications: Bool,
            detail: String
        ) {
            self.passed = passed
            self.serverName = serverName
            self.toolCount = toolCount
            self.executablePath = executablePath
            self.isOutsideApplications = isOutsideApplications
            self.detail = detail
        }
    }

    public nonisolated static let expectedApplicationsPrefix = "/Applications/Gotoo.app/"

    public nonisolated static func mcpExecutablePath(bundleExecutablePath: String? = Bundle.main.executablePath) -> String {
        if let raw = bundleExecutablePath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL.path
        }
        return "/Applications/Gotoo.app/Contents/MacOS/Gotoo"
    }

    public nonisolated static func isExecutableInApplicationsApp(executablePath: String? = Bundle.main.executablePath) -> Bool {
        let resolved = mcpExecutablePath(bundleExecutablePath: executablePath)
        return resolved.hasPrefix(expectedApplicationsPrefix)
    }

    public nonisolated static func mcpConfigFileURL(
        for client: MCPClientKind,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        client.configFileURL(homeDirectory: homeDirectory)
    }

    /// 返回可在 Finder 中定位的目标（若配置文件已存在则返回该文件；否则返回最近存在的父目录，绝不创建或修改第三方配置文件）。
    public nonisolated static func revealTargetURLForMCPConfig(
        for client: MCPClientKind,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let fm = FileManager.default
        let configURL = client.configFileURL(homeDirectory: homeDirectory)
        if fm.fileExists(atPath: configURL.path) {
            return configURL
        }
        var cursor = configURL.deletingLastPathComponent()
        for _ in 0..<8 {
            if fm.fileExists(atPath: cursor.path) {
                return cursor
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return homeDirectory.standardizedFileURL
    }

    public nonisolated static func mcpConfigSnippetJSON(
        for client: MCPClientKind = .claudeDesktop,
        executablePath: String? = Bundle.main.executablePath
    ) -> String {
        let exePath = mcpExecutablePath(bundleExecutablePath: executablePath)
        var serverEntry: [String: Any] = [
            "command": exePath,
            "args": ["--mcp-stdio"],
        ]
        if client == .cursor {
            serverEntry["type"] = "stdio"
        }
        let obj: [String: Any] = [
            "mcpServers": [
                "gotoo": serverEntry
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
            let str = String(data: data, encoding: .utf8)
        {
            return str
        }
        return "{}"
    }

    public nonisolated static func mcpHelpSummaryText(executablePath: String? = Bundle.main.executablePath) -> String {
        let exePath = mcpExecutablePath(bundleExecutablePath: executablePath)
        let pathWarning =
            isExecutableInApplicationsApp(executablePath: exePath)
            ? ""
            : "\n\nNote: Gotoo is currently running outside /Applications/Gotoo.app. Move Gotoo.app to /Applications for a stable MCP binary path."
        return """
            Gotoo exposes a local-only Model Context Protocol (MCP) stdio server via:
            \(exePath) --mcp-stdio

            Available MCP Tools:
            • gotoo_search_semantic — Read-only search across your local semantic index (respecting .gotooignore and sensitive file exclusions).
            • gotoo_get_workspace_context — Read-only snapshot of active folder, selection, open tabs, and Stash Shelf.
            • gotoo_propose_file_plan — Stages proposed file operations inside configured Indexed Roots for human Ghost-Diff approval.

            Client Config File Locations (paste the copied JSON snippet manually; Gotoo never modifies third-party config files):
            • Claude Desktop: ~/Library/Application Support/Claude/claude_desktop_config.json
            • Cursor: ~/.cursor/mcp.json
            • Windsurf: ~/.codeium/windsurf/mcp_config.json\(pathWarning)
            """
    }

    /// 实时自检 `--mcp-stdio`：向当前可执行文件发送 `initialize` 与 `tools/list`，并在超时（默认 2 秒）时强制终止子进程。
    public nonisolated static func probeMCPStdioHandshake(
        executablePath: String? = Bundle.main.executablePath,
        timeout: TimeInterval = 2.0
    ) async -> MCPProbeResult {
        let exePath = mcpExecutablePath(bundleExecutablePath: executablePath)
        let outsideApps = !isExecutableInApplicationsApp(executablePath: exePath)
        let boundedTimeout = max(0.2, min(timeout, 5.0))

        guard FileManager.default.isExecutableFile(atPath: exePath) else {
            return MCPProbeResult(
                passed: false,
                serverName: nil,
                toolCount: 0,
                executablePath: exePath,
                isOutsideApplications: outsideApps,
                detail: "Binary not executable: \(exePath)"
            )
        }

        let initReq =
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":"#
            + #"{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"gotoo-probe","version":"1.0"}}}"#
        let toolsReq = #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#
        let payload = Data((initReq + "\n" + toolsReq + "\n").utf8)

        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: exePath),
            arguments: ["--mcp-stdio"],
            stdinData: payload,
            captureStdout: true,
            captureStderr: true,
            maxStdoutBytes: 65_536,
            timeoutSeconds: boundedTimeout,
            terminationGraceSeconds: 0.2
        )

        if result.timedOut {
            let secondsText = String(format: "%.1f", boundedTimeout)
            return MCPProbeResult(
                passed: false,
                serverName: nil,
                toolCount: 0,
                executablePath: exePath,
                isOutsideApplications: outsideApps,
                detail: "Timed out after \(secondsText)s"
            )
        }
        if let launchError = result.launchError {
            return MCPProbeResult(
                passed: false,
                serverName: nil,
                toolCount: 0,
                executablePath: exePath,
                isOutsideApplications: outsideApps,
                detail: launchError.localizedDescription
            )
        }

        return parseMCPProbeOutput(
            stdout: result.stdout,
            stderr: result.stderr,
            exitCode: result.terminationStatus,
            executablePath: exePath,
            isOutsideApplications: outsideApps
        )
    }

    internal nonisolated static func parseMCPProbeOutput(
        stdout: Data,
        stderr: Data,
        exitCode: Int32,
        executablePath: String,
        isOutsideApplications: Bool
    ) -> MCPProbeResult {
        let text = String(data: stdout, encoding: .utf8) ?? ""
        var serverName: String?
        var initOK = false
        var toolCount = 0
        var toolsOK = false

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                let data = trimmed.data(using: .utf8),
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let result = obj["result"] as? [String: Any]
            else {
                continue
            }
            let idVal = (obj["id"] as? Int) ?? (obj["id"] as? NSNumber)?.intValue
            if idVal == 1 {
                if let serverInfo = result["serverInfo"] as? [String: Any],
                    let name = serverInfo["name"] as? String
                {
                    serverName = name
                    initOK = true
                } else if result["protocolVersion"] is String {
                    initOK = true
                }
            } else if idVal == 2, let tools = result["tools"] as? [[String: Any]] {
                toolCount = tools.count
                toolsOK = toolCount > 0
            }
        }

        if initOK && toolsOK {
            return MCPProbeResult(
                passed: true,
                serverName: serverName ?? "gotoo-mcp",
                toolCount: toolCount,
                executablePath: executablePath,
                isOutsideApplications: isOutsideApplications,
                detail: "\(serverName ?? "gotoo-mcp") · \(toolCount) tools"
            )
        }

        let errSnippet = (String(data: stderr, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(120)
        let detail: String
        if !errSnippet.isEmpty {
            detail = "Exit \(exitCode): \(errSnippet)"
        } else {
            detail = "Handshake failed (exit \(exitCode), init=\(initOK), tools=\(toolCount))"
        }
        return MCPProbeResult(
            passed: false,
            serverName: serverName,
            toolCount: toolCount,
            executablePath: executablePath,
            isOutsideApplications: isOutsideApplications,
            detail: detail
        )
    }
}
