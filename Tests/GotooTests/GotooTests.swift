import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GotooCore
@testable import GotooAI

@Suite("Gotoo Core Tests", .serialized)
struct GotooTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. DesignTokens & ResolvedTheme

    @Test("All 5 theme presets resolve light and dark cleanly")
    func allThemePresetsResolveLightAndDark() {
        for preset in ThemePreset.allCases {
            for isDark in [false, true] {
                let theme = ResolvedTheme.resolve(preset: preset, isDark: isDark)
                #expect(theme.preset == preset)
                #expect(theme.isDark == isDark)
                #expect(theme.controlHover.alphaComponent > theme.controlBg.alphaComponent)
                #expect(theme.controlPressed.alphaComponent > theme.controlHover.alphaComponent)
                #expect(theme.canvasBackground != theme.sidebarBackground)
            }
        }
    }

    @Test("Density and motion tokens respect ordering")
    func densityAndMotionTokens() {
        #expect(DensityMode.compact.listRowHeight < DensityMode.comfortable.listRowHeight)
        #expect(DensityMode.comfortable.listRowHeight < DensityMode.spacious.listRowHeight)
        #expect(MotionSpeed.off.baseDuration == 0)
        #expect(MotionSpeed.snappy.baseDuration < MotionSpeed.natural.baseDuration)
    }

    // MARK: - 2. FileService: CRUD, Two-Phase Batch Rename, Merge/Flatten, Hashes, Compress/Extract

    @Test("FileService CRUD, conflict policy, and two-phase swap batch rename")
    func fileServiceCRUDAndConflictPolicy() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let folderRes = FileService.createNewFolder(at: dir, name: "Docs")
        guard case .success(let docsDir) = folderRes else {
            Issue.record("createNewFolder failed")
            return
        }
        #expect(FileManager.default.fileExists(atPath: docsDir.path))

        guard case .success(let fileA) = FileService.createNewFile(at: dir, name: "alpha.txt", content: Data("hello".utf8)) else {
            Issue.record("createNewFile failed")
            return
        }

        // 复制冲突 KeepBoth 自动编号
        guard case .success(let copies1) = FileService.copyURLs([fileA], to: docsDir, conflict: .keepBoth),
              case .success(let copies2) = FileService.copyURLs([fileA], to: docsDir, conflict: .keepBoth) else {
            Issue.record("copy failed")
            return
        }
        #expect(copies1.first?.to.lastPathComponent == "alpha.txt")
        #expect(copies2.first?.to.lastPathComponent == "alpha 1.txt")

        // Skip 策略
        guard case .success(let skipped) = FileService.copyURLs([fileA], to: docsDir, conflict: .skip) else {
            Issue.record("skip copy failed")
            return
        }
        #expect(skipped.isEmpty)

        // Two-phase swap rename: alpha.txt <-> beta.txt
        guard case .success(let fileB) = FileService.createNewFile(at: dir, name: "beta.txt", content: Data("world".utf8)) else {
            Issue.record("createNewFile B failed")
            return
        }
        let swapRes = FileService.batchRename(mappings: [
            (source: fileA, newName: "beta.txt"),
            (source: fileB, newName: "alpha.txt"),
        ])
        guard case .success(let swapped) = swapRes else {
            Issue.record("two-phase swap rename failed")
            return
        }
        #expect(swapped.count == 2)
        #expect(try String(contentsOf: dir.appendingPathComponent("beta.txt"), encoding: .utf8) == "hello")
        #expect(try String(contentsOf: dir.appendingPathComponent("alpha.txt"), encoding: .utf8) == "world")
    }

    @Test("Merge and flatten folders")
    func mergeAndFlattenFolders() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let d1) = FileService.createNewFolder(at: dir, name: "F1"),
              case .success(let d2) = FileService.createNewFolder(at: dir, name: "F2"),
              case .success = FileService.createNewFile(at: d1, name: "one.txt", content: Data("1".utf8)),
              case .success = FileService.createNewFile(at: d2, name: "two.txt", content: Data("2".utf8)) else {
            Issue.record("setup failed")
            return
        }

        let target = dir.appendingPathComponent("Merged")
        let mergeRes = FileService.mergeFolders([FileService.makeEntry(for: d1), FileService.makeEntry(for: d2)], into: target, removeSources: true)
        guard case .success(let movedCount) = mergeRes else {
            Issue.record("merge failed")
            return
        }
        #expect(movedCount == 2)
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("one.txt").path))
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("two.txt").path))

        let flatRes = FileService.flattenFolders([FileService.makeEntry(for: target)])
        guard case .success(let lifted) = flatRes else {
            Issue.record("flatten failed")
            return
        }
        #expect(lifted == 2)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("one.txt").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("two.txt").path))
    }

    @Test("Compute MD5, SHA-1, SHA-256, SHA-384, CRC32 vectors and match helper")
    func computeHashesExactVectors() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: file)

        guard case .success(let h) = FileService.computeHashes(for: file) else {
            Issue.record("computeHashes failed")
            return
        }
        #expect(h.byteCount == 3)
        #expect(h.md5 == "900150983cd24fb0d6963f7d28e17f72")
        #expect(h.sha1 == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(h.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(h.sha384 == "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7")
        #expect(h.crc32 == "352441c2")
        #expect(h.matchingAlgorithm(for: h.sha384.uppercased()) == "SHA-384")
        #expect(h.matchingAlgorithm(for: h.crc32) == "CRC32")
        #expect(h.matchingAlgorithm(for: "deadbeef") == nil)
    }

    @Test("Compress and extract ZIP and TAR.GZ archives")
    func compressAndExtractZipAndTarGz() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let f1) = FileService.createNewFile(at: dir, name: "note.md", content: Data("# Hi".utf8)),
              case .success(let sub) = FileService.createNewFolder(at: dir, name: "sub"),
              case .success = FileService.createNewFile(at: sub, name: "inner.txt", content: Data("inside".utf8)) else {
            Issue.record("setup failed")
            return
        }

        let entries = [FileService.makeEntry(for: f1), FileService.makeEntry(for: sub)]
        let zipURL = dir.appendingPathComponent("pack.zip")
        if case .failure(let err) = FileService.compress(entries, to: zipURL, format: .zip) {
            Issue.record("zip failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: zipURL.path))

        let outZip = dir.appendingPathComponent("out-zip")
        if case .failure(let err) = FileService.extract(FileService.makeEntry(for: zipURL), to: outZip) {
            Issue.record("unzip failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: outZip.appendingPathComponent("note.md").path))
        #expect(FileManager.default.fileExists(atPath: outZip.appendingPathComponent("sub/inner.txt").path))

        let tgzURL = dir.appendingPathComponent("pack.tar.gz")
        if case .failure(let err) = FileService.compress(entries, to: tgzURL, format: .tarGz) {
            Issue.record("tar.gz failed: \(err.message)")
            return
        }
        let outTgz = dir.appendingPathComponent("out-tgz")
        if case .failure(let err) = FileService.extract(FileService.makeEntry(for: tgzURL), to: outTgz) {
            Issue.record("untar failed: \(err.message)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: outTgz.appendingPathComponent("sub/inner.txt").path))
    }

    // MARK: - 3. BatchRenameRule & RenamePresetStore

    @Test("BatchRenameRule templates, regex, and preset store persistence")
    func batchRenameRulesAndPresetPersistence() throws {
        var rule = BatchRenameRule()
        rule.mode = .template
        rule.templateText = "$name_$nnn"
        rule.sequenceStart = 5
        rule.sequenceStep = 2
        #expect(rule.apply(to: "photo.jpg", index: 0) == "photo_005.jpg")
        #expect(rule.apply(to: "photo.jpg", index: 1) == "photo_007.jpg")

        rule.mode = .addReplace
        rule.useRegex = true
        rule.findText = #"^IMG_(\d+)$"#
        rule.replaceText = "Trip_$1"
        #expect(rule.apply(to: "IMG_402.png", index: 0) == "Trip_402.png")

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let presetURL = dir.appendingPathComponent("presets.json")
        #expect(RenamePresetStore.save(name: "旅行照片", rule: rule, to: presetURL))
        let loaded = RenamePresetStore.loadAll(from: presetURL)
        #expect(loaded.count == 1)
        #expect(loaded.first?.rule == rule)
        if let id = loaded.first?.id {
            RenamePresetStore.delete(id: id, from: presetURL)
        }
        #expect(RenamePresetStore.loadAll(from: presetURL).isEmpty)
    }

    // MARK: - 4. SearchQuery Parser & Matcher

    @Test("SearchQuery syntax parsing and matching")
    func searchQuerySyntaxParsingAndMatching() {
        let now = Date()
        let oldDate = now.addingTimeInterval(-60 * 86400)
        let img = FileEntry(
            url: URL(fileURLWithPath: "/tmp/vacation_photo_01.png"),
            isDirectory: false,
            fileSize: 2 * 1024 * 1024,
            modificationDate: now,
            tagNames: ["工作"]
        )
        let thumb = FileEntry(
            url: URL(fileURLWithPath: "/tmp/vacation_thumb.png"),
            isDirectory: false,
            fileSize: 50 * 1024,
            modificationDate: oldDate
        )
        let swiftFile = FileEntry(
            url: URL(fileURLWithPath: "/tmp/AppState.swift"),
            isDirectory: false,
            fileSize: 4096,
            modificationDate: now
        )

        let q1 = SearchQuery(rawQuery: "ext:png -thumb size:>1MB modified:7d tag:工作")
        #expect(q1.matches(img, now: now))
        #expect(!q1.matches(thumb, now: now))
        #expect(!q1.matches(swiftFile, now: now))

        let qOr = SearchQuery(rawQuery: "kind:code OR /photo_\\d+/")
        #expect(qOr.matches(img, now: now))
        #expect(qOr.matches(swiftFile, now: now))
        #expect(!qOr.matches(thumb, now: now))
    }

    // MARK: - 5. UndoService & SyncCompareService

    @Test("UndoService undo and redo file rename")
    func undoRedoFileRename() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .success(let orig) = FileService.createNewFile(at: dir, name: "draft.txt"),
              case .success(let renamed) = FileService.rename(url: orig, to: "final.txt") else {
            Issue.record("setup failed")
            return
        }

        let undo = UndoService()
        undo.record(.renames([(orig, renamed)], label: "重命名"))
        #expect(undo.canUndo)

        if case .failure(let err) = undo.undo() {
            Issue.record(Comment(rawValue: err.message))
            return
        }
        #expect(FileManager.default.fileExists(atPath: orig.path))
        #expect(!FileManager.default.fileExists(atPath: renamed.path))
        #expect(undo.canRedo)

        if case .failure(let err) = undo.redo() {
            Issue.record(Comment(rawValue: err.message))
            return
        }
        #expect(FileManager.default.fileExists(atPath: renamed.path))
    }

    @Test("SyncCompareService dual-pane comparison")
    func syncCompareService() {
        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)
        let left = [
            FileEntry(url: URL(fileURLWithPath: "/L/common.txt"), isDirectory: false, fileSize: 10, modificationDate: t2),
            FileEntry(url: URL(fileURLWithPath: "/L/leftOnly.txt"), isDirectory: false, fileSize: 10, modificationDate: t1),
        ]
        let right = [
            FileEntry(url: URL(fileURLWithPath: "/R/common.txt"), isDirectory: false, fileSize: 20, modificationDate: t1),
            FileEntry(url: URL(fileURLWithPath: "/R/rightOnly.txt"), isDirectory: false, fileSize: 10, modificationDate: t1),
        ]

        let onlyL = SyncCompareService.compare(left: left, right: right, criterion: .onlyInLeft)
        #expect(onlyL.leftSelection == [URL(fileURLWithPath: "/L/leftOnly.txt")])
        #expect(onlyL.rightSelection.isEmpty)

        let newerL = SyncCompareService.compare(left: left, right: right, criterion: .newerInLeft)
        #expect(newerL.leftSelection == [URL(fileURLWithPath: "/L/common.txt")])

        let diff = SyncCompareService.compare(left: left, right: right, criterion: .different)
        #expect(diff.leftSelection == [URL(fileURLWithPath: "/L/common.txt")])
        #expect(diff.rightSelection == [URL(fileURLWithPath: "/R/common.txt")])
    }

    // MARK: - 6. TaskQueue Concurrency Pump

    @MainActor
    @Test("TaskQueue pumps queued tasks beyond maxConcurrent")
    func taskQueuePumpsBeyondMaxConcurrent() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let q = TaskQueue.shared
        q.clearFinished()
        q.maxConcurrent = 2

        for i in 0..<4 {
            q.enqueueCustom(kind: .copy, title: "Task \(i)", destination: dir) {
                Thread.sleep(forTimeInterval: 0.04)
                return .success(())
            }
        }
        // Poll up to 3s until all 4 finish cleanly
        for _ in 0..<60 {
            if q.activeCount == 0 { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(q.activeCount == 0)
        #expect(q.tasks.count == 4)
        q.clearFinished()
    }

    // MARK: - 7. WebDAV XML Parser & SettingsStore

    @Test("WebDAV PROPFIND XML response parser")
    func webDAVXMLParser() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/dav/</D:href>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Projects/</D:href>
            <D:propstat><D:prop><D:displayname>Projects</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/readme.md</D:href>
            <D:propstat><D:prop><D:displayname>readme.md</D:displayname><D:getcontentlength>4096</D:getcontentlength><D:resourcetype/></D:prop></D:propstat>
          </D:response>
        </D:multistatus>
        """
        let base = URL(string: "https://files.example.com/dav/")!
        let parsed = NetworkService.parseWebDAVMultiStatus(data: Data(xml.utf8), requestURL: base)
        #expect(parsed.count == 2)
        #expect(parsed[0].name == "Projects")
        #expect(parsed[0].isDirectory)
        #expect(parsed[1].name == "readme.md")
        #expect(!parsed[1].isDirectory)
        #expect(parsed[1].fileSize == 4096)
    }

    @Test("SettingsStore round-trip persistence")
    func settingsStoreRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var s = UserSettings()
        s.themePreset = .abyssal
        s.appearanceMode = .dark
        s.density = .spacious
        s.bookmarks.append(SavedBookmark(title: "Code", path: "/tmp"))
        s.setPanePath("/Applications", at: 1)

        let url = dir.appendingPathComponent("settings.json")
        #expect(SettingsStore.save(s, to: url))
        let loaded = SettingsStore.load(from: url)
        #expect(loaded.themePreset == .abyssal)
        #expect(loaded.appearanceMode == .dark)
        #expect(loaded.density == .spacious)
        #expect(loaded.bookmarks.first?.title == "Code")
        #expect(loaded.lastPanePaths[safe: 1] == "/Applications")
    }

    // MARK: - 8. AppState Tabs, Multi-Pane Independence & Stash Shelf

    @MainActor
    @Test("AppState tab lifecycle, independent multi-pane URLs, and stash shelf")
    func appStateTabsLayoutsAndStash() throws {
        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let state = AppState.shared
        let savedSettings = state.settings
        defer {
            state.updateSettings { $0 = savedSettings }
            state.clearStash()
        }

        let tab = state.addTab(url: dir1, layout: .single, activate: true)
        #expect(tab.activePane?.currentURL.path == dir1.path)
        #expect(tab.displayTitle == dir1.lastPathComponent)

        state.setActiveTabLayout(.quartered)
        let qTab = state.activeTab
        #expect(qTab?.layout == .quartered)
        #expect(qTab?.panes.count == 4)

        if let secondPaneID = qTab?.panes[safe: 1]?.id {
            state.updatePane(id: secondPaneID) { $0.currentURL = dir2 }
        }
        state.setActiveTabLayout(.single)
        state.setActiveTabLayout(.vertical)
        #expect(state.activeTab?.panes[safe: 1]?.currentURL.path == dir2.path)

        state.duplicateTab(id: tab.id)
        #expect(state.tabs.count >= 2)
        if let dupID = state.activeTabID {
            state.togglePinTab(id: dupID)
            #expect(state.activeTab?.isPinned == true)
            state.closeTab(id: dupID, force: true)
        }
        state.closeTab(id: tab.id, force: true)

        let e1 = FileEntry(url: dir1, isDirectory: true)
        state.addToStash([e1, e1])
        #expect(state.stashEntries.count == 1)
        state.removeFromStash(id: e1.id)
        #expect(state.stashEntries.isEmpty)
    }

    // MARK: - 9. SidebarView Programmatic Selection Re-entrancy Guard

    @MainActor
    @Test("SidebarView highlightMatching and setNodes do not fire onSelectNode callbacks")
    func sidebarProgrammaticHighlightDoesNotTriggerSelectionCallback() {
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 240, height: 400))

        let child1 = SidebarNode(id: "loc-1", kind: .location, title: "Tmp", iconName: "folder", path: "/tmp")
        let child2 = SidebarNode(id: "loc-2", kind: .location, title: "Var", iconName: "folder", path: "/var")
        let section = SidebarNode(id: "sec-test", kind: .section, title: "Test", children: [child1, child2])

        var callbackCount = 0
        sidebar.onSelectNode = { _ in callbackCount += 1 }
        sidebar.setNodes([section])
        sidebar.layoutSubtreeIfNeeded()

        sidebar.highlightMatching(path: "/tmp")
        sidebar.setNodes([section])
        sidebar.highlightMatching(path: "/var")
        sidebar.highlightMatching(path: "/nonexistent/gotoo-test-path")

        #expect(callbackCount == 0)

        let scroll = sidebar.subviews.compactMap { $0 as? NSScrollView }.first
        let outline = scroll?.documentView as? NSOutlineView
        #expect(scroll != nil)
        #expect(outline != nil)
        if let scroll, let outline {
            #expect(!scroll.hasHorizontalScroller)
            #expect(scroll.horizontalScrollElasticity == .none)
            #expect(scroll.contentView is VerticalOnlyClipView)
            let clamped = scroll.contentView.constrainBoundsRect(NSRect(x: 42, y: 0, width: scroll.contentSize.width, height: scroll.contentSize.height))
            #expect(clamped.origin.x == 0)
            #expect(outline.frame.width <= scroll.contentSize.width + 0.5)

            #expect(outline.isItemExpanded(section))
            sidebar.toggleSectionExpansion(section)
            #expect(!outline.isItemExpanded(section))
            sidebar.toggleSectionExpansion(section)
            #expect(outline.isItemExpanded(section))
        }
    }

    @MainActor
    @Test("FileListView locks horizontal scroll and keeps visible column widths within viewport bounds")
    func fileListFitsViewportWithoutHorizontalOverflow() {
        let original = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(original)
            SettingsStore.save(original)
        }

        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 520, height: 320))
        let scroll = listView.subviews.compactMap { $0 as? NSScrollView }.first
        let table = scroll?.documentView as? NSTableView
        #expect(scroll != nil)
        #expect(table != nil)
        guard let scroll, let table else { return }

        #expect(!scroll.hasHorizontalScroller)
        #expect(scroll.horizontalScrollElasticity == .none)
        #expect(scroll.contentView is VerticalOnlyClipView)
        let clamped = scroll.contentView.constrainBoundsRect(NSRect(x: 35, y: 0, width: 260, height: 240))
        #expect(clamped.origin.x == 0)

        for autoClose in [true, false] {
            AppState.shared.updateSettings { s in
                s.visibleListColumns = ["name", "size", "kind", "date", "availability", "sizeOnDisk"]
                s.autoCloseListColumns = autoClose
            }
            for width in [CGFloat(260), CGFloat(520), CGFloat(900)] {
                listView.frame = NSRect(x: 0, y: 0, width: width, height: 320)
                listView.syncColumnsFromSettings()
                listView.layoutSubtreeIfNeeded()
                let visibleSum = table.tableColumns.filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.width }
                #expect(visibleSum <= scroll.contentSize.width + 0.5)
                #expect(table.frame.width <= scroll.contentSize.width + 0.5)
            }
        }
    }

    // MARK: - 10. Streaming Copy, Conflicts, Glob Hidden Patterns, Text Preview & Metadata

    @Test("Streaming copy tracks exact bytes, preserves permissions, and cleans up on cancel")
    func streamingCopyAndCancellation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("payload.bin")
        let payload = Data(repeating: 0x5A, count: 600_000)
        try payload.write(to: src)
        _ = FileService.setPOSIXPermissions(0o750, for: src)

        let dst = dir.appendingPathComponent("copied.bin")
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var bytes: Int64 = 0
        }
        let counter = Counter()
        let res = FileService.copyItemWithProgress(
            from: src,
            to: dst,
            isCancelled: { false },
            onBytesCopied: { delta in
                counter.lock.withLock { counter.bytes += delta }
            }
        )
        if case .failure(let err) = res {
            Issue.record("streaming copy failed: \(err.message)")
            return
        }
        #expect(counter.bytes == 600_000)
        #expect((try Data(contentsOf: dst)) == payload)
        #expect(FileService.readPOSIXPermissions(for: dst) == 0o750)

        let cancelledDst = dir.appendingPathComponent("cancelled.bin")
        let cancelRes = FileService.copyItemWithProgress(
            from: src,
            to: cancelledDst,
            isCancelled: { true },
            onBytesCopied: { _ in }
        )
        if case .success = cancelRes {
            Issue.record("expected cancellation failure")
        }
        #expect(!FileManager.default.fileExists(atPath: cancelledDst.path))
    }

    @Test("Conflict detection, custom hidden glob filter, and text snippet preview")
    func conflictsHiddenGlobsAndTextSnippet() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("dest")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let f1 = dir.appendingPathComponent("keep.swift")
        let f2 = dir.appendingPathComponent("temp_01.tmp")
        let existing = sub.appendingPathComponent("keep.swift")
        try Data("print(\"hi\")\nline2\n".utf8).write(to: f1)
        try Data("old".utf8).write(to: existing)
        try Data("junk".utf8).write(to: f2)

        let conflicts = FileService.detectConflicts(sources: [f1, f2], destination: sub)
        #expect(conflicts.count == 1)
        #expect(conflicts.first?.source.lastPathComponent == "keep.swift")

        #expect(FileService.matchesGlob("temp_01.tmp", pattern: "*.tmp"))
        #expect(FileService.matchesGlob("build_a", pattern: "build_?"))
        #expect(!FileService.matchesGlob("keep.swift", pattern: "*.tmp"))

        let filtered = FileService.loadEntries(at: dir, showHidden: false, customHiddenPatterns: ["*.tmp"])
        #expect(filtered.contains(where: { $0.name == "keep.swift" }))
        #expect(!filtered.contains(where: { $0.name == "temp_01.tmp" }))

        let unhidden = FileService.loadEntries(at: dir, showHidden: true, customHiddenPatterns: ["*.tmp"])
        #expect(unhidden.contains(where: { $0.name == "temp_01.tmp" }))

        let snippet = FileService.readTextSnippet(for: f1)
        #expect(snippet?.lineCount == 3)
        #expect(snippet?.text.contains("print(\"hi\")") == true)

        let binURL = dir.appendingPathComponent("blob.bin")
        try Data([0x00, 0x01, 0x02, 0x00]).write(to: binURL)
        #expect(FileService.readTextSnippet(for: binURL) == nil)
    }

    @Test("POSIX permission formatting and Finder comment xattr round-trip")
    func posixPermissionsAndFinderComment() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("note.txt")
        try Data("abc".utf8).write(to: file)

        if case .failure(let err) = FileService.setPOSIXPermissions(0o754, for: file) {
            Issue.record("setPOSIXPermissions failed: \(err.message)")
            return
        }
        #expect(FileService.readPOSIXPermissions(for: file) == 0o754)
        #expect(FileService.formatPOSIXPermissions(0o754) == "rwxr-xr-- (754)")

        if case .failure(let err) = FileService.writeFinderComment("重要合同归档", for: file) {
            Issue.record("writeFinderComment failed: \(err.message)")
            return
        }
        #expect(FileService.readFinderComment(for: file) == "重要合同归档")

        _ = FileService.writeFinderComment("", for: file)
        #expect(FileService.readFinderComment(for: file).isEmpty)
    }

    // MARK: - 11. ImageToolsService (Metadata, Convert/Resize, Rotate/Flip)

    @Test("ImageToolsService reads metadata, converts/resizes JPEG, and rotates/flips PNG")
    func imageToolsServiceOperations() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcPNG = dir.appendingPathComponent("rect.png")
        guard let ctx = CGContext(
            data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            Issue.record("Failed to allocate CGContext")
            return
        }
        ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        guard let cg = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(srcPNG as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            Issue.record("Failed to create test PNG")
            return
        }
        CGImageDestinationAddImage(dest, cg, nil)
        #expect(CGImageDestinationFinalize(dest))

        let meta = ImageToolsService.metadata(for: srcPNG)
        #expect(meta?.width == 40)
        #expect(meta?.height == 20)

        let outJPG = dir.appendingPathComponent("scaled.jpg")
        if case .failure(let err) = ImageToolsService.convertImage(at: srcPNG, to: outJPG, format: .jpeg, maxDimension: 20, quality: 0.85) {
            Issue.record("convertImage failed: \(err.message)")
            return
        }
        let jpgMeta = ImageToolsService.metadata(for: outJPG)
        #expect(jpgMeta?.width == 20)
        #expect(jpgMeta?.height == 10)

        let rotRes = ImageToolsService.transformImage(at: srcPNG, transform: .rotateRight90, overwrite: true)
        if case .failure(let err) = rotRes {
            Issue.record("transformImage rotate failed: \(err.message)")
            return
        }
        let rotMeta = ImageToolsService.metadata(for: srcPNG)
        #expect(rotMeta?.width == 20)
        #expect(rotMeta?.height == 40)

        let flipRes = ImageToolsService.transformImage(at: srcPNG, transform: .flipHorizontal, overwrite: false)
        guard case .success(let flippedURL) = flipRes else {
            Issue.record("transformImage flip failed")
            return
        }
        #expect(ImageToolsService.metadata(for: flippedURL)?.width == 20)
    }

    // MARK: - 12. BatchRename Range Mode, Legacy Migration & WebDAV Requests

    @Test("BatchRenameRule range mode and legacy JSON backward compatibility")
    func batchRenameRangeAndLegacyDecode() throws {
        var rm = BatchRenameRule()
        rm.mode = .range
        rm.rangeAction = .remove
        rm.rangeStart = 4
        rm.rangeLength = 4
        #expect(rm.apply(to: "IMG_2026_photo.png", index: 0) == "IMG__photo.png")

        var keep = BatchRenameRule()
        keep.mode = .range
        keep.rangeAction = .keep
        keep.rangeFromEnd = true
        keep.rangeStart = 0
        keep.rangeLength = 5
        #expect(keep.apply(to: "IMG_2026_photo.png", index: 0) == "photo.png")

        // 旧版无 range 字段 JSON 兼容解码
        let legacyRuleJSON = #"{"mode":"序号","sequenceStart":10,"applyToExtension":false}"#
        let decodedRule = try JSONDecoder().decode(BatchRenameRule.self, from: Data(legacyRuleJSON.utf8))
        #expect(decodedRule.mode == .sequence)
        #expect(decodedRule.sequenceStart == 10)
        #expect(decodedRule.rangeLength == 3)

        let legacySettingsJSON = #"{"themePreset":"深海青岚","showHiddenFiles":true}"#
        let decodedSettings = try JSONDecoder().decode(UserSettings.self, from: Data(legacySettingsJSON.utf8))
        #expect(decodedSettings.themePreset == .abyssal)
        #expect(decodedSettings.showHiddenFiles)
        #expect(decodedSettings.defaultConflictPolicy == .ask)
        #expect(decodedSettings.maxConcurrentTasks == 2)
    }

    @Test("WebDAV request builder, SFTP path escaping, and SettingsStore export/import")
    func networkRequestsAndSettingsBackup() throws {
        let cfg = ServerConnectionConfig(name: "NAS", kind: .webdav, host: "nas.local", port: 5006, username: "alice", basePath: "/share", useTLS: true)
        let req = NetworkService.makeWebDAVRequest(
            method: "MOVE",
            config: cfg,
            remotePath: "/share/a.txt",
            password: "secret",
            headers: ["Destination": "https://nas.local:5006/share/b.txt"]
        )
        #expect(req?.httpMethod == "MOVE")
        #expect(req?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        #expect(req?.value(forHTTPHeaderField: "Destination") == "https://nas.local:5006/share/b.txt")

        #expect(NetworkService.escapeSFTPPath("/my docs/a\"b.txt") == "\"/my docs/a\\\"b.txt\"")

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var original = UserSettings()
        original.defaultConflictPolicy = .overwrite
        original.maxConcurrentTasks = 4
        original.customHiddenPatterns = ["*.bak", "dist"]
        let backupURL = dir.appendingPathComponent("backup.json")
        if case .failure(let err) = SettingsStore.exportJSON(original, to: backupURL) {
            Issue.record("exportJSON failed: \(err.message)")
            return
        }
        guard case .success(let imported) = SettingsStore.importJSON(from: backupURL) else {
            Issue.record("importJSON failed")
            return
        }
        #expect(imported.defaultConflictPolicy == .overwrite)
        #expect(imported.maxConcurrentTasks == 4)
        #expect(imported.customHiddenPatterns == ["*.bak", "dist"])
    }

    // MARK: - 13. FileColumnsView & AppState Multi-Pane Helpers

    @MainActor
    @Test("FileColumnsView maintains ancestor column selection and AppState cycles/swaps panes")
    func columnsAndMultiPaneErgonomics() throws {
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("SubFolder")
        let inner = sub.appendingPathComponent("inside.txt")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: inner)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 600, height: 320))
        let rootEntries = FileService.loadEntries(at: dir)
        colView.setEntries(rootEntries)
        colView.selectURLs([sub])
        #expect(colView.columnSelectionCounts == [1, 0])
        #expect(colView.selectedEntries.first?.name == "SubFolder")

        let dir2 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir2) }
        let state = AppState.shared
        let saved = state.settings
        defer { state.updateSettings { $0 = saved } }

        let tab = state.addTab(url: dir, layout: .vertical, activate: true)
        guard tab.panes.count >= 2 else {
            Issue.record("expected 2 panes")
            return
        }
        state.updatePane(id: tab.panes[1].id) { $0.currentURL = dir2 }
        let firstID = tab.panes[0].id
        let secondID = tab.panes[1].id
        #expect(state.activeTab?.activePaneID == firstID)

        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == secondID)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == firstID)

        state.swapFirstTwoPanes()
        #expect(state.activeTab?.panes[0].currentURL.path == dir2.path)
        #expect(state.activeTab?.panes[1].currentURL.path == dir.path)

        state.syncActiveFolderToOtherPane()
        #expect(state.activeTab?.panes[1].currentURL.path == state.activeTab?.panes[0].currentURL.path)

        state.closeTab(id: tab.id, force: true)
    }

    @MainActor
    @Test("setActivePane no-op avoids redundant emit and FileColumnsView setEntries preserves identical tree")
    func activePaneNoOpAndColumnsPreservesSelection() throws {
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("Alpha")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 600, height: 320))
        let entries = FileService.loadEntries(at: dir)
        colView.setEntries(entries)
        colView.selectURLs([sub])
        #expect(colView.columnSelectionCounts == [1, 0])

        // 传入相同条目列表不应重建或丢失 2 栏选中态
        colView.setEntries(entries)
        #expect(colView.columnSelectionCounts == [1, 0])
        #expect(colView.selectedEntries.first?.name == "Alpha")

        let state = AppState.shared
        let saved = state.settings
        defer { state.updateSettings { $0 = saved } }
        let tab = state.addTab(url: dir, layout: .single, activate: true)
        var fireCount = 0
        let obs = state.observe(.activeTab) { fireCount += 1 }
        defer { state.removeObserver(obs) }

        if let pid = state.activePane?.id {
            state.setActivePane(id: pid)
        }
        #expect(fireCount == 0)
        state.closeTab(id: tab.id, force: true)
    }

    @Test("AIPlanExecutor executes approved plan cleanly and rolls back via TransactionJournal")
    func aiPlanExecutorAndRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcA = dir.appendingPathComponent("note_a.txt")
        let srcB = dir.appendingPathComponent("note_b.txt")
        let subDir = dir.appendingPathComponent("Docs", isDirectory: true)
        try Data("alpha".utf8).write(to: srcA)
        try Data("beta".utf8).write(to: srcB)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("ai.sqlite"))
        let journal = TransactionJournal(database: db)

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理文稿",
            summary: "归入 Docs 目录并改名",
            operations: [
                AIFileOperation(kind: .createDirectory, destinationURL: subDir, rationale: "新建 Docs", isApproved: true),
                AIFileOperation(kind: .move, sourceURL: srcA, destinationURL: subDir.appendingPathComponent("alpha.txt"), rationale: "归档 note_a", isApproved: true),
                AIFileOperation(kind: .move, sourceURL: srcB, destinationURL: subDir.appendingPathComponent("beta.txt"), rationale: "未勾选应跳过", isApproved: false)
            ]
        )

        let report = AIPlanExecutor.execute(plan: plan, journal: journal)
        #expect(report.errors.isEmpty)
        #expect(report.succeededCount == 2)
        #expect(report.skippedCount == 1)
        #expect(FileManager.default.fileExists(atPath: subDir.appendingPathComponent("alpha.txt").path))
        #expect(FileManager.default.fileExists(atPath: srcB.path))

        guard let txID = report.transactionID else {
            Issue.record("Missing transaction ID")
            return
        }
        if case .failure(let err) = journal.rollback(transactionID: txID) {
            Issue.record("Rollback failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: srcA.path))
        #expect(!FileManager.default.fileExists(atPath: subDir.path))
    }

    @Test("BatchRenameRule aiSemantic mode and SettingsStore AISettings decode cleanly")
    func aiSemanticRenameAndSettingsCompatibility() throws {
        var rule = BatchRenameRule()
        rule.mode = .aiSemantic
        rule.aiPattern = "{YYYY}_{kind}_{topic}"
        let ref = Date(timeIntervalSince1970: 1_780_000_000)
        let renamed = rule.apply(to: "IMG_invoice_demo.pdf", index: 0, referenceDate: ref)
        #expect(renamed.hasSuffix(".pdf"))
        #expect(renamed.contains("_发票_"))

        // 旧版无 ai 字段 JSON 向后兼容
        let legacyJSON = #"{"showHiddenFiles": true, "maxConcurrentTasks": 4}"#
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.showHiddenFiles)
        #expect(decoded.maxConcurrentTasks == 4)
        #expect(decoded.ai.privacyMode == .strictLocal)
        #expect(decoded.ai.showFolderBrief)
    }

    @MainActor
    @Test("ViewMode includes spatial ⌘5 and SpatialCanvasView switches submodes cleanly")
    func spatialViewModeAndCanvas() throws {
        #expect(ViewMode.allCases.count == 5)
        #expect(ViewMode.spatial.toolTip.contains("⌘5"))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let f1 = dir.appendingPathComponent("invoice_march.pdf")
        let f2 = dir.appendingPathComponent("design_hero.png")
        let f3 = dir.appendingPathComponent("Engine.swift")
        for u in [f1, f2, f3] {
            try Data("sample".utf8).write(to: u)
        }

        let entries = FileService.loadEntries(at: dir)
        let canvas = SpatialCanvasView(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        canvas.setEntries(entries, directory: dir)
        canvas.setSubmode(.smartClusters)
        canvas.selectURLs([f1])
        #expect(canvas.selectedEntries.count == 1)

        var materializedDirName: String?
        canvas.onMaterializeCluster = { cluster, _ in
            materializedDirName = cluster.suggestedFolderName
        }
        canvas.setSubmode(.relationMap)
        canvas.layoutSubtreeIfNeeded()
        #expect(materializedDirName == nil)
    }

    @Test("FileService isValidItemName, atomic overwrite, and case-only batch rename")
    func fileServiceHardening() throws {
        #expect(FileService.isValidItemName("hello.txt"))
        #expect(!FileService.isValidItemName(".."))
        #expect(!FileService.isValidItemName("."))
        #expect(!FileService.isValidItemName("a/b.txt"))
        #expect(!FileService.isValidItemName(""))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.txt")
        let targetDir = dir.appendingPathComponent("Target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try Data("new-content".utf8).write(to: src)
        let targetDst = targetDir.appendingPathComponent("src.txt")
        try Data("older".utf8).write(to: targetDst)
        if case .failure(let err) = FileService.copyURLs([src], to: targetDir, conflict: .overwrite) {
            Issue.record("Atomic overwrite failed: \(err.message)")
        }
        #expect(try String(contentsOf: targetDst, encoding: .utf8) == "new-content")

        // 大小写重命名 (README -> readme) 在 APFS 下仍能成功落盘
        let caseFile = dir.appendingPathComponent("Report.TXT")
        try Data("case".utf8).write(to: caseFile)
        let res = FileService.batchRename(mappings: [(source: caseFile, newName: "report.txt")])
        if case .failure(let err) = res {
            Issue.record("Case rename failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("report.txt").path))
    }

    @MainActor
    @Test("InlineRenameOverlayField selects UTF-16 stem cleanly for emoji, CJK, and folders")
    func inlineRenameStemSelection() {
        let emojiFile = InlineRenameOverlayField.stemSelectionRange(for: "🚀报告_v1.pdf", isDirectory: false)
        let expectedEmojiStem = ("🚀报告_v1" as NSString).length
        #expect(emojiFile == NSRange(location: 0, length: expectedEmojiStem))

        let folderRange = InlineRenameOverlayField.stemSelectionRange(for: "Docs.2026", isDirectory: true)
        #expect(folderRange == NSRange(location: 0, length: ("Docs.2026" as NSString).length))
    }

    @Test("ShortcutRegistry detects conflicts and UserSettings encodes customShortcuts cleanly")
    func shortcutRegistryAndSettings() throws {
        let customBinding = KeyBinding(key: "k", modifiers: [.command])
        let conflict = ShortcutRegistry.findConflict(for: customBinding, excluding: .newTab, custom: [:])
        #expect(conflict == .commandPalette)

        let safeBinding = KeyBinding(key: "j", modifiers: [.command, .option])
        let noConflict = ShortcutRegistry.findConflict(for: safeBinding, excluding: .newTab, custom: [:])
        #expect(noConflict == nil)

        var settings = UserSettings()
        settings.customShortcuts[ShortcutActionID.newTab.rawValue] = safeBinding
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.customShortcuts[ShortcutActionID.newTab.rawValue] == safeBinding)
        #expect(ShortcutRegistry.effectiveBinding(for: .newTab, custom: decoded.customShortcuts) == safeBinding)
    }

    @Test("NetworkService discovers SSH identities, validates permissions, rejects bad SFTP paths, and decodes legacy config")
    func sshKeyDiscoveryAndValidation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let key1 = dir.appendingPathComponent("id_ed25519")
        let key1Pub = dir.appendingPathComponent("id_ed25519.pub")
        let key2 = dir.appendingPathComponent("work_rsa")
        let known = dir.appendingPathComponent("known_hosts")
        try Data("PRIVATE".utf8).write(to: key1)
        try Data("PUBLIC".utf8).write(to: key1Pub)
        try Data("PRIVATE2".utf8).write(to: key2)
        try Data("hosts".utf8).write(to: known)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key1.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: key2.path)

        let discovered = NetworkService.discoverSSHIdentityFiles(sshDirectory: dir)
        #expect(discovered.map(\.name) == ["id_ed25519", "work_rsa"])
        #expect(discovered.first?.isPermissionsSecure == true)
        #expect(discovered.last?.isPermissionsSecure == false)

        if case .failure(let err) = NetworkService.fixSSHKeyPermissions(path: key2.path) {
            Issue.record("fixSSHKeyPermissions failed: \(err.message)")
        }
        let updated = NetworkService.discoverSSHIdentityFiles(sshDirectory: dir)
        #expect(updated.last?.isPermissionsSecure == true)

        if case .success = NetworkService.validatedSFTPPath("-oProxyCommand=bad") {
            Issue.record("Should reject leading dash in SFTP path")
        }
        if case .success = NetworkService.validatedSFTPPath("/home/../etc/passwd") {
            Issue.record("Should reject parent traversal in SFTP path")
        }

        // 旧版 ServerConnectionConfig 无 sshIdentityFile 字段仍能正常解码
        let legacyJSON = #"{"name":"NAS","kind":"SFTP","host":"nas.local","port":22,"username":"u","basePath":"/","useTLS":false}"#
        let cfg = try JSONDecoder().decode(ServerConnectionConfig.self, from: Data(legacyJSON.utf8))
        #expect(cfg.sshIdentityFile == nil)
    }

    @MainActor
    @Test("FileColumnsView reloadColumn preserves ancestor columns after depth > 0 rename")
    func columnsReloadDepthGreaterThanZero() throws {
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("Parent")
        let childA = sub.appendingPathComponent("before.txt")
        let childB = sub.appendingPathComponent("before_renamed.txt")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: childA)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colView.setEntries(FileService.loadEntries(at: dir))
        colView.selectURLs([sub])
        #expect(colView.columnSelectionCounts == [1, 0])

        try FileManager.default.moveItem(at: childA, to: childB)
        colView.reloadColumn(at: 1, directory: sub, selecting: childB)
        #expect(colView.columnSelectionCounts == [1, 1])
        #expect(colView.selectedEntries.first?.name == "before_renamed.txt")
    }

    @MainActor
    @Test("Gotoo UI primitives support all styles, dynamic titles, cards, and theme updates cleanly")
    func gotooUIPrimitivesAndSecondaryWindows() throws {
        // Ensure AppKit is initialized in headless test runner
        _ = NSApplication.shared

        for style in [GotooPillButton.Style.neutral, .accent, .ghost, .destructive] {
            let btn = GotooPillButton(title: "动作", symbol: "sparkles", style: style)
            btn.frame = NSRect(origin: .zero, size: btn.intrinsicContentSize)
            #expect(btn.intrinsicContentSize.width > 20)
            #expect(btn.intrinsicContentSize.height >= 24)
            btn.isEnabled = false
            btn.displayIfNeeded()
            btn.isEnabled = true
            btn.applyTheme()
        }

        let seg = GotooSegmentedPill(titles: ["标签一", "标签二"])
        var picked = -1
        seg.onSelect = { picked = $0 }
        let initialWidth = seg.intrinsicContentSize.width
        #expect(initialWidth > 100)
        #expect(seg.intrinsicContentSize.height == 26)
        seg.setTitle("待审收件箱 (12)", at: 0)
        #expect(seg.intrinsicContentSize.width >= initialWidth)
        seg.selectedIndex = 1
        seg.applyTheme()
        #expect(picked == -1)

        let card = GotooCardView(frame: NSRect(x: 0, y: 0, width: 300, height: 180))
        card.layoutSubtreeIfNeeded()
        card.applyTheme()
        #expect(card.contentContainer.bounds.size == NSSize(width: 300, height: 180))

        let searchField = GotooCapsuleSearchField(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        searchField.stringValue = "test"
        searchField.layoutSubtreeIfNeeded()
        searchField.applyTheme()
        #expect(searchField.stringValue == "test")

        var toggledVal: Bool?
        let toggle = GotooToggleSwitch(isOn: false) { toggledVal = $0 }
        toggle.layoutSubtreeIfNeeded()
        toggle.isOn = true
        toggle.applyTheme()
        #expect(toggle.intrinsicContentSize == NSSize(width: 34, height: 19))
        #expect(toggle.isOn)
        #expect(toggledVal == nil)

        let textField = GotooCapsuleTextField(secure: false, frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        textField.stringValue = "http://localhost:11434/v1"
        textField.layoutSubtreeIfNeeded()
        textField.applyTheme()
        #expect(textField.stringValue == "http://localhost:11434/v1")

        let pop = GotooPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26))
        pop.setItems(["选项 A", "选项 B", "选项 C"], selectedIndex: 1)
        pop.layoutSubtreeIfNeeded()
        pop.applyTheme()
        #expect(pop.titleOfSelectedItem == "选项 B")
        pop.selectItem(withTitle: "选项 C")
        #expect(pop.indexOfSelectedItem == 2)

        let checkbox = GotooCheckBox(title: "包含子目录", isChecked: true)
        #expect(checkbox.isChecked)
        #expect(checkbox.intrinsicContentSize.width > 60)
        checkbox.isChecked = false
        checkbox.applyTheme()
        #expect(!checkbox.isChecked)

        let statusBadge = GotooStatusBadge(frame: NSRect(x: 0, y: 0, width: 90, height: 20))
        statusBadge.configure(text: "✓ 匹配 SHA-256", tint: .systemGreen)
        #expect(!statusBadge.isHidden)
        statusBadge.configure(text: "", tint: .secondaryLabelColor)
        #expect(statusBadge.isHidden)

        let hdrCell = GotooTableHeaderCell(textCell: "名称")
        #expect(hdrCell.stringValue == "名称")

        let readOnlyCapsule = GotooCapsuleTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 26))
        readOnlyCapsule.isEditable = false
        readOnlyCapsule.stringValue = "deadbeef"
        #expect(!readOnlyCapsule.isEditable)
        #expect(readOnlyCapsule.stringValue == "deadbeef")

        let keyBadge = ShortcutBadgeView()
        keyBadge.text = "⌘K"
        keyBadge.isHighlighted = true
        #expect(!keyBadge.isHidden)
        #expect(keyBadge.isHighlighted)
    }

    @MainActor
    @Test("CommandPaletteView aligns table column within scroll content width and secondary windows avoid legacy Aqua controls")
    func commandPaletteAndThemedWindowAudit() throws {
        _ = NSApplication.shared

        func containsLegacyControl(in root: NSView?) -> Bool {
            guard let root else { return false }
            if root is NSSegmentedControl || root is NSSearchField || root is NSPopUpButton {
                return true
            }
            if let btn = root as? NSButton,
               !(btn is GotooPillButton),
               btn.bezelStyle == .rounded || btn.bezelStyle == .recessed {
                return true
            }
            return root.subviews.contains(where: { containsLegacyControl(in: $0) })
        }

        func countSecureFields(in root: NSView?) -> Int {
            guard let root else { return 0 }
            let selfCount = (root is NSSecureTextField) ? 1 : 0
            return selfCount + root.subviews.reduce(0) { $0 + countSecureFields(in: $1) }
        }

        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [])
        palette.orderOut(nil)
        if let scroll = palette.contentView?.subviews.first?.subviews.compactMap({ $0 as? NSScrollView }).first,
           let table = scroll.documentView as? NSTableView,
           let col = table.tableColumns.first {
            #expect(col.width <= scroll.contentSize.width + 0.5)
        }

        let cloudWin = CloudDriveWindowController()
        #expect(cloudWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: cloudWin.window?.contentView))
        cloudWin.applyTheme()

        let original = AppState.shared.settings
        defer {
            AppState.shared.replaceSettings(original)
            SettingsStore.save(original)
        }

        let prefsWin = PreferencesWindowController()
        #expect(prefsWin.window?.titlebarAppearsTransparent == true)
        #expect(prefsWin.window?.styleMask.contains(.fullSizeContentView) == true)
        for cat in 0...5 {
            prefsWin.showCategory(cat)
            #expect(!containsLegacyControl(in: prefsWin.window?.contentView))
        }

        // Strict local hides BYOK API key field; hybridOptIn reveals it
        AppState.shared.updateSettings { $0.ai.privacyMode = .strictLocal }
        prefsWin.showCategory(4)
        #expect(countSecureFields(in: prefsWin.window?.contentView) == 0)

        AppState.shared.updateSettings { $0.ai.privacyMode = .hybridOptIn }
        prefsWin.showCategory(4)
        #expect(countSecureFields(in: prefsWin.window?.contentView) == 1)

        AppState.shared.applyTheme(preset: .nordic, appearance: .dark)
        prefsWin.applyTheme()
        prefsWin.showCategory(0)
        #expect(!containsLegacyControl(in: prefsWin.window?.contentView))

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "测试方案",
            summary: "测试摘要",
            providerName: "Test",
            operations: []
        )
        let diffWin = GhostDiffWindowController(plan: plan)
        #expect(!containsLegacyControl(in: diffWin.window?.contentView))

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dedupeWin = DedupeStudioWindowController(directory: dir, precomputedGroups: [])
        #expect(!containsLegacyControl(in: dedupeWin.window?.contentView))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("ai.sqlite"))
        let inboxEngine = AutoInboxEngine(database: db)
        let inboxWin = AutoInboxRulesWindowController(engine: inboxEngine)
        #expect(!containsLegacyControl(in: inboxWin.window?.contentView))

        let journal = TransactionJournal(database: db)
        let timelineWin = TransactionTimelineWindowController(journal: journal)
        #expect(!containsLegacyControl(in: timelineWin.window?.contentView))

        let syncLeft = dir.appendingPathComponent("SyncL", isDirectory: true)
        let syncRight = dir.appendingPathComponent("SyncR", isDirectory: true)
        try FileManager.default.createDirectory(at: syncLeft, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: syncRight, withIntermediateDirectories: true)
        let syncWin = FolderSyncWindowController(leftURL: syncLeft, rightURL: syncRight)
        #expect(syncWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: syncWin.window?.contentView))

        let zipSrc = dir.appendingPathComponent("zip_audit.txt")
        let zipOut = dir.appendingPathComponent("audit.zip")
        try Data("audit".utf8).write(to: zipSrc)
        let zipEntry = FileService.makeEntry(for: zipSrc)
        _ = FileService.compress([zipEntry], to: zipOut, format: .zip)
        let arcWin = ArchiveInspectorWindowController(archiveURL: zipOut)
        #expect(arcWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: arcWin.window?.contentView))

        let renameWin = BatchRenameWindowController(entries: [zipEntry])
        #expect(renameWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: renameWin.window?.contentView))

        let infoWin = FileInfoWindowController(entry: zipEntry)
        #expect(infoWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: infoWin.window?.contentView))

        let convertWin = ConvertImageWindowController(entries: [])
        #expect(convertWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: convertWin.window?.contentView))

        let hashWin = FileHashWindowController(url: zipSrc)
        #expect(hashWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: hashWin.window?.contentView))

        let matchWin = MatchSelectWindowController()
        #expect(matchWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: matchWin.window?.contentView))

        let syncSelectWin = SyncSelectWindowController()
        #expect(syncSelectWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: syncSelectWin.window?.contentView))

        let compressWin = CompressOptionsWindowController(defaultName: "Audit")
        #expect(compressWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: compressWin.window?.contentView))

        let connectWin = ConnectServerWindowController()
        #expect(connectWin.window?.titlebarAppearsTransparent == true)
        #expect(!containsLegacyControl(in: connectWin.window?.contentView))
    }

    @Test("FolderSyncService scans one-way and two-way diffs, respects exclusions, and records journal")
    func folderSyncScanAndExecute() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let left = dir.appendingPathComponent("Left", isDirectory: true)
        let right = dir.appendingPathComponent("Right", isDirectory: true)
        try FileManager.default.createDirectory(at: left.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: right.appendingPathComponent("sub"), withIntermediateDirectories: true)

        try Data("left-only".utf8).write(to: left.appendingPathComponent("a.txt"))
        try Data("ignored".utf8).write(to: left.appendingPathComponent("cache.tmp"))
        try Data("right-only".utf8).write(to: right.appendingPathComponent("sub/b.txt"))

        let sharedL = left.appendingPathComponent("shared.txt")
        let sharedR = right.appendingPathComponent("shared.txt")
        try Data("older".utf8).write(to: sharedL)
        try Data("newer-content".utf8).write(to: sharedR)
        let oldDate = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: sharedL.path)

        let oneWayRight = FolderSyncService.scan(
            leftRoot: left,
            rightRoot: right,
            options: FolderSyncOptions(mode: .updateRight, includeHidden: false, deleteExtraneous: false, excludePatterns: ["*.tmp"])
        )
        #expect(!oneWayRight.contains(where: { $0.relativePath == "cache.tmp" }))
        #expect(oneWayRight.first(where: { $0.relativePath == "a.txt" })?.action == .copyToRight)
        #expect(oneWayRight.first(where: { $0.relativePath == "sub/b.txt" })?.action == .skip)

        let twoWay = FolderSyncService.scan(
            leftRoot: left,
            rightRoot: right,
            options: FolderSyncOptions(mode: .twoWay, includeHidden: false, deleteExtraneous: false, excludePatterns: ["*.tmp"])
        )
        #expect(twoWay.first(where: { $0.relativePath == "a.txt" })?.action == .copyToRight)
        #expect(twoWay.first(where: { $0.relativePath == "sub/b.txt" })?.action == .copyToLeft)
        #expect(twoWay.first(where: { $0.relativePath == "shared.txt" })?.action == .copyToLeft)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("sync.sqlite"))
        let journal = TransactionJournal(database: db)
        let res = FolderSyncService.execute(items: twoWay, leftRoot: left, rightRoot: right, journal: journal)
        #expect(res.succeeded == 3)
        #expect(res.failed == 0)
        #expect(res.transactionID != nil)
        #expect(FileManager.default.fileExists(atPath: right.appendingPathComponent("a.txt").path))
        #expect(FileManager.default.fileExists(atPath: left.appendingPathComponent("sub/b.txt").path))
        let syncedLeftShared = try String(contentsOf: sharedL, encoding: .utf8)
        #expect(syncedLeftShared == "newer-content")
    }

    @Test("ArchiveBrowseService lists ZIP and TAR.GZ hierarchies, previews content, extracts selectively, and blocks Zip-Slip")
    func archiveBrowseServiceEndToEnd() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(ArchiveBrowseService.sanitizeRelativePath("../etc/passwd") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("/abs/path") == "abs/path")
        #expect(ArchiveBrowseService.sanitizeRelativePath("./nested/../escape") == nil)
        #expect(ArchiveBrowseService.sanitizeRelativePath("./docs/readme.md") == "docs/readme.md")

        let src = dir.appendingPathComponent("Src", isDirectory: true)
        let nested = src.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let topFile = src.appendingPathComponent("top.txt")
        let innerFile = nested.appendingPathComponent("inner.md")
        try Data("top-payload".utf8).write(to: topFile)
        try Data("# Inner Heading".utf8).write(to: innerFile)

        let zipURL = dir.appendingPathComponent("bundle.zip")
        let tarURL = dir.appendingPathComponent("bundle.tar.gz")
        let entries = [FileService.makeEntry(for: topFile), FileService.makeEntry(for: nested)]
        #expect((try? FileService.compress(entries, to: zipURL, format: .zip).get()) != nil)
        #expect((try? FileService.compress(entries, to: tarURL, format: .tarGz).get()) != nil)

        for archiveURL in [zipURL, tarURL] {
            let listed = try ArchiveBrowseService.listEntries(in: archiveURL).get()
            let rootChildren = ArchiveBrowseService.children(of: "", in: listed)
            #expect(rootChildren.contains(where: { $0.name == "nested" && $0.isDirectory }))
            #expect(rootChildren.contains(where: { $0.name == "top.txt" && !$0.isDirectory }))

            let nestedChildren = ArchiveBrowseService.children(of: "nested", in: listed)
            #expect(nestedChildren.count == 1)
            #expect(nestedChildren.first?.name == "inner.md")

            let preview = ArchiveBrowseService.previewData(for: "nested/inner.md", in: archiveURL)
            #expect(preview.flatMap { String(data: $0, encoding: .utf8) } == "# Inner Heading")

            let extractDest = dir.appendingPathComponent("Extract-\(archiveURL.lastPathComponent)", isDirectory: true)
            let count = try ArchiveBrowseService.extractSelected(["nested/inner.md"], from: archiveURL, to: extractDest).get()
            #expect(count == 1)
            #expect(FileManager.default.fileExists(atPath: extractDest.appendingPathComponent("nested/inner.md").path))
            #expect(!FileManager.default.fileExists(atPath: extractDest.appendingPathComponent("top.txt").path))
        }
    }

    @Test("NewFileTemplate, QuickLaunchService, PathBar completion, FileColoringService, and UserSettings compatibility")
    @MainActor
    func newFeaturesCoreAndSettingsRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 5
        comps.hour = 9
        comps.minute = 30
        let fixedDate = Calendar(identifier: .gregorian).date(from: comps)!

        let expanded = FileService.expandTemplateVariables("note_$date(yyyy-MM-dd)_$year.md", now: fixedDate)
        #expect(expanded == "note_2026-12-05_2026.md")

        let shTpl = NewFileTemplate(
            name: "Shell",
            fileNamePattern: "run_$date(yyyyMMdd).sh",
            defaultContent: "#!/bin/zsh\necho $year\n",
            makeExecutable: true
        )
        let createdURL = try FileService.createFileFromTemplate(shTpl, in: dir, now: fixedDate).get()
        #expect(createdURL.lastPathComponent == "run_20261205.sh")
        let scriptContent = try String(contentsOf: createdURL, encoding: .utf8)
        #expect(scriptContent.contains("2026"))
        let perms = (try FileManager.default.attributesOfItem(atPath: createdURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((perms & 0o111) != 0)

        let subAlpha = dir.appendingPathComponent("AlphaProjects", isDirectory: true)
        try FileManager.default.createDirectory(at: subAlpha, withIntermediateDirectories: true)
        let pathBar = PathBarView(frame: .zero)
        let completed = pathBar.completePathPrefix(dir.appendingPathComponent("Alp").path)
        #expect(completed == subAlpha.path + "/")

        let entryA = FileService.makeEntry(for: createdURL)
        let expandedCmd = QuickLaunchService.expandVariables(
            "cat $file --dir $folder --stash $stash_items",
            folder: dir,
            selection: [entryA],
            stash: [entryA],
            shellEscape: true
        )
        #expect(expandedCmd.contains(createdURL.lastPathComponent))
        #expect(!QuickLaunchService.detectInstalledEditors().isEmpty)

        let extRule = FileColorRule(
            name: "Scripts",
            target: .filesOnly,
            extensions: ["sh"],
            namePattern: "^run_",
            nameMatchMode: .regex,
            maxModifiedAgeHours: 48,
            textColorHex: "#2563EB",
            backgroundColorHex: "#3B82F6"
        )
        #expect(FileColoringService.matches(entry: entryA, rule: extRule))
        let colorsOff = FileColoringService.resolveColors(for: entryA, rules: [extRule], enabled: false)
        #expect(colorsOff.textColor == nil)
        let colorsOn = FileColoringService.resolveColors(for: entryA, rules: [extRule], enabled: true)
        #expect(colorsOn.textColor != nil && colorsOn.backgroundColor != nil)

        // Legacy JSON still decodes with defaults + new fields round-trip
        let legacyJSON = #"{"themePreset":"北境蓝灰"}"#
        let decoder = JSONDecoder()
        let decodedLegacy = try decoder.decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.newFileTemplates.count == NewFileTemplate.builtInDefaults.count)
        #expect(decodedLegacy.fileColorRules.count == FileColoringService.defaultPresetRules.count)
        #expect(decodedLegacy.fileColoringEnabled == false)

        var custom = UserSettings()
        custom.fileColoringEnabled = true
        custom.customEditorApp = "/System/Applications/TextEdit.app"
        custom.quickLaunchItems = [QuickLaunchItem(name: "PWD", kind: .shellCommand, target: "pwd")]
        let data = try JSONEncoder().encode(custom)
        let roundTripped = try JSONDecoder().decode(UserSettings.self, from: data)
        #expect(roundTripped.fileColoringEnabled == true)
        #expect(roundTripped.customEditorApp == "/System/Applications/TextEdit.app")
        #expect(roundTripped.quickLaunchItems.count == 1)
    }

    // MARK: - 14. Sidebar & Toolbar Geometry, Disclosure Chevrons & Trailing Symbol Pill

    @MainActor
    @Test("Sidebar removes top toggle/search buttons, hides left outline cell, and places disclosure chevron on the right")
    func sidebarHeaderAndRightAlignedChevronLayout() {
        let sidebar = SidebarView(frame: NSRect(x: 0, y: 0, width: 224, height: 480))
        let topIconButtons = sidebar.subviews.compactMap { $0 as? IconToolButton }
        #expect(!topIconButtons.contains(where: { $0.symbolName == "sidebar.left" || $0.symbolName == "magnifyingglass" }))

        let child = SidebarNode(id: "loc-1", kind: .location, title: "Tmp", iconName: "folder", path: "/tmp")
        let nonEmptySection = SidebarNode(id: "sec-test", kind: .section, title: "Test", children: [child])
        let emptySection = SidebarNode(id: "sec-ws", kind: .section, title: "Workspaces", children: [])
        sidebar.setNodes([nonEmptySection, emptySection])
        sidebar.layoutSubtreeIfNeeded()

        let scroll = sidebar.subviews.compactMap { $0 as? NSScrollView }.first
        let outline = scroll?.documentView as? NSOutlineView
        #expect(outline != nil)
        guard let outline else { return }

        #expect(outline.frameOfOutlineCell(atRow: 0) == .zero)

        let row0 = outline.row(forItem: nonEmptySection)
        #expect(row0 == 0)
        let cell0 = outline.view(atColumn: 0, row: row0, makeIfNecessary: true) as? SidebarCellView
        #expect(cell0 != nil)
        cell0?.layoutSubtreeIfNeeded()
        if let cell0 {
            let titleField = cell0.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "Test" }
            let chevronImg = cell0.subviews.compactMap { $0 as? NSImageView }.first { !$0.isHidden }
            #expect(titleField != nil)
            #expect(chevronImg != nil)
            if let titleField, let chevronImg {
                #expect(chevronImg.frame.minX > titleField.frame.maxX)
                #expect(chevronImg.frame.maxX <= cell0.bounds.width - DesignTokens.sidebarPillInset)
            }
        }

        let emptyRow = outline.row(forItem: emptySection)
        #expect(emptyRow >= 0)
        let emptyCell = outline.view(atColumn: 0, row: emptyRow, makeIfNecessary: true) as? SidebarCellView
        #expect(emptyCell != nil)
        if let emptyCell {
            let visibleChevron = emptyCell.subviews.compactMap { $0 as? NSImageView }.first { !$0.isHidden }
            #expect(visibleChevron == nil)
        }
    }

    @MainActor
    @Test("Toolbar removes sidebar toggle button and positions preview button to the right of search")
    func toolbarButtonOrderAndNoSidebarToggle() {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.setSidebarVisible(false)
        toolbar.layoutSubtreeIfNeeded()

        let buttons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        #expect(!buttons.contains(where: { $0.symbolName == "sidebar.left" }))

        let previewBtn = buttons.first { $0.symbolName == "sidebar.right" }
        let searchContainer = toolbar.subviews
            .compactMap { $0 as? BackgroundView }
            .first { bg in bg.subviews.contains(where: { $0 is NSTextField }) }
        #expect(previewBtn != nil)
        #expect(searchContainer != nil)
        if let previewBtn, let searchContainer {
            #expect(previewBtn.frame.minX > searchContainer.frame.maxX)
        }
    }

    @MainActor
    @Test("MainWindowController uses unifiedCompact toolbar and aligns traffic lights with toolbar controls")
    func mainWindowUnifiedCompactTrafficLightAlignment() throws {
        let originalShowSidebar = AppState.shared.settings.showSidebar
        defer { AppState.shared.updateSettings { $0.showSidebar = originalShowSidebar } }

        let controller = MainWindowController()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        #expect(window.toolbar != nil)
        #expect(window.toolbarStyle == .unifiedCompact)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(controller.sidebarView.headerHeight == controller.toolbarView.frame.height)

        let closeBtn = try #require(window.standardWindowButton(.closeButton))
        let miniBtn = try #require(window.standardWindowButton(.miniaturizeButton))
        let zoomBtn = try #require(window.standardWindowButton(.zoomButton))

        let toolbarButtons = controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }
        let previewBtn = try #require(toolbarButtons.first { $0.symbolName == "sidebar.right" })
        let previewMidYInWin = controller.toolbarView.convert(previewBtn.frame, to: nil).midY

        for trafficBtn in [closeBtn, miniBtn, zoomBtn] {
            let trafficMidYInWin = trafficBtn.convert(trafficBtn.bounds, to: nil).midY
            #expect(abs(trafficMidYInWin - previewMidYInWin) <= 1.0)
        }

        // 隐藏侧栏时，导航按钮组应严格避让交通灯
        if AppState.shared.settings.showSidebar {
            controller.toggleSidebar()
        }
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        let backBtn = try #require(toolbarButtons.first { $0.symbolName == "chevron.left" })
        let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
        let zoomInWin = zoomBtn.convert(zoomBtn.bounds, to: nil)
        #expect(backInWin.minX >= zoomInWin.maxX + 10)
    }

    @MainActor
    @Test("ToolbarView lays out grouped controls in strict non-overlapping left-to-right order at 1000pt")
    func toolbarGroupedOrderAndNoOverlapAtStandardWidth() throws {
        let pane = PaneState(currentURL: FileManager.default.homeDirectoryForCurrentUser, viewMode: .list)
        let tab = WindowTab(layout: .single, panes: [pane])
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.titleToolbarHeight))
        toolbar.sync(pane: pane, tab: tab, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 0)
        toolbar.layoutSubtreeIfNeeded()

        let buttons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        let backBtn = try #require(buttons.first { $0.symbolName == "chevron.left" })
        let forwardBtn = try #require(buttons.first { $0.symbolName == "chevron.right" })
        let upBtn = try #require(buttons.first { $0.symbolName == "arrow.up" })
        let viewModeSeg = try #require(toolbar.subviews.compactMap { $0 as? GotooSegmentedPill }.first)
        let viewCompactBtn = try #require(buttons.first { $0.toolTip?.hasPrefix("视图模式") == true })
        let sortBtn = try #require(buttons.first { $0.symbolName == "arrow.up.arrow.down" })
        let layoutBtn = try #require(buttons.first { $0.toolTip?.contains("窗格布局") == true })
        let syncBtn = try #require(buttons.first { $0.symbolName == "arrow.left.arrow.right" })
        let stashBtn = try #require(buttons.first { $0.symbolName == "tray.and.arrow.down" })
        let appearanceBtn = try #require(buttons.first { $0.symbolName == "moon" || $0.symbolName == "sun.max" })
        let overflowBtn = try #require(buttons.first { $0.symbolName == "ellipsis" })
        let searchContainer = try #require(toolbar.subviews.compactMap { $0 as? BackgroundView }.first { bg in
            bg.subviews.contains { $0 is NSTextField }
        })
        let terminalBtn = try #require(buttons.first { $0.symbolName == "terminal" })
        let previewBtn = try #require(buttons.first { $0.symbolName == "sidebar.right" })

        #expect(viewModeSeg.isHidden == false)
        #expect(viewCompactBtn.isHidden == true)
        #expect(overflowBtn.isHidden == true)
        #expect(syncBtn.isHidden == true)

        let orderedViews: [NSView] = [
            backBtn, forwardBtn, upBtn, toolbar.pathBar,
            viewModeSeg, sortBtn, layoutBtn, stashBtn, appearanceBtn,
            searchContainer, terminalBtn, previewBtn
        ]
        for pair in zip(orderedViews, orderedViews.dropFirst()) {
            #expect(pair.0.frame.maxX <= pair.1.frame.minX)
        }
        #expect(terminalBtn.frame.minX > searchContainer.frame.maxX)
        #expect(previewBtn.frame.minX > searchContainer.frame.maxX)
    }

    @MainActor
    @Test("ToolbarView degrades cleanly across Tier 2 and Tier 3 at narrow multi-pane widths")
    func toolbarThreeTierResponsiveDegradation() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let panes = [
            PaneState(currentURL: home, viewMode: .icons),
            PaneState(currentURL: home, viewMode: .list),
        ]
        let tab = WindowTab(layout: .vertical, panes: panes)

        func visiblePrimaryControls(in toolbar: ToolbarView) -> [NSView] {
            var views: [NSView] = [toolbar.pathBar]
            for sub in toolbar.subviews {
                if sub.isHidden { continue }
                if sub is IconToolButton || sub is GotooSegmentedPill {
                    views.append(sub)
                } else if let bg = sub as? BackgroundView, bg.subviews.contains(where: { $0 is NSTextField }) {
                    views.append(bg)
                }
            }
            return views.sorted { $0.frame.minX < $1.frame.minX }
        }

        // Tier 2: 680pt multi-pane -> 视图模式折叠为单按钮，工作区完整保留
        let toolbar2 = ToolbarView(frame: NSRect(x: 0, y: 0, width: 680, height: DesignTokens.titleToolbarHeight))
        toolbar2.sync(pane: panes[0], tab: tab, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 2)
        toolbar2.layoutSubtreeIfNeeded()

        let buttons2 = toolbar2.subviews.compactMap { $0 as? IconToolButton }
        let seg2 = try #require(toolbar2.subviews.compactMap { $0 as? GotooSegmentedPill }.first)
        let compact2 = try #require(buttons2.first { $0.toolTip?.hasPrefix("视图模式") == true })
        let overflow2 = try #require(buttons2.first { $0.symbolName == "ellipsis" })
        let sync2 = try #require(buttons2.first { $0.symbolName == "arrow.left.arrow.right" })
        #expect(seg2.isHidden == true)
        #expect(compact2.isHidden == false)
        #expect(overflow2.isHidden == true)
        #expect(sync2.isHidden == false)
        #expect(toolbar2.pathBar.frame.width >= 80)

        let vis2 = visiblePrimaryControls(in: toolbar2)
        for pair in zip(vis2, vis2.dropFirst()) {
            #expect(pair.0.frame.maxX <= pair.1.frame.minX)
        }

        // Tier 3: 520pt multi-pane -> 次要工具折叠入更多按钮并同步徽章数量
        let toolbar3 = ToolbarView(frame: NSRect(x: 0, y: 0, width: 520, height: DesignTokens.titleToolbarHeight))
        toolbar3.sync(pane: panes[0], tab: tab, sidebarVisible: true, previewVisible: true, stashVisible: false, stashCount: 3)
        toolbar3.layoutSubtreeIfNeeded()

        let buttons3 = toolbar3.subviews.compactMap { $0 as? IconToolButton }
        let seg3 = try #require(toolbar3.subviews.compactMap { $0 as? GotooSegmentedPill }.first)
        let compact3 = try #require(buttons3.first { $0.toolTip?.hasPrefix("视图模式") == true })
        let overflow3 = try #require(buttons3.first { $0.symbolName == "ellipsis" })
        let stash3 = try #require(buttons3.first { $0.symbolName == "tray.and.arrow.down" })
        let sync3 = try #require(buttons3.first { $0.symbolName == "arrow.left.arrow.right" })
        #expect(seg3.isHidden == true)
        #expect(compact3.isHidden == false)
        #expect(overflow3.isHidden == false)
        #expect(overflow3.badgeCount == 3)
        #expect(stash3.isHidden == true)
        #expect(sync3.isHidden == true)
        #expect(toolbar3.pathBar.frame.width >= 80)

        let vis3 = visiblePrimaryControls(in: toolbar3)
        for pair in zip(vis3, vis3.dropFirst()) {
            #expect(pair.0.frame.maxX <= pair.1.frame.minX)
        }
    }

    @MainActor
    @Test("ToolbarView honors trafficLightsClearance when sidebar is hidden and custom leading inset in fullscreen")
    func toolbarTrafficLightsClearanceAndCustomLeadingInset() throws {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: DesignTokens.titleToolbarHeight))
        toolbar.setSidebarVisible(false)
        toolbar.layoutSubtreeIfNeeded()

        let navBg = try #require(toolbar.subviews.compactMap { $0 as? BackgroundView }.first { bg in
            !bg.subviews.contains { $0 is NSTextField }
        })
        #expect(navBg.frame.minX == DesignTokens.trafficLightsClearance)

        toolbar.setTrafficLightsLeadingInset(DesignTokens.windowEdgeMargin)
        toolbar.layoutSubtreeIfNeeded()
        #expect(navBg.frame.minX == DesignTokens.windowEdgeMargin)
    }

    @Test("SavedWorkspace decodes legacy JSON and round-trips iconName and WorkspaceWindowLayout")
    func savedWorkspaceLegacyAndExtendedRoundTrip() throws {
        let legacyID = UUID()
        let legacyJSON = """
        {
          "id": "\(legacyID.uuidString)",
          "name": "旧版工作区",
          "tabs": [
            {
              "layout": "垂直双栏",
              "panePaths": ["/tmp"]
            }
          ]
        }
        """
        let legacy = try JSONDecoder().decode(SavedWorkspace.self, from: Data(legacyJSON.utf8))
        #expect(legacy.id == legacyID)
        #expect(legacy.name == "旧版工作区")
        #expect(legacy.iconName == SavedWorkspace.defaultIconName)
        #expect(legacy.windowLayout == nil)
        #expect(legacy.tabs.first?.isPinned == false)
        #expect(legacy.tabs.first?.syncBrowsing == false)
        #expect(legacy.tabs.first?.activePaneIndex == 0)

        let wl = WorkspaceWindowLayout(
            windowFrame: SavedWindowFrame(x: 120, y: 80, width: 1320, height: 820),
            showSidebar: false,
            sidebarWidth: 260,
            showPreview: true,
            previewWidth: 310,
            rightPanelMode: .terminal,
            showStash: true,
            activeTabIndex: 1
        )
        let tab = SavedWorkspaceTab(
            layout: .vertical,
            panePaths: ["/tmp", "/var"],
            customTitle: "双栏",
            viewModes: [.list, .icons],
            isPinned: true,
            syncBrowsing: true,
            activePaneIndex: 1
        )
        let ws = SavedWorkspace(
            name: "新版工作区",
            tabs: [tab],
            iconName: "hammer.fill",
            windowLayout: wl
        )
        let encoded = try JSONEncoder().encode(ws)
        let decoded = try JSONDecoder().decode(SavedWorkspace.self, from: encoded)
        #expect(decoded.name == "新版工作区")
        #expect(decoded.iconName == "hammer.fill")
        #expect(decoded.windowLayout == wl)
        #expect(decoded.tabs.first == tab)
    }

    @MainActor
    @Test("MainWindowController positions WorkspaceSwitcherButton right of traffic lights and clears toolbar when sidebar hidden")
    func workspaceSwitcherPositionAndClearance() throws {
        let originalShowSidebar = AppState.shared.settings.showSidebar
        defer { AppState.shared.updateSettings { $0.showSidebar = originalShowSidebar } }

        let controller = MainWindowController()
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        let zoomBtn = try #require(window.standardWindowButton(.zoomButton))
        let zoomInWin = zoomBtn.convert(zoomBtn.bounds, to: nil)
        let wsInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)

        #expect(wsInWin.minX >= zoomInWin.maxX + 10)
        #expect(abs(wsInWin.midY - zoomInWin.midY) <= 1.0)
        #expect(controller.workspaceSwitcher.frame.maxX <= controller.sidebarView.frame.maxX)
        #expect(controller.workspaceSwitcher.intrinsicContentSize.width < 100)

        if AppState.shared.settings.showSidebar {
            controller.toggleSidebar()
        }
        controller.layoutWindowSubtree()
        controller.toolbarView.layoutSubtreeIfNeeded()

        let wsHiddenInWin = controller.workspaceSwitcher.convert(controller.workspaceSwitcher.bounds, to: nil)
        let backBtn = try #require(controller.toolbarView.subviews.compactMap { $0 as? IconToolButton }.first { $0.symbolName == "chevron.left" })
        let backInWin = controller.toolbarView.convert(backBtn.frame, to: nil)
        #expect(wsHiddenInWin.minX >= zoomInWin.maxX + 8)
        #expect(backInWin.minX >= wsHiddenInWin.maxX + 6)
    }

    @MainActor
    @Test("Workspace remembers full window layout, detects changes, and restores added/closed tabs and panels")
    func workspaceSaveModifyAndRestoreChanges() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        let dir3 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
            try? FileManager.default.removeItem(at: dir3)
        }

        state.updateSettings {
            $0.activeWorkspaceID = nil
            $0.showSidebar = true
            $0.showPreview = true
        }
        let controller = MainWindowController()
        controller.bootstrap()
        controller.setPaneLayout(.vertical)
        if let panes = state.activeTab?.panes, panes.count >= 2 {
            controller.navigatePane(panes[0].id, to: dir1)
            controller.navigatePane(panes[1].id, to: dir2)
        }
        while state.tabs.count > 1, let lastID = state.tabs.last?.id {
            state.closeTab(id: lastID, force: true)
        }

        let saved = try #require(controller.saveCurrentWorkspace(name: "研发空间", iconName: "hammer.fill"))
        #expect(saved.iconName == "hammer.fill")
        #expect(controller.workspaceSwitcher.workspaceTitle == "研发空间")
        #expect(controller.workspaceSwitcher.iconName == "hammer.fill")
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
        #expect(controller.workspaceSwitcher.isModified == false)

        // 1. 新增标签页 + 改动窗格布局 + 隐藏侧栏与检查器 + 展开暂存架
        let extraTab = state.addTab(url: dir3, layout: .single, activate: true)
        controller.toggleSidebar()
        controller.togglePreview()
        controller.toggleStashShelf()

        let dirtySummary = controller.currentWorkspaceChangeSummary()
        #expect(dirtySummary.hasChanges == true)
        #expect(dirtySummary.tabDelta == 1)
        #expect(dirtySummary.windowLayoutChanged == true)
        #expect(controller.workspaceSwitcher.isModified == true)

        // 2. 恢复变动：退回已保存的标签数、双栏布局、目录与面板状态
        controller.restoreWorkspaceChanges()
        #expect(state.tabs.count == 1)
        #expect(state.activeTab?.layout == .vertical)
        #expect(state.activeTab?.panes[0].currentURL.standardizedFileURL == dir1.standardizedFileURL)
        #expect(state.activeTab?.panes[1].currentURL.standardizedFileURL == dir2.standardizedFileURL)
        #expect(state.settings.showSidebar == true)
        #expect(state.settings.showPreview == true)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
        #expect(controller.workspaceSwitcher.isModified == false)
        _ = extraTab

        // 3. 在多标签工作区中关闭一个标签页后也可退回
        _ = state.addTab(url: dir3, layout: .single, activate: false)
        _ = try #require(controller.updateActiveWorkspace())
        #expect(state.tabs.count == 2)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)

        if let secondID = state.tabs.last?.id {
            state.closeTab(id: secondID, force: true)
        }
        #expect(state.tabs.count == 1)
        #expect(controller.currentWorkspaceChangeSummary().tabDelta == -1)

        controller.restoreWorkspaceChanges()
        #expect(state.tabs.count == 2)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
    }

    @MainActor
    @Test("Unnamed workspace session baseline supports reverting added tabs")
    func unnamedSessionBaselineRestoreChanges() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        state.updateSettings { $0.activeWorkspaceID = nil }
        let controller = MainWindowController()
        controller.bootstrap()
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
        #expect(controller.workspaceSwitcher.isModified == false)
        let baselineCount = state.tabs.count

        _ = state.addTab(url: dir, layout: .single, activate: true)
        _ = state.addTab(url: dir, layout: .single, activate: true)
        #expect(controller.currentWorkspaceChangeSummary().tabDelta == 2)
        #expect(controller.workspaceSwitcher.isModified == true)

        controller.restoreWorkspaceChanges()
        #expect(state.tabs.count == baselineCount)
        #expect(controller.currentWorkspaceChangeSummary().hasChanges == false)
    }

    @MainActor
    @Test("AppState.searchWorkspaces and WorkspacePopoverController filter by workspace name and directory path")
    func workspaceSearchAndPopoverFiltering() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        let root = try makeTempDir()
        let frontDir = root.appendingPathComponent("FrontendApp", isDirectory: true)
        let docDir = root.appendingPathComponent("ArchiveDocs", isDirectory: true)
        try FileManager.default.createDirectory(at: frontDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        state.updateSettings {
            $0.workspaces = []
            $0.activeWorkspaceID = nil
        }

        if let pid = state.activePane?.id {
            state.updatePane(id: pid) { $0.currentURL = frontDir }
        } else {
            _ = state.addTab(url: frontDir, layout: .single, activate: true)
        }
        let ws1 = try #require(state.saveCurrentWorkspace(name: "前端项目", iconName: "hammer.fill"))

        if let pid = state.activePane?.id {
            state.updatePane(id: pid) { $0.currentURL = docDir }
        }
        let ws2 = try #require(state.saveCurrentWorkspace(name: "文档归档", iconName: "archivebox.fill"))

        #expect(state.searchWorkspaces(query: "前端").map(\.id) == [ws1.id])
        #expect(state.searchWorkspaces(query: "ArchiveDocs").map(\.id) == [ws2.id])

        let popover = WorkspacePopoverController()
        popover.reloadData()
        #expect(popover.visibleWorkspaceIDs == [ws1.id, ws2.id])

        popover.applySearchQuery("Archive")
        #expect(popover.visibleWorkspaceIDs == [ws2.id])

        popover.applySearchQuery("不存在的关键词")
        #expect(popover.visibleWorkspaceIDs.isEmpty)
    }

    @MainActor
    @Test("WorkspacePopoverController keeps all visible subviews strictly within symmetric bounds with zero clipping")
    func workspacePopoverSymmetricBoundsAndNoClipping() throws {
        let state = AppState.shared
        let origSettings = state.settings
        let origTabs = state.currentWorkspaceTabsSnapshot()
        let origActiveIdx = state.activeTabIndex ?? 0
        defer {
            state.updateSettings { $0 = origSettings }
            if !origTabs.isEmpty {
                state.revertToWorkspaceSnapshot(tabs: origTabs, activeTabIndex: origActiveIdx)
            }
        }

        state.updateSettings {
            $0.workspaces = []
            $0.activeWorkspaceID = nil
        }

        let popover = WorkspacePopoverController()
        popover.reloadData()
        popover.view.layoutSubtreeIfNeeded()

        let bounds = popover.view.bounds
        #expect(bounds.width == 304)
        #expect(bounds.height >= 190)

        for sub in popover.view.subviews where !sub.isHidden {
            #expect(sub.frame.minX >= 0)
            #expect(sub.frame.maxX <= bounds.width)
            #expect(sub.frame.minY >= 0)
            #expect(sub.frame.maxY <= bounds.height)
        }

        let cards = popover.view.subviews.compactMap { $0 as? BackgroundView }.filter { !$0.isHidden }
        let activeCard = try #require(cards.first)
        let leftMargin = activeCard.frame.minX
        let rightMargin = bounds.width - activeCard.frame.maxX
        #expect(abs(leftMargin - rightMargin) <= 0.5)
        #expect(leftMargin == 12)
    }

    @MainActor
    @Test("GotooPillButton supports trailing symbol positioning")
    func gotooPillButtonTrailingSymbolPosition() {
        let btn = GotooPillButton(title: "高级选项", symbol: "chevron.right", style: .ghost)
        btn.symbolPosition = .trailing
        #expect(btn.symbolPosition == .trailing)
        let size = btn.intrinsicContentSize
        btn.frame = NSRect(origin: .zero, size: size)
        btn.layoutSubtreeIfNeeded()
        #expect(size.width > 40 && size.height >= 24)
        #expect(btn.bitmapImageRepForCachingDisplay(in: btn.bounds) != nil)
    }

    @MainActor
    @Test("PreviewPanelView metadata rows fill stack width and right-align values")
    func previewPanelMetaRowsRightAligned() {
        func findFirst<T: NSView>(ofType type: T.Type, in root: NSView, matching: (T) -> Bool) -> T? {
            if let match = root as? T, matching(match) { return match }
            for sub in root.subviews {
                if let found = findFirst(ofType: type, in: sub, matching: matching) { return found }
            }
            return nil
        }

        let preview = PreviewPanelView(frame: NSRect(x: 0, y: 0, width: 320, height: 560))
        preview.disableLiveQuickLookView = true

        func verifyMetaAlignment(file: String = #filePath, line: Int = #line) {
            preview.layoutSubtreeIfNeeded()
            let metaStack = findFirst(ofType: NSStackView.self, in: preview) { $0.orientation == .vertical }
            #expect(metaStack != nil)
            guard let metaStack, let metaCard = metaStack.superview else { return }

            #expect(abs(metaStack.bounds.width - (metaCard.bounds.width - 20)) <= 1.0)
            #expect(metaStack.bounds.width <= preview.bounds.width)

            let visibleRows = metaStack.arrangedSubviews.filter { !$0.isHidden }
            #expect(!visibleRows.isEmpty)
            for row in visibleRows {
                #expect(abs(row.frame.width - metaStack.bounds.width) <= 1.0)
                let valLabel = row.subviews.compactMap { $0 as? NSTextField }.first { $0.alignment == .right }
                #expect(valLabel != nil)
                if let valLabel {
                    let alignedMaxX = valLabel.alignmentRect(forFrame: valLabel.frame).maxX
                    #expect(abs(alignedMaxX - row.bounds.width) <= 1.0)
                }
            }
        }

        let now = Date()
        let folderEntry = FileEntry(
            url: URL(fileURLWithPath: "/Users/sample/Public"),
            name: "Public",
            isDirectory: true,
            modificationDate: now,
            creationDate: now,
            localizedKind: "Folder"
        )
        preview.setEntries([folderEntry])
        verifyMetaAlignment()

        let longPath = "/Users/sample/" + String(repeating: "nested/", count: 16) + "target.txt"
        let longPathEntry = FileEntry(
            url: URL(fileURLWithPath: longPath),
            name: "target.txt",
            isDirectory: false,
            fileSize: 1024,
            modificationDate: now,
            creationDate: now,
            localizedKind: "Text"
        )
        preview.setEntries([longPathEntry])
        verifyMetaAlignment()

        let accountID = UUID()
        let cloudEntry = FileEntry(
            url: CloudLocationURL.make(provider: .googleDrive, accountID: accountID, remoteID: "f-align"),
            name: "Deck.pptx",
            isDirectory: false,
            fileSize: 4096,
            modificationDate: now,
            creationDate: now,
            localizedKind: "Presentation",
            isRemote: true,
            remoteID: "f-align",
            cloudSyncState: .cloudOnly,
            sizeOnDisk: 0
        )
        preview.setEntries([cloudEntry])
        verifyMetaAlignment()

        for width in [DesignTokens.previewMinWidth, 380.0] {
            preview.frame.size.width = width
            verifyMetaAlignment()
        }
    }

    @MainActor
    @Test("Preferences window docks flush to right edge of main window with matching height")
    func preferencesWindowDocksFlushRightToMainWindow() {
        // 1. Pure geometry checks
        let dialogW: CGFloat = 780

        let wideScreen = NSRect(x: 0, y: 0, width: 2560, height: 1440)
        let mainWide = NSRect(x: 100, y: 200, width: 1240, height: 780)
        let dockedWide = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWide,
            dialogWidth: dialogW,
            visibleScreenFrame: wideScreen
        )
        #expect(dockedWide.minX == mainWide.maxX)
        #expect(dockedWide.minY == mainWide.minY)
        #expect(dockedWide.maxY == mainWide.maxY)
        #expect(dockedWide.height == mainWide.height)
        #expect(dockedWide.width == dialogW)

        let tightScreen = NSRect(x: 0, y: 25, width: 1512, height: 920)
        let mainTight = NSRect(x: 100, y: 100, width: 1240, height: 780)
        let dockedTight = MainWindowController.preferencesDockedFrame(
            mainFrame: mainTight,
            dialogWidth: dialogW,
            visibleScreenFrame: tightScreen
        )
        #expect(dockedTight.maxX == tightScreen.maxX)
        #expect(dockedTight.minY == mainTight.minY)
        #expect(dockedTight.height == mainTight.height)

        let secondScreen = NSRect(x: 1920, y: 0, width: 1440, height: 900)
        let mainSecond = NSRect(x: 2000, y: 50, width: 1200, height: 700)
        let dockedSecond = MainWindowController.preferencesDockedFrame(
            mainFrame: mainSecond,
            dialogWidth: dialogW,
            visibleScreenFrame: secondScreen
        )
        #expect(dockedSecond.minX == secondScreen.maxX - dialogW)
        #expect(dockedSecond.minY == mainSecond.minY)
        #expect(dockedSecond.height == mainSecond.height)

        let narrowScreen = NSRect(x: 0, y: 0, width: 600, height: 800)
        let dockedNarrow = MainWindowController.preferencesDockedFrame(
            mainFrame: NSRect(x: 50, y: 40, width: 500, height: 700),
            dialogWidth: dialogW,
            visibleScreenFrame: narrowScreen
        )
        #expect(dockedNarrow.minX == narrowScreen.minX)

        let dockedNilScreen = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWide,
            dialogWidth: dialogW,
            visibleScreenFrame: nil
        )
        #expect(dockedNilScreen.minX == mainWide.maxX)
        #expect(dockedNilScreen.height == mainWide.height)

        // 2. Integration check with MainWindowController
        let controller = MainWindowController()
        guard let mainWin = controller.window else {
            Issue.record("MainWindowController window should exist")
            return
        }
        defer {
            controller.currentPreferencesWindow?.close()
            mainWin.close()
        }

        controller.showPreferences()
        guard let prefsWin = controller.currentPreferencesWindow?.window else {
            Issue.record("Preferences window should exist after showPreferences()")
            return
        }

        let expected1 = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: prefsWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(prefsWin.frame.minX - expected1.minX) <= 1.0)
        #expect(abs(prefsWin.frame.minY - mainWin.frame.minY) <= 1.0)
        #expect(abs(prefsWin.frame.height - mainWin.frame.height) <= 1.0)

        controller.currentPreferencesWindow?.close()
        mainWin.setFrame(NSRect(x: mainWin.frame.minX, y: mainWin.frame.minY, width: mainWin.frame.width, height: 660), display: false)
        controller.showPreferences()

        let expected2 = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: prefsWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(prefsWin.frame.minX - expected2.minX) <= 1.0)
        #expect(abs(prefsWin.frame.minY - mainWin.frame.minY) <= 1.0)
        #expect(abs(prefsWin.frame.height - mainWin.frame.height) <= 1.0)
    }

    @MainActor
    @Test("Cloud drive and connect server dialogs dock flush to right edge of main window with matching height")
    func cloudDriveAndServerDialogsDockFlushRightToMainWindow() {
        let controller = MainWindowController()
        guard let mainWin = controller.window else {
            Issue.record("MainWindowController window should exist")
            return
        }
        defer {
            controller.currentCloudDriveWindow?.close()
            controller.currentServerWindow?.close()
            mainWin.close()
        }

        controller.openConnectCloudDrive()
        guard let cloudWin = controller.currentCloudDriveWindow?.window else {
            Issue.record("CloudDrive window should exist after openConnectCloudDrive()")
            return
        }
        let expectedCloud = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: cloudWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(cloudWin.frame.minX - expectedCloud.minX) <= 1.0)
        #expect(abs(cloudWin.frame.minY - mainWin.frame.minY) <= 1.0)
        #expect(abs(cloudWin.frame.height - mainWin.frame.height) <= 1.0)

        controller.showConnectServer()
        guard let serverWin = controller.currentServerWindow?.window else {
            Issue.record("ConnectServer window should exist after showConnectServer()")
            return
        }
        let expectedServer = MainWindowController.preferencesDockedFrame(
            mainFrame: mainWin.frame,
            dialogWidth: serverWin.frame.width,
            visibleScreenFrame: (mainWin.screen ?? NSScreen.main)?.visibleFrame
        )
        #expect(abs(serverWin.frame.minX - expectedServer.minX) <= 1.0)
        #expect(abs(serverWin.frame.minY - mainWin.frame.minY) <= 1.0)
        #expect(abs(serverWin.frame.height - mainWin.frame.height) <= 1.0)
    }

    // MARK: - 排序与分组全面测试

    @Test("SortKey smart defaults and FileService sorting rules (placement, packages, tie-breakers, new keys)")
    func sortKeyDefaultsAndFileServiceSorting() {
        #expect(SortKey.name.defaultAscending == true)
        #expect(SortKey.kind.defaultAscending == true)
        #expect(SortKey.fileExtension.defaultAscending == true)
        #expect(SortKey.tag.defaultAscending == true)
        #expect(SortKey.size.defaultAscending == false)
        #expect(SortKey.sizeOnDisk.defaultAscending == false)
        #expect(SortKey.date.defaultAscending == false)
        #expect(SortKey.created.defaultAscending == false)
        #expect(SortKey.dateAdded.defaultAscending == false)

        let now = Date()
        let base = URL(fileURLWithPath: "/tmp/sort-test")
        let folderA = FileEntry(url: base.appendingPathComponent("AlphaDir"), isDirectory: true, modificationDate: now)
        let folderB = FileEntry(url: base.appendingPathComponent("BetaDir"), isDirectory: true, modificationDate: now)
        let appPkg = FileEntry(
            url: base.appendingPathComponent("Xcode.app"),
            isDirectory: true,
            isPackage: true,
            fileSize: 5000,
            modificationDate: now.addingTimeInterval(-100),
            addedDate: now.addingTimeInterval(-300),
            localizedKind: "应用程序",
            tagNames: ["开发"],
            sizeOnDisk: 4096
        )
        let docA = FileEntry(
            url: base.appendingPathComponent("a_note.txt"),
            isDirectory: false,
            fileSize: 200,
            modificationDate: now,
            addedDate: now.addingTimeInterval(-10),
            localizedKind: "文本文稿",
            tagNames: ["工作"],
            sizeOnDisk: 4096
        )
        let docB = FileEntry(
            url: base.appendingPathComponent("b_note.md"),
            isDirectory: false,
            fileSize: 200,
            modificationDate: now,
            addedDate: now.addingTimeInterval(-20),
            localizedKind: "文本文稿",
            tagNames: [],
            sizeOnDisk: 2048
        )
        let readmeNoExt = FileEntry(
            url: base.appendingPathComponent("README"),
            isDirectory: false,
            fileSize: 900,
            modificationDate: now.addingTimeInterval(-50),
            addedDate: nil,
            localizedKind: "文稿",
            tagNames: ["重要"],
            sizeOnDisk: 1024
        )
        let all = [readmeNoExt, docB, appPkg, folderB, docA, folderA]

        // 1. 大小降序 + 文件夹置顶：.app 包文件应被视为普通文件参与大小排序，且相同大小/文件夹次级保持 A→Z 升序
        let sizeDescTop = FileService.sortEntries(all, by: .size, ascending: false, folderPlacement: .top)
        #expect(sizeDescTop.map(\.name) == ["AlphaDir", "BetaDir", "Xcode.app", "README", "a_note.txt", "b_note.md"])

        // 2. 文件夹置底
        let nameAscBottom = FileService.sortEntries(all, by: .name, ascending: true, folderPlacement: .bottom)
        #expect(nameAscBottom.map(\.name) == ["a_note.txt", "b_note.md", "README", "Xcode.app", "AlphaDir", "BetaDir"])

        // 3. 文件夹与文件混合（按名称升序）
        let nameAscMixed = FileService.sortEntries(all, by: .name, ascending: true, folderPlacement: .mixed)
        #expect(nameAscMixed.map(\.name) == ["a_note.txt", "AlphaDir", "b_note.md", "BetaDir", "README", "Xcode.app"])

        // 4. 修改时间降序：相同日期的 a_note.txt 排在 b_note.md 前（不倒置次级排序）
        let dateDesc = FileService.sortEntries([docB, docA, readmeNoExt], by: .date, ascending: false, folderPlacement: .mixed)
        #expect(dateDesc.map(\.name) == ["a_note.txt", "b_note.md", "README"])

        // 5. 按类型排序：同类（文本文稿）次级按扩展名排序 (.md < .txt)
        let kindAsc = FileService.sortEntries([docA, docB], by: .kind, ascending: true, folderPlacement: .mixed)
        #expect(kindAsc.map(\.name) == ["b_note.md", "a_note.txt"])

        // 6. 按扩展名排序：无扩展名 README 始终置末
        let extAsc = FileService.sortEntries([readmeNoExt, docA, docB], by: .fileExtension, ascending: true, folderPlacement: .mixed)
        #expect(extAsc.map(\.name) == ["b_note.md", "a_note.txt", "README"])
        let extDesc = FileService.sortEntries([readmeNoExt, docA, docB], by: .fileExtension, ascending: false, folderPlacement: .mixed)
        #expect(extDesc.map(\.name) == ["a_note.txt", "b_note.md", "README"])

        // 7. 按添加时间降序：nil 置末
        let addedDesc = FileService.sortEntries([readmeNoExt, appPkg, docB, docA], by: .dateAdded, ascending: false, folderPlacement: .mixed)
        #expect(addedDesc.map(\.name) == ["a_note.txt", "b_note.md", "Xcode.app", "README"])

        // 8. 按占用空间降序
        let diskDesc = FileService.sortEntries([readmeNoExt, docB, docA, appPkg], by: .sizeOnDisk, ascending: false, folderPlacement: .mixed)
        #expect(diskDesc.map(\.name) == ["a_note.txt", "Xcode.app", "b_note.md", "README"])

        // 9. 按标签排序：无标签始终置末
        let tagAsc = FileService.sortEntries([docB, docA, readmeNoExt], by: .tag, ascending: true, folderPlacement: .mixed)
        #expect(tagAsc.map(\.name) == ["a_note.txt", "README", "b_note.md"])
    }

    @Test("FileService grouping buckets and intra-group sorting")
    func fileServiceGrouping() {
        let cal = Calendar.current
        let refDate = cal.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
        let today = refDate.addingTimeInterval(-3600)
        let yesterday = refDate.addingTimeInterval(-24 * 3600)
        let lastYear = cal.date(byAdding: .year, value: -1, to: refDate) ?? refDate.addingTimeInterval(-400 * 86400)
        let base = URL(fileURLWithPath: "/tmp/group-test")

        let dir = FileEntry(url: base.appendingPathComponent("Docs"), isDirectory: true, modificationDate: today)
        let huge = FileEntry(url: base.appendingPathComponent("video.mov"), isDirectory: false, fileSize: 2_000_000_000, modificationDate: today, localizedKind: "影片", tagNames: ["媒体"])
        let small = FileEntry(url: base.appendingPathComponent("notes.txt"), isDirectory: false, fileSize: 512, modificationDate: yesterday, localizedKind: "文本文稿", tagNames: [])
        let oldNoExt = FileEntry(url: base.appendingPathComponent("Makefile"), isDirectory: false, fileSize: 0, modificationDate: lastYear, localizedKind: "文稿", tagNames: ["构建"])

        let all = [small, oldNoExt, huge, dir]

        let byKindTop = FileService.groupEntries(all, by: .kind, sortKey: .name, ascending: true, folderPlacement: .top, referenceDate: refDate)
        #expect(byKindTop.first?.title == "文件夹")
        #expect(byKindTop.map(\.title).contains("影片"))

        let byKindBottom = FileService.groupEntries(all, by: .kind, sortKey: .name, ascending: true, folderPlacement: .bottom, referenceDate: refDate)
        #expect(byKindBottom.last?.title == "文件夹")

        let byExt = FileService.groupEntries(all, by: .fileExtension, sortKey: .name, ascending: true, folderPlacement: .top, referenceDate: refDate)
        #expect(byExt.map(\.title) == ["文件夹", ".MOV", ".TXT", "无扩展名"])

        let byDate = FileService.groupEntries(all, by: .date, sortKey: .date, ascending: false, folderPlacement: .top, referenceDate: refDate)
        #expect(byDate.map(\.title) == ["今天", "昨天", "去年"])
        #expect(byDate.first?.entries.map(\.name) == ["Docs", "video.mov"])

        let bySize = FileService.groupEntries(all, by: .size, sortKey: .size, ascending: false, folderPlacement: .top, referenceDate: refDate)
        #expect(bySize.map(\.title) == ["文件夹", "超大 (> 1 GB)", "小文件 (< 1 MB)", "空文件 (0 字节)"])

        let byTag = FileService.groupEntries(all, by: .tag, sortKey: .name, ascending: true, folderPlacement: .top, referenceDate: refDate)
        #expect(byTag.last?.title == "无标签")
        #expect(byTag.count == 3)
    }

    @Test("UserSettings legacy foldersOnTop migration and per-folder sort preferences")
    func userSettingsSortMigrationAndPerFolderMemory() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyJSON = """
        {
            "foldersOnTop": false,
            "showHiddenFiles": true
        }
        """
        let decoded = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.folderPlacement == .mixed)
        #expect(decoded.foldersOnTop == false)
        #expect(decoded.defaultSortKey == .name)
        #expect(decoded.rememberFolderSort == true)

        var settings = UserSettings()
        settings.defaultSortKey = .name
        settings.defaultSortAscending = true
        settings.defaultGroupBy = .none
        settings.folderPlacement = .bottom

        let downloads = dir.appendingPathComponent("Downloads", isDirectory: true)
        let customPref = FolderSortPreference(sortKey: .dateAdded, sortAscending: false, groupBy: .dateAdded)
        settings.setFolderSortPreference(customPref, for: downloads)
        #expect(settings.hasCustomSortPreference(for: downloads))
        #expect(settings.resolvedSortPreference(for: downloads) == customPref)

        let settingsURL = dir.appendingPathComponent("settings.json")
        #expect(SettingsStore.save(settings, to: settingsURL))
        let reloaded = SettingsStore.load(from: settingsURL)
        #expect(reloaded.folderPlacement == .bottom)
        #expect(reloaded.resolvedSortPreference(for: downloads) == customPref)

        var mutable = reloaded
        mutable.rememberFolderSort = false
        #expect(mutable.resolvedSortPreference(for: downloads) == mutable.defaultSortPreference)
        mutable.clearFolderSortPreference(for: downloads)
        #expect(!mutable.hasCustomSortPreference(for: downloads))
    }

    @MainActor
    @Test("FileListView, FileIconsView grouping and FileColumnsView sort propagation")
    func viewsGroupingAndColumnsSortPropagation() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("SubFolder")
        let fileSmall = sub.appendingPathComponent("a.txt")
        let fileBig = sub.appendingPathComponent("b.txt")
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: fileSmall)
        try Data(repeating: 65, count: 400).write(to: fileBig)
        let rootFile = dir.appendingPathComponent("readme.md")
        try Data("hello".utf8).write(to: rootFile)

        let entries = FileService.loadEntries(at: dir)

        // 1. FileListView 分组与选择跳过分组头
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        listView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        #expect(listView.visibleGroupTitles.contains("文件夹"))
        listView.selectAllEntries()
        #expect(listView.selectedEntries.count == entries.count)
        listView.deselectAllEntries()
        listView.selectURLs([rootFile])
        #expect(listView.selectedEntries.map(\.name) == ["readme.md"])
        listView.invertSelection()
        #expect(listView.selectedEntries.map(\.name) == ["SubFolder"])

        // 2. FileIconsView 分组
        let iconsView = FileIconsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        iconsView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .fileExtension, folderPlacement: .top)
        #expect(iconsView.visibleGroupTitles == ["文件夹", ".MD"])
        iconsView.selectAllEntries()
        #expect(iconsView.selectedEntries.count == entries.count)

        // 3. FileColumnsView 子栏继承排序并支持 live 重排
        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 620, height: 320))
        colView.setEntries(entries, sortKey: .size, ascending: false, folderPlacement: .top)
        colView.selectURLs([sub])
        colView.reloadColumn(at: 1, directory: sub, selecting: fileBig)
        #expect(colView.selectedEntries.first?.name == "b.txt")
    }

    @MainActor
    @Test("Group header title label allocates full cellSize width without clipping Adobe PDF (.pdf)")
    func groupHeaderTitleDoesNotClip() {
        _ = NSApplication.shared
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        let listView = FileListView(frame: NSRect(x: 0, y: 0, width: 680, height: 320))
        win.contentView?.addSubview(listView)

        let pdfEntry = FileEntry(
            url: URL(fileURLWithPath: "/tmp/sample.pdf"),
            isDirectory: false,
            fileSize: 1024,
            localizedKind: "Adobe PDF (.pdf)"
        )
        listView.setEntries([pdfEntry], sortKey: .name, ascending: true, groupBy: .kind, folderPlacement: .top)
        win.layoutIfNeeded()
        listView.layoutSubtreeIfNeeded()

        func findTable(in view: NSView) -> NSTableView? {
            if let tv = view as? NSTableView { return tv }
            for sub in view.subviews {
                if let found = findTable(in: sub) { return found }
            }
            return nil
        }

        func findTextFields(in view: NSView) -> [NSTextField] {
            var res: [NSTextField] = []
            if let tf = view as? NSTextField { res.append(tf) }
            for sub in view.subviews {
                res.append(contentsOf: findTextFields(in: sub))
            }
            return res
        }

        guard let table = findTable(in: listView) else {
            Issue.record("Expected NSTableView inside FileListView")
            return
        }
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        guard let headerCell = table.view(atColumn: 0, row: 0, makeIfNecessary: true) else {
            Issue.record("Expected group header cell at row 0")
            return
        }
        headerCell.layoutSubtreeIfNeeded()
        let fields = findTextFields(in: headerCell)
        guard let titleField = fields.first(where: { $0.stringValue == "Adobe PDF (.pdf)" }) else {
            Issue.record("Expected group title label with 'Adobe PDF (.pdf)'")
            return
        }
        let neededW = titleField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 24)).width ?? 0
        #expect(titleField.frame.width >= ceil(neededW))
        win.close()
    }

    @MainActor
    @Test("AppState.applyGlobalSortDefaults syncs global sort and group settings to open panes")
    func appStateGlobalSortDefaultsSyncToOpenPanes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let folderA = dir.appendingPathComponent("A", isDirectory: true)
        let folderB = dir.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)

        let settingsURL = dir.appendingPathComponent("settings.json")
        let appState = AppState(settingsURL: settingsURL, monitorVolumes: false)
        let tab = appState.addTab(url: folderA, layout: .vertical)
        let paneAID = tab.panes[0].id
        let paneBID = tab.panes[1].id
        appState.updatePane(id: paneBID) { $0.currentURL = folderB }
        appState.updateSettings {
            $0.rememberFolderSort = true
            $0.setFolderSortPreference(FolderSortPreference(sortKey: .name, sortAscending: true, groupBy: .none), for: folderA)
            $0.defaultSortKey = .date
            $0.defaultSortAscending = false
            $0.defaultGroupBy = .kind
        }

        appState.applyGlobalSortDefaults(applyToActivePane: true)

        let updatedA = appState.activeTab?.panes.first(where: { $0.id == paneAID })
        let updatedB = appState.activeTab?.panes.first(where: { $0.id == paneBID })
        #expect(updatedA?.sortKey == .date)
        #expect(updatedA?.sortAscending == false)
        #expect(updatedA?.groupBy == .kind)
        #expect(!appState.settings.hasCustomSortPreference(for: folderA))
        #expect(updatedB?.sortKey == .date)
        #expect(updatedB?.groupBy == .kind)
    }

    @MainActor
    @Test("FileColumnsView syncs sort/group to child columns and expands width for long filenames")
    func columnsViewGlobalSyncGroupingAndFullFilenameWidth() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        let sub = dir.appendingPathComponent("FolderA", isDirectory: true)
        let longRootName = "root_extremely_long_document_name_to_verify_columns_expand_width_完整显示测试.txt"
        let longChildName = "zebra_very_long_filename_for_columns_expansion_check_中文完整文件名展开测试.pdf"
        let midChildName = "alpha.txt"
        let smallChildName = "small.txt"
        defer { try? FileManager.default.removeItem(at: dir) }

        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("root".utf8).write(to: dir.appendingPathComponent(longRootName))
        try Data(repeating: 65, count: 500).write(to: sub.appendingPathComponent(longChildName))
        try Data(repeating: 66, count: 200).write(to: sub.appendingPathComponent(midChildName))
        try Data("1".utf8).write(to: sub.appendingPathComponent(smallChildName))

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 900, height: 320))
        let rootEntries = FileService.loadEntries(at: dir, sortKey: .name, ascending: true, folderPlacement: .top)
        colView.setEntries(rootEntries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        let expectedMinRootTextW = ceil((longRootName as NSString).size(withAttributes: [.font: DesignTokens.fontMedium(12.5)]).width)
        #expect((colView.columnWidths.first ?? 0) > 230)
        #expect((colView.columnWidths.first ?? 0) >= expectedMinRootTextW + 40)

        colView.selectURLs([sub])
        colView.layoutSubtreeIfNeeded()
        #expect(colView.columnWidths.count == 2)
        #expect((colView.columnWidths[safe: 1] ?? 0) > 230)

        // 切换为全局：大小降序 + 按类型分组 + 文件夹置底
        let resortedRoot = FileService.sortEntries(rootEntries, by: .size, ascending: false, folderPlacement: .bottom)
        colView.setEntries(resortedRoot, sortKey: .size, ascending: false, groupBy: .kind, folderPlacement: .bottom)
        colView.layoutSubtreeIfNeeded()

        #expect(colView.columnGroupTitles.first?.last == "文件夹")
        #expect(!(colView.columnGroupTitles[safe: 1] ?? []).isEmpty)
        #expect(colView.columnEntryNames[safe: 1] == [longChildName, midChildName, smallChildName])
    }

    @MainActor
    @Test("FileColumnsView omits inline preview card, expands >960pt for ultra-long filenames, and scrolls horizontally")
    func columnsViewOmitsInlinePreviewAndScrollsHorizontally() throws {
        _ = NSApplication.shared
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ultraLongName = "This Champions Guide will focus on the Workshop experience and will offer exercises simple facilitation techniques and a high-level outline of a workshop that you can follow to guide your team..pdf"
        let fileURL = dir.appendingPathComponent(ultraLongName)
        try Data("pdf".utf8).write(to: fileURL)

        let colView = FileColumnsView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        let entries = FileService.loadEntries(at: dir)
        colView.setEntries(entries, sortKey: .name, ascending: true, groupBy: .none, folderPlacement: .top)
        colView.layoutSubtreeIfNeeded()

        let textW = ceil((ultraLongName as NSString).size(withAttributes: [.font: DesignTokens.fontMedium(12.5)]).width)
        #expect((colView.columnWidths.first ?? 0) > 960)
        #expect((colView.columnWidths.first ?? 0) >= textW + 40)
        #expect(colView.horizontalContentWidth > colView.frame.width)

        // 选中普通文件后不再插入内置预览卡片
        colView.selectURLs([fileURL])
        colView.layoutSubtreeIfNeeded()
        #expect(colView.displayedColumnContainerSubviewCount == 1)
        #expect(colView.selectedEntries.first?.name == ultraLongName)

        // 验证可自由横向左右滚动及边界夹紧
        colView.scrollHorizontally(to: 240)
        #expect(abs(colView.horizontalScrollOffset - 240) <= 1.0)
        colView.scrollHorizontally(to: 0)
        #expect(abs(colView.horizontalScrollOffset) <= 1.0)
        colView.scrollHorizontally(to: 99999)
        #expect(colView.horizontalScrollOffset > 240)
        #expect(colView.horizontalScrollOffset <= colView.horizontalContentWidth - colView.frame.width + 20)
    }

    @MainActor
    @Test("GhostDiffWindowController uses unified cardless chrome and toggles conflict-only filter button")
    func ghostDiffWindowChromeAndConflictToggle() throws {
        _ = NSApplication.shared

        func containsLegacyControl(in root: NSView?) -> Bool {
            guard let root else { return false }
            if root is NSSegmentedControl || root is NSSearchField || root is NSPopUpButton {
                return true
            }
            if let btn = root as? NSButton,
               !(btn is GotooPillButton),
               btn.bezelStyle == .rounded || btn.bezelStyle == .recessed {
                return true
            }
            return root.subviews.contains(where: { containsLegacyControl(in: $0) })
        }

        let dir = URL(fileURLWithPath: "/tmp/ghost-diff-ui-test", isDirectory: true)
        let targetDir = dir.appendingPathComponent("Archives", isDirectory: true)
        let cleanOps = [
            AIFileOperation(kind: .createDirectory, destinationURL: targetDir, rationale: "物化语义簇目标目录", confidence: 0.96),
            AIFileOperation(kind: .move, sourceURL: dir.appendingPathComponent("ArchiveTool.dmg"), destinationURL: targetDir.appendingPathComponent("ArchiveTool.dmg"), rationale: "移入 Archives", confidence: 0.92),
        ]
        let cleanPlan = AIActionPlan(
            origin: .spatialMaterialize,
            title: "物化语义簇：压缩包与安装包",
            summary: "拟在 Downloads 创建「Archives」并归入 1 项",
            providerName: "Gotoo 空间语义引擎",
            operations: cleanOps
        )
        let cleanCtrl = GhostDiffWindowController(plan: cleanPlan)
        #expect(cleanCtrl.window?.titlebarAppearsTransparent == true)
        #expect(cleanCtrl.window?.styleMask.contains(.fullSizeContentView) == true)
        #expect(!containsLegacyControl(in: cleanCtrl.window?.contentView))
        #expect(cleanCtrl.isSafeOnlyButtonHidden == true)

        let conflictOps = [
            AIFileOperation(
                kind: .move,
                sourceURL: dir.appendingPathComponent("ArchiveTool.dmg"),
                destinationURL: targetDir.appendingPathComponent("ArchiveTool.dmg"),
                rationale: "移入 Archives",
                confidence: 0.92,
                hasConflict: true,
                isApproved: false
            ),
        ]
        let conflictPlan = AIActionPlan(
            origin: .spatialMaterialize,
            title: "物化语义簇：冲突测试",
            summary: "存在 1 项冲突",
            providerName: "Gotoo 空间语义引擎",
            operations: conflictOps
        )
        let conflictCtrl = GhostDiffWindowController(plan: conflictPlan)
        #expect(!containsLegacyControl(in: conflictCtrl.window?.contentView))
        #expect(conflictCtrl.isSafeOnlyButtonHidden == false)
    }

    @Test("SemanticCluster generates concise short recognition tags and distinguishes standard color tags")
    func semanticClusterShortTagsAndColorDetection() {
        let installers = SemanticCluster(
            id: "archives",
            title: "安装包",
            subtitle: "2 项",
            symbolName: "shippingbox",
            suggestedFolderName: "Archives",
            urls: [
                URL(fileURLWithPath: "/tmp/ArchiveTool.dmg"),
                URL(fileURLWithPath: "/tmp/Helper.pkg"),
            ],
            totalBytes: 100
        )
        #expect(installers.suggestedShortTag == "软件")

        let zips = SemanticCluster(
            id: "archives",
            title: "压缩包",
            subtitle: "2 项",
            symbolName: "doc.zipper",
            suggestedFolderName: "Archives",
            urls: [
                URL(fileURLWithPath: "/tmp/backup.zip"),
                URL(fileURLWithPath: "/tmp/data.tar.gz"),
            ],
            totalBytes: 100
        )
        #expect(zips.suggestedShortTag == "压缩")

        let design = SemanticCluster(
            id: "design",
            title: "图像与设计",
            subtitle: "1 项",
            symbolName: "photo",
            suggestedFolderName: "Design",
            urls: [URL(fileURLWithPath: "/tmp/banner.png")],
            totalBytes: 50
        )
        #expect(design.suggestedShortTag == "图片")

        let audioOnly = SemanticCluster(
            id: "media",
            title: "媒体资源",
            subtitle: "1 项",
            symbolName: "music.note",
            suggestedFolderName: "Media",
            urls: [URL(fileURLWithPath: "/tmp/track.mp3")],
            totalBytes: 50
        )
        #expect(audioOnly.suggestedShortTag == "音频")

        #expect(FileService.isStandardColorOnlyTag("红色") == true)
        #expect(FileService.isStandardColorOnlyTag("Blue") == true)
        #expect(FileService.isStandardColorOnlyTag("软件") == false)
        #expect(FileService.isStandardColorOnlyTag("图片") == false)
    }

    @MainActor
    @Test("Materialize cluster plan attaches short tag, survives PrivacyGuard, executes and rolls back cleanly")
    func materializeClusterAutoTagsAndRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dmgURL = dir.appendingPathComponent("ArchiveTool.dmg")
        let pkgURL = dir.appendingPathComponent("Tool.pkg")
        try Data("dmg".utf8).write(to: dmgURL)
        try Data("pkg".utf8).write(to: pkgURL)

        let cluster = SemanticCluster(
            id: "archives",
            title: "压缩包与安装包",
            subtitle: "2 个安装包",
            symbolName: "shippingbox",
            suggestedFolderName: "Archives",
            urls: [dmgURL, pkgURL],
            totalBytes: 6
        )

        let plan = MainWindowController.buildMaterializePlan(for: cluster, in: dir)
        #expect(plan.summary.contains("标签：软件"))
        #expect(plan.operations.contains(where: { $0.kind == .createDirectory && $0.destinationURL?.lastPathComponent == "Archives" }))
        #expect(plan.operations.contains(where: {
            $0.kind == .updateFinderTags && $0.sourceURL?.lastPathComponent == "Archives" && $0.commentOrTags == ["软件"]
        }))

        let validated = PrivacyGuard.validatePlan(plan)
        #expect(validated.operations.count == plan.operations.count)
        #expect(validated.operations.contains(where: { $0.kind == .updateFinderTags && $0.commentOrTags == ["软件"] }))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("materialize.sqlite"))
        let journal = TransactionJournal(database: db)
        let report = AIPlanExecutor.execute(plan: validated, journal: journal)
        #expect(report.errors.isEmpty)
        #expect(report.succeededCount == 4)

        let targetDir = dir.appendingPathComponent("Archives", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: targetDir.path))
        let tags = (try? targetDir.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
        #expect(tags.contains("软件"))
        #expect(FileManager.default.fileExists(atPath: targetDir.appendingPathComponent("ArchiveTool.dmg").path))

        guard let txID = report.transactionID else {
            Issue.record("Missing transaction ID")
            return
        }
        if case .failure(let err) = journal.rollback(transactionID: txID) {
            Issue.record("Rollback failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: dmgURL.path))
        #expect(FileManager.default.fileExists(atPath: pkgURL.path))
        #expect(!FileManager.default.fileExists(atPath: targetDir.path))
    }

    @MainActor
    @Test("GotooTooltipController strips shortcuts to show button names, flips near screen edges, and attaches to buttons")
    func gotooTooltipControllerNameNormalizationPlacementAndLifecycle() {
        _ = NSApplication.shared

        // 1. 剥离尾部快捷键注释，保留非快捷键括号描述
        #expect(GotooTooltipController.displayButtonName(from: "后退 (⌘[)") == "后退")
        #expect(GotooTooltipController.displayButtonName(from: "列表视图 (⌘1)") == "列表视图")
        #expect(GotooTooltipController.displayButtonName(from: "快速查看 (Space)") == "快速查看")
        #expect(GotooTooltipController.displayButtonName(from: "切换显示隐藏文件 (⇧⌘.)") == "切换显示隐藏文件")
        #expect(GotooTooltipController.displayButtonName(from: "下载并预览 (≤ 8 MB)") == "下载并预览 (≤ 8 MB)")
        #expect(GotooTooltipController.displayButtonName(from: "排序方式：名称 ↑") == "排序方式：名称 ↑")
        #expect(GotooTooltipController.displayButtonName(from: "导出备份 (.json)…") == "导出备份 (.json)…")
        #expect(GotooTooltipController.displayButtonName(from: "   ") == "")

        // 2. 屏幕位置布局：默认置底居中，贴近底部时自动翻转到上方，贴近左右边缘时夹紧
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 80, height: 24)
        let normalAnchor = NSRect(x: 700, y: 500, width: 26, height: 26)
        let normalFrame = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: normalAnchor,
            visibleScreenFrame: screen
        )
        #expect(normalFrame.maxY <= normalAnchor.minY)
        #expect(abs(normalFrame.midX - normalAnchor.midX) <= 1)

        let bottomAnchor = NSRect(x: 700, y: 8, width: 26, height: 20)
        let flippedFrame = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: bottomAnchor,
            visibleScreenFrame: screen
        )
        #expect(flippedFrame.minY >= bottomAnchor.maxY)

        let leftAnchor = NSRect(x: 2, y: 500, width: 20, height: 24)
        let clampedLeft = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: leftAnchor,
            visibleScreenFrame: screen
        )
        #expect(clampedLeft.minX >= screen.minX + 8)

        let rightAnchor = NSRect(x: 1425, y: 500, width: 20, height: 24)
        let clampedRight = GotooTooltipController.computedPanelFrame(
            panelSize: size,
            anchorScreenRect: rightAnchor,
            visibleScreenFrame: screen
        )
        #expect(clampedRight.maxX <= screen.maxX - 8)

        // 2b. 带指示喙几何定位与阴影内边距扩展
        let normalPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 80,
            anchorScreenRect: normalAnchor,
            visibleScreenFrame: screen
        )
        #expect(normalPlacement.beakEdge == .top)
        #expect(normalPlacement.panelFrame.width == 104.0)
        #expect(normalPlacement.panelFrame.height == normalPlacement.visualFrame.height + 22)
        #expect(abs((normalPlacement.panelFrame.minX + normalPlacement.beakCenterXInPanel) - normalAnchor.midX) <= 1)

        let bottomPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 80,
            anchorScreenRect: bottomAnchor,
            visibleScreenFrame: screen
        )
        #expect(bottomPlacement.beakEdge == .bottom)

        let leftPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 100,
            anchorScreenRect: leftAnchor,
            visibleScreenFrame: screen
        )
        #expect(leftPlacement.visualFrame.minX >= screen.minX + 8)
        #expect(leftPlacement.beakCenterXInPanel >= 12 + 8 + 5 + 1)

        let rightPlacement = GotooTooltipController.computedPlacement(
            pillWidth: 100,
            anchorScreenRect: rightAnchor,
            visibleScreenFrame: screen
        )
        #expect(rightPlacement.visualFrame.maxX <= screen.maxX - 8)
        #expect(rightPlacement.beakCenterXInPanel <= 12 + 100 - 8 - 5 - 1)

        // 3. 控件联动展示与隐藏（无原生重复 toolTip）
        let win = NSWindow(
            contentRect: NSRect(x: 100, y: 200, width: 480, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        defer {
            GotooTooltipController.shared.hide(immediately: true)
            win.close()
        }

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 120))
        win.contentView = content

        let iconBtn = IconToolButton(symbol: "chevron.left", tooltip: "后退 (⌘[)")
        iconBtn.frame = NSRect(x: 10, y: 20, width: 26, height: 26)
        let pillBtn = GotooPillButton(title: "隐藏: 关", symbol: "eye.slash", style: .ghost, tooltip: "切换显示隐藏文件 (⇧⌘.)")
        pillBtn.frame = NSRect(x: 50, y: 20, width: 90, height: 24)
        let hoverBtn = GotooHoverButton(title: "退出", target: nil, action: nil)
        hoverBtn.toolTip = "推出磁盘"
        hoverBtn.frame = NSRect(x: 160, y: 20, width: 40, height: 24)
        let seg = GotooSegmentedPill(frame: NSRect(x: 220, y: 20, width: 140, height: 26))
        seg.configure(items: ViewMode.allCases.map { GotooSegmentedPill.Item(symbol: $0.symbol, tooltip: $0.toolTip) })

        for v: NSView in [iconBtn, pillBtn, hoverBtn, seg] {
            content.addSubview(v)
        }
        seg.layoutSubtreeIfNeeded()

        #expect(iconBtn.toolTip == "后退 (⌘[)")
        #expect(pillBtn.toolTip == "切换显示隐藏文件 (⇧⌘.)")
        #expect(hoverBtn.toolTip == "推出磁盘")

        let ctrl = GotooTooltipController.shared
        ctrl.showImmediately(text: iconBtn.toolTip ?? "", for: iconBtn, anchorRect: iconBtn.bounds)
        #expect(ctrl.isVisible == true)
        #expect(ctrl.currentDisplayedText == "后退")
        #expect(ctrl.currentBeakEdge != nil)

        iconBtn.toolTip = "前进 (⌘])"
        #expect(ctrl.currentDisplayedText == "前进")

        ctrl.showImmediately(text: pillBtn.toolTip ?? "", for: pillBtn, anchorRect: pillBtn.bounds)
        #expect(ctrl.currentDisplayedText == "切换显示隐藏文件")

        ctrl.showImmediately(text: ViewMode.list.toolTip, for: seg, anchorRect: NSRect(x: 2, y: 2, width: 28, height: 22))
        #expect(ctrl.currentDisplayedText == "列表视图")

        ctrl.hide(for: seg)
        #expect(ctrl.isVisible == false)
        #expect(ctrl.currentDisplayedText == nil)
        #expect(ctrl.currentBeakEdge == nil)
    }

    @MainActor
    @Test("Dark mode toggle syncs NSApp.appearance, updates ToolbarView moon/sun button, and registers ⇧⌘D")
    func darkModeToggleAppearanceSyncAndToolbarButton() throws {
        _ = NSApplication.shared
        let prevPreset = AppState.shared.settings.themePreset
        let prevAppearance = AppState.shared.settings.appearanceMode
        let prevAppNSAppearance = NSApp?.appearance
        defer {
            AppState.shared.applyTheme(preset: prevPreset, appearance: prevAppearance)
            NSApp?.appearance = prevAppNSAppearance
        }

        // 1. 临时 AppState + AppState.shared 切换浅色 / 深色 / 跟随系统
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let tempState = AppState(
            settingsURL: dir.appendingPathComponent("settings.json"),
            initialSettings: UserSettings(),
            monitorVolumes: false
        )

        tempState.applyTheme(appearance: .light)
        #expect(tempState.resolvedTheme.isDark == false)
        #expect(NSApp?.appearance?.name == .aqua)

        tempState.toggleDarkMode()
        #expect(tempState.settings.appearanceMode == .dark)
        #expect(tempState.resolvedTheme.isDark == true)
        #expect(NSApp?.appearance?.name == .darkAqua)

        tempState.toggleDarkMode()
        #expect(tempState.settings.appearanceMode == .light)
        #expect(tempState.resolvedTheme.isDark == false)
        #expect(NSApp?.appearance?.name == .aqua)

        tempState.applyTheme(appearance: .system)
        #expect(tempState.settings.appearanceMode == .system)
        #expect(NSApp?.appearance == nil)

        // 2. ToolbarView 外观切换按钮图标与位置约束
        AppState.shared.applyTheme(appearance: .light)
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.layoutSubtreeIfNeeded()

        var toggled = false
        toolbar.onToggleDarkMode = { toggled = true }

        let lightAppearanceBtn = toolbar.subviews
            .compactMap { $0 as? IconToolButton }
            .first { $0.symbolName == "moon" }
        #expect(lightAppearanceBtn != nil)
        #expect(lightAppearanceBtn?.toolTip == "切换深色模式")
        lightAppearanceBtn?.onClick?()
        #expect(toggled == true)

        AppState.shared.applyTheme(appearance: .dark)
        toolbar.applyTheme()
        let darkAppearanceBtn = toolbar.subviews
            .compactMap { $0 as? IconToolButton }
            .first { $0.symbolName == "sun.max" }
        #expect(darkAppearanceBtn != nil)
        #expect(darkAppearanceBtn?.toolTip == "切换浅色模式")

        let previewBtn = toolbar.subviews
            .compactMap { $0 as? IconToolButton }
            .first { $0.symbolName == "sidebar.right" }
        let searchContainer = toolbar.subviews
            .compactMap { $0 as? BackgroundView }
            .first { bg in bg.subviews.contains(where: { $0 is NSTextField }) }
        if let previewBtn, let searchContainer {
            #expect(previewBtn.frame.minX > searchContainer.frame.maxX)
        }

        // 3. 默认快捷键 ⇧⌘D 无冲突
        let binding = ShortcutRegistry.defaultBinding(for: .toggleDarkMode)
        #expect(binding == KeyBinding(key: "d", modifiers: [.command, .shift]))
        let conflict = ShortcutRegistry.findConflict(for: binding, excluding: .toggleDarkMode, custom: [:])
        #expect(conflict == nil)
    }

    // MARK: - 14. 终端集成、PTY 会话、VT100 仿真器与右栏切换

    @Test("UserSettings terminal fields decode legacy defaults, round-trip, and clamp font size")
    func userSettingsTerminalLegacyAndRoundTrip() throws {
        let legacyJSON = #"{"themePreset":"北境蓝灰"}"#
        let legacy = try JSONDecoder().decode(UserSettings.self, from: Data(legacyJSON.utf8))
        #expect(legacy.terminalLaunchMode == .embedded)
        #expect(legacy.customTerminalCommand == "")
        #expect(legacy.embeddedTerminalShell == "")
        #expect(legacy.embeddedTerminalFollowFolder == true)
        #expect(legacy.embeddedTerminalFontSize == 12.0)

        var custom = UserSettings()
        custom.terminalLaunchMode = .customCommand
        custom.customTerminalApp = "/Applications/iTerm.app"
        custom.customTerminalCommand = "open -na Ghostty --args --working-directory=$folder"
        custom.embeddedTerminalShell = "/bin/zsh"
        custom.embeddedTerminalFollowFolder = false
        custom.embeddedTerminalFontSize = 99.0

        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(UserSettings.self, from: encoded)
        #expect(decoded.terminalLaunchMode == .customCommand)
        #expect(decoded.customTerminalApp == "/Applications/iTerm.app")
        #expect(decoded.customTerminalCommand == "open -na Ghostty --args --working-directory=$folder")
        #expect(decoded.embeddedTerminalShell == "/bin/zsh")
        #expect(decoded.embeddedTerminalFollowFolder == false)
        #expect(decoded.embeddedTerminalFontSize == 20.0)

        let tinyJSON = #"{"embeddedTerminalFontSize":4.0}"#
        let tiny = try JSONDecoder().decode(UserSettings.self, from: Data(tinyJSON.utf8))
        #expect(tiny.embeddedTerminalFontSize == 10.0)
    }

    @Test("TerminalService discovers custom terminal apps, escapes folder commands, and plans external launches")
    func terminalServiceDiscoveryAndLaunchPlans() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let customApp = dir.appendingPathComponent("MyTerm.app", isDirectory: true)
        try FileManager.default.createDirectory(at: customApp, withIntermediateDirectories: true)

        let apps = TerminalService.installedTerminalApps(including: customApp.path)
        #expect(apps.contains(where: { $0.path == TerminalService.systemDefaultTerminalPath }))
        #expect(apps.contains(where: { $0.path == customApp.path && $0.name.contains("MyTerm") }))

        let shell = TerminalService.resolvedShellPath(configured: "/nonexistent/shell-bin")
        #expect(FileManager.default.isExecutableFile(atPath: shell))
        #expect(TerminalService.resolvedShellPath(configured: "/bin/zsh") == "/bin/zsh")

        let spacedFolder = dir.appendingPathComponent("My Folder 测试", isDirectory: true)
        try FileManager.default.createDirectory(at: spacedFolder, withIntermediateDirectories: true)
        let expanded = TerminalService.buildCustomCommand(template: "echo $folder && echo $name", folder: spacedFolder)
        #expect(expanded.contains("'\(spacedFolder.path)'"))
        #expect(expanded.contains("My Folder 测试"))

        var settings = UserSettings()
        settings.terminalLaunchMode = .customCommand
        settings.customTerminalCommand = ""
        if case .success = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            Issue.record("Expected failure when customTerminalCommand is empty")
        }

        settings.customTerminalCommand = "open -a iTerm $folder"
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(plan == .runShellCommand(command: "open -a iTerm '\(spacedFolder.path)'", workingDirectory: spacedFolder.standardizedFileURL))
        } else {
            Issue.record("Expected valid runShellCommand plan")
        }

        settings.terminalLaunchMode = .externalApp
        settings.customTerminalApp = TerminalService.systemDefaultTerminalPath
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(plan == .openApp(appURL: URL(fileURLWithPath: TerminalService.systemDefaultTerminalPath), folder: spacedFolder.standardizedFileURL))
        } else {
            Issue.record("Expected openApp plan for Terminal.app")
        }

        let fakeAlacritty = dir.appendingPathComponent("Alacritty.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeAlacritty, withIntermediateDirectories: true)
        settings.customTerminalApp = fakeAlacritty.path
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(plan == .runProcess(
                executable: "/usr/bin/open",
                arguments: ["-na", fakeAlacritty.path, "--args", "--working-directory", spacedFolder.standardizedFileURL.path],
                workingDirectory: spacedFolder.standardizedFileURL,
                displayName: "Alacritty"
            ))
        } else {
            Issue.record("Expected runProcess plan for Alacritty")
        }

        let fakeKitty = dir.appendingPathComponent("kitty.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeKitty, withIntermediateDirectories: true)
        settings.customTerminalApp = fakeKitty.path
        if case .success(let plan) = TerminalService.buildExternalLaunchPlan(for: spacedFolder, settings: settings) {
            #expect(plan == .runProcess(
                executable: "/usr/bin/open",
                arguments: ["-na", fakeKitty.path, "--args", "--directory", spacedFolder.standardizedFileURL.path],
                workingDirectory: spacedFolder.standardizedFileURL,
                displayName: "kitty"
            ))
        } else {
            Issue.record("Expected runProcess plan for Kitty")
        }
    }

    @MainActor
    @Test("TerminalScreenBuffer parses VT100 sequences, SGR colors, split UTF-8 CJK/Emoji, alt screen, and OSC")
    func terminalScreenBufferParsingAndWideChars() {
        let buf = TerminalScreenBuffer(cols: 20, rows: 6)
        var dsrResponses: [String] = []
        var titles: [String] = []
        var dirs: [URL] = []
        buf.onResponse = { dsrResponses.append($0) }
        buf.onTitleChanged = { titles.append($0) }
        buf.onDirectoryChanged = { dirs.append($0) }

        // 1. 基础文本、光标定位与 DSR 6n 响应
        buf.feed("Hello\r\nWorld")
        #expect(buf.cursorRow == 1)
        #expect(buf.cursorCol == 5)
        buf.feed("\u{1b}[6n")
        #expect(dsrResponses == ["\u{1b}[2;6R"])

        // 2. SGR 颜色（16色 / 256色 / TrueColor / 重置）
        buf.feed("\u{1b}[3;1H\u{1b}[1;31;48;5;208;38;2;12;34;56mX\u{1b}[0mY")
        let cellX = buf.grid[2][0]
        let cellY = buf.grid[2][1]
        #expect(cellX.character == "X")
        #expect(cellX.bold == true)
        #expect(cellX.fg == .rgb(12, 34, 56))
        #expect(cellX.bg == .palette256(208))
        #expect(cellY.character == "Y")
        #expect(cellY.bold == false)
        #expect(cellY.fg == .defaultForeground)
        #expect(cellY.bg == .defaultBackground)

        // 3. 分片 UTF-8 中文与 Emoji 宽字符（按单字节逐片喂入）
        buf.feed("\u{1b}[4;1H")
        let wideBytes = Array("你好🚀".utf8)
        for b in wideBytes {
            buf.feed(Data([b]))
        }
        #expect(buf.grid[3][0].character == "你")
        #expect(buf.grid[3][1].isWideContinuation == true)
        #expect(buf.grid[3][2].character == "好")
        #expect(buf.grid[3][3].isWideContinuation == true)
        #expect(buf.grid[3][4].character == "🚀")
        #expect(buf.grid[3][5].isWideContinuation == true)
        #expect(!buf.allText().contains("\u{FFFD}"))

        // 4. 备用屏幕 (?1049h / ?1049l) 恢复主屏内容与光标
        buf.feed("\u{1b}[?1049h")
        #expect(buf.usingAlternateScreen == true)
        buf.feed("ALT")
        #expect(buf.grid[0][0].character == "A")
        buf.feed("\u{1b}[?1049l")
        #expect(buf.usingAlternateScreen == false)
        #expect(buf.grid[0][0].character == "H")
        #expect(buf.grid[3][0].character == "你")

        // 5. OSC 2 标题与 OSC 7 目录
        buf.feed("\u{1b}]2;Gotoo Shell\u{07}")
        buf.feed("\u{1b}]7;file://localhost/tmp/hello%20world\u{1b}\\")
        #expect(titles.last == "Gotoo Shell")
        #expect(dirs.last?.path == "/tmp/hello world")

        // 6. EL 行清除
        buf.feed("\u{1b}[1;3H\u{1b}[K")
        #expect(buf.grid[0][0].character == "H")
        #expect(buf.grid[0][1].character == "e")
        #expect(buf.grid[0][2].character == " ")
    }

    @Test("TerminalPTYSession spawns zsh in working directory, captures output, and terminates cleanly")
    func terminalPTYSessionSpawnsAndReadsPWD() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        final class PTYCapture: @unchecked Sendable {
            private let lock = NSLock()
            var outputData = Data()
            var exitedCode: Int32?

            func append(_ chunk: Data) {
                lock.withLock { outputData.append(chunk) }
            }
            func setExit(_ code: Int32) {
                lock.withLock { exitedCode = code }
            }
            func snapshot() -> (text: String, exited: Bool) {
                lock.withLock {
                    (String(data: outputData, encoding: .utf8) ?? "", exitedCode != nil)
                }
            }
        }

        let session = TerminalPTYSession()
        let capture = PTYCapture()

        session.onOutput = { chunk in
            capture.append(chunk)
        }
        session.onExit = { code in
            capture.setExit(code)
        }

        try session.start(shell: "/bin/zsh", workingDirectory: dir, cols: 80, rows: 24)
        #expect(session.isRunning == true)

        session.write("pwd; exit 0\r")

        let deadline = Date().addingTimeInterval(4.0)
        while Date() < deadline {
            let snap = capture.snapshot()
            if snap.text.contains(dir.lastPathComponent) && snap.exited {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let finalOutput = capture.snapshot().text
        #expect(finalOutput.contains(dir.lastPathComponent))
        session.terminate()
        #expect(session.isRunning == false)
    }

    @MainActor
    @Test("ToolbarView terminal button, RightPanelContainerView switching, and ShortcutRegistry terminal bindings")
    func toolbarTerminalButtonAndRightPanelContainerSwitching() {
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.layoutSubtreeIfNeeded()

        let buttons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        let termBtn = buttons.first { $0.symbolName == "terminal" }
        let previewBtn = buttons.first { $0.symbolName == "sidebar.right" }
        let searchContainer = toolbar.subviews
            .compactMap { $0 as? BackgroundView }
            .first { bg in bg.subviews.contains(where: { $0 is NSTextField }) }
        #expect(termBtn != nil)
        #expect(previewBtn != nil)
        if let previewBtn, let searchContainer {
            #expect(previewBtn.frame.minX > searchContainer.frame.maxX)
        }

        var openedTerminal = false
        toolbar.onOpenTerminal = { openedTerminal = true }
        termBtn?.onClick?()
        #expect(openedTerminal == true)

        let preview = PreviewPanelView(frame: .zero)
        preview.disableLiveQuickLookView = true
        let terminalPanel = EmbeddedTerminalPanelView(frame: .zero)
        let container = RightPanelContainerView(
            previewPanel: preview,
            terminalPanel: terminalPanel,
            frame: NSRect(x: 0, y: 0, width: 320, height: 600)
        )
        container.layoutSubtreeIfNeeded()
        #expect(container.mode == .preview)
        #expect(preview.isHidden == false)
        #expect(terminalPanel.isHidden == true)

        container.setMode(.terminal, notify: false)
        #expect(container.mode == .terminal)
        #expect(preview.isHidden == true)
        #expect(terminalPanel.isHidden == false)

        container.setMode(.preview, notify: false)
        #expect(container.mode == .preview)
        #expect(preview.isHidden == false)
        #expect(terminalPanel.isHidden == true)

        let openTermBinding = ShortcutRegistry.defaultBinding(for: .openTerminal)
        let toggleTermBinding = ShortcutRegistry.defaultBinding(for: .toggleRightTerminal)
        #expect(ShortcutRegistry.findConflict(for: openTermBinding, excluding: .openTerminal, custom: [:]) == nil)
        #expect(ShortcutRegistry.findConflict(for: toggleTermBinding, excluding: .toggleRightTerminal, custom: [:]) == nil)
    }

    @MainActor
    @Test("Three-pane layouts (1T2B / 2T1B) support model persistence, custom vector icons, split trees, toolbar, and command palette")
    func threePaneLayoutsEndToEnd() throws {
        let dir1 = try makeTempDir()
        let dir2 = try makeTempDir()
        let dir3 = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
            try? FileManager.default.removeItem(at: dir3)
        }

        // 1. 模型计数、显示名称与 Codable 编解码
        #expect(PaneLayout.topOneBottomTwo.paneCount == 3)
        #expect(PaneLayout.topTwoBottomOne.paneCount == 3)
        #expect(PaneLayout.topOneBottomTwo.displayName == "三分屏")
        #expect(PaneLayout.topTwoBottomOne.displayName == "三分屏")
        let encoded = try JSONEncoder().encode([PaneLayout.topOneBottomTwo, .topTwoBottomOne])
        let decoded = try JSONDecoder().decode([PaneLayout].self, from: encoded)
        #expect(decoded == [.topOneBottomTwo, .topTwoBottomOne])

        // 2. 自定义矢量模板图标及上下半区墨迹区分
        func halfInkCounts(for symbol: String, pointSize: CGFloat) throws -> (top: Int, bottom: Int) {
            let img = try #require(GotooSymbolMetrics.configuredImage(symbol, pointSize: pointSize, weight: .medium))
            #expect(img.isTemplate == true)
            let w = max(1, Int(ceil(img.size.width * 2)))
            let h = max(1, Int(ceil(img.size.height * 2)))
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: w,
                pixelsHigh: h,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ))
            rep.size = img.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            img.draw(in: NSRect(origin: .zero, size: img.size), from: .zero, operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()

            var topInk = 0
            var bottomInk = 0
            if let data = rep.bitmapData {
                let bpr = rep.bytesPerRow
                let spp = rep.samplesPerPixel
                for y in 0..<h {
                    let row = data.advanced(by: y * bpr)
                    for x in 0..<w where row[x * spp + (spp - 1)] > 16 {
                        if y < h / 2 {
                            topInk += 1
                        } else {
                            bottomInk += 1
                        }
                    }
                }
            }
            return (topInk, bottomInk)
        }

        for pt in [CGFloat(10), CGFloat(13)] {
            let ink1T2B = try halfInkCounts(for: PaneLayout.topOneBottomTwo.symbol, pointSize: pt)
            let ink2T1B = try halfInkCounts(for: PaneLayout.topTwoBottomOne.symbol, pointSize: pt)
            #expect(ink1T2B.bottom > ink1T2B.top)
            #expect(ink2T1B.top > ink2T1B.bottom)
        }

        // 3. AppState 3 窗格生命周期、路径保留、循环聚焦、跨窗格同步与工作区恢复
        let state = AppState.shared
        let savedSettings = state.settings
        defer { state.updateSettings { $0 = savedSettings } }

        let tab = state.addTab(url: dir1, layout: .single, activate: true)
        state.setActiveTabLayout(.topOneBottomTwo)
        guard let t3 = state.activeTab, t3.panes.count >= 3 else {
            Issue.record("expected 3 panes after switching to topOneBottomTwo")
            return
        }
        #expect(t3.layout == .topOneBottomTwo)
        let p0 = t3.panes[0].id
        let p1 = t3.panes[1].id
        let p2 = t3.panes[2].id
        state.updatePane(id: p1) { $0.currentURL = dir2 }
        state.updatePane(id: p2) { $0.currentURL = dir3 }

        // 1 -> 3 -> 4 -> 3 -> 1 切换保留各格路径
        state.setActiveTabLayout(.quartered)
        #expect(state.activeTab?.panes.count == 4)
        state.setActiveTabLayout(.topTwoBottomOne)
        #expect(state.activeTab?.layout == .topTwoBottomOne)
        #expect(state.activeTab?.panes[safe: 0]?.currentURL.path == dir1.path)
        #expect(state.activeTab?.panes[safe: 1]?.currentURL.path == dir2.path)
        #expect(state.activeTab?.panes[safe: 2]?.currentURL.path == dir3.path)
        state.setActiveTabLayout(.single)
        state.setActiveTabLayout(.topOneBottomTwo)
        #expect(state.activeTab?.panes[safe: 2]?.currentURL.path == dir3.path)

        // 循环焦点 0 -> 1 -> 2 -> 0
        state.setActivePane(id: p0)
        #expect(state.activeTab?.activePaneID == p0)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == p1)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == p2)
        state.cycleActivePane()
        #expect(state.activeTab?.activePaneID == p0)

        // 同步目录到下一窗格 (p0 -> p1)
        state.syncActiveFolderToOtherPane()
        #expect(state.activeTab?.panes[safe: 1]?.currentURL.path == dir1.path)
        // 恢复 p1 路径以便验证工作区持久化
        state.updatePane(id: p1) { $0.currentURL = dir2 }

        let wsName = "ThreePaneTestWS-\(UUID().uuidString)"
        state.saveCurrentWorkspace(name: wsName)
        let savedWS = try #require(state.settings.workspaces.first(where: { $0.name == wsName }))
        state.setActiveTabLayout(.single)
        state.activateWorkspace(id: savedWS.id)
        let restored = try #require(state.tabs.last(where: { $0.layout == .topOneBottomTwo }))
        state.selectTab(id: restored.id)
        #expect(restored.layout == .topOneBottomTwo)
        #expect(restored.panes.count == 3)
        #expect(restored.panes[safe: 0]?.currentURL.standardizedFileURL.path == dir1.standardizedFileURL.path)
        #expect(restored.panes[safe: 1]?.currentURL.standardizedFileURL.path == dir2.standardizedFileURL.path)
        #expect(restored.panes[safe: 2]?.currentURL.standardizedFileURL.path == dir3.standardizedFileURL.path)

        // 4. WorkspaceGridView 三分屏视图树与均分尺寸校验
        let grid = WorkspaceGridView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        grid.sync(tab: restored, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()

        let outer1T2B = try #require(grid.subviews.first as? NSSplitView)
        #expect(outer1T2B.isVertical == false)
        #expect(outer1T2B.arrangedSubviews.count == 2)
        let topPane = try #require(outer1T2B.arrangedSubviews[0] as? PaneView)
        let bottomSplit = try #require(outer1T2B.arrangedSubviews[1] as? NSSplitView)
        #expect(topPane.paneID == restored.panes[0].id)
        #expect(bottomSplit.isVertical == true)
        #expect(bottomSplit.arrangedSubviews.count == 2)
        let bLeft = try #require(bottomSplit.arrangedSubviews[0] as? PaneView)
        let bRight = try #require(bottomSplit.arrangedSubviews[1] as? PaneView)
        #expect(bLeft.paneID == restored.panes[1].id)
        #expect(bRight.paneID == restored.panes[2].id)
        #expect(topPane.frame.width > bLeft.frame.width)
        #expect(abs(bLeft.frame.width - bRight.frame.width) <= 4)
        #expect(abs(topPane.frame.height - bottomSplit.frame.height) <= 4)

        // 切换为上二下一并校验视图树
        state.setActiveTabLayout(.topTwoBottomOne)
        let tab2T1B = try #require(state.activeTab)
        grid.sync(tab: tab2T1B, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()

        let outer2T1B = try #require(grid.subviews.first as? NSSplitView)
        #expect(outer2T1B.isVertical == false)
        #expect(outer2T1B.arrangedSubviews.count == 2)
        let topSplit = try #require(outer2T1B.arrangedSubviews[0] as? NSSplitView)
        let bottomPane = try #require(outer2T1B.arrangedSubviews[1] as? PaneView)
        #expect(topSplit.isVertical == true)
        #expect(topSplit.arrangedSubviews.count == 2)
        let tLeft = try #require(topSplit.arrangedSubviews[0] as? PaneView)
        let tRight = try #require(topSplit.arrangedSubviews[1] as? PaneView)
        #expect(tLeft.paneID == tab2T1B.panes[0].id)
        #expect(tRight.paneID == tab2T1B.panes[1].id)
        #expect(bottomPane.paneID == tab2T1B.panes[2].id)
        #expect(bottomPane.frame.width > tLeft.frame.width)
        #expect(abs(tLeft.frame.width - tRight.frame.width) <= 4)
        #expect(abs(topSplit.frame.height - bottomPane.frame.height) <= 4)

        // 最大化与还原第 3 窗格
        grid.toggleMaximize(paneID: tab2T1B.panes[2].id)
        grid.sync(tab: tab2T1B, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()
        #expect(grid.subviews.count == 1)
        #expect((grid.subviews.first as? PaneView)?.paneID == tab2T1B.panes[2].id)

        grid.toggleMaximize(paneID: tab2T1B.panes[2].id)
        grid.sync(tab: tab2T1B, alwaysShowHeaders: false, hasSidebar: true, hasPreview: true)
        grid.layoutSubtreeIfNeeded()
        #expect((grid.subviews.first as? NSSplitView)?.arrangedSubviews.count == 2)

        // 5. ToolbarView 与 CommandPaletteView 集成校验
        let toolbar = ToolbarView(frame: NSRect(x: 0, y: 0, width: 1000, height: 44))
        toolbar.sync(
            pane: tab2T1B.activePane,
            tab: tab2T1B,
            sidebarVisible: true,
            previewVisible: false,
            stashVisible: false,
            stashCount: 0
        )
        toolbar.layoutSubtreeIfNeeded()
        let toolButtons = toolbar.subviews.compactMap { $0 as? IconToolButton }
        let layoutBtn = try #require(toolButtons.first { $0.toolTip?.contains("窗格布局") == true })
        let syncBtn = try #require(toolButtons.first { $0.symbolName == "arrow.left.arrow.right" })
        #expect(layoutBtn.symbolName == PaneLayout.topTwoBottomOne.symbol)
        #expect(syncBtn.isEnabled == true)
        #expect(syncBtn.isHidden == false)

        let palette = CommandPaletteView()
        palette.open(relativeTo: nil, activeEntries: [])
        palette.dismiss()
        palette.applyFilter(query: "三分屏")
        #expect(palette.filteredCount >= 2)
        palette.applyFilter(query: "上一下二")
        #expect(palette.filteredCount == 0)

        state.closeTab(id: restored.id, force: true)
        state.closeTab(id: tab.id, force: true)
    }
}
