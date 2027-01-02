import Foundation
import UniformTypeIdentifiers

/// Deterministic kind bucket for one-click Downloads tidying.
public enum DownloadsTidyCategory: String, CaseIterable, Sendable, Equatable {
    case images
    case documents
    case archives
    case audio
    case video
    case installers
    case code
    case other

    public var localizedFolderName: String {
        switch self {
        case .images:
            return GotooAIL10n.text("downloadsTidy.folder.images", defaultValue: "Images")
        case .documents:
            return GotooAIL10n.text("downloadsTidy.folder.documents", defaultValue: "Documents")
        case .archives:
            return GotooAIL10n.text("downloadsTidy.folder.archives", defaultValue: "Archives")
        case .audio:
            return GotooAIL10n.text("downloadsTidy.folder.audio", defaultValue: "Audio")
        case .video:
            return GotooAIL10n.text("downloadsTidy.folder.video", defaultValue: "Video")
        case .installers:
            return GotooAIL10n.text("downloadsTidy.folder.installers", defaultValue: "Installers")
        case .code:
            return GotooAIL10n.text("downloadsTidy.folder.code", defaultValue: "Code")
        case .other:
            return GotooAIL10n.text("downloadsTidy.folder.other", defaultValue: "Other")
        }
    }

    private static let installerExtensions: Set<String> = [
        "dmg", "pkg", "mpkg", "iso", "xip", "msi", "exe", "deb", "rpm", "appimage",
    ]

    private static let archiveExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "7z", "rar", "zst", "lz4", "cab",
    ]

    private static let documentExtensions: Set<String> = [
        "pdf", "txt", "md", "markdown", "rtf", "rtfd", "doc", "docx", "xls", "xlsx",
        "ppt", "pptx", "pages", "numbers", "key", "csv", "tsv", "epub", "odt", "ods", "odp",
    ]

    private static let codeExtensions: Set<String> = [
        "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "cs", "go", "rs", "py", "rb", "php",
        "js", "jsx", "ts", "tsx", "mjs", "cjs", "java", "kt", "kts", "scala", "dart", "lua",
        "sh", "zsh", "bash", "fish", "ps1", "sql", "json", "jsonc", "yaml", "yml", "toml",
        "xml", "plist", "html", "htm", "css", "scss", "less", "graphql", "proto", "dockerfile",
    ]

    private static let installerUTTypes: [UTType] = [
        UTType("public.disk-image"),
        UTType("com.apple.installer-package-archive"),
        UTType("com.apple.installer-meta-package"),
        UTType("com.apple.xip-archive"),
    ].compactMap { $0 }

    /// Classifies a file URL deterministically using Apple `UniformTypeIdentifiers` (`UTType`) with zero network or LLM calls.
    public static func classify(url: URL, contentType: UTType? = nil) -> DownloadsTidyCategory {
        let ext = url.pathExtension.lowercased()
        let resolvedType = contentType ?? UTType(filenameExtension: ext)

        // 1. Installers first so disk images (.dmg) and packages (.pkg/.xip) do not fall into Archives.
        if installerExtensions.contains(ext) {
            return .installers
        }
        if let resolvedType, installerUTTypes.contains(where: { resolvedType.conforms(to: $0) }) {
            return .installers
        }

        // 2. Archives
        if archiveExtensions.contains(ext) {
            return .archives
        }
        if let resolvedType,
            resolvedType.conforms(to: .archive)
                || resolvedType.conforms(to: .zip)
                || resolvedType.conforms(to: .gzip)
                || resolvedType.conforms(to: .bz2)
        {
            return .archives
        }

        // 3. Images
        if let resolvedType, resolvedType.conforms(to: .image) {
            return .images
        }

        // 4. Video (checked before audio for audiovisual containers)
        if let resolvedType,
            resolvedType.conforms(to: .movie)
                || resolvedType.conforms(to: .video)
                || (resolvedType.conforms(to: .audiovisualContent) && !resolvedType.conforms(to: .audio))
        {
            return .video
        }

        // 5. Audio
        if let resolvedType, resolvedType.conforms(to: .audio) {
            return .audio
        }

        // 6. Documents (checked before generic text/xml so .md, .docx, .pdf, .csv land in Documents)
        if documentExtensions.contains(ext) {
            return .documents
        }
        if let resolvedType,
            resolvedType.conforms(to: .pdf)
                || resolvedType.conforms(to: .spreadsheet)
                || resolvedType.conforms(to: .presentation)
                || resolvedType.conforms(to: .epub)
                || resolvedType.conforms(to: .rtf)
                || resolvedType.conforms(to: .rtfd)
        {
            return .documents
        }

        // 7. Code & structured configs
        if codeExtensions.contains(ext) {
            return .code
        }
        if let resolvedType,
            resolvedType.conforms(to: .sourceCode)
                || resolvedType.conforms(to: .script)
                || resolvedType.conforms(to: .json)
                || resolvedType.conforms(to: .yaml)
                || resolvedType.conforms(to: .xml)
                || resolvedType.conforms(to: .propertyList)
                || resolvedType.conforms(to: .html)
        {
            return .code
        }

        // 8. Remaining plain text documents
        if let resolvedType, resolvedType.conforms(to: .text) {
            return .documents
        }

        return .other
    }
}

