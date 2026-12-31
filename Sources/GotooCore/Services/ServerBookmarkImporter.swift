import Foundation

// MARK: - Bookmark Import Models

public enum BookmarkImportSourceFormat: String, CaseIterable, Sendable {
    case fileZilla
    case cyberduck
    case transmit
    case forkLift
    case sshConfig

    public var localizedTitle: String {
        switch self {
        case .fileZilla:
            return GotooL10n.text("bookmarkImport.format.fileZilla", defaultValue: "FileZilla")
        case .cyberduck:
            return GotooL10n.text("bookmarkImport.format.cyberduck", defaultValue: "Cyberduck")
        case .transmit:
            return GotooL10n.text("bookmarkImport.format.transmit", defaultValue: "Transmit")
        case .forkLift:
            return GotooL10n.text("bookmarkImport.format.forkLift", defaultValue: "ForkLift")
        case .sshConfig:
            return GotooL10n.text("bookmarkImport.format.sshConfig", defaultValue: "SSH Config (~/.ssh/config)")
        }
    }
}

public enum BookmarkDuplicatePolicy: String, CaseIterable, Sendable {
    case skip
    case overwrite
    case keepBoth

    public var localizedTitle: String {
        switch self {
        case .skip:
            return GotooL10n.text("bookmarkImport.duplicate.skip", defaultValue: "Skip Duplicates")
        case .overwrite:
            return GotooL10n.text("bookmarkImport.duplicate.overwrite", defaultValue: "Overwrite Matching")
        case .keepBoth:
            return GotooL10n.text("bookmarkImport.duplicate.keepBoth", defaultValue: "Keep Both")
        }
    }
}

public struct ImportedServerCandidate: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var config: ServerConnectionConfig
    /// Kept strictly in memory for optional Keychain storage on user opt-in; never serialized to JSON.
    public var password: String?
    public let sourceFormat: BookmarkImportSourceFormat
    public var sourceLabel: String

    public init(
        id: UUID = UUID(),
        config: ServerConnectionConfig,
        password: String? = nil,
        sourceFormat: BookmarkImportSourceFormat,
        sourceLabel: String = ""
    ) {
        var safeConfig = config
        safeConfig.allowInsecureTLS = false
        safeConfig.groupPath = ServerConnectionConfig.normalizeGroupPath(config.groupPath)
        self.id = id
        self.config = safeConfig
        self.password = (password?.isEmpty == true) ? nil : password
        self.sourceFormat = sourceFormat
        self.sourceLabel = sourceLabel
    }

    public var hasPassword: Bool {
        if let password, !password.isEmpty {
            return true
        }
        return false
    }
}

public struct SkippedBookmarkItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let protocolName: String
    public let groupPath: [String]
    public let reason: String

    public init(
        id: UUID = UUID(),
        name: String,
        protocolName: String,
        groupPath: [String] = [],
        reason: String
    ) {
        self.id = id
        self.name = name
        self.protocolName = protocolName
        self.groupPath = ServerConnectionConfig.normalizeGroupPath(groupPath)
        self.reason = reason
    }
}

public struct BookmarkImportParseResult: Equatable, Sendable {
    public let sourceFormat: BookmarkImportSourceFormat
    public let candidates: [ImportedServerCandidate]
    public let skipped: [SkippedBookmarkItem]
    public let warnings: [String]

    public init(
        sourceFormat: BookmarkImportSourceFormat,
        candidates: [ImportedServerCandidate],
        skipped: [SkippedBookmarkItem] = [],
        warnings: [String] = []
    ) {
        self.sourceFormat = sourceFormat
        self.candidates = candidates
        self.skipped = skipped
        self.warnings = warnings
    }
}

public struct ImportedServerPassword: Equatable, Sendable {
    public let serverID: UUID
    public let password: String

    public init(serverID: UUID, password: String) {
        self.serverID = serverID
        self.password = password
    }
}

public struct BookmarkImportPlanResult: Equatable, Sendable {
    public let mergedServers: [ServerConnectionConfig]
    public let passwordsToSave: [ImportedServerPassword]
    public let addedCount: Int
    public let overwrittenCount: Int
    public let skippedDuplicateCount: Int

    public init(
        mergedServers: [ServerConnectionConfig],
        passwordsToSave: [ImportedServerPassword],
        addedCount: Int,
        overwrittenCount: Int,
        skippedDuplicateCount: Int
    ) {
        self.mergedServers = mergedServers
        self.passwordsToSave = passwordsToSave
        self.addedCount = addedCount
        self.overwrittenCount = overwrittenCount
        self.skippedDuplicateCount = skippedDuplicateCount
    }
}

public enum ServerBookmarkImportError: LocalizedError, Equatable, Sendable {
    case unreadableFile(String)
    case unsupportedFormat(String)
    case malformedFileZillaXML(String)
    case malformedPropertyList(String)
    case malformedJSON(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let detail):
            return String(
                format: GotooL10n.text("bookmarkImport.error.unreadable", defaultValue: "Unable to read bookmark file: %@"),
                detail
            )
        case .unsupportedFormat(let detail):
            return String(
                format: GotooL10n.text("bookmarkImport.error.unsupportedFormat", defaultValue: "Unsupported bookmark format: %@"),
                detail
            )
        case .malformedFileZillaXML(let detail):
            return String(
                format: GotooL10n.text("bookmarkImport.error.fileZillaXML", defaultValue: "Invalid FileZilla XML: %@"),
                detail
            )
        case .malformedPropertyList(let detail):
            return String(
                format: GotooL10n.text("bookmarkImport.error.plist", defaultValue: "Invalid property list bookmark file: %@"),
                detail
            )
        case .malformedJSON(let detail):
            return String(
                format: GotooL10n.text("bookmarkImport.error.json", defaultValue: "Invalid JSON bookmark file: %@"),
                detail
            )
        }
    }
}

