import AppKit

/// A single breadcrumb segment resolved for `StatusBarPathView` or `PathBarView`.
public struct PathBarBreadcrumbSegment: Equatable, Sendable {
    public let title: String
    public let url: URL
    public let hasSiblingMenu: Bool
    public let cloudAccountID: UUID?
    public let cloudFolderID: String?
    public let leadingSymbol: String?
    public let isArchiveRoot: Bool
    public let usesAccentSymbolTint: Bool

    public init(
        title: String,
        url: URL,
        hasSiblingMenu: Bool = false,
        cloudAccountID: UUID? = nil,
        cloudFolderID: String? = nil,
        leadingSymbol: String? = nil,
        isArchiveRoot: Bool = false,
        usesAccentSymbolTint: Bool = false
    ) {
        self.title = title
        self.url = url
        self.hasSiblingMenu = hasSiblingMenu
        self.cloudAccountID = cloudAccountID
        self.cloudFolderID = cloudFolderID
        self.leadingSymbol = leadingSymbol
        self.isArchiveRoot = isArchiveRoot
        self.usesAccentSymbolTint = usesAccentSymbolTint
    }

    @MainActor
    public var ancestorItem: PathBarView.AncestorItem {
        PathBarView.AncestorItem(
            title: title,
            url: url,
            cloudAccountID: cloudAccountID,
            cloudFolderID: cloudFolderID
        )
    }
}

/// Resolved breadcrumb segments split into visible items and depth-truncated ancestors.
public struct PathBarBreadcrumbChain: Equatable, Sendable {
    public let visibleSegments: [PathBarBreadcrumbSegment]
    public let truncatedAncestors: [PathBarBreadcrumbSegment]

    public init(
        visibleSegments: [PathBarBreadcrumbSegment],
        truncatedAncestors: [PathBarBreadcrumbSegment] = []
    ) {
        self.visibleSegments = visibleSegments
        self.truncatedAncestors = truncatedAncestors
    }
}

/// Pure ancestor-chain formatting and drag-validation helpers shared between
/// `StatusBarPathView` and `PathBarView`.
public enum PathBarBreadcrumbHelper {

    public static let defaultMaxVisibleSegments = 5

    // MARK: - Ancestor Chain Formatting

    /// Splits a full segment list into visible tail segments and depth-truncated leading ancestors.
    public static func splitVisibleAndTruncated(
        _ segments: [PathBarBreadcrumbSegment],
        maxVisible: Int = defaultMaxVisibleSegments
    ) -> PathBarBreadcrumbChain {
        let limit = max(1, maxVisible)
        guard segments.count > limit else {
            return PathBarBreadcrumbChain(visibleSegments: segments, truncatedAncestors: [])
        }
        let splitIndex = segments.count - limit
        return PathBarBreadcrumbChain(
            visibleSegments: Array(segments[splitIndex...]),
            truncatedAncestors: Array(segments[..<splitIndex])
        )
    }

