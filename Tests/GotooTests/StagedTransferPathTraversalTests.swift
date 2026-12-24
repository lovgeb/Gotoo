import Foundation
import Testing
@testable import GotooCore

@Suite("Staged Transfer Path Traversal Tests")
struct StagedTransferPathTraversalTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-staged-traversal-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("FileService.uniqueTarget neutralizes traversal, nested slashes, dots, empty names, and NUL bytes")
    func uniqueTargetSanitizesAndContainsMaliciousNames() throws {
        let stagingDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let resolvedStagingPath = stagingDir.resolvingSymlinksInPath().standardizedFileURL.path
        let traversalCases = [
            "../../escaped.txt",
            "../secret.env",
            "nested/dir/payload.txt",
            "nested\\windows\\payload.txt",
            "mixed/slash\\payload.txt",
            ".",
            "..",
            "",
            "   \t\n  ",
            "/",
            "///",
            "\\\\",
            " / \\ ",
            "/../",
            "/./",
            "null\0byte.txt",
            ".\0.",
            "\0",
            "..\0/escape.txt",
        ]

        for rawName in traversalCases {
            let target = FileService.uniqueTarget(stagingDir, rawName)
            let resolvedParent = target.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path
            #expect(resolvedParent == resolvedStagingPath)
            #expect(FileService.isStrictlyContained(target, in: stagingDir))
            #expect(!target.lastPathComponent.isEmpty)
            #expect(target.lastPathComponent != ".")
            #expect(target.lastPathComponent != "..")
            #expect(!target.lastPathComponent.contains("/"))
            #expect(!target.lastPathComponent.contains("\\"))
            #expect(!target.lastPathComponent.contains("\0"))
        }
    }

    @Test("FileService.sanitizedSinglePathComponent falls back to untitled for dot, slash, empty, whitespace, and NUL-only inputs")
    func sanitizedSinglePathComponentFallbackCases() {
        let fallbackCases = [
            "",
            "   ",
            "\n\t",
            ".",
            "..",
            "/",
            "///",
            "\\",
            "\\\\",
            " / \\ ",
            "/./",
            "/../",
            "\0",
            ".\0.",
            "\0/\0",
        ]

        for raw in fallbackCases {
            #expect(FileService.sanitizedSinglePathComponent(raw) == "untitled")
        }

        #expect(FileService.sanitizedSinglePathComponent("report.pdf") == "report.pdf")
        #expect(FileService.sanitizedSinglePathComponent(".hidden") == ".hidden")
        #expect(FileService.sanitizedSinglePathComponent("sub/dir\\file.txt") == "sub_dir_file.txt")
        #expect(FileService.sanitizedSinglePathComponent("bad\0name.txt") == "badname.txt")
    }

    @Test("FileService.uniqueTarget preserves normal filenames and collision numbering")
    func uniqueTargetPreservesNormalCollisionNumbering() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = FileService.uniqueTarget(dir, "report.pdf")
        #expect(first.lastPathComponent == "report.pdf")
        try Data("a".utf8).write(to: first)

        let second = FileService.uniqueTarget(dir, "report.pdf")
        #expect(second.lastPathComponent == "report 1.pdf")
        try Data("b".utf8).write(to: second)

        let third = FileService.uniqueTarget(dir, "report.pdf")
        #expect(third.lastPathComponent == "report 2.pdf")

        let fallback1 = FileService.uniqueTarget(dir, "..")
        #expect(fallback1.lastPathComponent == "untitled")
        try Data("c".utf8).write(to: fallback1)

        let fallback2 = FileService.uniqueTarget(dir, ".")
        #expect(fallback2.lastPathComponent == "untitled 1")
    }

    @Test("FileService.isStrictlyContained handles symlinked staging directories and rejects escapes")
    func isStrictlyContainedHandlesSymlinksAndRejectsEscapes() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let realStaging = rootDir.appendingPathComponent("real-staging", isDirectory: true)
        try FileManager.default.createDirectory(at: realStaging, withIntermediateDirectories: true)

        let symlinkStaging = rootDir.appendingPathComponent("symlink-staging", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkStaging, withDestinationURL: realStaging)

        let directChild = symlinkStaging.appendingPathComponent("safe.txt", isDirectory: false)
        #expect(FileService.isStrictlyContained(directChild, in: symlinkStaging))
        #expect(FileService.isStrictlyContained(directChild, in: realStaging))

        let parentEscape = symlinkStaging.appendingPathComponent("../escape.txt", isDirectory: false)
        #expect(!FileService.isStrictlyContained(parentEscape, in: symlinkStaging))

        let nestedSubpath = symlinkStaging.appendingPathComponent("sub/file.txt", isDirectory: false)
        #expect(!FileService.isStrictlyContained(nestedSubpath, in: symlinkStaging))

        let sameDir = symlinkStaging.appendingPathComponent(".", isDirectory: false)
        #expect(!FileService.isStrictlyContained(sameDir, in: symlinkStaging))

        let siblingPrefix = rootDir.appendingPathComponent("real-staging-evil/file.txt", isDirectory: false)
        #expect(!FileService.isStrictlyContained(siblingPrefix, in: realStaging))
    }

    @Test("MainWindowController.stagedTransferTargetURL keeps staged cloud transfers inside stagingDir including via symlinks")
    func stagedTransferTargetURLStaysContained() throws {
        let rootDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let realStaging = rootDir.appendingPathComponent("GotooCloudToCloud", isDirectory: true)
        try FileManager.default.createDirectory(at: realStaging, withIntermediateDirectories: true)

        let symlinkStaging = rootDir.appendingPathComponent("var-link-staging", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkStaging, withDestinationURL: realStaging)

        let resolvedRealPath = realStaging.resolvingSymlinksInPath().standardizedFileURL.path
        let filenames = [
            "../../evil.txt",
            "folder/sub\\doc.pdf",
            "..",
            ".",
            "",
            "bad\0name.bin",
            "normal-report.xlsx",
        ]

        for rawName in filenames {
            let staged = try #require(
                MainWindowController.stagedTransferTargetURL(in: symlinkStaging, rawFilename: rawName)
            )
            let parentPath = staged.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path
            #expect(parentPath == resolvedRealPath)
            #expect(FileService.isStrictlyContained(staged, in: symlinkStaging))
            try Data("payload".utf8).write(to: staged)
        }
    }
}