public struct DetectedBookmarkSource: Identifiable, Equatable, Sendable {
    public let id: String
    public let format: BookmarkImportSourceFormat
    public let url: URL
    public let displayPath: String
    public let estimatedItemCount: Int?

    public init(
        format: BookmarkImportSourceFormat,
        url: URL,
        displayPath: String? = nil,
        estimatedItemCount: Int? = nil
    ) {
        let standardized = url.standardizedFileURL
        self.id = "\(format.rawValue):\(standardized.path)"
        self.format = format
        self.url = standardized
        self.displayPath = displayPath ?? (standardized.path as NSString).abbreviatingWithTildeInPath
        self.estimatedItemCount = estimatedItemCount
    }
}

// MARK: - Pure-Swift Bookmark Importer

/// Pure-Swift importer for FileZilla `sitemanager.xml`, Cyberduck `.duck` files/folders,
/// Transmit exports, ForkLift exports, and `~/.ssh/config`.
public enum ServerBookmarkImporter {

    // MARK: - Read-Only Installed Source Detection

    /// Checks standard macOS bookmark store locations for FileZilla, Cyberduck, and `~/.ssh/config`.
    /// Strictly read-only: never reads file contents or extracts passwords before user confirmation,
    /// and silently skips unreadable paths when Full Disk Access is not granted.
    public static func detectInstalledBookmarkSources(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> [DetectedBookmarkSource] {
        let standardizedHome = homeDirectory.standardizedFileURL
        var detected: [DetectedBookmarkSource] = []
        var seenPaths: Set<String> = []

        func abbreviatedDisplayPath(for url: URL) -> String {
            let path = url.standardizedFileURL.path
            let homePath = standardizedHome.path
            if path == homePath {
                return "~"
            }
            if path.hasPrefix(homePath + "/") {
                return "~" + path.dropFirst(homePath.count)
            }
            return (path as NSString).abbreviatingWithTildeInPath
        }

        func isReadableNonEmptyRegularFile(at url: URL) -> Bool {
            var isDir: ObjCBool = false
            let path = url.path
            guard fileManager.fileExists(atPath: path, isDirectory: &isDir),
                !isDir.boolValue,
                fileManager.isReadableFile(atPath: path)
            else {
                return false
            }
            guard let attrs = try? fileManager.attributesOfItem(atPath: path),
                let size = (attrs[.size] as? NSNumber)?.intValue,
                size > 0
            else {
                return false
            }
            return true
        }

        func countReadableCyberduckBookmarks(in directoryURL: URL) -> Int {
            var isDir: ObjCBool = false
            let path = directoryURL.path
            guard fileManager.fileExists(atPath: path, isDirectory: &isDir),
                isDir.boolValue,
                fileManager.isReadableFile(atPath: path),
                let enumerator = fileManager.enumerator(
                    at: directoryURL.standardizedFileURL,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                return 0
            }
            var count = 0
            for case let fileURL as URL in enumerator {
                if fileURL.pathExtension.lowercased() == "duck",
                    fileManager.isReadableFile(atPath: fileURL.path)
                {
                    count += 1
                }
            }
            return count
        }

        // 1. FileZilla sitemanager.xml (standard macOS ~/.config/filezilla and legacy ~/.filezilla)
        let fileZillaCandidates: [URL] = [
            standardizedHome.appendingPathComponent(".config/filezilla/sitemanager.xml", isDirectory: false),
            standardizedHome.appendingPathComponent(".filezilla/sitemanager.xml", isDirectory: false),
        ]
        for candidate in fileZillaCandidates {
            let standardized = candidate.standardizedFileURL
            if seenPaths.insert(standardized.path).inserted,
                isReadableNonEmptyRegularFile(at: standardized)
            {
                detected.append(
                    DetectedBookmarkSource(
                        format: .fileZilla,
                        url: standardized,
                        displayPath: abbreviatedDisplayPath(for: standardized),
                        estimatedItemCount: nil
                    )
                )
                break
            }
        }

        // 2. Cyberduck bookmark directories (direct download, App Store group container, legacy sandbox)
        let cyberduckCandidates: [URL] = [
            standardizedHome.appendingPathComponent("Library/Application Support/Cyberduck/Bookmarks", isDirectory: true),
            standardizedHome.appendingPathComponent(
                "Library/Group Containers/G69SCX94XU.duck/Library/Application Support/duck/Bookmarks",
                isDirectory: true
            ),
            standardizedHome.appendingPathComponent(
                "Library/Containers/ch.sudo.cyberduck/Data/Library/Application Support/Cyberduck/Bookmarks",
                isDirectory: true
            ),
        ]
        for candidate in cyberduckCandidates {
            let standardized = candidate.standardizedFileURL
            guard seenPaths.insert(standardized.path).inserted else { continue }
            let duckCount = countReadableCyberduckBookmarks(in: standardized)
            if duckCount > 0 {
                detected.append(
                    DetectedBookmarkSource(
                        format: .cyberduck,
                        url: standardized,
                        displayPath: abbreviatedDisplayPath(for: standardized),
                        estimatedItemCount: duckCount
                    )
                )
                break
            }
        }

        // 3. OpenSSH client configuration (~/.ssh/config)
        let sshConfigURL = standardizedHome.appendingPathComponent(".ssh/config", isDirectory: false).standardizedFileURL
        if seenPaths.insert(sshConfigURL.path).inserted,
            isReadableNonEmptyRegularFile(at: sshConfigURL)
        {
            detected.append(
                DetectedBookmarkSource(
                    format: .sshConfig,
                    url: sshConfigURL,
                    displayPath: abbreviatedDisplayPath(for: sshConfigURL),
                    estimatedItemCount: nil
                )
            )
        }

        return detected
    }

    // MARK: - Auto-Detection & File/Folder Entry Point

    public static func importFromURL(_ url: URL) throws -> BookmarkImportParseResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw ServerBookmarkImportError.unreadableFile(url.lastPathComponent)
        }
        if isDir.boolValue {
            return try parseCyberduckDirectory(at: url)
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ServerBookmarkImportError.unreadableFile(error.localizedDescription)
        }

