import AppKit
import Foundation

public struct MountedDiskImage: Equatable, Identifiable, Sendable {
    public let id: String
    public let volumeName: String
    public let mountPoint: URL
    public let devEntry: String
    public let imagePath: String
    public let containsAppOrInstaller: Bool

    public init(
        id: String? = nil,
        volumeName: String,
        mountPoint: URL,
        devEntry: String,
        imagePath: String,
        containsAppOrInstaller: Bool
    ) {
        let normalizedMount = mountPoint.standardizedFileURL
        self.id = id ?? (normalizedMount.path.isEmpty ? devEntry : normalizedMount.path)
        self.volumeName = volumeName
        self.mountPoint = normalizedMount
        self.devEntry = devEntry
        self.imagePath = imagePath
        self.containsAppOrInstaller = containsAppOrInstaller
    }
}

public struct DiskImageEjectFailure: Equatable, Sendable {
    public let image: MountedDiskImage
    public let reason: String

    public init(image: MountedDiskImage, reason: String) {
        self.image = image
        self.reason = reason
    }
}

public struct DiskImageEjectReport: Equatable, Sendable {
    public let attempted: [MountedDiskImage]
    public let ejected: [MountedDiskImage]
    public let failed: [DiskImageEjectFailure]
    public let succeeded: Bool
    public let summaryMessage: String

    public var attemptedCount: Int { attempted.count }
    public var ejectedCount: Int { ejected.count }
    public var failedCount: Int { failed.count }

    public init(
        attempted: [MountedDiskImage],
        ejected: [MountedDiskImage],
        failed: [DiskImageEjectFailure],
        succeeded: Bool,
        summaryMessage: String
    ) {
        self.attempted = attempted
        self.ejected = ejected
        self.failed = failed
        self.succeeded = succeeded
        self.summaryMessage = summaryMessage
    }
}

public protocol DiskImageEjectBackend: Sendable {
    func fetchHdiutilInfoPlist() async throws -> Data
    func mountPointContainsAppOrInstaller(at mountPoint: URL) -> Bool
    func eject(image: MountedDiskImage) async -> String?
}

public enum DiskImageEjectError: LocalizedError, Sendable {
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let message):
            return message
        }
    }
}

public struct SystemDiskImageEjectBackend: DiskImageEjectBackend, Sendable {
    public init() {}

    public func fetchHdiutilInfoPlist() async throws -> Data {
        let result = await Self.runHdiutil(arguments: ["info", "-plist"])
        guard result.terminationStatus == 0 else {
            let errText =
                String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw DiskImageEjectError.commandFailed(
                errText.isEmpty ? "hdiutil info 执行失败（退出码 \(result.terminationStatus)）" : errText
            )
        }
        return result.stdout
    }

    public func mountPointContainsAppOrInstaller(at mountPoint: URL) -> Bool {
        Self.directoryContainsAppOrInstaller(at: mountPoint)
    }

    public func eject(image: MountedDiskImage) async -> String? {
        guard DiskImageEjectService.isSafeVolumeMountPoint(image.mountPoint) else {
            return "已拒绝推出非安全挂载点：\(image.mountPoint.path)"
        }

        let mountPoint = image.mountPoint
        let devEntry = image.devEntry

        let workspaceError: String? = await Task.detached(priority: .userInitiated) {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: mountPoint)
                return nil
            } catch {
                return UserFacingErrorMapper.map(error, action: "推出磁盘").message
            }
        }.value

        if workspaceError == nil {
            return nil
        }

        let detachTarget =
            devEntry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? mountPoint.path
            : devEntry
        let fallback = await Self.runHdiutil(arguments: ["detach", detachTarget])
        if fallback.terminationStatus == 0 {
            return nil
        }

        let stderrText =
            String(data: fallback.stderr, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !stderrText.isEmpty {
            return stderrText
        }
        return workspaceError ?? "无法推出磁盘（退出码 \(fallback.terminationStatus)）"
    }

    public static func directoryContainsAppOrInstaller(at directoryURL: URL) -> Bool {
        let fm = FileManager.default
        guard
            let entries = try? fm.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return false
        }

        for entry in entries {
            let rv = try? entry.resourceValues(forKeys: [.isSymbolicLinkKey])
            if rv?.isSymbolicLink == true {
                continue
            }
            let ext = entry.pathExtension.lowercased()
            if DiskImageEjectService.appBundleOrInstallerExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    private struct ProcessOutput: Sendable {
        let terminationStatus: Int32
        let stdout: Data
        let stderr: Data
    }

    private static func runHdiutil(arguments: [String]) async -> ProcessOutput {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            do {
                try process.run()
            } catch {
                return ProcessOutput(
                    terminationStatus: -1,
                    stdout: Data(),
                    stderr: Data(error.localizedDescription.utf8)
                )
            }

            let stdoutData = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
            let stderrData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
            process.waitUntilExit()

            return ProcessOutput(
                terminationStatus: process.terminationStatus,
                stdout: stdoutData,
                stderr: stderrData
            )
        }.value
    }
}

