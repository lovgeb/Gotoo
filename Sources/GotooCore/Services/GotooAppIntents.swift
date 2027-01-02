import AppIntents
import AppKit
import Foundation

/// Recoverable errors surfaced by Gotoo's native AppIntents actions.
public enum GotooIntentError: Error, CustomLocalizedStringResourceConvertible, Equatable, Sendable {
    case workspaceNotFound(String)
    case emptyWorkspaceName
    case invalidFolderURL
    case noValidFilesToStash
    case bookmarkCollectionNotFound(String)
    case savedLinkNotFound(String)
    case invalidWebURL(String)

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .workspaceNotFound(let name):
            return LocalizedStringResource(
                stringLiteral: String(
                    format: GotooL10n.text(
                        "intents.error.workspaceNotFound",
                        defaultValue: "Workspace \"%@\" could not be found in Gotoo."
                    ),
                    name
                )
            )
        case .emptyWorkspaceName:
            return LocalizedStringResource(
                stringLiteral: GotooL10n.text(
                    "intents.error.emptyWorkspaceName",
                    defaultValue: "Please provide a non-empty name for the new workspace."
                )
            )
        case .invalidFolderURL:
            return LocalizedStringResource(
                stringLiteral: GotooL10n.text(
                    "intents.error.invalidFolderURL",
                    defaultValue: "The selected folder could not be opened on this Mac."
                )
            )
        case .noValidFilesToStash:
            return LocalizedStringResource(
                stringLiteral: GotooL10n.text(
                    "intents.error.noValidFilesToStash",
                    defaultValue: "No completed local files were available to add to Gotoo's Stash Shelf."
                )
            )
        case .bookmarkCollectionNotFound(let name):
            return LocalizedStringResource(
                stringLiteral: String(
                    format: GotooL10n.text(
                        "intents.error.bookmarkCollectionNotFound",
                        defaultValue: "Bookmark collection \"%@\" could not be found in Gotoo."
                    ),
                    name
                )
            )
        case .savedLinkNotFound(let title):
            return LocalizedStringResource(
                stringLiteral: String(
                    format: GotooL10n.text(
                        "intents.error.savedLinkNotFound",
                        defaultValue: "Saved link \"%@\" could not be found in Gotoo."
                    ),
                    title
                )
            )
        case .invalidWebURL(let raw):
            return LocalizedStringResource(
                stringLiteral: String(
                    format: GotooL10n.text(
                        "intents.error.invalidWebURL",
                        defaultValue: "Only valid http and https web links are supported: %@"
                    ),
                    raw
                )
            )
        }
    }
}

/// Main-actor routing bridge used by `AppIntents` so production intents drive `SystemDestinationRouter`
/// and `AppState.shared`, while unit tests can inject isolated fixtures cleanly.
@MainActor
public final class GotooIntentRouter {

    public static let shared = GotooIntentRouter()

    public var workspacesProvider: @MainActor () -> [SavedWorkspace]
    public var bookmarkCollectionsProvider: @MainActor () -> [BookmarkCollection]
    public var bookmarkCountForCollectionProvider: @MainActor (UUID) -> Int
    public var savedLinksProvider: @MainActor () -> [SavedBookmark]
    public var openWorkspaceHandler: @MainActor (UUID) -> SavedWorkspace?
    public var openFolderHandler: @MainActor (URL) -> Void
    public var newWorkspaceHandler: @MainActor (String) -> SavedWorkspace?
    public var addFilesToStashHandler: @MainActor ([URL]) -> MenuBarStashDropBanner?
    public var openDedupeStudioHandler: @MainActor (URL?) -> Void
    public var openSmartCleanHandler: @MainActor () -> Void
    public var openBookmarkCollectionHandler: @MainActor (UUID) -> BookmarkCollection?
    public var openSavedLinkHandler: @MainActor (UUID) -> SavedBookmark?
    public var addLinkHandler: @MainActor (URL, String?, UUID?) -> (bookmark: SavedBookmark, isDuplicate: Bool)?