        let ext = url.pathExtension.lowercased()
        let fileName = url.lastPathComponent.lowercased()

        if ext == "duck" {
            return try parseCyberduckDuck(data, groupPath: [], sourceLabel: url.lastPathComponent)
        }
        if fileName == "config" || ext == "sshconfig" {
            guard let text = String(data: data, encoding: .utf8) else {
                throw ServerBookmarkImportError.unreadableFile(url.lastPathComponent)
            }
            let entries = SSHConfigParser.parse(
                content: text,
                baseDirectory: url.deletingLastPathComponent(),
                sourceFilePath: url.standardizedFileURL.path
            )
            return candidatesFromSSHConfig(entries: entries)
        }

        if let textPrefix = String(data: data.prefix(1024), encoding: .utf8) {
            if textPrefix.contains("<FileZilla3") || textPrefix.contains("<Servers>") {
                return try parseFileZillaXML(data)
            }
        }

        // Try Property List (Cyberduck, Transmit, ForkLift)
        if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            if let dict = plist as? [String: Any] {
                if dict["Hostname"] != nil && dict["Protocol"] != nil {
                    return try parseCyberduckDuck(data, groupPath: [], sourceLabel: url.lastPathComponent)
                }
                if looksLikeForkLiftObject(dict) || fileName.contains("forklift") {
                    return try parseForkLiftExport(data)
                }
                if looksLikeTransmitObject(dict) || ext == "transmit" || fileName.contains("transmit") {
                    return try parseTransmitExport(data)
                }
                // Fallback plist heuristic: try Transmit then ForkLift
                if let transmitResult = try? parseTransmitExport(data),
                    !transmitResult.candidates.isEmpty || !transmitResult.skipped.isEmpty
                {
                    return transmitResult
                }
                if let forkLiftResult = try? parseForkLiftExport(data),
                    !forkLiftResult.candidates.isEmpty || !forkLiftResult.skipped.isEmpty
                {
                    return forkLiftResult
                }
            } else if plist is [Any] {
                if fileName.contains("forklift") {
                    return try parseForkLiftExport(data)
                }
                if let transmitResult = try? parseTransmitExport(data),
                    !transmitResult.candidates.isEmpty || !transmitResult.skipped.isEmpty
                {
                    return transmitResult
                }
                if let forkLiftResult = try? parseForkLiftExport(data),
                    !forkLiftResult.candidates.isEmpty || !forkLiftResult.skipped.isEmpty
                {
                    return forkLiftResult
                }
            }
        }

        // Try JSON (ForkLift / Transmit)
        if let jsonObj = try? JSONSerialization.jsonObject(with: data, options: []) {
            if let dict = jsonObj as? [String: Any] {
                if looksLikeTransmitObject(dict) || fileName.contains("transmit") {
                    return try parseTransmitExport(data)
                }
                if looksLikeForkLiftObject(dict) || fileName.contains("forklift") {
                    return try parseForkLiftExport(data)
                }
            }
            if fileName.contains("transmit") {
                return try parseTransmitExport(data)
            }
            if let forkLiftResult = try? parseForkLiftExport(data),
                !forkLiftResult.candidates.isEmpty || !forkLiftResult.skipped.isEmpty
            {
                return forkLiftResult
            }
            if let transmitResult = try? parseTransmitExport(data),
                !transmitResult.candidates.isEmpty || !transmitResult.skipped.isEmpty
            {
                return transmitResult
            }
        }

        throw ServerBookmarkImportError.unsupportedFormat(url.lastPathComponent)
    }

    // MARK: - FileZilla sitemanager.xml

    public static func parseFileZillaXML(_ data: Data) throws -> BookmarkImportParseResult {
        let delegate = FileZillaXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            let detail = parser.parserError?.localizedDescription ?? "XML parse failure"
            throw ServerBookmarkImportError.malformedFileZillaXML(detail)
        }
        return BookmarkImportParseResult(
            sourceFormat: .fileZilla,
            candidates: delegate.candidates,
            skipped: delegate.skipped,
            warnings: delegate.warnings
        )
    }

    /// Decodes FileZilla `<RemoteDir>` format (`1 0 3 var 3 www` -> `/var/www`) or standard paths.
    static func decodeFileZillaRemoteDir(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            return trimmed
        }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count >= 2, Int(tokens[0]) != nil, let prefixLen = Int(tokens[1]), prefixLen >= 0 else {
            return trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
        }
        // Skip server type token and prefix length + prefix bytes (if any)
        var idx = 2
        if prefixLen > 0, idx < tokens.count {
            idx += 1
        }
        var segments: [String] = []
        while idx + 1 < tokens.count {
            guard Int(tokens[idx]) != nil else {
                return "/\(trimmed)"
            }
            let seg = tokens[idx + 1]
            if !seg.isEmpty {
                segments.append(seg)
            }
            idx += 2
        }
        if segments.isEmpty {
            return "/"
        }
        return "/" + segments.joined(separator: "/")
    }

    // MARK: - Cyberduck .duck File & Directory

    public static func parseCyberduckDuck(
        _ data: Data,
        groupPath: [String] = [],
        sourceLabel: String = ""
    ) throws -> BookmarkImportParseResult {
        let plist: Any
        do {
            plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw ServerBookmarkImportError.malformedPropertyList(error.localizedDescription)
        }
        guard let dict = plist as? [String: Any] else {
            throw ServerBookmarkImportError.malformedPropertyList("Expected dictionary root")
        }

        let host = stringValue(dict["Hostname"]) ?? stringValue(dict["Host"]) ?? ""
        let rawProto = stringValue(dict["Protocol"]) ?? ""
        let nickname = stringValue(dict["Nickname"]) ?? stringValue(dict["Name"]) ?? ""
        let displayName = nickname.isEmpty ? (host.isEmpty ? sourceLabel : host) : nickname

        var effectiveGroupPath = ServerConnectionConfig.normalizeGroupPath(groupPath)
        if effectiveGroupPath.isEmpty {
            if let labels = dict["Labels"] as? [String], !labels.isEmpty {
                effectiveGroupPath = ServerConnectionConfig.normalizeGroupPath(labels)
            } else if let folder = stringValue(dict["Group"]) ?? stringValue(dict["Folder"]), !folder.isEmpty {
                effectiveGroupPath = ServerConnectionConfig.parseGroupPath(folder)
            }
        }

        guard let mapped = mapProtocol(rawProto) else {
            let reason = unsupportedProtocolReason(rawProto)
            let skipped = SkippedBookmarkItem(
                name: displayName.isEmpty ? "Unnamed" : displayName,
                protocolName: rawProto.isEmpty ? "Unknown" : rawProto,
                groupPath: effectiveGroupPath,
                reason: reason
            )
            return BookmarkImportParseResult(sourceFormat: .cyberduck, candidates: [], skipped: [skipped])
        }

        guard !host.isEmpty else {
            let skipped = SkippedBookmarkItem(
                name: displayName.isEmpty ? "Unnamed" : displayName,
                protocolName: rawProto,
                groupPath: effectiveGroupPath,
                reason: GotooL10n.text("bookmarkImport.skip.missingHost", defaultValue: "Missing host address")
            )
            return BookmarkImportParseResult(sourceFormat: .cyberduck, candidates: [], skipped: [skipped])
        }

        let port = intValue(dict["Port"]) ?? mapped.kind.defaultPort
        let username = stringValue(dict["Username"]) ?? stringValue(dict["User"]) ?? ""
        let rawPath = stringValue(dict["Path"]) ?? ""
        let basePath = normalizeRemotePath(rawPath, kind: mapped.kind)
        let keyFile = expandTildeIfNeeded(stringValue(dict["Private Key File"]) ?? stringValue(dict["PrivateKeyFile"]))
        let password = stringValue(dict["Password"])
        let rawWebURL = stringValue(dict["Web URL"]) ?? stringValue(dict["WebURL"])
        let webURL = ServerConnectionConfig.normalizedWebURL(rawWebURL)

        let config = ServerConnectionConfig(
            name: displayName,
            kind: mapped.kind,
            host: host,
            port: clampPort(port, defaultPort: mapped.kind.defaultPort),
            username: username,
            basePath: basePath,
            useTLS: mapped.useTLS,
            allowInsecureTLS: false,
            sshIdentityFile: (mapped.kind == .sftp || mapped.kind == .ssh) ? keyFile : nil,
            proxyJump: nil,
            useTailscaleSSH: false,
            groupPath: effectiveGroupPath,
            webURL: webURL
        )
        let candidate = ImportedServerCandidate(
            config: config,
            password: password,
            sourceFormat: .cyberduck,
            sourceLabel: sourceLabel
        )
        return BookmarkImportParseResult(sourceFormat: .cyberduck, candidates: [candidate])
    }

    public static func parseCyberduckDirectory(at directoryURL: URL) throws -> BookmarkImportParseResult {
        let fm = FileManager.default
        let standardizedRoot = directoryURL.standardizedFileURL
        guard
            let enumerator = fm.enumerator(
                at: standardizedRoot,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else {
            throw ServerBookmarkImportError.unreadableFile(directoryURL.lastPathComponent)
        }

        var duckURLs: [URL] = []
        for case let fileURL as URL in enumerator {
            if fileURL.pathExtension.lowercased() == "duck" {
                duckURLs.append(fileURL.standardizedFileURL)
            }
        }
        duckURLs.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        var candidates: [ImportedServerCandidate] = []
        var skipped: [SkippedBookmarkItem] = []
        var warnings: [String] = []

        let rootComponents = standardizedRoot.pathComponents
        for duckURL in duckURLs {
            let parentComponents = duckURL.deletingLastPathComponent().pathComponents
            let relativeGroup: [String]
            if parentComponents.count > rootComponents.count,
                Array(parentComponents.prefix(rootComponents.count)) == rootComponents
            {
                relativeGroup = Array(parentComponents.dropFirst(rootComponents.count))
            } else {
                relativeGroup = []
            }
            do {
                let data = try Data(contentsOf: duckURL)
                let parsed = try parseCyberduckDuck(data, groupPath: relativeGroup, sourceLabel: duckURL.lastPathComponent)
                candidates.append(contentsOf: parsed.candidates)
                skipped.append(contentsOf: parsed.skipped)
                warnings.append(contentsOf: parsed.warnings)
            } catch {
                warnings.append("\(duckURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        return BookmarkImportParseResult(
            sourceFormat: .cyberduck,
            candidates: candidates,
            skipped: skipped,
            warnings: warnings
        )
    }

    // MARK: - Transmit Bookmark Exports (Plist & JSON)

    public static func parseTransmitExport(_ data: Data) throws -> BookmarkImportParseResult {
        let rootObject: Any
        if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
            rootObject = plist
        } else {
            do {
                rootObject = try JSONSerialization.jsonObject(with: data, options: [])
            } catch {
                throw ServerBookmarkImportError.malformedJSON(error.localizedDescription)
            }
        }

        var candidates: [ImportedServerCandidate] = []
        var skipped: [SkippedBookmarkItem] = []
        var warnings: [String] = []
        parseHierarchicalObject(
            rootObject,
            currentGroupPath: [],
            format: .transmit,
            candidates: &candidates,
            skipped: &skipped,
            warnings: &warnings
        )
        return BookmarkImportParseResult(
            sourceFormat: .transmit,
            candidates: candidates,
            skipped: skipped,
            warnings: warnings
        )
    }

    // MARK: - ForkLift Bookmark Exports (Plist & JSON)

    public static func parseForkLiftExport(_ data: Data) throws -> BookmarkImportParseResult {
        let rootObject: Any
        if let json = try? JSONSerialization.jsonObject(with: data, options: []) {
            rootObject = json
        } else {
            do {
                rootObject = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
            } catch {
                throw ServerBookmarkImportError.malformedPropertyList(error.localizedDescription)
            }
        }

        var candidates: [ImportedServerCandidate] = []
        var skipped: [SkippedBookmarkItem] = []
        var warnings: [String] = []
        parseHierarchicalObject(
            rootObject,
            currentGroupPath: [],
            format: .forkLift,
            candidates: &candidates,
            skipped: &skipped,
            warnings: &warnings
        )
        return BookmarkImportParseResult(
            sourceFormat: .forkLift,
            candidates: candidates,
            skipped: skipped,
            warnings: warnings
        )
    }

    // MARK: - ~/.ssh/config Importer

    public static func loadUserSSHConfigCandidates(
        sshDirectory: URL? = nil,
        targetGroupPath: [String] = []
    ) -> BookmarkImportParseResult {
        let entries = SSHConfigParser.loadUserSSHConfig(sshDirectory: sshDirectory)
        return candidatesFromSSHConfig(entries: entries, targetGroupPath: targetGroupPath)
    }

    public static func candidatesFromSSHConfig(
        entries: [SSHConfigHostEntry],
        targetGroupPath: [String] = []
    ) -> BookmarkImportParseResult {
        let normalizedGroup = ServerConnectionConfig.normalizeGroupPath(targetGroupPath)
        let candidates: [ImportedServerCandidate] = entries.map { entry in
            let config = ServerConnectionConfig(
                name: entry.alias,
                kind: .ssh,
                host: entry.effectiveHost,
                port: clampPort(entry.port ?? 22, defaultPort: 22),
                username: entry.user ?? "",
                basePath: "",
                useTLS: true,
                allowInsecureTLS: false,
                sshIdentityFile: entry.identityFile,
                proxyJump: entry.proxyJump,
                useTailscaleSSH: false,
                groupPath: normalizedGroup
            )
            return ImportedServerCandidate(
                config: config,
                password: nil,
                sourceFormat: .sshConfig,
                sourceLabel: entry.sourceFilePath ?? "~/.ssh/config"
            )
        }
        return BookmarkImportParseResult(sourceFormat: .sshConfig, candidates: candidates)
    }

    // MARK: - Conflict Resolution & Merge Engine

    public static func duplicateMatchKey(for config: ServerConnectionConfig) -> String {
        let host = config.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let user = config.username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let path = normalizeRemotePath(config.basePath, kind: config.kind)
        return "\(config.kind.rawValue.lowercased())|\(host)|\(config.port)|\(user)|\(path)"
    }

    public static func applyImport(
        existing: [ServerConnectionConfig],
        candidates: [ImportedServerCandidate],
        policy: BookmarkDuplicatePolicy,
        savePasswords: Bool,
        targetGroupPrefix: [String] = []
    ) -> BookmarkImportPlanResult {
        let normalizedPrefix = ServerConnectionConfig.normalizeGroupPath(targetGroupPrefix)
        var result = existing
        var keyToIndex: [String: Int] = [:]
        for (idx, srv) in result.enumerated() {
            let key = duplicateMatchKey(for: srv)
            if keyToIndex[key] == nil {
                keyToIndex[key] = idx
            }
        }
        var usedNames = Set(result.map { $0.name.lowercased() })

        var passwordsToSave: [ImportedServerPassword] = []
        var addedCount = 0
        var overwrittenCount = 0
        var skippedDuplicateCount = 0

        for candidate in candidates {
            var cfg = candidate.config
            cfg.allowInsecureTLS = false
            let combinedGroup = ServerConnectionConfig.normalizeGroupPath(normalizedPrefix + cfg.groupPath)
            cfg.groupPath = combinedGroup
            let matchKey = duplicateMatchKey(for: cfg)

            if let existingIdx = keyToIndex[matchKey] {
                switch policy {
                case .skip:
                    skippedDuplicateCount += 1
                    continue
                case .overwrite:
                    let stableID = result[existingIdx].id
                    cfg.id = stableID
                    cfg.allowInsecureTLS = false
                    result[existingIdx] = cfg
                    overwrittenCount += 1
                    if savePasswords, let pwd = candidate.password, !pwd.isEmpty {
                        passwordsToSave.append(ImportedServerPassword(serverID: stableID, password: pwd))
                    }
                case .keepBoth:
                    cfg.id = UUID()
                    cfg.name = disambiguatedName(cfg.name, existingNames: &usedNames)
                    cfg.allowInsecureTLS = false
                    result.append(cfg)
                    addedCount += 1
                    if savePasswords, let pwd = candidate.password, !pwd.isEmpty {
                        passwordsToSave.append(ImportedServerPassword(serverID: cfg.id, password: pwd))
                    }
                }
            } else {
                cfg.id = UUID()
                cfg.allowInsecureTLS = false
                usedNames.insert(cfg.name.lowercased())
                keyToIndex[matchKey] = result.count
                result.append(cfg)
                addedCount += 1
                if savePasswords, let pwd = candidate.password, !pwd.isEmpty {
                    passwordsToSave.append(ImportedServerPassword(serverID: cfg.id, password: pwd))
                }
            }
        }

        return BookmarkImportPlanResult(
            mergedServers: result,
            passwordsToSave: passwordsToSave,
            addedCount: addedCount,
            overwrittenCount: overwrittenCount,
            skippedDuplicateCount: skippedDuplicateCount
        )
    }

    // MARK: - Shared Hierarchical Parser (Transmit / ForkLift)

    private static func parseHierarchicalObject(
        _ object: Any,
        currentGroupPath: [String],
        format: BookmarkImportSourceFormat,
        candidates: inout [ImportedServerCandidate],
        skipped: inout [SkippedBookmarkItem],
        warnings: inout [String]
    ) {
        if let array = object as? [Any] {
            for element in array {
                parseHierarchicalObject(
                    element,
                    currentGroupPath: currentGroupPath,
                    format: format,
                    candidates: &candidates,
                    skipped: &skipped,
                    warnings: &warnings
                )
            }
            return
        }

        guard let dict = object as? [String: Any] else { return }

        // Check if this dictionary is a container / group with child items
        let childContainerKeys = [
            "children", "Children",
            "favorites", "Favorites",
            "collections", "Collections",
            "groups", "Groups",
            "items", "Items",
            "servers", "Servers",
            "bookmarks", "Bookmarks",
        ]
        var foundContainer = false
        let nodeName =
            stringValue(dict["name"])
            ?? stringValue(dict["Name"])
            ?? stringValue(dict["title"])
            ?? stringValue(dict["Title"])
            ?? stringValue(dict["nickname"])
            ?? stringValue(dict["Nickname"])
            ?? ""

        // A root wrapper object has container keys and no host/server; a named folder has a name + container keys
        let hasHost =
            stringValue(dict["server"]) != nil
            || stringValue(dict["Server"]) != nil
            || stringValue(dict["host"]) != nil
            || stringValue(dict["Host"]) != nil
            || stringValue(dict["hostname"]) != nil
            || stringValue(dict["Hostname"]) != nil

        for key in childContainerKeys {
            if let childValue = dict[key] {
                foundContainer = true
                let nextGroupPath: [String]
                if !hasHost, !nodeName.isEmpty, !isSyntheticRootName(nodeName) {
                    nextGroupPath = currentGroupPath + [nodeName]
                } else {
                    nextGroupPath = currentGroupPath
                }
                parseHierarchicalObject(
                    childValue,
                    currentGroupPath: nextGroupPath,
                    format: format,
                    candidates: &candidates,
                    skipped: &skipped,
                    warnings: &warnings
                )
            }
        }

        if foundContainer && !hasHost {
            return
        }

        // Check if this dictionary represents a bookmark/server entry
        guard hasHost || stringValue(dict["protocol"]) != nil || stringValue(dict["Protocol"]) != nil || stringValue(dict["type"]) != nil else {
            return
        }

        // Explicit group/folder path property on flat entries
        var itemGroupPath = currentGroupPath
        if let explicitPath = dict["groupPath"] as? [String], !explicitPath.isEmpty {
            itemGroupPath = ServerConnectionConfig.normalizeGroupPath(explicitPath)
        } else if let folderStr = stringValue(dict["group"]) ?? stringValue(dict["Group"]) ?? stringValue(dict["folder"]) ?? stringValue(dict["Folder"]),
            !folderStr.isEmpty
        {
            itemGroupPath = currentGroupPath + ServerConnectionConfig.parseGroupPath(folderStr)
        }

        let host =
            stringValue(dict["server"])
            ?? stringValue(dict["Server"])
            ?? stringValue(dict["host"])
            ?? stringValue(dict["Host"])
            ?? stringValue(dict["hostname"])
            ?? stringValue(dict["Hostname"])
            ?? ""
        let rawProto =
            stringValue(dict["protocol"])
            ?? stringValue(dict["Protocol"])
            ?? stringValue(dict["type"])
            ?? stringValue(dict["Type"])
            ?? stringValue(dict["scheme"])
            ?? ""
        let displayName = nodeName.isEmpty ? (host.isEmpty ? "Unnamed" : host) : nodeName

        guard let mapped = mapProtocol(rawProto) else {
            skipped.append(
                SkippedBookmarkItem(
                    name: displayName,
                    protocolName: rawProto.isEmpty ? "Unknown" : rawProto,
                    groupPath: itemGroupPath,
                    reason: unsupportedProtocolReason(rawProto)
                )
            )
            return
        }

        guard !host.isEmpty else {
            skipped.append(
                SkippedBookmarkItem(
                    name: displayName,
                    protocolName: rawProto,
                    groupPath: itemGroupPath,
                    reason: GotooL10n.text("bookmarkImport.skip.missingHost", defaultValue: "Missing host address")
                )
            )
            return
        }

        let port =
            intValue(dict["port"])
            ?? intValue(dict["Port"])
            ?? mapped.kind.defaultPort
        let username =
            stringValue(dict["username"])
            ?? stringValue(dict["Username"])
            ?? stringValue(dict["user"])
            ?? stringValue(dict["User"])
            ?? ""
        let rawPath =
            stringValue(dict["initialPath"])
            ?? stringValue(dict["InitialPath"])
            ?? stringValue(dict["remotePath"])
            ?? stringValue(dict["RemotePath"])
            ?? stringValue(dict["path"])
            ?? stringValue(dict["Path"])
            ?? ""
        let password =
            stringValue(dict["password"])
            ?? stringValue(dict["Password"])
        let keyFile = expandTildeIfNeeded(
            stringValue(dict["privateKey"])
                ?? stringValue(dict["PrivateKey"])
                ?? stringValue(dict["privateKeyPath"])
                ?? stringValue(dict["keyFile"])
                ?? stringValue(dict["identityFile"])
        )
        let rawWebURL =
            stringValue(dict["rootURL"])
            ?? stringValue(dict["RootURL"])
            ?? stringValue(dict["webURL"])
            ?? stringValue(dict["WebURL"])
        let webURL = ServerConnectionConfig.normalizedWebURL(rawWebURL)
        let rawWebRootPath =
            stringValue(dict["webRootPath"])
            ?? stringValue(dict["WebRootPath"])
        let webRootPath = ServerConnectionConfig.normalizedWebRootPath(rawWebRootPath)

        let config = ServerConnectionConfig(
            name: displayName,
            kind: mapped.kind,
            host: host,
            port: clampPort(port, defaultPort: mapped.kind.defaultPort),
            username: username,
            basePath: normalizeRemotePath(rawPath, kind: mapped.kind),
            useTLS: mapped.useTLS,
            allowInsecureTLS: false,
            sshIdentityFile: (mapped.kind == .sftp || mapped.kind == .ssh) ? keyFile : nil,
            proxyJump: nil,
            useTailscaleSSH: false,
            groupPath: itemGroupPath,
            webURL: webURL,
            webRootPath: webRootPath
        )
        candidates.append(
            ImportedServerCandidate(
                config: config,
                password: password,
                sourceFormat: format,
                sourceLabel: format.localizedTitle
            )
        )
    }

    // MARK: - Protocol Mapping & Helpers

    static func mapProtocol(_ raw: String) -> (kind: ServerProtocolKind, useTLS: Bool)? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "sftp", "ssh-sftp", "sftp-ssh":
            return (.sftp, true)
        case "ssh":
            return (.ssh, true)
        case "ftp":
            return (.ftp, false)
        case "ftps", "ftpes", "ftp-tls", "ftp-ssl", "ftps-implicit", "ftps-explicit":
            return (.ftp, true)
        case "webdav", "dav", "http", "webdav-http":
            return (.webdav, false)
        case "webdavs", "davs", "https", "webdav-https", "webdav https", "webdav (https)":
            return (.webdav, true)
        case "smb", "smb2", "smb3", "cifs":
            return (.smb, false)
        default:
            return nil
        }
    }

    static func mapFileZillaProtocol(_ code: String) -> (kind: ServerProtocolKind, useTLS: Bool)? {
        switch code.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "0":
            return (.ftp, false)
        case "1":
            return (.sftp, true)
        case "3", "4":
            return (.ftp, true)
        case "5":
            return (.webdav, false)
        case "6":
            return (.webdav, true)
        default:
            return nil
        }
    }

    static func fileZillaProtocolLabel(_ code: String) -> String {
        switch code.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "0": return "FTP"
        case "1": return "SFTP"
        case "3": return "FTPS (Implicit)"
        case "4": return "FTPS (Explicit)"
        case "5": return "WebDAV (HTTP)"
        case "6": return "WebDAV (HTTPS)"
        case "8": return "Amazon S3"
        case "9": return "WebDAV (Storj/Cloud)"
        case "10": return "Backblaze B2"
        case "11": return "Azure"
        case "12": return "Google Cloud Storage"
        case "13": return "Google Drive"
        case "14": return "Dropbox"
        case "15": return "OneDrive"
        default: return code.isEmpty ? "Unknown" : "Protocol \(code)"
        }
    }

    static func unsupportedProtocolReason(_ protocolName: String) -> String {
        let label = protocolName.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(
            format: GotooL10n.text("bookmarkImport.skip.unsupportedProtocol", defaultValue: "Unsupported protocol: %@"),
            label.isEmpty ? "Unknown" : label
        )
    }

    private static func looksLikeTransmitObject(_ dict: [String: Any]) -> Bool {
        dict["collections"] != nil
            || dict["Collections"] != nil
            || dict["initialPath"] != nil
            || dict["InitialPath"] != nil
            || (stringValue(dict["app"])?.lowercased().contains("transmit") == true)
    }

    private static func looksLikeForkLiftObject(_ dict: [String: Any]) -> Bool {
        dict["favorites"] != nil
            || dict["Favorites"] != nil
            || dict["remotePath"] != nil
            || dict["RemotePath"] != nil
            || (stringValue(dict["app"])?.lowercased().contains("forklift") == true)
    }

    private static func isSyntheticRootName(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "root" || lower == "favorites" || lower == "my sites" || lower == "bookmarks"
    }

    private static func disambiguatedName(_ base: String, existingNames: inout Set<String>) -> String {
        let cleanBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let seed = cleanBase.isEmpty ? "Server" : cleanBase
        if !existingNames.contains(seed.lowercased()) {
            existingNames.insert(seed.lowercased())
            return seed
        }
        var counter = 2
        while existingNames.contains("\(seed) (\(counter))".lowercased()) {
            counter += 1
        }
        let unique = "\(seed) (\(counter))"
        existingNames.insert(unique.lowercased())
        return unique
    }

    static func normalizeRemotePath(_ raw: String, kind: ServerProtocolKind) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return kind == .ssh ? "" : "/"
        }
        if trimmed == "~" || trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") {
            return trimmed
        }
        return "/\(trimmed)"
    }

    static func clampPort(_ port: Int, defaultPort: Int) -> Int {
        (1...65535).contains(port) ? port : defaultPort
    }

    static func expandTildeIfNeeded(_ path: String?) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
            return nil
        }
        return (path as NSString).expandingTildeInPath
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let num = value as? NSNumber {
            return num.stringValue
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int {
            return i
        }
        if let num = value as? NSNumber {
            return num.intValue
        }
        if let str = value as? String {
            return Int(str.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}

// MARK: - FileZilla XMLParser Delegate

private final class FileZillaXMLParserDelegate: NSObject, XMLParserDelegate {
    var candidates: [ImportedServerCandidate] = []
    var skipped: [SkippedBookmarkItem] = []
    var warnings: [String] = []

    private var folderStack: [String] = []
    private var pendingFolderNameBuffer: String = ""
    private var isReadingFolderDirectText = false

    private var inServer = false
    private var currentField: String?
    private var currentFieldText: String = ""
    private var currentPassEncoding: String?

    private var serverName = ""
    private var serverHost = ""
    private var serverPort = ""
    private var serverProtocol = ""
    private var serverUser = ""
    private var serverPass = ""
    private var serverPassEncoding = ""
    private var serverRemoteDir = ""
    private var serverKeyfile = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if isReadingFolderDirectText {
            commitPendingFolderName()
        }

        switch elementName {
        case "Folder":
            pendingFolderNameBuffer = ""
            isReadingFolderDirectText = true
        case "Server":
            inServer = true
            serverName = ""
            serverHost = ""
            serverPort = ""
            serverProtocol = ""
            serverUser = ""
            serverPass = ""
            serverPassEncoding = ""
            serverRemoteDir = ""
            serverKeyfile = ""
            currentField = nil
            currentFieldText = ""
        default:
            if inServer {
                currentField = elementName
                currentFieldText = ""
                if elementName == "Pass" {
                    currentPassEncoding = attributeDict["encoding"]?.lowercased()
                }
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inServer, currentField != nil {
            currentFieldText += string
        } else if isReadingFolderDirectText {
            pendingFolderNameBuffer += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "Folder":
            if isReadingFolderDirectText {
                commitPendingFolderName()
            }
            if !folderStack.isEmpty {
                folderStack.removeLast()
            }
        case "Server":
            finalizeServer()
            inServer = false
            currentField = nil
            currentFieldText = ""
        default:
            if inServer, currentField == elementName {
                let value = currentFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
                switch elementName {
                case "Name": serverName = value
                case "Host": serverHost = value
                case "Port": serverPort = value
                case "Protocol": serverProtocol = value
                case "User": serverUser = value
                case "Pass":
                    serverPass = value
                    serverPassEncoding = currentPassEncoding ?? "plain"
                case "RemoteDir": serverRemoteDir = value
                case "Keyfile": serverKeyfile = value
                default: break
                }
                currentField = nil
                currentFieldText = ""
                currentPassEncoding = nil
            }
        }
    }

    private func commitPendingFolderName() {
        let name = pendingFolderNameBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        folderStack.append(name)
        pendingFolderNameBuffer = ""
        isReadingFolderDirectText = false
    }

    private func finalizeServer() {
        let groupPath = ServerConnectionConfig.normalizeGroupPath(folderStack)
        let displayName = serverName.isEmpty ? (serverHost.isEmpty ? "Unnamed" : serverHost) : serverName

        guard let mapped = ServerBookmarkImporter.mapFileZillaProtocol(serverProtocol) else {
            let label = ServerBookmarkImporter.fileZillaProtocolLabel(serverProtocol)
            skipped.append(
                SkippedBookmarkItem(
                    name: displayName,
                    protocolName: label,
                    groupPath: groupPath,
                    reason: ServerBookmarkImporter.unsupportedProtocolReason(label)
                )
            )
            return
        }

        guard !serverHost.isEmpty else {
            skipped.append(
                SkippedBookmarkItem(
                    name: displayName,
                    protocolName: ServerBookmarkImporter.fileZillaProtocolLabel(serverProtocol),
                    groupPath: groupPath,
                    reason: GotooL10n.text("bookmarkImport.skip.missingHost", defaultValue: "Missing host address")
                )
            )
            return
        }

        var decodedPassword: String?
        if !serverPass.isEmpty {
            if serverPassEncoding == "base64" {
                if let decodedData = Data(base64Encoded: serverPass),
                    let decodedStr = String(data: decodedData, encoding: .utf8),
                    !decodedStr.isEmpty
                {
                    decodedPassword = decodedStr
                }
            } else if serverPassEncoding == "plain" {
                decodedPassword = serverPass
            } else {
                warnings.append(
                    String(
                        format: GotooL10n.text(
                            "bookmarkImport.warning.encryptedPassword",
                            defaultValue: "Encrypted password for %@ could not be imported automatically"
                        ),
                        displayName
                    )
                )
            }
        }

        let parsedPort = Int(serverPort) ?? mapped.kind.defaultPort
        let decodedPath = ServerBookmarkImporter.decodeFileZillaRemoteDir(serverRemoteDir)
        let keyFile = ServerBookmarkImporter.expandTildeIfNeeded(serverKeyfile)

        let config = ServerConnectionConfig(
            name: displayName,
            kind: mapped.kind,
            host: serverHost,
            port: ServerBookmarkImporter.clampPort(parsedPort, defaultPort: mapped.kind.defaultPort),
            username: serverUser,
            basePath: ServerBookmarkImporter.normalizeRemotePath(decodedPath, kind: mapped.kind),
            useTLS: mapped.useTLS,
            allowInsecureTLS: false,
            sshIdentityFile: (mapped.kind == .sftp || mapped.kind == .ssh) ? keyFile : nil,
            proxyJump: nil,
            useTailscaleSSH: false,
            groupPath: groupPath
        )

        candidates.append(
            ImportedServerCandidate(
                config: config,
                password: decodedPassword,
                sourceFormat: .fileZilla,
                sourceLabel: "FileZilla"
            )
        )
    }
}
