import AppKit
import Foundation
import GotooAI
import PDFKit
import UniformTypeIdentifiers
import os

public enum QuickActionCategory: String, Sendable, Equatable, Hashable {
    case builtIn
    case automator
    case shortcut
}

public enum QuickActionKind: Sendable, Equatable, Hashable {
    case imageTransform(ImageTransform)
    case createPDF
    case automatorWorkflow(URL)
    case shortcut(String)
}

public struct QuickActionDescriptor: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let symbolName: String
    public let kind: QuickActionKind
    public let category: QuickActionCategory

    public init(
        id: String,
        title: String,
        symbolName: String,
        kind: QuickActionKind,
        category: QuickActionCategory
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.kind = kind
        self.category = category
    }
}

public struct QuickActionProcessOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct QuickActionExecutionResult: Sendable, Equatable {
    public let succeeded: Bool
    public let message: String
    public let outputURLs: [URL]
    public let affectedDirectories: [URL]

    public init(
        succeeded: Bool,
        message: String,
        outputURLs: [URL] = [],
        affectedDirectories: [URL] = []
    ) {
        self.succeeded = succeeded
        self.message = message
        self.outputURLs = outputURLs
        self.affectedDirectories = affectedDirectories
    }
}

/// Pure Swift 6 unified Quick Actions service combining built-in image transforms,
/// local PDF creation, Automator `.workflow` bundles, and macOS Shortcuts.
public final class QuickActionsService: Sendable {

    public typealias CommandRunner = @Sendable (_ executablePath: String, _ arguments: [String], _ stdinText: String?) throws -> QuickActionProcessOutput

    public static let shared = QuickActionsService()

    public static let defaultAutomatorPath = "/usr/bin/automator"
    public static let defaultShortcutsPath = "/usr/bin/shortcuts"

    private struct CacheSnapshot: Sendable {
        var automatorActions: [QuickActionDescriptor] = []
        var shortcutActions: [QuickActionDescriptor] = []
        var directoryModDates: [String: Date] = [:]
        var lastRefresh: Date?
        var isRefreshing: Bool = false
    }

    private let cache = OSAllocatedUnfairLock(initialState: CacheSnapshot())
    private let serviceDirectories: [URL]
    private let automatorPath: String
    private let shortcutsPath: String
    private let cacheTTL: TimeInterval
    private let commandRunner: CommandRunner

    public init(
        serviceDirectories: [URL]? = nil,
        automatorPath: String = QuickActionsService.defaultAutomatorPath,
        shortcutsPath: String = QuickActionsService.defaultShortcutsPath,
        cacheTTL: TimeInterval = 60,
        commandRunner: CommandRunner? = nil
    ) {
        if let serviceDirectories {
            self.serviceDirectories = serviceDirectories
        } else {
            let userServices = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Services", isDirectory: true)
            let systemServices = URL(fileURLWithPath: "/Library/Services", isDirectory: true)
            self.serviceDirectories = [userServices, systemServices]
        }
        self.automatorPath = automatorPath
        self.shortcutsPath = shortcutsPath
        self.cacheTTL = cacheTTL
        self.commandRunner = commandRunner ?? QuickActionsService.defaultRunProcess
    }

    // MARK: - Local Eligibility Filtering

    /// Returns only local, materialized, non-remote, non-archive file URLs eligible for
    /// native macOS Services, Share, and Quick Actions.
    public static func localMaterializedURLs(from entries: [FileEntry]) -> [URL] {
        entries.compactMap { entry in
            guard isLocalMaterializedEntry(entry) else { return nil }
            return entry.url
        }
    }

    public static func isLocalMaterializedEntry(_ entry: FileEntry) -> Bool {
        guard !entry.isRemote, !entry.isArchiveMember, entry.url.isFileURL else {
            return false
        }
        if entry.cloudSyncState == .cloudOnly {
            return false
        }
        return true
    }