    private init() {
        self.workspacesProvider = { SystemDestinationRouter.shared.workspacesProvider() }
        self.bookmarkCollectionsProvider = { SystemDestinationRouter.shared.bookmarkCollectionsProvider() }
        self.bookmarkCountForCollectionProvider = { collectionID in
            AppState.shared.settings.bookmarks.filter { $0.collectionID == collectionID }.count
        }
        self.savedLinksProvider = { SystemDestinationRouter.shared.savedLinksProvider() }
        self.openWorkspaceHandler = { workspaceID in
            SystemDestinationRouter.shared.activateWorkspace(id: workspaceID)
        }
        self.openFolderHandler = { folderURL in
            let controller = SystemDestinationRouter.ensurePrimaryWindowController()
            controller.openExternalURLs([folderURL], preferCurrentPaneIfSingleLaunch: true)
            SystemDestinationRouter.bringWindowForward(controller)
        }
        self.newWorkspaceHandler = { name in
            let controller = SystemDestinationRouter.ensurePrimaryWindowController()
            let saved = controller.saveCurrentWorkspace(name: name)
            SystemDestinationRouter.bringWindowForward(controller)
            return saved
        }
        self.addFilesToStashHandler = { urls in
            MenuBarPopoverService.stageDroppedURLs(urls, into: AppState.shared)
        }
        self.openDedupeStudioHandler = { folderURL in
            let controller = SystemDestinationRouter.ensurePrimaryWindowController()
            controller.showDedupeStudio(directory: folderURL)
            SystemDestinationRouter.bringWindowForward(controller)
        }
        self.openSmartCleanHandler = {
            SystemDestinationRouter.shared.openSmartClean()
        }
        self.openBookmarkCollectionHandler = { collectionID in
            SystemDestinationRouter.shared.openBookmarkCollection(id: collectionID)
        }
        self.openSavedLinkHandler = { linkID in
            SystemDestinationRouter.shared.openSavedLink(id: linkID)
        }
        self.addLinkHandler = { url, title, collectionID in
            AppState.shared.captureWebBookmark(url: url, title: title, collectionID: collectionID)
        }
    }

    /// Restores all production routing closures (used in test teardown).
    public func resetToDefaults() {
        self.workspacesProvider = { SystemDestinationRouter.shared.workspacesProvider() }
        self.bookmarkCollectionsProvider = { SystemDestinationRouter.shared.bookmarkCollectionsProvider() }
        self.bookmarkCountForCollectionProvider = { collectionID in
            AppState.shared.settings.bookmarks.filter { $0.collectionID == collectionID }.count
        }
        self.savedLinksProvider = { SystemDestinationRouter.shared.savedLinksProvider() }
        self.openWorkspaceHandler = { workspaceID in
            SystemDestinationRouter.shared.activateWorkspace(id: workspaceID)
        }
        self.openFolderHandler = { folderURL in
            let controller = SystemDestinationRouter.ensurePrimaryWindowController()
            controller.openExternalURLs([folderURL], preferCurrentPaneIfSingleLaunch: true)
            SystemDestinationRouter.bringWindowForward(controller)
        }
        self.newWorkspaceHandler = { name in
            let controller = SystemDestinationRouter.ensurePrimaryWindowController()
            let saved = controller.saveCurrentWorkspace(name: name)
            SystemDestinationRouter.bringWindowForward(controller)
            return saved
        }
        self.addFilesToStashHandler = { urls in
            MenuBarPopoverService.stageDroppedURLs(urls, into: AppState.shared)
        }
        self.openDedupeStudioHandler = { folderURL in
            let controller = SystemDestinationRouter.ensurePrimaryWindowController()
            controller.showDedupeStudio(directory: folderURL)
            SystemDestinationRouter.bringWindowForward(controller)
        }
        self.openSmartCleanHandler = {
            SystemDestinationRouter.shared.openSmartClean()
        }
        self.openBookmarkCollectionHandler = { collectionID in
            SystemDestinationRouter.shared.openBookmarkCollection(id: collectionID)
        }
        self.openSavedLinkHandler = { linkID in
            SystemDestinationRouter.shared.openSavedLink(id: linkID)
        }
        self.addLinkHandler = { url, title, collectionID in
            AppState.shared.captureWebBookmark(url: url, title: title, collectionID: collectionID)
        }
    }
}

// MARK: - AppEntities

public struct WorkspaceAppEntity: AppEntity, Hashable, Sendable {

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Workspace")
    public static let defaultQuery = WorkspaceAppEntityQuery()

