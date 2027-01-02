import Darwin
import Foundation
import GotooAI
import os

/// Supported AI coding agent ecosystems discovered in a workspace folder.
public enum AIAgentKind: String, CaseIterable, Codable, Hashable, Sendable {
    case claudeCode
    case codex
    case cursor
    case geminiCLI
    case copilot
    case openCode
    case antigravity

    public var displayName: String {
        switch self {
        case .claudeCode:
            return "Claude Code"
        case .codex:
            return "Codex"
        case .cursor:
            return "Cursor"
        case .geminiCLI:
            return "Gemini CLI"
        case .copilot:
            return "GitHub Copilot"
        case .openCode:
            return "OpenCode"
        case .antigravity:
            return "Antigravity"
        }
    }
}

/// Detected per-project AI agent configuration file or directory.
public struct AgentConfigItem: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let agent: AIAgentKind
    public let kind: String
    public let relativePath: String
    public let absolutePath: String
    public let isDirectory: Bool
    public let sizeBytes: Int64?
    public let modifiedAt: String?

    public init(
        id: String,
        agent: AIAgentKind,
        kind: String,
        relativePath: String,
        absolutePath: String,
        isDirectory: Bool,
        sizeBytes: Int64? = nil,
        modifiedAt: String? = nil
    ) {
        self.id = id
        self.agent = agent
        self.kind = kind
        self.relativePath = relativePath
        self.absolutePath = absolutePath
        self.isDirectory = isDirectory
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "id": id,
            "agent": agent.rawValue,
            "agentDisplayName": agent.displayName,
            "kind": kind,
            "relativePath": relativePath,
            "absolutePath": absolutePath,
            "isDirectory": isDirectory,
            "sizeBytes": sizeBytes ?? NSNull(),
            "modifiedAt": modifiedAt ?? NSNull(),
        ]
    }
}

/// Executable verification status for a discovered MCP server card.
public enum MCPExecutableStatus: String, Codable, Equatable, Hashable, Sendable {
    case ok
    case missing
    case unverified
}

/// Normalized MCP server card discovered from workspace or global client configs.
public struct MCPServerCard: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let clientId: String
    public let clientDisplayName: String
    public let scope: String
    public let transport: String
    public let command: String?
    public let args: [String]
    public let url: String?
    public let configPath: String
    public let envKeys: [String]
    public let executableStatus: MCPExecutableStatus
    public let resolvedExecutablePath: String?

    public init(
        id: String,
        name: String,
        clientId: String,
        clientDisplayName: String,
        scope: String,
        transport: String,
        command: String? = nil,
        args: [String] = [],
        url: String? = nil,
        configPath: String,
        envKeys: [String] = [],
        executableStatus: MCPExecutableStatus = .unverified,
        resolvedExecutablePath: String? = nil
    ) {
        self.id = id
        self.name = name
        self.clientId = clientId
        self.clientDisplayName = clientDisplayName
        self.scope = scope
        self.transport = transport
        self.command = command
        self.args = args
        self.url = url
        self.configPath = configPath
        self.envKeys = envKeys
        self.executableStatus = executableStatus
        self.resolvedExecutablePath = resolvedExecutablePath
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "id": id,
            "name": name,
            "clientId": clientId,
            "clientDisplayName": clientDisplayName,
            "scope": scope,
            "transport": transport,
            "command": command ?? NSNull(),
            "args": args,
            "url": url ?? NSNull(),
            "configPath": configPath,
            "envKeys": envKeys,
            "executableStatus": executableStatus.rawValue,
            "resolvedExecutablePath": resolvedExecutablePath ?? NSNull(),
        ]
    }
}

/// Active TCP localhost listener detected on the machine.
public struct LocalhostServerItem: Codable, Equatable, Hashable, Sendable {
    public let pid: Int32
    public let processName: String
    public let port: Int
    public let host: String
    public let url: String
    public let user: String?
    public let uid: UInt32?
    public let canStop: Bool
    public let workingDirectory: String?
    public let projectName: String?
    public let commandSummary: String?
    public let uptimeSeconds: Int?

    public init(
        pid: Int32,
        processName: String,
        port: Int,
        host: String,
        url: String,
        user: String? = nil,
        uid: UInt32? = nil,
        canStop: Bool,
        workingDirectory: String? = nil,
        projectName: String? = nil,
        commandSummary: String? = nil,
        uptimeSeconds: Int? = nil
    ) {
        self.pid = pid
        self.processName = processName
        self.port = port
        self.host = host
        self.url = url
        self.user = user
        self.uid = uid
        self.canStop = canStop
        self.workingDirectory = workingDirectory
        self.projectName = projectName
        self.commandSummary = commandSummary
        self.uptimeSeconds = uptimeSeconds
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "pid": Int(pid),
            "processName": processName,
            "port": port,
            "host": host,
            "url": url,
            "user": user ?? NSNull(),
            "canStop": canStop,
            "workingDirectory": workingDirectory ?? NSNull(),
            "projectName": projectName ?? NSNull(),
            "commandSummary": commandSummary ?? NSNull(),
            "uptimeSeconds": uptimeSeconds ?? NSNull(),
        ]
    }
}

/// Result of attempting to stop a user-owned localhost listener.
public struct LocalhostStopResult: Codable, Equatable, Sendable {
    public let stopped: Bool
    public let pid: Int32
    public let message: String

    public init(stopped: Bool, pid: Int32, message: String) {
        self.stopped = stopped
        self.pid = pid
        self.message = message
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "stopped": stopped,
            "pid": Int(pid),
            "message": message,
        ]
    }
}

/// Aggregated AI agent config, MCP discovery, usage, and launcher report for a workspace.
public struct AgentWorkspaceInspectionReport: Codable, Equatable, Sendable {
    public let scannedAt: String
    public let workspacePath: String?
    public let workspaceName: String?
    public let configs: [AgentConfigItem]
    public let mcpServers: [MCPServerCard]
    public let usage: AgentUsageReport?
    public let launchableAgents: [AgentLaunchOption]
    public let shareTargets: [MCPShareTargetOption]

    public init(
        scannedAt: String,
        workspacePath: String?,
        workspaceName: String?,
        configs: [AgentConfigItem],
        mcpServers: [MCPServerCard],
        usage: AgentUsageReport? = nil,
        launchableAgents: [AgentLaunchOption] = [],
        shareTargets: [MCPShareTargetOption] = []
    ) {
        self.scannedAt = scannedAt
        self.workspacePath = workspacePath
        self.workspaceName = workspaceName
        self.configs = configs
        self.mcpServers = mcpServers
        self.usage = usage
        self.launchableAgents = launchableAgents
        self.shareTargets = shareTargets
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "scannedAt": scannedAt,
            "workspacePath": workspacePath ?? NSNull(),
            "workspaceName": workspaceName ?? NSNull(),
            "configs": configs.map { $0.toBridgeDictionary() },
            "mcpServers": mcpServers.map { $0.toBridgeDictionary() },
            "usage": usage?.toBridgeDictionary() ?? NSNull(),
            "launchableAgents": launchableAgents.map { $0.toBridgeDictionary() },
            "shareTargets": shareTargets.map { $0.toBridgeDictionary() },
        ]
    }
}

