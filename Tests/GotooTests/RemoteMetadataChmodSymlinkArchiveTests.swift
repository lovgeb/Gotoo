import AppKit
import Foundation
import Testing

@testable import GotooCore

@Suite("Remote Metadata, Chmod, Symlinks, and SSH Archives")
struct RemoteMetadataChmodSymlinkArchiveTests {

    @Test("FileService parses Unix POSIX mode strings and 3-/4-digit octal strings")
    func parsePOSIXAndOctalPermissions() {
        #expect(FileService.parsePOSIXPermissionString("-rw-r--r--") == 0o644)
        #expect(FileService.parsePOSIXPermissionString("drwxr-xr-x") == 0o755)
        #expect(FileService.parsePOSIXPermissionString("lrwxrwxrwx") == 0o777)
        #expect(FileService.parsePOSIXPermissionString("-rwsr-xr-t") == 0o5755)
        #expect(FileService.parsePOSIXPermissionString("-r-Sr-x--T") == 0o5450)
        #expect(FileService.parsePOSIXPermissionString("-r-sr-x--T") == 0o5550)
        #expect(FileService.parsePOSIXPermissionString("drwxr-sr-x@") == 0o2755)
        #expect(FileService.parsePOSIXPermissionString("rwx------") == 0o700)
        #expect(FileService.parsePOSIXPermissionString("invalid") == nil)
        #expect(FileService.parsePOSIXPermissionString("-rw-r--r-?") == nil)

        #expect(FileService.parseOctalPermissionString("755") == 0o755)
        #expect(FileService.parseOctalPermissionString("0755") == 0o755)
        #expect(FileService.parseOctalPermissionString("0644") == 0o644)
        #expect(FileService.parseOctalPermissionString("4755") == 0o4755)
        #expect(FileService.parseOctalPermissionString("75") == nil)
        #expect(FileService.parseOctalPermissionString("0899") == nil)
        #expect(FileService.parseOctalPermissionString("00755") == nil)
    }

    @Test("parseSFTPLongListing preserves POSIX permissions, owner, group, and symlink targets")
    func sftpLongListingMetadataPreservation() {
        let config = ServerConnectionConfig(
            name: "Prod",
            kind: .sftp,
            host: "prod.example.com",
            port: 22,
            username: "deploy"
        )
        let lsOutput = """
            drwxr-x---    3 deploy www-data     4096 Jan 10 12:00 releases
            -rwxr-xr-x    1 deploy staff        512 Jan 10 12:01 deploy.sh
            lrwxrwxrwx    1 deploy www-data       19 Jan 10 12:02 current -> /srv/releases/v2026
            """

        let entries = NetworkService.parseSFTPLongListing(lsOutput, config: config, parentPath: "/srv")
        #expect(entries.count == 3)

        let dir = entries.first { $0.name == "releases" }
        #expect(dir?.posixPermissions == 0o750)
        #expect(dir?.ownerName == "deploy")
        #expect(dir?.groupName == "www-data")
        #expect(dir?.symlinkTarget == nil)

        let script = entries.first { $0.name == "deploy.sh" }
        #expect(script?.posixPermissions == 0o755)
        #expect(script?.ownerName == "deploy")
        #expect(script?.groupName == "staff")
        #expect(script?.symlinkTarget == nil)

        let link = entries.first { $0.name == "current" }
        #expect(link?.isSymlink == true)
        #expect(link?.posixPermissions == 0o777)
        #expect(link?.ownerName == "deploy")
        #expect(link?.groupName == "www-data")
        #expect(link?.symlinkTarget == "/srv/releases/v2026")
    }

    @Test("FTPService.parseFTPListing preserves POSIX metadata for Unix rows and leaves DOS rows nil")
    func ftpUnixListingMetadataPreservation() {
        let cfg = ServerConnectionConfig(
            name: "FTP",
            kind: .ftp,
            host: "ftp.example.com",
            port: 21,
            username: "alice"
        )
        let unixOutput = """
            total 16
            drwxr-xr-x 2 alice staff 4096 Mar 15 10:30 Photos
            -rw-r----- 1 alice staff 2048 Mar 15 2024 report.pdf
            lrwxrwxrwx 1 alice staff   10 Mar 15 10:31 latest -> report.pdf
            """
        let unixEntries = FTPService.parseFTPListing(unixOutput, config: cfg, parentPath: "/home")
        #expect(unixEntries.count == 3)

        let photos = unixEntries.first { $0.name == "Photos" }
        #expect(photos?.posixPermissions == 0o755)
        #expect(photos?.ownerName == "alice")
        #expect(photos?.groupName == "staff")

        let report = unixEntries.first { $0.name == "report.pdf" }
        #expect(report?.posixPermissions == 0o640)
        #expect(report?.ownerName == "alice")
        #expect(report?.groupName == "staff")
        #expect(report?.symlinkTarget == nil)

        let latest = unixEntries.first { $0.name == "latest" }
        #expect(latest?.isSymlink == true)
        #expect(latest?.posixPermissions == 0o777)
        #expect(latest?.symlinkTarget == "report.pdf")

        let dosOutput = """
            03-15-24  10:30AM       <DIR>          Archive
            03-15-24  10:35AM                 4096 notes.txt
            """
        let dosEntries = FTPService.parseFTPListing(dosOutput, config: cfg, parentPath: "/")
        #expect(dosEntries.first?.posixPermissions == nil)
        #expect(dosEntries.first?.ownerName == nil)
        #expect(dosEntries.first?.groupName == nil)
    }

