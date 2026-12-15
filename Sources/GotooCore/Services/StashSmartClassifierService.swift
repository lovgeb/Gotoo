import Foundation
import GotooAI

public enum StashSuggestedAction: Equatable, Sendable {
    case moveToDirectory(URL)
    case installToApplications
}

public struct StashMoveSuggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let entry: FileEntry
    public let action: StashSuggestedAction
    public let categoryName: String
    public let rationale: String
    public let confidence: Double
    public var isSelected: Bool
    public var customDestinationDirectory: URL?

    public init(
        id: String? = nil,
        entry: FileEntry,
        action: StashSuggestedAction,
        categoryName: String,
        rationale: String,
        confidence: Double,
        isSelected: Bool = true,
        customDestinationDirectory: URL? = nil
    ) {
        self.id = id ?? entry.id
        self.entry = entry
        self.action = action
        self.categoryName = categoryName
        self.rationale = rationale
        self.confidence = confidence
        self.isSelected = isSelected
        self.customDestinationDirectory = customDestinationDirectory
    }

    public var effectiveDestinationDirectory: URL {
        if let customDestinationDirectory {
            return customDestinationDirectory.standardizedFileURL
        }
        switch action {
        case .moveToDirectory(let dir):
            return dir.standardizedFileURL
        case .installToApplications:
            return AppInstallerService.defaultApplicationsDirectory.standardizedFileURL
        }
    }

    public var isInstallAction: Bool {
        customDestinationDirectory == nil && action == .installToApplications
    }

    public var displayDestinationPath: String {
        if isInstallAction {
            return "/Applications（自动安装应用）"
        }
        return (effectiveDestinationDirectory.path as NSString).abbreviatingWithTildeInPath
    }
}

public struct StashClassifierEnvironment: Sendable {
    public let homeDirectory: URL
    public let pathExists: @Sendable (String) -> Bool
    public let yearString: String
    public let monthString: String

    public init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        pathExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        referenceDate: Date = Date()
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.pathExists = pathExists
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let comps = cal.dateComponents([.year, .month], from: referenceDate)
        self.yearString = String(format: "%04d", comps.year ?? 2026)
        self.monthString = String(format: "%02d", comps.month ?? 1)
    }
}

@MainActor
public final class StashSmartClassifierService {

    private let environment: StashClassifierEnvironment

    public init(environment: StashClassifierEnvironment = StashClassifierEnvironment()) {
        self.environment = environment
    }

    public func suggestDestinations(
        for entries: [FileEntry],
        scope: StashClassifyScope,
        activeDirectory: URL?,
        bookmarks: [SavedBookmark],
        watchRules: [WatchRule] = [],
        ocrSnippetsByPath: [String: String] = [:]
    ) -> [StashMoveSuggestion] {
        var out: [StashMoveSuggestion] = []
        for entry in entries where !entry.isRemote && entry.url.isFileURL {
            out.append(
                suggestSingle(
                    for: entry,
                    scope: scope,
                    activeDirectory: activeDirectory,
                    bookmarks: bookmarks,
                    watchRules: watchRules,
                    ocrSnippetsByPath: ocrSnippetsByPath
                )
            )
        }
        return out
    }

    public func buildActionPlan(
        from suggestions: [StashMoveSuggestion],
        title: String = "暂存架智能归类"
    ) -> AIActionPlan {
        let selectedMoves = suggestions.filter { $0.isSelected && !$0.isInstallAction }
        var ops: [AIFileOperation] = []
        var plannedDirs = Set<String>()
        var reservedDstLower = Set<String>()

        for suggestion in selectedMoves {
            let src = suggestion.entry.url.standardizedFileURL
            let dstDir = suggestion.effectiveDestinationDirectory
            if src.deletingLastPathComponent().standardizedFileURL.path == dstDir.path {
                continue
            }

            let dirKey = dstDir.path.lowercased()
            if !plannedDirs.contains(dirKey) && !environment.pathExists(dstDir.path) {
                plannedDirs.insert(dirKey)
                ops.append(
                    AIFileOperation(
                        kind: .createDirectory,
                        destinationURL: dstDir,
                        rationale: "创建建议分类目录「\(dstDir.lastPathComponent)」",
                        confidence: 0.96
                    ))
            }

            let candidateDst = uniqueDestinationURL(in: dstDir, originalName: src.lastPathComponent, reservedLower: &reservedDstLower)
            ops.append(
                AIFileOperation(
                    kind: .move,
                    sourceURL: src,
                    destinationURL: candidateDst,
                    rationale: suggestion.rationale,
                    confidence: suggestion.confidence
                ))
        }

        return AIActionPlan(
            origin: .intentOmnibar,
            title: title,
            summary: ops.isEmpty ? "暂存内容已在建议目录中" : "基于本地语义与目录上下文生成 \(ops.count) 项整理操作",
            providerName: "Gotoo 智能分类引擎",
            isCloudSuggestion: false,
            operations: ops
        )
    }