/// Result of copying discovered AI agent configs to a user-selected target folder.
public struct AgentSetupCopyResult: Codable, Equatable, Sendable {
    public let copiedPaths: [String]
    public let skippedPaths: [String]
    public let destinationDirectory: String

    public init(copiedPaths: [String], skippedPaths: [String], destinationDirectory: String) {
        self.copiedPaths = copiedPaths
        self.skippedPaths = skippedPaths
        self.destinationDirectory = destinationDirectory
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "copiedPaths": copiedPaths,
            "skippedPaths": skippedPaths,
            "destinationDirectory": destinationDirectory,
        ]
    }
}

/// Result of reading a workspace AI agent configuration text file.
public struct AgentConfigReadResult: Codable, Equatable, Sendable {
    public let relativePath: String
    public let absolutePath: String
    public let content: String
    public let sizeBytes: Int
    public let modifiedAt: String?

    public init(
        relativePath: String,
        absolutePath: String,
        content: String,
        sizeBytes: Int,
        modifiedAt: String? = nil
    ) {
        self.relativePath = relativePath
        self.absolutePath = absolutePath
        self.content = content
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "relativePath": relativePath,
            "absolutePath": absolutePath,
            "content": content,
            "sizeBytes": sizeBytes,
            "modifiedAt": modifiedAt ?? NSNull(),
        ]
    }
}

/// Result of atomically writing a workspace AI agent configuration text file.
public struct AgentConfigWriteResult: Codable, Equatable, Sendable {
    public let writeId: String
    public let relativePath: String
    public let absolutePath: String
    public let sizeBytes: Int
    public let modifiedAt: String?
    public let canUndo: Bool

    public init(
        writeId: String,
        relativePath: String,
        absolutePath: String,
        sizeBytes: Int,
        modifiedAt: String? = nil,
        canUndo: Bool = true
    ) {
        self.writeId = writeId
        self.relativePath = relativePath
        self.absolutePath = absolutePath
        self.sizeBytes = sizeBytes
        self.modifiedAt = modifiedAt
        self.canUndo = canUndo
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "writeId": writeId,
            "relativePath": relativePath,
            "absolutePath": absolutePath,
            "sizeBytes": sizeBytes,
            "modifiedAt": modifiedAt ?? NSNull(),
            "canUndo": canUndo,
        ]
    }
}

/// Result of restoring a workspace AI agent configuration file to its pre-write bytes.
public struct AgentConfigUndoResult: Codable, Equatable, Sendable {
    public let undone: Bool
    public let writeId: String
    public let relativePath: String
    public let absolutePath: String
    public let content: String
    public let sizeBytes: Int

    public init(
        undone: Bool,
        writeId: String,
        relativePath: String,
        absolutePath: String,
        content: String,
        sizeBytes: Int
    ) {
        self.undone = undone
        self.writeId = writeId
        self.relativePath = relativePath
        self.absolutePath = absolutePath
        self.content = content
        self.sizeBytes = sizeBytes
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "undone": undone,
            "writeId": writeId,
            "relativePath": relativePath,
            "absolutePath": absolutePath,
            "content": content,
            "sizeBytes": sizeBytes,
        ]
    }
}

private struct AgentConfigWriteSnapshot: Sendable {
    let writeId: String
    let relativePath: String
    let targetFilePath: String
    let allowedRootPath: String
    let previousData: Data
}

private final class AgentConfigSnapshotStore: Sendable {
    private let snapshots = OSAllocatedUnfairLock(initialState: [String: AgentConfigWriteSnapshot]())
    private let maxSnapshots = 32

    func save(_ snapshot: AgentConfigWriteSnapshot) {
        snapshots.withLock { snapshots in
            if snapshots.count >= maxSnapshots, let firstKey = snapshots.keys.first {
                snapshots.removeValue(forKey: firstKey)
            }
            snapshots[snapshot.writeId] = snapshot
        }
    }

    func take(writeId: String) -> AgentConfigWriteSnapshot? {
        snapshots.withLock { $0.removeValue(forKey: writeId) }
    }

    func clear() {
        snapshots.withLock { $0.removeAll() }
    }
}

/// Inspects active workspace AI agent setups, MCP server definitions, and localhost listeners.
public enum AIAgentWorkspaceInspectorService {
    public nonisolated static let defaultCommandTimeoutSeconds: TimeInterval = 5.0
    public nonisolated static let maxConfigFileBytes = 512 * 1024
    private nonisolated static let configWriteSnapshots = AgentConfigSnapshotStore()

    private struct ConfigCandidate: Sendable {
        let agent: AIAgentKind
        let relativePath: String
        let kind: String
    }

    private nonisolated static let workspaceConfigCandidates: [ConfigCandidate] = [
        ConfigCandidate(agent: .claudeCode, relativePath: "CLAUDE.md", kind: "instructions"),
        ConfigCandidate(agent: .claudeCode, relativePath: ".claude/settings.json", kind: "settings"),
        ConfigCandidate(agent: .claudeCode, relativePath: ".claude/settings.local.json", kind: "settings"),
        ConfigCandidate(agent: .claudeCode, relativePath: ".claude/commands", kind: "commands"),
        ConfigCandidate(agent: .claudeCode, relativePath: ".mcp.json", kind: "mcp"),
        ConfigCandidate(agent: .codex, relativePath: "AGENTS.md", kind: "instructions"),
        ConfigCandidate(agent: .codex, relativePath: ".codex/config.toml", kind: "settings"),
        ConfigCandidate(agent: .cursor, relativePath: ".cursorrules", kind: "rules"),
        ConfigCandidate(agent: .cursor, relativePath: ".cursor/rules", kind: "rules"),
        ConfigCandidate(agent: .cursor, relativePath: ".cursor/mcp.json", kind: "mcp"),
        ConfigCandidate(agent: .geminiCLI, relativePath: "GEMINI.md", kind: "instructions"),
        ConfigCandidate(agent: .geminiCLI, relativePath: ".gemini/settings.json", kind: "settings"),
        ConfigCandidate(agent: .copilot, relativePath: ".github/copilot-instructions.md", kind: "instructions"),
        ConfigCandidate(agent: .copilot, relativePath: ".github/instructions", kind: "instructions"),
        ConfigCandidate(agent: .copilot, relativePath: ".vscode/mcp.json", kind: "mcp"),
        ConfigCandidate(agent: .openCode, relativePath: "opencode.json", kind: "settings"),
        ConfigCandidate(agent: .openCode, relativePath: ".opencode/opencode.json", kind: "settings"),
        ConfigCandidate(agent: .openCode, relativePath: ".opencode/agents", kind: "commands"),
        ConfigCandidate(agent: .openCode, relativePath: ".opencode/commands", kind: "commands"),
        ConfigCandidate(agent: .antigravity, relativePath: ".antigravity/mcp.json", kind: "mcp"),
        ConfigCandidate(agent: .antigravity, relativePath: ".antigravity/rules", kind: "rules"),
        ConfigCandidate(agent: .antigravity, relativePath: ".antigravity/rules.md", kind: "rules"),
        ConfigCandidate(agent: .antigravity, relativePath: ".agent/rules", kind: "rules"),
    ]

