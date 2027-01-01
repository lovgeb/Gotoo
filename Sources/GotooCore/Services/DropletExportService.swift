import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Minimal droplet metadata written to `<Droplet>.app/Contents/Resources/droplet.json`.
/// Never contains passwords, tokens, private keys, hostnames, or usernames.
public struct DropletManifest: Codable, Sendable, Equatable {
    public let serverID: UUID
    public let remotePathOverride: String?
    public let conflictPolicy: ConflictPolicyOption

    public init(
        serverID: UUID,
        remotePathOverride: String? = nil,
        conflictPolicy: ConflictPolicyOption = .ask
    ) {
        self.serverID = serverID
        let trimmed = remotePathOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remotePathOverride = (trimmed?.isEmpty == false) ? trimmed : nil
        self.conflictPolicy = conflictPolicy
    }
}

/// Temporary handoff payload written under Application Support by `GotooDropletLauncher`
/// and consumed by `DropletUploadDispatcher` when `gotoo://droplet-upload?request=<UUID>` arrives.
public struct DropletHandoffPayload: Codable, Sendable, Equatable {
    public let requestID: UUID
    public let serverID: UUID
    public let remotePathOverride: String?
    public let conflictPolicy: ConflictPolicyOption
    public let filePaths: [String]
    public let createdAt: Date

    public init(
        requestID: UUID = UUID(),
        serverID: UUID,
        remotePathOverride: String? = nil,
        conflictPolicy: ConflictPolicyOption = .ask,
        filePaths: [String],
        createdAt: Date = Date()
    ) {
        self.requestID = requestID
        self.serverID = serverID
        let trimmed = remotePathOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remotePathOverride = (trimmed?.isEmpty == false) ? trimmed : nil
        self.conflictPolicy = conflictPolicy
        self.filePaths = filePaths
        self.createdAt = createdAt
    }
}

/// User-selected options when exporting a server upload droplet `.app`.
public struct DropletExportOptions: Sendable, Equatable {
    public var dropletName: String
    public var remotePathOverride: String?
    public var conflictPolicy: ConflictPolicyOption

    public init(
        dropletName: String,
        remotePathOverride: String? = nil,
        conflictPolicy: ConflictPolicyOption = .ask
    ) {
        self.dropletName = dropletName
        let trimmed = remotePathOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.remotePathOverride = (trimmed?.isEmpty == false) ? trimmed : nil
        self.conflictPolicy = conflictPolicy
    }
}

/// Errors raised during droplet `.app` bundle export and signing.
public enum DropletExportError: Error, LocalizedError, Equatable, Sendable {
    case unsupportedProtocol(ServerProtocolKind)
    case missingLauncherBinary
    case invalidDropletName
    case invalidRemotePathOverride
    case bundleAssemblyFailed(String)
    case codesignFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedProtocol(let kind):
            return DropletExportService.unsupportedReason(for: kind)
                ?? GotooL10n.text(
                    "droplet.error.unsupportedProtocolGeneric",
                    defaultValue: "Upload droplets are only supported for SFTP, WebDAV, and FTP servers."
                )
        case .missingLauncherBinary:
            return GotooL10n.text(
                "droplet.error.missingLauncher",
                defaultValue: "GotooDropletLauncher helper binary was not found. Rebuild or reinstall Gotoo.app."
            )
        case .invalidDropletName:
            return GotooL10n.text(
                "droplet.error.invalidName",
                defaultValue: "Please enter a valid droplet name."
            )
        case .invalidRemotePathOverride:
            return GotooL10n.text(
                "droplet.error.invalidRemotePath",
                defaultValue: "The remote path override cannot contain '..' segments or control characters."
            )
        case .bundleAssemblyFailed(let detail):
            return String(
                format: GotooL10n.text(
                    "droplet.error.assemblyFailed",
                    defaultValue: "Failed to assemble droplet bundle: %@"
                ),
                detail
            )
        case .codesignFailed(let detail):
            return String(
                format: GotooL10n.text(
                    "droplet.error.codesignFailed",
                    defaultValue: "Failed to ad-hoc sign droplet bundle: %@"
                ),
                detail
            )
        }
    }
}

/// Assembles self-contained, locally ad-hoc-signed macOS `.app` upload droplets backed by `GotooDropletLauncher`.
public enum DropletExportService {
    public static let helperBinaryName = "GotooDropletLauncher"
    public static let bundleIdentifierPrefix = "com.gotoo.droplet."
    public static let supportedProtocols: Set<ServerProtocolKind> = [.sftp, .webdav, .ftp, .s3]

