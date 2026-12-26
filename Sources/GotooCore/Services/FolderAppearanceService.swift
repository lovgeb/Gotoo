import Darwin
import Foundation

/// Persisted custom symbol and/or color override stored in a folder's `com.gotoo.folder.appearance` xattr.
public struct FolderAppearanceOverride: Codable, Hashable, Sendable {
    public var symbolName: String?
    public var colorHex: String?

    public init(symbolName: String? = nil, colorHex: String? = nil) {
        let trimmedSymbol = symbolName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedColor = colorHex?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.symbolName = (trimmedSymbol?.isEmpty ?? true) ? nil : trimmedSymbol
        self.colorHex = (trimmedColor?.isEmpty ?? true) ? nil : trimmedColor
    }

    public var isEmpty: Bool {
        (symbolName?.isEmpty ?? true) && (colorHex?.isEmpty ?? true)
    }
}

/// Classification priority tier explaining why a folder received its symbol.
public enum FolderSymbolSource: String, Codable, Hashable, Sendable {
    case userOverride = "user_override"
    case finderSpecialFolder = "finder_special_folder"
    case nameKeyword = "name_keyword"
    case codeProject = "code_project"
    case majorityFileKind = "majority_file_kind"
    case leadingFileKind = "leading_file_kind"
    case foldersOnly = "folders_only"
    case empty = "empty"
    case locked = "locked"
    case generic = "generic"
}

/// Resolved appearance for rendering a local folder icon across Icon, List, and Column views.
public struct FolderResolvedAppearance: Hashable, Sendable {
    public let symbolName: String?
    public let colorHex: String?
    public let source: FolderSymbolSource
    public let automaticSymbolName: String?
    public let automaticSource: FolderSymbolSource
    public let automaticReasonDetail: String?
    public let hasUserOverride: Bool
    public let modificationDate: Date?
    public let attributeModificationDate: Date?

    public init(
        symbolName: String?,
        colorHex: String?,
        source: FolderSymbolSource,
        automaticSymbolName: String? = nil,
        automaticSource: FolderSymbolSource = .generic,
        automaticReasonDetail: String? = nil,
        hasUserOverride: Bool = false,
        modificationDate: Date? = nil,
        attributeModificationDate: Date? = nil
    ) {
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.source = source
        self.automaticSymbolName = automaticSymbolName
        self.automaticSource = automaticSource
        self.automaticReasonDetail = automaticReasonDetail
        self.hasUserOverride = hasUserOverride
        self.modificationDate = modificationDate
        self.attributeModificationDate = attributeModificationDate
    }

    /// Composite cache key fragment used by `ThumbnailService` (replaces generic `"folder#<size>"`).
    public var cacheKeyFragment: String {
        let sym = symbolName ?? "none"
        let col = colorHex?.uppercased() ?? "default"
        let special = (source == .finderSpecialFolder && symbolName == nil && colorHex == nil) ? "special" : "std"
        return "\(sym)#\(col)#\(special)"
    }

    /// Localized explanation of why Gotoo chose the automatic symbol for this folder.
    public var automaticReasonDescription: String {
        switch automaticSource {
        case .finderSpecialFolder:
            return GotooL10n.text(
                "folderAppearance.reason.finderSpecial",
                defaultValue: "Automatic: Finder special folder"
            )
        case .nameKeyword:
            if let detail = automaticReasonDetail, !detail.isEmpty {
                return String(
                    format: GotooL10n.text(
                        "folderAppearance.reason.nameKeywordDetail",
                        defaultValue: "Automatic: Folder name (%@)"
                    ),
                    detail
                )
            }
            return GotooL10n.text(
                "folderAppearance.reason.nameKeyword",
                defaultValue: "Automatic: Folder name keyword"
            )
        case .codeProject:
            if let detail = automaticReasonDetail, !detail.isEmpty {
                return String(
                    format: GotooL10n.text(
                        "folderAppearance.reason.codeProjectDetail",
                        defaultValue: "Automatic: Code project (%@)"
                    ),
                    detail
                )
            }
            return GotooL10n.text(
                "folderAppearance.reason.codeProject",
                defaultValue: "Automatic: Code project"
            )
        case .majorityFileKind:
            if let detail = automaticReasonDetail, !detail.isEmpty {
                return String(
                    format: GotooL10n.text(
                        "folderAppearance.reason.majorityKindDetail",
                        defaultValue: "Automatic: Mostly %@"
                    ),
                    detail
                )
            }
            return GotooL10n.text(
                "folderAppearance.reason.majorityKind",
                defaultValue: "Automatic: Majority file kind"
            )
        case .leadingFileKind:
            if let detail = automaticReasonDetail, !detail.isEmpty {
                return String(
                    format: GotooL10n.text(
                        "folderAppearance.reason.leadingKindDetail",
                        defaultValue: "Automatic: Contains %@"
                    ),
                    detail
                )
            }
            return GotooL10n.text(
                "folderAppearance.reason.leadingKind",
                defaultValue: "Automatic: Leading file kind"
            )
        case .foldersOnly:
            return GotooL10n.text(
                "folderAppearance.reason.foldersOnly",
                defaultValue: "Automatic: Contains subfolders only"
            )
        case .empty:
            return GotooL10n.text(
                "folderAppearance.reason.empty",
                defaultValue: "Automatic: Empty folder"
            )
        case .locked:
            return GotooL10n.text(
                "folderAppearance.reason.locked",
                defaultValue: "Automatic: Protected folder"
            )
        case .userOverride, .generic:
            return GotooL10n.text(
                "folderAppearance.reason.generic",
                defaultValue: "Automatic: Standard folder"
            )
        }
    }
}

/// Curated symbol categories exposed in the folder symbol picker sheet.
public enum FolderSymbolCategory: String, CaseIterable, Hashable, Sendable {
    case all
    case work
    case code
    case media
    case files
    case objects

