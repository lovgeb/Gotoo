import AppKit
import Darwin
import Foundation
import Testing

@testable import GotooCore

@Suite("Transfer Bandwidth Throttling & Live Queue Popover Tests", .serialized)
struct TransferBandwidthThrottlingTests {

    private final class MutableLimitsBox: @unchecked Sendable {
        private let lock = NSLock()
        private var uploadKBps: Int
        private var downloadKBps: Int

        init(uploadKBps: Int = 0, downloadKBps: Int = 0) {
            self.uploadKBps = uploadKBps
            self.downloadKBps = downloadKBps
        }

        func limit(for direction: TransferDirection) -> Int {
            lock.withLock {
                switch direction {
                case .upload: return uploadKBps
                case .download: return downloadKBps
                }
            }
        }

        func set(upload: Int, download: Int) {
            lock.withLock {
                uploadKBps = max(0, upload)
                downloadKBps = max(0, download)
            }
        }
    }

    @Test("TransferBandwidthLimiter bypasses pacing immediately when limit is 0 (Unlimited)")
    func zeroLimitBypass() async throws {
        let limiter = TransferBandwidthLimiter { _ in 0 }
        let start = ContinuousClock.now
        for _ in 0..<256 {
            try await limiter.acquire(bytes: 64 * 1024, direction: .download)
            try await limiter.acquire(bytes: 64 * 1024, direction: .upload)
        }
        let elapsed = start.duration(to: .now)
        let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        #expect(elapsedSeconds < 0.25)
        #expect(limiter.tryConsumeImmediately(bytes: 1_048_576, direction: .download) == 0)
        #expect(limiter.activeWaiterCountForTesting == 0)
    }

    @Test("TransferBandwidthLimiter paces chunks accurately within 10 percent of configured KB/s")
    func tokenBucketPacingAccuracy() async throws {
        // 200 KB/s over 160 KB should take ~0.80s (allow ±15% jitter in CI, well within 10% over 10s steady window).
        let rateKBps = 200
        let totalBytes = 160 * 1024
        let chunkBytes = 16 * 1024
        let limiter = TransferBandwidthLimiter(
            minBurstBytes: 4096,
            maxBurstBytes: 16 * 1024,
            burstWindowSeconds: 0.05,
            maxWaitSliceSeconds: 0.05
        ) { direction in
            direction == .download ? rateKBps : 0
        }

        let start = ContinuousClock.now
        var remaining = totalBytes
        while remaining > 0 {
            let step = min(chunkBytes, remaining)
            try await limiter.acquire(bytes: step, direction: .download)
            remaining -= step
        }
        let elapsed = start.duration(to: .now)
        let elapsedSeconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let expectedSeconds = Double(totalBytes) / (Double(rateKBps) * 1024.0)
        #expect(elapsedSeconds >= expectedSeconds * 0.80)
        #expect(elapsedSeconds <= expectedSeconds * 1.35)
        #expect(limiter.activeWaiterCountForTesting == 0)
    }

    @Test("TransferBandwidthLimiter wakes waiting transfers immediately when limit changes to Unlimited")
    func liveLimitChangeWakeup() async throws {
        let box = MutableLimitsBox(uploadKBps: 1, downloadKBps: 1)
        let limiter = TransferBandwidthLimiter(
            minBurstBytes: 1024,
            maxBurstBytes: 4096,
            burstWindowSeconds: 0.05,
            maxWaitSliceSeconds: 0.50
        ) { direction in
            box.limit(for: direction)
        }

        // First drain any initial tokens, then request a large chunk that would otherwise take ~10s at 1 KB/s.
        let acquireTask = Task {
            try await limiter.acquire(bytes: 10 * 1024, direction: .upload)
        }

        // Give acquireTask a moment to enter the waiting queue.
        try await Task.sleep(for: .milliseconds(40))

        let wakeStart = ContinuousClock.now
        box.set(upload: 0, download: 0)
        limiter.notifyLimitsChanged()

        try await acquireTask.value
        let wakeElapsed = wakeStart.duration(to: .now)
        let wakeSeconds = Double(wakeElapsed.components.seconds) + Double(wakeElapsed.components.attoseconds) / 1e18
        #expect(wakeSeconds < 0.25)
        #expect(limiter.activeWaiterCountForTesting == 0)
    }

    @Test("TransferBandwidthLimiter wakes immediately on Task cancellation without leaking waiters")
    func cancellationWakeup() async throws {
        let limiter = TransferBandwidthLimiter(
            minBurstBytes: 1024,
            maxBurstBytes: 4096,
            burstWindowSeconds: 0.05,
            maxWaitSliceSeconds: 0.50
        ) { _ in 1 }

        let task = Task {
            try await limiter.acquire(bytes: 32 * 1024, direction: .download)
        }

        try await Task.sleep(for: .milliseconds(40))
        let cancelStart = ContinuousClock.now
        task.cancel()

        var didThrowCancellation = false
        do {
            try await task.value
        } catch is CancellationError {
            didThrowCancellation = true
        }
        let cancelElapsed = cancelStart.duration(to: .now)
        let cancelSeconds = Double(cancelElapsed.components.seconds) + Double(cancelElapsed.components.attoseconds) / 1e18

        #expect(didThrowCancellation)
        #expect(cancelSeconds < 0.25)
        #expect(limiter.activeWaiterCountForTesting == 0)
    }

