import Foundation
import Testing
import os
@testable import GotooCore

@Suite("POSIX SSH Remote Find & Grep Search with SFTP Fallback Tests")
struct RemoteSSHSearchTests {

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

    private static func makeSFTPConfig(
        id: UUID = UUID(),
        host: String = "10.0.0.55",
        username: String = "deploy",
        basePath: String = "/srv"
    ) -> ServerConnectionConfig {
        ServerConnectionConfig(
            id: id,
            name: "Test SFTP Host",
            kind: .sftp,
            host: host,
            port: 22,
            username: username,
            basePath: basePath
        )
    }

    // MARK: - Command Builder Quoting & Injection Prevention

    @Test("buildRemoteFindSearchCommand quotes metacharacters and leading dashes safely and rejects invalid paths")
    func buildRemoteFindSearchCommandQuotingAndValidation() throws {
        let trickyRoot = "/srv/my 'app' dir/$(whoami);`id`"
        let cmd = try NetworkService.buildRemoteFindSearchCommand(
            rootPath: trickyRoot,
            maxDepth: 3,
            limit: 50,
            namePatterns: ["*-exec*", "*my 'report';$(id)`ls`*"]
        ).get()

        let expectedQuotedRoot = QuickLaunchService.shellQuote(trickyRoot)
        #expect(cmd.contains("find -- \(expectedQuotedRoot) -mindepth 1 -maxdepth 4"))
        #expect(cmd.contains("-iname '*-exec*'"))
        #expect(cmd.contains("-iname '*my '\\''report'\\'';$(id)`ls`*'"))
        #expect(cmd.contains("| head -n 51"))

        let dashRootCmd = try NetworkService.buildRemoteFindSearchCommand(
            rootPath: "-leading-dash-root",
            maxDepth: 0,
            limit: 10,
            namePatterns: ["-f"],
            directoriesOnly: true
        ).get()
        #expect(dashRootCmd.contains("find -- '-leading-dash-root' -mindepth 1 -maxdepth 1 -type d -iname '-f'"))
        #expect(dashRootCmd.contains("| head -n 11"))

        for badRoot in ["", "   ", "/srv/../etc", "/srv/bad\npath", "/srv/bad\rpath", "/srv/bad\0path", "/srv/\u{07}bell"] {
            if case .success = NetworkService.buildRemoteFindSearchCommand(rootPath: badRoot, maxDepth: 2, limit: 10) {
                Issue.record("Expected invalid rootPath '\(badRoot)' to be rejected")
            }
        }

        for badPattern in ["bad\npattern", "bad\0pattern", "bad\u{1B}esc"] {
            if case .success = NetworkService.buildRemoteFindSearchCommand(
                rootPath: "/srv",
                maxDepth: 2,
                limit: 10,
                namePatterns: [badPattern]
            ) {
                Issue.record("Expected invalid pattern to be rejected")
            }
        }

        if case .success = NetworkService.buildRemoteFindSearchCommand(rootPath: "/srv", maxDepth: -1, limit: 10) {
            Issue.record("Expected negative maxDepth to be rejected")
        }
        if case .success = NetworkService.buildRemoteFindSearchCommand(rootPath: "/srv", maxDepth: 2, limit: 0) {
            Issue.record("Expected zero limit to be rejected")
        }
    }