    private nonisolated static let protectedProcessNames: Set<String> = [
        "launchd",
        "controlcenter",
        "rapportd",
        "airplayxpchelper",
        "mdnsresponder",
        "sharingd",
        "windowserver",
        "loginwindow",
        "systemd",
        "gotoo",
        "sshd",
        "cupsd",
    ]

    // MARK: - Workspace & MCP Discovery

    /// Inspects per-project AI agent configs in `workspaceDirectory` and MCP servers across workspace & global clients.
    public nonisolated static func inspectWorkspace(
        workspaceDirectory: URL?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        includeGlobalMCP: Bool = true,
        includeUsage: Bool = false,
        cliSearchDirectories: [URL]? = nil
    ) -> AgentWorkspaceInspectionReport {
        let fm = FileManager()
        let canonicalWorkspace: URL?
        if let workspaceDirectory, workspaceDirectory.isFileURL {
            canonicalWorkspace = PrivacyGuard.canonicalFileURL(workspaceDirectory)
        } else {
            canonicalWorkspace = nil
        }

        let configs = canonicalWorkspace.map { discoverWorkspaceConfigs(in: $0, fileManager: fm) } ?? []
        var mcpServers: [MCPServerCard] = []

        if let canonicalWorkspace {
            mcpServers.append(contentsOf: discoverWorkspaceMCPServers(in: canonicalWorkspace, fileManager: fm))
        }
        if includeGlobalMCP {
            mcpServers.append(contentsOf: discoverGlobalMCPServers(homeDirectory: homeDirectory, fileManager: fm))
        }

        let resolvedSearchDirs = cliSearchDirectories ?? mcpExecutableSearchDirectories(homeDirectory: homeDirectory)
        mcpServers = mcpServers.map { card in
            let resolution = resolveMCPExecutable(
                transport: card.transport,
                command: card.command,
                homeDirectory: homeDirectory,
                cliSearchDirectories: resolvedSearchDirs,
                fileManager: fm
            )
            return MCPServerCard(
                id: card.id,
                name: card.name,
                clientId: card.clientId,
                clientDisplayName: card.clientDisplayName,
                scope: card.scope,
                transport: card.transport,
                command: card.command,
                args: card.args,
                url: card.url,
                configPath: card.configPath,
                envKeys: card.envKeys,
                executableStatus: resolution.status,
                resolvedExecutablePath: resolution.resolvedPath
            )
        }

        mcpServers.sort { lhs, rhs in
            if lhs.scope != rhs.scope {
                return lhs.scope == "workspace"
            }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.clientDisplayName < rhs.clientDisplayName
        }

        let usage = includeUsage ? inspectLocalUsage(homeDirectory: homeDirectory, fileManager: fm) : nil
        let launchableAgents = detectLaunchableAgents(
            homeDirectory: homeDirectory,
            cliSearchDirectories: cliSearchDirectories,
            fileManager: fm
        )
        let shareTargets = availableMCPShareTargets(homeDirectory: homeDirectory)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return AgentWorkspaceInspectionReport(
            scannedAt: formatter.string(from: Date()),
            workspacePath: canonicalWorkspace?.path,
            workspaceName: canonicalWorkspace?.lastPathComponent,
            configs: configs,
            mcpServers: mcpServers,
            usage: usage,
            launchableAgents: launchableAgents,
            shareTargets: shareTargets
        )
    }