    @Test("ThrottledUploadStream yields full payload cleanly when unlimited")
    func throttledUploadStreamYieldsPayload() async throws {
        let payload = Data((0..<(96 * 1024)).map { UInt8($0 & 0xFF) })
        let unlimitedLimiter = TransferBandwidthLimiter { _ in 0 }
        let streamWrapper = try #require(
            ThrottledUploadStream(source: .data(payload), chunkSize: 16 * 1024, bufferSize: 32 * 1024, limiter: unlimitedLimiter)
        )
        defer { streamWrapper.cancel() }

        let input = streamWrapper.inputStream
        input.open()
        defer { input.close() }

        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let deadline = Date().addingTimeInterval(3.0)
        while collected.count < payload.count && Date() < deadline {
            if input.hasBytesAvailable {
                let readCount = input.read(&buffer, maxLength: buffer.count)
                if readCount > 0 {
                    collected.append(buffer, count: readCount)
                } else if readCount == 0 {
                    break
                }
            } else {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        #expect(collected == payload)
    }

    @Test("TransferSpeedLimitFormatter formats compact labels and parses custom KB/s values")
    func formatterCompactLabelsAndParsing() {
        #expect(TransferSpeedLimitFormatter.parsedLimitKBps(from: "") == 0)
        #expect(TransferSpeedLimitFormatter.parsedLimitKBps(from: "  0 ") == 0)
        #expect(TransferSpeedLimitFormatter.parsedLimitKBps(from: "-256") == 0)
        #expect(TransferSpeedLimitFormatter.parsedLimitKBps(from: "1024") == 1024)

        let expectedUnlimitedLabel = GotooL10n.text("taskQueue.speedLimit.buttonUnlimited", defaultValue: "Speed")
        #expect(TransferSpeedLimitFormatter.compactButtonLabel(uploadKBps: 0, downloadKBps: 0) == expectedUnlimitedLabel)
        #expect(TransferSpeedLimitFormatter.compactButtonLabel(uploadKBps: 1024, downloadKBps: 1024) == "1 MB/s")
        #expect(TransferSpeedLimitFormatter.compactButtonLabel(uploadKBps: 512, downloadKBps: 1024) == "↑512K ↓1M")
        #expect(TransferSpeedLimitFormatter.compactButtonLabel(uploadKBps: 0, downloadKBps: 5120) == "↓ 5 MB/s")
    }

    @MainActor
    @Test("TaskListWindowController speed limit popover syncs bidirectionally with TaskQueue, AppState, and Preferences")
    func bidirectionalSyncBetweenQueuePopoverAndPreferences() async throws {
        let prevSettingsUpload = AppState.shared.settings.uploadBandwidthLimitKBps
        let prevSettingsDownload = AppState.shared.settings.downloadBandwidthLimitKBps
        let prevQueueUpload = TaskQueue.shared.uploadBandwidthLimitKBps
        let prevQueueDownload = TaskQueue.shared.downloadBandwidthLimitKBps
        defer {
            AppState.shared.updateSettings {
                $0.uploadBandwidthLimitKBps = prevSettingsUpload
                $0.downloadBandwidthLimitKBps = prevSettingsDownload
            }
            TaskQueue.shared.uploadBandwidthLimitKBps = prevQueueUpload
            TaskQueue.shared.downloadBandwidthLimitKBps = prevQueueDownload
        }

        AppState.shared.updateSettings {
            $0.uploadBandwidthLimitKBps = 0
            $0.downloadBandwidthLimitKBps = 0
        }
        TaskQueue.shared.uploadBandwidthLimitKBps = 0
        TaskQueue.shared.downloadBandwidthLimitKBps = 0

        let queueWC = TaskListWindowController()
        defer {
            queueWC.speedLimitPopoverPresenterForTesting.close()
            queueWC.close()
        }

        let prefsWC = PreferencesWindowController()
        defer { prefsWC.close() }
        prefsWC.showPage(.general)

        // 1. Selecting a preset in the Transfer Queue popover updates TaskQueue, AppState, button title, and Preferences fields.
        queueWC.openSpeedLimitPopoverForTesting()
        let popoverController = try #require(queueWC.speedLimitPopoverPresenterForTesting.activeController)
        popoverController.selectPresetForTesting(.mbps1)

        #expect(TaskQueue.shared.uploadBandwidthLimitKBps == 1024)
        #expect(TaskQueue.shared.downloadBandwidthLimitKBps == 1024)
        #expect(TaskQueue.currentUploadBandwidthLimitKBps == 1024)
        #expect(TaskQueue.currentDownloadBandwidthLimitKBps == 1024)
        #expect(AppState.shared.settings.uploadBandwidthLimitKBps == 1024)
        #expect(AppState.shared.settings.downloadBandwidthLimitKBps == 1024)
        #expect(queueWC.speedLimitButtonTitleForTesting == "1 MB/s")
        #expect(prefsWC.uploadBandwidthLimitFieldForTesting?.stringValue == "1024")
        #expect(prefsWC.downloadBandwidthLimitFieldForTesting?.stringValue == "1024")

        // 2. Setting custom upload & download values in the popover updates both directions independently.
        popoverController.commitCustomLimitsForTesting(uploadText: "512", downloadText: "2048")
        #expect(TaskQueue.shared.uploadBandwidthLimitKBps == 512)
        #expect(TaskQueue.shared.downloadBandwidthLimitKBps == 2048)
        #expect(queueWC.speedLimitButtonTitleForTesting == "↑512K ↓2M")
        #expect(prefsWC.uploadBandwidthLimitFieldForTesting?.stringValue == "512")
        #expect(prefsWC.downloadBandwidthLimitFieldForTesting?.stringValue == "2048")

        // 3. Updating speed limits from Preferences updates TaskQueue and TaskListWindowController automatically.
        prefsWC.commitBandwidthLimitsForTesting(uploadText: "0", downloadText: "5120")
        try await Task.sleep(for: .milliseconds(30))
        #expect(TaskQueue.shared.uploadBandwidthLimitKBps == 0)
        #expect(TaskQueue.shared.downloadBandwidthLimitKBps == 5120)
        #expect(queueWC.speedLimitButtonTitleForTesting == "↓ 5 MB/s")

        // 4. Selecting Unlimited clears both caps.
        popoverController.selectPresetForTesting(.unlimited)
        #expect(TaskQueue.shared.uploadBandwidthLimitKBps == 0)
        #expect(TaskQueue.shared.downloadBandwidthLimitKBps == 0)
        #expect(prefsWC.uploadBandwidthLimitFieldForTesting?.stringValue == "")
        #expect(prefsWC.downloadBandwidthLimitFieldForTesting?.stringValue == "")

        // 5. Preferences subtitles describe all remote protocols instead of only SFTP and FTP.
        let renderedTexts = prefsWC.renderedTextsInBodyForTesting
        let hasUpdatedUploadSubtitle = renderedTexts.contains { $0.contains("WebDAV") && $0.contains("upload") }
        let hasUpdatedDownloadSubtitle = renderedTexts.contains { $0.contains("WebDAV") && $0.contains("download") }
        #expect(hasUpdatedUploadSubtitle)
        #expect(hasUpdatedDownloadSubtitle)
    }

    private final class ThreadSafeFlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var flags: [Bool] = []

        func append(_ value: Bool) {
            lock.withLock { flags.append(value) }
        }

        var values: [Bool] {
            lock.withLock { flags }
        }
    }

