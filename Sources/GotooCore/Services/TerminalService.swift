import AppKit
import Foundation
import GotooAI

/// 调用终端的默认呈现与执行模式。
public enum TerminalLaunchMode: String, CaseIterable, LegacyRawValueDecodable {
    case embedded
    case externalApp
    case customCommand

    public static let legacyRawValues: [String: Self] = [
        "内置右栏终端": .embedded,
        "外部终端应用": .externalApp,
        "自定义命令": .customCommand,
    ]

    public var localizedTitle: String {
        switch self {
        case .embedded: return GotooL10n.text("enum.terminalLaunchMode.embedded", defaultValue: "Embedded Right-Panel Terminal")
        case .externalApp: return GotooL10n.text("enum.terminalLaunchMode.externalApp", defaultValue: "External Terminal App")
        case .customCommand: return GotooL10n.text("enum.terminalLaunchMode.customCommand", defaultValue: "Custom Command")
        }
    }
}

/// 主窗口右侧栏当前展示模式。
public enum RightPanelMode: String, CaseIterable, LegacyRawValueDecodable {
    case preview
    case terminal
    case plugin

    public static let legacyRawValues: [String: Self] = [
        "检查器": .preview,
        "终端": .terminal,
        "插件": .plugin,
    ]

    public var localizedTitle: String {
        switch self {
        case .preview: return GotooL10n.text("enum.rightPanelMode.preview", defaultValue: "Inspector")
        case .terminal: return GotooL10n.text("enum.rightPanelMode.terminal", defaultValue: "Terminal")
        case .plugin: return GotooL10n.text("enum.rightPanelMode.plugin", defaultValue: "Plugin")
        }
    }
}

/// 外部终端启动计划（可纯函数构造与单元测试）。
public enum TerminalLaunchPlan: Equatable, Sendable {
    case openApp(appURL: URL, folder: URL)
    case runProcess(executable: String, arguments: [String], workingDirectory: URL, displayName: String)
    case runShellCommand(command: String, workingDirectory: URL)
}

/// 终端发现、Shell 探测、路径参数适配与外部终端启动服务。
public enum TerminalService {

    public static let systemDefaultTerminalPath = "/System/Applications/Utilities/Terminal.app"

    private static let candidateTerminalApps: [(name: String, path: String)] = [
        ("Terminal.app (系统默认)", systemDefaultTerminalPath),
        ("iTerm2", "/Applications/iTerm.app"),
        ("Warp", "/Applications/Warp.app"),
        ("Ghostty", "/Applications/Ghostty.app"),
        ("WezTerm", "/Applications/WezTerm.app"),
        ("Alacritty", "/Applications/Alacritty.app"),
        ("Kitty", "/Applications/kitty.app"),
        ("Hyper", "/Applications/Hyper.app"),
        ("Tabby", "/Applications/Tabby.app"),
    ]

    public static func displayNameForApp(at path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? url.lastPathComponent : base
    }

