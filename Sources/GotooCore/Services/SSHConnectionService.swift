import Foundation

public struct SSHConfigHostEntry: Equatable, Hashable, Sendable {
    public let alias: String
    public var hostName: String?
    public var user: String?
    public var port: Int?
    public var identityFile: String?
    public var proxyJump: String?
    public var forwardAgent: Bool
    public var sourceFilePath: String?

    public init(
        alias: String,
        hostName: String? = nil,
        user: String? = nil,
        port: Int? = nil,
        identityFile: String? = nil,
        proxyJump: String? = nil,
        forwardAgent: Bool = false,
        sourceFilePath: String? = nil
    ) {
        self.alias = alias
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFile = identityFile
        self.proxyJump = proxyJump
        self.forwardAgent = forwardAgent
        self.sourceFilePath = sourceFilePath
    }

    public var effectiveHost: String {
        if let hostName, !hostName.isEmpty { return hostName }
        return alias
    }

    public var subtitle: String {
        let host = effectiveHost
        let portSuffix = (port != nil && port != 22) ? ":\(port!)" : ""
        if let user, !user.isEmpty {
            return "\(user)@\(host)\(portSuffix)"
        }
        return "\(host)\(portSuffix)"
    }
}

/// 解析 `~/.ssh/config`（支持多别名、注释、引号、Key=Value、Match 中断与嵌套 Include）。
public enum SSHConfigParser {

    public static func loadUserSSHConfig(sshDirectory: URL? = nil) -> [SSHConfigHostEntry] {
        let fm = FileManager.default
        let dir = sshDirectory ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        let configURL = dir.appendingPathComponent("config")
        guard let content = try? String(contentsOf: configURL, encoding: .utf8) else {
            return []
        }
        return parse(
            content: content,
            baseDirectory: dir,
            sourceFilePath: configURL.standardizedFileURL.path
        )
    }

    private struct HostBlock {
        let patterns: [String]
        var directives: [(key: String, firstToken: String, rawValue: String)]
    }

    public static func parse(
        content: String,
        baseDirectory: URL? = nil,
        maxIncludeDepth: Int = 2,
        sourceFilePath: String? = nil
    ) -> [SSHConfigHostEntry] {
        var visitedFiles = Set<String>()
        if let sourceFilePath {
            visitedFiles.insert(sourceFilePath)
        }
        var orderedAliases: [String] = []
        var aliasSet = Set<String>()
        var aliasSourceFiles: [String: String] = [:]
        var blocks: [HostBlock] = []
        collectBlocks(
            content: content,
            baseDirectory: baseDirectory,
            currentFilePath: sourceFilePath,
            depth: 0,
            maxIncludeDepth: maxIncludeDepth,
            visitedFiles: &visitedFiles,
            orderedAliases: &orderedAliases,
            aliasSet: &aliasSet,
            aliasSourceFiles: &aliasSourceFiles,
            blocks: &blocks
        )

        var entries: [SSHConfigHostEntry] = []
        entries.reserveCapacity(orderedAliases.count)
        for alias in orderedAliases {
            var entry = SSHConfigHostEntry(alias: alias)
            var resolvedForwardAgent: Bool?
            for block in blocks where hostMatchesPatterns(alias, patterns: block.patterns) {
                for directive in block.directives {
                    switch directive.key {
                    case "hostname":
                        if entry.hostName == nil { entry.hostName = directive.firstToken }
                    case "user":
                        if entry.user == nil { entry.user = directive.firstToken }
                    case "port":
                        if entry.port == nil, let p = Int(directive.firstToken), (1...65535).contains(p) {
                            entry.port = p
                        }
                    case "identityfile":
                        if entry.identityFile == nil && !directive.firstToken.isEmpty && directive.firstToken.lowercased() != "none" {
                            entry.identityFile = (directive.firstToken as NSString).expandingTildeInPath
                        }
                    case "proxyjump":
                        if entry.proxyJump == nil && !directive.firstToken.isEmpty && directive.firstToken.lowercased() != "none" {
                            entry.proxyJump = directive.firstToken
                        }
                    case "forwardagent":
                        if resolvedForwardAgent == nil {
                            let lower = directive.firstToken.lowercased()
                            if lower == "yes" || lower == "true" {
                                resolvedForwardAgent = true
                            } else if lower == "no" || lower == "false" {
                                resolvedForwardAgent = false
                            }
                        }
                    default:
                        break
                    }
                }
            }
            entry.forwardAgent = resolvedForwardAgent ?? false
            entry.sourceFilePath = aliasSourceFiles[alias]
            entries.append(entry)
        }
        return entries
    }

