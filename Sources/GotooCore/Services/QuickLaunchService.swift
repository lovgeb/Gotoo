import AppKit
import Foundation

/// 编辑器探测与「快捷启动」引擎（应用启动 + 命令行脚本 + 上下文变量替换）。
public enum QuickLaunchService {

    private static let candidateEditors: [(name: String, path: String)] = [
        ("Cursor", "/Applications/Cursor.app"),
        ("Visual Studio Code", "/Applications/Visual Studio Code.app"),
        ("Zed", "/Applications/Zed.app"),
        ("Xcode", "/Applications/Xcode.app"),
        ("Nova", "/Applications/Nova.app"),
        ("Sublime Text", "/Applications/Sublime Text.app"),
        ("CotEditor", "/Applications/CotEditor.app"),
        ("BBEdit", "/Applications/BBEdit.app"),
        ("文本编辑 (TextEdit)", "/System/Applications/TextEdit.app"),
    ]

    public static func detectInstalledEditors() -> [(name: String, path: String)] {
        let fm = FileManager.default
        var found = candidateEditors.filter { fm.fileExists(atPath: $0.path) }
        if found.isEmpty {
            found.append(("文本编辑 (TextEdit)", "/System/Applications/TextEdit.app"))
        }
        return found
    }

    public static func defaultEditorPath() -> String {
        detectInstalledEditors().first?.path ?? "/System/Applications/TextEdit.app"
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 支持 `$folder`、`$file`、`$files`、`$name`、`$stash_items` 变量展开。
    public static func expandVariables(
        _ raw: String,
        folder: URL,
        selection: [FileEntry],
        stash: [FileEntry],
        shellEscape: Bool
    ) -> String {
        let fmt: (String) -> String = { s in shellEscape ? shellQuote(s) : s }
        let localSelection = selection.filter { !$0.isRemote && $0.url.isFileURL }
        let firstURL = localSelection.first?.url ?? folder
        let filesJoined = (localSelection.isEmpty ? [folder] : localSelection.map(\.url))
            .map { fmt($0.path) }
            .joined(separator: " ")
        let stashJoined = stash.filter { !$0.isRemote && $0.url.isFileURL }
            .map { fmt($0.url.path) }
            .joined(separator: " ")

        return raw
            .replacingOccurrences(of: "$stash_items", with: stashJoined)
            .replacingOccurrences(of: "$files", with: filesJoined)
            .replacingOccurrences(of: "$folder", with: fmt(folder.path))
            .replacingOccurrences(of: "$file", with: fmt(firstURL.path))
            .replacingOccurrences(of: "$name", with: localSelection.first?.name ?? folder.lastPathComponent)
    }

    @discardableResult
    public static func openInEditor(urls: [URL], configuredPath: String) -> Bool {
        let fm = FileManager.default
        let resolvedPath = (!configuredPath.isEmpty && fm.fileExists(atPath: configuredPath))
            ? configuredPath
            : defaultEditorPath()
        let appURL = URL(fileURLWithPath: resolvedPath)
        guard !urls.isEmpty else { return false }
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: cfg)
        return true
    }

    public static func launch(
        _ item: QuickLaunchItem,
        folder: URL,
        selection: [FileEntry],
        stash: [FileEntry]
    ) -> Result<String, FileOpError> {
        let trimmedTarget = item.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else {
            return .failure(FileOpError(message: "快捷启动项「\(item.name)」未配置目标路径或命令"))
        }

        switch item.kind {
        case .application:
            let appPath = (trimmedTarget as NSString).expandingTildeInPath
            let appURL = URL(fileURLWithPath: appPath)
            guard FileManager.default.fileExists(atPath: appURL.path) else {
                return .failure(FileOpError(message: "找不到应用：\(appURL.path)"))
            }
            let localTargets = selection.filter { !$0.isRemote && $0.url.isFileURL }.map(\.url)
            let openURLs = localTargets.isEmpty ? [folder] : localTargets
            let cfg = NSWorkspace.OpenConfiguration()
            if !item.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let expandedArgs = expandVariables(
                    item.arguments,
                    folder: folder,
                    selection: selection,
                    stash: stash,
                    shellEscape: false
                )
                cfg.arguments = expandedArgs.split(separator: " ").map(String.init)
            }
            NSWorkspace.shared.open(openURLs, withApplicationAt: appURL, configuration: cfg)
            return .success("已启动「\(item.name)」")

        case .shellCommand:
            let expandedTarget = expandVariables(
                trimmedTarget,
                folder: folder,
                selection: selection,
                stash: stash,
                shellEscape: true
            )
            let expandedArgs = item.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? ""
                : " " + expandVariables(item.arguments, folder: folder, selection: selection, stash: stash, shellEscape: true)
            let command = expandedTarget + expandedArgs

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            process.currentDirectoryURL = folder
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                return .success("已执行命令行：\(item.name)")
            } catch {
                return .failure(FileOpError(message: error.localizedDescription))
            }
        }
    }
}
