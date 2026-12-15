import AppKit
import Foundation
import UniformTypeIdentifiers

public struct DefaultFileManagerStatus: Equatable, Sendable {
    public let fileViewerBundleID: String?
    public let folderHandlerBundleID: String?
    public let fileViewerAppName: String?
    public let folderHandlerAppName: String?
    public let resolvedGotooAppURL: URL?

    public init(
        fileViewerBundleID: String?,
        folderHandlerBundleID: String?,
        fileViewerAppName: String?,
        folderHandlerAppName: String?,
        resolvedGotooAppURL: URL?
    ) {
        self.fileViewerBundleID = fileViewerBundleID
        self.folderHandlerBundleID = folderHandlerBundleID
        self.fileViewerAppName = fileViewerAppName
        self.folderHandlerAppName = folderHandlerAppName
        self.resolvedGotooAppURL = resolvedGotooAppURL
    }

    public var isGotooFileViewer: Bool {
        Self.matchesBundleID(fileViewerBundleID, DefaultFileManagerService.gotooBundleID)
    }

    public var isGotooFolderHandler: Bool {
        Self.matchesBundleID(folderHandlerBundleID, DefaultFileManagerService.gotooBundleID)
    }

    public var isGotooDefault: Bool {
        isGotooFileViewer && isGotooFolderHandler
    }

    public var isPartiallyGotoo: Bool {
        isGotooFileViewer != isGotooFolderHandler
    }

    public var isFinderDefault: Bool {
        let viewerIsFinder =
            fileViewerBundleID == nil
            || Self.matchesBundleID(fileViewerBundleID, DefaultFileManagerService.finderBundleID)
        let folderIsFinder =
            folderHandlerBundleID == nil
            || Self.matchesBundleID(folderHandlerBundleID, DefaultFileManagerService.finderBundleID)
        return viewerIsFinder && folderIsFinder
    }

    public var badgeText: String {
        if isGotooDefault { return "已生效" }
        if isPartiallyGotoo { return "部分生效" }
        return "未接管"
    }

    public var summaryText: String {
        if isGotooDefault {
            return "当前默认：Gotoo（已接管文件夹打开与「在访达中显示」）"
        }
        if isGotooFileViewer && !isGotooFolderHandler {
            let folderApp = folderHandlerAppName ?? "访达"
            return folderApp == "访达"
                ? "已接管「在访达中显示」，文件夹打开仍为访达"
                : "已接管「在访达中显示」，文件夹打开仍为 \(folderApp)"
        }
        if !isGotooFileViewer && isGotooFolderHandler {
            let fileApp = fileViewerAppName ?? "访达"
            return fileApp == "访达"
                ? "已接管文件夹打开，「在访达中显示」仍为访达"
                : "已接管文件夹打开，「在访达中显示」仍为 \(fileApp)"
        }
        if isFinderDefault {
            return "当前默认：访达 (Finder)"
        }
        let viewer = fileViewerAppName ?? "访达"
        let folder = folderHandlerAppName ?? "访达"
        if viewer == folder {
            return "当前默认：\(viewer)"
        }
        return "当前默认：\(viewer)（在访达中显示） · \(folder)（文件夹打开）"
    }

    private static func matchesBundleID(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs else { return false }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }
}

public struct DefaultFileManagerChangeResult: Equatable, Sendable {
    public let status: DefaultFileManagerStatus
    public let succeeded: Bool
    public let warningMessage: String?
    public let errorMessage: String?

    public init(
        status: DefaultFileManagerStatus,
        succeeded: Bool,
        warningMessage: String? = nil,
        errorMessage: String? = nil
    ) {
        self.status = status
        self.succeeded = succeeded
        self.warningMessage = warningMessage
        self.errorMessage = errorMessage
    }
}

