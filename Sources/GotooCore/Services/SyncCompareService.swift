import Foundation

/// 双窗格同步选择对比引擎。
public enum SyncCompareCriterion: String, CaseIterable, Sendable {
    case onlyInLeft
    case onlyInRight
    case inBoth
    case newerInLeft
    case newerInRight
    case different

    public var localizedTitle: String {
        switch self {
        case .onlyInLeft: return GotooL10n.text("enum.syncCompareCriterion.onlyInLeft", defaultValue: "Only in Left Pane")
        case .onlyInRight: return GotooL10n.text("enum.syncCompareCriterion.onlyInRight", defaultValue: "Only in Right Pane")
        case .inBoth: return GotooL10n.text("enum.syncCompareCriterion.inBoth", defaultValue: "In Both Panes")
        case .newerInLeft: return GotooL10n.text("enum.syncCompareCriterion.newerInLeft", defaultValue: "Newer in Left Pane")
        case .newerInRight: return GotooL10n.text("enum.syncCompareCriterion.newerInRight", defaultValue: "Newer in Right Pane")
        case .different: return GotooL10n.text("enum.syncCompareCriterion.different", defaultValue: "Different Content or Size")
        }
    }
}

public struct SyncCompareResult: Sendable, Equatable {
    public let leftSelection: Set<URL>
    public let rightSelection: Set<URL>
}

public enum SyncCompareService {

    public static func compare(
        left: [FileEntry],
        right: [FileEntry],
        criterion: SyncCompareCriterion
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
        }

        return SyncCompareResult(leftSelection: leftSel, rightSelection: rightSel)
    }
}