    public let id: UUID
    public let name: String
    public let iconName: String
    public let tabCount: Int

    public init(id: UUID, name: String, iconName: String = SavedWorkspace.defaultIconName, tabCount: Int = 0) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.tabCount = tabCount
    }

    public init(workspace: SavedWorkspace) {
        self.id = workspace.id
        self.name = workspace.name
        self.iconName = workspace.iconName
        self.tabCount = workspace.tabs.count
    }

    public var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource = "\(tabCount) tabs"
        return DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: name),
            subtitle: subtitle,
            image: .init(systemName: iconName)
        )
    }
}

public struct WorkspaceAppEntityQuery: EntityStringQuery, Sendable {

    public init() {}

    public func entities(for identifiers: [UUID]) async throws -> [WorkspaceAppEntity] {
        let idSet = Set(identifiers)
        return await MainActor.run {
            GotooIntentRouter.shared.workspacesProvider()
                .filter { idSet.contains($0.id) }
                .map(WorkspaceAppEntity.init(workspace:))
        }
    }

    public func entities(matching string: String) async throws -> [WorkspaceAppEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return await MainActor.run {
            let all = GotooIntentRouter.shared.workspacesProvider()
            guard !query.isEmpty else {
                return all.map(WorkspaceAppEntity.init(workspace:))
            }
            return all.filter { $0.name.lowercased().contains(query) }
                .map(WorkspaceAppEntity.init(workspace:))
        }
    }

    public func suggestedEntities() async throws -> [WorkspaceAppEntity] {
        await MainActor.run {
            GotooIntentRouter.shared.workspacesProvider()
                .map(WorkspaceAppEntity.init(workspace:))
        }
    }
}

public struct BookmarkCollectionAppEntity: AppEntity, Hashable, Sendable {

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Bookmark Collection")
    public static let defaultQuery = BookmarkCollectionAppEntityQuery()

    public let id: UUID
    public let name: String
    public let iconName: String
    public let itemCount: Int

    public init(id: UUID, name: String, iconName: String = BookmarkCollection.defaultIconName, itemCount: Int = 0) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.itemCount = itemCount
    }

    public init(collection: BookmarkCollection, itemCount: Int = 0) {
        self.id = collection.id
        self.name = collection.name
        self.iconName = collection.iconName
        self.itemCount = itemCount
    }

    public var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource = "\(itemCount) items"
        return DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: name),
            subtitle: subtitle,
            image: .init(systemName: iconName)
        )
    }
}

public struct BookmarkCollectionAppEntityQuery: EntityStringQuery, Sendable {

    public init() {}

    public func entities(for identifiers: [UUID]) async throws -> [BookmarkCollectionAppEntity] {
        let idSet = Set(identifiers)
        return await MainActor.run {
            let countProvider = GotooIntentRouter.shared.bookmarkCountForCollectionProvider
            return GotooIntentRouter.shared.bookmarkCollectionsProvider()
                .filter { idSet.contains($0.id) }
                .map { BookmarkCollectionAppEntity(collection: $0, itemCount: countProvider($0.id)) }
        }
    }

    public func entities(matching string: String) async throws -> [BookmarkCollectionAppEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return await MainActor.run {
            let all = GotooIntentRouter.shared.bookmarkCollectionsProvider()
            let countProvider = GotooIntentRouter.shared.bookmarkCountForCollectionProvider
            guard !query.isEmpty else {
                return all.map { BookmarkCollectionAppEntity(collection: $0, itemCount: countProvider($0.id)) }
            }
            return all.filter { $0.name.lowercased().contains(query) }
                .map { BookmarkCollectionAppEntity(collection: $0, itemCount: countProvider($0.id)) }
        }
    }

    public func suggestedEntities() async throws -> [BookmarkCollectionAppEntity] {
        await MainActor.run {
            let countProvider = GotooIntentRouter.shared.bookmarkCountForCollectionProvider
            return GotooIntentRouter.shared.bookmarkCollectionsProvider()
                .map { BookmarkCollectionAppEntity(collection: $0, itemCount: countProvider($0.id)) }
        }
    }
}