    /// Returns only local, materialized, non-downloading file URLs eligible for direct AirDrop.
    public static func airDropEligibleURLs(from entries: [FileEntry]) -> [URL] {
        entries.compactMap { entry in
            guard isAirDropEligibleEntry(entry) else { return nil }
            return entry.url
        }
    }

    public static func isAirDropEligibleEntry(_ entry: FileEntry) -> Bool {
        guard isLocalMaterializedEntry(entry) else {
            return false
        }
        if case .downloading = entry.cloudSyncState {
            return false
        }
        return true
    }

    // MARK: - Discovery & Non-Blocking Cache

    /// Returns built-in actions applicable to `entries` followed by cached external
    /// Automator workflows and macOS Shortcuts. Never blocks the calling thread.
    public func availableActions(for entries: [FileEntry]) -> [QuickActionDescriptor] {
        let eligible = entries.filter { Self.isLocalMaterializedEntry($0) }
        guard !eligible.isEmpty else { return [] }

        var actions = builtInActions(for: eligible)
        let snapshot = cache.withLock { $0 }
        actions.append(contentsOf: snapshot.automatorActions)
        actions.append(contentsOf: snapshot.shortcutActions)
        return actions
    }

    /// Returns cached external Automator workflows and macOS Shortcuts without blocking.
    public func cachedExternalActions() -> (automator: [QuickActionDescriptor], shortcuts: [QuickActionDescriptor]) {
        let snapshot = cache.withLock { $0 }
        return (automator: snapshot.automatorActions, shortcuts: snapshot.shortcutActions)
    }

    /// Triggers an off-main-actor refresh of Automator workflows and Shortcuts if stale or forced.
    @discardableResult
    public func refreshExternalActionsAsync(force: Bool = false) -> Task<Void, Never> {
        Task.detached(priority: .utility) { [self] in
            self.refreshExternalActionsNow(force: force)
        }
    }

    /// Synchronously refreshes the discovery cache (intended to run off the main actor or in tests).
    public func refreshExternalActionsNow(force: Bool = false) {
        let shouldRun: Bool = cache.withLock { cache in
            if cache.isRefreshing {
                return false
            }
            if !force, let last = cache.lastRefresh {
                let withinTTL = Date().timeIntervalSince(last) < cacheTTL
                if withinTTL && !haveServiceDirectoriesChanged(since: cache.directoryModDates) {
                    return false
                }
            }
            cache.isRefreshing = true
            return true
        }
        guard shouldRun else { return }

        let modDates = currentServiceDirectoryModDates()
        let automator = discoverAutomatorWorkflows()
        let shortcuts = discoverShortcuts()

        cache.withLock { cache in
            cache.automatorActions = automator
            cache.shortcutActions = shortcuts
            cache.directoryModDates = modDates
            cache.lastRefresh = Date()
            cache.isRefreshing = false
        }
    }

    public func invalidateCache() {
        cache.withLock { cache in
            cache.lastRefresh = nil
            cache.directoryModDates.removeAll()
        }
    }

    // MARK: - Built-in Actions

    public func builtInActions(for entries: [FileEntry]) -> [QuickActionDescriptor] {
        let eligible = entries.filter { Self.isLocalMaterializedEntry($0) }
        guard !eligible.isEmpty else { return [] }

        var result: [QuickActionDescriptor] = []

        let hasLocalImages = eligible.contains { !$0.isDirectory && $0.isImage }
        if hasLocalImages {
            for transform in ImageTransform.allCases {
                result.append(
                    QuickActionDescriptor(
                        id: "builtin.image.\(transform.rawValue)",
                        title: transform.localizedTitle,
                        symbolName: symbolName(for: transform),
                        kind: .imageTransform(transform),
                        category: .builtIn
                    )
                )
            }
        }

        let hasPDFSources = eligible.contains { entry in
            !entry.isDirectory && (entry.isImage || entry.fileExtension.lowercased() == "pdf")
        }
        if hasPDFSources {
            result.append(
                QuickActionDescriptor(
                    id: "builtin.createPDF",
                    title: GotooL10n.text(
                        "quickActions.createPDF",
                        defaultValue: "Create PDF",
                        comment: "Built-in Quick Action to create a PDF from selected images or PDFs"
                    ),
                    symbolName: "doc.richtext",
                    kind: .createPDF,
                    category: .builtIn
                )
            )
        }

        return result
    }

