import Accelerate
import Foundation

/// 向量数学工具（Accelerate vDSP SIMD 加速）与多语言零外部依赖本地文本嵌入器。
public enum VectorMath {

    public static func l2Normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return [] }
        var sumSq: Float = 0
        vDSP_svesq(vector, 1, &sumSq, vDSP_Length(vector.count))
        let norm = sqrtf(sumSq)
        guard norm > 1e-7, norm.isFinite else {
            return [Float](repeating: 0, count: vector.count)
        }
        var divisor = norm
        return Array<Float>(unsafeUninitializedCapacity: vector.count) { buffer, initializedCount in
            vDSP_vsdiv(vector, 1, &divisor, buffer.baseAddress!, 1, vDSP_Length(vector.count))
            initializedCount = vector.count
        }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        var sqA: Float = 0
        var sqB: Float = 0
        vDSP_svesq(a, 1, &sqA, vDSP_Length(a.count))
        vDSP_svesq(b, 1, &sqB, vDSP_Length(b.count))
        let denom = sqrtf(sqA) * sqrtf(sqB)
        guard denom > 1e-7, denom.isFinite, dot.isFinite else { return 0 }
        return max(-1, min(1, dot / denom))
    }

    public static func dotProductNormalized(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        guard dot.isFinite else { return 0 }
        return max(-1, min(1, dot))
    }

    public static func dotProductNormalized(_ a: [Float], rawFloat32Bytes: UnsafeRawBufferPointer) -> Float {
        let stride = MemoryLayout<Float>.stride
        let expectedBytes = a.count * stride
        guard !a.isEmpty, rawFloat32Bytes.count == expectedBytes, let baseAddress = rawFloat32Bytes.baseAddress else {
            return 0
        }
        var dot: Float = 0
        if Int(bitPattern: baseAddress) % MemoryLayout<Float>.alignment == 0 {
            let bPtr = baseAddress.assumingMemoryBound(to: Float.self)
            vDSP_dotpr(a, 1, bPtr, 1, &dot, vDSP_Length(a.count))
        } else {
            withUnsafeTemporaryAllocation(of: Float.self, capacity: a.count) { aligned in
                if let dst = aligned.baseAddress {
                    UnsafeMutableRawBufferPointer(aligned).copyMemory(from: rawFloat32Bytes)
                    vDSP_dotpr(a, 1, dst, 1, &dot, vDSP_Length(a.count))
                }
            }
        }
        guard dot.isFinite else { return 0 }
        return max(-1, min(1, dot))
    }

    public static func encodeFloat32(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { buf in
            Data(buffer: buf)
        }
    }

    public static func decodeFloat32(_ data: Data) -> [Float] {
        let stride = MemoryLayout<Float>.stride
        guard data.count >= stride, data.count % stride == 0 else { return [] }
        let count = data.count / stride
        return Array<Float>(unsafeUninitializedCapacity: count) { buffer, initializedCount in
            let dst = UnsafeMutableRawBufferPointer(buffer)
            _ = data.copyBytes(to: dst, count: count * stride)
            initializedCount = count
        }
    }
}

/// 零下载即用的多语言局部语义向量编码器：
/// - 主路径采用统一的 256 维 L2 归一化特征投影（支持拉丁词根、camelCase 拆分、CJK 单字+双字滑窗与中英概念桥），
///   确保任意环境均保持一致的向量维度并毫秒级运行；
/// - 可叠加系统 `NLContextualEmbedding` 进行精排加权。
public enum SemanticEmbedder {

    public static let modelID = "gotoo-multilingual-256-v1"
    public static let dimension = 256

    private static let conceptSynonyms: [(Set<String>, String)] = [
        (["invoice", "receipt", "bill", "tax", "quote", "发票", "收据", "账单", "报销", "报价"], "concept_finance"),
        (["contract", "agreement", "nda", "legal", "合同", "协议", "法务"], "concept_contract"),
        (["screenshot", "screen", "capture", "截图", "截屏", "报错", "error"], "concept_screenshot"),
        (["design", "figma", "sketch", "mockup", "logo", "icon", "设计", "视觉", "原型", "海报"], "concept_design"),
        (["swift", "python", "typescript", "javascript", "code", "source", "代码", "脚本", "工程"], "concept_code"),
        (["photo", "camera", "vacation", "portrait", "照片", "摄影", "相册"], "concept_photo"),
        (["report", "summary", "presentation", "deck", "slides", "报告", "总结", "方案", "汇报"], "concept_report"),
    ]

