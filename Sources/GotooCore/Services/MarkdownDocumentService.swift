import AppKit
import Foundation

/// A single heading entry extracted from a Markdown document for outline navigation.
public struct MarkdownHeadingItem: Equatable, Sendable {
    public let id: String
    public let level: Int
    public let title: String
    public let lineIndex: Int
    public let sourceRange: NSRange
    public let renderedRange: NSRange

    public init(
        id: String,
        level: Int,
        title: String,
        lineIndex: Int,
        sourceRange: NSRange,
        renderedRange: NSRange = NSRange(location: 0, length: 0)
    ) {
        self.id = id
        self.level = level
        self.title = title
        self.lineIndex = lineIndex
        self.sourceRange = sourceRange
        self.renderedRange = renderedRange
    }
}

/// Loaded Markdown document snapshot with disk metadata and large-file truncation state.
public struct MarkdownLoadedDocument: Equatable, Sendable {
    public let url: URL
    public let text: String
    public let fileSizeBytes: Int64
    public let modificationDate: Date?
    public let isTruncatedLargeFile: Bool
    public let isReadOnly: Bool
    public let lineCount: Int

    public init(
        url: URL,
        text: String,
        fileSizeBytes: Int64,
        modificationDate: Date?,
        isTruncatedLargeFile: Bool,
        isReadOnly: Bool,
        lineCount: Int
    ) {
        self.url = url
        self.text = text
        self.fileSizeBytes = fileSizeBytes
        self.modificationDate = modificationDate
        self.isTruncatedLargeFile = isTruncatedLargeFile
        self.isReadOnly = isReadOnly
        self.lineCount = lineCount
    }
}

/// Errors surfaced while reading or saving Markdown documents.
public enum MarkdownDocumentError: Error, LocalizedError, Equatable, Sendable {
    case fileUnreadable(String)
    case readOnlyDocument
    case externalModificationDetected(currentModificationDate: Date?)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .fileUnreadable(let detail):
            return String(
                format: GotooL10n.text(
                    "markdown.error.unreadable",
                    defaultValue: "Unable to read Markdown file: %@"
                ),
                detail
            )
        case .readOnlyDocument:
            return GotooL10n.text(
                "markdown.error.readOnly",
                defaultValue: "This Markdown file exceeds the 5 MB editing limit and is open in read-only mode."
            )
        case .externalModificationDetected:
            return GotooL10n.text(
                "markdown.error.externalModified",
                defaultValue: "The file was modified on disk by another app since it was opened."
            )
        case .writeFailed(let detail):
            return String(
                format: GotooL10n.text(
                    "markdown.error.writeFailed",
                    defaultValue: "Unable to save Markdown file: %@"
                ),
                detail
            )
        }
    }
}

/// Rendered AppKit attributed text and synchronized heading outline for a Markdown document.
@MainActor
public struct MarkdownRenderResult {
    public let attributedString: NSAttributedString
    public let headings: [MarkdownHeadingItem]

    public init(attributedString: NSAttributedString, headings: [MarkdownHeadingItem]) {
        self.attributedString = attributedString
        self.headings = headings
    }
}

/// Immutable, thread-safe transfer wrapper for a background-rendered `NSAttributedString` and heading outline.
public struct MarkdownBackgroundRenderResult: @unchecked Sendable {
    public let attributedString: NSAttributedString
    public let headings: [MarkdownHeadingItem]

    public init(attributedString: NSAttributedString, headings: [MarkdownHeadingItem]) {
        self.attributedString = NSAttributedString(attributedString: attributedString)
        self.headings = headings
    }
}

/// Pure Swift 6 Markdown detection, safe disk I/O, outline extraction, and themed AppKit renderer.
public enum MarkdownDocumentService: Sendable {
    /// Supported Markdown file extensions (case-insensitive).
    public static let supportedExtensions: Set<String> = [
        "md",
        "markdown",
        "mdown",
        "mkd",
    ]

    /// Maximum file size (5 MB) rendered and editable in full without truncation.
    public static let maxRenderableBytes: Int = 5 * 1024 * 1024

    /// Fallback byte cap for read-only previews of Markdown files larger than 5 MB.
    public static let largeFileFallbackBytes: Int = 64 * 1024

    /// Suffix reserved for Gotoo's built-in `com.gotoo.calculator` plugin.
    public static let calculatorSheetSuffix: String = ".calc.md"

    /// Safe URL schemes permitted for clickable links in rendered Markdown previews.
    public static let allowedLinkSchemes: Set<String> = [
        "http",
        "https",
        "mailto",
    ]

