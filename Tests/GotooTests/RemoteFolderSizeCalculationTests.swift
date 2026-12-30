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
                FileEntry(url: try #require(URL(string: "sftp://host/srv/data/sub/b.bin")), name: "b.bin", isDirectory: false, fileSize: 800, isRemote: true),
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
                ),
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
}