    @Test("buildSFTPRecursiveChmodCommands walks directories, skips symlinks, and rejects root")
    func sftpRecursiveChmodCommandGeneration() throws {
        let cfg = ServerConnectionConfig(name: "SFTP", kind: .sftp, host: "example.com", port: 22, username: "dev")
        let subURL = try #require(NetworkService.buildSFTPURL(config: cfg, remotePath: "/srv/app/sub"))
        let fileURL = try #require(NetworkService.buildSFTPURL(config: cfg, remotePath: "/srv/app/index.html"))
        let linkURL = try #require(NetworkService.buildSFTPURL(config: cfg, remotePath: "/srv/app/current"))
        let nestedFileURL = try #require(NetworkService.buildSFTPURL(config: cfg, remotePath: "/srv/app/sub/run.sh"))

        let tree: [String: [FileEntry]] = [
            "/srv/app": [
                FileEntry(url: subURL, name: "sub", isDirectory: true, isRemote: true),
                FileEntry(url: fileURL, name: "index.html", isDirectory: false, isRemote: true),
                FileEntry(url: linkURL, name: "current", isDirectory: true, isSymlink: true, isRemote: true, symlinkTarget: "/srv/other"),
            ],
            "/srv/app/sub": [
                FileEntry(url: nestedFileURL, name: "run.sh", isDirectory: false, isRemote: true)
            ],
        ]

        let commands = try NetworkService.buildSFTPRecursiveChmodCommands(
            rootPath: "/srv/app",
            mode: 0o755,
            childrenProvider: { dir in .success(tree[dir] ?? []) }
        ).get()

        #expect(commands.contains("chmod 755 \"/srv/app\""))
        #expect(commands.contains("chmod 755 \"/srv/app/sub\""))
        #expect(commands.contains("chmod 755 \"/srv/app/index.html\""))
        #expect(commands.contains("chmod 755 \"/srv/app/sub/run.sh\""))
        #expect(!commands.contains { $0.contains("current") })

        if case .success = NetworkService.buildSFTPRecursiveChmodCommands(
            rootPath: "/",
            mode: 0o755,
            childrenProvider: { _ in .success([]) }
        ) {
            Issue.record("Expected recursive chmod on '/' to be rejected")
        }
    }

    @Test("buildSFTPSymlinkCommand validates and escapes paths and rejects control characters")
    func sftpSymlinkCommandValidation() throws {
        let cmd = try NetworkService.buildSFTPSymlinkCommand(
            targetPath: "/srv/releases/v2",
            linkPath: "/srv/current"
        ).get()
        #expect(cmd == "ln -s \"/srv/releases/v2\" \"/srv/current\"")

        if case .success = NetworkService.buildSFTPSymlinkCommand(targetPath: "/srv/a\nb", linkPath: "/srv/link") {
            Issue.record("Expected newline in symlink target to be rejected")
        }
        if case .success = NetworkService.buildSFTPSymlinkCommand(targetPath: "/srv/a", linkPath: "/srv/../escape") {
            Issue.record("Expected '..' traversal in symlink linkPath to be rejected")
        }
    }

