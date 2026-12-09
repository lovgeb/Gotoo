import AppKit
import Foundation

/// 调用终端的默认呈现与执行模式。
public enum TerminalLaunchMode: String, CaseIterable, Codable, Sendable {
    case embedded = "内置右栏终端"
    case externalApp = "外部终端应用"
    case customCommand = "自定义命令"
}

/// 主窗口右侧栏当前展示模式。
public enum RightPanelMode: String, CaseIterable, Codable, Sendable {
    case preview = "检查器"
    case terminal = "终端"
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
               !list.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == URL(fileURLWithPath: expanded).standardizedFileURL.path }) {
                list.append(("\(displayNameForApp(at: expanded)) (自定义)", expanded))
            }
        }
        return list
    }

    public static func availableShells() -> [(name: String, path: String)] {
        let fm = FileManager.default
        var result: [(name: String, path: String)] = [("跟随系统 ($SHELL)", "")]
        var seen = Set<String>()

        var candidates: [(String, String)] = []
        if let envShell = ProcessInfo.processInfo.environment["SHELL"], !envShell.isEmpty {
            candidates.append(("\(URL(fileURLWithPath: envShell).lastPathComponent) (系统 $SHELL)", envShell))
        }
        candidates.append(contentsOf: [
            ("zsh (/bin/zsh)", "/bin/zsh"),
            ("bash (/bin/bash)", "/bin/bash"),
            ("zsh (Homebrew)", "/opt/homebrew/bin/zsh"),
            ("fish (Homebrew)", "/opt/homebrew/bin/fish"),
            ("fish (/usr/local)", "/usr/local/bin/fish"),
            ("Nushell (Homebrew)", "/opt/homebrew/bin/nu"),
        ])

        for (label, path) in candidates {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard fm.isExecutableFile(atPath: std), !seen.contains(std) else { continue }
            seen.insert(std)
            result.append((label, std))
        }
        return result
    }

    public static func resolvedShellPath(configured: String) -> String {
        let fm = FileManager.default
        let trimmed = (configured.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if !trimmed.isEmpty, fm.isExecutableFile(atPath: trimmed) {
            return trimmed
        }
        if let envShell = ProcessInfo.processInfo.environment["SHELL"],
           !envShell.isEmpty,
           fm.isExecutableFile(atPath: envShell) {
            return envShell
        }
        if fm.isExecutableFile(atPath: "/bin/zsh") {
            return "/bin/zsh"
        }
        return "/bin/sh"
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
            return .success(.runProcess(
                executable: "/usr/bin/open",
                arguments: ["-na", resolvedPath, "--args", "--working-directory", targetDir.path],
                workingDirectory: targetDir,
                displayName: displayName
            ))
        }

        if lowerName.contains("kitty") {
            return .success(.runProcess(
                executable: "/usr/bin/open",
                arguments: ["-na", resolvedPath, "--args", "--directory", targetDir.path],
                workingDirectory: targetDir,
                displayName: displayName
            ))
        }

        if lowerName.contains("wezterm") {
            let cliURL = appURL.appendingPathComponent("Contents/MacOS/wezterm")
            if fm.isExecutableFile(atPath: cliURL.path) {
                return .success(.runProcess(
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
                    return .failure(FileOpError(message: "启动 \(displayName) 失败：\(error.localizedDescription)"))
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
                    return .failure(FileOpError(message: "执行自定义终端命令失败：\(error.localizedDescription)"))
                }
            }
        }
    }
}
