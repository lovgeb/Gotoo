import Foundation
import Testing
@testable import GotooCore

@Suite("AutoStashService Tests")
@MainActor
struct AutoStashTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-autostash-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cleanup(_ dir: URL) {
        try? FileManager.default.removeItem(at: dir)
    }

    private func waitUntil(
        timeout: TimeInterval = 2.0,
        pollIntervalNanos: UInt64 = 15_000_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: pollIntervalNanos)
        }
        return condition()
    }

    @Test("Pre-existing files are ignored on start")
    func ignoresPreExistingFilesOnStart() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let oldFile = dir.appendingPathComponent("existing.pdf")
        try Data("old content".utf8).write(to: oldFile)
        let oldFolder = dir.appendingPathComponent("OldFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)

        let service = AutoStashService(stabilityDelay: 0.05)
        defer { service.stop() }

        var emittedEntries: [FileEntry] = []
        var emittedURLs: [URL] = []
        service.onNewEntriesReady = { emittedEntries.append(contentsOf: $0) }
        service.onNewURLsDetected = { emittedURLs.append(contentsOf: $0) }

        service.configure(enabled: true, directories: [dir])
        service.scanNowForTesting()

        try await Task.sleep(nanoseconds: 150_000_000)

        #expect(emittedEntries.isEmpty)
        #expect(emittedURLs.isEmpty)
    }

    @Test("Newly created files and folders are detected and emitted once")
    func detectsNewFilesAndFoldersOnce() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.05)
        defer { service.stop() }

        var entryBatches: [[FileEntry]] = []
        var urlBatches: [[URL]] = []
        service.onNewEntriesReady = { entryBatches.append($0) }
        service.onNewURLsDetected = { urlBatches.append($0) }

        service.configure(enabled: true, directories: [dir])

        let newFile = dir.appendingPathComponent("invoice.txt")
        try Data("hello stash".utf8).write(to: newFile)
        let newFolder = dir.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: newFolder, withIntermediateDirectories: true)

        service.scanNowForTesting()
        // 连续多次扫描不应重复触发同一批新文件
        service.scanNowForTesting()

        let received = await waitUntil { entryBatches.flatMap { $0 }.count == 2 }
        #expect(received)

        let allEntries = entryBatches.flatMap { $0 }
        let allURLs = urlBatches.flatMap { $0 }
        #expect(allEntries.map(\.name) == ["Assets", "invoice.txt"])
        #expect(allURLs.map(\.lastPathComponent) == ["Assets", "invoice.txt"])
        #expect(allEntries.first(where: { $0.name == "Assets" })?.isDirectory == true)
        #expect(allEntries.first(where: { $0.name == "invoice.txt" })?.fileSize == Int64("hello stash".utf8.count))

        // 再次扫描不应重复发射
        service.scanNowForTesting()
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(entryBatches.flatMap { $0 }.count == 2)
    }

    @Test("Transient download artifacts and dotfiles are ignored until renamed to final filename")
    func ignoresTransientFilesUntilRenamed() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.05)
        defer { service.stop() }

        var emittedNames: [String] = []
        service.onNewEntriesReady = { entries in
            emittedNames.append(contentsOf: entries.map(\.name))
        }

        service.configure(enabled: true, directories: [dir])

        let dsStore = dir.appendingPathComponent(".DS_Store")
        let crdownload = dir.appendingPathComponent("report.pdf.crdownload")
        let safariDownload = dir.appendingPathComponent("App.dmg.download")
        let partFile = dir.appendingPathComponent("archive.zip.part")
        let tmpFile = dir.appendingPathComponent("scratch.tmp")
        let opDownload = dir.appendingPathComponent("video.mp4.opdownload")
        let filePart = dir.appendingPathComponent("backup.tar.filepart")
        let qbFile = dir.appendingPathComponent("linux.iso.!qb")

        for url in [dsStore, crdownload, safariDownload, partFile, tmpFile, opDownload, filePart, qbFile] {
            try Data("partial".utf8).write(to: url)
        }

        service.scanNowForTesting()
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(emittedNames.isEmpty)

        // 模拟下载完成后浏览器重命名为最终文件
        let finalPDF = dir.appendingPathComponent("report.pdf")
        let finalDMG = dir.appendingPathComponent("App.dmg")
        try FileManager.default.moveItem(at: crdownload, to: finalPDF)
        try FileManager.default.moveItem(at: safariDownload, to: finalDMG)

        service.scanNowForTesting()
        let received = await waitUntil { emittedNames.count == 2 }
        #expect(received)
        #expect(emittedNames == ["App.dmg", "report.pdf"])
    }

    @Test("Disabling stops watching and emits nothing")
    func disablingStopsWatchingAndEmitsNothing() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.05)
        defer { service.stop() }

        var emittedNames: [String] = []
        service.onNewEntriesReady = { entries in
            emittedNames.append(contentsOf: entries.map(\.name))
        }

        service.configure(enabled: true, directories: [dir])
        #expect(service.isEnabled == true)
        #expect(service.watchedDirectories.count == 1)

        service.configure(enabled: false, directories: [dir])
        #expect(service.isEnabled == false)
        #expect(service.watchedDirectories.isEmpty)

        let addedWhileDisabled = dir.appendingPathComponent("ignored-while-off.txt")
        try Data("off".utf8).write(to: addedWhileDisabled)
        service.scanNowForTesting()

        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(emittedNames.isEmpty)

        // 重新启用时，关闭期间产生的文件属于既有快照，不应淹没暂存架
        service.configure(enabled: true, directories: [dir])
        service.scanNowForTesting()
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(emittedNames.isEmpty)
    }

    @Test("Growing file waits until size stabilizes before emitting")
    func growingFileWaitsForStability() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.4)
        defer { service.stop() }

        var emittedEntries: [FileEntry] = []
        service.onNewEntriesReady = { emittedEntries.append(contentsOf: $0) }

        service.configure(enabled: true, directories: [dir])
        let ready = await waitUntil { service.isDirectoryHealthyForTesting(dir) }
        #expect(ready)
        await service.waitForPendingScansForTesting()

        let growingFile = dir.appendingPathComponent("stream.bin")
        try Data(repeating: 0x41, count: 16).write(to: growingFile)
        service.scanNowForTesting()
        await service.waitForPendingScansForTesting()

        // 在 stabilityDelay 到达前继续追加写入，文件大小变化应推迟发射
        try await Task.sleep(nanoseconds: 50_000_000)
        let handle = try FileHandle(forWritingTo: growingFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0x42, count: 64))
        try handle.close()

        // 此时第一次检查（~400ms）应检测到大小变化并推迟到 ~800ms，而非立即发射
        try await Task.sleep(nanoseconds: 380_000_000)
        #expect(emittedEntries.isEmpty)

        // 停止写入后，下一次稳定性检查应发射最终完整大小的文件
        let received = await waitUntil(timeout: 2.5) { emittedEntries.count == 1 }
        #expect(received)
        #expect(emittedEntries.first?.name == "stream.bin")
        #expect(emittedEntries.first?.fileSize == 80)
    }

    @Test("File deleted before stabilizing is never emitted, and deleted emitted file can be re-detected if recreated")
    func handlesDeletedBeforeStableAndRecreateAfterDelete() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.06)
        defer { service.stop() }

        var emittedNames: [String] = []
        service.onNewEntriesReady = { entries in
            emittedNames.append(contentsOf: entries.map(\.name))
        }

        service.configure(enabled: true, directories: [dir])

        // 1. 稳定前被删除的临时新文件不应发射
        let ephemeral = dir.appendingPathComponent("vanish.txt")
        try Data("bye".utf8).write(to: ephemeral)
        service.scanNowForTesting()
        try FileManager.default.removeItem(at: ephemeral)

        try await Task.sleep(nanoseconds: 140_000_000)
        #expect(emittedNames.isEmpty)

        // 2. 正常发射后删除，再重新创建同名文件应能再次被检测
        let reusable = dir.appendingPathComponent("note.md")
        try Data("v1".utf8).write(to: reusable)
        service.scanNowForTesting()
        let firstReceived = await waitUntil { emittedNames.count == 1 }
        #expect(firstReceived)
        #expect(emittedNames == ["note.md"])

        try FileManager.default.removeItem(at: reusable)
        service.scanNowForTesting()

        try Data("v2".utf8).write(to: reusable)
        service.scanNowForTesting()
        let secondReceived = await waitUntil { emittedNames.count == 2 }
        #expect(secondReceived)
        #expect(emittedNames == ["note.md", "note.md"])
    }

    @Test("Empty directories defaults cleanly to Downloads when enabled")
    func emptyDirectoriesDefaultsToDownloads() {
        let service = AutoStashService(stabilityDelay: 0.05)
        defer { service.stop() }

        service.configure(enabled: true, directories: [])
        #expect(service.isEnabled == true)
        if FileManager.default.fileExists(atPath: AutoStashService.defaultWatchDirectory.path) {
            #expect(
                service.watchedDirectories.map { $0.standardizedFileURL.path } == [
                    AutoStashService.defaultWatchDirectory.standardizedFileURL.path
                ])
        }
    }

    @Test("Live DirectoryWatcher detects newly created file without manual scan")
    func liveDirectoryWatcherDetectsNewFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.05)
        defer { service.stop() }

        var emittedNames: [String] = []
        service.onNewURLsDetected = { urls in
            emittedNames.append(contentsOf: urls.map(\.lastPathComponent))
        }

        service.configure(enabled: true, directories: [dir])

        // 给 DirectoryWatcher 一点点挂载时间，然后直接写入真实文件
        try await Task.sleep(nanoseconds: 50_000_000)
        let liveFile = dir.appendingPathComponent("live-drop.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: liveFile)

        let received = await waitUntil(timeout: 2.5) { emittedNames.contains("live-drop.png") }
        #expect(received)
        #expect(emittedNames == ["live-drop.png"])
    }

    @Test("Re-configuring with same directory preserves state and Firefox companion .part defers emission")
    func reconfigurePreservesStateAndCompanionPartDefers() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.05)
        defer { service.stop() }

        var emittedEntries: [FileEntry] = []
        service.onNewEntriesReady = { emittedEntries.append(contentsOf: $0) }

        service.configure(enabled: true, directories: [dir])

        // 首次文件发射后，重复 configure(enabled: true, directories: [dir]) 不应重置已知集合导致重复发射
        let first = dir.appendingPathComponent("first.txt")
        try Data("one".utf8).write(to: first)
        service.scanNowForTesting()
        let firstDone = await waitUntil { emittedEntries.count == 1 }
        #expect(firstDone)

        service.configure(enabled: true, directories: [dir])
        service.scanNowForTesting()
        try await Task.sleep(nanoseconds: 120_000_000)
        #expect(emittedEntries.count == 1)

        // Firefox 风格：0 字节目标文件 + 伴生 `.part` 同时存在时应暂缓，`.part` 移除后发射最终文件
        let target = dir.appendingPathComponent("firefox-download.dmg")
        let companion = dir.appendingPathComponent("firefox-download.dmg.part")
        try Data().write(to: target)
        try Data("downloading...".utf8).write(to: companion)
        service.scanNowForTesting()
        try await Task.sleep(nanoseconds: 130_000_000)
        #expect(emittedEntries.count == 1)

        try Data("final-dmg-bytes".utf8).write(to: target)
        try FileManager.default.removeItem(at: companion)
        service.scanNowForTesting()
        let secondDone = await waitUntil { emittedEntries.count == 2 }
        #expect(secondDone)
        #expect(emittedEntries.last?.name == "firefox-download.dmg")
        #expect(emittedEntries.last?.fileSize == Int64("final-dmg-bytes".utf8.count))
    }

    @Test("ensureWatchersActiveAndScan recovers safely after directory becomes readable without flooding pre-existing files")
    func ensureWatchersActiveAndScanRecoversSafely() async throws {
        let parent = try makeTempDir()
        defer { cleanup(parent) }

        let targetDir = parent.appendingPathComponent("delayed-downloads", isDirectory: true)
        // 先创建目录并写入已有文件，但 configure 时先不传存在权限或模拟随后新增
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let existing = targetDir.appendingPathComponent("old-item.txt")
        try Data("old".utf8).write(to: existing)

        let service = AutoStashService(stabilityDelay: 0.04, fallbackPollInterval: nil)
        defer { service.stop() }

        var emittedNames: [String] = []
        service.onNewEntriesReady = { entries in
            emittedNames.append(contentsOf: entries.map(\.name))
        }

        service.configure(enabled: true, directories: [targetDir])
        service.ensureWatchersActiveAndScan()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(emittedNames.isEmpty)

        let fresh = targetDir.appendingPathComponent("new-download.pdf")
        try Data("pdf".utf8).write(to: fresh)
        service.ensureWatchersActiveAndScan()

        let received = await waitUntil { emittedNames == ["new-download.pdf"] }
        #expect(received)
    }

    private final class ThreadCheckRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var mainThreadHits: Int = 0
        private var backgroundHits: Int = 0

        func record(isMainThread: Bool) {
            lock.withLock {
                if isMainThread {
                    mainThreadHits += 1
                } else {
                    backgroundHits += 1
                }
            }
        }

        var snapshot: (mainThreadHits: Int, backgroundHits: Int) {
            lock.withLock { (mainThreadHits, backgroundHits) }
        }
    }

    @Test("Fallback poll loop stops with zero idle wakeups once watcher and baseline are healthy")
    func fallbackPollLoopStopsWhenHealthy() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.04, fallbackPollInterval: 0.05)
        defer { service.stop() }

        service.configure(enabled: true, directories: [dir])

        let becameHealthy = await waitUntil(timeout: 2.0) {
            service.isDirectoryHealthyForTesting(dir) && !service.isFallbackPollLoopActiveForTesting
        }
        #expect(becameHealthy)

        let ticksAfterHealthy = service.fallbackPollTickCountForTesting
        #expect(ticksAfterHealthy == 0)

        // 等待多个轮询周期，确认健康状态下不会产生任何空闲轮询唤醒
        try await Task.sleep(nanoseconds: 220_000_000)
        #expect(service.isFallbackPollLoopActiveForTesting == false)
        #expect(service.fallbackPollTickCountForTesting == ticksAfterHealthy)
    }

    @Test("Health-gated fallback poll recovers unreadable directory without emitting pre-existing files and then stops polling")
    func fallbackPollRecoversUnreadableDirectoryWithoutFlooding() async throws {
        let dir = try makeTempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            cleanup(dir)
        }

        let preExisting = dir.appendingPathComponent("preexisting.pdf")
        try Data("existing".utf8).write(to: preExisting)

        // 模拟启动时目录尚未获得读取权限（例如 TCC 尚未授权）
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)

        let service = AutoStashService(stabilityDelay: 0.04, fallbackPollInterval: 0.04)
        defer { service.stop() }

        var emittedNames: [String] = []
        service.onNewEntriesReady = { entries in
            emittedNames.append(contentsOf: entries.map(\.name))
        }

        service.configure(enabled: true, directories: [dir])

        let polledWhileUnhealthy = await waitUntil(timeout: 2.0) {
            service.fallbackPollTickCountForTesting >= 1
        }
        #expect(polledWhileUnhealthy)
        #expect(service.isDirectoryHealthyForTesting(dir) == false)
        #expect(service.isFallbackPollLoopActiveForTesting == true)

        // 恢复目录权限后，兜底轮询应在后台补采基线并自动停止，且不误报既有文件
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)

        let recovered = await waitUntil(timeout: 2.0) {
            service.isDirectoryHealthyForTesting(dir) && !service.isFallbackPollLoopActiveForTesting
        }
        #expect(recovered)

        let ticksAtRecovery = service.fallbackPollTickCountForTesting
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(emittedNames.isEmpty)
        #expect(service.isFallbackPollLoopActiveForTesting == false)
        #expect(service.fallbackPollTickCountForTesting == ticksAtRecovery)

        // 恢复健康后新增文件应正常被检测并发射
        let fresh = dir.appendingPathComponent("after-recovery.txt")
        try Data("fresh".utf8).write(to: fresh)
        service.scanNowForTesting()

        let received = await waitUntil(timeout: 2.0) { emittedNames == ["after-recovery.txt"] }
        #expect(received)
    }

    @Test("Main-thread duration stays below 16 ms on a 5,000-file folder and all scans run off main thread")
    func mainThreadDurationUnder16msFor5000Files() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let fm = FileManager.default
        for i in 0..<5000 {
            let path = dir.appendingPathComponent(String(format: "item_%04d.txt", i)).path
            fm.createFile(atPath: path, contents: nil)
        }

        let recorder = ThreadCheckRecorder()
        let service = AutoStashService(stabilityDelay: 0.05, fallbackPollInterval: 2.0)
        service.onBackgroundWorkThreadCheckForTesting = { isMain in
            recorder.record(isMainThread: isMain)
        }
        defer { service.stop() }

        let clock = ContinuousClock()
        let configureDuration = clock.measure {
            service.configure(enabled: true, directories: [dir])
        }
        let healthy = await waitUntil(timeout: 5.0) {
            service.isDirectoryHealthyForTesting(dir)
        }
        #expect(healthy)
        await service.waitForPendingScansForTesting()

        let processChangeDuration = clock.measure {
            service.processChange(in: dir)
        }
        await service.waitForPendingScansForTesting()

        let ensureWatchersDuration = clock.measure {
            service.ensureWatchersActiveAndScan()
        }
        await service.waitForPendingScansForTesting()

        #expect(configureDuration < .milliseconds(16))
        #expect(processChangeDuration < .milliseconds(16))
        #expect(ensureWatchersDuration < .milliseconds(16))
        #expect(service.isFallbackPollLoopActiveForTesting == false)

        let threadStats = recorder.snapshot
        #expect(threadStats.mainThreadHits == 0)
        #expect(threadStats.backgroundHits >= 3)
    }

    @Test("Stale background scan and stability results after stop or disable never invoke callbacks")
    func staleBackgroundResultsAfterStopOrDisableAreDiscarded() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.03, fallbackPollInterval: nil)
        defer { service.stop() }

        var emittedEntries: [FileEntry] = []
        var emittedURLs: [URL] = []
        service.onNewEntriesReady = { emittedEntries.append(contentsOf: $0) }
        service.onNewURLsDetected = { emittedURLs.append(contentsOf: $0) }

        // 1. 后台扫描执行期间调用 stop()，过期扫描结果不得触发回调
        service.configure(enabled: true, directories: [dir])
        let initialHealthy = await waitUntil { service.isDirectoryHealthyForTesting(dir) }
        #expect(initialHealthy)

        service.backgroundWorkDelayNanosForTesting = 80_000_000
        try Data("stale-scan".utf8).write(to: dir.appendingPathComponent("stale-scan.txt"))
        service.scanNowForTesting()
        try await Task.sleep(nanoseconds: 15_000_000)
        service.stop()

        try await Task.sleep(nanoseconds: 180_000_000)
        #expect(emittedEntries.isEmpty)
        #expect(emittedURLs.isEmpty)

        // 2. 后台稳定性检查执行期间调用 configure(enabled: false)，过期结果不得触发回调
        service.backgroundWorkDelayNanosForTesting = 0
        service.configure(enabled: true, directories: [dir])
        let reHealthy = await waitUntil { service.isDirectoryHealthyForTesting(dir) }
        #expect(reHealthy)

        try Data("stale-stability".utf8).write(to: dir.appendingPathComponent("stale-stability.txt"))
        service.scanNowForTesting()
        await service.waitForPendingScansForTesting()

        service.backgroundWorkDelayNanosForTesting = 90_000_000
        try await Task.sleep(nanoseconds: 45_000_000)
        service.configure(enabled: false, directories: [dir])

        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(emittedEntries.isEmpty)
        #expect(emittedURLs.isEmpty)
    }

    @Test("Bursty processChange calls coalesce cleanly and emit each new file once in sorted order")
    func burstyProcessChangeCoalescesCleanly() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.05, fallbackPollInterval: nil)
        defer { service.stop() }

        var emittedNames: [String] = []
        service.onNewEntriesReady = { entries in
            emittedNames.append(contentsOf: entries.map(\.name))
        }

        service.configure(enabled: true, directories: [dir])
        let healthy = await waitUntil { service.isDirectoryHealthyForTesting(dir) }
        #expect(healthy)

        for name in ["c.txt", "a.txt", "b.txt"] {
            try Data(name.utf8).write(to: dir.appendingPathComponent(name))
        }
        for _ in 0..<20 {
            service.processChange(in: dir)
        }

        let received = await waitUntil(timeout: 2.0) { emittedNames.count == 3 }
        #expect(received)
        #expect(emittedNames == ["a.txt", "b.txt", "c.txt"])
    }

    @Test("Overlapping directory scan during stability evaluation emits stabilized file exactly once")
    func overlappingScanDuringStabilityEvaluationEmitsOnce() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.04, fallbackPollInterval: nil)
        defer { service.stop() }

        var emittedEntries: [FileEntry] = []
        service.onNewEntriesReady = { emittedEntries.append(contentsOf: $0) }

        service.configure(enabled: true, directories: [dir])
        let healthy = await waitUntil { service.isDirectoryHealthyForTesting(dir) }
        #expect(healthy)
        await service.waitForPendingScansForTesting()

        let fileURL = dir.appendingPathComponent("overlap.bin")
        try Data(repeating: 0x5A, count: 64).write(to: fileURL)
        service.scanNowForTesting()
        await service.waitForPendingScansForTesting()

        // 延长稳定性评估后台耗时，同时在评估进行期间触发目录复扫（模拟 DirectoryWatcher 180ms 防抖撞上稳定复检）
        service.backgroundWorkDelayNanosForTesting = 80_000_000
        try await Task.sleep(nanoseconds: 55_000_000)
        service.backgroundWorkDelayNanosForTesting = 0
        service.processChange(in: dir)
        await service.waitForPendingScansForTesting()

        let received = await waitUntil(timeout: 2.0) { !emittedEntries.isEmpty }
        #expect(received)
        try await Task.sleep(nanoseconds: 160_000_000)
        #expect(emittedEntries.count == 1)
        #expect(emittedEntries.first?.name == "overlap.bin")
        #expect(emittedEntries.first?.fileSize == 64)
    }

    @Test("Immediate restart while prior-generation scan is still in flight establishes baseline without stalling")
    func immediateRestartWhilePriorScanInFlightRecoversBaseline() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let service = AutoStashService(stabilityDelay: 0.04, fallbackPollInterval: nil)
        defer { service.stop() }

        service.configure(enabled: true, directories: [dir])
        let initialHealthy = await waitUntil { service.isDirectoryHealthyForTesting(dir) }
        #expect(initialHealthy)
        await service.waitForPendingScansForTesting()

        // 触发一个耗时较长的旧代际扫描，在其尚未返回时立刻 stop() 并重新 configure(enabled: true)
        service.backgroundWorkDelayNanosForTesting = 250_000_000
        service.scanNowForTesting()
        try await Task.sleep(nanoseconds: 25_000_000)
        service.stop()

        service.backgroundWorkDelayNanosForTesting = 0
        service.configure(enabled: true, directories: [dir])
        let reHealthy = await waitUntil(timeout: 1.5) { service.isDirectoryHealthyForTesting(dir) }
        #expect(reHealthy)
    }
}
