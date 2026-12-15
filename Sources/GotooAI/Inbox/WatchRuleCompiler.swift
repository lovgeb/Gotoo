import Foundation

/// 声明式自然语言监控规则编译器：将用户的一句话规则编译为确定性预过滤 AST（极低功耗，不匹配的事件零 AI 唤醒）。
public enum WatchRuleCompiler {

    public static func compile(
        prompt: String,
        defaultWatchDirectory: URL? = nil,
        executionMode: RuleExecutionMode = .reviewFirst
    ) -> WatchRule {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        // 0. 先抽取目标路径并从语料中剔除，避免目标目录名（如 ~/Documents/pdf_archive）污染源目录与扩展名推断
        let destMatch = extractDestinationPathAndRange(from: trimmed)
        let promptWithoutDest: String
        if let destMatch {
            var mutable = trimmed
            mutable.replaceSubrange(destMatch.range, with: " ")
            promptWithoutDest = mutable
        } else {
            promptWithoutDest = trimmed
        }
        let lowerWithoutDest = promptWithoutDest.lowercased()

        // 1. 解析监听源目录
        let watchDir: String
        if let explicitWatch = extractPath(matchingPrefix: ["监控", "监听", "watch", "from", "in"], in: promptWithoutDest) {
            watchDir = expandTilde(explicitWatch)
        } else if lowerWithoutDest.contains("桌面") || lowerWithoutDest.contains("desktop") {
            watchDir = home.appendingPathComponent("Desktop", isDirectory: true).standardizedFileURL.path
        } else if lowerWithoutDest.contains("文稿") || lowerWithoutDest.contains("documents") {
            watchDir = home.appendingPathComponent("Documents", isDirectory: true).standardizedFileURL.path
        } else if lowerWithoutDest.contains("下载") || lowerWithoutDest.contains("downloads") {
            watchDir = home.appendingPathComponent("Downloads", isDirectory: true).standardizedFileURL.path
        } else if let defaultWatchDirectory {
            watchDir = defaultWatchDirectory.standardizedFileURL.path
        } else {
            watchDir = home.appendingPathComponent("Downloads", isDirectory: true).standardizedFileURL.path
        }

        // 2. 扩展名触发列表（词边界匹配，避免 "md" 误命中 "cmd"）
        var exts: [String] = []
        let knownExts = [
            "pdf", "png", "jpg", "jpeg", "heic", "webp", "zip", "dmg", "pkg", "docx", "xlsx", "md", "txt", "csv",
            "mp4", "mov", "mkv", "avi", "mp3", "wav", "flac", "aac",
        ]
        for ext in knownExts where containsWholeWord(ext, in: lowerWithoutDest) {
            exts.append(ext)
        }
        let hasExplicitExts = !exts.isEmpty
        if !hasExplicitExts {
            if lowerWithoutDest.contains("截图") || lowerWithoutDest.contains("截屏") || lowerWithoutDest.contains("screenshot") {
                exts.append(contentsOf: ["png", "jpg", "jpeg", "heic"])
            }
            if lowerWithoutDest.contains("图片") || lowerWithoutDest.contains("照片") || lowerWithoutDest.contains("image") {
                for ext in ["png", "jpg", "jpeg", "heic", "webp"] where !exts.contains(ext) {
                    exts.append(ext)
                }
            }
            if lowerWithoutDest.contains("视频") || lowerWithoutDest.contains("video") {
                for ext in ["mp4", "mov", "mkv", "avi"] where !exts.contains(ext) {
                    exts.append(ext)
                }
            }
            if lowerWithoutDest.contains("音频") || lowerWithoutDest.contains("音乐") || lowerWithoutDest.contains("audio") {
                for ext in ["mp3", "wav", "flac", "aac", "m4a"] where !exts.contains(ext) {
                    exts.append(ext)
                }
            }
            if lowerWithoutDest.contains("安装包") || lowerWithoutDest.contains("压缩") {
                for ext in ["dmg", "pkg", "zip", "tar", "gz"] where !exts.contains(ext) {
                    exts.append(ext)
                }
            }
        }

        // 3. 文件名与 OCR 内容关键词
        var nameKeywords: [String] = []
        var contentKeywords: [String] = []

        if lower.contains("发票") || lower.contains("invoice") {
            nameKeywords.append(contentsOf: ["invoice", "发票"])
            contentKeywords.append(contentsOf: ["invoice", "发票", "税", "金额"])
        }
        if lower.contains("收据") || lower.contains("receipt") {
            nameKeywords.append(contentsOf: ["receipt", "收据"])
            contentKeywords.append(contentsOf: ["receipt", "收据", "total"])
        }
        if lower.contains("合同") || lower.contains("contract") {
            nameKeywords.append(contentsOf: ["contract", "合同"])
            contentKeywords.append(contentsOf: ["contract", "agreement", "合同", "甲方"])
        }
        if lower.contains("截图") || lower.contains("截屏") || lower.contains("screenshot") {
            nameKeywords.append(contentsOf: ["screenshot", "screen shot", "截屏", "截图"])
        }

        // 4. 时间龄期（要求带“前/超过/old/ago”等龄期语境，避免误把“5月15日”解析成 15 天）
        var minAgeDays: Int?
        if let re = Self.ageAgoRegex,
            let m = re.firstMatch(in: lower, range: NSRange(lower.startIndex..<lower.endIndex, in: lower)),
            let r = Range(m.range(at: 1), in: lower)
        {
            minAgeDays = Int(lower[r])
        } else if let re = Self.ageThresholdRegex,
            let m = re.firstMatch(in: lower, range: NSRange(lower.startIndex..<lower.endIndex, in: lower)),
            let r = Range(m.range(at: 1), in: lower)
        {
            minAgeDays = Int(lower[r])
        }

        // 5. 动作类型与目标路径模板
        let hasTrashIntent =
            lower.contains("废纸篓")
            || lower.contains("垃圾桶")
            || lower.contains("垃圾箱")
            || lower.contains("回收站")
            || lower.contains("删除")
            || containsWholeWord("trash", in: lower)
            || containsWholeWord("delete", in: lower)
            || (destMatch == nil && lower.contains("清理"))

        let actionKind: WatchActionKind
        if hasTrashIntent {
            actionKind = .moveToTrash
        } else if lower.contains("重命名") || lower.contains("改名") || lower.contains("rename") {
            actionKind = .renameAndMove
        } else if lower.contains("打标") || lower.contains("标签") || lower.contains("tag") {
            actionKind = .addFinderTag
        } else {
            actionKind = .moveToFolder
        }

        let dstTemplate: String
        if actionKind == .moveToTrash {
            dstTemplate = ""
        } else if let explicitDest = destMatch?.path {
            dstTemplate = expandTilde(explicitDest)
        } else if !contentKeywords.isEmpty && (lower.contains("发票") || lower.contains("收据") || lower.contains("invoice") || lower.contains("receipt")) {
            dstTemplate = home.appendingPathComponent("Documents/Finance/{YYYY}", isDirectory: true).path
        } else if lower.contains("截图") || lower.contains("截屏") || lower.contains("screenshot") {
            dstTemplate = home.appendingPathComponent("Pictures/Screenshots/{YYYY}-{MM}", isDirectory: true).path
        } else if lower.contains("安装包") || exts.contains("dmg") {
            dstTemplate = home.appendingPathComponent("Downloads/Installers", isDirectory: true).path
        } else {
            dstTemplate = home.appendingPathComponent("Documents/AutoSorted/{YYYY}", isDirectory: true).path
        }

        let renameTemplate: String? = (actionKind == .renameAndMove) ? "{date}_{vendor}_{kind}" : nil
        let tagName: String? = (actionKind == .addFinderTag) ? extractTagName(from: trimmed) : nil

        let ast = WatchRuleAST(
            extensions: Array(Set(exts)).sorted(),
            nameKeywords: Array(Set(nameKeywords)),
            contentKeywords: Array(Set(contentKeywords)),
            minAgeDays: minAgeDays,
            minSizeBytes: nil,
            actionKind: actionKind,
            destinationTemplate: dstTemplate,
            renameTemplate: renameTemplate,
            tagName: tagName
        )

        let ruleName = trimmed.isEmpty ? "未命名规则" : String(trimmed.prefix(24))
        return WatchRule(
            name: ruleName,
            naturalPrompt: trimmed,
            watchDirectory: watchDir,
            ast: ast,
            executionMode: executionMode,
            isEnabled: true
        )
    }

