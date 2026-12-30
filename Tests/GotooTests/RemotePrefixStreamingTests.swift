import Foundation
import Testing
import os
@testable import GotooCore

@Suite("Remote SFTP and FTP Bounded Prefix Streaming Tests")
struct RemotePrefixStreamingTests {

    private static func makeExecutableScript(in dir: URL, name: String, body: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func listTempSearchPayloadDirs() -> Set<String> {
        let tmp = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        return Set(names.filter { $0.hasPrefix("gotoo-remote-search-") })
    }

    // MARK: - Argument & Command Construction

    @Test("FTPService.buildCurlFTPArguments emits --silent, --range, and omits -o for .readPrefix(maxBytes:)")
    func ftpReadPrefixCurlArguments() throws {
        let config = ServerConnectionConfig(
            name: "FTPS Server",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "reader",
            useTLS: true,
            allowInsecureTLS: true
        )
        let route = TailscaleDialRoute(
            helperPath: "/usr/local/bin/gotoo-tsnet",
            socketPath: "/tmp/gotoo-tsnet.sock",
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 1055
        )

        let maxBytes = SearchService.remoteContentSearchMaxBytes
        let args = try FTPService.buildCurlFTPArguments(
            config: config,
            remotePath: "/logs/app.log",
            operation: .readPrefix(maxBytes: maxBytes),
            authConfigPath: "/tmp/auth.cfg",
            tailscaleRoute: route,
            bandwidthLimitKBps: 512
        ).get()

        #expect(args.contains("--silent"))
        let rangeIdx = try #require(args.firstIndex(of: "--range"))
        #expect(args[rangeIdx + 1] == "0-\(maxBytes - 1)")
        #expect(!args.contains("-o"))
        #expect(!args.contains("--limit-rate"))
        #expect(args.contains("--ssl-reqd"))
        #expect(args.contains("--insecure"))
        #expect(args.contains("--socks5-hostname"))
        #expect(args.contains("-K"))
        #expect(args.last == "ftp://ftp.example.com/logs/app.log")

        for invalidLimit in [0, -1, -256] {
            if case .success = FTPService.buildCurlFTPArguments(
                config: config,
                remotePath: "/logs/app.log",
                operation: .readPrefix(maxBytes: invalidLimit)
            ) {
                Issue.record("Expected non-positive maxBytes (\(invalidLimit)) to fail")
            }
        }
    }

    @Test("NetworkService.buildRemoteReadPrefixCommand validates and quotes paths safely")
    func sftpReadPrefixRemoteCommand() throws {
        let cmd = try NetworkService.buildRemoteReadPrefixCommand(
            remotePath: "/var/log/my 'app' log.txt",
            maxBytes: 262_144
        ).get()
        #expect(cmd == "head -c 262144 -- '/var/log/my '\"'\"'app'\"'\"' log.txt'")

        let dashCmd = try NetworkService.buildRemoteReadPrefixCommand(
            remotePath: "-leading-dash.log",
            maxBytes: 1024
        ).get()
        #expect(dashCmd == "head -c 1024 -- '-leading-dash.log'")

        for badPath in ["", "   ", "/var/../etc/passwd", "/var/log/bad\nname.txt"] {
            if case .success = NetworkService.buildRemoteReadPrefixCommand(remotePath: badPath, maxBytes: 1024) {
                Issue.record("Expected invalid path '\(badPath)' to be rejected")
            }
        }
        if case .success = NetworkService.buildRemoteReadPrefixCommand(remotePath: "/var/log/app.log", maxBytes: 0) {
            Issue.record("Expected maxBytes == 0 to be rejected")
        }
    }

    // MARK: - FTP Prefix Streaming, Byte Cap, Cleanup, and Cancellation

    @Test("FTPService.readFTPPrefix streams bounded prefix in memory, tolerates range-ignoring servers, and cleans up auth config")
    func ftpReadPrefixInMemoryAndTruncation() async throws {
        let workDir = try Self.makeTempDir(prefix: "gotoo-ftp-prefix-test")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let authPathRecord = workDir.appendingPathComponent("auth-path.txt")
        let bytesWrittenRecord = workDir.appendingPathComponent("bytes-written.txt")

        // Script 1: Respects --range and records exact bytes transferred for a 2 MB source file.
        let rangeRespectingCurl = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-curl-range.sh",
            body: """
                #!/bin/sh
                range=""
                auth=""
                while [ "$#" -gt 0 ]; do
                    case "$1" in
                        --range) range="$2"; shift 2 ;;
                        -K) auth="$2"; shift 2 ;;
                        *) shift ;;
                    esac
                done
                printf '%s' "$auth" > '\(authPathRecord.path)'
                end="${range#0-}"
                count=$((end + 1))
                printf '%s' "$count" > '\(bytesWrittenRecord.path)'
                exec dd if=/dev/zero bs=1024 count=$((count / 1024)) 2>/dev/null
                """
        )

        let config = ServerConnectionConfig(
            name: "Test FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "alice"
        )
        let maxBytes = SearchService.remoteContentSearchMaxBytes
        let beforeTempDirs = Self.listTempSearchPayloadDirs()

        let prefixData = try await FTPService.readFTPPrefixUsingExecutable(
            config: config,
            remotePath: "/srv/two-megabyte.log",
            maxBytes: maxBytes,
            password: "secret",
            timeoutSeconds: 10,
            executableURL: rangeRespectingCurl
        ).get()

        let afterTempDirs = Self.listTempSearchPayloadDirs()
        #expect(prefixData.count == maxBytes)
        #expect(afterTempDirs.subtracting(beforeTempDirs).isEmpty)

        let recordedBytes = Int((try String(contentsOf: bytesWrittenRecord, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(recordedBytes == maxBytes)

        let recordedAuthPath = (try String(contentsOf: authPathRecord, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!recordedAuthPath.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: recordedAuthPath))

        // Script 2: Ignores --range and tries to stream 2 MB; AsyncProcessRunner truncates at maxBytes.
        let rangeIgnoringCurl = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-curl-ignore-range.sh",
            body: """
                #!/bin/sh
                auth=""
                while [ "$#" -gt 0 ]; do
                    case "$1" in
                        -K) auth="$2"; shift 2 ;;
                        *) shift ;;
                    esac
                done
                printf '%s' "$auth" > '\(authPathRecord.path)'
                exec dd if=/dev/zero bs=1024 count=2048 2>/dev/null
                """
        )

        let truncatedData = try await FTPService.readFTPPrefixUsingExecutable(
            config: config,
            remotePath: "/srv/two-megabyte.log",
            maxBytes: maxBytes,
            password: "secret",
            timeoutSeconds: 10,
            executableURL: rangeIgnoringCurl
        ).get()

        #expect(truncatedData.count == maxBytes)
        let truncatedAuthPath = (try String(contentsOf: authPathRecord, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!truncatedAuthPath.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: truncatedAuthPath))
    }

    // MARK: - SFTP Prefix Streaming, Shell-Disabled Detection, and Byte-Cap Verification

    @Test("NetworkService.readSFTPPrefix streams bounded prefix via head -c, detects SFTP-only errors, and cleans up askpass")
    func sftpReadPrefixInMemoryAndErrorClassification() async throws {
        let workDir = try Self.makeTempDir(prefix: "gotoo-sftp-prefix-test")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let askpassRecord = workDir.appendingPathComponent("askpass-path.txt")
        let remoteCmdRecord = workDir.appendingPathComponent("remote-cmd.txt")
        let bytesWrittenRecord = workDir.appendingPathComponent("bytes-written.txt")

        // Create a real 2 MB payload file and let the mock ssh run the requested `head -c` against it.
        let twoMBFile = workDir.appendingPathComponent("two-mb.log")
        let twoMBData = Data(repeating: 0x53, count: 2 * 1024 * 1024)
        try twoMBData.write(to: twoMBFile)

        let mockSSH = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-head.sh",
            body: """
                #!/bin/sh
                printf '%s' "${SSH_ASKPASS:-}" > '\(askpassRecord.path)'
                last=""
                for arg in "$@"; do
                    last="$arg"
                done
                printf '%s' "$last" > '\(remoteCmdRecord.path)'
                bytes=$(printf '%s' "$last" | awk '{print $3}')
                printf '%s' "$bytes" > '\(bytesWrittenRecord.path)'
                head -c "$bytes" -- '\(twoMBFile.path)'
                """
        )

        let config = ServerConnectionConfig(
            name: "Test SFTP",
            kind: .sftp,
            host: "10.0.0.42",
            port: 22,
            username: "ops"
        )
        let maxBytes = SearchService.remoteContentSearchMaxBytes
        let beforeTempDirs = Self.listTempSearchPayloadDirs()

        let prefixData = try await NetworkService.readSFTPPrefixUsingExecutable(
            config: config,
            remotePath: "/srv/logs/two-mb.log",
            maxBytes: maxBytes,
            password: "secret",
            timeoutSeconds: 10,
            executableURL: mockSSH
        ).get()

        let afterTempDirs = Self.listTempSearchPayloadDirs()
        #expect(prefixData.count == maxBytes)
        #expect(afterTempDirs.subtracting(beforeTempDirs).isEmpty)

        let recordedCmd = (try String(contentsOf: remoteCmdRecord, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(recordedCmd == "head -c \(maxBytes) -- '/srv/logs/two-mb.log'")

        let recordedBytes = Int((try String(contentsOf: bytesWrittenRecord, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(recordedBytes == maxBytes)

        let recordedAskpass = (try String(contentsOf: askpassRecord, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!recordedAskpass.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: recordedAskpass))

        // SFTP-only server error maps to .shellUnavailable.
        let sftpOnlySSH = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-sftp-only.sh",
            body: """
                #!/bin/sh
                printf '%s\\n' 'This service allows sftp connections only.' >&2
                exit 1
                """
        )
        let sftpOnlyResult = await NetworkService.readSFTPPrefixUsingExecutable(
            config: config,
            remotePath: "/srv/logs/two-mb.log",
            maxBytes: maxBytes,
            timeoutSeconds: 10,
            executableURL: sftpOnlySSH
        )
        let isShellUnavailable: Bool
        if case .failure(.shellUnavailable) = sftpOnlyResult {
            isShellUnavailable = true
        } else {
            isShellUnavailable = false
        }
        #expect(isShellUnavailable)

        // Missing file error maps to .failed (not .shellUnavailable).
        let missingFileSSH = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-missing.sh",
            body: """
                #!/bin/sh
                printf '%s\\n' 'head: /srv/logs/missing.log: No such file or directory' >&2
                exit 1
                """
        )
        let missingResult = await NetworkService.readSFTPPrefixUsingExecutable(
            config: config,
            remotePath: "/srv/logs/missing.log",
            maxBytes: maxBytes,
            timeoutSeconds: 10,
            executableURL: missingFileSSH
        )
        let isRegularFailure: Bool
        if case .failure(.failed) = missingResult {
            isRegularFailure = true
        } else {
            isRegularFailure = false
        }
        #expect(isRegularFailure)
    }

    // MARK: - SFTP-Only Session Caching & Fallback

    @Test("SearchService caches SFTP-only capability per search session and avoids repeated shell probes")
    func sftpOnlySessionCachingAndFallback() async throws {
        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "SFTP-Only Host",
            kind: .sftp,
            host: "sftp-only.example.com",
            port: 22,
            username: "restricted",
            basePath: "/srv"
        )

        let files = (1...5).map { idx in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/log-\(idx).txt"),
                name: "log-\(idx).txt",
                isDirectory: false,
                fileSize: 1024,
                modificationDate: Date(),
                isRemote: true
            )
        }

        let counters = OSAllocatedUnfairLock(initialState: (sshProbes: 0, sftpFallbacks: 0))
        let reader: SearchService.RemoteFileContentReader = { cfg, path, pwd, route, maxBytes, cancel in
            await SearchService.readSFTPPrefixWithSessionFallback(
                config: cfg,
                remotePath: path,
                password: pwd,
                tailscaleRoute: route,
                maxBytes: maxBytes,
                isCancelled: cancel,
                readPrefix: { _, _, _, _, _, _ in
                    counters.withLock { $0.sshProbes += 1 }
                    return .failure(.shellUnavailable("This service allows sftp connections only."))
                },
                downloadFallback: { _, path, _, _, maxBytes, _ in
                    counters.withLock { $0.sftpFallbacks += 1 }
                    let body = path.hasSuffix("log-3.txt") ? "needle found via sftp fallback" : "ordinary log line"
                    return Data(Data(body.utf8).prefix(maxBytes))
                }
            )
        }

        // First search session: only 1 SSH probe executes, then all remaining files use SFTP fallback directly.
        let page1 = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "needle"),
            password: nil,
            maxConcurrency: 1,
            matchContent: true,
            isCancelled: { false },
            listDirectory: { _, path, _, _ in .success(path == "/srv" ? files : []) },
            readRemoteFilePrefix: reader
        ).get()

        #expect(page1.entries.map(\.name) == ["log-3.txt"])
        let firstCounts = counters.withLock { $0 }
        #expect(firstCounts.sshProbes == 1)
        #expect(firstCounts.sftpFallbacks == files.count)

        // Second independent search session starts with a fresh cache and probes once again.
        counters.withLock { $0 = (0, 0) }
        let page2 = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "needle"),
            password: nil,
            maxConcurrency: 1,
            matchContent: true,
            isCancelled: { false },
            listDirectory: { _, path, _, _ in .success(path == "/srv" ? files : []) },
            readRemoteFilePrefix: reader
        ).get()

        #expect(page2.entries.map(\.name) == ["log-3.txt"])
        let secondCounts = counters.withLock { $0 }
        #expect(secondCounts.sshProbes == 1)
        #expect(secondCounts.sftpFallbacks == files.count)
    }

    // MARK: - Subprocess Cancellation During Active Prefix Search

    @Test("Cancelling remote content search terminates active prefix subprocesses promptly and stops queued dispatches")
    func cancellingSearchTerminatesActivePrefixSubprocess() async throws {
        let workDir = try Self.makeTempDir(prefix: "gotoo-cancel-prefix-test")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let authPathRecord = workDir.appendingPathComponent("cancel-auth.txt")
        let slowCurl = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-curl-slow.sh",
            body: """
                #!/bin/sh
                auth=""
                while [ "$#" -gt 0 ]; do
                    case "$1" in
                        -K) auth="$2"; shift 2 ;;
                        *) shift ;;
                    esac
                done
                printf '%s' "$auth" > '\(authPathRecord.path)'
                exec /bin/sleep 15
                """
        )

        let serverID = UUID()
        let config = ServerConnectionConfig(
            id: serverID,
            name: "Slow FTP",
            kind: .ftp,
            host: "slow-ftp.example.com",
            port: 21,
            username: "reader"
        )
        let files = (1...8).map { idx in
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/slow-\(idx).txt"),
                name: "slow-\(idx).txt",
                isDirectory: false,
                fileSize: 2048,
                modificationDate: Date(),
                isRemote: true
            )
        }

        let cancelState = OSAllocatedUnfairLock(initialState: (cancelled: false, dispatched: 0))
        let start = ContinuousClock.now

        let canceller = Task {
            try? await Task.sleep(for: .milliseconds(150))
            cancelState.withLock { $0.cancelled = true }
        }
        defer { canceller.cancel() }

        let page = try await SearchService.searchRemoteDirectoryPage(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "needle"),
            password: "secret",
            maxConcurrency: 2,
            matchContent: true,
            isCancelled: { cancelState.withLock { $0.cancelled } },
            listDirectory: { _, path, _, _ in .success(path == "/srv" ? files : []) },
            readRemoteFilePrefix: { cfg, path, pwd, route, maxBytes, cancel in
                cancelState.withLock { $0.dispatched += 1 }
                let res = await FTPService.readFTPPrefixUsingExecutable(
                    config: cfg,
                    remotePath: path,
                    maxBytes: maxBytes,
                    password: pwd,
                    tailscaleRoute: route,
                    timeoutSeconds: 15,
                    executableURL: slowCurl,
                    isCancelled: cancel
                )
                guard case .success(let data) = res else { return nil }
                return data
            }
        ).get()

        let elapsed = ContinuousClock.now - start
        let dispatched = cancelState.withLock { $0.dispatched }
        #expect(elapsed < .seconds(4))
        #expect(dispatched < files.count)
        #expect(page.entries.isEmpty)

        if let recordedAuthPath = try? String(contentsOf: authPathRecord, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
            !recordedAuthPath.isEmpty
        {
            #expect(!FileManager.default.fileExists(atPath: recordedAuthPath))
        }
    }
}