/// Normalized descriptor for an installed `.app` bundle used to match redundant `.dmg` installers.
public struct InstalledAppDescriptor: Sendable, Equatable {
    public let normalized: String
    public let displayName: String

    public init(normalized: String, displayName: String) {
        self.normalized = normalized
        self.displayName = displayName
    }
}

/// Deterministic matcher pairing `.dmg` installer filenames against installed macOS applications.
public enum InstalledInstallerMatcher: Sendable {

    public static func defaultApplicationsDirectories(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true),
        ]
    }

    public static func normalizeAppIdentifier(_ raw: String) -> String {
        let lowered = raw.lowercased()
        let suffixPattern =
            #"(?:[-_.\s]+(?:v?\d+(?:\.\d+)*|arm64|x86_64|x64|universal|apple[\s_-]?silicon"#
            + #"|intel|mac(?:os)?|darwin|installer|setup|release|beta|alpha|rc\d*))+$"#
        let strippedVersion = lowered.replacingOccurrences(
            of: suffixPattern,
            with: "",
            options: .regularExpression
        )
        let scalars = strippedVersion.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    public static func matchInstalledAppName(
        forInstallerStem stem: String,
        installedApps: [InstalledAppDescriptor]
    ) -> String? {
        let normalizedStem = normalizeAppIdentifier(stem)
        guard normalizedStem.count >= 2 else { return nil }
        if let exact = installedApps.first(where: { $0.normalized == normalizedStem }) {
            return exact.displayName
        }
        // Fallback: installer stem starts with a known app name of length >= 4 (e.g., "Firefox128esr" -> "Firefox").
        let prefixMatch =
            installedApps
            .filter { $0.normalized.count >= 4 && normalizedStem.hasPrefix($0.normalized) }
            .max(by: { $0.normalized.count < $1.normalized.count })
        return prefixMatch?.displayName
    }

    public static func discoverInstalledAppNames(
        in applicationsDirectories: [URL]? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> [InstalledAppDescriptor] {
        let fm = FileManager.default
        let dirs = applicationsDirectories ?? defaultApplicationsDirectories()
        var seen: Set<String> = []
        var apps: [InstalledAppDescriptor] = []

        for dir in dirs {
            if isCancelled() { return [] }
            let entries =
                (try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
            for entry in entries {
                if isCancelled() { return [] }
                guard entry.pathExtension.lowercased() == "app" else { continue }
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isAliasFileKey])
                guard values?.isDirectory == true,
                    values?.isSymbolicLink != true,
                    values?.isAliasFile != true
                else {
                    continue
                }
                let displayName = entry.deletingPathExtension().lastPathComponent
                let normalized = normalizeAppIdentifier(displayName)
                guard normalized.count >= 2, seen.insert(normalized).inserted else { continue }
                apps.append(InstalledAppDescriptor(normalized: normalized, displayName: displayName))
            }
        }
        return apps
    }
}

/// Opt-in behaviors for local folder tidying.
public struct DownloadsTidyOptions: Sendable, Equatable {
    public var routeScreenshotsToPictures: Bool
    public var moveInstalledInstallersToTrash: Bool
    public var screenshotsDestinationDirectory: URL?
    public var installedApplicationsDirectories: [URL]?
    public var installedAppsOverride: [InstalledAppDescriptor]?

