import AppKit
import Foundation
import Testing
@testable import GotooAI
@testable import GotooCore

private final class LockedTestArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.withLock { storage.append(element) }
    }

    var values: [Element] {
        lock.withLock { storage }
    }
}

@Suite("ToolOperationBar and Cooperative Cancellation Tests")
@MainActor
struct ToolOperationBarAndCancellationTests {

    @Test("ToolOperationBar manages determinate/indeterminate states, cancel callback, and theme updates")
    func toolOperationBarLifecycle() {
        let bar = ToolOperationBar(frame: NSRect(x: 0, y: 0, width: 320, height: 28))
        #expect(bar.isHidden)
        #expect(!bar.isRunning)

        var cancelCount = 0
        bar.onCancel = { cancelCount += 1 }

        bar.startIndeterminate(status: "Scanning…")
        #expect(!bar.isHidden)
        #expect(bar.isRunning)
        #expect(bar.progressIndicator.isIndeterminate)
        #expect(bar.statusLabel.stringValue == "Scanning…")
        #expect(bar.cancelButton.isEnabled)

        bar.update(progress: .determinate(completed: 2, total: 4, message: "2 / 4"))
        #expect(!bar.progressIndicator.isIndeterminate)
        #expect(bar.progressIndicator.doubleValue == 0.5)
        #expect(bar.statusLabel.stringValue == "2 / 4")

        bar.applyTheme()
        bar.cancelButton.performClick(nil)
        #expect(cancelCount == 1)

        bar.stop(hide: true)
        #expect(bar.isHidden)
        #expect(!bar.isRunning)
        #expect(!bar.cancelButton.isEnabled)
    }

    @Test("FileService.computeHashes stops within one 256 KB chunk when cancelled and emits byte progress")
    func fileServiceComputeHashesCancellation() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-hash-cancel-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("payload.bin")
        let totalSize = 1024 * 1024
        try Data(repeating: 0x3C, count: totalSize).write(to: fileURL)

        // 1. Pre-cancelled stops immediately
        let preToken = ToolOperationCancelToken()
        preToken.cancel()
        if case .success = FileService.computeHashes(for: fileURL, isCancelled: preToken.isCancelledClosure) {
            Issue.record("Expected pre-cancelled computeHashes to fail")
        }

        // 2. Cancelling after first 256 KB chunk stops before reading the rest of the file
        let chunkToken = ToolOperationCancelToken()
        let recordedBytes = LockedTestArray<Int64>()
        let cancelledRes = FileService.computeHashes(
            for: fileURL,
            isCancelled: chunkToken.isCancelledClosure,
            onProgress: { bytesRead, _ in
                recordedBytes.append(bytesRead)
                chunkToken.cancel()
            }
        )
        if case .success = cancelledRes {
            Issue.record("Expected mid-stream cancelled computeHashes to fail")
        }
        #expect(recordedBytes.values.count == 1)
        #expect(recordedBytes.values.first == Int64(256 * 1024))

