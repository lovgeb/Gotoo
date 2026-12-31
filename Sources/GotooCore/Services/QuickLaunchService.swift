import AppKit
import Foundation

/// Result of resolving which external editor app should open a file.
public struct ExternalEditorResolution: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case fileTypeRule(ruleID: UUID, matchedExtension: String)
        case customDefault
        case detectedDefault
    }

    public let applicationURL: URL?
    public let source: Source
    public let missingRuleAppPaths: [String]

    public init(
        applicationURL: URL?,
        source: Source,
        missingRuleAppPaths: [String] = []
    ) {
        self.applicationURL = applicationURL
        self.source = source
        self.missingRuleAppPaths = missingRuleAppPaths
    }
}

/// Resolves per-extension editor rules with fallback to `customEditorApp` and `QuickLaunchService.defaultEditorPath()`.
public enum ExternalEditorResolver {
    public struct LaunchBatch: Equatable, Sendable {
        public let applicationURL: URL
        public let fileURLs: [URL]

        public init(applicationURL: URL, fileURLs: [URL]) {
            self.applicationURL = applicationURL
            self.fileURLs = fileURLs
        }
    }

    public static func normalizedExtension(for fileURL: URL) -> String {
        guard !fileURL.hasDirectoryPath else { return "" }
        return FileTypeEditorRule.normalizeExtension(fileURL.pathExtension)
    }

    public static func normalizedExtension(forFileName fileName: String) -> String {
        FileTypeEditorRule.normalizeExtension((fileName as NSString).pathExtension)
    }