    public static func installedTerminalApps(including customPath: String? = nil) -> [(name: String, path: String)] {
        let fm = FileManager.default
        var list = candidateTerminalApps.filter { fm.fileExists(atPath: $0.path) }
        if list.isEmpty {
            list.append(("Terminal.app (系统默认)", systemDefaultTerminalPath))
        }
        if let customPath {
            let expanded = (customPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            if !expanded.isEmpty,
                fm.fileExists(atPath: expanded),
                !list.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == URL(fileURLWithPath: expanded).standardizedFileURL.path })
            {
                list.append(("\(displayNameForApp(at: expanded)) (自定义)", expanded))
            }
        }
        return list
    }

    private static let builtInAllowlistedShellPaths: [String] = [
        "/bin/zsh",
        "/bin/bash",
        "/bin/sh",
    ]

    private static let standardShellCandidates: [(name: String, path: String)] = [
        ("zsh (/bin/zsh)", "/bin/zsh"),
        ("bash (/bin/bash)", "/bin/bash"),
        ("zsh (Homebrew)", "/opt/homebrew/bin/zsh"),
        ("fish (Homebrew)", "/opt/homebrew/bin/fish"),
        ("fish (/usr/local)", "/usr/local/bin/fish"),
        ("Nushell (Homebrew)", "/opt/homebrew/bin/nu"),
    ]

    public static func availableShells() -> [(name: String, path: String)] {
        let fm = FileManager.default
        var result: [(name: String, path: String)] = [("跟随系统 ($SHELL)", "")]
        var seen = Set<String>()

        var candidates: [(String, String)] = []
        if let envShell = ProcessInfo.processInfo.environment["SHELL"], !envShell.isEmpty {
            candidates.append(("\(URL(fileURLWithPath: envShell).lastPathComponent) (系统 $SHELL)", envShell))
        }
        candidates.append(contentsOf: standardShellCandidates)

        for (label, path) in candidates {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard fm.isExecutableFile(atPath: std), !seen.contains(std) else { continue }
            seen.insert(std)
            result.append((label, std))
        }
        return result
    }

    private static func etcShellsPaths() -> [String] {
        guard let content = try? String(contentsOfFile: "/etc/shells", encoding: .utf8) else {
            return []
        }
        return content.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), line.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: line).standardizedFileURL.path
        }
    }

    private static func allowlistedShellPaths() -> [String] {
        var paths: [String] = []
        var seen = Set<String>()
        let allCandidates =
            builtInAllowlistedShellPaths
            + availableShells().map(\.path).filter { !$0.isEmpty }
            + etcShellsPaths()
        for path in allCandidates {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            if seen.insert(std).inserted {
                paths.append(std)
            }
        }
        return paths
    }

    private static func isExecutableRegularFile(atPath path: String) -> Bool {
        let fm = FileManager.default
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        guard let attrs = try? fm.attributesOfItem(atPath: resolvedPath),
            (attrs[.type] as? FileAttributeType) == .typeRegular
        else {
            return false
        }
        return fm.isExecutableFile(atPath: resolvedPath)
    }

    private static func validatedConfiguredShellPath(_ rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            !trimmed.contains("\0"),
            !containsASCIIControlCharacters(trimmed),
            trimmed.hasPrefix("/")
        else {
            return nil
        }
        let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        let canonical = URL(fileURLWithPath: standardized).resolvingSymlinksInPath().standardizedFileURL.path
        guard isExecutableRegularFile(atPath: canonical) else { return nil }

        for entry in allowlistedShellPaths() {
            let entryStd = URL(fileURLWithPath: entry).standardizedFileURL.path
            let entryCanonical = URL(fileURLWithPath: entryStd).resolvingSymlinksInPath().standardizedFileURL.path
            if standardized == entryStd && canonical == entryCanonical {
                return canonical
            }
        }
        return nil
    }

    public static func isAllowlistedShellPath(_ rawPath: String) -> Bool {
        validatedConfiguredShellPath(rawPath) != nil
    }

    public static func resolvedShellPath(configured: String) -> String {
        let fm = FileManager.default
        if let validated = validatedConfiguredShellPath(configured) {
            return validated
        }
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
            !envShell.isEmpty,
            fm.isExecutableFile(atPath: envShell)
        {
            return envShell
        }
        if fm.isExecutableFile(atPath: "/bin/zsh") {
            return "/bin/zsh"
        }
        return "/bin/sh"
    }

    /// 检测字符串是否包含 ASCII 控制字符（`0x00...0x1F` 或 `0x7F`），防止向 PTY 注入中断/换行/转义序列。
    public static func containsASCIIControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func normalizedShellName(from shellPath: String) -> String {
        let raw = URL(fileURLWithPath: shellPath).lastPathComponent.lowercased()
        return raw.hasPrefix("-") ? String(raw.dropFirst()) : raw
    }

    /// 面向交互式 PTY 的 Shell 感知路径转义：包含任意 ASCII 控制字符时返回 `nil` 拒绝注入。
    public static func shellQuoteForPTY(_ path: String, shellPath: String) -> String? {
        guard !containsASCIIControlCharacters(path) else { return nil }
        switch normalizedShellName(from: shellPath) {
        case "fish":
            let escaped =
                path
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            return "'\(escaped)'"
        case "nu":
            let escaped =
                path
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        default:
            return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }

    /// 生成面向指定 Shell 的安全 `cd` PTY 命令（POSIX/fish 使用 `cd --`，nu 使用 `cd`）；路径含控制字符时返回 `nil`。
    public static func safeChangeDirectoryCommand(for directoryPath: String, shellPath: String) -> String? {
        guard let quoted = shellQuoteForPTY(directoryPath, shellPath: shellPath) else { return nil }
        switch normalizedShellName(from: shellPath) {
        case "nu":
            return " cd \(quoted)\r"
        default:
            return " cd -- \(quoted)\r"
        }
    }

    /// Builds a shell-quoted PTY command to change to `workingDirectory` and run an allowlisted `binaryPath`.
    /// Returns `nil` if either path contains ASCII control characters.
    public static func safeAgentLaunchCommand(
        binaryPath: String,
        workingDirectory: String,
        shellPath: String
    ) -> String? {
        guard let quotedDir = shellQuoteForPTY(workingDirectory, shellPath: shellPath),
            let quotedBin = shellQuoteForPTY(binaryPath, shellPath: shellPath)
        else {
            return nil
        }
        switch normalizedShellName(from: shellPath) {
        case "nu":
            return " cd \(quotedDir); ^\(quotedBin)\r"
        case "fish":
            return " cd -- \(quotedDir); and \(quotedBin)\r"
        default:
            return " cd -- \(quotedDir) && \(quotedBin)\r"
        }
    }

    /// Launches an allowlisted CLI executable in an external terminal app at `workingDirectory`.
    @MainActor
    public static func launchExternalCommand(
        executablePath: String,
        workingDirectory: URL,
        settings: UserSettings,
        displayTitle: String,
        forceAppPath: String? = nil
    ) -> Result<String, FileOpError> {
        guard let quotedDir = shellQuoteForPTY(workingDirectory.path, shellPath: "/bin/zsh"),
            let quotedBin = shellQuoteForPTY(executablePath, shellPath: "/bin/zsh")
        else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "plugin.agents.error.unsafeLaunchPath",
                        defaultValue: "Working directory or executable path contains unsafe control characters"
                    )
                )
            )
        }

        let fm = FileManager.default
        let resolvedAppPath: String
        if let forceAppPath {
            let expanded = (forceAppPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            resolvedAppPath = fm.fileExists(atPath: expanded) ? expanded : systemDefaultTerminalPath
        } else {
            let expanded = (settings.customTerminalApp.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            resolvedAppPath = (!expanded.isEmpty && fm.fileExists(atPath: expanded)) ? expanded : systemDefaultTerminalPath
        }

        let appURL = URL(fileURLWithPath: resolvedAppPath)
        let lowerName = appURL.lastPathComponent.lowercased()
        let terminalName = displayNameForApp(at: resolvedAppPath)

        if lowerName.contains("alacritty") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-na", resolvedAppPath, "--args", "--working-directory", workingDirectory.path, "-e", executablePath]
            process.currentDirectoryURL = workingDirectory
            do {
                try process.run()
                return .success(
                    String(
                        format: GotooL10n.text(
                            "plugin.agents.status.launchedInTerminal",
                            defaultValue: "Started %@ in %@"
                        ),
                        displayTitle,
                        terminalName
                    )
                )
            } catch {
                return .failure(FileOpError.from(error, action: displayTitle))
            }
        }

        if lowerName.contains("kitty") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-na", resolvedAppPath, "--args", "--directory", workingDirectory.path, executablePath]
            process.currentDirectoryURL = workingDirectory
            do {
                try process.run()
                return .success(
                    String(
                        format: GotooL10n.text(
                            "plugin.agents.status.launchedInTerminal",
                            defaultValue: "Started %@ in %@"
                        ),
                        displayTitle,
                        terminalName
                    )
                )
            } catch {
                return .failure(FileOpError.from(error, action: displayTitle))
            }
        }

        if lowerName.contains("wezterm") {
            let cliURL = appURL.appendingPathComponent("Contents/MacOS/wezterm")
            if fm.isExecutableFile(atPath: cliURL.path) {
                let process = Process()
                process.executableURL = cliURL
                process.arguments = ["start", "--cwd", workingDirectory.path, "--", executablePath]
                process.currentDirectoryURL = workingDirectory
                do {
                    try process.run()
                    return .success(
                        String(
                            format: GotooL10n.text(
                                "plugin.agents.status.launchedInTerminal",
                                defaultValue: "Started %@ in %@"
                            ),
                            displayTitle,
                            terminalName
                        )
                    )
                } catch {
                    return .failure(FileOpError.from(error, action: displayTitle))
                }
            }
        }

        let tmpDir = fm.temporaryDirectory.appendingPathComponent("GotooAgentLaunch", isDirectory: true)
        do {
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let scriptURL = tmpDir.appendingPathComponent("agent-\(UUID().uuidString.prefix(8)).command")
            let content = """
                #!/bin/zsh
                cd -- \(quotedDir) || exit 1
                exec \(quotedBin)
                """
            try content.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([scriptURL], withApplicationAt: appURL, configuration: cfg)
            return .success(
                String(
                    format: GotooL10n.text(
                        "plugin.agents.status.launchedInTerminal",
                        defaultValue: "Started %@ in %@"
                    ),
                    displayTitle,
                    terminalName
                )
            )
        } catch {
            return .failure(FileOpError.from(error, action: displayTitle))
        }
    }

    public static func buildCustomCommand(template: String, folder: URL) -> String {
        QuickLaunchService.expandVariables(
            template.trimmingCharacters(in: .whitespacesAndNewlines),
            folder: folder,
            selection: [],
            stash: [],
            shellEscape: true
        )
    }

    public static func buildExternalLaunchPlan(
        for folder: URL,
        settings: UserSettings
    ) -> Result<TerminalLaunchPlan, FileOpError> {
        let targetDir = folder.isFileURL ? folder.standardizedFileURL : folder
        if settings.terminalLaunchMode == .customCommand {
            let raw = settings.customTerminalCommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else {
                return .failure(FileOpError(message: "未配置自定义终端命令，请先在「偏好设置 → 文件行为」填写命令模板"))
            }
            let cmd = buildCustomCommand(template: raw, folder: targetDir)
            return .success(.runShellCommand(command: cmd, workingDirectory: targetDir))
        }

        let fm = FileManager.default
        let configuredExpanded = (settings.customTerminalApp.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let resolvedPath: String
        if !configuredExpanded.isEmpty && fm.fileExists(atPath: configuredExpanded) {
            resolvedPath = configuredExpanded
        } else {
            resolvedPath = systemDefaultTerminalPath
        }

        let appURL = URL(fileURLWithPath: resolvedPath)
        let lowerName = appURL.lastPathComponent.lowercased()
        let displayName = displayNameForApp(at: resolvedPath)

        if lowerName.contains("alacritty") {
            return .success(
                .runProcess(
                    executable: "/usr/bin/open",
                    arguments: ["-na", resolvedPath, "--args", "--working-directory", targetDir.path],
                    workingDirectory: targetDir,
                    displayName: displayName
                ))
        }

        if lowerName.contains("kitty") {
            return .success(
                .runProcess(
                    executable: "/usr/bin/open",
                    arguments: ["-na", resolvedPath, "--args", "--directory", targetDir.path],
                    workingDirectory: targetDir,
                    displayName: displayName
                ))
        }

        if lowerName.contains("wezterm") {
            let cliURL = appURL.appendingPathComponent("Contents/MacOS/wezterm")
            if fm.isExecutableFile(atPath: cliURL.path) {
                return .success(
                    .runProcess(
                        executable: cliURL.path,
                        arguments: ["start", "--cwd", targetDir.path],
                        workingDirectory: targetDir,
                        displayName: displayName
                    ))
            }
        }

        return .success(.openApp(appURL: appURL, folder: targetDir))
    }

    @MainActor
    public static func launchExternal(
        at folder: URL,
        settings: UserSettings,
        forceAppPath: String? = nil
    ) -> Result<String, FileOpError> {
        var effectiveSettings = settings
        if let forceAppPath {
            effectiveSettings.terminalLaunchMode = .externalApp
            effectiveSettings.customTerminalApp = forceAppPath
        } else if effectiveSettings.terminalLaunchMode == .embedded {
            effectiveSettings.terminalLaunchMode = .externalApp
        }

        switch buildExternalLaunchPlan(for: folder, settings: effectiveSettings) {
        case .failure(let err):
            return .failure(err)
        case .success(let plan):
            let folderName = folder.lastPathComponent.isEmpty ? folder.path : folder.lastPathComponent
            switch plan {
            case .openApp(let appURL, let dir):
                let cfg = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.open([dir], withApplicationAt: appURL, configuration: cfg)
                return .success("已在 \(displayNameForApp(at: appURL.path)) 中打开 \(folderName)")

            case .runProcess(let executable, let arguments, let workingDirectory, let displayName):
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.currentDirectoryURL = workingDirectory
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    return .success("已在 \(displayName) 中打开 \(folderName)")
                } catch {
                    return .failure(FileOpError.from(error, action: "启动 \(displayName)"))
                }

            case .runShellCommand(let command, let workingDirectory):
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                process.arguments = ["-lc", command]
                process.currentDirectoryURL = workingDirectory
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    return .success("已执行自定义终端命令（\(folderName)）")
                } catch {
                    return .failure(FileOpError.from(error, action: "执行自定义终端命令"))
                }
            }
        }
    }

    @MainActor
    public static func launchExternalSSH(
        spec: SSHProcessSpec,
        settings: UserSettings,
        forceAppPath: String? = nil
    ) -> Result<String, FileOpError> {
        let fm = FileManager.default
        let resolvedAppPath: String
        if let forceAppPath {
            let expanded = (forceAppPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            resolvedAppPath = fm.fileExists(atPath: expanded) ? expanded : systemDefaultTerminalPath
        } else {
            let expanded = (settings.customTerminalApp.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            resolvedAppPath = (!expanded.isEmpty && fm.fileExists(atPath: expanded)) ? expanded : systemDefaultTerminalPath
        }

        let appURL = URL(fileURLWithPath: resolvedAppPath)
        let lowerName = appURL.lastPathComponent.lowercased()
        let displayName = displayNameForApp(at: resolvedAppPath)
        let homeDir = fm.homeDirectoryForCurrentUser

        if lowerName.contains("alacritty") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-na", resolvedAppPath, "--args", "-e", spec.executable] + spec.arguments
            process.currentDirectoryURL = homeDir
            try? process.run()
            return .success("已在 \(displayName) 中启动 SSH：\(spec.displayTitle)")
        }

        if lowerName.contains("kitty") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-na", resolvedAppPath, "--args", spec.executable] + spec.arguments
            process.currentDirectoryURL = homeDir
            try? process.run()
            return .success("已在 \(displayName) 中启动 SSH：\(spec.displayTitle)")
        }

        if lowerName.contains("wezterm") {
            let cliURL = appURL.appendingPathComponent("Contents/MacOS/wezterm")
            if fm.isExecutableFile(atPath: cliURL.path) {
                let process = Process()
                process.executableURL = cliURL
                process.arguments = ["start", "--", spec.executable] + spec.arguments
                process.currentDirectoryURL = homeDir
                try? process.run()
                return .success("已在 \(displayName) 中启动 SSH：\(spec.displayTitle)")
            }
        }

        // 通用可靠方案：生成独立 0700 .command 引导脚本交由目标终端应用打开，无 AppleScript 权限阻塞
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("GotooSSHLaunch", isDirectory: true)
        do {
            try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let scriptURL = tmpDir.appendingPathComponent("ssh-\(UUID().uuidString.prefix(8)).command")
            let content = """
                #!/bin/zsh
                clear
                exec \(spec.externalCommandLine)
                """
            try content.write(to: scriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([scriptURL], withApplicationAt: appURL, configuration: cfg)
            return .success("已在 \(displayName) 中打开 SSH：\(spec.displayTitle)")
        } catch {
            return .failure(FileOpError.from(error, action: "在外部终端启动远程连接"))
        }
    }
}
