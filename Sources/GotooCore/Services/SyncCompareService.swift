import CryptoKit
import Foundation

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

    public static func filesHaveDifferentContent(
        leftURL: URL,
        rightURL: URL,
        isCancelled: @Sendable () -> Bool = { false }
    ) -> Bool? {
        guard leftURL.isFileURL, rightURL.isFileURL else { return nil }
        do {
            let leftDigest = try computeSHA256(for: leftURL, isCancelled: isCancelled)
            if isCancelled() || Task.isCancelled { return nil }
            let rightDigest = try computeSHA256(for: rightURL, isCancelled: isCancelled)
            return leftDigest != rightDigest
        } catch {
            return nil
        }
    }

    public static func compareAsync(
        left: [FileEntry],
        right: [FileEntry],
        criterion: SyncCompareCriterion,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async -> SyncCompareResult {
        await Task.detached(priority: .userInitiated) {
            compare(left: left, right: right, criterion: criterion, isCancelled: isCancelled)
        }.value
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