    public static func resolve(
        forExtension rawExtension: String,
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ExternalEditorResolution {
        let ext = FileTypeEditorRule.normalizeExtension(rawExtension)
        var missingRulePaths: [String] = []

        if !ext.isEmpty {
            for rule in rules where rule.isEnabled {
                let normalizedRuleExts = FileTypeEditorRule.normalizeExtensions(rule.extensions)
                guard normalizedRuleExts.contains(ext) else { continue }
                let trimmedPath = rule.applicationPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedPath.isEmpty else { continue }
                let expandedPath = (trimmedPath as NSString).expandingTildeInPath
                if fileExists(expandedPath) {
                    return ExternalEditorResolution(
                        applicationURL: URL(fileURLWithPath: expandedPath),
                        source: .fileTypeRule(ruleID: rule.id, matchedExtension: ext),
                        missingRuleAppPaths: missingRulePaths
                    )
                }
                if !missingRulePaths.contains(trimmedPath) {
                    missingRulePaths.append(trimmedPath)
                }
            }
        }

        let trimmedCustom = customEditorApp.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let expandedCustom = (trimmedCustom as NSString).expandingTildeInPath
            if fileExists(expandedCustom) {
                return ExternalEditorResolution(
                    applicationURL: URL(fileURLWithPath: expandedCustom),
                    source: .customDefault,
                    missingRuleAppPaths: missingRulePaths
                )
            }
        }

        let fallbackPath = defaultEditorPathProvider()
        let expandedFallback = (fallbackPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let fallbackURL =
            (!expandedFallback.isEmpty && fileExists(expandedFallback))
            ? URL(fileURLWithPath: expandedFallback)
            : nil
        return ExternalEditorResolution(
            applicationURL: fallbackURL,
            source: .detectedDefault,
            missingRuleAppPaths: missingRulePaths
        )
    }

    public static func resolve(
        for fileURL: URL,
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ExternalEditorResolution {
        resolve(
            forExtension: normalizedExtension(for: fileURL),
            rules: rules,
            customEditorApp: customEditorApp,
            defaultEditorPathProvider: defaultEditorPathProvider,
            fileExists: fileExists
        )
    }

    public static func resolve(
        for entry: FileEntry,
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> ExternalEditorResolution {
        let rawExt: String
        if entry.isEffectiveFolder {
            rawExt = ""
        } else if !entry.fileExtension.isEmpty {
            rawExt = entry.fileExtension
        } else {
            rawExt = (entry.name as NSString).pathExtension
        }
        return resolve(
            forExtension: rawExt,
            rules: rules,
            customEditorApp: customEditorApp,
            defaultEditorPathProvider: defaultEditorPathProvider,
            fileExists: fileExists
        )
    }

    /// Groups file URLs by resolved editor application URL while preserving first-seen app order and file order.
    public static func groupFilesByEditor(
        urls: [URL],
        rules: [FileTypeEditorRule],
        customEditorApp: String,
        defaultEditorPathProvider: () -> String = QuickLaunchService.defaultEditorPath,
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> (batches: [LaunchBatch], missingRuleAppPaths: [String]) {
        var batches: [LaunchBatch] = []
        var indexByAppPath: [String: Int] = [:]
        var missingPaths: [String] = []
        var seenMissing: Set<String> = []

        for fileURL in urls {
            let resolution = resolve(
                for: fileURL,
                rules: rules,
                customEditorApp: customEditorApp,
                defaultEditorPathProvider: defaultEditorPathProvider,
                fileExists: fileExists
            )
            for missing in resolution.missingRuleAppPaths where seenMissing.insert(missing).inserted {
                missingPaths.append(missing)
            }
            guard let appURL = resolution.applicationURL else { continue }
            let key = appURL.standardizedFileURL.path
            if let idx = indexByAppPath[key] {
                batches[idx] = LaunchBatch(
                    applicationURL: batches[idx].applicationURL,
                    fileURLs: batches[idx].fileURLs + [fileURL]
                )
            } else {
                indexByAppPath[key] = batches.count
                batches.append(LaunchBatch(applicationURL: appURL, fileURLs: [fileURL]))
            }
        }
        return (batches, missingPaths)
    }
}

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

    public static func displayNameForApp(at path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        if let bundle = Bundle(url: url) {
            if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return displayName
            }
            if let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
                !bundleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                return bundleName
            }
        }
        let base = url.deletingPathExtension().lastPathComponent
        return base.isEmpty ? url.lastPathComponent : base
    }

    public static func detectInstalledEditors(including customPath: String? = nil) -> [(name: String, path: String)] {
        let fm = FileManager.default
        var found = candidateEditors.filter { fm.fileExists(atPath: $0.path) }
        if found.isEmpty {
            found.append(("文本编辑 (TextEdit)", "/System/Applications/TextEdit.app"))
        }
        if let customPath {
            let expanded = (customPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            if !expanded.isEmpty,
                fm.fileExists(atPath: expanded)
            {
                let stdExpanded = URL(fileURLWithPath: expanded).standardizedFileURL.path
                let alreadyIncluded = found.contains {
                    URL(fileURLWithPath: $0.path).standardizedFileURL.path == stdExpanded
                }
                if !alreadyIncluded {
                    found.append(("\(displayNameForApp(at: expanded)) (自定义)", expanded))
                }
            }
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
        let folderValue = fmt(folder.path)
        let fileValue = fmt(firstURL.path)
        let nameValue = fmt(localSelection.first?.name ?? folder.lastPathComponent)

        let replacements: [(token: String, value: String)] = [
            ("$stash_items", stashJoined),
            ("$folder", folderValue),
            ("$files", filesJoined),
            ("$file", fileValue),
            ("$name", nameValue),
        ]

        var result = ""
        result.reserveCapacity(raw.count)
        var index = raw.startIndex
        while index < raw.endIndex {
            if raw[index] == "$" {
                let tail = raw[index...]
                if let match = replacements.first(where: { tail.hasPrefix($0.token) }) {
                    result.append(match.value)
                    index = raw.index(index, offsetBy: match.token.count)
                    continue
                }
            }
            result.append(raw[index])
            index = raw.index(after: index)
        }
        return result
    }

    @discardableResult
    public static func openInEditor(urls: [URL], configuredPath: String) -> Bool {
        let fm = FileManager.default
        let expandedConfigured = (configuredPath.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        let resolvedPath =
            (!expandedConfigured.isEmpty && fm.fileExists(atPath: expandedConfigured))
            ? expandedConfigured
            : defaultEditorPath()
        let appURL = URL(fileURLWithPath: resolvedPath)
        guard !urls.isEmpty else { return false }
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: cfg)
        return true
    }

    /// Resolves per-extension editor rules for each URL, groups URLs by resolved app, and launches each app batch.
    @discardableResult
    public static func openInEditors(
        urls: [URL],
        rules: [FileTypeEditorRule],
        customEditorApp: String
    ) -> (launchedCount: Int, missingRuleAppPaths: [String]) {
        guard !urls.isEmpty else { return (0, []) }
        let grouped = ExternalEditorResolver.groupFilesByEditor(
            urls: urls,
            rules: rules,
            customEditorApp: customEditorApp
        )
        var launchedCount = 0
        for batch in grouped.batches where !batch.fileURLs.isEmpty {
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open(batch.fileURLs, withApplicationAt: batch.applicationURL, configuration: cfg)
            launchedCount += batch.fileURLs.count
        }
        return (launchedCount, grouped.missingRuleAppPaths)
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
            let expandedArgs =
                item.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
                return .failure(FileOpError.from(error, action: "启动快捷指令"))
            }
        }
    }
}