    @usableFromInline
    static let installedAppHelpersDirectoryURL = URL(
        fileURLWithPath: "/Applications/Gotoo.app/Contents/Helpers",
        isDirectory: true
    )

    @usableFromInline
    static var defaultAllowDebugBuildFallback: Bool {
        #if DEBUG
            return true
        #else
            return false
        #endif
    }

    public static func isSupportedProtocol(_ kind: ServerProtocolKind) -> Bool {
        supportedProtocols.contains(kind)
    }

    public static func unsupportedReason(for kind: ServerProtocolKind) -> String? {
        switch kind {
        case .sftp, .webdav, .ftp, .s3:
            return nil
        case .ssh:
            return GotooL10n.text(
                "droplet.unsupported.ssh",
                defaultValue: "SSH servers are terminal-only. Save an SFTP, WebDAV, or FTP server to export an upload droplet."
            )
        case .smb:
            return GotooL10n.text(
                "droplet.unsupported.smb",
                defaultValue: "Unmounted SMB shares cannot be exported as upload droplets. Supported protocols: SFTP, WebDAV, and FTP."
            )
        }
    }

    public static func defaultDropletName(for server: ServerConnectionConfig) -> String {
        let base = server.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = base.isEmpty ? server.host.trimmingCharacters(in: .whitespacesAndNewlines) : base
        let sanitized = sanitizeBundleDisplayName(candidate)
        if sanitized.isEmpty {
            return "Gotoo Upload"
        }
        return sanitized
    }

    public static func sanitizeBundleDisplayName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutExt =
            trimmed.lowercased().hasSuffix(".app")
            ? String(trimmed.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        let invalidChars = CharacterSet(charactersIn: "/:\\\0").union(.controlCharacters)
        let pieces = withoutExt.components(separatedBy: invalidChars).filter {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
        let joined = pieces.joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        if joined.isEmpty || joined.allSatisfy({ $0 == "." }) {
            return ""
        }
        return joined
    }

    public static func isValidRemotePathOverride(_ raw: String?) -> Bool {
        guard let raw else { return true }
        if raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return false
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return true
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        return !segments.contains("..") && !segments.contains(".")
    }

    public static func makeUniqueBundleIdentifier(
        for serverID: UUID,
        nonce: String = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
    ) -> String {
        let serverPart = String(serverID.uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
        let allowed = CharacterSet.alphanumerics
        let cleanNonce = String(nonce.unicodeScalars.filter { allowed.contains($0) }).lowercased()
        let suffix = cleanNonce.isEmpty ? "00000000" : cleanNonce
        return "\(bundleIdentifierPrefix)\(serverPart).\(suffix)"
    }

    public static func discoverLauncherBinaryURL(
        bundleURL: URL = Bundle.main.bundleURL,
        executableURL: URL? = Bundle.main.executableURL,
        installedAppHelpersDirectoryURL: URL = DropletExportService.installedAppHelpersDirectoryURL,
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        allowDebugBuildFallback: Bool = defaultAllowDebugBuildFallback
    ) -> URL? {
        var candidates: [URL] = [
            bundleURL
                .appendingPathComponent("Contents/Helpers", isDirectory: true)
                .appendingPathComponent(helperBinaryName)
        ]
        if let executableURL {
            candidates.append(
                executableURL
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Helpers", isDirectory: true)
                    .appendingPathComponent(helperBinaryName)
            )
            if allowDebugBuildFallback {
                candidates.append(
                    executableURL
                        .deletingLastPathComponent()
                        .appendingPathComponent(helperBinaryName)
                )
            }
        }
        candidates.append(installedAppHelpersDirectoryURL.appendingPathComponent(helperBinaryName))
        if allowDebugBuildFallback {
            candidates.append(
                currentDirectoryURL
                    .appendingPathComponent(".build/debug", isDirectory: true)
                    .appendingPathComponent(helperBinaryName)
            )
            candidates.append(
                currentDirectoryURL
                    .appendingPathComponent(".build/release", isDirectory: true)
                    .appendingPathComponent(helperBinaryName)
            )
        }

        let fm = FileManager.default
        for candidate in candidates {
            let resolved = candidate.standardizedFileURL
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: resolved.path, isDirectory: &isDir),
                !isDir.boolValue,
                fm.isExecutableFile(atPath: resolved.path)
            {
                return resolved
            }
        }
        return nil
    }

    @discardableResult
    public static func exportDroplet(
        for server: ServerConnectionConfig,
        options: DropletExportOptions,
        destinationURL: URL,
        launcherBinaryURL: URL? = nil,
        iconData: Data? = nil,
        codesignRunner: ((URL) throws -> Void)? = nil,
        bundleInstaller: ((URL, URL) throws -> Void)? = nil
    ) throws -> URL {
        guard isSupportedProtocol(server.kind) else {
            throw DropletExportError.unsupportedProtocol(server.kind)
        }
        guard isValidRemotePathOverride(options.remotePathOverride) else {
            throw DropletExportError.invalidRemotePathOverride
        }

        let resolvedLauncher = launcherBinaryURL ?? discoverLauncherBinaryURL()
        guard let resolvedLauncher else {
            throw DropletExportError.missingLauncherBinary
        }

        let cleanName = sanitizeBundleDisplayName(
            options.dropletName.isEmpty ? destinationURL.deletingPathExtension().lastPathComponent : options.dropletName
        )
        guard !cleanName.isEmpty else {
            throw DropletExportError.invalidDropletName
        }

        let normalizedDestination: URL
        if destinationURL.pathExtension.lowercased() == "app" {
            normalizedDestination = destinationURL.standardizedFileURL
        } else {
            normalizedDestination = destinationURL.appendingPathExtension("app").standardizedFileURL
        }

        let fm = FileManager.default
        let parentDir = normalizedDestination.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        } catch {
            throw DropletExportError.bundleAssemblyFailed(error.localizedDescription)
        }

        let stagingParent: URL
        if let replacementDir = try? fm.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: normalizedDestination,
            create: true
        ) {
            stagingParent = replacementDir
        } else {
            stagingParent = fm.temporaryDirectory.appendingPathComponent("gotoo-droplet-export-\(UUID().uuidString)", isDirectory: true)
        }
        let stagedBundle = stagingParent.appendingPathComponent(normalizedDestination.lastPathComponent, isDirectory: true)
        defer { try? fm.removeItem(at: stagingParent) }