    // MARK: - 单条语义与路径匹配

    private func suggestSingle(
        for entry: FileEntry,
        scope: StashClassifyScope,
        activeDirectory: URL?,
        bookmarks: [SavedBookmark],
        watchRules: [WatchRule],
        ocrSnippetsByPath: [String: String]
    ) -> StashMoveSuggestion {
        let stdURL = entry.url.standardizedFileURL
        let ext = entry.fileExtension
        let ocr = ocrSnippetsByPath[stdURL.path] ?? ""
        let corpus = (entry.name + " " + ocr).lowercased()

        // 1. 优先匹配用户已启用的自动收件箱规则
        if let ruleMatch = matchEnabledWatchRule(entry: entry, corpus: corpus, rules: watchRules) {
            return StashMoveSuggestion(
                entry: entry,
                action: .moveToDirectory(ruleMatch.destination),
                categoryName: ruleMatch.ruleName,
                rationale: "命中自动规则「\(ruleMatch.ruleName)」",
                confidence: 0.96
            )
        }

        // 2. macOS 应用安装包（.dmg 或 /Applications 之外的 .app）
        if AppInstallerService.isInstallableDiskImage(stdURL)
            || (AppInstallerService.isAppBundleURL(stdURL)
                && !AppInstallerService.isURL(stdURL, insideDirectory: AppInstallerService.defaultApplicationsDirectory))
        {
            return StashMoveSuggestion(
                entry: entry,
                action: .installToApplications,
                categoryName: "应用程序",
                rationale: "应用安装包，建议直接安装到「应用程序」",
                confidence: 0.95
            )
        }

        // 3. 语义分类识别
        let profile = classifyProfile(entry: entry, ext: ext, corpus: corpus)

        // 4. 在系统目录模式下优先检查用户侧栏书签中是否有高度匹配的目录
        if scope == .systemFolders, let bookmarkDir = matchBookmarkDirectory(for: profile, bookmarks: bookmarks) {
            return StashMoveSuggestion(
                entry: entry,
                action: .moveToDirectory(bookmarkDir.url),
                categoryName: profile.categoryName,
                rationale: "匹配收藏目录「\(bookmarkDir.title)」",
                confidence: 0.92
            )
        }

        let targetDir = resolveDirectory(for: profile, scope: scope, activeDirectory: activeDirectory)
        return StashMoveSuggestion(
            entry: entry,
            action: .moveToDirectory(targetDir),
            categoryName: profile.categoryName,
            rationale: profile.rationale,
            confidence: profile.confidence
        )
    }

    private struct CategoryProfile {
        let key: String
        let categoryName: String
        let rationale: String
        let confidence: Double
        let bookmarkKeywords: [String]
        let activeSubfolder: String
    }

    private func classifyProfile(entry: FileEntry, ext: String, corpus: String) -> CategoryProfile {
        if entry.isDirectory && !entry.isPackage {
            return CategoryProfile(
                key: "folder",
                categoryName: "项目与文件夹",
                rationale: "独立文件夹，建议收入文稿整理区",
                confidence: 0.80,
                bookmarkKeywords: ["项目", "归档", "project", "archive", "整理"],
                activeSubfolder: "文件夹"
            )
        }

        let financeKeys = ["invoice", "receipt", "bill", "contract", "quote", "tax", "发票", "收据", "账单", "报销", "合同", "报价"]
        if financeKeys.contains(where: { corpus.contains($0) }) {
            return CategoryProfile(
                key: "finance",
                categoryName: "财务与票据",
                rationale: "识别到财务/票据/合同特征，按年份归档",
                confidence: 0.93,
                bookmarkKeywords: ["财务", "发票", "报销", "合同", "finance", "invoice", "tax"],
                activeSubfolder: "财务与票据"
            )
        }

        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "svg", "tiff", "tif", "bmp", "raw", "cr2", "nef", "dng"]
        let screenshotKeys = ["screenshot", "screen shot", "cleanshot", "snipaste", "截图", "截屏", "屏幕快照"]
        if imageExts.contains(ext) && screenshotKeys.contains(where: { corpus.contains($0) }) {
            return CategoryProfile(
                key: "screenshot",
                categoryName: "截图",
                rationale: "识别为屏幕截图，建议归入截图目录",
                confidence: 0.92,
                bookmarkKeywords: ["截图", "截屏", "screenshot"],
                activeSubfolder: "截图"
            )
        }