@MainActor
public final class DiskImageEjectService {
    public static let shared = DiskImageEjectService()

    public nonisolated static let appDiskImageExtensions: Set<String> = ["dmg", "iso", "cdr", "img"]
    public nonisolated static let appBundleOrInstallerExtensions: Set<String> = ["app", "pkg", "mpkg"]

    private let backend: any DiskImageEjectBackend

    public init(backend: any DiskImageEjectBackend = SystemDiskImageEjectBackend()) {
        self.backend = backend
    }

    /// Ensures a mount point is strictly a visible volume under `/Volumes/` and never `/` or `/System/...`.
    public nonisolated static func isSafeVolumeMountPoint(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        guard isSafeVolumePath(standardized.path) else {
            return false
        }
        let resolved = standardized.resolvingSymlinksInPath().standardizedFileURL
        return isSafeVolumePath(resolved.path)
    }

    private nonisolated static func isSafeVolumePath(_ path: String) -> Bool {
        guard path != "/",
            path != "/Volumes",
            !path.hasPrefix("/System"),
            path.hasPrefix("/Volumes/")
        else {
            return false
        }
        let components = URL(fileURLWithPath: path).pathComponents
        guard components.count >= 3,
            components[0] == "/",
            components[1] == "Volumes"
        else {
            return false
        }
        let volumeRoot = components[2]
        guard !volumeRoot.isEmpty,
            volumeRoot != ".",
            volumeRoot != "..",
            !volumeRoot.hasPrefix(".")
        else {
            return false
        }
        return true
    }

    public nonisolated static func isAppDiskImagePath(_ imagePath: String) -> Bool {
        let trimmed = imagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let ext = URL(fileURLWithPath: trimmed).pathExtension.lowercased()
        return appDiskImageExtensions.contains(ext)
    }

    /// Pure XML plist parser for `hdiutil info -plist` output (no filesystem inspection).
    public nonisolated static func parseHdiutilInfoPlist(_ data: Data) -> [MountedDiskImage] {
        parseHdiutilInfoPlist(data, directoryContainsAppOrInstaller: { _ in false })
    }

    /// Parses `hdiutil info -plist` XML data, filtering out unsafe/non-`/Volumes/` mount points
    /// and optionally inspecting each mounted volume for `.app` / `.pkg` / `.mpkg` payloads.
    public nonisolated static func parseHdiutilInfoPlist(
        _ data: Data,
        directoryContainsAppOrInstaller: (URL) -> Bool
    ) -> [MountedDiskImage] {
        guard !data.isEmpty,
            let root = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ) as? [String: Any],
            let images = root["images"] as? [[String: Any]]
        else {
            return []
        }

        var results: [MountedDiskImage] = []
        var seenMountPaths = Set<String>()