public struct SavedLinkAppEntity: AppEntity, Hashable, Sendable {

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "Saved Link")
    public static let defaultQuery = SavedLinkAppEntityQuery()

    public let id: UUID
    public let title: String
    public let urlString: String
    public let host: String

    public init(id: UUID, title: String, urlString: String, host: String? = nil) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.host = host ?? URL(string: urlString)?.host ?? urlString
    }

    public init?(bookmark: SavedBookmark) {
        guard bookmark.isWebLink,
            let url = bookmark.resolvedWebURL,
            LinkMetadataService.isSupportedWebURL(url)
        else {
            return nil
        }
        self.id = bookmark.id
        self.title = bookmark.displayTitle
        self.urlString = url.absoluteString
        self.host = bookmark.linkMetadata?.displayDomain ?? url.host ?? url.absoluteString
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: title),
            subtitle: LocalizedStringResource(stringLiteral: host),
            image: .init(systemName: "globe")
        )
    }
}

public struct SavedLinkAppEntityQuery: EntityStringQuery, Sendable {

    public init() {}

    public func entities(for identifiers: [UUID]) async throws -> [SavedLinkAppEntity] {
        let idSet = Set(identifiers)
        return await MainActor.run {
            GotooIntentRouter.shared.savedLinksProvider()
                .filter { idSet.contains($0.id) }
                .compactMap(SavedLinkAppEntity.init(bookmark:))
        }
    }

    public func entities(matching string: String) async throws -> [SavedLinkAppEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return await MainActor.run {
            let all = GotooIntentRouter.shared.savedLinksProvider()
                .compactMap(SavedLinkAppEntity.init(bookmark:))
            guard !query.isEmpty else {
                return all
            }
            return all.filter {
                $0.title.lowercased().contains(query)
                    || $0.host.lowercased().contains(query)
                    || $0.urlString.lowercased().contains(query)
            }
        }
    }

    public func suggestedEntities() async throws -> [SavedLinkAppEntity] {
        await MainActor.run {
            GotooIntentRouter.shared.savedLinksProvider()
                .compactMap(SavedLinkAppEntity.init(bookmark:))
        }
    }
}

// MARK: - Nine Non-Destructive AppIntents

public struct OpenWorkspaceIntent: AppIntent {

    public static let title: LocalizedStringResource = "Open Workspace"
    public static let description = IntentDescription("Opens a saved Gotoo workspace in the main window.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Workspace")
    public var workspace: WorkspaceAppEntity

    public init() {}

    public init(workspace: WorkspaceAppEntity) {
        self.workspace = workspace
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = workspace
        let activated = await MainActor.run {
            GotooIntentRouter.shared.openWorkspaceHandler(target.id)
        }
        guard let activated else {
            throw GotooIntentError.workspaceNotFound(target.name)
        }
        return .result(dialog: "Opened workspace \"\(activated.name)\" in Gotoo.")
    }
}

public struct OpenFolderIntent: AppIntent {

    public static let title: LocalizedStringResource = "Open Folder"
    public static let description = IntentDescription("Opens a local folder in Gotoo without modifying files on disk.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Folder")
    public var folder: IntentFile

    public init() {}

    public init(folder: IntentFile) {
        self.folder = folder
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = folder.fileURL, url.isFileURL else {
            throw GotooIntentError.invalidFolderURL
        }
        let standardized = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            throw GotooIntentError.invalidFolderURL
        }
        await MainActor.run {
            GotooIntentRouter.shared.openFolderHandler(standardized)
        }
        return .result(dialog: "Opened \"\(standardized.lastPathComponent)\" in Gotoo.")
    }
}

public struct NewWorkspaceIntent: AppIntent {

    public static let title: LocalizedStringResource = "New Workspace"
    public static let description = IntentDescription("Saves the current Gotoo window tabs as a new workspace.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Workspace Name")
    public var name: String

    public init() {}

    public init(name: String) {
        self.name = name
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GotooIntentError.emptyWorkspaceName
        }
        let created = await MainActor.run {
            GotooIntentRouter.shared.newWorkspaceHandler(trimmed)
        }
        guard let created else {
            throw GotooIntentError.emptyWorkspaceName
        }
        return .result(dialog: "Saved workspace \"\(created.name)\" in Gotoo.")
    }
}

public struct AddFilesToStashIntent: AppIntent {

    public static let title: LocalizedStringResource = "Add Files to Stash"
    public static let description = IntentDescription(
        "Adds files to Gotoo's Stash Shelf for staging without moving or deleting them on disk."
    )
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Files")
    public var files: [IntentFile]

