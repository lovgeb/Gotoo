import CryptoKit
import Foundation
import os

/// 双窗格同步选择对比引擎。
public enum SyncCompareCriterion: String, CaseIterable, Sendable {
    case onlyInLeft
    case onlyInRight
    case inBoth
    case newerInLeft
    case newerInRight
    case different
    case differentContent

    public var localizedTitle: String {
        switch self {
        case .onlyInLeft: return GotooL10n.text("enum.syncCompareCriterion.onlyInLeft", defaultValue: "Only in Left Pane")
        case .onlyInRight: return GotooL10n.text("enum.syncCompareCriterion.onlyInRight", defaultValue: "Only in Right Pane")
        case .inBoth: return GotooL10n.text("enum.syncCompareCriterion.inBoth", defaultValue: "In Both Panes")
        case .newerInLeft: return GotooL10n.text("enum.syncCompareCriterion.newerInLeft", defaultValue: "Newer in Left Pane")
        case .newerInRight: return GotooL10n.text("enum.syncCompareCriterion.newerInRight", defaultValue: "Newer in Right Pane")
        case .different: return GotooL10n.text("enum.syncCompareCriterion.different", defaultValue: "Different Size or Date")
        case .differentContent:
            return GotooL10n.text("enum.syncCompareCriterion.differentContent", defaultValue: "Different Content (SHA-256)")
        }
    }
}

public struct SyncCompareResult: Sendable, Equatable {
    public let leftSelection: Set<URL>
    public let rightSelection: Set<URL>
}

public enum SyncCompareService {

    private static let hashChunkSize = 256 * 1024
    private static let defaultContentCompareConcurrency = 6

    private static func readChunk(
        from handle: FileHandle,
        maxBytes: Int,
        isCancelled: () -> Bool
    ) throws -> Data {
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        guard var buffer = try handle.read(upToCount: maxBytes), !buffer.isEmpty else {
            return Data()
        }
        while buffer.count < maxBytes {
            if isCancelled() || Task.isCancelled {
                throw CancellationError()
            }
            let remaining = maxBytes - buffer.count
            guard let next = try handle.read(upToCount: remaining), !next.isEmpty else {
                break
            }
            buffer.append(next)
        }
        return buffer
    }

    public static func computeSHA256(
        for url: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) throws -> String {
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: hashChunkSize), !chunk.isEmpty {
            if isCancelled() || Task.isCancelled {
                throw CancellationError()
            }
            hasher.update(data: chunk)
        }
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func computeSHA256Async(
        for url: URL,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> String {
        if isCancelled() || Task.isCancelled {
            throw CancellationError()
        }
        let taskCancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await BlockingIOExecutor.runThrowing(qos: .userInitiated) {
                try computeSHA256(
                    for: url,
                    isCancelled: { isCancelled() || taskCancelled.withLock { $0 } }
                )
            }
        } onCancel: {
            taskCancelled.withLock { $0 = true }
        }
    }

    static func compareLocalFiles(
        leftURL: URL,
        rightURL: URL,
        chunkSize: Int = hashChunkSize,
        isCancelled: @Sendable () -> Bool = { false },
        onChunkRead: ((Int) -> Void)? = nil
    ) -> Bool? {
        guard leftURL.isFileURL, rightURL.isFileURL else { return nil }
        if isCancelled() || Task.isCancelled { return nil }
        let effectiveChunkSize = max(1, chunkSize)
        do {
            let leftHandle = try FileHandle(forReadingFrom: leftURL)
            defer { try? leftHandle.close() }
            let rightHandle = try FileHandle(forReadingFrom: rightURL)
            defer { try? rightHandle.close() }

            while true {
                if isCancelled() || Task.isCancelled { return nil }
                let leftChunk = try readChunk(from: leftHandle, maxBytes: effectiveChunkSize, isCancelled: isCancelled)
                if isCancelled() || Task.isCancelled { return nil }
                let rightChunk = try readChunk(from: rightHandle, maxBytes: effectiveChunkSize, isCancelled: isCancelled)
                let bytesRead = leftChunk.count + rightChunk.count
                if bytesRead > 0 {
                    onChunkRead?(bytesRead)
                }
                if leftChunk.isEmpty && rightChunk.isEmpty {
                    return false
                }
                if leftChunk != rightChunk {
                    return true
                }
            }
        } catch {
            return nil
        }
    }