    /// Returns true only when `url` uses an explicitly allowed safe link scheme (`http`, `https`, or `mailto`).
    public static func isAllowedLinkURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else {
            return false
        }
        return allowedLinkSchemes.contains(scheme)
    }

    /// Resolves a clicked `NSTextView` link value (`URL` or `String`) when its scheme is in `allowedLinkSchemes`.
    public static func resolvedAllowedLinkURL(from link: Any) -> URL? {
        let candidateURL: URL?
        if let url = link as? URL {
            candidateURL = url
        } else if let string = link as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            candidateURL = trimmed.isEmpty ? nil : URL(string: trimmed)
        } else {
            candidateURL = nil
        }
        guard let candidateURL, isAllowedLinkURL(candidateURL) else {
            return nil
        }
        return candidateURL
    }

    /// Pure extension check for Markdown filenames without filesystem I/O (excludes `.calc.md`).
    public static func hasMarkdownExtension(for url: URL) -> Bool {
        let nameLower = url.lastPathComponent.lowercased()
        if nameLower.hasSuffix(calculatorSheetSuffix) {
            return false
        }
        let ext = url.pathExtension.lowercased()
        return supportedExtensions.contains(ext)
    }

    /// Returns true if `url` is a standard Markdown document and not a `.calc.md` calculator sheet.
    public static func isMarkdownFile(for url: URL) -> Bool {
        guard hasMarkdownExtension(for: url) else {
            return false
        }
        if url.isFileURL,
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey]),
            vals.isDirectory == true
        {
            return false
        }
        return true
    }

    /// Loads a Markdown file from disk, enforcing the 5 MB full-render limit with a read-only fallback.
    public static func loadDocument(from url: URL) throws -> MarkdownLoadedDocument {
        let fm = FileManager.default
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try fm.attributesOfItem(atPath: url.path)
        } catch {
            throw MarkdownDocumentError.fileUnreadable(error.localizedDescription)
        }

        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let modDate = attrs[.modificationDate] as? Date
        let isWritable = fm.isWritableFile(atPath: url.path)

        if fileSize > Int64(maxRenderableBytes) {
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                throw MarkdownDocumentError.fileUnreadable(url.lastPathComponent)
            }
            defer { try? handle.close() }
            let rawData = (try? handle.read(upToCount: largeFileFallbackBytes)) ?? Data()
            let decoded = decodeUTF8Safe(rawData)
            let lineCount = countLines(in: decoded)
            return MarkdownLoadedDocument(
                url: url,
                text: decoded,
                fileSizeBytes: fileSize,
                modificationDate: modDate,
                isTruncatedLargeFile: true,
                isReadOnly: true,
                lineCount: lineCount
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw MarkdownDocumentError.fileUnreadable(error.localizedDescription)
        }

        let decoded = decodeUTF8Safe(data)
        let lineCount = countLines(in: decoded)
        return MarkdownLoadedDocument(
            url: url,
            text: decoded,
            fileSizeBytes: Int64(data.count),
            modificationDate: modDate,
            isTruncatedLargeFile: false,
            isReadOnly: !isWritable,
            lineCount: lineCount
        )
    }

    /// Atomically writes Markdown text to disk after checking for external modification conflicts.
    @discardableResult
    public static func saveDocument(
        _ text: String,
        to url: URL,
        expectedModificationDate: Date?,
        forceOverwrite: Bool = false
    ) throws -> Date? {
        let fm = FileManager.default
        if !forceOverwrite, let expectedModificationDate {
            if let currentDate = modificationDate(for: url),
                abs(currentDate.timeIntervalSince(expectedModificationDate)) > 0.5
            {
                throw MarkdownDocumentError.externalModificationDetected(currentModificationDate: currentDate)
            }
        }

        guard let data = text.data(using: .utf8) else {
            throw MarkdownDocumentError.writeFailed("UTF-8 encoding failed")
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw MarkdownDocumentError.writeFailed(error.localizedDescription)
        }
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
            let updatedDate = attrs[.modificationDate] as? Date
        {
            return updatedDate
        }
        return nil
    }

    /// Reads the current modification date for a local file URL, if available.
    public static func modificationDate(for url: URL) -> Date? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
    }

    /// Extracts an ordered list of ATX headings (`#` through `######`) outside fenced code blocks.
    public static func extractHeadings(from markdown: String) -> [MarkdownHeadingItem] {
        let lines = splitLinesWithUTF16Ranges(markdown)
        var headings: [MarkdownHeadingItem] = []
        var activeFenceChar: Character?
        var activeFenceCount = 0

        for entry in lines {
            let trimmed = entry.text.trimmingCharacters(in: .whitespaces)
            if let fence = parseFenceMarker(trimmed) {
                if activeFenceChar == nil {
                    activeFenceChar = fence.char
                    activeFenceCount = fence.count
                    continue
                } else if activeFenceChar == fence.char && fence.count >= activeFenceCount {
                    activeFenceChar = nil
                    activeFenceCount = 0
                    continue
                }
            }
            if activeFenceChar != nil {
                continue
            }
            if let parsed = parseATXHeading(entry.text) {
                let id = "h-\(entry.lineIndex)-\(parsed.level)"
                headings.append(
                    MarkdownHeadingItem(
                        id: id,
                        level: parsed.level,
                        title: parsed.title,
                        lineIndex: entry.lineIndex,
                        sourceRange: entry.utf16Range,
                        renderedRange: NSRange(location: 0, length: 0)
                    )
                )
            }
        }
        return headings
    }

    /// Pre-resolved immutable font set enabling off-main-actor Markdown rendering while honoring active UI font preferences.
    public struct RenderFontSet: @unchecked Sendable {
        public struct InlineFontFamily: @unchecked Sendable {
            public let regular: NSFont
            public let bold: NSFont
            public let italic: NSFont
            public let boldItalic: NSFont
            public let inlineCode: NSFont

            public init(
                regular: NSFont,
                bold: NSFont,
                italic: NSFont,
                boldItalic: NSFont,
                inlineCode: NSFont
            ) {
                self.regular = regular
                self.bold = bold
                self.italic = italic
                self.boldItalic = boldItalic
                self.inlineCode = inlineCode
            }

            @MainActor
            public static func resolve(regular: NSFont) -> InlineFontFamily {
                let bold = NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask)
                let italic = NSFontManager.shared.convert(regular, toHaveTrait: .italicFontMask)
                let boldItalic = NSFontManager.shared.convert(bold, toHaveTrait: .italicFontMask)
                let inlineCode = DesignTokens.fontMonospace(max(10.0, regular.pointSize - 1.0))
                return InlineFontFamily(
                    regular: regular,
                    bold: bold,
                    italic: italic,
                    boldItalic: boldItalic,
                    inlineCode: inlineCode
                )
            }

            public nonisolated static func systemDefault(regular: NSFont) -> InlineFontFamily {
                let boldDesc = regular.fontDescriptor.withSymbolicTraits(.bold)
                let italicDesc = regular.fontDescriptor.withSymbolicTraits(.italic)
                let boldItalicDesc = regular.fontDescriptor.withSymbolicTraits([.bold, .italic])
                let bold = NSFont(descriptor: boldDesc, size: regular.pointSize) ?? regular
                let italic = NSFont(descriptor: italicDesc, size: regular.pointSize) ?? regular
                let boldItalic = NSFont(descriptor: boldItalicDesc, size: regular.pointSize) ?? bold
                let inlineCode = NSFont.monospacedSystemFont(ofSize: max(10.0, regular.pointSize - 1.0), weight: .regular)
                return InlineFontFamily(
                    regular: regular,
                    bold: bold,
                    italic: italic,
                    boldItalic: boldItalic,
                    inlineCode: inlineCode
                )
            }
        }

        public let notice: NSFont
        public let body: InlineFontFamily
        public let listMarker: NSFont
        public let codeBlock: NSFont
        public let codeLanguage: NSFont
        public let tableHeader: InlineFontFamily
        public let tableBody: InlineFontFamily
        public let horizontalRule: NSFont
        public let headings: [InlineFontFamily]

        private static let headingScaleDeltas: [CGFloat] = [7.0, 4.5, 2.5, 1.0, 0.0, -0.5]

        public nonisolated func headingFamily(for level: Int) -> InlineFontFamily {
            let idx = max(0, min(headings.count - 1, level - 1))
            return headings[idx]
        }

        /// Captures the active `DesignTokens` font set on `@MainActor` for off-main-actor rendering.
        @MainActor
        public static func resolve(baseFontSize: CGFloat = 12.5) -> RenderFontSet {
            let headings = headingScaleDeltas.map { delta in
                let headingSize = max(11.0, baseFontSize + delta)
                return InlineFontFamily.resolve(regular: DesignTokens.fontTitle(headingSize))
            }
            return RenderFontSet(
                notice: DesignTokens.fontMedium(max(10.5, baseFontSize - 1.0)),
                body: InlineFontFamily.resolve(regular: DesignTokens.fontBody(baseFontSize)),
                listMarker: DesignTokens.fontMedium(baseFontSize),
                codeBlock: DesignTokens.fontMonospace(max(10.0, baseFontSize - 1.0)),
                codeLanguage: DesignTokens.fontMicro(max(9.5, baseFontSize - 2.5)),
                tableHeader: InlineFontFamily.resolve(regular: DesignTokens.fontMedium(max(10.5, baseFontSize - 0.5))),
                tableBody: InlineFontFamily.resolve(regular: DesignTokens.fontBody(max(10.5, baseFontSize - 0.5))),
                horizontalRule: DesignTokens.fontMicro(max(9.0, baseFontSize - 2.5)),
                headings: headings
            )
        }

        /// Builds a system-font fallback set without touching `@MainActor`.
        public nonisolated static func systemDefault(baseFontSize: CGFloat = 12.5) -> RenderFontSet {
            let headings = headingScaleDeltas.map { delta in
                let headingSize = max(11.0, baseFontSize + delta)
                return InlineFontFamily.systemDefault(regular: NSFont.systemFont(ofSize: headingSize, weight: .semibold))
            }
            return RenderFontSet(
                notice: NSFont.systemFont(ofSize: max(10.5, baseFontSize - 1.0), weight: .medium),
                body: InlineFontFamily.systemDefault(regular: NSFont.systemFont(ofSize: baseFontSize, weight: .regular)),
                listMarker: NSFont.systemFont(ofSize: baseFontSize, weight: .medium),
                codeBlock: NSFont.monospacedSystemFont(ofSize: max(10.0, baseFontSize - 1.0), weight: .regular),
                codeLanguage: NSFont.systemFont(ofSize: max(9.5, baseFontSize - 2.5), weight: .medium),
                tableHeader: InlineFontFamily.systemDefault(regular: NSFont.systemFont(ofSize: max(10.5, baseFontSize - 0.5), weight: .medium)),
                tableBody: InlineFontFamily.systemDefault(regular: NSFont.systemFont(ofSize: max(10.5, baseFontSize - 0.5), weight: .regular)),
                horizontalRule: NSFont.systemFont(ofSize: max(9.0, baseFontSize - 2.5), weight: .medium),
                headings: headings
            )
        }
    }

    /// Renders Markdown source into a themed `NSAttributedString` and synchronized heading outline.
    @MainActor
    public static func render(
        _ markdown: String,
        theme: ResolvedTheme,
        baseFontSize: CGFloat = 12.5,
        largeFileNotice: String? = nil
    ) -> MarkdownRenderResult {
        let fonts = RenderFontSet.resolve(baseFontSize: baseFontSize)
        let (output, headings) = renderCore(
            markdown,
            theme: theme,
            fonts: fonts,
            largeFileNotice: largeFileNotice,
            checkCancellation: false
        )
        return MarkdownRenderResult(attributedString: output, headings: headings)
    }

    /// Renders Markdown source off `@MainActor` using a `Sendable` theme and pre-resolved font set.
    public nonisolated static func renderInBackground(
        _ markdown: String,
        theme: ResolvedTheme,
        baseFontSize: CGFloat = 12.5,
        fonts: RenderFontSet? = nil,
        largeFileNotice: String? = nil
    ) -> MarkdownBackgroundRenderResult {
        let resolvedFonts = fonts ?? RenderFontSet.systemDefault(baseFontSize: baseFontSize)
        let (output, headings) = renderCore(
            markdown,
            theme: theme,
            fonts: resolvedFonts,
            largeFileNotice: largeFileNotice,
            checkCancellation: true
        )
        return MarkdownBackgroundRenderResult(attributedString: output, headings: headings)
    }

    /// Renders raw Markdown source text into a monospaced `NSAttributedString` off `@MainActor`.
    public nonisolated static func renderSourceInBackground(
        _ rawText: String,
        theme: ResolvedTheme,
        baseFontSize: CGFloat = 13.0,
        fonts: RenderFontSet? = nil
    ) -> MarkdownBackgroundRenderResult {
        let resolvedFonts = fonts ?? RenderFontSet.systemDefault(baseFontSize: baseFontSize)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2.5
        let attrs: [NSAttributedString.Key: Any] = [
            .font: resolvedFonts.codeBlock,
            .foregroundColor: theme.inkPrimary,
            .paragraphStyle: style,
        ]
        return MarkdownBackgroundRenderResult(
            attributedString: NSAttributedString(string: rawText, attributes: attrs),
            headings: []
        )
    }

    private nonisolated static func renderCore(
        _ markdown: String,
        theme: ResolvedTheme,
        fonts: RenderFontSet,
        largeFileNotice: String?,
        checkCancellation: Bool
    ) -> (NSMutableAttributedString, [MarkdownHeadingItem]) {
        let output = NSMutableAttributedString()
        var headings: [MarkdownHeadingItem] = []

        if let notice = largeFileNotice, !notice.isEmpty {
            let noticeStyle = NSMutableParagraphStyle()
            noticeStyle.paragraphSpacing = 10
            noticeStyle.lineSpacing = 2.5
            let noticeColors = theme.chipColors(for: .warning, over: theme.surfaceBackground)
            let noticeAttrs: [NSAttributedString.Key: Any] = [
                .font: fonts.notice,
                .foregroundColor: noticeColors.foreground,
                .backgroundColor: noticeColors.background,
                .paragraphStyle: noticeStyle,
            ]
            output.append(NSAttributedString(string: " \(notice) \n", attributes: noticeAttrs))
        }

        let lines = splitLinesWithUTF16Ranges(markdown)
        var index = 0

        while index < lines.count {
            if checkCancellation && (index & 0xFF) == 0 && Task.isCancelled {
                break
            }

            let entry = lines[index]
            let line = entry.text
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            // 1. Fenced code block (``` or ~~~)
            if let fence = parseFenceMarker(trimmed) {
                let language = fence.info
                var codeLines: [String] = []
                index += 1
                while index < lines.count {
                    let candidate = lines[index].text
                    let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                    if let closing = parseFenceMarker(candidateTrimmed),
                        closing.char == fence.char,
                        closing.count >= fence.count,
                        closing.info.isEmpty
                    {
                        index += 1
                        break
                    }
                    codeLines.append(candidate)
                    index += 1
                }
                appendCodeBlock(codeLines.joined(separator: "\n"), language: language, to: output, theme: theme, fonts: fonts)
                continue
            }

            // 2. ATX heading (# ... ######)
            if let parsed = parseATXHeading(line) {
                let startLocation = output.length
                let headingAttr = makeHeadingAttributedString(
                    parsed.title,
                    level: parsed.level,
                    theme: theme,
                    fonts: fonts
                )
                output.append(headingAttr)
                let renderedRange = NSRange(location: startLocation, length: headingAttr.length)
                headings.append(
                    MarkdownHeadingItem(
                        id: "h-\(entry.lineIndex)-\(parsed.level)",
                        level: parsed.level,
                        title: parsed.title,
                        lineIndex: entry.lineIndex,
                        sourceRange: entry.utf16Range,
                        renderedRange: renderedRange
                    )
                )
                index += 1
                continue
            }

            // 3. Horizontal rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                appendHorizontalRule(to: output, theme: theme, fonts: fonts)
                index += 1
                continue
            }

            // 4. Pipe table (header + separator + rows)
            if index + 1 < lines.count,
                let alignments = parseTableSeparator(lines[index + 1].text),
                let headerCells = parseTableRow(line),
                headerCells.count == alignments.count
            {
                var bodyRows: [[String]] = []
                index += 2
                while index < lines.count {
                    let rowLine = lines[index].text
                    if rowLine.trimmingCharacters(in: .whitespaces).isEmpty {
                        break
                    }
                    guard let rowCells = parseTableRow(rowLine) else {
                        break
                    }
                    bodyRows.append(rowCells)
                    index += 1
                }
                appendTable(
                    headers: headerCells,
                    rows: bodyRows,
                    alignments: alignments,
                    to: output,
                    theme: theme,
                    fonts: fonts
                )
                continue
            }

            // 5. Blockquote (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let qTrimmed = lines[index].text.trimmingCharacters(in: .whitespaces)
                    guard qTrimmed.hasPrefix(">") else { break }
                    var stripped = String(qTrimmed.dropFirst())
                    if stripped.hasPrefix(" ") {
                        stripped = String(stripped.dropFirst())
                    }
                    quoteLines.append(stripped)
                    index += 1
                }
                appendBlockquote(quoteLines.joined(separator: "\n"), to: output, theme: theme, fonts: fonts)
                continue
            }

            // 6. Task item or Unordered / Ordered list item
            if let listItem = parseListItem(line) {
                appendListItem(listItem, to: output, theme: theme, fonts: fonts)
                index += 1
                continue
            }

            // 7. Paragraph (collect contiguous plain lines)
            var paragraphLines: [String] = [trimmed]
            index += 1
            while index < lines.count {
                let nextLine = lines[index].text
                let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty
                    || parseFenceMarker(nextTrimmed) != nil
                    || parseATXHeading(nextLine) != nil
                    || isHorizontalRule(nextTrimmed)
                    || nextTrimmed.hasPrefix(">")
                    || parseListItem(nextLine) != nil
                {
                    break
                }
                if index + 1 < lines.count,
                    parseTableSeparator(lines[index + 1].text) != nil,
                    parseTableRow(nextLine) != nil
                {
                    break
                }
                paragraphLines.append(nextTrimmed)
                index += 1
            }
            appendParagraph(paragraphLines.joined(separator: " "), to: output, theme: theme, fonts: fonts)
        }

        // Trim trailing newline for clean layout without extra blank space
        while output.length > 0 && output.string.hasSuffix("\n") {
            output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
        }

        return (output, headings)
    }

    /// Formats a localized large-file read-only notice banner for files > 5 MB.
    public static func largeFileNotice(fileSizeBytes: Int64) -> String {
        let formattedSize = FileSizeFormatter.formatSystem(fileSizeBytes)
        return String(
            format: GotooL10n.text(
                "markdown.notice.largeFileTruncated",
                defaultValue: "Large file (%@ > 5 MB) — showing a truncated read-only preview."
            ),
            formattedSize
        )
    }

    // MARK: - Block Parsing Helpers

    private struct LineEntry {
        let lineIndex: Int
        let text: String
        let utf16Range: NSRange
    }

    private struct FenceMarker {
        let char: Character
        let count: Int
        let info: String
    }

    private struct ParsedHeading {
        let level: Int
        let title: String
    }

    private enum ListMarkerKind {
        case unordered
        case ordered(String)
        case task(checked: Bool)
    }

    private struct ParsedListItem {
        let indentLevel: Int
        let kind: ListMarkerKind
        let content: String
    }

    private static func splitLinesWithUTF16Ranges(_ text: String) -> [LineEntry] {
        var result: [LineEntry] = []
        let nsText = text as NSString
        let totalLength = nsText.length
        var cursor = 0
        var lineIndex = 0

        while cursor <= totalLength {
            var lineEnd = cursor
            var nextCursor = totalLength + 1
            while lineEnd < totalLength {
                let ch = nsText.character(at: lineEnd)
                if ch == 10 {
                    nextCursor = lineEnd + 1
                    break
                }
                if ch == 13 {
                    if lineEnd + 1 < totalLength && nsText.character(at: lineEnd + 1) == 10 {
                        nextCursor = lineEnd + 2
                    } else {
                        nextCursor = lineEnd + 1
                    }
                    break
                }
                lineEnd += 1
            }
            let range = NSRange(location: cursor, length: lineEnd - cursor)
            let lineText = nsText.substring(with: range)
            result.append(LineEntry(lineIndex: lineIndex, text: lineText, utf16Range: range))
            lineIndex += 1
            if nextCursor > totalLength {
                break
            }
            cursor = nextCursor
        }
        return result
    }

    private static func parseFenceMarker(_ trimmed: String) -> FenceMarker? {
        guard let first = trimmed.first, first == "`" || first == "~" else {
            return nil
        }
        var count = 0
        for ch in trimmed {
            if ch == first {
                count += 1
            } else {
                break
            }
        }
        guard count >= 3 else { return nil }
        let rest = String(trimmed.dropFirst(count)).trimmingCharacters(in: .whitespaces)
        if first == "`" && rest.contains("`") {
            return nil
        }
        return FenceMarker(char: first, count: count, info: rest)
    }

    private static func parseATXHeading(_ line: String) -> ParsedHeading? {
        var leadingSpaces = 0
        var idx = line.startIndex
        while idx < line.endIndex && line[idx] == " " && leadingSpaces < 3 {
            leadingSpaces += 1
            idx = line.index(after: idx)
        }
        var level = 0
        while idx < line.endIndex && line[idx] == "#" && level < 6 {
            level += 1
            idx = line.index(after: idx)
        }
        guard level >= 1, idx < line.endIndex, line[idx] == " " || line[idx] == "\t" else {
            return nil
        }
        var title = String(line[idx...]).trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") {
            let withoutTrailing = title.dropLast()
            if withoutTrailing.isEmpty || withoutTrailing.last == " " || withoutTrailing.last == "\t" || withoutTrailing.last == "#" {
                title = String(withoutTrailing)
            } else {
                break
            }
        }
        title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return ParsedHeading(level: level, title: title)
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3, let first = stripped.first, first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseListItem(_ line: String) -> ParsedListItem? {
        var spaces = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            if line[idx] == " " {
                spaces += 1
                idx = line.index(after: idx)
            } else if line[idx] == "\t" {
                spaces += 4
                idx = line.index(after: idx)
            } else {
                break
            }
        }
        let indentLevel = min(4, spaces / 2)
        let rest = String(line[idx...])

        // Task list item: - [ ] or - [x] or * [ ] etc.
        if rest.count >= 6 {
            let first = rest.first
            if first == "-" || first == "*" || first == "+" {
                let afterMarker = String(rest.dropFirst())
                if afterMarker.hasPrefix(" [ ] ") {
                    return ParsedListItem(
                        indentLevel: indentLevel,
                        kind: .task(checked: false),
                        content: String(afterMarker.dropFirst(5))
                    )
                }
                if afterMarker.hasPrefix(" [x] ") || afterMarker.hasPrefix(" [X] ") {
                    return ParsedListItem(
                        indentLevel: indentLevel,
                        kind: .task(checked: true),
                        content: String(afterMarker.dropFirst(5))
                    )
                }
            }
        }

        // Unordered list item: - , * , +
        if rest.count >= 2,
            let first = rest.first,
            first == "-" || first == "*" || first == "+",
            rest[rest.index(after: rest.startIndex)] == " "
        {
            return ParsedListItem(
                indentLevel: indentLevel,
                kind: .unordered,
                content: String(rest.dropFirst(2))
            )
        }

        // Ordered list item: 1. or 1)
        var digitEnd = rest.startIndex
        var digitCount = 0
        while digitEnd < rest.endIndex && rest[digitEnd].isASCII && rest[digitEnd].isNumber && digitCount < 9 {
            digitCount += 1
            digitEnd = rest.index(after: digitEnd)
        }
        if digitCount > 0, digitEnd < rest.endIndex {
            let punct = rest[digitEnd]
            let afterPunct = rest.index(after: digitEnd)
            if (punct == "." || punct == ")"), afterPunct < rest.endIndex, rest[afterPunct] == " " {
                let numberPrefix = String(rest[..<afterPunct])
                let content = String(rest[rest.index(after: afterPunct)...])
                return ParsedListItem(indentLevel: indentLevel, kind: .ordered(numberPrefix), content: content)
            }
        }

        return nil
    }

    private static func parseTableRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var body = trimmed
        if body.hasPrefix("|") {
            body = String(body.dropFirst())
        }
        if body.hasSuffix("|") {
            body = String(body.dropLast())
        }
        let cells = body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard cells.count >= 2 else { return nil }
        return cells
    }

    private static func parseTableSeparator(_ line: String) -> [NSTextAlignment]? {
        guard let cells = parseTableRow(line) else { return nil }
        var alignments: [NSTextAlignment] = []
        for cell in cells {
            guard !cell.isEmpty else { return nil }
            let startsColon = cell.hasPrefix(":")
            let endsColon = cell.hasSuffix(":")
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard core.count >= 3, core.allSatisfy({ $0 == "-" }) else {
                return nil
            }
            if startsColon && endsColon {
                alignments.append(.center)
            } else if endsColon {
                alignments.append(.right)
            } else {
                alignments.append(.left)
            }
        }
        return alignments
    }

    // MARK: - Attributed String Builders

    private nonisolated static func makeHeadingAttributedString(
        _ title: String,
        level: Int,
        theme: ResolvedTheme,
        fonts: RenderFontSet
    ) -> NSAttributedString {
        let fontFamily = fonts.headingFamily(for: level)
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = level <= 2 ? 12 : 8
        style.paragraphSpacing = level <= 2 ? 6 : 4
        style.lineSpacing = 2.0

        let color: NSColor = (level >= 5) ? theme.inkSecondary : theme.inkPrimary
        let rendered = renderInlineMarkdown(
            title,
            fontFamily: fontFamily,
            isBold: false,
            baseColor: color,
            theme: theme,
            paragraphStyle: style
        )
        rendered.append(NSAttributedString(string: "\n", attributes: [.font: fontFamily.regular, .paragraphStyle: style]))
        return rendered
    }

    private nonisolated static func appendParagraph(
        _ text: String,
        to output: NSMutableAttributedString,
        theme: ResolvedTheme,
        fonts: RenderFontSet
    ) {
        let fontFamily = fonts.body
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 8
        style.lineSpacing = 3.0
        let rendered = renderInlineMarkdown(
            text,
            fontFamily: fontFamily,
            isBold: false,
            baseColor: theme.inkPrimary,
            theme: theme,
            paragraphStyle: style
        )
        rendered.append(NSAttributedString(string: "\n", attributes: [.font: fontFamily.regular, .paragraphStyle: style]))
        output.append(rendered)
    }

    private nonisolated static func appendListItem(
        _ item: ParsedListItem,
        to output: NSMutableAttributedString,
        theme: ResolvedTheme,
        fonts: RenderFontSet
    ) {
        let fontFamily = fonts.body
        let indent = CGFloat(item.indentLevel) * 16.0
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent + 4
        style.headIndent = indent + 20
        style.paragraphSpacing = 4
        style.lineSpacing = 2.5

        let marker: String
        let markerColor: NSColor
        var isCompletedTask = false
        switch item.kind {
        case .unordered:
            marker = "• "
            markerColor = theme.inkSecondary
        case .ordered(let prefix):
            marker = "\(prefix) "
            markerColor = theme.inkSecondary
        case .task(let checked):
            marker = checked ? "☑ " : "☐ "
            markerColor = checked ? theme.accent : theme.inkSecondary
            isCompletedTask = checked
        }

        let markerAttr = NSAttributedString(
            string: marker,
            attributes: [
                .font: fonts.listMarker,
                .foregroundColor: markerColor,
                .paragraphStyle: style,
            ]
        )
        let textColor = isCompletedTask ? theme.inkTertiary : theme.inkPrimary
        let contentAttr = renderInlineMarkdown(
            item.content,
            fontFamily: fontFamily,
            isBold: false,
            baseColor: textColor,
            theme: theme,
            paragraphStyle: style
        )
        if isCompletedTask {
            contentAttr.addAttribute(
                .strikethroughStyle,
                value: NSUnderlineStyle.single.rawValue,
                range: NSRange(location: 0, length: contentAttr.length)
            )
        }
        output.append(markerAttr)
        output.append(contentAttr)
        output.append(NSAttributedString(string: "\n", attributes: [.font: fontFamily.regular, .paragraphStyle: style]))
    }

    private nonisolated static func appendBlockquote(
        _ text: String,
        to output: NSMutableAttributedString,
        theme: ResolvedTheme,
        fonts: RenderFontSet
    ) {
        let fontFamily = fonts.body
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 10
        style.headIndent = 18
        style.paragraphSpacing = 8
        style.lineSpacing = 2.5

        let quoteLines = text.components(separatedBy: "\n")
        for qLine in quoteLines {
            let bar = NSAttributedString(
                string: "▎ ",
                attributes: [
                    .font: fontFamily.regular,
                    .foregroundColor: theme.accent.withAlphaComponent(0.75),
                    .paragraphStyle: style,
                ]
            )
            let body = renderInlineMarkdown(
                qLine,
                fontFamily: fontFamily,
                isBold: false,
                baseColor: theme.inkSecondary,
                theme: theme,
                paragraphStyle: style
            )
            output.append(bar)
            output.append(body)
            output.append(NSAttributedString(string: "\n", attributes: [.font: fontFamily.regular, .paragraphStyle: style]))
        }
    }

    private nonisolated static func appendCodeBlock(
        _ code: String,
        language: String,
        to output: NSMutableAttributedString,
        theme: ResolvedTheme,
        fonts: RenderFontSet
    ) {
        let codeBg =
            theme.isDark
            ? theme.surfaceRaised.withAlphaComponent(0.9)
            : theme.controlBg.withAlphaComponent(0.9)

        if !language.isEmpty {
            let langStyle = NSMutableParagraphStyle()
            langStyle.firstLineHeadIndent = 8
            langStyle.paragraphSpacingBefore = 6
            langStyle.paragraphSpacing = 2
            output.append(
                NSAttributedString(
                    string: "\(language)\n",
                    attributes: [
                        .font: fonts.codeLanguage,
                        .foregroundColor: theme.inkTertiary,
                        .paragraphStyle: langStyle,
                    ]
                )
            )
        }

        let blockStyle = NSMutableParagraphStyle()
        blockStyle.firstLineHeadIndent = 10
        blockStyle.headIndent = 10
        blockStyle.tailIndent = -8
        blockStyle.paragraphSpacing = 8
        blockStyle.lineSpacing = 2.0
        let content = code.isEmpty ? " " : code
        output.append(
            NSAttributedString(
                string: "\(content)\n",
                attributes: [
                    .font: fonts.codeBlock,
                    .foregroundColor: theme.inkPrimary,
                    .backgroundColor: codeBg,
                    .paragraphStyle: blockStyle,
                ]
            )
        )
    }

    private nonisolated static func appendTable(
        headers: [String],
        rows: [[String]],
        alignments: [NSTextAlignment],
        to output: NSMutableAttributedString,
        theme: ResolvedTheme,
        fonts: RenderFontSet
    ) {
        let colCount = headers.count
        guard colCount > 0 else { return }

        let table = NSTextTable()
        table.numberOfColumns = colCount
        table.collapsesBorders = true
        table.hidesEmptyCells = false

        let borderWidth = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let borderColor = theme.hairline
        let headerBg = theme.controlBg
        let stripeBg =
            theme.isDark
            ? theme.surfaceRaised.withAlphaComponent(0.45)
            : theme.controlBg.withAlphaComponent(0.42)

        let allRows: [(cells: [String], isHeader: Bool)] = [(headers, true)] + rows.map { ($0, false) }
        for (rowIdx, row) in allRows.enumerated() {
            for colIdx in 0..<colCount {
                let cellText = colIdx < row.cells.count ? row.cells[colIdx] : ""
                let block = NSTextTableBlock(
                    table: table,
                    startingRow: rowIdx,
                    rowSpan: 1,
                    startingColumn: colIdx,
                    columnSpan: 1
                )
                block.setWidth(borderWidth, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                block.setWidth(4.0, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(4.0, type: .absoluteValueType, for: .padding, edge: .maxY)
                block.setWidth(6.0, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(6.0, type: .absoluteValueType, for: .padding, edge: .maxX)
                if row.isHeader {
                    block.backgroundColor = headerBg
                } else if rowIdx % 2 == 0 {
                    block.backgroundColor = stripeBg
                }

                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.alignment = colIdx < alignments.count ? alignments[colIdx] : .left
                style.lineSpacing = 1.5

                let cellFontFamily = row.isHeader ? fonts.tableHeader : fonts.tableBody
                let cellAttr = renderInlineMarkdown(
                    cellText,
                    fontFamily: cellFontFamily,
                    isBold: false,
                    baseColor: theme.inkPrimary,
                    theme: theme,
                    paragraphStyle: style
                )
                cellAttr.append(NSAttributedString(string: "\n", attributes: [.font: cellFontFamily.regular, .paragraphStyle: style]))
                output.append(cellAttr)
            }
        }
    }

    private nonisolated static func appendHorizontalRule(
        to output: NSMutableAttributedString,
        theme: ResolvedTheme,
        fonts: RenderFontSet
    ) {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = 4
        style.paragraphSpacing = 8
        output.append(
            NSAttributedString(
                string: "────────────────────────\n",
                attributes: [
                    .font: fonts.horizontalRule,
                    .foregroundColor: theme.hairline,
                    .paragraphStyle: style,
                ]
            )
        )
    }

    // MARK: - Inline Markdown Parser

    private nonisolated static func renderInlineMarkdown(
        _ text: String,
        fontFamily: RenderFontSet.InlineFontFamily,
        isBold: Bool,
        baseColor: NSColor,
        theme: ResolvedTheme,
        paragraphStyle: NSParagraphStyle
    ) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        let baseFont = isBold ? fontFamily.bold : fontFamily.regular
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: baseColor,
            .paragraphStyle: paragraphStyle,
        ]
        let chars = Array(text)
        let count = chars.count
        var i = 0
        var plainBuffer = ""

        func flushPlain() {
            guard !plainBuffer.isEmpty else { return }
            result.append(NSAttributedString(string: plainBuffer, attributes: baseAttrs))
            plainBuffer.removeAll(keepingCapacity: true)
        }

        while i < count {
            // Backslash escape
            if chars[i] == "\\", i + 1 < count {
                plainBuffer.append(chars[i + 1])
                i += 2
                continue
            }

            // Inline code: `code`
            if chars[i] == "`" {
                if let closeIdx = findClosingChar("`", in: chars, from: i + 1) {
                    flushPlain()
                    let codeText = String(chars[(i + 1)..<closeIdx])
                    let codeBg =
                        theme.isDark
                        ? theme.surfaceRaised.withAlphaComponent(0.95)
                        : theme.controlBg
                    var attrs = baseAttrs
                    attrs[.font] = fontFamily.inlineCode
                    attrs[.backgroundColor] = codeBg
                    result.append(NSAttributedString(string: codeText, attributes: attrs))
                    i = closeIdx + 1
                    continue
                }
            }

            // Link: [label](url)
            if chars[i] == "[" {
                if let closeBracket = findClosingChar("]", in: chars, from: i + 1),
                    closeBracket + 1 < count,
                    chars[closeBracket + 1] == "(",
                    let closeParen = findClosingChar(")", in: chars, from: closeBracket + 2)
                {
                    flushPlain()
                    let label = String(chars[(i + 1)..<closeBracket])
                    let destination = String(chars[(closeBracket + 2)..<closeParen]).trimmingCharacters(in: .whitespaces)
                    if let url = URL(string: destination), isAllowedLinkURL(url) {
                        var linkAttrs = baseAttrs
                        linkAttrs[.foregroundColor] = theme.accent
                        linkAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                        linkAttrs[.link] = url
                        result.append(NSAttributedString(string: label, attributes: linkAttrs))
                    } else {
                        result.append(NSAttributedString(string: label, attributes: baseAttrs))
                    }
                    i = closeParen + 1
                    continue
                }
            }

            // Bold italic: ***text***
            if i + 2 < count, chars[i] == "*", chars[i + 1] == "*", chars[i + 2] == "*" {
                if let closeIdx = findClosingTriple("*", in: chars, from: i + 3) {
                    flushPlain()
                    let inner = String(chars[(i + 3)..<closeIdx])
                    var attrs = baseAttrs
                    attrs[.font] = fontFamily.boldItalic
                    result.append(NSAttributedString(string: inner, attributes: attrs))
                    i = closeIdx + 3
                    continue
                }
            }

            // Bold: **text** or __text__
            if i + 1 < count, (chars[i] == "*" && chars[i + 1] == "*") || (chars[i] == "_" && chars[i + 1] == "_") {
                let delim = chars[i]
                if let closeIdx = findClosingDouble(delim, in: chars, from: i + 2) {
                    flushPlain()
                    let inner = String(chars[(i + 2)..<closeIdx])
                    let nested = renderInlineMarkdown(
                        inner,
                        fontFamily: fontFamily,
                        isBold: true,
                        baseColor: baseColor,
                        theme: theme,
                        paragraphStyle: paragraphStyle
                    )
                    result.append(nested)
                    i = closeIdx + 2
                    continue
                }
            }

            // Strikethrough: ~~text~~
            if i + 1 < count, chars[i] == "~", chars[i + 1] == "~" {
                if let closeIdx = findClosingDouble("~", in: chars, from: i + 2) {
                    flushPlain()
                    let inner = String(chars[(i + 2)..<closeIdx])
                    var attrs = baseAttrs
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    attrs[.foregroundColor] = theme.inkSecondary
                    result.append(NSAttributedString(string: inner, attributes: attrs))
                    i = closeIdx + 2
                    continue
                }
            }

            // Italic: *text* or _text_
            if chars[i] == "*" || chars[i] == "_" {
                let delim = chars[i]
                if i + 1 < count, chars[i + 1] != " ", let closeIdx = findClosingChar(delim, in: chars, from: i + 1), closeIdx > i + 1 {
                    flushPlain()
                    let inner = String(chars[(i + 1)..<closeIdx])
                    var attrs = baseAttrs
                    attrs[.font] = isBold ? fontFamily.boldItalic : fontFamily.italic
                    result.append(NSAttributedString(string: inner, attributes: attrs))
                    i = closeIdx + 1
                    continue
                }
            }

            plainBuffer.append(chars[i])
            i += 1
        }

        flushPlain()
        return result
    }

    private static func findClosingChar(_ target: Character, in chars: [Character], from start: Int) -> Int? {
        var idx = start
        while idx < chars.count {
            if chars[idx] == "\\" {
                idx += 2
                continue
            }
            if chars[idx] == target {
                return idx
            }
            idx += 1
        }
        return nil
    }

    private static func findClosingDouble(_ target: Character, in chars: [Character], from start: Int) -> Int? {
        var idx = start
        while idx + 1 < chars.count {
            if chars[idx] == "\\" {
                idx += 2
                continue
            }
            if chars[idx] == target && chars[idx + 1] == target {
                return idx
            }
            idx += 1
        }
        return nil
    }

    private static func findClosingTriple(_ target: Character, in chars: [Character], from start: Int) -> Int? {
        var idx = start
        while idx + 2 < chars.count {
            if chars[idx] == "\\" {
                idx += 2
                continue
            }
            if chars[idx] == target && chars[idx + 1] == target && chars[idx + 2] == target {
                return idx
            }
            idx += 1
        }
        return nil
    }

    private static func decodeUTF8Safe(_ data: Data) -> String {
        for drop in 0..<min(4, data.count) {
            let slice = drop == 0 ? data : Data(data.dropLast(drop))
            if let str = String(data: slice, encoding: .utf8) {
                return str
            }
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func countLines(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var count = 1
        for ch in text where ch == "\n" {
            count += 1
        }
        return count
    }
}

/// Shared `NSTextViewDelegate` for read-only Markdown preview text views that restricts
/// link clicks to safe URL schemes (`http`, `https`, `mailto`).
@MainActor
public final class MarkdownPreviewLinkDelegate: NSObject, NSTextViewDelegate {
    private let openURL: @MainActor (URL) -> Bool
    internal var openURLOverrideForTesting: (@MainActor (URL) -> Bool)?

    public init(openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.openURL = openURL
        super.init()
    }

    public func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = MarkdownDocumentService.resolvedAllowedLinkURL(from: link) {
            _ = (openURLOverrideForTesting ?? openURL)(url)
        }
        return true
    }
}
