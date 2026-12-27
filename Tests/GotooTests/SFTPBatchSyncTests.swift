import Foundation
import GotooAI
import Testing
@testable import GotooCore

private final class SyncTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var total: Int = 0

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            total += 1
            return total
        }
    }

    var value: Int {
        lock.withLock { total }
    }
}

private final class SyncTestBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func set(_ newValue: Value) {
        lock.withLock {
            storage = newValue
        }
    }

    func get() -> Value {
        lock.withLock { storage }
    }
}

private final class SyncTestArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []

    func append(_ element: Element) {
        lock.withLock {
            items.append(element)
        }
    }

    func snapshot() -> [Element] {
        lock.withLock { items }
    }
}

@Suite("Batched SFTP Folder Sync Operations")
struct SFTPBatchSyncTests {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeExecutableScript(_ content: String, at url: URL) throws {
        try content.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private func makeTestConfig(basePath: String = "/remote") -> ServerConnectionConfig {
        ServerConnectionConfig(
            name: "SFTP Sync Test",
            kind: .sftp,
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            basePath: basePath
        )
    }

    /// Creates a POSIX `/bin/sh` mock SFTP executable backed by `remoteRoot` on disk.
    /// Supports `ls -la`, `-mkdir`/`mkdir`, `put -r`/`put`, `get`, `rm`, and `bye`.
    private func makeBackedFakeSFTP(
        in dir: URL,
        remoteRoot: URL,
        stdinLog: URL,
        failPattern: String = "",
        abortOnFail: Bool = false,
        startupDelaySeconds: String = ""
    ) throws -> URL {
        let scriptURL = dir.appendingPathComponent("fake-sftp-\(UUID().uuidString).sh")
        let delayBlock = startupDelaySeconds.isEmpty ? "" : "sleep \(startupDelaySeconds)\n"
        let abortLine = abortOnFail ? "exit 1" : "had_error=1"
        let script = """
            #!/bin/sh
            \(delayBlock)REMOTE_ROOT="\(remoteRoot.path)"
            STDIN_LOG="\(stdinLog.path)"
            FAIL_PATTERN="\(failPattern)"
            had_error=0

            strip_quotes() {
                printf '%s' "$1" | sed 's/^"//; s/"$//'
            }

            map_remote() {
                rp="$1"
                case "$rp" in
                    /remote)
                        printf '%s' "$REMOTE_ROOT"
                        ;;
                    /remote/*)
                        printf '%s/%s' "$REMOTE_ROOT" "${rp#/remote/}"
                        ;;
                    /*)
                        printf '%s%s' "$REMOTE_ROOT" "$rp"
                        ;;
                    *)
                        printf '%s/%s' "$REMOTE_ROOT" "$rp"
                        ;;
                esac
            }

            while IFS= read -r line; do
                [ -z "$line" ] && continue
                printf '%s\\n' "$line" >> "$STDIN_LOG"
                printf 'sftp> %s\\n' "$line"
                case "$line" in
                    bye)
                        break
                        ;;
                    -mkdir\\ *|mkdir\\ *)
                        raw_path="${line#* }"
                        rp="$(strip_quotes "$raw_path")"
                        target="$(map_remote "$rp")"
                        mkdir -p "$target" 2>/dev/null || true
                        ;;
                    ls\\ -la\\ *|-ls\\ -la\\ *)
                        raw_path="${line#*ls -la }"
                        rp="$(strip_quotes "$raw_path")"
                        target="$(map_remote "$rp")"
                        if [ ! -d "$target" ]; then
                            printf 'Can'\\''t ls: "%s" not found\\n' "$rp" >&2
                            \(abortLine)
                        else
                            ls -la "$target" | tail -n +2
                        fi
                        ;;
                    put\\ -r\\ *)
                        rest="${line#put -r }"
                        local_raw="${rest%%\\" \\"*}"
                        remote_raw="${rest#*\\" \\"}"
                        lp="$(strip_quotes "$local_raw")"
                        rp="$(strip_quotes "$remote_raw")"
                        if [ -n "$FAIL_PATTERN" ] && printf '%s' "$rp" | grep -q "$FAIL_PATTERN"; then
                            printf 'remote open("%s"): Permission denied\\n' "$rp" >&2
                            \(abortLine)
                        else
                            target="$(map_remote "$rp")"
                            mkdir -p "$(dirname "$target")"
                            cp "$lp" "$target"
                            printf 'Uploading %s to %s\\n' "$lp" "$rp"
                        fi
                        ;;
                    get\\ *)
                        rest="${line#get }"
                        remote_raw="${rest%%\\" \\"*}"
                        local_raw="${rest#*\\" \\"}"
                        rp="$(strip_quotes "$remote_raw")"
                        lp="$(strip_quotes "$local_raw")"
                        if [ -n "$FAIL_PATTERN" ] && printf '%s' "$rp" | grep -q "$FAIL_PATTERN"; then
                            printf 'remote open("%s"): Permission denied\\n' "$rp" >&2
                            \(abortLine)
                        else
                            src="$(map_remote "$rp")"
                            if [ ! -f "$src" ]; then
                                printf 'File "%s" not found.\\n' "$rp" >&2
                                \(abortLine)
                            else
                                mkdir -p "$(dirname "$lp")"
                                cp "$src" "$lp"
                                printf 'Fetching %s to %s\\n' "$rp" "$lp"
                            fi
                        fi
                        ;;
                    rm\\ *)
                        raw_path="${line#rm }"
                        rp="$(strip_quotes "$raw_path")"
                        if [ -n "$FAIL_PATTERN" ] && printf '%s' "$rp" | grep -q "$FAIL_PATTERN"; then
                            printf 'Couldn'\\''t delete file "%s": Permission denied\\n' "$rp" >&2
                            \(abortLine)
                        else
                            target="$(map_remote "$rp")"
                            if [ ! -f "$target" ]; then
                                printf 'Couldn'\\''t delete file "%s": No such file or directory\\n' "$rp" >&2
                                \(abortLine)
                            else
                                rm -f "$target"
                                printf 'Removing %s\\n' "$rp"
                            fi
                        fi
                        ;;
                esac
            done
            exit "$had_error"
            """
        try writeExecutableScript(script, at: scriptURL)
        return scriptURL
    }