    public init() {}

    public init(files: [IntentFile]) {
        self.files = files
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let urls = files.compactMap(\.fileURL).filter(\.isFileURL)
        guard !urls.isEmpty else {
            throw GotooIntentError.noValidFilesToStash
        }
        let banner = await MainActor.run {
            GotooIntentRouter.shared.addFilesToStashHandler(urls)
        }
        guard let banner, banner.stagedCount > 0 else {
            throw GotooIntentError.noValidFilesToStash
        }
        return .result(dialog: "Added \(banner.stagedCount) item(s) to Gotoo's Stash Shelf.")
    }
}

public struct OpenDedupeStudioIntent: AppIntent {

    public static let title: LocalizedStringResource = "Open Dedupe Studio"
    public static let description = IntentDescription(
        "Opens Gotoo's Dedupe Studio to inspect duplicate files without moving or deleting anything."
    )
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Folder")
    public var folder: IntentFile?

    public init() {}

    public init(folder: IntentFile? = nil) {
        self.folder = folder
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let targetURL: URL?
        if let folder {
            guard let url = folder.fileURL, url.isFileURL else {
                throw GotooIntentError.invalidFolderURL
            }
            let standardized = url.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
                isDirectory.boolValue
            else {
                throw GotooIntentError.invalidFolderURL
            }
            targetURL = standardized
        } else {
            targetURL = nil
        }
        await MainActor.run {
            GotooIntentRouter.shared.openDedupeStudioHandler(targetURL)
        }
        if let targetURL {
            return .result(dialog: "Opened Dedupe Studio for \"\(targetURL.lastPathComponent)\" in Gotoo.")
        }
        return .result(dialog: "Opened Dedupe Studio in Gotoo.")
    }
}

public struct OpenSmartCleanIntent: AppIntent {

    public static let title: LocalizedStringResource = "Open Smart Clean"
    public static let description = IntentDescription(
        "Opens Gotoo's Smart Clean window to review reclaimable space without automatically deleting any files."
    )
    public static let openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        await MainActor.run {
            GotooIntentRouter.shared.openSmartCleanHandler()
        }
        let message = GotooL10n.text(
            "intents.dialog.openedSmartClean",
            defaultValue: "Opened Smart Clean in Gotoo for review."
        )
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: message)))
    }
}

public struct OpenBookmarkCollectionIntent: AppIntent {

    public static let title: LocalizedStringResource = "Open Bookmark Collection"
    public static let description = IntentDescription("Opens a Gotoo bookmark collection in the main window.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Collection")
    public var collection: BookmarkCollectionAppEntity

    public init() {}

    public init(collection: BookmarkCollectionAppEntity) {
        self.collection = collection
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = collection
        let opened = await MainActor.run {
            GotooIntentRouter.shared.openBookmarkCollectionHandler(target.id)
        }
        guard let opened else {
            throw GotooIntentError.bookmarkCollectionNotFound(target.name)
        }
        let message = String(
            format: GotooL10n.text(
                "intents.dialog.openedBookmarkCollection",
                defaultValue: "Opened bookmark collection \"%@\" in Gotoo."
            ),
            opened.name
        )
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: message)))
    }
}

public struct OpenSavedLinkIntent: AppIntent {

    public static let title: LocalizedStringResource = "Open Saved Link"
    public static let description = IntentDescription("Opens a saved Gotoo web link in your default browser.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Saved Link")
    public var link: SavedLinkAppEntity

    public init() {}

    public init(link: SavedLinkAppEntity) {
        self.link = link
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = link
        guard let parsedURL = URL(string: target.urlString),
            LinkMetadataService.isSupportedWebURL(parsedURL)
        else {
            throw GotooIntentError.invalidWebURL(target.urlString)
        }
        let opened = await MainActor.run {
            GotooIntentRouter.shared.openSavedLinkHandler(target.id)
        }
        guard let opened else {
            throw GotooIntentError.savedLinkNotFound(target.title)
        }
        let message = String(
            format: GotooL10n.text(
                "intents.dialog.openedSavedLink",
                defaultValue: "Opened saved link \"%@\" in your browser."
            ),
            opened.displayTitle
        )
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: message)))
    }
}

