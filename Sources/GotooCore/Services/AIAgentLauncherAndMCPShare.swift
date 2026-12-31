import Foundation
import GotooAI

/// Launchable CLI agent metadata surfaced to the AI Agents plugin toolbar.
public struct AgentLaunchOption: Codable, Equatable, Hashable, Sendable {
    public let agent: AIAgentKind
    public let displayName: String
    public let binaryName: String
    public let installed: Bool
    public let executablePath: String?
    public let installCommand: String

    public init(
        agent: AIAgentKind,
        displayName: String,
        binaryName: String,
        installed: Bool,
        executablePath: String? = nil,
        installCommand: String
    ) {
        self.agent = agent
        self.displayName = displayName
        self.binaryName = binaryName
        self.installed = installed
        self.executablePath = executablePath
        self.installCommand = installCommand
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "agent": agent.rawValue,
            "displayName": displayName,
            "binaryName": binaryName,
            "installed": installed,
            "executablePath": executablePath ?? NSNull(),
            "installCommand": installCommand,
        ]
    }
}

/// Result of attempting to launch an allowlisted AI coding agent in the active workspace folder.
public struct AgentLaunchResult: Codable, Equatable, Sendable {
    public let launched: Bool
    public let installed: Bool
    public let agent: AIAgentKind
    public let displayName: String
    public let binaryName: String
    public let executablePath: String?
    public let workingDirectory: String
    public let installCommand: String
    public let message: String

    public init(
        launched: Bool,
        installed: Bool,
        agent: AIAgentKind,
        displayName: String,
        binaryName: String,
        executablePath: String?,
        workingDirectory: String,
        installCommand: String,
        message: String
    ) {
        self.launched = launched
        self.installed = installed
        self.agent = agent
        self.displayName = displayName
        self.binaryName = binaryName
        self.executablePath = executablePath
        self.workingDirectory = workingDirectory
        self.installCommand = installCommand
        self.message = message
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "launched": launched,
            "installed": installed,
            "agent": agent.rawValue,
            "displayName": displayName,
            "binaryName": binaryName,
            "executablePath": executablePath ?? NSNull(),
            "workingDirectory": workingDirectory,
            "installCommand": installCommand,
            "message": message,
        ]
    }
}

/// Target client descriptor for cross-agent MCP sharing preview.
public struct MCPShareTargetOption: Codable, Equatable, Hashable, Sendable {
    public let clientId: String
    public let displayName: String
    public let configFormat: String
    public let configPath: String

    public init(clientId: String, displayName: String, configFormat: String, configPath: String) {
        self.clientId = clientId
        self.displayName = displayName
        self.configFormat = configFormat
        self.configPath = configPath
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "clientId": clientId,
            "displayName": displayName,
            "configFormat": configFormat,
            "configPath": configPath,
        ]
    }
}

/// Result of copying an MCP server entry into another agent's configuration file.
public struct MCPShareResult: Codable, Equatable, Sendable {
    public let shareId: String
    public let serverName: String
    public let targetClientId: String
    public let targetClientDisplayName: String
    public let targetConfigPath: String
    public let createdFile: Bool
    public let overwritten: Bool
    public let canUndo: Bool

    public init(
        shareId: String,
        serverName: String,
        targetClientId: String,
        targetClientDisplayName: String,
        targetConfigPath: String,
        createdFile: Bool,
        overwritten: Bool,
        canUndo: Bool = true
    ) {
        self.shareId = shareId
        self.serverName = serverName
        self.targetClientId = targetClientId
        self.targetClientDisplayName = targetClientDisplayName
        self.targetConfigPath = targetConfigPath
        self.createdFile = createdFile
        self.overwritten = overwritten
        self.canUndo = canUndo
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "shareId": shareId,
            "serverName": serverName,
            "targetClientId": targetClientId,
            "targetClientDisplayName": targetClientDisplayName,
            "targetConfigPath": targetConfigPath,
            "createdFile": createdFile,
            "overwritten": overwritten,
            "canUndo": canUndo,
        ]
    }
}

