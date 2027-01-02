import AppKit

/// Draft produced by `SmartFolderPredicateSheetController` when the user saves Smart Folder or search criteria edits.
public struct SmartFolderPredicateDraft: Equatable, Sendable {
    public var name: String
    public var scope: SearchScope
    public var scopePath: String?
    public var matchContent: Bool
    public var ruleGroup: SearchRuleGroup?
    public var serializedQuery: String
    public var rawSpotlightPredicate: String?
    public var rawSpotlightScopes: [String]?
    public var didReplaceRawSpotlightPredicate: Bool

    public init(
        name: String,
        scope: SearchScope,
        scopePath: String?,
        matchContent: Bool,
        ruleGroup: SearchRuleGroup?,
        serializedQuery: String,
        rawSpotlightPredicate: String?,
        rawSpotlightScopes: [String]?,
        didReplaceRawSpotlightPredicate: Bool
    ) {
        self.name = name
        self.scope = scope
        self.scopePath = scopePath
        self.matchContent = matchContent
        self.ruleGroup = ruleGroup
        self.serializedQuery = serializedQuery
        self.rawSpotlightPredicate = rawSpotlightPredicate
        self.rawSpotlightScopes = rawSpotlightScopes
        self.didReplaceRawSpotlightPredicate = didReplaceRawSpotlightPredicate
    }
}

/// Decision returned from `SmartFolderPredicateSheetController`.
public enum SmartFolderPredicateSheetDecision: Equatable, Sendable {
    case cancel
    case save(SmartFolderPredicateDraft)
}

