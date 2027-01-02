import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import GotooAI

@Suite("GotooAI Core Tests")
struct GotooAITests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gotoo-ai-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - M0: SQLite WAL/FTS5, PrivacyGuard, TransactionJournal Rollback

    @Test("SQLiteDatabase initializes WAL, FTS5, and schema cleanly")
    func sqliteDatabaseInitAndFTS5() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("test.sqlite")
        let db = try SQLiteDatabase(url: dbURL)

        let rowID = try db.execute(
            "INSERT INTO indexed_files (path, inode, parent_path, file_name, ext, size_bytes, modified_at, content_hash, kind, ocr_text, summary_brief, indexed_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
            bindings: [
                .text("/tmp/invoice_acme.pdf"), .int(1001), .text("/tmp"),
                .text("invoice_acme.pdf"), .text("pdf"), .int(4096),
                .double(Date().timeIntervalSince1970), .null, .text("pdf"),
                .text("Acme Corp Total $420"), .text("Acme 发票"), .double(Date().timeIntervalSince1970),
            ]
        )
        try db.execute(
            "INSERT INTO files_fts (rowid, file_name, path_tokens, extracted_text, finder_comment) VALUES (?, ?, ?, ?, ?);",
            bindings: [.int(rowID), .text("invoice_acme.pdf"), .text("tmp invoice acme"), .text("Acme Corp Total 420"), .text("")]
        )

        let hits = try db.query("SELECT rowid FROM files_fts WHERE files_fts MATCH 'Acme';") { $0.int(0) }
        #expect(hits == [rowID])
    }

    @Test("PrivacyGuard blocks credentials, .gotooignore, and flags conflicts")
    func privacyGuardAndValidation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let envFile = dir.appendingPathComponent(".env.production")
        let sshKey = dir.appendingPathComponent("id_rsa")
        let normalA = dir.appendingPathComponent("report.pdf")
        let existingConflict = dir.appendingPathComponent("existing.pdf")
        try Data("SECRET=1".utf8).write(to: envFile)
        try Data("PRIVATE".utf8).write(to: sshKey)
        try Data("REPORT".utf8).write(to: normalA)
        try Data("EXISTING".utf8).write(to: existingConflict)

        let ignoreFile = dir.appendingPathComponent(".gotooignore")
        try Data("draft_*.txt\n".utf8).write(to: ignoreFile)
        let draftFile = dir.appendingPathComponent("draft_notes.txt")
        try Data("draft".utf8).write(to: draftFile)

        #expect(PrivacyGuard.isSensitive(url: envFile))
        #expect(PrivacyGuard.isSensitive(url: sshKey))
        #expect(!PrivacyGuard.isSensitive(url: normalA))

        let loadedIgnore = PrivacyGuard.loadGotooIgnore(around: dir)
        #expect(PrivacyGuard.isSensitive(url: draftFile, ignorePatterns: loadedIgnore))

        var settings = AISettings()
        settings.indexedRoots = [dir.path]
        #expect(!PrivacyGuard.shouldIndex(url: envFile, settings: settings))
        #expect(!PrivacyGuard.shouldIndex(url: draftFile, settings: settings))
        #expect(PrivacyGuard.shouldIndex(url: normalA, settings: settings))

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "测试归档",
            summary: "校验敏感过滤与冲突检测",
            operations: [
                AIFileOperation(kind: .move, sourceURL: envFile, destinationURL: dir.appendingPathComponent("Archive/.env.production"), rationale: "应被拦截"),
                AIFileOperation(kind: .move, sourceURL: normalA, destinationURL: existingConflict, rationale: "冲突目标"),
            ]
        )
        let validated = PrivacyGuard.validatePlan(plan, settings: settings)
        #expect(validated.operations.count == 1)
        #expect(validated.operations[0].hasConflict)
        #expect(!validated.operations[0].isApproved)
    }

    @Test("TransactionJournal persists across reload and performs full rollback")
    func transactionJournalPersistenceAndRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("journal.sqlite")
        let srcFile = dir.appendingPathComponent("invoice.pdf")
        let archiveDir = dir.appendingPathComponent("Archive", isDirectory: true)
        let movedFile = archiveDir.appendingPathComponent("2026_invoice.pdf")
        try Data("invoice".utf8).write(to: srcFile)
        try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: srcFile, to: movedFile)

        let txID: UUID
        do {
            let db1 = try SQLiteDatabase(url: dbURL)
            let journal1 = TransactionJournal(database: db1)
            let rec = try journal1.recordTransaction(
                origin: PlanOrigin.intentOmnibar.displayTitle,
                title: "归档发票",
                ops: [
                    TransactionOpRecord(txID: UUID(), seq: 0, kind: .createDirectory, srcPath: nil, dstPath: archiveDir.path),
                    TransactionOpRecord(txID: UUID(), seq: 1, kind: .rename, srcPath: srcFile.path, dstPath: movedFile.path),
                ]
            )
            txID = rec.id
        }

        // Reopen DB from disk (simulating app restart) and roll back
        let db2 = try SQLiteDatabase(url: dbURL)
        let journal2 = TransactionJournal(database: db2)
        let list = try journal2.listTransactions()
        #expect(list.count == 1)
        #expect(list[0].operations.count == 2)

        switch journal2.rollback(transactionID: txID) {
        case .success: break
        case .failure(let err): Issue.record("Rollback failed: \(err.message)")
        }

        #expect(FileManager.default.fileExists(atPath: srcFile.path))
        #expect(!FileManager.default.fileExists(atPath: movedFile.path))
        #expect(!FileManager.default.fileExists(atPath: archiveDir.path))
        let after = try journal2.listTransactions()
        #expect(after.first?.status == .rolledBack)
    }

    // MARK: - M1: VectorMath, ContentExtractor (OCR / PDF / FeaturePrint), SemanticIndexStore

    private func renderTextPNG(text: String, to url: URL, backgroundColor: CGColor) throws {
        let w = 640
        let h = 240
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

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 44, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0),
        ]
        let attrStr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.textPosition = CGPoint(x: 40, y: 100)
        CTLineDraw(line, ctx)

        guard let img = ctx.makeImage(),
            let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw NSError(domain: "Test", code: 2)
        }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }

    @Test("VectorMath vDSP cosine similarity and cross-lingual semantic embedding")
    func vectorMathAndCrossLingualEmbedding() {
        let vInvoiceEN = SemanticEmbedder.embed(text: "Acme invoice PDF quote payment")
        let vInvoiceZH = SemanticEmbedder.embed(text: "发票 报价单 报销")
        let vCode = SemanticEmbedder.embed(text: "Swift actor MainWindowController NSSplitView")

        #expect(vInvoiceEN.count == SemanticEmbedder.dimension)
        #expect(abs(VectorMath.cosineSimilarity(vInvoiceEN, vInvoiceEN) - 1.0) < 0.001)
        #expect(VectorMath.cosineSimilarity(vInvoiceEN, vInvoiceZH) > VectorMath.cosineSimilarity(vInvoiceEN, vCode))

        let raw: [Float] = [3, 4]
        let norm = VectorMath.l2Normalize(raw)
        #expect(abs(norm[0] - 0.6) < 0.001)
        #expect(abs(norm[1] - 0.8) < 0.001)
        let roundTrip = VectorMath.decodeFloat32(VectorMath.encodeFloat32(norm))
        #expect(roundTrip.count == 2)
        #expect(abs(roundTrip[0] - 0.6) < 0.001)
    }

    @Test("ContentExtractor OCR, Vision FeaturePrint visual similarity, and PDF extraction")
    func contentExtractorOCRVisualAndPDF() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let imgA = dir.appendingPathComponent("capture_a.png")
        let imgB = dir.appendingPathComponent("capture_b.png")
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let blue = CGColor(red: 0.72, green: 0.85, blue: 1.0, alpha: 1)

        try renderTextPNG(text: "INVOICE ACME 2026", to: imgA, backgroundColor: white)
        try renderTextPNG(text: "INVOICE ACME 2026", to: imgB, backgroundColor: white)
        let imgC = dir.appendingPathComponent("capture_c.png")
        try renderTextPNG(text: "SWIFT RUNTIME KERNEL", to: imgC, backgroundColor: blue)

        let extA = ContentExtractor.extract(url: imgA, includeVision: true)
        let extB = ContentExtractor.extract(url: imgB, includeVision: true)
        let extC = ContentExtractor.extract(url: imgC, includeVision: true)

        #expect(extA.kind == "image")
        #expect(extA.pixelWidth == 640 && extA.pixelHeight == 240)
        #expect((extA.ocrText ?? "").uppercased().contains("ACME"))
        #expect(extA.visualPrintData != nil && extB.visualPrintData != nil && extC.visualPrintData != nil)

        if let pa = extA.visualPrintData, let pb = extB.visualPrintData, let pc = extC.visualPrintData,
            let distSame = ContentExtractor.visualDistance(printDataA: pa, printDataB: pb),
            let distDiff = ContentExtractor.visualDistance(printDataA: pa, printDataB: pc)
        {
            #expect(distSame < distDiff)
        } else {
            Issue.record("Missing FeaturePrint distance")
        }

        // PDF generation via PDFKit
        let pdfURL = dir.appendingPathComponent("quote.pdf")
        let pdfData = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 200)
        if let consumer = CGDataConsumer(data: pdfData as CFMutableData),
            let pdfCtx = CGContext(consumer: consumer, mediaBox: &box, nil)
        {
            pdfCtx.beginPDFPage(nil)
            let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
            let str = CFAttributedStringCreate(
                kCFAllocatorDefault, "Gotoo Architecture Proposal 2026" as CFString, [kCTFontAttributeName: font] as CFDictionary)!
            let line = CTLineCreateWithAttributedString(str)
            pdfCtx.textPosition = CGPoint(x: 24, y: 120)
            CTLineDraw(line, pdfCtx)
            pdfCtx.endPDFPage()
            pdfCtx.closePDF()
            try (pdfData as Data).write(to: pdfURL)
        }
        let pdfExt = ContentExtractor.extract(url: pdfURL, includeVision: true)
        #expect(pdfExt.kind == "pdf")
        #expect(pdfExt.text.contains("Gotoo Architecture Proposal"))
    }

    @Test("SemanticIndexStore indexes incrementally, retrieves via hybrid search, clusters, and briefs")
    func semanticIndexSearchClusterAndBrief() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("index.sqlite")
        let db = try SQLiteDatabase(url: dbURL)
        let store = SemanticIndexStore(database: db)

        let docsDir = dir.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let screenShot = docsDir.appendingPathComponent("ScreenShot_Payment.png")
        try renderTextPNG(text: "BILLING TOKEN 8842", to: screenShot, backgroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1))

        let swiftFile = docsDir.appendingPathComponent("ParserEngine.swift")
        try Data("struct TokenizerEngine { func parse() {} }\n".utf8).write(to: swiftFile)

        let invoiceTxt = docsDir.appendingPathComponent("2026_receipt_cloud.txt")
        try Data("Cloud hosting invoice amount $249 for March 2026.\n".utf8).write(to: invoiceTxt)

        var settings = AISettings()
        settings.indexedRoots = [docsDir.path]

        let stats1 = await store.indexDirectory(docsDir, settings: settings, recursive: true)
        #expect(stats1.indexed == 3)
        #expect(stats1.skippedUnchanged == 0)

        let stats2 = await store.indexDirectory(docsDir, settings: settings, recursive: true)
        #expect(stats2.indexed == 0)
        #expect(stats2.skippedUnchanged == 3)

        let ocrHits = await store.search(query: "BILLING TOKEN", scopeDirectory: docsDir)
        #expect(ocrHits.first?.url.standardizedFileURL == screenShot.standardizedFileURL)

        let semHits = await store.search(query: "发票 云服务", scopeDirectory: docsDir)
        #expect(semHits.contains(where: { $0.url.standardizedFileURL == invoiceTxt.standardizedFileURL }))

        let clusters = await store.clusterFiles(fileURLs: [screenShot, swiftFile, invoiceTxt])
        #expect(clusters.count >= 2)

        let brief = await store.computeFolderBrief(for: docsDir, fileURLs: [screenShot, swiftFile, invoiceTxt])
        #expect(brief.totalCount == 3)
        #expect(!brief.summaryText.isEmpty)
    }

    // MARK: - M2: DeterministicPlanner, AIProviderRouter, DedupeAnalyzer, OpenAICompatible JSON

    @Test("DeterministicPlanner generates finance, archive-old, type-sort, and semantic rename plans")
    func deterministicPlannerAndRenames() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fInv = dir.appendingPathComponent("scan_01.pdf")
        let fOld = dir.appendingPathComponent("old_mockup.png")
        let fCode = dir.appendingPathComponent("Helper.swift")
        try Data("pdf".utf8).write(to: fInv)
        try Data("png".utf8).write(to: fOld)
        try Data("swift".utf8).write(to: fCode)

        let files = [
            FileContextSummary(
                path: fInv.path, name: fInv.lastPathComponent, isDirectory: false, kind: "pdf", sizeBytes: 100, modifiedAt: Date(),
                ocrSnippet: "Acme 发票 2026-08-19 金额 999"),
            FileContextSummary(
                path: fOld.path, name: fOld.lastPathComponent, isDirectory: false, kind: "image", sizeBytes: 200,
                modifiedAt: Date().addingTimeInterval(-120 * 86400), ocrSnippet: nil),
            FileContextSummary(
                path: fCode.path, name: fCode.lastPathComponent, isDirectory: false, kind: "code", sizeBytes: 80, modifiedAt: Date(), ocrSnippet: nil),
        ]

        let router = AIProviderRouter()
        var settings = AISettings()
        settings.indexedRoots = [dir.path]

        // 1. 发票/财务整理意图
        let finPlan = await router.planOrganization(
            request: AIPlanningRequest(intent: "整理发票按年份并重命名", targetDirectory: dir, files: files),
            settings: settings
        )
        #expect(finPlan.operations.contains(where: { $0.destinationURL?.path.contains("Finance/2026") == true }))
        #expect(finPlan.operations.contains(where: { $0.destinationURL?.lastPathComponent.contains("2026-08-19_Acme") == true }))

        // 2. 长期未修改归档意图
        let archPlan = await router.planOrganization(
            request: AIPlanningRequest(intent: "把超过 90 天的旧文件移到归档", targetDirectory: dir, files: files),
            settings: settings
        )
        #expect(archPlan.operations.contains(where: { $0.sourceURL?.path == fOld.path && $0.destinationURL?.path.contains("_Archive") == true }))

        // 3. 语义重命名建议
        let renameResult = await router.suggestRenames(files: [files[0]], pattern: "{date}_{vendor}_{kind}", settings: settings)
        #expect(renameResult.suggestions.count == 1)
        #expect(renameResult.suggestions[0].suggestedName == "2026-08-19_Acme_发票.pdf")
        #expect(!renameResult.providerName.isEmpty)
    }

    @Test("OpenAICompatibleProvider JSON decoders and Cloud PrivacyGuard blocking")
    func jsonDecodersAndPrivacyRouting() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = dir.appendingPathComponent(".env")
        try Data("SECRET=1".utf8).write(to: secret)

        var strictSettings = AISettings()
        strictSettings.privacyMode = .strictLocal
        #expect(!PrivacyGuard.canSendToCloud(urls: [secret], settings: strictSettings))

        var hybridSettings = AISettings()
        hybridSettings.privacyMode = .hybridOptIn
        #expect(!PrivacyGuard.canSendToCloud(urls: [secret], settings: hybridSettings))

        let jsonStr = """
            {"summary":"整理到 Invoices","operations":[{"op_kind":"move","source_path":"\(dir.path)/a.pdf","destination_path":"\(dir.path)/Invoices/a.pdf","rationale":"发票归档","confidence":0.95}]}
            """
        let decoded = try OpenAICompatibleProvider.decodePlanJSON(
            Data(jsonStr.utf8),
            origin: .intentOmnibar,
            title: "Test",
            providerName: "TestModel",
            isCloud: false
        )
        #expect(decoded.operations.count == 1)
        #expect(decoded.operations[0].kind == .move)
        #expect(decoded.operations[0].confidence == 0.95)
    }

    @Test("DedupeAnalyzer detects exact SHA-256 duplicates and visually similar images")
    func dedupeAnalyzerExactAndVisual() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let txt1 = dir.appendingPathComponent("copy_one.txt")
        let txt2 = dir.appendingPathComponent("copy_two.txt")
        let txt3 = dir.appendingPathComponent("unique.txt")
        try Data("identical-payload-123".utf8).write(to: txt1)
        try Data("identical-payload-123".utf8).write(to: txt2)
        try Data("completely-different".utf8).write(to: txt3)

        let img1 = dir.appendingPathComponent("shot1.png")
        let img2 = dir.appendingPathComponent("shot2.png")
        try renderTextPNG(text: "GOTOOTEST 2026", to: img1, backgroundColor: CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        // Different content/padding slightly so SHA-256 differs, while visually nearly identical
        try renderTextPNG(text: "GOTOOTEST 2026 ", to: img2, backgroundColor: CGColor(red: 0.99, green: 0.99, blue: 0.99, alpha: 1))

        let groups = DedupeAnalyzer.analyze(directory: dir, visualSimilarityThreshold: 0.80)
        let hasExact = groups.contains { $0.kind == .exactByte && $0.items.count == 2 }
        let hasVisual = groups.contains { $0.kind == .visualSimilar && $0.items.count == 2 }
        #expect(hasExact)
        #expect(hasVisual)

        let plan = DedupeAnalyzer.buildTrashPlan(from: groups)
        #expect(plan.operations.allSatisfy { $0.kind == .moveToTrash })
        #expect(plan.operations.count >= 2)
    }

    @Test("DedupeAnalyzer.buildTrashPlan enforces at-least-one-keeper invariant when all items are selected")
    func dedupeBuildTrashPlanKeeperInvariant() {
        let dir = FileManager.default.temporaryDirectory
        let urlA = dir.appendingPathComponent("a.txt")
        let urlB = dir.appendingPathComponent("b.txt")
        let urlC = dir.appendingPathComponent("c.txt")
        let urlD = dir.appendingPathComponent("d.txt")
        let urlSolo = dir.appendingPathComponent("solo.txt")

        // Group 1: all selected, index 1 is recommended keeper -> index 1 must be excluded
        let groupWithRecommended = DuplicateGroup(
            kind: .exactByte,
            title: "All Selected With Recommended",
            items: [
                DuplicateGroup.Item(url: urlA, sizeBytes: 100, isRecommendedKeeper: false, selectedForTrash: true),
                DuplicateGroup.Item(url: urlB, sizeBytes: 100, isRecommendedKeeper: true, selectedForTrash: true),
            ]
        )

        // Group 2: all selected, no recommended keeper -> index 0 must be excluded
        let groupWithoutRecommended = DuplicateGroup(
            kind: .visualSimilar,
            title: "All Selected Without Recommended",
            items: [
                DuplicateGroup.Item(url: urlC, sizeBytes: 200, isRecommendedKeeper: false, selectedForTrash: true),
                DuplicateGroup.Item(url: urlD, sizeBytes: 200, isRecommendedKeeper: false, selectedForTrash: true),
            ]
        )

        // Group 3: single item selected -> produces zero trash operations
        let singleItemGroup = DuplicateGroup(
            kind: .exactByte,
            title: "Single Item",
            items: [
                DuplicateGroup.Item(url: urlSolo, sizeBytes: 50, isRecommendedKeeper: false, selectedForTrash: true)
            ]
        )

        let plan = DedupeAnalyzer.buildTrashPlan(from: [groupWithRecommended, groupWithoutRecommended, singleItemGroup])
        let trashedURLs = Set(plan.operations.map(\.sourceURL))
        #expect(plan.operations.count == 2)
        #expect(trashedURLs.contains(urlA))
        #expect(!trashedURLs.contains(urlB))
        #expect(!trashedURLs.contains(urlC))
        #expect(trashedURLs.contains(urlD))
        #expect(!trashedURLs.contains(urlSolo))
    }

    @Test("DedupeAnalyzer.analyzeWithReport captures read errors and exact file/image truncation flags")
    func dedupeAnalyzeWithReportDiagnostics() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Non-existent root directory sets rootReadError in both non-recursive and recursive modes
        let missingDir = dir.appendingPathComponent("does-not-exist", isDirectory: true)
        let missingNonRecursive = DedupeAnalyzer.analyzeWithReport(directory: missingDir, recursive: false)
        #expect(missingNonRecursive.rootReadError != nil)
        #expect(missingNonRecursive.groups.isEmpty)

        let missingRecursive = DedupeAnalyzer.analyzeWithReport(directory: missingDir, recursive: true)
        #expect(missingRecursive.rootReadError != nil)
        #expect(missingRecursive.groups.isEmpty)

        // 2. Exact fileLimitHit boundary: 3 files with maxFiles == 3 is NOT truncated; maxFiles == 2 IS truncated
        let fileCapDir = dir.appendingPathComponent("file-cap", isDirectory: true)
        try FileManager.default.createDirectory(at: fileCapDir, withIntermediateDirectories: true)
        try Data("alpha-1".utf8).write(to: fileCapDir.appendingPathComponent("f1.txt"))
        try Data("beta-2".utf8).write(to: fileCapDir.appendingPathComponent("f2.txt"))
        try Data("gamma-3".utf8).write(to: fileCapDir.appendingPathComponent("f3.txt"))

        let exactFileCap = DedupeAnalyzer.analyzeWithReport(directory: fileCapDir, recursive: false, maxFiles: 3)
        #expect(exactFileCap.rootReadError == nil)
        #expect(exactFileCap.scannedFileCount == 3)
        #expect(exactFileCap.fileLimitHit == false)
        #expect(exactFileCap.isPartialScan == false)

        let truncatedFileCap = DedupeAnalyzer.analyzeWithReport(directory: fileCapDir, recursive: false, maxFiles: 2)
        #expect(truncatedFileCap.rootReadError == nil)
        #expect(truncatedFileCap.scannedFileCount == 2)
        #expect(truncatedFileCap.fileLimitHit == true)
        #expect(truncatedFileCap.maxFiles == 2)
        #expect(truncatedFileCap.isPartialScan == true)

        // 3. Exact imageLimitHit boundary: 3 distinct images with maxImages == 3 is NOT truncated; maxImages == 2 IS truncated
        let imageCapDir = dir.appendingPathComponent("image-cap", isDirectory: true)
        try FileManager.default.createDirectory(at: imageCapDir, withIntermediateDirectories: true)
        try renderTextPNG(text: "IMG A", to: imageCapDir.appendingPathComponent("i1.png"), backgroundColor: CGColor(red: 1, green: 0.9, blue: 0.9, alpha: 1))
        try renderTextPNG(text: "IMG B", to: imageCapDir.appendingPathComponent("i2.png"), backgroundColor: CGColor(red: 0.9, green: 1, blue: 0.9, alpha: 1))
        try renderTextPNG(text: "IMG C", to: imageCapDir.appendingPathComponent("i3.png"), backgroundColor: CGColor(red: 0.9, green: 0.9, blue: 1, alpha: 1))

        let exactImageCap = DedupeAnalyzer.analyzeWithReport(directory: imageCapDir, recursive: false, maxFiles: 50, maxImages: 3)
        #expect(exactImageCap.imageLimitHit == false)
        #expect(exactImageCap.maxImages == 3)

        let truncatedImageCap = DedupeAnalyzer.analyzeWithReport(directory: imageCapDir, recursive: false, maxFiles: 50, maxImages: 2)
        #expect(truncatedImageCap.imageLimitHit == true)
        #expect(truncatedImageCap.maxImages == 2)
        #expect(truncatedImageCap.isPartialScan == true)

        // 4. Unreadable root and unreadable subdirectory (when not running as root)
        if geteuid() != 0 {
            let lockedRoot = dir.appendingPathComponent("locked-root", isDirectory: true)
            try FileManager.default.createDirectory(at: lockedRoot, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedRoot.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedRoot.path) }

            let lockedNonRecursive = DedupeAnalyzer.analyzeWithReport(directory: lockedRoot, recursive: false)
            #expect(lockedNonRecursive.rootReadError != nil)

            let lockedRecursive = DedupeAnalyzer.analyzeWithReport(directory: lockedRoot, recursive: true)
            #expect(lockedRecursive.rootReadError != nil)

            let partialRoot = dir.appendingPathComponent("partial-root", isDirectory: true)
            let lockedSub = partialRoot.appendingPathComponent("secret-sub", isDirectory: true)
            try FileManager.default.createDirectory(at: lockedSub, withIntermediateDirectories: true)
            try Data("visible-file".utf8).write(to: partialRoot.appendingPathComponent("visible.txt"))
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedSub.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedSub.path) }

            let partialRecursive = DedupeAnalyzer.analyzeWithReport(directory: partialRoot, recursive: true)
            #expect(partialRecursive.rootReadError == nil)
            #expect(partialRecursive.scannedFileCount == 1)
            #expect(partialRecursive.skippedUnreadableCount >= 1)
            #expect(partialRecursive.isPartialScan == true)
        }
    }

    // MARK: - M4: WatchRuleCompiler & AutoInboxEngine

    @Test("WatchRuleCompiler compiles Chinese/English rules and AutoInboxEngine prevents loops")
    func watchRuleCompilerAndAutoInbox() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Downloads", isDirectory: true)
        let sortedDir = watchDir.appendingPathComponent("Sorted/2026", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sortedDir, withIntermediateDirectories: true)

        let invPDF = watchDir.appendingPathComponent("invoice_acme_2026.pdf")
        let randomNote = watchDir.appendingPathComponent("notes.txt")
        let alreadySorted = sortedDir.appendingPathComponent("invoice_old.pdf")
        try Data("pdf".utf8).write(to: invPDF)
        try Data("note".utf8).write(to: randomNote)
        try Data("old".utf8).write(to: alreadySorted)

        let prompt = "监控 \(watchDir.path) 中的 PDF 发票并重命名归档到 \(watchDir.path)/Sorted/{YYYY}"
        let compiled = WatchRuleCompiler.compile(prompt: prompt)
        #expect(compiled.ast.extensions.contains("pdf"))
        #expect(compiled.ast.actionKind == .renameAndMove)
        #expect(!compiled.ast.nameKeywords.isEmpty)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("inbox.sqlite"))
        let engine = AutoInboxEngine(database: db)
        try engine.saveRule(compiled)
        let loadedRules = try engine.listRules()
        #expect(loadedRules.count == 1)

        let res = await engine.evaluateRule(compiled)
        #expect(res.queued.count == 1)
        #expect(res.queued.first?.matchedURL.lastPathComponent == "invoice_acme_2026.pdf")
        #expect(engine.pendingCount() == 1)
    }

    // MARK: - M5: MCPServerBridge JSON-RPC 2.0

    @Test("MCPServerBridge handles initialize, tools/list, semantic search, workspace context, and plan proposal safely")
    func mcpServerBridgeJSONRPC() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Work", isDirectory: true)
        let pendingDir = dir.appendingPathComponent("PendingPlans", isDirectory: true)
        let ctxURL = dir.appendingPathComponent("workspace-context.json")
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let doc = docsDir.appendingPathComponent("acme_invoice_april.txt")
        let secret = docsDir.appendingPathComponent(".env")
        try Data("Acme Corp April 2026 Invoice #992".utf8).write(to: doc)
        try Data("TOKEN=supersecret".utf8).write(to: secret)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mcp.sqlite"))
        let store = SemanticIndexStore(database: db)
        var settings = AISettings()
        settings.indexedRoots = [docsDir.path]
        _ = await store.indexDirectory(docsDir, settings: settings, recursive: true)

        let snap = MCPServerBridge.WorkspaceContextSnapshot(
            activeDirectory: docsDir.path,
            selectedPaths: [doc.path],
            stashPaths: [doc.path],
            openDirectories: [docsDir.path]
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(snap).write(to: ctxURL)

        let bridge = MCPServerBridge(indexStore: store, contextURL: ctxURL, pendingPlansDir: pendingDir, settings: settings)

        let initResp = await bridge.handleJSONLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        #expect(initResp?.contains("gotoo-mcp") == true)

        let toolsResp = await bridge.handleJSONLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#)
        #expect(toolsResp?.contains("gotoo_search_semantic") == true)
        #expect(toolsResp?.contains("gotoo_propose_file_plan") == true)

        let ctxResp = await bridge.handleJSONLine(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"gotoo_get_workspace_context","arguments":{}}}"#)
        #expect(ctxResp?.contains("acme_invoice_april.txt") == true)

        let searchResp = await bridge.handleJSONLine(
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"gotoo_search_semantic","arguments":{"query":"Acme"}}}"#)
        #expect(searchResp?.contains("acme_invoice_april.txt") == true)

        let proposeJSON = """
            {"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"gotoo_propose_file_plan","arguments":{"title":"归档发票","client_name":"TestAgent","operations":[{"kind":"move","source_path":"\(secret.path)","destination_path":"\(docsDir.path)/Finance/.env","rationale":"应被屏蔽"},{"kind":"move","source_path":"\(doc.path)","destination_path":"\(docsDir.path)/Finance/acme_invoice_april.txt","rationale":"归档 Acme 发票"}]}}}
            """
        let propResp = await bridge.handleJSONLine(proposeJSON)
        #expect(propResp != nil)
        if let propResp,
            let outerData = propResp.data(using: .utf8),
            let outerObj = try JSONSerialization.jsonObject(with: outerData) as? [String: Any],
            let resObj = outerObj["result"] as? [String: Any],
            let content = resObj["content"] as? [[String: Any]],
            let textStr = content.first?["text"] as? String,
            let innerData = textStr.data(using: .utf8),
            let innerObj = try JSONSerialization.jsonObject(with: innerData) as? [String: Any]
        {
            #expect(innerObj["status"] as? String == "pending_human_approval")
            #expect(innerObj["accepted_operations"] as? Int == 1)
            #expect(innerObj["rejected_sensitive"] as? Int == 1)
        } else {
            Issue.record("Invalid MCP propose response JSON: \(propResp ?? "nil")")
        }

        let stagedFiles = try FileManager.default.contentsOfDirectory(atPath: pendingDir.path)
        #expect(stagedFiles.count == 1)
    }

    @Test("SQLiteDatabase nested savepoints and empty Data blob round-trip")
    func sqliteSavepointsAndEmptyBlob() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try SQLiteDatabase(url: dir.appendingPathComponent("nested.sqlite"))
        try db.execute("CREATE TABLE blobs (id INTEGER PRIMARY KEY, payload BLOB NOT NULL);")

        try db.inTransaction {
            try db.execute("INSERT INTO blobs (id, payload) VALUES (?, ?);", bindings: [.int(1), .blob(Data())])
            do {
                try db.inTransaction {
                    try db.execute("INSERT INTO blobs (id, payload) VALUES (?, ?);", bindings: [.int(2), .blob(Data([0xAB]))])
                    throw NSError(domain: "test", code: 1)
                }
                Issue.record("Inner transaction should have thrown")
            } catch {}
        }

        let ids = try db.query("SELECT id, payload FROM blobs ORDER BY id;") { row in
            (row.int(0), row.blob(1))
        }
        #expect(ids.count == 1)
        #expect(ids.first?.0 == 1)
        #expect(ids.first?.1?.isEmpty == true)
    }

    @Test("PrivacyGuard blocks symlink escape and disallowed allowedRoot")
    func privacyGuardSymlinkAndAllowedRoot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let root = dir.appendingPathComponent("SafeRoot", isDirectory: true)
        let siblingRoot = dir.appendingPathComponent("SafeRoot2", isDirectory: true)
        let outside = dir.appendingPathComponent("Outside", isDirectory: true)
        let fakeSSH = dir.appendingPathComponent(".ssh", isDirectory: true)
        let ignoredBase = root.appendingPathComponent("Protected", isDirectory: true)
        let ignoredSub = ignoredBase.appendingPathComponent("sub", isDirectory: true)
        let internalSub = root.appendingPathComponent("InternalTarget", isDirectory: true)

        let secret = outside.appendingPathComponent(".env")
        let linkInside = root.appendingPathComponent("escape_env")
        let escapeDirLink = root.appendingPathComponent("escape_link")
        let sshDirLink = root.appendingPathComponent("ssh_link")
        let ignoredDirLink = root.appendingPathComponent("ignored_link")
        let internalDirLink = root.appendingPathComponent("internal_link")
        let brokenLink = root.appendingPathComponent("broken_link")
        let loopLinkA = root.appendingPathComponent("loop_a")
        let loopLinkB = root.appendingPathComponent("loop_b")

        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: siblingRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeSSH, withIntermediateDirectories: true)
        try fm.createDirectory(at: ignoredSub, withIntermediateDirectories: true)
        try fm.createDirectory(at: internalSub, withIntermediateDirectories: true)

        try Data("SECRET=1".utf8).write(to: secret)
        try Data("*.txt\n".utf8).write(to: ignoredBase.appendingPathComponent(".gotooignore"))
        try fm.createSymbolicLink(at: linkInside, withDestinationURL: secret)
        try fm.createSymbolicLink(at: escapeDirLink, withDestinationURL: outside)
        try fm.createSymbolicLink(at: sshDirLink, withDestinationURL: fakeSSH)
        try fm.createSymbolicLink(at: ignoredDirLink, withDestinationURL: ignoredSub)
        try fm.createSymbolicLink(at: internalDirLink, withDestinationURL: internalSub)
        try fm.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: outside.appendingPathComponent("does_not_exist").path)
        try fm.createSymbolicLink(atPath: loopLinkA.path, withDestinationPath: loopLinkB.path)
        try fm.createSymbolicLink(atPath: loopLinkB.path, withDestinationPath: loopLinkA.path)

        #expect(PrivacyGuard.isSensitive(url: linkInside))

        // Multi-component non-existent destination under symlink pointing into .ssh
        let sshNestedDst =
            sshDirLink
            .appendingPathComponent("newdir", isDirectory: true)
            .appendingPathComponent("keys.txt")
        #expect(PrivacyGuard.isSensitive(url: sshNestedDst))

        // Broken symlink and symlink loop fail closed
        let brokenNestedDst =
            brokenLink
            .appendingPathComponent("newdir", isDirectory: true)
            .appendingPathComponent("file.txt")
        let loopNestedDst =
            loopLinkA
            .appendingPathComponent("newdir", isDirectory: true)
            .appendingPathComponent("file.txt")
        #expect(PrivacyGuard.isSensitive(url: brokenLink))
        #expect(PrivacyGuard.isSensitive(url: brokenNestedDst))
        #expect(PrivacyGuard.isSensitive(url: loopLinkA))
        #expect(PrivacyGuard.isSensitive(url: loopNestedDst))

        // Legitimate internal workspace symlink with multi-component non-existent destination
        let internalNestedDst =
            internalDirLink
            .appendingPathComponent("newdir", isDirectory: true)
            .appendingPathComponent("ok.txt")
        #expect(!PrivacyGuard.isSensitive(url: internalNestedDst))

        let validFile = root.appendingPathComponent("note.txt")
        try Data("ok".utf8).write(to: validFile)
        let badDest = outside.appendingPathComponent("moved.txt")
        let siblingPrefixDest = siblingRoot.appendingPathComponent("prefix_bypass.txt")
        let escapeNestedDest =
            escapeDirLink
            .appendingPathComponent("nonexistent_sub", isDirectory: true)
            .appendingPathComponent("canary.txt")
        let ignoredNestedDest =
            ignoredDirLink
            .appendingPathComponent("newdir", isDirectory: true)
            .appendingPathComponent("file.txt")
        let validDest = root.appendingPathComponent("Docs/note.txt")

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "越界检查",
            summary: "test",
            operations: [
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: badDest, rationale: "逃逸根目录"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: siblingPrefixDest, rationale: "前缀碰撞 SafeRoot2"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: escapeNestedDest, rationale: "多层不存在路径经符号链接逃逸"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: sshNestedDst, rationale: "多层不存在路径经符号链接写入 .ssh"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: ignoredNestedDest, rationale: "多层不存在路径经符号链接命中 .gotooignore"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: brokenNestedDst, rationale: "断裂符号链接"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: loopNestedDst, rationale: "循环符号链接"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: validDest, rationale: "合法目标"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: internalNestedDst, rationale: "合法工作区内符号链接"),
            ]
        )
        let checked = PrivacyGuard.validatePlan(plan, settings: AISettings(), allowedRoot: root)
        #expect(checked.operations.count == 2)
        #expect(checked.operations.map { $0.destinationURL?.lastPathComponent } == ["note.txt", "ok.txt"])

        // Even without allowedRoot, .ssh and .gotooignore symlink targets must be blocked
        let noRootPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "无根目录约束下的敏感与忽略校验",
            summary: "test",
            operations: [
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: sshNestedDst, rationale: "写入 .ssh"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: ignoredNestedDest, rationale: "命中目标父目录 .gotooignore"),
                AIFileOperation(kind: .move, sourceURL: validFile, destinationURL: internalNestedDst, rationale: "合法内部链接"),
            ]
        )
        let checkedNoRoot = PrivacyGuard.validatePlan(noRootPlan, settings: AISettings(), allowedRoot: nil)
        #expect(checkedNoRoot.operations.count == 1)
        #expect(checkedNoRoot.operations.first?.destinationURL?.lastPathComponent == "ok.txt")
    }

    @Test("TransactionJournal partial rollback is idempotent and handles dir with .DS_Store")
    func journalIdempotentPartialAndDSStoreRollback() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let createdDir = dir.appendingPathComponent("Archive2026", isDirectory: true)
        let src = dir.appendingPathComponent("doc.txt")
        let dst = createdDir.appendingPathComponent("doc.txt")
        try FileManager.default.createDirectory(at: createdDir, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: dst)
        try Data("finder".utf8).write(to: createdDir.appendingPathComponent(".DS_Store"))

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("journal_idem.sqlite"))
        let journal = TransactionJournal(database: db)
        let tx = try journal.recordTransaction(
            origin: "Test",
            title: "partial test",
            ops: [
                TransactionOpRecord(txID: UUID(), seq: 0, kind: .createDirectory, srcPath: nil, dstPath: createdDir.path),
                TransactionOpRecord(txID: UUID(), seq: 1, kind: .move, srcPath: src.path, dstPath: dst.path),
            ]
        )

        if case .failure(let err) = journal.rollback(transactionID: tx.id) {
            Issue.record("Rollback failed: \(err.message)")
        }
        #expect(FileManager.default.fileExists(atPath: src.path))
        #expect(!FileManager.default.fileExists(atPath: createdDir.path))
        // 第二次调用应幂等成功或返回已回滚状态而不误伤恢复后的 src
        _ = journal.rollback(transactionID: tx.id)
        #expect(FileManager.default.fileExists(atPath: src.path))

        // FolderBrief 比较应包含 topCategories
        let a = FolderBrief(
            directoryURL: dir, summaryText: "s", totalCount: 1, recentCount: 1, visualDuplicateHintCount: 0, topCategories: [(label: "发票", count: 1)])
        let b = FolderBrief(
            directoryURL: dir, summaryText: "s", totalCount: 1, recentCount: 1, visualDuplicateHintCount: 0, topCategories: [(label: "图片", count: 1)])
        #expect(a != b)
    }

    @Test("VectorMath unaligned Float32 decode and CJK bigram + acronym FTS normalization")
    func vectorMathUnalignedAndFTS() throws {
        let vec: [Float] = [1, 2, 3, 4]
        let raw = VectorMath.encodeFloat32(vec)
        var unaligned = Data([0xFF])
        unaligned.append(raw)
        let sliced = unaligned.dropFirst()
        let decoded = VectorMath.decodeFloat32(sliced)
        #expect(decoded == vec)

        let ftsText = SemanticEmbedder.ftsSearchableText(from: "发票归档2026")
        #expect(ftsText.contains("发票"))
        #expect(ftsText.contains("票归"))
        let toks = Set(SemanticEmbedder.tokenizeMultilingual("XMLHttpRequest").map(\.0))
        #expect(toks.contains("xml"))
        #expect(toks.contains("http"))
    }

    @Test("OpenAICompatibleProvider strips think tags and WatchRuleCompiler parses audio/video and age")
    func thinkTagStripAndRuleExtensions() throws {
        let wrapped = """
            <think>
            internal chain of thought {broken json}
            </think>
            {"summary":"按扩展名分类","operations":[{"op_kind":"rename","source_path":"/tmp/a.txt","destination_path":"/tmp/b.txt","rationale":"更清晰","confidence":0.9}]}
            """
        let extracted = OpenAICompatibleProvider.extractJSONObjectData(from: wrapped)
        #expect(extracted != nil)
        let decoded = try OpenAICompatibleProvider.decodePlanJSON(
            extracted!,
            origin: .intentOmnibar,
            title: "整理项目",
            providerName: "TestLLM",
            isCloud: false
        )
        #expect(decoded.operations.count == 1)
        #expect(decoded.operations.first?.kind == .rename)

        let compiled = WatchRuleCompiler.compile(prompt: "把超过30天的视频和音频文件移到 ~/Movies/Archive")
        #expect(compiled.ast.extensions.contains("mp4"))
        #expect(compiled.ast.extensions.contains("mp3"))
        #expect(compiled.ast.minAgeDays == 30)
    }

    @Test("SemanticIndexStore indexedDocumentCount and clearAll wipe indexed data cleanly")
    func semanticIndexCountAndClear() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let docsDir = dir.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docsDir, withIntermediateDirectories: true)

        let f1 = docsDir.appendingPathComponent("alpha.txt")
        let f2 = docsDir.appendingPathComponent("beta.md")
        try Data("hello semantic search alpha".utf8).write(to: f1)
        try Data("# Beta notes".utf8).write(to: f2)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("idx.sqlite"))
        let store = SemanticIndexStore(database: db)
        var settings = AISettings()
        settings.indexedRoots = [docsDir.path]
        await store.indexDirectory(docsDir, settings: settings, recursive: true)
        #expect(await store.indexedDocumentCount() == 2)

        try await store.clearAll()
        #expect(await store.indexedDocumentCount() == 0)
    }

    @Test("PrivacyGuard.isLoopbackEndpoint validates loopback hosts, IPv6 brackets, casing, and schemes")
    func loopbackEndpointValidation() {
        #expect(PrivacyGuard.isLoopbackEndpoint("http://127.0.0.1:11434/v1"))
        #expect(PrivacyGuard.isLoopbackEndpoint("http://127.0.0.1:11434/v1/"))
        #expect(PrivacyGuard.isLoopbackEndpoint("https://127.0.0.1:11434/v1"))
        #expect(PrivacyGuard.isLoopbackEndpoint("http://localhost:11434/v1"))
        #expect(PrivacyGuard.isLoopbackEndpoint("http://LOCALHOST:11434/v1/"))
        #expect(PrivacyGuard.isLoopbackEndpoint("http://[::1]:11434/v1"))
        #expect(PrivacyGuard.isLoopbackEndpoint("  http://127.0.0.1:11434/v1  "))

        #expect(!PrivacyGuard.isLoopbackEndpoint("http://192.0.2.1:11434/v1"))
        #expect(!PrivacyGuard.isLoopbackEndpoint("https://api.openai.com/v1"))
        #expect(!PrivacyGuard.isLoopbackEndpoint("http://localhost.evil.com:11434/v1"))
        #expect(!PrivacyGuard.isLoopbackEndpoint("http://localhost@192.0.2.1:11434/v1"))
        #expect(!PrivacyGuard.isLoopbackEndpoint("http://0.0.0.0:11434/v1"))
        #expect(!PrivacyGuard.isLoopbackEndpoint("ftp://127.0.0.1:11434/v1"))
        #expect(!PrivacyGuard.isLoopbackEndpoint("127.0.0.1:11434/v1"))
        #expect(!PrivacyGuard.isLoopbackEndpoint(""))
    }

    @Test("AIProviderRouter and OpenAICompatibleProvider enforce loopback in strictLocal and HTTPS in hybridOptIn")
    func routerAndProviderEnforceLoopbackAndHTTPS() async throws {
        let router = AIProviderRouter()

        // 1. Non-loopback ollamaBaseURL is omitted under .strictLocal
        var strictNonLoopback = AISettings()
        strictNonLoopback.privacyMode = .strictLocal
        strictNonLoopback.providerPreference = .localOpenAICompatible
        strictNonLoopback.ollamaBaseURL = "http://192.0.2.1:11434/v1"
        let strictChain = router.buildProviders(settings: strictNonLoopback, cloudAPIKey: nil)
        #expect(!strictChain.contains(where: { $0.providerID == "local-openai" }))

        var strictAuto = strictNonLoopback
        strictAuto.providerPreference = .auto
        let strictAutoChain = router.buildProviders(settings: strictAuto, cloudAPIKey: nil)
        #expect(!strictAutoChain.contains(where: { $0.providerID == "local-openai" }))

        // 2. Loopback URLs remain local (isCloud == false) under .strictLocal
        for loopbackURL in ["http://127.0.0.1:11434/v1", "http://localhost:11434/v1", "http://[::1]:11434/v1"] {
            var strictLoopback = AISettings()
            strictLoopback.privacyMode = .strictLocal
            strictLoopback.providerPreference = .localOpenAICompatible
            strictLoopback.ollamaBaseURL = loopbackURL
            let chain = router.buildProviders(settings: strictLoopback, cloudAPIKey: nil)
            let local = chain.first(where: { $0.providerID == "local-openai" })
            #expect(local != nil)
            #expect(local?.isCloud == false)
        }

        // 3. Non-loopback ollamaBaseURL is classified as cloud under .hybridOptIn and requires HTTPS
        var hybridHTTP = AISettings()
        hybridHTTP.privacyMode = .hybridOptIn
        hybridHTTP.providerPreference = .localOpenAICompatible
        hybridHTTP.ollamaBaseURL = "http://192.0.2.1:11434/v1"
        let hybridHTTPChain = router.buildProviders(settings: hybridHTTP, cloudAPIKey: nil)
        let promotedHTTP = hybridHTTPChain.first(where: { $0.providerID == "local-openai" })
        #expect(promotedHTTP != nil)
        #expect(promotedHTTP?.isCloud == true)
        let httpAvail = await promotedHTTP!.availability()
        #expect(!httpAvail.isAvailable)

        var hybridHTTPS = hybridHTTP
        hybridHTTPS.ollamaBaseURL = "https://192.0.2.1:11434/v1"
        let hybridHTTPSChain = router.buildProviders(settings: hybridHTTPS, cloudAPIKey: nil)
        let promotedHTTPS = hybridHTTPSChain.first(where: { $0.providerID == "local-openai" })
        #expect(promotedHTTPS?.isCloud == true)
        let httpsAvail = await promotedHTTPS!.availability()
        #expect(httpsAvail.isAvailable)

        // 4. OpenAICompatibleProvider directly refuses non-loopback when isCloud == false and HTTP when isCloud == true
        let forgedLocal = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "本地模型",
            isCloud: false,
            baseURL: "http://192.0.2.1:11434/v1",
            modelName: "qwen2.5:7b",
            apiKey: nil
        )
        let forgedLocalAvail = await forgedLocal.availability()
        #expect(!forgedLocalAvail.isAvailable)

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sampleReq = AIPlanningRequest(intent: "整理文件", targetDirectory: dir, files: [])

        var localThrew = false
        do {
            _ = try await forgedLocal.proposeOrganizationPlan(sampleReq)
        } catch {
            localThrew = true
        }
        #expect(localThrew)

        let insecureCloud = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "远程模型",
            isCloud: true,
            baseURL: "http://192.0.2.1:11434/v1",
            modelName: "qwen2.5:7b",
            apiKey: nil
        )
        var cloudThrew = false
        do {
            _ = try await insecureCloud.proposeOrganizationPlan(sampleReq)
        } catch {
            cloudThrew = true
        }
        #expect(cloudThrew)

        // 5. Redirect guard blocks cross-host / non-loopback redirects for local providers and HTTP downgrades for cloud
        #expect(
            OpenAICompatibleProvider.isAllowedRedirect(
                from: URL(string: "http://127.0.0.1:11434/v1/models"),
                to: URL(string: "http://127.0.0.1:11434/api/tags"),
                isCloud: false
            ))
        #expect(
            !OpenAICompatibleProvider.isAllowedRedirect(
                from: URL(string: "http://127.0.0.1:11434/v1/models"),
                to: URL(string: "http://192.0.2.1:11434/v1/models"),
                isCloud: false
            ))
        #expect(
            !OpenAICompatibleProvider.isAllowedRedirect(
                from: URL(string: "http://127.0.0.1:11434/v1/models"),
                to: URL(string: "http://localhost:11434/v1/models"),
                isCloud: false
            ))
        #expect(
            OpenAICompatibleProvider.isAllowedRedirect(
                from: URL(string: "https://192.0.2.1/v1/chat/completions"),
                to: URL(string: "https://198.51.100.2/v1/chat/completions"),
                isCloud: true
            ))
        #expect(
            !OpenAICompatibleProvider.isAllowedRedirect(
                from: URL(string: "https://192.0.2.1/v1/chat/completions"),
                to: URL(string: "http://192.0.2.1/v1/chat/completions"),
                isCloud: true
            ))
    }

    @Test("PrivacyGuard blocks Gotoo support directory, macOS persistence paths, and shell startup files")
    func privacyGuardHardenedSensitiveDenylist() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appSupport =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)

        let sensitiveURLs: [URL] = [
            appSupport.appendingPathComponent("Gotoo/settings.json"),
            home.appendingPathComponent("Library/Application Support/Gotoo/settings.json"),
            home.appendingPathComponent("Library/LaunchAgents/com.test.plist"),
            URL(fileURLWithPath: "/Library/LaunchDaemons/com.evil.daemon.plist"),
            URL(fileURLWithPath: "/Library/StartupItems/Evil/Evil"),
            home.appendingPathComponent("Library/Application Scripts/com.apple.mail/script.scpt"),
            home.appendingPathComponent(".zshrc"),
            home.appendingPathComponent(".zshenv"),
            home.appendingPathComponent(".zprofile"),
            home.appendingPathComponent(".zlogin"),
            home.appendingPathComponent(".bashrc"),
            home.appendingPathComponent(".bash_profile"),
            home.appendingPathComponent(".bash_login"),
            home.appendingPathComponent(".profile"),
            home.appendingPathComponent(".gitconfig"),
        ]

        for url in sensitiveURLs {
            #expect(PrivacyGuard.isSensitive(url: url), "Expected sensitive path to be blocked: \(url.path)")
        }

        let safeDoc = home.appendingPathComponent("Documents/quarterly_report.pdf")
        #expect(!PrivacyGuard.isSensitive(url: safeDoc))
    }

    @Test("PrivacyGuard.validatePlan enforces allowedRoots containment and same-directory rename")
    func privacyGuardAllowedRootsAndRenameContainment() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootA = dir.appendingPathComponent("RootA", isDirectory: true)
        let rootB = dir.appendingPathComponent("RootB", isDirectory: true)
        let subA = rootA.appendingPathComponent("Sub", isDirectory: true)
        let outside = dir.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let fileA = rootA.appendingPathComponent("alpha.txt")
        let fileB = rootB.appendingPathComponent("beta.txt")
        let outsideFile = outside.appendingPathComponent("marker.txt")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        try Data("out".utf8).write(to: outsideFile)

        let plan = AIActionPlan(
            origin: .mcpAgent(clientName: "TestMCP"),
            title: "Multi-root and rename validation",
            summary: "test",
            operations: [
                AIFileOperation(
                    kind: .rename, sourceURL: fileA, destinationURL: rootA.appendingPathComponent("alpha_renamed.txt"), rationale: "same-dir rename"),
                AIFileOperation(
                    kind: .rename, sourceURL: fileA, destinationURL: subA.appendingPathComponent("alpha_moved.txt"), rationale: "cross-dir rename must fail"),
                AIFileOperation(
                    kind: .move, sourceURL: fileB, destinationURL: rootA.appendingPathComponent("beta.txt"), rationale: "move between allowed roots"),
                AIFileOperation(
                    kind: .move, sourceURL: fileA, destinationURL: outside.appendingPathComponent("escaped.txt"), rationale: "out of allowed roots"),
                AIFileOperation(
                    kind: .move, sourceURL: outsideFile, destinationURL: rootA.appendingPathComponent("imported.txt"), rationale: "source outside allowed roots"
                ),
            ]
        )

        let validated = PrivacyGuard.validatePlan(plan, settings: AISettings(), allowedRoots: [rootA, rootB])
        #expect(validated.operations.count == 2)
        #expect(validated.operations[0].kind == .rename)
        #expect(validated.operations[0].destinationURL?.lastPathComponent == "alpha_renamed.txt")
        #expect(validated.operations[1].kind == .move)
        #expect(validated.operations[1].sourceURL?.standardizedFileURL == fileB.standardizedFileURL)

        // Empty allowedRoots must fail closed
        let failClosed = PrivacyGuard.validatePlan(plan, settings: AISettings(), allowedRoots: [])
        #expect(failClosed.operations.isEmpty)
    }

    @Test("MCPServerBridge enforces indexedRoots containment, fails closed when empty, and rejects sensitive targets")
    func mcpServerBridgeEnforcesIndexedRootsAndFailsClosed() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let root = dir.appendingPathComponent("IndexedWorkspace", isDirectory: true)
        let outside = dir.appendingPathComponent("outside_workspace", isDirectory: true)
        let pendingDir = dir.appendingPathComponent("PendingPlans", isDirectory: true)
        let ctxURL = dir.appendingPathComponent("workspace-context.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let validFile = root.appendingPathComponent("notes.txt")
        let outsideFile = outside.appendingPathComponent("marker.txt")
        try Data("ok".utf8).write(to: validFile)
        try Data("outside".utf8).write(to: outsideFile)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mcp-hardening.sqlite"))
        let store = SemanticIndexStore(database: db)

        // 1. Empty indexedRoots must fail closed even when workspace snapshot has open directories
        let snap = MCPServerBridge.WorkspaceContextSnapshot(
            activeDirectory: outside.path,
            selectedPaths: [outsideFile.path],
            stashPaths: [],
            openDirectories: [root.path, outside.path]
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(snap).write(to: ctxURL)

        var emptySettings = AISettings()
        emptySettings.indexedRoots = []
        let closedBridge = MCPServerBridge(indexStore: store, contextURL: ctxURL, pendingPlansDir: pendingDir, settings: emptySettings)
        let emptyResp = await closedBridge.handleJSONLine(
            """
            {"jsonrpc":"2.0","id":100,"method":"tools/call","params":{"name":"gotoo_propose_file_plan","arguments":{"title":"ShouldFailClosed","operations":[{"kind":"move","source_path":"\(validFile.path)","destination_path":"\(root.path)/Archive/notes.txt","rationale":"blocked when indexedRoots empty"}]}}}
            """)
        #expect(emptyResp?.contains(#""isError":true"#) == true)

        // 2. Non-empty indexedRoots rejects out-of-root paths, LaunchAgents, .zshrc, settings.json, and cross-dir rename
        var scopedSettings = AISettings()
        scopedSettings.indexedRoots = [root.path]
        let bridge = MCPServerBridge(indexStore: store, contextURL: ctxURL, pendingPlansDir: pendingDir, settings: scopedSettings)

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let proposeJSON = """
            {"jsonrpc":"2.0","id":101,"method":"tools/call","params":{"name":"gotoo_propose_file_plan","arguments":{"title":"SecurityCheck","operations":[{"kind":"move","source_path":"\(validFile.path)","destination_path":"/tmp/outside_workspace/marker.txt","rationale":"outside root"},{"kind":"move","source_path":"\(outsideFile.path)","destination_path":"\(root.path)/marker.txt","rationale":"source outside root"},{"kind":"move","source_path":"\(validFile.path)","destination_path":"\(home)/Library/LaunchAgents/com.test.plist","rationale":"persistence"},{"kind":"move","source_path":"\(validFile.path)","destination_path":"\(home)/.zshrc","rationale":"shell rc"},{"kind":"move","source_path":"\(validFile.path)","destination_path":"\(home)/Library/Application Support/Gotoo/settings.json","rationale":"app config"},{"kind":"rename","source_path":"\(validFile.path)","destination_path":"\(root.path)/Sub/notes_renamed.txt","rationale":"cross-dir rename"},{"kind":"rename","source_path":"\(validFile.path)","destination_path":"\(root.path)/notes_renamed.txt","rationale":"valid same-dir rename"}]}}}
            """
        let resp = await bridge.handleJSONLine(proposeJSON)
        #expect(resp?.contains(#"\"accepted_operations\":1"#) == true)
        #expect(resp?.contains(#"\"rejected_sensitive\":3"#) == true)
        #expect(resp?.contains(#"\"rejected_out_of_scope\":2"#) == true)
    }

    @Test("WatchRuleCompiler compiles Trash rules and AutoInboxEngine emits moveToTrash plans")
    func watchRuleCompilerTrashAndAutoInboxPlan() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let downloadsDir = dir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        // 1. Built-in installer preset compiles to .moveToTrash and describes "→ 废纸篓"
        let presetPrompt = "把 ~/Downloads 中超过 30 天的 dmg/pkg 安装包移入废纸篓"
        let presetRule = WatchRuleCompiler.compile(prompt: presetPrompt)
        #expect(presetRule.ast.actionKind == .moveToTrash)
        #expect(presetRule.ast.extensions.contains("dmg"))
        #expect(presetRule.ast.extensions.contains("pkg"))
        #expect(presetRule.ast.minAgeDays == 30)
        #expect(WatchRuleCompiler.describeAST(presetRule.ast).contains("→ 废纸篓"))

        // 2. English Trash keyword compiles to .moveToTrash, while explicit destination keeps .moveToFolder
        let enTrash = WatchRuleCompiler.compile(prompt: "Move dmg older than 14 days in \(downloadsDir.path) to trash")
        #expect(enTrash.ast.actionKind == .moveToTrash)
        #expect(enTrash.ast.minAgeDays == 14)

        let explicitMove = WatchRuleCompiler.compile(prompt: "清理 \(downloadsDir.path) 中的 dmg 到 ~/Archive/Installers")
        #expect(explicitMove.ast.actionKind == .moveToFolder)

        // 3. AutoInboxEngine.evaluateRule emits .moveToTrash plan for old matched installers and skips fresh ones
        let oldDmg = downloadsDir.appendingPathComponent("old_app.dmg")
        let freshDmg = downloadsDir.appendingPathComponent("fresh_app.dmg")
        try Data("old".utf8).write(to: oldDmg)
        try Data("fresh".utf8).write(to: freshDmg)
        let fortyDaysAgo = Date().addingTimeInterval(-40 * 86400)
        try FileManager.default.setAttributes([.modificationDate: fortyDaysAgo], ofItemAtPath: oldDmg.path)

        let rulePrompt = "监控 \(downloadsDir.path) 中超过 30 天的 dmg/pkg 安装包移入废纸篓"
        let trashRule = WatchRuleCompiler.compile(prompt: rulePrompt)
        #expect(trashRule.ast.actionKind == .moveToTrash)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("trash-inbox.sqlite"))
        let engine = AutoInboxEngine(database: db)
        try engine.saveRule(trashRule)

        let reloadedRules = try engine.listRules()
        #expect(reloadedRules.count == 1)
        #expect(reloadedRules[0].ast.actionKind == .moveToTrash)

        let evalRes = await engine.evaluateRule(trashRule)
        #expect(evalRes.queued.count == 1)
        let queuedItem = try #require(evalRes.queued.first)
        #expect(queuedItem.matchedURL.lastPathComponent == "old_app.dmg")
        #expect(queuedItem.proposedPlan.operations.count == 1)
        #expect(queuedItem.proposedPlan.operations[0].kind == .moveToTrash)
        #expect(queuedItem.proposedPlan.operations[0].sourceURL?.standardizedFileURL.path == oldDmg.standardizedFileURL.path)
    }

    @Test("AutoInboxEngine dismissSucceededPendingItems dismisses only fully succeeded items")
    func autoInboxPartialPendingDismissal() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        let fileA = watchDir.appendingPathComponent("a.dmg")
        let fileB = watchDir.appendingPathComponent("b.dmg")
        let fileC = watchDir.appendingPathComponent("c.dmg")
        try Data("a".utf8).write(to: fileA)
        try Data("b".utf8).write(to: fileB)
        try Data("c".utf8).write(to: fileC)

        let rule = WatchRuleCompiler.compile(prompt: "监控 \(watchDir.path) 中的 dmg 移入废纸篓")
        let db = try SQLiteDatabase(url: dir.appendingPathComponent("partial-dismiss.sqlite"))
        let engine = AutoInboxEngine(database: db)
        try engine.saveRule(rule)

        let res = await engine.evaluateRule(rule)
        #expect(res.queued.count == 3)

        let itemA = try #require(res.queued.first(where: { $0.matchedURL.lastPathComponent == "a.dmg" }))
        let itemB = try #require(res.queued.first(where: { $0.matchedURL.lastPathComponent == "b.dmg" }))
        let itemC = try #require(res.queued.first(where: { $0.matchedURL.lastPathComponent == "c.dmg" }))

        let opA = try #require(itemA.proposedPlan.operations.first?.id)
        let opB = try #require(itemB.proposedPlan.operations.first?.id)
        let opC = try #require(itemC.proposedPlan.operations.first?.id)

        let mapping: [UUID: [UUID]] = [
            itemA.id: [opA],
            itemB.id: [opB],
            itemC.id: [opC, UUID()],
        ]
        // Only opA and opC succeeded; opB was unchecked/failed, and itemC has a second unexecuted op
        let dismissed = try engine.dismissSucceededPendingItems(
            itemOperationIDs: mapping,
            succeededOperationIDs: [opA, opC]
        )
        #expect(dismissed == [itemA.id])

        let remaining = try engine.listPendingItems()
        let remainingIDs = Set(remaining.map(\.id))
        #expect(!remainingIDs.contains(itemA.id))
        #expect(remainingIDs.contains(itemB.id))
        #expect(remainingIDs.contains(itemC.id))
    }

    @Test("AIActionPlan decodes legacy payloads without fallback diagnostics and preserves new fields")
    func aiActionPlanBackwardCompatibleCodable() throws {
        let id = UUID()
        let legacyJSON = """
            {
              "id": "\(id.uuidString)",
              "origin": {"intentOmnibar": {}},
              "title": "旧版收件箱计划",
              "summary": "移动 1 个文件",
              "providerName": "Gotoo 本地引擎",
              "isCloudSuggestion": false,
              "createdAt": 0,
              "operations": []
            }
            """
        let decodedLegacy = try JSONDecoder().decode(AIActionPlan.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.id == id)
        #expect(decodedLegacy.fallbackReason == nil)
        #expect(decodedLegacy.attemptedProviders.isEmpty)

        let diagnosticPlan = AIActionPlan(
            origin: .intentOmnibar,
            title: "整理发票",
            summary: "按年份归档",
            providerName: "Gotoo 本地规则语义引擎",
            isCloudSuggestion: false,
            operations: [],
            fallbackReason: "本地模型：未安装模型「qwen2.5:7b」",
            attemptedProviders: ["Apple 端侧智能", "本地模型"]
        )
        let encoded = try JSONEncoder().encode(diagnosticPlan)
        let roundTripped = try JSONDecoder().decode(AIActionPlan.self, from: encoded)
        #expect(roundTripped.fallbackReason == diagnosticPlan.fallbackReason)
        #expect(roundTripped.attemptedProviders == ["Apple 端侧智能", "本地模型"])
    }

    @Test("OpenAICompatibleProvider parses /models and /api/tags payloads and validates local and BYOK probes")
    func openAICompatibleModelAndRemoteProbes() async throws {
        // 1. Model list parsing and :latest normalization
        let openAIModelsJSON = Data(#"{"data":[{"id":"gpt-4o-mini"},{"id":"qwen2.5:7b"}]}"#.utf8)
        let parsedOpenAI = OpenAICompatibleProvider.parseModelIDs(from: openAIModelsJSON)
        #expect(parsedOpenAI == ["gpt-4o-mini", "qwen2.5:7b"])

        let ollamaTagsJSON = Data(#"{"models":[{"name":"llama3:latest"},{"name":"qwen2.5:14b"}]}"#.utf8)
        let parsedOllama = OpenAICompatibleProvider.parseModelIDs(from: ollamaTagsJSON)
        #expect(parsedOllama == ["llama3:latest", "qwen2.5:14b"])

        #expect(OpenAICompatibleProvider.isModelInstalled("llama3", in: ["llama3:latest"]))
        #expect(OpenAICompatibleProvider.isModelInstalled("llama3:latest", in: ["llama3:latest"]))
        #expect(!OpenAICompatibleProvider.isModelInstalled("qwen2.5:7b", in: ["qwen2.5:14b"]))

        // 2. Local loopback availability verifies installed vs missing model
        let mock = MockAIProbeURLProtocol.makeSession()
        defer { mock.invalidate() }
        let mockSession = mock.session

        mock.setHandler { req in
            let url = req.url!
            if url.path.hasSuffix("/models") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"data":[{"id":"llama3:latest"}]}"#.utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        let installedLocal = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "本地模型",
            isCloud: false,
            baseURL: "http://127.0.0.1:11434/v1",
            modelName: "llama3",
            apiKey: nil,
            sessionOverride: mockSession
        )
        let installedAvail = await installedLocal.availability()
        #expect(installedAvail.isAvailable)

        let missingLocal = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "本地模型",
            isCloud: false,
            baseURL: "http://127.0.0.1:11434/v1",
            modelName: "qwen2.5:7b",
            apiKey: nil,
            sessionOverride: mockSession
        )
        let missingAvail = await missingLocal.availability()
        #expect(!missingAvail.isAvailable)
        #expect(missingAvail.reason.contains("qwen2.5:7b"))

        // 3. On-demand remote BYOK probe validates Bearer auth, missing model, and HTTPS
        mock.setHandler { req in
            let url = req.url!
            let auth = req.value(forHTTPHeaderField: "Authorization")
            if auth != "Bearer sk-valid-test" {
                let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"error":"unauthorized"}"#.utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"data":[{"id":"gpt-4o-mini"}]}"#.utf8))
        }

        let validCloud = OpenAICompatibleProvider(
            providerID: "cloud-byok",
            displayName: "云端模型 (BYOK)",
            isCloud: true,
            baseURL: "https://192.0.2.1/v1",
            modelName: "gpt-4o-mini",
            apiKey: "sk-valid-test",
            sessionOverride: mockSession
        )
        let validCloudAvail = await validCloud.probeRemoteAvailability()
        #expect(validCloudAvail.isAvailable)

        let badKeyCloud = OpenAICompatibleProvider(
            providerID: "cloud-byok",
            displayName: "云端模型 (BYOK)",
            isCloud: true,
            baseURL: "https://192.0.2.1/v1",
            modelName: "gpt-4o-mini",
            apiKey: "sk-wrong-key",
            sessionOverride: mockSession
        )
        let badKeyAvail = await badKeyCloud.probeRemoteAvailability()
        #expect(!badKeyAvail.isAvailable)
        #expect(badKeyAvail.reason.contains("401"))

        let missingModelCloud = OpenAICompatibleProvider(
            providerID: "cloud-byok",
            displayName: "云端模型 (BYOK)",
            isCloud: true,
            baseURL: "https://192.0.2.1/v1",
            modelName: "gpt-5-nonexistent",
            apiKey: "sk-valid-test",
            sessionOverride: mockSession
        )
        let missingModelAvail = await missingModelCloud.probeRemoteAvailability()
        #expect(!missingModelAvail.isAvailable)
        #expect(missingModelAvail.reason.contains("gpt-5-nonexistent"))

        let insecureCloud = OpenAICompatibleProvider(
            providerID: "cloud-byok",
            displayName: "云端模型 (BYOK)",
            isCloud: true,
            baseURL: "http://api.example.com/v1",
            modelName: "gpt-4o-mini",
            apiKey: "sk-valid-test",
            sessionOverride: mockSession
        )
        let insecureAvail = await insecureCloud.probeRemoteAvailability()
        #expect(!insecureAvail.isAvailable)
        #expect(insecureAvail.reason.contains("HTTPS"))
    }

    @Test("AIProviderRouter records fallbackReason and attemptedProviders when preferred provider fails")
    func routerRecordsFallbackDiagnostics() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let invoice = dir.appendingPathComponent("2026_Acme_Invoice.pdf")
        try Data("invoice".utf8).write(to: invoice)

        let summary = FileContextSummary(
            path: invoice.path,
            name: invoice.lastPathComponent,
            isDirectory: false,
            kind: "PDF",
            sizeBytes: 7,
            modifiedAt: Date(),
            ocrSnippet: "Acme Invoice 2026"
        )
        let request = AIPlanningRequest(intent: "整理发票", targetDirectory: dir, files: [summary])
        let router = AIProviderRouter()
        let failing = MockFailingAIProvider(
            providerID: "mock-ollama",
            displayName: "本地模型",
            isCloud: false,
            errorMessage: "模型服务连接超时"
        )

        let plan = await router.planOrganization(
            request: request,
            providers: [failing, DeterministicPlanner()],
            settings: AISettings()
        )
        #expect(plan.providerName == DeterministicPlanner().displayName)
        #expect(plan.attemptedProviders == ["本地模型"])
        #expect(plan.fallbackReason?.contains("本地模型") == true)
        #expect(plan.fallbackReason?.contains("模型服务连接超时") == true)

        let renameResult = await router.suggestRenamesWithDiagnostics(
            files: [summary],
            pattern: "{date}_{name}",
            providers: [failing, DeterministicPlanner()],
            settings: AISettings()
        )
        #expect(renameResult.providerName == DeterministicPlanner().displayName)
        #expect(renameResult.attemptedProviders == ["本地模型"])
        #expect(renameResult.fallbackReason?.contains("模型服务连接超时") == true)
    }
}