    /// Resolves a local filesystem path into home-relative or volume-root breadcrumb segments.
    public static func resolveLocalChain(
        for url: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        homeTitle: String,
        rootTitle: String = "Macintosh HD",
        hasSiblingMenu: Bool = true,
        maxVisible: Int = defaultMaxVisibleSegments
    ) -> PathBarBreadcrumbChain {
        let std = url.standardizedFileURL
        let home = homeDirectory.standardizedFileURL
        var chain: [PathBarBreadcrumbSegment] = []

        if std.path == home.path || std.path.hasPrefix(home.path + "/") {
            chain.append(PathBarBreadcrumbSegment(title: homeTitle, url: home, hasSiblingMenu: hasSiblingMenu))
            let rel = String(std.path.dropFirst(home.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !rel.isEmpty {
                var running = home
                for comp in rel.split(separator: "/") {
                    running = running.appendingPathComponent(String(comp))
                    chain.append(PathBarBreadcrumbSegment(title: String(comp), url: running, hasSiblingMenu: hasSiblingMenu))
                }
            }
        } else {
            var running = URL(fileURLWithPath: "/")
            for (index, comp) in std.pathComponents.enumerated() {
                if index == 0 {
                    chain.append(PathBarBreadcrumbSegment(title: rootTitle, url: running, hasSiblingMenu: hasSiblingMenu))
                } else {
                    running = running.appendingPathComponent(comp)
                    chain.append(PathBarBreadcrumbSegment(title: comp, url: running, hasSiblingMenu: hasSiblingMenu))
                }
            }
        }

        return splitVisibleAndTruncated(chain, maxVisible: maxVisible)
    }

    /// Resolves cloud breadcrumbs into interactive segments with optional depth truncation.
    public static func resolveCloudChain(
        url: URL,
        accountID: UUID,
        provider: CloudProviderKind?,
        breadcrumbs: [CloudBreadcrumb],
        fallbackTitle: String,
        maxVisible: Int = defaultMaxVisibleSegments
    ) -> PathBarBreadcrumbChain {
        let fallbackID = CloudLocationURL.parse(url)?.remoteID ?? provider?.rootFolderID ?? "root"
        let effectiveCrumbs = breadcrumbs.isEmpty ? [CloudBreadcrumb(id: fallbackID, name: fallbackTitle)] : breadcrumbs
        let segments = effectiveCrumbs.map { crumb -> PathBarBreadcrumbSegment in
            let targetURL = provider.map { CloudLocationURL.make(provider: $0, accountID: accountID, remoteID: crumb.id) } ?? url
            return PathBarBreadcrumbSegment(
                title: crumb.name,
                url: targetURL,
                hasSiblingMenu: false,
                cloudAccountID: accountID,
                cloudFolderID: crumb.id
            )
        }
        return splitVisibleAndTruncated(segments, maxVisible: maxVisible)
    }

    /// Resolves a remote server path into root + directory breadcrumb segments.
    public static func resolveRemoteChain(
        serverID: UUID,
        serverTitle: String,
        remotePath: String,
        maxVisible: Int = defaultMaxVisibleSegments
    ) -> PathBarBreadcrumbChain {
        var segments: [PathBarBreadcrumbSegment] = [
            PathBarBreadcrumbSegment(
                title: serverTitle,
                url: RemoteLocationURL.make(serverID: serverID, remotePath: "/"),
                hasSiblingMenu: false
            )
        ]
        let cleanPath = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !cleanPath.isEmpty {
            var running = ""
            for comp in cleanPath.split(separator: "/") {
                running += "/\(comp)"
                segments.append(
                    PathBarBreadcrumbSegment(
                        title: String(comp),
                        url: RemoteLocationURL.make(serverID: serverID, remotePath: running),
                        hasSiblingMenu: false
                    )
                )
            }
        }
        return splitVisibleAndTruncated(segments, maxVisible: maxVisible)
    }

    /// Resolves an archive virtual location into host parent folders, archive root, and internal subdirectories.
    public static func resolveArchiveChain(
        archiveURL: URL,
        internalPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        homeTitle: String,
        rootTitle: String = "Macintosh HD",
        maxHostSegments: Int = 2,
        maxInternalSegments: Int = 3,
        includeDroppedHostInTruncated: Bool = false
    ) -> PathBarBreadcrumbChain {
        let parentDir = archiveURL.deletingLastPathComponent().standardizedFileURL
        let fullHost = resolveLocalChain(
            for: parentDir,
            homeDirectory: homeDirectory,
            homeTitle: homeTitle,
            rootTitle: rootTitle,
            hasSiblingMenu: false,
            maxVisible: .max
        ).visibleSegments

        var truncated: [PathBarBreadcrumbSegment] = []
        let visibleHost: [PathBarBreadcrumbSegment]
        if fullHost.count > maxHostSegments {
            let split = fullHost.count - maxHostSegments
            if includeDroppedHostInTruncated {
                truncated.append(contentsOf: fullHost[..<split])
            }
            visibleHost = Array(fullHost[split...])
        } else {
            visibleHost = fullHost
        }

        let archiveRoot = PathBarBreadcrumbSegment(
            title: archiveURL.lastPathComponent,
            url: ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: ""),
            hasSiblingMenu: false,
            leadingSymbol: "doc.zipper",
            isArchiveRoot: true
        )

        let internalComps = internalPath.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        var fullInternal: [PathBarBreadcrumbSegment] = []
        var runningInternal = ""
        for comp in internalComps {
            runningInternal = runningInternal.isEmpty ? comp : "\(runningInternal)/\(comp)"
            fullInternal.append(
                PathBarBreadcrumbSegment(
                    title: comp,
                    url: ArchiveLocationURL.make(archiveURL: archiveURL, internalPath: runningInternal),
                    hasSiblingMenu: false
                )
            )
        }
        let visibleInternal: [PathBarBreadcrumbSegment]
        if fullInternal.count > maxInternalSegments {
            let split = fullInternal.count - maxInternalSegments
            if includeDroppedHostInTruncated {
                truncated.append(contentsOf: fullInternal[..<split])
            }
            visibleInternal = Array(fullInternal[split...])
        } else {
            visibleInternal = fullInternal
        }

        return PathBarBreadcrumbChain(
            visibleSegments: visibleHost + [archiveRoot] + visibleInternal,
            truncatedAncestors: truncated
        )
    }

    // MARK: - Drag & Drop Validation

    /// Classification of a single local item dropped onto `PathBarView` or `StatusBarPathView`.
    public enum PathBarDropTarget: Equatable, Sendable {
        case navigateFolder(URL)
        case revealFile(URL)
    }

    /// Returns the single local folder URL if the dragged payload is eligible for drop-to-navigate.
    public static func singleFolderNavigationTarget(
        urls: [URL],
        isDirectoryCheck: (URL) -> Bool
    ) -> URL? {
        guard urls.count == 1, let first = urls.first, first.isFileURL, isDirectoryCheck(first) else {
            return nil
        }
        return first
    }

    /// Validates a single-folder drop-to-navigate payload on the path bar background / trailing area.
    public static func validateSingleFolderNavigationDrop(
        urls: [URL],
        isDirectoryCheck: (URL) -> Bool
    ) -> NSDragOperation {
        singleFolderNavigationTarget(urls: urls, isDirectoryCheck: isDirectoryCheck) != nil ? .link : []
    }

    /// Classifies a single local dropped URL as either a folder navigation target or a regular-file reveal target.
    public static func singlePathBarDropTarget(
        urls: [URL],
        itemCheck: (URL) -> (exists: Bool, isDirectory: Bool)
    ) -> PathBarDropTarget? {
        guard urls.count == 1, let first = urls.first, first.isFileURL else {
            return nil
        }
        let check = itemCheck(first)
        guard check.exists else { return nil }
        return check.isDirectory ? .navigateFolder(first) : .revealFile(first)
    }

    /// Validates a single local folder or regular-file drop on the path bar.
    public static func validateSinglePathBarDrop(
        urls: [URL],
        itemCheck: (URL) -> (exists: Bool, isDirectory: Bool)
    ) -> NSDragOperation {
        singlePathBarDropTarget(urls: urls, itemCheck: itemCheck) != nil ? .link : []
    }

    /// Filters ancestor items to those that accept the dragged file URLs.
    @MainActor
    public static func droppableAncestors(
        from ancestors: [PathBarView.AncestorItem],
        urls: [URL],
        isCopy: Bool,
        resolveDropOperation: ([URL], URL, Bool) -> NSDragOperation
    ) -> [PathBarView.AncestorItem] {
        guard !urls.isEmpty else { return [] }
        return ancestors.filter { ancestor in
            !resolveDropOperation(urls, ancestor.url, isCopy).isEmpty
        }
    }

    /// Returns the first valid drag operation across any droppable ancestor in the overflow menu.
    @MainActor
    public static func validateOverflowAncestorDrop(
        ancestors: [PathBarView.AncestorItem],
        urls: [URL],
        isCopy: Bool,
        resolveDropOperation: ([URL], URL, Bool) -> NSDragOperation
    ) -> NSDragOperation {
        for ancestor in droppableAncestors(from: ancestors, urls: urls, isCopy: isCopy, resolveDropOperation: resolveDropOperation) {
            let op = resolveDropOperation(urls, ancestor.url, isCopy)
            if !op.isEmpty {
                return op
            }
        }
        return []
    }

    @MainActor
    public static func isExistingLocalDirectory(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    @MainActor
    public static func localItemExistence(_ url: URL) -> (exists: Bool, isDirectory: Bool) {
        guard url.isFileURL else { return (false, false) }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return (exists, isDir.boolValue)
    }

    @MainActor
    public static func canAcceptFileDrop(urls: [URL], destination: URL, isCopy: Bool) -> Bool {
        !FileDragDrop.resolveDropOperation(urls: urls, destination: destination, forceCopy: isCopy).isEmpty
    }

    @MainActor
    public static func droppableAncestors(
        from ancestors: [PathBarView.AncestorItem],
        urls: [URL],
        isCopy: Bool
    ) -> [PathBarView.AncestorItem] {
        droppableAncestors(from: ancestors, urls: urls, isCopy: isCopy) { dragged, dest, forceCopy in
            FileDragDrop.resolveDropOperation(urls: dragged, destination: dest, forceCopy: forceCopy)
        }
    }

    @MainActor
    public static func validateOverflowAncestorDrop(
        ancestors: [PathBarView.AncestorItem],
        urls: [URL],
        isCopy: Bool
    ) -> NSDragOperation {
        validateOverflowAncestorDrop(ancestors: ancestors, urls: urls, isCopy: isCopy) { dragged, dest, forceCopy in
            FileDragDrop.resolveDropOperation(urls: dragged, destination: dest, forceCopy: forceCopy)
        }
    }

    @MainActor
    public static func singleFolderNavigationTarget(from sender: NSDraggingInfo) -> URL? {
        let urls = FileDragDrop.fileURLs(from: sender)
        return singleFolderNavigationTarget(urls: urls, isDirectoryCheck: isExistingLocalDirectory)
    }

    @MainActor
    public static func validateSingleFolderNavigationDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        return validateSingleFolderNavigationDrop(urls: urls, isDirectoryCheck: isExistingLocalDirectory)
    }

    @MainActor
    public static func singlePathBarDropTarget(from sender: NSDraggingInfo) -> PathBarDropTarget? {
        let urls = FileDragDrop.fileURLs(from: sender)
        return singlePathBarDropTarget(urls: urls, itemCheck: localItemExistence)
    }

    @MainActor
    public static func validateSinglePathBarDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FileDragDrop.fileURLs(from: sender)
        return validateSinglePathBarDrop(urls: urls, itemCheck: localItemExistence)
    }

    // MARK: - Optical Alignment

    /// Builds a deduplicated, <= 32-character reference string across all visible breadcrumb titles
    /// so every segment in a row shares the same vertical baseline instead of shifting per-segment
    /// when one segment has descenders (e.g. `tmp` / `Reports`) and another has capitals (`Macintosh HD`).
    /// Returns `nil` when any title contains CJK characters or all titles are empty, signaling callers
    /// to use the shared font-level reference (`GotooTextMetrics.opticalCenterOffsetFromTop(for: font)`).
    public static func opticalReferenceText(for titles: [String]) -> String? {
        var unique = ""
        var seen: Set<Character> = []
        for title in titles {
            if title.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
                return nil
            }
            for ch in title where !ch.isWhitespace {
                if seen.insert(ch).inserted {
                    unique.append(ch)
                    if unique.count >= 32 {
                        return unique
                    }
                }
            }
        }
        return unique.isEmpty ? nil : unique
    }
}