    public var localizedTitle: String {
        switch self {
        case .all:
            return GotooL10n.text("folderPicker.category.all", defaultValue: "All")
        case .work:
            return GotooL10n.text("folderPicker.category.work", defaultValue: "Work")
        case .code:
            return GotooL10n.text("folderPicker.category.code", defaultValue: "Code")
        case .media:
            return GotooL10n.text("folderPicker.category.media", defaultValue: "Media")
        case .files:
            return GotooL10n.text("folderPicker.category.files", defaultValue: "Files")
        case .objects:
            return GotooL10n.text("folderPicker.category.objects", defaultValue: "Objects")
        }
    }
}

/// Metadata entry for a selectable SF Symbol in the folder symbol picker sheet.
public struct FolderSymbolOption: Hashable, Sendable {
    public let symbolName: String
    public let category: FolderSymbolCategory
    public let keywords: [String]

    public init(symbolName: String, category: FolderSymbolCategory, keywords: [String]) {
        self.symbolName = symbolName
        self.category = category
        self.keywords = keywords
    }
}

/// Curated catalog of SF Symbols available in `FolderSymbolPickerSheetController`.
public enum FolderSymbolCatalog {
    public static let options: [FolderSymbolOption] = [
        // Work
        FolderSymbolOption(symbolName: "briefcase.fill", category: .work, keywords: ["work", "business", "project", "client", "office"]),
        FolderSymbolOption(symbolName: "person.2.fill", category: .work, keywords: ["clients", "team", "people", "contacts", "hr"]),
        FolderSymbolOption(symbolName: "doc.text.fill", category: .work, keywords: ["invoice", "invoices", "contract", "report", "document"]),
        FolderSymbolOption(symbolName: "banknote.fill", category: .work, keywords: ["finance", "tax", "taxes", "money", "billing", "receipt"]),
        FolderSymbolOption(symbolName: "building.2.fill", category: .work, keywords: ["company", "enterprise", "organization", "legal"]),
        FolderSymbolOption(symbolName: "calendar", category: .work, keywords: ["schedule", "events", "plan", "meeting", "roadmap"]),
        FolderSymbolOption(symbolName: "chart.bar.fill", category: .work, keywords: ["analytics", "metrics", "data", "spreadsheet", "stats"]),
        FolderSymbolOption(symbolName: "checklist", category: .work, keywords: ["tasks", "todo", "review", "sprint", "checklist"]),
        // Code
        FolderSymbolOption(symbolName: "chevron.left.forwardslash.chevron.right", category: .code, keywords: ["code", "dev", "repo", "git", "source"]),
        FolderSymbolOption(symbolName: "swift", category: .code, keywords: ["swift", "ios", "macos", "xcode", "apple"]),
        FolderSymbolOption(symbolName: "terminal.fill", category: .code, keywords: ["scripts", "cli", "shell", "bash", "automation"]),
        FolderSymbolOption(symbolName: "shippingbox.fill", category: .code, keywords: ["package", "cargo", "npm", "build", "release", "dist"]),
        FolderSymbolOption(symbolName: "hammer.fill", category: .code, keywords: ["tools", "xcode", "build", "compile", "sdk"]),
        FolderSymbolOption(symbolName: "gearshape.fill", category: .code, keywords: ["config", "settings", "dotfiles", "preferences"]),
        FolderSymbolOption(symbolName: "server.rack", category: .code, keywords: ["server", "infra", "docker", "cloud", "backend"]),
        FolderSymbolOption(symbolName: "cpu.fill", category: .code, keywords: ["ai", "ml", "hardware", "engine", "compute"]),
        // Media
        FolderSymbolOption(symbolName: "photo.fill", category: .media, keywords: ["photos", "images", "pictures", "gallery", "wallpaper"]),
        FolderSymbolOption(symbolName: "camera.fill", category: .media, keywords: ["scans", "camera", "raw", "photography", "capture"]),
        FolderSymbolOption(symbolName: "film.fill", category: .media, keywords: ["videos", "movies", "clips", "cinema", "footage"]),
        FolderSymbolOption(symbolName: "music.note", category: .media, keywords: ["music", "audio", "songs", "sound", "tracks"]),
        FolderSymbolOption(symbolName: "mic.fill", category: .media, keywords: ["podcasts", "voice", "recordings", "interviews"]),
        FolderSymbolOption(symbolName: "paintbrush.fill", category: .media, keywords: ["design", "art", "figma", "sketch", "creative", "ui"]),
        FolderSymbolOption(symbolName: "viewfinder", category: .media, keywords: ["screenshots", "screen", "captures", "preview"]),
        FolderSymbolOption(symbolName: "textformat", category: .media, keywords: ["fonts", "typography", "typeface"]),
        // Files
        FolderSymbolOption(symbolName: "doc.richtext.fill", category: .files, keywords: ["pdf", "pdfs", "ebook", "manual", "paper"]),
        FolderSymbolOption(symbolName: "book.fill", category: .files, keywords: ["books", "reading", "library", "study", "research"]),
        FolderSymbolOption(symbolName: "note.text", category: .files, keywords: ["notes", "markdown", "journal", "memo", "wiki"]),
        FolderSymbolOption(symbolName: "archivebox.fill", category: .files, keywords: ["archive", "backup", "backups", "zip", "old"]),
        FolderSymbolOption(symbolName: "doc.on.doc.fill", category: .files, keywords: ["templates", "copies", "presets", "boilerplates"]),
        FolderSymbolOption(symbolName: "tablecells.fill", category: .files, keywords: ["spreadsheets", "csv", "excel", "numbers", "tables"]),
        FolderSymbolOption(symbolName: "play.rectangle.fill", category: .files, keywords: ["presentations", "slides", "keynote", "deck"]),
        FolderSymbolOption(symbolName: "opticaldiscdrive.fill", category: .files, keywords: ["dmg", "iso", "disk", "installers"]),
        // Objects
        FolderSymbolOption(symbolName: "star.fill", category: .objects, keywords: ["favorite", "starred", "important", "featured"]),
        FolderSymbolOption(symbolName: "heart.fill", category: .objects, keywords: ["personal", "health", "love", "saved"]),
        FolderSymbolOption(symbolName: "bookmark.fill", category: .objects, keywords: ["bookmarks", "references", "saved", "reading"]),
        FolderSymbolOption(symbolName: "airplane", category: .objects, keywords: ["travel", "trips", "flights", "vacation"]),
        FolderSymbolOption(symbolName: "graduationcap.fill", category: .objects, keywords: ["education", "school", "courses", "learning", "university"]),
        FolderSymbolOption(symbolName: "gamecontroller.fill", category: .objects, keywords: ["games", "gaming", "roms", "mods"]),
        FolderSymbolOption(symbolName: "lock.fill", category: .objects, keywords: ["private", "secure", "vault", "secret", "locked"]),
        FolderSymbolOption(symbolName: "tray.fill", category: .objects, keywords: ["inbox", "triage", "staging", "incoming"]),
    ]