    private static func collectBlocks(
        content: String,
        baseDirectory: URL?,
        currentFilePath: String?,
        depth: Int,
        maxIncludeDepth: Int,
        visitedFiles: inout Set<String>,
        orderedAliases: inout [String],
        aliasSet: inout Set<String>,
        aliasSourceFiles: inout [String: String],
        blocks: inout [HostBlock]
    ) {
        var currentBlockIndex: Int?
        var inMatchBlock = false

        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            let cleaned = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            guard let (rawKey, rawValue) = splitKeywordAndValue(cleaned) else { continue }
            let key = rawKey.lowercased()

            switch key {
            case "include":
                guard depth < maxIncludeDepth, let baseDir = baseDirectory else { continue }
                let patterns = splitShellTokens(rawValue)
                for pattern in patterns {
                    let resolvedURLs = expandIncludePattern(pattern, baseDirectory: baseDir)
                    for url in resolvedURLs {
                        let stdPath = url.standardizedFileURL.path
                        guard !visitedFiles.contains(stdPath),
                            let included = try? String(contentsOf: url, encoding: .utf8)
                        else { continue }
                        visitedFiles.insert(stdPath)
                        collectBlocks(
                            content: included,
                            baseDirectory: baseDir,
                            currentFilePath: stdPath,
                            depth: depth + 1,
                            maxIncludeDepth: maxIncludeDepth,
                            visitedFiles: &visitedFiles,
                            orderedAliases: &orderedAliases,
                            aliasSet: &aliasSet,
                            aliasSourceFiles: &aliasSourceFiles,
                            blocks: &blocks
                        )
                    }
                }
                // Include 文件内的 Host/Match 不应泄漏回父文件后续未声明 Host 的行
                currentBlockIndex = nil
                inMatchBlock = false

            case "match":
                inMatchBlock = true
                currentBlockIndex = nil

            case "host":
                inMatchBlock = false
                let tokens = splitShellTokens(rawValue)
                for token in tokens where isConcreteAlias(token) {
                    if !aliasSet.contains(token) {
                        aliasSet.insert(token)
                        orderedAliases.append(token)
                        if let currentFilePath {
                            aliasSourceFiles[token] = currentFilePath
                        }
                    }
                }
                if !tokens.isEmpty {
                    blocks.append(HostBlock(patterns: tokens, directives: []))
                    currentBlockIndex = blocks.count - 1
                } else {
                    currentBlockIndex = nil
                }

            default:
                guard !inMatchBlock, let idx = currentBlockIndex else { continue }
                let firstToken = splitShellTokens(rawValue).first ?? rawValue
                blocks[idx].directives.append((key: key, firstToken: firstToken, rawValue: rawValue))
            }
        }
    }

    private static func isConcreteAlias(_ token: String) -> Bool {
        !token.isEmpty && !token.contains("*") && !token.contains("?") && !token.hasPrefix("!") && !token.hasPrefix("-")
    }

    private static func hostMatchesPatterns(_ alias: String, patterns: [String]) -> Bool {
        var matchedPositive = false
        for pattern in patterns where !pattern.isEmpty {
            if pattern.hasPrefix("!") {
                let negated = String(pattern.dropFirst())
                if !negated.isEmpty && matchesWildcard(name: alias, pattern: negated) {
                    return false
                }
            } else if matchesWildcard(name: alias, pattern: pattern) {
                matchedPositive = true
            }
        }
        return matchedPositive
    }

    private static func stripComment(_ line: String) -> String {
        var result = ""
        var inSingle = false
        var inDouble = false
        for ch in line {
            if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if ch == "#" && !inSingle && !inDouble {
                break
            }
            result.append(ch)
        }
        return result
    }

    private static func splitKeywordAndValue(_ line: String) -> (String, String)? {
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch.isWhitespace || ch == "=" {
                break
            }
            idx = line.index(after: idx)
        }
        guard idx > line.startIndex, idx < line.endIndex else { return nil }
        let key = String(line[..<idx])
        var restIdx = idx
        while restIdx < line.endIndex && (line[restIdx].isWhitespace || line[restIdx] == "=") {
            restIdx = line.index(after: restIdx)
        }
        let val = String(line[restIdx...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !val.isEmpty else { return nil }
        return (key, val)
    }

    private static func splitShellTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes: Character?

        for ch in text {
            if let q = inQuotes {
                if ch == q {
                    inQuotes = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                inQuotes = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func expandIncludePattern(_ rawPattern: String, baseDirectory: URL) -> [URL] {
        let expanded = (rawPattern as NSString).expandingTildeInPath
        let fullPath: String
        if expanded.hasPrefix("/") {
            fullPath = expanded
        } else {
            fullPath = baseDirectory.appendingPathComponent(expanded).path
        }

        let fm = FileManager.default
        if !fullPath.contains("*") && !fullPath.contains("?") {
            let url = URL(fileURLWithPath: fullPath)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                return [url]
            }
            return []
        }

        let components = (fullPath as NSString).pathComponents
        let startURL: URL
        let remaining: [String]
        if components.first == "/" {
            startURL = URL(fileURLWithPath: "/", isDirectory: true)
            remaining = Array(components.dropFirst())
        } else {
            startURL = baseDirectory
            remaining = components
        }

        func walk(current: URL, parts: ArraySlice<String>) -> [URL] {
            guard let comp = parts.first else {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: current.path, isDirectory: &isDir), !isDir.boolValue {
                    return [current]
                }
                return []
            }
            let rest = parts.dropFirst()
            if !comp.contains("*") && !comp.contains("?") {
                let next = current.appendingPathComponent(comp)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: next.path, isDirectory: &isDir) else { return [] }
                if rest.isEmpty {
                    return isDir.boolValue ? [] : [next]
                }
                return isDir.boolValue ? walk(current: next, parts: rest) : []
            }

            guard
                let items = try? fm.contentsOfDirectory(
                    at: current,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                return []
            }
            let matched = items.filter { url in
                matchesWildcard(name: url.lastPathComponent, pattern: comp)
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }

            var results: [URL] = []
            for item in matched {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if rest.isEmpty {
                    if !isDir { results.append(item) }
                } else if isDir {
                    results.append(contentsOf: walk(current: item, parts: rest))
                }
            }
            return results
        }

        return walk(current: startURL, parts: remaining[...])
    }

    private static func matchesWildcard(name: String, pattern: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
            .replacingOccurrences(of: "\\?", with: ".")
        return name.range(of: "^\(escaped)$", options: .regularExpression) != nil
    }
}