public protocol DefaultFileManagerBackend: Sendable {
    func readGlobalFileViewer() -> String?
    func writeGlobalFileViewer(_ bundleID: String?) -> Bool
    func currentFolderHandlerURL() -> URL?
    func setFolderHandler(appURL: URL) async -> String?
    func resolveGotooAppURL() -> URL?
    func appDisplayName(forBundleID bundleID: String) -> String?
    func appDisplayName(forAppURL url: URL) -> String?
    func appBundleIdentifier(forAppURL url: URL) -> String?
}

public struct SystemDefaultFileManagerBackend: DefaultFileManagerBackend, Sendable {
    public init() {}

    public func readGlobalFileViewer() -> String? {
        guard
            let raw = CFPreferencesCopyValue(
                DefaultFileManagerService.globalFileViewerKey as CFString,
                kCFPreferencesAnyApplication,
                kCFPreferencesCurrentUser,
                kCFPreferencesAnyHost
            ) as? String
        else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func writeGlobalFileViewer(_ bundleID: String?) -> Bool {
        let cfVal: CFPropertyList? = bundleID.map { $0 as CFString }
        CFPreferencesSetValue(
            DefaultFileManagerService.globalFileViewerKey as CFString,
            cfVal,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        return CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    public func currentFolderHandlerURL() -> URL? {
        NSWorkspace.shared.urlForApplication(toOpen: .folder)
    }

    public func setFolderHandler(appURL: URL) async -> String? {
        do {
            try await NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: .folder)
            return nil
        } catch {
            return UserFacingErrorMapper.map(error).message
        }
    }

    public func resolveGotooAppURL() -> URL? {
        let fm = FileManager.default
        let mainURL = Bundle.main.bundleURL
        if mainURL.pathExtension.lowercased() == "app",
            Bundle.main.bundleIdentifier?.caseInsensitiveCompare(DefaultFileManagerService.gotooBundleID) == .orderedSame,
            fm.fileExists(atPath: mainURL.path)
        {
            return mainURL
        }
        let applicationsURL = URL(fileURLWithPath: "/Applications/Gotoo.app")
        if fm.fileExists(atPath: applicationsURL.path) {
            return applicationsURL
        }
        if let workspaceURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: DefaultFileManagerService.gotooBundleID
        ), fm.fileExists(atPath: workspaceURL.path) {
            return workspaceURL
        }
        return nil
    }

    public func appDisplayName(forBundleID bundleID: String) -> String? {
        if bundleID.caseInsensitiveCompare(DefaultFileManagerService.finderBundleID) == .orderedSame {
            return "访达"
        }
        if bundleID.caseInsensitiveCompare(DefaultFileManagerService.gotooBundleID) == .orderedSame {
            return "Gotoo"
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return appDisplayName(forAppURL: url) ?? bundleID
        }
        return bundleID
    }

    public func appDisplayName(forAppURL url: URL) -> String? {
        let bundle = Bundle(url: url)
        if let bid = bundle?.bundleIdentifier,
            bid.caseInsensitiveCompare(DefaultFileManagerService.finderBundleID) == .orderedSame
        {
            return "访达"
        }
        if let displayName = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
            !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return displayName
        }
        if let bundleName = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
            !bundleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return bundleName
        }
        return url.deletingPathExtension().lastPathComponent
    }

    public func appBundleIdentifier(forAppURL url: URL) -> String? {
        Bundle(url: url)?.bundleIdentifier
    }
}

@MainActor
public final class DefaultFileManagerService {
    public nonisolated static let gotooBundleID = "com.gotoo.app"
    public nonisolated static let finderBundleID = "com.apple.finder"
    public nonisolated static let finderAppURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
    public nonisolated static let globalFileViewerKey = "NSFileViewer"

    public static let shared = DefaultFileManagerService()

    private let backend: any DefaultFileManagerBackend

    public init(backend: any DefaultFileManagerBackend = SystemDefaultFileManagerBackend()) {
        self.backend = backend
    }