    private static func containsWholeWord(_ word: String, in text: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: word)
        guard let re = try? NSRegularExpression(pattern: "(?:^|[^a-z0-9])\(escaped)(?:$|[^a-z0-9])", options: [.caseInsensitive]) else {
            return false
        }
        return re.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }

    public static func describeAST(_ ast: WatchRuleAST) -> String {
        var parts: [String] = []
        if !ast.extensions.isEmpty {
            parts.append("格式: " + ast.extensions.joined(separator: "/"))
        }
        if !ast.nameKeywords.isEmpty || !ast.contentKeywords.isEmpty {
            let kw = Array(Set(ast.nameKeywords + ast.contentKeywords)).prefix(4).joined(separator: "、")
            parts.append("关键词: \(kw)")
        }
        if let age = ast.minAgeDays {
            parts.append("超过 \(age) 天")
        }
        switch ast.actionKind {
        case .moveToTrash:
            parts.append("→ 废纸篓")
        case .addFinderTag:
            let tag = ast.tagName ?? "蓝色"
            parts.append("→ 标签「\(tag)」")
        case .moveToFolder, .renameAndMove:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let shortDst = ast.destinationTemplate.replacingOccurrences(of: home, with: "~")
            parts.append("→ \(shortDst)")
        }
        return parts.joined(separator: " · ")
    }

    private static func extractPath(matchingPrefix prefixes: [String], in text: String) -> String? {
        for p in prefixes {
            let escaped = NSRegularExpression.escapedPattern(for: p)
            let isASCII = p.unicodeScalars.allSatisfy { $0.isASCII }
            let boundary = isASCII ? #"\b"# : ""
            if let re = try? NSRegularExpression(pattern: #"\#(boundary)\#(escaped)\s*(?:"(~?/[^"]+)"|(~?/[^\s，,。]+))"#, options: [.caseInsensitive]),
                let m = re.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
            {
                for group in [1, 2] {
                    if m.range(at: group).location != NSNotFound, let r = Range(m.range(at: group), in: text) {
                        return String(text[r])
                    }
                }
            }
        }
        return nil
    }

    private static func extractDestinationPathAndRange(from text: String) -> (path: String, range: Range<String.Index>)? {
        let pattern = #"(?:到|至|移入|归入|->|→|\bto\b)\s*(?:"(~?/[^"]+)"|(~?/[^\s，,。]+))"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let m = re.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)),
            let fullRange = Range(m.range(at: 0), in: text)
        else {
            return nil
        }
        for group in [1, 2] {
            if m.range(at: group).location != NSNotFound, let r = Range(m.range(at: group), in: text) {
                return (String(text[r]), fullRange)
            }
        }
        return nil
    }

    private static func extractTagName(from text: String) -> String {
        let standard = ["红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "灰色", "重要", "工作"]
        return standard.first { text.contains($0) } ?? "蓝色"
    }

    private static func expandTilde(_ raw: String) -> String {
        (raw as NSString).expandingTildeInPath
    }
    private static let ageAgoRegex = try? NSRegularExpression(
        pattern: #"(?:超过|大于|超过\s*|older\s+than|more\s+than)?\s*(\d+)\s*(?:天前|日前|天以前|日以前|天未|日未|days?\s+ago|days?\s+old)"#)
    private static let ageThresholdRegex = try? NSRegularExpression(pattern: #"(?:超过|大于|older\s+than|more\s+than)\s*(\d+)\s*(?:天|日|days?)"#)
}