// MARK: - SSH 连接目标与进程参数安全构建

public enum SSHLaunchTarget: Equatable, Hashable, Sendable {
    case savedServer(ServerConnectionConfig)
    case sshConfigHost(SSHConfigHostEntry)
    case tailscaleNode(TailscaleNode, username: String?, useTailscaleSSH: Bool)
    case quickConnect(host: String, port: Int, username: String, identityFile: String?, proxyJump: String?, remotePath: String?)

    public var displayName: String {
        switch self {
        case .savedServer(let cfg):
            return cfg.name.isEmpty ? cfg.host : cfg.name
        case .sshConfigHost(let entry):
            return entry.alias
        case .tailscaleNode(let node, _, _):
            return node.hostName
        case .quickConnect(let host, _, let user, _, _, _):
            return user.isEmpty ? host : "\(user)@\(host)"
        }
    }

    public var hostKey: String {
        switch self {
        case .savedServer(let cfg):
            return "srv:\(cfg.host.lowercased()):\(cfg.port)"
        case .sshConfigHost(let entry):
            return "cfg:\(entry.alias.lowercased())"
        case .tailscaleNode(let node, _, _):
            return "ts:\(node.id.lowercased())"
        case .quickConnect(let host, let port, _, _, _, _):
            return "quick:\(host.lowercased()):\(port)"
        }
    }