/// Result of undoing a previous MCP config share operation.
public struct MCPShareUndoResult: Codable, Equatable, Sendable {
    public let undone: Bool
    public let shareId: String
    public let targetConfigPath: String
    public let removedCreatedFile: Bool

    public init(
        undone: Bool,
        shareId: String,
        targetConfigPath: String,
        removedCreatedFile: Bool
    ) {
        self.undone = undone
        self.shareId = shareId
        self.targetConfigPath = targetConfigPath
        self.removedCreatedFile = removedCreatedFile
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "undone": undone,
            "shareId": shareId,
            "targetConfigPath": targetConfigPath,
            "removedCreatedFile": removedCreatedFile,
        ]
    }
}

private struct MCPShareSnapshot: Sendable {
    let shareId: String
    let targetConfigPath: String
    let existedBeforeWrite: Bool
    let previousData: Data?
    let allowedRootPath: String
}

private final class MCPShareSnapshotStore: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [String: MCPShareSnapshot] = [:]
    private let maxSnapshots = 32

    func save(_ snapshot: MCPShareSnapshot) {
        lock.lock()
        defer { lock.unlock() }
        if snapshots.count >= maxSnapshots, let firstKey = snapshots.keys.first {
            snapshots.removeValue(forKey: firstKey)
        }
        snapshots[snapshot.shareId] = snapshot
    }

    func take(shareId: String) -> MCPShareSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return snapshots.removeValue(forKey: shareId)
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        snapshots.removeAll()
    }
}

/// Full server definition read strictly inside Swift (never serialized with secret values to WebView).
private struct InternalMCPServerDefinition: Sendable {
    let name: String
    let command: String?
    let args: [String]
    let url: String?
    let transport: String
    let env: [String: String]
}

extension AIAgentWorkspaceInspectorService {
    private nonisolated static let mcpShareSnapshots = MCPShareSnapshotStore()

    private struct AllowlistedAgentCLI: Sendable {
        let agent: AIAgentKind
        let binaryNames: [String]
        let installCommand: String
    }

    private nonisolated static let allowlistedLaunchAgents: [AllowlistedAgentCLI] = [
        AllowlistedAgentCLI(
            agent: .claudeCode,
            binaryNames: ["claude"],
            installCommand: "npm install -g @anthropic-ai/claude-code"
        ),
        AllowlistedAgentCLI(
            agent: .codex,
            binaryNames: ["codex"],
            installCommand: "npm install -g @openai/codex"
        ),
        AllowlistedAgentCLI(
            agent: .geminiCLI,
            binaryNames: ["gemini"],
            installCommand: "npm install -g @google/gemini-cli"
        ),
        AllowlistedAgentCLI(
            agent: .copilot,
            binaryNames: ["copilot", "github-copilot-cli"],
            installCommand: "npm install -g @github/copilot"
        ),
        AllowlistedAgentCLI(
            agent: .openCode,
            binaryNames: ["opencode"],
            installCommand: "brew install opencode"
        ),
    ]

    // MARK: - Allowlisted CLI Detection

    public nonisolated static func defaultCLISearchDirectories(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        pathEnvironment: String? = ProcessInfo.processInfo.environment["PATH"]
    ) -> [URL] {
        var dirs: [URL] = []
        var seen: Set<String> = []

        func appendIfNew(_ path: String) {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            dirs.append(URL(fileURLWithPath: trimmed, isDirectory: true))
        }

        if let pathEnvironment {
            for segment in pathEnvironment.split(separator: ":") {
                appendIfNew(String(segment))
            }
        }
        appendIfNew("/opt/homebrew/bin")
        appendIfNew("/usr/local/bin")
        appendIfNew(homeDirectory.appendingPathComponent(".local/bin", isDirectory: true).path)
        appendIfNew(homeDirectory.appendingPathComponent(".npm-global/bin", isDirectory: true).path)
        appendIfNew(homeDirectory.appendingPathComponent(".volta/bin", isDirectory: true).path)
        appendIfNew(homeDirectory.appendingPathComponent(".opencode/bin", isDirectory: true).path)
        return dirs
    }