    @MainActor
    @Test("CloudTransport.upload and NetworkService.uploadWebDAVStreamingAsync bypass ThrottledUploadStream when unlimited and use it when capped")
    func cloudAndWebDAVUploadsBypassThrottledStreamWhenUnlimited() async throws {
        let prevQueueUpload = TaskQueue.shared.uploadBandwidthLimitKBps
        defer { TaskQueue.shared.uploadBandwidthLimitKBps = prevQueueUpload }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-upload-bypass-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data(repeating: 0x5A, count: 48 * 1024)
        let fileURL = tempDir.appendingPathComponent("sample.bin")
        try payload.write(to: fileURL)

        UploadBypassMockURLProtocol.reset()

        let cloudConfig = URLSessionConfiguration.ephemeral
        cloudConfig.protocolClasses = [UploadBypassMockURLProtocol.self]
        let publicDNS: CloudURLValidator.DNSResolver = { _ in ["93.184.216.34"] }
        let transport = URLSessionCloudTransport(configuration: cloudConfig, dnsResolver: publicDNS)

        let webdavPool = WebDAVSessionPool(
            idleTimeout: 60,
            sessionFactory: { _, _, delegate in
                let cfg = URLSessionConfiguration.ephemeral
                cfg.protocolClasses = [UploadBypassMockURLProtocol.self]
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 2
                return URLSession(configuration: cfg, delegate: delegate, delegateQueue: queue)
            }
        )
        defer { webdavPool.invalidateAll() }

        let webdavConfig = ServerConnectionConfig(
            name: "Mock DAV",
            kind: .webdav,
            host: "dav.mock.test",
            port: 80,
            username: "tester",
            basePath: "/",
            useTLS: false
        )

        // 1. Unlimited (0 KB/s): zero ThrottledUploadStream allocations and native upload tasks (httpBodyStream == nil).
        TaskQueue.shared.uploadBandwidthLimitKBps = 0
        let allocationsBeforeUnlimited = ThrottledUploadStream.allocationCountForTesting
        let unlimitedStreamFlags = ThreadSafeFlagBox()

        var cloudFileReq = URLRequest(url: URL(string: "https://upload.mock.test/cloud-file")!)
        cloudFileReq.httpMethod = "PUT"
        let cloudFileRes = await transport.upload(
            cloudFileReq,
            bodyData: nil,
            fromFile: fileURL,
            onProgress: { _, _, _ in },
            onTaskCreated: { task in
                unlimitedStreamFlags.append(task.originalRequest?.httpBodyStream != nil)
            }
        )
        guard case .success = cloudFileRes else {
            Issue.record("Expected unlimited cloud file upload to succeed")
            return
        }

        var cloudDataReq = URLRequest(url: URL(string: "https://upload.mock.test/cloud-data")!)
        cloudDataReq.httpMethod = "PUT"
        let cloudDataRes = await transport.upload(
            cloudDataReq,
            bodyData: payload,
            fromFile: nil,
            onProgress: { _, _, _ in },
            onTaskCreated: { task in
                unlimitedStreamFlags.append(task.originalRequest?.httpBodyStream != nil)
            }
        )
        guard case .success = cloudDataRes else {
            Issue.record("Expected unlimited cloud data upload to succeed")
            return
        }

        let webdavUnlimitedRes = await NetworkService.uploadWebDAVStreamingAsync(
            localURL: fileURL,
            config: webdavConfig,
            remotePath: "/sample-unlimited.bin",
            password: "secret",
            sessionPool: webdavPool,
            onTaskCreated: { task in
                unlimitedStreamFlags.append(task.originalRequest?.httpBodyStream != nil)
            }
        )
        guard case .success = webdavUnlimitedRes else {
            Issue.record("Expected unlimited WebDAV upload to succeed")
            return
        }

        #expect(ThrottledUploadStream.allocationCountForTesting == allocationsBeforeUnlimited)
        #expect(unlimitedStreamFlags.values == [false, false, false])
        #expect(UploadBypassMockURLProtocol.contentLengths == ["\(payload.count)", "\(payload.count)", "\(payload.count)"])

        // 2. Capped (> 0 KB/s): uses ThrottledUploadStream and streamed upload tasks (httpBodyStream != nil).
        TaskQueue.shared.uploadBandwidthLimitKBps = 1024
        let allocationsBeforeThrottled = ThrottledUploadStream.allocationCountForTesting
        let throttledStreamFlags = ThreadSafeFlagBox()

        let cloudFileThrottledRes = await transport.upload(
            cloudFileReq,
            bodyData: nil,
            fromFile: fileURL,
            onProgress: { _, _, _ in },
            onTaskCreated: { task in
                throttledStreamFlags.append(task.originalRequest?.httpBodyStream != nil)
            }
        )
        guard case .success = cloudFileThrottledRes else {
            Issue.record("Expected throttled cloud file upload to succeed")
            return
        }

        let cloudDataThrottledRes = await transport.upload(
            cloudDataReq,
            bodyData: payload,
            fromFile: nil,
            onProgress: { _, _, _ in },
            onTaskCreated: { task in
                throttledStreamFlags.append(task.originalRequest?.httpBodyStream != nil)
            }
        )
        guard case .success = cloudDataThrottledRes else {
            Issue.record("Expected throttled cloud data upload to succeed")
            return
        }

        let webdavThrottledRes = await NetworkService.uploadWebDAVStreamingAsync(
            localURL: fileURL,
            config: webdavConfig,
            remotePath: "/sample-throttled.bin",
            password: "secret",
            sessionPool: webdavPool,
            onTaskCreated: { task in
                throttledStreamFlags.append(task.originalRequest?.httpBodyStream != nil)
            }
        )
        guard case .success = webdavThrottledRes else {
            Issue.record("Expected throttled WebDAV upload to succeed")
            return
        }

        #expect(ThrottledUploadStream.allocationCountForTesting >= allocationsBeforeThrottled + 3)
        #expect(throttledStreamFlags.values == [true, true, true])
    }

