import AppIntents
import AppKit
import Foundation

/// Recoverable errors surfaced by Gotoo's native AppIntents actions.
public enum GotooIntentError: Error, CustomLocalizedStringResourceConvertible, Equatable, Sendable {
    case workspaceNotFound(String)
    case emptyWorkspaceName
    case invalidFolderURL
    case noValidFilesToStash

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .workspaceNotFound(let name):
            return "Workspace \"\(name)\" could not be found in Gotoo."
        case .emptyWorkspaceName:
            return "Please provide a non-empty name for the new workspace."
        case .invalidFolderURL:
            return "The selected folder could not be opened on this Mac."
        case .noValidFilesToStash:
            return "No completed local files were available to add to Gotoo's Stash Shelf."
        }
    }
}

/// Main-actor routing bridge used by `AppIntents` so production intents drive `MainWindowController`
/// and `AppState.shared`, while unit tests can inject isolated fixtures cleanly.
@MainActor
public final class GotooIntentRouter {

    public static let shared = GotooIntentRouter()

    public var workspacesProvider: @MainActor () -> [SavedWorkspace]
    public var openWorkspaceHandler: @MainActor (UUID) -> SavedWorkspace?
    public var openFolderHandler: @MainActor (URL) -> Void
    public var newWorkspaceHandler: @MainActor (String) -> SavedWorkspace?
    public var addFilesToStashHandler: @MainActor ([URL]) -> MenuBarStashDropBanner?
    public var openDedupeStudioHandler: @MainActor (URL?) -> Void

    private init() {
        self.workspacesProvider = { AppState.shared.settings.workspaces }
        self.openWorkspaceHandler = { workspaceID in
            let controller = Self.ensurePrimaryWindowController()
            controller.activateWorkspace(id: workspaceID)
            Self.bringWindowForward(controller)
            return AppState.shared.settings.workspaces.first(where: { $0.id == workspaceID })
        }
        self.openFolderHandler = { folderURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.openExternalURLs([folderURL], preferCurrentPaneIfSingleLaunch: true)
            Self.bringWindowForward(controller)
        }
        self.newWorkspaceHandler = { name in
            let controller = Self.ensurePrimaryWindowController()
            let saved = controller.saveCurrentWorkspace(name: name)
            Self.bringWindowForward(controller)
            return saved
        }
        self.addFilesToStashHandler = { urls in
            MenuBarPopoverService.stageDroppedURLs(urls, into: AppState.shared)
        }
        self.openDedupeStudioHandler = { folderURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.showDedupeStudio(directory: folderURL)
            Self.bringWindowForward(controller)
        }
    }

    /// Restores all production routing closures (used in test teardown).
    public func resetToDefaults() {
        self.workspacesProvider = { AppState.shared.settings.workspaces }
        self.openWorkspaceHandler = { workspaceID in
            let controller = Self.ensurePrimaryWindowController()
            controller.activateWorkspace(id: workspaceID)
            Self.bringWindowForward(controller)
            return AppState.shared.settings.workspaces.first(where: { $0.id == workspaceID })
        }
        self.openFolderHandler = { folderURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.openExternalURLs([folderURL], preferCurrentPaneIfSingleLaunch: true)
            Self.bringWindowForward(controller)
        }
        self.newWorkspaceHandler = { name in
            let controller = Self.ensurePrimaryWindowController()
            let saved = controller.saveCurrentWorkspace(name: name)
            Self.bringWindowForward(controller)
            return saved
        }
        self.addFilesToStashHandler = { urls in
            MenuBarPopoverService.stageDroppedURLs(urls, into: AppState.shared)
        }
        self.openDedupeStudioHandler = { folderURL in
            let controller = Self.ensurePrimaryWindowController()
            controller.showDedupeStudio(directory: folderURL)
            Self.bringWindowForward(controller)
        }
    }

    private static func ensurePrimaryWindowController() -> MainWindowController {
        if let existing = GotooWindowManager.shared.primaryController {
            return existing
        }
        let created = GotooWindowManager.shared.createNewWindow(parent: .shared)
        if !created.hasBootstrapped {
            created.bootstrap()
        }
        return created
    }

    private static func bringWindowForward(_ controller: MainWindowController) {
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp?.activate()
    }
}

// MARK: - AppEntity for SavedWorkspace

@available(macOS 14.0, *)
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

@available(macOS 14.0, *)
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

// MARK: - Five Non-Destructive AppIntents

@available(macOS 14.0, *)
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

@available(macOS 14.0, *)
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

@available(macOS 14.0, *)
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

@available(macOS 14.0, *)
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

@available(macOS 14.0, *)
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

// MARK: - AppShortcutsProvider

@available(macOS 14.0, *)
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
    }
}
