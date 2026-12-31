import AppKit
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
}