    @Test("FTPService builds SITE CHMOD quote commands and maps server rejections cleanly")
    func ftpSiteChmodCommandAndErrors() throws {
        let cmd755 = try FTPService.buildChmodQuoteCommand(remotePath: "/pub/run.sh", mode: 0o755).get()
        #expect(cmd755 == "SITE CHMOD 755 /pub/run.sh")

        let cmdSpecial = try FTPService.buildChmodQuoteCommand(remotePath: "/pub/tool", mode: 0o4755).get()
        #expect(cmdSpecial == "SITE CHMOD 4755 /pub/tool")

        if case .success = FTPService.buildChmodQuoteCommand(remotePath: "/pub/bad\nname", mode: 0o644) {
            Issue.record("Expected newline in FTP chmod path to be rejected")
        }
        if case .success = FTPService.buildChmodQuoteCommand(remotePath: "/pub/ok", mode: 0o10000) {
            Issue.record("Expected out-of-range POSIX mode to be rejected")
        }

        let unsupportedMsg = FTPService.friendlyFTPChmodErrorMessage(
            from: "curl: (21) QUOT command failed with 500",
            fallback: "fallback"
        )
        #expect(unsupportedMsg.localizedCaseInsensitiveContains("SITE CHMOD"))

        let deniedMsg = FTPService.friendlyFTPChmodErrorMessage(
            from: "curl: (21) 550 Permission denied",
            fallback: "fallback"
        )
        #expect(!deniedMsg.isEmpty && deniedMsg != "fallback")
    }

    @Test("SSH remote archive commands strictly POSIX single-quote arguments, reject control chars, and map shell-disabled errors")
    func sshRemoteArchiveCommandsAndErrors() throws {
        #expect(NetworkService.detectRemoteArchiveFormat(for: "bundle.tar.gz") == .tarGz)
        #expect(NetworkService.detectRemoteArchiveFormat(for: "bundle.TGZ") == .tarGz)
        #expect(NetworkService.detectRemoteArchiveFormat(for: "bundle.tar") == .tar)
        #expect(NetworkService.detectRemoteArchiveFormat(for: "bundle.zip") == .zip)
        #expect(NetworkService.detectRemoteArchiveFormat(for: "notes.txt") == nil)

        let tarCmd = try NetworkService.buildRemoteCompressCommand(
            directoryPath: "/srv/my app",
            itemNames: ["file's.txt", "$(whoami)"],
            archiveName: "out.tar.gz",
            format: .tarGz
        ).get()
        #expect(tarCmd == "cd '/srv/my app' && tar -czf 'out.tar.gz' -- 'file'\\''s.txt' '$(whoami)'")

        let zipCmd = try NetworkService.buildRemoteCompressCommand(
            directoryPath: "/srv/app",
            itemNames: ["dist"],
            archiveName: "dist.zip",
            format: .zip
        ).get()
        #expect(zipCmd == "cd '/srv/app' && zip -r 'dist.zip' -- 'dist'")

        let extractTarGz = try NetworkService.buildRemoteExtractCommand(
            archivePath: "/srv/app/release.tar.gz",
            destinationDirectory: "/srv/app"
        ).get()
        #expect(extractTarGz == "tar -xzf '/srv/app/release.tar.gz' -C '/srv/app'")

        let extractZip = try NetworkService.buildRemoteExtractCommand(
            archivePath: "/srv/app/release.zip",
            destinationDirectory: "/srv/app"
        ).get()
        #expect(extractZip == "unzip -o '/srv/app/release.zip' -d '/srv/app'")

        if case .success = NetworkService.buildRemoteExtractCommand(
            archivePath: "/srv/app/bad\n.zip",
            destinationDirectory: "/srv/app"
        ) {
            Issue.record("Expected newline in remote archive path to be rejected")
        }
        if case .success = NetworkService.buildRemoteCompressCommand(
            directoryPath: "/srv/../etc",
            itemNames: ["passwd"],
            archiveName: "out.zip",
            format: .zip
        ) {
            Issue.record("Expected '..' traversal in directoryPath to be rejected")
        }

        let sftpOnlyError = NetworkService.friendlySSHRemoteCommandError(
            from: "This service allows sftp connections only.",
            exitCode: 1
        )
        #expect(sftpOnlyError.localizedCaseInsensitiveContains("SSH"))
    }

