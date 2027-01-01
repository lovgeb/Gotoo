import CryptoKit
import Foundation
import ImageIO
import Vision
import os

/// 结构化去重扫描结果：除重复组外，显式暴露扫描规模、跳过不可读路径数、根目录读取错误及上限截断标记。
public struct DedupeScanResult: Sendable, Equatable {
    public let groups: [DuplicateGroup]
    public let scannedFileCount: Int
    public let skippedUnreadableCount: Int
    public let rootReadError: String?
    public let fileLimitHit: Bool
    public let imageLimitHit: Bool
    public let maxFiles: Int
    public let maxImages: Int

    public var isPartialScan: Bool {
        fileLimitHit || imageLimitHit || skippedUnreadableCount > 0
    }

    public init(
        groups: [DuplicateGroup] = [],
        scannedFileCount: Int = 0,
        skippedUnreadableCount: Int = 0,
        rootReadError: String? = nil,
        fileLimitHit: Bool = false,
        imageLimitHit: Bool = false,
        maxFiles: Int = 500,
        maxImages: Int = 100
    ) {
        self.groups = groups
        self.scannedFileCount = scannedFileCount
        self.skippedUnreadableCount = skippedUnreadableCount
        self.rootReadError = rootReadError
        self.fileLimitHit = fileLimitHit
        self.imageLimitHit = imageLimitHit
        self.maxFiles = maxFiles
        self.maxImages = maxImages
    }
}

/// 双层去重分析器：
/// 1. 精确字节重复：按文件体积初筛后流式 SHA-256 比对；
/// 2. 视觉近似重复：通过 Apple Vision `VNGenerateImageFeaturePrintRequest` 特征向量距离聚类（捕捉连拍/多分辨率导出图）。
public enum DedupeAnalyzer {

    public static let defaultMaxVisualImages = 100

    internal static var defaultHashConcurrency: Int {
        max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
    }

    internal static var defaultVisionConcurrency: Int {
        max(1, min(4, ProcessInfo.processInfo.activeProcessorCount))
    }