    /// Resolves whether a stdio MCP server's configured executable exists on disk or in CLI search directories.
    public nonisolated static func resolveMCPExecutable(
        transport: String,
        command: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = FileManager()
    ) -> (status: MCPExecutableStatus, resolvedPath: String?) {
        guard transport.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "stdio" else {
            return (.unverified, nil)
        }
        guard let rawCommand = command?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCommand.isEmpty else {
            return (.missing, nil)
        }

        if rawCommand.contains("/") || rawCommand.hasPrefix("~") {
            let expanded = (rawCommand as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: expanded, isDirectory: &isDir),
                !isDir.boolValue,
                fileManager.isExecutableFile(atPath: expanded)
            else {
                return (.missing, nil)
            }
            let candidateURL = URL(fileURLWithPath: expanded, isDirectory: false)
            if let canonical = PrivacyGuard.canonicalFileURL(candidateURL), !PrivacyGuard.isSensitive(url: canonical) {
                return (.ok, canonical.path)
            }
            return (.ok, expanded)
        }

        let searchDirs = cliSearchDirectories ?? mcpExecutableSearchDirectories(homeDirectory: homeDirectory)
        for dir in searchDirs {
            let candidate = dir.appendingPathComponent(rawCommand, isDirectory: false)
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDir),
                !isDir.boolValue,
                fileManager.isExecutableFile(atPath: candidate.path)
            {
                if let canonical = PrivacyGuard.canonicalFileURL(candidate), !PrivacyGuard.isSensitive(url: canonical) {
                    return (.ok, canonical.path)
                }
                return (.ok, candidate.path)
            }
        }
        return (.missing, nil)
    }

    private nonisolated static func mcpExecutableSearchDirectories(homeDirectory: URL) -> [URL] {
        var dirs = defaultCLISearchDirectories(homeDirectory: homeDirectory)
        var seen = Set(dirs.map(\.path))
        for systemBin in ["/usr/bin", "/bin"] where seen.insert(systemBin).inserted {
            dirs.append(URL(fileURLWithPath: systemBin, isDirectory: true))
        }
        return dirs
    }

    public nonisolated static func discoverWorkspaceConfigs(
        in workspaceDirectory: URL,
        fileManager: FileManager = FileManager()
    ) -> [AgentConfigItem] {
        guard let canonicalRoot = PrivacyGuard.canonicalFileURL(workspaceDirectory) else {
            return []
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var items: [AgentConfigItem] = []

        for candidate in workspaceConfigCandidates {
            let targetURL = canonicalRoot.appendingPathComponent(candidate.relativePath)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: targetURL.path, isDirectory: &isDir) else {
                continue
            }
            guard let canonicalTarget = PrivacyGuard.canonicalFileURL(targetURL),
                PluginManifest.isCanonicalPath(canonicalTarget, containedWithinCanonicalRoot: canonicalRoot),
                !PrivacyGuard.isSensitive(url: targetURL),
                !PrivacyGuard.isSensitive(url: canonicalTarget)
            else {
                continue
            }
            let attrs = try? fileManager.attributesOfItem(atPath: canonicalTarget.path)
            let sizeBytes: Int64? = isDir.boolValue ? nil : (attrs?[.size] as? NSNumber)?.int64Value
            let modifiedAt = (attrs?[.modificationDate] as? Date).map { formatter.string(from: $0) }
            items.append(
                AgentConfigItem(
                    id: "\(candidate.agent.rawValue):\(candidate.relativePath)",
                    agent: candidate.agent,
                    kind: candidate.kind,
                    relativePath: candidate.relativePath,
                    absolutePath: canonicalTarget.path,
                    isDirectory: isDir.boolValue,
                    sizeBytes: sizeBytes,
                    modifiedAt: modifiedAt
                )
            )
        }
        return items
    }

    private nonisolated static func discoverWorkspaceMCPServers(
        in canonicalWorkspace: URL,
        fileManager: FileManager
    ) -> [MCPServerCard] {
        let workspaceSources: [(relativePath: String, clientId: String, clientDisplayName: String, isTOML: Bool)] = [
            (".mcp.json", "claudeCode", "Claude Code", false),
            (".cursor/mcp.json", "cursor", "Cursor", false),
            (".vscode/mcp.json", "copilot", "GitHub Copilot", false),
            (".gemini/settings.json", "geminiCLI", "Gemini CLI", false),
            (".codex/config.toml", "codex", "Codex", true),
            ("opencode.json", "opencode", "OpenCode", false),
            (".opencode/opencode.json", "opencode", "OpenCode", false),
            (".antigravity/mcp.json", "antigravity", "Antigravity", false),
        ]

        var cards: [MCPServerCard] = []
        for source in workspaceSources {
            let fileURL = canonicalWorkspace.appendingPathComponent(source.relativePath, isDirectory: false)
            guard fileManager.fileExists(atPath: fileURL.path),
                let canonicalFile = PrivacyGuard.canonicalFileURL(fileURL),
                PluginManifest.isCanonicalPath(canonicalFile, containedWithinCanonicalRoot: canonicalWorkspace),
                !PrivacyGuard.isSensitive(url: canonicalFile),
                let data = try? Data(contentsOf: canonicalFile),
                data.count <= 2 * 1024 * 1024
            else {
                continue
            }
            if source.isTOML {
                let text = String(data: data, encoding: .utf8) ?? ""
                cards.append(
                    contentsOf: parseMCPServersTOML(
                        text,
                        clientId: source.clientId,
                        clientDisplayName: source.clientDisplayName,
                        scope: "workspace",
                        configPath: canonicalFile.path
                    )
                )
            } else {
                cards.append(
                    contentsOf: parseMCPServersJSON(
                        data,
                        clientId: source.clientId,
                        clientDisplayName: source.clientDisplayName,
                        scope: "workspace",
                        configPath: canonicalFile.path
                    )
                )
            }
        }
        return cards
    }

    private nonisolated static func discoverGlobalMCPServers(
        homeDirectory: URL,
        fileManager: FileManager
    ) -> [MCPServerCard] {
        var cards: [MCPServerCard] = []
        for client in SystemIntegrationService.MCPClientKind.allCases {
            let fileURL = client.configFileURL(homeDirectory: homeDirectory)
            guard fileManager.fileExists(atPath: fileURL.path),
                let canonicalFile = PrivacyGuard.canonicalFileURL(fileURL),
                !PrivacyGuard.isSensitive(url: canonicalFile),
                let data = try? Data(contentsOf: canonicalFile),
                data.count <= 2 * 1024 * 1024
            else {
                continue
            }
            if fileURL.pathExtension.lowercased() == "toml" {
                let text = String(data: data, encoding: .utf8) ?? ""
                cards.append(
                    contentsOf: parseMCPServersTOML(
                        text,
                        clientId: client.rawValue,
                        clientDisplayName: client.displayName,
                        scope: "global",
                        configPath: canonicalFile.path
                    )
                )
            } else {
                cards.append(
                    contentsOf: parseMCPServersJSON(
                        data,
                        clientId: client.rawValue,
                        clientDisplayName: client.displayName,
                        scope: "global",
                        configPath: canonicalFile.path
                    )
                )
            }
        }
        return cards
    }

    /// Parses MCP server entries from JSON (`mcpServers` or VS Code `servers`), exposing only env key names.
    public nonisolated static func parseMCPServersJSON(
        _ data: Data,
        clientId: String,
        clientDisplayName: String,
        scope: String,
        configPath: String
    ) -> [MCPServerCard] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let serversDict =
            (root["mcpServers"] as? [String: Any])
            ?? (root["servers"] as? [String: Any])
            ?? (root["mcp"] as? [String: Any])
            ?? [:]

        var cards: [MCPServerCard] = []
        for name in serversDict.keys.sorted() {
            guard let entry = serversDict[name] as? [String: Any] else { continue }
            var command = (entry["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var args = (entry["args"] as? [String]) ?? []
            if command == nil, let cmdArray = entry["command"] as? [String], let first = cmdArray.first {
                command = first.trimmingCharacters(in: .whitespacesAndNewlines)
                args = Array(cmdArray.dropFirst())
            }
            let url = ((entry["url"] as? String) ?? (entry["serverUrl"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let explicitType = (entry["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let transport: String
            if let explicitType, !explicitType.isEmpty {
                transport = explicitType == "local" ? "stdio" : (explicitType == "remote" ? "http" : explicitType)
            } else if let url, !url.isEmpty {
                transport = url.contains("sse") ? "sse" : "http"
            } else {
                transport = "stdio"
            }
            let envDict = (entry["env"] as? [String: Any]) ?? (entry["environment"] as? [String: Any])
            let envKeys = envDict?.keys.sorted() ?? []
            cards.append(
                MCPServerCard(
                    id: "\(scope):\(clientId):\(name)",
                    name: name,
                    clientId: clientId,
                    clientDisplayName: clientDisplayName,
                    scope: scope,
                    transport: transport,
                    command: command?.isEmpty == true ? nil : command,
                    args: args,
                    url: url?.isEmpty == true ? nil : url,
                    configPath: configPath,
                    envKeys: envKeys
                )
            )
        }
        return cards
    }

    /// Parses `[mcp_servers.<name>]` sections from Codex TOML configuration files.
    public nonisolated static func parseMCPServersTOML(
        _ text: String,
        clientId: String,
        clientDisplayName: String,
        scope: String,
        configPath: String
    ) -> [MCPServerCard] {
        struct DraftServer {
            var command: String?
            var args: [String] = []
            var url: String?
            var envKeys: [String] = []
        }

        var drafts: [String: DraftServer] = [:]
        var activeName: String?
        var inEnvSubtable = false

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = stripTOMLComment(String(rawLine)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("[") && line.hasSuffix("]") {
                let header = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if header.hasPrefix("mcp_servers.") {
                    let remainder = String(header.dropFirst("mcp_servers.".count))
                    let parts = remainder.split(separator: ".").map { trimTOMLQuotes(String($0)) }
                    if let first = parts.first, !first.isEmpty {
                        activeName = first
                        inEnvSubtable = parts.count >= 2 && parts[1] == "env"
                        if drafts[first] == nil {
                            drafts[first] = DraftServer()
                        }
                    } else {
                        activeName = nil
                        inEnvSubtable = false
                    }
                } else {
                    activeName = nil
                    inEnvSubtable = false
                }
                continue
            }

            guard let name = activeName, let eqIndex = line.firstIndex(of: "=") else {
                continue
            }
            let key = trimTOMLQuotes(String(line[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines))
            let rawValue = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }

            if inEnvSubtable {
                drafts[name]?.envKeys.append(key)
                continue
            }
            switch key {
            case "command":
                drafts[name]?.command = trimTOMLQuotes(rawValue)
            case "url":
                drafts[name]?.url = trimTOMLQuotes(rawValue)
            case "args":
                drafts[name]?.args = parseTOMLStringArray(rawValue)
            default:
                break
            }
        }

        return drafts.keys.sorted().compactMap { name -> MCPServerCard? in
            guard let draft = drafts[name] else { return nil }
            let transport = (draft.url?.isEmpty == false) ? "http" : "stdio"
            return MCPServerCard(
                id: "\(scope):\(clientId):\(name)",
                name: name,
                clientId: clientId,
                clientDisplayName: clientDisplayName,
                scope: scope,
                transport: transport,
                command: draft.command,
                args: draft.args,
                url: draft.url,
                configPath: configPath,
                envKeys: draft.envKeys.sorted()
            )
        }
    }

    // MARK: - Localhost Server Monitoring & Safe Stop

    /// Lists active TCP localhost listeners using `/usr/sbin/lsof` and enriches PIDs with batched `/bin/ps` and `lsof` cwd metadata.
    public nonisolated static func listLocalhostServers(
        timeoutSeconds: TimeInterval = defaultCommandTimeoutSeconds,
        currentUID: uid_t = getuid()
    ) async -> [LocalhostServerItem] {
        let lsofURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        guard FileManager.default.isExecutableFile(atPath: lsofURL.path) else {
            return []
        }
        let clampedTimeout = max(1.0, min(timeoutSeconds, 15.0))
        let result = await AsyncProcessRunner.run(
            executableURL: lsofURL,
            arguments: ["-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pcnLu"],
            useNullStdin: true,
            maxStdoutBytes: 2 * 1024 * 1024,
            timeoutSeconds: clampedTimeout
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled else {
            return []
        }
        let output = String(data: result.stdout, encoding: .utf8) ?? ""
        let baseItems = parseLsofListeners(output, currentUID: currentUID)
        guard !baseItems.isEmpty else {
            return []
        }

        let uniquePIDs = Array(Set(baseItems.map(\.pid))).sorted()
        let pidList = uniquePIDs.map(String.init).joined(separator: ",")
        let enrichTimeout = min(clampedTimeout, 4.0)

        async let psOutput: String? = {
            let psURL = URL(fileURLWithPath: "/bin/ps")
            guard FileManager.default.isExecutableFile(atPath: psURL.path) else { return nil }
            let res = await AsyncProcessRunner.run(
                executableURL: psURL,
                arguments: ["-p", pidList, "-o", "pid=,etime=,args="],
                useNullStdin: true,
                maxStdoutBytes: 1 * 1024 * 1024,
                timeoutSeconds: enrichTimeout
            )
            guard res.launchError == nil, !res.timedOut, !res.cancelled else { return nil }
            return String(data: res.stdout, encoding: .utf8)
        }()

        async let cwdOutput: String? = {
            let res = await AsyncProcessRunner.run(
                executableURL: lsofURL,
                arguments: ["-a", "-d", "cwd", "-p", pidList, "-F", "pn"],
                useNullStdin: true,
                maxStdoutBytes: 1 * 1024 * 1024,
                timeoutSeconds: enrichTimeout
            )
            guard res.launchError == nil, !res.timedOut, !res.cancelled else { return nil }
            return String(data: res.stdout, encoding: .utf8)
        }()

        return enrichLocalhostServers(
            baseItems,
            psOutput: await psOutput,
            lsofCwdOutput: await cwdOutput
        )
    }

    /// Parses BSD `ps` elapsed time (`[[dd-]hh:]mm:ss`) into total seconds.
    public nonisolated static func parsePsElapsedTimeSeconds(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let days: Int
        let clockPart: String
        if let dashIdx = trimmed.firstIndex(of: "-") {
            guard let parsedDays = Int(trimmed[..<dashIdx]), parsedDays >= 0 else {
                return nil
            }
            days = parsedDays
            clockPart = String(trimmed[trimmed.index(after: dashIdx)...])
        } else {
            days = 0
            clockPart = trimmed
        }

        let parts = clockPart.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2:
            guard parts[0] >= 0, parts[1] >= 0 else { return nil }
            return days * 86_400 + parts[0] * 60 + parts[1]
        case 3:
            guard parts[0] >= 0, parts[1] >= 0, parts[2] >= 0 else { return nil }
            return days * 86_400 + parts[0] * 3_600 + parts[1] * 60 + parts[2]
        default:
            return nil
        }
    }

    /// Parses batched `ps -p <pids> -o pid=,etime=,args=` output into per-PID uptime and command summary.
    public nonisolated static func parsePsProcessMetadata(
        _ output: String
    ) -> [Int32: (uptimeSeconds: Int?, commandSummary: String?)] {
        var result: [Int32: (uptimeSeconds: Int?, commandSummary: String?)] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            let tokens = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard tokens.count >= 2, let pid = Int32(tokens[0]) else { continue }
            let uptime = parsePsElapsedTimeSeconds(String(tokens[1]))
            let rawArgs = tokens.count >= 3 ? String(tokens[2]) : ""
            let summary = formatCommandSummary(rawArgs)
            result[pid] = (uptimeSeconds: uptime, commandSummary: summary)
        }
        return result
    }

    /// Parses batched `lsof -a -d cwd -p <pids> -F pn` output into per-PID working directory paths.
    public nonisolated static func parseLsofWorkingDirectories(_ output: String) -> [Int32: String] {
        var result: [Int32: String] = [:]
        var currentPID: Int32?
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let prefix = line.first else { continue }
            let value = String(line.dropFirst())
            switch prefix {
            case "p":
                currentPID = Int32(value)
            case "n":
                guard let pid = currentPID, !value.isEmpty, value.hasPrefix("/") else { continue }
                result[pid] = value
            default:
                continue
            }
        }
        return result
    }

    /// Enriches parsed `LocalhostServerItem`s with batched `ps` and `lsof` cwd metadata, respecting `PrivacyGuard`.
    public nonisolated static func enrichLocalhostServers(
        _ items: [LocalhostServerItem],
        psOutput: String?,
        lsofCwdOutput: String?
    ) -> [LocalhostServerItem] {
        let psMeta = psOutput.map { parsePsProcessMetadata($0) } ?? [:]
        let cwdMap = lsofCwdOutput.map { parseLsofWorkingDirectories($0) } ?? [:]

        return items.map { item in
            let meta = psMeta[item.pid]
            var workingDir: String?
            var projectName: String?
            if let rawCwd = cwdMap[item.pid] {
                let cwdURL = URL(fileURLWithPath: rawCwd, isDirectory: true)
                let canonicalCwd = PrivacyGuard.canonicalFileURL(cwdURL) ?? cwdURL
                if !PrivacyGuard.isSensitive(url: cwdURL), !PrivacyGuard.isSensitive(url: canonicalCwd) {
                    workingDir = canonicalCwd.path
                    let lastComponent = canonicalCwd.lastPathComponent
                    if !lastComponent.isEmpty, lastComponent != "/" {
                        projectName = lastComponent
                    }
                }
            }

            return LocalhostServerItem(
                pid: item.pid,
                processName: item.processName,
                port: item.port,
                host: item.host,
                url: item.url,
                user: item.user,
                uid: item.uid,
                canStop: item.canStop,
                workingDirectory: workingDir,
                projectName: projectName,
                commandSummary: meta?.commandSummary,
                uptimeSeconds: meta?.uptimeSeconds
            )
        }
    }

    /// Validates a localhost browser launch URL against active loopback listeners (`http://localhost:<port>` or `http://127.0.0.1:<port>`).
    public nonisolated static func validatedLocalhostBrowserURL(
        from rawURL: String,
        activeServers: [LocalhostServerItem]
    ) -> Result<URL, PluginBridgeError> {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            scheme == "http",
            let host = components.host?.lowercased(),
            host == "localhost" || host == "127.0.0.1",
            components.user == nil,
            components.password == nil,
            let port = components.port,
            port > 0,
            port <= 65_535
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidLocalhostUrl",
                        defaultValue: "Only active http://localhost:<port> or http://127.0.0.1:<port> URLs can be opened"
                    )
                )
            )
        }

        let isActiveListener = activeServers.contains(where: { $0.port == port })
        guard isActiveListener else {
            return .failure(
                PluginBridgeError(
                    code: "not_found",
                    message: GotooL10n.text(
                        "plugin.agents.error.listenerNotFound",
                        defaultValue: "No matching active localhost listener was found for this process"
                    )
                )
            )
        }

        var safeComponents = URLComponents()
        safeComponents.scheme = "http"
        safeComponents.host = host
        safeComponents.port = port
        guard let safeURL = safeComponents.url else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidLocalhostUrl",
                        defaultValue: "Only active http://localhost:<port> or http://127.0.0.1:<port> URLs can be opened"
                    )
                )
            )
        }
        return .success(safeURL)
    }

    private nonisolated static func formatCommandSummary(_ rawArgs: String) -> String? {
        let collapsed =
            rawArgs
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard let first = collapsed.first, !first.isEmpty else {
            return nil
        }
        let binaryName: String
        if first.contains("/") {
            let base = URL(fileURLWithPath: first).lastPathComponent
            binaryName = base.isEmpty ? first : base
        } else {
            binaryName = first
        }
        let joined = ([binaryName] + collapsed.dropFirst()).joined(separator: " ")
        if joined.count > 120 {
            return String(joined.prefix(119)) + "…"
        }
        return joined
    }

    /// Parses `lsof -nP -iTCP -sTCP:LISTEN -F pcnLu` machine-readable output.
    public nonisolated static func parseLsofListeners(
        _ output: String,
        currentUID: uid_t? = nil,
        selfPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> [LocalhostServerItem] {
        var items: [LocalhostServerItem] = []
        var seen: Set<String> = []

        var currentPID: Int32?
        var currentCommand: String?
        var currentUser: String?
        var currentUIDValue: UInt32?

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let prefix = line.first else { continue }
            let value = String(line.dropFirst())

            switch prefix {
            case "p":
                currentPID = Int32(value)
                currentCommand = nil
                currentUser = nil
                currentUIDValue = nil
            case "c":
                currentCommand = value
            case "L":
                currentUser = value
            case "u":
                currentUIDValue = UInt32(value)
            case "n":
                guard let pid = currentPID, pid > 1 else { continue }
                guard let parsed = parseHostAndPort(from: value) else { continue }
                let dedupeKey = "\(pid):\(parsed.port)"
                guard seen.insert(dedupeKey).inserted else { continue }

                let processName: String
                if let currentCommand, !currentCommand.isEmpty {
                    processName = currentCommand
                } else {
                    processName = "process"
                }
                let isOwnedByCurrentUser: Bool
                if let expectedUID = currentUID, let actualUID = currentUIDValue {
                    isOwnedByCurrentUser = actualUID == UInt32(expectedUID)
                } else {
                    isOwnedByCurrentUser = currentUID == nil
                }
                let isProtected = isProtectedProcessName(processName) || pid == selfPID
                let canStop = isOwnedByCurrentUser && !isProtected

                items.append(
                    LocalhostServerItem(
                        pid: pid,
                        processName: processName,
                        port: parsed.port,
                        host: parsed.host,
                        url: "http://localhost:\(parsed.port)",
                        user: currentUser,
                        uid: currentUIDValue,
                        canStop: canStop
                    )
                )
            default:
                continue
            }
        }

        return items.sorted { lhs, rhs in
            if lhs.port != rhs.port {
                return lhs.port < rhs.port
            }
            return lhs.pid < rhs.pid
        }
    }

    /// Safely stops a user-owned localhost listening dev process after verifying ownership and listener state.
    public nonisolated static func stopLocalhostServer(
        pid: Int32,
        expectedPort: Int? = nil,
        currentUID: uid_t = getuid()
    ) async -> LocalhostStopResult {
        guard pid > 1, pid != ProcessInfo.processInfo.processIdentifier else {
            return LocalhostStopResult(
                stopped: false,
                pid: pid,
                message: GotooL10n.text(
                    "plugin.agents.error.invalidStopPid",
                    defaultValue: "Refused to stop an invalid or protected process ID"
                )
            )
        }

        let activeServers = await listLocalhostServers(timeoutSeconds: 4.0, currentUID: currentUID)
        let matching = activeServers.first { server in
            guard server.pid == pid else { return false }
            if let expectedPort {
                return server.port == expectedPort
            }
            return true
        }

        guard let server = matching else {
            return LocalhostStopResult(
                stopped: false,
                pid: pid,
                message: GotooL10n.text(
                    "plugin.agents.error.listenerNotFound",
                    defaultValue: "No matching active localhost listener was found for this process"
                )
            )
        }

        guard server.canStop else {
            return LocalhostStopResult(
                stopped: false,
                pid: pid,
                message: GotooL10n.text(
                    "plugin.agents.error.stopNotPermitted",
                    defaultValue: "Only user-owned development server processes can be stopped"
                )
            )
        }

        if Darwin.kill(pid, SIGTERM) != 0 {
            let errCode = errno
            if errCode == ESRCH {
                return LocalhostStopResult(
                    stopped: true,
                    pid: pid,
                    message: GotooL10n.text(
                        "plugin.agents.status.alreadyStopped",
                        defaultValue: "Process already stopped"
                    )
                )
            }
            return LocalhostStopResult(
                stopped: false,
                pid: pid,
                message: GotooL10n.text(
                    "plugin.agents.error.stopFailed",
                    defaultValue: "Unable to send stop signal to process"
                )
            )
        }

        return LocalhostStopResult(
            stopped: true,
            pid: pid,
            message: String(
                format: GotooL10n.text(
                    "plugin.agents.status.stoppedServer",
                    defaultValue: "Stopped %@ on port %lld"
                ),
                server.processName,
                Int64(server.port)
            )
        )
    }

    // MARK: - Inline Workspace Config Read, Atomic Write & Undo

    /// Clears stored inline config write Undo snapshots (useful in tests).
    public nonisolated static func clearConfigWriteSnapshots() {
        configWriteSnapshots.clear()
    }

    /// Reads a discovered non-directory AI agent config text file strictly inside `workspaceDirectory`.
    public nonisolated static func readWorkspaceConfig(
        relativePath rawRelativePath: String,
        in workspaceDirectory: URL,
        fileManager: FileManager = FileManager()
    ) -> Result<AgentConfigReadResult, PluginBridgeError> {
        let resolved = resolveEditableWorkspaceConfig(
            relativePath: rawRelativePath,
            in: workspaceDirectory,
            fileManager: fileManager
        )
        let target: (canonicalRoot: URL, canonicalFile: URL, relativePath: String)
        switch resolved {
        case .failure(let error):
            return .failure(error)
        case .success(let value):
            target = value
        }

        let attrs = try? fileManager.attributesOfItem(atPath: target.canonicalFile.path)
        if let fileSize = attrs?[.size] as? NSNumber, fileSize.int64Value > Int64(maxConfigFileBytes) {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.configTooLarge",
                        defaultValue: "Configuration file exceeds the 512 KB inline editor limit"
                    )
                )
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: target.canonicalFile)
        } catch {
            return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
        }

        guard data.count <= maxConfigFileBytes else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.configTooLarge",
                        defaultValue: "Configuration file exceeds the 512 KB inline editor limit"
                    )
                )
            )
        }

        guard let text = String(data: data, encoding: .utf8) else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.configNotUTF8",
                        defaultValue: "Configuration file is not valid UTF-8 text"
                    )
                )
            )
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let modifiedAt = (attrs?[.modificationDate] as? Date).map { formatter.string(from: $0) }

        return .success(
            AgentConfigReadResult(
                relativePath: target.relativePath,
                absolutePath: target.canonicalFile.path,
                content: text,
                sizeBytes: data.count,
                modifiedAt: modifiedAt
            )
        )
    }

    /// Atomically writes UTF-8 text to a discovered non-directory AI agent config file inside `workspaceDirectory`, storing a pre-write Undo snapshot.
    public nonisolated static func writeWorkspaceConfig(
        relativePath rawRelativePath: String,
        content: String,
        in workspaceDirectory: URL,
        fileManager: FileManager = FileManager()
    ) -> Result<AgentConfigWriteResult, PluginBridgeError> {
        let resolved = resolveEditableWorkspaceConfig(
            relativePath: rawRelativePath,
            in: workspaceDirectory,
            fileManager: fileManager
        )
        let target: (canonicalRoot: URL, canonicalFile: URL, relativePath: String)
        switch resolved {
        case .failure(let error):
            return .failure(error)
        case .success(let value):
            target = value
        }

        let newData = Data(content.utf8)
        guard newData.count <= maxConfigFileBytes else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.configTooLarge",
                        defaultValue: "Configuration file exceeds the 512 KB inline editor limit"
                    )
                )
            )
        }

        let previousData: Data
        do {
            previousData = try Data(contentsOf: target.canonicalFile)
        } catch {
            return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
        }

        guard let revalidated = PrivacyGuard.canonicalFileURL(target.canonicalFile),
            PluginManifest.isCanonicalPath(revalidated, containedWithinCanonicalRoot: target.canonicalRoot),
            !PrivacyGuard.isSensitive(url: revalidated)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidConfigPath",
                        defaultValue: "Configuration path is outside the active workspace or blocked by privacy rules"
                    )
                )
            )
        }

        do {
            try newData.write(to: revalidated, options: .atomic)
        } catch {
            return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
        }

        let writeId = UUID().uuidString
        configWriteSnapshots.save(
            AgentConfigWriteSnapshot(
                writeId: writeId,
                relativePath: target.relativePath,
                targetFilePath: revalidated.path,
                allowedRootPath: target.canonicalRoot.path,
                previousData: previousData
            )
        )

        let attrs = try? fileManager.attributesOfItem(atPath: revalidated.path)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let modifiedAt = (attrs?[.modificationDate] as? Date).map { formatter.string(from: $0) }

        return .success(
            AgentConfigWriteResult(
                writeId: writeId,
                relativePath: target.relativePath,
                absolutePath: revalidated.path,
                sizeBytes: newData.count,
                modifiedAt: modifiedAt,
                canUndo: true
            )
        )
    }

    /// Restores the exact pre-write bytes for a prior `writeWorkspaceConfig` operation.
    public nonisolated static func undoWorkspaceConfigWrite(
        writeId rawWriteId: String,
        in workspaceDirectory: URL? = nil,
        fileManager: FileManager = FileManager()
    ) -> Result<AgentConfigUndoResult, PluginBridgeError> {
        let cleaned = rawWriteId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let snapshot = configWriteSnapshots.take(writeId: cleaned) else {
            return .failure(
                PluginBridgeError(
                    code: "not_found",
                    message: GotooL10n.text(
                        "plugin.agents.error.undoNotFound",
                        defaultValue: "Undo snapshot is no longer available"
                    )
                )
            )
        }

        let targetURL = URL(fileURLWithPath: snapshot.targetFilePath, isDirectory: false)
        let allowedRoot = URL(fileURLWithPath: snapshot.allowedRootPath, isDirectory: true)
        guard let canonicalTarget = PrivacyGuard.canonicalFileURL(targetURL),
            let canonicalRoot = PrivacyGuard.canonicalFileURL(allowedRoot),
            PluginManifest.isCanonicalPath(canonicalTarget, containedWithinCanonicalRoot: canonicalRoot),
            !PrivacyGuard.isSensitive(url: targetURL),
            !PrivacyGuard.isSensitive(url: canonicalTarget)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidConfigPath",
                        defaultValue: "Configuration path is outside the active workspace or blocked by privacy rules"
                    )
                )
            )
        }

        if let workspaceDirectory,
            let activeCanonical = PrivacyGuard.canonicalFileURL(workspaceDirectory),
            activeCanonical.path != canonicalRoot.path
        {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidConfigPath",
                        defaultValue: "Configuration path is outside the active workspace or blocked by privacy rules"
                    )
                )
            )
        }

        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: canonicalTarget.path, isDirectory: &isDir), isDir.boolValue {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.configIsDirectory",
                        defaultValue: "Directory agent configs cannot be edited inline"
                    )
                )
            )
        }

        do {
            try snapshot.previousData.write(to: canonicalTarget, options: .atomic)
        } catch {
            return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
        }

        let restoredText = String(data: snapshot.previousData, encoding: .utf8) ?? ""
        return .success(
            AgentConfigUndoResult(
                undone: true,
                writeId: cleaned,
                relativePath: snapshot.relativePath,
                absolutePath: canonicalTarget.path,
                content: restoredText,
                sizeBytes: snapshot.previousData.count
            )
        )
    }

    private nonisolated static func resolveEditableWorkspaceConfig(
        relativePath rawRelativePath: String,
        in workspaceDirectory: URL,
        fileManager: FileManager
    ) -> Result<(canonicalRoot: URL, canonicalFile: URL, relativePath: String), PluginBridgeError> {
        let cleaned = rawRelativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !TerminalService.containsASCIIControlCharacters(cleaned) else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.missingConfigPath",
                        defaultValue: "Missing or invalid configuration file path"
                    )
                )
            )
        }

        guard workspaceDirectory.isFileURL,
            let canonicalRoot = PrivacyGuard.canonicalFileURL(workspaceDirectory),
            !PrivacyGuard.isSensitive(url: workspaceDirectory),
            !PrivacyGuard.isSensitive(url: canonicalRoot),
            !PluginBridgeHandler.isBlockedSystemDirectory(canonicalRoot)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidConfigPath",
                        defaultValue: "Configuration path is outside the active workspace or blocked by privacy rules"
                    )
                )
            )
        }

        let discovered = discoverWorkspaceConfigs(in: canonicalRoot, fileManager: fileManager)
        guard let item = discovered.first(where: { $0.relativePath == cleaned }) else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidConfigPath",
                        defaultValue: "Configuration path is outside the active workspace or blocked by privacy rules"
                    )
                )
            )
        }

        guard !item.isDirectory else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.configIsDirectory",
                        defaultValue: "Directory agent configs cannot be edited inline"
                    )
                )
            )
        }

        let fileURL = canonicalRoot.appendingPathComponent(item.relativePath, isDirectory: false)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDir),
            !isDir.boolValue,
            let canonicalFile = PrivacyGuard.canonicalFileURL(fileURL),
            PluginManifest.isCanonicalPath(canonicalFile, containedWithinCanonicalRoot: canonicalRoot),
            !PrivacyGuard.isSensitive(url: fileURL),
            !PrivacyGuard.isSensitive(url: canonicalFile),
            !PluginBridgeHandler.isBlockedSystemDirectory(canonicalFile)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidConfigPath",
                        defaultValue: "Configuration path is outside the active workspace or blocked by privacy rules"
                    )
                )
            )
        }

        return .success((canonicalRoot: canonicalRoot, canonicalFile: canonicalFile, relativePath: item.relativePath))
    }

    // MARK: - Copy Agent Setup to Another Folder

    /// Copies discovered AI agent configuration files from `sourceDirectory` into `destinationDirectory`.
    public nonisolated static func copyAgentSetup(
        from sourceDirectory: URL,
        to destinationDirectory: URL,
        relativePaths requestedPaths: [String]? = nil,
        overwrite: Bool = false,
        fileManager: FileManager = FileManager()
    ) -> Result<AgentSetupCopyResult, PluginBridgeError> {
        guard let canonicalSource = PrivacyGuard.canonicalFileURL(sourceDirectory),
            let canonicalDestination = PrivacyGuard.canonicalFileURL(destinationDirectory)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidCopyDirectory",
                        defaultValue: "Source or destination directory could not be resolved"
                    )
                )
            )
        }
        guard canonicalSource.path != canonicalDestination.path else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.sameCopyDirectory",
                        defaultValue: "Destination folder must be different from the current workspace folder"
                    )
                )
            )
        }
        guard !PluginBridgeHandler.isBlockedSystemDirectory(canonicalDestination) else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.bridge.error.disallowedFolder",
                        defaultValue: "System or sensitive directories cannot be selected as a save location"
                    )
                )
            )
        }

        let discovered = discoverWorkspaceConfigs(in: canonicalSource, fileManager: fileManager)
        let discoveredByRel = Dictionary(uniqueKeysWithValues: discovered.map { ($0.relativePath, $0) })

        let targetRelPaths: [String]
        if let requestedPaths, !requestedPaths.isEmpty {
            var filtered: [String] = []
            for raw in requestedPaths {
                let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard discoveredByRel[clean] != nil else {
                    return .failure(
                        PluginBridgeError(
                            code: "unsafe_path",
                            message: GotooL10n.text(
                                "plugin.agents.error.unrecognizedConfigPath",
                                defaultValue: "Refused to copy a path that is not a detected AI agent config"
                            )
                        )
                    )
                }
                filtered.append(clean)
            }
            targetRelPaths = filtered
        } else {
            targetRelPaths = discovered.map(\.relativePath)
        }

        guard !targetRelPaths.isEmpty else {
            return .failure(
                PluginBridgeError(
                    code: "not_found",
                    message: GotooL10n.text(
                        "plugin.agents.error.noConfigsToCopy",
                        defaultValue: "No AI agent configuration files were found in the current folder"
                    )
                )
            )
        }

        var copied: [String] = []
        var skipped: [String] = []

        for relPath in targetRelPaths {
            guard let item = discoveredByRel[relPath] else { continue }
            let srcURL = URL(fileURLWithPath: item.absolutePath, isDirectory: item.isDirectory)
            let dstURL = canonicalDestination.appendingPathComponent(relPath, isDirectory: item.isDirectory)

            let parentURL = dstURL.deletingLastPathComponent()
            do {
                try fileManager.createDirectory(at: parentURL, withIntermediateDirectories: true)
            } catch {
                return .failure(
                    PluginBridgeError(
                        code: "io_error",
                        message: error.localizedDescription
                    )
                )
            }

            guard let canonicalDstParent = PrivacyGuard.canonicalFileURL(parentURL),
                PluginManifest.isCanonicalPath(canonicalDstParent, containedWithinCanonicalRoot: canonicalDestination)
            else {
                return .failure(
                    PluginBridgeError(
                        code: "unsafe_path",
                        message: GotooL10n.text(
                            "plugin.bridge.error.targetPathBlocked",
                            defaultValue: "Target file path is out of bounds or blocked by privacy rules"
                        )
                    )
                )
            }

            if fileManager.fileExists(atPath: dstURL.path) {
                if overwrite {
                    do {
                        try fileManager.removeItem(at: dstURL)
                    } catch {
                        return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
                    }
                } else {
                    skipped.append(relPath)
                    continue
                }
            }

            do {
                try fileManager.copyItem(at: srcURL, to: dstURL)
                copied.append(relPath)
            } catch {
                return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
            }
        }

        return .success(
            AgentSetupCopyResult(
                copiedPaths: copied,
                skippedPaths: skipped,
                destinationDirectory: canonicalDestination.path
            )
        )
    }

    // MARK: - Internal Helpers

    private nonisolated static func parseHostAndPort(from nameField: String) -> (host: String, port: Int)? {
        let cleaned = nameField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let lastColon = cleaned.lastIndex(of: ":") else {
            return nil
        }
        let portString = String(cleaned[cleaned.index(after: lastColon)...])
        guard let port = Int(portString), port > 0, port <= 65_535 else {
            return nil
        }
        var host = String(cleaned[..<lastColon])
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        let allowedHosts: Set<String> = ["127.0.0.1", "::1", "localhost", "*", "0.0.0.0", "::"]
        guard allowedHosts.contains(host.lowercased()) else {
            return nil
        }
        return (host: host, port: port)
    }

    private nonisolated static func isProtectedProcessName(_ name: String) -> Bool {
        protectedProcessNames.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    internal nonisolated static func stripTOMLComment(_ line: String) -> String {
        var inQuotes = false
        var escaped = false
        for idx in line.indices {
            let ch = line[idx]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                continue
            }
            if ch == "#" && !inQuotes {
                return String(line[..<idx])
            }
        }
        return line
    }

    internal nonisolated static func trimTOMLQuotes(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2,
            (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))
        {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    internal nonisolated static func parseTOMLStringArray(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else {
            return []
        }
        let inner = String(trimmed.dropFirst().dropLast())
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in inner {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                escaped = true
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuotes.toggle()
                continue
            }
            if ch == "," && !inQuotes {
                let item = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !item.isEmpty {
                    result.append(item)
                }
                current = ""
                continue
            }
            current.append(ch)
        }
        let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty {
            result.append(last)
        }
        return result
    }
}