public struct AddLinkIntent: AppIntent {

    public static let title: LocalizedStringResource = "Add Saved Link"
    public static let description = IntentDescription("Saves an http or https web link to Gotoo Bookmarks.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "URL")
    public var url: URL

    @Parameter(title: "Title")
    public var title: String?

    @Parameter(title: "Collection")
    public var collection: BookmarkCollectionAppEntity?

    public init() {}

    public init(url: URL, title: String? = nil, collection: BookmarkCollectionAppEntity? = nil) {
        self.url = url
        self.title = title
        self.collection = collection
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let targetURL = url
        guard LinkMetadataService.isSupportedWebURL(targetURL) else {
            throw GotooIntentError.invalidWebURL(targetURL.absoluteString)
        }
        let cleanedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (cleanedTitle?.isEmpty == false) ? cleanedTitle : nil
        let targetCollectionID = collection?.id

        let saved = await MainActor.run {
            GotooIntentRouter.shared.addLinkHandler(targetURL, resolvedTitle, targetCollectionID)
        }
        guard let saved else {
            throw GotooIntentError.invalidWebURL(targetURL.absoluteString)
        }
        let message: String
        if saved.isDuplicate {
            message = String(
                format: GotooL10n.text(
                    "intents.dialog.linkAlreadySaved",
                    defaultValue: "Link \"%@\" is already saved in Gotoo."
                ),
                saved.bookmark.displayTitle
            )
        } else {
            message = String(
                format: GotooL10n.text(
                    "intents.dialog.savedLink",
                    defaultValue: "Saved \"%@\" to Gotoo Bookmarks."
                ),
                saved.bookmark.displayTitle
            )
        }
        return .result(dialog: IntentDialog(LocalizedStringResource(stringLiteral: message)))
    }
}

// MARK: - AppShortcutsProvider

public struct GotooAppShortcutsProvider: AppShortcutsProvider {

    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenWorkspaceIntent(),
            phrases: [
                "Open workspace in \(.applicationName)",
                "Switch workspace in \(.applicationName)",
            ],
            shortTitle: "Open Workspace",
            systemImageName: "square.stack.3d.up"
        )
        AppShortcut(
            intent: OpenFolderIntent(),
            phrases: [
                "Open folder in \(.applicationName)"
            ],
            shortTitle: "Open Folder",
            systemImageName: "folder"
        )
        AppShortcut(
            intent: NewWorkspaceIntent(),
            phrases: [
                "New workspace in \(.applicationName)",
                "Save workspace in \(.applicationName)",
            ],
            shortTitle: "New Workspace",
            systemImageName: "plus.rectangle.on.folder"
        )
        AppShortcut(
            intent: AddFilesToStashIntent(),
            phrases: [
                "Add files to stash in \(.applicationName)",
                "Stage files in \(.applicationName)",
            ],
            shortTitle: "Add Files to Stash",
            systemImageName: "tray.and.arrow.down"
        )
        AppShortcut(
            intent: OpenDedupeStudioIntent(),
            phrases: [
                "Open Dedupe Studio in \(.applicationName)",
                "Find duplicate files in \(.applicationName)",
            ],
            shortTitle: "Open Dedupe Studio",
            systemImageName: "square.on.square.dashed"
        )
        AppShortcut(
            intent: OpenSmartCleanIntent(),
            phrases: [
                "Open Smart Clean in \(.applicationName)",
                "Review storage cleanup in \(.applicationName)",
            ],
            shortTitle: "Open Smart Clean",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: OpenBookmarkCollectionIntent(),
            phrases: [
                "Open bookmark collection in \(.applicationName)",
                "Open collection in \(.applicationName)",
            ],
            shortTitle: "Open Collection",
            systemImageName: "books.vertical"
        )
        AppShortcut(
            intent: OpenSavedLinkIntent(),
            phrases: [
                "Open saved link in \(.applicationName)",
                "Open web bookmark in \(.applicationName)",
            ],
            shortTitle: "Open Saved Link",
            systemImageName: "globe"
        )
        AppShortcut(
            intent: AddLinkIntent(),
            phrases: [
                "Add link in \(.applicationName)",
                "Save web link in \(.applicationName)",
            ],
            shortTitle: "Add Saved Link",
            systemImageName: "link.badge.plus"
        )
    }
}