    public static func analyze(
        directory: URL,
        recursive: Bool = false,
        visualSimilarityThreshold: Double = 0.86,
        maxFiles: Int = 500,
        customIgnorePatterns: [String] = [],
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (ToolOperationProgress) -> Void)? = nil
    ) -> [DuplicateGroup] {
        analyzeWithReport(
            directory: directory,
            recursive: recursive,
            visualSimilarityThreshold: visualSimilarityThreshold,
            maxFiles: maxFiles,
            maxImages: defaultMaxVisualImages,
            customIgnorePatterns: customIgnorePatterns,
            isCancelled: isCancelled,
            onProgress: onProgress
        ).groups
    }

    public static func analyzeWithReport(
        directory: URL,
        recursive: Bool = false,
        visualSimilarityThreshold: Double = 0.86,
        maxFiles: Int = 500,
        maxImages: Int = defaultMaxVisualImages,
        customIgnorePatterns: [String] = [],
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (ToolOperationProgress) -> Void)? = nil
    ) -> DedupeScanResult {
        analyzeWithReportInternal(
            directory: directory,
            recursive: recursive,
            visualSimilarityThreshold: visualSimilarityThreshold,
            maxFiles: maxFiles,
            maxImages: maxImages,
            customIgnorePatterns: customIgnorePatterns,
            hashConcurrency: defaultHashConcurrency,
            visionConcurrency: defaultVisionConcurrency,
            isCancelled: isCancelled,
            onProgress: onProgress
        )
    }

    internal static func analyzeWithReportInternal(
        directory: URL,
        recursive: Bool = false,
        visualSimilarityThreshold: Double = 0.86,
        maxFiles: Int = 500,
        maxImages: Int = defaultMaxVisualImages,
        customIgnorePatterns: [String] = [],
        hashConcurrency: Int = defaultHashConcurrency,
        visionConcurrency: Int = defaultVisionConcurrency,
        isCancelled: @Sendable () -> Bool = { false },
        onProgress: (@Sendable (ToolOperationProgress) -> Void)? = nil
    ) -> DedupeScanResult {
        let effectiveMaxFiles = max(0, maxFiles)
        let effectiveMaxImages = max(0, maxImages)
        let cancelledResult = DedupeScanResult(
            groups: [],
            scannedFileCount: 0,
            skippedUnreadableCount: 0,
            rootReadError: nil,
            fileLimitHit: false,
            imageLimitHit: false,
            maxFiles: effectiveMaxFiles,
            maxImages: effectiveMaxImages
        )

        if isCancelled() || Task.isCancelled { return cancelledResult }
        onProgress?(.indeterminate("正在扫描文件…"))
        let fm = FileManager.default
        var candidateURLs: [URL] = []
        let ignorePatterns = PrivacyGuard.loadGotooIgnore(around: directory)
        var rootReadError: String?
        var skippedUnreadableCount = 0
        var fileLimitHit = false

        if recursive {
            let standardizedRootPath = directory.standardizedFileURL.path
            let resolvedRootPath = directory.resolvingSymlinksInPath().standardizedFileURL.path
            if let enumerator = fm.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, error in
                    let errStdPath = url.standardizedFileURL.path
                    let errResolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
                    if errStdPath == standardizedRootPath || errResolvedPath == resolvedRootPath {
                        if rootReadError == nil {
                            rootReadError = error.localizedDescription
                        }
                        return false
                    }
                    skippedUnreadableCount += 1
                    return true
                }
            ) {
                for case let u as URL in enumerator {
                    if isCancelled() || Task.isCancelled { return cancelledResult }
                    let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey])
                    if vals?.isSymbolicLink == true { continue }
                    if vals?.isDirectory == true {
                        if PrivacyGuard.shouldSkipDirectory(u) || vals?.isPackage == true {
                            enumerator.skipDescendants()
                        }
                        continue
                    }
                    if !PrivacyGuard.isSensitive(url: u, customPatterns: customIgnorePatterns, ignorePatterns: ignorePatterns) {
                        if candidateURLs.count >= effectiveMaxFiles {
                            fileLimitHit = true
                            break
                        }
                        candidateURLs.append(u)
                        if candidateURLs.count % 25 == 0 {
                            onProgress?(.indeterminate("已发现 \(candidateURLs.count) 个文件…"))
                        }
                    }
                }
            } else {
                do {
                    _ = try fm.contentsOfDirectory(atPath: directory.path)
                } catch {
                    rootReadError = error.localizedDescription
                }
            }
        } else {
            do {
                let items = try fm.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey],
                    options: [.skipsHiddenFiles]
                )
                for u in items {
                    if isCancelled() || Task.isCancelled { return cancelledResult }
                    let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if vals?.isSymbolicLink == true { continue }
                    if vals?.isDirectory != true && !PrivacyGuard.isSensitive(url: u, customPatterns: customIgnorePatterns, ignorePatterns: ignorePatterns) {
                        if candidateURLs.count >= effectiveMaxFiles {
                            fileLimitHit = true
                            break
                        }
                        candidateURLs.append(u)
                        if candidateURLs.count % 25 == 0 {
                            onProgress?(.indeterminate("已发现 \(candidateURLs.count) 个文件…"))
                        }
                    }
                }
            } catch {
                rootReadError = error.localizedDescription
            }
        }

        if isCancelled() || Task.isCancelled { return cancelledResult }

        if let rootReadError {
            return DedupeScanResult(
                groups: [],
                scannedFileCount: candidateURLs.count,
                skippedUnreadableCount: skippedUnreadableCount,
                rootReadError: rootReadError,
                fileLimitHit: fileLimitHit,
                imageLimitHit: false,
                maxFiles: effectiveMaxFiles,
                maxImages: effectiveMaxImages
            )
        }

        var groups: [DuplicateGroup] = []
        var exactDuplicatesPaths = Set<String>()

        // 1. 按大小桶初筛再算 SHA-256
        struct FileMeta: Sendable {
            let url: URL
            let size: Int64
            let created: Date
        }
        struct SizeEdgeKey: Hashable {
            let size: Int64
            let edgeHash: String
        }
        struct SizeDigestKey: Hashable {
            let size: Int64
            let digest: String
        }
        var bySize: [Int64: [FileMeta]] = [:]
        var metaByPath: [String: FileMeta] = [:]
        metaByPath.reserveCapacity(candidateURLs.count)
        for u in candidateURLs {
            if isCancelled() || Task.isCancelled { return cancelledResult }
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let created = vals?.creationDate ?? Date.distantFuture
            let meta = FileMeta(url: u, size: size, created: created)
            metaByPath[u.standardizedFileURL.path] = meta
            guard size > 0 else { continue }
            bySize[size, default: []].append(meta)
        }

        let sortedSizeBuckets = bySize.filter { $0.value.count >= 2 }.sorted { $0.key < $1.key }
        let totalHashFiles = sortedSizeBuckets.reduce(0) { $0 + $1.value.count }
        var hashedFiles = 0

        let partialHashCutoff: Int64 = 16 * 1024
        var smallBucketItems: [FileMeta] = []
        var largeBucketItems: [FileMeta] = []
        for (bucketSize, sameSize) in sortedSizeBuckets {
            if bucketSize > partialHashCutoff {
                largeBucketItems.append(contentsOf: sameSize)
            } else {
                smallBucketItems.append(contentsOf: sameSize)
            }
        }

        var fullHashItems: [FileMeta] = smallBucketItems
        if !largeBucketItems.isEmpty {
            if isCancelled() || Task.isCancelled { return cancelledResult }
            let partialEdges: [String?] = runBoundedParallel(
                items: largeBucketItems,
                maxWorkers: hashConcurrency,
                queueLabel: "com.gotoo.ai.dedupe.partial-hash",
                isCancelled: isCancelled
            ) { _, item -> String? in
                partialEdgeHash(url: item.url, size: item.size)
            }
            if isCancelled() || Task.isCancelled { return cancelledResult }

            var orderedEdgeKeys: [SizeEdgeKey] = []
            var byPartial: [SizeEdgeKey: [FileMeta]] = [:]
            for idx in largeBucketItems.indices {
                guard let edge = partialEdges[idx] else { continue }
                let item = largeBucketItems[idx]
                let key = SizeEdgeKey(size: item.size, edgeHash: edge)
                if byPartial[key] == nil {
                    orderedEdgeKeys.append(key)
                }
                byPartial[key, default: []].append(item)
            }
            var survivingLargeItems: [FileMeta] = []
            for key in orderedEdgeKeys {
                guard let bucket = byPartial[key], bucket.count >= 2 else { continue }
                survivingLargeItems.append(contentsOf: bucket)
            }
            let skippedCount = largeBucketItems.count - survivingLargeItems.count
            hashedFiles += max(0, skippedCount)
            fullHashItems.append(contentsOf: survivingLargeItems)
        }

        if !fullHashItems.isEmpty {
            if isCancelled() || Task.isCancelled { return cancelledResult }
            let hashProgressLock = OSAllocatedUnfairLock(initialState: hashedFiles)
            let fullDigests: [String?] = withoutActuallyEscaping(isCancelled) { escapingIsCancelled in
                runBoundedParallel(
                    items: fullHashItems,
                    maxWorkers: hashConcurrency,
                    queueLabel: "com.gotoo.ai.dedupe.sha256",
                    isCancelled: escapingIsCancelled
                ) { _, item -> String? in
                    let digest = sha256Hex(url: item.url, isCancelled: escapingIsCancelled)
                    if escapingIsCancelled() || Task.isCancelled { return nil }
                    if totalHashFiles > 0 {
                        let completed = hashProgressLock.withLock { count -> Int in
                            count += 1
                            return count
                        }
                        onProgress?(
                            .determinate(
                                completed: Int64(completed),
                                total: Int64(totalHashFiles),
                                message: "校验哈希 \(completed)/\(totalHashFiles)"
                            ))
                    }
                    return digest
                }
            }
            if isCancelled() || Task.isCancelled { return cancelledResult }

            var orderedDigestKeys: [SizeDigestKey] = []
            var byHash: [SizeDigestKey: [FileMeta]] = [:]
            for idx in fullHashItems.indices {
                guard let digest = fullDigests[idx] else { continue }
                let item = fullHashItems[idx]
                let key = SizeDigestKey(size: item.size, digest: digest)
                if byHash[key] == nil {
                    orderedDigestKeys.append(key)
                }
                byHash[key, default: []].append(item)
            }

            for key in orderedDigestKeys {
                guard let dups = byHash[key], dups.count >= 2 else { continue }
                if isCancelled() || Task.isCancelled { return cancelledResult }
                let sorted = dups.sorted { $0.created < $1.created }
                let items = sorted.enumerated().map { idx, m in
                    exactDuplicatesPaths.insert(m.url.standardizedFileURL.path)
                    let (pw, ph) = imagePixelSize(url: m.url)
                    return DuplicateGroup.Item(
                        url: m.url,
                        sizeBytes: m.size,
                        pixelWidth: pw,
                        pixelHeight: ph,
                        createdAt: m.created,
                        similarity: 1.0,
                        isRecommendedKeeper: idx == 0,
                        selectedForTrash: idx > 0
                    )
                }
                groups.append(
                    DuplicateGroup(
                        kind: .exactByte,
                        title: "完全一致 · \(sorted[0].url.lastPathComponent) (\(sorted.count) 份)",
                        items: items
                    ))
            }
        }

        if isCancelled() || Task.isCancelled { return cancelledResult }

        // 2. 视觉近似图片聚簇（仅计算轻量特征指纹，不执行 OCR，直接使用特征观测对象）
        struct ImageCandidate: Sendable {
            let url: URL
            let cachedMeta: FileMeta?
        }
        struct ImgFeature {
            let url: URL
            let size: Int64
            let pw: Int
            let ph: Int
            let created: Date
            let observation: VNFeaturePrintObservation
        }

        let allImageCandidates = candidateURLs.filter {
            ContentExtractor.classifyKind(for: $0) == "image" && !exactDuplicatesPaths.contains($0.standardizedFileURL.path)
        }
        let imageLimitHit = allImageCandidates.count > effectiveMaxImages
        let imageCandidates = Array(allImageCandidates.prefix(effectiveMaxImages))

        let imageWorkItems = imageCandidates.map { url in
            ImageCandidate(url: url, cachedMeta: metaByPath[url.standardizedFileURL.path])
        }
        let totalImages = imageWorkItems.count
        let imageProgressLock = OSAllocatedUnfairLock(initialState: 0)
        let featureSlots: [ImgFeature?] = withoutActuallyEscaping(isCancelled) { escapingIsCancelled in
            runBoundedParallel(
                items: imageWorkItems,
                maxWorkers: visionConcurrency,
                queueLabel: "com.gotoo.ai.dedupe.vision",
                isCancelled: escapingIsCancelled
            ) { _, candidate -> ImgFeature? in
                let extracted = ContentExtractor.extractVisualFeaturePrintObservation(url: candidate.url)
                if escapingIsCancelled() || Task.isCancelled { return nil }
                let feature: ImgFeature?
                if let extracted {
                    let vals =
                        candidate.cachedMeta == nil
                        ? (try? candidate.url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey]))
                        : nil
                    feature = ImgFeature(
                        url: candidate.url,
                        size: candidate.cachedMeta?.size ?? Int64(vals?.fileSize ?? 0),
                        pw: extracted.pixelWidth,
                        ph: extracted.pixelHeight,
                        created: candidate.cachedMeta?.created ?? vals?.creationDate ?? Date.distantFuture,
                        observation: extracted.observation
                    )
                } else {
                    feature = nil
                }
                if totalImages > 0 {
                    let completed = imageProgressLock.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    onProgress?(
                        .determinate(
                            completed: Int64(completed),
                            total: Int64(totalImages),
                            message: "视觉特征 \(completed)/\(totalImages)"
                        ))
                }
                return feature
            }
        }

        if isCancelled() || Task.isCancelled { return cancelledResult }

        let features = featureSlots.compactMap { $0 }

        // Vision VNFeaturePrint 欧氏距离通常在 0.0~1.5 区间，映射到 [0, 1] 相似度
        let maxDistance = Float(max(0.03, (1.0 - visualSimilarityThreshold) * 1.5))
        var visited = Set<Int>()
        if features.count >= 2 {
            onProgress?(.indeterminate("正在聚类相似图片…"))
        }
        for i in features.indices where !visited.contains(i) {
            if isCancelled() || Task.isCancelled { return cancelledResult }
            var clusterIndices = [i]
            visited.insert(i)

            for j in features.indices where !visited.contains(j) {
                if isCancelled() || Task.isCancelled { return cancelledResult }
                if let dist = ContentExtractor.visualDistance(features[i].observation, features[j].observation),
                    dist <= maxDistance
                {
                    visited.insert(j)
                    clusterIndices.append(j)
                }
            }

            if clusterIndices.count >= 2 {
                // 优先保留像素更高者，其次文件更大者
                let sorted = clusterIndices.sorted { a, b in
                    let pxA = features[a].pw * features[a].ph
                    let pxB = features[b].pw * features[b].ph
                    if pxA != pxB { return pxA > pxB }
                    if features[a].size != features[b].size { return features[a].size > features[b].size }
                    return features[a].created < features[b].created
                }
                let keeperObs = features[sorted[0]].observation
                let items = sorted.enumerated().map { pos, idx in
                    let f = features[idx]
                    let sim: Double
                    if pos == 0 {
                        sim = 1.0
                    } else if let dist = ContentExtractor.visualDistance(keeperObs, f.observation) {
                        sim = max(0.0, min(1.0, 1.0 - Double(dist) / 1.5))
                    } else {
                        sim = visualSimilarityThreshold
                    }
                    return DuplicateGroup.Item(
                        url: f.url,
                        sizeBytes: f.size,
                        pixelWidth: f.pw,
                        pixelHeight: f.ph,
                        createdAt: f.created,
                        similarity: sim,
                        isRecommendedKeeper: pos == 0,
                        selectedForTrash: pos > 0
                    )
                }
                let leadName = features[sorted[0]].url.lastPathComponent
                groups.append(
                    DuplicateGroup(
                        kind: .visualSimilar,
                        title: "视觉相似 · \(leadName) 等 \(sorted.count) 张",
                        items: items
                    ))
            }
        }

        return DedupeScanResult(
            groups: groups,
            scannedFileCount: candidateURLs.count,
            skippedUnreadableCount: skippedUnreadableCount,
            rootReadError: nil,
            fileLimitHit: fileLimitHit,
            imageLimitHit: imageLimitHit,
            maxFiles: effectiveMaxFiles,
            maxImages: effectiveMaxImages
        )
    }

    public static func buildTrashPlan(from groups: [DuplicateGroup]) -> AIActionPlan {
        let ops = groups.flatMap { group -> [AIFileOperation] in
            guard !group.items.isEmpty else { return [] }
            let keptCount = group.items.filter { !$0.selectedForTrash }.count
            let protectedIndex: Int?
            if keptCount == 0 {
                protectedIndex = group.items.firstIndex(where: \.isRecommendedKeeper) ?? 0
            } else {
                protectedIndex = nil
            }
            return group.items.enumerated().compactMap { index, item in
                guard item.selectedForTrash, index != protectedIndex else { return nil }
                return AIFileOperation(
                    kind: .moveToTrash,
                    sourceURL: item.url,
                    rationale: "\(group.kind.localizedTitle)（相似度 \(Int((item.similarity * 100).rounded()))%），保留较优版本",
                    confidence: item.similarity,
                    isApproved: true
                )
            }
        }
        return AIActionPlan(
            origin: .dedupeStudio,
            title: "去重清理（共 \(ops.count) 个冗余文件）",
            summary: "所选重复项将安全移入废纸篓，可通过事务时间轴随时还原",
            providerName: "Gotoo 双层去重工作室",
            isCloudSuggestion: false,
            operations: ops
        )
    }

    private static func sha256Hex(url: URL, isCancelled: @Sendable () -> Bool = { false }) -> String? {
        do {
            let fh = try FileHandle(forReadingFrom: url)
            defer { try? fh.close() }
            var hasher = SHA256()
            while true {
                if isCancelled() || Task.isCancelled { return nil }
                guard let chunk = try fh.read(upToCount: 256 * 1024), !chunk.isEmpty else {
                    break
                }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }

    /// 首尾各 4 KB 局部边缘指纹（大文件精确去重前置短路，避免不同内容同体积文件整盘读取）。
    private static func partialEdgeHash(url: URL, size: Int64) -> String? {
        let sampleBytes = 4096
        do {
            let fh = try FileHandle(forReadingFrom: url)
            defer { try? fh.close() }
            var hasher = SHA256()
            if let head = try fh.read(upToCount: sampleBytes) {
                hasher.update(data: head)
            }
            if size > Int64(sampleBytes) {
                try fh.seek(toOffset: UInt64(max(0, size - Int64(sampleBytes))))
                if let tail = try fh.read(upToCount: sampleBytes) {
                    hasher.update(data: tail)
                }
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }

    internal static func runBoundedParallel<Input: Sendable, Output>(
        items: [Input],
        maxWorkers: Int,
        queueLabel: String,
        isCancelled: @Sendable () -> Bool = { false },
        transform: @Sendable (Int, Input) -> Output?
    ) -> [Output?] {
        guard !items.isEmpty else { return [] }
        let count = items.count
        if isCancelled() || Task.isCancelled {
            return Array(repeating: nil, count: count)
        }

        let workerCount = max(1, min(maxWorkers, count))
        if workerCount == 1 {
            var results = Array<Output?>(repeating: nil, count: count)
            for idx in 0..<count {
                if isCancelled() || Task.isCancelled { break }
                let value = autoreleasepool {
                    transform(idx, items[idx])
                }
                if isCancelled() || Task.isCancelled { break }
                results[idx] = value
            }
            return results
        }

        return withoutActuallyEscaping(isCancelled) { escapingIsCancelled in
            withoutActuallyEscaping(transform) { escapingTransform in
                let queue = DispatchQueue(label: queueLabel, qos: .userInitiated, attributes: .concurrent)
                let group = DispatchGroup()
                let nextIndexLock = OSAllocatedUnfairLock(initialState: 0)
                let resultsLock = OSAllocatedUnfairLock<[Output?]>(
                    uncheckedState: Array(repeating: nil, count: count)
                )

                for _ in 0..<workerCount {
                    group.enter()
                    queue.async {
                        defer { group.leave() }
                        while true {
                            if escapingIsCancelled() || Task.isCancelled { return }
                            let idx = nextIndexLock.withLock { current -> Int in
                                let claimed = current
                                if claimed < count {
                                    current += 1
                                }
                                return claimed
                            }
                            guard idx < count else { return }
                            let value = autoreleasepool {
                                escapingTransform(idx, items[idx])
                            }
                            if escapingIsCancelled() || Task.isCancelled { return }
                            if let value {
                                resultsLock.withLockUnchecked { slots in
                                    slots[idx] = value
                                }
                            }
                        }
                    }
                }

                group.wait()
                return resultsLock.withLockUnchecked { $0 }
            }
        }
    }

    private static func imagePixelSize(url: URL) -> (Int, Int) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        else {
            return (0, 0)
        }
        let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (pw, ph)
    }
}