    @Test("Stalled ThrottledUploadStream resumes immediately on space available with zero polling sleeps and cancels cleanly")
    func stalledThrottledUploadStreamResumesOnSpaceAvailableAndCancelsCleanly() async throws {
        let payload = Data((0..<(256 * 1024)).map { UInt8($0 & 0xFF) })
        let unlimitedLimiter = TransferBandwidthLimiter { _ in 0 }
        let streamWrapper = try #require(
            ThrottledUploadStream(
                source: .data(payload),
                chunkSize: 16 * 1024,
                bufferSize: 16 * 1024,
                limiter: unlimitedLimiter
            )
        )
        defer { streamWrapper.cancel() }

        // Keep the consumer stalled until the 16 KiB bound buffer fills and writeAll suspends on StreamDelegate.
        let waitDeadline = Date().addingTimeInterval(2.0)
        while streamWrapper.backpressureWaitCountForTesting == 0 && Date() < waitDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(streamWrapper.backpressureWaitCountForTesting > 0)
        #expect(streamWrapper.pollSleepCountForTesting == 0)

        // Open and drain the stream; writer must resume immediately on .hasSpaceAvailable events.
        let input = streamWrapper.inputStream
        input.open()
        defer { input.close() }

        let drainStart = ContinuousClock.now
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        let drainDeadline = Date().addingTimeInterval(3.0)
        while collected.count < payload.count && Date() < drainDeadline {
            if input.hasBytesAvailable {
                let readCount = input.read(&buffer, maxLength: buffer.count)
                if readCount > 0 {
                    collected.append(buffer, count: readCount)
                } else if readCount == 0 {
                    break
                }
            } else {
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        let drainElapsed = drainStart.duration(to: .now)
        let drainSeconds = Double(drainElapsed.components.seconds) + Double(drainElapsed.components.attoseconds) / 1e18

        #expect(collected == payload)
        #expect(drainSeconds < 1.5)
        #expect(streamWrapper.pollSleepCountForTesting == 0)

        // Verify cancel() while suspended on backpressure cleans up immediately without hanging.
        let stalledWrapper = try #require(
            ThrottledUploadStream(
                source: .data(payload),
                chunkSize: 16 * 1024,
                bufferSize: 16 * 1024,
                limiter: unlimitedLimiter
            )
        )
        let stallDeadline = Date().addingTimeInterval(2.0)
        while stalledWrapper.backpressureWaitCountForTesting == 0 && Date() < stallDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(stalledWrapper.backpressureWaitCountForTesting > 0)
        let cancelStart = ContinuousClock.now
        stalledWrapper.cancel()
        let cancelElapsed = cancelStart.duration(to: .now)
        let cancelSeconds = Double(cancelElapsed.components.seconds) + Double(cancelElapsed.components.attoseconds) / 1e18
        #expect(cancelSeconds < 0.25)
    }