    private func symbolName(for transform: ImageTransform) -> String {
        switch transform {
        case .rotateLeft90: return "rotate.left"
        case .rotateRight90: return "rotate.right"
        case .flipHorizontal: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .flipVertical: return "arrow.up.and.down.righttriangle.up.righttriangle.down"
        }
    }

    // MARK: - Local PDF Creation

    /// Creates a combined local PDF from selected local image and/or PDF files.
    public static func createPDF(from urls: [URL]) -> Result<URL, FileOpError> {
        createPDF(from: urls, destinationURL: nil, shrinkPreset: nil, cancelToken: nil)
    }

    /// Creates a combined local PDF from selected local image and/or PDF files, optionally writing to a custom destination and shrinking the merged output.
    public static func createPDF(
        from urls: [URL],
        destinationURL: URL?,
        shrinkPreset: PDFShrinkPreset? = nil,
        cancelToken: ToolOperationCancelToken? = nil
    ) -> Result<URL, FileOpError> {
        let fileURLs = urls.filter(\.isFileURL)
        guard let firstURL = fileURLs.first else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "quickActions.error.noLocalFiles",
                        defaultValue: "No local files selected.",
                        comment: "Quick Actions error when no local files are selected"
                    )
                )
            )
        }

        let pdfDocument = PDFDocument()
        var insertedPages = 0

        for url in fileURLs {
            if cancelToken?.isCancelled == true || Task.isCancelled {
                return .failure(
                    FileOpError(
                        message: GotooL10n.text(
                            "convert.error.cancelled",
                            defaultValue: "Conversion was cancelled."
                        )
                    )
                )
            }
            if url.pathExtension.lowercased() == "pdf" {
                if let sourcePDF = PDFDocument(url: url) {
                    for pageIndex in 0..<sourcePDF.pageCount {
                        if cancelToken?.isCancelled == true || Task.isCancelled {
                            return .failure(
                                FileOpError(
                                    message: GotooL10n.text(
                                        "convert.error.cancelled",
                                        defaultValue: "Conversion was cancelled."
                                    )
                                )
                            )
                        }
                        if let page = sourcePDF.page(at: pageIndex)?.copy() as? PDFPage {
                            pdfDocument.insert(page, at: insertedPages)
                            insertedPages += 1
                        }
                    }
                }
            } else if let image = NSImage(contentsOf: url), let page = PDFPage(image: image) {
                pdfDocument.insert(page, at: insertedPages)
                insertedPages += 1
            }
        }

        guard insertedPages > 0 else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "quickActions.error.noPDFSources",
                        defaultValue: "Select one or more local images or PDF files to create a PDF.",
                        comment: "Quick Actions error when selected files cannot be converted to PDF"
                    )
                )
            )
        }

        let targetURL: URL
        if let destinationURL {
            targetURL = destinationURL
        } else {
            let destinationDir = firstURL.deletingLastPathComponent()
            let baseStem: String
            if fileURLs.count == 1 {
                let stem = firstURL.deletingPathExtension().lastPathComponent
                baseStem = stem.isEmpty ? "Combined" : stem
            } else {
                let stem = firstURL.deletingPathExtension().lastPathComponent
                baseStem = stem.isEmpty ? "Combined" : "\(stem) Combined"
            }
            targetURL = FileService.uniqueTarget(destinationDir, "\(baseStem).pdf")
        }

        do {
            try FileManager.default.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
        } catch {
            return .failure(FileOpError.from(error, action: "createPDF"))
        }

        if let shrinkPreset {
            switch MediaConversionService.shrinkPDF(
                document: pdfDocument,
                to: targetURL,
                preset: shrinkPreset,
                cancelToken: cancelToken
            ) {
            case .success:
                return .success(targetURL)
            case .failure(let err):
                return .failure(err)
            }
        }

        guard pdfDocument.write(to: targetURL) else {
            return .failure(
                FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "quickActions.error.writePDFFailed",
                            defaultValue: "Could not save PDF \"%@\".",
                            comment: "Quick Actions error when writing generated PDF fails"
                        ),
                        targetURL.lastPathComponent
                    )
                )
            )
        }

        return .success(targetURL)
    }

    // MARK: - Asynchronous Execution (Off Main Actor)

    /// Executes a Quick Action off the main actor and returns structured status & affected directories.
    public func execute(_ action: QuickActionDescriptor, on urls: [URL]) async -> QuickActionExecutionResult {
        let localURLs = urls.filter(\.isFileURL)
        guard !localURLs.isEmpty else {
            return QuickActionExecutionResult(
                succeeded: false,
                message: GotooL10n.text(
                    "quickActions.error.noLocalFiles",
                    defaultValue: "No local files selected.",
                    comment: "Quick Actions error when no local files are selected"
                )
            )
        }

        return await Task.detached(priority: .userInitiated) { [self] in
            self.executeSynchronously(action, on: localURLs)
        }.value
    }

    private func executeSynchronously(_ action: QuickActionDescriptor, on localURLs: [URL]) -> QuickActionExecutionResult {
        let baseDirectories = uniqueParentDirectories(of: localURLs)

        switch action.kind {
        case .imageTransform(let transform):
            let imageURLs = localURLs.filter { url in
                guard let utType = UTType(filenameExtension: url.pathExtension) else { return false }
                return utType.conforms(to: .image)
            }
            guard !imageURLs.isEmpty else {
                return QuickActionExecutionResult(
                    succeeded: false,
                    message: GotooL10n.text(
                        "quickActions.error.noLocalImages",
                        defaultValue: "Select local image files for this Quick Action.",
                        comment: "Quick Actions error when no local image files are selected"
                    )
                )
            }
            var succeededURLs: [URL] = []
            var lastError: String?
            for url in imageURLs {
                switch ImageToolsService.transformImage(at: url, transform: transform, overwrite: true) {
                case .success(let output):
                    succeededURLs.append(output)
                case .failure(let error):
                    lastError = error.message
                }
            }
            let okCount = succeededURLs.count
            if okCount > 0 {
                let message = String(
                    format: GotooL10n.text(
                        "quickActions.status.imageTransformDone",
                        defaultValue: "%@: updated %lld of %lld images",
                        comment: "Quick Actions status after completing image transform"
                    ),
                    transform.localizedTitle,
                    Int64(okCount),
                    Int64(imageURLs.count)
                )
                return QuickActionExecutionResult(
                    succeeded: true,
                    message: message,
                    outputURLs: succeededURLs,
                    affectedDirectories: uniqueParentDirectories(of: succeededURLs)
                )
            }
            return QuickActionExecutionResult(
                succeeded: false,
                message: lastError
                    ?? String(
                        format: GotooL10n.text(
                            "quickActions.error.actionFailed",
                            defaultValue: "Quick Action \"%@\" failed.",
                            comment: "Generic Quick Action failure status message"
                        ),
                        action.title
                    ),
                affectedDirectories: baseDirectories
            )

        case .createPDF:
            switch Self.createPDF(from: localURLs) {
            case .success(let pdfURL):
                let message = String(
                    format: GotooL10n.text(
                        "quickActions.status.pdfCreated",
                        defaultValue: "Created PDF \"%@\"",
                        comment: "Quick Actions status when PDF creation succeeds"
                    ),
                    pdfURL.lastPathComponent
                )
                return QuickActionExecutionResult(
                    succeeded: true,
                    message: message,
                    outputURLs: [pdfURL],
                    affectedDirectories: uniqueParentDirectories(of: [pdfURL] + localURLs)
                )
            case .failure(let error):
                return QuickActionExecutionResult(
                    succeeded: false,
                    message: error.message,
                    affectedDirectories: baseDirectories
                )
            }

        case .automatorWorkflow(let workflowURL):
            let stdinPayload = localURLs.map(\.path).joined(separator: "\n") + "\n"
            do {
                let output = try commandRunner(automatorPath, ["-i", "-", workflowURL.path], stdinPayload)
                if output.exitCode == 0 {
                    let message = String(
                        format: GotooL10n.text(
                            "quickActions.status.completed",
                            defaultValue: "Ran Quick Action \"%@\"",
                            comment: "Quick Actions status when an Automator workflow or Shortcut finishes"
                        ),
                        action.title
                    )
                    return QuickActionExecutionResult(
                        succeeded: true,
                        message: message,
                        affectedDirectories: baseDirectories
                    )
                }
                let detail = trimmedErrorDetail(stderr: output.stderr, stdout: output.stdout)
                let message = failureMessage(actionTitle: action.title, detail: detail, exitCode: output.exitCode)
                return QuickActionExecutionResult(
                    succeeded: false,
                    message: message,
                    affectedDirectories: baseDirectories
                )
            } catch {
                let message = failureMessage(actionTitle: action.title, detail: error.localizedDescription, exitCode: nil)
                return QuickActionExecutionResult(
                    succeeded: false,
                    message: message,
                    affectedDirectories: baseDirectories
                )
            }

        case .shortcut(let shortcutName):
            var args = ["run", shortcutName]
            for url in localURLs {
                args.append("-i")
                args.append(url.path)
            }
            do {
                let output = try commandRunner(shortcutsPath, args, nil)
                if output.exitCode == 0 {
                    let message = String(
                        format: GotooL10n.text(
                            "quickActions.status.completed",
                            defaultValue: "Ran Quick Action \"%@\"",
                            comment: "Quick Actions status when an Automator workflow or Shortcut finishes"
                        ),
                        action.title
                    )
                    return QuickActionExecutionResult(
                        succeeded: true,
                        message: message,
                        affectedDirectories: baseDirectories
                    )
                }
                let detail = trimmedErrorDetail(stderr: output.stderr, stdout: output.stdout)
                let message = failureMessage(actionTitle: action.title, detail: detail, exitCode: output.exitCode)
                return QuickActionExecutionResult(
                    succeeded: false,
                    message: message,
                    affectedDirectories: baseDirectories
                )
            } catch {
                let message = failureMessage(actionTitle: action.title, detail: error.localizedDescription, exitCode: nil)
                return QuickActionExecutionResult(
                    succeeded: false,
                    message: message,
                    affectedDirectories: baseDirectories
                )
            }
        }
    }

    // MARK: - Discovery Internals

    private func discoverAutomatorWorkflows() -> [QuickActionDescriptor] {
        let fm = FileManager.default
        var seenPaths: Set<String> = []
        var descriptors: [QuickActionDescriptor] = []

        for dir in serviceDirectories {
            guard
                let items = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                continue
            }
            for item in items where item.pathExtension.lowercased() == "workflow" {
                let standardized = item.standardizedFileURL.path
                guard !seenPaths.contains(standardized) else { continue }
                let docWflow = item.appendingPathComponent("Contents/document.wflow")
                let infoPlist = item.appendingPathComponent("Contents/Info.plist")
                guard fm.fileExists(atPath: docWflow.path) || fm.fileExists(atPath: infoPlist.path) else {
                    continue
                }
                seenPaths.insert(standardized)
                let title = resolvedWorkflowTitle(at: item)
                descriptors.append(
                    QuickActionDescriptor(
                        id: "automator.\(standardized)",
                        title: title,
                        symbolName: "gearshape.2",
                        kind: .automatorWorkflow(item),
                        category: .automator
                    )
                )
            }
        }

        return descriptors.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func resolvedWorkflowTitle(at workflowURL: URL) -> String {
        let fallback = workflowURL.deletingPathExtension().lastPathComponent
        let infoURL = workflowURL.appendingPathComponent("Contents/Info.plist")
        guard
            let data = try? Data(contentsOf: infoURL),
            let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else {
            return fallback
        }
        if let services = plist["NSServices"] as? [[String: Any]],
            let menuDict = services.first?["NSMenuItem"] as? [String: Any],
            let defaultTitle = menuDict["default"] as? String
        {
            let trimmed = defaultTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return fallback
    }

    private func discoverShortcuts() -> [QuickActionDescriptor] {
        guard FileManager.default.isExecutableFile(atPath: shortcutsPath) || shortcutsPath != Self.defaultShortcutsPath else {
            return []
        }
        guard let output = try? commandRunner(shortcutsPath, ["list"], nil), output.exitCode == 0 else {
            return []
        }
        var seen: Set<String> = []
        var descriptors: [QuickActionDescriptor] = []
        for rawLine in output.stdout.components(separatedBy: .newlines) {
            let name = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !seen.contains(name) else { continue }
            seen.insert(name)
            descriptors.append(
                QuickActionDescriptor(
                    id: "shortcut.\(name)",
                    title: name,
                    symbolName: "square.2.layers.3d",
                    kind: .shortcut(name),
                    category: .shortcut
                )
            )
        }
        return descriptors.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func currentServiceDirectoryModDates() -> [String: Date] {
        let fm = FileManager.default
        var dates: [String: Date] = [:]
        for dir in serviceDirectories {
            if let attrs = try? fm.attributesOfItem(atPath: dir.path),
                let modDate = attrs[.modificationDate] as? Date
            {
                dates[dir.path] = modDate
            }
        }
        return dates
    }

    private func haveServiceDirectoriesChanged(since previous: [String: Date]) -> Bool {
        currentServiceDirectoryModDates() != previous
    }

    private func uniqueParentDirectories(of urls: [URL]) -> [URL] {
        var seen: Set<String> = []
        var dirs: [URL] = []
        for url in urls where url.isFileURL {
            let parent = url.deletingLastPathComponent().standardizedFileURL
            if seen.insert(parent.path).inserted {
                dirs.append(parent)
            }
        }
        return dirs
    }

    private func trimmedErrorDetail(stderr: String, stdout: String) -> String {
        let primary = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty {
            return primary
        }
        return stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func failureMessage(actionTitle: String, detail: String, exitCode: Int32?) -> String {
        if !detail.isEmpty {
            return String(
                format: GotooL10n.text(
                    "quickActions.error.actionFailedDetail",
                    defaultValue: "Quick Action \"%@\" failed: %@",
                    comment: "Quick Action failure status message with error details"
                ),
                actionTitle,
                detail
            )
        }
        if let exitCode {
            return String(
                format: GotooL10n.text(
                    "quickActions.error.actionFailedExitCode",
                    defaultValue: "Quick Action \"%@\" failed (exit code %lld).",
                    comment: "Quick Action failure status message with process exit code"
                ),
                actionTitle,
                Int64(exitCode)
            )
        }
        return String(
            format: GotooL10n.text(
                "quickActions.error.actionFailed",
                defaultValue: "Quick Action \"%@\" failed.",
                comment: "Generic Quick Action failure status message"
            ),
            actionTitle
        )
    }

    // MARK: - Default Process Runner

    private static func defaultRunProcess(
        executablePath: String,
        arguments: [String],
        stdinText: String?
    ) throws -> QuickActionProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let standardInput: SubprocessRunner.StandardInput = stdinText.map { .data(Data($0.utf8)) } ?? .inherit
        let result = try SubprocessRunner.run(
            process,
            options: SubprocessRunner.Options(standardInput: standardInput)
        )
        let stdout = String(data: result.stdout, encoding: .utf8) ?? ""
        let stderr = String(data: result.stderr, encoding: .utf8) ?? ""
        return QuickActionProcessOutput(exitCode: result.terminationStatus, stdout: stdout, stderr: stderr)
    }
}
