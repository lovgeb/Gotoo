import Foundation
import GotooAI
import os

/// 基于 macOS 系统 `/usr/bin/curl` 的应用内 FTP / FTPS 客户端服务（零第三方依赖），
/// 支持目录列表解析、流式下载/上传、断点续传（`-C -`）、无活动看门狗、暂停/恢复与目录管理。
public enum FTPService {

    public static let curlExecutablePath = "/usr/bin/curl"
    public static let defaultQuoteChunkSize = 50
    public static let defaultTransferBatchSize = 16
    public static let defaultListBatchSize = 16
    public static let defaultMaxConcurrency = 3
    public static let maxSafeConcurrency = 4
    public static let batchUploadMarkerPrefix = "GOTOO_FTP_UPLOAD:"
    public static let batchDownloadMarkerPrefix = "GOTOO_FTP_DOWNLOAD:"
    public static let batchListMarkerPrefix = "GOTOO_FTP_LIST:"

    public struct FTPDownloadItem: Sendable, Hashable {
        public let remotePath: String
        public let localURL: URL
        public let byteSize: Int64
        public let resumeExisting: Bool

        public init(remotePath: String, localURL: URL, byteSize: Int64 = 0, resumeExisting: Bool = false) {
            self.remotePath = remotePath
            self.localURL = localURL
            self.byteSize = max(0, byteSize)
            self.resumeExisting = resumeExisting
        }
    }

    public struct FTPUploadItem: Sendable, Hashable {
        public let localURL: URL
        public let remotePath: String
        public let byteSize: Int64
        public let resumeExisting: Bool

        public init(localURL: URL, remotePath: String, byteSize: Int64? = nil, resumeExisting: Bool = false) {
            self.localURL = localURL
            self.remotePath = remotePath
            self.resumeExisting = resumeExisting
            if let byteSize {
                self.byteSize = max(0, byteSize)
            } else {
                let sz = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
                self.byteSize = max(0, sz)
            }
        }
    }

    public struct FTPUploadFailure: Sendable, Equatable {
        public let item: FTPUploadItem
        public let error: FileOpError

        public init(item: FTPUploadItem, error: FileOpError) {
            self.item = item
            self.error = error
        }

        public static func == (lhs: FTPUploadFailure, rhs: FTPUploadFailure) -> Bool {
            lhs.item == rhs.item
                && lhs.error.message == rhs.error.message
                && lhs.error.recoverySuggestion == rhs.error.recoverySuggestion
                && lhs.error.technicalDetail == rhs.error.technicalDetail
                && lhs.error.archiveErrorKind == rhs.error.archiveErrorKind
        }
    }

    public struct FTPBatchUploadResult: Sendable, Equatable {
        public let completedCount: Int
        public let failures: [FTPUploadFailure]
        public let wasCancelled: Bool

        public init(completedCount: Int, failures: [FTPUploadFailure], wasCancelled: Bool) {
            self.completedCount = completedCount
            self.failures = failures
            self.wasCancelled = wasCancelled
        }
    }

    public struct FTPDeleteTarget: Sendable, Equatable {
        public let remotePath: String
        public let isDirectory: Bool
        public let isSymlink: Bool

        public init(remotePath: String, isDirectory: Bool, isSymlink: Bool = false) {
            self.remotePath = remotePath
            self.isDirectory = isDirectory
            self.isSymlink = isSymlink
        }
    }

    public struct FTPBatchDeleteResult: Sendable, Equatable {
        public let succeededCount: Int
        public let failedCount: Int
        public let lastError: FileOpError?

        public init(succeededCount: Int, failedCount: Int, lastError: FileOpError?) {
            self.succeededCount = succeededCount
            self.failedCount = failedCount
            self.lastError = lastError
        }

        public var asOpResult: OpResult {
            if let lastError {
                return .failure(lastError)
            }
            return .success(())
        }

        public static func == (lhs: FTPBatchDeleteResult, rhs: FTPBatchDeleteResult) -> Bool {
            lhs.succeededCount == rhs.succeededCount
                && lhs.failedCount == rhs.failedCount
                && lhs.lastError?.message == rhs.lastError?.message
                && lhs.lastError?.recoverySuggestion == rhs.lastError?.recoverySuggestion
                && lhs.lastError?.technicalDetail == rhs.lastError?.technicalDetail
                && lhs.lastError?.archiveErrorKind == rhs.lastError?.archiveErrorKind
        }
    }

    public struct FTPRenamePair: Sendable, Equatable {
        public let fromPath: String
        public let toPath: String

        public init(fromPath: String, toPath: String) {
            self.fromPath = fromPath
            self.toPath = toPath
        }
    }

    public struct FTPRenameTarget: Sendable, Equatable {
        public let fromPath: String
        public let toPath: String

        public init(fromPath: String, toPath: String) {
            self.fromPath = fromPath
            self.toPath = toPath
        }
    }

    public struct FTPBatchRenameResult: Sendable, Equatable {
        public let completedPairCount: Int
        public let attemptedPairCount: Int
        public let succeededCount: Int
        public let failedCount: Int
        public let error: FileOpError?
        public var lastError: FileOpError? { error }
        public let wasCancelled: Bool

        public init(
            completedPairCount: Int,
            attemptedPairCount: Int,
            error: FileOpError? = nil,
            wasCancelled: Bool = false
        ) {
            self.completedPairCount = completedPairCount
            self.attemptedPairCount = attemptedPairCount
            self.succeededCount = completedPairCount
            self.failedCount = max(0, attemptedPairCount - completedPairCount)
            self.error = error
            self.wasCancelled = wasCancelled
        }

        public init(
            succeededCount: Int,
            failedCount: Int,
            lastError: FileOpError?,
            wasCancelled: Bool = false
        ) {
            self.completedPairCount = succeededCount
            self.attemptedPairCount = succeededCount + failedCount
            self.succeededCount = succeededCount
            self.failedCount = failedCount
            self.error = lastError
            self.wasCancelled = wasCancelled
        }

        public var asOpResult: OpResult {
            if let error {
                return .failure(error)
            }
            if wasCancelled {
                return .failure(FileOpError(message: GotooL10n.text("ftp.error.taskCancelled", defaultValue: "Task cancelled")))
            }
            return .success(())
        }

        public static func == (lhs: FTPBatchRenameResult, rhs: FTPBatchRenameResult) -> Bool {
            lhs.completedPairCount == rhs.completedPairCount
                && lhs.attemptedPairCount == rhs.attemptedPairCount
                && lhs.succeededCount == rhs.succeededCount
                && lhs.failedCount == rhs.failedCount
                && lhs.wasCancelled == rhs.wasCancelled
                && lhs.error?.message == rhs.error?.message
                && lhs.error?.recoverySuggestion == rhs.error?.recoverySuggestion
                && lhs.error?.technicalDetail == rhs.error?.technicalDetail
                && lhs.error?.archiveErrorKind == rhs.error?.archiveErrorKind
        }
    }

    public struct BatchUploadItemStatus: Sendable, Equatable {
        public let index: Int
        public let exitCode: Int
        public let bytesUploaded: Int64
        public let errorMessage: String

        public init(index: Int, exitCode: Int, bytesUploaded: Int64, errorMessage: String) {
            self.index = index
            self.exitCode = exitCode
            self.bytesUploaded = bytesUploaded
            self.errorMessage = errorMessage
        }
    }

    public struct BatchDownloadItemStatus: Sendable, Equatable {
        public let index: Int
        public let exitCode: Int
        public let bytesDownloaded: Int64
        public let errorMessage: String

        public init(index: Int, exitCode: Int, bytesDownloaded: Int64, errorMessage: String) {
            self.index = index
            self.exitCode = exitCode
            self.bytesDownloaded = bytesDownloaded
            self.errorMessage = errorMessage
        }
    }

    public static func chunkItems<T>(_ items: [T], chunkSize: Int) -> [[T]] {
        let size = max(1, chunkSize)
        guard !items.isEmpty else { return [] }
        var chunks: [[T]] = []
        chunks.reserveCapacity((items.count + size - 1) / size)
        var start = 0
        while start < items.count {
            let end = min(items.count, start + size)
            chunks.append(Array(items[start..<end]))
            start = end
        }
        return chunks
    }

    public static func scaledQuoteTimeout(commandCount: Int) -> TimeInterval {
        TimeInterval(min(180, max(30, 20 + max(1, commandCount) * 2)))
    }

    public static func buildBatchDirectoryQuoteCommands(
        remotePaths: [String],
        allowExisting: Bool = true
    ) -> Result<[String], FileOpError> {
        var commands: [String] = []
        var seen = Set<String>()
        for rawPath in remotePaths {
            let normalized: String
            switch validateFTPRemotePath(rawPath) {
            case .success(let valid): normalized = valid
            case .failure(let err): return .failure(err)
            }
            guard normalized != "/" else { continue }
            if seen.insert(normalized).inserted {
                commands.append(allowExisting ? "*MKD \(normalized)" : "MKD \(normalized)")
            }
        }
        return .success(commands)
    }

    public static func buildBatchRenameQuoteCommands(
        pairs: [FTPRenamePair],
        ignoreErrors: Bool = false
    ) -> Result<[String], FileOpError> {
        var commands: [String] = []
        commands.reserveCapacity(pairs.count * 2)
        let prefix = ignoreErrors ? "*" : ""
        for pair in pairs {
            let normFrom: String
            switch validateFTPRemotePath(pair.fromPath) {
            case .success(let valid): normFrom = valid
            case .failure(let err): return .failure(err)
            }
            let normTo: String
            switch validateFTPRemotePath(pair.toPath) {
            case .success(let valid): normTo = valid
            case .failure(let err): return .failure(err)
            }
            commands.append("\(prefix)RNFR \(normFrom)")
            commands.append("\(prefix)RNTO \(normTo)")
        }
        return .success(commands)
    }

    public static func buildBatchRenameQuoteCommands(
        targets: [FTPRenameTarget]
    ) -> Result<[String], FileOpError> {
        var commands: [String] = []
        commands.reserveCapacity(targets.count * 2)
        for target in targets {
            let normFrom: String
            let normTo: String
            switch validateFTPRemotePath(target.fromPath) {
            case .success(let valid): normFrom = valid
            case .failure(let err): return .failure(err)
            }
            switch validateFTPRemotePath(target.toPath) {
            case .success(let valid): normTo = valid
            case .failure(let err): return .failure(err)
            }
            guard normFrom != normTo else { continue }
            commands.append("RNFR \(normFrom)")
            commands.append("RNTO \(normTo)")
        }
        return .success(commands)
    }

    private struct BatchTransferArgumentEntry: Sendable {
        let index: Int
        let remotePath: String
        let localPath: String
        let resumeExisting: Bool
    }

    private struct ParsedBatchTransferMarker: Sendable {
        let index: Int
        let exitCode: Int
        let transferredBytes: Int64
        let errorMessage: String
    }

    private static func buildBatchTransferArguments(
        config: ServerConnectionConfig,
        entries: [BatchTransferArgumentEntry],
        resume: Bool,
        authConfigPath: String?,
        tailscaleRoute: TailscaleDialRoute?,
        bandwidthLimitKBps: Int?,
        createRemoteDirs: Bool,
        transferFlag: String,
        markerPrefix: String,
        sizeVariable: String,
        metadataPolicy: TransferMetadataPolicy? = nil
    ) -> Result<[String], FileOpError> {
        guard !entries.isEmpty else {
            return .success([])
        }
        let effectivePolicy = metadataPolicy ?? config.effectiveTransferMetadataPolicy()
        var args: [String] = []
        for (offset, entry) in entries.enumerated() {
            let normalizedPath: String
            switch validateFTPRemotePath(entry.remotePath) {
            case .success(let valid): normalizedPath = valid
            case .failure(let err): return .failure(err)
            }
            guard let targetURL = buildFTPURL(config: config, remotePath: normalizedPath, ensureTrailingSlash: false) else {
                return .failure(
                    FileOpError(message: GotooL10n.text("ftp.error.invalidServerAddress", defaultValue: "Invalid FTP server address or port"))
                )
            }
            if offset > 0 {
                args.append("--next")
            }
            args.append(contentsOf: commonCurlBaseArguments(config: config, authConfigPath: authConfigPath, tailscaleRoute: tailscaleRoute))
            if createRemoteDirs {
                args.append("--ftp-create-dirs")
            }
            if let limitKBps = bandwidthLimitKBps, limitKBps > 0 {
                args.append(contentsOf: ["--limit-rate", "\(limitKBps)K"])
            }
            let useASCII = shouldUseASCIITransfer(config: config, remotePath: normalizedPath)
            if useASCII {
                args.append("--use-ascii")
            }
            if (resume || entry.resumeExisting) && !useASCII {
                args.append(contentsOf: ["-C", "-"])
            }
            if transferFlag == "-o", effectivePolicy.preserveTimestamps {
                args.append("-R")
            }
            if transferFlag == "-T" {
                switch buildPostUploadMetadataQuoteCommands(
                    localURL: URL(fileURLWithPath: entry.localPath),
                    remotePath: normalizedPath,
                    metadataPolicy: effectivePolicy
                ) {
                case .success(let quoteCommands):
                    for quoteCommand in quoteCommands {
                        args.append(contentsOf: ["-Q", quoteCommand])
                    }
                case .failure(let err):
                    return .failure(err)
                }
            }
            args.append(contentsOf: [
                transferFlag,
                entry.localPath,
                "--write-out",
                "\(markerPrefix)\(entry.index):%{exitcode}:%{\(sizeVariable)}:%{errormsg}\n",
                "--url",
                targetURL.absoluteString,
            ])
        }
        return .success(args)
    }