    public static func filtered(category: FolderSymbolCategory, query: String) -> [FolderSymbolOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return options.filter { item in
            if category != .all && item.category != category {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            if item.symbolName.lowercased().contains(trimmed) {
                return true
            }
            return item.keywords.contains { $0.lowercased().contains(trimmed) }
        }
    }
}

private final class FolderScanCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        let value = cancelled
        lock.unlock()
        return value
    }
}

/// Bounded-concurrency Swift 6 actor that classifies local directories for semantic folder symbols
/// and reads/writes move-safe per-folder custom symbols and colors in `com.gotoo.folder.appearance`.
public actor FolderAppearanceService {
    public static let shared = FolderAppearanceService()
    public static let xattrName = "com.gotoo.folder.appearance"

    public let maxConcurrentScans: Int
    public let maxCachedEntries: Int

    private struct CacheKey: Hashable {
        let path: String
        let automaticEnabled: Bool
    }

    private struct CacheEntry {
        var result: FolderResolvedAppearance
        var accessOrder: UInt64
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var cache: [CacheKey: CacheEntry] = [:]
    private var accessCounter: UInt64 = 0
    private var activeScans: Int = 0
    private var waiters: [Waiter] = []

    public init(maxConcurrentScans: Int = 4, maxCachedEntries: Int = 2048) {
        self.maxConcurrentScans = max(1, maxConcurrentScans)
        self.maxCachedEntries = max(1, maxCachedEntries)
    }

    // MARK: - Eligibility

    /// Matches `DirectorySizeCache.isEligibleDirectory(at:)` so shallow classification skips remote,
    /// archive, symlink, package, and unmaterialized cloud-only directories.
    public nonisolated static func isEligibleDirectory(at url: URL) -> Bool {
        DirectorySizeCache.isEligibleDirectory(at: url)
    }

    /// Matches `DirectorySizeCache.isEligible(entry:)` for local non-package directory entries.
    public nonisolated static func isEligible(entry: FileEntry) -> Bool {
        DirectorySizeCache.isEligible(entry: entry)
    }

    /// Fast synchronous check (no disk I/O) used by context menus and cells to decide whether an entry
    /// is a local customizable folder candidate.
    public nonisolated static func isLocalFolderCandidate(_ entry: FileEntry) -> Bool {
        guard entry.isDirectory,
            !entry.isPackage,
            !entry.isRemote,
            !entry.isArchiveMember,
            !entry.isSymlink,
            entry.url.isFileURL
        else {
            return false
        }
        if case .cloudOnly = entry.cloudSyncState {
            return false
        }
        return true
    }

    // MARK: - Extended Attribute Persistence

    /// Reads `com.gotoo.folder.appearance` using `getxattr` with `XATTR_NOFOLLOW`.
    public nonisolated static func readOverride(for url: URL) -> FolderAppearanceOverride? {
        guard url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path
        let len = getxattr(path, xattrName, nil, 0, 0, XATTR_NOFOLLOW)
        guard len > 0 else { return nil }
        var buf = Data(count: len)
        let readLen = buf.withUnsafeMutableBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return getxattr(path, xattrName, base, len, 0, XATTR_NOFOLLOW)
        }
        guard readLen > 0 else { return nil }
        guard let decoded = try? JSONDecoder().decode(FolderAppearanceOverride.self, from: buf.prefix(readLen)) else {
            return nil
        }
        return decoded.isEmpty ? nil : decoded
    }

    /// Writes or clears `com.gotoo.folder.appearance` using `setxattr` / `removexattr` with `XATTR_NOFOLLOW`.
    public nonisolated static func writeOverride(_ override: FolderAppearanceOverride?, for url: URL) throws {
        guard url.isFileURL else {
            throw FileOpError(
                message: GotooL10n.text(
                    "folderAppearance.error.nonLocal",
                    defaultValue: "Folder symbols and colors can only be customized for local folders."
                )
            )
        }
        let path = url.standardizedFileURL.path
        if let override, !override.isEmpty {
            let data = try JSONEncoder().encode(override)
            let rc = data.withUnsafeBytes { ptr -> Int32 in
                guard let base = ptr.baseAddress else { return -1 }
                return setxattr(path, xattrName, base, data.count, 0, XATTR_NOFOLLOW)
            }
            if rc != 0 {
                let code = errno
                let reason = String(cString: strerror(code))
                throw FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "folderAppearance.error.writeFailed",
                            defaultValue: "Could not save folder appearance for \"%@\": %@"
                        ),
                        url.lastPathComponent,
                        reason
                    )
                )
            }
        } else {
            let rc = removexattr(path, xattrName, XATTR_NOFOLLOW)
            if rc != 0 && errno != ENOATTR {
                let code = errno
                let reason = String(cString: strerror(code))
                throw FileOpError(
                    message: String(
                        format: GotooL10n.text(
                            "folderAppearance.error.clearFailed",
                            defaultValue: "Could not reset folder appearance for \"%@\": %@"
                        ),
                        url.lastPathComponent,
                        reason
                    )
                )
            }
        }
    }

    // MARK: - Cached Async Resolution

    private nonisolated static func currentTimestamps(for url: URL) -> (mod: Date?, attrMod: Date?) {
        var freshURL = URL(fileURLWithPath: url.standardizedFileURL.path)
        freshURL.removeCachedResourceValue(forKey: .contentModificationDateKey)
        freshURL.removeCachedResourceValue(forKey: .attributeModificationDateKey)
        let values = try? freshURL.resourceValues(forKeys: [.contentModificationDateKey, .attributeModificationDateKey])
        return (values?.contentModificationDate, values?.attributeModificationDate)
    }

    public func cachedAppearance(for url: URL, automaticEnabled: Bool = true) -> FolderResolvedAppearance? {
        let key = CacheKey(path: url.standardizedFileURL.path, automaticEnabled: automaticEnabled)
        guard var entry = cache[key] else { return nil }
        let stamps = Self.currentTimestamps(for: url)
        guard entry.result.modificationDate == stamps.mod,
            entry.result.attributeModificationDate == stamps.attrMod
        else {
            cache.removeValue(forKey: key)
            return nil
        }
        accessCounter &+= 1
        entry.accessOrder = accessCounter
        cache[key] = entry
        return entry.result
    }

    public func appearance(for entry: FileEntry, automaticEnabled: Bool = true) async -> FolderResolvedAppearance? {
        guard Self.isLocalFolderCandidate(entry) else { return nil }
        return await appearance(for: entry.url, automaticEnabled: automaticEnabled)
    }

    public func appearance(for url: URL, automaticEnabled: Bool = true) async -> FolderResolvedAppearance? {
        guard !Task.isCancelled else { return nil }
        guard Self.isEligibleDirectory(at: url) else { return nil }

        let key = CacheKey(path: url.standardizedFileURL.path, automaticEnabled: automaticEnabled)
        let stampsBefore = Self.currentTimestamps(for: url)
        if var existing = cache[key] {
            if existing.result.modificationDate == stampsBefore.mod
                && existing.result.attributeModificationDate == stampsBefore.attrMod
            {
                accessCounter &+= 1
                existing.accessOrder = accessCounter
                cache[key] = existing
                return existing.result
            }
            cache.removeValue(forKey: key)
        }

        let acquired = await acquireSlot()
        guard acquired else { return nil }
        defer { releaseSlot() }

        if Task.isCancelled {
            return nil
        }

        let stampsAtStart = Self.currentTimestamps(for: url)
        if var existing = cache[key],
            existing.result.modificationDate == stampsAtStart.mod,
            existing.result.attributeModificationDate == stampsAtStart.attrMod
        {
            accessCounter &+= 1
            existing.accessOrder = accessCounter
            cache[key] = existing
            return existing.result
        }

        let cancelFlag = FolderScanCancellationFlag()
        let workTask = Task.detached(priority: .utility) { () -> FolderResolvedAppearance in
            Self.classifyDirectory(at: url, automaticEnabled: automaticEnabled, isCancelled: { cancelFlag.isCancelled })
        }
        let resolved = await withTaskCancellationHandler {
            await workTask.value
        } onCancel: {
            cancelFlag.cancel()
            workTask.cancel()
        }

        guard !Task.isCancelled && !cancelFlag.isCancelled else {
            return nil
        }

        let stampsAfter = Self.currentTimestamps(for: url)
        let finalResult = FolderResolvedAppearance(
            symbolName: resolved.symbolName,
            colorHex: resolved.colorHex,
            source: resolved.source,
            automaticSymbolName: resolved.automaticSymbolName,
            automaticSource: resolved.automaticSource,
            automaticReasonDetail: resolved.automaticReasonDetail,
            hasUserOverride: resolved.hasUserOverride,
            modificationDate: stampsAfter.mod ?? stampsAtStart.mod,
            attributeModificationDate: stampsAfter.attrMod ?? stampsAtStart.attrMod
        )
        store(finalResult, forKey: key)
        return finalResult
    }

    public func invalidate(url: URL) {
        let path = url.standardizedFileURL.path
        cache.removeValue(forKey: CacheKey(path: path, automaticEnabled: true))
        cache.removeValue(forKey: CacheKey(path: path, automaticEnabled: false))
    }

    public func invalidate(urls: [URL]) {
        for url in urls {
            invalidate(url: url)
        }
    }

    public func clear() {
        cache.removeAll()
    }

    public var cachedCount: Int { cache.count }

    private func store(_ result: FolderResolvedAppearance, forKey key: CacheKey) {
        accessCounter &+= 1
        cache[key] = CacheEntry(result: result, accessOrder: accessCounter)
        while cache.count > maxCachedEntries {
            if let oldestKey = cache.min(by: { $0.value.accessOrder < $1.value.accessOrder })?.key {
                cache.removeValue(forKey: oldestKey)
            } else {
                break
            }
        }
    }

    private func acquireSlot() async -> Bool {
        if Task.isCancelled { return false }
        if activeScans < maxConcurrentScans {
            activeScans += 1
            return true
        }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                if activeScans < maxConcurrentScans {
                    activeScans += 1
                    continuation.resume(returning: true)
                    return
                }
                waiters.append(Waiter(id: waiterID, continuation: continuation))
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let idx = waiters.firstIndex(where: { $0.id == id }) {
            let waiter = waiters.remove(at: idx)
            waiter.continuation.resume(returning: false)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume(returning: true)
            return
        }
        activeScans = max(0, activeScans - 1)
    }

    // MARK: - Strict 9-Level Classification Priority

    /// Classifies a local directory synchronously (called on background utility tasks or unit tests).
    /// Priority order:
    /// 1. User xattr override (`com.gotoo.folder.appearance`)
    /// 2. Finder special folder icon
    /// 3. Localized and English folder name keywords
    /// 4. Shallow code project markers (`.git`, `Package.swift`, `package.json`, `Cargo.toml`, `go.mod`, `.xcodeproj`)
    /// 5. Majority file kind (≥ 3 files with ≥ 60% of one kind)
    /// 6. Leading file kind
    /// 7. Folders-only
    /// 8. Empty
    /// 9. Locked fallback
    public nonisolated static func classifyDirectory(
        at url: URL,
        automaticEnabled: Bool = true,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> FolderResolvedAppearance {
        let userOverride = readOverride(for: url)
        let hasUserOverride = userOverride != nil

        let autoResult = classifyAutomatic(at: url, isCancelled: isCancelled)

        // Priority 1: User xattr override
        if let userOverride {
            if let customSymbol = userOverride.symbolName {
                return FolderResolvedAppearance(
                    symbolName: customSymbol,
                    colorHex: userOverride.colorHex,
                    source: .userOverride,
                    automaticSymbolName: autoResult.symbolName,
                    automaticSource: autoResult.source,
                    automaticReasonDetail: autoResult.detail,
                    hasUserOverride: true
                )
            }
            // Color-only override: preserve automatic symbol when automatic symbols are enabled
            if automaticEnabled {
                return FolderResolvedAppearance(
                    symbolName: autoResult.symbolName,
                    colorHex: userOverride.colorHex,
                    source: .userOverride,
                    automaticSymbolName: autoResult.symbolName,
                    automaticSource: autoResult.source,
                    automaticReasonDetail: autoResult.detail,
                    hasUserOverride: true
                )
            }
            return FolderResolvedAppearance(
                symbolName: nil,
                colorHex: userOverride.colorHex,
                source: .userOverride,
                automaticSymbolName: autoResult.symbolName,
                automaticSource: autoResult.source,
                automaticReasonDetail: autoResult.detail,
                hasUserOverride: true
            )
        }

        guard automaticEnabled else {
            let source: FolderSymbolSource = autoResult.source == .finderSpecialFolder ? .finderSpecialFolder : .generic
            return FolderResolvedAppearance(
                symbolName: nil,
                colorHex: nil,
                source: source,
                automaticSymbolName: autoResult.symbolName,
                automaticSource: autoResult.source,
                automaticReasonDetail: autoResult.detail,
                hasUserOverride: hasUserOverride
            )
        }

        return FolderResolvedAppearance(
            symbolName: autoResult.symbolName,
            colorHex: nil,
            source: autoResult.source,
            automaticSymbolName: autoResult.symbolName,
            automaticSource: autoResult.source,
            automaticReasonDetail: autoResult.detail,
            hasUserOverride: false
        )
    }

    private nonisolated static func classifyAutomatic(
        at url: URL,
        isCancelled: @Sendable () -> Bool
    ) -> (symbolName: String?, source: FolderSymbolSource, detail: String?) {
        // Priority 2: Finder special folder icon
        if isFinderSpecialFolder(url) {
            return (nil, .finderSpecialFolder, nil)
        }

        // Priority 3: Localized and English folder name keywords
        let folderName = url.lastPathComponent
        if let keywordMatch = matchNameKeyword(folderName: folderName) {
            return (keywordMatch.symbolName, .nameKeyword, keywordMatch.matchedKeyword)
        }

        if isCancelled() {
            return (nil, .generic, nil)
        }

        // Shallow top-level scan (skipping hidden files except `.git` check)
        let fm = FileManager.default
        let allItems: [URL]
        do {
            allItems = try fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isHiddenKey],
                options: []
            )
        } catch {
            // Priority 9: Locked fallback when directory cannot be enumerated
            return ("lock.fill", .locked, nil)
        }

        if isCancelled() {
            return (nil, .generic, nil)
        }

        // Priority 4: Shallow code project markers
        if let marker = detectCodeProjectMarker(in: allItems) {
            return (marker.symbolName, .codeProject, marker.markerName)
        }

        // Filter visible entries for content classification
        var kindCounts: [ContentKind: Int] = [:]
        var regularFileCount = 0
        var subfolderCount = 0

        for child in allItems {
            if isCancelled() {
                return (nil, .generic, nil)
            }
            let name = child.lastPathComponent
            if name.hasPrefix(".") {
                continue
            }
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isHiddenKey])
            if values?.isHidden == true {
                continue
            }
            let isDir = values?.isDirectory == true
            let isPkg = values?.isPackage == true
            if isDir && !isPkg {
                subfolderCount += 1
            } else {
                regularFileCount += 1
                if let kind = ContentKind.classify(extension: child.pathExtension) {
                    kindCounts[kind, default: 0] += 1
                }
            }
        }

        // Priority 5: Majority file kind (≥ 3 files with ≥ 60% of one kind)
        if regularFileCount >= 3,
            let top = kindCounts.max(by: { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key.priorityOrder > rhs.key.priorityOrder
            })
        {
            let ratio = Double(top.value) / Double(regularFileCount)
            if ratio >= 0.6 {
                return (top.key.symbolName, .majorityFileKind, top.key.localizedPluralLabel)
            }
        }

        // Priority 6: Leading file kind
        if regularFileCount > 0,
            let top = kindCounts.max(by: { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value < rhs.value }
                return lhs.key.priorityOrder > rhs.key.priorityOrder
            })
        {
            return (top.key.symbolName, .leadingFileKind, top.key.localizedPluralLabel)
        }

        // Priority 7: Folders-only
        if regularFileCount == 0 && subfolderCount > 0 {
            return ("rectangle.stack.fill", .foldersOnly, nil)
        }

        // Priority 8: Empty
        if regularFileCount == 0 && subfolderCount == 0 {
            return ("tray", .empty, nil)
        }

        return (nil, .generic, nil)
    }

    // MARK: - Priority 2: Finder Special Folders

    public nonisolated static func isFinderSpecialFolder(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL.path
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path

        if standardized == home || standardized == "/Applications" || standardized == "/Library" || standardized == "/Users" {
            return true
        }

        let specialSubpaths = [
            "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
            "Public", "Applications", "Library", "Developer", "Sites", ".Trash",
        ]
        for sub in specialSubpaths where standardized == (home as NSString).appendingPathComponent(sub) {
            return true
        }

        let searchPaths: [FileManager.SearchPathDirectory] = [
            .desktopDirectory, .documentDirectory, .downloadsDirectory,
            .picturesDirectory, .moviesDirectory, .musicDirectory,
            .applicationDirectory, .libraryDirectory, .sharedPublicDirectory,
            .trashDirectory,
        ]
        for dir in searchPaths {
            if let resolved = fm.urls(for: dir, in: .userDomainMask).first?.standardizedFileURL.path,
                resolved == standardized
            {
                return true
            }
        }
        return false
    }

    // MARK: - Priority 3: Localized & English Name Keywords

    private struct NameKeywordRule: Sendable {
        let symbolName: String
        let l10nKey: String
        let englishKeywords: [String]
    }

    private nonisolated static let nameKeywordRules: [NameKeywordRule] = [
        NameKeywordRule(
            symbolName: "doc.text.fill",
            l10nKey: "folderSymbol.keywords.invoices",
            englishKeywords: ["invoice", "invoices", "billing", "bill", "bills", "receipt", "receipts"]
        ),
        NameKeywordRule(
            symbolName: "person.2.fill",
            l10nKey: "folderSymbol.keywords.clients",
            englishKeywords: ["client", "clients", "customer", "customers", "contacts", "team"]
        ),
        NameKeywordRule(
            symbolName: "banknote.fill",
            l10nKey: "folderSymbol.keywords.finance",
            englishKeywords: ["tax", "taxes", "finance", "financial", "accounting", "budget", "payroll"]
        ),
        NameKeywordRule(
            symbolName: "briefcase.fill",
            l10nKey: "folderSymbol.keywords.projects",
            englishKeywords: ["project", "projects", "work", "workspace", "workspaces", "business"]
        ),
        NameKeywordRule(
            symbolName: "paintbrush.fill",
            l10nKey: "folderSymbol.keywords.design",
            englishKeywords: ["design", "designs", "figma", "sketch", "mockup", "mockups", "artwork", "branding"]
        ),
        NameKeywordRule(
            symbolName: "viewfinder",
            l10nKey: "folderSymbol.keywords.screenshots",
            englishKeywords: ["screenshot", "screenshots", "capture", "captures", "screencap"]
        ),
        NameKeywordRule(
            symbolName: "camera.fill",
            l10nKey: "folderSymbol.keywords.scans",
            englishKeywords: ["scan", "scans", "scanned", "camera", "raw"]
        ),
        NameKeywordRule(
            symbolName: "photo.fill",
            l10nKey: "folderSymbol.keywords.photos",
            englishKeywords: ["photo", "photos", "picture", "pictures", "image", "images", "wallpaper", "wallpapers", "album", "albums"]
        ),
        NameKeywordRule(
            symbolName: "film.fill",
            l10nKey: "folderSymbol.keywords.videos",
            englishKeywords: ["video", "videos", "movie", "movies", "footage", "clips", "recordings"]
        ),
        NameKeywordRule(
            symbolName: "music.note",
            l10nKey: "folderSymbol.keywords.audio",
            englishKeywords: ["music", "audio", "songs", "sound", "sounds", "podcast", "podcasts"]
        ),
        NameKeywordRule(
            symbolName: "book.fill",
            l10nKey: "folderSymbol.keywords.books",
            englishKeywords: ["book", "books", "ebook", "ebooks", "reading", "library", "papers", "research"]
        ),
        NameKeywordRule(
            symbolName: "note.text",
            l10nKey: "folderSymbol.keywords.notes",
            englishKeywords: ["note", "notes", "journal", "diary", "wiki", "memo", "memos"]
        ),
        NameKeywordRule(
            symbolName: "archivebox.fill",
            l10nKey: "folderSymbol.keywords.archive",
            englishKeywords: ["archive", "archives", "backup", "backups", "old", "legacy"]
        ),
        NameKeywordRule(
            symbolName: "doc.on.doc.fill",
            l10nKey: "folderSymbol.keywords.templates",
            englishKeywords: ["template", "templates", "preset", "presets", "boilerplate"]
        ),
        NameKeywordRule(
            symbolName: "textformat",
            l10nKey: "folderSymbol.keywords.fonts",
            englishKeywords: ["font", "fonts", "typeface", "typography"]
        ),
        NameKeywordRule(
            symbolName: "terminal.fill",
            l10nKey: "folderSymbol.keywords.scripts",
            englishKeywords: ["script", "scripts", "bin", "cli", "automation", "dotfiles"]
        ),
        NameKeywordRule(
            symbolName: "chevron.left.forwardslash.chevron.right",
            l10nKey: "folderSymbol.keywords.code",
            englishKeywords: ["code", "dev", "src", "source", "repos", "repositories", "github"]
        ),
        NameKeywordRule(
            symbolName: "airplane",
            l10nKey: "folderSymbol.keywords.travel",
            englishKeywords: ["travel", "trip", "trips", "vacation", "flights", "itinerary"]
        ),
        NameKeywordRule(
            symbolName: "graduationcap.fill",
            l10nKey: "folderSymbol.keywords.education",
            englishKeywords: ["course", "courses", "study", "school", "university", "class", "classes", "learning"]
        ),
        NameKeywordRule(
            symbolName: "gamecontroller.fill",
            l10nKey: "folderSymbol.keywords.games",
            englishKeywords: ["game", "games", "gaming", "roms", "mods"]
        ),
        NameKeywordRule(
            symbolName: "tray.fill",
            l10nKey: "folderSymbol.keywords.inbox",
            englishKeywords: ["inbox", "incoming", "staging", "triage", "unsorted"]
        ),
        NameKeywordRule(
            symbolName: "lock.fill",
            l10nKey: "folderSymbol.keywords.private",
            englishKeywords: ["private", "vault", "secret", "secrets", "confidential", "legal", "contracts"]
        ),
    ]

    /// Static localization references so `scripts/check-localization.py` verifies all keyword catalog entries.
    private nonisolated static func staticLocalizedKeywordBundle() -> [String: String] {
        [
            "folderSymbol.keywords.invoices": GotooL10n.text(
                "folderSymbol.keywords.invoices", defaultValue: "invoice,invoices,billing,bill,bills,receipt,receipts"
            ),
            "folderSymbol.keywords.clients": GotooL10n.text(
                "folderSymbol.keywords.clients", defaultValue: "client,clients,customer,customers,contacts,team"
            ),
            "folderSymbol.keywords.finance": GotooL10n.text(
                "folderSymbol.keywords.finance", defaultValue: "tax,taxes,finance,financial,accounting,budget,payroll"
            ),
            "folderSymbol.keywords.projects": GotooL10n.text(
                "folderSymbol.keywords.projects", defaultValue: "project,projects,work,workspace,workspaces,business"
            ),
            "folderSymbol.keywords.design": GotooL10n.text(
                "folderSymbol.keywords.design", defaultValue: "design,designs,figma,sketch,mockup,mockups,artwork,branding"
            ),
            "folderSymbol.keywords.screenshots": GotooL10n.text(
                "folderSymbol.keywords.screenshots", defaultValue: "screenshot,screenshots,capture,captures,screencap"
            ),
            "folderSymbol.keywords.scans": GotooL10n.text(
                "folderSymbol.keywords.scans", defaultValue: "scan,scans,scanned,camera,raw"
            ),
            "folderSymbol.keywords.photos": GotooL10n.text(
                "folderSymbol.keywords.photos", defaultValue: "photo,photos,picture,pictures,image,images,wallpaper,wallpapers,album,albums"
            ),
            "folderSymbol.keywords.videos": GotooL10n.text(
                "folderSymbol.keywords.videos", defaultValue: "video,videos,movie,movies,footage,clips,recordings"
            ),
            "folderSymbol.keywords.audio": GotooL10n.text(
                "folderSymbol.keywords.audio", defaultValue: "music,audio,songs,sound,sounds,podcast,podcasts"
            ),
            "folderSymbol.keywords.books": GotooL10n.text(
                "folderSymbol.keywords.books", defaultValue: "book,books,ebook,ebooks,reading,library,papers,research"
            ),
            "folderSymbol.keywords.notes": GotooL10n.text(
                "folderSymbol.keywords.notes", defaultValue: "note,notes,journal,diary,wiki,memo,memos"
            ),
            "folderSymbol.keywords.archive": GotooL10n.text(
                "folderSymbol.keywords.archive", defaultValue: "archive,archives,backup,backups,old,legacy"
            ),
            "folderSymbol.keywords.templates": GotooL10n.text(
                "folderSymbol.keywords.templates", defaultValue: "template,templates,preset,presets,boilerplate"
            ),
            "folderSymbol.keywords.fonts": GotooL10n.text(
                "folderSymbol.keywords.fonts", defaultValue: "font,fonts,typeface,typography"
            ),
            "folderSymbol.keywords.scripts": GotooL10n.text(
                "folderSymbol.keywords.scripts", defaultValue: "script,scripts,bin,cli,automation,dotfiles"
            ),
            "folderSymbol.keywords.code": GotooL10n.text(
                "folderSymbol.keywords.code", defaultValue: "code,dev,src,source,repos,repositories,github"
            ),
            "folderSymbol.keywords.travel": GotooL10n.text(
                "folderSymbol.keywords.travel", defaultValue: "travel,trip,trips,vacation,flights,itinerary"
            ),
            "folderSymbol.keywords.education": GotooL10n.text(
                "folderSymbol.keywords.education", defaultValue: "course,courses,study,school,university,class,classes,learning"
            ),
            "folderSymbol.keywords.games": GotooL10n.text(
                "folderSymbol.keywords.games", defaultValue: "game,games,gaming,roms,mods"
            ),
            "folderSymbol.keywords.inbox": GotooL10n.text(
                "folderSymbol.keywords.inbox", defaultValue: "inbox,incoming,staging,triage,unsorted"
            ),
            "folderSymbol.keywords.private": GotooL10n.text(
                "folderSymbol.keywords.private", defaultValue: "private,vault,secret,secrets,confidential,legal,contracts"
            ),
        ]
    }

    private nonisolated static let localizedKeywordTable: [(symbolName: String, keywords: [String])] = {
        let currentMap = staticLocalizedKeywordBundle()
        return nameKeywordRules.map { rule in
            var combined = Set<String>(rule.englishKeywords.map { $0.lowercased() })
            for raw in [
                currentMap[rule.l10nKey] ?? "",
                GotooL10n.text(rule.l10nKey, localeIdentifier: "zh-Hans"),
                GotooL10n.text(rule.l10nKey, localeIdentifier: "en"),
            ] {
                for part in raw.split(separator: ",") {
                    let kw = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !kw.isEmpty && kw != rule.l10nKey.lowercased() {
                        combined.insert(kw)
                    }
                }
            }
            return (rule.symbolName, Array(combined).sorted { $0.count > $1.count })
        }
    }()

    public nonisolated static func matchNameKeyword(folderName: String) -> (symbolName: String, matchedKeyword: String)? {
        let lowered = folderName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowered.isEmpty else { return nil }
        let tokens = Set(
            lowered.components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        )
        for entry in localizedKeywordTable {
            for kw in entry.keywords {
                let isASCII = kw.utf8.allSatisfy { $0 < 128 }
                if isASCII {
                    if lowered == kw || tokens.contains(kw) {
                        return (entry.symbolName, kw)
                    }
                } else {
                    if lowered.contains(kw) {
                        return (entry.symbolName, kw)
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Priority 4: Shallow Code Project Markers

    private nonisolated static func detectCodeProjectMarker(in items: [URL]) -> (symbolName: String, markerName: String)? {
        let names = Set(items.map(\.lastPathComponent))
        if names.contains("Package.swift") {
            return ("swift", "Package.swift")
        }
        if let xcodeproj = items.first(where: { $0.pathExtension.lowercased() == "xcodeproj" }) {
            return ("hammer.fill", xcodeproj.lastPathComponent)
        }
        if names.contains("Cargo.toml") {
            return ("chevron.left.forwardslash.chevron.right", "Cargo.toml")
        }
        if names.contains("go.mod") {
            return ("chevron.left.forwardslash.chevron.right", "go.mod")
        }
        if names.contains("package.json") {
            return ("chevron.left.forwardslash.chevron.right", "package.json")
        }
        if names.contains(".git") {
            return ("chevron.left.forwardslash.chevron.right", ".git")
        }
        return nil
    }

    // MARK: - Priority 5 & 6: Content File Kinds

    private enum ContentKind: Hashable, Sendable {
        case image
        case video
        case audio
        case pdf
        case document
        case spreadsheet
        case presentation
        case archive
        case code
        case font
        case diskImage

        var priorityOrder: Int {
            switch self {
            case .code: return 0
            case .image: return 1
            case .video: return 2
            case .audio: return 3
            case .pdf: return 4
            case .document: return 5
            case .spreadsheet: return 6
            case .presentation: return 7
            case .archive: return 8
            case .font: return 9
            case .diskImage: return 10
            }
        }

        var symbolName: String {
            switch self {
            case .image: return "photo.fill"
            case .video: return "film.fill"
            case .audio: return "music.note"
            case .pdf: return "doc.richtext.fill"
            case .document: return "doc.text.fill"
            case .spreadsheet: return "tablecells.fill"
            case .presentation: return "play.rectangle.fill"
            case .archive: return "archivebox.fill"
            case .code: return "chevron.left.forwardslash.chevron.right"
            case .font: return "textformat"
            case .diskImage: return "opticaldiscdrive.fill"
            }
        }

        var localizedPluralLabel: String {
            switch self {
            case .image:
                return GotooL10n.text("folderAppearance.kind.images", defaultValue: "images")
            case .video:
                return GotooL10n.text("folderAppearance.kind.videos", defaultValue: "videos")
            case .audio:
                return GotooL10n.text("folderAppearance.kind.audio", defaultValue: "audio files")
            case .pdf:
                return GotooL10n.text("folderAppearance.kind.pdfs", defaultValue: "PDFs")
            case .document:
                return GotooL10n.text("folderAppearance.kind.documents", defaultValue: "documents")
            case .spreadsheet:
                return GotooL10n.text("folderAppearance.kind.spreadsheets", defaultValue: "spreadsheets")
            case .presentation:
                return GotooL10n.text("folderAppearance.kind.presentations", defaultValue: "presentations")
            case .archive:
                return GotooL10n.text("folderAppearance.kind.archives", defaultValue: "archives")
            case .code:
                return GotooL10n.text("folderAppearance.kind.code", defaultValue: "source files")
            case .font:
                return GotooL10n.text("folderAppearance.kind.fonts", defaultValue: "fonts")
            case .diskImage:
                return GotooL10n.text("folderAppearance.kind.diskImages", defaultValue: "disk images")
            }
        }

        static func classify(extension rawExt: String) -> ContentKind? {
            let ext = rawExt.lowercased()
            guard !ext.isEmpty else { return nil }
            switch ext {
            case "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg", "psd", "raw", "cr2", "nef", "arw", "dng":
                return .image
            case "mp4", "mov", "m4v", "mkv", "avi", "webm", "wmv", "flv", "mts":
                return .video
            case "mp3", "m4a", "wav", "flac", "aac", "ogg", "aiff", "opus", "wma":
                return .audio
            case "pdf":
                return .pdf
            case "doc", "docx", "rtf", "txt", "md", "markdown", "pages", "odt", "epub":
                return .document
            case "xls", "xlsx", "csv", "tsv", "numbers", "ods":
                return .spreadsheet
            case "ppt", "pptx", "key", "odp":
                return .presentation
            case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst":
                return .archive
            case "swift", "py", "js", "ts", "tsx", "jsx", "rs", "go", "c", "h", "cpp", "hpp", "m", "mm", "java", "kt", "rb", "php", "sh", "zsh",
                "json", "yaml", "yml", "toml", "html", "css", "scss", "sql":
                return .code
            case "ttf", "otf", "woff", "woff2":
                return .font
            case "dmg", "iso", "img", "pkg":
                return .diskImage
            default:
                return nil
            }
        }
    }
}