    /// Detects installation status for all allowlisted launchable AI agents.
    public nonisolated static func detectLaunchableAgents(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = FileManager()
    ) -> [AgentLaunchOption] {
        let searchDirs = cliSearchDirectories ?? defaultCLISearchDirectories(homeDirectory: homeDirectory)
        return allowlistedLaunchAgents.map { spec in
            var resolvedPath: String?
            var resolvedBinary = spec.binaryNames.first ?? spec.agent.rawValue
            outer: for binaryName in spec.binaryNames {
                for dir in searchDirs {
                    let candidate = dir.appendingPathComponent(binaryName, isDirectory: false)
                    if fileManager.isExecutableFile(atPath: candidate.path),
                        let canonical = PrivacyGuard.canonicalFileURL(candidate),
                        !PrivacyGuard.isSensitive(url: canonical)
                    {
                        resolvedPath = canonical.path
                        resolvedBinary = binaryName
                        break outer
                    }
                }
            }
            return AgentLaunchOption(
                agent: spec.agent,
                displayName: spec.agent.displayName,
                binaryName: resolvedBinary,
                installed: resolvedPath != nil,
                executablePath: resolvedPath,
                installCommand: spec.installCommand
            )
        }
    }

    /// Resolves a single allowlisted agent CLI option by `AIAgentKind`.
    public nonisolated static func resolveLaunchOption(
        for agent: AIAgentKind,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        cliSearchDirectories: [URL]? = nil,
        fileManager: FileManager = FileManager()
    ) -> AgentLaunchOption? {
        detectLaunchableAgents(
            homeDirectory: homeDirectory,
            cliSearchDirectories: cliSearchDirectories,
            fileManager: fileManager
        ).first(where: { $0.agent == agent })
    }

    // MARK: - Cross-Agent MCP Sharing & Reversible Undo