    public func currentStatus() -> DefaultFileManagerStatus {
        let fileViewerBundleID = backend.readGlobalFileViewer()
        let fileViewerAppName = fileViewerBundleID.flatMap { backend.appDisplayName(forBundleID: $0) }

        let folderURL = backend.currentFolderHandlerURL()
        let folderHandlerBundleID = folderURL.flatMap { backend.appBundleIdentifier(forAppURL: $0) }
        let folderHandlerAppName = folderURL.flatMap { backend.appDisplayName(forAppURL: $0) }

        return DefaultFileManagerStatus(
            fileViewerBundleID: fileViewerBundleID,
            folderHandlerBundleID: folderHandlerBundleID,
            fileViewerAppName: fileViewerAppName,
            folderHandlerAppName: folderHandlerAppName,
            resolvedGotooAppURL: backend.resolveGotooAppURL()
        )
    }

    public func setGotooAsDefault() async -> DefaultFileManagerChangeResult {
        guard let appURL = backend.resolveGotooAppURL() else {
            return DefaultFileManagerChangeResult(
                status: currentStatus(),
                succeeded: false,
                errorMessage: "未找到已安装的 Gotoo.app，请先将其安装到 /Applications 目录后再试。"
            )
        }

        let bundleID = backend.appBundleIdentifier(forAppURL: appURL) ?? Self.gotooBundleID
        let wroteViewer = backend.writeGlobalFileViewer(bundleID)
        let folderError = await backend.setFolderHandler(appURL: appURL)
        let updated = currentStatus()

        if !wroteViewer && folderError != nil {
            return DefaultFileManagerChangeResult(
                status: updated,
                succeeded: false,
                errorMessage: "无法更新系统默认文件管理设置：\(folderError ?? "未知错误")"
            )
        }
        if let folderError {
            return DefaultFileManagerChangeResult(
                status: updated,
                succeeded: false,
                warningMessage: "已写入全局 NSFileViewer，但文件夹默认打开方式设置失败：\(folderError)"
            )
        }
        if !wroteViewer {
            return DefaultFileManagerChangeResult(
                status: updated,
                succeeded: false,
                warningMessage: "已设置文件夹默认打开方式，但全局 NSFileViewer 写入失败"
            )
        }

        return DefaultFileManagerChangeResult(status: updated, succeeded: true)
    }

    public func restoreFinderAsDefault() async -> DefaultFileManagerChangeResult {
        let clearedViewer = backend.writeGlobalFileViewer(nil)
        let folderError = await backend.setFolderHandler(appURL: Self.finderAppURL)
        let updated = currentStatus()

        if !clearedViewer && folderError != nil {
            return DefaultFileManagerChangeResult(
                status: updated,
                succeeded: false,
                errorMessage: "无法恢复访达为默认：\(folderError ?? "未知错误")"
            )
        }
        if let folderError {
            return DefaultFileManagerChangeResult(
                status: updated,
                succeeded: false,
                warningMessage: "已清除全局 NSFileViewer，但恢复文件夹默认打开方式失败：\(folderError)"
            )
        }
        if !clearedViewer {
            return DefaultFileManagerChangeResult(
                status: updated,
                succeeded: false,
                warningMessage: "已恢复访达打开文件夹，但清除全局 NSFileViewer 失败"
            )
        }

        return DefaultFileManagerChangeResult(status: updated, succeeded: true)
    }

    public func revealInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if !currentStatus().isGotooFileViewer {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            return
        }

        // 当 Gotoo 已接管 NSFileViewer 时，显式用 Finder 打开目标所在目录，避免激活自身形成回环
        var seenPaths = Set<String>()
        var targetDirs: [URL] = []
        for url in urls {
            let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isFolder = (rv?.isDirectory ?? false) && !(rv?.isPackage ?? false)
            let dir = (isFolder ? url : url.deletingLastPathComponent()).standardizedFileURL
            if seenPaths.insert(dir.path).inserted {
                targetDirs.append(dir)
            }
        }
        guard !targetDirs.isEmpty else { return }
        NSWorkspace.shared.open(
            targetDirs,
            withApplicationAt: Self.finderAppURL,
            configuration: NSWorkspace.OpenConfiguration()
        )
    }
}