    @MainActor
    @Test("FileInfoWindowController displays remote metadata, syncs chips with octal input, and invokes remote chmod callback")
    func fileInfoRemoteMetadataAndPermissionSync() async throws {
        _ = NSApplication.shared
        let sftpFile = FileEntry(
            url: URL(string: "sftp://prod.example.com:22/srv/deploy.sh")!,
            name: "deploy.sh",
            isDirectory: false,
            isSymlink: true,
            fileSize: 512,
            isRemote: true,
            posixPermissions: 0o755,
            ownerName: "deploy",
            groupName: "www-data",
            symlinkTarget: "/srv/releases/v2/deploy.sh"
        )

        final class Box: @unchecked Sendable {
            var appliedMode: Int?
            var appliedRecursive: Bool?
        }
        let box = Box()

        let ctx = FileInfoWindowController.RemotePermissionContext(
            serverKind: .sftp,
            supportsRecursiveChmod: true,
            onApplyPermissions: { mode, recursive in
                box.appliedMode = mode
                box.appliedRecursive = recursive
                return .success(())
            }
        )
        let infoWC = FileInfoWindowController(entry: sftpFile, remotePermissionContext: ctx)
        defer { infoWC.close() }

        #expect(infoWC.isPermissionsEditable == true)
        #expect(infoWC.isApplyEnclosedEnabled == false)
        #expect(infoWC.displayedPermissionsText == "rwxr-xr-x (755)")
        #expect(infoWC.displayedOctalText == "0755")
        #expect(infoWC.displayedOwnerGroupText == "deploy : www-data")
        #expect(infoWC.displayedOriginalTargetText == "/srv/releases/v2/deploy.sh")

        infoWC.setOctalPermissionsForTesting("640")
        #expect(infoWC.displayedPermissionsText == "rw-r----- (640)")

        infoWC.togglePermissionChipForTesting(roleIndex: 0, bitIndex: 2)
        #expect(infoWC.displayedPermissionsText == "rwxr----- (740)")
        #expect(infoWC.displayedOctalText == "0740")

        infoWC.triggerApplyPermissionsForTesting()
        for _ in 0..<40 where box.appliedMode == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(box.appliedMode == 0o740)
        #expect(box.appliedRecursive == false)

        let sftpDir = FileEntry(
            url: URL(string: "sftp://prod.example.com:22/srv/releases")!,
            name: "releases",
            isDirectory: true,
            isRemote: true,
            posixPermissions: 0o750
        )
        let dirInfo = FileInfoWindowController(entry: sftpDir, remotePermissionContext: ctx)
        defer { dirInfo.close() }
        #expect(dirInfo.isApplyEnclosedEnabled == true)
        #expect(dirInfo.displayedSizeText == "—")
    }

    @MainActor
    @Test("FileContextMenu exposes Get Info, Change Permissions, Copy Path, Create Symlink, and Remote Archive for SFTP and omits SFTP-only items for FTP")
    func remoteContextMenuActionsForSFTPAndFTP() throws {
        _ = NSApplication.shared
        let menuBuilder = FileContextMenu()

        let sftpDir = URL(string: "sftp://prod.example.com:22/srv")!
        let sftpArchive = FileEntry(
            url: URL(string: "sftp://prod.example.com:22/srv/release.tar.gz")!,
            name: "release.tar.gz",
            isDirectory: false,
            isRemote: true
        )
        let sftpMenu = menuBuilder.buildMenu(
            for: [sftpArchive],
            directory: sftpDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            remoteServerKind: .sftp
        )
        let sftpTitles = sftpMenu.items.map(\.title)
        #expect(sftpTitles.contains(GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info")))
        #expect(sftpTitles.contains(GotooL10n.text("contextMenu.remoteChangePermissions", defaultValue: "Change Permissions…")))
        #expect(sftpTitles.contains(GotooL10n.text("contextMenu.remoteCreateSymlink", defaultValue: "Create Symlink…")))

        let archiveItem = try #require(
            sftpMenu.items.first { $0.title == GotooL10n.text("contextMenu.remoteArchive", defaultValue: "Remote Archive") }
        )
        let archiveSubTitles = (archiveItem.submenu?.items ?? []).map(\.title)
        #expect(archiveSubTitles.contains(GotooL10n.text("contextMenu.remoteCompressTarGz", defaultValue: "Compress on Server (.tar.gz)…")))
        #expect(archiveSubTitles.contains(GotooL10n.text("contextMenu.remoteCompressZip", defaultValue: "Compress on Server (.zip)…")))
        #expect(archiveSubTitles.contains(GotooL10n.text("contextMenu.remoteExtract", defaultValue: "Extract on Server")))