    public init(
        routeScreenshotsToPictures: Bool = false,
        moveInstalledInstallersToTrash: Bool = false,
        screenshotsDestinationDirectory: URL? = nil,
        installedApplicationsDirectories: [URL]? = nil,
        installedAppsOverride: [InstalledAppDescriptor]? = nil
    ) {
        self.routeScreenshotsToPictures = routeScreenshotsToPictures
        self.moveInstalledInstallersToTrash = moveInstalledInstallersToTrash
        self.screenshotsDestinationDirectory = screenshotsDestinationDirectory
        self.installedApplicationsDirectories = installedApplicationsDirectories
        self.installedAppsOverride = installedAppsOverride
    }

    public var resolvedScreenshotsDirectory: URL {
        if let screenshotsDestinationDirectory {
            return screenshotsDestinationDirectory.standardizedFileURL
        }
        let picturesURL =
            FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
        return picturesURL.appendingPathComponent("Screenshots", isDirectory: true).standardizedFileURL
    }
}

/// Summary statistics from scanning a directory for Downloads Tidy.
public struct DownloadsTidyScanSummary: Sendable, Equatable {
    public let looseFileCount: Int
    public let skippedRecentCount: Int
    public let skippedActiveDownloadCount: Int
    public let skippedSensitiveCount: Int
    public let skippedBundleCount: Int
    public let skippedDirectoryCount: Int
    public let routedScreenshotCount: Int
    public let trashedInstalledInstallerCount: Int

    public var totalSkippedProtectedCount: Int {
        skippedRecentCount + skippedActiveDownloadCount
    }

    public init(
        looseFileCount: Int = 0,
        skippedRecentCount: Int = 0,
        skippedActiveDownloadCount: Int = 0,
        skippedSensitiveCount: Int = 0,
        skippedBundleCount: Int = 0,
        skippedDirectoryCount: Int = 0,
        routedScreenshotCount: Int = 0,
        trashedInstalledInstallerCount: Int = 0
    ) {
        self.looseFileCount = looseFileCount
        self.skippedRecentCount = skippedRecentCount
        self.skippedActiveDownloadCount = skippedActiveDownloadCount
        self.skippedSensitiveCount = skippedSensitiveCount
        self.skippedBundleCount = skippedBundleCount
        self.skippedDirectoryCount = skippedDirectoryCount
        self.routedScreenshotCount = routedScreenshotCount
        self.trashedInstalledInstallerCount = trashedInstalledInstallerCount
    }
}

/// Output of `DownloadsTidyPlanner.buildPlan`: a standard `AIActionPlan` plus scan counts.
public struct DownloadsTidyPlanResult: Sendable, Equatable {
    public let plan: AIActionPlan
    public let summary: DownloadsTidyScanSummary

    public init(plan: AIActionPlan, summary: DownloadsTidyScanSummary) {
        self.plan = plan
        self.summary = summary
    }
}

/// Deterministic, zero-config planner that organizes top-level loose files in Downloads into localized kind folders.
public enum DownloadsTidyPlanner: Sendable {

    /// Default recency guard window (2 minutes) protecting newly saved or active files.
    public static let defaultRecencyGuardInterval: TimeInterval = 120