    public var effectiveHost: String {
        switch self {
        case .savedServer(let cfg): return cfg.host
        case .sshConfigHost(let entry): return entry.effectiveHost
        case .tailscaleNode(let node, _, _): return node.preferredConnectHost
        case .quickConnect(let host, _, _, _, _, _): return host
        }
    }

    public var effectivePort: Int {
        switch self {
        case .savedServer(let cfg): return cfg.port
        case .sshConfigHost(let entry): return entry.port ?? 22
        case .tailscaleNode: return 22
        case .quickConnect(_, let port, _, _, _, _): return port
        }
    }

    public var effectiveUsername: String {
        switch self {
        case .savedServer(let cfg): return cfg.username
        case .sshConfigHost(let entry): return entry.user ?? ""
        case .tailscaleNode(_, let username, _): return username ?? ""
        case .quickConnect(_, _, let username, _, _, _): return username
        }
    }

    /// 构造对应的 SFTP 浏览配置（用于 SSH 终端与 SFTP 文件窗格一键互跳）。
    public var sftpEquivalentConfig: ServerConnectionConfig? {
        switch self {
        case .savedServer(let cfg):
            guard cfg.kind == .ssh || cfg.kind == .sftp else { return nil }
            var copy = cfg
            copy.kind = .sftp
            if copy.basePath.isEmpty { copy.basePath = "/" }
            return copy
        case .sshConfigHost(let entry):
            return ServerConnectionConfig(
                name: entry.alias,
                kind: .sftp,
                host: entry.effectiveHost,
                port: entry.port ?? 22,
                username: entry.user ?? "",
                basePath: "/",
                useTLS: false,
                sshIdentityFile: entry.identityFile,
                proxyJump: entry.proxyJump
            )
        case .tailscaleNode(let node, let username, let useTS):
            return ServerConnectionConfig(
                name: node.hostName,
                kind: .sftp,
                host: node.preferredConnectHost,
                port: 22,
                username: username ?? "",
                basePath: "/",
                useTLS: false,
                useTailscaleSSH: useTS
            )
        case .quickConnect(let host, let port, let username, let key, let jump, let remotePath):
            let path = (remotePath?.isEmpty == false) ? remotePath! : "/"
            return ServerConnectionConfig(
                name: host,
                kind: .sftp,
                host: host,
                port: port,
                username: username,
                basePath: path,
                useTLS: false,
                sshIdentityFile: key,
                proxyJump: jump
            )
        }
    }
}

public struct SSHProcessSpec: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]
    public let displayTitle: String
    public let badgeText: String
    public let scopeKey: String
    public let sftpConfig: ServerConnectionConfig?
    public let target: SSHLaunchTarget

    public var externalCommandLine: String {
        let all = [executable] + arguments
        return all.map { QuickLaunchService.shellQuote($0) }.joined(separator: " ")
    }
}

public enum SSHConnectionService {