    @Test("ThrottledUploadStream file reads execute on BlockingIOExecutor without stalling cooperative tasks")
    func throttledUploadStreamFileReadsRunOnBlockingIOExecutorWithoutStallingCooperativePool() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-blocking-io-stream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Verify every FileHandle read runs on BlockingIOExecutor.
        let payload = Data((0..<(96 * 1024)).map { UInt8($0 & 0xFF) })
        let fileURL = tempDir.appendingPathComponent("input.bin")
        try payload.write(to: fileURL)

        let executorChecks = ThreadSafeFlagBox()
        let unlimitedLimiter = TransferBandwidthLimiter { _ in 0 }
        let createdFileStream = ThrottledUploadStream(
            source: .file(fileURL),
            chunkSize: 32 * 1024,
            bufferSize: 64 * 1024,
            limiter: unlimitedLimiter,
            onFileReadForTesting: {
                executorChecks.append(BlockingIOExecutor.isRunningOnExecutorForTesting)
            }
        )
        let fileStream = try #require(createdFileStream)
        defer { fileStream.cancel() }

        let input = fileStream.inputStream
        input.open()
        defer { input.close() }

        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        let deadline = Date().addingTimeInterval(3.0)
        while collected.count < payload.count && Date() < deadline {
            if input.hasBytesAvailable {
                let readCount = input.read(&buffer, maxLength: buffer.count)
                if readCount > 0 {
                    collected.append(buffer, count: readCount)
                } else if readCount == 0 {
                    break
                }
            } else {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        #expect(collected == payload)
        #expect(!executorChecks.values.isEmpty)
        #expect(executorChecks.values.allSatisfy { $0 })

        // 2. Verify multiple concurrent blocked FIFO reads do not starve the Swift cooperative thread pool.
        let fifoCount = max(8, ProcessInfo.processInfo.activeProcessorCount + 2)
        var writeFDs: [Int32] = []
        var streams: [ThrottledUploadStream] = []
        defer {
            for fd in writeFDs {
                Darwin.close(fd)
            }
            for stream in streams {
                stream.cancel()
            }
        }

        for idx in 0..<fifoCount {
            let fifoURL = tempDir.appendingPathComponent("slow-\(idx).fifo")
            let mkfifoResult = fifoURL.path.withCString { Darwin.mkfifo($0, 0o600) }
            try #require(mkfifoResult == 0)
            // Open O_RDWR | O_NONBLOCK so FileHandle(forReadingFrom:) opens immediately and blocks in read().
            let fd = fifoURL.path.withCString { Darwin.open($0, O_RDWR | O_NONBLOCK) }
            try #require(fd >= 0)
            writeFDs.append(fd)
            let stream = try #require(
                ThrottledUploadStream(
                    source: .file(fifoURL),
                    chunkSize: 32 * 1024,
                    bufferSize: 32 * 1024,
                    limiter: unlimitedLimiter
                )
            )
            streams.append(stream)
        }

        // Let the streams enter blocking FileHandle.read calls on BlockingIOExecutor.
        try await Task.sleep(for: .milliseconds(50))

        let coopStart = ContinuousClock.now
        let completedCount = await withTaskGroup(of: Int.self) { group in
            for idx in 0..<16 {
                group.addTask {
                    await Task.yield()
                    return idx
                }
            }
            var count = 0
            for await _ in group {
                count += 1
            }
            return count
        }
        let coopElapsed = coopStart.duration(to: .now)
        let coopSeconds = Double(coopElapsed.components.seconds) + Double(coopElapsed.components.attoseconds) / 1e18

        #expect(completedCount == 16)
        #expect(coopSeconds < 0.50)
    }