    @Test("20 uploads, 20 downloads, and 20 deletions spawn 1 batched process and 1 askpass dir per phase")
    func batchedUploadDownloadDeleteProcessCounts() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-sync-20")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("remote", isDirectory: true)
        let stdinLog = root.appendingPathComponent("stdin.log")
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let fakeSFTP = try makeBackedFakeSFTP(in: root, remoteRoot: remoteDir, stdinLog: stdinLog)
        let config = makeTestConfig(basePath: "/remote")
        let localEndpoint = LocalSyncEndpoint(rootURL: localDir)

        // Phase 1: 20 uploads (local -> SFTP)
        var uploadItems: [FolderSyncItem] = []
        let now = Date()
        for idx in 0..<20 {
            let name = "up-\(idx).txt"
            let data = Data("upload-payload-\(idx)".utf8)
            try data.write(to: localDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(data.count), modified: now)
            uploadItems.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: snap.size,
                    rightSize: nil,
                    leftModified: now,
                    rightModified: nil,
                    leftSnapshot: snap,
                    rightSnapshot: nil
                )
            )
        }

        let uploadProcessCount = SyncTestCounter()
        let uploadAskpass = SyncTestArray<URL>()
        let uploadProgressEvents = SyncTestArray<FolderSyncProgress>()
        let uploadSFTP = SFTPSyncEndpoint(
            config: config,
            basePath: "/remote",
            password: "secret-password",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: fakeSFTP,
                transferBatchSize: 32,
                onAskpassCreated: { uploadAskpass.append($0) },
                onProcessCreated: { _ in uploadProcessCount.increment() }
            )
        )

        let uploadRes = await FolderSyncService.execute(
            items: uploadItems,
            left: localEndpoint,
            right: uploadSFTP,
            onProgress: { uploadProgressEvents.append($0) }
        )
        #expect(uploadRes.succeeded == 20)
        #expect(uploadRes.failed == 0)
        #expect(!uploadRes.cancelled)
        #expect(uploadProcessCount.value == 1)
        #expect(uploadAskpass.snapshot().count == 1)
        if let dir = uploadAskpass.snapshot().first {
            #expect(!FileManager.default.fileExists(atPath: dir.path))
        }
        for idx in 0..<20 {
            let uploaded = remoteDir.appendingPathComponent("up-\(idx).txt")
            #expect(FileManager.default.fileExists(atPath: uploaded.path))
        }
        #expect(uploadProgressEvents.snapshot().last?.completedCount == 20)

        // Phase 2: 20 downloads (SFTP -> local)
        let downloadLocalDir = root.appendingPathComponent("local-dl", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadLocalDir, withIntermediateDirectories: true)
        let downloadLocalEndpoint = LocalSyncEndpoint(rootURL: downloadLocalDir)

        var downloadItems: [FolderSyncItem] = []
        for idx in 0..<20 {
            let name = "dl-\(idx).txt"
            let data = Data("download-payload-\(idx)".utf8)
            try data.write(to: remoteDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(data.count), modified: now)
            downloadItems.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyRight,
                    action: .copyToLeft,
                    isIncluded: true,
                    leftSize: nil,
                    rightSize: snap.size,
                    leftModified: nil,
                    rightModified: now,
                    leftSnapshot: nil,
                    rightSnapshot: snap
                )
            )
        }

        let downloadProcessCount = SyncTestCounter()
        let downloadAskpass = SyncTestArray<URL>()
        let downloadSFTP = SFTPSyncEndpoint(
            config: config,
            basePath: "/remote",
            password: "secret-password",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: fakeSFTP,
                transferBatchSize: 32,
                onAskpassCreated: { downloadAskpass.append($0) },
                onProcessCreated: { _ in downloadProcessCount.increment() }
            )
        )

        let downloadRes = await FolderSyncService.execute(
            items: downloadItems,
            left: downloadLocalEndpoint,
            right: downloadSFTP
        )
        #expect(downloadRes.succeeded == 20)
        #expect(downloadRes.failed == 0)
        #expect(!downloadRes.cancelled)
        #expect(downloadProcessCount.value == 1)
        #expect(downloadAskpass.snapshot().count == 1)
        for idx in 0..<20 {
            let downloaded = downloadLocalDir.appendingPathComponent("dl-\(idx).txt")
            let content = try String(contentsOf: downloaded, encoding: .utf8)
            #expect(content == "download-payload-\(idx)")
        }

        // Phase 3: 20 deletions on SFTP
        var deleteItems: [FolderSyncItem] = []
        for idx in 0..<20 {
            let name = "up-\(idx).txt"
            let snap = SyncFileSnapshot(size: 16, modified: now)
            deleteItems.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyRight,
                    action: .trashRight,
                    isIncluded: true,
                    leftSize: nil,
                    rightSize: snap.size,
                    leftModified: nil,
                    rightModified: now,
                    leftSnapshot: nil,
                    rightSnapshot: snap
                )
            )
        }

        let deleteProcessCount = SyncTestCounter()
        let deleteAskpass = SyncTestArray<URL>()
        let deleteSFTP = SFTPSyncEndpoint(
            config: config,
            basePath: "/remote",
            password: "secret-password",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: fakeSFTP,
                deleteBatchSize: 32,
                onAskpassCreated: { deleteAskpass.append($0) },
                onProcessCreated: { _ in deleteProcessCount.increment() }
            )
        )

        let deleteRes = await FolderSyncService.execute(
            items: deleteItems,
            left: localEndpoint,
            right: deleteSFTP
        )
        #expect(deleteRes.succeeded == 20)
        #expect(deleteRes.failed == 0)
        #expect(!deleteRes.cancelled)
        #expect(deleteProcessCount.value == 1)
        #expect(deleteAskpass.snapshot().count == 1)
        for idx in 0..<20 {
            let deleted = remoteDir.appendingPathComponent("up-\(idx).txt")
            #expect(!FileManager.default.fileExists(atPath: deleted.path))
        }
    }

    @Test("Nested uploads pre-create unique ancestor directories shallow-to-deep in one -mkdir batch")
    func nestedUploadsBatchMkdirShallowToDeep() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-mkdir")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("remote", isDirectory: true)
        let stdinLog = root.appendingPathComponent("stdin.log")
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let paths = [
            "a/b/c/file1.txt",
            "a/b/d/file2.txt",
            "a/file3.txt",
            "x/y/file4.txt",
        ]
        var items: [FolderSyncItem] = []
        let now = Date()
        for rel in paths {
            let fileURL = localDir.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data("hello-\(rel)".utf8)
            try data.write(to: fileURL)
            let snap = SyncFileSnapshot(size: Int64(data.count), modified: now)
            items.append(
                FolderSyncItem(
                    id: rel,
                    relativePath: rel,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: snap.size,
                    rightSize: nil,
                    leftModified: now,
                    rightModified: nil,
                    leftSnapshot: snap,
                    rightSnapshot: nil
                )
            )
        }

        let fakeSFTP = try makeBackedFakeSFTP(in: root, remoteRoot: remoteDir, stdinLog: stdinLog)
        let processCount = SyncTestCounter()
        let sftp = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: fakeSFTP,
                transferBatchSize: 32,
                onProcessCreated: { _ in processCount.increment() }
            )
        )

        let res = await FolderSyncService.execute(
            items: items,
            left: LocalSyncEndpoint(rootURL: localDir),
            right: sftp
        )
        #expect(res.succeeded == 4)
        #expect(res.failed == 0)
        // 1 -mkdir batch + 1 upload batch = 2 processes total
        #expect(processCount.value == 2)

        let recorded = (try String(contentsOf: stdinLog, encoding: .utf8))
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        let mkdirLines = recorded.filter { $0.hasPrefix("-mkdir ") }
        #expect(mkdirLines.count == 6)
        // Shallow-to-deep ordering: /remote/a and /remote/x before /remote/a/b and /remote/x/y before /remote/a/b/c and /remote/a/b/d
        let expectedOrder = [
            "-mkdir \"/remote/a\"",
            "-mkdir \"/remote/x\"",
            "-mkdir \"/remote/a/b\"",
            "-mkdir \"/remote/x/y\"",
            "-mkdir \"/remote/a/b/c\"",
            "-mkdir \"/remote/a/b/d\"",
        ]
        #expect(mkdirLines == expectedOrder)
    }

    @Test("Multi-level directory scan spawns O(depth) processes and skips symlinks")
    func multiLevelScanSpawnsODepthProcessesAndSkipsSymlinks() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-scan")
        defer { try? FileManager.default.removeItem(at: root) }

        let remoteDir = root.appendingPathComponent("remote", isDirectory: true)
        let stdinLog = root.appendingPathComponent("stdin.log")
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        // Create 3-level tree: root -> 3 level-1 dirs -> 3 level-2 dirs each (13 dirs total) + files + symlinks
        try Data("root-file".utf8).write(to: remoteDir.appendingPathComponent("root.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: remoteDir.appendingPathComponent("root-link.txt").path,
            withDestinationPath: "root.txt"
        )
        for i in 1...3 {
            let l1 = remoteDir.appendingPathComponent("dir-\(i)", isDirectory: true)
            try FileManager.default.createDirectory(at: l1, withIntermediateDirectories: true)
            try Data("l1-\(i)".utf8).write(to: l1.appendingPathComponent("f1-\(i).txt"))
            for j in 1...3 {
                let l2 = l1.appendingPathComponent("sub-\(j)", isDirectory: true)
                try FileManager.default.createDirectory(at: l2, withIntermediateDirectories: true)
                try Data("l2-\(i)-\(j)".utf8).write(to: l2.appendingPathComponent("leaf.txt"))
            }
            try FileManager.default.createSymbolicLink(
                atPath: l1.appendingPathComponent("loop-link").path,
                withDestinationPath: remoteDir.path
            )
        }

        let fakeSFTP = try makeBackedFakeSFTP(in: root, remoteRoot: remoteDir, stdinLog: stdinLog)
        let processCount = SyncTestCounter()
        let sftp = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: fakeSFTP,
                listBatchSize: 64,
                onProcessCreated: { _ in processCount.increment() }
            )
        )

        let snapshots = try await sftp.listSnapshots(
            options: FolderSyncOptions(includeHidden: false, excludePatterns: []),
            isCancelled: { false }
        )

        // Depth 3: level 0 (1 dir), level 1 (3 dirs), level 2 (9 dirs) -> 3 batched processes instead of 13
        #expect(processCount.value == 3)
        // 1 root file + 3 level-1 files + 9 level-2 files = 13 regular files; symlinks skipped
        #expect(snapshots.count == 13)
        #expect(snapshots["root.txt"] != nil)
        #expect(snapshots["root-link.txt"] == nil)
        #expect(snapshots["dir-1/loop-link"] == nil)
        #expect(snapshots["dir-2/sub-3/leaf.txt"] != nil)
    }

    @Test("Permission error on one item isolates failure without aborting healthy items in upload, download, and delete batches")
    func perItemFailureIsolation() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-fail-iso")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("remote", isDirectory: true)
        let stdinLog = root.appendingPathComponent("stdin.log")
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let now = Date()
        var uploadItems: [FolderSyncItem] = []
        for idx in 0..<10 {
            let name = idx == 4 ? "bad-perm.txt" : "ok-\(idx).txt"
            let data = Data("data-\(idx)".utf8)
            try data.write(to: localDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(data.count), modified: now)
            uploadItems.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: snap.size,
                    rightSize: nil,
                    leftModified: now,
                    rightModified: nil,
                    leftSnapshot: snap,
                    rightSnapshot: nil
                )
            )
        }

        // Case A: Non-aborting sftp fails on bad-perm.txt during upload
        let nonAbortingSFTP = try makeBackedFakeSFTP(
            in: root,
            remoteRoot: remoteDir,
            stdinLog: stdinLog,
            failPattern: "bad-perm.txt",
            abortOnFail: false
        )
        let uploadEndpoint = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(executableURL: nonAbortingSFTP)
        )
        let uploadRes = await FolderSyncService.execute(
            items: uploadItems,
            left: LocalSyncEndpoint(rootURL: localDir),
            right: uploadEndpoint
        )
        #expect(uploadRes.succeeded == 9)
        #expect(uploadRes.failed == 1)
        #expect(uploadRes.failedPaths == ["bad-perm.txt"])
        #expect(!uploadRes.cancelled)

        // Case B: Aborting sftp fails mid-batch on bad-perm.txt during download
        let dlLocalDir = root.appendingPathComponent("local-dl", isDirectory: true)
        try FileManager.default.createDirectory(at: dlLocalDir, withIntermediateDirectories: true)
        try Data("blocked".utf8).write(to: remoteDir.appendingPathComponent("bad-perm.txt"))

        let abortingSFTP = try makeBackedFakeSFTP(
            in: root,
            remoteRoot: remoteDir,
            stdinLog: stdinLog,
            failPattern: "bad-perm.txt",
            abortOnFail: true
        )
        let downloadItems = uploadItems.map { item in
            FolderSyncItem(
                id: item.relativePath,
                relativePath: item.relativePath,
                status: .onlyRight,
                action: .copyToLeft,
                isIncluded: true,
                leftSize: nil,
                rightSize: item.leftSize,
                leftModified: nil,
                rightModified: now,
                leftSnapshot: nil,
                rightSnapshot: item.leftSnapshot
            )
        }
        let downloadEndpoint = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(executableURL: abortingSFTP)
        )
        let downloadRes = await FolderSyncService.execute(
            items: downloadItems,
            left: LocalSyncEndpoint(rootURL: dlLocalDir),
            right: downloadEndpoint
        )
        #expect(downloadRes.succeeded == 9)
        #expect(downloadRes.failed == 1)
        #expect(downloadRes.failedPaths == ["bad-perm.txt"])

        // Case C: Aborting sftp fails mid-batch on bad-perm.txt during delete
        let deleteItems = uploadItems.map { item in
            FolderSyncItem(
                id: item.relativePath,
                relativePath: item.relativePath,
                status: .onlyRight,
                action: .trashRight,
                isIncluded: true,
                leftSize: nil,
                rightSize: item.leftSize,
                leftModified: nil,
                rightModified: now,
                leftSnapshot: nil,
                rightSnapshot: item.leftSnapshot
            )
        }
        let deleteRes = await FolderSyncService.execute(
            items: deleteItems,
            left: LocalSyncEndpoint(rootURL: dlLocalDir),
            right: downloadEndpoint
        )
        #expect(deleteRes.succeeded == 9)
        #expect(deleteRes.failed == 1)
        #expect(deleteRes.failedPaths == ["bad-perm.txt"])
    }

    @Test("Triggering isCancelled mid-batch terminates the active process promptly and skips remaining chunks")
    func midBatchCancellationTerminatesProcessAndSkipsRemainingChunks() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)

        let slowSFTP = root.appendingPathComponent("slow-sftp.sh")
        try writeExecutableScript(
            """
            #!/bin/sh
            printf 'sftp> put -r "a" "b"\\n'
            exec /bin/sleep 30
            """,
            at: slowSFTP
        )

        let now = Date()
        var items: [FolderSyncItem] = []
        for idx in 0..<4 {
            let name = "slow-\(idx).bin"
            let data = Data(repeating: 0x55, count: 128)
            try data.write(to: localDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(data.count), modified: now)
            items.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: snap.size,
                    rightSize: nil,
                    leftModified: now,
                    rightModified: nil,
                    leftSnapshot: snap,
                    rightSnapshot: nil
                )
            )
        }

        let cancelledBox = SyncTestBox(false)
        let processCount = SyncTestCounter()
        let sftp = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: slowSFTP,
                transferBatchSize: 2,
                onProcessCreated: { _ in
                    processCount.increment()
                }
            )
        )

        let start = Date()
        let syncTask = Task {
            await FolderSyncService.execute(
                items: items,
                left: LocalSyncEndpoint(rootURL: localDir),
                right: sftp,
                isCancelled: { cancelledBox.get() }
            )
        }

        while processCount.value == 0 && Date().timeIntervalSince(start) < 3.0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(processCount.value == 1)
        cancelledBox.set(true)

        let res = await syncTask.value
        let elapsed = Date().timeIntervalSince(start)

        #expect(res.cancelled)
        #expect(processCount.value == 1)
        #expect(elapsed < 5.0)
    }

    @Test("Overwriting local files from batched SFTP downloads records TransactionJournal trash ops and applies FileQuarantine")
    func batchedDownloadOverwriteRecordsJournalTrashAndQuarantine() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-trash-quarantine")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("remote", isDirectory: true)
        let trashDir = root.appendingPathComponent("trash", isDirectory: true)
        let stdinLog = root.appendingPathComponent("stdin.log")
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: trashDir, withIntermediateDirectories: true)

        let now = Date()
        var items: [FolderSyncItem] = []
        for idx in 0..<4 {
            let name = "doc-\(idx).txt"
            try Data("old-local-\(idx)".utf8).write(to: localDir.appendingPathComponent(name))
            let newData = Data("new-remote-\(idx)".utf8)
            try newData.write(to: remoteDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(newData.count), modified: now)
            items.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .rightNewer,
                    action: .copyToLeft,
                    isIncluded: true,
                    leftSize: 12,
                    rightSize: snap.size,
                    leftModified: now.addingTimeInterval(-60),
                    rightModified: now,
                    leftSnapshot: SyncFileSnapshot(size: 12, modified: now.addingTimeInterval(-60)),
                    rightSnapshot: snap
                )
            )
        }

        let fakeSFTP = try makeBackedFakeSFTP(in: root, remoteRoot: remoteDir, stdinLog: stdinLog)
        let localEndpoint = LocalSyncEndpoint(
            rootURL: localDir,
            fileOps: LocalFileOperations(
                trashItem: { url in
                    let dst = trashDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                    try FileManager.default.moveItem(at: url, to: dst)
                    return dst
                },
                moveItem: { src, dst in
                    try FileManager.default.moveItem(at: src, to: dst)
                }
            )
        )
        let sftpEndpoint = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(executableURL: fakeSFTP)
        )

        let db = try SQLiteDatabase(url: root.appendingPathComponent("journal.sqlite"))
        let journal = TransactionJournal(database: db)

        let res = await FolderSyncService.execute(
            items: items,
            left: localEndpoint,
            right: sftpEndpoint,
            journal: journal
        )

        #expect(res.succeeded == 4)
        #expect(res.failed == 0)
        guard let txID = res.transactionID else {
            Issue.record("Expected transactionID for overwritten local files")
            return
        }
        let ops = try journal.loadOperations(for: txID)
        #expect(ops.count == 4)
        let allTrashOverwrite = ops.allSatisfy { op in
            op.kind == .moveToTrash && op.prevMetadataJSON == "replaced_by_overwrite" && op.trashedPath != nil
        }
        #expect(allTrashOverwrite)

        for idx in 0..<4 {
            let localFile = localDir.appendingPathComponent("doc-\(idx).txt")
            let text = try String(contentsOf: localFile, encoding: .utf8)
            #expect(text == "new-remote-\(idx)")
            #expect(FileQuarantine.hasQuarantineAttribute(at: localFile))
        }
    }

    @Test("Large files above threshold and single-item batches route to resumable PTY transfer path")
    func largeAndSingleItemTransfersRouteToResumablePath() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-resumable")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("local", isDirectory: true)
        let remoteDir = root.appendingPathComponent("remote", isDirectory: true)
        let stdinLog = root.appendingPathComponent("stdin.log")
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDir, withIntermediateDirectories: true)

        let fakeSFTP = try makeBackedFakeSFTP(in: root, remoteRoot: remoteDir, stdinLog: stdinLog)
        let now = Date()

        // 3 small files (256B each) + 1 large file (4096B > 1024B threshold)
        var mixedItems: [FolderSyncItem] = []
        for idx in 0..<3 {
            let name = "small-\(idx).bin"
            let data = Data(repeating: 0x11, count: 256)
            try data.write(to: localDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(data.count), modified: now)
            mixedItems.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: snap.size,
                    rightSize: nil,
                    leftModified: now,
                    rightModified: nil,
                    leftSnapshot: snap,
                    rightSnapshot: nil
                )
            )
        }
        let largeData = Data(repeating: 0x22, count: 4096)
        try largeData.write(to: localDir.appendingPathComponent("large.bin"))
        let largeSnap = SyncFileSnapshot(size: Int64(largeData.count), modified: now)
        mixedItems.append(
            FolderSyncItem(
                id: "large.bin",
                relativePath: "large.bin",
                status: .onlyLeft,
                action: .copyToRight,
                isIncluded: true,
                leftSize: largeSnap.size,
                rightSize: nil,
                leftModified: now,
                rightModified: nil,
                leftSnapshot: largeSnap,
                rightSnapshot: nil
            )
        )

        let batchProcessCount = SyncTestCounter()
        let resumableUploads = SyncTestArray<String>()
        let sftp = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: fakeSFTP,
                transferBatchSize: 32,
                resumableThresholdBytes: 1024,
                onProcessCreated: { _ in batchProcessCount.increment() },
                singleUploadHandler: { _, _, remotePath, _, _, _ in
                    resumableUploads.append(remotePath)
                    return .success(())
                }
            )
        )

        let mixedRes = await FolderSyncService.execute(
            items: mixedItems,
            left: LocalSyncEndpoint(rootURL: localDir),
            right: sftp
        )
        #expect(mixedRes.succeeded == 4)
        #expect(mixedRes.failed == 0)
        #expect(batchProcessCount.value == 1)
        #expect(resumableUploads.snapshot() == ["/remote/large.bin"])

        // Single-item batch routes directly to resumable path (0 batch processes)
        let singleBatchCount = SyncTestCounter()
        let singleResumableUploads = SyncTestArray<String>()
        let singleSFTP = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: fakeSFTP,
                transferBatchSize: 32,
                resumableThresholdBytes: 1024,
                onProcessCreated: { _ in singleBatchCount.increment() },
                singleUploadHandler: { _, _, remotePath, _, _, _ in
                    singleResumableUploads.append(remotePath)
                    return .success(())
                }
            )
        )

        let singleRes = await FolderSyncService.execute(
            items: [mixedItems[0]],
            left: LocalSyncEndpoint(rootURL: localDir),
            right: singleSFTP
        )
        #expect(singleRes.succeeded == 1)
        #expect(singleBatchCount.value == 0)
        #expect(singleResumableUploads.snapshot() == ["/remote/small-0.bin"])
    }

    @Test("Batch helpers reject unsafe paths before spawning any subprocess")
    func batchHelpersRejectUnsafePaths() throws {
        let config = makeTestConfig(basePath: "/remote")
        let spawned = SyncTestCounter()
        let fakeURL = URL(fileURLWithPath: "/nonexistent/sftp")

        let unsafePaths = ["/remote/../etc/passwd", "-oProxyCommand=bad", "/remote/bad\nline"]
        for path in unsafePaths {
            let dlItem = NetworkService.SFTPDownloadItem(
                remotePath: path,
                localURL: URL(fileURLWithPath: "/tmp/out.txt")
            )
            if case .success = NetworkService.buildSFTPBatchDownloadPlan(items: [dlItem]) {
                Issue.record("Expected unsafe download path to fail validation: \(path)")
            }
            if case .success = NetworkService.listSFTPBatch(
                config: config,
                remotePaths: [path],
                executableURL: fakeURL,
                onProcessCreated: { _ in spawned.increment() }
            ) {
                Issue.record("Expected unsafe list path to fail validation: \(path)")
            }
            if case .success = NetworkService.createSFTPDirectoriesBatch(
                config: config,
                remotePaths: [path],
                executableURL: fakeURL,
                onProcessCreated: { _ in spawned.increment() }
            ) {
                Issue.record("Expected unsafe mkdir path to fail validation: \(path)")
            }
            let delRes = NetworkService.deleteSFTPBatchPerItem(
                config: config,
                remotePaths: [path],
                executableURL: fakeURL,
                onProcessCreated: { _ in spawned.increment() }
            )
            #expect(delRes.succeededIndices.isEmpty)
            #expect(delRes.failedErrors.count == 1)
        }
        #expect(spawned.value == 0)
    }

    @Test("Benchmark: batched SFTP sync spawns far fewer processes and finishes faster than per-item execution")
    func batchedSyncRegressionBenchmark() async throws {
        let root = try makeTempDir(prefix: "gotoo-sftp-bench")
        defer { try? FileManager.default.removeItem(at: root) }

        let localDir = root.appendingPathComponent("local", isDirectory: true)
        let remoteDirBaseline = root.appendingPathComponent("remote-baseline", isDirectory: true)
        let remoteDirBatched = root.appendingPathComponent("remote-batched", isDirectory: true)
        let stdinLog = root.appendingPathComponent("stdin.log")
        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDirBaseline, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteDirBatched, withIntermediateDirectories: true)

        let now = Date()
        var items: [FolderSyncItem] = []
        for idx in 0..<20 {
            let name = "bench-\(idx).txt"
            let data = Data("bench-payload-\(idx)".utf8)
            try data.write(to: localDir.appendingPathComponent(name))
            let snap = SyncFileSnapshot(size: Int64(data.count), modified: now)
            items.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: snap.size,
                    rightSize: nil,
                    leftModified: now,
                    rightModified: nil,
                    leftSnapshot: snap,
                    rightSnapshot: nil
                )
            )
        }

        // Simulate a 20ms per-process SSH/sftp startup overhead
        let baselineScript = try makeBackedFakeSFTP(
            in: root,
            remoteRoot: remoteDirBaseline,
            stdinLog: stdinLog,
            startupDelaySeconds: "0.02"
        )
        let batchedScript = try makeBackedFakeSFTP(
            in: root,
            remoteRoot: remoteDirBatched,
            stdinLog: stdinLog,
            startupDelaySeconds: "0.02"
        )

        let baselineProcesses = SyncTestCounter()
        let baselineEndpoint = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: baselineScript,
                transferBatchSize: 1,
                onProcessCreated: { _ in baselineProcesses.increment() }
            )
        )

        let baselineStart = ContinuousClock.now
        let baselineRes = await FolderSyncService.execute(
            items: items,
            left: LocalSyncEndpoint(rootURL: localDir),
            right: baselineEndpoint
        )
        let baselineElapsed = ContinuousClock.now - baselineStart

        let batchedProcesses = SyncTestCounter()
        let batchedEndpoint = SFTPSyncEndpoint(
            config: makeTestConfig(basePath: "/remote"),
            basePath: "/remote",
            password: "pw",
            batchOptions: SFTPSyncBatchOptions(
                executableURL: batchedScript,
                transferBatchSize: 32,
                onProcessCreated: { _ in batchedProcesses.increment() }
            )
        )

        let batchedStart = ContinuousClock.now
        let batchedRes = await FolderSyncService.execute(
            items: items,
            left: LocalSyncEndpoint(rootURL: localDir),
            right: batchedEndpoint
        )
        let batchedElapsed = ContinuousClock.now - batchedStart

        #expect(baselineRes.succeeded == 20)
        #expect(batchedRes.succeeded == 20)
        #expect(baselineProcesses.value == 20)
        #expect(batchedProcesses.value == 1)
        #expect(batchedElapsed < baselineElapsed)
    }
}