        let designExts: Set<String> = ["psd", "ai", "sketch", "fig", "xd", "eps", "indd", "afdesign", "afphoto"]
        if designExts.contains(ext) {
            return CategoryProfile(
                key: "design",
                categoryName: "设计素材",
                rationale: "设计工程源文件，建议归入设计素材目录",
                confidence: 0.90,
                bookmarkKeywords: ["设计", "素材", "design", "assets", "figma"],
                activeSubfolder: "设计素材"
            )
        }

        if imageExts.contains(ext) {
            return CategoryProfile(
                key: "image",
                categoryName: "图片",
                rationale: "图像文件，建议归入「图片」目录",
                confidence: 0.88,
                bookmarkKeywords: ["图片", "照片", "相册", "design", "pictures", "photos"],
                activeSubfolder: "图片"
            )
        }

        let videoExts: Set<String> = ["mp4", "mov", "mkv", "avi", "webm", "m4v", "flv", "ts"]
        if videoExts.contains(ext) {
            return CategoryProfile(
                key: "video",
                categoryName: "影片",
                rationale: "视频文件，建议归入「影片」目录",
                confidence: 0.89,
                bookmarkKeywords: ["视频", "影片", "movies", "video"],
                activeSubfolder: "影片"
            )
        }

        let audioExts: Set<String> = ["mp3", "wav", "flac", "aac", "m4a", "ogg", "aiff", "opus"]
        if audioExts.contains(ext) {
            return CategoryProfile(
                key: "audio",
                categoryName: "音频",
                rationale: "音频文件，建议归入「音乐」目录",
                confidence: 0.89,
                bookmarkKeywords: ["音乐", "音频", "music", "audio"],
                activeSubfolder: "音频"
            )
        }