    private static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey,
        .isPackageKey,
        .isSymbolicLinkKey,
        .isHiddenKey,
        .addedToDirectoryDateKey,
        .contentModificationDateKey,
        .contentTypeKey,
    ]

    /// Returns true if the URL's extension matches a known transient browser download suffix.
    public static func isTransientDownload(url: URL, resolvedURL: URL? = nil) -> Bool {
        let stdExt = url.standardizedFileURL.pathExtension.lowercased()
        if AutoInboxEngine.transientDownloadExtensions.contains(stdExt) {
            return true
        }
        if let resolvedURL {
            let resExt = resolvedURL.standardizedFileURL.pathExtension.lowercased()
            if AutoInboxEngine.transientDownloadExtensions.contains(resExt) {
                return true
            }
        }
        return false
    }

    /// Returns true if either `addedDate` or `modificationDate` falls within the recency guard window.
    public static func isWithinRecencyGuard(
        addedDate: Date?,
        modificationDate: Date?,
        now: Date = Date(),
        interval: TimeInterval = defaultRecencyGuardInterval
    ) -> Bool {
        guard interval > 0 else { return false }
        let cutoff = now.addingTimeInterval(-interval)
        if let addedDate, addedDate > cutoff {
            return true
        }
        if let modificationDate, modificationDate > cutoff {
            return true
        }
        return false
    }

    private static let screenshotNamePrefixes: [String] = [
        "screenshot ",
        "screen shot ",
        "screen_shot",
        "screenshot_",
        "\u{622A}\u{5C4F}",
        "\u{5C4F}\u{5E55}\u{5FEB}\u{7167}",
        "\u{87A2}\u{5E55}\u{5FEB}\u{7167}",
        "\u{87A2}\u{5E55}\u{622A}\u{5716}",
    ]

    /// Returns true if the URL looks like a macOS screenshot image.
    public static func isScreenshot(url: URL, contentType: UTType? = nil) -> Bool {
        guard DownloadsTidyCategory.classify(url: url, contentType: contentType) == .images else {
            return false
        }
        let lowerName = url.lastPathComponent.lowercased()
        return screenshotNamePrefixes.contains { lowerName.hasPrefix($0) }
    }

    private static func isUserDownloadsDirectory(_ url: URL) -> Bool {
        let downloadsURL =
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        let candidateStd = url.standardizedFileURL.path.lowercased()
        let candidateRes = url.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        let downloadsStd = downloadsURL.standardizedFileURL.path.lowercased()
        let downloadsRes = downloadsURL.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        return candidateStd == downloadsStd || candidateRes == downloadsRes
    }

    private static func makePlanTitle(for directory: URL) -> String {
        if isUserDownloadsDirectory(directory) {
            return GotooAIL10n.text("downloadsTidy.plan.title", defaultValue: "Tidy Downloads")
        }
        let folderName = directory.lastPathComponent
        guard !folderName.isEmpty, folderName != "/" else {
            return GotooAIL10n.text("downloadsTidy.plan.titleGeneric", defaultValue: "Tidy Folder")
        }
        return String(
            format: GotooAIL10n.text("downloadsTidy.plan.titleFolderFormat", defaultValue: "Tidy %@"),
            folderName
        )
    }

    private enum PlannedFileAction {
        case moveToCategory(DownloadsTidyCategory)
        case routeScreenshot(destinationDirectory: URL)
        case trashInstalledInstaller(matchedAppName: String)
    }

    /// Builds a deterministic `AIActionPlan` for organizing top-level loose files in `directory`.
    public static func buildPlan(
        in directory: URL,
        now: Date = Date(),
        recencyGuardInterval: TimeInterval = defaultRecencyGuardInterval,
        settings: AISettings = AISettings(),
        options: DownloadsTidyOptions = DownloadsTidyOptions()
    ) -> DownloadsTidyPlanResult {
        let fm = FileManager.default
        let rootURL = directory.resolvingSymlinksInPath().standardizedFileURL
        let providerName = GotooAIL10n.text("downloadsTidy.providerName", defaultValue: "Gotoo Local Tidy Planner")
        let planTitle = makePlanTitle(for: rootURL)

        guard
            let rawChildren = try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )
        else {
            let emptySummary = DownloadsTidyScanSummary()
            let emptyPlan = AIActionPlan(
                origin: .manualBatch,
                title: planTitle,
                summary: GotooAIL10n.text("downloadsTidy.plan.summary.empty", defaultValue: "No eligible loose files to organize."),
                providerName: providerName,
                isCloudSuggestion: false,
                operations: []
            )
            return DownloadsTidyPlanResult(plan: emptyPlan, summary: emptySummary)
        }

        let sortedChildren = rawChildren.sorted { lhs, rhs in
            let order = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.path < rhs.path
        }

        let installedApps: [InstalledAppDescriptor]
        if options.moveInstalledInstallersToTrash {
            installedApps =
                options.installedAppsOverride
                ?? InstalledInstallerMatcher.discoverInstalledAppNames(in: options.installedApplicationsDirectories)
        } else {
            installedApps = []
        }

        let screenshotsRoot = options.resolvedScreenshotsDirectory.resolvingSymlinksInPath().standardizedFileURL
        let canRouteScreenshots =
            options.routeScreenshotsToPictures
            && screenshotsRoot.path.lowercased() != rootURL.path.lowercased()

        let ignorePatterns = PrivacyGuard.loadGotooIgnore(around: rootURL)
        var skippedRecentCount = 0
        var skippedActiveDownloadCount = 0
        var skippedSensitiveCount = 0
        var skippedBundleCount = 0
        var skippedDirectoryCount = 0
        var routedScreenshotCount = 0
        var trashedInstalledInstallerCount = 0

        var plannedItems: [(sourceURL: URL, action: PlannedFileAction)] = []

        for fileURL in sortedChildren {
            let std = fileURL.standardizedFileURL
            if std.lastPathComponent.hasPrefix(".") {
                continue
            }

            let entryValues = try? std.resourceValues(forKeys: resourceKeys)
            if entryValues?.isHidden == true {
                continue
            }

            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL
            if isTransientDownload(url: std, resolvedURL: resolved) {
                skippedActiveDownloadCount += 1
                continue
            }

            let resolvedValues = (resolved.path == std.path) ? entryValues : (try? resolved.resourceValues(forKeys: resourceKeys))
            let isPackage = (entryValues?.isPackage ?? false) || (resolvedValues?.isPackage ?? false)
            if isPackage {
                skippedBundleCount += 1
                continue
            }

            let isDirectory = (entryValues?.isDirectory ?? false) || (resolvedValues?.isDirectory ?? false)
            if isDirectory {
                skippedDirectoryCount += 1
                continue
            }

            var effectiveIgnore = ignorePatterns
            if resolved.deletingLastPathComponent().path != rootURL.path {
                effectiveIgnore.append(contentsOf: PrivacyGuard.loadGotooIgnore(around: resolved.deletingLastPathComponent()))
            }
            if PrivacyGuard.isSensitive(url: std, customPatterns: settings.customIgnorePatterns, ignorePatterns: effectiveIgnore)
                || PrivacyGuard.isSensitive(url: resolved, customPatterns: settings.customIgnorePatterns, ignorePatterns: effectiveIgnore)
            {
                skippedSensitiveCount += 1
                continue
            }

            let addedDate = entryValues?.addedToDirectoryDate ?? resolvedValues?.addedToDirectoryDate
            let modDate = entryValues?.contentModificationDate ?? resolvedValues?.contentModificationDate
            if isWithinRecencyGuard(addedDate: addedDate, modificationDate: modDate, now: now, interval: recencyGuardInterval) {
                skippedRecentCount += 1
                continue
            }

            let contentType = resolvedValues?.contentType ?? entryValues?.contentType

            if options.moveInstalledInstallersToTrash,
                std.pathExtension.lowercased() == "dmg",
                !installedApps.isEmpty
            {
                let stem = std.deletingPathExtension().lastPathComponent
                if let matchedApp = InstalledInstallerMatcher.matchInstalledAppName(
                    forInstallerStem: stem,
                    installedApps: installedApps
                ) {
                    trashedInstalledInstallerCount += 1
                    plannedItems.append((sourceURL: std, action: .trashInstalledInstaller(matchedAppName: matchedApp)))
                    continue
                }
            }

            let category = DownloadsTidyCategory.classify(url: std, contentType: contentType)
            if canRouteScreenshots, category == .images, isScreenshot(url: std, contentType: contentType) {
                routedScreenshotCount += 1
                plannedItems.append((sourceURL: std, action: .routeScreenshot(destinationDirectory: screenshotsRoot)))
                continue
            }

            plannedItems.append((sourceURL: std, action: .moveToCategory(category)))
        }

        let scanSummary = DownloadsTidyScanSummary(
            looseFileCount: plannedItems.count,
            skippedRecentCount: skippedRecentCount,
            skippedActiveDownloadCount: skippedActiveDownloadCount,
            skippedSensitiveCount: skippedSensitiveCount,
            skippedBundleCount: skippedBundleCount,
            skippedDirectoryCount: skippedDirectoryCount,
            routedScreenshotCount: routedScreenshotCount,
            trashedInstalledInstallerCount: trashedInstalledInstallerCount
        )

        guard !plannedItems.isEmpty else {
            let summaryText = makeSummaryText(
                movedCount: 0,
                folderCount: 0,
                trashedCount: 0,
                skippedProtectedCount: scanSummary.totalSkippedProtectedCount
            )
            let emptyPlan = AIActionPlan(
                origin: .manualBatch,
                title: planTitle,
                summary: summaryText,
                providerName: providerName,
                isCloudSuggestion: false,
                operations: [],
                privacySkippedCount: skippedSensitiveCount
            )
            return DownloadsTidyPlanResult(plan: emptyPlan, summary: scanSummary)
        }

        var operations: [AIFileOperation] = []
        var createdFolders: Set<String> = []
        var usedDestinationFolders: Set<String> = []
        var reservedPathsLower: [String: Set<String>] = [:]
        var movedFileCount = 0

        for item in plannedItems {
            switch item.action {
            case .trashInstalledInstaller(let matchedAppName):
                let trashRationale = String(
                    format: GotooAIL10n.text(
                        "downloadsTidy.rationale.trashInstalledInstaller",
                        defaultValue: "Already installed as %@ — move installer to Trash"
                    ),
                    matchedAppName
                )
                operations.append(
                    AIFileOperation(
                        kind: .moveToTrash,
                        sourceURL: item.sourceURL,
                        destinationURL: nil,
                        rationale: trashRationale,
                        confidence: 1.0,
                        hasConflict: false,
                        isApproved: true
                    )
                )

            case .routeScreenshot(let destinationDirectory):
                let folderURL = destinationDirectory.standardizedFileURL
                let folderKey = folderURL.path.lowercased()
                usedDestinationFolders.insert(folderKey)

                var isDir: ObjCBool = false
                let folderExists = fm.fileExists(atPath: folderURL.path, isDirectory: &isDir)
                if !folderExists && !createdFolders.contains(folderKey) {
                    createdFolders.insert(folderKey)
                    let createRationale = GotooAIL10n.text(
                        "downloadsTidy.rationale.createScreenshotsFolder",
                        defaultValue: "Create Pictures/Screenshots folder for screenshots"
                    )
                    operations.append(
                        AIFileOperation(
                            kind: .createDirectory,
                            sourceURL: nil,
                            destinationURL: folderURL,
                            rationale: createRationale,
                            confidence: 1.0,
                            hasConflict: false,
                            isApproved: true
                        )
                    )
                }

                let destinationURL = resolveDeterministicDestination(
                    for: item.sourceURL,
                    in: folderURL,
                    folderKey: folderKey,
                    reservedPathsLower: &reservedPathsLower,
                    fileManager: fm
                )
                let moveRationale = GotooAIL10n.text(
                    "downloadsTidy.rationale.moveScreenshot",
                    defaultValue: "Move screenshot to Pictures/Screenshots"
                )
                operations.append(
                    AIFileOperation(
                        kind: .move,
                        sourceURL: item.sourceURL,
                        destinationURL: destinationURL,
                        rationale: moveRationale,
                        confidence: 1.0,
                        hasConflict: false,
                        isApproved: true
                    )
                )
                movedFileCount += 1

            case .moveToCategory(let category):
                let folderName = category.localizedFolderName
                let folderURL = rootURL.appendingPathComponent(folderName, isDirectory: true).standardizedFileURL
                let folderKey = folderURL.path.lowercased()
                usedDestinationFolders.insert(folderKey)

                var isDir: ObjCBool = false
                let folderExists = fm.fileExists(atPath: folderURL.path, isDirectory: &isDir)
                if !folderExists && !createdFolders.contains(folderKey) {
                    createdFolders.insert(folderKey)
                    let createRationale = String(
                        format: GotooAIL10n.text(
                            "downloadsTidy.rationale.createFolder",
                            defaultValue: "Create %@ folder for Downloads Tidy"
                        ),
                        folderName
                    )
                    operations.append(
                        AIFileOperation(
                            kind: .createDirectory,
                            sourceURL: nil,
                            destinationURL: folderURL,
                            rationale: createRationale,
                            confidence: 1.0,
                            hasConflict: false,
                            isApproved: true
                        )
                    )
                }

                let destinationURL = resolveDeterministicDestination(
                    for: item.sourceURL,
                    in: folderURL,
                    folderKey: folderKey,
                    reservedPathsLower: &reservedPathsLower,
                    fileManager: fm
                )
                let moveRationale = String(
                    format: GotooAIL10n.text(
                        "downloadsTidy.rationale.moveFile",
                        defaultValue: "Move into %@"
                    ),
                    folderName
                )
                operations.append(
                    AIFileOperation(
                        kind: .move,
                        sourceURL: item.sourceURL,
                        destinationURL: destinationURL,
                        rationale: moveRationale,
                        confidence: 1.0,
                        hasConflict: false,
                        isApproved: true
                    )
                )
                movedFileCount += 1
            }
        }

        let summaryText = makeSummaryText(
            movedCount: movedFileCount,
            folderCount: usedDestinationFolders.count,
            trashedCount: trashedInstalledInstallerCount,
            skippedProtectedCount: scanSummary.totalSkippedProtectedCount
        )

        let plan = AIActionPlan(
            origin: .manualBatch,
            title: planTitle,
            summary: summaryText,
            providerName: providerName,
            isCloudSuggestion: false,
            operations: operations,
            privacySkippedCount: skippedSensitiveCount
        )
        return DownloadsTidyPlanResult(plan: plan, summary: scanSummary)
    }

    private static func resolveDeterministicDestination(
        for sourceURL: URL,
        in folderURL: URL,
        folderKey: String,
        reservedPathsLower: inout [String: Set<String>],
        fileManager: FileManager
    ) -> URL {
        if reservedPathsLower[folderKey] == nil {
            var existing: Set<String> = []
            if let existingNames = try? fileManager.contentsOfDirectory(atPath: folderURL.path) {
                for name in existingNames {
                    existing.insert(name.lowercased())
                }
            }
            reservedPathsLower[folderKey] = existing
        }

        let originalName = sourceURL.lastPathComponent
        let ext = sourceURL.pathExtension
        let stem: String
        if ext.isEmpty {
            stem = originalName
        } else {
            stem = String(originalName.dropLast(ext.count + 1))
        }

        var candidateName = originalName
        var suffix = 2
        while reservedPathsLower[folderKey]?.contains(candidateName.lowercased()) == true {
            if ext.isEmpty {
                candidateName = "\(stem) \(suffix)"
            } else {
                candidateName = "\(stem) \(suffix).\(ext)"
            }
            suffix += 1
        }
        reservedPathsLower[folderKey, default: []].insert(candidateName.lowercased())
        return folderURL.appendingPathComponent(candidateName, isDirectory: false).standardizedFileURL
    }

    private static func makeSummaryText(
        movedCount: Int,
        folderCount: Int,
        trashedCount: Int,
        skippedProtectedCount: Int
    ) -> String {
        if movedCount == 0 && trashedCount == 0 {
            if skippedProtectedCount > 0 {
                return String(
                    format: GotooAIL10n.text(
                        "downloadsTidy.plan.summary.allSkipped",
                        defaultValue: "No eligible loose files to move (%d recent or active downloads skipped)."
                    ),
                    skippedProtectedCount
                )
            }
            return GotooAIL10n.text("downloadsTidy.plan.summary.empty", defaultValue: "No eligible loose files to organize.")
        }

        if movedCount == 0 && trashedCount > 0 {
            return String(
                format: GotooAIL10n.text(
                    "downloadsTidy.plan.summary.trashOnly",
                    defaultValue: "Move %d already-installed installers to Trash."
                ),
                trashedCount
            )
        }

        if trashedCount > 0 {
            return String(
                format: GotooAIL10n.text(
                    "downloadsTidy.plan.summary.withTrashed",
                    defaultValue: "Organize %d files into %d folders and move %d installed installers to Trash."
                ),
                movedCount,
                folderCount,
                trashedCount
            )
        }

        if skippedProtectedCount > 0 {
            return String(
                format: GotooAIL10n.text(
                    "downloadsTidy.plan.summary.withSkipped",
                    defaultValue: "Organize %d files into %d folders (%d recent or active downloads skipped)."
                ),
                movedCount,
                folderCount,
                skippedProtectedCount
            )
        }
        return String(
            format: GotooAIL10n.text(
                "downloadsTidy.plan.summary.ready",
                defaultValue: "Organize %d files into %d folders."
            ),
            movedCount,
            folderCount
        )
    }
}
