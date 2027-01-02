import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import Vision
@testable import GotooAI

@Suite("GotooAI Performance and Reliability Tests")
struct GotooAIPerformanceAndReliabilityTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ai-perf-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func renderTextPNG(text: String, to url: URL, backgroundColor: CGColor) throws {
        let w = 320
        let h = 120
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            throw NSError(domain: "Test", code: 1)
        }
        ctx.setFillColor(backgroundColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 26, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0),
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.textPosition = CGPoint(x: 20, y: 48)
        CTLineDraw(line, ctx)

        guard let img = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "Test", code: 2)
        }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }

    private func renderScannedPDF(text: String, pages: Int = 3, to url: URL) throws {
        let w = 640
        let h = 240
        guard
            let imgCtx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            throw NSError(domain: "Test", code: 10)
        }
        imgCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        imgCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 28, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0),
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        imgCtx.textPosition = CGPoint(x: 24, y: 100)
        CTLineDraw(line, imgCtx)

        guard let cgImage = imgCtx.makeImage() else {
            throw NSError(domain: "Test", code: 11)
        }

        let pdfData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h))
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
            let pdfCtx = CGContext(consumer: consumer, mediaBox: &box, nil)
        else {
            throw NSError(domain: "Test", code: 12)
        }
        for _ in 0..<max(1, pages) {
            pdfCtx.beginPDFPage(nil)
            pdfCtx.draw(cgImage, in: box)
            pdfCtx.endPDFPage()
        }
        pdfCtx.closePDF()
        try (pdfData as Data).write(to: url)
    }

    private func referenceMatchesGlob(_ name: String, pattern: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        var regex = "^"
        for ch in pattern {
            switch ch {
            case "*": regex += ".*"
            case "?": regex += "."
            default: regex += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        regex += "$"
        guard let re = try? NSRegularExpression(pattern: regex, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return re.firstMatch(in: name, range: range) != nil
    }

    // MARK: - 1. Cold vs. Warm SemanticIndexStore Equivalence & Prune/Clear Consistency

    @Test("Cold vs. warm SemanticIndexStore equivalence across >= 250 files, pre-hydration indexing, pruneMissingFiles, and clearAll")
    func semanticIndexColdVsWarmEquivalenceAndInvalidation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Corpus", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        // Distinct counts per category (160 .txt, 90 .swift, 4 .png = 254 files) so FolderBrief topCategories order is deterministic.
        var allFileURLs: [URL] = []
        for i in 0..<160 {
            let url = docsDir.appendingPathComponent(
                i % 5 == 0 ? "invoice_acme_\(i).txt" : "memo_project_\(i).txt"
            )
            let body =
                i % 5 == 0
                ? "Acme Corp invoice #\(i) quarterly billing payment receipt 2026"
                : "Engineering architecture memo #\(i) covering storage layout and sync"
            try Data(body.utf8).write(to: url)
            allFileURLs.append(url)
        }
        for i in 0..<90 {
            let url = docsDir.appendingPathComponent("ParserModule_\(i).swift")
            try Data("struct TokenizerNode\(i) { func parseToken() {} }\n".utf8).write(to: url)
            allFileURLs.append(url)
        }

        let imgA = docsDir.appendingPathComponent("shot_invoice_a.png")
        let imgB = docsDir.appendingPathComponent("shot_invoice_b.png")
        let imgC = docsDir.appendingPathComponent("shot_kernel_c.png")
        let imgD = docsDir.appendingPathComponent("shot_design_d.png")
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let blue = CGColor(red: 0.72, green: 0.86, blue: 1.0, alpha: 1)
        let darkGray = CGColor(red: 0.25, green: 0.28, blue: 0.32, alpha: 1)
        try renderTextPNG(text: "INVOICE ACME 2026", to: imgA, backgroundColor: white)
        try renderTextPNG(text: "INVOICE ACME 2026", to: imgB, backgroundColor: white)
        try renderTextPNG(text: "SWIFT KERNEL 99", to: imgC, backgroundColor: blue)
        try renderTextPNG(text: "DESIGN MOCKUP", to: imgD, backgroundColor: darkGray)
        allFileURLs.append(contentsOf: [imgA, imgB, imgC, imgD])

        var settings = AISettings()
        settings.indexedRoots = [docsDir.path]

        let dbURL = dir.appendingPathComponent("semantic.sqlite")
        let db1 = try SQLiteDatabase(url: dbURL)
        let preSearchStore = SemanticIndexStore(database: db1)

        // Phase A: Index initial 254 files on preSearchStore (before any search/hydration)
        let initialStats = await preSearchStore.indexDirectory(docsDir, settings: settings, recursive: true, maxFiles: 500)
        #expect(initialStats.indexed == 254)
        #expect(await preSearchStore.indexedDocumentCount() == 254)

        // Add 6 more files while preSearchStore has NOT yet hydrated embeddingCache
        var extraURLs: [URL] = []
        for i in 0..<6 {
            let u = docsDir.appendingPathComponent("invoice_late_\(i).txt")
            try Data("Late invoice Acme Corp supplement #\(i) payment".utf8).write(to: u)
            extraURLs.append(u)
        }
        allFileURLs.append(contentsOf: extraURLs)

        // Index on preSearchStore BEFORE first search (hasHydratedEmbeddings == false path)
        let preSearchAdd = await preSearchStore.indexDirectory(docsDir, settings: settings, recursive: true, maxFiles: 500)
        #expect(preSearchAdd.indexed == 6)
        #expect(preSearchAdd.skippedUnchanged == 254)

        // Also create a warmStore on the same DB, hydrate it with a search, then add 4 more files so post-hydration persistPayload runs
        let warmDB = try SQLiteDatabase(url: dbURL)
        let warmStore = SemanticIndexStore(database: warmDB)
        let warmupHits = await warmStore.search(query: "invoice", scopeDirectory: docsDir, limit: 20)
        #expect(!warmupHits.isEmpty)

        for i in 0..<4 {
            let u = docsDir.appendingPathComponent("invoice_warm_\(i).txt")
            try Data("Warm hydrated Acme invoice #\(i) audit".utf8).write(to: u)
            allFileURLs.append(u)
        }
        let warmAdd = await warmStore.indexDirectory(docsDir, settings: settings, recursive: true, maxFiles: 500)
        #expect(warmAdd.indexed == 4)
        #expect(warmAdd.skippedUnchanged == 260)
        #expect(await warmStore.indexedDocumentCount() == 264)

        // Re-index on preSearchStore (after warmStore added 4) and open a fresh coldStore on disk
        _ = await preSearchStore.indexDirectory(docsDir, settings: settings, recursive: true, maxFiles: 500)
        let coldDB = try SQLiteDatabase(url: dbURL)
        let coldStore = SemanticIndexStore(database: coldDB)

        let queries = ["invoice", "TokenizerNode", "ACME 2026", "architecture sync"]
        for q in queries {
            let preHits = await preSearchStore.search(query: q, scopeDirectory: docsDir, limit: 25)
            let warmHits = await warmStore.search(query: q, scopeDirectory: docsDir, limit: 25)
            let coldHits = await coldStore.search(query: q, scopeDirectory: docsDir, limit: 25)
            #expect(!coldHits.isEmpty)
            #expect(preHits == coldHits)
            #expect(warmHits == coldHits)
        }

        let warmRelated = await warmStore.findRelatedFiles(to: imgA, inDirectory: docsDir, limit: 10)
        let coldRelated = await coldStore.findRelatedFiles(to: imgA, inDirectory: docsDir, limit: 10)
        let preRelated = await preSearchStore.findRelatedFiles(to: imgA, inDirectory: docsDir, limit: 10)
        #expect(!coldRelated.isEmpty)
        #expect(warmRelated == coldRelated)
        #expect(preRelated == coldRelated)

        let warmSimImages = await warmStore.findSimilarImages(to: imgA, limit: 10, maxDistance: 0.72)
        let coldSimImages = await coldStore.findSimilarImages(to: imgA, limit: 10, maxDistance: 0.72)
        #expect(warmSimImages == coldSimImages)
        #expect(coldSimImages.contains(where: { $0.url.standardizedFileURL == imgB.standardizedFileURL }))

        let warmBrief = await warmStore.computeFolderBrief(for: docsDir, fileURLs: allFileURLs)
        let coldBrief = await coldStore.computeFolderBrief(for: docsDir, fileURLs: allFileURLs)
        #expect(warmBrief == coldBrief)
        #expect(coldBrief.totalCount == 264)

        // Delete 10 files (including imgB and 9 invoice files) -> pruneMissingFiles must clean SQLite & caches
        var removedURLs: [URL] = [imgB]
        for i in 0..<4 {
            removedURLs.append(docsDir.appendingPathComponent("invoice_warm_\(i).txt"))
        }
        for i in 0..<5 {
            removedURLs.append(docsDir.appendingPathComponent("invoice_late_\(i).txt"))
        }
        for u in removedURLs {
            try FileManager.default.removeItem(at: u)
        }
        let removedSet = Set(removedURLs.map { $0.standardizedFileURL })

        await warmStore.pruneMissingFiles(in: docsDir, recursive: true)
        #expect(await warmStore.indexedDocumentCount() == 254)

        let postPruneWarm = await warmStore.search(query: "invoice_warm", scopeDirectory: docsDir, limit: 20)
        let postPruneCold = await coldStore.search(query: "invoice_warm", scopeDirectory: docsDir, limit: 20)
        #expect(postPruneWarm.allSatisfy { !removedSet.contains($0.url.standardizedFileURL) })
        #expect(postPruneCold.allSatisfy { !removedSet.contains($0.url.standardizedFileURL) })

        let postPruneImgs = await warmStore.findSimilarImages(to: imgA, limit: 10, maxDistance: 0.72)
        #expect(!postPruneImgs.contains(where: { $0.url.standardizedFileURL == imgB.standardizedFileURL }))

        // clearAll must wipe SQLite and both caches cleanly
        try await warmStore.clearAll()
        #expect(await warmStore.indexedDocumentCount() == 0)
        #expect(await warmStore.search(query: "invoice", scopeDirectory: docsDir, limit: 20).isEmpty)
        let postClearCold = SemanticIndexStore(database: try SQLiteDatabase(url: dbURL))
        #expect(await postClearCold.indexedDocumentCount() == 0)
        #expect(await postClearCold.search(query: "invoice", scopeDirectory: docsDir, limit: 20).isEmpty)
    }

    // MARK: - 2. Incremental No-Op Scan & Search Performance Bounds

    @Test("Incremental no-op scan on 300 unchanged files and 20 consecutive searches meet performance bounds")
    func incrementalNoOpScanAndSearchPerformance() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("PerfCorpus", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        for i in 0..<300 {
            let fileURL = docsDir.appendingPathComponent("doc_\(i).txt")
            let content =
                i % 10 == 0
                ? "Quarterly financial invoice report #\(i) Acme Cloud"
                : "Technical specification note #\(i) module pipeline"
            try Data(content.utf8).write(to: fileURL)
        }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("perf.sqlite"))
        let store = SemanticIndexStore(database: db)
        var settings = AISettings()
        settings.indexedRoots = [docsDir.path]

        let initialStats = await store.indexDirectory(docsDir, settings: settings, recursive: true, maxFiles: 500)
        #expect(initialStats.indexed == 300)

        let clock = ContinuousClock()
        let noopDuration = await clock.measure {
            let stats = await store.indexDirectory(docsDir, settings: settings, recursive: true, maxFiles: 500)
            #expect(stats.indexed == 0)
            #expect(stats.skippedUnchanged == 300)
        }
        #expect(noopDuration < .seconds(2.0), "Incremental no-op scan took \(noopDuration)")

        // Warm cache with one query, then measure 20 consecutive searches
        _ = await store.search(query: "invoice", scopeDirectory: docsDir, limit: 20)
        let searchQueries = [
            "invoice", "financial", "Acme", "specification", "pipeline",
            "module", "report", "Cloud", "quarterly", "note",
            "doc_10", "doc_200", "发票", "方案", "技术",
            "billing", "technical", "acme cloud", "doc_0", "specification note",
        ]
        let searchDuration = await clock.measure {
            for q in searchQueries {
                let hits = await store.search(query: q, scopeDirectory: docsDir, limit: 20)
                if q == "invoice" || q == "specification" {
                    #expect(!hits.isEmpty)
                }
            }
        }
        #expect(searchDuration < .seconds(2.0), "20 consecutive searches took \(searchDuration)")
    }

    // MARK: - 3. VectorMath.dotProductNormalized Edge Cases

    @Test("VectorMath.dotProductNormalized handles empty, mismatch, non-finite, clamping, and matches cosineSimilarity")
    func vectorMathDotProductNormalizedEdgeCases() {
        // Empty and mismatched lengths
        #expect(VectorMath.dotProductNormalized([], []) == 0)
        #expect(VectorMath.dotProductNormalized([1, 0], [1, 0, 0]) == 0)
        #expect(VectorMath.dotProductNormalized([1], []) == 0)

        // Non-finite values
        #expect(VectorMath.dotProductNormalized([Float.nan, 0], [1, 0]) == 0)
        #expect(VectorMath.dotProductNormalized([Float.infinity, 0], [1, 0]) == 0)
        #expect(VectorMath.dotProductNormalized([-Float.infinity, 1], [1, 1]) == 0)

        // Clamping to [-1, 1]
        #expect(VectorMath.dotProductNormalized([2.0, 0.0], [2.0, 0.0]) == 1.0)
        #expect(VectorMath.dotProductNormalized([-2.0, 0.0], [2.0, 0.0]) == -1.0)

        // Normalized equivalence to cosineSimilarity
        let pairs: [(String, String)] = [
            ("Acme invoice PDF quote payment", "发票 报价单 报销"),
            ("Swift actor MainWindowController NSSplitView", "Technical specification pipeline"),
            ("Quarterly financial report", "Quarterly financial report"),
        ]
        for (aText, bText) in pairs {
            let a = SemanticEmbedder.embed(text: aText)
            let b = SemanticEmbedder.embed(text: bText)
            let dot = VectorMath.dotProductNormalized(a, b)
            let cos = VectorMath.cosineSimilarity(a, b)
            #expect(abs(dot - cos) < 1e-5)
        }

        let unitA = VectorMath.l2Normalize([3, 4, -5])
        let unitB = VectorMath.l2Normalize([-1, 2, 7])
        #expect(abs(VectorMath.dotProductNormalized(unitA, unitB) - VectorMath.cosineSimilarity(unitA, unitB)) < 1e-5)
    }

    // MARK: - 4. PrivacyGuard.matchesGlob Cache Equivalence & Speed

    @Test("PrivacyGuard.matchesGlob cache matches reference semantics across complex/invalid patterns and 5,000 evaluations")
    func privacyGuardMatchesGlobCacheEquivalenceAndSpeed() throws {
        let patterns = [
            "*.pem",
            "draft_*.txt",
            "sub/secret_*",
            "*token*",
            "build_?",
            "id_rsa",
            "*",
            "",
            "[unclosed",
            "(bad",
            "foo+bar.txt",
            "foo",
            "foo*",
            "*foo",
            "发票_*.pdf",
            "草稿_*",
        ]
        let names = [
            "cert.pem",
            "CERT.PEM",
            "draft_notes.txt",
            "DRAFT_2026.TXT",
            "sub/secret_key.json",
            "SUB/SECRET_TOKEN",
            "auth_token_prod",
            "build_a",
            "build_ab",
            "ID_RSA",
            "foo+bar.txt",
            "[unclosed",
            "foo",
            "foo\n",
            "foo\r",
            "bar\n",
            "发票_2026.pdf",
            "草稿_方案.md",
            "line1\nline2",
        ]

        for pattern in patterns {
            for name in names {
                let actual = PrivacyGuard.matchesGlob(name, pattern: pattern)
                let expected = referenceMatchesGlob(name, pattern: pattern)
                #expect(actual == expected, "Mismatch for name=\(name.debugDescription) pattern=\(pattern.debugDescription)")
            }
        }

        // Verify isSensitive respects .gotooignore with these complex patterns
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let subDir = dir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("*.pem\ndraft_*.txt\nsub/secret_*\n".utf8).write(to: dir.appendingPathComponent(".gotooignore"))

        let draft = dir.appendingPathComponent("DRAFT_01.TXT")
        let subSecret = subDir.appendingPathComponent("secret_config.txt")
        let normal = dir.appendingPathComponent("readme.md")
        try Data("x".utf8).write(to: draft)
        try Data("x".utf8).write(to: subSecret)
        try Data("x".utf8).write(to: normal)

        let ignore = PrivacyGuard.loadGotooIgnore(around: dir)
        #expect(PrivacyGuard.isSensitive(url: draft, ignorePatterns: ignore))
        #expect(PrivacyGuard.isSensitive(url: subSecret, ignorePatterns: ignore))
        #expect(!PrivacyGuard.isSensitive(url: normal, ignorePatterns: ignore))

        // Benchmark 5,000 evaluations
        let benchPatterns = ["*.pem", "draft_*.txt", "sub/secret_*", "*token*", "id_rsa"]
        let benchNames = [
            "CERT.PEM", "draft_2026.txt", "sub/secret_a", "my_token_v1", "id_rsa", "report.pdf", "main.swift", "notes.md", "build_1", "archive.zip",
        ]
        var matchCount = 0
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<5_000 {
                let p = benchPatterns[i % benchPatterns.count]
                let n = benchNames[i % benchNames.count]
                if PrivacyGuard.matchesGlob(n, pattern: p) {
                    matchCount += 1
                }
            }
        }
        #expect(matchCount > 0)
        #expect(elapsed < .seconds(1.0), "5,000 matchesGlob evaluations took \(elapsed)")
    }

    // MARK: - 5. TransactionJournal "replaced_by_overwrite" Rollback

    @Test("TransactionJournal rolls back moveToTrash with replaced_by_overwrite and still blocks non-overwrite collisions")
    func transactionJournalOverwriteRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let trashSimDir = dir.appendingPathComponent(".TrashSim", isDirectory: true)
        try FileManager.default.createDirectory(at: trashSimDir, withIntermediateDirectories: true)

        let srcURL = dir.appendingPathComponent("shared.txt")
        let trashedOriginalURL = trashSimDir.appendingPathComponent("shared_v1.txt")
        try Data("original-v1".utf8).write(to: trashedOriginalURL)
        try Data("replacement-v2".utf8).write(to: srcURL)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("journal_overwrite.sqlite"))
        let journal = TransactionJournal(database: db)

        // 1. Non-overwrite moveToTrash must still fail if srcURL exists on disk
        let nonOverwriteTx = try journal.recordTransaction(
            origin: "SyncTest",
            title: "non-overwrite collision",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .moveToTrash,
                    srcPath: srcURL.path,
                    dstPath: nil,
                    trashedPath: trashedOriginalURL.path,
                    prevMetadataJSON: nil
                )
            ]
        )
        switch journal.rollback(transactionID: nonOverwriteTx.id) {
        case .success:
            Issue.record("Expected non-overwrite moveToTrash rollback to fail when srcPath exists")
        case .failure(let err):
            #expect(err.message.contains("原位置已存在同名项"))
        }
        #expect(try String(contentsOf: srcURL, encoding: .utf8) == "replacement-v2")
        #expect(FileManager.default.fileExists(atPath: trashedOriginalURL.path))

        // 2. Overwrite marker "replaced_by_overwrite" safely trashes replacement and restores original
        let overwriteTx = try journal.recordTransaction(
            origin: "SyncTest",
            title: "overwrite rollback",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .moveToTrash,
                    srcPath: srcURL.path,
                    dstPath: nil,
                    trashedPath: trashedOriginalURL.path,
                    prevMetadataJSON: "replaced_by_overwrite"
                )
            ]
        )
        if case .failure(let err) = journal.rollback(transactionID: overwriteTx.id) {
            Issue.record("Overwrite rollback failed: \(err.message)")
        }

        #expect(FileManager.default.fileExists(atPath: srcURL.path))
        #expect(try String(contentsOf: srcURL, encoding: .utf8) == "original-v1")
        #expect(!FileManager.default.fileExists(atPath: trashedOriginalURL.path))

        let txs = try journal.listTransactions()
        let updated = txs.first(where: { $0.id == overwriteTx.id })
        #expect(updated?.status == .rolledBack)
    }

    @Test("TransactionJournal rolls back dangling symlink with replaced_by_overwrite")
    func transactionJournalDanglingSymlinkOverwriteRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let missingTargetPath = dir.appendingPathComponent("missing_target.txt").path
        let srcLinkURL = dir.appendingPathComponent("dangling_link.txt")
        try fm.createSymbolicLink(atPath: srcLinkURL.path, withDestinationPath: missingTargetPath)

        var trashedNS: NSURL?
        try fm.trashItem(at: srcLinkURL, resultingItemURL: &trashedNS)
        let trashedLinkURL = try #require(trashedNS as URL?)

        // Place replacement regular file at srcLinkURL after trashing the dangling symlink
        try Data("replacement-over-symlink".utf8).write(to: srcLinkURL)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("journal_dangling.sqlite"))
        let journal = TransactionJournal(database: db)
        let tx = try journal.recordTransaction(
            origin: "SyncTest",
            title: "dangling symlink overwrite rollback",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .moveToTrash,
                    srcPath: srcLinkURL.path,
                    dstPath: nil,
                    trashedPath: trashedLinkURL.path,
                    prevMetadataJSON: "replaced_by_overwrite"
                )
            ]
        )

        if case .failure(let err) = journal.rollback(transactionID: tx.id) {
            Issue.record("Dangling symlink overwrite rollback failed: \(err.message)")
        }

        var st = stat()
        #expect(lstat(srcLinkURL.path, &st) == 0)
        #expect((st.st_mode & S_IFMT) == S_IFLNK)
        #expect(try fm.destinationOfSymbolicLink(atPath: srcLinkURL.path) == missingTargetPath)
        #expect(lstat(trashedLinkURL.path, &st) != 0)
    }

    @Test("TransactionJournal lookupOriginalPath maps trashed_path back to latest unrolled src_path using index")
    func transactionJournalLookupTrashedPath() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("trash_lookup.sqlite")
        let db = try SQLiteDatabase(url: dbURL)
        let journal = TransactionJournal(database: db)

        let trashedPath = dir.appendingPathComponent(".Trash/report.pdf").path
        let firstSrc = dir.appendingPathComponent("OldDir/report.pdf").path
        let secondSrc = dir.appendingPathComponent("NewDir/report.pdf").path

        _ = try journal.recordTransaction(
            origin: "manual",
            title: "trash first",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .moveToTrash,
                    srcPath: firstSrc,
                    dstPath: nil,
                    trashedPath: trashedPath
                )
            ]
        )
        let secondTx = try journal.recordTransaction(
            origin: "manual",
            title: "trash second",
            ops: [
                TransactionOpRecord(
                    txID: UUID(),
                    seq: 0,
                    kind: .moveToTrash,
                    srcPath: secondSrc,
                    dstPath: nil,
                    trashedPath: trashedPath
                )
            ]
        )

        // Simulate app restart with a fresh SQLiteDatabase + TransactionJournal instance
        let reopenedDB = try SQLiteDatabase(url: dbURL)
        let reopenedJournal = TransactionJournal(database: reopenedDB)

        let hit = try reopenedJournal.lookupOriginalPath(forTrashedPath: trashedPath)
        #expect(hit?.srcPath == secondSrc)
        #expect(hit?.txID == secondTx.id)

        // Marking the latest op rolled back falls back to earlier unrolled record
        if let opID = hit?.opID {
            try reopenedJournal.markOperationRolledBack(opID: opID)
        }
        let fallbackHit = try reopenedJournal.lookupOriginalPath(forTrashedPath: trashedPath)
        #expect(fallbackHit?.srcPath == firstSrc)

        // Missing path returns nil
        let missing = try reopenedJournal.lookupOriginalPath(forTrashedPath: dir.appendingPathComponent(".Trash/unknown.txt").path)
        #expect(missing == nil)
    }

    // MARK: - 6. AutoInboxEngine Partial-Download Guard

    @Test("AutoInboxEngine skips transient partial download files even when rule keywords match")
    func autoInboxPartialDownloadGuard() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Downloads", isDirectory: true)
        let destDir = dir.appendingPathComponent("Sorted", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let completeFile = watchDir.appendingPathComponent("invoice_acme_final.pdf")
        let transientNames = [
            "invoice_a.crdownload",
            "invoice_b.download",
            "invoice_c.part",
            "invoice_d.partial",
            "invoice_e.tmp",
            "invoice_f.CRDOWNLOAD",
            "invoice_g.TMP",
        ]
        try Data("pdf".utf8).write(to: completeFile)
        for name in transientNames {
            try Data("partial".utf8).write(to: watchDir.appendingPathComponent(name))
        }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox_guard.sqlite"))
        let engine = AutoInboxEngine(database: db)

        // Rule matching by keyword only (no extension filter) in reviewFirst mode
        let reviewRule = WatchRule(
            name: "发票归档",
            naturalPrompt: "invoice keyword rule",
            watchDirectory: watchDir.path,
            ast: WatchRuleAST(
                extensions: [],
                nameKeywords: ["invoice"],
                actionKind: .moveToFolder,
                destinationTemplate: destDir.path
            ),
            executionMode: .reviewFirst
        )
        let reviewResult = await engine.evaluateRule(reviewRule)
        #expect(reviewResult.queued.count == 1)
        #expect(reviewResult.queued.first?.matchedURL.lastPathComponent == "invoice_acme_final.pdf")
        #expect(engine.pendingCount() == 1)

        // Also verify autoWithJournal mode skips partial downloads even if extensions list them
        let autoRule = WatchRule(
            name: "自动发票归档",
            naturalPrompt: "invoice auto rule",
            watchDirectory: watchDir.path,
            ast: WatchRuleAST(
                extensions: ["pdf", "crdownload", "download", "part", "partial", "tmp"],
                nameKeywords: ["invoice"],
                actionKind: .moveToFolder,
                destinationTemplate: destDir.path
            ),
            executionMode: .autoWithJournal
        )
        let autoResult = await engine.evaluateRule(autoRule)
        #expect(autoResult.autoPlans.count == 1)
        let movedSources = autoResult.autoPlans.flatMap { $0.operations.compactMap(\.sourceURL?.lastPathComponent) }
        #expect(movedSources == ["invoice_acme_final.pdf"])
    }

    // MARK: - 7. MCPServerBridge .gotooignore & Workspace Scope Enforcement + Content-Length Framing

    @Test("MCPServerBridge enforces .gotooignore and workspace root scope and parses Content-Length frames")
    func mcpServerBridgeIgnoreScopeAndFraming() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let workspace = dir.appendingPathComponent("Workspace", isDirectory: true)
        let outside = dir.appendingPathComponent("Outside", isDirectory: true)
        let pendingDir = dir.appendingPathComponent("PendingPlans", isDirectory: true)
        let ctxURL = dir.appendingPathComponent("workspace-context.json")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        try Data("*.secret\n".utf8).write(to: workspace.appendingPathComponent(".gotooignore"))
        let ignoredFile = workspace.appendingPathComponent("api.secret")
        let outsideFile = outside.appendingPathComponent("note.txt")
        let allowedFile = workspace.appendingPathComponent("report.txt")
        try Data("s".utf8).write(to: ignoredFile)
        try Data("o".utf8).write(to: outsideFile)
        try Data("r".utf8).write(to: allowedFile)

        let snap = MCPServerBridge.WorkspaceContextSnapshot(
            activeDirectory: workspace.path,
            selectedPaths: [],
            stashPaths: [],
            openDirectories: [workspace.path]
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(snap).write(to: ctxURL)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mcp-scope.sqlite"))
        let store = SemanticIndexStore(database: db)
        var settings = AISettings()
        settings.indexedRoots = [workspace.path]
        let bridge = MCPServerBridge(indexStore: store, contextURL: ctxURL, pendingPlansDir: pendingDir, settings: settings)

        let proposeJSON = """
            {"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"gotoo_propose_file_plan","arguments":{"title":"ScopeTest","operations":[{"kind":"move","source_path":"\(ignoredFile.path)","destination_path":"\(workspace.path)/Archive/api.secret"},{"kind":"move","source_path":"\(outsideFile.path)","destination_path":"\(workspace.path)/Archive/note.txt"},{"kind":"move","source_path":"\(allowedFile.path)","destination_path":"\(workspace.path)/Archive/report.txt"}]}}}
            """
        let resp = await bridge.handleJSONLine(proposeJSON)
        #expect(resp?.contains(#"\"accepted_operations\":1"#) == true)
        #expect(resp?.contains(#"\"rejected_sensitive\":1"#) == true)
        #expect(resp?.contains(#"\"rejected_out_of_scope\":1"#) == true)

        let body = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        var buf = Data("Content-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        let framed = MCPServerBridge.extractNextMessage(from: &buf)
        #expect(framed?.usesContentLength == true)
        #expect(framed?.framingPayload == body)
        #expect(buf.isEmpty)
    }

    // MARK: - 8. AutoInboxEngine Symlink Loop-Guard

    @Test("AutoInboxEngine skips symlinked files pointing inside destination tree")
    func autoInboxSymlinkLoopGuard() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Inbox", isDirectory: true)
        let destDir = watchDir.appendingPathComponent("Sorted", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let targetInsideDest = destDir.appendingPathComponent("already_sorted.pdf")
        try Data("pdf".utf8).write(to: targetInsideDest)
        let symlinkInWatch = watchDir.appendingPathComponent("alias_sorted.pdf")
        try FileManager.default.createSymbolicLink(at: symlinkInWatch, withDestinationURL: targetInsideDest)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox-symlink.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let ast = WatchRuleAST(extensions: ["pdf"], actionKind: .moveToFolder, destinationTemplate: destDir.path)
        let rule = WatchRule(name: "PDF Rule", naturalPrompt: "move pdf", watchDirectory: watchDir.path, ast: ast, executionMode: .reviewFirst)

        let result = await engine.evaluateRule(rule)
        #expect(result.queued.isEmpty)
        #expect(result.autoPlans.isEmpty)
    }

    // MARK: - 9. SemanticIndexStore Bounded Embedding Cache

    @Test("SemanticIndexStore bounds in-memory embeddingCache while preserving full SQLite search recall")
    func semanticIndexBoundedEmbeddingCache() async throws {
        let dir = try makeTempDir()
        let dbDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: dbDir)
        }

        for i in 0..<8 {
            let f = dir.appendingPathComponent("doc_\(i).txt")
            try Data("unique_token_\(i) quarterly report".utf8).write(to: f)
        }

        let db = try SQLiteDatabase(url: dbDir.appendingPathComponent("bounded-cache.sqlite"))
        let store = SemanticIndexStore(database: db, maxCachedEmbeddings: 3)
        var settings = AISettings()
        settings.indexedRoots = [dir.path]
        let stats = await store.indexDirectory(dir, settings: settings, recursive: false)
        #expect(stats.scanned == 8)
        #expect(stats.indexed == 8)
        #expect(stats.skippedUnchanged == 0)

        let hits = await store.search(query: "unique_token_0", scopeDirectory: dir, limit: 5)
        #expect(hits.contains { $0.fileName == "doc_0.txt" })
        let cachedCount = await store.cachedEmbeddingCount
        #expect(cachedCount <= 3)
    }

    @Test("SemanticIndexStore embedding cache maintains FIFO eviction, re-index promotion, pruneMissingFiles, clearAll, and single-slot consistency")
    func semanticIndexEmbeddingCacheDoublyLinkedListOrderAndConsistency() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docA = dir.appendingPathComponent("doc_a.txt")
        let docB = dir.appendingPathComponent("doc_b.txt")
        let docC = dir.appendingPathComponent("doc_c.txt")
        let docD = dir.appendingPathComponent("doc_d.txt")
        try Data("alpha unique_token_a".utf8).write(to: docA)
        try Data("beta unique_token_b".utf8).write(to: docB)
        try Data("gamma unique_token_c".utf8).write(to: docC)
        try Data("delta unique_token_d".utf8).write(to: docD)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("dll-order.sqlite"))
        let store = SemanticIndexStore(database: db, maxCachedEmbeddings: 3)
        var settings = AISettings()
        settings.indexedRoots = [dir.path]

        // Hydrate empty cache so subsequent indexSingleFile calls exercise post-hydration persistPayload.
        _ = await store.search(query: "warmup", scopeDirectory: dir, limit: 5)
        #expect(await store.cachedEmbeddingCount == 0)

        #expect(await store.indexSingleFile(url: docA, settings: settings))
        #expect(await store.indexSingleFile(url: docB, settings: settings))
        #expect(await store.indexSingleFile(url: docC, settings: settings))

        #expect(await store.cachedEmbeddingCount == 3)
        #expect(await store.debugCachedEmbeddingFileNamesMostRecentFirst == ["doc_c.txt", "doc_b.txt", "doc_a.txt"])
        #expect(await store.debugCachedEmbeddingFileNamesOldestFirst == ["doc_a.txt", "doc_b.txt", "doc_c.txt"])

        // Re-index oldest entry (doc_a.txt) with changed size so it is promoted to head.
        try Data("alpha unique_token_a updated content for promotion".utf8).write(to: docA)
        #expect(await store.indexSingleFile(url: docA, settings: settings))
        #expect(await store.cachedEmbeddingCount == 3)
        #expect(await store.debugCachedEmbeddingFileNamesMostRecentFirst == ["doc_a.txt", "doc_c.txt", "doc_b.txt"])
        #expect(await store.debugCachedEmbeddingFileNamesOldestFirst == ["doc_b.txt", "doc_c.txt", "doc_a.txt"])

        // Insert 4th file: must evict tail (doc_b.txt), keeping promoted doc_a.txt.
        #expect(await store.indexSingleFile(url: docD, settings: settings))
        #expect(await store.cachedEmbeddingCount == 3)
        #expect(await store.debugCachedEmbeddingFileNamesMostRecentFirst == ["doc_d.txt", "doc_a.txt", "doc_c.txt"])
        #expect(await store.debugCachedEmbeddingFileNamesOldestFirst == ["doc_c.txt", "doc_a.txt", "doc_d.txt"])

        // SQLite fallback still recalls evicted doc_b.txt.
        let evictedHits = await store.search(query: "unique_token_b", scopeDirectory: dir, limit: 5)
        #expect(evictedHits.contains { $0.fileName == "doc_b.txt" })

        // Prune middle node (doc_a.txt) and verify O(1) unlinking preserves head/tail pointers.
        try FileManager.default.removeItem(at: docA)
        await store.pruneMissingFiles(in: dir, recursive: false)
        #expect(await store.cachedEmbeddingCount == 2)
        #expect(await store.debugCachedEmbeddingFileNamesMostRecentFirst == ["doc_d.txt", "doc_c.txt"])
        #expect(await store.debugCachedEmbeddingFileNamesOldestFirst == ["doc_c.txt", "doc_d.txt"])

        // Prune remaining head and tail nodes.
        try FileManager.default.removeItem(at: docD)
        try FileManager.default.removeItem(at: docC)
        await store.pruneMissingFiles(in: dir, recursive: false)
        #expect(await store.cachedEmbeddingCount == 0)
        #expect(await store.debugCachedEmbeddingFileNamesMostRecentFirst.isEmpty)
        #expect(await store.debugCachedEmbeddingFileNamesOldestFirst.isEmpty)

        // clearAll resets cache and both list pointers.
        let docE = dir.appendingPathComponent("doc_e.txt")
        let docF = dir.appendingPathComponent("doc_f.txt")
        try Data("epsilon clear check".utf8).write(to: docE)
        try Data("zeta clear check".utf8).write(to: docF)
        #expect(await store.indexSingleFile(url: docE, settings: settings))
        #expect(await store.indexSingleFile(url: docF, settings: settings))
        #expect(await store.cachedEmbeddingCount == 2)
        try await store.clearAll()
        #expect(await store.cachedEmbeddingCount == 0)
        #expect(await store.debugCachedEmbeddingFileNamesMostRecentFirst.isEmpty)
        #expect(await store.debugCachedEmbeddingFileNamesOldestFirst.isEmpty)

        // Edge case: maxCachedEmbeddings == 1 where head and tail point to the same node.
        let singleDir = dir.appendingPathComponent("SingleSlot", isDirectory: true)
        try FileManager.default.createDirectory(at: singleDir, withIntermediateDirectories: true)
        let single1 = singleDir.appendingPathComponent("single_1.txt")
        let single2 = singleDir.appendingPathComponent("single_2.txt")
        try Data("single_one_token initial".utf8).write(to: single1)
        try Data("single_two_token initial".utf8).write(to: single2)

        let singleDB = try SQLiteDatabase(url: dir.appendingPathComponent("dll-single.sqlite"))
        let singleStore = SemanticIndexStore(database: singleDB, maxCachedEmbeddings: 1)
        var singleSettings = AISettings()
        singleSettings.indexedRoots = [singleDir.path]

        _ = await singleStore.search(query: "warmup", scopeDirectory: singleDir, limit: 5)
        #expect(await singleStore.indexSingleFile(url: single1, settings: singleSettings))
        #expect(await singleStore.cachedEmbeddingCount == 1)
        #expect(await singleStore.debugCachedEmbeddingFileNamesMostRecentFirst == ["single_1.txt"])
        #expect(await singleStore.debugCachedEmbeddingFileNamesOldestFirst == ["single_1.txt"])

        try Data("single_one_token updated longer body".utf8).write(to: single1)
        #expect(await singleStore.indexSingleFile(url: single1, settings: singleSettings))
        #expect(await singleStore.cachedEmbeddingCount == 1)
        #expect(await singleStore.debugCachedEmbeddingFileNamesMostRecentFirst == ["single_1.txt"])
        #expect(await singleStore.debugCachedEmbeddingFileNamesOldestFirst == ["single_1.txt"])

        #expect(await singleStore.indexSingleFile(url: single2, settings: singleSettings))
        #expect(await singleStore.cachedEmbeddingCount == 1)
        #expect(await singleStore.debugCachedEmbeddingFileNamesMostRecentFirst == ["single_2.txt"])
        #expect(await singleStore.debugCachedEmbeddingFileNamesOldestFirst == ["single_2.txt"])

        let singleFallbackHits = await singleStore.search(query: "single_one_token", scopeDirectory: singleDir, limit: 5)
        #expect(singleFallbackHits.contains { $0.fileName == "single_1.txt" })

        try FileManager.default.removeItem(at: single2)
        await singleStore.pruneMissingFiles(in: singleDir, recursive: false)
        #expect(await singleStore.cachedEmbeddingCount == 0)
        #expect(await singleStore.debugCachedEmbeddingFileNamesMostRecentFirst.isEmpty)
        #expect(await singleStore.debugCachedEmbeddingFileNamesOldestFirst.isEmpty)
    }

    @Test("Benchmark: 16,384 hydrated embeddings with 1,200-file re-index and eviction batch scales in O(1)")
    func semanticIndexEmbeddingCacheEvictionBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let batchDir = dir.appendingPathComponent("Batch", isDirectory: true)
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)

        let totalHydrated = SemanticIndexStore.defaultMaxCachedEmbeddings
        let reindexCount = 600
        let newFileCount = 600
        let syntheticCount = totalHydrated - reindexCount

        let embedData = VectorMath.encodeFloat32(SemanticEmbedder.embed(text: "benchmark semantic embedding"))
        let db = try SQLiteDatabase(url: dir.appendingPathComponent("bench-16384-embeddings.sqlite"))
        let stdBatchDir = batchDir.standardizedFileURL
        let baseTimestamp = 1_700_000_000.0

        var reindexURLs: [URL] = []
        reindexURLs.reserveCapacity(reindexCount)
        for i in 0..<reindexCount {
            let fileURL = stdBatchDir.appendingPathComponent(String(format: "reidx_%04d.txt", i)).standardizedFileURL
            try Data("reindexed document \(i) updated semantic payload".utf8).write(to: fileURL)
            reindexURLs.append(fileURL)
        }

        try db.inTransaction {
            let insertFileSQL = """
                INSERT INTO indexed_files
                (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
                VALUES (?, ?, ?, ?, 'txt', ?, ?, ?, NULL, 'text', NULL, 'benchmark', ?);
                """
            let insertEmbedSQL = """
                INSERT OR REPLACE INTO file_embeddings (file_id, chunk_index, model_id, dim, vector_blob)
                VALUES (?, 0, ?, ?, ?);
                """

            for i in 0..<syntheticCount {
                let fileName = String(format: "seed_%05d.txt", i)
                let path = stdBatchDir.appendingPathComponent(fileName).path
                let ts = baseTimestamp + Double(i)
                let fileID = try db.execute(
                    insertFileSQL,
                    bindings: [
                        .text(path),
                        .int(Int64(100_000 + i)),
                        .text(stdBatchDir.path),
                        .text(fileName),
                        .int(32),
                        .double(ts),
                        .double(ts),
                        .double(ts),
                    ]
                )
                try db.execute(
                    insertEmbedSQL,
                    bindings: [
                        .int(fileID),
                        .text(SemanticEmbedder.modelID),
                        .int(Int64(SemanticEmbedder.dimension)),
                        .blob(embedData),
                    ]
                )
            }

            // Seed the 600 real files with stale size_bytes = 0 so indexFiles re-indexes and promotes them.
            for (i, fileURL) in reindexURLs.enumerated() {
                let ts = baseTimestamp + Double(syntheticCount + i)
                let fileID = try db.execute(
                    insertFileSQL,
                    bindings: [
                        .text(fileURL.path),
                        .int(Int64(200_000 + i)),
                        .text(stdBatchDir.path),
                        .text(fileURL.lastPathComponent),
                        .int(0),
                        .double(ts),
                        .double(ts),
                        .double(ts),
                    ]
                )
                try db.execute(
                    insertEmbedSQL,
                    bindings: [
                        .int(fileID),
                        .text(SemanticEmbedder.modelID),
                        .int(Int64(SemanticEmbedder.dimension)),
                        .blob(embedData),
                    ]
                )
            }
        }

        let store = SemanticIndexStore(database: db, maxCachedEmbeddings: totalHydrated)
        var settings = AISettings()
        settings.indexedRoots = [stdBatchDir.path]

        // Hydrate all 16,384 cached embeddings into the doubly-linked list.
        _ = await store.search(query: "benchmark", scopeDirectory: stdBatchDir, limit: 5)
        #expect(await store.cachedEmbeddingCount == totalHydrated)

        var newURLs: [URL] = []
        newURLs.reserveCapacity(newFileCount)
        for i in 0..<newFileCount {
            let fileURL = stdBatchDir.appendingPathComponent(String(format: "new_%04d.txt", i)).standardizedFileURL
            try Data("new document \(i) eviction trigger payload".utf8).write(to: fileURL)
            newURLs.append(fileURL)
        }
        let batchURLs = reindexURLs + newURLs

        let clock = ContinuousClock()
        var batchStats = SemanticIndexStore.IndexStats(scanned: 0, indexed: 0, skippedUnchanged: 0)
        let storeBatchDuration = await clock.measure {
            batchStats = await store.indexFiles(urls: batchURLs, settings: settings)
        }

        #expect(batchStats.indexed == reindexCount + newFileCount)
        #expect(await store.cachedEmbeddingCount == totalHydrated)
        let mostRecent = await store.debugCachedEmbeddingFileNamesMostRecentFirst
        let oldest = await store.debugCachedEmbeddingFileNamesOldestFirst
        #expect(mostRecent.count == totalHydrated)
        #expect(oldest.count == totalHydrated)
        #expect(mostRecent.first == oldest.last)
        #expect(mostRecent.last == oldest.first)
        #expect(storeBatchDuration < .seconds(15), "1,200-file hydrated batch took \(storeBatchDuration)")

        // Before-and-after order-maintenance microbenchmark on the exact 16,384-entry + 1,200-op workload.
        var legacyOrder = Array(Int64(1)...Int64(totalHydrated))
        var legacyCache = Dictionary(uniqueKeysWithValues: legacyOrder.map { ($0, $0) })
        let legacyDuration = clock.measure {
            for idx in 0..<reindexCount {
                let targetID = Int64(syntheticCount + 1 + idx)
                if legacyCache[targetID] != nil {
                    legacyOrder.removeAll { $0 == targetID }
                }
                legacyCache[targetID] = targetID
                legacyOrder.append(targetID)
            }
            for idx in 0..<newFileCount {
                let newID = Int64(totalHydrated + 1 + idx)
                legacyCache[newID] = newID
                legacyOrder.append(newID)
                while legacyCache.count > totalHydrated, !legacyOrder.isEmpty {
                    let evicted = legacyOrder.removeFirst()
                    legacyCache.removeValue(forKey: evicted)
                }
            }
        }

        final class BenchNode {
            let id: Int64
            weak var prev: BenchNode?
            var next: BenchNode?

            init(id: Int64) {
                self.id = id
            }
        }
        var dllCache: [Int64: BenchNode] = [:]
        dllCache.reserveCapacity(totalHydrated)
        var head: BenchNode?
        var tail: BenchNode?
        for id in Int64(1)...Int64(totalHydrated) {
            let node = BenchNode(id: id)
            node.next = head
            head?.prev = node
            head = node
            if tail == nil {
                tail = node
            }
            dllCache[id] = node
        }
        let dllDuration = clock.measure {
            for idx in 0..<reindexCount {
                let targetID = Int64(syntheticCount + 1 + idx)
                if let node = dllCache[targetID], head !== node {
                    let prev = node.prev
                    let next = node.next
                    if let prev {
                        prev.next = next
                    } else {
                        head = next
                    }
                    if let next {
                        next.prev = prev
                    } else {
                        tail = prev
                    }
                    node.prev = nil
                    node.next = head
                    head?.prev = node
                    head = node
                    if tail == nil {
                        tail = node
                    }
                }
            }
            for idx in 0..<newFileCount {
                let newID = Int64(totalHydrated + 1 + idx)
                let node = BenchNode(id: newID)
                node.next = head
                head?.prev = node
                head = node
                if tail == nil {
                    tail = node
                }
                dllCache[newID] = node
                while dllCache.count > totalHydrated, let evicted = tail {
                    let prev = evicted.prev
                    if let prev {
                        prev.next = nil
                    } else {
                        head = nil
                    }
                    tail = prev
                    evicted.prev = nil
                    evicted.next = nil
                    dllCache.removeValue(forKey: evicted.id)
                }
            }
        }
        var cur = head
        while let node = cur {
            cur = node.next
            node.prev = nil
            node.next = nil
        }

        #expect(legacyCache.count == totalHydrated)
        #expect(dllCache.count == totalHydrated)
        #expect(
            dllDuration < legacyDuration,
            "Expected O(1) doubly-linked list (\(dllDuration)) to beat legacy O(N) array (\(legacyDuration))"
        )
    }

    // MARK: - 10. SQLite created_at Index Query Plans

    @Test("SQLiteDatabase created_at indexes satisfy ORDER BY queries without temporary B-tree sorts")
    func sqliteCreatedAtIndexesUseIndexScans() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("indexes.sqlite"))

        func queryPlanDetails(for sql: String, bindings: [SQLiteDatabase.BindValue] = []) throws -> [String] {
            try db.query("EXPLAIN QUERY PLAN \(sql)", bindings: bindings) { row in
                row.text(3) ?? ""
            }
        }

        let txPlan = try queryPlanDetails(
            for: "SELECT tx_id, origin, title, created_at, status FROM transactions ORDER BY created_at DESC LIMIT ?;",
            bindings: [.int(80)]
        )
        #expect(txPlan.contains { $0.contains("idx_transactions_created_at") }, "Unexpected transactions plan: \(txPlan)")
        #expect(txPlan.allSatisfy { !$0.uppercased().contains("TEMP B-TREE") }, "Unexpected temp B-tree sort: \(txPlan)")

        let rulesPlan = try queryPlanDetails(
            for: "SELECT rule_id, name, natural_prompt, watch_dir, compiled_ast, execution_mode, enabled, created_at FROM watch_rules ORDER BY created_at DESC;"
        )
        #expect(rulesPlan.contains { $0.contains("idx_watch_rules_created_at") }, "Unexpected watch_rules plan: \(rulesPlan)")
        #expect(rulesPlan.allSatisfy { !$0.uppercased().contains("TEMP B-TREE") }, "Unexpected temp B-tree sort: \(rulesPlan)")

        let inboxPlan = try queryPlanDetails(
            for: "SELECT item_id, rule_id, rule_name, matched_path, plan_json, created_at FROM pending_inbox_items ORDER BY created_at DESC;"
        )
        #expect(inboxPlan.contains { $0.contains("idx_pending_inbox_created_at") }, "Unexpected pending_inbox_items plan: \(inboxPlan)")
        #expect(inboxPlan.allSatisfy { !$0.uppercased().contains("TEMP B-TREE") }, "Unexpected temp B-tree sort: \(inboxPlan)")

        let opsPlan = try queryPlanDetails(
            for: """
                SELECT op_id, tx_id, seq, op_kind, src_path, dst_path, trashed_path, prev_metadata, rolled_back
                FROM transaction_ops
                WHERE tx_id IN (?, ?)
                ORDER BY tx_id ASC, seq ASC;
                """,
            bindings: [.text(UUID().uuidString), .text(UUID().uuidString)]
        )
        #expect(opsPlan.contains { $0.contains("idx_tx_ops_tx") }, "Unexpected transaction_ops plan: \(opsPlan)")
        #expect(opsPlan.allSatisfy { !$0.uppercased().contains("TEMP B-TREE") }, "Unexpected temp B-tree sort: \(opsPlan)")
    }

    // MARK: - 11. TransactionJournal Batched listTransactions Ordering, Zero-Op Headers, Chunking & Benchmark

    @Test("TransactionJournal listTransactions batches operations into 2 queries, preserves order, handles zero-op headers and >500-ID chunks")
    func transactionJournalBatchedListTransactions() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("journal-batch.sqlite"))
        let journal = TransactionJournal(database: db)

        // Empty database returns early after a single header query
        db.resetDebugQueryCount()
        let empty = try journal.listTransactions(limit: 80)
        #expect(empty.isEmpty)
        #expect(db.debugQueryCount == 1)

        // Seed 220 transactions with deterministic created_at and a mix of 0-op and multi-op rows
        let totalSeeded = 220
        var seededIDs: [UUID] = []
        seededIDs.reserveCapacity(totalSeeded)

        try db.inTransaction {
            for i in 0..<totalSeeded {
                let txID = UUID()
                seededIDs.append(txID)
                try db.execute(
                    "INSERT INTO transactions (tx_id, origin, title, created_at, status) VALUES (?, ?, ?, ?, ?);",
                    bindings: [
                        .text(txID.uuidString),
                        .text("BatchTest"),
                        .text("tx-\(i)"),
                        .double(1_700_000_000.0 + Double(i)),
                        .text(TransactionStatus.committed.rawValue),
                    ]
                )
                let opCount = (i % 5 == 0) ? 0 : 3
                for seq in 0..<opCount {
                    try db.execute(
                        """
                        INSERT INTO transaction_ops
                        (tx_id, seq, op_kind, src_path, dst_path, trashed_path, prev_metadata)
                        VALUES (?, ?, ?, ?, ?, ?, ?);
                        """,
                        bindings: [
                            .text(txID.uuidString),
                            .int(Int64(seq)),
                            .text(AIFileOperationKind.move.rawValue),
                            .text("/tmp/src_\(i)_\(seq).txt"),
                            .text("/tmp/dst_\(i)_\(seq).txt"),
                            .null,
                            .null,
                        ]
                    )
                }
            }
        }

        let clock = ContinuousClock()
        db.resetDebugQueryCount()
        var page: [TransactionRecord] = []
        let elapsed = try clock.measure {
            page = try journal.listTransactions(limit: 80)
        }

        #expect(page.count == 80)
        #expect(db.debugQueryCount == 2)
        #expect(elapsed < .seconds(0.5), "80-item listTransactions took \(elapsed)")

        // Verify created_at DESC header order, zero-op headers, and seq ASC op order
        for (offset, record) in page.enumerated() {
            let expectedIdx = totalSeeded - 1 - offset
            #expect(record.id == seededIDs[expectedIdx])
            #expect(record.title == "tx-\(expectedIdx)")
            let expectedOps = (expectedIdx % 5 == 0) ? 0 : 3
            #expect(record.operations.count == expectedOps)
            #expect(record.operations.map(\.seq) == Array(0..<expectedOps))
            #expect(record.operations.allSatisfy { $0.txID == record.id })
        }

        // Seed 310 more transactions (total 530 > 500 chunk size) to verify chunked IN (...) batching
        try db.inTransaction {
            for i in totalSeeded..<530 {
                let txID = UUID()
                try db.execute(
                    "INSERT INTO transactions (tx_id, origin, title, created_at, status) VALUES (?, ?, ?, ?, ?);",
                    bindings: [
                        .text(txID.uuidString),
                        .text("ChunkTest"),
                        .text("tx-\(i)"),
                        .double(1_700_000_000.0 + Double(i)),
                        .text(TransactionStatus.committed.rawValue),
                    ]
                )
                try db.execute(
                    """
                    INSERT INTO transaction_ops
                    (tx_id, seq, op_kind, src_path, dst_path, trashed_path, prev_metadata)
                    VALUES (?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(txID.uuidString),
                        .int(0),
                        .text(AIFileOperationKind.rename.rawValue),
                        .text("/tmp/chunk_src_\(i).txt"),
                        .text("/tmp/chunk_dst_\(i).txt"),
                        .null,
                        .null,
                    ]
                )
            }
        }

        db.resetDebugQueryCount()
        let allChunked = try journal.listTransactions(limit: 600)
        #expect(allChunked.count == 530)
        #expect(db.debugQueryCount == 3)
        #expect(allChunked.first?.title == "tx-529")
        #expect(allChunked.first?.operations.count == 1)
    }

    // MARK: - 12. AutoInboxEngine pendingCount Stale Pruning Parity & evaluateRule Batching Benchmark

    @Test("AutoInboxEngine pendingCount matches listPendingItems without JSON decoding and evaluateRule batches idempotent inserts")
    func autoInboxPendingCountParityAndBatchedEvaluateRule() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("InboxBatch", isDirectory: true)
        let destDir = dir.appendingPathComponent("InboxSorted", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let totalFiles = 220
        var fileURLs: [URL] = []
        fileURLs.reserveCapacity(totalFiles)
        for i in 0..<totalFiles {
            let fileURL = watchDir.appendingPathComponent("invoice_batch_\(i).pdf")
            try Data("invoice-\(i)".utf8).write(to: fileURL)
            fileURLs.append(fileURL)
        }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox-batch.sqlite"))
        let engine = AutoInboxEngine(database: db)
        let rule = WatchRule(
            name: "批量发票归档",
            naturalPrompt: "move invoice pdfs",
            watchDirectory: watchDir.path,
            ast: WatchRuleAST(
                extensions: ["pdf"],
                nameKeywords: ["invoice"],
                actionKind: .moveToFolder,
                destinationTemplate: destDir.path
            ),
            executionMode: .reviewFirst
        )

        let clock = ContinuousClock()
        var firstRun: (queued: [PendingInboxItem], autoPlans: [AIActionPlan]) = ([], [])
        let evalElapsed = await clock.measure {
            firstRun = await engine.evaluateRule(rule)
        }
        #expect(firstRun.queued.count == totalFiles)
        #expect(firstRun.autoPlans.isEmpty)
        let evalBudget: Duration
        #if DEBUG
            evalBudget = ProcessInfo.processInfo.environment["CI"] != nil ? .seconds(6.0) : .seconds(2.0)
        #else
            evalBudget = .seconds(2.0)
        #endif
        #expect(evalElapsed < evalBudget, "evaluateRule on \(totalFiles) files took \(evalElapsed)")

        // Re-evaluating the same directory must be idempotent (0 new inserts)
        let secondRun = await engine.evaluateRule(rule)
        #expect(secondRun.queued.isEmpty)
        #expect(secondRun.autoPlans.isEmpty)
        #expect(engine.pendingCount() == totalFiles)
        #expect(try engine.listPendingItems().count == totalFiles)

        // Delete 50 files from disk and verify pendingCount() prunes them in a batched transaction
        for i in 0..<50 {
            try FileManager.default.removeItem(at: fileURLs[i])
        }

        var countAfterDelete = 0
        let countElapsed = clock.measure {
            countAfterDelete = engine.pendingCount()
        }
        #expect(countAfterDelete == totalFiles - 50)
        #expect(countElapsed < .seconds(0.5), "pendingCount on \(totalFiles) rows took \(countElapsed)")

        let remainingRowCount = try db.query("SELECT COUNT(*) FROM pending_inbox_items;") { Int($0.int(0)) }.first ?? -1
        #expect(remainingRowCount == totalFiles - 50)
        #expect(try engine.listPendingItems().count == totalFiles - 50)

        // Delete 20 more files and verify listPendingItems() also prunes via the shared batched helper
        for i in 50..<70 {
            try FileManager.default.removeItem(at: fileURLs[i])
        }
        let listedAfterSecondDelete = try engine.listPendingItems()
        #expect(listedAfterSecondDelete.count == totalFiles - 70)
        #expect(engine.pendingCount() == totalFiles - 70)
        let finalRowCount = try db.query("SELECT COUNT(*) FROM pending_inbox_items;") { Int($0.int(0)) }.first ?? -1
        #expect(finalRowCount == totalFiles - 70)
    }

    // MARK: - 11. Batched indexFiles Equivalence, Transaction Reduction & Non-Blocking Actor

    @Test("SemanticIndexStore.indexFiles matches indexSingleFile, reduces 30 transactions to 1, skips unchanged, and stays non-blocking")
    func semanticIndexBatchFilesEquivalenceAndTransactionReduction() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetDir = dir.appendingPathComponent("RenameBatch", isDirectory: true)
        let subDir = targetDir.appendingPathComponent("NestedFolder", isDirectory: true)
        let outsideAllowedRoot = dir.appendingPathComponent("AllowedOnly", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideAllowedRoot, withIntermediateDirectories: true)

        try Data("*.ignored\n".utf8).write(to: targetDir.appendingPathComponent(".gotooignore"))

        var fileURLs: [URL] = []
        for i in 0..<24 {
            let url = targetDir.appendingPathComponent(
                i % 3 == 0 ? "receipt_acme_\(i).txt" : "design_spec_\(i).txt"
            )
            let body =
                i % 3 == 0
                ? "Acme Corp receipt #\(i) travel expense reimbursement 2026"
                : "Architecture design specification #\(i) batch rename pipeline"
            try Data(body.utf8).write(to: url)
            fileURLs.append(url)
        }

        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let blue = CGColor(red: 0.78, green: 0.88, blue: 1.0, alpha: 1)
        for i in 0..<6 {
            let imgURL = targetDir.appendingPathComponent("scan_doc_\(i).png")
            try renderTextPNG(
                text: i % 2 == 0 ? "RECEIPT ACME \(i)" : "RENAME BATCH \(i)",
                to: imgURL,
                backgroundColor: i % 2 == 0 ? white : blue
            )
            fileURLs.append(imgURL)
        }
        #expect(fileURLs.count == 30)

        let sensitiveEnv = targetDir.appendingPathComponent(".env")
        let ignoredFile = targetDir.appendingPathComponent("skip_me.ignored")
        let missingFile = targetDir.appendingPathComponent("does_not_exist.txt")
        try Data("API_KEY=secret".utf8).write(to: sensitiveEnv)
        try Data("ignored content".utf8).write(to: ignoredFile)

        // Intentionally configure indexedRoots to a different directory to ensure indexFiles/indexSingleFile
        // do not apply allowed-roots filtering to user-selected rename targets.
        var settings = AISettings()
        settings.indexedRoots = [outsideAllowedRoot.path]

        let singleDB = try SQLiteDatabase(url: dir.appendingPathComponent("single-rename.sqlite"))
        let singleStore = SemanticIndexStore(database: singleDB)
        let batchDB = try SQLiteDatabase(url: dir.appendingPathComponent("batch-rename.sqlite"))
        let batchStore = SemanticIndexStore(database: batchDB)

        let clock = ContinuousClock()

        let singleTxBefore = singleDB.topLevelTransactionCount
        let singleDuration = await clock.measure {
            for url in fileURLs {
                let ok = await singleStore.indexSingleFile(url: url, settings: settings)
                #expect(ok)
            }
        }
        let singleTxDelta = singleDB.topLevelTransactionCount - singleTxBefore
        #expect(singleTxDelta == 30)

        // Include duplicates, sensitive files, .gotooignore matches, a directory URL, and a missing URL
        let batchInput = fileURLs + [fileURLs[0], fileURLs[1], sensitiveEnv, ignoredFile, subDir, missingFile]
        let batchTxBefore = batchDB.topLevelTransactionCount
        let batchDuration = await clock.measure {
            let stats = await batchStore.indexFiles(urls: batchInput, settings: settings)
            #expect(stats.scanned == 34)
            #expect(stats.indexed == 30)
            #expect(stats.skippedUnchanged == 2)
        }
        let batchTxDelta = batchDB.topLevelTransactionCount - batchTxBefore
        #expect(batchTxDelta == 1)
        #expect(singleDuration < .seconds(30), "Sequential indexSingleFile took \(singleDuration)")
        #expect(batchDuration < .seconds(30), "Batched indexFiles took \(batchDuration)")

        // Verify identical index state and search results between single-file and batched indexing
        #expect(await singleStore.indexedDocumentCount() == 30)
        #expect(await batchStore.indexedDocumentCount() == 30)

        let stdPaths = fileURLs.map { $0.standardizedFileURL.path }
        let singleInfo = await singleStore.indexedInfoMap(for: stdPaths)
        let batchInfo = await batchStore.indexedInfoMap(for: stdPaths)
        #expect(Set(singleInfo.keys) == Set(batchInfo.keys))
        for path in stdPaths {
            let lhs = singleInfo[path]
            let rhs = batchInfo[path]
            #expect(lhs?.kind == rhs?.kind)
            #expect(lhs?.ocr == rhs?.ocr)
            #expect(lhs?.brief == rhs?.brief)
        }

        for query in ["receipt", "reimbursement", "specification", "RECEIPT ACME", "RENAME BATCH"] {
            let singleHits = await singleStore.search(query: query, scopeDirectory: targetDir, limit: 30)
            let batchHits = await batchStore.search(query: query, scopeDirectory: targetDir, limit: 30)
            #expect(!batchHits.isEmpty)
            #expect(batchHits == singleHits)
        }

        // Unchanged files must be skipped with 0 new SQLite write transactions
        let txBeforeNoop = batchDB.topLevelTransactionCount
        let noopStats = await batchStore.indexFiles(urls: fileURLs, settings: settings)
        #expect(noopStats.scanned == 30)
        #expect(noopStats.indexed == 0)
        #expect(noopStats.skippedUnchanged == 30)
        #expect(batchDB.topLevelTransactionCount == txBeforeNoop)

        // Concurrent indexedDocumentCount calls must complete without blocking during off-actor extraction
        let concurrentDB = try SQLiteDatabase(url: dir.appendingPathComponent("concurrent-rename.sqlite"))
        let concurrentStore = SemanticIndexStore(database: concurrentDB)
        let concurrentURLs = fileURLs
        let concurrentSettings = settings
        let indexingTask = Task {
            await concurrentStore.indexFiles(urls: concurrentURLs, settings: concurrentSettings)
        }
        var observedCounts: [Int] = []
        for _ in 0..<5 {
            let count = await concurrentStore.indexedDocumentCount()
            observedCounts.append(count)
            await Task.yield()
        }
        let concurrentStats = await indexingTask.value
        #expect(concurrentStats.indexed == 30)
        #expect(observedCounts.count == 5)
        #expect(observedCounts.allSatisfy { $0 >= 0 && $0 <= 30 })
        #expect(await concurrentStore.indexedDocumentCount() == 30)
    }

    // MARK: - 12. Scoped SQLite Visual Queries, Scan-Resistant LRU & FolderBrief Two-Phase Tests

    private func makeSampleVisualPrintBlobs(in dir: URL) throws -> [Data] {
        let specs: [(name: String, text: String, color: CGColor)] = [
            ("tpl_0.png", "INVOICE ACME 2026", CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)),
            ("tpl_1.png", "SWIFT KERNEL 99", CGColor(red: 0.72, green: 0.86, blue: 1.0, alpha: 1.0)),
            ("tpl_2.png", "DESIGN MOCKUP", CGColor(red: 0.25, green: 0.28, blue: 0.32, alpha: 1.0)),
            ("tpl_3.png", "PHOTO ALBUM 42", CGColor(red: 0.96, green: 0.88, blue: 0.65, alpha: 1.0)),
        ]
        var blobs: [Data] = []
        blobs.reserveCapacity(specs.count)
        for spec in specs {
            let url = dir.appendingPathComponent(spec.name)
            try renderTextPNG(text: spec.text, to: url, backgroundColor: spec.color)
            let extracted = try #require(ContentExtractor.extractVisualFeaturePrintOnly(url: url))
            blobs.append(extracted.printData)
        }
        return blobs
    }

    private func seedVisualImage(
        in db: SQLiteDatabase,
        directory: URL,
        fileName: String,
        printBlob: Data,
        embeddingData: Data,
        inode: Int64,
        createOnDisk: Bool = true
    ) throws -> URL {
        let stdDir = directory.standardizedFileURL
        let fileURL = stdDir.appendingPathComponent(fileName).standardizedFileURL
        if createOnDisk {
            try Data("img".utf8).write(to: fileURL)
        }
        let now = Date().timeIntervalSince1970
        let fileID = try db.execute(
            """
            INSERT INTO indexed_files
            (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 'image', NULL, 'image', ?);
            """,
            bindings: [
                .text(fileURL.path),
                .int(inode),
                .text(stdDir.path),
                .text(fileName),
                .text("png"),
                .int(3),
                .double(now),
                .double(now),
                .double(now),
            ]
        )
        try db.execute(
            """
            INSERT OR REPLACE INTO file_embeddings (file_id, chunk_index, model_id, dim, vector_blob)
            VALUES (?, 0, ?, ?, ?);
            """,
            bindings: [
                .int(fileID),
                .text(SemanticEmbedder.modelID),
                .int(Int64(SemanticEmbedder.dimension)),
                .blob(embeddingData),
            ]
        )
        try db.execute(
            """
            INSERT OR REPLACE INTO visual_prints (file_id, revision, pixel_width, pixel_height, print_blob)
            VALUES (?, 1, 320, 120, ?);
            """,
            bindings: [
                .int(fileID),
                .blob(printBlob),
            ]
        )
        return fileURL
    }

    @Test("Warm and cold equivalence for scoped findSimilarImages, findRelatedFiles, and computeFolderBrief across 40, 41, and 45-with-10-deleted folders")
    func scopedVisualQueriesWarmColdEquivalenceAndFolderBriefCaps() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let templateDir = dir.appendingPathComponent("_Templates", isDirectory: true)
        let dir40 = dir.appendingPathComponent("Folder40", isDirectory: true)
        let dir41 = dir.appendingPathComponent("Folder41", isDirectory: true)
        let dir45 = dir.appendingPathComponent("Folder45With10Deleted", isDirectory: true)
        let dirSingle = dir.appendingPathComponent("FolderSingle", isDirectory: true)
        for d in [templateDir, dir40, dir41, dir45, dirSingle] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        let blobs = try makeSampleVisualPrintBlobs(in: templateDir)
        let embedData = VectorMath.encodeFloat32(SemanticEmbedder.embed(text: "image photo visual asset"))

        let dbURL = dir.appendingPathComponent("visual-equiv.sqlite")
        let db = try SQLiteDatabase(url: dbURL)

        var urls40: [URL] = []
        var urls41: [URL] = []
        var urls45All: [URL] = []
        var urlsSingle: [URL] = []
        var nextInode: Int64 = 10_000

        try db.inTransaction {
            for i in 0..<40 {
                let u = try seedVisualImage(
                    in: db,
                    directory: dir40,
                    fileName: String(format: "img40_%02d.png", i),
                    printBlob: blobs[i % blobs.count],
                    embeddingData: embedData,
                    inode: nextInode
                )
                nextInode += 1
                urls40.append(u)
            }
            for i in 0..<41 {
                let u = try seedVisualImage(
                    in: db,
                    directory: dir41,
                    fileName: String(format: "img41_%02d.png", i),
                    printBlob: blobs[i % blobs.count],
                    embeddingData: embedData,
                    inode: nextInode
                )
                nextInode += 1
                urls41.append(u)
            }
            for i in 0..<45 {
                let u = try seedVisualImage(
                    in: db,
                    directory: dir45,
                    fileName: String(format: "img45_%02d.png", i),
                    printBlob: blobs[i % blobs.count],
                    embeddingData: embedData,
                    inode: nextInode
                )
                nextInode += 1
                urls45All.append(u)
            }
            let singleURL = try seedVisualImage(
                in: db,
                directory: dirSingle,
                fileName: "only_one.png",
                printBlob: blobs[0],
                embeddingData: embedData,
                inode: nextInode
            )
            urlsSingle.append(singleURL)
        }

        // Delete 10 of the 45 indexed images on disk (leaving 35 live images <= 40)
        let deleted45 = Array(urls45All.prefix(10))
        let deleted45Set = Set(deleted45.map(\.standardizedFileURL))
        let live45 = Array(urls45All.dropFirst(10))
        for u in deleted45 {
            try FileManager.default.removeItem(at: u)
        }

        let warmStore = SemanticIndexStore(database: db)
        let coldStore = SemanticIndexStore(database: try SQLiteDatabase(url: dbURL))

        // 1. Scoped findSimilarImages warm vs cold equivalence and strict directory scoping
        let target40 = urls40[0]
        let warmSimFirst = await warmStore.findSimilarImages(to: target40, scopeDirectory: dir40, limit: 15, maxDistance: 0.72)
        await warmStore.resetVisualQueryMetrics()
        let warmSimSecond = await warmStore.findSimilarImages(to: target40, scopeDirectory: dir40, limit: 15, maxDistance: 0.72)
        let warmSimMetrics = await warmStore.visualQueryMetrics
        let coldSim = await coldStore.findSimilarImages(to: target40, scopeDirectory: dir40, limit: 15, maxDistance: 0.72)

        #expect(!coldSim.isEmpty)
        #expect(warmSimFirst == coldSim)
        #expect(warmSimSecond == coldSim)
        let dir40Prefix = dir40.standardizedFileURL.path + "/"
        #expect(coldSim.allSatisfy { $0.url.standardizedFileURL.path.hasPrefix(dir40Prefix) })
        #expect(warmSimMetrics.blobRowsRead == 0)
        #expect(warmSimMetrics.unarchiveCalls == 0)

        // 2. Scoped findRelatedFiles warm vs cold equivalence
        await warmStore.resetVisualQueryMetrics()
        let warmRel = await warmStore.findRelatedFiles(to: target40, inDirectory: dir40, limit: 10)
        let warmRelMetrics = await warmStore.visualQueryMetrics
        let coldRel = await coldStore.findRelatedFiles(to: target40, inDirectory: dir40, limit: 10)

        #expect(!coldRel.isEmpty)
        #expect(warmRel == coldRel)
        #expect(coldRel.allSatisfy { $0.targetURL.standardizedFileURL.path.hasPrefix(dir40Prefix) })
        #expect(warmRelMetrics.blobRowsRead == 0)
        #expect(warmRelMetrics.unarchiveCalls == 0)

        // 3. computeFolderBrief on 40 live images: detects duplicates, warm == cold, zero warm blob reads
        await warmStore.resetVisualQueryMetrics()
        let warmBrief40 = await warmStore.computeFolderBrief(for: dir40, fileURLs: urls40)
        let warmBrief40Metrics = await warmStore.visualQueryMetrics
        let coldBrief40 = await coldStore.computeFolderBrief(for: dir40, fileURLs: urls40)
        #expect(warmBrief40 == coldBrief40)
        #expect(coldBrief40.visualDuplicateHintCount > 0)
        #expect(warmBrief40Metrics.blobRowsRead == 0)
        #expect(warmBrief40Metrics.unarchiveCalls == 0)

        // 4. computeFolderBrief on 41 live images: skips duplicate detection and reads ZERO print_blob rows
        await warmStore.resetVisualQueryMetrics()
        let warmBrief41 = await warmStore.computeFolderBrief(for: dir41, fileURLs: urls41)
        let warmBrief41Metrics = await warmStore.visualQueryMetrics
        let coldBrief41 = await coldStore.computeFolderBrief(for: dir41, fileURLs: urls41)
        #expect(warmBrief41 == coldBrief41)
        #expect(warmBrief41.visualDuplicateHintCount == 0)
        #expect(warmBrief41Metrics.blobRowsRead == 0)
        #expect(warmBrief41Metrics.unarchiveCalls == 0)

        // 5. computeFolderBrief on 45 indexed images with 10 deleted (35 live <= 40): detects duplicates among live images only
        let warmBrief45First = await warmStore.computeFolderBrief(for: dir45, fileURLs: live45)
        await warmStore.resetVisualQueryMetrics()
        let warmBrief45Second = await warmStore.computeFolderBrief(for: dir45, fileURLs: live45)
        let warmBrief45Metrics = await warmStore.visualQueryMetrics
        let coldBrief45 = await coldStore.computeFolderBrief(for: dir45, fileURLs: live45)
        #expect(warmBrief45First == coldBrief45)
        #expect(warmBrief45Second == coldBrief45)
        #expect(coldBrief45.visualDuplicateHintCount > 0)
        #expect(warmBrief45Metrics.blobRowsRead == 0)
        #expect(warmBrief45Metrics.unarchiveCalls == 0)

        let scoped45Hits = await warmStore.findSimilarImages(to: live45[0], scopeDirectory: dir45, limit: 50, maxDistance: 0.72)
        #expect(scoped45Hits.allSatisfy { !deleted45Set.contains($0.url.standardizedFileURL) })

        // 6. computeFolderBrief on 1 live image (< 2): reads ZERO print_blob rows
        await warmStore.resetVisualQueryMetrics()
        let briefSingle = await warmStore.computeFolderBrief(for: dirSingle, fileURLs: urlsSingle)
        let singleMetrics = await warmStore.visualQueryMetrics
        #expect(briefSingle.visualDuplicateHintCount == 0)
        #expect(singleMetrics.blobRowsRead == 0)
        #expect(singleMetrics.unarchiveCalls == 0)
    }

    @Test("Regression: >600 images across directories avoid cache thrashing and global findSimilarImages preserves scoped working set")
    func scanResistantLRUPreservesScopedWorkingSetAbove600Images() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let templateDir = dir.appendingPathComponent("_Templates", isDirectory: true)
        try FileManager.default.createDirectory(at: templateDir, withIntermediateDirectories: true)
        let blobs = try makeSampleVisualPrintBlobs(in: templateDir)
        let embedData = VectorMath.encodeFloat32(SemanticEmbedder.embed(text: "gallery visual item"))

        let dbURL = dir.appendingPathComponent("scan-resistant.sqlite")
        let db = try SQLiteDatabase(url: dbURL)

        let folderCount = 8
        let imagesPerFolder = 80  // 640 total images (> 600, > old 512 FIFO cap)
        var folders: [URL] = []
        var imagesByFolder: [[URL]] = []
        var nextInode: Int64 = 20_000

        for f in 0..<folderCount {
            let folder = dir.appendingPathComponent("Album_\(f)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            folders.append(folder)
            imagesByFolder.append([])
        }

        try db.inTransaction {
            for f in 0..<folderCount {
                for i in 0..<imagesPerFolder {
                    let u = try seedVisualImage(
                        in: db,
                        directory: folders[f],
                        fileName: String(format: "photo_%02d_%03d.png", f, i),
                        printBlob: blobs[(f + i) % blobs.count],
                        embeddingData: embedData,
                        inode: nextInode
                    )
                    nextInode += 1
                    imagesByFolder[f].append(u)
                }
            }
        }

        // Part A: Default capacity — repeated scoped findRelatedFiles reads ONLY target directory blobs and never thrashes
        let defaultStore = SemanticIndexStore(database: db)
        let firstEdges = await defaultStore.findRelatedFiles(to: imagesByFolder[0][0], inDirectory: folders[0], limit: 10)
        #expect(!firstEdges.isEmpty)
        let warmUpMetrics = await defaultStore.visualQueryMetrics
        #expect(warmUpMetrics.blobRowsRead == imagesPerFolder)
        #expect(warmUpMetrics.unarchiveCalls == imagesPerFolder)

        await defaultStore.resetVisualQueryMetrics()
        for i in 1..<10 {
            let edges = await defaultStore.findRelatedFiles(to: imagesByFolder[0][i], inDirectory: folders[0], limit: 10)
            #expect(!edges.isEmpty)
        }
        let repeatedMetrics = await defaultStore.visualQueryMetrics
        #expect(repeatedMetrics.blobRowsRead == 0)
        #expect(repeatedMetrics.unarchiveCalls == 0)
        #expect(repeatedMetrics.cacheMisses == 0)
        #expect(repeatedMetrics.cacheHits > 0)

        // Part B: Scan-resistance when library (640) exceeds LRU capacity (128)
        let boundedStore = SemanticIndexStore(database: db, maxCachedVisualPrints: 128)
        _ = await boundedStore.findRelatedFiles(to: imagesByFolder[0][0], inDirectory: folders[0], limit: 10)
        #expect(await boundedStore.cachedVisualPrintCount == imagesPerFolder)

        // Run a global unscoped findSimilarImages over all 640 images (> 128 capacity)
        let globalHits = await boundedStore.findSimilarImages(to: imagesByFolder[7][0], limit: 20, maxDistance: 0.72)
        #expect(!globalHits.isEmpty)
        #expect(await boundedStore.cachedVisualPrintCount <= 128)

        // Verify Album_0's working set is still 100% resident in LRU cache after the global scan
        await boundedStore.resetVisualQueryMetrics()
        let postGlobalEdges = await boundedStore.findRelatedFiles(to: imagesByFolder[0][1], inDirectory: folders[0], limit: 10)
        #expect(!postGlobalEdges.isEmpty)
        let postGlobalMetrics = await boundedStore.visualQueryMetrics
        #expect(postGlobalMetrics.blobRowsRead == 0)
        #expect(postGlobalMetrics.unarchiveCalls == 0)
        #expect(postGlobalMetrics.cacheMisses == 0)
        #expect(postGlobalMetrics.cacheHits == imagesPerFolder)
    }

    @Test("Benchmark: 1,000-image corpus reduces latency, print_blob reads, and NSKeyedUnarchiver calls across 10 runs")
    func visualQueries1000ImageBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let templateDir = dir.appendingPathComponent("_Templates", isDirectory: true)
        let folder20 = dir.appendingPathComponent("Folder20", isDirectory: true)
        let folder100 = dir.appendingPathComponent("Folder100", isDirectory: true)
        try FileManager.default.createDirectory(at: templateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder20, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder100, withIntermediateDirectories: true)

        var otherFolders: [URL] = []
        for idx in 0..<8 {
            let f = dir.appendingPathComponent("Archive_\(idx)", isDirectory: true)
            try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
            otherFolders.append(f)
        }

        let blobs = try makeSampleVisualPrintBlobs(in: templateDir)
        let embedData = VectorMath.encodeFloat32(SemanticEmbedder.embed(text: "benchmark visual image"))

        let dbURL = dir.appendingPathComponent("bench-1000.sqlite")
        let db = try SQLiteDatabase(url: dbURL)

        var urls20: [URL] = []
        var urls100: [URL] = []
        var nextInode: Int64 = 50_000

        try db.inTransaction {
            for i in 0..<20 {
                let u = try seedVisualImage(
                    in: db,
                    directory: folder20,
                    fileName: String(format: "small_%02d.png", i),
                    printBlob: blobs[i % blobs.count],
                    embeddingData: embedData,
                    inode: nextInode
                )
                nextInode += 1
                urls20.append(u)
            }
            for i in 0..<100 {
                let u = try seedVisualImage(
                    in: db,
                    directory: folder100,
                    fileName: String(format: "large_%03d.png", i),
                    printBlob: blobs[i % blobs.count],
                    embeddingData: embedData,
                    inode: nextInode
                )
                nextInode += 1
                urls100.append(u)
            }
            // 8 * 110 = 880 additional images -> 1,000 total indexed images
            for (fIdx, folder) in otherFolders.enumerated() {
                for i in 0..<110 {
                    _ = try seedVisualImage(
                        in: db,
                        directory: folder,
                        fileName: String(format: "arc_%d_%03d.png", fIdx, i),
                        printBlob: blobs[(fIdx + i) % blobs.count],
                        embeddingData: embedData,
                        inode: nextInode
                    )
                    nextInode += 1
                }
            }
        }

        // Pre-optimization baseline (unscoped print_blob scan + 512-entry FIFO cache + pre-cap FolderBrief blob read)
        final class LegacyVisualBaseline {
            let db: SQLiteDatabase
            var cache: [Int64: VNFeaturePrintObservation] = [:]
            var order: [Int64] = []
            let maxCount = 512
            var blobRowsRead = 0
            var unarchiveCalls = 0

            init(db: SQLiteDatabase) {
                self.db = db
            }

            func cachedOrUnarchive(fileID: Int64, blob: Data) -> VNFeaturePrintObservation? {
                if let cached = cache[fileID] { return cached }
                unarchiveCalls += 1
                guard let obs = ContentExtractor.unarchiveFeaturePrint(blob) else { return nil }
                if cache.count >= maxCount {
                    while cache.count >= maxCount, !order.isEmpty {
                        let oldest = order.removeFirst()
                        cache.removeValue(forKey: oldest)
                    }
                }
                cache[fileID] = obs
                order.append(fileID)
                return obs
            }

            func findSimilar(to targetURL: URL, limit: Int, maxDistance: Float) -> [SearchHit] {
                let std = targetURL.standardizedFileURL
                let targetRow =
                    (try? db.query(
                        """
                        SELECT f.file_id, vp.print_blob
                        FROM visual_prints vp
                        JOIN indexed_files f ON f.file_id = vp.file_id
                        WHERE f.path = ?;
                        """,
                        bindings: [.text(std.path)],
                        mapRow: { (id: $0.int(0), blob: $0.blob(1) ?? Data()) }
                    ))?.first
                guard let targetRow else { return [] }
                blobRowsRead += 1
                guard let refObs = cachedOrUnarchive(fileID: targetRow.id, blob: targetRow.blob) else { return [] }

                let allPrints =
                    (try? db.query(
                        """
                        SELECT f.file_id, f.path, f.file_name, vp.pixel_width, vp.pixel_height, vp.print_blob
                        FROM visual_prints vp
                        JOIN indexed_files f ON f.file_id = vp.file_id
                        WHERE f.path != ?;
                        """,
                        bindings: [.text(std.path)]
                    ) { row in
                        (
                            fileID: row.int(0), path: row.text(1) ?? "", name: row.text(2) ?? "", w: Int(row.int(3)), h: Int(row.int(4)),
                            blob: row.blob(5) ?? Data()
                        )
                    }) ?? []
                blobRowsRead += allPrints.count

                let fm = FileManager.default
                var hits: [SearchHit] = []
                for item in allPrints where fm.fileExists(atPath: item.path) {
                    guard let itemObs = cachedOrUnarchive(fileID: item.fileID, blob: item.blob),
                        let dist = ContentExtractor.visualDistance(refObs, itemObs),
                        dist <= maxDistance
                    else { continue }
                    let sim = max(0.0, 1.0 - Double(dist) / 1.5)
                    hits.append(
                        SearchHit(
                            url: URL(fileURLWithPath: item.path),
                            fileName: item.name,
                            kind: "image",
                            score: sim,
                            matchReason: "视觉相似 \(Int((sim * 100).rounded()))%",
                            snippet: "\(item.w)×\(item.h)"
                        ))
                }
                hits.sort {
                    if $0.score != $1.score { return $0.score > $1.score }
                    return $0.url.path < $1.url.path
                }
                return Array(hits.prefix(limit))
            }

            func findRelatedVisualOnly(to targetURL: URL, inDirectory directory: URL) -> [SearchHit] {
                let prefix = directory.standardizedFileURL.path + "/"
                return findSimilar(to: targetURL, limit: 6, maxDistance: 0.65).filter {
                    $0.url.standardizedFileURL.path.hasPrefix(prefix)
                }
            }

            func computeFolderBriefVisualOnly(for directory: URL) -> Int {
                let fm = FileManager.default
                let stdDir = directory.standardizedFileURL.path
                let rows =
                    (try? db.query(
                        """
                        SELECT f.file_id, f.path, vp.print_blob
                        FROM visual_prints vp
                        JOIN indexed_files f ON f.file_id = vp.file_id
                        WHERE f.parent_path = ?;
                        """,
                        bindings: [.text(stdDir)]
                    ) { row in (fileID: row.int(0), path: row.text(1) ?? "", blob: row.blob(2) ?? Data()) }) ?? []
                blobRowsRead += rows.count
                let live = rows.filter { fm.fileExists(atPath: $0.path) }
                guard live.count >= 2 && live.count <= 40 else { return 0 }
                let obs = live.compactMap { cachedOrUnarchive(fileID: $0.fileID, blob: $0.blob) }
                var pairs = 0
                if obs.count >= 2 {
                    for i in 0..<(obs.count - 1) {
                        for j in (i + 1)..<obs.count {
                            if let d = ContentExtractor.visualDistance(obs[i], obs[j]), d < 0.25 {
                                pairs += 1
                            }
                        }
                    }
                }
                return pairs
            }
        }

        let clock = ContinuousClock()
        let baseline = LegacyVisualBaseline(db: db)
        let baselineDuration = clock.measure {
            for run in 0..<10 {
                let target = urls20[run % urls20.count]
                _ = baseline.findRelatedVisualOnly(to: target, inDirectory: folder20)
                _ = baseline.findSimilar(to: target, limit: 20, maxDistance: 0.72)
                _ = baseline.computeFolderBriefVisualOnly(for: folder100)
                _ = baseline.computeFolderBriefVisualOnly(for: folder20)
            }
        }

        let optimizedStore = SemanticIndexStore(database: try SQLiteDatabase(url: dbURL))
        await optimizedStore.resetVisualQueryMetrics()
        let optimizedDuration = await clock.measure {
            for run in 0..<10 {
                let target = urls20[run % urls20.count]
                let rel = await optimizedStore.findRelatedFiles(to: target, inDirectory: folder20, limit: 10)
                #expect(!rel.isEmpty)
                let sim = await optimizedStore.findSimilarImages(to: target, limit: 20, maxDistance: 0.72)
                #expect(!sim.isEmpty)
                let brief100 = await optimizedStore.computeFolderBrief(for: folder100, fileURLs: urls100)
                #expect(brief100.visualDuplicateHintCount == 0)
                let brief20 = await optimizedStore.computeFolderBrief(for: folder20, fileURLs: urls20)
                #expect(brief20.visualDuplicateHintCount > 0)
            }
        }
        let optimizedMetrics = await optimizedStore.visualQueryMetrics

        #expect(
            optimizedMetrics.blobRowsRead < baseline.blobRowsRead,
            "Expected fewer print_blob rows read: optimized=\(optimizedMetrics.blobRowsRead) vs baseline=\(baseline.blobRowsRead)"
        )
        #expect(
            optimizedMetrics.unarchiveCalls < baseline.unarchiveCalls,
            "Expected fewer NSKeyedUnarchiver calls: optimized=\(optimizedMetrics.unarchiveCalls) vs baseline=\(baseline.unarchiveCalls)"
        )
        #expect(
            optimizedDuration < baselineDuration,
            "Expected lower wall-clock latency: optimized=\(optimizedDuration) vs baseline=\(baselineDuration)"
        )
        #expect(optimizedMetrics.blobRowsRead <= 1_000)
    }

    // MARK: - 13. Bounded Off-Pool Extraction Concurrency Benchmark & Reentrancy

    @Test("Bounded off-pool extraction keeps concurrent search and folder brief responsive alongside indexing, visual search, and Auto-Inbox")
    func boundedOffPoolExtractionConcurrencyBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Workspace", isDirectory: true)
        let inboxWatchDir = dir.appendingPathComponent("InboxWatch", isDirectory: true)
        let inboxDestDir = dir.appendingPathComponent("InboxSorted", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: inboxWatchDir, withIntermediateDirectories: true)

        var corpusURLs: [URL] = []
        for i in 0..<40 {
            let url = docsDir.appendingPathComponent("note_\(i).txt")
            let body =
                i % 4 == 0
                ? "Acme quarterly invoice report #\(i) billing summary"
                : "Architecture specification note #\(i) concurrency design"
            try Data(body.utf8).write(to: url)
            corpusURLs.append(url)
        }

        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let refImg = docsDir.appendingPathComponent("ref_invoice.png")
        try renderTextPNG(text: "INVOICE ACME 2026", to: refImg, backgroundColor: white)
        corpusURLs.append(refImg)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("concurrency-bench.sqlite"))
        let store = SemanticIndexStore(database: db)
        let inboxEngine = AutoInboxEngine(database: db)

        var mutableSettings = AISettings()
        mutableSettings.indexedRoots = [docsDir.path]
        let settings = mutableSettings

        _ = await store.indexDirectory(docsDir, settings: settings, recursive: false, maxFiles: 100)
        // Warm caches before measuring baseline
        let baselineHits = await store.search(query: "invoice", scopeDirectory: docsDir, limit: 15)
        #expect(!baselineHits.isEmpty)

        let clock = ContinuousClock()
        let fileURLsSnapshot = corpusURLs
        let baselineSearchDuration = await clock.measure {
            _ = await store.search(query: "invoice", scopeDirectory: docsDir, limit: 15)
        }
        let baselineBriefDuration = await clock.measure {
            _ = await store.computeFolderBrief(for: docsDir, fileURLs: fileURLsSnapshot)
        }
        #expect(baselineSearchDuration < .milliseconds(50))
        #expect(baselineBriefDuration < .milliseconds(100))

        // Prepare unindexed heavy fixtures for concurrent off-pool extraction
        let heavyPDF = docsDir.appendingPathComponent("scanned_quarterly.pdf")
        try renderScannedPDF(text: "INVOICE ACME SCANNED 2026", pages: 3, to: heavyPDF)

        let unindexedPNG = docsDir.appendingPathComponent("single_shot.png")
        try renderTextPNG(text: "RECEIPT ACME 2026", to: unindexedPNG, backgroundColor: white)

        let uncachedQueryPNG = dir.appendingPathComponent("uncached_visual_query.png")
        try renderTextPNG(text: "INVOICE ACME 2026", to: uncachedQueryPNG, backgroundColor: white)

        let inboxPNG = inboxWatchDir.appendingPathComponent("capture_9001.png")
        try renderTextPNG(text: "INVOICE ACME 2026", to: inboxPNG, backgroundColor: white)
        let inboxPDF = inboxWatchDir.appendingPathComponent("scan_9002.pdf")
        try renderScannedPDF(text: "INVOICE ACME 2026", pages: 2, to: inboxPDF)

        let inboxRule = WatchRule(
            name: "内容关键词发票归档",
            naturalPrompt: "invoice content rule",
            watchDirectory: inboxWatchDir.path,
            ast: WatchRuleAST(
                extensions: ["png", "pdf"],
                nameKeywords: [],
                contentKeywords: ["invoice", "acme"],
                actionKind: .moveToFolder,
                destinationTemplate: inboxDestDir.path
            ),
            executionMode: .reviewFirst
        )

        let completedBefore = ContentExtractor.totalCompletedExtractionsForTesting()

        let indexPDFTask = Task {
            await store.indexSingleFile(url: heavyPDF, settings: settings)
        }
        let indexPNGTask = Task {
            await store.indexSingleFile(url: unindexedPNG, settings: settings)
        }
        let visualTask = Task {
            await store.findSimilarImages(to: uncachedQueryPNG, limit: 10, maxDistance: 0.72)
        }
        let inboxTask = Task {
            await inboxEngine.evaluateRule(inboxRule, settings: settings)
        }

        // Wait briefly so extractions enter the bounded off-pool executor
        try await Task.sleep(for: .milliseconds(10))

        var concurrentHits: [SearchHit] = []
        let concurrentSearchDuration = await clock.measure {
            concurrentHits = await store.search(query: "invoice", scopeDirectory: docsDir, limit: 15)
        }
        var concurrentBrief: FolderBrief?
        let concurrentBriefDuration = await clock.measure {
            concurrentBrief = await store.computeFolderBrief(for: docsDir, fileURLs: fileURLsSnapshot)
        }

        let pdfIndexed = await indexPDFTask.value
        let pngIndexed = await indexPNGTask.value
        let visualHits = await visualTask.value
        let inboxResult = await inboxTask.value

        #expect(pdfIndexed)
        #expect(pngIndexed)
        #expect(!concurrentHits.isEmpty)
        #expect(concurrentBrief?.totalCount == fileURLsSnapshot.count)
        #expect(visualHits.contains { $0.url.standardizedFileURL == refImg.standardizedFileURL })
        #expect(!inboxResult.queued.isEmpty)
        #expect(
            concurrentSearchDuration < .milliseconds(50),
            "Concurrent search stalled behind extraction: \(concurrentSearchDuration) (baseline \(baselineSearchDuration))"
        )
        #expect(
            concurrentBriefDuration < .milliseconds(100),
            "Concurrent computeFolderBrief stalled behind extraction: \(concurrentBriefDuration) (baseline \(baselineBriefDuration))"
        )
        #expect(ContentExtractor.peakConcurrentExtractionsForTesting() <= ContentExtractor.maxConcurrentExtractions)
        #expect(ContentExtractor.totalCompletedExtractionsForTesting() > completedBefore)
    }

    @Test("Concurrent search does not stall behind in-flight indexSingleFile or uncached findSimilarImages")
    func concurrentSearchDoesNotStallBehindSingleFileOrVisualExtraction() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Corpus", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        for i in 0..<24 {
            let url = docsDir.appendingPathComponent("invoice_\(i).txt")
            try Data("Acme invoice document #\(i) quarterly statement".utf8).write(to: url)
        }
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let indexedImg = docsDir.appendingPathComponent("indexed_receipt.png")
        try renderTextPNG(text: "RECEIPT 2026 ACME", to: indexedImg, backgroundColor: white)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("nonblocking-search.sqlite"))
        let store = SemanticIndexStore(database: db)
        var mutableSettings = AISettings()
        mutableSettings.indexedRoots = [docsDir.path]
        let settings = mutableSettings

        _ = await store.indexDirectory(docsDir, settings: settings, recursive: false, maxFiles: 100)
        _ = await store.search(query: "invoice", scopeDirectory: docsDir, limit: 10)

        let clock = ContinuousClock()

        // 1. In-flight indexSingleFile on a multi-page scanned PDF must not stall concurrent search
        let heavyPDF = docsDir.appendingPathComponent("heavy_scan.pdf")
        try renderScannedPDF(text: "INVOICE SCANNED PAGE", pages: 3, to: heavyPDF)

        let indexTask = Task {
            await store.indexSingleFile(url: heavyPDF, settings: settings)
        }
        try await Task.sleep(for: .milliseconds(10))

        var hitsDuringIndex: [SearchHit] = []
        let searchDuringIndex = await clock.measure {
            hitsDuringIndex = await store.search(query: "invoice", scopeDirectory: docsDir, limit: 10)
        }
        let indexedOK = await indexTask.value
        #expect(indexedOK)
        #expect(!hitsDuringIndex.isEmpty)
        #expect(searchDuringIndex < .milliseconds(50), "search stalled behind indexSingleFile: \(searchDuringIndex)")

        // 2. In-flight uncached findSimilarImages on a PNG must not stall concurrent search
        let uncachedPNG = dir.appendingPathComponent("uncached_receipt.png")
        try renderTextPNG(text: "RECEIPT 2026 ACME", to: uncachedPNG, backgroundColor: white)

        let visualTask = Task {
            await store.findSimilarImages(to: uncachedPNG, limit: 10, maxDistance: 0.72)
        }
        try await Task.sleep(for: .milliseconds(5))

        var hitsDuringVisual: [SearchHit] = []
        let searchDuringVisual = await clock.measure {
            hitsDuringVisual = await store.search(query: "invoice", scopeDirectory: docsDir, limit: 10)
        }
        let visualMatches = await visualTask.value
        #expect(!hitsDuringVisual.isEmpty)
        #expect(visualMatches.contains { $0.url.standardizedFileURL == indexedImg.standardizedFileURL })
        #expect(searchDuringVisual < .milliseconds(50), "search stalled behind uncached findSimilarImages: \(searchDuringVisual)")
    }

    @Test("SemanticIndexStore.clearAll during in-flight indexSingleFile leaves indexedDocumentCount == 0")
    func clearAllDuringInFlightIndexSingleFilePreventsResurrection() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let heavyPDF = dir.appendingPathComponent("inflight_scan.pdf")
        try renderScannedPDF(text: "INVOICE RESURRECTION CHECK 2026", pages: 3, to: heavyPDF)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("clear-reentrancy.sqlite"))
        let store = SemanticIndexStore(database: db)
        var mutableSettings = AISettings()
        mutableSettings.indexedRoots = [dir.path]
        let settings = mutableSettings

        let indexTask = Task {
            await store.indexSingleFile(url: heavyPDF, settings: settings)
        }

        // Wait until the off-pool extraction has started (or a short bounded wait)
        let clock = ContinuousClock()
        let waitStart = clock.now
        while ContentExtractor.activeExtractionsForTesting() == 0 && waitStart.duration(to: clock.now) < .milliseconds(250) {
            try await Task.sleep(for: .milliseconds(2))
        }
        // Give indexSingleFile a brief moment to have captured clearGeneration and suspended
        try await Task.sleep(for: .milliseconds(10))

        try await store.clearAll()

        let didPersist = await indexTask.value
        #expect(!didPersist)
        #expect(await store.indexedDocumentCount() == 0)
        #expect(await store.search(query: "INVOICE", scopeDirectory: dir, limit: 10).isEmpty)
    }

    // MARK: - 14. Indexed SQLite Query Plans, Single-Pass findRelatedFiles & 25,000-Row Streaming Vector Scan

    @Test("SQLiteDatabase modified_at index and sargable path range queries avoid temp B-tree sorts and full scans")
    func sqliteModifiedAtIndexAndPathRangeQueryPlans() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("semantic-plans.sqlite"))

        func queryPlanDetails(for sql: String, bindings: [SQLiteDatabase.BindValue] = []) throws -> [String] {
            try db.query("EXPLAIN QUERY PLAN \(sql)", bindings: bindings) { row in
                row.text(3) ?? ""
            }
        }

        let hydrationPlan = try queryPlanDetails(
            for: """
                SELECT f.file_id, f.path, f.file_name, f.ext, f.kind, f.ocr_text, f.summary_brief, e.vector_blob
                FROM indexed_files f
                CROSS JOIN file_embeddings e ON e.file_id = f.file_id
                WHERE e.model_id = ?
                ORDER BY f.modified_at DESC
                LIMIT ?;
                """,
            bindings: [.text(SemanticEmbedder.modelID), .int(Int64(SemanticIndexStore.defaultMaxCachedEmbeddings))]
        )
        #expect(hydrationPlan.contains { $0.contains("idx_indexed_files_modified_at") }, "Unexpected hydration plan: \(hydrationPlan)")
        #expect(hydrationPlan.allSatisfy { !$0.uppercased().contains("TEMP B-TREE") }, "Unexpected temp B-tree sort: \(hydrationPlan)")

        let scopeBindings: [SQLiteDatabase.BindValue] = [.text("/ws/sub"), .text("/ws/sub/"), .text("/ws/sub0")]

        let prunePlan = try queryPlanDetails(
            for: "SELECT file_id, path FROM indexed_files WHERE path = ? OR (path >= ? AND path < ?);",
            bindings: scopeBindings
        )
        #expect(
            prunePlan.contains { $0.contains("MULTI-INDEX OR") || $0.contains("sqlite_autoindex_indexed_files_1") },
            "Unexpected pruneMissingFiles plan: \(prunePlan)"
        )

        let preloadPlan = try queryPlanDetails(
            for: "SELECT path, inode, size_bytes, modified_at, ctime FROM indexed_files WHERE path = ? OR (path >= ? AND path < ?);",
            bindings: scopeBindings
        )
        #expect(
            preloadPlan.contains { $0.contains("MULTI-INDEX OR") || $0.contains("sqlite_autoindex_indexed_files_1") },
            "Unexpected preloadDirectoryMeta plan: \(preloadPlan)"
        )

        let scopedVectorIDsPlan = try queryPlanDetails(
            for: "SELECT file_id FROM indexed_files WHERE path = ? OR (path >= ? AND path < ?);",
            bindings: scopeBindings
        )
        #expect(
            scopedVectorIDsPlan.contains { $0.contains("MULTI-INDEX OR") || $0.contains("sqlite_autoindex_indexed_files_1") },
            "Unexpected scoped vector IDs plan: \(scopedVectorIDsPlan)"
        )

        let unscopedBatchPlan = try queryPlanDetails(
            for: """
                SELECT file_id
                FROM file_embeddings
                WHERE model_id = ? AND file_id > ?
                ORDER BY file_id ASC
                LIMIT ?;
                """,
            bindings: [.text(SemanticEmbedder.modelID), .int(0), .int(512)]
        )
        #expect(unscopedBatchPlan.contains { $0.contains("idx_file_embeddings_model") }, "Unexpected unscoped batch plan: \(unscopedBatchPlan)")
        #expect(unscopedBatchPlan.allSatisfy { !$0.uppercased().contains("TEMP B-TREE") }, "Unexpected temp B-tree sort: \(unscopedBatchPlan)")

        let ftsScopedPlan = try queryPlanDetails(
            for: """
                SELECT f.file_id, f.path, f.file_name, f.kind, f.ocr_text, f.summary_brief, bm25(files_fts) AS rank_score
                FROM files_fts
                JOIN indexed_files f ON f.file_id = files_fts.rowid
                WHERE files_fts MATCH ? AND (f.path = ? OR (f.path >= ? AND f.path < ?))
                ORDER BY rank_score ASC
                LIMIT 200;
                """,
            bindings: [.text("\"invoice\"*"), .text("/ws/sub"), .text("/ws/sub/"), .text("/ws/sub0")]
        )
        #expect(ftsScopedPlan.contains { $0.contains("files_fts") }, "Unexpected FTS5 scoped plan: \(ftsScopedPlan)")
        #expect(ftsScopedPlan.contains { $0.contains("INTEGER PRIMARY KEY") }, "Unexpected FTS5 join plan: \(ftsScopedPlan)")
    }

    @Test("findRelatedFiles resolves target vector first and runs one candidate scan for both indexed and unindexed files")
    func findRelatedFilesSingleScanForIndexedAndUnindexedTargets() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        var indexedFiles: [URL] = []
        for i in 0..<8 {
            let fileURL = docsDir.appendingPathComponent("quarterly_finance_\(i).txt")
            try Data("Quarterly invoice budget finance report section \(i)".utf8).write(to: fileURL)
            indexedFiles.append(fileURL)
        }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("related-single-scan.sqlite"))
        let store = SemanticIndexStore(database: db, maxCachedEmbeddings: 3)
        var settings = AISettings()
        settings.indexedRoots = [docsDir.path]
        _ = await store.indexDirectory(docsDir, settings: settings, recursive: false)

        // Create an unindexed file on disk after indexing
        let unindexedFile = docsDir.appendingPathComponent("new_unindexed_finance.txt")
        try Data("Quarterly invoice budget finance summary new draft".utf8).write(to: unindexedFile)

        // Indexed target: single candidate scan, reuses 3 cached vectors, streams 5 uncached vectors
        await store.resetDebugVectorScanMetrics()
        let indexedRelated = await store.findRelatedFiles(to: indexedFiles[0], inDirectory: docsDir, limit: 5)
        let indexedMetrics = await store.debugVectorScanMetrics
        #expect(!indexedRelated.isEmpty)
        #expect(indexedMetrics.scanPasses == 1)
        #expect(indexedMetrics.cachedVectorsScored == 3)
        #expect(indexedMetrics.streamedBlobRowsRead == 5)
        #expect(await store.cachedEmbeddingCount == 3)

        // Unindexed target: resolves targetVec first and executes exactly one candidate scan
        await store.resetDebugVectorScanMetrics()
        let unindexedRelated = await store.findRelatedFiles(to: unindexedFile, inDirectory: docsDir, limit: 5)
        let unindexedMetrics = await store.debugVectorScanMetrics
        #expect(!unindexedRelated.isEmpty)
        #expect(unindexedMetrics.scanPasses == 1)
        #expect(unindexedMetrics.cachedVectorsScored == 3)
        #expect(unindexedMetrics.streamedBlobRowsRead == 5)
    }

    @Test("Streaming zero-copy vector scan matches full-cache top-K parity and reduces BLOB reads across 25,000 rows")
    func streamingZeroCopyVectorScan25kParityAndBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subA = dir.appendingPathComponent("subA", isDirectory: true)
        let subB = dir.appendingPathComponent("subB", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        let totalRows = 25_000
        let defaultCacheLimit = SemanticIndexStore.defaultMaxCachedEmbeddings
        let uncachedCount = totalRows - defaultCacheLimit
        let bytesPerVector = SemanticEmbedder.dimension * MemoryLayout<Float>.stride

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("bench-25k.sqlite"))

        // Create real files for surviving hits split across both cached (high modified_at) and uncached (low modified_at) strata
        var liveSpecs: [(index: Int, url: URL, text: String, modifiedAt: Double)] = []
        for k in 0..<6 {
            let urlA = subA.appendingPathComponent("invoice_acme_\(k).txt")
            let textA = "Acme quarterly invoice reimbursement audit \(k) billing statement"
            try Data(textA.utf8).write(to: urlA)
            let isUncached = (k < 3)
            liveSpecs.append((index: k, url: urlA, text: textA, modifiedAt: isUncached ? Double(k + 1) : Double(totalRows + k + 10)))

            let urlB = subB.appendingPathComponent("architecture_design_\(k).txt")
            let textB = "Distributed SQLite architecture vector streaming design \(k)"
            try Data(textB.utf8).write(to: urlB)
            liveSpecs.append((index: 6 + k, url: urlB, text: textB, modifiedAt: isUncached ? Double(k + 20) : Double(totalRows + k + 40)))
        }

        let fillerVec = SemanticEmbedder.embed(text: "generic workspace archive placeholder document")
        let fillerBlob = VectorMath.encodeFloat32(fillerVec)
        let liveByRowIndex = Dictionary(uniqueKeysWithValues: liveSpecs.map { ($0.index, $0) })

        try db.inTransaction {
            for i in 0..<totalRows {
                let path: String
                let parentPath: String
                let fileName: String
                let ext = "txt"
                let modifiedAt: Double
                let summaryBrief: String
                let vecBlob: Data

                if let live = liveByRowIndex[i] {
                    let std = live.url.standardizedFileURL
                    path = std.path
                    parentPath = std.deletingLastPathComponent().path
                    fileName = std.lastPathComponent
                    modifiedAt = live.modifiedAt
                    summaryBrief = live.text
                    vecBlob = VectorMath.encodeFloat32(SemanticEmbedder.embed(text: fileName + "\n" + live.text))
                } else {
                    let bucket = i % 50
                    parentPath = dir.appendingPathComponent("bulk_\(bucket)").standardizedFileURL.path
                    fileName = "bulk_item_\(i).txt"
                    path = parentPath + "/" + fileName
                    modifiedAt = Double(100 + i)
                    summaryBrief = "placeholder \(i)"
                    vecBlob = fillerBlob
                }

                let fileID = try db.execute(
                    """
                    INSERT INTO indexed_files
                    (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, 'doc', NULL, ?, 1.0);
                    """,
                    bindings: [
                        .text(path),
                        .int(Int64(i + 1)),
                        .text(parentPath),
                        .text(fileName),
                        .text(ext),
                        .int(128),
                        .double(modifiedAt),
                        .double(modifiedAt),
                        .text(summaryBrief),
                    ]
                )
                try db.execute(
                    """
                    INSERT INTO file_embeddings (file_id, chunk_index, model_id, dim, vector_blob)
                    VALUES (?, 0, ?, ?, ?);
                    """,
                    bindings: [
                        .int(fileID),
                        .text(SemanticEmbedder.modelID),
                        .int(Int64(SemanticEmbedder.dimension)),
                        .blob(vecBlob),
                    ]
                )
                if let live = liveByRowIndex[i] {
                    let std = live.url.standardizedFileURL
                    try db.execute(
                        "INSERT INTO files_fts (rowid, file_name, path_tokens, extracted_text, finder_comment) VALUES (?, ?, ?, ?, '');",
                        bindings: [
                            .int(fileID),
                            .text(fileName),
                            .text(SemanticEmbedder.searchTokensString(for: std)),
                            .text(SemanticEmbedder.ftsSearchableText(from: live.text)),
                        ]
                    )
                }
            }
        }

        let fullCacheStore = SemanticIndexStore(database: db, maxCachedEmbeddings: totalRows + 100)
        let boundedStore = SemanticIndexStore(database: db, maxCachedEmbeddings: defaultCacheLimit)

        // 1. Unscoped search parity + BLOB read reduction
        let fullUnscoped = await fullCacheStore.search(query: "Acme quarterly invoice reimbursement", scopeDirectory: nil, limit: 10)
        let clock = ContinuousClock()
        await boundedStore.resetDebugVectorScanMetrics()
        var boundedUnscoped: [SearchHit] = []
        let unscopedElapsed = await clock.measure {
            boundedUnscoped = await boundedStore.search(query: "Acme quarterly invoice reimbursement", scopeDirectory: nil, limit: 10)
        }
        let unscopedMetrics = await boundedStore.debugVectorScanMetrics
        #expect(!fullUnscoped.isEmpty)
        #expect(boundedUnscoped == fullUnscoped)
        #expect(await boundedStore.cachedEmbeddingCount == defaultCacheLimit)
        #expect(unscopedMetrics.cachedVectorsScored == defaultCacheLimit)
        #expect(unscopedMetrics.streamedBlobRowsRead == uncachedCount)
        #expect(unscopedMetrics.streamedBlobBytesRead == uncachedCount * bytesPerVector)
        #expect(unscopedElapsed < .seconds(2.0), "25k unscoped streaming search took \(unscopedElapsed)")

        // 2. Scoped search parity + minimal BLOB reads inside subA
        let fullScoped = await fullCacheStore.search(query: "Acme quarterly invoice", scopeDirectory: subA, limit: 10)
        await boundedStore.resetDebugVectorScanMetrics()
        let boundedScoped = await boundedStore.search(query: "Acme quarterly invoice", scopeDirectory: subA, limit: 10)
        let scopedMetrics = await boundedStore.debugVectorScanMetrics
        #expect(boundedScoped.count == 6)
        #expect(boundedScoped == fullScoped)
        #expect(scopedMetrics.cachedVectorsScored == 3)
        #expect(scopedMetrics.streamedBlobRowsRead == 3)

        // 3. findRelatedFiles parity for an unindexed target across 25,000 rows
        let unindexedTarget = subA.appendingPathComponent("unindexed_invoice_target.txt")
        try Data("Acme quarterly invoice reimbursement audit draft".utf8).write(to: unindexedTarget)
        let fullRelated = await fullCacheStore.findRelatedFiles(to: unindexedTarget, inDirectory: nil, limit: 10)
        await boundedStore.resetDebugVectorScanMetrics()
        let boundedRelated = await boundedStore.findRelatedFiles(to: unindexedTarget, inDirectory: nil, limit: 10)
        let relatedMetrics = await boundedStore.debugVectorScanMetrics
        #expect(!fullRelated.isEmpty)
        #expect(boundedRelated == fullRelated)
        #expect(relatedMetrics.scanPasses == 1)
        #expect(relatedMetrics.cachedVectorsScored == defaultCacheLimit)
        #expect(relatedMetrics.streamedBlobRowsRead == uncachedCount)
    }

    @Test("Batch privacy evaluator on 1,000 files with 20 path rules reduces syscalls and latency with exact parity")
    func batchPrivacyEvaluator1000Files20RulesBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootDir = dir.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        try Data("*.tmp\nsecret_draft_*.txt\n".utf8).write(to: rootDir.appendingPathComponent(".gotooignore"))

        var fileURLs: [URL] = []
        var fileSummaries: [FileContextSummary] = []
        fileURLs.reserveCapacity(1_000)
        fileSummaries.reserveCapacity(1_000)

        let subdirCount = 10
        let filesPerSubdir = 100
        for s in 0..<subdirCount {
            let sub = rootDir.appendingPathComponent("folder_\(s)", isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for f in 0..<filesPerSubdir {
                let url = sub.appendingPathComponent("document_\(s)_\(f).txt")
                try Data("sample".utf8).write(to: url)
                fileURLs.append(url)
                fileSummaries.append(
                    FileContextSummary(
                        path: url.path,
                        name: url.lastPathComponent,
                        isDirectory: false,
                        kind: "txt",
                        sizeBytes: 6,
                        modifiedAt: Date(),
                        ocrSnippet: nil
                    )
                )
            }
        }

        var settings = AISettings()
        settings.privacyMode = .strictLocal
        settings.providerPreference = .auto
        settings.indexedRoots = [rootDir.path]
        settings.setPathPermission(.allowCloud, forPath: rootDir.path)
        for r in 0..<19 {
            let siblingRuleDir = dir.appendingPathComponent("policy_rule_\(r)", isDirectory: true)
            try FileManager.default.createDirectory(at: siblingRuleDir, withIntermediateDirectories: true)
            settings.setPathPermission(r % 2 == 0 ? .localOnly : .allowCloud, forPath: siblingRuleDir.path)
        }
        #expect(settings.pathPermissionRules.count == 20)

        // Baseline: uncached per-file evaluation mirroring the pre-batch O(N * R) + O(N * 32) behavior.
        let clock = ContinuousClock()
        var baselineAllowed = true
        let baselineElapsed = clock.measure {
            for url in fileURLs {
                let detail = PrivacyGuard.effectivePathPermissionDetail(for: url, settings: settings)
                let ignore = PrivacyGuard.loadGotooIgnore(around: url.deletingLastPathComponent())
                let sensitive = PrivacyGuard.isSensitive(
                    url: url,
                    customPatterns: settings.customIgnorePatterns,
                    ignorePatterns: ignore
                )
                if sensitive || detail.permission != .allowCloud {
                    baselineAllowed = false
                }
            }
        }

        // Batch context: pre-canonicalized rules + memoized file canonicalization and .gotooignore reads.
        var batchMetrics = PrivacyGuard.BatchEvaluationContext.Metrics()
        var batchHasAllow = false
        var batchEvaluation: PrivacyGuard.CloudAccessEvaluation = .blockedByGlobalLocalOnly
        let batchElapsed = clock.measure {
            var context = PrivacyGuard.BatchEvaluationContext(settings: settings)
            batchHasAllow = context.hasAllowCloudPathRule(matching: fileURLs)
            batchEvaluation = context.cloudAccessEvaluation(for: fileURLs)
            batchMetrics = context.metrics
        }

        #expect(baselineAllowed == true)
        #expect(batchHasAllow == true)
        #expect(batchEvaluation == .allowed)
        #expect(batchMetrics.ruleCanonicalizations == 20)
        #expect(batchMetrics.fileCanonicalizations == 1_000)
        #expect(batchMetrics.hasAllowCloudPathRuleEvaluations == 1)
        #expect(batchMetrics.cloudAccessEvaluations == 1)
        // Unique directories visited: 10 subdirs + shared ancestors across lexical & canonical paths, far fewer than 1,000 * depth.
        #expect(batchMetrics.gotooIgnoreDirectoryReads <= 2 * (subdirCount + 32))
        #expect(batchElapsed < baselineElapsed, "Expected batch (\(batchElapsed)) to be faster than baseline (\(baselineElapsed))")

        // Verify AIProviderRouter shares one request-scoped evaluation across buildProviders + recordPreChainSkips + chain.
        let router = AIProviderRouter()
        let planRun = await router.planOrganizationWithMetrics(
            request: AIPlanningRequest(intent: "整理文档", targetDirectory: rootDir, files: fileSummaries),
            settings: settings,
            cloudAPIKey: nil
        )
        #expect(planRun.metrics.ruleCanonicalizations == 20)
        #expect(planRun.metrics.hasAllowCloudPathRuleEvaluations == 1)
        #expect(planRun.metrics.cloudAccessEvaluations <= 1)

        let renameRun = await router.suggestRenamesWithMetrics(
            files: fileSummaries,
            pattern: "{name}",
            settings: settings,
            cloudAPIKey: nil
        )
        #expect(renameRun.metrics.ruleCanonicalizations == 20)
        #expect(renameRun.metrics.hasAllowCloudPathRuleEvaluations == 1)
        #expect(renameRun.metrics.cloudAccessEvaluations <= 1)
    }

    // MARK: - 15. Deferred Disk Existence Checks After Top-K Sorting

    @Test("findSimilarImages defers disk existence checks until after top-K sort, filters deleted top-ranked hits, and stays O(limit)")
    func findSimilarImagesLazyDiskChecksParityAndDeletedTopK() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let templateDir = dir.appendingPathComponent("_Templates", isDirectory: true)
        let imagesDir = dir.appendingPathComponent("Images", isDirectory: true)
        try FileManager.default.createDirectory(at: templateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        let blobs = try makeSampleVisualPrintBlobs(in: templateDir)
        let sharedEmbedding = VectorMath.encodeFloat32(SemanticEmbedder.embed(text: "invoice screenshot acme 2026"))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("lazy-visual.sqlite"))
        var seededURLs: [URL] = []
        let targetURL = try seedVisualImage(
            in: db,
            directory: imagesDir,
            fileName: "target_query.png",
            printBlob: blobs[0],
            embeddingData: sharedEmbedding,
            inode: 1
        )

        try db.inTransaction {
            for i in 0..<120 {
                let url = try seedVisualImage(
                    in: db,
                    directory: imagesDir,
                    fileName: String(format: "img_%03d.png", i),
                    printBlob: blobs[0],
                    embeddingData: sharedEmbedding,
                    inode: Int64(i + 2)
                )
                seededURLs.append(url)
            }
        }

        let store = SemanticIndexStore(database: db)
        let limit = 8

        // 1. All candidates live: exact top-K tie-breaking and O(limit) disk checks (8 instead of 120)
        await store.resetDebugDiskExistenceCheckCount()
        let liveHits = await store.findSimilarImages(to: targetURL, scopeDirectory: imagesDir, limit: limit, maxDistance: 0.72)
        let liveChecks = await store.debugDiskExistenceCheckCount
        #expect(liveHits.count == limit)
        #expect(liveHits.map(\.fileName) == (0..<limit).map { String(format: "img_%03d.png", $0) })
        #expect(liveChecks == limit)

        // 2. Delete the top 5 ranked images on disk before pruning: post-sort loop must skip them and fill limit
        let deletedCount = 5
        for i in 0..<deletedCount {
            try FileManager.default.removeItem(at: seededURLs[i])
        }
        await store.resetDebugDiskExistenceCheckCount()
        let afterDeleteHits = await store.findSimilarImages(to: targetURL, scopeDirectory: imagesDir, limit: limit, maxDistance: 0.72)
        let afterDeleteChecks = await store.debugDiskExistenceCheckCount
        #expect(afterDeleteHits.count == limit)
        #expect(afterDeleteHits.map(\.fileName) == (deletedCount..<(deletedCount + limit)).map { String(format: "img_%03d.png", $0) })
        #expect(afterDeleteChecks == deletedCount + limit)

        // 3. Exact parity with pruned index
        await store.pruneMissingFiles(in: imagesDir, recursive: true)
        let prunedHits = await store.findSimilarImages(to: targetURL, scopeDirectory: imagesDir, limit: limit, maxDistance: 0.72)
        #expect(prunedHits == afterDeleteHits)

        // 4. Unscoped large visual index (600+ rows): O(limit) existence checks and fast latency
        let bulkDir = dir.appendingPathComponent("BulkImages", isDirectory: true)
        try FileManager.default.createDirectory(at: bulkDir, withIntermediateDirectories: true)
        try db.inTransaction {
            for i in 0..<500 {
                _ = try seedVisualImage(
                    in: db,
                    directory: bulkDir,
                    fileName: String(format: "bulk_%04d.png", i),
                    printBlob: blobs[0],
                    embeddingData: sharedEmbedding,
                    inode: Int64(1_000 + i)
                )
            }
        }
        // Warm cache
        _ = await store.findSimilarImages(to: targetURL, scopeDirectory: nil, limit: 24, maxDistance: 0.72)
        await store.resetDebugDiskExistenceCheckCount()
        let clock = ContinuousClock()
        var unscopedHits: [SearchHit] = []
        let unscopedElapsed = await clock.measure {
            unscopedHits = await store.findSimilarImages(to: targetURL, scopeDirectory: nil, limit: 24, maxDistance: 0.72)
        }
        let unscopedChecks = await store.debugDiskExistenceCheckCount
        #expect(unscopedHits.count == 24)
        #expect(unscopedChecks == 24)
        #expect(unscopedElapsed < .seconds(2.0), "Unscoped findSimilarImages took \(unscopedElapsed)")
    }

    @Test("findRelatedFiles defers disk existence checks until after top-K sort, filters deleted top-ranked edges, and reuses verified visual hits")
    func findRelatedFilesLazyDiskChecksParityDeletedTopKAndVisualReuse() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Docs", isDirectory: true)
        let templateDir = dir.appendingPathComponent("_Templates", isDirectory: true)
        let imagesDir = dir.appendingPathComponent("Images", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: templateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("lazy-related.sqlite"))
        let docVec = SemanticEmbedder.embed(text: "quarterly finance invoice audit report 2026")
        let docBlob = VectorMath.encodeFloat32(docVec)
        let stdDocsDir = docsDir.standardizedFileURL

        let targetDocURL = stdDocsDir.appendingPathComponent("target_finance.txt").standardizedFileURL
        try Data("target".utf8).write(to: targetDocURL)

        let totalDocs = 600
        var docURLs: [URL] = []
        docURLs.reserveCapacity(totalDocs)

        try db.inTransaction {
            let targetID = try db.execute(
                """
                INSERT INTO indexed_files
                (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
                VALUES (?, 1, ?, 'target_finance.txt', 'txt', 6, 10000.0, 10000.0, NULL, 'doc', NULL, 'target', 1.0);
                """,
                bindings: [.text(targetDocURL.path), .text(stdDocsDir.path)]
            )
            try db.execute(
                "INSERT INTO file_embeddings (file_id, chunk_index, model_id, dim, vector_blob) VALUES (?, 0, ?, ?, ?);",
                bindings: [.int(targetID), .text(SemanticEmbedder.modelID), .int(Int64(SemanticEmbedder.dimension)), .blob(docBlob)]
            )

            for i in 0..<totalDocs {
                let fileName = String(format: "doc_%04d.txt", i)
                let fileURL = stdDocsDir.appendingPathComponent(fileName).standardizedFileURL
                try Data("doc".utf8).write(to: fileURL)
                docURLs.append(fileURL)
                let mtime = Double(i + 1)
                let fileID = try db.execute(
                    """
                    INSERT INTO indexed_files
                    (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
                    VALUES (?, ?, ?, ?, 'txt', 3, ?, ?, NULL, 'doc', NULL, 'doc', 1.0);
                    """,
                    bindings: [
                        .text(fileURL.path),
                        .int(Int64(i + 2)),
                        .text(stdDocsDir.path),
                        .text(fileName),
                        .double(mtime),
                        .double(mtime),
                    ]
                )
                try db.execute(
                    "INSERT INTO file_embeddings (file_id, chunk_index, model_id, dim, vector_blob) VALUES (?, 0, ?, ?, ?);",
                    bindings: [.int(fileID), .text(SemanticEmbedder.modelID), .int(Int64(SemanticEmbedder.dimension)), .blob(docBlob)]
                )
            }
        }

        // Bounded embedding cache exercises both cached and streamed uncached vector paths
        let store = SemanticIndexStore(database: db, maxCachedEmbeddings: 200)
        let limit = 8

        // 1. All 600 candidates above 0.22 affinity: exact top-K order and only O(limit) disk checks
        await store.resetDebugDiskExistenceCheckCount()
        let clock = ContinuousClock()
        var liveEdges: [RelationEdge] = []
        let relatedElapsed = await clock.measure {
            liveEdges = await store.findRelatedFiles(to: targetDocURL, inDirectory: docsDir, limit: limit)
        }
        let liveChecks = await store.debugDiskExistenceCheckCount
        #expect(liveEdges.count == limit)
        #expect(liveEdges.map(\.targetName) == (0..<limit).map { String(format: "doc_%04d.txt", $0) })
        #expect(liveChecks == limit)
        #expect(relatedElapsed < .seconds(2.0), "findRelatedFiles over 600 matching rows took \(relatedElapsed)")

        // 2. Delete top 4 candidates on disk before pruning: post-sort loop skips them and fills limit
        let deletedCount = 4
        for i in 0..<deletedCount {
            try FileManager.default.removeItem(at: docURLs[i])
        }
        await store.resetDebugDiskExistenceCheckCount()
        let afterDeleteEdges = await store.findRelatedFiles(to: targetDocURL, inDirectory: docsDir, limit: limit)
        let afterDeleteChecks = await store.debugDiskExistenceCheckCount
        #expect(afterDeleteEdges.count == limit)
        #expect(afterDeleteEdges.map(\.targetName) == (deletedCount..<(deletedCount + limit)).map { String(format: "doc_%04d.txt", $0) })
        #expect(afterDeleteChecks == deletedCount + limit)

        // 3. Exact parity against pruned index
        await store.pruneMissingFiles(in: docsDir, recursive: true)
        let prunedEdges = await store.findRelatedFiles(to: targetDocURL, inDirectory: docsDir, limit: limit)
        #expect(prunedEdges == afterDeleteEdges)

        // 4. Image target reuses already-verified visual hits without redundant stat calls
        let blobs = try makeSampleVisualPrintBlobs(in: templateDir)
        let imgEmbedding = VectorMath.encodeFloat32(SemanticEmbedder.embed(text: "visual design invoice mockup"))
        let targetImgURL = try seedVisualImage(
            in: db,
            directory: imagesDir,
            fileName: "target_visual.png",
            printBlob: blobs[0],
            embeddingData: imgEmbedding,
            inode: 2_000
        )
        try db.inTransaction {
            for i in 0..<40 {
                _ = try seedVisualImage(
                    in: db,
                    directory: imagesDir,
                    fileName: String(format: "vis_%03d.png", i),
                    printBlob: blobs[0],
                    embeddingData: imgEmbedding,
                    inode: Int64(2_001 + i)
                )
            }
        }
        let imgStore = SemanticIndexStore(database: db)
        await imgStore.resetDebugDiskExistenceCheckCount()
        let imgEdges = await imgStore.findRelatedFiles(to: targetImgURL, inDirectory: imagesDir, limit: 8)
        let imgChecks = await imgStore.debugDiskExistenceCheckCount
        #expect(imgEdges.count == 8)
        // 6 verified in findSimilarImages + 2 additional semantic hits = 8 total (no re-stat of visual hits)
        #expect(imgChecks == 8)
    }

    // MARK: - 13. Batched indexedInfoMap Lookups, Deduplication, Chunking & Multi-Folder Benchmark

    @Test("indexedInfoMap batches multi-folder lookups in 500-item chunks, deduplicates paths, and excludes unrequested siblings")
    func indexedInfoMapBatchedChunkedLookupAndMultiFolderBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("indexed-info-map-batch.sqlite"))
        let store = SemanticIndexStore(database: db)

        // 1. Empty input returns immediately without touching SQLite
        db.resetDebugQueryCount()
        let emptyResult = await store.indexedInfoMap(for: [])
        #expect(emptyResult.isEmpty)
        #expect(db.debugQueryCount == 0)

        // 2. Seed 25 directories x 20 files = 500 rows (2 requested + 18 siblings per folder)
        let folderCount = 25
        let filesPerFolder = 20
        var requestedPaths: [String] = []
        requestedPaths.reserveCapacity(folderCount * 2)
        var allSeededPaths: [String] = []
        allSeededPaths.reserveCapacity(folderCount * filesPerFolder)
        var expectedByPath: [String: (kind: String, ocr: String?, brief: String?)] = [:]
        expectedByPath.reserveCapacity(folderCount * filesPerFolder)

        let longOCR = String(repeating: "INVOICE ACME REIMBURSEMENT CONTRACT 2026 ", count: 30)
        try db.inTransaction {
            var nextInode: Int64 = 10_000
            for folderIdx in 0..<folderCount {
                let parentPath = dir.appendingPathComponent("folder_\(folderIdx)", isDirectory: true).standardizedFileURL.path
                for fileIdx in 0..<filesPerFolder {
                    let fileName = String(format: "file_%02d_%02d.txt", folderIdx, fileIdx)
                    let fullPath = "\(parentPath)/\(fileName)"
                    let kind = (fileIdx % 3 == 0) ? "pdf" : ((fileIdx % 3 == 1) ? "image" : "doc")
                    let ocr: String? = (fileIdx == 0) ? "\(longOCR)f\(folderIdx)" : ((fileIdx == 1) ? nil : "sibling_ocr_\(folderIdx)_\(fileIdx)")
                    let brief: String? = (fileIdx == 1) ? nil : "brief_\(folderIdx)_\(fileIdx)"
                    try db.execute(
                        """
                        INSERT INTO indexed_files
                        (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
                        VALUES (?, ?, ?, ?, 'txt', 128, 1700000000.0, 1700000000.0, NULL, ?, ?, ?, 1700000000.0);
                        """,
                        bindings: [
                            .text(fullPath),
                            .int(nextInode),
                            .text(parentPath),
                            .text(fileName),
                            .text(kind),
                            ocr.map { .text($0) } ?? .null,
                            brief.map { .text($0) } ?? .null,
                        ]
                    )
                    nextInode += 1
                    allSeededPaths.append(fullPath)
                    expectedByPath[fullPath] = (kind: kind, ocr: ocr, brief: brief)
                    if fileIdx < 2 {
                        requestedPaths.append(fullPath)
                    }
                }
            }
        }

        // 3. 50 paths across 25 populated directories: 1 SQLite query, exact key filtering (no sibling leakage)
        db.resetDebugQueryCount()
        let multiFolderInfo = await store.indexedInfoMap(for: requestedPaths)
        #expect(db.debugQueryCount == 1)
        #expect(multiFolderInfo.count == 50)
        #expect(Set(multiFolderInfo.keys) == Set(requestedPaths))
        for path in requestedPaths {
            let actual = try #require(multiFolderInfo[path])
            let expected = try #require(expectedByPath[path])
            #expect(actual.kind == expected.kind)
            #expect(actual.ocr == expected.ocr)
            #expect(actual.brief == expected.brief)
        }

        // 4. Deduplication: 500 unique paths repeated twice (1000 inputs) still execute 1 query
        let duplicated500 = allSeededPaths + allSeededPaths
        db.resetDebugQueryCount()
        let dedupInfo = await store.indexedInfoMap(for: duplicated500)
        #expect(db.debugQueryCount == 1)
        #expect(dedupInfo.count == 500)
        #expect(Set(dedupInfo.keys) == Set(allSeededPaths))

        // 5. Unindexed paths are omitted cleanly; 501 unique paths execute ceil(501 / 500) == 2 queries
        let unindexedPath = dir.appendingPathComponent("missing/not_indexed.txt").standardizedFileURL.path
        db.resetDebugQueryCount()
        let boundary501Info = await store.indexedInfoMap(for: allSeededPaths + [unindexedPath])
        #expect(db.debugQueryCount == 2)
        #expect(boundary501Info.count == 500)
        #expect(boundary501Info[unindexedPath] == nil)

        // 6. Seed 50 more indexed rows (total 550 unique paths) to verify >500-item chunking returns all matching rows
        var extraPaths: [String] = []
        extraPaths.reserveCapacity(50)
        try db.inTransaction {
            for extraIdx in 0..<50 {
                let parentPath = dir.appendingPathComponent("extra_\(extraIdx)", isDirectory: true).standardizedFileURL.path
                let fileName = String(format: "extra_%02d.txt", extraIdx)
                let fullPath = "\(parentPath)/\(fileName)"
                let ocr = "extra_ocr_\(extraIdx)"
                let brief = "extra_brief_\(extraIdx)"
                try db.execute(
                    """
                    INSERT INTO indexed_files
                    (path, inode, parent_path, file_name, ext, size_bytes, modified_at, ctime, content_hash, kind, ocr_text, summary_brief, indexed_at)
                    VALUES (?, ?, ?, ?, 'txt', 64, 1700000001.0, 1700000001.0, NULL, 'doc', ?, ?, 1700000001.0);
                    """,
                    bindings: [
                        .text(fullPath),
                        .int(Int64(20_000 + extraIdx)),
                        .text(parentPath),
                        .text(fileName),
                        .text(ocr),
                        .text(brief),
                    ]
                )
                extraPaths.append(fullPath)
                expectedByPath[fullPath] = (kind: "doc", ocr: ocr, brief: brief)
            }
        }

        let all550Paths = allSeededPaths + extraPaths
        db.resetDebugQueryCount()
        let chunked550Info = await store.indexedInfoMap(for: all550Paths + [unindexedPath, all550Paths[0]])
        #expect(db.debugQueryCount == 2)
        #expect(chunked550Info.count == 550)
        #expect(chunked550Info[unindexedPath] == nil)
        for path in extraPaths {
            let actual = try #require(chunked550Info[path])
            let expected = try #require(expectedByPath[path])
            #expect(actual.kind == expected.kind)
            #expect(actual.ocr == expected.ocr)
            #expect(actual.brief == expected.brief)
        }

        // 7. Verify SQLite uses the unique index on indexed_files.path for WHERE path IN (...)
        let planDetails = try db.query(
            "EXPLAIN QUERY PLAN SELECT path, kind, ocr_text, summary_brief FROM indexed_files WHERE path IN (?, ?);",
            bindings: [.text(requestedPaths[0]), .text(requestedPaths[1])]
        ) { $0.text(3) ?? "" }
        let usesPathUniqueIndex = planDetails.contains { $0.contains("sqlite_autoindex_indexed_files_1") }
        #expect(usesPathUniqueIndex, "Unexpected query plan for indexedInfoMap: \(planDetails)")

        // 8. Multi-folder benchmark: batched indexedInfoMap vs legacy per-parent WHERE parent_path = ? scan
        let clock = ContinuousClock()
        db.resetDebugQueryCount()
        var legacyRows = 0
        var legacyMap: [String: (kind: String, ocr: String?, brief: String?)] = [:]
        let legacyDuration = try clock.measure {
            let parents = Set(requestedPaths.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path })
            for parent in parents {
                let rows = try db.query(
                    "SELECT path, kind, ocr_text, summary_brief FROM indexed_files WHERE parent_path = ?;",
                    bindings: [.text(parent)]
                ) { row in
                    (path: row.text(0) ?? "", kind: row.text(1) ?? "", ocr: row.text(2), brief: row.text(3))
                }
                legacyRows += rows.count
                for r in rows {
                    legacyMap[r.path] = (r.kind, r.ocr, r.brief)
                }
            }
        }
        let legacyQueryCount = db.debugQueryCount

        db.resetDebugQueryCount()
        var batchedMap: [String: (kind: String, ocr: String?, brief: String?)] = [:]
        let batchedDuration = await clock.measure {
            batchedMap = await store.indexedInfoMap(for: requestedPaths)
        }
        let batchedQueryCount = db.debugQueryCount

        #expect(legacyQueryCount == folderCount)
        #expect(batchedQueryCount == 1)
        #expect(legacyRows == folderCount * filesPerFolder)
        #expect(batchedMap.count == requestedPaths.count)
        #expect(batchedMap.count < legacyRows)
        #expect(batchedDuration < .seconds(2.0), "Batched indexedInfoMap took \(batchedDuration) vs legacy \(legacyDuration)")
        for path in requestedPaths {
            let batched = try #require(batchedMap[path])
            let legacy = try #require(legacyMap[path])
            #expect(batched.kind == legacy.kind)
            #expect(batched.ocr == legacy.ocr)
            #expect(batched.brief == legacy.brief)
        }
    }

    // MARK: - 13. AutoInboxEngine Persistent Non-Match Cache, Invalidation, Pruning & Bounded Concurrency

    @Test("AutoInboxEngine caches non-match content verdicts, skips unchanged files on re-evaluation, invalidates on updates, and prunes stale rows")
    func autoInboxNonMatchCacheLifecycleAndBenchmark() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("DownloadsCache", isDirectory: true)
        let destDir = dir.appendingPathComponent("SortedInvoices", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let nonMatchCount = 50
        var nonMatchURLs: [URL] = []
        nonMatchURLs.reserveCapacity(nonMatchCount)
        for i in 0..<nonMatchCount {
            let fileURL = watchDir.appendingPathComponent("note_\(i).txt")
            let body = i == 7 ? "quarterly budget summary number \(i)" : "routine memo number \(i)"
            try Data(body.utf8).write(to: fileURL)
            nonMatchURLs.append(fileURL)
        }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox-non-match-cache.sqlite"))
        let engine = AutoInboxEngine(database: db)

        // Verify cache schema stores no raw extracted text or OCR columns
        let cacheColumns = try db.query("PRAGMA table_info(auto_inbox_non_match_cache);") { $0.text(1) ?? "" }
        #expect(!cacheColumns.isEmpty)
        let storesSensitiveText = cacheColumns.contains { col in
            col.contains("text") || col.contains("ocr") || col.contains("content")
        }
        #expect(!storesSensitiveText, "Cache schema must not store raw extracted text or OCR output: \(cacheColumns)")

        let rule = WatchRule(
            name: "Invoice Content Rule",
            naturalPrompt: "move invoice text files",
            watchDirectory: watchDir.path,
            ast: WatchRuleAST(
                extensions: ["txt"],
                contentKeywords: ["invoice"],
                actionKind: .moveToFolder,
                destinationTemplate: destDir.path
            ),
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule)

        // Pass 1: all 50 non-matching files are extracted and cached
        let beforePass1 = ContentExtractor.totalCompletedExtractionsForTesting()
        let pass1 = await engine.evaluateRule(rule)
        let pass1Extractions = ContentExtractor.totalCompletedExtractionsForTesting() - beforePass1
        #expect(pass1.queued.isEmpty)
        #expect(pass1.autoPlans.isEmpty)
        #expect(pass1Extractions == nonMatchCount)

        let cachedAfterPass1 =
            try db.query(
                "SELECT COUNT(*) FROM auto_inbox_non_match_cache WHERE rule_id = ?;",
                bindings: [.text(rule.id.uuidString)]
            ) { Int($0.int(0)) }.first ?? -1
        #expect(cachedAfterPass1 == nonMatchCount)

        // Pass 2: add 1 new matching file -> only the 1 new file invokes ContentExtractor.extractAsync
        let newMatchURL = watchDir.appendingPathComponent("new_receipt.txt")
        try Data("monthly invoice total $420".utf8).write(to: newMatchURL)

        let clock = ContinuousClock()
        let beforePass2 = ContentExtractor.totalCompletedExtractionsForTesting()
        var pass2: (queued: [PendingInboxItem], autoPlans: [AIActionPlan]) = ([], [])
        let pass2Elapsed = await clock.measure {
            pass2 = await engine.evaluateRule(rule)
        }
        let pass2Extractions = ContentExtractor.totalCompletedExtractionsForTesting() - beforePass2
        #expect(pass2.queued.count == 1)
        #expect(pass2.queued.first?.matchedURL.lastPathComponent == newMatchURL.lastPathComponent)
        #expect(pass2Extractions == 1)
        #expect(pass2Elapsed < .seconds(1.0), "Steady-state re-evaluation took \(pass2Elapsed)")

        // Pass 3: modifying a cached non-matching file invalidates its cache entry and matches
        let modifiedURL = nonMatchURLs[0]
        try Data("updated document containing invoice #9901".utf8).write(to: modifiedURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)],
            ofItemAtPath: modifiedURL.path
        )

        let beforePass3 = ContentExtractor.totalCompletedExtractionsForTesting()
        let pass3 = await engine.evaluateRule(rule)
        let pass3Extractions = ContentExtractor.totalCompletedExtractionsForTesting() - beforePass3
        #expect(pass3.queued.count == 1)
        #expect(pass3.queued.first?.matchedURL.lastPathComponent == modifiedURL.lastPathComponent)
        #expect(pass3Extractions == 1)

        let cachedAfterPass3 =
            try db.query(
                "SELECT COUNT(*) FROM auto_inbox_non_match_cache WHERE rule_id = ?;",
                bindings: [.text(rule.id.uuidString)]
            ) { Int($0.int(0)) }.first ?? -1
        #expect(cachedAfterPass3 == nonMatchCount - 1)

        // Pass 4: editing rule contentKeywords invalidates cached non-matches and catches new matches
        var updatedRule = rule
        updatedRule.ast.contentKeywords = ["invoice", "quarterly"]
        try engine.saveRule(updatedRule)

        let cachedImmediatelyAfterRuleEdit =
            try db.query(
                "SELECT COUNT(*) FROM auto_inbox_non_match_cache WHERE rule_id = ?;",
                bindings: [.text(rule.id.uuidString)]
            ) { Int($0.int(0)) }.first ?? -1
        #expect(cachedImmediatelyAfterRuleEdit == 0)

        let beforePass4 = ContentExtractor.totalCompletedExtractionsForTesting()
        let pass4 = await engine.evaluateRule(updatedRule)
        let pass4Extractions = ContentExtractor.totalCompletedExtractionsForTesting() - beforePass4
        #expect(pass4.queued.count == 1)
        #expect(pass4.queued.first?.matchedURL.lastPathComponent == nonMatchURLs[7].lastPathComponent)
        #expect(pass4Extractions == nonMatchCount - 1)

        // Pass 5: removing files from disk prunes their stale cache rows without extra extractions
        for idx in 1...5 {
            try FileManager.default.removeItem(at: nonMatchURLs[idx])
        }
        let beforePass5 = ContentExtractor.totalCompletedExtractionsForTesting()
        let pass5 = await engine.evaluateRule(updatedRule)
        let pass5Extractions = ContentExtractor.totalCompletedExtractionsForTesting() - beforePass5
        #expect(pass5.queued.isEmpty)
        #expect(pass5Extractions == 0)

        let cachedAfterPrune =
            try db.query(
                "SELECT COUNT(*) FROM auto_inbox_non_match_cache WHERE rule_id = ?;",
                bindings: [.text(rule.id.uuidString)]
            ) { Int($0.int(0)) }.first ?? -1
        #expect(cachedAfterPrune == nonMatchCount - 7)

        // minAgeDays + contentKeywords: young files rejected during metadata check must not be cached
        let ageWatchDir = dir.appendingPathComponent("AgeWatch", isDirectory: true)
        try FileManager.default.createDirectory(at: ageWatchDir, withIntermediateDirectories: true)
        let youngFile = ageWatchDir.appendingPathComponent("recent_doc.txt")
        try Data("invoice ready after age threshold".utf8).write(to: youngFile)

        let ageRule = WatchRule(
            name: "Aged Invoice Rule",
            naturalPrompt: "move old invoice files",
            watchDirectory: ageWatchDir.path,
            ast: WatchRuleAST(
                extensions: ["txt"],
                contentKeywords: ["invoice"],
                minAgeDays: 7,
                actionKind: .moveToFolder,
                destinationTemplate: destDir.path
            ),
            executionMode: .reviewFirst
        )
        try engine.saveRule(ageRule)

        let beforeAgePass1 = ContentExtractor.totalCompletedExtractionsForTesting()
        let agePass1 = await engine.evaluateRule(ageRule)
        let agePass1Extractions = ContentExtractor.totalCompletedExtractionsForTesting() - beforeAgePass1
        #expect(agePass1.queued.isEmpty)
        #expect(agePass1Extractions == 0)

        let cachedForAgeRule =
            try db.query(
                "SELECT COUNT(*) FROM auto_inbox_non_match_cache WHERE rule_id = ?;",
                bindings: [.text(ageRule.id.uuidString)]
            ) { Int($0.int(0)) }.first ?? -1
        #expect(cachedForAgeRule == 0)

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-10 * 86400)],
            ofItemAtPath: youngFile.path
        )
        let beforeAgePass2 = ContentExtractor.totalCompletedExtractionsForTesting()
        let agePass2 = await engine.evaluateRule(ageRule)
        let agePass2Extractions = ContentExtractor.totalCompletedExtractionsForTesting() - beforeAgePass2
        #expect(agePass2.queued.count == 1)
        #expect(agePass2Extractions == 1)

        // Deleting a rule removes all of its cached non-match rows
        try engine.deleteRule(id: rule.id)
        let cachedAfterDeleteRule =
            try db.query(
                "SELECT COUNT(*) FROM auto_inbox_non_match_cache WHERE rule_id = ?;",
                bindings: [.text(rule.id.uuidString)]
            ) { Int($0.int(0)) }.first ?? -1
        #expect(cachedAfterDeleteRule == 0)
    }

    @Test("AutoInboxEngine extracts uncached content files with bounded concurrency matching ContentExtractor.maxConcurrentExtractions")
    func autoInboxBoundedConcurrentContentExtraction() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("ConcurrentWatch", isDirectory: true)
        let destDir = dir.appendingPathComponent("ConcurrentSorted", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let fileCount = 8
        for i in 0..<fileCount {
            try Data("plain content \(i)".utf8).write(to: watchDir.appendingPathComponent("doc_\(i).txt"))
        }

        actor ConcurrencyProbe {
            var active = 0
            var peak = 0
            var total = 0

            func begin() {
                active += 1
                total += 1
                if active > peak {
                    peak = active
                }
            }

            func end() {
                active = max(0, active - 1)
            }

            func snapshot() -> (peak: Int, total: Int) {
                (peak: peak, total: total)
            }
        }

        let probe = ConcurrencyProbe()
        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox-concurrency.sqlite"))
        let engine = AutoInboxEngine(database: db) { _ in
            await probe.begin()
            try? await Task.sleep(for: .milliseconds(35))
            await probe.end()
            return ExtractedContent(
                kind: "document",
                text: "non matching body",
                ocrText: nil,
                finderComment: "",
                tagNames: [],
                visualPrintData: nil,
                pixelWidth: 0,
                pixelHeight: 0
            )
        }

        let rule = WatchRule(
            name: "Bounded Concurrency Rule",
            naturalPrompt: "match invoice body",
            watchDirectory: watchDir.path,
            ast: WatchRuleAST(
                extensions: ["txt"],
                contentKeywords: ["invoice"],
                actionKind: .moveToFolder,
                destinationTemplate: destDir.path
            ),
            executionMode: .reviewFirst
        )
        try engine.saveRule(rule)

        let pass1 = await engine.evaluateRule(rule)
        #expect(pass1.queued.isEmpty)
        let statsAfterPass1 = await probe.snapshot()
        #expect(statsAfterPass1.total == fileCount)
        #expect(statsAfterPass1.peak <= ContentExtractor.maxConcurrentExtractions)
        if ContentExtractor.maxConcurrentExtractions > 1 {
            #expect(statsAfterPass1.peak == ContentExtractor.maxConcurrentExtractions)
        }

        // Second pass skips all 8 cached non-matching files
        let pass2 = await engine.evaluateRule(rule)
        #expect(pass2.queued.isEmpty)
        let statsAfterPass2 = await probe.snapshot()
        #expect(statsAfterPass2.total == fileCount)
    }

    // MARK: - 18. MCPServerBridge Request-Scoped BatchEvaluationContext & Early-Exit Filtering

    @Test("MCPServerBridge gotoo_search_semantic exits early at limit without canonicalizing excess hits")
    func mcpServerBridgeSearchEarlyExitRegression() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootDir = dir.appendingPathComponent("Workspace", isDirectory: true)
        let docsDir = rootDir.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let totalFiles = 100
        for i in 0..<totalFiles {
            let fileURL = docsDir.appendingPathComponent(String(format: "early_exit_doc_%03d.txt", i))
            try Data("zephyr quarterly launch architecture report \(i)".utf8).write(to: fileURL)
        }

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mcp-early-exit.sqlite"))
        let store = SemanticIndexStore(database: db)

        var settings = AISettings()
        settings.indexedRoots = [rootDir.path]
        settings.setPathPermission(.allowCloud, forPath: rootDir.path)

        _ = await store.indexDirectory(rootDir, settings: settings, recursive: true, maxFiles: 200, respectAllowedRoots: false)

        let bridge = MCPServerBridge(
            indexStore: store,
            contextURL: dir.appendingPathComponent("workspace-context.json"),
            pendingPlansDir: dir.appendingPathComponent("PendingPlans", isDirectory: true),
            settings: settings
        )

        let limit = 10
        let run = await bridge.handleSemanticSearchWithMetrics(
            id: 101,
            args: [
                "query": "zephyr",
                "directory": rootDir.path,
                "limit": limit,
            ]
        )
        let resp = try #require(run.response)
        #expect(resp.contains(#""isError":false"#))
        #expect(resp.contains(#"\"count\":10"#))
        #expect(run.metrics.allowedRootCanonicalizations == 1)
        #expect(run.metrics.protectedSupportCanonicalizations <= 2)
        #expect(run.metrics.ruleCanonicalizations == 0)
        // Must stop after collecting `limit` valid hits (+1 for scopeURL) instead of eagerly filtering all 100 hits.
        #expect(run.metrics.fileCanonicalizations <= limit + 1)
    }

    @Test("MCPServerBridge reuses BatchEvaluationContext across deep search hits and multi-op file plans")
    func mcpServerBridgeBatchCachingSearchAndPlanRegression() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var allowedRootURLs: [URL] = []
        for r in 0..<5 {
            let root = dir.appendingPathComponent("AllowedRoot_\(r)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            allowedRootURLs.append(root)
        }
        let primaryRoot = allowedRootURLs[0]
        let outsideDir = dir.appendingPathComponent("OutsideRoot", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        try "ignored_secret_*.txt\n".write(
            to: primaryRoot.appendingPathComponent(".gotooignore"),
            atomically: true,
            encoding: .utf8
        )

        let subdirCount = 5
        let filesPerSubdir = 22
        var nestedSubdirs: [URL] = []
        var validFiles: [URL] = []
        for s in 0..<subdirCount {
            let deepDir =
                primaryRoot
                .appendingPathComponent("l1/l2/l3/l4/l5/l6/l7/bucket_\(s)", isDirectory: true)
            try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)
            nestedSubdirs.append(deepDir)
            for f in 0..<filesPerSubdir {
                let fileURL = deepDir.appendingPathComponent(String(format: "deep_doc_%02d_%02d.txt", s, f))
                try Data("nebula finance roadmap summary bucket \(s) item \(f)".utf8).write(to: fileURL)
                validFiles.append(fileURL)
            }
        }

        let ignoredFile = nestedSubdirs[0].appendingPathComponent("ignored_secret_file.txt")
        try Data("ignored".utf8).write(to: ignoredFile)
        let outsideFile = outsideDir.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outsideFile)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mcp-batch-cache.sqlite"))
        let store = SemanticIndexStore(database: db)

        var settings = AISettings()
        settings.indexedRoots = allowedRootURLs.map(\.path)
        for root in allowedRootURLs {
            settings.setPathPermission(.allowCloud, forPath: root.path)
        }

        _ = await store.indexDirectory(primaryRoot, settings: settings, recursive: true, maxFiles: 200, respectAllowedRoots: false)

        let bridge = MCPServerBridge(
            indexStore: store,
            contextURL: dir.appendingPathComponent("workspace-context.json"),
            pendingPlansDir: dir.appendingPathComponent("PendingPlans", isDirectory: true),
            settings: settings
        )

        // 1. Semantic search across 100+ hits in 5 deep subdirectories with 5 allowed roots
        let searchRun = await bridge.handleSemanticSearchWithMetrics(
            id: 201,
            args: [
                "query": "nebula",
                "limit": 100,
            ]
        )
        let searchResp = try #require(searchRun.response)
        #expect(searchResp.contains(#""isError":false"#))
        #expect(searchResp.contains(#"\"count\":100"#))
        #expect(searchRun.metrics.allowedRootCanonicalizations == 5)
        #expect(searchRun.metrics.protectedSupportCanonicalizations <= 2)
        #expect(searchRun.metrics.gotooIgnoreDirectoryReads <= 2 * (subdirCount + 32))
        #expect(searchRun.metrics.fileCanonicalizations <= 100)
        #expect(searchRun.metrics.ruleCanonicalizations == 0)

        // 2. Multi-operation file plan sharing one BatchEvaluationContext with PrivacyGuard.validatePlan
        var rawOps: [[String: Any]] = []
        var uniqueCheckedPaths = Set<String>()
        for i in 0..<25 {
            let src = validFiles[i]
            let dst = src.deletingLastPathComponent().appendingPathComponent("renamed_\(i).txt")
            rawOps.append([
                "kind": "rename",
                "source_path": src.path,
                "destination_path": dst.path,
                "rationale": "batch rename \(i)",
            ])
            uniqueCheckedPaths.insert(src.path)
            uniqueCheckedPaths.insert(dst.path)
        }
        rawOps.append([
            "kind": "moveToTrash",
            "source_path": ignoredFile.path,
            "rationale": "should be rejected as sensitive",
        ])
        uniqueCheckedPaths.insert(ignoredFile.path)
        rawOps.append([
            "kind": "moveToTrash",
            "source_path": outsideFile.path,
            "rationale": "should be rejected as out of scope",
        ])
        uniqueCheckedPaths.insert(outsideFile.path)

        let planRun = bridge.handleProposeFilePlanWithMetrics(
            id: 202,
            args: [
                "title": "Deep batch plan",
                "summary": "Verify shared BatchEvaluationContext",
                "operations": rawOps,
            ]
        )
        let planResp = try #require(planRun.response)
        #expect(planResp.contains(#""isError":false"#))
        #expect(planResp.contains(#"\"accepted_operations\":25"#))
        #expect(planResp.contains(#"\"rejected_sensitive\":1"#))
        #expect(planResp.contains(#"\"rejected_out_of_scope\":1"#))
        #expect(planRun.metrics.allowedRootCanonicalizations == 5)
        #expect(planRun.metrics.protectedSupportCanonicalizations <= 2)
        #expect(planRun.metrics.gotooIgnoreDirectoryReads <= 2 * (subdirCount + 32))
        #expect(planRun.metrics.fileCanonicalizations <= uniqueCheckedPaths.count)
        #expect(planRun.metrics.ruleCanonicalizations == 0)
    }

    @Test("Benchmark: request-scoped BatchEvaluationContext with early exit outperforms uncached eager MCP filtering")
    func benchmarkMCPBatchContextWithEarlyExitVsUncachedBaseline() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        var allowedRootURLs: [URL] = []
        for r in 0..<5 {
            let root = dir.appendingPathComponent("BenchRoot_\(r)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            allowedRootURLs.append(root)
        }
        let primaryRoot = allowedRootURLs[0]
        try "ignored_*.tmp\n".write(
            to: primaryRoot.appendingPathComponent(".gotooignore"),
            atomically: true,
            encoding: .utf8
        )

        let subdirCount = 5
        let filesPerSubdir = 40
        var hitURLs: [URL] = []
        for s in 0..<subdirCount {
            let deepDir =
                primaryRoot
                .appendingPathComponent("d1/d2/d3/d4/d5/d6/d7/d8/shard_\(s)", isDirectory: true)
            try FileManager.default.createDirectory(at: deepDir, withIntermediateDirectories: true)
            for f in 0..<filesPerSubdir {
                let fileURL = deepDir.appendingPathComponent(String(format: "bench_hit_%02d_%02d.txt", s, f))
                try Data("aurora benchmark corpus document \(s) \(f)".utf8).write(to: fileURL)
                hitURLs.append(fileURL)
            }
        }
        #expect(hitURLs.count == 200)

        var settings = AISettings()
        settings.indexedRoots = allowedRootURLs.map(\.path)
        let limit = 20

        let clock = ContinuousClock()
        var baselineHits: [URL] = []
        let baselineElapsed = clock.measure {
            baselineHits = Array(
                hitURLs.filter { url in
                    PrivacyGuard.isWithinAllowedRoots(url, allowedRoots: allowedRootURLs)
                        && !MCPServerBridge.isProtectedByPrivacyOrIgnore(url, settings: settings)
                }.prefix(limit)
            )
        }

        var batchHits: [URL] = []
        var batchMetrics = PrivacyGuard.BatchEvaluationContext.Metrics()
        let batchElapsed = clock.measure {
            var context = PrivacyGuard.BatchEvaluationContext(
                settings: settings,
                allowedRoots: allowedRootURLs
            )
            var collected: [URL] = []
            collected.reserveCapacity(limit)
            for url in hitURLs {
                if context.isWithinAllowedRoots(url),
                    !context.isSensitive(url: url)
                {
                    collected.append(url)
                    if collected.count == limit {
                        break
                    }
                }
            }
            batchHits = collected
            batchMetrics = context.metrics
        }

        #expect(baselineHits == batchHits)
        #expect(batchHits.count == limit)
        #expect(batchMetrics.allowedRootCanonicalizations == 5)
        #expect(batchMetrics.protectedSupportCanonicalizations <= 2)
        #expect(batchMetrics.fileCanonicalizations == limit)
        #expect(batchMetrics.gotooIgnoreDirectoryReads <= 2 * (subdirCount + 32))
        #expect(batchMetrics.ruleCanonicalizations == 0)
        #expect(
            batchElapsed < baselineElapsed,
            "Expected batch+early-exit (\(batchElapsed)) to be faster than uncached eager baseline (\(baselineElapsed))"
        )
    }
}