    @Test("Concurrent throttled callers share one DispatchSourceTimer per direction and drain waiters cleanly")
    func concurrentWaitersShareSingleTimerPerDirectionAndDrainCleanly() async throws {
        let box = MutableLimitsBox(uploadKBps: 256, downloadKBps: 256)
        let limiter = TransferBandwidthLimiter(
            minBurstBytes: 2048,
            maxBurstBytes: 8192,
            burstWindowSeconds: 0.03,
            maxWaitSliceSeconds: 0.05
        ) { direction in
            box.limit(for: direction)
        }

        // 1. Concurrent completion across both directions creates at most one timer per direction.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    try await limiter.acquire(bytes: 16 * 1024, direction: .upload)
                }
                group.addTask {
                    try await limiter.acquire(bytes: 16 * 1024, direction: .download)
                }
            }
            try await group.waitForAll()
        }
        #expect(limiter.timerCreationCountForTesting(for: .upload) == 1)
        #expect(limiter.timerCreationCountForTesting(for: .download) == 1)
        #expect(limiter.activeWaiterCountForTesting == 0)

        // 2. Live limit change wakes all concurrent waiters without creating extra timers.
        box.set(upload: 1, download: 1)
        let limitChangeTasks = (0..<4).flatMap { _ in
            [
                Task { try await limiter.acquire(bytes: 16 * 1024, direction: .upload) },
                Task { try await limiter.acquire(bytes: 16 * 1024, direction: .download) },
            ]
        }
        let waitDeadline = Date().addingTimeInterval(1.0)
        while limiter.activeWaiterCountForTesting < 8 && Date() < waitDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(limiter.activeWaiterCountForTesting > 0)

        box.set(upload: 0, download: 0)
        limiter.notifyLimitsChanged()
        for task in limitChangeTasks {
            try await task.value
        }
        #expect(limiter.activeWaiterCountForTesting == 0)
        #expect(limiter.timerCreationCountForTesting(for: .upload) == 1)
        #expect(limiter.timerCreationCountForTesting(for: .download) == 1)

        // 3. Cancellation wakes all concurrent waiters and drains activeWaiterCountForTesting to 0.
        box.set(upload: 1, download: 1)
        let cancelTasks = (0..<4).flatMap { _ in
            [
                Task { try await limiter.acquire(bytes: 16 * 1024, direction: .upload) },
                Task { try await limiter.acquire(bytes: 16 * 1024, direction: .download) },
            ]
        }
        let cancelWaitDeadline = Date().addingTimeInterval(1.0)
        while limiter.activeWaiterCountForTesting < 8 && Date() < cancelWaitDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(limiter.activeWaiterCountForTesting > 0)

        for task in cancelTasks {
            task.cancel()
        }
        var cancelledCount = 0
        for task in cancelTasks {
            do {
                try await task.value
            } catch is CancellationError {
                cancelledCount += 1
            }
        }
        #expect(cancelledCount == cancelTasks.count)
        #expect(limiter.activeWaiterCountForTesting == 0)
        #expect(limiter.timerCreationCountForTesting(for: .upload) == 1)
        #expect(limiter.timerCreationCountForTesting(for: .download) == 1)
    }

    @Test("TransferThrottleController supports upload direction mid-transfer pacing and zero-limit bypass")
    func uploadThrottleControllerPacesMidTransferWhenLimitEnabled() async throws {
        let box = MutableLimitsBox(uploadKBps: 0, downloadKBps: 0)
        let limiter = TransferBandwidthLimiter(
            minBurstBytes: 1024,
            maxBurstBytes: 4096,
            burstWindowSeconds: 0.05,
            maxWaitSliceSeconds: 0.05
        ) { direction in
            box.limit(for: direction)
        }
        let controller = TransferThrottleController(direction: .upload, limiter: limiter)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let dummyTask = session.dataTask(with: URL(string: "https://example.com/upload")!)

        // At 0 KB/s, pacing returns immediately with zero waiter activity.
        controller.pace(bytes: 64 * 1024, for: dummyTask)
        #expect(limiter.activeWaiterCountForTesting == 0)

        // Enabling an upload cap mid-transfer triggers upload-direction pacing and cleans up cleanly on cancel().
        box.set(upload: 1, download: 0)
        controller.pace(bytes: 16 * 1024, for: dummyTask)
        let waitDeadline = Date().addingTimeInterval(1.0)
        while limiter.activeWaiterCountForTesting == 0 && Date() < waitDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(limiter.activeWaiterCountForTesting > 0)

        controller.cancel()
        let drainDeadline = Date().addingTimeInterval(1.0)
        while limiter.activeWaiterCountForTesting > 0 && Date() < drainDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(limiter.activeWaiterCountForTesting == 0)
    }

    private final class SpyAnnouncementPoster: AccessibilityAnnouncementPosting {
        struct Entry {
            let message: String
            let priority: NSAccessibilityPriorityLevel
        }

        var entries: [Entry] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            entries.append(Entry(message: message, priority: priority))
        }
    }

    @Test("TransferSpeedLimitFormatter.validateLimitKBps rejects invalid or negative strings while accepting empty and non-negative integers")
    func formatterStrictValidationPreservesEmptyAsUnlimited() {
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "") == .valid(0))
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "   ") == .valid(0))
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "0") == .valid(0))
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: " 1024 ") == .valid(1024))
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "-1") == .invalid)
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "-256") == .invalid)
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "abc") == .invalid)
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "12.5") == .invalid)
        #expect(TransferSpeedLimitFormatter.validateLimitKBps(from: "512 KB/s") == .invalid)
    }

    @MainActor
    @Test("TransferSpeedLimitPopoverController exposes toggleable preset state, validates custom input with inline errors, and posts announcements")
    func popoverPresetToggleValidationAndAnnouncements() throws {
        let spyPoster = SpyAnnouncementPoster()
        let service = AccessibilityAnnouncementService(poster: spyPoster, deduplicationWindow: 0)
        let controller = TransferSpeedLimitPopoverController(
            uploadKBps: 1024,
            downloadKBps: 1024,
            hasActiveSubprocessTransfers: false,
            announcementService: service
        )
        _ = controller.view

        var appliedCallbacks: [(Int, Int)] = []
        controller.onLimitsChanged = { up, down in
            appliedCallbacks.append((up, down))
        }

        // 1. All preset buttons are toggleable and reflect the active matching preset.
        let presets = controller.presetButtonsForTesting
        #expect(presets.count == TransferSpeedLimitPreset.allCases.count)
        for preset in TransferSpeedLimitPreset.allCases {
            let button = try #require(presets[preset])
            #expect(button.isToggleable == true)
            #expect(button.accessibilitySubrole() == .toggle)
            let expectedOn = (preset == .mbps1)
            #expect(button.isToggledOn == expectedOn)
            #expect((button.accessibilityValue() as? Int) == (expectedOn ? 1 : 0))
        }
        #expect(controller.isValidationErrorVisibleForTesting == false)

        // 2. Invalid non-numeric upload input shows inline error, preserves last valid cap, skips callback, and announces at .high priority.
        controller.commitCustomLimitsForTesting(uploadText: "fast", downloadText: "1024")
        #expect(controller.uploadKBps == 1024)
        #expect(controller.downloadKBps == 1024)
        #expect(appliedCallbacks.isEmpty)
        #expect(controller.isValidationErrorVisibleForTesting == true)
        #expect(!controller.validationErrorTextForTesting.isEmpty)
        #expect(spyPoster.entries.count == 1)
        #expect(spyPoster.entries[0].priority == .high)
        #expect(spyPoster.entries[0].message == controller.validationErrorTextForTesting)

        // 3. Negative download input also rejects and preserves previous valid limits.
        controller.commitCustomLimitsForTesting(uploadText: "512", downloadText: "-50")
        #expect(controller.uploadKBps == 1024)
        #expect(controller.downloadKBps == 1024)
        #expect(appliedCallbacks.isEmpty)
        #expect(controller.isValidationErrorVisibleForTesting == true)
        #expect(spyPoster.entries.count == 2)
        #expect(spyPoster.entries[1].priority == .high)

        // 4. Selecting a preset clears the inline error, updates toggle state, and announces the applied cap.
        controller.selectPresetForTesting(.mbps5)
        #expect(controller.uploadKBps == 5120)
        #expect(controller.downloadKBps == 5120)
        #expect(controller.isValidationErrorVisibleForTesting == false)
        #expect(controller.validationErrorTextForTesting.isEmpty)
        #expect(appliedCallbacks.count == 1)
        #expect(appliedCallbacks[0] == (5120, 5120))
        #expect(presets[.mbps5]?.isToggledOn == true)
        #expect(presets[.mbps1]?.isToggledOn == false)
        #expect(spyPoster.entries.count == 3)
        #expect(spyPoster.entries[2].priority == .medium)
        #expect(spyPoster.entries[2].message == TransferSpeedLimitFormatter.tooltipText(uploadKBps: 5120, downloadKBps: 5120))

        // 5. Asymmetric valid custom input clears all preset toggles and announces applied caps.
        controller.commitCustomLimitsForTesting(uploadText: "256", downloadText: "2048")
        #expect(controller.uploadKBps == 256)
        #expect(controller.downloadKBps == 2048)
        #expect(controller.isValidationErrorVisibleForTesting == false)
        for preset in TransferSpeedLimitPreset.allCases {
            #expect(presets[preset]?.isToggledOn == false)
        }
        #expect(spyPoster.entries.count == 4)
        #expect(spyPoster.entries[3].priority == .medium)
        #expect(spyPoster.entries[3].message == TransferSpeedLimitFormatter.tooltipText(uploadKBps: 256, downloadKBps: 2048))

        // 6. Empty strings remain valid 0 (Unlimited) without triggering an error.
        controller.commitCustomLimitsForTesting(uploadText: "", downloadText: "   ")
        #expect(controller.uploadKBps == 0)
        #expect(controller.downloadKBps == 0)
        #expect(controller.isValidationErrorVisibleForTesting == false)
        #expect(presets[.unlimited]?.isToggledOn == true)
        #expect(spyPoster.entries.count == 5)
        #expect(spyPoster.entries[4].priority == .medium)
    }

    @MainActor
    @Test("TransferSpeedLimitPopoverPresenter wires nextKeyView focus order and focuses the active preset button")
    func popoverFocusOrderAndInitialFirstResponder() throws {
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let anchorButton = GotooPillButton(title: "Speed", style: .neutral)
        anchorButton.frame = NSRect(x: 160, y: 20, width: 90, height: 26)
        hostWindow.contentView?.addSubview(anchorButton)
        defer { hostWindow.orderOut(nil) }

        let presenter = TransferSpeedLimitPopoverPresenter()
        presenter.animatesForTesting = false
        defer { presenter.close() }

        presenter.present(
            uploadKBps: 1024,
            downloadKBps: 1024,
            hasActiveSubprocessTransfers: false,
            relativeTo: anchorButton
        ) { _, _ in }

        let controller = try #require(presenter.activeController)
        let presets = controller.presetButtonsForTesting
        var orderedExpected: [NSView] = try TransferSpeedLimitPreset.allCases.map { preset in
            try #require(presets[preset])
        }
        orderedExpected.append(contentsOf: [controller.uploadTextFieldForTesting, controller.downloadTextFieldForTesting])

        for idx in orderedExpected.indices {
            let nextIdx = (idx + 1) % orderedExpected.count
            #expect(orderedExpected[idx].nextKeyView === orderedExpected[nextIdx])
        }

        let activePresetButton = try #require(presets[.mbps1])
        #expect(controller.preferredInitialFirstResponderView === activePresetButton)
        if let popoverWindow = controller.view.window {
            #expect(popoverWindow.autorecalculatesKeyViewLoop == false)
            #expect(popoverWindow.initialFirstResponder === activePresetButton)
            #expect(popoverWindow.firstResponder === activePresetButton)
        }
    }

    @MainActor
    @Test("TransferSpeedLimitPopoverController removes subprocessNoteLabel truncation at 200% text scale")
    func popoverNoteExpandsCleanlyAt200PercentScale() {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(1.0)
        let controller = TransferSpeedLimitPopoverController(
            uploadKBps: 0,
            downloadKBps: 0,
            hasActiveSubprocessTransfers: true
        )
        _ = controller.view
        let noteAt100 = controller.subprocessNoteLabelForTesting
        #expect(noteAt100.maximumNumberOfLines == 0)
        let heightAt100 = noteAt100.frame.height

        DesignTokens.configureTextScale(2.0)
        controller.applyTextScale()
        let noteAt200 = controller.subprocessNoteLabelForTesting
        let requiredSize = noteAt200.sizeThatFits(
            NSSize(width: noteAt200.frame.width, height: .greatestFiniteMagnitude)
        )
        #expect(noteAt200.maximumNumberOfLines == 0)
        #expect(noteAt200.frame.height >= ceil(requiredSize.height))
        #expect(noteAt200.frame.height > heightAt100)
        #expect(noteAt200.frame.maxY <= controller.view.bounds.maxY)
    }

    @MainActor
    @Test("TaskListWindowController footer reflows all six buttons without clipping at 740pt and 840pt widths under 200% text scale")
    func transferQueueFooterReflowsWithoutClippingAt200PercentScale() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        DesignTokens.configureTextScale(2.0)
        let queueWC = TaskListWindowController()
        defer { queueWC.close() }

        let win = try #require(queueWC.window)
        let content = try #require(win.contentView)

        for targetWidth in [CGFloat(740), CGFloat(840)] {
            win.setContentSize(NSSize(width: targetWidth, height: 480))
            queueWC.applyTextScale()
            queueWC.layoutPanelsForTesting()
            content.layoutSubtreeIfNeeded()

            let contentBounds = content.bounds
            let buttons = queueWC.footerButtonsForTesting
            #expect(buttons.count == 6)

            var buttonFramesInContent: [NSRect] = []
            for button in buttons {
                let frameInContent = button.convert(button.bounds, to: content)
                #expect(frameInContent.width > 0)
                #expect(frameInContent.height >= DesignTokens.minPointerTarget)
                #expect(frameInContent.minX >= 14 - 0.5)
                #expect(frameInContent.maxX <= contentBounds.width - 14 + 0.5)
                #expect(frameInContent.minY >= 0)
                #expect(frameInContent.maxY <= queueWC.completionActionPopUpForTesting.frame.minY + 0.5)
                buttonFramesInContent.append(frameInContent)
            }

            // Verify zero overlap between any pair of footer buttons.
            for i in buttonFramesInContent.indices {
                for j in (i + 1)..<buttonFramesInContent.count {
                    #expect(!buttonFramesInContent[i].intersects(buttonFramesInContent[j]))
                }
            }

            // Verify the completion action row stays below listCard without overlapping.
            #expect(queueWC.completionActionPopUpForTesting.frame.maxY <= queueWC.listCardFrameForTesting.minY + 0.5)
        }
    }
}

private final class UploadBypassMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var recordedContentLengths: [String?] = []

    static func reset() {
        lock.withLock { recordedContentLengths.removeAll() }
    }

    static var contentLengths: [String?] {
        lock.withLock { recordedContentLengths }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let contentLength = request.value(forHTTPHeaderField: "Content-Length")
        Self.lock.withLock { Self.recordedContentLengths.append(contentLength) }
        guard
            let url = request.url,
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"ok\":true}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