    public static func embed(text: String) -> [Float] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [Float](repeating: 0, count: dimension) }

        var vec = [Float](repeating: 0, count: dimension)
        let tokens = tokenizeMultilingual(cleaned)

        for (token, weight) in tokens {
            let h1 = fnv1a64(token)
            let bucket = Int(h1 % UInt64(dimension))
            let sign: Float = ((h1 >> 63) == 0) ? 1.0 : -1.0
            vec[bucket] += sign * weight
        }

        // 中英概念同义锚点增强跨语种召回（例如搜「发票」也能命中 invoice_acme.pdf）
        let lower = cleaned.lowercased()
        for (triggers, anchor) in conceptSynonyms {
            if triggers.contains(where: { lower.contains($0) }) {
                let h = fnv1a64(anchor)
                let b1 = Int(h % UInt64(dimension))
                let b2 = Int((h >> 16) % UInt64(dimension))
                vec[b1] += 2.2
                vec[b2] += 1.6
            }
        }

        return VectorMath.l2Normalize(vec)
    }

    public static func searchTokensString(for url: URL, extra: [String] = []) -> String {
        let joined = ([url.lastPathComponent, url.deletingLastPathComponent().lastPathComponent] + extra).joined(separator: " ")
        var seen = Set<String>()
        var ordered: [String] = []
        for tok in tokenizeMultilingual(joined).map(\.0) where seen.insert(tok).inserted {
            ordered.append(tok)
        }
        return ordered.joined(separator: " ")
    }

    /// 为 FTS5 文本生成保留原始词+连续 CJK 双字切片的索引串（解决 unicode61 无法匹配中文子串问题）。
    public static func ftsSearchableText(from raw: String, maxChars: Int = 16_000) -> String {
        let clipped = String(raw.prefix(maxChars))
        var seen = Set<String>()
        var cjkTokens: [String] = []
        var currentRun: [String] = []

        func flushRun() {
            if currentRun.count >= 2 {
                for i in 0..<(currentRun.count - 1) {
                    let bigram = currentRun[i] + currentRun[i + 1]
                    if seen.insert(bigram).inserted {
                        cjkTokens.append(bigram)
                    }
                }
            } else if let single = currentRun.first, seen.insert(single).inserted {
                cjkTokens.append(single)
            }
            currentRun.removeAll(keepingCapacity: true)
        }

        for scalar in clipped.unicodeScalars {
            if isCJK(scalar) {
                currentRun.append(String(scalar))
            } else {
                flushRun()
            }
        }
        flushRun()

        if cjkTokens.isEmpty { return clipped }
        return clipped + "\n" + cjkTokens.prefix(1500).joined(separator: " ")
    }

    public static func tokenizeMultilingual(_ text: String) -> [(String, Float)] {
        var result: [(String, Float)] = []
        let splitChars = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)

        // 1. 拉丁词条与 camelCase / 首字母缩写拆词
        let words = text.components(separatedBy: splitChars).filter { !$0.isEmpty }
        for word in words {
            let parts = splitCamelCase(word)
            for p in parts {
                let low = p.lowercased()
                if low.count >= 2 {
                    result.append((low, 1.0))
                }
            }
            let lowFull = word.lowercased()
            if lowFull.count >= 2 && parts.count > 1 {
                result.append((lowFull, 1.2))
            }
        }

        // 1b. 保留含下划线的复合标识符（如 unique_token_0 / doc_0），避免拆词后丢失单字符数字或字母后缀
        let identifierSplitChars = splitChars.subtracting(CharacterSet(charactersIn: "_"))
        let underscoreSet = CharacterSet(charactersIn: "_")
        for segment in text.components(separatedBy: identifierSplitChars) where segment.contains("_") {
            let trimmed = segment.trimmingCharacters(in: underscoreSet)
            if trimmed.count >= 3 && trimmed.contains("_") {
                result.append((trimmed.lowercased(), 1.4))
            }
        }

        // 2. CJK 连续字符段内单字 + 2-gram 滑窗（绝不跨越空格、标点或英文字符边界）
        var currentRun: [String] = []
        func flushRun() {
            for ch in currentRun {
                result.append((ch, 0.7))
            }
            if currentRun.count >= 2 {
                for i in 0..<(currentRun.count - 1) {
                    result.append((currentRun[i] + currentRun[i + 1], 1.5))
                }
            }
            currentRun.removeAll(keepingCapacity: true)
        }
        for s in text.unicodeScalars {
            if isCJK(s) {
                currentRun.append(String(s))
            } else {
                flushRun()
            }
        }
        flushRun()
        return result
    }

    private static func splitCamelCase(_ s: String) -> [String] {
        let chars = Array(s)
        guard !chars.isEmpty else { return [] }
        var out: [String] = []
        var cur = ""
        for i in chars.indices {
            let ch = chars[i]
            if i > 0 {
                let prev = chars[i - 1]
                let nextIsLower = (i + 1 < chars.count) && chars[i + 1].isLowercase
                let boundaryFromLower = ch.isUppercase && (prev.isLowercase || prev.isNumber)
                let boundaryFromAcronym = ch.isUppercase && prev.isUppercase && nextIsLower
                if (boundaryFromLower || boundaryFromAcronym) && !cur.isEmpty {
                    out.append(cur)
                    cur = ""
                }
            }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func isCJK(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        return (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
    }

    private static func fnv1a64(_ str: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in str.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }
}