        do {
            let contentsDir = stagedBundle.appendingPathComponent("Contents", isDirectory: true)
            let macOSDir = contentsDir.appendingPathComponent("MacOS", isDirectory: true)
            let resourcesDir = contentsDir.appendingPathComponent("Resources", isDirectory: true)
            try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

            let targetExec = macOSDir.appendingPathComponent(helperBinaryName)
            try fm.copyItem(at: resolvedLauncher, to: targetExec)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetExec.path)

            let manifest = DropletManifest(
                serverID: server.id,
                remotePathOverride: options.remotePathOverride,
                conflictPolicy: options.conflictPolicy
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let manifestData = try encoder.encode(manifest)
            let manifestURL = resourcesDir.appendingPathComponent("droplet.json")
            try manifestData.write(to: manifestURL, options: .atomic)

            let resolvedIconData = iconData ?? renderDropletIconICNS(for: server.kind)
            let hasIcon: Bool
            if let resolvedIconData, !resolvedIconData.isEmpty {
                let iconURL = resourcesDir.appendingPathComponent("AppIcon.icns")
                try resolvedIconData.write(to: iconURL, options: .atomic)
                hasIcon = true
            } else {
                hasIcon = false
            }

            let bundleID = makeUniqueBundleIdentifier(for: server.id)
            let infoPlist = makeInfoPlistDictionary(
                displayName: cleanName,
                bundleIdentifier: bundleID,
                hasIcon: hasIcon
            )
            let plistData = try PropertyListSerialization.data(
                fromPropertyList: infoPlist,
                format: .xml,
                options: 0
            )
            try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"), options: .atomic)
            try Data("APPL????".utf8).write(to: contentsDir.appendingPathComponent("PkgInfo"), options: .atomic)
        } catch let error as DropletExportError {
            throw error
        } catch {
            throw DropletExportError.bundleAssemblyFailed(error.localizedDescription)
        }

        let signer = codesignRunner ?? Self.defaultAdHocCodesign
        try signer(stagedBundle)

        let installer = bundleInstaller ?? Self.defaultInstallBundle
        do {
            try installer(stagedBundle, normalizedDestination)
        } catch {
            throw DropletExportError.bundleAssemblyFailed(error.localizedDescription)
        }