/// Native AppKit modal sheet controller for visually editing Smart Folder metadata and nested `All`/`Any`/`None` search criteria.
@MainActor
public final class SmartFolderPredicateSheetController: GotooAccessibleWindowController,
    NSWindowDelegate,
    GotooThemeable,
    TextScaleResponsive
{

    public enum Mode: Equatable, Sendable {
        case editSmartFolder
        case editSearchCriteria
    }

    public enum RuleAttribute: String, CaseIterable, Equatable, Sendable {
        case kind
        case ext
        case name
        case size
        case modifiedDate
        case createdDate
        case tag
        case text

        public var localizedTitle: String {
            switch self {
            case .kind:
                return GotooL10n.text("smartFolder.attr.kind", defaultValue: "Kind")
            case .ext:
                return GotooL10n.text("smartFolder.attr.extension", defaultValue: "Extension")
            case .name:
                return GotooL10n.text("smartFolder.attr.name", defaultValue: "Name")
            case .size:
                return GotooL10n.text("smartFolder.attr.size", defaultValue: "File Size")
            case .modifiedDate:
                return GotooL10n.text("smartFolder.attr.modifiedDate", defaultValue: "Modified Date")
            case .createdDate:
                return GotooL10n.text("smartFolder.attr.createdDate", defaultValue: "Created Date")
            case .tag:
                return GotooL10n.text("smartFolder.attr.tag", defaultValue: "Tag")
            case .text:
                return GotooL10n.text("smartFolder.attr.keyword", defaultValue: "Keyword")
            }
        }
    }

    public enum SizeUnit: String, CaseIterable, Equatable, Sendable {
        case bytes = "B"
        case kilobytes = "KB"
        case megabytes = "MB"
        case gigabytes = "GB"

        public var multiplier: Int64 {
            switch self {
            case .bytes: return 1
            case .kilobytes: return 1024
            case .megabytes: return 1024 * 1024
            case .gigabytes: return 1024 * 1024 * 1024
            }
        }
    }

    public enum NameOperator: String, CaseIterable, Equatable, Sendable {
        case contains
        case doesNotContain
        case beginsWith
        case doesNotBeginWith
        case endsWith
        case doesNotEndWith
        case exact
        case isNotExact
        case regex
        case doesNotMatchRegex

        public var isNegated: Bool {
            switch self {
            case .doesNotContain, .doesNotBeginWith, .doesNotEndWith, .isNotExact, .doesNotMatchRegex:
                return true
            case .contains, .beginsWith, .endsWith, .exact, .regex:
                return false
            }
        }

        public func withNegated(_ negated: Bool) -> NameOperator {
            switch self {
            case .contains, .doesNotContain:
                return negated ? .doesNotContain : .contains
            case .beginsWith, .doesNotBeginWith:
                return negated ? .doesNotBeginWith : .beginsWith
            case .endsWith, .doesNotEndWith:
                return negated ? .doesNotEndWith : .endsWith
            case .exact, .isNotExact:
                return negated ? .isNotExact : .exact
            case .regex, .doesNotMatchRegex:
                return negated ? .doesNotMatchRegex : .regex
            }
        }

        public var localizedTitle: String {
            switch self {
            case .contains:
                return GotooL10n.text("smartFolder.nameOp.contains", defaultValue: "contains")
            case .doesNotContain:
                return GotooL10n.text("smartFolder.nameOp.doesNotContain", defaultValue: "does not contain")
            case .beginsWith:
                return GotooL10n.text("smartFolder.nameOp.beginsWith", defaultValue: "begins with")
            case .doesNotBeginWith:
                return GotooL10n.text("smartFolder.nameOp.doesNotBeginWith", defaultValue: "does not begin with")
            case .endsWith:
                return GotooL10n.text("smartFolder.nameOp.endsWith", defaultValue: "ends with")
            case .doesNotEndWith:
                return GotooL10n.text("smartFolder.nameOp.doesNotEndWith", defaultValue: "does not end with")
            case .exact:
                return GotooL10n.text("smartFolder.nameOp.exact", defaultValue: "is")
            case .isNotExact:
                return GotooL10n.text("smartFolder.nameOp.isNotExact", defaultValue: "is not")
            case .regex:
                return GotooL10n.text("smartFolder.nameOp.regex", defaultValue: "matches regex")
            case .doesNotMatchRegex:
                return GotooL10n.text("smartFolder.nameOp.doesNotMatchRegex", defaultValue: "does not match regex")
            }
        }
    }

    public enum SizeOperator: String, CaseIterable, Equatable, Sendable {
        case greaterThan
        case notGreaterThan
        case lessThan
        case notLessThan

        public init(sizeOp: SearchQuery.SizeOp, negated: Bool) {
            switch sizeOp {
            case .greaterThan:
                self = negated ? .notGreaterThan : .greaterThan
            case .lessThan:
                self = negated ? .notLessThan : .lessThan
            }
        }

        public var sizeOp: SearchQuery.SizeOp {
            switch self {
            case .greaterThan, .notGreaterThan: return .greaterThan
            case .lessThan, .notLessThan: return .lessThan
            }
        }

        public var isNegated: Bool {
            switch self {
            case .notGreaterThan, .notLessThan: return true
            case .greaterThan, .lessThan: return false
            }
        }

        public var localizedTitle: String {
            switch self {
            case .greaterThan:
                return GotooL10n.text("smartFolder.sizeOp.greaterThan", defaultValue: "greater than")
            case .notGreaterThan:
                return GotooL10n.text("smartFolder.sizeOp.notGreaterThan", defaultValue: "not greater than")
            case .lessThan:
                return GotooL10n.text("smartFolder.sizeOp.lessThan", defaultValue: "less than")
            case .notLessThan:
                return GotooL10n.text("smartFolder.sizeOp.notLessThan", defaultValue: "not less than")
            }
        }
    }

    public enum DateOperator: String, CaseIterable, Equatable, Sendable {
        case withinDays
        case notWithinDays
        case after
        case notAfter
        case before
        case notBefore
        case between
        case notBetween

        public var isNegated: Bool {
            switch self {
            case .notWithinDays, .notAfter, .notBefore, .notBetween:
                return true
            case .withinDays, .after, .before, .between:
                return false
            }
        }

        public func withNegated(_ negated: Bool) -> DateOperator {
            switch self {
            case .withinDays, .notWithinDays:
                return negated ? .notWithinDays : .withinDays
            case .after, .notAfter:
                return negated ? .notAfter : .after
            case .before, .notBefore:
                return negated ? .notBefore : .before
            case .between, .notBetween:
                return negated ? .notBetween : .between
            }
        }

        public var localizedTitle: String {
            switch self {
            case .withinDays:
                return GotooL10n.text("smartFolder.dateOp.withinDays", defaultValue: "within last")
            case .notWithinDays:
                return GotooL10n.text("smartFolder.dateOp.notWithinDays", defaultValue: "not within last")
            case .after:
                return GotooL10n.text("smartFolder.dateOp.after", defaultValue: "after")
            case .notAfter:
                return GotooL10n.text("smartFolder.dateOp.notAfter", defaultValue: "not after")
            case .before:
                return GotooL10n.text("smartFolder.dateOp.before", defaultValue: "before")
            case .notBefore:
                return GotooL10n.text("smartFolder.dateOp.notBefore", defaultValue: "not before")
            case .between:
                return GotooL10n.text("smartFolder.dateOp.between", defaultValue: "between")
            case .notBetween:
                return GotooL10n.text("smartFolder.dateOp.notBetween", defaultValue: "not between")
            }
        }
    }

    public enum RuleRowValidationError: Error, Equatable, Sendable {
        case emptyExtension
        case emptyName
        case emptyRegex
        case invalidRegex
        case invalidSize
        case invalidDays
        case invalidDate
        case emptyTag
        case emptyKeyword

        public var localizedMessage: String {
            switch self {
            case .emptyExtension:
                return GotooL10n.text("smartFolder.validation.emptyExtension", defaultValue: "Enter a file extension (e.g. pdf)")
            case .emptyName:
                return GotooL10n.text("smartFolder.validation.emptyName", defaultValue: "Enter filename text")
            case .emptyRegex:
                return GotooL10n.text("smartFolder.validation.emptyRegex", defaultValue: "Enter a regular expression")
            case .invalidRegex:
                return GotooL10n.text("smartFolder.validation.invalidRegex", defaultValue: "Enter a valid regular expression")
            case .invalidSize:
                return GotooL10n.text("smartFolder.validation.invalidSize", defaultValue: "Enter a valid non-negative file size")
            case .invalidDays:
                return GotooL10n.text("smartFolder.validation.invalidDays", defaultValue: "Enter a whole number of days (1 or more)")
            case .invalidDate:
                return GotooL10n.text("smartFolder.validation.invalidDate", defaultValue: "Enter a valid date in YYYY-MM-DD format")
            case .emptyTag:
                return GotooL10n.text("smartFolder.validation.emptyTag", defaultValue: "Enter a tag name")
            case .emptyKeyword:
                return GotooL10n.text("smartFolder.validation.emptyKeyword", defaultValue: "Enter a keyword")
            }
        }
    }

    public enum RuleGroupValidationError: Error, Equatable, Sendable {
        case emptyGroup

        public var localizedMessage: String {
            switch self {
            case .emptyGroup:
                return GotooL10n.text("smartFolder.validation.emptyGroup", defaultValue: "Add at least one rule or remove this group")
            }
        }
    }

    public struct RuleValidationReport: Equatable, Sendable {
        public var rowErrors: [UUID: RuleRowValidationError]
        public var groupErrors: [UUID: RuleGroupValidationError]

        public init(
            rowErrors: [UUID: RuleRowValidationError] = [:],
            groupErrors: [UUID: RuleGroupValidationError] = [:]
        ) {
            self.rowErrors = rowErrors
            self.groupErrors = groupErrors
        }

        public var isValid: Bool {
            rowErrors.isEmpty && groupErrors.isEmpty
        }

        public var errorCount: Int {
            rowErrors.count + groupErrors.count
        }
    }

    public enum RuleCompilationResult: Equatable, Sendable {
        case valid(SearchRuleGroup)
        case invalid(RuleValidationReport)

        public var report: RuleValidationReport {
            switch self {
            case .valid:
                return RuleValidationReport()
            case .invalid(let report):
                return report
            }
        }
    }

    public struct RuleRowModel: Equatable, Sendable {
        public let id: UUID
        public var attribute: RuleAttribute
        public var negated: Bool
        public var kindValue: SearchQuery.KindFilter
        public var textValue: String
        public var nameOperator: NameOperator
        public var sizeOp: SearchQuery.SizeOp
        public var sizeAmountText: String
        public var sizeUnit: SizeUnit
        public var dateOperator: DateOperator
        public var dateDaysText: String
        public var dateStartText: String
        public var dateEndText: String
        public var tagValue: String
        public var isCustomTag: Bool

        public init(
            id: UUID = UUID(),
            attribute: RuleAttribute = .kind,
            negated: Bool = false,
            kindValue: SearchQuery.KindFilter = .document,
            textValue: String = "",
            nameOperator: NameOperator = .contains,
            sizeOp: SearchQuery.SizeOp = .greaterThan,
            sizeAmountText: String = "10",
            sizeUnit: SizeUnit = .megabytes,
            dateOperator: DateOperator = .withinDays,
            dateDaysText: String = "7",
            dateStartText: String = SearchQuery.formatISODate(Date()),
            dateEndText: String = SearchQuery.formatISODate(Date()),
            tagValue: String = "",
            isCustomTag: Bool = false
        ) {
            self.id = id
            self.attribute = attribute
            self.negated = negated
            self.kindValue = kindValue
            self.textValue = textValue
            self.nameOperator = nameOperator
            self.sizeOp = sizeOp
            self.sizeAmountText = sizeAmountText
            self.sizeUnit = sizeUnit
            self.dateOperator = dateOperator
            self.dateDaysText = dateDaysText
            self.dateStartText = dateStartText
            self.dateEndText = dateEndText
            self.tagValue = tagValue
            self.isCustomTag = isCustomTag
        }

        public var effectiveNameOperator: NameOperator {
            nameOperator.withNegated(nameOperator.isNegated || negated)
        }

        public var effectiveSizeOperator: SizeOperator {
            SizeOperator(sizeOp: sizeOp, negated: negated)
        }

        public var effectiveDateOperator: DateOperator {
            dateOperator.withNegated(dateOperator.isNegated || negated)
        }

        public static func fromTerm(_ term: SearchQuery.Term) -> RuleRowModel {
            switch term {
            case .kind(let kind, let neg):
                return RuleRowModel(attribute: .kind, negated: neg, kindValue: kind)
            case .ext(let ext, let neg):
                return RuleRowModel(attribute: .ext, negated: neg, textValue: ext)
            case .name(let op, let value, let neg):
                let mapped: NameOperator
                switch op {
                case .contains: mapped = neg ? .doesNotContain : .contains
                case .beginsWith: mapped = neg ? .doesNotBeginWith : .beginsWith
                case .endsWith: mapped = neg ? .doesNotEndWith : .endsWith
                case .exact: mapped = neg ? .isNotExact : .exact
                }
                return RuleRowModel(attribute: .name, negated: neg, textValue: value, nameOperator: mapped)
            case .regex(let pattern, let neg):
                return RuleRowModel(
                    attribute: .name,
                    negated: neg,
                    textValue: pattern,
                    nameOperator: neg ? .doesNotMatchRegex : .regex
                )
            case .size(let op, let bytes, let neg):
                let (amountText, unit) = decomposeSize(bytes)
                return RuleRowModel(attribute: .size, negated: neg, sizeOp: op, sizeAmountText: amountText, sizeUnit: unit)
            case .modifiedWithinDays(let days, let neg):
                return RuleRowModel(
                    attribute: .modifiedDate,
                    negated: neg,
                    dateOperator: neg ? .notWithinDays : .withinDays,
                    dateDaysText: "\(max(1, days))"
                )
            case .modifiedDate(let comparison, let neg):
                return fromDateComparison(comparison, attribute: .modifiedDate, negated: neg)
            case .createdDate(let comparison, let neg):
                return fromDateComparison(comparison, attribute: .createdDate, negated: neg)
            case .tag(let tag, let neg):
                return RuleRowModel(attribute: .tag, negated: neg, tagValue: tag)
            case .text(let needle, let neg):
                return RuleRowModel(attribute: .text, negated: neg, textValue: needle)
            case .glob(let pattern, let neg):
                return RuleRowModel(attribute: .text, negated: neg, textValue: pattern)
            }
        }

        private static func fromDateComparison(_ comparison: SearchQuery.DateComparison, attribute: RuleAttribute, negated: Bool) -> RuleRowModel {
            switch comparison {
            case .withinDays(let days):
                return RuleRowModel(
                    attribute: attribute,
                    negated: negated,
                    dateOperator: negated ? .notWithinDays : .withinDays,
                    dateDaysText: "\(max(1, days))"
                )
            case .after(let date):
                return RuleRowModel(
                    attribute: attribute,
                    negated: negated,
                    dateOperator: negated ? .notAfter : .after,
                    dateStartText: SearchQuery.formatISODate(date)
                )
            case .before(let date):
                return RuleRowModel(
                    attribute: attribute,
                    negated: negated,
                    dateOperator: negated ? .notBefore : .before,
                    dateStartText: SearchQuery.formatISODate(date)
                )
            case .between(let start, let end):
                return RuleRowModel(
                    attribute: attribute,
                    negated: negated,
                    dateOperator: negated ? .notBetween : .between,
                    dateStartText: SearchQuery.formatISODate(start),
                    dateEndText: SearchQuery.formatISODate(end)
                )
            }
        }

        private static func decomposeSize(_ bytes: Int64) -> (String, SizeUnit) {
            let gb: Int64 = 1024 * 1024 * 1024
            let mb: Int64 = 1024 * 1024
            let kb: Int64 = 1024
            if bytes >= gb && bytes % gb == 0 {
                return ("\(bytes / gb)", .gigabytes)
            }
            if bytes >= mb && bytes % mb == 0 {
                return ("\(bytes / mb)", .megabytes)
            }
            if bytes >= kb && bytes % kb == 0 {
                return ("\(bytes / kb)", .kilobytes)
            }
            if bytes >= gb {
                return (String(format: "%.1f", Double(bytes) / Double(gb)), .gigabytes)
            }
            if bytes >= mb {
                return (String(format: "%.1f", Double(bytes) / Double(mb)), .megabytes)
            }
            if bytes >= kb {
                return (String(format: "%.1f", Double(bytes) / Double(kb)), .kilobytes)
            }
            return ("\(max(0, bytes))", .bytes)
        }

        public func validateTerm() -> Result<SearchQuery.Term, RuleRowValidationError> {
            switch attribute {
            case .kind:
                return .success(.kind(kindValue, negated: negated))
            case .ext:
                let cleaned = textValue.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n")).lowercased()
                guard !cleaned.isEmpty else { return .failure(.emptyExtension) }
                return .success(.ext(cleaned, negated: negated))
            case .name:
                let cleaned = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedOp = effectiveNameOperator
                switch resolvedOp {
                case .contains, .doesNotContain:
                    guard !cleaned.isEmpty else { return .failure(.emptyName) }
                    return .success(.name(op: .contains, value: cleaned, negated: resolvedOp.isNegated))
                case .beginsWith, .doesNotBeginWith:
                    guard !cleaned.isEmpty else { return .failure(.emptyName) }
                    return .success(.name(op: .beginsWith, value: cleaned, negated: resolvedOp.isNegated))
                case .endsWith, .doesNotEndWith:
                    guard !cleaned.isEmpty else { return .failure(.emptyName) }
                    return .success(.name(op: .endsWith, value: cleaned, negated: resolvedOp.isNegated))
                case .exact, .isNotExact:
                    guard !cleaned.isEmpty else { return .failure(.emptyName) }
                    return .success(.name(op: .exact, value: cleaned, negated: resolvedOp.isNegated))
                case .regex, .doesNotMatchRegex:
                    guard !cleaned.isEmpty else { return .failure(.emptyRegex) }
                    guard SearchQuery.validateRegexPattern(cleaned) else { return .failure(.invalidRegex) }
                    return .success(.regex(cleaned, negated: resolvedOp.isNegated))
                }
            case .size:
                let trimmed = sizeAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let value = Double(trimmed), value.isFinite, value >= 0 else {
                    return .failure(.invalidSize)
                }
                let product = value * Double(sizeUnit.multiplier)
                guard product.isFinite, product <= Double(Int64.max / 2) else {
                    return .failure(.invalidSize)
                }
                return .success(.size(op: sizeOp, bytes: Int64(product), negated: negated))
            case .modifiedDate:
                let resolvedOp = effectiveDateOperator
                switch buildDateComparison(for: resolvedOp) {
                case .failure(let error):
                    return .failure(error)
                case .success(let comp):
                    if case .withinDays(let days) = comp {
                        return .success(.modifiedWithinDays(max(1, days), negated: resolvedOp.isNegated))
                    }
                    return .success(.modifiedDate(comp, negated: resolvedOp.isNegated))
                }
            case .createdDate:
                let resolvedOp = effectiveDateOperator
                switch buildDateComparison(for: resolvedOp) {
                case .failure(let error):
                    return .failure(error)
                case .success(let comp):
                    return .success(.createdDate(comp, negated: resolvedOp.isNegated))
                }
            case .tag:
                let cleaned = tagValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return .failure(.emptyTag) }
                return .success(.tag(cleaned, negated: negated))
            case .text:
                let cleaned = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return .failure(.emptyKeyword) }
                return .success(.text(cleaned, negated: negated))
            }
        }

        private func buildDateComparison(for op: DateOperator) -> Result<SearchQuery.DateComparison, RuleRowValidationError> {
            switch op {
            case .withinDays, .notWithinDays:
                let trimmed = dateDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let days = Int(trimmed), days >= 1 else { return .failure(.invalidDays) }
                return .success(.withinDays(days))
            case .after, .notAfter:
                guard let date = SearchQuery.parseISODate(dateStartText, endOfDay: false) else {
                    return .failure(.invalidDate)
                }
                return .success(.after(date))
            case .before, .notBefore:
                guard let date = SearchQuery.parseISODate(dateStartText, endOfDay: false) else {
                    return .failure(.invalidDate)
                }
                return .success(.before(date))
            case .between, .notBetween:
                guard let start = SearchQuery.parseISODate(dateStartText, endOfDay: false),
                    let end = SearchQuery.parseISODate(dateEndText, endOfDay: true)
                else {
                    return .failure(.invalidDate)
                }
                return .success(start <= end ? .between(start: start, end: end) : .between(start: end, end: start))
            }
        }
    }

    public indirect enum RuleNodeModel: Equatable, Sendable {
        case rule(RuleRowModel)
        case group(RuleGroupModel)

        public var id: UUID {
            switch self {
            case .rule(let row): return row.id
            case .group(let group): return group.id
            }
        }
    }

    public struct RuleGroupModel: Equatable, Sendable {
        public let id: UUID
        public var match: SearchCompoundOperator
        public var nodes: [RuleNodeModel]

        public init(id: UUID = UUID(), match: SearchCompoundOperator = .all, nodes: [RuleNodeModel] = []) {
            self.id = id
            self.match = match
            self.nodes = nodes
        }

        public static func fromSearchRuleGroup(_ group: SearchRuleGroup) -> RuleGroupModel {
            let children: [RuleNodeModel] = group.nodes.map { node in
                switch node {
                case .term(let term):
                    return .rule(RuleRowModel.fromTerm(term))
                case .group(let sub):
                    return .group(RuleGroupModel.fromSearchRuleGroup(sub))
                }
            }
            return RuleGroupModel(match: group.match, nodes: children)
        }

        public func toSearchRuleGroup() -> RuleCompilationResult {
            var report = RuleValidationReport()
            let compiled = compile(into: &report)
            if report.isValid {
                return .valid(compiled)
            }
            return .invalid(report)
        }

        private func compile(into report: inout RuleValidationReport) -> SearchRuleGroup {
            if nodes.isEmpty {
                report.groupErrors[id] = .emptyGroup
                return SearchRuleGroup(match: match, nodes: [])
            }
            var compiledNodes: [SearchRuleNode] = []
            compiledNodes.reserveCapacity(nodes.count)
            for node in nodes {
                switch node {
                case .rule(let row):
                    switch row.validateTerm() {
                    case .success(let term):
                        compiledNodes.append(.term(term))
                    case .failure(let error):
                        report.rowErrors[row.id] = error
                    }
                case .group(let sub):
                    let converted = sub.compile(into: &report)
                    if !converted.isEmpty {
                        compiledNodes.append(.group(converted))
                    }
                }
            }
            return SearchRuleGroup(match: match, nodes: compiledNodes)
        }
    }

    /// Testing hook bypassing real window sheet presentation when non-nil.
    public static var presentationHandlerForTesting:
        ((_ mode: Mode, _ initialDraft: SmartFolderPredicateDraft, _ isRemoteBackend: Bool) -> SmartFolderPredicateSheetDecision)?

    /// Presents the visual predicate builder sheet for editing an existing `SmartFolder`.
    public static func present(
        smartFolder: SmartFolder,
        isRemoteBackend: Bool = false,
        searchBackend: PaneSearchBackend? = nil,
        in window: NSWindow?
    ) async -> SmartFolderPredicateSheetDecision {
        let resolvedBackend = searchBackend ?? (isRemoteBackend ? .remote : .local)
        let controller = SmartFolderPredicateSheetController(
            mode: .editSmartFolder,
            name: smartFolder.name,
            query: smartFolder.query,
            ruleGroup: smartFolder.ruleGroup,
            scope: smartFolder.scope,
            scopePath: smartFolder.scopePath,
            matchContent: smartFolder.matchContent,
            rawSpotlightPredicate: smartFolder.rawSpotlightPredicate,
            rawSpotlightScopes: smartFolder.rawSpotlightScopes,
            isRemoteBackend: resolvedBackend != .local,
            searchBackend: resolvedBackend
        )
        if let hook = presentationHandlerForTesting {
            return hook(.editSmartFolder, controller.buildDraft(), resolvedBackend != .local)
        }
        guard let sheetWindow = controller.window else { return .cancel }
        _ = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: window)
        return controller.decision
    }

    /// Presents the visual predicate builder sheet for refining an active search.
    public static func presentForSearch(
        query: String,
        ruleGroup: SearchRuleGroup?,
        scope: SearchScope,
        scopePath: String?,
        matchContent: Bool,
        isRemoteBackend: Bool,
        searchBackend: PaneSearchBackend? = nil,
        in window: NSWindow?
    ) async -> SmartFolderPredicateSheetDecision {
        let resolvedBackend = searchBackend ?? (isRemoteBackend ? .remote : .local)
        let controller = SmartFolderPredicateSheetController(
            mode: .editSearchCriteria,
            name: "",
            query: query,
            ruleGroup: ruleGroup,
            scope: scope,
            scopePath: scopePath,
            matchContent: matchContent,
            rawSpotlightPredicate: nil,
            rawSpotlightScopes: nil,
            isRemoteBackend: resolvedBackend != .local,
            searchBackend: resolvedBackend
        )
        if let hook = presentationHandlerForTesting {
            return hook(.editSearchCriteria, controller.buildDraft(), resolvedBackend != .local)
        }
        guard let sheetWindow = controller.window else { return .cancel }
        _ = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: window)
        return controller.decision
    }

    public let mode: Mode
    public let searchBackend: PaneSearchBackend
    public let isRemoteBackend: Bool
    public var announcementService: AccessibilityAnnouncementService
    public private(set) var decision: SmartFolderPredicateSheetDecision = .cancel

    public var folderName: String {
        didSet {
            if nameField.stringValue != folderName {
                nameField.stringValue = folderName
            }
            updateSummaryAndButtons()
        }
    }
    public var selectedScope: SearchScope
    public var scopePath: String?
    public var matchContent: Bool
    public private(set) var preservedRawSpotlightPredicate: String?
    public private(set) var preservedRawSpotlightScopes: [String]?
    public private(set) var didReplaceRawSpotlightPredicate: Bool = false
    public private(set) var rootGroupModel: RuleGroupModel
    public private(set) var currentValidationReport: RuleValidationReport = RuleValidationReport()

    public var isPreservingRawSpotlightPredicate: Bool {
        !(preservedRawSpotlightPredicate ?? "").isEmpty && !didReplaceRawSpotlightPredicate
    }

    @MainActor
    private final class ActionTarget: NSObject {
        private let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
        @objc func invoke() { handler() }
    }

    @MainActor
    private enum FocusTarget: Equatable {
        case groupOperator(groupID: UUID)
        case groupAddRule(groupID: UUID)
        case groupAddGroup(groupID: UUID)
        case groupMoveUp(groupID: UUID)
        case groupMoveDown(groupID: UUID)
        case groupRemove(groupID: UUID)
        case rowAttribute(rowID: UUID)
        case rowOperator(rowID: UUID)
        case rowPrimaryValue(rowID: UUID)
        case rowSecondaryValue(rowID: UUID)
        case rowMoveUp(rowID: UUID)
        case rowMoveDown(rowID: UUID)
        case rowRemove(rowID: UUID)
    }

    @MainActor
    private final class RenderedRowViews {
        let rowID: UUID
        let attribute: RuleAttribute
        let dateOperator: DateOperator?
        let hasCatalogButton: Bool
        let container: NSView
        var width: CGFloat
        var controlsHeight: CGFloat = 0
        var isTwoLineLayout: Bool = false
        var popUps: [GotooPopUpButton] = []
        var textFields: [GotooCapsuleTextField] = []
        var secondaryLabels: [NSTextField] = []
        var iconButtons: [GotooPillButton] = []
        let errorIcon: GotooCenteredSymbolView
        let errorLabel: NSTextField
        var attrPopUp: GotooPopUpButton?
        var operatorPopUp: GotooPopUpButton?
        var primaryValueControl: NSView?
        var secondaryValueControl: NSView?
        var moveUpButton: GotooPillButton?
        var moveDownButton: GotooPillButton?
        var removeButton: GotooPillButton?
        var tagPopUp: GotooPopUpButton?
        var tagField: GotooCapsuleTextField?
        var returnToCatalogButton: GotooPillButton?

        init(
            rowID: UUID,
            attribute: RuleAttribute,
            dateOperator: DateOperator?,
            hasCatalogButton: Bool,
            container: NSView,
            width: CGFloat,
            errorIcon: GotooCenteredSymbolView,
            errorLabel: NSTextField
        ) {
            self.rowID = rowID
            self.attribute = attribute
            self.dateOperator = dateOperator
            self.hasCatalogButton = hasCatalogButton
            self.container = container
            self.width = width
            self.errorIcon = errorIcon
            self.errorLabel = errorLabel
        }

        var orderedFocusableControls: [NSView] {
            var controls: [NSView] = []
            if let attrPopUp { controls.append(attrPopUp) }
            if let operatorPopUp { controls.append(operatorPopUp) }
            if let primaryValueControl { controls.append(primaryValueControl) }
            if let secondaryValueControl { controls.append(secondaryValueControl) }
            if let moveUpButton { controls.append(moveUpButton) }
            if let moveDownButton { controls.append(moveDownButton) }
            if let removeButton { controls.append(removeButton) }
            return controls
        }
    }

    @MainActor
    private enum RenderedChildNode {
        case row(RenderedRowViews)
        case group(RenderedGroupViews)
    }

    @MainActor
    private final class RenderedGroupViews {
        let groupID: UUID
        let depth: Int
        var width: CGFloat
        var headerHeight: CGFloat = 0
        let card: BackgroundView
        let matchLabel: NSTextField
        let ofLabel: NSTextField
        let headerLabels: [NSTextField]
        let opPopUp: GotooPopUpButton
        let headerButtons: [GotooPillButton]
        let addRuleButton: GotooPillButton
        let addGroupButton: GotooPillButton?
        let moveUpButton: GotooPillButton?
        let moveDownButton: GotooPillButton?
        let removeButton: GotooPillButton?
        let emptyErrorIcon: GotooCenteredSymbolView
        let emptyErrorLabel: NSTextField
        var children: [RenderedChildNode] = []

        init(
            groupID: UUID,
            depth: Int,
            width: CGFloat,
            card: BackgroundView,
            matchLabel: NSTextField,
            ofLabel: NSTextField,
            opPopUp: GotooPopUpButton,
            headerButtons: [GotooPillButton],
            addRuleButton: GotooPillButton,
            addGroupButton: GotooPillButton?,
            moveUpButton: GotooPillButton?,
            moveDownButton: GotooPillButton?,
            removeButton: GotooPillButton?,
            emptyErrorIcon: GotooCenteredSymbolView,
            emptyErrorLabel: NSTextField
        ) {
            self.groupID = groupID
            self.depth = depth
            self.width = width
            self.card = card
            self.matchLabel = matchLabel
            self.ofLabel = ofLabel
            self.headerLabels = [matchLabel, ofLabel]
            self.opPopUp = opPopUp
            self.headerButtons = headerButtons
            self.addRuleButton = addRuleButton
            self.addGroupButton = addGroupButton
            self.moveUpButton = moveUpButton
            self.moveDownButton = moveDownButton
            self.removeButton = removeButton
            self.emptyErrorIcon = emptyErrorIcon
            self.emptyErrorLabel = emptyErrorLabel
        }

        var orderedHeaderControls: [NSView] {
            var controls: [NSView] = [opPopUp, addRuleButton]
            if let addGroupButton { controls.append(addGroupButton) }
            if let moveUpButton { controls.append(moveUpButton) }
            if let moveDownButton { controls.append(moveDownButton) }
            if let removeButton { controls.append(removeButton) }
            return controls
        }
    }

    private let maxNestingDepth = 4
    private let rowLineGap: CGFloat = 4
    private var scaledRowControlsHeight: CGFloat { DesignTokens.scaledDimension(30) }
    private var scaledRowErrorHeight: CGFloat { DesignTokens.scaledDimension(18) }
    private var scaledActionButtonSize: CGFloat { DesignTokens.scaledDimension(DesignTokens.minPointerTarget) }
    private var actionButtonGap: CGFloat { DesignTokens.compactControlGap }
    private var didFinish = false
    private var isAdjustingWindowSize = false
    private var lastLaidOutScrollWidth: CGFloat = 0
    private var lastAnnouncedValidationError: String?
    private var rowActionTargets: [ActionTarget] = []
    private var renderedRootGroup: RenderedGroupViews?
    private var renderedRowsByID: [UUID: RenderedRowViews] = [:]
    private var renderedGroupsByID: [UUID: RenderedGroupViews] = [:]

    private let headerTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let metadataCard = BackgroundView(frame: .zero)
    private let nameLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let nameField = GotooCapsuleTextField(frame: .zero)
    private let scopeLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let scopePopUp = GotooPopUpButton(frame: .zero)
    private let scopePathLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let scopePathField = GotooCapsuleTextField(frame: .zero)
    private let chooseFolderButton: GotooPillButton
    private let matchContentCheckBox: GotooCheckBox
    private let matchContentLabel = NSTextField(wrappingLabelWithString: "")

    private let rawPredicateBanner = BackgroundView(frame: .zero)
    private let rawPredicateTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let rawPredicateDetailLabel = NSTextField(wrappingLabelWithString: "")
    private let rawPredicateCodeLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let replaceRawPredicateButton: GotooPillButton

    private let rulesContainerCard = BackgroundView(frame: .zero)
    private let rulesScrollView = NSScrollView(frame: .zero)
    private let rulesDocumentView = FlippedView(frame: .zero)

    private let summaryLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let cancelButton: GotooPillButton
    private let saveButton: GotooPillButton

    private var availableScopes: [SearchScope] {
        isRemoteBackend ? [.remote] : [.currentFolder, .spotlight, .semantic]
    }

    private var tagCatalogNames: [String] {
        AppState.shared.tagCatalog.map(\.name)
    }

    public init(
        mode: Mode,
        name: String,
        query: String,
        ruleGroup: SearchRuleGroup?,
        scope: SearchScope,
        scopePath: String?,
        matchContent: Bool,
        rawSpotlightPredicate: String?,
        rawSpotlightScopes: [String]?,
        isRemoteBackend: Bool = false,
        searchBackend: PaneSearchBackend? = nil,
        announcementService: AccessibilityAnnouncementService = .shared
    ) {
        let resolvedBackend = searchBackend ?? (isRemoteBackend ? .remote : .local)
        self.mode = mode
        self.searchBackend = resolvedBackend
        self.isRemoteBackend = resolvedBackend != .local
        self.announcementService = announcementService
        self.folderName = name
        self.selectedScope = resolvedBackend.normalizedScope(scope)
        self.scopePath = scopePath
        self.matchContent = resolvedBackend.allowsMatchContent ? matchContent : false
        self.preservedRawSpotlightPredicate = rawSpotlightPredicate
        self.preservedRawSpotlightScopes = rawSpotlightScopes

        let resolvedQuery = ruleGroup.map { SearchQuery(ruleGroup: $0, rawQuery: query) } ?? SearchQuery(rawQuery: query)
        var initialModel = RuleGroupModel.fromSearchRuleGroup(resolvedQuery.rootGroup)
        if initialModel.nodes.isEmpty {
            initialModel.nodes.append(.rule(RuleRowModel(attribute: .kind, kindValue: .document)))
        }
        self.rootGroupModel = initialModel

        self.chooseFolderButton = GotooPillButton(
            title: GotooL10n.text("smartFolder.sheet.chooseFolder", defaultValue: "Choose…"),
            style: .neutral,
            tooltip: GotooL10n.text("smartFolder.sheet.chooseFolderTooltip", defaultValue: "Choose folder path for Current Folder scope")
        )
        self.matchContentCheckBox = GotooCheckBox(
            title: "",
            isChecked: self.matchContent
        )
        self.replaceRawPredicateButton = GotooPillButton(
            title: GotooL10n.text("smartFolder.sheet.replaceRawPredicate", defaultValue: "Replace with Visual Rules…"),
            style: .neutral,
            tooltip: GotooL10n.text(
                "smartFolder.sheet.replaceRawPredicateTooltip",
                defaultValue: "Clear the preserved Spotlight predicate and build visual rules instead"
            )
        )
        self.cancelButton = GotooPillButton(
            title: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .neutral,
            tooltip: GotooL10n.text("common.cancel", defaultValue: "Cancel")
        )
        let primaryTitle =
            mode == .editSmartFolder
            ? GotooL10n.text("common.save", defaultValue: "Save")
            : GotooL10n.text("smartFolder.sheet.applyCriteria", defaultValue: "Apply Criteria")
        self.saveButton = GotooPillButton(
            title: primaryTitle,
            style: .accent,
            tooltip: "\(primaryTitle) ↵"
        )

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 540),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title =
            mode == .editSmartFolder
            ? GotooL10n.text("smartFolder.sheet.editTitle", defaultValue: "Edit Smart Folder")
            : GotooL10n.text("smartFolder.sheet.criteriaTitle", defaultValue: "Edit Search Criteria")
        win.minSize = NSSize(width: 560, height: 420)
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self

        buildUI()
        registerForThemeUpdates()
        applyTheme()
        rebuildRuleTreeViews()
        layoutSheet()
        updateSummaryAndButtons(announceErrors: false)
        rebuildKeyViewLoop()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - Key-View Loop & Focus Management

    public override func keyViewLoopRoots() -> [NSView] {
        var roots: [NSView] = []
        if mode == .editSmartFolder && !nameField.isHidden {
            roots.append(nameField)
        }
        if !scopePopUp.isHidden && scopePopUp.isEnabled {
            roots.append(scopePopUp)
        }
        if selectedScope == .currentFolder && !isRemoteBackend && !scopePathField.isHidden {
            roots.append(scopePathField)
            if !chooseFolderButton.isHidden {
                roots.append(chooseFolderButton)
            }
        }
        if !matchContentCheckBox.isHidden && matchContentCheckBox.isEnabled {
            roots.append(matchContentCheckBox)
        }

        if isPreservingRawSpotlightPredicate {
            if !replaceRawPredicateButton.isHidden {
                roots.append(replaceRawPredicateButton)
            }
        } else if let rootViews = renderedRootGroup {
            appendKeyViewRoots(for: rootViews, into: &roots)
        }

        roots.append(cancelButton)
        if saveButton.isEnabled {
            roots.append(saveButton)
        }
        return roots.filter { !$0.isHidden && $0.superview != nil }
    }

    public override func preferredInitialFirstResponder() -> NSView? {
        if mode == .editSmartFolder && !nameField.isHidden {
            return nameField.textField
        }
        if !scopePopUp.isHidden && scopePopUp.isEnabled {
            return scopePopUp
        }
        if isPreservingRawSpotlightPredicate {
            return replaceRawPredicateButton
        }
        if let rootViews = renderedRootGroup {
            return rootViews.opPopUp
        }
        return cancelButton
    }

    private func appendKeyViewRoots(for groupViews: RenderedGroupViews, into roots: inout [NSView]) {
        roots.append(contentsOf: groupViews.orderedHeaderControls)
        for child in groupViews.children {
            switch child {
            case .row(let rowViews):
                roots.append(contentsOf: rowViews.orderedFocusableControls)
            case .group(let subViews):
                appendKeyViewRoots(for: subViews, into: &roots)
            }
        }
    }

    private func resolvedFirstResponderView() -> NSView? {
        guard let responder = window?.firstResponder else { return nil }
        if let textView = responder as? NSTextView,
            let delegateView = textView.delegate as? NSView
        {
            return delegateView
        }
        return responder as? NSView
    }

    private func viewMatchesControl(_ view: NSView, control: NSView) -> Bool {
        if let capsule = control as? GotooCapsuleTextField {
            return view === capsule || view === capsule.textField || view.isDescendant(of: capsule)
        }
        return view === control || view.isDescendant(of: control)
    }

    private func focusableResponder(for control: NSView) -> NSView {
        if let capsule = control as? GotooCapsuleTextField {
            return capsule.textField
        }
        return control
    }

    private func captureCurrentRuleTreeFocusTarget() -> FocusTarget? {
        guard let responderView = resolvedFirstResponderView() else { return nil }
        for (groupID, groupViews) in renderedGroupsByID {
            if viewMatchesControl(responderView, control: groupViews.opPopUp) {
                return .groupOperator(groupID: groupID)
            }
            if viewMatchesControl(responderView, control: groupViews.addRuleButton) {
                return .groupAddRule(groupID: groupID)
            }
            if let addGroupBtn = groupViews.addGroupButton, viewMatchesControl(responderView, control: addGroupBtn) {
                return .groupAddGroup(groupID: groupID)
            }
            if let upBtn = groupViews.moveUpButton, viewMatchesControl(responderView, control: upBtn) {
                return .groupMoveUp(groupID: groupID)
            }
            if let downBtn = groupViews.moveDownButton, viewMatchesControl(responderView, control: downBtn) {
                return .groupMoveDown(groupID: groupID)
            }
            if let removeBtn = groupViews.removeButton, viewMatchesControl(responderView, control: removeBtn) {
                return .groupRemove(groupID: groupID)
            }
        }
        for (rowID, rowViews) in renderedRowsByID {
            if let attrPopUp = rowViews.attrPopUp, viewMatchesControl(responderView, control: attrPopUp) {
                return .rowAttribute(rowID: rowID)
            }
            if let operatorPopUp = rowViews.operatorPopUp, viewMatchesControl(responderView, control: operatorPopUp) {
                return .rowOperator(rowID: rowID)
            }
            if let primary = rowViews.primaryValueControl, viewMatchesControl(responderView, control: primary) {
                return .rowPrimaryValue(rowID: rowID)
            }
            if let secondary = rowViews.secondaryValueControl, viewMatchesControl(responderView, control: secondary) {
                return .rowSecondaryValue(rowID: rowID)
            }
            if let upBtn = rowViews.moveUpButton, viewMatchesControl(responderView, control: upBtn) {
                return .rowMoveUp(rowID: rowID)
            }
            if let downBtn = rowViews.moveDownButton, viewMatchesControl(responderView, control: downBtn) {
                return .rowMoveDown(rowID: rowID)
            }
            if let removeBtn = rowViews.removeButton, viewMatchesControl(responderView, control: removeBtn) {
                return .rowRemove(rowID: rowID)
            }
        }
        return nil
    }

    private func focusTargetBelongsToSubtree(_ target: FocusTarget, nodeID: UUID, in group: RuleGroupModel) -> Bool {
        let targetNodeID: UUID
        switch target {
        case .groupOperator(let id),
            .groupAddRule(let id),
            .groupAddGroup(let id),
            .groupMoveUp(let id),
            .groupMoveDown(let id),
            .groupRemove(let id):
            targetNodeID = id
        case .rowAttribute(let id),
            .rowOperator(let id),
            .rowPrimaryValue(let id),
            .rowSecondaryValue(let id),
            .rowMoveUp(let id),
            .rowMoveDown(let id),
            .rowRemove(let id):
            targetNodeID = id
        }
        if targetNodeID == nodeID {
            return true
        }
        guard let targetNode = findNode(id: nodeID, in: group) else { return false }
        if case .group(let subGroup) = targetNode {
            return containsNode(id: targetNodeID, in: subGroup)
        }
        return false
    }

    private func findNode(id: UUID, in group: RuleGroupModel) -> RuleNodeModel? {
        for node in group.nodes {
            if node.id == id { return node }
            if case .group(let sub) = node, let found = findNode(id: id, in: sub) {
                return found
            }
        }
        return nil
    }

    private func containsNode(id: UUID, in group: RuleGroupModel) -> Bool {
        if group.id == id { return true }
        for node in group.nodes {
            if node.id == id { return true }
            if case .group(let sub) = node, containsNode(id: id, in: sub) {
                return true
            }
        }
        return false
    }

    private func defaultFocusTarget(for node: RuleNodeModel) -> FocusTarget {
        switch node {
        case .rule(let row):
            return .rowAttribute(rowID: row.id)
        case .group(let sub):
            return .groupOperator(groupID: sub.id)
        }
    }

    private func fallbackFocusTargetBeforeRemoving(nodeID: UUID, in group: RuleGroupModel) -> FocusTarget? {
        if let idx = group.nodes.firstIndex(where: { $0.id == nodeID }) {
            if idx + 1 < group.nodes.count {
                return defaultFocusTarget(for: group.nodes[idx + 1])
            }
            if idx - 1 >= 0 {
                return defaultFocusTarget(for: group.nodes[idx - 1])
            }
            return .groupAddRule(groupID: group.id)
        }
        for node in group.nodes {
            if case .group(let sub) = node,
                let found = fallbackFocusTargetBeforeRemoving(nodeID: nodeID, in: sub)
            {
                return found
            }
        }
        return nil
    }

    private func resolveFocusControl(for target: FocusTarget) -> NSView? {
        switch target {
        case .groupOperator(let groupID):
            return renderedGroupsByID[groupID]?.opPopUp
        case .groupAddRule(let groupID):
            return renderedGroupsByID[groupID]?.addRuleButton
        case .groupAddGroup(let groupID):
            return renderedGroupsByID[groupID]?.addGroupButton ?? renderedGroupsByID[groupID]?.addRuleButton
        case .groupMoveUp(let groupID):
            if let btn = renderedGroupsByID[groupID]?.moveUpButton, btn.isEnabled { return btn }
            return renderedGroupsByID[groupID]?.moveDownButton ?? renderedGroupsByID[groupID]?.opPopUp
        case .groupMoveDown(let groupID):
            if let btn = renderedGroupsByID[groupID]?.moveDownButton, btn.isEnabled { return btn }
            return renderedGroupsByID[groupID]?.moveUpButton ?? renderedGroupsByID[groupID]?.opPopUp
        case .groupRemove(let groupID):
            return renderedGroupsByID[groupID]?.removeButton ?? renderedGroupsByID[groupID]?.addRuleButton
        case .rowAttribute(let rowID):
            return renderedRowsByID[rowID]?.attrPopUp
        case .rowOperator(let rowID):
            return renderedRowsByID[rowID]?.operatorPopUp ?? renderedRowsByID[rowID]?.attrPopUp
        case .rowPrimaryValue(let rowID):
            return renderedRowsByID[rowID]?.primaryValueControl
                ?? renderedRowsByID[rowID]?.operatorPopUp
                ?? renderedRowsByID[rowID]?.attrPopUp
        case .rowSecondaryValue(let rowID):
            return renderedRowsByID[rowID]?.secondaryValueControl
                ?? renderedRowsByID[rowID]?.primaryValueControl
                ?? renderedRowsByID[rowID]?.attrPopUp
        case .rowMoveUp(let rowID):
            if let btn = renderedRowsByID[rowID]?.moveUpButton, btn.isEnabled { return btn }
            if let btn = renderedRowsByID[rowID]?.moveDownButton, btn.isEnabled { return btn }
            return renderedRowsByID[rowID]?.attrPopUp
        case .rowMoveDown(let rowID):
            if let btn = renderedRowsByID[rowID]?.moveDownButton, btn.isEnabled { return btn }
            if let btn = renderedRowsByID[rowID]?.moveUpButton, btn.isEnabled { return btn }
            return renderedRowsByID[rowID]?.attrPopUp
        case .rowRemove(let rowID):
            if let btn = renderedRowsByID[rowID]?.removeButton, btn.isEnabled { return btn }
            return renderedRowsByID[rowID]?.attrPopUp
        }
    }

    private func restoreRuleTreeFocus(to target: FocusTarget) {
        guard let win = window else { return }
        if let control = resolveFocusControl(for: target), !control.isHidden {
            let responder = focusableResponder(for: control)
            if win.makeFirstResponder(responder) {
                return
            }
        }
        if let fallback = renderedRootGroup?.addRuleButton, win.makeFirstResponder(fallback) {
            return
        }
        if let initial = preferredInitialFirstResponder() {
            _ = win.makeFirstResponder(initial)
        }
    }

    // MARK: - Programmatic & Testing Mutators

    @discardableResult
    public func addRule(toGroupID groupID: UUID, row: RuleRowModel = RuleRowModel()) -> UUID {
        _ = mutateGroup(in: &rootGroupModel, targetID: groupID) { group in
            group.nodes.append(.rule(row))
        }
        rebuildRuleTreeViews()
        layoutSheet()
        updateSummaryAndButtons()
        return row.id
    }

    @discardableResult
    public func addSubgroup(toGroupID groupID: UUID, match: SearchCompoundOperator = .any) -> UUID? {
        let newGroup = RuleGroupModel(match: match, nodes: [.rule(RuleRowModel(attribute: .ext, textValue: "pdf"))])
        let inserted = mutateGroup(in: &rootGroupModel, targetID: groupID, currentDepth: 0) { group in
            group.nodes.append(.group(newGroup))
        }
        guard inserted else { return nil }
        rebuildRuleTreeViews()
        layoutSheet()
        updateSummaryAndButtons()
        return newGroup.id
    }

    public func removeNode(id: UUID) {
        let currentFocus = captureCurrentRuleTreeFocusTarget()
        let fallbackFocus: FocusTarget?
        if let currentFocus, focusTargetBelongsToSubtree(currentFocus, nodeID: id, in: rootGroupModel) {
            fallbackFocus = fallbackFocusTargetBeforeRemoving(nodeID: id, in: rootGroupModel)
        } else {
            fallbackFocus = currentFocus
        }
        _ = removeNode(id: id, in: &rootGroupModel)
        if rootGroupModel.nodes.isEmpty {
            rootGroupModel.nodes.append(.rule(RuleRowModel()))
        }
        rebuildRuleTreeViews(restoringFocus: fallbackFocus)
        layoutSheet()
        updateSummaryAndButtons()
    }

    public func moveNode(id: UUID, delta: Int) {
        guard delta != 0 else { return }
        _ = moveNode(id: id, delta: delta, in: &rootGroupModel)
        rebuildRuleTreeViews()
        layoutSheet()
        updateSummaryAndButtons()
    }

    public func setGroupOperator(_ op: SearchCompoundOperator, forGroupID groupID: UUID) {
        _ = mutateGroup(in: &rootGroupModel, targetID: groupID) { group in
            group.match = op
        }
        rebuildRuleTreeViews()
        updateSummaryAndButtons()
    }

    public func updateRuleRow(id: UUID, _ mutate: (inout RuleRowModel) -> Void) {
        _ = updateRow(id: id, in: &rootGroupModel, mutate: mutate)
        rebuildRuleTreeViews()
        layoutSheet()
        updateSummaryAndButtons()
    }

    public func requestReplaceRawSpotlightPredicate() async -> Bool {
        guard isPreservingRawSpotlightPredicate else { return true }
        let confirmed = await WindowSheetCoordinator.confirm(
            in: window,
            title: GotooL10n.text(
                "smartFolder.sheet.replaceConfirm.title",
                defaultValue: "Replace Imported Spotlight Predicate?"
            ),
            message: GotooL10n.text(
                "smartFolder.sheet.replaceConfirm.message",
                defaultValue:
                    "Switching to visual rules will clear the preserved raw Spotlight predicate and scopes on save. Metadata-only edits preserve them."
            ),
            confirmTitle: GotooL10n.text("smartFolder.sheet.replaceConfirm.confirm", defaultValue: "Replace"),
            cancelTitle: GotooL10n.text("common.cancel", defaultValue: "Cancel"),
            style: .warning,
            isDestructive: true
        )
        guard confirmed else { return false }
        didReplaceRawSpotlightPredicate = true
        rawPredicateBanner.isHidden = true
        rulesContainerCard.isHidden = false
        let targetFocus: FocusTarget
        if let firstNode = rootGroupModel.nodes.first {
            targetFocus = defaultFocusTarget(for: firstNode)
        } else {
            targetFocus = .groupOperator(groupID: rootGroupModel.id)
        }
        rebuildRuleTreeViews(restoringFocus: targetFocus)
        layoutSheet()
        updateSummaryAndButtons()
        return true
    }

    public func buildDraft() -> SmartFolderPredicateDraft {
        let resolvedName = effectiveFolderName
        let rawPath = scopePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPath: String? = (selectedScope == .currentFolder && !rawPath.isEmpty) ? rawPath : nil
        let effectiveMatchContent = searchBackend.allowsMatchContent ? matchContent : false

        if isPreservingRawSpotlightPredicate {
            let compiledQuery: String
            if case .valid(let group) = rootGroupModel.toSearchRuleGroup() {
                compiledQuery = SearchQuery(ruleGroup: group).serializedQueryString()
            } else {
                compiledQuery = ""
            }
            return SmartFolderPredicateDraft(
                name: resolvedName,
                scope: selectedScope,
                scopePath: resolvedPath,
                matchContent: effectiveMatchContent,
                ruleGroup: nil,
                serializedQuery: compiledQuery,
                rawSpotlightPredicate: preservedRawSpotlightPredicate,
                rawSpotlightScopes: preservedRawSpotlightScopes,
                didReplaceRawSpotlightPredicate: false
            )
        }

        switch rootGroupModel.toSearchRuleGroup() {
        case .valid(let builtGroup):
            let compiledQuery = SearchQuery(ruleGroup: builtGroup)
            return SmartFolderPredicateDraft(
                name: resolvedName,
                scope: selectedScope,
                scopePath: resolvedPath,
                matchContent: effectiveMatchContent,
                ruleGroup: builtGroup.isEmpty ? nil : builtGroup,
                serializedQuery: compiledQuery.serializedQueryString(),
                rawSpotlightPredicate: nil,
                rawSpotlightScopes: nil,
                didReplaceRawSpotlightPredicate: didReplaceRawSpotlightPredicate
            )
        case .invalid:
            return SmartFolderPredicateDraft(
                name: resolvedName,
                scope: selectedScope,
                scopePath: resolvedPath,
                matchContent: effectiveMatchContent,
                ruleGroup: nil,
                serializedQuery: "",
                rawSpotlightPredicate: nil,
                rawSpotlightScopes: nil,
                didReplaceRawSpotlightPredicate: didReplaceRawSpotlightPredicate
            )
        }
    }

    private var effectiveFolderName: String {
        if mode == .editSmartFolder {
            return nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return folderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasValidFolderName: Bool {
        mode == .editSearchCriteria || !effectiveFolderName.isEmpty
    }

    // MARK: - Tree Mutation Helpers

    private func mutateGroup(
        in group: inout RuleGroupModel,
        targetID: UUID,
        currentDepth: Int = 0,
        _ mutate: (inout RuleGroupModel) -> Void
    ) -> Bool {
        if group.id == targetID {
            guard currentDepth < maxNestingDepth else { return false }
            mutate(&group)
            return true
        }
        for idx in group.nodes.indices {
            if case .group(var sub) = group.nodes[idx] {
                if mutateGroup(in: &sub, targetID: targetID, currentDepth: currentDepth + 1, mutate) {
                    group.nodes[idx] = .group(sub)
                    return true
                }
            }
        }
        return false
    }

    private func removeNode(id: UUID, in group: inout RuleGroupModel) -> Bool {
        if let idx = group.nodes.firstIndex(where: { $0.id == id }) {
            group.nodes.remove(at: idx)
            return true
        }
        for idx in group.nodes.indices {
            if case .group(var sub) = group.nodes[idx] {
                if removeNode(id: id, in: &sub) {
                    group.nodes[idx] = .group(sub)
                    return true
                }
            }
        }
        return false
    }

    private func moveNode(id: UUID, delta: Int, in group: inout RuleGroupModel) -> Bool {
        if let idx = group.nodes.firstIndex(where: { $0.id == id }) {
            let target = idx + delta
            guard group.nodes.indices.contains(target) else { return false }
            group.nodes.swapAt(idx, target)
            return true
        }
        for idx in group.nodes.indices {
            if case .group(var sub) = group.nodes[idx] {
                if moveNode(id: id, delta: delta, in: &sub) {
                    group.nodes[idx] = .group(sub)
                    return true
                }
            }
        }
        return false
    }

    private func updateRow(id: UUID, in group: inout RuleGroupModel, mutate: (inout RuleRowModel) -> Void) -> Bool {
        for idx in group.nodes.indices {
            switch group.nodes[idx] {
            case .rule(var row) where row.id == id:
                mutate(&row)
                group.nodes[idx] = .rule(row)
                return true
            case .group(var sub):
                if updateRow(id: id, in: &sub, mutate: mutate) {
                    group.nodes[idx] = .group(sub)
                    return true
                }
            default:
                break
            }
        }
        return false
    }

    // MARK: - UI Setup & Layout

    private func buildUI() {
        guard let contentView = window?.contentView else { return }
        contentView.wantsLayer = true

        headerTitleLabel.font = DesignTokens.fontTitle(15)
        headerTitleLabel.stringValue =
            mode == .editSmartFolder
            ? GotooL10n.text("smartFolder.sheet.editTitle", defaultValue: "Edit Smart Folder")
            : GotooL10n.text("smartFolder.sheet.criteriaTitle", defaultValue: "Edit Search Criteria")
        contentView.addSubview(headerTitleLabel)

        metadataCard.cornerRadius = 8
        contentView.addSubview(metadataCard)

        nameLabel.font = DesignTokens.fontMedium(12)
        nameLabel.stringValue = GotooL10n.text("smartFolder.sheet.nameLabel", defaultValue: "Name")
        nameField.stringValue = folderName
        nameField.placeholderString = GotooL10n.text("smartFolder.sheet.namePlaceholder", defaultValue: "Smart Folder name")
        GotooAccessibilityHelpers.associateLabel(nameLabel, with: nameField)
        nameField.onTextChanged = { [weak self] text in
            self?.folderName = text
            self?.updateSummaryAndButtons()
        }

        scopeLabel.font = DesignTokens.fontMedium(12)
        scopeLabel.stringValue = GotooL10n.text("smartFolder.sheet.scopeLabel", defaultValue: "Scope")
        let scopes = availableScopes
        scopePopUp.setCases(scopes, selected: selectedScope) { $0.localizedTitle }
        GotooAccessibilityHelpers.associateLabel(scopeLabel, with: scopePopUp)
        scopePopUp.isEnabled = !isRemoteBackend
        scopePopUp.onSelect = { [weak self] idx, _ in
            guard let self, scopes.indices.contains(idx) else { return }
            self.selectedScope = scopes[idx]
            self.updateScopePathEnabledState()
            self.layoutSheet()
            self.rebuildKeyViewLoop()
        }

        scopePathLabel.font = DesignTokens.fontMedium(12)
        scopePathLabel.stringValue = GotooL10n.text("smartFolder.sheet.folderLabel", defaultValue: "Folder")
        scopePathField.stringValue = scopePath ?? ""
        scopePathField.placeholderString = GotooL10n.text("smartFolder.sheet.folderPlaceholder", defaultValue: "Current folder path")
        GotooAccessibilityHelpers.associateLabel(scopePathLabel, with: scopePathField)
        scopePathField.onTextChanged = { [weak self] text in
            self?.scopePath = text.isEmpty ? nil : text
        }
        chooseFolderButton.font = DesignTokens.fontSmall(11.5)
        chooseFolderButton.target = self
        chooseFolderButton.action = #selector(handleChooseFolder)

        let matchContentTitle = GotooL10n.text(
            "smartFolder.sheet.matchContent",
            defaultValue: "Match file contents in addition to filename"
        )
        matchContentCheckBox.isEnabled = searchBackend.allowsMatchContent
        matchContentCheckBox.isChecked = matchContent
        matchContentCheckBox.setAccessibilityLabel(matchContentTitle)
        matchContentCheckBox.onToggle = { [weak self] checked in
            self?.matchContent = checked
        }

        matchContentLabel.font = DesignTokens.fontSmall(12)
        matchContentLabel.stringValue = matchContentTitle
        matchContentLabel.lineBreakMode = .byWordWrapping
        matchContentLabel.maximumNumberOfLines = 0
        matchContentLabel.usesSingleLineMode = false
        matchContentLabel.cell?.wraps = true
        matchContentLabel.cell?.isScrollable = false
        let matchClick = NSClickGestureRecognizer(target: self, action: #selector(handleMatchContentLabelClick))
        matchContentLabel.addGestureRecognizer(matchClick)
        GotooAccessibilityHelpers.associateLabel(matchContentLabel, with: matchContentCheckBox)

        for subview: NSView in [
            nameLabel,
            nameField,
            scopeLabel,
            scopePopUp,
            scopePathLabel,
            scopePathField,
            chooseFolderButton,
            matchContentCheckBox,
            matchContentLabel,
        ] {
            metadataCard.addSubview(subview)
        }

        rawPredicateBanner.cornerRadius = 8
        rawPredicateTitleLabel.font = DesignTokens.fontMedium(12)
        rawPredicateTitleLabel.stringValue = GotooL10n.text(
            "smartFolder.sheet.rawBanner.title",
            defaultValue: "Preserved Finder Spotlight Predicate"
        )
        rawPredicateDetailLabel.font = DesignTokens.fontSmall(11)
        rawPredicateDetailLabel.lineBreakMode = .byWordWrapping
        rawPredicateDetailLabel.maximumNumberOfLines = 0
        rawPredicateDetailLabel.usesSingleLineMode = false
        rawPredicateDetailLabel.cell?.wraps = true
        rawPredicateDetailLabel.cell?.isScrollable = false
        rawPredicateDetailLabel.stringValue = GotooL10n.text(
            "smartFolder.sheet.rawBanner.detail",
            defaultValue: "Editing name, scope, folder path, or content matching preserves this imported Spotlight predicate."
        )
        rawPredicateCodeLabel.font = DesignTokens.fontMonospace(11)
        rawPredicateCodeLabel.lineBreakMode = .byTruncatingMiddle
        rawPredicateCodeLabel.stringValue = preservedRawSpotlightPredicate ?? ""
        replaceRawPredicateButton.font = DesignTokens.fontSmall(11.5)
        replaceRawPredicateButton.target = self
        replaceRawPredicateButton.action = #selector(handleReplaceRawPredicateClicked)
        for subview: NSView in [rawPredicateTitleLabel, rawPredicateDetailLabel, rawPredicateCodeLabel, replaceRawPredicateButton] {
            rawPredicateBanner.addSubview(subview)
        }
        contentView.addSubview(rawPredicateBanner)

        rulesContainerCard.cornerRadius = 8
        rulesScrollView.drawsBackground = false
        rulesScrollView.borderType = .noBorder
        rulesScrollView.hasVerticalScroller = true
        rulesScrollView.hasHorizontalScroller = false
        rulesScrollView.autohidesScrollers = true
        rulesScrollView.documentView = rulesDocumentView
        rulesContainerCard.addSubview(rulesScrollView)
        contentView.addSubview(rulesContainerCard)

        summaryLabel.font = DesignTokens.fontSmall(11)
        summaryLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(summaryLabel)

        cancelButton.font = DesignTokens.fontMedium(12)
        cancelButton.target = self
        cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        contentView.addSubview(cancelButton)

        saveButton.font = DesignTokens.fontMedium(12)
        saveButton.target = self
        saveButton.action = #selector(saveAction)
        saveButton.keyEquivalent = "\r"
        contentView.addSubview(saveButton)

        updateScopePathEnabledState()
    }

    private func updateScopePathEnabledState() {
        let showPath = (selectedScope == .currentFolder && !isRemoteBackend)
        scopePathLabel.isHidden = !showPath
        scopePathField.isHidden = !showPath
        chooseFolderButton.isHidden = !showPath
    }

    private func measuredWrappedTextHeight(
        _ text: String,
        font: NSFont,
        width: CGFloat,
        minimumHeight: CGFloat
    ) -> CGFloat {
        guard !text.isEmpty, width > 1 else { return minimumHeight }
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return max(minimumHeight, ceil(rect.height) + 4)
    }

    private func layoutSheet(allowWindowGrow: Bool = true) {
        guard let win = window, let contentView = win.contentView else { return }
        let pad: CGFloat = 18
        let headerTitleH = DesignTokens.scaledDimension(22)
        let headerGap: CGFloat = 10

        let initialContentW = max(320, contentView.bounds.width - pad * 2)
        let showNameRow = (mode == .editSmartFolder)
        let showPathRow = (selectedScope == .currentFolder && !isRemoteBackend)
        let metaRowH = DesignTokens.scaledDimension(28)
        let controlH = DesignTokens.scaledDimension(26)
        let checkSize = scaledActionButtonSize
        let checkGap: CGFloat = 6
        let metaGap: CGFloat = 8
        let labelW = DesignTokens.scaledDimension(68)
        let fieldX: CGFloat = 12 + labelW + 8
        let fieldW = max(120, initialContentW - fieldX - 12)
        let matchLabelW = max(80, fieldW - checkSize - checkGap)
        let matchLabelFont = matchContentLabel.font ?? DesignTokens.fontSmall(12)
        let matchLabelH = measuredWrappedTextHeight(
            matchContentLabel.stringValue,
            font: matchLabelFont,
            width: matchLabelW,
            minimumHeight: checkSize
        )
        let matchRowH = max(metaRowH, matchLabelH)

        var fixedMetaRows = 1
        if showNameRow { fixedMetaRows += 1 }
        if showPathRow { fixedMetaRows += 1 }
        let totalMetaRows = fixedMetaRows + 1
        let metaH = CGFloat(fixedMetaRows) * metaRowH + matchRowH + CGFloat(totalMetaRows - 1) * metaGap + 20

        let footerY: CGFloat = 16
        let btnH = DesignTokens.scaledDimension(28)
        let summaryH = DesignTokens.scaledDimension(24)
        let areaBottom = footerY + btnH + 12

        let rawInnerW = max(120, initialContentW - 28)
        let rawTitleH = DesignTokens.scaledDimension(20)
        let rawDetailFont = rawPredicateDetailLabel.font ?? DesignTokens.fontSmall(11)
        let rawDetailH = measuredWrappedTextHeight(
            rawPredicateDetailLabel.stringValue,
            font: rawDetailFont,
            width: rawInnerW,
            minimumHeight: DesignTokens.scaledDimension(20)
        )
        let rawCodeH = DesignTokens.scaledDimension(24)
        let minRawBannerH = 16 + rawTitleH + 4 + rawDetailH + 8 + rawCodeH + 12 + btnH + 16
        let minRulesAreaH =
            isPreservingRawSpotlightPredicate
            ? max(DesignTokens.scaledDimension(140), minRawBannerH)
            : DesignTokens.scaledDimension(140)
        let minRequiredH = 16 + headerTitleH + headerGap + metaH + 12 + minRulesAreaH + areaBottom

        let newMinSize = NSSize(width: 560, height: minRequiredH)
        if win.contentMinSize != newMinSize {
            win.contentMinSize = newMinSize
        }
        if allowWindowGrow && contentView.bounds.height < minRequiredH - 0.5 {
            isAdjustingWindowSize = true
            win.setContentSize(NSSize(width: contentView.bounds.width, height: minRequiredH))
            isAdjustingWindowSize = false
        }

        let bounds = contentView.bounds
        let contentW = bounds.width - pad * 2
        var topY = bounds.height - 16

        headerTitleLabel.frame = NSRect(x: pad, y: topY - headerTitleH, width: contentW, height: headerTitleH)
        topY -= headerTitleH + headerGap

        metadataCard.frame = NSRect(x: pad, y: topY - metaH, width: contentW, height: metaH)
        topY -= metaH + 12

        var my = metaH - 10
        let actualFieldW = max(120, contentW - fieldX - 12)
        let controlOffsetY = floor((metaRowH - controlH) * 0.5)

        nameLabel.isHidden = !showNameRow
        nameField.isHidden = !showNameRow
        if showNameRow {
            nameLabel.frame = NSRect(x: 12, y: my - metaRowH, width: labelW, height: metaRowH)
            nameField.frame = NSRect(x: fieldX, y: my - metaRowH, width: actualFieldW, height: metaRowH)
            my -= metaRowH + metaGap
        }

        let scopePopUpW = min(actualFieldW, DesignTokens.scaledDimension(220))
        scopeLabel.frame = NSRect(x: 12, y: my - metaRowH, width: labelW, height: metaRowH)
        scopePopUp.frame = NSRect(x: fieldX, y: my - metaRowH + controlOffsetY, width: scopePopUpW, height: controlH)
        my -= metaRowH + metaGap

        if showPathRow {
            let chooseW = max(DesignTokens.scaledDimension(84), ceil(chooseFolderButton.intrinsicContentSize.width) + 16)
            scopePathLabel.frame = NSRect(x: 12, y: my - metaRowH, width: labelW, height: metaRowH)
            scopePathField.frame = NSRect(x: fieldX, y: my - metaRowH, width: max(120, actualFieldW - chooseW - 8), height: metaRowH)
            chooseFolderButton.frame = NSRect(x: fieldX + actualFieldW - chooseW, y: my - metaRowH + controlOffsetY, width: chooseW, height: controlH)
            my -= metaRowH + metaGap
        }

        let matchRowBottomY = my - matchRowH
        let checkY = matchRowBottomY + max(0, floor((matchRowH - checkSize) * 0.5))
        matchContentCheckBox.frame = NSRect(x: fieldX, y: checkY, width: checkSize, height: checkSize)
        let actualMatchLabelW = max(80, actualFieldW - checkSize - checkGap)
        let actualMatchLabelH = measuredWrappedTextHeight(
            matchContentLabel.stringValue,
            font: matchLabelFont,
            width: actualMatchLabelW,
            minimumHeight: checkSize
        )
        let matchLabelY = matchRowBottomY + max(0, floor((matchRowH - actualMatchLabelH) * 0.5))
        matchContentLabel.frame = NSRect(
            x: fieldX + checkSize + checkGap,
            y: matchLabelY,
            width: actualMatchLabelW,
            height: actualMatchLabelH
        )

        let saveW = max(DesignTokens.scaledDimension(92), ceil(saveButton.intrinsicContentSize.width) + 20)
        let cancelW = max(DesignTokens.scaledDimension(76), ceil(cancelButton.intrinsicContentSize.width) + 20)
        saveButton.frame = NSRect(x: bounds.width - pad - saveW, y: footerY, width: saveW, height: btnH)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - cancelW, y: footerY, width: cancelW, height: btnH)
        let summaryY = footerY + floor((btnH - summaryH) * 0.5)
        summaryLabel.frame = NSRect(x: pad, y: summaryY, width: max(80, cancelButton.frame.minX - pad - 12), height: summaryH)

        let availableH = max(minRulesAreaH, topY - areaBottom)

        if isPreservingRawSpotlightPredicate {
            rawPredicateBanner.isHidden = false
            rulesContainerCard.isHidden = true
            rawPredicateBanner.frame = NSRect(x: pad, y: areaBottom, width: contentW, height: availableH)
            let innerW = max(120, contentW - 28)
            let actualDetailH = measuredWrappedTextHeight(
                rawPredicateDetailLabel.stringValue,
                font: rawDetailFont,
                width: innerW,
                minimumHeight: DesignTokens.scaledDimension(20)
            )
            let titleY = availableH - 16 - rawTitleH
            let detailY = titleY - 4 - actualDetailH
            let codeY = detailY - 8 - rawCodeH
            rawPredicateTitleLabel.frame = NSRect(x: 14, y: titleY, width: innerW, height: rawTitleH)
            rawPredicateDetailLabel.frame = NSRect(x: 14, y: detailY, width: innerW, height: actualDetailH)
            rawPredicateCodeLabel.frame = NSRect(x: 14, y: codeY, width: innerW, height: rawCodeH)
            let replaceW = max(DesignTokens.scaledDimension(176), ceil(replaceRawPredicateButton.intrinsicContentSize.width) + 20)
            replaceRawPredicateButton.frame = NSRect(x: 14, y: 16, width: replaceW, height: btnH)
        } else {
            rawPredicateBanner.isHidden = true
            rulesContainerCard.isHidden = false
            rulesContainerCard.frame = NSRect(x: pad, y: areaBottom, width: contentW, height: availableH)
            rulesScrollView.frame = rulesContainerCard.bounds.insetBy(dx: 8, dy: 8)
            lastLaidOutScrollWidth = availableRuleTreeWidth
            layoutRuleTreeDocument()
        }
    }

    // MARK: - Accessibility & Contrast Helpers

    internal static func contrastAdjustedDangerColor(in theme: ResolvedTheme, over surface: NSColor) -> NSColor {
        let minimumRatio = theme.isIncreasedContrast ? 7.0 : 4.5
        let target =
            theme.isDark
            ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        return theme.danger.blendedToEnsureContrast(
            over: surface,
            minimumRatio: minimumRatio,
            target: target
        )
    }

    private func groupAccessibilityLabel(
        depth: Int,
        match: SearchCompoundOperator,
        indexInParent: Int,
        siblingCount: Int
    ) -> String {
        let matchPrefix = GotooL10n.text("smartFolder.sheet.matchPrefix", defaultValue: "Match")
        let matchSuffix = GotooL10n.text("smartFolder.sheet.matchSuffix", defaultValue: "of the following rules")
        let condition = "\(matchPrefix) \(match.localizedTitle) \(matchSuffix)"
        let level = depth + 1
        if depth == 0 {
            return "\(condition) (L\(level))"
        }
        return "\(condition) (L\(level), #\(indexInParent + 1)/\(max(1, siblingCount)))"
    }

    private func groupControlAccessibilityLabel(
        _ baseLabel: String,
        depth: Int,
        match: SearchCompoundOperator,
        indexInParent: Int,
        siblingCount: Int
    ) -> String {
        let level = depth + 1
        if depth == 0 {
            return "\(baseLabel) — \(match.localizedTitle) (L\(level))"
        }
        return "\(baseLabel) — \(match.localizedTitle) (L\(level), #\(indexInParent + 1)/\(max(1, siblingCount)))"
    }

    private func rowControlAccessibilityLabel(
        _ baseLabel: String,
        rowIndex: Int,
        siblingCount: Int,
        attribute: RuleAttribute
    ) -> String {
        "\(baseLabel) (#\(rowIndex + 1)/\(max(1, siblingCount)), \(attribute.localizedTitle))"
    }

    // MARK: - Recursive Rule Tree View Builder

    private var availableRuleTreeWidth: CGFloat {
        let clipW = rulesScrollView.contentView.bounds.width
        if clipW > 0 {
            return clipW
        }
        let scrollW = rulesScrollView.bounds.width
        if scrollW > 0 {
            return scrollW
        }
        return 648
    }

    private func singleLineMinimumRowWidth(
        attribute: RuleAttribute,
        dateOperator: DateOperator?,
        hasCatalogButton: Bool
    ) -> CGFloat {
        let attrW = DesignTokens.scaledDimension(108)
        let btnW = scaledActionButtonSize
        let rightControlsW = btnW * 3 + actionButtonGap * 2
        let gap: CGFloat = 6
        let valueW: CGFloat
        switch attribute {
        case .kind, .ext, .text:
            valueW = DesignTokens.scaledDimension(86) + gap + DesignTokens.scaledDimension(120)
        case .name:
            valueW = DesignTokens.scaledDimension(146) + gap + DesignTokens.scaledDimension(120)
        case .size:
            valueW = DesignTokens.scaledDimension(128) + gap + DesignTokens.scaledDimension(64) + gap + DesignTokens.scaledDimension(64)
        case .modifiedDate, .createdDate:
            let opW = DesignTokens.scaledDimension(124)
            switch dateOperator ?? .withinDays {
            case .withinDays, .notWithinDays:
                valueW = opW + gap + DesignTokens.scaledDimension(56) + gap + DesignTokens.scaledDimension(44)
            case .after, .notAfter, .before, .notBefore:
                valueW = opW + gap + DesignTokens.scaledDimension(120)
            case .between, .notBetween:
                valueW = opW + gap + DesignTokens.scaledDimension(108) * 2 + DesignTokens.scaledDimension(16)
            }
        case .tag:
            let catalogExtra = hasCatalogButton ? (btnW + actionButtonGap) : 0
            valueW = DesignTokens.scaledDimension(86) + gap + DesignTokens.scaledDimension(136) + catalogExtra
        }
        return attrW + gap + valueW + 8 + rightControlsW
    }

    private func preferredOperatorWidth(for attribute: RuleAttribute) -> CGFloat {
        switch attribute {
        case .kind, .ext, .tag, .text:
            return DesignTokens.scaledDimension(86)
        case .name:
            return DesignTokens.scaledDimension(146)
        case .size:
            return DesignTokens.scaledDimension(128)
        case .modifiedDate, .createdDate:
            return DesignTokens.scaledDimension(124)
        }
    }

    private func rebuildRuleTreeViews(restoringFocus explicitFocusTarget: FocusTarget? = nil) {
        let focusToRestore = explicitFocusTarget ?? captureCurrentRuleTreeFocusTarget()
        rowActionTargets.removeAll()
        renderedRootGroup = nil
        renderedRowsByID.removeAll()
        renderedGroupsByID.removeAll()
        for sub in rulesDocumentView.subviews {
            sub.removeFromSuperview()
        }
        guard !isPreservingRawSpotlightPredicate else {
            rebuildKeyViewLoop()
            return
        }
        currentValidationReport = rootGroupModel.toSearchRuleGroup().report
        let width = max(240, availableRuleTreeWidth)
        let rootViews = buildGroupView(
            rootGroupModel,
            depth: 0,
            width: width,
            parentID: nil,
            indexInParent: 0,
            siblingCount: 1
        )
        renderedRootGroup = rootViews
        rulesDocumentView.addSubview(rootViews.card)
        relayoutRuleTreeViews()
        rebuildKeyViewLoop()
        if let focusToRestore {
            restoreRuleTreeFocus(to: focusToRestore)
        }
    }

    private func layoutRuleTreeDocument() {
        let scrollW = max(240, availableRuleTreeWidth)
        let maxY = rulesDocumentView.subviews.map(\.frame.maxY).max() ?? 40
        rulesDocumentView.frame = NSRect(x: 0, y: 0, width: scrollW, height: max(rulesScrollView.bounds.height, maxY + 8))
    }

    private func relayoutRuleTreeViews() {
        guard let rootViews = renderedRootGroup else {
            layoutRuleTreeDocument()
            return
        }
        _ = layoutRenderedGroup(rootViews, originX: 0, startY: 4)
        layoutRuleTreeDocument()
        syncValidationAccessibility()
    }

    private func layoutGroupHeader(_ groupViews: RenderedGroupViews) {
        let y: CGFloat = 6
        let labelH = DesignTokens.scaledDimension(24)
        let popUpH = DesignTokens.scaledDimension(26)
        let matchW = DesignTokens.scaledDimension(42)
        let opW = DesignTokens.scaledDimension(82)
        let ofW = DesignTokens.scaledDimension(150)
        let btnH = scaledActionButtonSize
        let iconW = scaledActionButtonSize
        let cardW = groupViews.width

        let addRuleW = max(DesignTokens.scaledDimension(56), ceil(groupViews.addRuleButton.intrinsicContentSize.width))
        let addGroupW =
            groupViews.addGroupButton.map { max(DesignTokens.scaledDimension(62), ceil($0.intrinsicContentSize.width)) }
            ?? 0

        var rightClusterW = addRuleW
        if groupViews.addGroupButton != nil {
            rightClusterW += 6 + addGroupW
        }
        if groupViews.removeButton != nil {
            rightClusterW += 6 + iconW * 3 + actionButtonGap * 2
        }

        let leftEndX = 10 + matchW + 4 + opW + 6 + ofW
        let needsTwoLineHeader = leftEndX + 12 + rightClusterW + 10 > cardW

        let labelY = y + max(0, floor((popUpH - labelH) * 0.5))
        groupViews.matchLabel.frame = NSRect(x: 10, y: labelY, width: matchW, height: labelH)
        groupViews.opPopUp.frame = NSRect(x: 10 + matchW + 4, y: y, width: opW, height: popUpH)
        let ofX = groupViews.opPopUp.frame.maxX + 6
        let maxOfW = max(60, cardW - 10 - ofX)
        groupViews.ofLabel.frame = NSRect(x: ofX, y: labelY, width: min(ofW, maxOfW), height: labelH)

        let buttonsY: CGFloat
        if needsTwoLineHeader {
            buttonsY = y + max(popUpH, labelH) + 6
            groupViews.headerHeight = (buttonsY - y) + btnH + 4
        } else {
            buttonsY = y + max(0, floor((popUpH - btnH) * 0.5))
            groupViews.headerHeight = max(DesignTokens.scaledDimension(32), max(popUpH, btnH) + 6)
        }

        var rightX = cardW - 10
        if let removeBtn = groupViews.removeButton {
            removeBtn.frame = NSRect(x: rightX - iconW, y: buttonsY, width: iconW, height: btnH)
            rightX -= iconW + actionButtonGap
        }
        if let downBtn = groupViews.moveDownButton {
            downBtn.frame = NSRect(x: rightX - iconW, y: buttonsY, width: iconW, height: btnH)
            rightX -= iconW + actionButtonGap
        }
        if let upBtn = groupViews.moveUpButton {
            upBtn.frame = NSRect(x: rightX - iconW, y: buttonsY, width: iconW, height: btnH)
            rightX -= iconW + 6
        }
        if let addGroupBtn = groupViews.addGroupButton {
            addGroupBtn.frame = NSRect(x: rightX - addGroupW, y: buttonsY, width: addGroupW, height: btnH)
            rightX -= addGroupW + 6
        }
        groupViews.addRuleButton.frame = NSRect(x: rightX - addRuleW, y: buttonsY, width: addRuleW, height: btnH)
    }

    private func layoutRuleRowControls(_ rowViews: RenderedRowViews) {
        let width = rowViews.width
        let controlH = DesignTokens.scaledDimension(26)
        let iconBtnH = scaledActionButtonSize
        let rowControlsH = max(scaledRowControlsHeight, max(controlH, iconBtnH))
        let controlY = floor((rowControlsH - controlH) * 0.5)
        let iconBtnY = floor((rowControlsH - iconBtnH) * 0.5)
        let iconW = scaledActionButtonSize
        let gap: CGFloat = 6
        let rightControlsW = iconW * 3 + actionButtonGap * 2

        let singleLineMinW = singleLineMinimumRowWidth(
            attribute: rowViews.attribute,
            dateOperator: rowViews.dateOperator,
            hasCatalogButton: rowViews.hasCatalogButton
        )
        let isTwoLine = width < singleLineMinW
        rowViews.isTwoLineLayout = isTwoLine

        let baseAttrW = DesignTokens.scaledDimension(108)
        let baseOpW = preferredOperatorWidth(for: rowViews.attribute)
        let line1AvailableW = max(80, width - rightControlsW - 8)
        let effectiveAttrW: CGFloat
        let effectiveOpW: CGFloat
        if baseAttrW + gap + baseOpW > line1AvailableW {
            let ratio = max(0.2, (line1AvailableW - gap) / (baseAttrW + baseOpW))
            effectiveAttrW = max(40, floor(baseAttrW * ratio))
            effectiveOpW = max(40, line1AvailableW - gap - effectiveAttrW)
        } else {
            effectiveAttrW = baseAttrW
            effectiveOpW = baseOpW
        }

        rowViews.attrPopUp?.frame = NSRect(x: 0, y: controlY, width: effectiveAttrW, height: controlH)
        let opX = effectiveAttrW + gap
        rowViews.operatorPopUp?.frame = NSRect(x: opX, y: controlY, width: effectiveOpW, height: controlH)

        var rx = width
        if let removeBtn = rowViews.removeButton {
            removeBtn.frame = NSRect(x: rx - iconW, y: iconBtnY, width: iconW, height: iconBtnH)
            rx -= iconW + actionButtonGap
        }
        if let downBtn = rowViews.moveDownButton {
            downBtn.frame = NSRect(x: rx - iconW, y: iconBtnY, width: iconW, height: iconBtnH)
            rx -= iconW + actionButtonGap
        }
        if let upBtn = rowViews.moveUpButton {
            upBtn.frame = NSRect(x: rx - iconW, y: iconBtnY, width: iconW, height: iconBtnH)
        }

        let valueStartX: CGFloat
        let valueEndX: CGFloat
        let valueY: CGFloat
        let valueIconY: CGFloat
        if isTwoLine {
            let line2TopY = rowControlsH + rowLineGap
            valueStartX = 0
            valueEndX = width
            valueY = line2TopY + controlY
            valueIconY = line2TopY + iconBtnY
            rowViews.controlsHeight = rowControlsH * 2 + rowLineGap
        } else {
            valueStartX = opX + effectiveOpW + gap
            valueEndX = max(valueStartX + DesignTokens.scaledDimension(80), width - rightControlsW - 8)
            valueY = controlY
            valueIconY = iconBtnY
            rowViews.controlsHeight = rowControlsH
        }

        let remW = max(DesignTokens.scaledDimension(72), valueEndX - valueStartX)
        switch rowViews.attribute {
        case .kind, .ext, .name, .text:
            rowViews.primaryValueControl?.frame = NSRect(x: valueStartX, y: valueY, width: remW, height: controlH)

        case .size:
            let unitW = min(DesignTokens.scaledDimension(64), max(DesignTokens.scaledDimension(48), floor(remW * 0.35)))
            let amountW = max(DesignTokens.scaledDimension(48), remW - unitW - gap)
            rowViews.primaryValueControl?.frame = NSRect(x: valueStartX, y: valueY, width: amountW, height: controlH)
            rowViews.secondaryValueControl?.frame = NSRect(x: valueStartX + amountW + gap, y: valueY, width: unitW, height: controlH)

        case .modifiedDate, .createdDate:
            switch rowViews.dateOperator ?? .withinDays {
            case .withinDays, .notWithinDays:
                let daysUnitW = min(DesignTokens.scaledDimension(38), max(DesignTokens.scaledDimension(28), floor(remW * 0.3)))
                let daysW = max(DesignTokens.scaledDimension(48), remW - daysUnitW - gap)
                rowViews.primaryValueControl?.frame = NSRect(x: valueStartX, y: valueY, width: daysW, height: controlH)
                rowViews.secondaryLabels.first?.frame = NSRect(x: valueStartX + daysW + gap, y: valueY, width: daysUnitW, height: controlH)
            case .after, .notAfter, .before, .notBefore:
                rowViews.primaryValueControl?.frame = NSRect(x: valueStartX, y: valueY, width: remW, height: controlH)
            case .between, .notBetween:
                let dashW = DesignTokens.scaledDimension(16)
                let halfW = max(DesignTokens.scaledDimension(56), floor((remW - dashW) * 0.5))
                let endW = max(DesignTokens.scaledDimension(56), remW - halfW - dashW)
                rowViews.primaryValueControl?.frame = NSRect(x: valueStartX, y: valueY, width: halfW, height: controlH)
                rowViews.secondaryLabels.first?.frame = NSRect(x: valueStartX + halfW, y: valueY, width: dashW, height: controlH)
                rowViews.secondaryValueControl?.frame = NSRect(x: valueStartX + halfW + dashW, y: valueY, width: endW, height: controlH)
            }

        case .tag:
            if rowViews.hasCatalogButton, let catalogBtn = rowViews.returnToCatalogButton {
                let fieldW = max(DesignTokens.scaledDimension(60), remW - iconW - actionButtonGap)
                rowViews.primaryValueControl?.frame = NSRect(x: valueStartX, y: valueY, width: fieldW, height: controlH)
                catalogBtn.frame = NSRect(x: valueStartX + fieldW + actionButtonGap, y: valueIconY, width: iconW, height: iconBtnH)
            } else {
                rowViews.primaryValueControl?.frame = NSRect(x: valueStartX, y: valueY, width: remW, height: controlH)
            }
        }
    }

    private func resizeRenderedGroup(_ groupViews: RenderedGroupViews, model: RuleGroupModel, newWidth: CGFloat) {
        let newCardW = max(200, newWidth)
        if abs(newCardW - groupViews.width) > 0.01 {
            groupViews.width = newCardW
            layoutGroupHeader(groupViews)
        }

        let childTargetW = max(160, newCardW - 20)
        let subGroupsByID = Dictionary(
            uniqueKeysWithValues: model.nodes.compactMap { node -> (UUID, RuleGroupModel)? in
                guard case .group(let sub) = node else { return nil }
                return (sub.id, sub)
            }
        )

        for child in groupViews.children {
            switch child {
            case .row(let rowViews):
                if abs(childTargetW - rowViews.width) > 0.01 {
                    rowViews.width = childTargetW
                    layoutRuleRowControls(rowViews)
                }
            case .group(let subViews):
                if let subModel = subGroupsByID[subViews.groupID] {
                    resizeRenderedGroup(subViews, model: subModel, newWidth: childTargetW)
                }
            }
        }
    }

    @discardableResult
    private func layoutRenderedGroup(_ groupViews: RenderedGroupViews, originX: CGFloat, startY: CGFloat) -> CGFloat {
        let headerH = max(DesignTokens.scaledDimension(32), groupViews.headerHeight)
        let rowErrorH = scaledRowErrorHeight
        let iconW = DesignTokens.scaledDimension(14)
        var y: CGFloat = 6 + headerH + 4
        let groupError = currentValidationReport.groupErrors[groupViews.groupID]

        if let groupError {
            groupViews.emptyErrorIcon.isHidden = false
            groupViews.emptyErrorLabel.isHidden = false
            groupViews.emptyErrorLabel.stringValue = groupError.localizedMessage
            groupViews.emptyErrorIcon.frame = NSRect(x: 10, y: y, width: iconW, height: rowErrorH)
            groupViews.emptyErrorLabel.frame = NSRect(
                x: 14 + iconW,
                y: y,
                width: max(120, groupViews.width - (24 + iconW)),
                height: rowErrorH
            )
            y += rowErrorH + 4
        } else {
            groupViews.emptyErrorIcon.isHidden = true
            groupViews.emptyErrorLabel.isHidden = true
            groupViews.emptyErrorLabel.stringValue = ""
        }

        for child in groupViews.children {
            switch child {
            case .row(let rowViews):
                let rowControlsH = max(scaledRowControlsHeight, rowViews.controlsHeight)
                let rowError = currentValidationReport.rowErrors[rowViews.rowID]
                let rowHeight: CGFloat
                if let rowError {
                    rowViews.errorIcon.isHidden = false
                    rowViews.errorLabel.isHidden = false
                    rowViews.errorLabel.stringValue = rowError.localizedMessage
                    rowViews.errorIcon.frame = NSRect(x: 0, y: rowControlsH, width: iconW, height: rowErrorH)
                    rowViews.errorLabel.frame = NSRect(
                        x: iconW + 4,
                        y: rowControlsH,
                        width: max(120, rowViews.width - (iconW + 4)),
                        height: rowErrorH
                    )
                    rowHeight = rowControlsH + rowErrorH
                } else {
                    rowViews.errorIcon.isHidden = true
                    rowViews.errorLabel.isHidden = true
                    rowViews.errorLabel.stringValue = ""
                    rowHeight = rowControlsH
                }
                rowViews.container.frame = NSRect(x: 10, y: y, width: rowViews.width, height: rowHeight)
                y += rowHeight + 4
            case .group(let subViews):
                let childHeight = layoutRenderedGroup(subViews, originX: 10, startY: y)
                y += childHeight + 6
            }
        }

        let totalH = max(headerH + 16, y + 6)
        groupViews.card.frame = NSRect(x: originX, y: startY, width: groupViews.width, height: totalH)
        return totalH
    }

    private func buildGroupView(
        _ group: RuleGroupModel,
        depth: Int,
        width: CGFloat,
        parentID: UUID?,
        indexInParent: Int,
        siblingCount: Int
    ) -> RenderedGroupViews {
        let theme = AppState.shared.resolvedTheme
        let strokeW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let cardW = max(200, width)
        let cardBg = depth % 2 == 0 ? theme.surfaceBackground : theme.surfaceRaised
        let dangerColor = Self.contrastAdjustedDangerColor(in: theme, over: cardBg)

        let card = BackgroundView(frame: .zero)
        card.cornerRadius = 7
        card.backgroundColor = cardBg
        card.borderColor = theme.hairline
        card.borderWidth = strokeW
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilityLabel(
            groupAccessibilityLabel(
                depth: depth,
                match: group.match,
                indexInParent: indexInParent,
                siblingCount: siblingCount
            )
        )

        let pillVisualH = DesignTokens.scaledDimension(22)

        let matchLabel = NSTextField.gotooOpticallyCenteredLabel()
        matchLabel.font = DesignTokens.fontSmall(11.5)
        matchLabel.textColor = theme.inkSecondary
        matchLabel.stringValue = GotooL10n.text("smartFolder.sheet.matchPrefix", defaultValue: "Match")
        card.addSubview(matchLabel)

        let opPopUp = GotooPopUpButton(frame: .zero)
        let ops = SearchCompoundOperator.allCases
        opPopUp.setCases(ops, selected: group.match) { $0.localizedTitle }
        opPopUp.setAccessibilityLabel(
            groupControlAccessibilityLabel(
                GotooL10n.text("smartFolder.sheet.a11y.groupOperator", defaultValue: "Rule group match condition"),
                depth: depth,
                match: group.match,
                indexInParent: indexInParent,
                siblingCount: siblingCount
            )
        )
        opPopUp.onSelect = { [weak self] idx, _ in
            guard let self, ops.indices.contains(idx) else { return }
            self.setGroupOperator(ops[idx], forGroupID: group.id)
        }
        card.addSubview(opPopUp)

        let ofLabel = NSTextField.gotooOpticallyCenteredLabel()
        ofLabel.font = DesignTokens.fontSmall(11.5)
        ofLabel.textColor = theme.inkSecondary
        ofLabel.stringValue = GotooL10n.text("smartFolder.sheet.matchSuffix", defaultValue: "of the following rules")
        card.addSubview(ofLabel)

        var headerButtons: [GotooPillButton] = []
        var removeBtnRef: GotooPillButton?
        var downBtnRef: GotooPillButton?
        var upBtnRef: GotooPillButton?
        var addGroupBtnRef: GotooPillButton?
        if parentID != nil {
            let removeTooltip = GotooL10n.text("smartFolder.sheet.removeGroup", defaultValue: "Remove group")
            let removeBtn = makeIconButton(
                symbol: "minus",
                tooltip: removeTooltip
            ) { [weak self] in
                self?.removeNode(id: group.id)
            }
            removeBtn.setAccessibilityLabel(
                groupControlAccessibilityLabel(
                    removeTooltip,
                    depth: depth,
                    match: group.match,
                    indexInParent: indexInParent,
                    siblingCount: siblingCount
                )
            )
            card.addSubview(removeBtn)
            headerButtons.append(removeBtn)
            removeBtnRef = removeBtn

            let downTooltip = GotooL10n.text("smartFolder.sheet.moveDown", defaultValue: "Move down")
            let downBtn = makeIconButton(
                symbol: "chevron.down",
                tooltip: downTooltip
            ) { [weak self] in
                self?.moveNode(id: group.id, delta: 1)
            }
            downBtn.isEnabled = indexInParent < siblingCount - 1
            downBtn.setAccessibilityLabel(
                groupControlAccessibilityLabel(
                    downTooltip,
                    depth: depth,
                    match: group.match,
                    indexInParent: indexInParent,
                    siblingCount: siblingCount
                )
            )
            card.addSubview(downBtn)
            headerButtons.append(downBtn)
            downBtnRef = downBtn

            let upTooltip = GotooL10n.text("smartFolder.sheet.moveUp", defaultValue: "Move up")
            let upBtn = makeIconButton(
                symbol: "chevron.up",
                tooltip: upTooltip
            ) { [weak self] in
                self?.moveNode(id: group.id, delta: -1)
            }
            upBtn.isEnabled = indexInParent > 0
            upBtn.setAccessibilityLabel(
                groupControlAccessibilityLabel(
                    upTooltip,
                    depth: depth,
                    match: group.match,
                    indexInParent: indexInParent,
                    siblingCount: siblingCount
                )
            )
            card.addSubview(upBtn)
            headerButtons.append(upBtn)
            upBtnRef = upBtn
        }

        if depth + 1 < maxNestingDepth {
            let addGroupTitle = GotooL10n.text("smartFolder.sheet.addGroup", defaultValue: "+ Group")
            let addGroupTooltip = GotooL10n.text("smartFolder.sheet.addGroupTooltip", defaultValue: "Add nested All/Any/None rule group")
            let addGroupBtn = GotooPillButton(
                title: addGroupTitle,
                style: .ghost,
                tooltip: addGroupTooltip
            )
            addGroupBtn.font = DesignTokens.fontSmall(11)
            addGroupBtn.visualHeight = pillVisualH
            addGroupBtn.horizontalPadding = 8
            addGroupBtn.setAccessibilityLabel(
                groupControlAccessibilityLabel(
                    addGroupTooltip,
                    depth: depth,
                    match: group.match,
                    indexInParent: indexInParent,
                    siblingCount: siblingCount
                )
            )
            bindClick(addGroupBtn) { [weak self] in
                self?.addSubgroup(toGroupID: group.id, match: .any)
            }
            card.addSubview(addGroupBtn)
            headerButtons.append(addGroupBtn)
            addGroupBtnRef = addGroupBtn
        }

        let addRuleTitle = GotooL10n.text("smartFolder.sheet.addRule", defaultValue: "+ Rule")
        let addRuleTooltip = GotooL10n.text("smartFolder.sheet.addRuleTooltip", defaultValue: "Add criteria rule row")
        let addRuleBtn = GotooPillButton(
            title: addRuleTitle,
            style: .ghost,
            tooltip: addRuleTooltip
        )
        addRuleBtn.font = DesignTokens.fontSmall(11)
        addRuleBtn.visualHeight = pillVisualH
        addRuleBtn.horizontalPadding = 8
        addRuleBtn.setAccessibilityLabel(
            groupControlAccessibilityLabel(
                addRuleTooltip,
                depth: depth,
                match: group.match,
                indexInParent: indexInParent,
                siblingCount: siblingCount
            )
        )
        bindClick(addRuleBtn) { [weak self] in
            self?.addRule(toGroupID: group.id)
        }
        card.addSubview(addRuleBtn)
        headerButtons.append(addRuleBtn)

        let emptyErrorIcon = GotooCenteredSymbolView(
            symbol: "exclamationmark.circle.fill",
            pointSize: 10.5 * DesignTokens.activeTextScale,
            weight: .medium,
            tintColor: dangerColor
        )
        emptyErrorIcon.isHidden = true
        card.addSubview(emptyErrorIcon)

        let emptyErrorLabel = NSTextField.gotooOpticallyCenteredLabel()
        emptyErrorLabel.font = DesignTokens.fontSmall(10.5)
        emptyErrorLabel.textColor = dangerColor
        emptyErrorLabel.lineBreakMode = .byTruncatingTail
        emptyErrorLabel.isHidden = true
        card.addSubview(emptyErrorLabel)

        let groupViews = RenderedGroupViews(
            groupID: group.id,
            depth: depth,
            width: cardW,
            card: card,
            matchLabel: matchLabel,
            ofLabel: ofLabel,
            opPopUp: opPopUp,
            headerButtons: headerButtons,
            addRuleButton: addRuleBtn,
            addGroupButton: addGroupBtnRef,
            moveUpButton: upBtnRef,
            moveDownButton: downBtnRef,
            removeButton: removeBtnRef,
            emptyErrorIcon: emptyErrorIcon,
            emptyErrorLabel: emptyErrorLabel
        )
        layoutGroupHeader(groupViews)
        renderedGroupsByID[group.id] = groupViews

        let totalNodes = group.nodes.count
        for (idx, node) in group.nodes.enumerated() {
            switch node {
            case .rule(let row):
                let rowViews = buildRuleRowView(
                    row,
                    width: max(160, cardW - 20),
                    cardBackground: cardBg,
                    indexInParent: idx,
                    siblingCount: totalNodes,
                    canRemove: !(depth == 0 && totalNodes <= 1)
                )
                card.addSubview(rowViews.container)
                groupViews.children.append(.row(rowViews))
                renderedRowsByID[row.id] = rowViews
            case .group(let sub):
                let subViews = buildGroupView(
                    sub,
                    depth: depth + 1,
                    width: max(160, cardW - 20),
                    parentID: group.id,
                    indexInParent: idx,
                    siblingCount: totalNodes
                )
                card.addSubview(subViews.card)
                groupViews.children.append(.group(subViews))
            }
        }

        return groupViews
    }

    private func buildRuleRowView(
        _ row: RuleRowModel,
        width: CGFloat,
        cardBackground: NSColor,
        indexInParent: Int,
        siblingCount: Int,
        canRemove: Bool
    ) -> RenderedRowViews {
        let theme = AppState.shared.resolvedTheme
        let dangerColor = Self.contrastAdjustedDangerColor(in: theme, over: cardBackground)
        let rowControlsH = scaledRowControlsHeight
        let resolvedDateOp: DateOperator? =
            (row.attribute == .modifiedDate || row.attribute == .createdDate)
            ? row.effectiveDateOperator
            : nil
        let catalog = row.attribute == .tag ? tagCatalogNames : []
        let useCustomTagField =
            row.attribute == .tag
            && (row.isCustomTag || catalog.isEmpty || (!row.tagValue.isEmpty && !catalog.contains(row.tagValue)))
        let hasCatalogButton = useCustomTagField && !catalog.isEmpty

        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: rowControlsH))
        let errorIcon = GotooCenteredSymbolView(
            symbol: "exclamationmark.circle.fill",
            pointSize: 10.5 * DesignTokens.activeTextScale,
            weight: .medium,
            tintColor: dangerColor
        )
        errorIcon.isHidden = true
        container.addSubview(errorIcon)

        let errorLabel = NSTextField.gotooOpticallyCenteredLabel()
        errorLabel.font = DesignTokens.fontSmall(10.5)
        errorLabel.textColor = dangerColor
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.isHidden = true
        container.addSubview(errorLabel)

        let rowViews = RenderedRowViews(
            rowID: row.id,
            attribute: row.attribute,
            dateOperator: resolvedDateOp,
            hasCatalogButton: hasCatalogButton,
            container: container,
            width: width,
            errorIcon: errorIcon,
            errorLabel: errorLabel
        )

        let attrs = RuleAttribute.allCases
        let disabledAttrIndices: Set<Int> =
            isRemoteBackend
            ? Set(attrs.enumerated().compactMap { $0.element == .tag ? $0.offset : nil })
            : []
        let attrPopUp = GotooPopUpButton(frame: .zero)
        attrPopUp.setItems(
            attrs.map(\.localizedTitle),
            selectedIndex: attrs.firstIndex(of: row.attribute) ?? 0,
            disabledIndices: disabledAttrIndices
        )
        attrPopUp.setAccessibilityLabel(
            rowControlAccessibilityLabel(
                GotooL10n.text("smartFolder.sheet.a11y.ruleAttribute", defaultValue: "Rule attribute"),
                rowIndex: indexInParent,
                siblingCount: siblingCount,
                attribute: row.attribute
            )
        )
        attrPopUp.onSelect = { [weak self] idx, _ in
            guard let self, attrs.indices.contains(idx) else { return }
            let chosen = attrs[idx]
            if self.isRemoteBackend && chosen == .tag { return }
            self.updateRuleRow(id: row.id) {
                if $0.attribute != chosen {
                    $0.attribute = chosen
                    if chosen == .tag {
                        $0.isCustomTag = false
                    }
                }
            }
        }
        container.addSubview(attrPopUp)
        rowViews.popUps.append(attrPopUp)
        rowViews.attrPopUp = attrPopUp

        let operatorA11yLabel = rowControlAccessibilityLabel(
            GotooL10n.text("smartFolder.sheet.a11y.ruleOperator", defaultValue: "Rule operator"),
            rowIndex: indexInParent,
            siblingCount: siblingCount,
            attribute: row.attribute
        )

        switch row.attribute {
        case .kind:
            let negPopUp = addIsNotPopUp(
                to: container,
                negated: row.negated,
                rowID: row.id,
                accessibilityLabel: operatorA11yLabel
            )
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            let kindPopUp = GotooPopUpButton(frame: .zero)
            let kinds = SearchQuery.KindFilter.allCases
            kindPopUp.setCases(kinds, selected: row.kindValue) { $0.displayName }
            kindPopUp.setAccessibilityLabel(
                rowControlAccessibilityLabel(
                    GotooL10n.text("smartFolder.sheet.a11y.kindValue", defaultValue: "File kind"),
                    rowIndex: indexInParent,
                    siblingCount: siblingCount,
                    attribute: row.attribute
                )
            )
            kindPopUp.onSelect = { [weak self] idx, _ in
                guard let self, kinds.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.kindValue = kinds[idx] }
            }
            container.addSubview(kindPopUp)
            rowViews.popUps.append(kindPopUp)
            rowViews.primaryValueControl = kindPopUp

        case .ext:
            let negPopUp = addIsNotPopUp(
                to: container,
                negated: row.negated,
                rowID: row.id,
                accessibilityLabel: operatorA11yLabel
            )
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            let field = GotooCapsuleTextField(frame: .zero)
            field.stringValue = row.textValue
            field.placeholderString = "pdf"
            field.setAccessibilityLabel(
                rowControlAccessibilityLabel(
                    GotooL10n.text("smartFolder.sheet.a11y.extensionValue", defaultValue: "File extension"),
                    rowIndex: indexInParent,
                    siblingCount: siblingCount,
                    attribute: row.attribute
                )
            )
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)
            rowViews.textFields.append(field)
            rowViews.primaryValueControl = field

        case .name:
            let nameOps = NameOperator.allCases
            let opPopUp = GotooPopUpButton(frame: .zero)
            opPopUp.setCases(nameOps, selected: row.effectiveNameOperator) { $0.localizedTitle }
            opPopUp.setAccessibilityLabel(operatorA11yLabel)
            opPopUp.onSelect = { [weak self] idx, _ in
                guard let self, nameOps.indices.contains(idx) else { return }
                let chosen = nameOps[idx]
                self.updateRuleRow(id: row.id) {
                    $0.nameOperator = chosen
                    $0.negated = chosen.isNegated
                }
            }
            container.addSubview(opPopUp)
            rowViews.popUps.append(opPopUp)
            rowViews.operatorPopUp = opPopUp
            let field = GotooCapsuleTextField(frame: .zero)
            field.stringValue = row.textValue
            field.placeholderString = GotooL10n.text("smartFolder.sheet.nameValuePlaceholder", defaultValue: "Filename text")
            field.setAccessibilityLabel(
                rowControlAccessibilityLabel(
                    GotooL10n.text("smartFolder.sheet.a11y.nameValue", defaultValue: "Filename text"),
                    rowIndex: indexInParent,
                    siblingCount: siblingCount,
                    attribute: row.attribute
                )
            )
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)
            rowViews.textFields.append(field)
            rowViews.primaryValueControl = field

        case .size:
            let sizeOps = SizeOperator.allCases
            let opPopUp = GotooPopUpButton(frame: .zero)
            opPopUp.setCases(sizeOps, selected: row.effectiveSizeOperator) { $0.localizedTitle }
            opPopUp.setAccessibilityLabel(operatorA11yLabel)
            opPopUp.onSelect = { [weak self] idx, _ in
                guard let self, sizeOps.indices.contains(idx) else { return }
                let chosen = sizeOps[idx]
                self.updateRuleRow(id: row.id) {
                    $0.sizeOp = chosen.sizeOp
                    $0.negated = chosen.isNegated
                }
            }
            container.addSubview(opPopUp)
            rowViews.popUps.append(opPopUp)
            rowViews.operatorPopUp = opPopUp
            let amountField = GotooCapsuleTextField(frame: .zero)
            amountField.stringValue = row.sizeAmountText
            amountField.placeholderString = "10"
            amountField.setAccessibilityLabel(
                rowControlAccessibilityLabel(
                    GotooL10n.text("smartFolder.sheet.a11y.sizeAmount", defaultValue: "File size amount"),
                    rowIndex: indexInParent,
                    siblingCount: siblingCount,
                    attribute: row.attribute
                )
            )
            amountField.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.sizeAmountText = text }
            }
            container.addSubview(amountField)
            rowViews.textFields.append(amountField)
            rowViews.primaryValueControl = amountField
            let unitPopUp = GotooPopUpButton(frame: .zero)
            let units = SizeUnit.allCases
            unitPopUp.setCases(units, selected: row.sizeUnit) { $0.rawValue }
            unitPopUp.setAccessibilityLabel(
                rowControlAccessibilityLabel(
                    GotooL10n.text("smartFolder.sheet.a11y.sizeUnit", defaultValue: "File size unit"),
                    rowIndex: indexInParent,
                    siblingCount: siblingCount,
                    attribute: row.attribute
                )
            )
            unitPopUp.onSelect = { [weak self] idx, _ in
                guard let self, units.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.sizeUnit = units[idx] }
            }
            container.addSubview(unitPopUp)
            rowViews.popUps.append(unitPopUp)
            rowViews.secondaryValueControl = unitPopUp

        case .modifiedDate, .createdDate:
            let dateOps = DateOperator.allCases
            let effectiveDateOp = resolvedDateOp ?? .withinDays
            let opPopUp = GotooPopUpButton(frame: .zero)
            opPopUp.setCases(dateOps, selected: effectiveDateOp) { $0.localizedTitle }
            opPopUp.setAccessibilityLabel(operatorA11yLabel)
            opPopUp.onSelect = { [weak self] idx, _ in
                guard let self, dateOps.indices.contains(idx) else { return }
                let chosen = dateOps[idx]
                self.updateRuleRow(id: row.id) {
                    $0.dateOperator = chosen
                    $0.negated = chosen.isNegated
                }
            }
            container.addSubview(opPopUp)
            rowViews.popUps.append(opPopUp)
            rowViews.operatorPopUp = opPopUp
            switch effectiveDateOp {
            case .withinDays, .notWithinDays:
                let daysField = GotooCapsuleTextField(frame: .zero)
                daysField.stringValue = row.dateDaysText
                daysField.placeholderString = "7"
                daysField.setAccessibilityLabel(
                    rowControlAccessibilityLabel(
                        GotooL10n.text("smartFolder.sheet.a11y.daysValue", defaultValue: "Number of days"),
                        rowIndex: indexInParent,
                        siblingCount: siblingCount,
                        attribute: row.attribute
                    )
                )
                daysField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateDaysText = text }
                }
                container.addSubview(daysField)
                rowViews.textFields.append(daysField)
                rowViews.primaryValueControl = daysField
                let unitLabel = NSTextField.gotooOpticallyCenteredLabel()
                unitLabel.font = DesignTokens.fontSmall(11.5)
                unitLabel.textColor = theme.inkSecondary
                unitLabel.stringValue = GotooL10n.text("smartFolder.sheet.daysUnit", defaultValue: "days")
                container.addSubview(unitLabel)
                rowViews.secondaryLabels.append(unitLabel)
            case .after, .notAfter, .before, .notBefore:
                let dateField = GotooCapsuleTextField(frame: .zero)
                dateField.stringValue = row.dateStartText
                dateField.placeholderString = "YYYY-MM-DD"
                dateField.setAccessibilityLabel(
                    rowControlAccessibilityLabel(
                        GotooL10n.text("smartFolder.sheet.a11y.dateValue", defaultValue: "Date (YYYY-MM-DD)"),
                        rowIndex: indexInParent,
                        siblingCount: siblingCount,
                        attribute: row.attribute
                    )
                )
                dateField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateStartText = text }
                }
                container.addSubview(dateField)
                rowViews.textFields.append(dateField)
                rowViews.primaryValueControl = dateField
            case .between, .notBetween:
                let startField = GotooCapsuleTextField(frame: .zero)
                startField.stringValue = row.dateStartText
                startField.placeholderString = "YYYY-MM-DD"
                startField.setAccessibilityLabel(
                    rowControlAccessibilityLabel(
                        GotooL10n.text("smartFolder.sheet.a11y.startDateValue", defaultValue: "Start date (YYYY-MM-DD)"),
                        rowIndex: indexInParent,
                        siblingCount: siblingCount,
                        attribute: row.attribute
                    )
                )
                startField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateStartText = text }
                }
                container.addSubview(startField)
                rowViews.textFields.append(startField)
                rowViews.primaryValueControl = startField
                let dashLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .center)
                dashLabel.font = DesignTokens.fontSmall(11.5)
                dashLabel.textColor = theme.inkSecondary
                dashLabel.stringValue = "–"
                container.addSubview(dashLabel)
                rowViews.secondaryLabels.append(dashLabel)
                let endField = GotooCapsuleTextField(frame: .zero)
                endField.stringValue = row.dateEndText
                endField.placeholderString = "YYYY-MM-DD"
                endField.setAccessibilityLabel(
                    rowControlAccessibilityLabel(
                        GotooL10n.text("smartFolder.sheet.a11y.endDateValue", defaultValue: "End date (YYYY-MM-DD)"),
                        rowIndex: indexInParent,
                        siblingCount: siblingCount,
                        attribute: row.attribute
                    )
                )
                endField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateEndText = text }
                }
                container.addSubview(endField)
                rowViews.textFields.append(endField)
                rowViews.secondaryValueControl = endField
            }

        case .tag:
            let negPopUp = addIsNotPopUp(
                to: container,
                negated: row.negated,
                rowID: row.id,
                accessibilityLabel: operatorA11yLabel
            )
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            if !useCustomTagField {
                let tagPopUp = GotooPopUpButton(frame: .zero)
                let customOption = GotooL10n.text("smartFolder.sheet.customTagOption", defaultValue: "Custom…")
                let items = catalog + [customOption]
                let selectedIdx = catalog.firstIndex(of: row.tagValue) ?? 0
                tagPopUp.setItems(items, selectedIndex: selectedIdx)
                tagPopUp.setAccessibilityLabel(
                    rowControlAccessibilityLabel(
                        GotooL10n.text("smartFolder.sheet.a11y.tagValue", defaultValue: "Tag"),
                        rowIndex: indexInParent,
                        siblingCount: siblingCount,
                        attribute: row.attribute
                    )
                )
                if row.tagValue.isEmpty, let first = catalog.first {
                    _ = updateRow(id: row.id, in: &rootGroupModel) { $0.tagValue = first }
                }
                tagPopUp.onSelect = { [weak self] idx, _ in
                    guard let self else { return }
                    if idx < catalog.count {
                        self.updateRuleRow(id: row.id) {
                            $0.isCustomTag = false
                            $0.tagValue = catalog[idx]
                        }
                    } else {
                        self.updateRuleRow(id: row.id) {
                            $0.isCustomTag = true
                            $0.tagValue = ""
                        }
                    }
                }
                container.addSubview(tagPopUp)
                rowViews.popUps.append(tagPopUp)
                rowViews.tagPopUp = tagPopUp
                rowViews.primaryValueControl = tagPopUp
            } else {
                let tagField = GotooCapsuleTextField(frame: .zero)
                tagField.stringValue = row.tagValue
                tagField.placeholderString = GotooL10n.text("smartFolder.sheet.tagPlaceholder", defaultValue: "Tag name")
                tagField.setAccessibilityLabel(
                    rowControlAccessibilityLabel(
                        GotooL10n.text("smartFolder.sheet.a11y.customTagValue", defaultValue: "Custom tag name"),
                        rowIndex: indexInParent,
                        siblingCount: siblingCount,
                        attribute: row.attribute
                    )
                )
                tagField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) {
                        $0.isCustomTag = true
                        $0.tagValue = text
                    }
                }
                container.addSubview(tagField)
                rowViews.textFields.append(tagField)
                rowViews.tagField = tagField
                rowViews.primaryValueControl = tagField

                if hasCatalogButton {
                    let catalogTooltip = GotooL10n.text(
                        "smartFolder.sheet.chooseCatalogTagTooltip",
                        defaultValue: "Choose from tag catalog"
                    )
                    let catalogBtn = makeIconButton(
                        symbol: "list.bullet",
                        tooltip: catalogTooltip
                    ) { [weak self] in
                        guard let self else { return }
                        let currentCatalog = self.tagCatalogNames
                        self.updateRuleRow(id: row.id) {
                            $0.isCustomTag = false
                            if !currentCatalog.contains($0.tagValue) {
                                $0.tagValue = currentCatalog.first ?? ""
                            }
                        }
                    }
                    catalogBtn.setAccessibilityLabel(
                        rowControlAccessibilityLabel(
                            catalogTooltip,
                            rowIndex: indexInParent,
                            siblingCount: siblingCount,
                            attribute: row.attribute
                        )
                    )
                    container.addSubview(catalogBtn)
                    rowViews.iconButtons.append(catalogBtn)
                    rowViews.returnToCatalogButton = catalogBtn
                    rowViews.secondaryValueControl = catalogBtn
                }
            }

        case .text:
            let negPopUp = addIsNotPopUp(
                to: container,
                negated: row.negated,
                rowID: row.id,
                accessibilityLabel: operatorA11yLabel,
                positiveTitle: GotooL10n.text("smartFolder.nameOp.contains", defaultValue: "contains"),
                negativeTitle: GotooL10n.text("smartFolder.nameOp.doesNotContain", defaultValue: "does not contain")
            )
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            let field = GotooCapsuleTextField(frame: .zero)
            field.stringValue = row.textValue
            field.placeholderString = GotooL10n.text("smartFolder.sheet.keywordPlaceholder", defaultValue: "Keyword")
            field.setAccessibilityLabel(
                rowControlAccessibilityLabel(
                    GotooL10n.text("smartFolder.sheet.a11y.keywordValue", defaultValue: "Keyword"),
                    rowIndex: indexInParent,
                    siblingCount: siblingCount,
                    attribute: row.attribute
                )
            )
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)
            rowViews.textFields.append(field)
            rowViews.primaryValueControl = field
        }

        let removeTooltip = GotooL10n.text("smartFolder.sheet.removeRule", defaultValue: "Remove rule")
        let removeBtn = makeIconButton(
            symbol: "minus",
            tooltip: removeTooltip
        ) { [weak self] in
            self?.removeNode(id: row.id)
        }
        removeBtn.isEnabled = canRemove
        removeBtn.setAccessibilityLabel(
            rowControlAccessibilityLabel(
                removeTooltip,
                rowIndex: indexInParent,
                siblingCount: siblingCount,
                attribute: row.attribute
            )
        )
        container.addSubview(removeBtn)
        rowViews.iconButtons.append(removeBtn)
        rowViews.removeButton = removeBtn

        let downTooltip = GotooL10n.text("smartFolder.sheet.moveDown", defaultValue: "Move down")
        let downBtn = makeIconButton(
            symbol: "chevron.down",
            tooltip: downTooltip
        ) { [weak self] in
            self?.moveNode(id: row.id, delta: 1)
        }
        downBtn.isEnabled = indexInParent < siblingCount - 1
        downBtn.setAccessibilityLabel(
            rowControlAccessibilityLabel(
                downTooltip,
                rowIndex: indexInParent,
                siblingCount: siblingCount,
                attribute: row.attribute
            )
        )
        container.addSubview(downBtn)
        rowViews.iconButtons.append(downBtn)
        rowViews.moveDownButton = downBtn

        let upTooltip = GotooL10n.text("smartFolder.sheet.moveUp", defaultValue: "Move up")
        let upBtn = makeIconButton(
            symbol: "chevron.up",
            tooltip: upTooltip
        ) { [weak self] in
            self?.moveNode(id: row.id, delta: -1)
        }
        upBtn.isEnabled = indexInParent > 0
        upBtn.setAccessibilityLabel(
            rowControlAccessibilityLabel(
                upTooltip,
                rowIndex: indexInParent,
                siblingCount: siblingCount,
                attribute: row.attribute
            )
        )
        container.addSubview(upBtn)
        rowViews.iconButtons.append(upBtn)
        rowViews.moveUpButton = upBtn

        layoutRuleRowControls(rowViews)
        return rowViews
    }

    private func addIsNotPopUp(
        to container: NSView,
        negated: Bool,
        rowID: UUID,
        accessibilityLabel: String,
        positiveTitle: String = GotooL10n.text("smartFolder.op.is", defaultValue: "is"),
        negativeTitle: String = GotooL10n.text("smartFolder.op.isNot", defaultValue: "is not")
    ) -> GotooPopUpButton {
        let popUp = GotooPopUpButton(frame: .zero)
        popUp.setItems([positiveTitle, negativeTitle], selectedIndex: negated ? 1 : 0)
        popUp.setAccessibilityLabel(accessibilityLabel)
        popUp.onSelect = { [weak self] idx, _ in
            self?.updateRuleRow(id: rowID) { $0.negated = (idx == 1) }
        }
        container.addSubview(popUp)
        return popUp
    }

    private func updateRowTextWithoutRebuild(id: UUID, _ mutate: (inout RuleRowModel) -> Void) {
        _ = updateRow(id: id, in: &rootGroupModel, mutate: mutate)
        updateSummaryAndButtons()
    }

    private func bindClick(_ button: GotooPillButton, _ handler: @escaping () -> Void) {
        let actionTarget = ActionTarget(handler)
        rowActionTargets.append(actionTarget)
        button.target = actionTarget
        button.action = #selector(ActionTarget.invoke)
    }

    private func makeIconButton(symbol: String, tooltip: String, onClick: @escaping () -> Void) -> GotooPillButton {
        let btn = GotooPillButton(title: "", symbol: symbol, style: .ghost, compactIconOnly: true, tooltip: tooltip)
        btn.symbolPointSize = 10 * DesignTokens.activeTextScale
        btn.cornerRadius = 6
        btn.visualHeight = scaledActionButtonSize
        bindClick(btn, onClick)
        return btn
    }

    private func syncValidationAccessibility() {
        if mode == .editSmartFolder && !hasValidFolderName {
            nameField.setAccessibilityHelp(
                GotooL10n.text("smartFolder.sheet.summaryMissingName", defaultValue: "Enter a Smart Folder name to save")
            )
        } else {
            nameField.setAccessibilityHelp(nil)
        }

        for (groupID, groupViews) in renderedGroupsByID {
            let groupError = currentValidationReport.groupErrors[groupID]?.localizedMessage
            groupViews.opPopUp.setAccessibilityHelp(groupError)
        }

        for (rowID, rowViews) in renderedRowsByID {
            let rowError = currentValidationReport.rowErrors[rowID]?.localizedMessage
            for field in rowViews.textFields {
                field.setAccessibilityHelp(rowError)
            }
        }
    }

    private var hasSummaryValidationError: Bool {
        if !hasValidFolderName {
            return true
        }
        if !isPreservingRawSpotlightPredicate {
            return !currentValidationReport.isValid
        }
        return false
    }

    private func updateSummaryAndButtons(announceErrors: Bool = true) {
        let theme = AppState.shared.resolvedTheme
        let summaryDangerColor = Self.contrastAdjustedDangerColor(in: theme, over: theme.windowBackground)
        let previousSaveEnabled = saveButton.isEnabled

        if isPreservingRawSpotlightPredicate {
            currentValidationReport = RuleValidationReport()
            if !hasValidFolderName {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryMissingName",
                    defaultValue: "Enter a Smart Folder name to save"
                )
                summaryLabel.textColor = summaryDangerColor
            } else {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryPreserved",
                    defaultValue: "Preserving imported Spotlight predicate"
                )
                summaryLabel.textColor = theme.inkSecondary
            }
            saveButton.isEnabled = hasValidFolderName
            syncValidationAccessibility()
            if saveButton.isEnabled != previousSaveEnabled {
                rebuildKeyViewLoop()
            }
            announceValidationStateIfNeeded(announceErrors: announceErrors)
            return
        }

        let compilation = rootGroupModel.toSearchRuleGroup()
        currentValidationReport = compilation.report
        relayoutRuleTreeViews()

        switch compilation {
        case .invalid(let report):
            let count = report.errorCount
            if count == 1 {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryOneError",
                    defaultValue: "Fix 1 invalid rule before saving"
                )
            } else {
                summaryLabel.stringValue = String(
                    format: GotooL10n.text(
                        "smartFolder.sheet.summaryMultipleErrors",
                        defaultValue: "Fix %lld invalid rules before saving"
                    ),
                    Int64(count)
                )
            }
            summaryLabel.textColor = summaryDangerColor
            saveButton.isEnabled = false
        case .valid(let group):
            if group.isEmpty {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryEmpty",
                    defaultValue: "Add at least one valid rule to save"
                )
                summaryLabel.textColor = summaryDangerColor
                saveButton.isEnabled = false
            } else if !hasValidFolderName {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryMissingName",
                    defaultValue: "Enter a Smart Folder name to save"
                )
                summaryLabel.textColor = summaryDangerColor
                saveButton.isEnabled = false
            } else {
                summaryLabel.stringValue = SearchQuery(ruleGroup: group).serializedQueryString()
                summaryLabel.textColor = theme.inkSecondary
                saveButton.isEnabled = true
            }
        }

        if saveButton.isEnabled != previousSaveEnabled {
            rebuildKeyViewLoop()
        }
        announceValidationStateIfNeeded(announceErrors: announceErrors)
    }

    private func announceValidationStateIfNeeded(announceErrors: Bool) {
        if hasSummaryValidationError {
            let message = summaryLabel.stringValue
            if announceErrors && message != lastAnnouncedValidationError {
                lastAnnouncedValidationError = message
                announcementService.announce(
                    message,
                    priority: .high,
                    channel: .smartFolderBuilder,
                    element: window ?? summaryLabel
                )
            }
        } else {
            lastAnnouncedValidationError = nil
        }
    }

    private func firstInvalidControl(in groupViews: RenderedGroupViews) -> NSView? {
        if currentValidationReport.groupErrors[groupViews.groupID] != nil {
            return groupViews.addRuleButton
        }
        for child in groupViews.children {
            switch child {
            case .row(let rowViews):
                if currentValidationReport.rowErrors[rowViews.rowID] != nil {
                    if let firstField = rowViews.textFields.first {
                        return firstField
                    }
                    return rowViews.primaryValueControl ?? rowViews.attrPopUp
                }
            case .group(let subViews):
                if let nested = firstInvalidControl(in: subViews) {
                    return nested
                }
            }
        }
        return nil
    }

    private func focusFirstInvalidControl() {
        guard let win = window else { return }
        if !isPreservingRawSpotlightPredicate, let rootViews = renderedRootGroup, let invalidControl = firstInvalidControl(in: rootViews) {
            let rectInDoc = rulesDocumentView.convert(invalidControl.bounds, from: invalidControl)
            rulesDocumentView.scrollToVisible(rectInDoc.insetBy(dx: -8, dy: -8))
            _ = win.makeFirstResponder(focusableResponder(for: invalidControl))
            return
        }
        if !hasValidFolderName && mode == .editSmartFolder && !nameField.isHidden {
            _ = win.makeFirstResponder(nameField.textField)
        }
    }

    // MARK: - Actions

    @objc private func handleChooseFolder() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = GotooL10n.text("smartFolder.sheet.chooseFolderPrompt", defaultValue: "Select")
            if let existing = self.scopePath, !existing.isEmpty {
                panel.directoryURL = URL(fileURLWithPath: (existing as NSString).expandingTildeInPath)
            }
            if let urls = await WindowSheetCoordinator.presentOpenPanel(panel, in: self.window), let first = urls.first {
                self.scopePath = first.path
                self.scopePathField.stringValue = first.path
            }
        }
    }

    @objc private func handleMatchContentLabelClick() {
        guard matchContentCheckBox.isEnabled else { return }
        let updated = !matchContentCheckBox.isChecked
        matchContentCheckBox.isChecked = updated
        matchContent = updated
    }

    @objc private func handleReplaceRawPredicateClicked() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.requestReplaceRawSpotlightPredicate()
        }
    }

    @objc public func saveAction() {
        guard !didFinish else { return }
        updateSummaryAndButtons(announceErrors: false)
        let hasInvalidRules: Bool
        if isPreservingRawSpotlightPredicate {
            hasInvalidRules = false
        } else if case .valid(let group) = rootGroupModel.toSearchRuleGroup(), !group.isEmpty {
            hasInvalidRules = false
        } else {
            hasInvalidRules = true
        }
        if !hasValidFolderName || hasInvalidRules {
            let message = summaryLabel.stringValue
            lastAnnouncedValidationError = message
            announcementService.announce(
                message,
                priority: .high,
                channel: .smartFolderBuilder,
                element: window ?? summaryLabel
            )
            focusFirstInvalidControl()
            return
        }
        let draft = buildDraft()
        didFinish = true
        decision = .save(draft)
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .OK)
        }
    }

    @objc public func cancelAction() {
        guard !didFinish else { return }
        didFinish = true
        decision = .cancel
        if let win = window {
            WindowSheetCoordinator.endSheet(win, returnCode: .cancel)
        }
    }

    public override func cancelOperation(_ sender: Any?) {
        cancelAction()
    }

    // MARK: - NSWindowDelegate & TextScaleResponsive

    public func windowDidResize(_ notification: Notification) {
        guard !isAdjustingWindowSize else { return }
        let previousScrollW = lastLaidOutScrollWidth
        layoutSheet(allowWindowGrow: false)
        if !isPreservingRawSpotlightPredicate {
            let scrollW = availableRuleTreeWidth
            if abs(scrollW - previousScrollW) > 1 {
                if let rootViews = renderedRootGroup {
                    resizeRenderedGroup(rootViews, model: rootGroupModel, newWidth: max(240, scrollW))
                    relayoutRuleTreeViews()
                } else {
                    rebuildRuleTreeViews()
                }
            }
        }
    }

    public func applyTextScale() {
        headerTitleLabel.font = DesignTokens.fontTitle(15)
        nameLabel.font = DesignTokens.fontMedium(12)
        scopeLabel.font = DesignTokens.fontMedium(12)
        scopePathLabel.font = DesignTokens.fontMedium(12)
        matchContentLabel.font = DesignTokens.fontSmall(12)
        chooseFolderButton.font = DesignTokens.fontSmall(11.5)
        rawPredicateTitleLabel.font = DesignTokens.fontMedium(12)
        rawPredicateDetailLabel.font = DesignTokens.fontSmall(11)
        rawPredicateCodeLabel.font = DesignTokens.fontMonospace(11)
        replaceRawPredicateButton.font = DesignTokens.fontSmall(11.5)
        summaryLabel.font = DesignTokens.fontSmall(11)
        cancelButton.font = DesignTokens.fontMedium(12)
        saveButton.font = DesignTokens.fontMedium(12)

        nameField.applyTextScale()
        scopePopUp.applyTextScale()
        scopePathField.applyTextScale()
        matchContentCheckBox.applyTextScale()

        layoutSheet()
        rebuildRuleTreeViews()
        rebuildKeyViewLoop()
    }

    // MARK: - GotooThemeable

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let strokeW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let summaryDangerColor = Self.contrastAdjustedDangerColor(in: theme, over: theme.windowBackground)
        window?.appearance = theme.appearance
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        headerTitleLabel.textColor = theme.inkPrimary
        nameLabel.textColor = theme.inkSecondary
        scopeLabel.textColor = theme.inkSecondary
        scopePathLabel.textColor = theme.inkSecondary
        matchContentLabel.textColor = matchContentCheckBox.isEnabled ? theme.inkPrimary : theme.inkTertiary
        summaryLabel.textColor = hasSummaryValidationError ? summaryDangerColor : theme.inkSecondary

        metadataCard.backgroundColor = theme.surfaceBackground
        metadataCard.borderColor = theme.hairline
        metadataCard.borderWidth = strokeW

        rawPredicateBanner.backgroundColor = theme.surfaceBackground
        rawPredicateBanner.borderColor = theme.hairline
        rawPredicateBanner.borderWidth = strokeW
        rawPredicateTitleLabel.textColor = theme.inkPrimary
        rawPredicateDetailLabel.textColor = theme.inkSecondary
        rawPredicateCodeLabel.textColor = theme.inkPrimary

        rulesContainerCard.backgroundColor = theme.canvasBackground
        rulesContainerCard.borderColor = theme.hairline
        rulesContainerCard.borderWidth = strokeW

        nameField.applyTheme()
        scopePopUp.applyTheme()
        scopePathField.applyTheme()
        chooseFolderButton.applyTheme()
        matchContentCheckBox.applyTheme()
        replaceRawPredicateButton.applyTheme()
        cancelButton.applyTheme()
        saveButton.applyTheme()

        if let rootViews = renderedRootGroup {
            applyTheme(to: rootViews, theme: theme, strokeWidth: strokeW)
        }
    }

    private func applyTheme(to groupViews: RenderedGroupViews, theme: ResolvedTheme, strokeWidth: CGFloat) {
        let cardBg = groupViews.depth % 2 == 0 ? theme.surfaceBackground : theme.surfaceRaised
        let dangerColor = Self.contrastAdjustedDangerColor(in: theme, over: cardBg)
        groupViews.card.backgroundColor = cardBg
        groupViews.card.borderColor = theme.hairline
        groupViews.card.borderWidth = strokeWidth

        for label in groupViews.headerLabels {
            label.textColor = theme.inkSecondary
        }
        groupViews.opPopUp.applyTheme()
        for button in groupViews.headerButtons {
            button.applyTheme()
        }
        groupViews.emptyErrorIcon.tintColor = dangerColor
        groupViews.emptyErrorLabel.textColor = dangerColor

        for child in groupViews.children {
            switch child {
            case .row(let rowViews):
                for popUp in rowViews.popUps {
                    popUp.applyTheme()
                }
                for field in rowViews.textFields {
                    field.applyTheme()
                }
                for label in rowViews.secondaryLabels {
                    label.textColor = theme.inkSecondary
                }
                for button in rowViews.iconButtons {
                    button.applyTheme()
                }
                rowViews.errorIcon.tintColor = dangerColor
                rowViews.errorLabel.textColor = dangerColor
            case .group(let subViews):
                applyTheme(to: subViews, theme: theme, strokeWidth: strokeWidth)
            }
        }
    }

    // MARK: - Testing Helpers

    internal var saveButtonForTesting: GotooPillButton { saveButton }
    internal var cancelButtonForTesting: GotooPillButton { cancelButton }
    internal var summaryLabelForTesting: NSTextField { summaryLabel }
    internal var rulesDocumentViewForTesting: NSView { rulesDocumentView }
    internal var rulesScrollViewForTesting: NSScrollView { rulesScrollView }
    internal var metadataCardForTesting: BackgroundView { metadataCard }
    internal var nameFieldForTesting: GotooCapsuleTextField { nameField }
    internal var scopePopUpForTesting: GotooPopUpButton { scopePopUp }
    internal var scopePathFieldForTesting: GotooCapsuleTextField { scopePathField }
    internal var chooseFolderButtonForTesting: GotooPillButton { chooseFolderButton }
    internal var matchContentCheckBoxForTesting: GotooCheckBox { matchContentCheckBox }
    internal var matchContentLabelForTesting: NSTextField { matchContentLabel }
    internal var rawPredicateDetailLabelForTesting: NSTextField { rawPredicateDetailLabel }
    internal var replaceRawPredicateButtonForTesting: GotooPillButton { replaceRawPredicateButton }

    internal func renderedGroupErrorLabelForTesting(groupID: UUID) -> NSTextField? {
        renderedGroupsByID[groupID]?.emptyErrorLabel
    }

    internal func renderedGroupErrorIconForTesting(groupID: UUID) -> GotooCenteredSymbolView? {
        renderedGroupsByID[groupID]?.emptyErrorIcon
    }

    internal func renderedRowErrorLabelForTesting(rowID: UUID) -> NSTextField? {
        renderedRowsByID[rowID]?.errorLabel
    }

    internal func renderedRowErrorIconForTesting(rowID: UUID) -> GotooCenteredSymbolView? {
        renderedRowsByID[rowID]?.errorIcon
    }

    internal func renderedRowContainerForTesting(rowID: UUID) -> NSView? {
        renderedRowsByID[rowID]?.container
    }

    internal func renderedRowIsTwoLineForTesting(rowID: UUID) -> Bool {
        renderedRowsByID[rowID]?.isTwoLineLayout ?? false
    }

    internal func renderedRowMoveButtonsForTesting(rowID: UUID) -> (up: GotooPillButton, down: GotooPillButton, remove: GotooPillButton)? {
        guard let rowViews = renderedRowsByID[rowID],
            let up = rowViews.moveUpButton,
            let down = rowViews.moveDownButton,
            let remove = rowViews.removeButton
        else {
            return nil
        }
        return (up, down, remove)
    }

    internal func renderedGroupMoveButtonsForTesting(groupID: UUID) -> (up: GotooPillButton, down: GotooPillButton, remove: GotooPillButton)? {
        guard let groupViews = renderedGroupsByID[groupID],
            let up = groupViews.moveUpButton,
            let down = groupViews.moveDownButton,
            let remove = groupViews.removeButton
        else {
            return nil
        }
        return (up, down, remove)
    }

    internal func selectScopeForTesting(_ scope: SearchScope) {
        let scopes = availableScopes
        guard let idx = scopes.firstIndex(of: scope) else { return }
        scopePopUp.selectItem(at: idx)
        scopePopUp.onSelect?(idx, scope.localizedTitle)
    }

    internal func renderedGroupOpPopUpForTesting(groupID: UUID) -> GotooPopUpButton? {
        renderedGroupsByID[groupID]?.opPopUp
    }

    internal func renderedGroupAddRuleButtonForTesting(groupID: UUID) -> GotooPillButton? {
        renderedGroupsByID[groupID]?.addRuleButton
    }

    internal func renderedRowAttrPopUpForTesting(rowID: UUID) -> GotooPopUpButton? {
        renderedRowsByID[rowID]?.attrPopUp
    }

    internal func renderedRowTextFieldsForTesting(rowID: UUID) -> [GotooCapsuleTextField] {
        renderedRowsByID[rowID]?.textFields ?? []
    }

    internal func renderedRowPopUpsForTesting(rowID: UUID) -> [GotooPopUpButton] {
        renderedRowsByID[rowID]?.popUps ?? []
    }

    internal func renderedRowErrorTextForTesting(rowID: UUID) -> String? {
        guard let rowViews = renderedRowsByID[rowID], !rowViews.errorLabel.isHidden else { return nil }
        return rowViews.errorLabel.stringValue
    }

    internal func renderedGroupErrorTextForTesting(groupID: UUID) -> String? {
        guard let groupViews = renderedGroupsByID[groupID], !groupViews.emptyErrorLabel.isHidden else { return nil }
        return groupViews.emptyErrorLabel.stringValue
    }

    internal func renderedGroupCardForTesting(groupID: UUID) -> BackgroundView? {
        renderedGroupsByID[groupID]?.card
    }

    internal func renderedOperatorTitleForTesting(rowID: UUID) -> String? {
        renderedRowsByID[rowID]?.operatorPopUp?.titleOfSelectedItem
    }

    internal func isShowingCustomTagFieldForTesting(rowID: UUID) -> Bool {
        renderedRowsByID[rowID]?.tagField != nil
    }

    internal func simulatedTagFieldEditForTesting(rowID: UUID, text: String) {
        guard let tagField = renderedRowsByID[rowID]?.tagField else { return }
        tagField.stringValue = text
        tagField.onTextChanged?(text)
    }

    internal func selectCustomTagOptionForTesting(rowID: UUID) {
        guard let tagPopUp = renderedRowsByID[rowID]?.tagPopUp else { return }
        let customIdx = tagCatalogNames.count
        tagPopUp.onSelect?(customIdx, GotooL10n.text("smartFolder.sheet.customTagOption", defaultValue: "Custom…"))
    }

    internal func triggerReturnToCatalogTagForTesting(rowID: UUID) {
        guard let button = renderedRowsByID[rowID]?.returnToCatalogButton,
            let action = button.action
        else {
            return
        }
        _ = button.target?.perform(action)
    }
}