        // 3. Full run emits monotonically increasing progress and computes valid hashes
        let fullProgress = LockedTestArray<Int64>()
        let fullTotals = LockedTestArray<Int64>()
        let fullRes = FileService.computeHashes(
            for: fileURL,
            onProgress: { read, total in
                fullProgress.append(read)
                fullTotals.append(total)
            }
        )
        guard case .success(let hashes) = fullRes else {
            Issue.record("Expected full computeHashes to succeed")
            return
        }
        #expect(hashes.byteCount == Int64(totalSize))
        #expect(fullProgress.values.count == 4)
        #expect(fullProgress.values.last == Int64(totalSize))
        #expect(fullTotals.values.last == Int64(totalSize))
    }

    @Test("FolderSyncService.execute reports per-item progress and stops cleanly on cancellation")
    func folderSyncExecuteProgressAndCancellation() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-sync-cancel-\(UUID().uuidString)", isDirectory: true)
        let leftDir = tempRoot.appendingPathComponent("left", isDirectory: true)
        let rightDir = tempRoot.appendingPathComponent("right", isDirectory: true)
        try fm.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: rightDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        var syncItems: [FolderSyncItem] = []
        for idx in 1...4 {
            let name = "file\(idx).txt"
            try Data("hello \(idx)".utf8).write(to: leftDir.appendingPathComponent(name))
            syncItems.append(
                FolderSyncItem(
                    id: name,
                    relativePath: name,
                    status: .onlyLeft,
                    action: .copyToRight,
                    isIncluded: true,
                    leftSize: 8,
                    rightSize: nil,
                    leftModified: Date(),
                    rightModified: nil
                )
            )
        }

        // 1. Cancel after first item completes
        let token = ToolOperationCancelToken()
        let progressCompleted = LockedTestArray<Int>()
        let progressTotals = LockedTestArray<Int>()
        let cancelledResult = FolderSyncService.execute(
            items: syncItems,
            leftRoot: leftDir,
            rightRoot: rightDir,
            isCancelled: token.isCancelledClosure,
            onProgress: { completed, total in
                progressCompleted.append(completed)
                progressTotals.append(total)
                if completed >= 1 {
                    token.cancel()
                }
            }
        )
        #expect(cancelledResult.cancelled)
        #expect(cancelledResult.succeeded == 1)
        #expect(progressCompleted.values.contains(0))
        #expect(progressCompleted.values.contains(1))
        #expect(progressTotals.values.allSatisfy { $0 == 4 })

        // 2. Async endpoint overload forwards progress to completion
        let asyncCompleted = LockedTestArray<Int>()
        let asyncTotals = LockedTestArray<Int>()
        let fullResult = await FolderSyncService.execute(
            items: syncItems,
            left: LocalSyncEndpoint(rootURL: leftDir),
            right: LocalSyncEndpoint(rootURL: rightDir),
            onProgress: { completed, total in
                asyncCompleted.append(completed)
                asyncTotals.append(total)
            }
        )
        #expect(!fullResult.cancelled)
        #expect(fullResult.succeeded == 4)
        #expect(asyncCompleted.values.last == 4)
        #expect(asyncTotals.values.last == 4)
    }

    @Test("ArchiveInspectorWindowController cancels loadTask and extractTask on close and Cancel button")
    func archiveInspectorCloseCancelsExtractTask() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-arc-cancel-\(UUID().uuidString)", isDirectory: true)
        let srcDir = tempRoot.appendingPathComponent("src", isDirectory: true)
        let outDir = tempRoot.appendingPathComponent("out", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        try Data("archive payload".utf8).write(to: srcDir.appendingPathComponent("note.txt"))
        let zipURL = tempRoot.appendingPathComponent("sample.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProc.currentDirectoryURL = srcDir
        zipProc.arguments = ["-q", "-r", zipURL.path, "note.txt"]
        try zipProc.run()
        zipProc.waitUntilExit()
        try #require(zipProc.terminationStatus == 0)

        let controller = ArchiveInspectorWindowController(archiveURL: zipURL)
        await controller.waitForLoadForTesting()
        #expect(!controller.operationBarForTesting.isRunning)

        #expect(controller.selectEntry(named: "note.txt"))
        controller.performSelectiveExtractForTesting(to: outDir)
        #expect(controller.isExtractingForTesting)
        #expect(controller.hasActiveExtractTaskForTesting)
        #expect(controller.operationBarForTesting.isRunning)

        // Cancel button must cancel extractTask and stop ToolOperationBar immediately,
        // while closing the window cancels read-only loadTask without aborting in-flight extractions.
        controller.cancelActiveOperation()
        #expect(!controller.isExtractingForTesting)
        #expect(!controller.hasActiveExtractTaskForTesting)
        #expect(!controller.operationBarForTesting.isRunning)

        controller.loadArchive()
        #expect(controller.hasActiveLoadTaskForTesting)
        controller.close()
        #expect(!controller.hasActiveLoadTaskForTesting)
        #expect(!controller.operationBarForTesting.isRunning)
    }

    @Test("Tool windows wire ToolOperationBar and cancel cleanly without leaking state")
    func toolWindowsCancelControls() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gotoo-tool-bars-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("data.bin")
        try Data(repeating: 0x11, count: 1024).write(to: sampleFile)

        // FileHashWindowController
        let hashWC = FileHashWindowController(url: sampleFile)
        hashWC.cancelHashing()
        #expect(!hashWC.hasActiveHashTaskForTesting)
        #expect(!hashWC.operationBarForTesting.isRunning)
        hashWC.window?.close()

        // ConvertImageWindowController
        let convertWC = ConvertImageWindowController(entries: [])
        #expect(convertWC.operationBarForTesting.isHidden)
        convertWC.window?.close()

        // DedupeStudioWindowController
        let dedupeWC = DedupeStudioWindowController(directory: tempDir, precomputedGroups: [], embedded: true)
        dedupeWC.cancelActiveScan()
        #expect(!dedupeWC.isScanningForTesting)
        #expect(!dedupeWC.operationBarForTesting.isRunning)

        // FolderSyncWindowController cancels in place without closing window
        let syncWC = FolderSyncWindowController(leftURL: tempDir, rightURL: tempDir)
        syncWC.cancelActiveOperation()
        #expect(!syncWC.hasActiveScanForTesting)
        #expect(!syncWC.operationBarForTesting.isRunning)
        syncWC.window?.close()
    }
}