        return normalizedDestination
    }

    private static func defaultInstallBundle(stagedBundleURL: URL, destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(
                destinationURL,
                withItemAt: stagedBundleURL,
                backupItemName: nil,
                options: []
            )
        } else {
            try fm.moveItem(at: stagedBundleURL, to: destinationURL)
        }
    }

    public static func makeInfoPlistDictionary(
        displayName: String,
        bundleIdentifier: String,
        hasIcon: Bool
    ) -> [String: Any] {
        var dict: [String: Any] = [
            "CFBundleName": displayName,
            "CFBundleDisplayName": displayName,
            "CFBundleExecutable": helperBinaryName,
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1.0",
            "CFBundlePackageType": "APPL",
            "LSMinimumSystemVersion": "14.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true,
            "NSPrincipalClass": "NSApplication",
            "CFBundleDocumentTypes": [
                [
                    "CFBundleTypeName": "Uploadable Items",
                    "CFBundleTypeRole": "Viewer",
                    "LSHandlerRank": "Alternate",
                    "LSItemContentTypes": [
                        "public.item",
                        "public.folder",
                        "public.data",
                    ],
                ]
            ],
        ]
        if hasIcon {
            dict["CFBundleIconFile"] = "AppIcon"
        }
        return dict
    }

    public static func defaultAdHocCodesign(bundleURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--deep", "--sign", "-", bundleURL.path]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw DropletExportError.codesignFailed(error.localizedDescription)
        }
        let errData = (try? stderrPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw DropletExportError.codesignFailed(
                errText.isEmpty ? "codesign exited with status \(process.terminationStatus)" : errText
            )
        }
    }

    /// Generates a self-contained `.icns` icon representing a server upload droplet.
    public static func renderDropletIconICNS(for protocolKind: ServerProtocolKind) -> Data? {
        let size = 512
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let ctx = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return nil
        }

        let rect = CGRect(x: 36, y: 36, width: CGFloat(size - 72), height: CGFloat(size - 72))
        let cornerRadius: CGFloat = 96
        let roundedPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.clip()

        let gradientColors: [CGColor]
        switch protocolKind {
        case .sftp:
            gradientColors = [
                CGColor(red: 0.14, green: 0.45, blue: 0.92, alpha: 1.0),
                CGColor(red: 0.08, green: 0.25, blue: 0.64, alpha: 1.0),
            ]
        case .webdav:
            gradientColors = [
                CGColor(red: 0.12, green: 0.60, blue: 0.64, alpha: 1.0),
                CGColor(red: 0.06, green: 0.36, blue: 0.46, alpha: 1.0),
            ]
        case .ftp:
            gradientColors = [
                CGColor(red: 0.85, green: 0.46, blue: 0.16, alpha: 1.0),
                CGColor(red: 0.60, green: 0.26, blue: 0.09, alpha: 1.0),
            ]
        case .s3:
            gradientColors = [
                CGColor(red: 0.90, green: 0.52, blue: 0.12, alpha: 1.0),
                CGColor(red: 0.66, green: 0.28, blue: 0.06, alpha: 1.0),
            ]
        case .ssh, .smb:
            gradientColors = [
                CGColor(red: 0.35, green: 0.39, blue: 0.46, alpha: 1.0),
                CGColor(red: 0.20, green: 0.23, blue: 0.28, alpha: 1.0),
            ]
        }

        if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradientColors as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Subtle inner highlight ring
        ctx.saveGState()
        ctx.addPath(roundedPath)
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.25))
        ctx.setLineWidth(6)
        ctx.strokePath()
        ctx.restoreGState()

        // Upward upload arrow + tray silhouette
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.96))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(30)

        // Arrow shaft
        ctx.move(to: CGPoint(x: 256, y: 196))
        ctx.addLine(to: CGPoint(x: 256, y: 364))
        // Arrow head
        ctx.move(to: CGPoint(x: 186, y: 294))
        ctx.addLine(to: CGPoint(x: 256, y: 364))
        ctx.addLine(to: CGPoint(x: 326, y: 294))
        // Upload tray base
        ctx.move(to: CGPoint(x: 152, y: 204))
        ctx.addLine(to: CGPoint(x: 152, y: 152))
        ctx.addLine(to: CGPoint(x: 360, y: 152))
        ctx.addLine(to: CGPoint(x: 360, y: 204))
        ctx.strokePath()
        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else { return nil }
        let mutableData = NSMutableData()
        guard
            let dest = CGImageDestinationCreateWithData(
                mutableData as CFMutableData,
                UTType.icns.identifier as CFString,
                1,
                nil
            )
        else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }
}