    /// Lists available global MCP target clients and their config paths for UI preview.
    public nonisolated static func availableMCPShareTargets(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [MCPShareTargetOption] {
        SystemIntegrationService.MCPClientKind.allCases.map { client in
            MCPShareTargetOption(
                clientId: client.rawValue,
                displayName: client.displayName,
                configFormat: client.configFormat.rawValue,
                configPath: client.configFileURL(homeDirectory: homeDirectory).path
            )
        }
    }

    /// Clears stored MCP share Undo snapshots (useful in tests).
    public nonisolated static func clearMCPShareSnapshots() {
        mcpShareSnapshots.clear()
    }

    /// Copies an MCP server entry from `sourceConfigPath` into `targetClient`'s config file atomically.
    /// Secret environment variable values are copied strictly inside Swift and never returned to WebView.
    public nonisolated static func shareMCPServer(
        serverName: String,
        sourceConfigPath: String,
        targetClient: SystemIntegrationService.MCPClientKind,
        overwrite: Bool = false,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        workspaceDirectory: URL? = nil,
        fileManager: FileManager = FileManager()
    ) -> Result<MCPShareResult, PluginBridgeError> {
        let trimmedName = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
            !TerminalService.containsASCIIControlCharacters(trimmedName)
        else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidServerName",
                        defaultValue: "Invalid MCP server name"
                    )
                )
            )
        }

        guard let canonicalHome = PrivacyGuard.canonicalFileURL(homeDirectory),
            !PrivacyGuard.isSensitive(url: canonicalHome)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidSharePath",
                        defaultValue: "MCP configuration path could not be validated"
                    )
                )
            )
        }

        let canonicalWorkspace = workspaceDirectory.flatMap { PrivacyGuard.canonicalFileURL($0) }
        let sourceURL = URL(fileURLWithPath: sourceConfigPath, isDirectory: false)
        guard let canonicalSource = PrivacyGuard.canonicalFileURL(sourceURL),
            !PrivacyGuard.isSensitive(url: sourceURL),
            !PrivacyGuard.isSensitive(url: canonicalSource),
            fileManager.fileExists(atPath: canonicalSource.path)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidSharePath",
                        defaultValue: "MCP configuration path could not be validated"
                    )
                )
            )
        }

        let sourceInHome = PluginManifest.isCanonicalPath(canonicalSource, containedWithinCanonicalRoot: canonicalHome)
        let sourceInWorkspace =
            canonicalWorkspace.map {
                PluginManifest.isCanonicalPath(canonicalSource, containedWithinCanonicalRoot: $0)
            } ?? false
        guard sourceInHome || sourceInWorkspace else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidSharePath",
                        defaultValue: "MCP configuration path could not be validated"
                    )
                )
            )
        }

        let targetURL = targetClient.configFileURL(homeDirectory: canonicalHome)
        guard let canonicalTarget = PrivacyGuard.canonicalFileURL(targetURL),
            PluginManifest.isCanonicalPath(canonicalTarget, containedWithinCanonicalRoot: canonicalHome),
            !PrivacyGuard.isSensitive(url: targetURL),
            !PrivacyGuard.isSensitive(url: canonicalTarget)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidSharePath",
                        defaultValue: "MCP configuration path could not be validated"
                    )
                )
            )
        }

        guard canonicalSource.path != canonicalTarget.path else {
            return .failure(
                PluginBridgeError(
                    code: "invalid_params",
                    message: GotooL10n.text(
                        "plugin.agents.error.sameShareTarget",
                        defaultValue: "Target agent config file is the same as the source config file"
                    )
                )
            )
        }

        guard let sourceData = try? Data(contentsOf: canonicalSource),
            sourceData.count <= 2 * 1024 * 1024,
            let definition = extractFullMCPServerDefinition(
                from: sourceData,
                isTOML: canonicalSource.pathExtension.lowercased() == "toml",
                serverName: trimmedName
            )
        else {
            return .failure(
                PluginBridgeError(
                    code: "not_found",
                    message: GotooL10n.text(
                        "plugin.agents.error.serverNotFound",
                        defaultValue: "MCP server definition was not found in the source config"
                    )
                )
            )
        }

        let existedBeforeWrite = fileManager.fileExists(atPath: canonicalTarget.path)
        let previousData: Data?
        if existedBeforeWrite {
            guard let existing = try? Data(contentsOf: canonicalTarget) else {
                return .failure(
                    PluginBridgeError(
                        code: "io_error",
                        message: GotooL10n.text(
                            "plugin.agents.error.unreadableTargetConfig",
                            defaultValue: "Unable to read existing target MCP configuration file"
                        )
                    )
                )
            }
            previousData = existing
        } else {
            previousData = nil
        }

        let mergedResult: Result<(data: Data, overwritten: Bool), PluginBridgeError>
        if targetClient.configFormat == .toml {
            mergedResult = mergeMCPServerIntoTOML(
                existingData: previousData,
                definition: definition,
                overwrite: overwrite
            )
        } else {
            mergedResult = mergeMCPServerIntoJSON(
                existingData: previousData,
                definition: definition,
                targetClient: targetClient,
                overwrite: overwrite
            )
        }

        let (mergedData, overwritten): (Data, Bool)
        switch mergedResult {
        case .failure(let error):
            return .failure(error)
        case .success(let value):
            mergedData = value.data
            overwritten = value.overwritten
        }

        let parentDir = canonicalTarget.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
            guard let revalidatedTarget = PrivacyGuard.canonicalFileURL(targetURL),
                PluginManifest.isCanonicalPath(revalidatedTarget, containedWithinCanonicalRoot: canonicalHome),
                !PrivacyGuard.isSensitive(url: revalidatedTarget)
            else {
                return .failure(
                    PluginBridgeError(
                        code: "unsafe_path",
                        message: GotooL10n.text(
                            "plugin.agents.error.invalidSharePath",
                            defaultValue: "MCP configuration path could not be validated"
                        )
                    )
                )
            }
            try mergedData.write(to: revalidatedTarget, options: .atomic)

            let shareId = UUID().uuidString
            mcpShareSnapshots.save(
                MCPShareSnapshot(
                    shareId: shareId,
                    targetConfigPath: revalidatedTarget.path,
                    existedBeforeWrite: existedBeforeWrite,
                    previousData: previousData,
                    allowedRootPath: canonicalHome.path
                )
            )
            return .success(
                MCPShareResult(
                    shareId: shareId,
                    serverName: trimmedName,
                    targetClientId: targetClient.rawValue,
                    targetClientDisplayName: targetClient.displayName,
                    targetConfigPath: revalidatedTarget.path,
                    createdFile: !existedBeforeWrite,
                    overwritten: overwritten,
                    canUndo: true
                )
            )
        } catch {
            return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
        }
    }

    /// Restores the exact pre-write bytes (or removes a newly created file) for a prior `shareMCPServer` write.
    public nonisolated static func undoMCPShare(
        shareId: String,
        fileManager: FileManager = FileManager()
    ) -> Result<MCPShareUndoResult, PluginBridgeError> {
        let cleaned = shareId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let snapshot = mcpShareSnapshots.take(shareId: cleaned) else {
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

        let targetURL = URL(fileURLWithPath: snapshot.targetConfigPath, isDirectory: false)
        let allowedRoot = URL(fileURLWithPath: snapshot.allowedRootPath, isDirectory: true)
        guard let canonicalTarget = PrivacyGuard.canonicalFileURL(targetURL),
            let canonicalRoot = PrivacyGuard.canonicalFileURL(allowedRoot),
            PluginManifest.isCanonicalPath(canonicalTarget, containedWithinCanonicalRoot: canonicalRoot),
            !PrivacyGuard.isSensitive(url: canonicalTarget)
        else {
            return .failure(
                PluginBridgeError(
                    code: "unsafe_path",
                    message: GotooL10n.text(
                        "plugin.agents.error.invalidSharePath",
                        defaultValue: "MCP configuration path could not be validated"
                    )
                )
            )
        }

        do {
            if snapshot.existedBeforeWrite {
                let dataToRestore = snapshot.previousData ?? Data()
                try dataToRestore.write(to: canonicalTarget, options: .atomic)
                return .success(
                    MCPShareUndoResult(
                        undone: true,
                        shareId: cleaned,
                        targetConfigPath: canonicalTarget.path,
                        removedCreatedFile: false
                    )
                )
            } else {
                if fileManager.fileExists(atPath: canonicalTarget.path) {
                    try fileManager.removeItem(at: canonicalTarget)
                }
                return .success(
                    MCPShareUndoResult(
                        undone: true,
                        shareId: cleaned,
                        targetConfigPath: canonicalTarget.path,
                        removedCreatedFile: true
                    )
                )
            }
        } catch {
            return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
        }
    }

    // MARK: - Internal Extraction & Merging Helpers

    private nonisolated static func extractFullMCPServerDefinition(
        from data: Data,
        isTOML: Bool,
        serverName: String
    ) -> InternalMCPServerDefinition? {
        if isTOML {
            let text = String(data: data, encoding: .utf8) ?? ""
            return extractFullMCPServerFromTOML(text, serverName: serverName)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let container =
            (root["mcpServers"] as? [String: Any])
            ?? (root["servers"] as? [String: Any])
            ?? (root["mcp"] as? [String: Any])
        guard let entry = container?[serverName] as? [String: Any] else {
            return nil
        }

        var command: String?
        var args: [String] = []
        if let cmdStr = entry["command"] as? String {
            command = cmdStr.trimmingCharacters(in: .whitespacesAndNewlines)
            args = (entry["args"] as? [String]) ?? []
        } else if let cmdArray = entry["command"] as? [String], let first = cmdArray.first {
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

        var env: [String: String] = [:]
        let rawEnv = (entry["env"] as? [String: Any]) ?? (entry["environment"] as? [String: Any]) ?? [:]
        for (key, value) in rawEnv {
            if let str = value as? String, !str.isEmpty {
                env[key] = str
            } else {
                env[key] = "YOUR_\(key)_HERE"
            }
        }

        return InternalMCPServerDefinition(
            name: serverName,
            command: command?.isEmpty == true ? nil : command,
            args: args,
            url: url?.isEmpty == true ? nil : url,
            transport: transport,
            env: env
        )
    }

    private nonisolated static func extractFullMCPServerFromTOML(
        _ text: String,
        serverName: String
    ) -> InternalMCPServerDefinition? {
        var found = false
        var command: String?
        var args: [String] = []
        var url: String?
        var env: [String: String] = [:]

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
                    if let first = parts.first, first == serverName {
                        found = true
                        activeName = first
                        inEnvSubtable = parts.count >= 2 && parts[1] == "env"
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

            guard activeName == serverName, let eqIndex = line.firstIndex(of: "=") else {
                continue
            }
            let key = trimTOMLQuotes(String(line[..<eqIndex]).trimmingCharacters(in: .whitespacesAndNewlines))
            let rawValue = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }

            if inEnvSubtable {
                let unquoted = trimTOMLQuotes(rawValue)
                env[key] = unquoted.isEmpty ? "YOUR_\(key)_HERE" : unquoted
                continue
            }
            switch key {
            case "command":
                command = trimTOMLQuotes(rawValue)
            case "url":
                url = trimTOMLQuotes(rawValue)
            case "args":
                args = parseTOMLStringArray(rawValue)
            default:
                break
            }
        }

        guard found else { return nil }
        let transport = (url?.isEmpty == false) ? "http" : "stdio"
        return InternalMCPServerDefinition(
            name: serverName,
            command: command,
            args: args,
            url: url,
            transport: transport,
            env: env
        )
    }

    private nonisolated static func mergeMCPServerIntoJSON(
        existingData: Data?,
        definition: InternalMCPServerDefinition,
        targetClient: SystemIntegrationService.MCPClientKind,
        overwrite: Bool
    ) -> Result<(data: Data, overwritten: Bool), PluginBridgeError> {
        var root: [String: Any]
        if let existingData, !existingData.isEmpty {
            let existingText = String(data: existingData, encoding: .utf8) ?? ""
            if existingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                root = [:]
            } else if let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
                root = parsed
            } else {
                return .failure(
                    PluginBridgeError(
                        code: "invalid_config",
                        message: GotooL10n.text(
                            "plugin.agents.error.invalidTargetJSON",
                            defaultValue: "Target configuration file is not a valid JSON object"
                        )
                    )
                )
            }
        } else {
            root = [:]
        }

        let containerKey: String
        var servers: [String: Any]
        if targetClient == .openCode {
            if let existing = root["mcp"] as? [String: Any] {
                containerKey = "mcp"
                servers = existing
            } else if let existing = root["mcpServers"] as? [String: Any] {
                containerKey = "mcpServers"
                servers = existing
            } else {
                containerKey = "mcp"
                servers = [:]
            }
        } else if let existing = root["mcpServers"] as? [String: Any] {
            containerKey = "mcpServers"
            servers = existing
        } else if let existing = root["servers"] as? [String: Any] {
            containerKey = "servers"
            servers = existing
        } else {
            containerKey = "mcpServers"
            servers = [:]
        }

        let existed = servers[definition.name] != nil
        if existed && !overwrite {
            return .failure(
                PluginBridgeError(
                    code: "conflict",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.agents.error.mcpConflict",
                            defaultValue: "MCP server \"%@\" already exists in %@"
                        ),
                        definition.name,
                        targetClient.displayName
                    )
                )
            )
        }

        var entry: [String: Any] = [:]
        if targetClient == .openCode && containerKey == "mcp" {
            if let url = definition.url, !url.isEmpty {
                entry["type"] = "remote"
                entry["url"] = url
            } else if let command = definition.command, !command.isEmpty {
                entry["type"] = "local"
                entry["command"] = [command] + definition.args
            }
            if !definition.env.isEmpty {
                entry["environment"] = definition.env
            }
        } else {
            if let url = definition.url, !url.isEmpty {
                entry["url"] = url
                if definition.transport == "sse" || definition.transport == "http" {
                    entry["type"] = definition.transport
                }
            } else {
                if let command = definition.command, !command.isEmpty {
                    entry["command"] = command
                }
                entry["args"] = definition.args
                if targetClient == .cursor {
                    entry["type"] = "stdio"
                }
            }
            if !definition.env.isEmpty {
                entry["env"] = definition.env
            }
        }

        servers[definition.name] = entry
        root[containerKey] = servers

        do {
            var encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            encoded.append(0x0A)
            return .success((data: encoded, overwritten: existed))
        } catch {
            return .failure(PluginBridgeError(code: "io_error", message: error.localizedDescription))
        }
    }

    private nonisolated static func mergeMCPServerIntoTOML(
        existingData: Data?,
        definition: InternalMCPServerDefinition,
        overwrite: Bool
    ) -> Result<(data: Data, overwritten: Bool), PluginBridgeError> {
        let existingText: String
        if let existingData, !existingData.isEmpty {
            guard let decoded = String(data: existingData, encoding: .utf8) else {
                return .failure(
                    PluginBridgeError(
                        code: "invalid_config",
                        message: GotooL10n.text(
                            "plugin.agents.error.unreadableTargetConfig",
                            defaultValue: "Unable to read existing target MCP configuration file"
                        )
                    )
                )
            }
            existingText = decoded
        } else {
            existingText = ""
        }

        let lines = existingText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var keptLines: [String] = []
        var skipping = false
        var existed = false

        for line in lines {
            let trimmed = stripTOMLComment(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                let header = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if header.hasPrefix("mcp_servers.") {
                    let remainder = String(header.dropFirst("mcp_servers.".count))
                    let parts = remainder.split(separator: ".").map { trimTOMLQuotes(String($0)) }
                    if parts.first == definition.name {
                        existed = true
                        skipping = true
                        continue
                    }
                }
                skipping = false
            }
            if !skipping {
                keptLines.append(line)
            }
        }

        if existed && !overwrite {
            return .failure(
                PluginBridgeError(
                    code: "conflict",
                    message: String(
                        format: GotooL10n.text(
                            "plugin.agents.error.mcpConflict",
                            defaultValue: "MCP server \"%@\" already exists in %@"
                        ),
                        definition.name,
                        SystemIntegrationService.MCPClientKind.codex.displayName
                    )
                )
            )
        }

        while let last = keptLines.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keptLines.removeLast()
        }

        let formattedSection = renderTOMLMCPSection(definition)
        let finalText: String
        if keptLines.isEmpty {
            finalText = formattedSection + "\n"
        } else {
            finalText = keptLines.joined(separator: "\n") + "\n\n" + formattedSection + "\n"
        }
        return .success((data: Data(finalText.utf8), overwritten: existed))
    }

    private nonisolated static func renderTOMLMCPSection(_ definition: InternalMCPServerDefinition) -> String {
        let escapedName = formatTOMLKey(definition.name)
        var block: [String] = ["[mcp_servers.\(escapedName)]"]
        if let url = definition.url, !url.isEmpty {
            block.append("url = \"\(escapeTOMLString(url))\"")
        } else {
            if let command = definition.command, !command.isEmpty {
                block.append("command = \"\(escapeTOMLString(command))\"")
            }
            let renderedArgs = definition.args.map { "\"\(escapeTOMLString($0))\"" }.joined(separator: ", ")
            block.append("args = [\(renderedArgs)]")
        }
        if !definition.env.isEmpty {
            block.append("")
            block.append("[mcp_servers.\(escapedName).env]")
            for key in definition.env.keys.sorted() {
                let value = definition.env[key] ?? ""
                block.append("\(formatTOMLKey(key)) = \"\(escapeTOMLString(value))\"")
            }
        }
        return block.joined(separator: "\n")
    }

    private nonisolated static func formatTOMLKey(_ key: String) -> String {
        let isBareKey =
            !key.isEmpty
            && key.unicodeScalars.allSatisfy { scalar in
                (scalar.value >= 0x41 && scalar.value <= 0x5A)
                    || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                    || (scalar.value >= 0x30 && scalar.value <= 0x39)
                    || scalar == "_" || scalar == "-"
            }
        return isBareKey ? key : "\"\(escapeTOMLString(key))\""
    }

    private nonisolated static func escapeTOMLString(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
    }
}