    public static func filesHaveDifferentContent(
        leftURL: URL,
        rightURL: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> Bool? {
        compareLocalFiles(leftURL: leftURL, rightURL: rightURL, isCancelled: isCancelled)
    }

    static func filesHaveDifferentContentAsync(
        leftURL: URL,
        rightURL: URL,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> Bool? {
        if isCancelled() || Task.isCancelled {
            return nil
        }
        let taskCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await BlockingIOExecutor.run(qos: .userInitiated) {
                compareLocalFiles(
                    leftURL: leftURL,
                    rightURL: rightURL,
                    isCancelled: { isCancelled() || taskCancelled.withLock { $0 } }
                )
            }
        } onCancel: {
            taskCancelled.withLock { $0 = true }
        }
    }

    public static func compareAsync(
        left: [FileEntry],
        right: [FileEntry],
        criterion: SyncCompareCriterion,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> SyncCompareResult {
        if isCancelled() || Task.isCancelled {
            return SyncCompareResult(leftSelection: [], rightSelection: [])
        }
        guard criterion == .differentContent else {
            let taskCancelled = OSAllocatedUnfairLock(initialState: false)
            return await withTaskCancellationHandler {
                await BlockingIOExecutor.run(qos: .userInitiated) {
                    compare(
                        left: left,
                        right: right,
                        criterion: criterion,
                        isCancelled: { isCancelled() || taskCancelled.withLock { $0 } }
                    )
                }
            } onCancel: {
                taskCancelled.withLock { $0 = true }
            }
        }

        let rightByName = Dictionary(right.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var leftSel = Set<URL>()
        var rightSel = Set<URL>()
        var localCandidates: [(leftURL: URL, rightURL: URL)] = []

        for item in left {
            if isCancelled() || Task.isCancelled {
                return SyncCompareResult(leftSelection: leftSel, rightSelection: rightSel)
            }
            guard let r = rightByName[item.name] else { continue }
            if item.isDirectory != r.isDirectory {
                leftSel.insert(item.url)
                rightSel.insert(r.url)
                continue
            }
            if item.isDirectory && r.isDirectory {
                continue
            }
            if item.fileSize != r.fileSize {
                leftSel.insert(item.url)
                rightSel.insert(r.url)
                continue
            }
            if !item.isRemote && !r.isRemote && item.url.isFileURL && r.url.isFileURL {
                localCandidates.append((leftURL: item.url, rightURL: r.url))
            } else if let lD = item.modificationDate, let rD = r.modificationDate, abs(lD.timeIntervalSince(rD)) > 1 {
                leftSel.insert(item.url)
                rightSel.insert(r.url)
            }
        }

        if !localCandidates.isEmpty && !(isCancelled() || Task.isCancelled) {
            let concurrencyLimit = max(1, min(defaultContentCompareConcurrency, localCandidates.count))
            let differingPairs = await withTaskGroup(
                of: (URL, URL, Bool).self,
                returning: [(URL, URL)].self
            ) { group in
                var nextIndex = 0
                var inFlight = 0
                var results: [(URL, URL)] = []
                var cancelled = false

                while nextIndex < localCandidates.count && inFlight < concurrencyLimit {
                    if isCancelled() || Task.isCancelled {
                        cancelled = true
                        break
                    }
                    let candidate = localCandidates[nextIndex]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        let differs = await filesHaveDifferentContentAsync(
                            leftURL: candidate.leftURL,
                            rightURL: candidate.rightURL,
                            isCancelled: isCancelled
                        )
                        return (candidate.leftURL, candidate.rightURL, differs == true)
                    }
                }

                if cancelled {
                    group.cancelAll()
                }

                while let (leftURL, rightURL, differs) = await group.next() {
                    inFlight -= 1
                    if isCancelled() || Task.isCancelled {
                        if !cancelled {
                            cancelled = true
                            group.cancelAll()
                        }
                        continue
                    }
                    if differs {
                        results.append((leftURL, rightURL))
                    }
                    if !cancelled && nextIndex < localCandidates.count {
                        let candidate = localCandidates[nextIndex]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            let differs = await filesHaveDifferentContentAsync(
                                leftURL: candidate.leftURL,
                                rightURL: candidate.rightURL,
                                isCancelled: isCancelled
                            )
                            return (candidate.leftURL, candidate.rightURL, differs == true)
                        }
                    }
                }

                return results
            }

            for (leftURL, rightURL) in differingPairs {
                leftSel.insert(leftURL)
                rightSel.insert(rightURL)
            }
        }

        return SyncCompareResult(leftSelection: leftSel, rightSelection: rightSel)
    }

    public static func compare(
        left: [FileEntry],
        right: [FileEntry],
        criterion: SyncCompareCriterion,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> SyncCompareResult {
        let leftByName = Dictionary(left.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let rightByName = Dictionary(right.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        var leftSel = Set<URL>()
        var rightSel = Set<URL>()

        switch criterion {
        case .onlyInLeft:
            for item in left where rightByName[item.name] == nil {
                leftSel.insert(item.url)
            }

        case .onlyInRight:
            for item in right where leftByName[item.name] == nil {
                rightSel.insert(item.url)
            }

        case .inBoth:
            for item in left {
                if let r = rightByName[item.name] {
                    leftSel.insert(item.url)
                    rightSel.insert(r.url)
                }
            }

        case .newerInLeft:
            for item in left {
                if let r = rightByName[item.name],
                    let lDate = item.modificationDate,
                    let rDate = r.modificationDate,
                    lDate > rDate.addingTimeInterval(1)
                {
                    leftSel.insert(item.url)
                }
            }

        case .newerInRight:
            for item in right {
                if let l = leftByName[item.name],
                    let rDate = item.modificationDate,
                    let lDate = l.modificationDate,
                    rDate > lDate.addingTimeInterval(1)
                {
                    rightSel.insert(item.url)
                }
            }

        case .different:
            for item in left {
                if let r = rightByName[item.name] {
                    let sizeDiff = item.fileSize != r.fileSize
                    let dateDiff: Bool = {
                        guard let lD = item.modificationDate, let rD = r.modificationDate else { return false }
                        return abs(lD.timeIntervalSince(rD)) > 1
                    }()
                    if sizeDiff || dateDiff || item.isDirectory != r.isDirectory {
                        leftSel.insert(item.url)
                        rightSel.insert(r.url)
                    }
                }
            }

        case .differentContent:
            for item in left {
                if isCancelled() || Task.isCancelled { break }
                guard let r = rightByName[item.name] else { continue }
                if item.isDirectory != r.isDirectory {
                    leftSel.insert(item.url)
                    rightSel.insert(r.url)
                    continue
                }
                if item.isDirectory && r.isDirectory {
                    continue
                }
                if item.fileSize != r.fileSize {
                    leftSel.insert(item.url)
                    rightSel.insert(r.url)
                    continue
                }
                if !item.isRemote && !r.isRemote && item.url.isFileURL && r.url.isFileURL {
                    if filesHaveDifferentContent(leftURL: item.url, rightURL: r.url, isCancelled: isCancelled) == true {
                        leftSel.insert(item.url)
                        rightSel.insert(r.url)
                    }
                } else if let lD = item.modificationDate, let rD = r.modificationDate, abs(lD.timeIntervalSince(rD)) > 1 {
                    leftSel.insert(item.url)
                    rightSel.insert(r.url)
                }
            }
        }

        return SyncCompareResult(leftSelection: leftSel, rightSelection: rightSel)
    }
}