        let docExts: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "md", "txt", "rtf", "epub", "csv", "org"]
        if docExts.contains(ext) {
            return CategoryProfile(
                key: "document",
                categoryName: "文档资料",
                rationale: "文档/电子表格文件，建议归入「文稿」目录",
                confidence: 0.87,
                bookmarkKeywords: ["文档", "文稿", "资料", "docs", "documents"],
                activeSubfolder: "文档资料"
            )
        }

        let codeExts: Set<String> = [
            "swift", "ts", "tsx", "js", "jsx", "py", "go", "rs", "c", "cpp", "h", "hpp",
            "java", "kt", "rb", "php", "json", "yaml", "yml", "toml", "xml", "sh", "zsh",
            "sql", "xcodeproj", "xcworkspace", "gradle", "lock",
        ]
        if codeExts.contains(ext) {
            return CategoryProfile(
                key: "code",
                categoryName: "代码与配置",
                rationale: "源代码或配置文件，建议归入代码工作区",
                confidence: 0.87,
                bookmarkKeywords: ["代码", "开发", "项目", "code", "dev", "developer", "projects"],
                activeSubfolder: "代码与配置"
            )
        }

        let archiveExts: Set<String> = ["zip", "tar", "gz", "tgz", "7z", "rar", "bz2", "xz", "tbz2"]
        if archiveExts.contains(ext) {
            return CategoryProfile(
                key: "archive",
                categoryName: "压缩归档",
                rationale: "归档压缩包，建议集中存放在归档目录",
                confidence: 0.86,
                bookmarkKeywords: ["归档", "压缩", "archive", "backup"],
                activeSubfolder: "压缩归档"
            )
        }

        return CategoryProfile(
            key: "other",
            categoryName: "待整理",
            rationale: "通用文件，建议收入「待整理」目录",
            confidence: 0.76,
            bookmarkKeywords: ["整理", "inbox", "todo"],
            activeSubfolder: "待整理"
        )
    }

    private func resolveDirectory(
        for profile: CategoryProfile,
        scope: StashClassifyScope,
        activeDirectory: URL?
    ) -> URL {
        if scope == .activeFolder,
            let activeDirectory,
            activeDirectory.isFileURL
        {
            return activeDirectory.standardizedFileURL.appendingPathComponent(profile.activeSubfolder, isDirectory: true)
        }

        let home = environment.homeDirectory
        let docs = home.appendingPathComponent("Documents", isDirectory: true)
        let pics = home.appendingPathComponent("Pictures", isDirectory: true)

        switch profile.key {
        case "finance":
            let englishFinance = docs.appendingPathComponent("Finance", isDirectory: true)
            let base =
                environment.pathExists(englishFinance.path)
                ? englishFinance
                : docs.appendingPathComponent("财务", isDirectory: true)
            return base.appendingPathComponent(environment.yearString, isDirectory: true)
        case "screenshot":
            let englishShots = pics.appendingPathComponent("Screenshots", isDirectory: true)
            return environment.pathExists(englishShots.path)
                ? englishShots
                : pics.appendingPathComponent("截图", isDirectory: true)
        case "design":
            return pics.appendingPathComponent("设计素材", isDirectory: true)
        case "image":
            return pics
        case "video":
            return home.appendingPathComponent("Movies", isDirectory: true)
        case "audio":
            return home.appendingPathComponent("Music", isDirectory: true)
        case "document":
            return docs
        case "code":
            for candidateName in ["Developer", "Projects", "Code"] {
                let candidate = home.appendingPathComponent(candidateName, isDirectory: true)
                if environment.pathExists(candidate.path) {
                    return candidate
                }
            }
            return docs.appendingPathComponent("代码与配置", isDirectory: true)
        case "archive":
            return docs.appendingPathComponent("归档", isDirectory: true)
        case "folder":
            return docs.appendingPathComponent("项目整理", isDirectory: true)
        default:
            return docs.appendingPathComponent("待整理", isDirectory: true)
        }
    }

    private func matchBookmarkDirectory(
        for profile: CategoryProfile,
        bookmarks: [SavedBookmark]
    ) -> (title: String, url: URL)? {
        for bm in bookmarks {
            let expanded = (bm.path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            guard environment.pathExists(url.path) else { continue }
            let hay = (bm.title + " " + url.lastPathComponent).lowercased()
            if profile.bookmarkKeywords.contains(where: { hay.contains($0) }) {
                return (bm.title, url)
            }
        }
        return nil
    }

    private func matchEnabledWatchRule(
        entry: FileEntry,
        corpus: String,
        rules: [WatchRule]
    ) -> (ruleName: String, destination: URL)? {
        for rule in rules where rule.isEnabled && rule.ast.actionKind == .moveToFolder {
            let ast = rule.ast
            var hasCriteria = false

            if !ast.extensions.isEmpty {
                hasCriteria = true
                let allowedExts = Set(ast.extensions.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
                if !allowedExts.contains(entry.fileExtension) { continue }
            }
            if !ast.nameKeywords.isEmpty {
                hasCriteria = true
                if !ast.nameKeywords.contains(where: { entry.name.localizedCaseInsensitiveContains($0) }) { continue }
            }
            if !ast.contentKeywords.isEmpty {
                hasCriteria = true
                if !ast.contentKeywords.contains(where: { corpus.contains($0.lowercased()) }) { continue }
            }
            guard hasCriteria else { continue }

            let expandedTemplate = (ast.destinationTemplate as NSString)
                .expandingTildeInPath
                .replacingOccurrences(of: "{YYYY}", with: environment.yearString)
                .replacingOccurrences(of: "{MM}", with: environment.monthString)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !expandedTemplate.isEmpty else { continue }
            return (rule.name, URL(fileURLWithPath: expandedTemplate, isDirectory: true).standardizedFileURL)
        }
        return nil
    }

    private func uniqueDestinationURL(
        in directory: URL,
        originalName: String,
        reservedLower: inout Set<String>
    ) -> URL {
        let initial = directory.appendingPathComponent(originalName)
        if !environment.pathExists(initial.path) && reservedLower.insert(initial.path.lowercased()).inserted {
            return initial
        }

        let ext = (originalName as NSString).pathExtension
        let stem = ext.isEmpty ? originalName : (originalName as NSString).deletingPathExtension
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = directory.appendingPathComponent(name)
            if !environment.pathExists(candidate.path) && reservedLower.insert(candidate.path.lowercased()).inserted {
                return candidate
            }
            index += 1
        }
    }
}