    private static func parseBatchTransferMarkerLine(_ line: String, prefix: String) -> ParsedBatchTransferMarker? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix) else { return nil }
        let payload = trimmed.dropFirst(prefix.count)
        let parts = payload.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count >= 3,
            let index = Int(parts[0]),
            let exitCode = Int(parts[1])
        else {
            return nil
        }
        let transferredBytes: Int64
        if let direct = Int64(parts[2]) {
            transferredBytes = max(0, direct)
        } else if let asDouble = Double(parts[2]) {
            transferredBytes = max(0, Int64(asDouble))
        } else {
            return nil
        }
        let errMsg = parts.count >= 4 ? String(parts[3]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return ParsedBatchTransferMarker(
            index: index,
            exitCode: exitCode,
            transferredBytes: transferredBytes,
            errorMessage: errMsg
        )
    }

    public static func buildBatchUploadArguments(
        config: ServerConnectionConfig,
        items: [(index: Int, item: FTPUploadItem)],
        resume: Bool = true,
        authConfigPath: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        metadataPolicy: TransferMetadataPolicy? = nil
    ) -> Result<[String], FileOpError> {
        let entries = items.map {
            BatchTransferArgumentEntry(
                index: $0.index,
                remotePath: $0.item.remotePath,
                localPath: $0.item.localURL.path,
                resumeExisting: $0.item.resumeExisting
            )
        }
        return buildBatchTransferArguments(
            config: config,
            entries: entries,
            resume: resume,
            authConfigPath: authConfigPath,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps,
            createRemoteDirs: true,
            transferFlag: "-T",
            markerPrefix: batchUploadMarkerPrefix,
            sizeVariable: "size_upload",
            metadataPolicy: metadataPolicy
        )
    }

    public static func parseBatchUploadMarkerLine(_ line: String) -> BatchUploadItemStatus? {
        guard let parsed = parseBatchTransferMarkerLine(line, prefix: batchUploadMarkerPrefix) else {
            return nil
        }
        return BatchUploadItemStatus(
            index: parsed.index,
            exitCode: parsed.exitCode,
            bytesUploaded: parsed.transferredBytes,
            errorMessage: parsed.errorMessage
        )
    }

    public static func buildBatchDownloadArguments(
        config: ServerConnectionConfig,
        items: [(index: Int, item: FTPDownloadItem)],
        resume: Bool = false,
        authConfigPath: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        metadataPolicy: TransferMetadataPolicy? = nil
    ) -> Result<[String], FileOpError> {
        let entries = items.map {
            BatchTransferArgumentEntry(
                index: $0.index,
                remotePath: $0.item.remotePath,
                localPath: $0.item.localURL.path,
                resumeExisting: $0.item.resumeExisting
            )
        }
        return buildBatchTransferArguments(
            config: config,
            entries: entries,
            resume: resume,
            authConfigPath: authConfigPath,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps,
            createRemoteDirs: false,
            transferFlag: "-o",
            markerPrefix: batchDownloadMarkerPrefix,
            sizeVariable: "size_download",
            metadataPolicy: metadataPolicy
        )
    }

    public static func parseBatchDownloadMarkerLine(_ line: String) -> BatchDownloadItemStatus? {
        guard let parsed = parseBatchTransferMarkerLine(line, prefix: batchDownloadMarkerPrefix) else {
            return nil
        }
        return BatchDownloadItemStatus(
            index: parsed.index,
            exitCode: parsed.exitCode,
            bytesDownloaded: parsed.transferredBytes,
            errorMessage: parsed.errorMessage
        )
    }

    public static func buildBatchListArguments(
        config: ServerConnectionConfig,
        remotePaths: [String],
        authConfigPath: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[String], FileOpError> {
        guard !remotePaths.isEmpty else {
            return .success([])
        }
        var args: [String] = []
        for (index, rawPath) in remotePaths.enumerated() {
            let normalizedPath: String
            switch validateFTPRemotePath(rawPath) {
            case .success(let valid): normalizedPath = valid
            case .failure(let err): return .failure(err)
            }
            guard let targetURL = buildFTPURL(config: config, remotePath: normalizedPath, ensureTrailingSlash: true) else {
                return .failure(
                    FileOpError(message: GotooL10n.text("ftp.error.invalidServerAddress", defaultValue: "Invalid FTP server address or port"))
                )
            }
            if index > 0 {
                args.append("--next")
            }
            args.append(contentsOf: commonCurlBaseArguments(config: config, authConfigPath: authConfigPath, tailscaleRoute: tailscaleRoute))
            args.append(contentsOf: [
                "--silent",
                "--max-time",
                "30",
                "--write-out",
                "\n\(batchListMarkerPrefix)\(index):%{exitcode}:%{errormsg}\n",
                "--url",
                targetURL.absoluteString,
            ])
        }
        return .success(args)
    }

    public static func parseBatchListOutput(
        _ output: String,
        paths: [String],
        config: ServerConnectionConfig
    ) -> [Result<[FileEntry], FileOpError>] {
        let listFailedMsg = GotooL10n.text("ftp.error.listDirectoryFailed", defaultValue: "Failed to read FTP directory")
        var results: [Result<[FileEntry], FileOpError>] = Array(
            repeating: .failure(FileOpError(message: listFailedMsg)),
            count: paths.count
        )
        var currentLines: [String] = []
        let lines = output.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix(batchListMarkerPrefix) {
                let payload = trimmed.dropFirst(batchListMarkerPrefix.count)
                let parts = payload.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                if parts.count >= 2,
                    let idx = Int(parts[0]),
                    let exitCode = Int(parts[1]),
                    idx >= 0,
                    idx < paths.count
                {
                    if exitCode == 0 {
                        let listingText = currentLines.joined(separator: "\n")
                        results[idx] = .success(parseFTPListing(listingText, config: config, parentPath: paths[idx]))
                    } else {
                        let errMsg = parts.count >= 3 ? String(parts[2]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                        results[idx] = .failure(FileOpError(message: friendlyFTPErrorMessage(from: errMsg, fallback: listFailedMsg)))
                    }
                }
                currentLines.removeAll(keepingCapacity: true)
            } else {
                currentLines.append(line)
            }
        }
        return results
    }

    public static func buildBreadthFirstDeleteCommands(
        filePaths: [String],
        directoryPaths: [String]
    ) -> [String] {
        var commands: [String] = []
        var seenFiles = Set<String>()
        for filePath in filePaths where seenFiles.insert(filePath).inserted {
            commands.append("DELE \(filePath)")
        }
        var seenDirs = Set<String>()
        let uniqueDirs = directoryPaths.filter { $0 != "/" && seenDirs.insert($0).inserted }
        let deepestFirst = uniqueDirs.sorted { lhs, rhs in
            let lhsDepth = lhs.split(separator: "/").count
            let rhsDepth = rhs.split(separator: "/").count
            if lhsDepth != rhsDepth {
                return lhsDepth > rhsDepth
            }
            return lhs < rhs
        }
        for dirPath in deepestFirst {
            commands.append("RMD \(dirPath)")
        }
        return commands
    }

    public static func isFTPConnectionLimitError(_ message: String, exitCode: Int = 0) -> Bool {
        let lower = message.lowercased()
        if lower.contains("421")
            || lower.contains("too many connection")
            || lower.contains("too many client")
            || lower.contains("too many user")
            || lower.contains("maximum number of")
            || lower.contains("max connection")
            || lower.contains("max client")
            || lower.contains("connection limit")
        {
            return true
        }
        return exitCode == 10 && lower.contains("421")
    }

    private static func commonCurlBaseArguments(
        config: ServerConnectionConfig,
        authConfigPath: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) -> [String] {
        let connectTimeout = config.effectiveConnectTimeoutSeconds(default: 15)
        var args: [String] = [
            "--fail",
            "--show-error",
            "--connect-timeout",
            "\(connectTimeout)",
        ]
        if let keepAlive = config.effectiveKeepAliveIntervalSeconds {
            args.append(contentsOf: ["--keepalive-time", "\(keepAlive)"])
        }
        switch config.ftpTLSMode {
        case .plain:
            break
        case .explicit:
            args.append("--ssl-reqd")
            if config.allowInsecureTLS {
                args.append("--insecure")
            }
        case .implicit:
            if config.allowInsecureTLS {
                args.append("--insecure")
            }
        }
        switch config.ftpDataMode {
        case .passive:
            break
        case .passiveIPv4:
            args.append("--disable-epsv")
        case .active:
            args.append(contentsOf: ["--ftp-port", "-"])
        }
        if let route = tailscaleRoute,
            let socksHost = route.socksProxyHost,
            let socksPort = route.socksProxyPort
        {
            args.append(contentsOf: ["--socks5-hostname", "\(socksHost):\(socksPort)"])
        } else if let customProxy = config.activeCustomProxy,
            case .success(let validProxy) = customProxy.validated()
        {
            switch validProxy.mode {
            case .none:
                break
            case .http:
                args.append(contentsOf: ["--proxy", "http://\(validProxy.formattedEndpoint)"])
            case .socks5:
                args.append(contentsOf: ["--socks5-hostname", validProxy.formattedEndpoint])
            }
        }
        if let authConfigPath, !authConfigPath.isEmpty {
            args.append(contentsOf: ["-K", authConfigPath])
        }
        return args
    }

    // MARK: - 字符集编解码与 ASCII 模式判断

    private static let percentEncodingHexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    public static func decodeServerData(_ data: Data, encoding: FTPCharacterEncoding) -> String {
        guard !data.isEmpty else { return "" }
        if encoding != .utf8, let decoded = String(data: data, encoding: encoding.stringEncoding) {
            return decoded
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(decoding: data, as: UTF8.self)
    }

    public static func shouldUseASCIITransfer(config: ServerConnectionConfig, remotePath: String) -> Bool {
        switch config.ftpTransferType {
        case .binary:
            return false
        case .ascii:
            return true
        case .auto:
            let ext = URL(fileURLWithPath: remotePath).pathExtension.lowercased()
            guard !ext.isEmpty else { return false }
            return config.ftpASCIIExtensions.contains { $0.lowercased() == ext }
        }
    }

    private static func isAllowedFTPPathSegmentByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39,  // 0-9
            0x41...0x5A,  // A-Z
            0x61...0x7A,  // a-z
            0x2D, 0x2E, 0x5F, 0x7E,  // - . _ ~
            0x21, 0x24, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x3B, 0x3D, 0x3A, 0x40:  // sub-delims : @
            return true
        default:
            return false
        }
    }

    private static func percentEncodePathSegment(_ segment: String, encoding: FTPCharacterEncoding) -> String {
        let rawBytes = segment.data(using: encoding.stringEncoding) ?? Data(segment.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(rawBytes.count)
        for byte in rawBytes {
            if isAllowedFTPPathSegmentByte(byte) {
                out.append(byte)
            } else {
                out.append(0x25)  // '%'
                out.append(percentEncodingHexDigits[Int(byte >> 4)])
                out.append(percentEncodingHexDigits[Int(byte & 0x0F)])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: - URL 与参数构造

    public static func buildFTPURL(
        config: ServerConnectionConfig,
        remotePath: String,
        ensureTrailingSlash: Bool = false
    ) -> URL? {
        let host = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty,
            !host.hasPrefix("-"),
            !host.contains(where: { $0.isNewline || $0.isWhitespace || $0 == "\0" }),
            (1...65535).contains(config.port)
        else {
            return nil
        }

        let validatedPath: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid):
            validatedPath = valid
        case .failure:
            return nil
        }

        let isImplicitFTPS = (config.ftpTLSMode == .implicit)
        let scheme = isImplicitFTPS ? "ftps" : "ftp"
        let hasTrailingSlash = ensureTrailingSlash || (validatedPath.count > 1 && validatedPath.hasSuffix("/"))
        let segments = validatedPath.split(separator: "/", omittingEmptySubsequences: true)
        var encodedPath: String
        if segments.isEmpty {
            encodedPath = "/"
        } else {
            let encodedSegments = segments.map {
                percentEncodePathSegment(String($0), encoding: config.ftpCharacterEncoding)
            }
            encodedPath = "/" + encodedSegments.joined(separator: "/")
            if hasTrailingSlash {
                encodedPath += "/"
            }
        }

        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        let isDefaultPort = (isImplicitFTPS && config.port == 990) || (!isImplicitFTPS && config.port == 21)
        comps.port = isDefaultPort ? nil : config.port
        comps.percentEncodedPath = encodedPath
        return comps.url
    }

    public static func validateFTPRemotePath(_ path: String) -> Result<String, FileOpError> {
        if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return .failure(FileOpError(message: "FTP 路径包含非法控制字符或换行符"))
        }
        if path.split(separator: "/").contains("..") {
            return .failure(FileOpError(message: "FTP 路径不允许 '..' 上级穿越段"))
        }
        var normalized = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.contains("//") {
            normalized = normalized.replacingOccurrences(of: "//", with: "/")
        }
        if normalized.isEmpty {
            normalized = "/"
        }
        if !normalized.hasPrefix("/") {
            normalized = "/\(normalized)"
        }
        return .success(normalized)
    }

    public enum CurlOperation: Sendable, Equatable {
        case list
        case download(localPath: String, resume: Bool)
        case upload(localPath: String, resume: Bool)
        case quote([String])
        case readPrefix(maxBytes: Int)
    }

    public static func buildCurlFTPArguments(
        config: ServerConnectionConfig,
        remotePath: String,
        operation: CurlOperation,
        authConfigPath: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        metadataPolicy: TransferMetadataPolicy? = nil,
        modificationDateOverride: Date? = nil,
        localPOSIXModeOverride: Int? = nil
    ) -> Result<[String], FileOpError> {
        let normalizedPath: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid): normalizedPath = valid
        case .failure(let err): return .failure(err)
        }

        let ensureSlash: Bool
        if case .list = operation {
            ensureSlash = true
        } else {
            ensureSlash = false
        }

        guard let targetURL = buildFTPURL(config: config, remotePath: normalizedPath, ensureTrailingSlash: ensureSlash) else {
            return .failure(FileOpError(message: "无效的 FTP 服务器地址或端口"))
        }

        if tailscaleRoute == nil, let customProxy = config.activeCustomProxy {
            if case .failure(let err) = customProxy.validated() {
                return .failure(err)
            }
        }

        var args = commonCurlBaseArguments(
            config: config,
            authConfigPath: authConfigPath,
            tailscaleRoute: tailscaleRoute
        )
        let effectivePolicy = metadataPolicy ?? config.effectiveTransferMetadataPolicy()

        switch operation {
        case .list:
            args.append(contentsOf: ["--silent", "--max-time", "30"])
            args.append(contentsOf: ["--", targetURL.absoluteString])
        case .download(let localPath, let resume):
            if let limitKBps = bandwidthLimitKBps, limitKBps > 0 {
                args.append(contentsOf: ["--limit-rate", "\(limitKBps)K"])
            }
            let useASCII = shouldUseASCIITransfer(config: config, remotePath: normalizedPath)
            if useASCII {
                args.append("--use-ascii")
            }
            if resume && !useASCII {
                args.append(contentsOf: ["-C", "-"])
            }
            if effectivePolicy.preserveTimestamps {
                args.append("-R")
            }
            args.append(contentsOf: ["-o", localPath, "--", targetURL.absoluteString])
        case .upload(let localPath, let resume):
            args.append("--ftp-create-dirs")
            if let limitKBps = bandwidthLimitKBps, limitKBps > 0 {
                args.append(contentsOf: ["--limit-rate", "\(limitKBps)K"])
            }
            let useASCII = shouldUseASCIITransfer(config: config, remotePath: normalizedPath)
            if useASCII {
                args.append("--use-ascii")
            }
            if resume && !useASCII {
                args.append(contentsOf: ["-C", "-"])
            }
            switch buildPostUploadMetadataQuoteCommands(
                localURL: URL(fileURLWithPath: localPath),
                remotePath: normalizedPath,
                metadataPolicy: effectivePolicy,
                modificationDateOverride: modificationDateOverride,
                localPOSIXModeOverride: localPOSIXModeOverride
            ) {
            case .success(let quoteCommands):
                for quoteCommand in quoteCommands {
                    args.append(contentsOf: ["-Q", quoteCommand])
                }
            case .failure(let err):
                return .failure(err)
            }
            args.append(contentsOf: ["-T", localPath, "--", targetURL.absoluteString])
        case .quote(let commands):
            let maxTime = Int(scaledQuoteTimeout(commandCount: commands.count))
            args.append(contentsOf: ["--silent", "--max-time", "\(maxTime)"])
            for cmd in commands {
                args.append(contentsOf: ["-Q", cmd])
            }
            let baseURL = buildFTPURL(config: config, remotePath: "/", ensureTrailingSlash: true) ?? targetURL
            args.append(contentsOf: ["--", baseURL.absoluteString])
        case .readPrefix(let maxBytes):
            guard maxBytes > 0 else {
                return .failure(FileOpError(message: "FTP prefix byte limit must be positive"))
            }
            args.append(contentsOf: ["--silent", "--range", "0-\(maxBytes - 1)", "--", targetURL.absoluteString])
        }

        return .success(args)
    }

    // MARK: - 列表与进度解析

    /// 解析 FTP `LIST` 输出（同时兼容 Unix 风格与 DOS/IIS 风格）。
    public static func parseFTPListing(
        _ output: String,
        config: ServerConnectionConfig,
        parentPath: String
    ) -> [FileEntry] {
        var entries: [FileEntry] = []
        var base = parentPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.contains("//") {
            base = base.replacingOccurrences(of: "//", with: "/")
        }
        if base == "/" {
            base = ""
        } else {
            if !base.isEmpty && !base.hasPrefix("/") {
                base = "/\(base)"
            }
            if base.hasSuffix("/") {
                base = String(base.dropLast())
            }
        }

        for rawLine in output.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.lowercased().hasPrefix("total ") { continue }

            if let entry = parseUnixListingLine(trimmed, config: config, base: base)
                ?? parseDOSListingLine(trimmed, config: config, base: base)
            {
                entries.append(entry)
            }
        }

        return entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func parseUnixListingLine(
        _ trimmed: String,
        config: ServerConnectionConfig,
        base: String
    ) -> FileEntry? {
        guard trimmed.hasPrefix("d") || trimmed.hasPrefix("-") || trimmed.hasPrefix("l") else {
            return nil
        }
        let parts = trimmed.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 9 else { return nil }
        let rawName = String(parts[8])
        let isSymlink = trimmed.hasPrefix("l")
        let name: String
        let symlinkTarget: String?
        if isSymlink, let arrowRange = rawName.range(of: " -> ") {
            name = String(rawName[..<arrowRange.lowerBound])
            let target = String(rawName[arrowRange.upperBound...])
            symlinkTarget = target.isEmpty ? nil : target
        } else {
            name = rawName
            symlinkTarget = nil
        }
        if name == "." || name == ".." || name.isEmpty { return nil }
        let isDir = trimmed.hasPrefix("d")
        let posixPermissions = FileService.parsePOSIXPermissionString(String(parts[0]))
        let ownerName = String(parts[2])
        let groupName = String(parts[3])
        let sizeVal = Int64(parts[4])
        let modDate = parseUnixDate(month: String(parts[5]), day: String(parts[6]), timeOrYear: String(parts[7]))
        let fullRemote = "\(base)/\(name)"
        guard let url = buildFTPURL(config: config, remotePath: fullRemote, ensureTrailingSlash: isDir) else {
            return nil
        }
        return FileEntry(
            url: url,
            name: name,
            isDirectory: isDir,
            isSymlink: isSymlink,
            fileSize: isDir ? nil : sizeVal,
            modificationDate: modDate,
            isRemote: true,
            posixPermissions: posixPermissions,
            ownerName: ownerName.isEmpty ? nil : ownerName,
            groupName: groupName.isEmpty ? nil : groupName,
            symlinkTarget: symlinkTarget
        )
    }

    private static func parseDOSListingLine(
        _ trimmed: String,
        config: ServerConnectionConfig,
        base: String
    ) -> FileEntry? {
        let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 4 else { return nil }
        let dateToken = String(parts[0])
        guard dateToken.contains("-") || dateToken.contains("/") else { return nil }
        let sizeOrDir = String(parts[2])
        let name = String(parts[3]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != ".." else { return nil }
        let isDir = sizeOrDir.caseInsensitiveCompare("<DIR>") == .orderedSame
        let sizeVal = isDir ? nil : Int64(sizeOrDir)
        if !isDir && sizeVal == nil { return nil }
        let modDate = parseDOSDate(date: dateToken, time: String(parts[1]))
        let fullRemote = "\(base)/\(name)"
        guard let url = buildFTPURL(config: config, remotePath: fullRemote, ensureTrailingSlash: isDir) else {
            return nil
        }
        return FileEntry(
            url: url,
            name: name,
            isDirectory: isDir,
            isSymlink: false,
            fileSize: sizeVal,
            modificationDate: modDate,
            isRemote: true
        )
    }

    private static let unixDateWithTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d HH:mm"
        return f
    }()

    private static let unixDateWithYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy MMM d"
        return f
    }()

    private static let dosDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd-yy hh:mma"
        return f
    }()

    private static func parseUnixDate(month: String, day: String, timeOrYear: String) -> Date? {
        if timeOrYear.contains(":") {
            let year = Calendar.current.component(.year, from: Date())
            return unixDateWithTimeFormatter.date(from: "\(year) \(month) \(day) \(timeOrYear)")
        }
        return unixDateWithYearFormatter.date(from: "\(timeOrYear) \(month) \(day)")
    }

    private static func parseDOSDate(date: String, time: String) -> Date? {
        dosDateFormatter.date(from: "\(date) \(time)")
    }

    /// 解析 `/usr/bin/curl` 进度表格行：
    /// ` 42  100M   42 42.0M    0     0  10.5M      0  0:00:09  0:00:04  0:00:05 10.5M`
    public static func parseCurlProgress(
        from chunk: String,
        isUpload: Bool,
        knownTotalBytes: Int64 = 0
    ) -> SFTPProgressParser.Sample? {
        let cleaned = SFTPProgressParser.stripANSIEscapes(chunk)
        let segments = cleaned.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        var latest: SFTPProgressParser.Sample?
        for raw in segments {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard tokens.count >= 6,
                let totalPct = Int(tokens[0]),
                (0...100).contains(totalPct)
            else { continue }

            let totalToken = String(tokens[1])
            let transferredToken = isUpload ? String(tokens[5]) : String(tokens[3])
            guard let transferred = SFTPProgressParser.parseHumanByteSize(transferredToken) else { continue }
            let parsedTotal = SFTPProgressParser.parseHumanByteSize(totalToken) ?? 0
            let effectiveTotal = max(knownTotalBytes, parsedTotal, transferred)
            let fraction: Double
            if effectiveTotal > 0 {
                fraction = min(1.0, max(0.0, Double(transferred) / Double(effectiveTotal)))
            } else {
                fraction = min(1.0, max(0.0, Double(totalPct) / 100.0))
            }
            latest = SFTPProgressParser.Sample(
                fraction: fraction,
                transferredBytes: transferred,
                estimatedTotalBytes: effectiveTotal
            )
        }
        return latest
    }

    // MARK: - 远程操作实现

    public static func listFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> Result<[FileEntry], FileOpError> {
        let normalizedPath: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid): normalizedPath = valid
        case .failure(let err): return .failure(err)
        }

        let res = runCurlCommand(
            config: config,
            remotePath: normalizedPath,
            operation: .list,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 30
        )
        return res.map { output in
            parseFTPListing(output, config: config, parentPath: normalizedPath)
        }
    }

    /// Streams up to `maxBytes` of an FTP/FTPS file directly into memory using `curl --range`
    /// and byte-capped stdout reading without creating temporary payload files or invoking `FileQuarantine`.
    public static func readFTPPrefix(
        config: ServerConnectionConfig,
        remotePath: String,
        maxBytes: Int,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 15,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Data, FileOpError> {
        await readFTPPrefixUsingExecutable(
            config: config,
            remotePath: remotePath,
            maxBytes: maxBytes,
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: timeoutSeconds,
            executableURL: URL(fileURLWithPath: curlExecutablePath),
            isCancelled: isCancelled
        )
    }

    internal static func readFTPPrefixUsingExecutable(
        config: ServerConnectionConfig,
        remotePath: String,
        maxBytes: Int,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        timeoutSeconds: TimeInterval = 15,
        executableURL: URL,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Result<Data, FileOpError> {
        guard maxBytes > 0 else {
            return .success(Data())
        }
        let cancelMessage = GotooL10n.text("ftp.error.taskCancelled", defaultValue: "Task cancelled")
        guard !isCancelled(), !Task.isCancelled else {
            return .failure(FileOpError(message: cancelMessage))
        }

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        let args: [String]
        switch buildCurlFTPArguments(
            config: config,
            remotePath: remotePath,
            operation: .readPrefix(maxBytes: maxBytes),
            authConfigPath: authFile?.configPath,
            tailscaleRoute: tailscaleRoute
        ) {
        case .success(let built): args = built
        case .failure(let err): return .failure(err)
        }

        let result = await AsyncProcessRunner.runCancellable(
            executableURL: executableURL,
            arguments: args,
            captureStdout: true,
            captureStderr: true,
            useNullStdin: true,
            maxStdoutBytes: maxBytes,
            timeoutSeconds: max(0.05, timeoutSeconds),
            terminationGraceSeconds: 0.5,
            isCancelled: isCancelled
        )

        if let launchError = result.launchError {
            return .failure(mapRawCurlLaunchError(launchError))
        }
        if result.cancelled || isCancelled() || Task.isCancelled {
            return .failure(FileOpError(message: cancelMessage))
        }
        if result.truncatedStdout {
            let bounded = result.stdout.count > maxBytes ? Data(result.stdout.prefix(maxBytes)) : result.stdout
            return .success(bounded)
        }
        if result.timedOut {
            return .failure(FileOpError(message: "FTP prefix read timed out"))
        }
        if result.terminationStatus != 0 {
            let errText = decodeServerData(result.stderr, encoding: config.ftpCharacterEncoding)
            return .failure(FileOpError(message: friendlyFTPErrorMessage(from: errText, fallback: "FTP prefix read failed")))
        }
        let bounded = result.stdout.count > maxBytes ? Data(result.stdout.prefix(maxBytes)) : result.stdout
        return .success(bounded)
    }

    public static func calculateFTPDirectorySize(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxDepth: Int = 32,
        maxConcurrency: Int = NetworkService.defaultRemoteDirectorySizeConcurrency(for: .ftp)
    ) async -> Result<NetworkService.RemoteDirectorySizeResult, FileOpError> {
        let normalizedPath: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid): normalizedPath = valid
        case .failure(let err): return .failure(err)
        }

        return await NetworkService.calculateDirectorySizeByTraversal(
            rootPath: normalizedPath,
            maxDepth: maxDepth,
            maxConcurrency: maxConcurrency,
            listDirectory: { path in
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    listFTP(
                        config: config,
                        remotePath: path,
                        password: password,
                        tailscaleRoute: tailscaleRoute
                    )
                }
            }
        )
    }

    public static func downloadFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        to localURL: URL,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        resumeExisting: Bool = false,
        bandwidthLimitKBps: Int? = nil,
        inactivityTimeout: TimeInterval = 60,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        do {
            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failure(FileOpError.from(error, action: "创建下载目标目录"))
        }

        let res = runCurlTransferResumable(
            config: config,
            remotePath: remotePath,
            localURL: localURL,
            isUpload: false,
            resumeExisting: resumeExisting,
            bandwidthLimitKBps: bandwidthLimitKBps,
            password: password,
            tailscaleRoute: tailscaleRoute,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )

        if case .success = res {
            let sourceURL = buildFTPURL(config: config, remotePath: remotePath)
            if case .failure(let quarantineError) = FileQuarantine.apply(to: localURL, sourceURL: sourceURL) {
                return .failure(quarantineError)
            }
            let finalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
            onProgress?(1.0, finalSize, finalSize)
        }
        return res
    }

    internal struct BatchDownloadChunkOutcome: Sendable {
        let wasCancelled: Bool
        let wasPaused: Bool
        let completedIndices: [Int]
        let firstError: FileOpError?
        let connectionLimitItems: [(index: Int, item: FTPDownloadItem)]
        let connectionLimitError: FileOpError?

        init(
            wasCancelled: Bool = false,
            wasPaused: Bool = false,
            completedIndices: [Int] = [],
            firstError: FileOpError? = nil,
            connectionLimitItems: [(index: Int, item: FTPDownloadItem)] = [],
            connectionLimitError: FileOpError? = nil
        ) {
            self.wasCancelled = wasCancelled
            self.wasPaused = wasPaused
            self.completedIndices = completedIndices
            self.firstError = firstError
            self.connectionLimitItems = connectionLimitItems
            self.connectionLimitError = connectionLimitError
        }
    }

    public static func downloadFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        to destinationDir: URL,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        inactivityTimeout: TimeInterval = 60,
        skipRules: [TransferSkipRule]? = nil,
        onItemSkipped: (@Sendable () -> Void)? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        isPaused: @escaping @Sendable () -> Bool = { false },
        waitIfPaused: @escaping @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) async -> OpResult {
        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        let authPath = authFile?.configPath
        let cancelMsg = GotooL10n.text("ftp.error.directoryDownloadCancelled", defaultValue: "FTP folder download cancelled")
        let pausedProcessIDs = LockedObjectIdentifierSet()
        let registry = ActiveTransferRegistry<ObjectIdentifier, Process>(
            retainOnPause: false,
            onCancel: { process in
                if process.isRunning {
                    process.terminate()
                }
            },
            onPause: { process in
                pausedProcessIDs.insert(ObjectIdentifier(process))
                if process.isRunning {
                    process.terminate()
                }
            }
        )

        return await downloadFTPDirectoryBatched(
            config: config,
            remotePath: remotePath,
            to: destinationDir,
            maxConcurrency: defaultMaxConcurrency,
            listBatchSize: defaultListBatchSize,
            transferBatchSize: defaultTransferBatchSize,
            skipRules: skipRules,
            onItemSkipped: onItemSkipped,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: {
                let shouldContinue = waitIfPaused()
                if shouldContinue && !isPaused() {
                    registry.resumeAll()
                }
                return shouldContinue
            },
            onProgress: onProgress,
            listBatches: { chunks, concurrency in
                await runParallelBatchLists(
                    config: config,
                    chunks: chunks,
                    authConfigPath: authPath,
                    tailscaleRoute: tailscaleRoute,
                    maxConcurrency: concurrency,
                    isCancelled: isCancelled,
                    cancellationMessage: cancelMsg
                )
            },
            downloadChunk: { items, resume, aggregator in
                let effectiveLimitKBps = TaskQueue.currentDownloadBandwidthLimitKBps
                return runCurlBatchDownloadChunk(
                    config: config,
                    items: items,
                    resume: resume,
                    authConfigPath: authPath,
                    tailscaleRoute: tailscaleRoute,
                    bandwidthLimitKBps: effectiveLimitKBps > 0 ? effectiveLimitKBps : nil,
                    inactivityTimeout: inactivityTimeout,
                    isCancelled: isCancelled,
                    isPaused: isPaused,
                    registry: registry,
                    pausedProcessIDs: pausedProcessIDs,
                    aggregator: aggregator,
                    onProcessCreated: onProcessCreated
                )
            }
        )
    }

    internal static func downloadFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        to destinationDir: URL,
        skipRules: [TransferSkipRule]? = nil,
        onItemSkipped: (@Sendable () -> Void)? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        listDirectory: @escaping @Sendable (String) -> Result<[FileEntry], FileOpError>,
        downloadFile: @escaping @Sendable (String, URL) -> OpResult
    ) async -> OpResult {
        await downloadFTPDirectoryBatched(
            config: config,
            remotePath: remotePath,
            to: destinationDir,
            maxConcurrency: 1,
            listBatchSize: 1,
            transferBatchSize: 1,
            skipRules: skipRules,
            onItemSkipped: onItemSkipped,
            isCancelled: isCancelled,
            isPaused: { false },
            waitIfPaused: { true },
            onProgress: nil,
            listBatches: { chunks, _ in
                chunks.map { chunk in
                    chunk.map { dirPath in
                        listDirectory(dirPath)
                    }
                }
            },
            downloadChunk: { items, _, _ in
                var completed: [Int] = []
                for entry in items {
                    if isCancelled() {
                        return BatchDownloadChunkOutcome(wasCancelled: true, completedIndices: completed)
                    }
                    let res = downloadFile(entry.item.remotePath, entry.item.localURL)
                    if case .failure(let err) = res {
                        return BatchDownloadChunkOutcome(completedIndices: completed, firstError: err)
                    }
                    completed.append(entry.index)
                }
                return BatchDownloadChunkOutcome(completedIndices: completed)
            }
        )
    }

    internal static func downloadFTPDirectoryBatched(
        config: ServerConnectionConfig,
        remotePath: String,
        to destinationDir: URL,
        maxConcurrency: Int = defaultMaxConcurrency,
        listBatchSize: Int = defaultListBatchSize,
        transferBatchSize: Int = defaultTransferBatchSize,
        skipRules: [TransferSkipRule]? = nil,
        onItemSkipped: (@Sendable () -> Void)? = nil,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        isPaused: @escaping @Sendable () -> Bool = { false },
        waitIfPaused: @escaping @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        listBatches: @escaping @Sendable ([[String]], Int) async -> [[Result<[FileEntry], FileOpError>]],
        downloadChunk: @escaping @Sendable ([(index: Int, item: FTPDownloadItem)], Bool, BatchTransferProgressAggregator) -> BatchDownloadChunkOutcome
    ) async -> OpResult {
        let cancelMsg = GotooL10n.text("ftp.error.directoryDownloadCancelled", defaultValue: "FTP folder download cancelled")
        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules(for: config)
        let normalizedRoot: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid):
            normalizedRoot = valid.hasSuffix("/") && valid != "/" ? String(valid.dropLast()) : valid
        case .failure(let err):
            return .failure(err)
        }

        do {
            try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        } catch {
            return .failure(
                UserFacingErrorMapper.fileOpError(
                    from: error,
                    action: GotooL10n.text("transfer.action.createDownloadDir", defaultValue: "Create download folder")
                )
            )
        }

        let serverCap = config.effectiveMaxConcurrentTransfers ?? maxSafeConcurrency
        let cappedConcurrency = max(1, min(maxSafeConcurrency, min(maxConcurrency, serverCap)))
        let effectiveListBatchSize = max(1, listBatchSize)
        let effectiveTransferBatchSize = max(1, transferBatchSize)

        var visitedDirectories: Set<String> = [normalizedRoot]
        var frontier: [(remoteDir: String, relativeSegments: [String])] = [(normalizedRoot, [])]
        var discoveredFiles: [FTPDownloadItem] = []
        var listConcurrency = cappedConcurrency

        while !frontier.isEmpty {
            if Task.isCancelled || isCancelled() {
                return .failure(FileOpError(message: cancelMsg))
            }
            if !(await BlockingIOExecutor.run { waitIfPaused() }) || Task.isCancelled || isCancelled() {
                return .failure(FileOpError(message: cancelMsg))
            }

            let levelNodes = frontier
            let chunks = chunkItems(levelNodes.map(\.remoteDir), chunkSize: effectiveListBatchSize)
            var flatResults = await listBatches(chunks, min(listConcurrency, chunks.count)).flatMap { $0 }

            if listConcurrency > 1 {
                var retryOffsets: [Int] = []
                for (offset, res) in flatResults.enumerated() where offset < levelNodes.count {
                    if case .failure(let err) = res, isFTPConnectionLimitError(err.message) {
                        retryOffsets.append(offset)
                    }
                }
                if !retryOffsets.isEmpty {
                    listConcurrency = 1
                    if Task.isCancelled || isCancelled() {
                        return .failure(FileOpError(message: cancelMsg))
                    }
                    if !(await BlockingIOExecutor.run { waitIfPaused() }) || Task.isCancelled || isCancelled() {
                        return .failure(FileOpError(message: cancelMsg))
                    }
                    let retryPaths = retryOffsets.map { levelNodes[$0].remoteDir }
                    let retryChunks = chunkItems(retryPaths, chunkSize: effectiveListBatchSize)
                    let retryFlat = await listBatches(retryChunks, 1).flatMap { $0 }
                    for (retryIdx, originalOffset) in retryOffsets.enumerated() where retryIdx < retryFlat.count {
                        flatResults[originalOffset] = retryFlat[retryIdx]
                    }
                }
            }

            var nextFrontier: [(remoteDir: String, relativeSegments: [String])] = []
            for (nodeIdx, current) in levelNodes.enumerated() {
                if isCancelled() {
                    return .failure(FileOpError(message: cancelMsg))
                }
                guard nodeIdx < flatResults.count else {
                    return .failure(
                        FileOpError(message: GotooL10n.text("ftp.error.listDirectoryFailed", defaultValue: "Failed to read FTP directory"))
                    )
                }
                let items: [FileEntry]
                switch flatResults[nodeIdx] {
                case .success(let listed):
                    items = listed
                case .failure(let err):
                    return .failure(err)
                }

                for item in items {
                    if isCancelled() {
                        return .failure(FileOpError(message: cancelMsg))
                    }

                    let nextSegments = current.relativeSegments + [item.name]
                    if !effectiveSkipRules.isEmpty {
                        let candidate = TransferSkipCandidate(entry: item, relativePath: nextSegments.joined(separator: "/"))
                        if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                            onItemSkipped?()
                            continue
                        }
                    }
                    guard
                        let localTarget = CloudDriveService.sanitizedRelativeURL(
                            under: destinationDir,
                            relativeSegments: nextSegments
                        )
                    else {
                        continue
                    }

                    let rawChildPath: String
                    if !item.url.path.isEmpty {
                        rawChildPath = item.url.path
                    } else {
                        rawChildPath = current.remoteDir == "/" ? "/\(item.name)" : "\(current.remoteDir)/\(item.name)"
                    }
                    guard case .success(let childRemotePath) = validateFTPRemotePath(rawChildPath) else {
                        continue
                    }

                    if item.isDirectory {
                        if item.isSymlink {
                            continue
                        }
                        do {
                            try FileManager.default.createDirectory(at: localTarget, withIntermediateDirectories: true)
                        } catch {
                            return .failure(
                                UserFacingErrorMapper.fileOpError(
                                    from: error,
                                    action: GotooL10n.text("transfer.action.createLocalDir", defaultValue: "Create local folder")
                                )
                            )
                        }
                        let normalizedChildDir =
                            childRemotePath.hasSuffix("/") && childRemotePath != "/"
                            ? String(childRemotePath.dropLast())
                            : childRemotePath
                        if visitedDirectories.insert(normalizedChildDir).inserted {
                            nextFrontier.append((normalizedChildDir, nextSegments))
                        }
                    } else {
                        discoveredFiles.append(
                            FTPDownloadItem(
                                remotePath: childRemotePath,
                                localURL: localTarget,
                                byteSize: item.fileSize ?? 0
                            )
                        )
                    }
                }
            }
            frontier = nextFrontier
        }

        if Task.isCancelled || isCancelled() {
            return .failure(FileOpError(message: cancelMsg))
        }

        guard !discoveredFiles.isEmpty else {
            onProgress?(1.0, 0, 0)
            return .success(())
        }

        let allItemsSnapshot = discoveredFiles
        let initialDownloadConcurrency = listConcurrency
        return await BlockingIOExecutor.run {
            let indexedItems = allItemsSnapshot.enumerated().map { (index: $0.offset, item: $0.element) }
            let initialChunks = chunkItems(indexedItems, chunkSize: effectiveTransferBatchSize)
            let aggregator = BatchTransferProgressAggregator(itemSizes: allItemsSnapshot.map(\.byteSize), onProgress: onProgress)
            let completedIndices = LockedIntSet()
            let firstFailure = LockedFileOpError()
            let retryQueue = LockedDownloadRetryQueue()
            let concurrencyBox = LockedIntValue(min(initialDownloadConcurrency, initialChunks.count))

            let connLimitFallback = GotooL10n.text(
                "ftp.error.connectionLimitRejected",
                defaultValue: "FTP server rejected concurrent connections"
            )

            @Sendable func runWorkerChunk(_ chunk: [(index: Int, item: FTPDownloadItem)], allowFallback: Bool) {
                var remaining = chunk.filter { !completedIndices.contains($0.index) }
                var forceResumeAfterPause = false
                while !remaining.isEmpty {
                    if isCancelled() || firstFailure.value != nil {
                        return
                    }
                    if !waitIfPaused() || isCancelled() {
                        return
                    }
                    remaining = remaining.filter { !completedIndices.contains($0.index) }
                    if remaining.isEmpty {
                        return
                    }

                    let batchToRun = remaining
                    let outcome = downloadChunk(batchToRun, forceResumeAfterPause, aggregator)

                    for completedIdx in outcome.completedIndices {
                        guard completedIdx >= 0 && completedIdx < allItemsSnapshot.count else { continue }
                        if completedIndices.contains(completedIdx) { continue }
                        let completedItem = allItemsSnapshot[completedIdx]
                        let sourceURL = buildFTPURL(config: config, remotePath: completedItem.remotePath)
                        if case .failure(let quarantineError) = FileQuarantine.ensureQuarantined(
                            at: completedItem.localURL,
                            sourceURL: sourceURL
                        ) {
                            firstFailure.setIfNil(quarantineError)
                            return
                        }
                        completedIndices.insert(completedIdx)
                        aggregator.markCompleted(index: completedIdx)
                    }

                    if outcome.wasCancelled || isCancelled() {
                        return
                    }
                    if outcome.wasPaused || isPaused() {
                        forceResumeAfterPause = true
                        remaining = batchToRun.filter { !completedIndices.contains($0.index) }
                        continue
                    }
                    if allowFallback && !outcome.connectionLimitItems.isEmpty && concurrencyBox.value > 1 {
                        concurrencyBox.set(1)
                        retryQueue.append(contentsOf: outcome.connectionLimitItems)
                    } else if !outcome.connectionLimitItems.isEmpty {
                        firstFailure.setIfNil(outcome.connectionLimitError ?? FileOpError(message: connLimitFallback))
                    }
                    if let err = outcome.firstError {
                        firstFailure.setIfNil(err)
                    }
                    return
                }
            }

            if concurrencyBox.value <= 1 || initialChunks.count <= 1 {
                for chunk in initialChunks {
                    if isCancelled() || firstFailure.value != nil { break }
                    runWorkerChunk(chunk, allowFallback: false)
                }
            } else {
                let group = DispatchGroup()
                let queue = DispatchQueue(label: "com.gotoo.ftp.batch-download", qos: .userInitiated, attributes: .concurrent)
                let gate = LockedWorkerGate()
                var nextChunkIndex = 0

                while nextChunkIndex < initialChunks.count {
                    if isCancelled() || firstFailure.value != nil { break }
                    if !waitIfPaused() || isCancelled() { break }
                    let acquired = gate.acquireSlot(
                        maxConcurrency: { concurrencyBox.value },
                        shouldStop: { isCancelled() || firstFailure.value != nil },
                        isPaused: isPaused
                    )
                    if !acquired {
                        if isCancelled() || firstFailure.value != nil { break }
                        continue
                    }
                    let chunk = initialChunks[nextChunkIndex]
                    nextChunkIndex += 1
                    group.enter()
                    queue.async {
                        defer {
                            gate.releaseSlot()
                            group.leave()
                        }
                        runWorkerChunk(chunk, allowFallback: true)
                    }
                }
                group.wait()
            }

            let retryItems = retryQueue.drain().filter { !completedIndices.contains($0.index) }
            if !retryItems.isEmpty && !isCancelled() && firstFailure.value == nil {
                for retryChunk in chunkItems(retryItems, chunkSize: effectiveTransferBatchSize) {
                    if isCancelled() || firstFailure.value != nil { break }
                    runWorkerChunk(retryChunk, allowFallback: false)
                }
            }

            if isCancelled() {
                return .failure(FileOpError(message: cancelMsg))
            }
            if let err = firstFailure.value {
                return .failure(err)
            }
            aggregator.finishAll()
            return .success(())
        }
    }

    public static func uploadFTP(
        localURL: URL,
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        resumeExisting: Bool = false,
        bandwidthLimitKBps: Int? = nil,
        inactivityTimeout: TimeInterval = 60,
        isCancelled: @Sendable () -> Bool = { false },
        isPaused: @Sendable () -> Bool = { false },
        waitIfPaused: @Sendable () -> Bool = { true },
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> OpResult {
        guard FileManager.default.fileExists(atPath: localURL.path) else {
            return .failure(FileOpError(message: "本地文件不存在：\(localURL.lastPathComponent)"))
        }
        let totalSize = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        let res = runCurlTransferResumable(
            config: config,
            remotePath: remotePath,
            localURL: localURL,
            isUpload: true,
            resumeExisting: resumeExisting,
            bandwidthLimitKBps: bandwidthLimitKBps,
            password: password,
            tailscaleRoute: tailscaleRoute,
            inactivityTimeout: inactivityTimeout,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        )
        if case .success = res {
            onProgress?(1.0, totalSize, totalSize)
        }
        return res
    }

    public static func createFTPDirectory(
        config: ServerConnectionConfig,
        remotePath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = false
    ) -> OpResult {
        guard case .success(let normalized) = validateFTPRemotePath(remotePath) else {
            return .failure(FileOpError(message: "FTP 路径包含非法字符"))
        }
        let cmd = allowExisting ? "*MKD \(normalized)" : "MKD \(normalized)"
        return runCurlCommand(
            config: config,
            remotePath: "/",
            operation: .quote([cmd]),
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 25
        ).map { _ in () }
    }

    public static func renameFTP(
        config: ServerConnectionConfig,
        fromPath: String,
        toPath: String,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil
    ) -> OpResult {
        guard case .success(let normFrom) = validateFTPRemotePath(fromPath),
            case .success(let normTo) = validateFTPRemotePath(toPath)
        else {
            return .failure(FileOpError(message: "FTP 路径包含非法字符"))
        }
        return runCurlCommand(
            config: config,
            remotePath: "/",
            operation: .quote(["RNFR \(normFrom)", "RNTO \(normTo)"]),
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 25
        ).map { _ in () }
    }

    public static func renameFTPBatch(
        config: ServerConnectionConfig,
        targets: [FTPRenameTarget],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        chunkSize: Int = defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false },
        onProcessCreated: (@Sendable (Process) -> Void)? = nil,
        onChunkCompleted: (@Sendable (Int) -> Void)? = nil
    ) -> FTPBatchRenameResult {
        guard !targets.isEmpty else {
            return FTPBatchRenameResult(succeededCount: 0, failedCount: 0, lastError: nil, wasCancelled: false)
        }
        if isCancelled() {
            return FTPBatchRenameResult(
                succeededCount: 0,
                failedCount: 0,
                lastError: FileOpError(message: GotooL10n.text("ftp.error.taskCancelled", defaultValue: "Task cancelled")),
                wasCancelled: true
            )
        }

        var normalizedPairs: [FTPRenameTarget] = []
        var succeededCount = 0
        var failedCount = 0
        var lastError: FileOpError?

        for target in targets {
            let normFrom: String
            switch validateFTPRemotePath(target.fromPath) {
            case .success(let value):
                normFrom = value
            case .failure(let error):
                failedCount += 1
                lastError = error
                continue
            }
            let normTo: String
            switch validateFTPRemotePath(target.toPath) {
            case .success(let value):
                normTo = value
            case .failure(let error):
                failedCount += 1
                lastError = error
                continue
            }
            if normFrom == normTo {
                succeededCount += 1
                onChunkCompleted?(1)
                continue
            }
            normalizedPairs.append(FTPRenameTarget(fromPath: normFrom, toPath: normTo))
        }

        guard !normalizedPairs.isEmpty else {
            return FTPBatchRenameResult(
                succeededCount: succeededCount,
                failedCount: failedCount,
                lastError: lastError,
                wasCancelled: false
            )
        }

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        // Keep each RNFR/RNTO pair together within the same curl quote invocation.
        let pairChunkSize = max(1, max(2, chunkSize) / 2)
        for pairChunk in chunkItems(normalizedPairs, chunkSize: pairChunkSize) {
            if isCancelled() {
                return FTPBatchRenameResult(
                    succeededCount: succeededCount,
                    failedCount: failedCount,
                    lastError: FileOpError(message: GotooL10n.text("ftp.error.taskCancelled", defaultValue: "Task cancelled")),
                    wasCancelled: true
                )
            }
            var commands: [String] = []
            commands.reserveCapacity(pairChunk.count * 2)
            for pair in pairChunk {
                commands.append("RNFR \(pair.fromPath)")
                commands.append("RNTO \(pair.toPath)")
            }
            let timeout = scaledQuoteTimeout(commandCount: commands.count)
            let res = runCurlCommand(
                config: config,
                remotePath: "/",
                operation: .quote(commands),
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: timeout,
                existingAuthConfigPath: authFile?.configPath,
                onProcessCreated: onProcessCreated
            )
            switch res {
            case .success:
                succeededCount += pairChunk.count
                onChunkCompleted?(pairChunk.count)
            case .failure(let err):
                if isCancelled() {
                    return FTPBatchRenameResult(
                        succeededCount: succeededCount,
                        failedCount: failedCount,
                        lastError: FileOpError(message: GotooL10n.text("ftp.error.taskCancelled", defaultValue: "Task cancelled")),
                        wasCancelled: true
                    )
                }
                failedCount += pairChunk.count
                lastError = err
                return FTPBatchRenameResult(
                    succeededCount: succeededCount,
                    failedCount: failedCount,
                    lastError: lastError,
                    wasCancelled: false
                )
            }
        }

        return FTPBatchRenameResult(
            succeededCount: succeededCount,
            failedCount: failedCount,
            lastError: lastError,
            wasCancelled: false
        )
    }

    public static func buildMFMTQuoteCommand(remotePath: String, modificationDate: Date) -> Result<String, FileOpError> {
        let normalized: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid): normalized = valid
        case .failure(let err): return .failure(err)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: modificationDate)
        let timestamp = String(
            format: "%04d%02d%02d%02d%02d%02d",
            comps.year ?? 1970,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
        return .success("MFMT \(timestamp) \(normalized)")
    }

    public static func buildPostUploadMetadataQuoteCommands(
        localURL: URL,
        remotePath: String,
        metadataPolicy: TransferMetadataPolicy,
        modificationDateOverride: Date? = nil,
        localPOSIXModeOverride: Int? = nil
    ) -> Result<[String], FileOpError> {
        var commands: [String] = []

        if metadataPolicy.preserveTimestamps {
            let mtime =
                modificationDateOverride
                ?? (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.modificationDate] as? Date)
            if let mtime {
                switch buildMFMTQuoteCommand(remotePath: remotePath, modificationDate: mtime) {
                case .success(let mfmtCommand):
                    commands.append("-*\(mfmtCommand)")
                case .failure(let err):
                    return .failure(err)
                }
            }
        }

        let targetMode: Int?
        if let customFileMode = metadataPolicy.parsedUploadFileMode {
            targetMode = customFileMode
        } else if metadataPolicy.preservePermissions {
            let rawMode = localPOSIXModeOverride ?? FileService.readPOSIXPermissions(for: localURL)
            targetMode = rawMode.map { $0 & 0o7777 }
        } else {
            targetMode = nil
        }

        if let targetMode {
            switch buildChmodQuoteCommand(remotePath: remotePath, mode: targetMode) {
            case .success(let chmodCommand):
                commands.append("-*\(chmodCommand)")
            case .failure(let err):
                return .failure(err)
            }
        }

        return .success(commands)
    }

    internal static func shouldLogOptionalMetadataWarning(in stderrText: String) -> Bool {
        let lower = stderrText.lowercased()
        guard !lower.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let mentionsMetadataCommand = lower.contains("mfmt") || lower.contains("chmod") || lower.contains("quote")
        let mentionsServerRejection =
            lower.contains("500")
            || lower.contains("502")
            || lower.contains("504")
            || lower.contains("550")
            || lower.contains("not understood")
            || lower.contains("not implemented")
            || lower.contains("not supported")
            || lower.contains("unknown command")
            || lower.contains("permission denied")
        return mentionsMetadataCommand && mentionsServerRejection
    }

    internal static func recordOptionalMetadataWarningIfNeeded(
        config: ServerConnectionConfig,
        remotePath: String,
        stderrText: String
    ) {
        guard shouldLogOptionalMetadataWarning(in: stderrText) else { return }
        let hostLabel = config.port == 21 ? config.host : "\(config.host):\(config.port)"
        let warning = String(
            format: GotooL10n.text(
                "ftp.transcript.optionalMetadataIgnored",
                defaultValue: "Server ignored optional metadata command (MFMT / SITE CHMOD) after uploading %@; transfer succeeded."
            ),
            remotePath
        )
        ProtocolTranscriptStore.shared.record(
            protocolKind: .ftp,
            direction: .response,
            host: hostLabel,
            message: warning
        )
    }

    public static func buildChmodQuoteCommand(remotePath: String, mode: Int) -> Result<String, FileOpError> {
        guard (0...0o7777).contains(mode) else {
            return .failure(
                FileOpError(message: GotooL10n.text("remotePerm.error.invalidOctalMode", defaultValue: "Invalid POSIX permission mode"))
            )
        }
        let normalized: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid): normalized = valid
        case .failure(let err): return .failure(err)
        }
        let octal = mode <= 0o777 ? String(format: "%03o", mode) : String(format: "%04o", mode)
        return .success("SITE CHMOD \(octal) \(normalized)")
    }

    public static func friendlyFTPChmodErrorMessage(from rawError: String, fallback: String) -> String {
        let lower = rawError.lowercased()
        if lower.contains("500")
            || lower.contains("502")
            || lower.contains("504")
            || lower.contains("not understood")
            || lower.contains("not implemented")
            || lower.contains("not supported")
            || lower.contains("quote command")
        {
            return GotooL10n.text(
                "ftp.error.siteChmodUnsupported",
                defaultValue: "This FTP server rejected SITE CHMOD. Changing permissions may not be supported by the server."
            )
        }
        if lower.contains("550") || lower.contains("permission denied") || lower.contains("operation not permitted") {
            return GotooL10n.text(
                "ftp.error.siteChmodDenied",
                defaultValue: "Permission denied: the FTP server rejected changing permissions for this item."
            )
        }
        return friendlyFTPErrorMessage(from: rawError, fallback: fallback)
    }

    public static func buildFTPRecursiveChmodCommands(
        filePaths: [String],
        directoryPaths: [String],
        mode: Int,
        scope: RemoteRecursiveScope = .all,
        addDirectoryExecuteBit: Bool = false
    ) -> Result<[String], FileOpError> {
        let dirMode = NetworkService.effectiveDirectoryMode(from: mode, addDirectoryExecuteBit: addDirectoryExecuteBit)
        if case .failure(let err) = NetworkService.validatedPOSIXMode(mode) {
            return .failure(err)
        }
        if case .failure(let err) = NetworkService.validatedPOSIXMode(dirMode) {
            return .failure(err)
        }

        var commands: [String] = []
        if scope == .all || scope == .directoriesOnly {
            for dirPath in directoryPaths {
                switch buildChmodQuoteCommand(remotePath: dirPath, mode: dirMode) {
                case .success(let cmd):
                    commands.append(cmd)
                case .failure(let err):
                    return .failure(err)
                }
            }
        }
        if scope == .all || scope == .filesOnly {
            for filePath in filePaths {
                switch buildChmodQuoteCommand(remotePath: filePath, mode: mode) {
                case .success(let cmd):
                    commands.append(cmd)
                case .failure(let err):
                    return .failure(err)
                }
            }
        }
        return .success(commands)
    }

    public static func buildFTPRecursiveChmodCommands(
        rootPath: String,
        mode: Int,
        scope: RemoteRecursiveScope = .all,
        addDirectoryExecuteBit: Bool = false,
        childrenProvider: (String) -> Result<[FileEntry], FileOpError>,
        isCancelled: () -> Bool = { false }
    ) -> Result<[String], FileOpError> {
        let normalized: String
        switch validateFTPRemotePath(rootPath) {
        case .success(let valid):
            normalized = valid
        case .failure(let err):
            return .failure(err)
        }
        guard normalized != "/" else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "ftp.error.refuseRecursiveRootChmod",
                        defaultValue: "Refusing to recursively change permissions on remote root '/'"
                    )
                )
            )
        }

        let cancelledMsg = GotooL10n.text("ftp.error.chmodCancelled", defaultValue: "FTP permission update was cancelled")
        var discoveredFiles: [String] = []
        var discoveredDirs: [String] = [normalized]
        var visitedDirs = Set<String>([normalized])
        var frontier: [String] = [normalized]

        while !frontier.isEmpty {
            if isCancelled() {
                return .failure(FileOpError(message: cancelledMsg))
            }
            var nextFrontier: [String] = []
            for dirPath in frontier {
                if isCancelled() {
                    return .failure(FileOpError(message: cancelledMsg))
                }
                let children: [FileEntry]
                switch childrenProvider(dirPath) {
                case .success(let list):
                    children = list
                case .failure(let err):
                    return .failure(err)
                }
                for child in children {
                    if isCancelled() {
                        return .failure(FileOpError(message: cancelledMsg))
                    }
                    if child.name == "." || child.name == ".." || child.name.isEmpty {
                        continue
                    }
                    if child.isSymlink {
                        continue
                    }
                    let childPath = dirPath == "/" ? "/\(child.name)" : "\(dirPath)/\(child.name)"
                    guard case .success(let validChild) = validateFTPRemotePath(childPath) else {
                        let invalidMsg = String(
                            format: GotooL10n.text("ftp.error.invalidChildPath", defaultValue: "Invalid FTP child path: %@"),
                            child.name
                        )
                        return .failure(FileOpError(message: invalidMsg))
                    }
                    if child.isDirectory {
                        if visitedDirs.insert(validChild).inserted {
                            discoveredDirs.append(validChild)
                            nextFrontier.append(validChild)
                        }
                    } else {
                        discoveredFiles.append(validChild)
                    }
                }
            }
            frontier = nextFrontier
        }

        return buildFTPRecursiveChmodCommands(
            filePaths: discoveredFiles,
            directoryPaths: discoveredDirs,
            mode: mode,
            scope: scope,
            addDirectoryExecuteBit: addDirectoryExecuteBit
        )
    }

    internal static func executeFTPChmodQuoteChunks(
        commands: [String],
        chunkSize: Int = defaultQuoteChunkSize,
        isCancelled: () -> Bool = { false },
        runChunk: ([String], TimeInterval) -> OpResult
    ) -> OpResult {
        guard !commands.isEmpty else {
            return .success(())
        }
        let cancelledMsg = GotooL10n.text("ftp.error.chmodCancelled", defaultValue: "FTP permission update was cancelled")
        let fallback = GotooL10n.text("ftp.error.siteChmodFailed", defaultValue: "Failed to update FTP permissions")
        for chunk in chunkItems(commands, chunkSize: max(1, chunkSize)) {
            if isCancelled() {
                return .failure(FileOpError(message: cancelledMsg))
            }
            let timeout = scaledQuoteTimeout(commandCount: chunk.count)
            if case .failure(let err) = runChunk(chunk, timeout) {
                return .failure(FileOpError(message: friendlyFTPChmodErrorMessage(from: err.message, fallback: fallback)))
            }
        }
        return .success(())
    }

    public static func chmodFTPRecursive(
        config: ServerConnectionConfig,
        remotePath: String,
        mode: Int,
        scope: RemoteRecursiveScope = .all,
        addDirectoryExecuteBit: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        chunkSize: Int = defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        let normalized: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid):
            normalized = valid
        case .failure(let err):
            return .failure(err)
        }
        guard normalized != "/" else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text(
                        "ftp.error.refuseRecursiveRootChmod",
                        defaultValue: "Refusing to recursively change permissions on remote root '/'"
                    )
                )
            )
        }
        if case .failure(let err) = NetworkService.validatedPOSIXMode(mode) {
            return .failure(err)
        }

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        var discoveredFiles: [String] = []
        var discoveredDirs: [String] = [normalized]
        var visitedDirs = Set<String>([normalized])
        var frontier: [String] = [normalized]

        let chmodCancelledMsg = GotooL10n.text("ftp.error.chmodCancelled", defaultValue: "FTP permission update was cancelled")
        while !frontier.isEmpty {
            if isCancelled() {
                return .failure(FileOpError(message: chmodCancelledMsg))
            }
            let chunks = chunkItems(frontier, chunkSize: max(1, defaultListBatchSize))
            var nextFrontier: [String] = []
            for chunk in chunks {
                if isCancelled() {
                    return .failure(FileOpError(message: chmodCancelledMsg))
                }
                let perPathResults = runSingleBatchListChunk(
                    config: config,
                    paths: chunk,
                    authConfigPath: authFile?.configPath,
                    tailscaleRoute: tailscaleRoute
                )
                for (pathOffset, dirPath) in chunk.enumerated() {
                    let res = perPathResults[pathOffset]
                    switch res {
                    case .failure(let err):
                        return .failure(err)
                    case .success(let children):
                        for child in children {
                            if isCancelled() {
                                return .failure(FileOpError(message: chmodCancelledMsg))
                            }
                            if child.name == "." || child.name == ".." || child.name.isEmpty {
                                continue
                            }
                            if child.isSymlink {
                                continue
                            }
                            let childPath = dirPath == "/" ? "/\(child.name)" : "\(dirPath)/\(child.name)"
                            guard case .success(let validChild) = validateFTPRemotePath(childPath) else {
                                let invalidMsg = String(
                                    format: GotooL10n.text("ftp.error.invalidChildPath", defaultValue: "Invalid FTP child path: %@"),
                                    child.name
                                )
                                return .failure(FileOpError(message: invalidMsg))
                            }
                            if child.isDirectory {
                                if visitedDirs.insert(validChild).inserted {
                                    discoveredDirs.append(validChild)
                                    nextFrontier.append(validChild)
                                }
                            } else {
                                discoveredFiles.append(validChild)
                            }
                        }
                    }
                }
            }
            frontier = nextFrontier
        }

        let commands: [String]
        switch buildFTPRecursiveChmodCommands(
            filePaths: discoveredFiles,
            directoryPaths: discoveredDirs,
            mode: mode,
            scope: scope,
            addDirectoryExecuteBit: addDirectoryExecuteBit
        ) {
        case .success(let built):
            commands = built
        case .failure(let err):
            return .failure(err)
        }

        return executeFTPChmodQuoteChunks(
            commands: commands,
            chunkSize: chunkSize,
            isCancelled: isCancelled
        ) { chunk, timeout in
            runCurlCommand(
                config: config,
                remotePath: "/",
                operation: .quote(chunk),
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: timeout,
                existingAuthConfigPath: authFile?.configPath
            ).map { _ in () }
        }
    }

    public static func chmodFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        mode: Int,
        recursive: Bool = false,
        scope: RemoteRecursiveScope = .all,
        addDirectoryExecuteBit: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        if recursive {
            return chmodFTPRecursive(
                config: config,
                remotePath: remotePath,
                mode: mode,
                scope: scope,
                addDirectoryExecuteBit: addDirectoryExecuteBit,
                password: password,
                tailscaleRoute: tailscaleRoute,
                isCancelled: isCancelled
            )
        }
        let cmd: String
        switch buildChmodQuoteCommand(remotePath: remotePath, mode: mode) {
        case .success(let built): cmd = built
        case .failure(let err): return .failure(err)
        }
        let res = runCurlCommand(
            config: config,
            remotePath: "/",
            operation: .quote([cmd]),
            password: password,
            tailscaleRoute: tailscaleRoute,
            timeoutSeconds: 25
        )
        switch res {
        case .success:
            return .success(())
        case .failure(let err):
            let fallback = GotooL10n.text("ftp.error.siteChmodFailed", defaultValue: "Failed to update FTP permissions")
            return .failure(FileOpError(message: friendlyFTPChmodErrorMessage(from: err.message, fallback: fallback)))
        }
    }

    public static func createFTPDirectoriesBatch(
        config: ServerConnectionConfig,
        remotePaths: [String],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        allowExisting: Bool = true,
        chunkSize: Int = defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        let commands: [String]
        switch buildBatchDirectoryQuoteCommands(remotePaths: remotePaths, allowExisting: allowExisting) {
        case .success(let built): commands = built
        case .failure(let err): return .failure(err)
        }
        guard !commands.isEmpty else { return .success(()) }

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        for chunk in chunkItems(commands, chunkSize: chunkSize) {
            if isCancelled() {
                return .failure(FileOpError(message: GotooL10n.text("ftp.error.taskCancelled", defaultValue: "Task cancelled")))
            }
            let timeout = scaledQuoteTimeout(commandCount: chunk.count)
            let res = runCurlCommand(
                config: config,
                remotePath: "/",
                operation: .quote(chunk),
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: timeout,
                existingAuthConfigPath: authFile?.configPath
            )
            if case .failure(let err) = res {
                return .failure(err)
            }
        }
        return .success(())
    }

    public static func renameFTPBatch(
        config: ServerConnectionConfig,
        pairs: [FTPRenamePair],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        ignoreErrors: Bool = false,
        chunkSize: Int = defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false },
        onChunkCompleted: (@Sendable (Int) -> Void)? = nil
    ) -> FTPBatchRenameResult {
        renameFTPBatchWithExecutor(
            config: config,
            pairs: pairs,
            password: password,
            tailscaleRoute: tailscaleRoute,
            ignoreErrors: ignoreErrors,
            chunkSize: chunkSize,
            isCancelled: isCancelled,
            onChunkCompleted: onChunkCompleted,
            quoteChunkExecutor: nil
        )
    }

    internal static func renameFTPBatchWithExecutor(
        config: ServerConnectionConfig,
        pairs: [FTPRenamePair],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        ignoreErrors: Bool = false,
        chunkSize: Int = defaultQuoteChunkSize,
        isCancelled: @Sendable () -> Bool = { false },
        onChunkCompleted: (@Sendable (Int) -> Void)? = nil,
        quoteChunkExecutor: (@Sendable ([String], String?, TimeInterval) -> Result<String, FileOpError>)?
    ) -> FTPBatchRenameResult {
        guard !pairs.isEmpty else {
            return FTPBatchRenameResult(completedPairCount: 0, attemptedPairCount: 0)
        }

        // Pre-validate all paths before creating an auth config file or spawning curl.
        var validatedPairs: [FTPRenamePair] = []
        validatedPairs.reserveCapacity(pairs.count)
        for pair in pairs {
            let normFrom: String
            switch validateFTPRemotePath(pair.fromPath) {
            case .success(let valid): normFrom = valid
            case .failure(let err):
                return FTPBatchRenameResult(completedPairCount: 0, attemptedPairCount: 0, error: err)
            }
            let normTo: String
            switch validateFTPRemotePath(pair.toPath) {
            case .success(let valid): normTo = valid
            case .failure(let err):
                return FTPBatchRenameResult(completedPairCount: 0, attemptedPairCount: 0, error: err)
            }
            validatedPairs.append(FTPRenamePair(fromPath: normFrom, toPath: normTo))
        }

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        let effectiveMaxCommands = max(2, min(defaultQuoteChunkSize, chunkSize))
        let pairChunkSize = max(1, effectiveMaxCommands / 2)
        let prefix = ignoreErrors ? "*" : ""
        var completedPairs = 0
        var attemptedPairs = 0
        var lastError: FileOpError?

        for pairChunk in chunkItems(validatedPairs, chunkSize: pairChunkSize) {
            if isCancelled() {
                return FTPBatchRenameResult(
                    completedPairCount: completedPairs,
                    attemptedPairCount: attemptedPairs,
                    error: FileOpError(message: GotooL10n.text("ftp.error.taskCancelled", defaultValue: "Task cancelled")),
                    wasCancelled: true
                )
            }

            var commands: [String] = []
            commands.reserveCapacity(pairChunk.count * 2)
            for pair in pairChunk {
                commands.append("\(prefix)RNFR \(pair.fromPath)")
                commands.append("\(prefix)RNTO \(pair.toPath)")
            }

            let timeout = scaledQuoteTimeout(commandCount: commands.count)
            attemptedPairs += pairChunk.count
            let res: Result<String, FileOpError>
            if let quoteChunkExecutor {
                res = quoteChunkExecutor(commands, authFile?.configPath, timeout)
            } else {
                res = runCurlCommand(
                    config: config,
                    remotePath: "/",
                    operation: .quote(commands),
                    password: password,
                    tailscaleRoute: tailscaleRoute,
                    timeoutSeconds: timeout,
                    existingAuthConfigPath: authFile?.configPath
                )
            }

            if case .failure(let err) = res {
                if !ignoreErrors {
                    return FTPBatchRenameResult(
                        completedPairCount: completedPairs,
                        attemptedPairCount: attemptedPairs,
                        error: err,
                        wasCancelled: false
                    )
                }
                lastError = err
            } else {
                completedPairs += pairChunk.count
                onChunkCompleted?(completedPairs)
            }
        }

        return FTPBatchRenameResult(
            completedPairCount: completedPairs,
            attemptedPairCount: attemptedPairs,
            error: lastError,
            wasCancelled: false
        )
    }

    public static func uploadFTPBatch(
        items: [FTPUploadItem],
        config: ServerConnectionConfig,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        bandwidthLimitKBps: Int? = nil,
        maxConcurrency: Int = defaultMaxConcurrency,
        chunkSize: Int = defaultTransferBatchSize,
        inactivityTimeout: TimeInterval = 60,
        taskItem: TaskQueue.TaskItem? = nil,
        skipRules: [TransferSkipRule]? = nil,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) async -> FTPBatchUploadResult {
        guard !items.isEmpty else {
            return FTPBatchUploadResult(completedCount: 0, failures: [], wasCancelled: false)
        }
        if Task.isCancelled || taskItem?.isCancelled == true {
            return FTPBatchUploadResult(completedCount: 0, failures: [], wasCancelled: true)
        }

        let effectiveSkipRules = skipRules ?? TransferSkipRuleEngine.resolveActiveRules(for: config)
        let filteredItems: [FTPUploadItem]
        if effectiveSkipRules.isEmpty {
            filteredItems = items
        } else {
            var kept: [FTPUploadItem] = []
            kept.reserveCapacity(items.count)
            var skipped = 0
            for item in items {
                let candidate = TransferSkipCandidate(localURL: item.localURL, relativePath: item.remotePath)
                if TransferSkipRuleEngine.shouldSkip(candidate, rules: effectiveSkipRules) {
                    skipped += 1
                    continue
                }
                kept.append(item)
            }
            if skipped > 0 {
                taskItem?.incrementSkippedCount(by: skipped)
            }
            filteredItems = kept
        }
        guard !filteredItems.isEmpty else {
            onProgress?(1.0, 0, 0)
            return FTPBatchUploadResult(completedCount: 0, failures: [], wasCancelled: false)
        }
        let items = filteredItems

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        let authPath = authFile?.configPath
        let serverCap = config.effectiveMaxConcurrentTransfers ?? maxSafeConcurrency
        let cappedConcurrency = max(1, min(maxSafeConcurrency, min(maxConcurrency, serverCap)))
        let indexedItems = items.enumerated().map { (index: $0.offset, item: $0.element) }
        let initialChunks = chunkItems(indexedItems, chunkSize: max(1, chunkSize))
        let aggregator = BatchTransferProgressAggregator(itemSizes: items.map(\.byteSize), onProgress: onProgress)
        let registry = ActiveTransferRegistry<ObjectIdentifier, Process>(
            retainOnPause: false,
            onCancel: { process in
                if process.isRunning {
                    process.terminate()
                }
            },
            onPause: { process in
                if process.isRunning {
                    process.terminate()
                }
            }
        )
        if let taskItem {
            registry.bind(to: taskItem)
        }

        let completedIndices = LockedIntSet()
        let failuresBox = LockedFailureArray()
        let retryQueue = LockedUploadRetryQueue()
        let concurrencyBox = LockedIntValue(min(cappedConcurrency, initialChunks.count))

        let waitWhilePaused: @Sendable () async -> Bool = {
            guard let taskItem else { return !Task.isCancelled }
            while taskItem.isPaused && !taskItem.isCancelled && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            return !taskItem.isCancelled && !Task.isCancelled
        }

        @Sendable func runWorkerChunk(_ chunk: [(index: Int, item: FTPUploadItem)], allowFallback: Bool) async {
            var remaining = chunk.filter { !completedIndices.contains($0.index) }
            var forceResumeAfterPause = false
            while !remaining.isEmpty {
                if Task.isCancelled || taskItem?.isCancelled == true {
                    return
                }
                guard await waitWhilePaused() else {
                    return
                }
                remaining = remaining.filter { !completedIndices.contains($0.index) }
                if remaining.isEmpty {
                    return
                }
                let batchToRun = remaining
                let shouldForceResume = forceResumeAfterPause
                let effectiveLimitKBps = bandwidthLimitKBps ?? TaskQueue.currentUploadBandwidthLimitKBps
                let outcome = await BlockingIOExecutor.run {
                    runCurlBatchUploadChunk(
                        config: config,
                        items: batchToRun,
                        resume: shouldForceResume,
                        authConfigPath: authPath,
                        tailscaleRoute: tailscaleRoute,
                        bandwidthLimitKBps: effectiveLimitKBps > 0 ? effectiveLimitKBps : nil,
                        inactivityTimeout: inactivityTimeout,
                        isCancelled: { taskItem?.isCancelled == true },
                        isPaused: { taskItem?.isPaused == true },
                        registry: registry,
                        aggregator: aggregator,
                        completedIndices: completedIndices
                    )
                }
                if outcome.wasCancelled || Task.isCancelled || taskItem?.isCancelled == true {
                    return
                }
                if outcome.wasPaused || taskItem?.isPaused == true {
                    forceResumeAfterPause = true
                    remaining = batchToRun.filter { !completedIndices.contains($0.index) }
                    continue
                }
                if allowFallback && !outcome.connectionLimitItems.isEmpty && concurrencyBox.value > 1 {
                    concurrencyBox.set(1)
                    retryQueue.append(contentsOf: outcome.connectionLimitItems)
                } else {
                    for retryEntry in outcome.connectionLimitItems {
                        failuresBox.append(
                            FTPUploadFailure(
                                item: retryEntry.item,
                                error: outcome.connectionLimitError
                                    ?? FileOpError(
                                        message: GotooL10n.text(
                                            "ftp.error.connectionLimitRejected",
                                            defaultValue: "FTP server rejected concurrent connections"
                                        )
                                    )
                            )
                        )
                    }
                }
                for failure in outcome.failures {
                    failuresBox.append(failure)
                }
                return
            }
        }

        var nextChunkIndex = 0
        await withTaskGroup(of: Void.self) { group in
            var activeWorkers = 0
            while nextChunkIndex < initialChunks.count && activeWorkers < concurrencyBox.value {
                if Task.isCancelled || taskItem?.isCancelled == true { break }
                guard await waitWhilePaused() else { break }
                let chunk = initialChunks[nextChunkIndex]
                nextChunkIndex += 1
                activeWorkers += 1
                group.addTask {
                    await runWorkerChunk(chunk, allowFallback: true)
                }
            }
            while await group.next() != nil {
                activeWorkers = max(0, activeWorkers - 1)
                while nextChunkIndex < initialChunks.count && activeWorkers < concurrencyBox.value {
                    if Task.isCancelled || taskItem?.isCancelled == true { break }
                    guard await waitWhilePaused() else { break }
                    let chunk = initialChunks[nextChunkIndex]
                    nextChunkIndex += 1
                    activeWorkers += 1
                    group.addTask {
                        await runWorkerChunk(chunk, allowFallback: true)
                    }
                }
            }
        }

        let retryItems = retryQueue.drain().filter { !completedIndices.contains($0.index) }
        if !retryItems.isEmpty && !Task.isCancelled && taskItem?.isCancelled != true {
            for retryChunk in chunkItems(retryItems, chunkSize: max(1, chunkSize)) {
                if Task.isCancelled || taskItem?.isCancelled == true { break }
                await runWorkerChunk(retryChunk, allowFallback: false)
            }
        }

        let cancelled = Task.isCancelled || taskItem?.isCancelled == true
        let failures = failuresBox.snapshot()
        let completedCount = completedIndices.count
        if !cancelled && failures.isEmpty {
            aggregator.finishAll()
        }
        return FTPBatchUploadResult(
            completedCount: completedCount,
            failures: failures,
            wasCancelled: cancelled
        )
    }

    public static func deleteFTP(
        config: ServerConnectionConfig,
        remotePath: String,
        isDirectory: Bool,
        isSymlink: Bool = false,
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> OpResult {
        let normalized: String
        switch validateFTPRemotePath(remotePath) {
        case .success(let valid):
            normalized = valid
        case .failure(let err):
            return .failure(err)
        }
        guard normalized != "/" else {
            return .failure(
                FileOpError(
                    message: GotooL10n.text("ftp.error.deleteRootRejected", defaultValue: "Refusing to delete FTP root directory")
                )
            )
        }

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        var discoveredFiles: [String] = []
        var discoveredDirs: [String] = []
        var visitedDirs = Set<String>()
        var frontier: [String] = []

        if !isDirectory || isSymlink {
            discoveredFiles.append(normalized)
        } else {
            visitedDirs.insert(normalized)
            discoveredDirs.append(normalized)
            frontier.append(normalized)
        }

        let deleteCancelledMsg = GotooL10n.text("ftp.error.deleteCancelled", defaultValue: "FTP delete cancelled")
        while !frontier.isEmpty {
            if isCancelled() {
                return .failure(FileOpError(message: deleteCancelledMsg))
            }
            let chunks = chunkItems(frontier, chunkSize: max(1, defaultListBatchSize))
            var nextFrontier: [String] = []
            for chunk in chunks {
                if isCancelled() {
                    return .failure(FileOpError(message: deleteCancelledMsg))
                }
                let perPathResults = runSingleBatchListChunk(
                    config: config,
                    paths: chunk,
                    authConfigPath: authFile?.configPath,
                    tailscaleRoute: tailscaleRoute
                )
                for (pathOffset, dirPath) in chunk.enumerated() {
                    let res = perPathResults[pathOffset]
                    switch res {
                    case .failure(let err):
                        return .failure(err)
                    case .success(let children):
                        for child in children {
                            if isCancelled() {
                                return .failure(FileOpError(message: deleteCancelledMsg))
                            }
                            let childPath = dirPath == "/" ? "/\(child.name)" : "\(dirPath)/\(child.name)"
                            guard case .success(let validChild) = validateFTPRemotePath(childPath) else {
                                let invalidMsg = String(
                                    format: GotooL10n.text("ftp.error.invalidChildPath", defaultValue: "Invalid FTP child path: %@"),
                                    child.name
                                )
                                return .failure(FileOpError(message: invalidMsg))
                            }
                            if child.isDirectory && !child.isSymlink {
                                if visitedDirs.insert(validChild).inserted {
                                    discoveredDirs.append(validChild)
                                    nextFrontier.append(validChild)
                                }
                            } else {
                                discoveredFiles.append(validChild)
                            }
                        }
                    }
                }
            }
            frontier = nextFrontier
        }

        let commands = buildBreadthFirstDeleteCommands(filePaths: discoveredFiles, directoryPaths: discoveredDirs)
        guard !commands.isEmpty else {
            return .success(())
        }

        for chunk in chunkItems(commands, chunkSize: max(1, defaultQuoteChunkSize)) {
            if isCancelled() {
                return .failure(FileOpError(message: deleteCancelledMsg))
            }
            let timeout = scaledQuoteTimeout(commandCount: chunk.count)
            let res = runCurlCommand(
                config: config,
                remotePath: "/",
                operation: .quote(chunk),
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: timeout,
                existingAuthConfigPath: authFile?.configPath
            )
            if case .failure(let err) = res {
                return .failure(err)
            }
        }

        return .success(())
    }

    public static func deleteFTPBatch(
        config: ServerConnectionConfig,
        targets: [FTPDeleteTarget],
        password: String? = nil,
        tailscaleRoute: TailscaleDialRoute? = nil,
        maxConcurrency: Int = defaultMaxConcurrency,
        listBatchSize: Int = defaultListBatchSize,
        quoteChunkSize: Int = defaultQuoteChunkSize,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> FTPBatchDeleteResult {
        guard !targets.isEmpty else {
            return FTPBatchDeleteResult(succeededCount: 0, failedCount: 0, lastError: nil)
        }

        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        var directFileDeletes: [String] = []
        var initialDirFrontier: [String] = []
        var visitedDirs = Set<String>()
        var validTargetCount = 0
        var failedCount = 0
        var lastError: FileOpError?

        for target in targets {
            let normalized: String
            switch validateFTPRemotePath(target.remotePath) {
            case .success(let valid):
                normalized = valid
            case .failure(let err):
                failedCount += 1
                lastError = err
                continue
            }
            guard normalized != "/" else {
                failedCount += 1
                lastError = FileOpError(
                    message: GotooL10n.text("ftp.error.deleteRootRejected", defaultValue: "Refusing to delete FTP root directory")
                )
                continue
            }
            validTargetCount += 1
            if !target.isDirectory || target.isSymlink {
                directFileDeletes.append(normalized)
            } else if visitedDirs.insert(normalized).inserted {
                initialDirFrontier.append(normalized)
            }
        }

        var discoveredFiles = directFileDeletes
        var discoveredDirs = initialDirFrontier
        var frontier = initialDirFrontier
        let cappedConcurrency = max(1, min(maxSafeConcurrency, maxConcurrency))

        let deleteCancelledMsg = GotooL10n.text("ftp.error.deleteCancelled", defaultValue: "FTP delete cancelled")
        while !frontier.isEmpty {
            if Task.isCancelled || isCancelled() {
                return FTPBatchDeleteResult(
                    succeededCount: 0,
                    failedCount: targets.count,
                    lastError: FileOpError(message: deleteCancelledMsg)
                )
            }
            let chunks = chunkItems(frontier, chunkSize: max(1, listBatchSize))
            let chunkResults = await runParallelBatchLists(
                config: config,
                chunks: chunks,
                authConfigPath: authFile?.configPath,
                tailscaleRoute: tailscaleRoute,
                maxConcurrency: cappedConcurrency,
                isCancelled: isCancelled,
                cancellationMessage: deleteCancelledMsg
            )
            var nextFrontier: [String] = []
            for (chunkIndex, chunk) in chunks.enumerated() {
                let perPathResults = chunkResults[chunkIndex]
                for (pathOffset, dirPath) in chunk.enumerated() {
                    let res = perPathResults[pathOffset]
                    switch res {
                    case .failure(let err):
                        return FTPBatchDeleteResult(
                            succeededCount: 0,
                            failedCount: targets.count,
                            lastError: err
                        )
                    case .success(let children):
                        for child in children {
                            if Task.isCancelled || isCancelled() {
                                return FTPBatchDeleteResult(
                                    succeededCount: 0,
                                    failedCount: targets.count,
                                    lastError: FileOpError(message: deleteCancelledMsg)
                                )
                            }
                            let childPath = dirPath == "/" ? "/\(child.name)" : "\(dirPath)/\(child.name)"
                            guard case .success(let validChild) = validateFTPRemotePath(childPath) else {
                                let invalidMsg = String(
                                    format: GotooL10n.text("ftp.error.invalidChildPath", defaultValue: "Invalid FTP child path: %@"),
                                    child.name
                                )
                                return FTPBatchDeleteResult(
                                    succeededCount: 0,
                                    failedCount: targets.count,
                                    lastError: FileOpError(message: invalidMsg)
                                )
                            }
                            if child.isDirectory && !child.isSymlink {
                                if visitedDirs.insert(validChild).inserted {
                                    discoveredDirs.append(validChild)
                                    nextFrontier.append(validChild)
                                }
                            } else {
                                discoveredFiles.append(validChild)
                            }
                        }
                    }
                }
            }
            frontier = nextFrontier
        }

        let commands = buildBreadthFirstDeleteCommands(filePaths: discoveredFiles, directoryPaths: discoveredDirs)
        guard !commands.isEmpty else {
            return FTPBatchDeleteResult(succeededCount: validTargetCount, failedCount: failedCount, lastError: lastError)
        }

        for chunk in chunkItems(commands, chunkSize: max(1, quoteChunkSize)) {
            if Task.isCancelled || isCancelled() {
                return FTPBatchDeleteResult(
                    succeededCount: 0,
                    failedCount: targets.count,
                    lastError: FileOpError(message: deleteCancelledMsg)
                )
            }
            let timeout = scaledQuoteTimeout(commandCount: chunk.count)
            let res = await runCurlCommandAsync(
                config: config,
                remotePath: "/",
                operation: .quote(chunk),
                password: password,
                tailscaleRoute: tailscaleRoute,
                timeoutSeconds: timeout,
                existingAuthConfigPath: authFile?.configPath,
                cancellationMessage: deleteCancelledMsg
            )
            if case .failure(let err) = res {
                return FTPBatchDeleteResult(
                    succeededCount: 0,
                    failedCount: targets.count,
                    lastError: err
                )
            }
        }

        return FTPBatchDeleteResult(
            succeededCount: validTargetCount,
            failedCount: failedCount,
            lastError: lastError
        )
    }

    // MARK: - 内部执行器

    internal static func formatCurlAuthConfigContent(
        username: String,
        password: String?,
        proxyUsername: String? = nil,
        proxyPassword: String? = nil
    ) -> String? {
        var lines: [String] = []
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanUser.isEmpty {
            let escapedUser = escapeCurlConfigValue(cleanUser)
            let escapedPass = escapeCurlConfigValue(password ?? "")
            lines.append("user = \"\(escapedUser):\(escapedPass)\"")
        }
        if let rawProxyUser = proxyUsername?.trimmingCharacters(in: .whitespacesAndNewlines),
            !rawProxyUser.isEmpty
        {
            let escapedProxyUser = escapeCurlConfigValue(rawProxyUser)
            let escapedProxyPass = escapeCurlConfigValue(proxyPassword ?? "")
            lines.append("proxy-user = \"\(escapedProxyUser):\(escapedProxyPass)\"")
        }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func writeAuthConfigFile(
        config: ServerConnectionConfig,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        proxyPasswordOverride: String? = nil
    ) -> (dirURL: URL, configPath: String)? {
        let proxyUser: String?
        let proxyPass: String?
        if tailscaleRoute == nil,
            let customProxy = config.activeCustomProxy,
            case .success(let validProxy) = customProxy.validated(),
            let user = validProxy.username, !user.isEmpty
        {
            proxyUser = user
            proxyPass = proxyPasswordOverride ?? KeychainHelper.loadProxyPassword(for: config.id)
        } else {
            proxyUser = nil
            proxyPass = nil
        }
        guard
            let content = formatCurlAuthConfigContent(
                username: config.username,
                password: password,
                proxyUsername: proxyUser,
                proxyPassword: proxyPass
            )
        else {
            return nil
        }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ftp-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let fileURL = dir.appendingPathComponent("auth.cfg")
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return (dir, fileURL.path)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
    }

    private static func escapeCurlConfigValue(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private struct PreparedCurlCommand: Sendable {
        let authDirURL: URL?
        let arguments: [String]
        let hostLabel: String
        let opSummary: String

        func cleanupAuthDirectory() {
            if let authDirURL {
                try? FileManager.default.removeItem(at: authDirURL)
            }
        }
    }

    private static func prepareCurlCommand(
        config: ServerConnectionConfig,
        remotePath: String,
        operation: CurlOperation,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        existingAuthConfigPath: String?
    ) -> Result<PreparedCurlCommand, FileOpError> {
        let authFile =
            existingAuthConfigPath == nil
            ? writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
            : nil
        let effectiveAuthPath = existingAuthConfigPath ?? authFile?.configPath

        let args: [String]
        switch buildCurlFTPArguments(
            config: config,
            remotePath: remotePath,
            operation: operation,
            authConfigPath: effectiveAuthPath,
            tailscaleRoute: tailscaleRoute
        ) {
        case .success(let built):
            args = built
        case .failure(let err):
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
            return .failure(err)
        }

        let hostLabel = config.port == 21 ? config.host : "\(config.host):\(config.port)"
        let opSummary = "\(operation) \(remotePath)"
        ProtocolTranscriptStore.shared.record(
            protocolKind: .ftp,
            direction: .command,
            host: hostLabel,
            message: opSummary
        )
        return .success(
            PreparedCurlCommand(
                authDirURL: authFile?.dirURL,
                arguments: args,
                hostLabel: hostLabel,
                opSummary: opSummary
            )
        )
    }

    private static func recordCurlCommandResult(
        _ result: Result<String, FileOpError>,
        prepared: PreparedCurlCommand
    ) {
        switch result {
        case .success(let output):
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ftp,
                direction: .response,
                host: prepared.hostLabel,
                message: "OK (\(output.utf8.count) bytes) \(prepared.opSummary)"
            )
        case .failure(let err):
            ProtocolTranscriptStore.shared.record(
                protocolKind: .ftp,
                direction: .error,
                host: prepared.hostLabel,
                message: err.message
            )
        }
    }

    private static func runCurlCommand(
        config: ServerConnectionConfig,
        remotePath: String,
        operation: CurlOperation,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        timeoutSeconds: TimeInterval,
        existingAuthConfigPath: String? = nil,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> Result<String, FileOpError> {
        let prepared: PreparedCurlCommand
        switch prepareCurlCommand(
            config: config,
            remotePath: remotePath,
            operation: operation,
            password: password,
            tailscaleRoute: tailscaleRoute,
            existingAuthConfigPath: existingAuthConfigPath
        ) {
        case .success(let value): prepared = value
        case .failure(let err): return .failure(err)
        }
        defer { prepared.cleanupAuthDirectory() }

        let res = runRawCurlProcess(
            arguments: prepared.arguments,
            timeoutSeconds: timeoutSeconds,
            encoding: config.ftpCharacterEncoding,
            onProcessCreated: onProcessCreated
        )
        recordCurlCommandResult(res, prepared: prepared)
        return res
    }

    private static func runRawCurlProcess(
        arguments: [String],
        timeoutSeconds: TimeInterval,
        allowNonZeroExit: Bool = false,
        encoding: FTPCharacterEncoding = .utf8,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil
    ) -> Result<String, FileOpError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: curlExecutablePath)
        process.arguments = arguments

        do {
            let result = try SubprocessRunner.run(
                process,
                options: SubprocessRunner.Options(
                    standardInput: .nullDevice,
                    timeout: SubprocessRunner.Timeout(
                        duration: max(5.0, timeoutSeconds),
                        terminateGracePeriod: 0.8,
                        killGracePeriod: 0.5
                    ),
                    afterRun: onProcessCreated
                )
            )
            return mapRawCurlProcessResult(
                timedOut: result.timedOut,
                stdout: result.stdout,
                stderr: result.stderr,
                terminationStatus: result.terminationStatus,
                allowNonZeroExit: allowNonZeroExit,
                encoding: encoding
            )
        } catch {
            return .failure(mapRawCurlLaunchError(error))
        }
    }

    private static func mapRawCurlProcessResult(
        timedOut: Bool,
        stdout: Data,
        stderr: Data,
        terminationStatus: Int32,
        allowNonZeroExit: Bool,
        encoding: FTPCharacterEncoding = .utf8
    ) -> Result<String, FileOpError> {
        if timedOut {
            return .failure(FileOpError(message: "FTP 操作超时，请检查网络连接或服务器响应"))
        }

        let output = decodeServerData(stdout, encoding: encoding)
        let errText = decodeServerData(stderr, encoding: encoding)
        if terminationStatus != 0 && !allowNonZeroExit {
            return .failure(FileOpError(message: friendlyFTPErrorMessage(from: errText, fallback: "FTP 操作失败")))
        }
        return .success(output)
    }

    private static func mapRawCurlLaunchError(_ error: Error) -> FileOpError {
        FileOpError.from(error, action: "执行 FTP 操作")
    }

    private static func runCurlCommandAsync(
        config: ServerConnectionConfig,
        remotePath: String,
        operation: CurlOperation,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        timeoutSeconds: TimeInterval,
        existingAuthConfigPath: String? = nil,
        cancellationMessage: String? = nil
    ) async -> Result<String, FileOpError> {
        let prepared: PreparedCurlCommand
        switch prepareCurlCommand(
            config: config,
            remotePath: remotePath,
            operation: operation,
            password: password,
            tailscaleRoute: tailscaleRoute,
            existingAuthConfigPath: existingAuthConfigPath
        ) {
        case .success(let value): prepared = value
        case .failure(let err): return .failure(err)
        }
        defer { prepared.cleanupAuthDirectory() }

        let res = await runRawCurlProcessAsync(
            arguments: prepared.arguments,
            timeoutSeconds: timeoutSeconds,
            encoding: config.ftpCharacterEncoding,
            cancellationMessage: cancellationMessage
        )
        recordCurlCommandResult(res, prepared: prepared)
        return res
    }

    internal struct FTPQuoteTranscriptResult: Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
        let timedOut: Bool
        let cancelled: Bool
    }

    internal static func runFTPQuoteTranscriptAsync(
        config: ServerConnectionConfig,
        quoteCommands: [String],
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        timeoutSeconds: TimeInterval = 20
    ) async -> Result<FTPQuoteTranscriptResult, FileOpError> {
        guard !quoteCommands.isEmpty else {
            return .success(FTPQuoteTranscriptResult(stdout: "", stderr: "", exitCode: 0, timedOut: false, cancelled: false))
        }
        guard let baseURL = buildFTPURL(config: config, remotePath: "/", ensureTrailingSlash: true) else {
            return .failure(FileOpError(message: GotooL10n.text("remoteChecksum.error.invalidFTPURL", defaultValue: "Invalid FTP server address or port")))
        }
        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }

        var args = commonCurlBaseArguments(
            config: config,
            authConfigPath: authFile?.configPath,
            tailscaleRoute: tailscaleRoute
        )
        let clampedTimeout = Int(max(5, min(60, timeoutSeconds)))
        args.append(contentsOf: ["--silent", "--show-error", "--verbose", "--head", "--max-time", "\(clampedTimeout)"])
        for cmd in quoteCommands {
            args.append(contentsOf: ["-Q", cmd])
        }
        args.append(contentsOf: ["--", baseURL.absoluteString])

        let hostLabel = config.port == 21 ? config.host : "\(config.host):\(config.port)"
        let summary = "QUOTE(\(quoteCommands.count))"
        ProtocolTranscriptStore.shared.record(
            protocolKind: .ftp,
            direction: .command,
            host: hostLabel,
            message: summary
        )

        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: curlExecutablePath),
            arguments: args,
            useNullStdin: true,
            timeoutSeconds: max(5.0, timeoutSeconds + 2.0),
            terminationGraceSeconds: 0.8
        )
        if let launchError = result.launchError {
            return .failure(mapRawCurlLaunchError(launchError))
        }
        let stdout = decodeServerData(result.stdout, encoding: config.ftpCharacterEncoding)
        let stderr = decodeServerData(result.stderr, encoding: config.ftpCharacterEncoding)
        ProtocolTranscriptStore.shared.record(
            protocolKind: .ftp,
            direction: result.timedOut ? .error : .response,
            host: hostLabel,
            message: result.timedOut ? "TIMEOUT \(summary)" : "QUOTE exit=\(result.terminationStatus) (\(stderr.utf8.count) bytes)"
        )
        return .success(
            FTPQuoteTranscriptResult(
                stdout: stdout,
                stderr: stderr,
                exitCode: result.terminationStatus,
                timedOut: result.timedOut,
                cancelled: result.cancelled
            )
        )
    }

    private static func runRawCurlProcessAsync(
        arguments: [String],
        timeoutSeconds: TimeInterval,
        allowNonZeroExit: Bool = false,
        encoding: FTPCharacterEncoding = .utf8,
        cancellationMessage: String? = nil
    ) async -> Result<String, FileOpError> {
        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: curlExecutablePath),
            arguments: arguments,
            useNullStdin: true,
            timeoutSeconds: max(5.0, timeoutSeconds),
            terminationGraceSeconds: 0.8
        )
        if let launchError = result.launchError {
            return .failure(mapRawCurlLaunchError(launchError))
        }
        if result.cancelled {
            return .failure(
                FileOpError(
                    message: cancellationMessage ?? GotooL10n.text("ftp.error.deleteCancelled", defaultValue: "FTP delete cancelled")
                )
            )
        }
        return mapRawCurlProcessResult(
            timedOut: result.timedOut,
            stdout: result.stdout,
            stderr: result.stderr,
            terminationStatus: result.terminationStatus,
            allowNonZeroExit: allowNonZeroExit,
            encoding: encoding
        )
    }

    private static func runParallelBatchLists(
        config: ServerConnectionConfig,
        chunks: [[String]],
        authConfigPath: String?,
        tailscaleRoute: TailscaleDialRoute?,
        maxConcurrency: Int,
        isCancelled: @escaping @Sendable () -> Bool,
        cancellationMessage: String? = nil
    ) async -> [[Result<[FileEntry], FileOpError>]] {
        guard !chunks.isEmpty else { return [] }
        let workerLimit = max(1, min(maxConcurrency, chunks.count))
        let cancelMessage = cancellationMessage ?? GotooL10n.text("ftp.error.deleteCancelled", defaultValue: "FTP delete cancelled")
        let cancelErr = FileOpError(message: cancelMessage)
        var results: [[Result<[FileEntry], FileOpError>]] = Array(repeating: [], count: chunks.count)

        if workerLimit == 1 {
            for (idx, chunk) in chunks.enumerated() {
                if Task.isCancelled || isCancelled() {
                    results[idx] = Array(repeating: .failure(cancelErr), count: chunk.count)
                    continue
                }
                results[idx] = await runSingleBatchListChunkAsync(
                    config: config,
                    paths: chunk,
                    authConfigPath: authConfigPath,
                    tailscaleRoute: tailscaleRoute,
                    cancellationMessage: cancelMessage
                )
            }
            return results
        }

        await withTaskGroup(of: (Int, [Result<[FileEntry], FileOpError>]).self) { group in
            var nextIndex = 0
            var inFlight = 0

            while nextIndex < chunks.count || inFlight > 0 {
                while inFlight < workerLimit && nextIndex < chunks.count {
                    let idx = nextIndex
                    let chunk = chunks[idx]
                    nextIndex += 1

                    if Task.isCancelled || isCancelled() {
                        results[idx] = Array(repeating: .failure(cancelErr), count: chunk.count)
                        continue
                    }

                    inFlight += 1
                    group.addTask {
                        if Task.isCancelled || isCancelled() {
                            return (idx, Array(repeating: .failure(cancelErr), count: chunk.count))
                        }
                        let chunkRes = await runSingleBatchListChunkAsync(
                            config: config,
                            paths: chunk,
                            authConfigPath: authConfigPath,
                            tailscaleRoute: tailscaleRoute,
                            cancellationMessage: cancelMessage
                        )
                        return (idx, chunkRes)
                    }
                }

                if let (idx, chunkRes) = await group.next() {
                    inFlight -= 1
                    results[idx] = chunkRes
                }
            }
        }

        return results
    }

    private static func runSingleBatchListChunkAsync(
        config: ServerConnectionConfig,
        paths: [String],
        authConfigPath: String?,
        tailscaleRoute: TailscaleDialRoute?,
        cancellationMessage: String? = nil
    ) async -> [Result<[FileEntry], FileOpError>] {
        let args: [String]
        switch buildBatchListArguments(
            config: config,
            remotePaths: paths,
            authConfigPath: authConfigPath,
            tailscaleRoute: tailscaleRoute
        ) {
        case .success(let built): args = built
        case .failure(let err): return Array(repeating: .failure(err), count: paths.count)
        }
        let timeout = TimeInterval(min(180, max(30, paths.count * 15 + 15)))
        let rawRes = await runRawCurlProcessAsync(
            arguments: args,
            timeoutSeconds: timeout,
            allowNonZeroExit: true,
            encoding: config.ftpCharacterEncoding,
            cancellationMessage: cancellationMessage
        )
        switch rawRes {
        case .success(let output):
            return parseBatchListOutput(output, paths: paths, config: config)
        case .failure(let err):
            return Array(repeating: .failure(err), count: paths.count)
        }
    }

    private static func runSingleBatchListChunk(
        config: ServerConnectionConfig,
        paths: [String],
        authConfigPath: String?,
        tailscaleRoute: TailscaleDialRoute?
    ) -> [Result<[FileEntry], FileOpError>] {
        let args: [String]
        switch buildBatchListArguments(
            config: config,
            remotePaths: paths,
            authConfigPath: authConfigPath,
            tailscaleRoute: tailscaleRoute
        ) {
        case .success(let built): args = built
        case .failure(let err): return Array(repeating: .failure(err), count: paths.count)
        }
        let timeout = TimeInterval(min(180, max(30, paths.count * 15 + 15)))
        let rawRes = runRawCurlProcess(
            arguments: args,
            timeoutSeconds: timeout,
            allowNonZeroExit: true,
            encoding: config.ftpCharacterEncoding
        )
        switch rawRes {
        case .success(let output):
            return parseBatchListOutput(output, paths: paths, config: config)
        case .failure(let err):
            return Array(repeating: .failure(err), count: paths.count)
        }
    }

    private struct BatchCurlItemDescriptor: Sendable {
        let index: Int
        let byteSize: Int64
    }

    private struct BatchCurlMarkerEvent: Sendable {
        let index: Int
        let exitCode: Int
        let reportedBytes: Int64?
    }

    private struct BatchCurlChunkResult: Sendable {
        var wasCancelled = false
        var wasPaused = false
        var timedOut = false
        var terminationStatus: Int32 = 0
        var stderrText = ""
        var launchError: FileOpError?
    }

    private static func runBatchCurlChunk(
        arguments: [String],
        isUpload: Bool,
        items: [BatchCurlItemDescriptor],
        inactivityTimeout: TimeInterval,
        encoding: FTPCharacterEncoding = .utf8,
        isCancelled: @Sendable () -> Bool,
        isPaused: @Sendable () -> Bool,
        registry: ActiveTransferRegistry<ObjectIdentifier, Process>,
        pausedProcessIDs: LockedObjectIdentifierSet? = nil,
        broadcastStopToRegistry: Bool = false,
        onProcessCreated: (@Sendable (Process) -> Void)? = nil,
        aggregator: BatchTransferProgressAggregator,
        onMarkerLine: @escaping @Sendable (String) -> BatchCurlMarkerEvent?,
        onItemCompleted: (@Sendable (Int) -> Void)? = nil,
        expectedBytes: @escaping @Sendable (Int64, SFTPProgressParser.Sample) -> Int64
    ) -> BatchCurlChunkResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: curlExecutablePath)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        let watchdog = TransferInactivityWatchdog(inactivityTimeout: inactivityTimeout)
        let errBox = LockedDataBuffer()
        let cursorBox = LockedIntValue(0)
        let chunkBytesBox = LockedInt64Value(0)
        let itemPositionsByIndex = Dictionary(
            uniqueKeysWithValues: items.enumerated().map { ($0.element.index, $0.offset) }
        )

        let outFD = outPipe.fileHandleForReading.fileDescriptor
        let errFD = errPipe.fileHandleForReading.fileDescriptor
        let readOutSem = DispatchSemaphore(value: 0)
        let readErrSem = DispatchSemaphore(value: 0)

        @Sendable func handleMarkerLine(_ line: String) {
            guard let marker = onMarkerLine(line) else { return }
            if let pos = itemPositionsByIndex[marker.index] {
                cursorBox.setMax(pos + 1)
                let knownBytes = items[pos].byteSize
                let itemBytes = marker.reportedBytes.map { max(knownBytes, $0) } ?? knownBytes
                if marker.exitCode == 0 {
                    onItemCompleted?(marker.index)
                    let totalDone = chunkBytesBox.add(max(1, itemBytes))
                    watchdog.recordBytes(totalDone)
                } else {
                    let totalDone = chunkBytesBox.add(1)
                    watchdog.recordBytes(totalDone)
                }
            }
        }

        DispatchQueue.global(qos: .utility).async {
            var buffer = [UInt8](repeating: 0, count: 4096)
            var pending = Data()
            while true {
                let n = Darwin.read(outFD, &buffer, buffer.count)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                pending.append(contentsOf: buffer[0..<n])
                while let nl = pending.firstIndex(of: 0x0A) {
                    let lineData = pending[..<nl]
                    pending.removeSubrange(...nl)
                    let line = decodeServerData(Data(lineData), encoding: encoding)
                    handleMarkerLine(line)
                }
            }
            if !pending.isEmpty {
                let tail = decodeServerData(pending, encoding: encoding)
                handleMarkerLine(tail)
            }
            readOutSem.signal()
        }

        DispatchQueue.global(qos: .utility).async {
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(errFD, &buffer, buffer.count)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                let chunk = Data(bytes: buffer, count: n)
                errBox.append(chunk)
                let curPos = cursorBox.value
                if curPos >= 0 && curPos < items.count {
                    let text = decodeServerData(chunk, encoding: encoding)
                    let currentEntry = items[curPos]
                    if let sample = parseCurlProgress(from: text, isUpload: isUpload, knownTotalBytes: currentEntry.byteSize) {
                        watchdog.recordBytes(chunkBytesBox.value + sample.transferredBytes)
                        aggregator.update(
                            index: currentEntry.index,
                            bytesSent: sample.transferredBytes,
                            expectedBytes: expectedBytes(currentEntry.byteSize, sample)
                        )
                    }
                }
            }
            readErrSem.signal()
        }

        let finishSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finishSem.signal() }
        let processKey = ObjectIdentifier(process)

        func stopProcess(forPause: Bool) {
            if broadcastStopToRegistry {
                if forPause {
                    registry.pauseAll()
                } else {
                    registry.cancelAll()
                }
                if process.isRunning {
                    process.terminate()
                }
            } else {
                process.terminate()
            }
        }

        defer {
            registry.unregister(key: processKey)
            pausedProcessIDs?.remove(processKey)
            try? outPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForReading.close()
        }

        do {
            registry.register(process, key: processKey)
            if isCancelled() {
                return BatchCurlChunkResult(wasCancelled: true)
            }
            if isPaused() {
                return BatchCurlChunkResult(wasPaused: true)
            }
            try process.run()
            onProcessCreated?(process)
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            if isCancelled() {
                stopProcess(forPause: false)
            } else if isPaused() {
                stopProcess(forPause: true)
            }
        } catch {
            let actionLabel = GotooL10n.text("ftp.action.startBatchTransfer", defaultValue: "Start FTP batch transfer")
            return BatchCurlChunkResult(launchError: FileOpError.from(error, action: actionLabel))
        }

        var timedOut = false
        var sawPaused = false
        while finishSem.wait(timeout: .now() + 0.25) == .timedOut {
            if isCancelled() {
                stopProcess(forPause: false)
                _ = finishSem.wait(timeout: .now() + 1.0)
                break
            }
            if isPaused() {
                sawPaused = true
                watchdog.pause()
                stopProcess(forPause: true)
                _ = finishSem.wait(timeout: .now() + 1.0)
                break
            }
            if watchdog.hasTimedOut() {
                timedOut = true
                process.terminate()
                _ = finishSem.wait(timeout: .now() + 1.0)
                break
            }
        }

        _ = readOutSem.wait(timeout: .now() + 1.5)
        _ = readErrSem.wait(timeout: .now() + 1.5)

        let wasCancelled = isCancelled()
        let wasPaused = !wasCancelled && (sawPaused || (pausedProcessIDs?.contains(processKey) == true) || isPaused())
        let terminationStatus: Int32 = process.isRunning ? -1 : process.terminationStatus
        let stderrText = decodeServerData(errBox.snapshot(), encoding: encoding)
        return BatchCurlChunkResult(
            wasCancelled: wasCancelled,
            wasPaused: wasPaused,
            timedOut: timedOut,
            terminationStatus: terminationStatus,
            stderrText: stderrText
        )
    }

    private struct BatchChunkExecutionOutcome: Sendable {
        var wasCancelled = false
        var wasPaused = false
        var failures: [FTPUploadFailure] = []
        var connectionLimitItems: [(index: Int, item: FTPUploadItem)] = []
        var connectionLimitError: FileOpError?
    }

    private static func runCurlBatchUploadChunk(
        config: ServerConnectionConfig,
        items: [(index: Int, item: FTPUploadItem)],
        resume: Bool,
        authConfigPath: String?,
        tailscaleRoute: TailscaleDialRoute?,
        bandwidthLimitKBps: Int?,
        inactivityTimeout: TimeInterval,
        isCancelled: @Sendable () -> Bool,
        isPaused: @Sendable () -> Bool,
        registry: ActiveTransferRegistry<ObjectIdentifier, Process>,
        aggregator: BatchTransferProgressAggregator,
        completedIndices: LockedIntSet
    ) -> BatchChunkExecutionOutcome {
        var preflightFailures: [FTPUploadFailure] = []
        var activeItems: [(index: Int, item: FTPUploadItem)] = []
        for entry in items {
            if FileManager.default.fileExists(atPath: entry.item.localURL.path) {
                activeItems.append(entry)
            } else {
                let missingMsg = String(
                    format: GotooL10n.text("ftp.error.localFileMissing", defaultValue: "Local file does not exist: %@"),
                    entry.item.localURL.lastPathComponent
                )
                preflightFailures.append(
                    FTPUploadFailure(
                        item: entry.item,
                        error: FileOpError(message: missingMsg)
                    )
                )
            }
        }
        guard !activeItems.isEmpty else {
            return BatchChunkExecutionOutcome(failures: preflightFailures)
        }

        let args: [String]
        switch buildBatchUploadArguments(
            config: config,
            items: activeItems,
            resume: resume,
            authConfigPath: authConfigPath,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps
        ) {
        case .success(let built):
            args = built
        case .failure(let err):
            let allFailed = preflightFailures + activeItems.map { FTPUploadFailure(item: $0.item, error: err) }
            return BatchChunkExecutionOutcome(failures: allFailed)
        }

        let statusBox = LockedStatusMap()
        let descriptors = activeItems.map { BatchCurlItemDescriptor(index: $0.index, byteSize: $0.item.byteSize) }
        let runResult = runBatchCurlChunk(
            arguments: args,
            isUpload: true,
            items: descriptors,
            inactivityTimeout: inactivityTimeout,
            encoding: config.ftpCharacterEncoding,
            isCancelled: isCancelled,
            isPaused: isPaused,
            registry: registry,
            aggregator: aggregator,
            onMarkerLine: { line in
                guard let status = parseBatchUploadMarkerLine(line) else { return nil }
                statusBox.set(index: status.index, status: status)
                return BatchCurlMarkerEvent(index: status.index, exitCode: status.exitCode, reportedBytes: nil)
            },
            onItemCompleted: { index in
                completedIndices.insert(index)
                aggregator.markCompleted(index: index)
            },
            expectedBytes: { itemByteSize, _ in itemByteSize }
        )

        if let launchError = runResult.launchError {
            return BatchChunkExecutionOutcome(
                failures: preflightFailures + activeItems.map { FTPUploadFailure(item: $0.item, error: launchError) }
            )
        }
        if runResult.wasCancelled {
            return BatchChunkExecutionOutcome(wasCancelled: true, failures: preflightFailures)
        }
        if runResult.wasPaused {
            return BatchChunkExecutionOutcome(wasPaused: true, failures: preflightFailures)
        }

        let statuses = statusBox.snapshot()
        let stderrText = runResult.stderrText
        var failures = preflightFailures
        var connectionLimitItems: [(index: Int, item: FTPUploadItem)] = []
        var connectionLimitError: FileOpError?

        let connLimitFallback = GotooL10n.text(
            "ftp.error.connectionLimitRejected",
            defaultValue: "FTP server rejected concurrent connections"
        )
        let transferFailedFallback = GotooL10n.text("ftp.error.transferFailed", defaultValue: "FTP transfer failed")
        let transferTimeoutMsg = GotooL10n.text(
            "ftp.error.transferTimeout",
            defaultValue: "FTP transfer timed out due to inactivity"
        )

        for entry in activeItems {
            if completedIndices.contains(entry.index) {
                continue
            }
            if let status = statuses[entry.index] {
                if status.exitCode == 0 {
                    completedIndices.insert(entry.index)
                    aggregator.markCompleted(index: entry.index)
                    recordOptionalMetadataWarningIfNeeded(
                        config: config,
                        remotePath: entry.item.remotePath,
                        stderrText: stderrText
                    )
                } else if isFTPConnectionLimitError(status.errorMessage, exitCode: status.exitCode)
                    || isFTPConnectionLimitError(stderrText, exitCode: status.exitCode)
                {
                    connectionLimitItems.append(entry)
                    connectionLimitError = FileOpError(
                        message: friendlyFTPErrorMessage(
                            from: status.errorMessage.isEmpty ? stderrText : status.errorMessage,
                            fallback: connLimitFallback
                        )
                    )
                } else {
                    let raw = status.errorMessage.isEmpty ? stderrText : status.errorMessage
                    failures.append(
                        FTPUploadFailure(
                            item: entry.item,
                            error: FileOpError(message: friendlyFTPErrorMessage(from: raw, fallback: transferFailedFallback))
                        )
                    )
                }
            } else if runResult.timedOut {
                failures.append(
                    FTPUploadFailure(
                        item: entry.item,
                        error: FileOpError(message: transferTimeoutMsg)
                    )
                )
            } else if isFTPConnectionLimitError(stderrText, exitCode: Int(runResult.terminationStatus)) {
                connectionLimitItems.append(entry)
                connectionLimitError = FileOpError(
                    message: friendlyFTPErrorMessage(from: stderrText, fallback: connLimitFallback)
                )
            } else {
                failures.append(
                    FTPUploadFailure(
                        item: entry.item,
                        error: FileOpError(message: friendlyFTPErrorMessage(from: stderrText, fallback: transferFailedFallback))
                    )
                )
            }
        }

        return BatchChunkExecutionOutcome(
            wasCancelled: false,
            wasPaused: false,
            failures: failures,
            connectionLimitItems: connectionLimitItems,
            connectionLimitError: connectionLimitError
        )
    }

    private static func runCurlBatchDownloadChunk(
        config: ServerConnectionConfig,
        items: [(index: Int, item: FTPDownloadItem)],
        resume: Bool,
        authConfigPath: String?,
        tailscaleRoute: TailscaleDialRoute?,
        bandwidthLimitKBps: Int?,
        inactivityTimeout: TimeInterval,
        isCancelled: @Sendable () -> Bool,
        isPaused: @Sendable () -> Bool,
        registry: ActiveTransferRegistry<ObjectIdentifier, Process>,
        pausedProcessIDs: LockedObjectIdentifierSet,
        aggregator: BatchTransferProgressAggregator,
        onProcessCreated: (@Sendable (Process) -> Void)?
    ) -> BatchDownloadChunkOutcome {
        guard !items.isEmpty else {
            return BatchDownloadChunkOutcome()
        }

        let fm = FileManager.default
        for entry in items {
            do {
                try fm.createDirectory(at: entry.item.localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                return BatchDownloadChunkOutcome(
                    firstError: UserFacingErrorMapper.fileOpError(
                        from: error,
                        action: GotooL10n.text("transfer.action.createDownloadDir", defaultValue: "Create download folder")
                    )
                )
            }
        }

        let args: [String]
        switch buildBatchDownloadArguments(
            config: config,
            items: items,
            resume: resume,
            authConfigPath: authConfigPath,
            tailscaleRoute: tailscaleRoute,
            bandwidthLimitKBps: bandwidthLimitKBps
        ) {
        case .success(let built):
            args = built
        case .failure(let err):
            return BatchDownloadChunkOutcome(firstError: err)
        }

        let statusBox = LockedDownloadStatusMap()
        let descriptors = items.map { BatchCurlItemDescriptor(index: $0.index, byteSize: $0.item.byteSize) }
        let runResult = runBatchCurlChunk(
            arguments: args,
            isUpload: false,
            items: descriptors,
            inactivityTimeout: inactivityTimeout,
            encoding: config.ftpCharacterEncoding,
            isCancelled: isCancelled,
            isPaused: isPaused,
            registry: registry,
            pausedProcessIDs: pausedProcessIDs,
            broadcastStopToRegistry: true,
            onProcessCreated: onProcessCreated,
            aggregator: aggregator,
            onMarkerLine: { line in
                guard let status = parseBatchDownloadMarkerLine(line) else { return nil }
                statusBox.set(index: status.index, status: status)
                return BatchCurlMarkerEvent(
                    index: status.index,
                    exitCode: status.exitCode,
                    reportedBytes: status.bytesDownloaded
                )
            },
            expectedBytes: { itemByteSize, sample in max(itemByteSize, sample.estimatedTotalBytes) }
        )

        if let launchError = runResult.launchError {
            return BatchDownloadChunkOutcome(firstError: launchError)
        }

        let statuses = statusBox.snapshot()
        let completedInChunk = items.compactMap { entry -> Int? in
            guard let status = statuses[entry.index], status.exitCode == 0 else { return nil }
            return entry.index
        }

        if runResult.wasCancelled {
            return BatchDownloadChunkOutcome(wasCancelled: true, completedIndices: completedInChunk)
        }
        if runResult.wasPaused {
            return BatchDownloadChunkOutcome(wasPaused: true, completedIndices: completedInChunk)
        }

        let stderrText = runResult.stderrText
        var firstError: FileOpError?
        var connectionLimitItems: [(index: Int, item: FTPDownloadItem)] = []
        var connectionLimitError: FileOpError?

        let connLimitFallback = GotooL10n.text(
            "ftp.error.connectionLimitRejected",
            defaultValue: "FTP server rejected concurrent connections"
        )
        let transferFailedFallback = GotooL10n.text("ftp.error.transferFailed", defaultValue: "FTP transfer failed")
        let transferTimeoutMsg = GotooL10n.text(
            "ftp.error.transferTimeout",
            defaultValue: "FTP transfer timed out due to inactivity"
        )

        for entry in items {
            if let status = statuses[entry.index] {
                if status.exitCode == 0 {
                    continue
                } else if isFTPConnectionLimitError(status.errorMessage, exitCode: status.exitCode)
                    || isFTPConnectionLimitError(stderrText, exitCode: status.exitCode)
                {
                    connectionLimitItems.append(entry)
                    connectionLimitError = FileOpError(
                        message: friendlyFTPErrorMessage(
                            from: status.errorMessage.isEmpty ? stderrText : status.errorMessage,
                            fallback: connLimitFallback
                        )
                    )
                } else if firstError == nil {
                    let raw = status.errorMessage.isEmpty ? stderrText : status.errorMessage
                    firstError = FileOpError(message: friendlyFTPErrorMessage(from: raw, fallback: transferFailedFallback))
                }
            } else if runResult.timedOut {
                if firstError == nil {
                    firstError = FileOpError(message: transferTimeoutMsg)
                }
            } else if isFTPConnectionLimitError(stderrText, exitCode: Int(runResult.terminationStatus)) {
                connectionLimitItems.append(entry)
                connectionLimitError = FileOpError(
                    message: friendlyFTPErrorMessage(from: stderrText, fallback: connLimitFallback)
                )
            } else if firstError == nil {
                firstError = FileOpError(message: friendlyFTPErrorMessage(from: stderrText, fallback: transferFailedFallback))
            }
        }

        return BatchDownloadChunkOutcome(
            wasCancelled: false,
            wasPaused: false,
            completedIndices: completedInChunk,
            firstError: firstError,
            connectionLimitItems: connectionLimitItems,
            connectionLimitError: connectionLimitError
        )
    }

    private static func runCurlTransferResumable(
        config: ServerConnectionConfig,
        remotePath: String,
        localURL: URL,
        isUpload: Bool,
        resumeExisting: Bool,
        bandwidthLimitKBps: Int?,
        password: String?,
        tailscaleRoute: TailscaleDialRoute?,
        inactivityTimeout: TimeInterval,
        isCancelled: @Sendable () -> Bool,
        isPaused: @Sendable () -> Bool,
        waitIfPaused: @Sendable () -> Bool,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?,
        onProcessCreated: (@Sendable (Process) -> Void)?
    ) -> OpResult {
        let authFile = writeAuthConfigFile(config: config, password: password, tailscaleRoute: tailscaleRoute)
        defer {
            if let dir = authFile?.dirURL {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        let authConfigPath = authFile?.configPath

        let knownTotalBytes: Int64 =
            isUpload
            ? ((try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0)
            : 0

        let attemptCounter = LockedIntValue(0)
        let runnerConfig = ResumablePTYTransferRunner.Configuration(
            localDownloadURL: isUpload ? nil : localURL,
            inactivityTimeout: inactivityTimeout,
            touchWatchdogOnNonProgressChunk: false,
            launchErrorAction: "启动 FTP 传输",
            timeoutMessage: "FTP 传输无响应超时（长时间无数据传输）",
            cancelledMessage: "任务已取消"
        )

        return ResumablePTYTransferRunner.run(
            configuration: runnerConfig,
            isCancelled: isCancelled,
            isPaused: isPaused,
            waitIfPaused: waitIfPaused,
            parseProgress: { text in
                parseCurlProgress(from: text, isUpload: isUpload, knownTotalBytes: knownTotalBytes)
            },
            onProgress: onProgress,
            onProcessCreated: onProcessCreated
        ) {
            let attemptIndex = attemptCounter.value
            attemptCounter.set(attemptIndex + 1)
            let shouldResume = resumeExisting || attemptIndex > 0
            let effectiveLimitKBps =
                bandwidthLimitKBps
                ?? (isUpload ? TaskQueue.currentUploadBandwidthLimitKBps : TaskQueue.currentDownloadBandwidthLimitKBps)
            let operation: CurlOperation =
                isUpload
                ? .upload(localPath: localURL.path, resume: shouldResume)
                : .download(localPath: localURL.path, resume: shouldResume)
            let args: [String]
            switch buildCurlFTPArguments(
                config: config,
                remotePath: remotePath,
                operation: operation,
                authConfigPath: authConfigPath,
                tailscaleRoute: tailscaleRoute,
                bandwidthLimitKBps: effectiveLimitKBps > 0 ? effectiveLimitKBps : nil
            ) {
            case .success(let built): args = built
            case .failure(let err): return .failure(err)
            }

            return .success(
                ResumablePTYTransferRunner.Attempt(
                    executableURL: URL(fileURLWithPath: curlExecutablePath),
                    arguments: args,
                    streamConfiguration: .standardErrorPTY,
                    onSuccessOutput: isUpload
                        ? { @Sendable output in
                            recordOptionalMetadataWarningIfNeeded(
                                config: config,
                                remotePath: remotePath,
                                stderrText: output
                            )
                        }
                        : nil,
                    evaluateFailure: { _, errText in
                        .fail(FileOpError(message: friendlyFTPErrorMessage(from: errText, fallback: "FTP 传输失败")))
                    }
                )
            )
        }
    }

    public static func friendlyFTPErrorMessage(from rawError: String, fallback: String) -> String {
        let cleaned =
            SFTPProgressParser.stripANSIEscapes(rawError)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.lowercased().contains("curl:") || $0.lowercased().contains("error") }
            .last ?? rawError.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return fallback }
        let lower = cleaned.lowercased()
        if isFTPConnectionLimitError(cleaned) {
            return GotooL10n.text("ftp.error.connectionLimitRejected", defaultValue: "FTP server rejected concurrent connections")
        }
        if lower.contains("(67)") || lower.contains("curl: (67)") || lower.contains("login denied")
            || (lower.contains("530") && !lower.contains("550"))
            || (lower.contains("access denied") && !lower.contains("(9)") && !lower.contains("550") && !lower.contains("permission"))
        {
            return "FTP 登录认证失败：请检查用户名或密码"
        }
        if lower.contains("(6)") || lower.contains("could not resolve host") {
            return "无法解析 FTP 主机地址"
        }
        if lower.contains("(7)") || lower.contains("failed to connect") || lower.contains("connection refused")
            || lower.contains("network is unreachable")
        {
            return "无法连接到 FTP 服务器（端口未开放或服务未启动）"
        }
        if lower.contains("(35)") || lower.contains("(51)") || lower.contains("(60)")
            || lower.contains("ssl") || lower.contains("certificate") || lower.contains("tls")
        {
            return "FTPS TLS 证书校验失败（如使用自签名证书请勾选允许不安全 TLS）"
        }
        if lower.contains("(28)") || lower.contains("operation timed out") || lower.contains("timed out")
            || lower.contains("timeout")
        {
            return GotooL10n.text("ftp.error.operationTimedOut", defaultValue: "FTP connection or transfer timed out")
        }
        if lower.contains("is a directory") || lower.contains("not a regular file") || lower.contains("not a plain file")
            || lower.contains("cannot retr a directory")
            || (lower.contains("550") && lower.contains("directory") && !lower.contains("no such file"))
        {
            return GotooL10n.text(
                "ftp.error.directoryTransferUnsupported",
                defaultValue: "Target is a directory and cannot be transferred as a single file"
            )
        }
        if lower.contains("(9)") || lower.contains("server denied you to change") || lower.contains("permission denied")
            || lower.contains("550 permission") || lower.contains("553") || lower.contains("not permitted")
            || lower.contains("read-only")
        {
            return GotooL10n.text("ftp.error.permissionDenied", defaultValue: "FTP permission denied for this path or operation")
        }
        if lower.contains("(78)") || lower.contains("(19)") || lower.contains("remote file not found")
            || lower.contains("no such file") || lower.contains("does not exist") || lower.contains("not found")
            || lower.contains("550 failed to open") || lower.contains("550 can't open") || lower.contains("failed to retrieve")
        {
            return GotooL10n.text("ftp.error.pathNotFound", defaultValue: "Remote FTP file or folder does not exist")
        }
        if lower.contains("curl:") {
            return fallback
        }
        return cleaned
    }
}

private final class LockedIntSet: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: Set<Int>())

    func insert(_ value: Int) {
        values.withLock { _ = $0.insert(value) }
    }

    func contains(_ value: Int) -> Bool {
        values.withLock { $0.contains(value) }
    }

    var count: Int {
        values.withLock { $0.count }
    }
}