    public static func validateToken(_ raw: String, fieldName: String, allowAt: Bool = false) -> Result<String, FileOpError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(FileOpError(message: "\(fieldName)不能为空"))
        }
        guard !trimmed.hasPrefix("-") else {
            return .failure(FileOpError(message: "\(fieldName)不能以 '-' 开头"))
        }
        let hasInvalid = trimmed.contains { ch in
            ch.isNewline || ch.isWhitespace || ch == "\0" || (!allowAt && ch == "@")
        }
        guard !hasInvalid else {
            return .failure(FileOpError(message: "\(fieldName)包含非法字符或空白"))
        }
        return .success(trimmed)
    }

    public static func parseQuickConnectSpec(_ raw: String, defaultPort: Int = 22) -> (username: String, host: String, port: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var working = trimmed
        if working.lowercased().hasPrefix("ssh://") {
            working = String(working.dropFirst(6))
        }
        if let slashIdx = working.firstIndex(of: "/") {
            working = String(working[..<slashIdx])
        }

        var username = ""
        if let atIdx = working.firstIndex(of: "@") {
            username = String(working[..<atIdx])
            working = String(working[working.index(after: atIdx)...])
        }

        var host = working
        var port = defaultPort
        // 处理 IPv6 [::1]:2222 或常规 host:2222
        if host.hasPrefix("[") {
            guard let closeIdx = host.firstIndex(of: "]") else { return nil }
            let inner = String(host[host.index(after: host.startIndex)..<closeIdx])
            let after = host[host.index(after: closeIdx)...]
            host = inner
            if !after.isEmpty {
                guard after.hasPrefix(":") else { return nil }
                let portStr = after.dropFirst()
                guard !portStr.isEmpty,
                    let parsedPort = Int(portStr),
                    (1...65535).contains(parsedPort)
                else {
                    return nil
                }
                port = parsedPort
            }
        } else if host.contains("]") {
            return nil
        } else if let colonIdx = host.lastIndex(of: ":"),
            host.firstIndex(of: ":") == colonIdx
        {
            let portStr = host[host.index(after: colonIdx)...]
            guard !portStr.isEmpty,
                let parsedPort = Int(portStr),
                (1...65535).contains(parsedPort)
            else {
                return nil
            }
            port = parsedPort
            host = String(host[..<colonIdx])
        }

        guard !host.isEmpty else { return nil }
        return (username, host, port)
    }

    public static func buildLaunchSpec(
        for target: SSHLaunchTarget,
        initialRemotePath: String? = nil,
        tailscaleCLIPath: String? = nil,
        fallbackUsername: String = "",
        tailscaleDialRoute: TailscaleDialRoute? = nil
    ) -> Result<SSHProcessSpec, FileOpError> {
        let cleanFallbackUser = fallbackUsername.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Tailscale SSH 原生通道（无嵌入式 DialRoute 且无自定义端口/跳板机/私钥时走系统 `tailscale ssh`）
        let tsSSHSavedServer: ServerConnectionConfig? = {
            if case .savedServer(let cfg) = target,
                cfg.useTailscaleSSH,
                cfg.port == 22,
                (cfg.sshIdentityFile ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                (cfg.proxyJump ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return cfg
            }
            return nil
        }()

        if tailscaleDialRoute == nil,
            let tsCLI = tailscaleCLIPath ?? TailscaleService.discoverCLIPath()
        {
            if case .tailscaleNode(let node, let explicitUser, let useTailscaleSSH) = target,
                useTailscaleSSH
            {
                let rawHost = node.preferredConnectHost
                let host: String
                switch validateToken(rawHost, fieldName: "Tailscale 主机") {
                case .success(let v): host = v
                case .failure(let err): return .failure(err)
                }

                let effectiveUser =
                    (explicitUser?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (cleanFallbackUser.isEmpty ? nil : cleanFallbackUser)
                let destSpec: String
                if let effectiveUser {
                    switch validateToken(effectiveUser, fieldName: "SSH 用户名") {
                    case .success(let u): destSpec = "\(u)@\(host)"
                    case .failure(let err): return .failure(err)
                    }
                } else {
                    destSpec = host
                }

                var args = ["ssh", destSpec]
                if let remoteCmd = makeInitialDirectoryCommand(remotePath: initialRemotePath) {
                    args.append(remoteCmd)
                }
                var sftpConfig = target.sftpEquivalentConfig
                if let effectiveUser, var cfg = sftpConfig, cfg.username.isEmpty {
                    cfg.username = effectiveUser
                    sftpConfig = cfg
                }
                return .success(
                    SSHProcessSpec(
                        executable: tsCLI,
                        arguments: args,
                        displayTitle: node.hostName,
                        badgeText: "TS-SSH",
                        scopeKey: "tailscale:\(node.hostName.lowercased())",
                        sftpConfig: sftpConfig,
                        target: target
                    ))
            }

            if let srv = tsSSHSavedServer {
                let host: String
                switch validateToken(srv.host, fieldName: "Tailscale 主机") {
                case .success(let v): host = v
                case .failure(let err): return .failure(err)
                }
                let explicit = srv.username.trimmingCharacters(in: .whitespacesAndNewlines)
                let effectiveUser = explicit.isEmpty ? (cleanFallbackUser.isEmpty ? nil : cleanFallbackUser) : explicit
                let destSpec: String
                if let effectiveUser {
                    switch validateToken(effectiveUser, fieldName: "SSH 用户名") {
                    case .success(let u): destSpec = "\(u)@\(host)"
                    case .failure(let err): return .failure(err)
                    }
                } else {
                    destSpec = host
                }

                var args = ["ssh", destSpec]
                if let remoteCmd = makeInitialDirectoryCommand(remotePath: initialRemotePath) {
                    args.append(remoteCmd)
                }
                var sftpConfig = target.sftpEquivalentConfig
                if let effectiveUser, var cfg = sftpConfig, cfg.username.isEmpty {
                    cfg.username = effectiveUser
                    sftpConfig = cfg
                }
                return .success(
                    SSHProcessSpec(
                        executable: tsCLI,
                        arguments: args,
                        displayTitle: srv.name.isEmpty ? srv.host : srv.name,
                        badgeText: "TS-SSH",
                        scopeKey: "tailscale:\(srv.host.lowercased())",
                        sftpConfig: sftpConfig,
                        target: target
                    ))
            }
        }

        // 2. ~/.ssh/config 主机别名（直接传给 OpenSSH 保留完整 config 指令）
        if case .sshConfigHost(let entry) = target {
            let alias: String
            switch validateToken(entry.alias, fieldName: "SSH 主机别名") {
            case .success(let v): alias = v
            case .failure(let err): return .failure(err)
            }

            var args: [String] = [
                "-o", "ServerAliveInterval=30",
                "-o", "ServerAliveCountMax=3",
                "-o", "StrictHostKeyChecking=accept-new",
            ]
            if let remoteCmd = makeInitialDirectoryCommand(remotePath: initialRemotePath) {
                args.append(contentsOf: ["-t", "--", alias, remoteCmd])
            } else {
                args.append(contentsOf: ["--", alias])
            }
            var sftpConfig = target.sftpEquivalentConfig
            if !cleanFallbackUser.isEmpty, var cfg = sftpConfig, cfg.username.isEmpty {
                cfg.username = cleanFallbackUser
                sftpConfig = cfg
            }
            return .success(
                SSHProcessSpec(
                    executable: "/usr/bin/ssh",
                    arguments: args,
                    displayTitle: entry.alias,
                    badgeText: "SSH",
                    scopeKey: "ssh:\(alias.lowercased())",
                    sftpConfig: sftpConfig,
                    target: target
                ))
        }

        // 3. 标准 OpenSSH（已保存服务器 / Tailscale OpenSSH / 快速连接）
        let rawHost: String
        let port: Int
        let explicitUser: String
        let identityFile: String?
        let proxyJump: String?
        let title: String

        switch target {
        case .savedServer(let cfg):
            rawHost = cfg.host
            port = cfg.port
            explicitUser = cfg.username
            identityFile = cfg.sshIdentityFile
            proxyJump = cfg.proxyJump
            title = cfg.name.isEmpty ? cfg.host : cfg.name
        case .tailscaleNode(let node, let user, _):
            rawHost = node.preferredConnectHost
            port = 22
            explicitUser = user ?? ""
            identityFile = nil
            proxyJump = nil
            title = node.hostName
        case .quickConnect(let host, let p, let user, let key, let jump, _):
            rawHost = host
            port = p
            explicitUser = user
            identityFile = key
            proxyJump = jump
            title = user.isEmpty ? host : "\(user)@\(host)"
        case .sshConfigHost:
            return .failure(FileOpError(message: "内部状态错误"))
        }

        let host: String
        switch validateToken(rawHost, fieldName: "SSH 主机地址") {
        case .success(let v): host = v
        case .failure(let err): return .failure(err)
        }
        guard (1...65535).contains(port) else {
            return .failure(FileOpError(message: "无效的 SSH 端口号：\(port)"))
        }

        let userCandidate = explicitUser.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedUser = userCandidate.isEmpty ? cleanFallbackUser : userCandidate
        let destSpec: String
        if !resolvedUser.isEmpty {
            switch validateToken(resolvedUser, fieldName: "SSH 用户名") {
            case .success(let u): destSpec = "\(u)@\(host)"
            case .failure(let err): return .failure(err)
            }
        } else {
            destSpec = host
        }

        var args: [String] = [
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            "-o", "StrictHostKeyChecking=accept-new",
        ]
        if port != 22 {
            args.append(contentsOf: ["-p", "\(port)"])
        }
        if let rawKey = identityFile?.trimmingCharacters(in: .whitespacesAndNewlines), !rawKey.isEmpty {
            let expandedKey = (rawKey as NSString).expandingTildeInPath
            guard !expandedKey.hasPrefix("-"),
                !expandedKey.contains(where: { $0.isNewline || $0 == "\0" })
            else {
                return .failure(FileOpError(message: "无效的 SSH 私钥路径"))
            }
            args.append(contentsOf: ["-i", expandedKey, "-o", "IdentitiesOnly=yes"])
        }
        if let rawJump = proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines), !rawJump.isEmpty {
            switch validateToken(rawJump, fieldName: "ProxyJump 跳板机", allowAt: true) {
            case .success(let jump): args.append(contentsOf: ["-J", jump])
            case .failure(let err): return .failure(err)
            }
        } else if let tailscaleDialRoute {
            args.append(contentsOf: ["-o", "ProxyCommand=\(tailscaleDialRoute.openSSHProxyCommand)"])
        }

        if let remoteCmd = makeInitialDirectoryCommand(remotePath: initialRemotePath) {
            args.append(contentsOf: ["-t", "--", destSpec, remoteCmd])
        } else {
            args.append(contentsOf: ["--", destSpec])
        }

        var sftpConfig = target.sftpEquivalentConfig
        if !resolvedUser.isEmpty, var cfg = sftpConfig, cfg.username.isEmpty {
            cfg.username = resolvedUser
            sftpConfig = cfg
        }

        let badge: String
        if tailscaleDialRoute != nil {
            badge = "TS"
        } else {
            badge = "SSH"
        }

        return .success(
            SSHProcessSpec(
                executable: "/usr/bin/ssh",
                arguments: args,
                displayTitle: title,
                badgeText: badge,
                scopeKey: "ssh:\(host.lowercased()):\(port)",
                sftpConfig: sftpConfig,
                target: target
            ))
    }

    private static func makeInitialDirectoryCommand(remotePath: String?) -> String? {
        guard let raw = remotePath?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            raw != "/",
            raw != "~",
            raw != "~/",
            !raw.contains("\n"),
            !raw.contains("\r"),
            !raw.contains("\0")
        else {
            return nil
        }
        if raw.hasPrefix("~/") {
            let suffix = String(raw.dropFirst(2))
            guard !suffix.isEmpty else { return nil }
            let quoted = QuickLaunchService.shellQuote(suffix)
            return "cd ~/\(quoted) 2>/dev/null; exec ${SHELL:-/bin/sh} -l"
        }
        let quoted = QuickLaunchService.shellQuote(raw)
        return "cd \(quoted) 2>/dev/null; exec ${SHELL:-/bin/sh} -l"
    }
}
