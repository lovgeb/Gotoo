import AppKit
import Foundation
import Testing
import os
@testable import GotooCore

@Suite("Remote Folder Size Calculation Tests", .serialized)
struct RemoteFolderSizeCalculationTests {

    private final class AtomicCounter: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: 0)

        var value: Int { state.withLock { $0 } }

        func increment() {
            state.withLock { $0 += 1 }
        }
    }

    private final class AtomicFlag: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: false)

        var value: Bool { state.withLock { $0 } }

        func setTrue() {
            state.withLock { $0 = true }
        }
    }

    @Test("buildRemoteDirectorySizeCommand safely shell-quotes spaces, quotes, and metacharacters")
    func buildRemoteDirectorySizeCommandQuoting() {
        let simple = NetworkService.buildRemoteDirectorySizeCommand(remotePath: "/var/log/app/")
        #expect(simple == "du -sk '/var/log/app'")

        let tricky = NetworkService.buildRemoteDirectorySizeCommand(remotePath: "/srv/it's $(rm -rf /); data")
        #expect(tricky == "du -sk '/srv/it'\\''s $(rm -rf /); data'")

        let empty = NetworkService.buildRemoteDirectorySizeCommand(remotePath: "   ")
        #expect(empty == "du -sk '/'")
    }

    @Test("parseRemoteDUOutput parses kilobytes into bytes and rejects invalid input")
    func parseRemoteDUOutputCases() {
        #expect(NetworkService.parseRemoteDUOutput("128\t/var/www\n") == 128 * 1024)
        #expect(NetworkService.parseRemoteDUOutput("   4096   /path with spaces\r\n") == 4096 * 1024)
        #expect(NetworkService.parseRemoteDUOutput("0\t/empty\n") == 0)
        #expect(NetworkService.parseRemoteDUOutput("du: cannot read '/root': Permission denied\n512\t/srv\n") == 512 * 1024)
        #expect(NetworkService.parseRemoteDUOutput("") == nil)
        #expect(NetworkService.parseRemoteDUOutput("-5\t/bad\n") == nil)
        #expect(NetworkService.parseRemoteDUOutput("not-a-number\t/srv\n") == nil)
        #expect(NetworkService.parseRemoteDUOutput("\(Int64.max)\t/huge\n") == Int64.max)
    }

    @Test("SFTP size calculation prefers du -sk fast path when SSH shell succeeds")
    func sftpUsesShellDUFastPath() async throws {
        let listCalls = AtomicCounter()
        let result = await NetworkService.calculateSFTPDirectorySize(
            remotePath: "/srv/releases",
            runShellDU: { command in
                #expect(command == "du -sk '/srv/releases'")
                return .success("2048\t/srv/releases\n")
            },
            listDirectory: { _ in
                listCalls.increment()
                return .success([])
            }
        )

        let stats = try result.get()
        #expect(stats.bytes == 2048 * 1024)
        #expect(stats.itemCount == nil)
        #expect(stats.usedShellDU == true)
        #expect(listCalls.value == 0)
    }

    @Test("SFTP size calculation falls back to recursive listSFTP when SSH shell is rejected")
    func sftpFallsBackToRecursiveListingWhenShellRejected() async throws {
        let tree: [String: [FileEntry]] = [
            "/srv/data": [
                FileEntry(url: try #require(URL(string: "sftp://host/srv/data/a.bin")), name: "a.bin", isDirectory: false, fileSize: 1200, isRemote: true),
                FileEntry(url: try #require(URL(string: "sftp://host/srv/data/sub")), name: "sub", isDirectory: true, fileSize: nil, isRemote: true),
            ],
            "/srv/data/sub": [
                FileEntry(url: try #require(URL(string: "sftp://host/srv/data/sub/b.bin")), name: "b.bin", isDirectory: false, fileSize: 800, isRemote: true)
            ],
        ]

        let result = await NetworkService.calculateSFTPDirectorySize(
            remotePath: "/srv/data",
            runShellDU: { _ in
                .failure(FileOpError(message: "This service allows sftp connections only."))
            },
            listDirectory: { path in
                .success(tree[path] ?? [])
            }
        )

        let stats = try result.get()
        #expect(stats.bytes == 2000)
        #expect(stats.itemCount == 3)
        #expect(stats.usedShellDU == false)
    }

    @Test("WebDAV and FTP traversal guards against symlink loops, duplicate paths, and excessive depth")
    func traversalCycleGuardSymlinkSkipAndDepthCap() async throws {
        let visitCount = AtomicCounter()
        let tree: [String: [FileEntry]] = [
            "/root": [
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/root/file1.txt")),
                    name: "file1.txt",
                    isDirectory: false,
                    fileSize: 500,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/root/loop-link")),
                    name: "loop-link",
                    isDirectory: true,
                    isSymlink: true,
                    fileSize: nil,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/root/nested/")),
                    name: "nested",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
            ],
            "/root/nested": [
                // Cycle pointing back to /root via unnormalized path
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com//root/")),
                    name: "back-to-root",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/root/nested/file2.txt")),
                    name: "file2.txt",
                    isDirectory: false,
                    fileSize: 700,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/root/nested/deep")),
                    name: "deep",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
            ],
            "/root/nested/deep": [
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/root/nested/deep/too-deep.txt")),
                    name: "too-deep.txt",
                    isDirectory: false,
                    fileSize: 9999,
                    isRemote: true
                )
            ],
        ]

        let result = await NetworkService.calculateDirectorySizeByTraversal(
            rootPath: "/root/",
            maxDepth: 1,
            listDirectory: { path in
                visitCount.increment()
                return .success(tree[path] ?? [])
            }
        )

        let stats = try result.get()
        #expect(stats.bytes == 1200)
        #expect(stats.itemCount == 6)
        #expect(stats.reachedDepthLimit == true)
        #expect(visitCount.value == 2)
    }

    @Test("Cancellation stops SFTP shell calculation without falling back to listing")
    func cancellationStopsSFTPWithoutFallback() async {
        let listCalls = AtomicCounter()
        let task = Task {
            await NetworkService.calculateSFTPDirectorySize(
                remotePath: "/srv/large",
                runShellDU: { _ in
                    try? await Task.sleep(for: .seconds(5))
                    return .failure(FileOpError(message: "cancelled"))
                },
                listDirectory: { _ in
                    listCalls.increment()
                    return .success([])
                }
            )
        }
        task.cancel()
        let result = await task.value
        if case .success = result {
            Issue.record("Expected cancelled remote size calculation to fail")
        }
        #expect(listCalls.value == 0)
    }

    @MainActor
    @Test("FileInfoWindowController triggers on-demand remote size calculation, surfaces errors, and cancels on close")
    func fileInfoRemoteSizeLifecycle() async throws {
        _ = NSApplication.shared
        let folderURL = try #require(URL(string: "sftp://example.com/srv/project"))
        let remoteFolder = FileEntry(
            url: folderURL,
            name: "project",
            isDirectory: true,
            fileSize: nil,
            isRemote: true
        )

        let successContext = FileInfoWindowController.RemoteSizeContext(
            serverKind: .sftp,
            onCalculateSize: {
                .success(NetworkService.RemoteDirectorySizeResult(bytes: 3072, itemCount: 5, usedShellDU: false))
            }
        )
        let ctrl = FileInfoWindowController(entry: remoteFolder, remoteSizeContext: successContext)
        defer { ctrl.close() }

        #expect(ctrl.isCalculateRemoteSizeButtonVisibleForTesting == true)
        #expect(ctrl.displayedSizeText == "—")

        ctrl.triggerCalculateRemoteSizeForTesting()
        await ctrl.waitForPendingOperationsForTesting()
        #expect(ctrl.displayedSizeText.contains("3072"))
        #expect(ctrl.displayedSizeText.contains("5"))
        #expect(ctrl.isCalculatingRemoteSizeForTesting == false)

        // Error case surfaces message in status hint
        let errorContext = FileInfoWindowController.RemoteSizeContext(
            serverKind: .ftp,
            onCalculateSize: {
                .failure(FileOpError(message: "Permission denied"))
            }
        )
        ctrl.updateSelection(entries: [remoteFolder], remoteSizeContext: errorContext)
        ctrl.triggerCalculateRemoteSizeForTesting()
        await ctrl.waitForPendingOperationsForTesting()
        #expect(ctrl.displayedSizeText == "—")
        #expect(ctrl.statusHintTextForTesting == "Permission denied")

        // Closing the window cancels any in-flight calculation
        let cancelled = AtomicFlag()
        let slowContext = FileInfoWindowController.RemoteSizeContext(
            serverKind: .webdav,
            onCalculateSize: {
                await withTaskCancellationHandler {
                    try? await Task.sleep(for: .seconds(5))
                    return .success(NetworkService.RemoteDirectorySizeResult(bytes: 1024, itemCount: 1))
                } onCancel: {
                    cancelled.setTrue()
                }
            }
        )
        ctrl.updateSelection(entries: [remoteFolder], remoteSizeContext: slowContext)
        ctrl.triggerCalculateRemoteSizeForTesting()
        #expect(ctrl.isCalculatingRemoteSizeForTesting == true)
        await Task.yield()
        ctrl.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: ctrl.window))
        #expect(ctrl.isCalculatingRemoteSizeForTesting == false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(cancelled.value == true)
    }

    @Test("defaultRemoteDirectorySizeConcurrency matches protocol-aware worker caps and SFTP fallback uses bounded concurrency")
    func protocolAwareDefaultConcurrencyLimits() async throws {
        #expect(NetworkService.defaultRemoteDirectorySizeConcurrency(for: .webdav) == 4)
        #expect(NetworkService.defaultRemoteDirectorySizeConcurrency(for: .sftp) == 3)
        #expect(NetworkService.defaultRemoteDirectorySizeConcurrency(for: .ssh) == 3)
        #expect(NetworkService.defaultRemoteDirectorySizeConcurrency(for: .ftp) == 2)
        #expect(NetworkService.defaultRemoteDirectorySizeConcurrency(for: .smb) == 1)

        var tree: [String: [FileEntry]] = [:]
        var rootEntries: [FileEntry] = []
        for idx in 1...6 {
            let dirPath = "/srv/sftp-dir-\(idx)"
            rootEntries.append(
                FileEntry(
                    url: try #require(URL(string: "sftp://host\(dirPath)")),
                    name: "sftp-dir-\(idx)",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                )
            )
            tree[dirPath] = [
                FileEntry(
                    url: try #require(URL(string: "sftp://host\(dirPath)/file.bin")),
                    name: "file.bin",
                    isDirectory: false,
                    fileSize: 256,
                    isRemote: true
                )
            ]
        }
        tree["/srv"] = rootEntries
        let immutableTree = tree

        struct InFlightMetrics: Sendable {
            var current = 0
            var peak = 0
        }
        let metrics = OSAllocatedUnfairLock(initialState: InFlightMetrics())

        let result = await NetworkService.calculateSFTPDirectorySize(
            remotePath: "/srv",
            runShellDU: { _ in
                .failure(FileOpError(message: "sftp only"))
            },
            listDirectory: { path in
                metrics.withLock { state in
                    state.current += 1
                    if state.current > state.peak {
                        state.peak = state.current
                    }
                }
                if path != "/srv" {
                    try? await Task.sleep(for: .milliseconds(40))
                }
                metrics.withLock { state in
                    state.current -= 1
                }
                return .success(immutableTree[path] ?? [])
            }
        )

        let stats = try result.get()
        let snapshot = metrics.withLock { $0 }
        #expect(stats.bytes == 6 * 256)
        #expect(stats.itemCount == 12)
        #expect(stats.usedShellDU == false)
        #expect(snapshot.peak > 1)
        #expect(snapshot.peak <= 3)
    }

    @Test("calculateDirectorySizeByTraversal bounds concurrency, speeds up nested trees, and matches serial traversal exactly")
    func concurrentBFSBoundsSpeedupAndParity() async throws {
        var tree: [String: [FileEntry]] = [:]
        var rootEntries: [FileEntry] = [
            FileEntry(
                url: try #require(URL(string: "https://dav.example.com/srv/dot")),
                name: ".",
                isDirectory: true,
                fileSize: nil,
                isRemote: true
            ),
            FileEntry(
                url: try #require(URL(string: "https://dav.example.com/srv/dotdot")),
                name: "..",
                isDirectory: true,
                fileSize: nil,
                isRemote: true
            ),
            FileEntry(
                url: try #require(URL(string: "https://dav.example.com/srv/root.bin")),
                name: "root.bin",
                isDirectory: false,
                fileSize: 1000,
                isRemote: true
            ),
            FileEntry(
                url: try #require(URL(string: "https://dav.example.com/srv/link-dir")),
                name: "link-dir",
                isDirectory: true,
                isSymlink: true,
                fileSize: 42,
                isRemote: true
            ),
        ]

        for idx in 1...6 {
            let branchPath = "/srv/branch-\(idx)"
            let deepPath = "\(branchPath)/deep"
            let tooDeepPath = "\(deepPath)/leaf"
            rootEntries.append(
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(branchPath)/")),
                    name: "branch-\(idx)",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                )
            )
            tree[branchPath] = [
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(branchPath)/a.bin")),
                    name: "a.bin",
                    isDirectory: false,
                    fileSize: 500,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(deepPath)")),
                    name: "deep",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
                // Duplicate and cyclic paths must be deduplicated before enqueueing.
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com//srv/")),
                    name: "back-to-root",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/srv/branch-1/")),
                    name: "dup-branch-1",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
            ]
            tree[deepPath] = [
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(deepPath)/b.bin")),
                    name: "b.bin",
                    isDirectory: false,
                    fileSize: 250,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(tooDeepPath)")),
                    name: "leaf",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
            ]
            tree[tooDeepPath] = [
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(tooDeepPath)/ignored.bin")),
                    name: "ignored.bin",
                    isDirectory: false,
                    fileSize: 9999,
                    isRemote: true
                )
            ]
        }
        tree["/srv"] = rootEntries
        let immutableTree = tree

        struct ListingMetrics: Sendable {
            var currentInFlight = 0
            var peakInFlight = 0
            var listedPaths: [String] = []
        }

        func makeDelayedLister(
            delayMs: Int,
            metrics: OSAllocatedUnfairLock<ListingMetrics>
        ) -> @Sendable (String) async -> Result<[FileEntry], FileOpError> {
            { path in
                metrics.withLock { state in
                    state.currentInFlight += 1
                    if state.currentInFlight > state.peakInFlight {
                        state.peakInFlight = state.currentInFlight
                    }
                    state.listedPaths.append(path)
                }
                if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                }
                metrics.withLock { state in
                    state.currentInFlight -= 1
                }
                return .success(immutableTree[path] ?? [])
            }
        }

        let clock = ContinuousClock()

        let serialMetrics = OSAllocatedUnfairLock(initialState: ListingMetrics())
        let serialStart = clock.now
        let serialStats = try await NetworkService.calculateDirectorySizeByTraversal(
            rootPath: "/srv/",
            maxDepth: 2,
            maxConcurrency: 1,
            listDirectory: makeDelayedLister(delayMs: 35, metrics: serialMetrics)
        ).get()
        let serialElapsed = clock.now - serialStart

        let concurrentMetrics = OSAllocatedUnfairLock(initialState: ListingMetrics())
        let concurrentStart = clock.now
        let concurrentStats = try await NetworkService.calculateDirectorySizeByTraversal(
            rootPath: "/srv/",
            maxDepth: 2,
            maxConcurrency: 4,
            listDirectory: makeDelayedLister(delayMs: 35, metrics: concurrentMetrics)
        ).get()
        let concurrentElapsed = clock.now - concurrentStart

        let serialSnapshot = serialMetrics.withLock { $0 }
        let concurrentSnapshot = concurrentMetrics.withLock { $0 }

        #expect(serialSnapshot.peakInFlight == 1)
        #expect(concurrentSnapshot.peakInFlight > 1)
        #expect(concurrentSnapshot.peakInFlight <= 4)
        #expect(concurrentSnapshot.listedPaths.first == "/srv")
        #expect(concurrentElapsed < serialElapsed)

        #expect(concurrentStats == serialStats)
        #expect(concurrentStats.bytes == 1000 + 42 + 6 * (500 + 250))
        #expect(concurrentStats.reachedDepthLimit == true)
        #expect(Set(concurrentSnapshot.listedPaths).count == concurrentSnapshot.listedPaths.count)
        #expect(concurrentSnapshot.listedPaths.count == 13)

        // maxConcurrency < 1 clamps to 1 worker.
        let clampedMetrics = OSAllocatedUnfairLock(initialState: ListingMetrics())
        let clampedStats = try await NetworkService.calculateDirectorySizeByTraversal(
            rootPath: "/srv",
            maxDepth: 1,
            maxConcurrency: 0,
            listDirectory: makeDelayedLister(delayMs: 5, metrics: clampedMetrics)
        ).get()
        #expect(clampedMetrics.withLock { $0.peakInFlight } == 1)
        #expect(clampedStats.reachedDepthLimit == true)
    }

    @Test("calculateDirectorySizeByTraversal cancels in-flight workers and skips pending queue items on parent cancellation")
    func concurrentBFSCancellationStopsWorkersAndQueue() async throws {
        var tree: [String: [FileEntry]] = [:]
        var rootEntries: [FileEntry] = []
        for idx in 1...6 {
            let dirPath = "/srv/dir-\(idx)"
            rootEntries.append(
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(dirPath)")),
                    name: "dir-\(idx)",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                )
            )
            tree[dirPath] = [
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com\(dirPath)/nested")),
                    name: "nested",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                )
            ]
        }
        tree["/srv"] = rootEntries
        let immutableTree = tree

        let startedSubdirs = AtomicCounter()
        let cancelledWorkers = AtomicCounter()

        let task = Task {
            await NetworkService.calculateDirectorySizeByTraversal(
                rootPath: "/srv",
                maxDepth: 4,
                maxConcurrency: 2,
                listDirectory: { path in
                    if path == "/srv" {
                        return .success(immutableTree[path] ?? [])
                    }
                    startedSubdirs.increment()
                    return await withTaskCancellationHandler {
                        try? await Task.sleep(for: .seconds(5))
                        return .success(immutableTree[path] ?? [])
                    } onCancel: {
                        cancelledWorkers.increment()
                    }
                }
            )
        }

        for _ in 0..<200 {
            if startedSubdirs.value >= 2 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(startedSubdirs.value == 2)

        let clock = ContinuousClock()
        let cancelStart = clock.now
        task.cancel()
        let result = await task.value
        let cancelElapsed = clock.now - cancelStart

        if case .success = result {
            Issue.record("Expected cancelled traversal to return failure")
        }
        #expect(cancelledWorkers.value >= 1)
        #expect(startedSubdirs.value < 6)
        #expect(cancelElapsed < .seconds(2))
    }

    @Test("calculateDirectorySizeByTraversal cancels sibling workers and returns subdirectory error cleanly")
    func concurrentBFSErrorCancelsRemainingWorkers() async throws {
        // Root error fails immediately before creating worker fan-out.
        let rootCalls = AtomicCounter()
        let rootFailure = await NetworkService.calculateDirectorySizeByTraversal(
            rootPath: "/srv/forbidden",
            maxConcurrency: 4,
            listDirectory: { _ in
                rootCalls.increment()
                return .failure(FileOpError(message: "Root access denied"))
            }
        )
        switch rootFailure {
        case .success:
            Issue.record("Expected root failure")
        case .failure(let err):
            #expect(err.message == "Root access denied")
        }
        #expect(rootCalls.value == 1)

        let tree: [String: [FileEntry]] = [
            "/srv": [
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/srv/slow-1")),
                    name: "slow-1",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/srv/slow-2")),
                    name: "slow-2",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/srv/fail")),
                    name: "fail",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
                FileEntry(
                    url: try #require(URL(string: "https://dav.example.com/srv/pending")),
                    name: "pending",
                    isDirectory: true,
                    fileSize: nil,
                    isRemote: true
                ),
            ]
        ]

        let slowStarted = AtomicCounter()
        let cancelledWorkers = AtomicCounter()
        let pendingStarted = AtomicCounter()
        let clock = ContinuousClock()
        let start = clock.now

        let result = await NetworkService.calculateDirectorySizeByTraversal(
            rootPath: "/srv",
            maxDepth: 4,
            maxConcurrency: 3,
            listDirectory: { path in
                switch path {
                case "/srv":
                    return .success(tree[path] ?? [])
                case "/srv/fail":
                    for _ in 0..<200 {
                        if slowStarted.value >= 2 {
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    return .failure(FileOpError(message: "Permission denied on /srv/fail"))
                case "/srv/pending":
                    pendingStarted.increment()
                    return .success([])
                default:
                    slowStarted.increment()
                    return await withTaskCancellationHandler {
                        try? await Task.sleep(for: .seconds(5))
                        return .success([])
                    } onCancel: {
                        cancelledWorkers.increment()
                    }
                }
            }
        )
        let elapsed = clock.now - start

        switch result {
        case .success:
            Issue.record("Expected failing subdirectory to fail traversal")
        case .failure(let err):
            #expect(err.message == "Permission denied on /srv/fail")
        }
        #expect(cancelledWorkers.value >= 1)
        #expect(pendingStarted.value == 0)
        #expect(elapsed < .seconds(2))
    }
}