private final class LockedFailureArray: Sendable {
    private let items = OSAllocatedUnfairLock(initialState: [FTPService.FTPUploadFailure]())

    func append(_ failure: FTPService.FTPUploadFailure) {
        items.withLock { $0.append(failure) }
    }

    func snapshot() -> [FTPService.FTPUploadFailure] {
        items.withLock { $0 }
    }
}

private final class LockedUploadRetryQueue: Sendable {
    private let items = OSAllocatedUnfairLock(initialState: [(index: Int, item: FTPService.FTPUploadItem)]())

    func append(contentsOf newItems: [(index: Int, item: FTPService.FTPUploadItem)]) {
        items.withLock { $0.append(contentsOf: newItems) }
    }

    func drain() -> [(index: Int, item: FTPService.FTPUploadItem)] {
        items.withLock { state in
            let out = state
            state.removeAll()
            return out
        }
    }
}

private final class LockedIntValue: Sendable {
    private let storage: OSAllocatedUnfairLock<Int>

    init(_ initial: Int) {
        self.storage = OSAllocatedUnfairLock(initialState: initial)
    }

    var value: Int {
        storage.withLock { $0 }
    }

    func set(_ newValue: Int) {
        storage.withLock { $0 = newValue }
    }

    func setMax(_ candidate: Int) {
        storage.withLock { state in
            if candidate > state {
                state = candidate
            }
        }
    }
}

