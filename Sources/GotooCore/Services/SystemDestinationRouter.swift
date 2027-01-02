import AppKit
import Foundation

/// Unified main-actor destination router shared by `AppDelegate` (Spotlight continuation)
/// and `GotooIntentRouter` (Apple Shortcuts / AppIntents).
@MainActor
public final class SystemDestinationRouter {

    public static let shared = SystemDestinationRouter()

    public var workspacesProvider: @MainActor () -> [SavedWorkspace]
    public var projectHubsProvider: @MainActor () -> [ProjectHub]
    public var bookmarkCollectionsProvider: @MainActor () -> [BookmarkCollection]
    public var savedLinksProvider: @MainActor () -> [SavedBookmark]

    public var activateWorkspaceHandler: @MainActor (UUID) -> SavedWorkspace?
    public var openProjectHubURLHandler: @MainActor (URL) -> Void
    public var openBookmarkCollectionURLHandler: @MainActor (URL) -> Void
    public var openExternalWebURLHandler: @MainActor (URL) -> Bool
    public var openSmartCleanHandler: @MainActor () -> Void

    public init() {
        self.workspacesProvider = { AppState.shared.settings.workspaces }
        self.projectHubsProvider = { AppState.shared.settings.projectHubs }
        self.bookmarkCollectionsProvider = { AppState.shared.settings.bookmarkCollections }
        self.savedLinksProvider = { AppState.shared.settings.bookmarks.filter(\.isWebLink) }
        self.activateWorkspaceHandler = { workspaceID in
            let controller = Self.ensurePrimaryWindowController()
            controller.activateWorkspace(id: workspaceID)
            Self.bringWindowForward(controller)
            return AppState.shared.settings.workspaces.first(where: { $0.id == workspaceID })
        }
        self.openProjectHubURLHandler = { hubURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.navigate(to: hubURL)
            Self.bringWindowForward(controller)
        }
        self.openBookmarkCollectionURLHandler = { collectionURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.navigate(to: collectionURL)
            Self.bringWindowForward(controller)
        }
        self.openExternalWebURLHandler = { url in
            NSWorkspace.shared.open(url)
        }
        self.openSmartCleanHandler = {
            let controller = Self.ensurePrimaryWindowController()
            controller.showSmartClean()
            Self.bringWindowForward(controller)
        }
    }

    /// Restores all production routing closures (used in test teardown).
    public func resetToDefaults() {
        workspacesProvider = { AppState.shared.settings.workspaces }
        projectHubsProvider = { AppState.shared.settings.projectHubs }
        bookmarkCollectionsProvider = { AppState.shared.settings.bookmarkCollections }
        savedLinksProvider = { AppState.shared.settings.bookmarks.filter(\.isWebLink) }
        activateWorkspaceHandler = { workspaceID in
            let controller = Self.ensurePrimaryWindowController()
            controller.activateWorkspace(id: workspaceID)
            Self.bringWindowForward(controller)
            return AppState.shared.settings.workspaces.first(where: { $0.id == workspaceID })
        }
        openProjectHubURLHandler = { hubURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.navigate(to: hubURL)
            Self.bringWindowForward(controller)
        }
        openBookmarkCollectionURLHandler = { collectionURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.navigate(to: collectionURL)
            Self.bringWindowForward(controller)
        }
        openExternalWebURLHandler = { url in
            NSWorkspace.shared.open(url)
        }
        openSmartCleanHandler = {
            let controller = Self.ensurePrimaryWindowController()
            controller.showSmartClean()
            Self.bringWindowForward(controller)
        }
    }

    @discardableResult
    public func activateWorkspace(id: UUID) -> SavedWorkspace? {
        activateWorkspaceHandler(id)
    }

    @discardableResult
    public func openProjectHub(id: UUID) -> ProjectHub? {
        guard let hub = projectHubsProvider().first(where: { $0.id == id && !$0.isArchived }) else {
            return nil
        }
        openProjectHubURLHandler(ProjectHubLocationURL.make(hubID: hub.id))
        return hub
    }

    @discardableResult
    public func openBookmarkCollection(id: UUID) -> BookmarkCollection? {
        guard let collection = bookmarkCollectionsProvider().first(where: { $0.id == id }) else {
            return nil
        }
        openBookmarkCollectionURLHandler(BookmarksLocationURL.collectionURL(id: collection.id))
        return collection
    }

    @discardableResult
    public func openSavedLink(id: UUID) -> SavedBookmark? {
        guard let link = savedLinksProvider().first(where: { $0.id == id && $0.isWebLink }),
            let url = link.resolvedWebURL,
            LinkMetadataService.isSupportedWebURL(url)
        else {
            return nil
        }
        guard openExternalWebURLHandler(url) else {
            return nil
        }
        return link
    }

    @discardableResult
    public func openValidatedWebURL(_ url: URL) -> Bool {
        guard LinkMetadataService.isSupportedWebURL(url) else {
            return false
        }
        return openExternalWebURLHandler(url)
    }

    public func openSmartClean() {
        openSmartCleanHandler()
    }

    @discardableResult
    public func openSpotlightIdentifier(_ rawIdentifier: String) -> Bool {
        guard let parsed = SpotlightItemIdentifier.parse(rawIdentifier) else {
            return false
        }
        switch parsed {
        case .workspace(let id):
            return activateWorkspace(id: id) != nil
        case .projectHub(let id):
            return openProjectHub(id: id) != nil
        case .bookmarkCollection(let id):
            return openBookmarkCollection(id: id) != nil
        case .savedLink(let id):
            return openSavedLink(id: id) != nil
        }
    }

    internal static func ensurePrimaryWindowController() -> MainWindowController {
        if let existing = GotooWindowManager.shared.primaryController {
            return existing
        }
        let created = GotooWindowManager.shared.createNewWindow(parent: .shared)
        if !created.hasBootstrapped {
            created.bootstrap()
        }
        return created
    }

    internal static func bringWindowForward(_ controller: MainWindowController) {
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp?.activate()
    }
}