private struct MockFailingAIProvider: AIPlanningProvider {
    let providerID: String
    let displayName: String
    let isCloud: Bool
    let errorMessage: String

    func availability() async -> AIProviderAvailability {
        AIProviderAvailability(isAvailable: true, displayName: displayName, reason: "mock ready")
    }

    func proposeOrganizationPlan(_ request: AIPlanningRequest) async throws -> AIActionPlan {
        throw NSError(domain: "GotooAITests", code: 503, userInfo: [NSLocalizedDescriptionKey: errorMessage])
    }

    func suggestSemanticRenames(files: [FileContextSummary], pattern: String) async throws -> [AIRenameSuggestion] {
        throw NSError(domain: "GotooAITests", code: 503, userInfo: [NSLocalizedDescriptionKey: errorMessage])
    }
}

private final class MockAIProbeURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let sessionHeader = "X-Gotoo-MockAIProbe-SessionID"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    final class ScopedSession: Sendable {
        let session: URLSession
        private let id: String

        fileprivate init(id: String, session: URLSession) {
            self.id = id
            self.session = session
        }

        func setHandler(_ newHandler: Handler?) {
            MockAIProbeURLProtocol.setHandler(newHandler, forSessionID: id)
        }

        func invalidate() {
            MockAIProbeURLProtocol.setHandler(nil, forSessionID: id)
            session.invalidateAndCancel()
        }
    }

    static func makeSession() -> ScopedSession {
        let id = UUID().uuidString
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAIProbeURLProtocol.self]
        config.httpAdditionalHeaders = [sessionHeader: id]
        return ScopedSession(id: id, session: URLSession(configuration: config))
    }

    private static func setHandler(_ newHandler: Handler?, forSessionID id: String) {
        lock.withLock {
            handlers[id] = newHandler
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let sessionID = request.value(forHTTPHeaderField: Self.sessionHeader)
        let current = Self.lock.withLock {
            sessionID.flatMap { Self.handlers[$0] }
        }
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try current(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

extension GotooAITests {
    @Test("WatchRuleCompiler compiles Trash rules and describes Trash and Finder tag ASTs")
    func watchRuleCompilerTrashAndTagDescriptions() throws {
        let installerPrompt = "把 ~/Downloads 中超过 30 天的 dmg/pkg 安装包移入废纸篓"
        let installerRule = WatchRuleCompiler.compile(prompt: installerPrompt)
        #expect(installerRule.ast.actionKind == .moveToTrash)
        #expect(installerRule.ast.extensions == ["dmg", "pkg"])
        #expect(installerRule.ast.minAgeDays == 30)
        #expect(WatchRuleCompiler.describeAST(installerRule.ast).contains("→ 废纸篓"))

        let englishTrashRule = WatchRuleCompiler.compile(prompt: "Move old dmg files older than 14 days to Trash")
        #expect(englishTrashRule.ast.actionKind == .moveToTrash)
        #expect(englishTrashRule.ast.extensions == ["dmg"])
        #expect(englishTrashRule.ast.minAgeDays == 14)
        #expect(WatchRuleCompiler.describeAST(englishTrashRule.ast).contains("→ 废纸篓"))

        let recycleRule = WatchRuleCompiler.compile(prompt: "将超过 7 天的 pkg 移到回收站")
        #expect(recycleRule.ast.actionKind == .moveToTrash)
        #expect(WatchRuleCompiler.describeAST(recycleRule.ast).contains("→ 废纸篓"))

        let tagRule = WatchRuleCompiler.compile(prompt: "监控 ~/Downloads 中的 PDF 合同并打标签重要")
        #expect(tagRule.ast.actionKind == .addFinderTag)
        #expect(tagRule.ast.tagName == "重要")
        #expect(WatchRuleCompiler.describeAST(tagRule.ast).contains("→ 标签「重要」"))

        // Backward compatibility: decoding legacy WatchRuleAST JSON still succeeds
        let legacyJSON = """
            {"extensions":["pdf"],"nameKeywords":[],"contentKeywords":[],\
            "actionKind":"moveToFolder","destinationTemplate":"~/Documents/Sorted/{YYYY}"}
            """
        let decoded = try JSONDecoder().decode(WatchRuleAST.self, from: Data(legacyJSON.utf8))
        #expect(decoded.actionKind == .moveToFolder)
        #expect(decoded.extensions == ["pdf"])
    }

    @Test("AutoInboxEngine builds moveToTrash plans for old installers and bypasses destination loop guard")
    func autoInboxEngineBuildsTrashPlan() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let watchDir = dir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)

        let oldDMG = watchDir.appendingPathComponent("LegacyApp.dmg")
        let freshDMG = watchDir.appendingPathComponent("NewApp.dmg")
        try Data("old-installer".utf8).write(to: oldDMG)
        try Data("fresh-installer".utf8).write(to: freshDMG)

        let oldDate = Date().addingTimeInterval(-45 * 86400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldDMG.path)

        let rule = WatchRuleCompiler.compile(
            prompt: "监控 \(watchDir.path) 中超过 30 天的 dmg/pkg 安装包移入废纸篓",
            executionMode: .autoWithJournal
        )
        #expect(rule.ast.actionKind == .moveToTrash)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("trash-inbox.sqlite"))
        let engine = AutoInboxEngine(database: db)
        try engine.saveRule(rule)

        let loaded = try engine.listRules()
        #expect(loaded.count == 1)
        #expect(loaded.first?.ast.actionKind == .moveToTrash)

        let res = await engine.evaluateRule(rule)
        #expect(res.queued.isEmpty)
        #expect(res.autoPlans.count == 1)
        let plan = try #require(res.autoPlans.first)
        #expect(plan.operations.count == 1)
        #expect(plan.operations.first?.kind == .moveToTrash)
        #expect(plan.operations.first?.sourceURL?.standardizedFileURL.path == oldDMG.standardizedFileURL.path)
    }

    @Test("AIActionPlan decodes legacy JSON without fallback fields and preserves provenance diagnostics on round-trip")
    func aiActionPlanCodableBackwardsCompatibility() throws {
        let legacyJSON = """
            {
                "id": "11111111-1111-1111-1111-111111111111",
                "origin": "intentOmnibar",
                "title": "Legacy Plan",
                "summary": "From older persisted plan",
                "providerName": "Gotoo 本地规则语义引擎",
                "isCloudSuggestion": false,
                "createdAt": "2026-08-19T10:00:00Z",
                "operations": []
            }
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(AIActionPlan.self, from: Data(legacyJSON.utf8))
        #expect(decoded.title == "Legacy Plan")
        #expect(decoded.fallbackReason == nil)
        #expect(decoded.attemptedProviders.isEmpty)
        #expect(decoded.privacySkippedCount == 0)

        let plan = AIActionPlan(
            origin: .intentOmnibar,
            title: "Fallback Plan",
            summary: "Fell back cleanly",
            providerName: "Gotoo 本地规则语义引擎",
            isCloudSuggestion: false,
            operations: [],
            fallbackReason: "当前为仅限本地隐私模式，已跳过云端模型 (BYOK)",
            attemptedProviders: ["云端模型 (BYOK)", "Apple 端侧智能 (FoundationModels)", "Gotoo 本地规则语义引擎"],
            privacySkippedCount: 2
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(plan)
        let roundTripped = try decoder.decode(AIActionPlan.self, from: encoded)
        #expect(roundTripped.fallbackReason == plan.fallbackReason)
        #expect(roundTripped.attemptedProviders == plan.attemptedProviders)
        #expect(roundTripped.privacySkippedCount == 2)
    }

    @Test("AIProviderRouter records fallback reasons for privacy blocks, non-loopback endpoints, and suggestRenames")
    func providerRouterFallbackDiagnostics() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let normalFile = dir.appendingPathComponent("invoice_acme_2026-08-19.pdf")
        let secretFile = dir.appendingPathComponent(".env")
        try Data("invoice".utf8).write(to: normalFile)
        try Data("SECRET=1".utf8).write(to: secretFile)

        let normalDesc = FileContextSummary(
            path: normalFile.path,
            name: normalFile.lastPathComponent,
            isDirectory: false,
            kind: "pdf",
            sizeBytes: 64,
            modifiedAt: Date(),
            ocrSnippet: "Acme 2026-08-19"
        )
        let secretDesc = FileContextSummary(
            path: secretFile.path,
            name: secretFile.lastPathComponent,
            isDirectory: false,
            kind: "code",
            sizeBytes: 16,
            modifiedAt: Date(),
            ocrSnippet: nil
        )

        let router = AIProviderRouter()

        // 1. cloudBYOK under strictLocal should record a clear fallback reason
        var strictCloudSettings = AISettings()
        strictCloudSettings.indexedRoots = [dir.path]
        strictCloudSettings.privacyMode = .strictLocal
        strictCloudSettings.providerPreference = .cloudBYOK
        let strictPlan = await router.planOrganization(
            request: AIPlanningRequest(intent: "整理发票", targetDirectory: dir, files: [normalDesc]),
            settings: strictCloudSettings,
            cloudAPIKey: "sk-test-key"
        )
        #expect(strictPlan.providerName == "Gotoo 本地规则语义引擎")
        #expect(strictPlan.isCloudSuggestion == false)
        #expect(strictPlan.fallbackReason?.contains("仅限本地") == true)
        #expect(strictPlan.attemptedProviders.contains("云端模型 (BYOK)"))

        // 2. Non-loopback localOpenAICompatible under strictLocal should record skip reason
        var nonLoopbackSettings = AISettings()
        nonLoopbackSettings.indexedRoots = [dir.path]
        nonLoopbackSettings.privacyMode = .strictLocal
        nonLoopbackSettings.providerPreference = .localOpenAICompatible
        nonLoopbackSettings.ollamaBaseURL = "http://192.168.1.50:11434/v1"
        let nonLoopbackPlan = await router.planOrganization(
            request: AIPlanningRequest(intent: "整理文件", targetDirectory: dir, files: [normalDesc]),
            settings: nonLoopbackSettings
        )
        #expect(nonLoopbackPlan.fallbackReason?.contains("本机回环地址") == true)

        // 3. hybridOptIn with sensitive file (.env) must still block cloud via PrivacyGuard
        var hybridSettings = AISettings()
        hybridSettings.indexedRoots = [dir.path]
        hybridSettings.privacyMode = .hybridOptIn
        hybridSettings.providerPreference = .cloudBYOK
        let blockedPlan = await router.planOrganization(
            request: AIPlanningRequest(intent: "整理文件", targetDirectory: dir, files: [normalDesc, secretDesc]),
            settings: hybridSettings,
            cloudAPIKey: "sk-test-key"
        )
        #expect(blockedPlan.isCloudSuggestion == false)
        #expect(blockedPlan.fallbackReason?.contains("隐私保护") == true)

        // 4. suggestRenames returns typed AIRenameResult with provenance & fallback diagnostics
        let renameResult = await router.suggestRenames(
            files: [normalDesc, secretDesc],
            pattern: "{date}_{vendor}_{kind}",
            settings: hybridSettings,
            cloudAPIKey: "sk-test-key"
        )
        #expect(renameResult.providerName == "Gotoo 本地规则语义引擎")
        #expect(renameResult.isCloudSuggestion == false)
        #expect(renameResult.fallbackReason != nil)
        #expect(!renameResult.attemptedProviders.isEmpty)
    }

    @Test("AIProviderRouter.sanitizeProviderError produces concise messages without leaking secrets or raw HTTP bodies")
    func sanitizeProviderErrorRedactsSensitiveDetails() {
        let authErr = NSError(
            domain: "GotooAI",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: "HTTP 401: {\"error\":\"Invalid API key sk-live-secret-99999\"}"]
        )
        let sanitizedAuth = AIProviderRouter.sanitizeProviderError(authErr, providerName: "云端模型 (BYOK)")
        #expect(sanitizedAuth.contains("鉴权失败"))
        #expect(!sanitizedAuth.contains("sk-live-secret-99999"))
        #expect(!sanitizedAuth.contains("Invalid API key"))

        let timeoutErr = URLError(.timedOut)
        let sanitizedTimeout = AIProviderRouter.sanitizeProviderError(timeoutErr, providerName: "本地模型")
        #expect(sanitizedTimeout.contains("超时"))

        let connectErr = URLError(.cannotConnectToHost)
        let sanitizedConnect = AIProviderRouter.sanitizeProviderError(connectErr, providerName: "本地模型")
        #expect(sanitizedConnect.contains("未连接"))

        let rateLimitErr = NSError(
            domain: "GotooAI",
            code: 429,
            userInfo: [NSLocalizedDescriptionKey: "HTTP 429: raw stack trace body"]
        )
        let sanitizedRateLimit = AIProviderRouter.sanitizeProviderError(rateLimitErr, providerName: "云端模型 (BYOK)")
        #expect(sanitizedRateLimit.contains("过于频繁"))
        #expect(!sanitizedRateLimit.contains("raw stack trace body"))
    }

    @Test("OpenAICompatibleProvider cloud mode blocks non-public hosts, forbidden DNS targets, and cross-origin POST redirects")
    func cloudProviderBlocksNonPublicHostsAndUnsafeRedirects() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sampleReq = AIPlanningRequest(intent: "整理文件", targetDirectory: dir, files: [])

        let forbiddenHosts = [
            "127.0.0.1",
            "localhost",
            "localhost.",
            "[::1]",
            "[::ffff:127.0.0.1]",
            "169.254.169.254",
            "10.0.0.1",
            "172.16.0.1",
            "192.168.1.1",
            "0.0.0.0",
            "[fe80::1]",
            "[fc00::1]",
            "100.64.0.1",
            "224.0.0.1",
            "2130706433",
        ]

        let sourceURL = try #require(URL(string: "https://192.0.2.1/v1/chat/completions"))

        for host in forbiddenHosts {
            let baseURL = "https://\(host)/v1"
            let targetURL = try #require(URL(string: "\(baseURL)/chat/completions"))

            #expect(
                !OpenAICompatibleProvider.isAllowedRedirect(from: sourceURL, to: targetURL, isCloud: true),
                "Expected cloud redirect to \(host) to be blocked"
            )

            let provider = OpenAICompatibleProvider(
                providerID: "cloud-byok",
                displayName: "云端模型 (BYOK)",
                isCloud: true,
                baseURL: baseURL,
                modelName: "gpt-4o-mini",
                apiKey: "sk-test-key"
            )

            let avail = await provider.availability()
            #expect(!avail.isAvailable, "Expected cloud availability to reject \(host)")

            let probeAvail = await provider.probeRemoteAvailability()
            #expect(!probeAvail.isAvailable, "Expected cloud probeRemoteAvailability to reject \(host)")

            var threw = false
            do {
                _ = try await provider.proposeOrganizationPlan(sampleReq)
            } catch {
                threw = true
            }
            #expect(threw, "Expected cloud sendChatCompletion to reject \(host)")
        }

        // Zone IDs and trailing dots are normalized and rejected by OutboundHostPolicy
        #expect(OutboundHostPolicy.isForbiddenHost("fe80::1"))
        #expect(OutboundHostPolicy.isForbiddenHost("fe80::1%en0"))
        #expect(OutboundHostPolicy.isForbiddenHost("[fe80::1%en0]"))
        #expect(OutboundHostPolicy.isForbiddenHost("sub.localhost."))

        // Public HTTPS endpoints and redirects remain allowed (using RFC 5737 TEST-NET IP literals for offline determinism)
        let publicRedirect = try #require(URL(string: "https://198.51.100.2/v1/chat/completions"))
        #expect(OpenAICompatibleProvider.isAllowedRedirect(from: sourceURL, to: publicRedirect, isCloud: true))

        let testNetURL = try #require(URL(string: "https://192.0.2.1:11434/v1/chat/completions"))
        #expect(OpenAICompatibleProvider.isAllowedRedirect(from: sourceURL, to: testNetURL, isCloud: true))

        let publicTestNetProvider = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "远程模型",
            isCloud: true,
            baseURL: "https://192.0.2.1:11434/v1",
            modelName: "qwen2.5:7b",
            apiKey: nil
        )
        let testNetAvail = await publicTestNetProvider.availability()
        #expect(testNetAvail.isAvailable)

        // DNS resolution policy blocks hostnames resolving to any non-public IP and allows public IPs
        #expect(
            OutboundHostPolicy.resolvesToForbiddenIP("rebind.example.test") { _ in
                ["192.0.2.1", "127.0.0.1"]
            }
        )
        #expect(
            OutboundHostPolicy.resolvesToForbiddenIP("metadata.example.test") { _ in
                ["169.254.169.254"]
            }
        )
        #expect(
            OutboundHostPolicy.resolvesToForbiddenIP("ipv6-linklocal.example.test") { _ in
                ["fe80::1"]
            }
        )
        #expect(
            !OutboundHostPolicy.resolvesToForbiddenIP("public.example.test") { _ in
                ["192.0.2.1", "2001:db8::1"]
            }
        )

        // Throwing POSIX DNS helper resolves IP literals and reports typed DNSResolutionError on failure
        let resolvedLoopback = try OutboundHostPolicy.resolveHostAddresses("127.0.0.1")
        #expect(resolvedLoopback.contains("127.0.0.1"))

        do {
            _ = try OutboundHostPolicy.resolveHostAddresses("")
            Issue.record("Expected OutboundHostPolicy.resolveHostAddresses to throw DNSResolutionError for empty host")
        } catch let error as OutboundHostPolicy.DNSResolutionError {
            #expect(error.host.isEmpty)
            #expect(error.status != 0)
            #expect(!error.detail.isEmpty)
        }

        // Cloud session redirect validator blocks cross-origin POST redirects while allowing same-origin POST and cross-origin GET
        var crossOriginPost = URLRequest(url: publicRedirect)
        crossOriginPost.httpMethod = "POST"
        crossOriginPost.httpBody = Data(#"{"messages":[]}"#.utf8)
        #expect(
            OpenAICompatibleProvider.validatedCloudRedirectRequest(
                sourceURL: sourceURL,
                responseURL: sourceURL,
                request: crossOriginPost
            ) == nil
        )

        let sameOriginURL = try #require(URL(string: "https://192.0.2.1/v2/chat/completions"))
        var sameOriginPost = URLRequest(url: sameOriginURL)
        sameOriginPost.httpMethod = "POST"
        sameOriginPost.httpBody = Data(#"{"messages":[]}"#.utf8)
        #expect(
            OpenAICompatibleProvider.validatedCloudRedirectRequest(
                sourceURL: sourceURL,
                responseURL: sourceURL,
                request: sameOriginPost
            ) != nil
        )

        var crossOriginGet = URLRequest(url: publicRedirect)
        crossOriginGet.httpMethod = "GET"
        #expect(
            OpenAICompatibleProvider.validatedCloudRedirectRequest(
                sourceURL: sourceURL,
                responseURL: sourceURL,
                request: crossOriginGet
            ) != nil
        )

        let metadataRedirect = try #require(URL(string: "https://169.254.169.254/latest/meta-data"))
        var metadataGet = URLRequest(url: metadataRedirect)
        metadataGet.httpMethod = "GET"
        #expect(
            OpenAICompatibleProvider.validatedCloudRedirectRequest(
                sourceURL: sourceURL,
                responseURL: sourceURL,
                request: metadataGet
            ) == nil
        )
    }

    @Test("OutboundHostPolicy fails closed on DNS errors/empty/invalid results and blocks IPv6 transition prefixes")
    func outboundHostPolicyFailClosedDNSAndIPv6Prefixes() throws {
        // 1. Fail-closed DNS validation: empty results, resolver errors, non-IP literals, and unresolvable hosts
        #expect(OutboundHostPolicy.resolvesToForbiddenIP("unresolvable.invalid", resolver: { _ in [] }))
        #expect(
            OutboundHostPolicy.resolvesToForbiddenIP("error.invalid") { host in
                throw OutboundHostPolicy.DNSResolutionError(host: host, status: -1, detail: "simulated dns failure")
            }
        )
        #expect(OutboundHostPolicy.resolvesToForbiddenIP("invalid-entry.example.test", resolver: { _ in ["not-an-ip"] }))
        #expect(OutboundHostPolicy.resolvesToForbiddenIP("blank-entry.example.test", resolver: { _ in [""] }))
        #expect(
            OutboundHostPolicy.resolvesToForbiddenIP("mixed-invalid.example.test", resolver: { _ in ["192.0.2.1", "localhost"] })
        )
        #expect(OutboundHostPolicy.resolvesToForbiddenIP("nonexistent.invalid"))

        // allowLoopbackForTesting preserves local test server access on 127.0.0.0/8 and ::1
        #expect(!OutboundHostPolicy.resolvesToForbiddenIP("127.0.0.1", allowLoopbackForTesting: true))
        #expect(!OutboundHostPolicy.resolvesToForbiddenIP("::1", allowLoopbackForTesting: true))
        #expect(
            !OutboundHostPolicy.resolvesToForbiddenIP(
                "local-alias.test",
                allowLoopbackForTesting: true,
                resolver: { _ in ["127.0.0.1", "::1"] }
            )
        )
        #expect(
            OutboundHostPolicy.resolvesToForbiddenIP(
                "local-alias.test",
                allowLoopbackForTesting: false,
                resolver: { _ in ["127.0.0.1"] }
            )
        )
        #expect(!OutboundHostPolicy.isPrivateOrLinkLocalIPHost("::1"))
        #expect(OutboundHostPolicy.isForbiddenHost("::1"))
        #expect(!OutboundHostPolicy.isForbiddenHost("::1", allowLoopbackForTesting: true))

        // 2. Non-public IPv6 transition & special-purpose prefixes are blocked in both host checks and DNS results
        let forbiddenIPv6Hosts = [
            "64:ff9b::169.254.169.254",
            "64:ff9b::1",
            "64:ff9b:1::1",
            "64:ff9b:1:ffff::1",
            "2002:a9fe:a9fe::",
            "2002:7f00:0001::",
            "2001:0000::1",
            "2001::1",
            "fec0::1",
            "feff::1",
            "100::1",
            "100::ffff",
            "::169.254.169.254",
            "::127.0.0.1",
            "::0.0.0.2",
            "::ffff:0:169.254.169.254",
            "::ffff:0:0:1",
        ]

        for host in forbiddenIPv6Hosts {
            #expect(OutboundHostPolicy.isPrivateOrLinkLocalIPHost(host), "Expected isPrivateOrLinkLocalIPHost to block \(host)")
            #expect(OutboundHostPolicy.isForbiddenHost(host), "Expected isForbiddenHost to block \(host)")
            #expect(
                OutboundHostPolicy.isForbiddenHost("[\(host)]"),
                "Expected isForbiddenHost to block bracketed [\(host)]"
            )
            #expect(
                OutboundHostPolicy.isForbiddenHost(host, allowLoopbackForTesting: true),
                "Expected isForbiddenHost(allowLoopbackForTesting: true) to still block \(host)"
            )
            #expect(
                OutboundHostPolicy.resolvesToForbiddenIP("ipv6-target.example.test", resolver: { _ in [host] }),
                "Expected resolvesToForbiddenIP to block DNS result \(host)"
            )
        }

        // 3. Public IPv6 addresses (including 2001:db8::1 fixture and public IPv4-mapped) remain allowed
        let allowedIPv6Hosts = [
            "2001:db8::1",
            "2001:4860:4860::8888",
            "2606:4700:4700::1111",
            "::ffff:192.0.2.1",
        ]
        for host in allowedIPv6Hosts {
            #expect(!OutboundHostPolicy.isPrivateOrLinkLocalIPHost(host), "Expected \(host) to be allowed")
            #expect(!OutboundHostPolicy.isForbiddenHost(host), "Expected \(host) to be allowed")
            #expect(
                !OutboundHostPolicy.resolvesToForbiddenIP("public-v6.example.test", resolver: { _ in [host] }),
                "Expected resolvesToForbiddenIP to allow \(host)"
            )
        }
    }

    @Test("PrivacyGuard per-path AI permissions honor longest prefix override, symlink fail-closed, and sensitive file blocking")
    func perPathAIPermissionLongestPrefixAndSymlinkFailClosed() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let publicDir = dir.appendingPathComponent("work/public", isDirectory: true)
        let privateDir = publicDir.appendingPathComponent("private", isDirectory: true)
        let secretDir = dir.appendingPathComponent("secret", isDirectory: true)
        try FileManager.default.createDirectory(at: privateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secretDir, withIntermediateDirectories: true)

        let publicDoc = publicDir.appendingPathComponent("doc.txt")
        let privateDoc = privateDir.appendingPathComponent("doc2.txt")
        let secretNote = secretDir.appendingPathComponent("note.txt")
        let envFile = publicDir.appendingPathComponent(".env")
        let escapeLink = publicDir.appendingPathComponent("escape.txt")
        try Data("public".utf8).write(to: publicDoc)
        try Data("private".utf8).write(to: privateDoc)
        try Data("secret".utf8).write(to: secretNote)
        try Data("TOKEN=1".utf8).write(to: envFile)
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: secretNote)

        var strictSettings = AISettings()
        strictSettings.privacyMode = .strictLocal
        strictSettings.setPathPermission(.allowCloud, forPath: publicDir.path)
        strictSettings.setPathPermission(.localOnly, forPath: privateDir.path)

        let pubDetail = PrivacyGuard.effectivePathPermissionDetail(for: publicDoc, settings: strictSettings)
        #expect(pubDetail.permission == .allowCloud)
        #expect(pubDetail.isFromPathRule == true)
        #expect(PrivacyGuard.cloudAccessEvaluation(for: [publicDoc], settings: strictSettings) == .allowed)
        #expect(PrivacyGuard.canSendToCloud(urls: [publicDoc], settings: strictSettings) == true)

        let privDetail = PrivacyGuard.effectivePathPermissionDetail(for: privateDoc, settings: strictSettings)
        #expect(privDetail.permission == .localOnly)
        #expect(privDetail.isFromPathRule == true)
        if case .blockedByPathRule(let matchedPath) = PrivacyGuard.cloudAccessEvaluation(for: [privateDoc], settings: strictSettings) {
            #expect(matchedPath == privateDir.standardizedFileURL.path)
        } else {
            Issue.record("Expected blockedByPathRule for nested local-only folder")
        }
        #expect(PrivacyGuard.canSendToCloud(urls: [privateDoc], settings: strictSettings) == false)

        // Symlink inside allowCloud folder targeting strictLocal parent must fail closed to localOnly.
        let linkDetail = PrivacyGuard.effectivePathPermissionDetail(for: escapeLink, settings: strictSettings)
        #expect(linkDetail.permission == .localOnly)
        #expect(PrivacyGuard.canSendToCloud(urls: [escapeLink], settings: strictSettings) == false)

        // Sensitive files stay blocked even under an allowCloud path rule.
        if case .blockedBySensitiveFile(let count) = PrivacyGuard.cloudAccessEvaluation(for: [envFile], settings: strictSettings) {
            #expect(count == 1)
        } else {
            Issue.record("Expected blockedBySensitiveFile for .env inside allowCloud folder")
        }
        #expect(PrivacyGuard.canSendToCloud(urls: [envFile], settings: strictSettings) == false)

        var hybridSettings = AISettings()
        hybridSettings.privacyMode = .hybridOptIn
        hybridSettings.setPathPermission(.localOnly, forPath: privateDir.path)

        let hybridPubDetail = PrivacyGuard.effectivePathPermissionDetail(for: publicDoc, settings: hybridSettings)
        #expect(hybridPubDetail.permission == .allowCloud)
        #expect(hybridPubDetail.isFromPathRule == false)
        #expect(PrivacyGuard.cloudAccessEvaluation(for: [publicDoc], settings: hybridSettings) == .allowed)

        let hybridPrivDetail = PrivacyGuard.effectivePathPermissionDetail(for: privateDoc, settings: hybridSettings)
        #expect(hybridPrivDetail.permission == .localOnly)
        #expect(hybridPrivDetail.isFromPathRule == true)
        if case .blockedByPathRule(let matchedPath) = PrivacyGuard.cloudAccessEvaluation(for: [privateDoc], settings: hybridSettings) {
            #expect(matchedPath == privateDir.standardizedFileURL.path)
        } else {
            Issue.record("Expected blockedByPathRule under hybridOptIn with explicit localOnly rule")
        }
    }

    @Test("AIProviderRouter builds and enforces per-path cloud and local-only permissions")
    func providerRouterRespectsPerPathAIPermissions() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let publicDir = dir.appendingPathComponent("work/public", isDirectory: true)
        let privateDir = publicDir.appendingPathComponent("private", isDirectory: true)
        try FileManager.default.createDirectory(at: privateDir, withIntermediateDirectories: true)

        let publicDoc = publicDir.appendingPathComponent("quarterly-report.pdf")
        let privateDoc = privateDir.appendingPathComponent("salary-notes.pdf")
        try Data("report".utf8).write(to: publicDoc)
        try Data("salary".utf8).write(to: privateDoc)

        let router = AIProviderRouter()
        var strictWithRules = AISettings()
        strictWithRules.privacyMode = .strictLocal
        strictWithRules.providerPreference = .auto
        strictWithRules.setPathPermission(.allowCloud, forPath: publicDir.path)
        strictWithRules.setPathPermission(.localOnly, forPath: privateDir.path)

        let publicChain = router.buildProviders(settings: strictWithRules, cloudAPIKey: "sk-test-key", targetURLs: [publicDoc])
        #expect(publicChain.map(\.providerID).contains("cloud-byok"))

        let privateChain = router.buildProviders(settings: strictWithRules, cloudAPIKey: "sk-test-key", targetURLs: [privateDoc])
        #expect(!privateChain.map(\.providerID).contains("cloud-byok"))

        var hybridWithPrivateRule = AISettings()
        hybridWithPrivateRule.privacyMode = .hybridOptIn
        hybridWithPrivateRule.providerPreference = .cloudBYOK
        hybridWithPrivateRule.indexedRoots = [dir.path]
        hybridWithPrivateRule.setPathPermission(.localOnly, forPath: privateDir.path)

        let privateDesc = FileContextSummary(
            path: privateDoc.path,
            name: privateDoc.lastPathComponent,
            isDirectory: false,
            kind: "pdf",
            sizeBytes: 32,
            modifiedAt: Date(),
            ocrSnippet: "Salary review"
        )
        let plan = await router.planOrganization(
            request: AIPlanningRequest(intent: "整理文档", targetDirectory: privateDir, files: [privateDesc]),
            settings: hybridWithPrivateRule,
            cloudAPIKey: "sk-test-key"
        )
        #expect(plan.isCloudSuggestion == false)
        #expect(plan.fallbackReason?.contains("路径权限规则") == true)
        #expect(plan.fallbackReason?.contains("仅限本地 AI") == true)
    }

    @Test("AISettings indexedRoots helpers and PrivacyGuard.ensureGotooIgnoreFile control indexing and sensitivity")
    func indexedRootsAndGotooIgnoreTemplate() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let customRoot = dir.appendingPathComponent("Projects/ClientWork", isDirectory: true)
        let nestedDir = customRoot.appendingPathComponent("private-drafts", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        let allowedFile = customRoot.appendingPathComponent("proposal.md")
        let draftFile = nestedDir.appendingPathComponent("draft.md")
        try Data("proposal".utf8).write(to: allowedFile)
        try Data("draft".utf8).write(to: draftFile)

        var settings = AISettings()
        #expect(!PrivacyGuard.shouldIndex(url: allowedFile, settings: settings))
        let addedFirst = settings.addIndexedRoot(customRoot.path)
        #expect(addedFirst)
        let addedDuplicate = settings.addIndexedRoot(customRoot.path)
        #expect(!addedDuplicate)
        #expect(PrivacyGuard.shouldIndex(url: allowedFile, settings: settings))

        let ignoreURL = try PrivacyGuard.ensureGotooIgnoreFile(in: customRoot)
        #expect(FileManager.default.fileExists(atPath: ignoreURL.path))
        let initialContent = try String(contentsOf: ignoreURL, encoding: .utf8)
        #expect(initialContent.contains("# Gotoo AI & MCP ignore rules"))
        #expect(PrivacyGuard.shouldIndex(url: draftFile, settings: settings))

        try "private-drafts/\n".write(to: ignoreURL, atomically: true, encoding: .utf8)
        let ignoreURLAgain = try PrivacyGuard.ensureGotooIgnoreFile(in: customRoot)
        #expect(ignoreURLAgain == ignoreURL)
        #expect(try String(contentsOf: ignoreURL, encoding: .utf8) == "private-drafts/\n")

        let loadedIgnore = PrivacyGuard.loadGotooIgnore(around: nestedDir)
        #expect(PrivacyGuard.isSensitive(url: draftFile, ignorePatterns: loadedIgnore))
        #expect(!PrivacyGuard.shouldIndex(url: draftFile, settings: settings))
        #expect(PrivacyGuard.shouldIndex(url: allowedFile, settings: settings))

        settings.removeIndexedRoot(customRoot.path)
        #expect(!PrivacyGuard.shouldIndex(url: allowedFile, settings: settings))
        settings.resetIndexedRootsToDefaults()
        #expect(settings.indexedRoots == AISettings.defaultIndexedRoots())
    }

    @Test("MCPServerBridge hot-reloads settings.json on mtime change for propose_file_plan and search_semantic")
    func mcpBridgeHotReloadsSettingsJSON() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let initialRoot = dir.appendingPathComponent("InitialRoot", isDirectory: true)
        let newRoot = dir.appendingPathComponent("ClientWork", isDirectory: true)
        try FileManager.default.createDirectory(at: initialRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: newRoot, withIntermediateDirectories: true)

        let targetFile = newRoot.appendingPathComponent("roadmap.md")
        try Data("roadmap alpha project notes".utf8).write(to: targetFile)

        let dbURL = dir.appendingPathComponent("mcp-reload.sqlite")
        let db = try SQLiteDatabase(url: dbURL)
        let store = SemanticIndexStore(database: db)
        let ctxURL = dir.appendingPathComponent("workspace-context.json")
        let pendingDir = dir.appendingPathComponent("PendingPlans", isDirectory: true)
        let settingsURL = dir.appendingPathComponent("settings.json")

        func writeSettings(_ ai: AISettings) throws {
            let aiData = try JSONEncoder().encode(ai)
            let aiObj = try JSONSerialization.jsonObject(with: aiData)
            let wrapper: [String: Any] = ["ai": aiObj]
            let data = try JSONSerialization.data(withJSONObject: wrapper, options: [.prettyPrinted])
            try data.write(to: settingsURL, options: .atomic)
        }

        var initialSettings = AISettings()
        initialSettings.indexedRoots = [initialRoot.path]
        try writeSettings(initialSettings)

        var indexSettings = AISettings()
        indexSettings.indexedRoots = [newRoot.path]
        _ = await store.indexDirectory(newRoot, settings: indexSettings, recursive: true, maxFiles: 50, respectAllowedRoots: false)

        let bridge = MCPServerBridge(
            indexStore: store,
            contextURL: ctxURL,
            pendingPlansDir: pendingDir,
            settings: initialSettings,
            settingsURL: settingsURL
        )

        let proposeReqObj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 10,
            "method": "tools/call",
            "params": [
                "name": "gotoo_propose_file_plan",
                "arguments": [
                    "title": "Rename roadmap",
                    "operations": [
                        [
                            "kind": "rename",
                            "source_path": targetFile.path,
                            "destination_path": newRoot.appendingPathComponent("roadmap-v2.md").path,
                            "rationale": "Version bump",
                        ]
                    ],
                ],
            ],
        ]
        let proposeReqStr = String(data: try JSONSerialization.data(withJSONObject: proposeReqObj), encoding: .utf8)!

        let firstResp = try #require(await bridge.handleJSONLine(proposeReqStr))
        #expect(firstResp.contains("\"isError\":true") || firstResp.contains("\"isError\" : true"))

        var updatedSettings = initialSettings
        updatedSettings.addIndexedRoot(newRoot.path)
        try writeSettings(updatedSettings)

        let secondResp = try #require(await bridge.handleJSONLine(proposeReqStr))
        #expect(secondResp.contains("pending_human_approval"))

        let searchReqObj: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 11,
            "method": "tools/call",
            "params": [
                "name": "gotoo_search_semantic",
                "arguments": [
                    "query": "roadmap",
                    "limit": 10,
                ],
            ],
        ]
        let searchReqStr = String(data: try JSONSerialization.data(withJSONObject: searchReqObj), encoding: .utf8)!
        let searchBefore = try #require(await bridge.handleJSONLine(searchReqStr))
        #expect(searchBefore.contains("roadmap.md"))

        updatedSettings.customIgnorePatterns = ["roadmap.md"]
        try writeSettings(updatedSettings)

        let searchAfter = try #require(await bridge.handleJSONLine(searchReqStr))
        #expect(!searchAfter.contains("roadmap.md"))
    }

    @Test("MCPServerBridge gotoo_search_semantic enforces indexedRoots, rejects out-of-scope directories, and hot-reloads shrinking roots")
    func mcpServerBridgeSearchEnforcesAllowedRoots() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let allowedRoot = dir.appendingPathComponent("AllowedWorkspace", isDirectory: true)
        let ignoredSubdir = allowedRoot.appendingPathComponent("private-drafts", isDirectory: true)
        let removedRoot = dir.appendingPathComponent("RemovedWorkspace", isDirectory: true)
        let outsideRoot = dir.appendingPathComponent("OutsideWorkspace", isDirectory: true)
        try FileManager.default.createDirectory(at: ignoredSubdir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: removedRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideRoot, withIntermediateDirectories: true)

        try "private-drafts/\n".write(
            to: allowedRoot.appendingPathComponent(".gotooignore"),
            atomically: true,
            encoding: .utf8
        )

        let allowedDoc = allowedRoot.appendingPathComponent("quarterly_budget_allowed.txt")
        let removedDoc = removedRoot.appendingPathComponent("quarterly_budget_removed.txt")
        let outsideDoc = outsideRoot.appendingPathComponent("quarterly_budget_outside.txt")
        try Data("Project Zephyr quarterly budget summary".utf8).write(to: allowedDoc)
        try Data("Project Zephyr quarterly budget Zephyr Zephyr confidential".utf8).write(to: removedDoc)
        try Data("Project Zephyr quarterly budget outside Zephyr".utf8).write(to: outsideDoc)

        let escapingSymlink = allowedRoot.appendingPathComponent("escape_link")
        try FileManager.default.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideRoot)

        let db = try SQLiteDatabase(url: dir.appendingPathComponent("mcp-search-roots.sqlite"))
        let store = SemanticIndexStore(database: db)
        let ctxURL = dir.appendingPathComponent("workspace-context.json")
        let pendingDir = dir.appendingPathComponent("PendingPlans", isDirectory: true)
        let settingsURL = dir.appendingPathComponent("settings.json")

        var indexSettings = AISettings()
        indexSettings.indexedRoots = [allowedRoot.path, removedRoot.path, outsideRoot.path]
        _ = await store.indexDirectory(allowedRoot, settings: indexSettings, recursive: true, maxFiles: 50, respectAllowedRoots: false)
        _ = await store.indexDirectory(removedRoot, settings: indexSettings, recursive: true, maxFiles: 50, respectAllowedRoots: false)
        _ = await store.indexDirectory(outsideRoot, settings: indexSettings, recursive: true, maxFiles: 50, respectAllowedRoots: false)

        func makeSearchRequest(id: Int, query: String, directory: String? = nil, limit: Int = 10) throws -> String {
            var arguments: [String: Any] = ["query": query, "limit": limit]
            if let directory {
                arguments["directory"] = directory
            }
            let reqObj: [String: Any] = [
                "jsonrpc": "2.0",
                "id": id,
                "method": "tools/call",
                "params": [
                    "name": "gotoo_search_semantic",
                    "arguments": arguments,
                ],
            ]
            return String(data: try JSONSerialization.data(withJSONObject: reqObj), encoding: .utf8)!
        }

        func writeSettings(_ ai: AISettings) throws {
            let aiData = try JSONEncoder().encode(ai)
            let aiObj = try JSONSerialization.jsonObject(with: aiData)
            let wrapper: [String: Any] = ["ai": aiObj]
            let data = try JSONSerialization.data(withJSONObject: wrapper, options: [.prettyPrinted])
            try data.write(to: settingsURL, options: .atomic)
        }

        // 1. Empty indexedRoots must fail closed
        var emptySettings = AISettings()
        emptySettings.indexedRoots = []
        let closedBridge = MCPServerBridge(
            indexStore: store,
            contextURL: ctxURL,
            pendingPlansDir: pendingDir,
            settings: emptySettings
        )
        let closedResp = try #require(await closedBridge.handleJSONLine(try makeSearchRequest(id: 201, query: "Zephyr")))
        #expect(closedResp.contains(#""isError":true"#))
        #expect(!closedResp.contains("quarterly_budget_allowed.txt"))

        // 2. Out-of-scope, symlink-escaping, and .gotooignore directories are rejected; in-scope directory succeeds
        var scopedSettings = AISettings()
        scopedSettings.indexedRoots = [allowedRoot.path]
        let scopedBridge = MCPServerBridge(
            indexStore: store,
            contextURL: ctxURL,
            pendingPlansDir: pendingDir,
            settings: scopedSettings
        )

        let outsideDirResp = try #require(
            await scopedBridge.handleJSONLine(try makeSearchRequest(id: 202, query: "Zephyr", directory: outsideRoot.path))
        )
        #expect(outsideDirResp.contains(#""isError":true"#))

        let symlinkDirResp = try #require(
            await scopedBridge.handleJSONLine(try makeSearchRequest(id: 203, query: "Zephyr", directory: escapingSymlink.path))
        )
        #expect(symlinkDirResp.contains(#""isError":true"#))

        let ignoredDirResp = try #require(
            await scopedBridge.handleJSONLine(try makeSearchRequest(id: 204, query: "Zephyr", directory: ignoredSubdir.path))
        )
        #expect(ignoredDirResp.contains(#""isError":true"#))

        let inScopeDirResp = try #require(
            await scopedBridge.handleJSONLine(try makeSearchRequest(id: 205, query: "Zephyr", directory: allowedRoot.path))
        )
        #expect(inScopeDirResp.contains(#""isError":false"#))
        #expect(inScopeDirResp.contains("quarterly_budget_allowed.txt"))

        // 3. Previously indexed hits outside indexedRoots are filtered out and do not crowd out allowed hits when limit == 1
        let filteredResp = try #require(
            await scopedBridge.handleJSONLine(try makeSearchRequest(id: 206, query: "Zephyr", limit: 1))
        )
        #expect(filteredResp.contains(#""isError":false"#))
        #expect(filteredResp.contains("quarterly_budget_allowed.txt"))
        #expect(!filteredResp.contains("quarterly_budget_removed.txt"))
        #expect(!filteredResp.contains("quarterly_budget_outside.txt"))

        // 4. Hot-reloading settings.json when indexedRoots shrinks immediately hides removed root hits
        var initialReloadSettings = AISettings()
        initialReloadSettings.indexedRoots = [allowedRoot.path, removedRoot.path]
        try writeSettings(initialReloadSettings)

        let reloadBridge = MCPServerBridge(
            indexStore: store,
            contextURL: ctxURL,
            pendingPlansDir: pendingDir,
            settings: initialReloadSettings,
            settingsURL: settingsURL
        )
        let beforeShrink = try #require(await reloadBridge.handleJSONLine(try makeSearchRequest(id: 207, query: "Zephyr")))
        #expect(beforeShrink.contains("quarterly_budget_allowed.txt"))
        #expect(beforeShrink.contains("quarterly_budget_removed.txt"))
        #expect(!beforeShrink.contains("quarterly_budget_outside.txt"))

        var shrunkSettings = initialReloadSettings
        shrunkSettings.removeIndexedRoot(removedRoot.path)
        try writeSettings(shrunkSettings)

        let afterShrink = try #require(await reloadBridge.handleJSONLine(try makeSearchRequest(id: 208, query: "Zephyr")))
        #expect(afterShrink.contains("quarterly_budget_allowed.txt"))
        #expect(!afterShrink.contains("quarterly_budget_removed.txt"))
        #expect(!afterShrink.contains("quarterly_budget_outside.txt"))
    }

    @Test("OpenAICompatibleProvider.discoverModels queries /models, falls back to /api/tags, and enforces privacy rules")
    func openAICompatibleDiscoverModels() async throws {
        let mock = MockAIProbeURLProtocol.makeSession()
        defer { mock.invalidate() }
        let mockSession = mock.session

        // 1. Local /models returns models directly
        mock.setHandler { req in
            let url = req.url!
            if url.path.hasSuffix("/models") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"data":[{"id":"qwen2.5:7b"},{"id":"llama3.2:latest"},{"id":"qwen2.5:7b"}]}"#.utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        let localOpenAI = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "Local Model",
            isCloud: false,
            baseURL: AIProviderPreset.mlxLMStudio.baseURL,
            modelName: "qwen2.5:7b",
            apiKey: nil,
            sessionOverride: mockSession
        )
        let localRes = await localOpenAI.discoverModels()
        #expect(localRes.isSuccess)
        #expect(localRes.models == ["qwen2.5:7b", "llama3.2:latest"])

        // 2. Local /models fails -> falls back to Ollama /api/tags
        mock.setHandler { req in
            let url = req.url!
            if url.path.hasSuffix("/api/tags") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(#"{"models":[{"name":"deepseek-r1:8b"},{"name":"qwen2.5:14b"}]}"#.utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        let ollamaProvider = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "Ollama",
            isCloud: false,
            baseURL: AIProviderPreset.ollama.baseURL,
            modelName: "qwen2.5:7b",
            apiKey: nil,
            sessionOverride: mockSession
        )
        let ollamaRes = await ollamaProvider.discoverModels()
        #expect(ollamaRes.isSuccess)
        #expect(ollamaRes.models == ["deepseek-r1:8b", "qwen2.5:14b"])

        // 3. Local non-loopback is blocked
        let blockedLocal = OpenAICompatibleProvider(
            providerID: "local-openai",
            displayName: "Local",
            isCloud: false,
            baseURL: "https://api.openai.com/v1",
            modelName: "gpt-4o-mini",
            apiKey: nil,
            sessionOverride: mockSession
        )
        let blockedLocalRes = await blockedLocal.discoverModels()
        #expect(!blockedLocalRes.isSuccess)
        #expect(blockedLocalRes.models.isEmpty)

        // 4. Cloud enforces HTTPS and sends Bearer token
        mock.setHandler { req in
            let url = req.url!
            if req.value(forHTTPHeaderField: "Authorization") != "Bearer sk-discover-key" {
                let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"data":[{"id":"gpt-4o-mini"},{"id":"gpt-4.1-mini"}]}"#.utf8))
        }

        let cloudProvider = OpenAICompatibleProvider(
            providerID: "cloud-byok",
            displayName: "Cloud BYOK",
            isCloud: true,
            baseURL: "https://192.0.2.1/v1",
            modelName: "gpt-4o-mini",
            apiKey: "sk-discover-key",
            sessionOverride: mockSession
        )
        let cloudRes = await cloudProvider.discoverModels()
        #expect(cloudRes.isSuccess)
        #expect(cloudRes.models == ["gpt-4o-mini", "gpt-4.1-mini"])

        let insecureCloud = OpenAICompatibleProvider(
            providerID: "cloud-byok",
            displayName: "Cloud BYOK",
            isCloud: true,
            baseURL: "http://api.example.com/v1",
            modelName: "gpt-4o-mini",
            apiKey: "sk-discover-key",
            sessionOverride: mockSession
        )
        let insecureRes = await insecureCloud.discoverModels()
        #expect(!insecureRes.isSuccess)
        #expect(insecureRes.errorMessage?.contains("HTTPS") == true)
    }

    @Test("PrivacyGuard.BatchEvaluationContext matches single-file evaluation for symlinks, rules, .gotooignore, and support paths")
    func batchEvaluationContextMatchesSingleFileSemantics() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let publicDir = dir.appendingPathComponent("work/public", isDirectory: true)
        let nestedDir = publicDir.appendingPathComponent("nested", isDirectory: true)
        let privateDir = publicDir.appendingPathComponent("private", isDirectory: true)
        let outsideDir = dir.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: privateDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        try Data("ignored_*.txt\n# comment line\n".utf8).write(to: publicDir.appendingPathComponent(".gotooignore"))

        let publicDoc = nestedDir.appendingPathComponent("report.txt")
        let ignoredDoc = nestedDir.appendingPathComponent("ignored_draft.txt")
        let privateDoc = privateDir.appendingPathComponent("salary.txt")
        let outsideDoc = outsideDir.appendingPathComponent("notes.txt")
        let escapeLink = publicDir.appendingPathComponent("escape.txt")
        let brokenLink = publicDir.appendingPathComponent("broken.txt")
        let loopA = publicDir.appendingPathComponent("loop_a.txt")
        let loopB = publicDir.appendingPathComponent("loop_b.txt")

        try Data("report".utf8).write(to: publicDoc)
        try Data("draft".utf8).write(to: ignoredDoc)
        try Data("salary".utf8).write(to: privateDoc)
        try Data("outside".utf8).write(to: outsideDoc)
        try FileManager.default.createSymbolicLink(at: escapeLink, withDestinationURL: outsideDoc)
        try FileManager.default.createSymbolicLink(
            at: brokenLink,
            withDestinationURL: dir.appendingPathComponent("does-not-exist.txt")
        )
        try FileManager.default.createSymbolicLink(at: loopA, withDestinationURL: loopB)
        try FileManager.default.createSymbolicLink(at: loopB, withDestinationURL: loopA)

        let supportURL = try #require(PrivacyGuard.protectedSupportDirectoryURLs.first)
            .appendingPathComponent("settings.json")

        var strictSettings = AISettings()
        strictSettings.privacyMode = .strictLocal
        strictSettings.customIgnorePatterns = ["  custom_secret_*.txt  ", "# ignored comment"]
        strictSettings.setPathPermission(.allowCloud, forPath: publicDir.path)
        strictSettings.setPathPermission(.localOnly, forPath: privateDir.path)

        var hybridSettings = strictSettings
        hybridSettings.privacyMode = .hybridOptIn

        let candidates = [
            publicDoc,
            ignoredDoc,
            privateDoc,
            outsideDoc,
            escapeLink,
            brokenLink,
            loopA,
            supportURL,
        ]

        for settings in [strictSettings, hybridSettings] {
            var batch = PrivacyGuard.BatchEvaluationContext(settings: settings)
            for url in candidates {
                let singleDetail = PrivacyGuard.effectivePathPermissionDetail(for: url, settings: settings)
                let batchDetail = batch.effectivePathPermissionDetail(for: url)
                #expect(batchDetail == singleDetail, "Permission mismatch for \(url.lastPathComponent)")

                let singleSensitive: Bool
                if let resolved = PrivacyGuard.canonicalFileURL(url) {
                    let lexDir = url.standardizedFileURL.deletingLastPathComponent()
                    let canDir = resolved.deletingLastPathComponent().standardizedFileURL
                    var ignore = PrivacyGuard.loadGotooIgnore(around: lexDir)
                    if canDir.path != lexDir.path {
                        ignore.append(contentsOf: PrivacyGuard.loadGotooIgnore(around: canDir))
                    }
                    singleSensitive = PrivacyGuard.isSensitive(
                        url: url,
                        customPatterns: settings.customIgnorePatterns,
                        ignorePatterns: ignore
                    )
                } else {
                    singleSensitive = true
                }
                #expect(batch.isSensitive(url: url) == singleSensitive, "Sensitivity mismatch for \(url.lastPathComponent)")
            }

            // Re-evaluating the same URLs must hit the per-request memoization cache.
            let canonicalBeforeRepeat = batch.metrics.fileCanonicalizations
            let ignoreReadsBeforeRepeat = batch.metrics.gotooIgnoreDirectoryReads
            for url in candidates {
                _ = batch.effectivePathPermissionDetail(for: url)
                _ = batch.isSensitive(url: url)
            }
            #expect(batch.metrics.ruleCanonicalizations == settings.pathPermissionRules.count)
            #expect(batch.metrics.fileCanonicalizations == canonicalBeforeRepeat)
            #expect(batch.metrics.gotooIgnoreDirectoryReads == ignoreReadsBeforeRepeat)
        }

        // Verify exact cloudAccessEvaluation precedence:
        // 1. blockedBySensitiveFile(count:) across all files first
        #expect(
            PrivacyGuard.cloudAccessEvaluation(for: [outsideDoc, privateDoc, ignoredDoc, brokenLink, loopA], settings: strictSettings)
                == .blockedBySensitiveFile(count: 3)
        )
        // 2. First blockedByPathRule takes precedence over blockedByGlobalLocalOnly
        #expect(
            PrivacyGuard.cloudAccessEvaluation(for: [outsideDoc, privateDoc], settings: strictSettings)
                == .blockedByPathRule(matchedRulePath: privateDir.standardizedFileURL.path)
        )
        // 3. blockedByGlobalLocalOnly when no sensitive files or explicit localOnly rules match
        #expect(
            PrivacyGuard.cloudAccessEvaluation(for: [outsideDoc, publicDoc], settings: strictSettings)
                == .blockedByGlobalLocalOnly
        )
        // 4. allowed when all files are non-sensitive and permitted
        #expect(
            PrivacyGuard.cloudAccessEvaluation(for: [publicDoc], settings: strictSettings) == .allowed
        )
        #expect(PrivacyGuard.hasAllowCloudPathRule(matching: [publicDoc], settings: strictSettings) == true)
        #expect(PrivacyGuard.hasAllowCloudPathRule(matching: [publicDoc, escapeLink], settings: strictSettings) == false)
    }

    @Test("AIProviderRouter canonicalizes rules once and evaluates cloudAccessEvaluation at most once per request")
    func routerReusesSingleRequestScopedPrivacyContext() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let publicDir = dir.appendingPathComponent("public", isDirectory: true)
        try FileManager.default.createDirectory(at: publicDir, withIntermediateDirectories: true)
        try Data("ignored_*.txt\n".utf8).write(to: publicDir.appendingPathComponent(".gotooignore"))

        var fileSummaries: [FileContextSummary] = []
        for i in 0..<8 {
            let fileURL = publicDir.appendingPathComponent("doc_\(i).txt")
            try Data("content \(i)".utf8).write(to: fileURL)
            fileSummaries.append(
                FileContextSummary(
                    path: fileURL.path,
                    name: fileURL.lastPathComponent,
                    isDirectory: false,
                    kind: "txt",
                    sizeBytes: 12,
                    modifiedAt: Date(),
                    ocrSnippet: nil
                )
            )
        }
        let ignoredURL = publicDir.appendingPathComponent("ignored_secret.txt")
        try Data("secret".utf8).write(to: ignoredURL)
        let ignoredSummary = FileContextSummary(
            path: ignoredURL.path,
            name: ignoredURL.lastPathComponent,
            isDirectory: false,
            kind: "txt",
            sizeBytes: 6,
            modifiedAt: Date(),
            ocrSnippet: nil
        )

        var settings = AISettings()
        settings.privacyMode = .strictLocal
        settings.providerPreference = .cloudBYOK
        settings.indexedRoots = [dir.path]
        settings.setPathPermission(.allowCloud, forPath: publicDir.path)
        for r in 0..<4 {
            let ruleDir = dir.appendingPathComponent("restricted_\(r)", isDirectory: true)
            try FileManager.default.createDirectory(at: ruleDir, withIntermediateDirectories: true)
            settings.setPathPermission(.localOnly, forPath: ruleDir.path)
        }

        let router = AIProviderRouter()
        let cloudA = MockFailingAIProvider(
            providerID: "cloud-a",
            displayName: "云端模型 A",
            isCloud: true,
            errorMessage: "cloud a unavailable"
        )
        let cloudB = MockFailingAIProvider(
            providerID: "cloud-b",
            displayName: "云端模型 B",
            isCloud: true,
            errorMessage: "cloud b unavailable"
        )

        // 1. planOrganization with multiple cloud providers in chain evaluates cloudAccessEvaluation once
        let request = AIPlanningRequest(
            intent: "整理文档",
            targetDirectory: publicDir,
            files: fileSummaries + [ignoredSummary]
        )
        let multiCloudPlan = await router.planOrganizationWithMetrics(
            request: request,
            providers: [cloudA, cloudB, DeterministicPlanner()],
            settings: settings
        )
        #expect(multiCloudPlan.plan.isCloudSuggestion == false)
        #expect(multiCloudPlan.metrics.ruleCanonicalizations == 5)
        #expect(multiCloudPlan.metrics.hasAllowCloudPathRuleEvaluations == 1)
        #expect(multiCloudPlan.metrics.cloudAccessEvaluations == 1)
        #expect(multiCloudPlan.metrics.fileCanonicalizations <= fileSummaries.count + 1)

        // 2. planOrganization(request:settings:cloudAPIKey:) shares context across buildProviders, recordPreChainSkips, and chain
        let autoPlan = await router.planOrganizationWithMetrics(
            request: request,
            settings: settings,
            cloudAPIKey: "sk-test-key"
        )
        #expect(autoPlan.metrics.ruleCanonicalizations == 5)
        #expect(autoPlan.metrics.hasAllowCloudPathRuleEvaluations == 1)
        #expect(autoPlan.metrics.cloudAccessEvaluations == 1)

        // 3. suggestRenames with multiple cloud providers and post-suggestion filtering reuses the same context
        let mockRenameProvider = MockRenameSuggestionsAIProvider(
            providerID: "local-mock",
            displayName: "本地模拟模型",
            isCloud: false,
            suggestions: [
                AIRenameSuggestion(sourceURL: URL(fileURLWithPath: fileSummaries[0].path), suggestedName: "clean_0.txt", rationale: "clean"),
                AIRenameSuggestion(sourceURL: ignoredURL, suggestedName: "should_be_filtered.txt", rationale: "ignored"),
            ]
        )
        let renameRun = await router.suggestRenamesWithMetrics(
            files: fileSummaries + [ignoredSummary],
            pattern: "{name}",
            providers: [cloudA, cloudB, mockRenameProvider],
            settings: settings
        )
        #expect(renameRun.result.suggestions.count == 1)
        #expect(renameRun.result.suggestions[0].suggestedName == "clean_0.txt")
        #expect(renameRun.metrics.ruleCanonicalizations == 5)
        #expect(renameRun.metrics.hasAllowCloudPathRuleEvaluations == 1)
        #expect(renameRun.metrics.cloudAccessEvaluations == 1)
        #expect(renameRun.metrics.fileCanonicalizations == fileSummaries.count + 1)
    }

    @Test("BatchEvaluationContext allowedRoots and directory sensitivity match uncached PrivacyGuard and MCPServerBridge semantics")
    func batchEvaluationContextAllowedRootsAndDirectoryParity() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let rootA = dir.appendingPathComponent("RootA", isDirectory: true)
        let rootB = dir.appendingPathComponent("RootB", isDirectory: true)
        let outsideDir = dir.appendingPathComponent("Outside", isDirectory: true)
        let nestedDir = rootA.appendingPathComponent("projects/alpha", isDirectory: true)
        let ignoredByParentDir = rootA.appendingPathComponent("private-drafts", isDirectory: true)
        let selfIgnoredDir = rootA.appendingPathComponent("self-ignored", isDirectory: true)
        let ignoredNestedDir = rootB.appendingPathComponent("sub/secret-cache", isDirectory: true)

        for folder in [rootA, rootB, outsideDir, nestedDir, ignoredByParentDir, selfIgnoredDir, ignoredNestedDir] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        try "private-drafts/\nignored_*.txt\n".write(
            to: rootA.appendingPathComponent(".gotooignore"),
            atomically: true,
            encoding: .utf8
        )
        try "self-ignored/\n".write(
            to: selfIgnoredDir.appendingPathComponent(".gotooignore"),
            atomically: true,
            encoding: .utf8
        )
        try "secret-cache/\n".write(
            to: rootB.appendingPathComponent("sub/.gotooignore"),
            atomically: true,
            encoding: .utf8
        )

        let normalFile = nestedDir.appendingPathComponent("report.txt")
        let ignoredFile = nestedDir.appendingPathComponent("ignored_notes.txt")
        let outsideFile = outsideDir.appendingPathComponent("external.txt")
        let escapeFileLink = rootA.appendingPathComponent("escape_file.txt")
        let escapeDirLink = rootA.appendingPathComponent("escape_dir")
        let brokenLink = rootA.appendingPathComponent("broken_link.txt")
        let loopA = rootA.appendingPathComponent("loop_a")
        let loopB = rootA.appendingPathComponent("loop_b")

        try Data("report".utf8).write(to: normalFile)
        try Data("ignored".utf8).write(to: ignoredFile)
        try Data("outside".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: escapeFileLink, withDestinationURL: outsideFile)
        try FileManager.default.createSymbolicLink(at: escapeDirLink, withDestinationURL: outsideDir)
        try FileManager.default.createSymbolicLink(
            at: brokenLink,
            withDestinationURL: dir.appendingPathComponent("missing-target.txt")
        )
        try FileManager.default.createSymbolicLink(at: loopA, withDestinationURL: loopB)
        try FileManager.default.createSymbolicLink(at: loopB, withDestinationURL: loopA)

        let supportFile = try #require(PrivacyGuard.protectedSupportDirectoryURLs.first)
            .appendingPathComponent("settings.json")

        var settings = AISettings()
        settings.indexedRoots = [rootA.path, rootB.path]
        settings.customIgnorePatterns = ["custom_blocked_*.txt"]
        settings.setPathPermission(.allowCloud, forPath: rootA.path)
        settings.setPathPermission(.localOnly, forPath: rootB.path)

        let allowedRoots = [rootA, rootB]
        var batch = PrivacyGuard.BatchEvaluationContext(settings: settings, allowedRoots: allowedRoots)
        #expect(batch.metrics.allowedRootCanonicalizations == 2)
        #expect(batch.metrics.ruleCanonicalizations == 0)

        let fileCandidates = [
            normalFile,
            ignoredFile,
            outsideFile,
            escapeFileLink,
            brokenLink,
            loopA,
            supportFile,
        ]
        for url in fileCandidates {
            let expectedAllowed = PrivacyGuard.isWithinAllowedRoots(url, allowedRoots: allowedRoots)
            let actualAllowed = batch.isWithinAllowedRoots(url)
            #expect(actualAllowed == expectedAllowed, "Allowed root mismatch for file \(url.lastPathComponent)")

            let expectedProtected = MCPServerBridge.isProtectedByPrivacyOrIgnore(url, settings: settings, isDirectory: false)
            let actualProtected = batch.isSensitive(url: url, isDirectory: false)
            #expect(actualProtected == expectedProtected, "Sensitivity mismatch for file \(url.lastPathComponent)")
        }

        let directoryCandidates = [
            rootA,
            nestedDir,
            ignoredByParentDir,
            selfIgnoredDir,
            ignoredNestedDir,
            outsideDir,
            escapeDirLink,
        ]
        for dirURL in directoryCandidates {
            let expectedAllowed = PrivacyGuard.isWithinAllowedRoots(dirURL, allowedRoots: allowedRoots)
            let actualAllowed = batch.isWithinAllowedRoots(dirURL)
            #expect(actualAllowed == expectedAllowed, "Allowed root mismatch for dir \(dirURL.lastPathComponent)")

            let expectedProtected = MCPServerBridge.isProtectedByPrivacyOrIgnore(dirURL, settings: settings, isDirectory: true)
            let actualProtected = batch.isSensitive(url: dirURL, isDirectory: true)
            #expect(actualProtected == expectedProtected, "Sensitivity mismatch for dir \(dirURL.lastPathComponent)")
        }

        // Verify self-ignored directory is actually caught when isDirectory == true
        #expect(batch.isSensitive(url: selfIgnoredDir, isDirectory: true) == true)
        #expect(batch.isSensitive(url: ignoredByParentDir, isDirectory: true) == true)
        #expect(batch.isSensitive(url: nestedDir, isDirectory: true) == false)

        // Lazy path-rule normalization: still 0 until a permission lookup runs
        #expect(batch.metrics.ruleCanonicalizations == 0)
        _ = batch.effectivePathPermissionDetail(for: normalFile)
        #expect(batch.metrics.ruleCanonicalizations == settings.pathPermissionRules.count)

        // Empty allowedRoots must fail closed
        var emptyRootsBatch = PrivacyGuard.BatchEvaluationContext(settings: settings, allowedRoots: [])
        #expect(emptyRootsBatch.metrics.allowedRootCanonicalizations == 0)
        #expect(emptyRootsBatch.isWithinAllowedRoots(normalFile) == false)
    }
}

private struct MockRenameSuggestionsAIProvider: AIPlanningProvider {
    let providerID: String
    let displayName: String
    let isCloud: Bool
    let suggestions: [AIRenameSuggestion]

    func availability() async -> AIProviderAvailability {
        AIProviderAvailability(isAvailable: true, displayName: displayName, reason: "mock ready")
    }

    func proposeOrganizationPlan(_ request: AIPlanningRequest) async throws -> AIActionPlan {
        AIActionPlan(
            origin: request.origin,
            title: request.intent,
            summary: "mock",
            providerName: displayName,
            isCloudSuggestion: isCloud,
            operations: []
        )
    }

    func suggestSemanticRenames(files: [FileContextSummary], pattern: String) async throws -> [AIRenameSuggestion] {
        suggestions
    }
}