        let copyPathItem = try #require(
            sftpMenu.items.first { $0.title == GotooL10n.text("contextMenu.copyPath", defaultValue: "Copy Path") }
        )
        let copyPathSubTitles = (copyPathItem.submenu?.items ?? []).map(\.title)
        #expect(copyPathSubTitles.contains(GotooL10n.text("contextMenu.copyFilename", defaultValue: "Copy Filename")))
        #expect(copyPathSubTitles.contains(GotooL10n.text("contextMenu.copyRemotePath", defaultValue: "Copy Remote Path")))
        #expect(copyPathSubTitles.contains(GotooL10n.text("contextMenu.copyRemoteURL", defaultValue: "Copy Remote URL")))

        let ftpDir = URL(string: "ftp://ftp.example.com/pub/")!
        let ftpFile = FileEntry(
            url: URL(string: "ftp://ftp.example.com/pub/report.pdf")!,
            name: "report.pdf",
            isDirectory: false,
            isRemote: true
        )
        let ftpMenu = menuBuilder.buildMenu(
            for: [ftpFile],
            directory: ftpDir,
            hasClipboard: false,
            hasOtherPane: false,
            isRemoteDirectory: true,
            remoteServerKind: .ftp
        )
        let ftpTitles = ftpMenu.items.map(\.title)
        #expect(ftpTitles.contains(GotooL10n.text("contextMenu.showInfo", defaultValue: "Get Info")))
        #expect(ftpTitles.contains(GotooL10n.text("contextMenu.remoteChangePermissions", defaultValue: "Change Permissions…")))
        #expect(ftpTitles.contains(GotooL10n.text("contextMenu.copyPath", defaultValue: "Copy Path")))
        #expect(!ftpTitles.contains(GotooL10n.text("contextMenu.remoteCreateSymlink", defaultValue: "Create Symlink…")))
        #expect(!ftpTitles.contains(GotooL10n.text("contextMenu.remoteArchive", defaultValue: "Remote Archive")))
    }

    @MainActor
    @Test("Multi-item FileInfoWindowController supports remote batch chmod with mixed permissions and disables when context is nil")
    func remoteBatchPermissionsInMultiSelectionInfoWindow() async throws {
        _ = NSApplication.shared
        let sftpFileA = FileEntry(
            url: URL(string: "sftp://prod.example.com:22/srv/a.sh")!,
            name: "a.sh",
            isDirectory: false,
            fileSize: 128,
            isRemote: true,
            posixPermissions: 0o644
        )
        let sftpFileB = FileEntry(
            url: URL(string: "sftp://prod.example.com:22/srv/b.sh")!,
            name: "b.sh",
            isDirectory: false,
            fileSize: 256,
            isRemote: true,
            posixPermissions: 0o755
        )
        let sftpDir = FileEntry(
            url: URL(string: "sftp://prod.example.com:22/srv/releases")!,
            name: "releases",
            isDirectory: true,
            isRemote: true,
            posixPermissions: 0o750
        )

        final class Box: @unchecked Sendable {
            var appliedMode: Int?
            var appliedRecursive: Bool?
        }
        let box = Box()

        let sftpCtx = FileInfoWindowController.RemotePermissionContext(
            serverKind: .sftp,
            supportsRecursiveChmod: true,
            onApplyPermissions: { mode, recursive in
                box.appliedMode = mode
                box.appliedRecursive = recursive
                return .success(())
            }
        )

        // 1. Multi-selection remote files with mixed permissions invoke batch remote chmod callback
        let multiRemoteInfo = FileInfoWindowController(entries: [sftpFileA, sftpFileB], remotePermissionContext: sftpCtx)
        defer { multiRemoteInfo.close() }
        #expect(multiRemoteInfo.isMultiSelectionMode == true)
        #expect(multiRemoteInfo.isPermissionsEditable == true)
        #expect(multiRemoteInfo.isApplyEnclosedEnabled == false)
        #expect(multiRemoteInfo.isCommentEditable == false)
        #expect(multiRemoteInfo.isOpenWithEnabled == false)
        #expect(multiRemoteInfo.isHideExtensionEnabled == false)
        #expect(multiRemoteInfo.displayedOctalText.isEmpty)

        multiRemoteInfo.setOctalPermissionsForTesting("0750")
        #expect(multiRemoteInfo.displayedPermissionsText == "rwxr-x--- (750)")
        multiRemoteInfo.triggerApplyPermissionsForTesting()
        for _ in 0..<40 where box.appliedMode == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(box.appliedMode == 0o750)
        #expect(box.appliedRecursive == false)

        // 2. Including an SFTP non-symlink folder enables Apply to Enclosed
        let multiWithDirInfo = FileInfoWindowController(entries: [sftpFileA, sftpDir], remotePermissionContext: sftpCtx)
        defer { multiWithDirInfo.close() }
        #expect(multiWithDirInfo.isApplyEnclosedEnabled == true)

        // 3. When remotePermissionContext is nil (e.g. spanning servers or unsupported protocol), batch remote chmod is disabled
        let unsupportedMultiInfo = FileInfoWindowController(entries: [sftpFileA, sftpFileB], remotePermissionContext: nil)
        defer { unsupportedMultiInfo.close() }
        #expect(unsupportedMultiInfo.isPermissionsEditable == false)
        #expect(unsupportedMultiInfo.isApplyEnclosedEnabled == false)
    }
}
