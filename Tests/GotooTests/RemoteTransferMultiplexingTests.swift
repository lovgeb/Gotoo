import Darwin
import Foundation
import Testing
@testable import GotooCore

@Suite("Remote Transfer Multiplexing, PTY Progress, Symlinks, Recursive Upload & FTP")
struct RemoteTransferMultiplexingTests {

    private func makeTempDir(_ prefix: String = "gotoo-remote-test") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. SSHControlMasterPool

    @Test("SSHControlMasterPool creates 0700 socket directory, keeps path under 104 bytes, and injects ControlMaster flags")
    func controlMasterPoolSocketPathAndArgs() throws {
        let tempBase = "/tmp/gt-test-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: tempBase) }

        let pool = SSHControlMasterPool(baseDirectoryPath: tempBase)
        let config = ServerConnectionConfig(
            name: "Prod Box",
            kind: .sftp,
            host: "very-long-hostname-for-control-socket-testing.internal.example.com",
            port: 2222,
            username: "deploy-automation-user",
            basePath: "/var/www",
            sshIdentityFile: "/Users/tester/.ssh/id_ed25519_prod",
            proxyJump: "bastion.example.com"
        )
        let route = TailscaleDialRoute(
            helperPath: "/Applications/Gotoo.app/Contents/Helpers/gotoo-tsnet",
            socketPath: "/tmp/gotoo-tsnet.sock",
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 51234
        )

        let sock1 = try #require(
            pool.controlSocketPath(for: config, targetSpec: "deploy-automation-user@very-long-hostname", tailscaleRoute: route)
        )
        let sock2 = try #require(
            pool.controlSocketPath(for: config, targetSpec: "deploy-automation-user@very-long-hostname", tailscaleRoute: route)
        )

        #expect(sock1 == sock2)
        #expect(sock1.utf8.count <= SSHControlMasterPool.maxUnixSocketPathBytes)
        #expect(sock1.utf8.count < 104)
        #expect(pool.trackedSocketCount == 1)

        let attrs = try FileManager.default.attributesOfItem(atPath: tempBase)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)

        let builtArgs = try NetworkService.buildSFTPArguments(
            for: config,
            usePasswordAuth: false,
            tailscaleRoute: route,
            controlSocketPath: sock1
        ).get()
        #expect(builtArgs.contains("ControlMaster=auto"))
        #expect(builtArgs.contains("ControlPersist=300"))
        #expect(builtArgs.contains("ControlPath=\(sock1)"))
        #expect(builtArgs.contains("StrictHostKeyChecking=accept-new"))

        let legacyArgs = try NetworkService.buildSFTPArguments(for: config, usePasswordAuth: false).get()
        #expect(!legacyArgs.contains("ControlMaster=auto"))

        pool.closeConnection(forServerID: config.id)
        #expect(pool.trackedSocketCount == 0)
    }

    @Test("SSHControlMasterPool detects stale control socket errors and clears all tracked sockets")
    func controlMasterStaleDetectionAndCloseAll() {
        #expect(SSHControlMasterPool.isStaleControlSocketError("Control socket connect(/tmp/gt-ssh/c-abc.sock): Connection refused"))
        #expect(SSHControlMasterPool.isStaleControlSocketError("mux_client_request_session: read from master failed: Broken pipe"))
        #expect(!SSHControlMasterPool.isStaleControlSocketError("Permission denied (publickey)."))

        let tempBase = "/tmp/gt-test-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: tempBase) }
        let pool = SSHControlMasterPool(baseDirectoryPath: tempBase)
        let cfg1 = ServerConnectionConfig(name: "A", kind: .sftp, host: "a.example.com", port: 22, username: "u1")
        let cfg2 = ServerConnectionConfig(name: "B", kind: .sftp, host: "b.example.com", port: 22, username: "u2")
        _ = pool.controlSocketPath(for: cfg1, targetSpec: "u1@a.example.com")
        _ = pool.controlSocketPath(for: cfg2, targetSpec: "u2@b.example.com")
        #expect(pool.trackedSocketCount == 2)
        pool.closeAll()
        #expect(pool.trackedSocketCount == 0)
    }

    @Test("SSHControlMasterPool rejects symlink baseDirectoryPath without modifying target permissions")
    func controlMasterPoolRejectsSymlinkDirectory() throws {
        let root = try makeTempDir("gotoo-cm-symlink")
        defer { try? FileManager.default.removeItem(at: root) }

        let targetDir = root.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetDir.path)

        let symlinkURL = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetDir)

        let config = ServerConnectionConfig(name: "SymlinkTest", kind: .sftp, host: "example.com", port: 22, username: "alice")

        let pool = SSHControlMasterPool(baseDirectoryPath: symlinkURL.path)
        #expect(pool.controlSocketPath(for: config, targetSpec: "alice@example.com") == nil)
        #expect(pool.trackedSocketCount == 0)

        let trailingSlashPool = SSHControlMasterPool(baseDirectoryPath: symlinkURL.path + "/")
        #expect(trailingSlashPool.controlSocketPath(for: config, targetSpec: "alice@example.com") == nil)
        #expect(trailingSlashPool.trackedSocketCount == 0)

        let targetAttrs = try FileManager.default.attributesOfItem(atPath: targetDir.path)
        let targetPerms = (targetAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(targetPerms == 0o755)
    }

    @Test("SSHControlMasterPool rejects directory with permissions wider than 0700")
    func controlMasterPoolRejectsWidePermissions() throws {
        let root = try makeTempDir("gotoo-cm-perms")
        defer { try? FileManager.default.removeItem(at: root) }

        let wideDir = root.appendingPathComponent("wide", isDirectory: true)
        try FileManager.default.createDirectory(at: wideDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wideDir.path)

        let config = ServerConnectionConfig(name: "PermsTest", kind: .sftp, host: "example.com", port: 22, username: "alice")
        let pool = SSHControlMasterPool(baseDirectoryPath: wideDir.path)

        #expect(pool.controlSocketPath(for: config, targetSpec: "alice@example.com") == nil)
        #expect(pool.trackedSocketCount == 0)

        let attrs = try FileManager.default.attributesOfItem(atPath: wideDir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o755)
    }

    @Test("SSHControlMasterPool uses verified 0700 default directory within 103 bytes and rejects overly long custom paths")
    func controlMasterPoolDefaultDirectoryAndPathLengthLimit() throws {
        let defaultPool = SSHControlMasterPool()
        defer {
            defaultPool.closeAll()
            if !defaultPool.socketDirectoryPath.isEmpty {
                try? FileManager.default.removeItem(atPath: defaultPool.socketDirectoryPath)
            }
        }

        let config = ServerConnectionConfig(name: "LengthTest", kind: .sftp, host: "example.com", port: 22, username: "alice")
        let defaultSock = try #require(defaultPool.controlSocketPath(for: config, targetSpec: "alice@example.com"))
        #expect(defaultSock.utf8.count <= SSHControlMasterPool.maxUnixSocketPathBytes)
        #expect(defaultPool.socketDirectoryPath != "/tmp/gt-ssh-\(getuid())")

        var st = stat()
        #expect(Darwin.lstat(defaultPool.socketDirectoryPath, &st) == 0)
        #expect((st.st_mode & S_IFMT) == S_IFDIR)
        #expect(st.st_uid == Darwin.getuid())
        #expect((st.st_mode & 0o777) == 0o700)

        let overlyLongBase = "/tmp/" + String(repeating: "a", count: 80)
        let longPool = SSHControlMasterPool(baseDirectoryPath: overlyLongBase)
        #expect(longPool.controlSocketPath(for: config, targetSpec: "alice@example.com") == nil)
        #expect(longPool.trackedSocketCount == 0)
    }

    // MARK: - 2. TransferInactivityWatchdog

    @Test("TransferInactivityWatchdog resets on byte progress and never times out while paused")
    func inactivityWatchdogBehavior() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let watchdog = TransferInactivityWatchdog(inactivityTimeout: 60, startedAt: start)

        #expect(!watchdog.hasTimedOut(at: start.addingTimeInterval(59)))
        #expect(watchdog.hasTimedOut(at: start.addingTimeInterval(60)))

        // Recording new bytes resets inactivity timer
        watchdog.recordBytes(1_048_576, at: start.addingTimeInterval(55))
        #expect(!watchdog.hasTimedOut(at: start.addingTimeInterval(110)))
        #expect(watchdog.hasTimedOut(at: start.addingTimeInterval(115)))

        // Pausing for > 5 minutes must never trigger a timeout
        watchdog.pause(at: start.addingTimeInterval(100))
        #expect(!watchdog.hasTimedOut(at: start.addingTimeInterval(100 + 600)))

        // Resuming resets the inactivity baseline to resume time
        let resumeAt = start.addingTimeInterval(100 + 600)
        watchdog.resume(at: resumeAt)
        #expect(!watchdog.hasTimedOut(at: resumeAt.addingTimeInterval(30)))
        #expect(watchdog.hasTimedOut(at: resumeAt.addingTimeInterval(61)))
    }

    // MARK: - 3. SFTPProgressParser

    @Test("SFTPProgressParser strips ANSI codes and parses human byte sizes and latest PTY progress sample")
    func sftpProgressParserSamples() {
        #expect(SFTPProgressParser.parseHumanByteSize("512B") == 512)
        #expect(SFTPProgressParser.parseHumanByteSize("2KB") == 2_048)
        #expect(SFTPProgressParser.parseHumanByteSize("1.5MB") == 1_572_864)
        #expect(SFTPProgressParser.parseHumanByteSize("1GB") == 1_073_741_824)
        #expect(SFTPProgressParser.parseHumanByteSize("4096") == 4_096)

        let chunk = "\u{1B}[Karchive.tar.gz   25%   64MB  10.0MB/s   00:19 ETA\rarchive.tar.gz   50%  128MB  12.4MB/s   00:10 ETA\r"
        let sample = SFTPProgressParser.parseLatestSample(from: chunk, knownTotalBytes: 256 * 1024 * 1024)
        #expect(sample != nil)
        #expect(sample?.fraction == 0.5)
        #expect(sample?.transferredBytes == Int64(128 * 1024 * 1024))
        #expect(sample?.estimatedTotalBytes == Int64(256 * 1024 * 1024))
    }

    // MARK: - 4. SFTP Symlink Directory Probing & Listing

    @Test("SFTPSymlinkProbe and parseSFTPLongListing classify symlinked directories as directories while keeping isSymlink")
    func sftpSymlinkDirectoryClassification() {
        let config = ServerConnectionConfig(name: "Linux", kind: .sftp, host: "linux.example.com", port: 22, username: "dev")
        let lsOutput = """
            drwxr-xr-x    2 dev dev      4096 Jan 10 12:00 real-dir
            lrwxrwxrwx    1 dev dev        14 Jan 10 12:01 linked-dir -> /data/releases
            lrwxrwxrwx    1 dev dev        12 Jan 10 12:02 linked-file -> /etc/hosts
            -rw-r--r--    1 dev dev       512 Jan 10 12:03 readme.txt
            """

        let initial = NetworkService.parseSFTPLongListing(lsOutput, config: config, parentPath: "/srv")
        let symlinks = initial.filter(\.isSymlink).map(\.name)
        #expect(Set(symlinks) == Set(["linked-dir", "linked-file"]))

        let plan = SFTPSymlinkProbe.buildProbeCommands(parentPath: "/srv", symlinkNames: symlinks)
        #expect(plan.commands.count == 2)
        #expect(plan.commands.contains("ls -d \"/srv/linked-dir/.\""))
        #expect(plan.commands.contains("ls -d \"/srv/linked-file/.\""))

        let probeStdout = """
            sftp> ls -d "/srv/linked-dir/."
            /srv/linked-dir/.
            sftp> ls -d "/srv/linked-file/."
            """
        let dirSymlinks = SFTPSymlinkProbe.parseDirectorySymlinkNames(from: probeStdout, probePathByName: plan.probePathByName)
        #expect(dirSymlinks == Set(["linked-dir"]))

        let resolved = NetworkService.parseSFTPLongListing(
            lsOutput,
            config: config,
            parentPath: "/srv",
            directorySymlinkNames: dirSymlinks
        )
        let linkedDir = resolved.first { $0.name == "linked-dir" }
        let linkedFile = resolved.first { $0.name == "linked-file" }
        #expect(linkedDir?.isDirectory == true)
        #expect(linkedDir?.isSymlink == true)
        #expect(linkedFile?.isDirectory == false)
        #expect(linkedFile?.isSymlink == true)
    }

    // MARK: - 5. Recursive Local Directory Upload Planner (WebDAV / FTP)

    @Test("LocalDirectoryUploadPlanner walks nested directories top-down, sums exact bytes, and skips symlinks")
    func localDirectoryUploadPlannerNestedTree() throws {
        let root = try makeTempDir("gotoo-upload-plan")
        defer { try? FileManager.default.removeItem(at: root) }

        let folder = root.appendingPathComponent("project", isDirectory: true)
        let nested = folder.appendingPathComponent("src/nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)

        let fileA = folder.appendingPathComponent("a.txt")
        let fileB = nested.appendingPathComponent("b.bin")
        try Data(repeating: 0x41, count: 120).write(to: fileA)
        try Data(repeating: 0x42, count: 380).write(to: fileB)

        // Create a symlink inside the directory to ensure planner skips it and avoids loops
        let loopLink = folder.appendingPathComponent("loop-link")
        try FileManager.default.createSymbolicLink(at: loopLink, withDestinationURL: folder)

        let plan = try LocalDirectoryUploadPlanner.plan(localURL: folder, remoteRootPath: "/uploads/project").get()
        #expect(plan.directories == ["/uploads/project", "/uploads/project/src", "/uploads/project/src/nested"])
        #expect(plan.files.count == 2)
        #expect(plan.files.map(\.remotePath) == ["/uploads/project/a.txt", "/uploads/project/src/nested/b.bin"])
        #expect(plan.totalBytes == 500)
    }

    // MARK: - 6. In-App FTP / FTPS Backend

    @Test("FTPService builds FTP, explicit FTPS, and implicit FTPS URLs and secure curl arguments")
    func ftpURLAndCurlArguments() throws {
        let plainFTP = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", port: 21, username: "alice", useTLS: false)
        let plainURL = FTPService.buildFTPURL(config: plainFTP, remotePath: "/pub/docs", ensureTrailingSlash: true)
        #expect(plainURL?.absoluteString == "ftp://ftp.example.com/pub/docs/")

        let explicitFTPS = ServerConnectionConfig(
            name: "FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 21,
            username: "alice",
            useTLS: true,
            allowInsecureTLS: true
        )
        #expect(FTPService.buildFTPURL(config: explicitFTPS, remotePath: "/pub")?.absoluteString == "ftp://ftps.example.com/pub")

        let implicitFTPS = ServerConnectionConfig(
            name: "Implicit FTPS",
            kind: .ftp,
            host: "ftps.example.com",
            port: 990,
            username: "alice",
            useTLS: true
        )
        #expect(FTPService.buildFTPURL(config: implicitFTPS, remotePath: "/pub")?.absoluteString == "ftps://ftps.example.com/pub")
        #expect(implicitFTPS.displayURL == "ftps://ftps.example.com:990/")

        let route = TailscaleDialRoute(
            helperPath: "/usr/local/bin/gotoo-tsnet",
            socketPath: "/tmp/ts.sock",
            socksProxyHost: "127.0.0.1",
            socksProxyPort: 1080
        )
        let args = try FTPService.buildCurlFTPArguments(
            config: explicitFTPS,
            remotePath: "/pub/file.zip",
            operation: .download(localPath: "/tmp/file.zip", resume: true),
            authConfigPath: "/tmp/gotoo-ftp-auth.cfg",
            tailscaleRoute: route
        ).get()
        #expect(args.contains("--ssl-reqd"))
        #expect(args.contains("--insecure"))
        #expect(args.contains("--socks5-hostname"))
        #expect(args.contains("127.0.0.1:1080"))
        #expect(args.contains("-K"))
        #expect(args.contains("/tmp/gotoo-ftp-auth.cfg"))
        #expect(args.contains("-C"))
        #expect(args.contains("-"))
        #expect(!args.contains("-u"))
        #expect(!args.contains("--user"))

        // Path traversal must be rejected
        if case .success = FTPService.validateFTPRemotePath("/pub/../secret") {
            Issue.record("Expected FTP path traversal to be rejected")
        }
    }

    @Test("FTPService parses both Unix and DOS LIST outputs and curl progress lines")
    func ftpListingAndCurlProgressParsing() {
        let cfg = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", port: 21, username: "alice")
        let unixOutput = """
            total 16
            drwxr-xr-x 2 alice staff 4096 Mar 15 10:30 Photos
            -rw-r--r-- 1 alice staff 2048 Mar 15 2024 report.pdf
            lrwxrwxrwx 1 alice staff   11 Mar 15 10:31 latest -> report.pdf
            """
        let unixEntries = FTPService.parseFTPListing(unixOutput, config: cfg, parentPath: "/home")
        #expect(unixEntries.count == 3)
        #expect(unixEntries[0].name == "Photos")
        #expect(unixEntries[0].isDirectory == true)
        #expect(unixEntries.first(where: { $0.name == "report.pdf" })?.fileSize == 2048)
        #expect(unixEntries.first(where: { $0.name == "latest" })?.isSymlink == true)

        let dosOutput = """
            03-15-24  10:30AM       <DIR>          Archive
            03-15-24  10:35AM                 4096 notes.txt
            """
        let dosEntries = FTPService.parseFTPListing(dosOutput, config: cfg, parentPath: "/")
        #expect(dosEntries.count == 2)
        #expect(dosEntries[0].name == "Archive")
        #expect(dosEntries[0].isDirectory == true)
        #expect(dosEntries[1].name == "notes.txt")
        #expect(dosEntries[1].fileSize == 4096)

        let curlDownloadLine = " 42  100M   42 42.0M    0     0  10.5M      0  0:00:09  0:00:04  0:00:05 10.5M"
        let dlSample = FTPService.parseCurlProgress(from: curlDownloadLine, isUpload: false)
        #expect(dlSample != nil)
        #expect((dlSample?.fraction ?? 0) > 0.41 && (dlSample?.fraction ?? 0) < 0.43)

        let curlUploadLine = " 50  200M    0     0   50  100M      0  20.0M  0:00:10  0:00:05  0:00:05 20.0M"
        let ulSample = FTPService.parseCurlProgress(from: curlUploadLine, isUpload: true)
        #expect(ulSample != nil)
        #expect((ulSample?.fraction ?? 0) > 0.49 && (ulSample?.fraction ?? 0) < 0.51)
    }

    // MARK: - 7. Clean Cancel-and-Resume Subprocess Pause Mode in TaskQueue

    @Test("TaskQueue terminates .cancelAndResume subprocess cleanly on pause and resumes without SIGSTOP")
    @MainActor
    func taskQueueCancelAndResumePauseMode() async throws {
        let dir = try makeTempDir("gotoo-task-pause")
        defer { try? FileManager.default.removeItem(at: dir) }

        let queue = TaskQueue()
        queue.maxConcurrent = 1

        let firstProcessStarted = DispatchSemaphore(value: 0)
        let firstProcessExitedOnPause = DispatchSemaphore(value: 0)
        let resumedSecondRun = DispatchSemaphore(value: 0)

        let task = queue.enqueueRemoteTransfer(kind: .download, title: "Resumable SFTP", destination: dir) { taskItem, _ in
            var runCount = 0
            while true {
                if taskItem.isCancelled || !taskItem.pauseGate.waitIfPaused() {
                    return .failure(FileOpError(message: "任务已取消"))
                }
                runCount += 1
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/sleep")
                proc.arguments = ["10"]
                let done = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in done.signal() }
                taskItem.bindSubprocess(proc, pauseMode: .cancelAndResume)
                do {
                    try proc.run()
                } catch {
                    return .failure(FileOpError.from(error, action: "启动子进程"))
                }
                if runCount == 1 {
                    firstProcessStarted.signal()
                    _ = done.wait(timeout: .now() + 3.0)
                    let pausedOnExit = taskItem.isPaused
                    firstProcessExitedOnPause.signal()
                    if pausedOnExit {
                        continue
                    }
                    return .failure(FileOpError(message: "预期在暂停时终止首次子进程"))
                } else {
                    proc.terminate()
                    _ = done.wait(timeout: .now() + 2.0)
                    resumedSecondRun.signal()
                    return .success(())
                }
            }
        }

        let started = await BlockingIOExecutor.run {
            firstProcessStarted.wait(timeout: .now() + 3.0) == .success
        }
        #expect(started)

        queue.pause(task)
        if case .paused = task.state {
            #expect(true)
        } else {
            Issue.record("Expected task to be paused")
        }

        let exitedOnPause = await BlockingIOExecutor.run {
            firstProcessExitedOnPause.wait(timeout: .now() + 3.0) == .success
        }
        #expect(exitedOnPause)

        queue.resume(task)
        let resumed = await BlockingIOExecutor.run {
            resumedSecondRun.wait(timeout: .now() + 3.0) == .success
        }
        #expect(resumed)

        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if case .finished = task.state { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        if case .finished = task.state {
            #expect(true)
        } else {
            Issue.record("Expected task to finish after clean resume, got \(task.stateText)")
        }
    }

    // MARK: - 8. SFTP & FTP Bandwidth Limit and Explicit Resume Arguments

    @Test("NetworkService.buildSFTPArguments emits -l in Kbit/s only when bandwidthLimitKBps is positive")
    func sftpBandwidthLimitArguments() throws {
        let config = ServerConnectionConfig(name: "SFTP", kind: .sftp, host: "sftp.example.com", port: 22, username: "alice")

        let throttled = try NetworkService.buildSFTPArguments(
            for: config,
            usePasswordAuth: false,
            bandwidthLimitKBps: 512
        ).get()
        let flagIndex = try #require(throttled.firstIndex(of: "-l"))
        #expect(throttled.indices.contains(flagIndex + 1))
        #expect(throttled[flagIndex + 1] == "4096")

        for unlimited in [nil, 0, -10] as [Int?] {
            let args = try NetworkService.buildSFTPArguments(
                for: config,
                usePasswordAuth: false,
                bandwidthLimitKBps: unlimited
            ).get()
            #expect(!args.contains("-l"))
        }
    }

    @Test("FTPService.buildCurlFTPArguments applies --limit-rate only to transfers and toggles -C - via resume")
    func ftpBandwidthLimitAndResumeArguments() throws {
        let cfg = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", port: 21, username: "alice")

        let freshDownload = try FTPService.buildCurlFTPArguments(
            config: cfg,
            remotePath: "/pub/file.zip",
            operation: .download(localPath: "/tmp/file.zip", resume: false),
            bandwidthLimitKBps: 256
        ).get()
        let dlLimitIdx = try #require(freshDownload.firstIndex(of: "--limit-rate"))
        #expect(freshDownload[dlLimitIdx + 1] == "256K")
        #expect(!freshDownload.contains("-C"))

        let resumedDownload = try FTPService.buildCurlFTPArguments(
            config: cfg,
            remotePath: "/pub/file.zip",
            operation: .download(localPath: "/tmp/file.zip", resume: true),
            bandwidthLimitKBps: 256
        ).get()
        let dlResumeIdx = try #require(resumedDownload.firstIndex(of: "-C"))
        #expect(resumedDownload[dlResumeIdx + 1] == "-")

        let freshUpload = try FTPService.buildCurlFTPArguments(
            config: cfg,
            remotePath: "/pub/upload.bin",
            operation: .upload(localPath: "/tmp/upload.bin", resume: false),
            bandwidthLimitKBps: 128
        ).get()
        let ulLimitIdx = try #require(freshUpload.firstIndex(of: "--limit-rate"))
        #expect(freshUpload[ulLimitIdx + 1] == "128K")
        #expect(!freshUpload.contains("-C"))

        let resumedUpload = try FTPService.buildCurlFTPArguments(
            config: cfg,
            remotePath: "/pub/upload.bin",
            operation: .upload(localPath: "/tmp/upload.bin", resume: true),
            bandwidthLimitKBps: 128
        ).get()
        let ulResumeIdx = try #require(resumedUpload.firstIndex(of: "-C"))
        #expect(resumedUpload[ulResumeIdx + 1] == "-")

        let listArgs = try FTPService.buildCurlFTPArguments(
            config: cfg,
            remotePath: "/pub",
            operation: .list,
            bandwidthLimitKBps: 256
        ).get()
        #expect(!listArgs.contains("--limit-rate"))

        let quoteArgs = try FTPService.buildCurlFTPArguments(
            config: cfg,
            remotePath: "/pub",
            operation: .quote(commands: ["MKD /pub/new"]),
            bandwidthLimitKBps: 256
        ).get()
        #expect(!quoteArgs.contains("--limit-rate"))

        for unlimited in [nil, 0, -5] as [Int?] {
            let args = try FTPService.buildCurlFTPArguments(
                config: cfg,
                remotePath: "/pub/file.zip",
                operation: .download(localPath: "/tmp/file.zip", resume: false),
                bandwidthLimitKBps: unlimited
            ).get()
            #expect(!args.contains("--limit-rate"))
        }
    }

    @Test("FTPService.buildBatchUploadArguments applies --limit-rate and per-item resumeExisting across --next blocks")
    func ftpBatchUploadBandwidthAndResumeArguments() throws {
        let cfg = ServerConnectionConfig(name: "FTP", kind: .ftp, host: "ftp.example.com", port: 21, username: "alice")
        let itemFresh = FTPService.FTPUploadItem(
            localURL: URL(fileURLWithPath: "/tmp/fresh.bin"),
            remotePath: "/pub/fresh.bin",
            byteSize: 1024,
            resumeExisting: false
        )
        let itemResume = FTPService.FTPUploadItem(
            localURL: URL(fileURLWithPath: "/tmp/partial.bin"),
            remotePath: "/pub/partial.bin",
            byteSize: 2048,
            resumeExisting: true
        )

        let args = try FTPService.buildBatchUploadArguments(
            config: cfg,
            items: [(index: 0, item: itemFresh), (index: 1, item: itemResume)],
            resume: false,
            bandwidthLimitKBps: 512
        ).get()

        let blocks = args.split(separator: "--next").map(Array.init)
        #expect(blocks.count == 2)

        let firstBlock = blocks[0]
        let firstLimitIdx = try #require(firstBlock.firstIndex(of: "--limit-rate"))
        #expect(firstBlock[firstLimitIdx + 1] == "512K")
        #expect(!firstBlock.contains("-C"))

        let secondBlock = blocks[1]
        let secondLimitIdx = try #require(secondBlock.firstIndex(of: "--limit-rate"))
        #expect(secondBlock[secondLimitIdx + 1] == "512K")
        let secondResumeIdx = try #require(secondBlock.firstIndex(of: "-C"))
        #expect(secondBlock[secondResumeIdx + 1] == "-")

        let retryArgs = try FTPService.buildBatchUploadArguments(
            config: cfg,
            items: [(index: 0, item: itemFresh), (index: 1, item: itemResume)],
            resume: true,
            bandwidthLimitKBps: 0
        ).get()
        let retryBlocks = retryArgs.split(separator: "--next").map(Array.init)
        #expect(retryBlocks.count == 2)
        #expect(retryBlocks.allSatisfy { $0.contains("-C") && !$0.contains("--limit-rate") })
    }
}