private final class LockedInt64Value: Sendable {
    private let storage: OSAllocatedUnfairLock<Int64>

    init(_ initial: Int64) {
        self.storage = OSAllocatedUnfairLock(initialState: initial)
    }

    var value: Int64 {
        storage.withLock { $0 }
    }

    @discardableResult
    func add(_ delta: Int64) -> Int64 {
        storage.withLock { state in
            state += delta
            return state
        }
    }
}

private final class LockedStatusMap: Sendable {
    private let map = OSAllocatedUnfairLock(initialState: [Int: FTPService.BatchUploadItemStatus]())

    func set(index: Int, status: FTPService.BatchUploadItemStatus) {
        map.withLock { $0[index] = status }
    }

    func snapshot() -> [Int: FTPService.BatchUploadItemStatus] {
        map.withLock { $0 }
    }
}

private final class LockedDownloadStatusMap: Sendable {
    private let map = OSAllocatedUnfairLock(initialState: [Int: FTPService.BatchDownloadItemStatus]())

    func set(index: Int, status: FTPService.BatchDownloadItemStatus) {
        map.withLock { $0[index] = status }
    }

    func snapshot() -> [Int: FTPService.BatchDownloadItemStatus] {
        map.withLock { $0 }
    }
}

private final class LockedDownloadRetryQueue: Sendable {
    private let items = OSAllocatedUnfairLock(initialState: [(index: Int, item: FTPService.FTPDownloadItem)]())