        for imageDict in images {
            let imagePath =
                (imageDict["image-path"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if imagePath.hasPrefix("/System/") {
                continue
            }

            guard let entities = imageDict["system-entities"] as? [[String: Any]] else {
                continue
            }

            let fallbackDevEntry =
                entities.compactMap { entity -> String? in
                    let raw =
                        (entity["dev-entry"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return raw.isEmpty ? nil : raw
                }.first ?? ""

            let isStandardAppImage = isAppDiskImagePath(imagePath)

            for entity in entities {
                guard let rawMountPoint = entity["mount-point"] as? String else {
                    continue
                }
                let trimmedMountPoint = rawMountPoint.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedMountPoint.isEmpty else { continue }

                let mountURL = URL(fileURLWithPath: trimmedMountPoint).standardizedFileURL
                guard isSafeVolumeMountPoint(mountURL) else {
                    continue
                }
                guard seenMountPaths.insert(mountURL.path).inserted else {
                    continue
                }

                let entityDevEntry =
                    (entity["dev-entry"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let devEntry = entityDevEntry.isEmpty ? fallbackDevEntry : entityDevEntry
                let volumeName = mountURL.lastPathComponent
                let containsPayload = isStandardAppImage || directoryContainsAppOrInstaller(mountURL)

                results.append(
                    MountedDiskImage(
                        id: mountURL.path,
                        volumeName: volumeName,
                        mountPoint: mountURL,
                        devEntry: devEntry,
                        imagePath: imagePath,
                        containsAppOrInstaller: containsPayload
                    )
                )
            }
        }

        return results
    }

    public func listMountedAppDiskImages(includeAllDiskImages: Bool = false) async -> [MountedDiskImage] {
        guard let plistData = try? await backend.fetchHdiutilInfoPlist() else {
            return []
        }
        return filterMountedDiskImages(from: plistData, includeAllDiskImages: includeAllDiskImages)
    }

    public func ejectAllAppDiskImages(includeAllDiskImages: Bool = false) async -> DiskImageEjectReport {
        let plistData: Data
        do {
            plistData = try await backend.fetchHdiutilInfoPlist()
        } catch {
            return DiskImageEjectReport(
                attempted: [],
                ejected: [],
                failed: [],
                succeeded: false,
                summaryMessage: UserFacingErrorMapper.map(error, action: "读取已挂载磁盘信息").message
            )
        }

        let targets = filterMountedDiskImages(from: plistData, includeAllDiskImages: includeAllDiskImages)
        guard !targets.isEmpty else {
            return DiskImageEjectReport(
                attempted: [],
                ejected: [],
                failed: [],
                succeeded: true,
                summaryMessage: "当前没有已挂载的应用程序临时磁盘"
            )
        }

        var ejected: [MountedDiskImage] = []
        var failed: [DiskImageEjectFailure] = []

        for image in targets {
            if let errorReason = await backend.eject(image: image) {
                let normalizedReason = errorReason.trimmingCharacters(in: .whitespacesAndNewlines)
                failed.append(
                    DiskImageEjectFailure(
                        image: image,
                        reason: normalizedReason.isEmpty ? "推出失败" : normalizedReason
                    )
                )
            } else {
                ejected.append(image)
            }
        }

        let summary = Self.buildSummaryMessage(ejected: ejected, failed: failed)
        return DiskImageEjectReport(
            attempted: targets,
            ejected: ejected,
            failed: failed,
            succeeded: failed.isEmpty,
            summaryMessage: summary
        )
    }

    private func filterMountedDiskImages(
        from plistData: Data,
        includeAllDiskImages: Bool
    ) -> [MountedDiskImage] {
        let backend = self.backend
        let parsed = Self.parseHdiutilInfoPlist(plistData) { mountPoint in
            backend.mountPointContainsAppOrInstaller(at: mountPoint)
        }
        if includeAllDiskImages {
            return parsed
        }
        return parsed.filter { $0.containsAppOrInstaller }
    }

    private nonisolated static func buildSummaryMessage(
        ejected: [MountedDiskImage],
        failed: [DiskImageEjectFailure]
    ) -> String {
        if ejected.isEmpty && failed.isEmpty {
            return "当前没有已挂载的应用程序临时磁盘"
        }

        if failed.isEmpty {
            let names = formatNames(ejected.map(\.volumeName))
            return "已推出 \(ejected.count) 个临时挂载磁盘：\(names)"
        }

        if ejected.isEmpty {
            if failed.count == 1, let only = failed.first {
                return "推出临时挂载磁盘失败：\(only.image.volumeName)（\(only.reason)）"
            }
            let names = formatNames(failed.map(\.image.volumeName))
            return "未能推出 \(failed.count) 个临时挂载磁盘：\(names)"
        }

        if failed.count == 1, let only = failed.first {
            return "已推出 \(ejected.count) 个临时挂载磁盘，1 个失败：\(only.image.volumeName)（\(only.reason)）"
        }
        let failedNames = formatNames(failed.map(\.image.volumeName))
        return "已推出 \(ejected.count) 个临时挂载磁盘，\(failed.count) 个失败：\(failedNames)"
    }

    private nonisolated static func formatNames(_ names: [String], maxListed: Int = 4) -> String {
        guard names.count > maxListed else {
            return names.joined(separator: "、")
        }
        let prefix = names.prefix(maxListed).joined(separator: "、")
        return "\(prefix) 等"
    }
}