    @Test("buildRemoteGrepSearchCommand uses -e and -- with POSIX quoting and rejects injection or control chars")
    func buildRemoteGrepSearchCommandQuotingAndValidation() throws {
        let trickyRoot = "/srv/logs/team 'ops';$(uname)"
        let terms = ["-exec", "-f", "foo 'bar'; `id` $(echo hi)"]
        let cmd = try NetworkService.buildRemoteGrepSearchCommand(
            rootPath: trickyRoot,
            terms: terms,
            maxDepth: 2,
            maxFileSizeBytes: 1_048_576,
            limit: 25
        ).get()

        let expectedQuotedRoot = QuickLaunchService.shellQuote(trickyRoot)
        #expect(cmd.contains("find -- \(expectedQuotedRoot) -mindepth 1 -maxdepth 3 -type f -size -1048577c"))
        #expect(cmd.contains("grep -F -i -n -I"))
        #expect(cmd.contains("-e '-exec'"))
        #expect(cmd.contains("-e '-f'"))
        #expect(cmd.contains("-e 'foo '\\''bar'\\''; `id` $(echo hi)'"))
        #expect(cmd.contains("-- /dev/null {} +"))

        for badRoot in ["", "/var/../etc/passwd", "/var/log\ninjected", "/var/log\0nul"] {
            if case .success = NetworkService.buildRemoteGrepSearchCommand(
                rootPath: badRoot,
                terms: ["needle"],
                maxDepth: 2,
                limit: 10
            ) {
                Issue.record("Expected invalid rootPath to be rejected")
            }
        }

        for badTerms in [[], [""], ["   "], ["line1\nline2"], ["has\0nul"], ["tab\there"]] {
            if case .success = NetworkService.buildRemoteGrepSearchCommand(
                rootPath: "/srv",
                terms: badTerms,
                maxDepth: 2,
                limit: 10
            ) {
                Issue.record("Expected invalid terms \(badTerms) to be rejected")
            }
        }
    }

    // MARK: - GNU, BSD, and BusyBox Output Parsing

    @Test("parseRemoteFindSearchOutput parses GNU -printf, BSD find -ls, and BusyBox ls -ld outputs with spaces and colons")
    func parseFindOutputsAcrossVariants() throws {
        let serverID = UUID()
        let config = Self.makeSFTPConfig(id: serverID)

        // 1. GNU find -printf '%y\t%s\t%T@\t%p\n'
        let gnuOutput = """
            d\t4096\t1700000000.5\t/srv/sub dir
            f\t2048\t1700000100.25\t/srv/sub dir/my report:v1.pdf
            l\t16\t1700000200\t/srv/latest:link
            f\t512\t1700000300\t/srv/.hidden file.txt
            """
        let gnuEntries = NetworkService.parseRemoteFindSearchOutput(gnuOutput, config: config, rootPath: "/srv")
        #expect(gnuEntries.count == 4)

        let gnuReport = try #require(gnuEntries.first { $0.name == "my report:v1.pdf" })
        #expect(gnuReport.isRemote == true)
        #expect(gnuReport.isDirectory == false)
        #expect(gnuReport.fileSize == 2048)
        #expect(gnuReport.modificationDate != nil)
        let parsedReportLoc = try #require(RemoteLocationURL.parse(gnuReport.url))
        #expect(parsedReportLoc.serverID == serverID)
        #expect(parsedReportLoc.remotePath == "/srv/sub dir/my report:v1.pdf")

        let gnuDir = try #require(gnuEntries.first { $0.name == "sub dir" })
        #expect(gnuDir.isDirectory == true)
        #expect(gnuDir.fileSize == nil)

        let gnuHidden = try #require(gnuEntries.first { $0.name == ".hidden file.txt" })
        #expect(gnuHidden.isHidden == true)

        // 2. BSD / macOS `find -ls` (leading inode and block columns)
        let bsdOutput = """
            123456        8 -rw-r--r--    1 alice  staff       4096 Nov 14 12:34 /srv/docs/bsd report:2025.md
            123457        0 drwxr-xr-x    2 alice  staff         64 Nov 14  2024 /srv/docs/sub folder
            123458        0 lrwxr-xr-x    1 alice  staff         11 Nov 14 12:34 /srv/docs/alias:file -> target.md
            """
        let bsdEntries = NetworkService.parseRemoteFindSearchOutput(bsdOutput, config: config, rootPath: "/srv")
        #expect(bsdEntries.count == 3)

        let bsdFile = try #require(bsdEntries.first { $0.name == "bsd report:2025.md" })
        #expect(bsdFile.fileSize == 4096)
        #expect(bsdFile.ownerName == "alice")
        #expect(bsdFile.groupName == "staff")
        #expect(RemoteLocationURL.parse(bsdFile.url)?.remotePath == "/srv/docs/bsd report:2025.md")

        let bsdLink = try #require(bsdEntries.first { $0.name == "alias:file" })
        #expect(bsdLink.isSymlink == true)
        #expect(bsdLink.symlinkTarget == "target.md")

        // 3. BusyBox `ls -ld` (standard & ISO date) + plain path fallback
        let busyBoxOutput = """
            -rw-r--r-- 1 root root 1024 2025-01-15 08:30:45 /srv/busybox/app:config v2.yaml
            drwxr-xr-x 2 root root 4096 Jan 15 08:30 /srv/busybox/empty dir
            /srv/busybox/plain path:only.log
            """
        let busyBoxEntries = NetworkService.parseRemoteFindSearchOutput(busyBoxOutput, config: config, rootPath: "/srv")
        #expect(busyBoxEntries.count == 3)

        let busyYaml = try #require(busyBoxEntries.first { $0.name == "app:config v2.yaml" })
        #expect(busyYaml.fileSize == 1024)
        #expect(busyYaml.modificationDate != nil)
        #expect(RemoteLocationURL.parse(busyYaml.url)?.remotePath == "/srv/busybox/app:config v2.yaml")

        let busyPlain = try #require(busyBoxEntries.first { $0.name == "plain path:only.log" })
        #expect(busyPlain.isDirectory == false)
        #expect(RemoteLocationURL.parse(busyPlain.url)?.remotePath == "/srv/busybox/plain path:only.log")
    }