    func append(contentsOf newItems: [(index: Int, item: FTPService.FTPDownloadItem)]) {
        items.withLock { $0.append(contentsOf: newItems) }
    }

    func drain() -> [(index: Int, item: FTPService.FTPDownloadItem)] {
        items.withLock { state in
            let out = state
            state.removeAll()
            return out
        }
    }
}

private final class LockedFileOpError: Sendable {
    private let storage = OSAllocatedUnfairLock<FileOpError?>(initialState: nil)

    var value: FileOpError? {
        storage.withLock { $0 }
    }

    func setIfNil(_ error: FileOpError) {
        storage.withLock { state in
            if state == nil {
                state = error
            }
        }
    }
}

private final class LockedObjectIdentifierSet: Sendable {
    private let values = OSAllocatedUnfairLock(initialState: Set<ObjectIdentifier>())

    func insert(_ id: ObjectIdentifier) {
        values.withLock { _ = $0.insert(id) }
    }

    func remove(_ id: ObjectIdentifier) {
        values.withLock { _ = $0.remove(id) }
    }

    func contains(_ id: ObjectIdentifier) -> Bool {
        values.withLock { $0.contains(id) }
    }
}

private final class LockedWorkerGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var activeWorkers = 0

    func acquireSlot(
        maxConcurrency: () -> Int,
        shouldStop: () -> Bool,
        isPaused: () -> Bool
    ) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while activeWorkers >= max(1, maxConcurrency()) {
            if shouldStop() || isPaused() {
                return false
            }
            _ = condition.wait(until: Date().addingTimeInterval(0.05))
        }
        if shouldStop() || isPaused() {
            return false
        }
        activeWorkers += 1
        return true
    }

    func releaseSlot() {
        condition.lock()
        activeWorkers = max(0, activeWorkers - 1)
        condition.broadcast()
        condition.unlock()
    }
}
