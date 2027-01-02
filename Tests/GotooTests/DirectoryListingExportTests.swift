import Foundation
@testable import GotooCore
import Testing

@Suite("Directory Listing Copy & Export")
struct DirectoryListingExportTests {
    private func makeUTCDate(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int
    ) -> Date {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(secondsFromGMT: 0)
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        return components.date ?? Date(timeIntervalSince1970: 0)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-listing-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Formats TSV with headers, ISO-8601 UTC dates, and tab/newline sanitization")
    func formatsTSVWithSanitization() {
        let modified = makeUTCDate(year: 2026, month: 3, day: 14, hour: 9, minute: 26, second: 53)
        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/report\t2026\nfinal.txt"),
            name: "report\t2026\nfinal.txt",
            isDirectory: false,
            fileSize: 2048,
            modificationDate: modified,
            localizedKind: "Plain Text"
        )

        let withHeader = FileService.formatDirectoryListing(
            entries: [entry],
            format: .tsv,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size", "kind", "date"],
                includeHeader: true,
                includeFullPath: false
            )
        )
        let lines = withHeader.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.count == 2)
        let rowCells = lines[1].split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        #expect(rowCells == ["report 2026 final.txt", "2048", "Plain Text", "2026-03-14T09:26:53Z"])

        let withoutHeader = FileService.formatDirectoryListing(
            entries: [entry],
            format: .tsv,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size"],
                includeHeader: false,
                includeFullPath: false
            )
        )
        #expect(withoutHeader == "report 2026 final.txt\t2048")
    }

    @Test("Applies RFC 4180 CSV quoting for commas, double quotes, and newlines")
    func appliesRFC4180CSVQuoting() {
        let modified = makeUTCDate(year: 2026, month: 1, day: 2, hour: 3, minute: 4, second: 5)
        let tricky = FileEntry(
            url: URL(fileURLWithPath: "/tmp/a, \"b\"\nc.csv"),
            name: "a, \"b\"\nc.csv",
            isDirectory: false,
            fileSize: 512,
            modificationDate: modified,
            localizedKind: "CSV, Document"
        )

        let csv = FileService.formatDirectoryListing(
            entries: [tricky],
            format: .csv,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size", "kind", "date"],
                includeHeader: false,
                includeFullPath: false
            )
        )
        #expect(csv == "\"a, \"\"b\"\"\nc.csv\",512,\"CSV, Document\",2026-01-02T03:04:05Z")
    }

    @Test("Escapes pipe characters and newlines in Markdown tables")
    func escapesMarkdownPipeAndNewlines() {
        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/alpha|beta\ngamma.md"),
            name: "alpha|beta\ngamma.md",
            isDirectory: false,
            fileSize: 128,
            modificationDate: nil,
            localizedKind: "Markdown | Doc"
        )

        let markdown = FileService.formatDirectoryListing(
            entries: [entry],
            format: .markdown,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size", "kind"],
                includeHeader: true,
                includeFullPath: false
            )
        )
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.count == 3)
        #expect(lines[1] == "| --- | --- | --- |")
        #expect(lines[2] == "| alpha\\|beta gamma.md | 128 | Markdown \\| Doc |")

        let noHeader = FileService.formatDirectoryListing(
            entries: [entry],
            format: .markdown,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size"],
                includeHeader: false,
                includeFullPath: false
            )
        )
        #expect(noHeader == "| alpha\\|beta gamma.md | 128 |")
    }

    @Test("Formats aligned plain text columns and sanitizes embedded newlines")
    func formatsPlainTextListing() {
        let entries = [
            FileEntry(
                url: URL(fileURLWithPath: "/tmp/a.txt"),
                name: "a.txt",
                isDirectory: false,
                fileSize: 42,
                localizedKind: "Text"
            ),
            FileEntry(
                url: URL(fileURLWithPath: "/tmp/longer-name.txt"),
                name: "longer-name.txt",
                isDirectory: false,
                fileSize: 10240,
                localizedKind: "Text"
            ),
        ]

        let output = FileService.formatDirectoryListing(
            entries: entries,
            format: .plainText,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size"],
                includeHeader: false,
                includeFullPath: false
            )
        )
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.count == 2)
        #expect(lines[0] == "a.txt            42")
        #expect(lines[1] == "longer-name.txt  10240")
    }

    @Test("Respects SettingsStore visible-column ordering and optional full-path column")
    func respectsVisibleColumnOrderingAndFullPath() {
        var settings = UserSettings()
        let folderURL = URL(fileURLWithPath: "/tmp/project", isDirectory: true)
        settings.visibleListColumns = ["kind", "name", "permissions", "owner", "group", "tags"]
        let resolvedColumns = settings.resolvedVisibleListColumns(for: folderURL)

        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/project/run.sh"),
            name: "run.sh",
            isDirectory: false,
            fileSize: 90,
            localizedKind: "Shell Script",
            tagNames: ["Build", "CI"],
            posixPermissions: 0o755,
            ownerName: "alice",
            groupName: "staff"
        )

        let tsv = FileService.formatDirectoryListing(
            entries: [entry],
            format: .tsv,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: resolvedColumns,
                includeHeader: false,
                includeFullPath: true
            )
        )
        let cells = tsv.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        #expect(cells == ["Shell Script", "run.sh", "0755", "alice", "staff", "Build, CI", "/tmp/project/run.sh"])
    }

    @Test("Returns empty string for empty listings across all formats")
    func handlesEmptyListings() {
        for format in DirectoryListingFormat.allCases {
            let output = FileService.formatDirectoryListing(entries: [], format: format)
            #expect(output.isEmpty)
        }
    }

    @Test("Outputs empty cells instead of placeholders for directories and remote/cloud entries with nil metadata")
    func outputsEmptyCellsForNilMetadata() throws {
        let dirEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/docs", isDirectory: true),
            name: "docs",
            isDirectory: true,
            fileSize: nil,
            modificationDate: nil,
            localizedKind: "Folder",
            posixPermissions: nil,
            ownerName: nil,
            groupName: nil
        )
        let remoteURL = RemoteLocationURL.make(serverID: UUID(), remotePath: "/srv/data/archive.tar.gz")
        let remoteEntry = FileEntry(
            url: remoteURL,
            name: "archive.tar.gz",
            isDirectory: false,
            fileSize: nil,
            modificationDate: nil,
            localizedKind: "Archive",
            isRemote: true,
            posixPermissions: nil,
            ownerName: nil,
            groupName: nil
        )
        let cloudURL = try #require(URL(string: "gotoo-cloud://acc1/folder/item"))
        let cloudEntry = FileEntry(
            url: cloudURL,
            name: "Budget.xlsx",
            isDirectory: false,
            fileSize: nil,
            modificationDate: nil,
            localizedKind: "Spreadsheet",
            isRemote: true,
            posixPermissions: nil,
            ownerName: nil,
            groupName: nil
        )

        let tsv = FileService.formatDirectoryListing(
            entries: [dirEntry, remoteEntry, cloudEntry],
            format: .tsv,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size", "date", "permissions", "owner", "group"],
                includeHeader: false,
                includeFullPath: true
            )
        )
        let lines = tsv.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0] == "docs\t\t\t\t\t\t/tmp/docs")
        #expect(lines[1] == "archive.tar.gz\t\t\t\t\t\t/srv/data/archive.tar.gz")
        #expect(lines[2] == "Budget.xlsx\t\t\t\t\t\t\(cloudURL.absoluteString)")
    }

    @Test("Writes UTF-8 directory listing file off the main thread via BlockingIOExecutor")
    func writesUTF8ListingFileOffMainThread() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetURL = tempDir.appendingPathComponent("listing.csv")
        let entry = FileEntry(
            url: tempDir.appendingPathComponent("报告_📄.txt"),
            name: "报告_📄.txt",
            isDirectory: false,
            fileSize: 1024,
            modificationDate: makeUTCDate(year: 2026, month: 6, day: 1, hour: 12, minute: 0, second: 0),
            localizedKind: "Text"
        )

        try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
            let content = FileService.formatDirectoryListing(
                entries: [entry],
                format: .csv,
                options: DirectoryListingExportOptions(
                    visibleColumnIDs: ["name", "size", "date"],
                    includeHeader: false,
                    includeFullPath: false
                )
            )
            try content.write(to: targetURL, atomically: true, encoding: .utf8)
        }

        let readBack = try String(contentsOf: targetURL, encoding: .utf8)
        #expect(readBack == "报告_📄.txt,1024,2026-06-01T12:00:00Z")
    }

    @Test("Neutralizes spreadsheet formula prefixes in CSV and TSV across untrusted metadata columns")
    func neutralizesSpreadsheetFormulaPrefixesInCSVAndTSV() {
        let modified = makeUTCDate(year: 2026, month: 3, day: 14, hour: 9, minute: 26, second: 53)
        let archiveEntryURL = ArchiveLocationURL.make(
            archiveURL: URL(fileURLWithPath: "/tmp/bundle.zip"),
            internalPath: "=evil/payload.txt"
        )
        let entry = FileEntry(
            url: archiveEntryURL,
            name: "=HYPERLINK(\"a\",\"b\")",
            isDirectory: false,
            isSymlink: true,
            fileSize: 128,
            modificationDate: modified,
            localizedKind: "Text",
            tagNames: ["+urgent", "review"],
            posixPermissions: 0o644,
            ownerName: "-admin",
            groupName: "@wheel",
            symlinkTarget: "=cmd|' /C calc'!A0"
        )
        let options = DirectoryListingExportOptions(
            visibleColumnIDs: ["name", "size", "date", "permissions", "tags", "owner", "group", "symlinkTarget"],
            includeHeader: false,
            includeFullPath: true
        )

        let csv = FileService.formatDirectoryListing(entries: [entry], format: .csv, options: options)
        let expectedCSV = [
            "\"'=HYPERLINK(\"\"a\"\",\"\"b\"\")\"",
            "128",
            "2026-03-14T09:26:53Z",
            "0644",
            "\"'+urgent, review\"",
            "'-admin",
            "'@wheel",
            "'=cmd|' /C calc'!A0",
            "'=evil/payload.txt",
        ].joined(separator: ",")
        #expect(csv == expectedCSV)

        let tsv = FileService.formatDirectoryListing(entries: [entry], format: .tsv, options: options)
        let tsvCells = tsv.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        #expect(
            tsvCells == [
                "'=HYPERLINK(\"a\",\"b\")",
                "128",
                "2026-03-14T09:26:53Z",
                "0644",
                "'+urgent, review",
                "'-admin",
                "'@wheel",
                "'=cmd|' /C calc'!A0",
                "'=evil/payload.txt",
            ]
        )
    }

    @Test("Neutralizes formula triggers preceded by leading spaces, tabs, or newlines in CSV and TSV")
    func neutralizesLeadingWhitespaceFormulaPrefixesInCSVAndTSV() {
        let singleLineEntries = [
            FileEntry(url: URL(fileURLWithPath: "/tmp/space.txt"), name: "  =1+1", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/tab.txt"), name: "\t=1+1", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/plus.txt"), name: "+1+2", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/minus.txt"), name: "-2+3", isDirectory: false),
            FileEntry(url: URL(fileURLWithPath: "/tmp/at.txt"), name: "@SUM(1+1)", isDirectory: false),
        ]
        let newlineEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/newline.txt"),
            name: "\r\n+SUM(A1:A2)",
            isDirectory: false
        )
        let options = DirectoryListingExportOptions(
            visibleColumnIDs: ["name"],
            includeHeader: false,
            includeFullPath: false
        )

        let tsv = FileService.formatDirectoryListing(
            entries: singleLineEntries + [newlineEntry],
            format: .tsv,
            options: options
        )
        let tsvLines = tsv.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(tsvLines == ["'  =1+1", "' =1+1", "'+1+2", "'-2+3", "'@SUM(1+1)", "' +SUM(A1:A2)"])

        let csvSingleLine = FileService.formatDirectoryListing(
            entries: singleLineEntries,
            format: .csv,
            options: options
        )
        let csvLines = csvSingleLine.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(csvLines == ["'  =1+1", "'\t=1+1", "'+1+2", "'-2+3", "'@SUM(1+1)"])

        let csvNewline = FileService.formatDirectoryListing(
            entries: [newlineEntry],
            format: .csv,
            options: options
        )
        #expect(csvNewline == "\"'\r\n+SUM(A1:A2)\"")
    }

    @Test("Leaves Markdown and plain text exports unmodified for formula-prefixed values")
    func leavesMarkdownAndPlainTextUnmodifiedForFormulaPrefixes() {
        let entry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/formula.txt"),
            name: "=1+1",
            isDirectory: false,
            isSymlink: true,
            fileSize: 42,
            tagNames: ["+tag"],
            ownerName: "-owner",
            groupName: "@group",
            symlinkTarget: "  =target"
        )

        let markdown = FileService.formatDirectoryListing(
            entries: [entry],
            format: .markdown,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size", "tags", "owner", "group", "symlinkTarget"],
                includeHeader: false,
                includeFullPath: false
            )
        )
        #expect(markdown == "| =1+1 | 42 | +tag | -owner | @group |   =target |")

        let plainText = FileService.formatDirectoryListing(
            entries: [entry],
            format: .plainText,
            options: DirectoryListingExportOptions(
                visibleColumnIDs: ["name", "size"],
                includeHeader: false,
                includeFullPath: false
            )
        )
        #expect(plainText == "=1+1  42")
    }
}