    @Test("parseRemoteGrepSearchOutput parses GNU, BSD, and BusyBox grep lines with spaces and colons")
    func parseGrepOutputsWithSpacesAndColons() throws {
        let grepOutput = """
            /srv/sub dir/my report:v1.txt:42:status: invoice:2025 approved
            /srv/a:b/config.yaml:7:endpoint: https://example.com:8443/invoice
            /dev/null:1:ignored
            """
        let matches = NetworkService.parseRemoteGrepSearchOutput(grepOutput, rootPath: "/srv")
        #expect(matches.count == 2)

        #expect(matches[0].remotePath == "/srv/sub dir/my report:v1.txt")
        #expect(matches[0].lineNumber == 42)
        #expect(matches[0].lineText == "status: invoice:2025 approved")

        #expect(matches[1].remotePath == "/srv/a:b/config.yaml")
        #expect(matches[1].lineNumber == 7)
        #expect(matches[1].lineText == "endpoint: https://example.com:8443/invoice")

        let snippet = try #require(
            SearchContentSnippetExtractor.makeSnippet(from: matches[0].lineText, terms: ["invoice"])
        )
        #expect(snippet.text.localizedCaseInsensitiveContains("invoice"))
        #expect(snippet.matchedTerm.lowercased() == "invoice")
    }

    // MARK: - Limit + 1 Truncation & Client-Side SearchQuery Filtering

    @Test("executeRemoteSSHSearch detects limit + 1 truncation while enforcing full client-side SearchQuery accuracy")
    func limitPlusOneTruncationAndClientSideQueryFiltering() async throws {
        let serverID = UUID()
        let config = Self.makeSFTPConfig(id: serverID)
        let nowEpoch = Int(Date().timeIntervalSince1970)
        let oldEpoch = Int(Date().addingTimeInterval(-60 * 86_400).timeIntervalSince1970)

        let findOutput = """
            f\t5000\t\(nowEpoch)\t/srv/report-alpha.txt
            f\t6000\t\(nowEpoch)\t/srv/report-beta.txt
            f\t7000\t\(nowEpoch)\t/srv/report-gamma.txt
            f\t9000\t\(nowEpoch)\t/srv/report-excluded.txt
            f\t200\t\(nowEpoch)\t/srv/report-small.txt
            f\t8000\t\(oldEpoch)\t/srv/report-old.txt
            """

        // 1. Query with negation, ext:, size:, and modified: filters + limit = 2 -> 3 matching records triggers limit + 1 truncation.
        let query = SearchQuery(rawQuery: "report -excluded ext:txt size:>1KB modified:7d")
        let page = try await SearchService.executeRemoteSSHSearch(
            config: config,
            rootPath: "/srv",
            query: query,
            password: nil,
            tailscaleRoute: nil,
            maxDepth: 4,
            limit: 2,
            matchContent: false,
            isCancelled: { false },
            runCommand: { _, _, _, _, _, _, _, _ in
                .success(NetworkService.RemoteSSHSearchCommandOutput(stdout: Data(findOutput.utf8)))
            }
        ).get()

        #expect(page.entries.map(\.name) == ["report-alpha.txt", "report-beta.txt"])
        #expect(page.reachedLimit == true)
        #expect(page.isTruncated == true)

        // 2. Same output with limit = 5 -> exactly 3 entries match, no truncation.
        let fullPage = try await SearchService.executeRemoteSSHSearch(
            config: config,
            rootPath: "/srv",
            query: query,
            password: nil,
            tailscaleRoute: nil,
            maxDepth: 4,
            limit: 5,
            matchContent: false,
            isCancelled: { false },
            runCommand: { _, _, _, _, _, _, _, _ in
                .success(NetworkService.RemoteSSHSearchCommandOutput(stdout: Data(findOutput.utf8)))
            }
        ).get()

        #expect(fullPage.entries.map(\.name) == ["report-alpha.txt", "report-beta.txt", "report-gamma.txt"])
        #expect(fullPage.reachedLimit == false)
        #expect(fullPage.isTruncated == false)

        // 3. Content search combines filename hits + grep content hits with snippets and respects limit + 1.
        let grepOutput = """
            /srv/notes:2025.md:3:Final invoice summary for Q4
            /srv/changelog.txt:12:Added invoice export
            /srv/extra.txt:1:Another invoice match
            """
        let contentPage = try await SearchService.executeRemoteSSHSearch(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "invoice"),
            password: nil,
            tailscaleRoute: nil,
            maxDepth: 4,
            limit: 2,
            matchContent: true,
            isCancelled: { false },
            runCommand: { _, _, _, _, _, _, allowGrepNoMatch, _ in
                if allowGrepNoMatch {
                    return .success(NetworkService.RemoteSSHSearchCommandOutput(stdout: Data(grepOutput.utf8)))
                }
                return .success(NetworkService.RemoteSSHSearchCommandOutput(stdout: Data()))
            }
        ).get()

        #expect(contentPage.entries.count == 2)
        #expect(contentPage.entries.map(\.name) == ["notes:2025.md", "changelog.txt"])
        #expect(contentPage.reachedLimit == true)
        #expect(contentPage.isTruncated == true)
        let firstURL = RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/notes:2025.md")
        let snippet = try #require(contentPage.contentSnippets[firstURL])
        #expect(snippet.text.localizedCaseInsensitiveContains("invoice"))
    }

    // MARK: - Error Classification, Stale ControlMaster Retry, & Session Fallback

    @Test("runSSHRemoteSearchUsingExecutable classifies shellUnavailable, exit 127, command not found, and retries stale ControlMaster once")
    func runnerErrorClassificationAndStaleSocketRetry() async throws {
        let workDir = try Self.makeTempDir(prefix: "gotoo-ssh-search-runner")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let config = Self.makeSFTPConfig()

        // 1. SFTP-only server -> .shellUnavailable
        let sftpOnlyScript = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-sftp-only.sh",
            body: """
                #!/bin/sh
                printf '%s\\n' 'This service allows sftp connections only.' >&2
                exit 1
                """
        )
        let sftpOnlyRes = await NetworkService.runSSHRemoteSearchUsingExecutable(
            config: config,
            remoteCommand: "find -- '/srv'",
            executableURL: sftpOnlyScript
        )
        if case .failure(.shellUnavailable) = sftpOnlyRes {
            // Expected
        } else {
            Issue.record("Expected .shellUnavailable for SFTP-only error, got \(sftpOnlyRes)")
        }

        // 2. Exit code 127 -> .shellUnavailable
        let exit127Script = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-127.sh",
            body: """
                #!/bin/sh
                printf '%s\\n' 'sh: 1: find: not found' >&2
                exit 127
                """
        )
        let exit127Res = await NetworkService.runSSHRemoteSearchUsingExecutable(
            config: config,
            remoteCommand: "find -- '/srv'",
            executableURL: exit127Script
        )
        if case .failure(.shellUnavailable) = exit127Res {
            // Expected
        } else {
            Issue.record("Expected .shellUnavailable for exit 127, got \(exit127Res)")
        }

        // 3. command not found even with exit code 1 -> .shellUnavailable
        let cmdNotFoundScript = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-notfound.sh",
            body: """
                #!/bin/sh
                printf '%s\\n' 'bash: grep: command not found' >&2
                exit 1
                """
        )
        let cmdNotFoundRes = await NetworkService.runSSHRemoteSearchUsingExecutable(
            config: config,
            remoteCommand: "grep -F -e 'x'",
            executableURL: cmdNotFoundScript
        )
        if case .failure(.shellUnavailable) = cmdNotFoundRes {
            // Expected
        } else {
            Issue.record("Expected .shellUnavailable for command not found, got \(cmdNotFoundRes)")
        }

        // 4. Stale ControlMaster socket triggers eviction and exactly one retry.
        let counterFile = workDir.appendingPathComponent("attempt-count.txt")
        let staleRetryScript = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-stale-retry.sh",
            body: """
                #!/bin/sh
                count=0
                if [ -f '\(counterFile.path)' ]; then
                    count=$(cat '\(counterFile.path)')
                fi
                count=$((count + 1))
                printf '%s' "$count" > '\(counterFile.path)'
                if [ "$count" -eq 1 ]; then
                    printf '%s\\n' 'Control socket connect(/tmp/stale.sock): Connection refused' >&2
                    exit 255
                fi
                printf 'f\\t128\\t1700000000\\t/srv/recovered.txt\\n'
                exit 0
                """
        )
        let retryOutput = try await NetworkService.runSSHRemoteSearchUsingExecutable(
            config: config,
            remoteCommand: "find -- '/srv'",
            executableURL: staleRetryScript
        ).get()
        let attempts = Int((try String(contentsOf: counterFile, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(attempts == 2)
        #expect(String(data: retryOutput.stdout, encoding: .utf8)?.contains("/srv/recovered.txt") == true)
    }

    @Test("shellUnavailable triggers automatic SFTP fallback and caches host in SFTPPrefixSearchSessionState across pages")
    func fallbackToSFTPAndSessionStateCaching() async throws {
        let serverID = UUID()
        let config = Self.makeSFTPConfig(id: serverID, host: "chroot.example.com")
        let hostKey = SearchService.sftpHostSessionKey(for: config)

        let files = [
            FileEntry(
                url: RemoteLocationURL.make(serverID: serverID, remotePath: "/srv/report.txt"),
                name: "report.txt",
                isDirectory: false,
                fileSize: 512,
                modificationDate: Date(),
                isRemote: true
            ),
        ]

        let sessionState = SearchService.SFTPPrefixSearchSessionState()
        let counts = OSAllocatedUnfairLock(initialState: (sshCalls: 0, listCalls: 0, contentCalls: 0))

        let runPage: () async throws -> SearchResultPage = {
            try await SearchService.$activeRemoteContentSearchSession.withValue(sessionState) {
                try await SearchService.searchRemoteDirectoryPageWithSSHOverride(
                    config: config,
                    rootPath: "/srv",
                    query: SearchQuery(rawQuery: "needle"),
                    password: nil,
                    maxDepth: 2,
                    limit: 50,
                    matchContent: true,
                    isCancelled: { false },
                    listDirectory: { _, path, _, _ in
                        counts.withLock { $0.listCalls += 1 }
                        return .success(path == "/srv" ? files : [])
                    },
                    readRemoteFilePrefix: { _, _, _, _, _, _ in
                        counts.withLock { $0.contentCalls += 1 }
                        return Data("matched needle inside sftp fallback".utf8)
                    },
                    sshSearch: { _, _, _, _, _, _, _, _, _ in
                        counts.withLock { $0.sshCalls += 1 }
                        return .failure(.shellUnavailable("This service allows sftp connections only."))
                    }
                ).get()
            }
        }

        // Page 1: SSH search fails with shellUnavailable -> marks sessionState -> falls back to listSFTP + readSFTPPrefix.
        let page1 = try await runPage()
        #expect(page1.entries.map(\.name) == ["report.txt"])
        #expect(page1.contentSnippets[files[0].url] != nil)
        #expect(sessionState.isSSHSearchUnavailableHost(hostKey) == true)
        #expect(sessionState.isSFTPOnlyHost(hostKey) == true)
        let afterPage1 = counts.withLock { $0 }
        #expect(afterPage1.sshCalls == 1)
        #expect(afterPage1.listCalls == 1)
        #expect(afterPage1.contentCalls == 1)

        // Page 2 in the same session: skips SSH search completely and goes straight to SFTP fallback.
        let page2 = try await runPage()
        #expect(page2.entries.map(\.name) == ["report.txt"])
        let afterPage2 = counts.withLock { $0 }
        #expect(afterPage2.sshCalls == 1)
        #expect(afterPage2.listCalls == 2)
        #expect(afterPage2.contentCalls == 2)
    }

    // MARK: - Prompt Cancellation

    @Test("isCancelled terminates active SSH search subprocess promptly and returns cleanly without error")
    func cancellationTerminatesSSHSearchPromptly() async throws {
        let workDir = try Self.makeTempDir(prefix: "gotoo-ssh-search-cancel")
        defer { try? FileManager.default.removeItem(at: workDir) }

        let slowSSH = try Self.makeExecutableScript(
            in: workDir,
            name: "mock-ssh-slow.sh",
            body: """
                #!/bin/sh
                exec /bin/sleep 15
                """
        )

        let config = Self.makeSFTPConfig(host: "slow-ssh.example.com")
        let cancelledFlag = OSAllocatedUnfairLock(initialState: false)
        let start = ContinuousClock.now

        let canceller = Task {
            try? await Task.sleep(for: .milliseconds(150))
            cancelledFlag.withLock { $0 = true }
        }
        defer { canceller.cancel() }

        let result = await SearchService.searchRemoteDirectoryPageWithSSHOverride(
            config: config,
            rootPath: "/srv",
            query: SearchQuery(rawQuery: "needle"),
            password: nil,
            maxDepth: 4,
            limit: 100,
            matchContent: false,
            isCancelled: { cancelledFlag.withLock { $0 } },
            listDirectory: { _, _, _, _ in
                Issue.record("Should not fall back to listDirectory when SSH search is cancelled")
                return .success([])
            },
            sshSearch: { cfg, root, q, pwd, route, depth, lim, content, cancel in
                await SearchService.executeRemoteSSHSearch(
                    config: cfg,
                    rootPath: root,
                    query: q,
                    password: pwd,
                    tailscaleRoute: route,
                    maxDepth: depth,
                    limit: lim,
                    matchContent: content,
                    isCancelled: cancel,
                    runCommand: { c, cmd, p, r, maxB, timeout, allowNoMatch, isC in
                        await NetworkService.runSSHRemoteSearchUsingExecutable(
                            config: c,
                            remoteCommand: cmd,
                            password: p,
                            tailscaleRoute: r,
                            maxStdoutBytes: maxB,
                            timeoutSeconds: timeout,
                            allowGrepNoMatchExitCode: allowNoMatch,
                            executableURL: slowSSH,
                            isCancelled: isC
                        )
                    }
                )
            }
        )

        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(4))
        let page = try result.get()
        #expect(page.entries.isEmpty)
        #expect(page.isTruncated == false)
    }
}
