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
public final class SmartFolderPredicateSheetController: GotooAccessibleWindowController, GotooThemeable {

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

        public var group: SearchRuleGroup? {
            if case .valid(let group) = self { return group }
            return nil
        }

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

        public func toTerm() -> SearchQuery.Term? {
            try? validateTerm().get()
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
        in window: NSWindow?
    ) async -> SmartFolderPredicateSheetDecision {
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
            isRemoteBackend: isRemoteBackend
        )
        if let hook = presentationHandlerForTesting {
            return hook(.editSmartFolder, controller.buildDraft(), isRemoteBackend)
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
        in window: NSWindow?
    ) async -> SmartFolderPredicateSheetDecision {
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
            isRemoteBackend: isRemoteBackend
        )
        if let hook = presentationHandlerForTesting {
            return hook(.editSearchCriteria, controller.buildDraft(), isRemoteBackend)
        }
        guard let sheetWindow = controller.window else { return .cancel }
        _ = await WindowSheetCoordinator.presentCustomSheet(sheetWindow, in: window)
        return controller.decision
    }

    public let mode: Mode
    public let isRemoteBackend: Bool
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
    private final class RenderedRowViews {
        let rowID: UUID
        let container: NSView
        let width: CGFloat
        var popUps: [GotooPopUpButton] = []
        var textFields: [GotooCapsuleTextField] = []
        var secondaryLabels: [NSTextField] = []
        var iconButtons: [GotooPillButton] = []
        let errorIcon: GotooCenteredSymbolView
        let errorLabel: NSTextField
        var operatorPopUp: GotooPopUpButton?
        var tagPopUp: GotooPopUpButton?
        var tagField: GotooCapsuleTextField?
        var returnToCatalogButton: GotooPillButton?

        init(rowID: UUID, container: NSView, width: CGFloat, errorIcon: GotooCenteredSymbolView, errorLabel: NSTextField) {
            self.rowID = rowID
            self.container = container
            self.width = width
            self.errorIcon = errorIcon
            self.errorLabel = errorLabel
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
        let width: CGFloat
        let card: BackgroundView
        let headerLabels: [NSTextField]
        let opPopUp: GotooPopUpButton
        let headerButtons: [GotooPillButton]
        let emptyErrorIcon: GotooCenteredSymbolView
        let emptyErrorLabel: NSTextField
        var children: [RenderedChildNode] = []

        init(
            groupID: UUID,
            depth: Int,
            width: CGFloat,
            card: BackgroundView,
            headerLabels: [NSTextField],
            opPopUp: GotooPopUpButton,
            headerButtons: [GotooPillButton],
            emptyErrorIcon: GotooCenteredSymbolView,
            emptyErrorLabel: NSTextField
        ) {
            self.groupID = groupID
            self.depth = depth
            self.width = width
            self.card = card
            self.headerLabels = headerLabels
            self.opPopUp = opPopUp
            self.headerButtons = headerButtons
            self.emptyErrorIcon = emptyErrorIcon
            self.emptyErrorLabel = emptyErrorLabel
        }
    }

    private let maxNestingDepth = 4
    private let rowControlsHeight: CGFloat = 30
    private let rowErrorHeight: CGFloat = 18
    private var didFinish = false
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

    private let rawPredicateBanner = BackgroundView(frame: .zero)
    private let rawPredicateTitleLabel = NSTextField.gotooOpticallyCenteredLabel()
    private let rawPredicateDetailLabel = NSTextField.gotooOpticallyCenteredLabel()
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
        isRemoteBackend: Bool = false
    ) {
        self.mode = mode
        self.isRemoteBackend = isRemoteBackend
        self.folderName = name
        self.selectedScope = isRemoteBackend ? .remote : scope
        self.scopePath = scopePath
        self.matchContent = isRemoteBackend ? false : matchContent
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
            title: GotooL10n.text("smartFolder.sheet.matchContent", defaultValue: "Match file contents in addition to filename"),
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
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        win.title =
            mode == .editSmartFolder
            ? GotooL10n.text("smartFolder.sheet.editTitle", defaultValue: "Edit Smart Folder")
            : GotooL10n.text("smartFolder.sheet.criteriaTitle", defaultValue: "Edit Search Criteria")
        win.isReleasedWhenClosed = false
        super.init(window: win)

        buildUI()
        applyTheme()
        rebuildRuleTreeViews()
        layoutSheet()
        updateSummaryAndButtons()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        _ = removeNode(id: id, in: &rootGroupModel)
        if rootGroupModel.nodes.isEmpty {
            rootGroupModel.nodes.append(.rule(RuleRowModel()))
        }
        rebuildRuleTreeViews()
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
        rebuildRuleTreeViews()
        layoutSheet()
        updateSummaryAndButtons()
        return true
    }

    public func buildDraft() -> SmartFolderPredicateDraft {
        let resolvedName = effectiveFolderName
        let rawPath = scopePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPath: String? = (selectedScope == .currentFolder && !rawPath.isEmpty) ? rawPath : nil
        let effectiveMatchContent = isRemoteBackend ? false : matchContent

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
        nameField.onTextChanged = { [weak self] text in
            self?.folderName = text
            self?.updateSummaryAndButtons()
        }

        scopeLabel.font = DesignTokens.fontMedium(12)
        scopeLabel.stringValue = GotooL10n.text("smartFolder.sheet.scopeLabel", defaultValue: "Scope")
        let scopes = availableScopes
        scopePopUp.setCases(scopes, selected: selectedScope) { $0.localizedTitle }
        scopePopUp.isEnabled = !isRemoteBackend
        scopePopUp.onSelect = { [weak self] idx, _ in
            guard let self, scopes.indices.contains(idx) else { return }
            self.selectedScope = scopes[idx]
            self.updateScopePathEnabledState()
            self.layoutSheet()
        }

        scopePathLabel.font = DesignTokens.fontMedium(12)
        scopePathLabel.stringValue = GotooL10n.text("smartFolder.sheet.folderLabel", defaultValue: "Folder")
        scopePathField.stringValue = scopePath ?? ""
        scopePathField.placeholderString = GotooL10n.text("smartFolder.sheet.folderPlaceholder", defaultValue: "Current folder path")
        scopePathField.onTextChanged = { [weak self] text in
            self?.scopePath = text.isEmpty ? nil : text
        }
        chooseFolderButton.font = DesignTokens.fontSmall(11.5)
        chooseFolderButton.target = self
        chooseFolderButton.action = #selector(handleChooseFolder)

        matchContentCheckBox.isEnabled = !isRemoteBackend
        matchContentCheckBox.isChecked = matchContent
        matchContentCheckBox.onToggle = { [weak self] checked in
            self?.matchContent = checked
        }

        for subview: NSView in [nameLabel, nameField, scopeLabel, scopePopUp, scopePathLabel, scopePathField, chooseFolderButton, matchContentCheckBox] {
            metadataCard.addSubview(subview)
        }

        rawPredicateBanner.cornerRadius = 8
        rawPredicateTitleLabel.font = DesignTokens.fontMedium(12)
        rawPredicateTitleLabel.stringValue = GotooL10n.text(
            "smartFolder.sheet.rawBanner.title",
            defaultValue: "Preserved Finder Spotlight Predicate"
        )
        rawPredicateDetailLabel.font = DesignTokens.fontSmall(11)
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

    private func layoutSheet() {
        guard let contentView = window?.contentView else { return }
        let bounds = contentView.bounds
        let pad: CGFloat = 18
        let contentW = bounds.width - pad * 2
        var topY = bounds.height - 16

        headerTitleLabel.frame = NSRect(x: pad, y: topY - 22, width: contentW, height: 22)
        topY -= 32

        let showNameRow = (mode == .editSmartFolder)
        let showPathRow = (selectedScope == .currentFolder && !isRemoteBackend)
        let metaRowH: CGFloat = 28
        let metaGap: CGFloat = 8
        var metaRows = 2  // scope + matchContent
        if showNameRow { metaRows += 1 }
        if showPathRow { metaRows += 1 }
        let metaH = CGFloat(metaRows) * metaRowH + CGFloat(metaRows - 1) * metaGap + 20
        metadataCard.frame = NSRect(x: pad, y: topY - metaH, width: contentW, height: metaH)
        topY -= metaH + 12

        var my = metaH - 10
        let labelW: CGFloat = 68
        let fieldX: CGFloat = 12 + labelW + 8
        let fieldW = contentW - fieldX - 12

        nameLabel.isHidden = !showNameRow
        nameField.isHidden = !showNameRow
        if showNameRow {
            nameLabel.frame = NSRect(x: 12, y: my - metaRowH, width: labelW, height: metaRowH)
            nameField.frame = NSRect(x: fieldX, y: my - metaRowH, width: fieldW, height: metaRowH)
            my -= metaRowH + metaGap
        }

        scopeLabel.frame = NSRect(x: 12, y: my - metaRowH, width: labelW, height: metaRowH)
        scopePopUp.frame = NSRect(x: fieldX, y: my - metaRowH + 1, width: 220, height: 26)
        my -= metaRowH + metaGap

        if showPathRow {
            let chooseW: CGFloat = 84
            scopePathLabel.frame = NSRect(x: 12, y: my - metaRowH, width: labelW, height: metaRowH)
            scopePathField.frame = NSRect(x: fieldX, y: my - metaRowH, width: max(120, fieldW - chooseW - 8), height: metaRowH)
            chooseFolderButton.frame = NSRect(x: fieldX + fieldW - chooseW, y: my - metaRowH + 1, width: chooseW, height: 26)
            my -= metaRowH + metaGap
        }

        matchContentCheckBox.frame = NSRect(x: fieldX, y: my - metaRowH + 2, width: fieldW, height: 24)

        let footerY: CGFloat = 16
        let btnH: CGFloat = 28
        let saveW = max(92, ceil(saveButton.intrinsicContentSize.width) + 20)
        let cancelW = max(76, ceil(cancelButton.intrinsicContentSize.width) + 20)
        saveButton.frame = NSRect(x: bounds.width - pad - saveW, y: footerY, width: saveW, height: btnH)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - 8 - cancelW, y: footerY, width: cancelW, height: btnH)
        summaryLabel.frame = NSRect(x: pad, y: footerY + 2, width: max(80, cancelButton.frame.minX - pad - 12), height: 24)

        let areaBottom = footerY + btnH + 12
        let availableH = max(140, topY - areaBottom)

        if isPreservingRawSpotlightPredicate {
            rawPredicateBanner.isHidden = false
            rulesContainerCard.isHidden = true
            rawPredicateBanner.frame = NSRect(x: pad, y: areaBottom, width: contentW, height: availableH)
            let innerW = contentW - 28
            rawPredicateTitleLabel.frame = NSRect(x: 14, y: availableH - 36, width: innerW, height: 20)
            rawPredicateDetailLabel.frame = NSRect(x: 14, y: availableH - 60, width: innerW, height: 20)
            rawPredicateCodeLabel.frame = NSRect(x: 14, y: availableH - 92, width: innerW, height: 24)
            let replaceW = max(176, ceil(replaceRawPredicateButton.intrinsicContentSize.width) + 20)
            replaceRawPredicateButton.frame = NSRect(x: 14, y: 16, width: replaceW, height: 28)
        } else {
            rawPredicateBanner.isHidden = true
            rulesContainerCard.isHidden = false
            rulesContainerCard.frame = NSRect(x: pad, y: areaBottom, width: contentW, height: availableH)
            rulesScrollView.frame = rulesContainerCard.bounds.insetBy(dx: 8, dy: 8)
            layoutRuleTreeDocument()
        }
    }

    // MARK: - Recursive Rule Tree View Builder

    private func rebuildRuleTreeViews() {
        rowActionTargets.removeAll()
        renderedRootGroup = nil
        renderedRowsByID.removeAll()
        renderedGroupsByID.removeAll()
        for sub in rulesDocumentView.subviews {
            sub.removeFromSuperview()
        }
        guard !isPreservingRawSpotlightPredicate else { return }
        currentValidationReport = rootGroupModel.toSearchRuleGroup().report
        let width = max(560, rulesScrollView.bounds.width > 0 ? rulesScrollView.bounds.width : 648)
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
    }

    private func layoutRuleTreeDocument() {
        let width = max(560, rulesScrollView.bounds.width > 0 ? rulesScrollView.bounds.width : 648)
        let maxY = rulesDocumentView.subviews.map(\.frame.maxY).max() ?? 40
        rulesDocumentView.frame = NSRect(x: 0, y: 0, width: width, height: max(rulesScrollView.bounds.height, maxY + 8))
    }

    private func relayoutRuleTreeViews() {
        guard let rootViews = renderedRootGroup else {
            layoutRuleTreeDocument()
            return
        }
        _ = layoutRenderedGroup(rootViews, originX: 0, startY: 4)
        layoutRuleTreeDocument()
    }

    @discardableResult
    private func layoutRenderedGroup(_ groupViews: RenderedGroupViews, originX: CGFloat, startY: CGFloat) -> CGFloat {
        let headerH: CGFloat = 32
        var y: CGFloat = 6 + headerH + 4
        let groupError = currentValidationReport.groupErrors[groupViews.groupID]

        if let groupError {
            groupViews.emptyErrorIcon.isHidden = false
            groupViews.emptyErrorLabel.isHidden = false
            groupViews.emptyErrorLabel.stringValue = groupError.localizedMessage
            groupViews.emptyErrorIcon.frame = NSRect(x: 10, y: y, width: 14, height: rowErrorHeight)
            groupViews.emptyErrorLabel.frame = NSRect(x: 28, y: y, width: max(120, groupViews.width - 38), height: rowErrorHeight)
            y += rowErrorHeight + 4
        } else {
            groupViews.emptyErrorIcon.isHidden = true
            groupViews.emptyErrorLabel.isHidden = true
            groupViews.emptyErrorLabel.stringValue = ""
        }

        for child in groupViews.children {
            switch child {
            case .row(let rowViews):
                let rowError = currentValidationReport.rowErrors[rowViews.rowID]
                let rowHeight: CGFloat
                if let rowError {
                    rowViews.errorIcon.isHidden = false
                    rowViews.errorLabel.isHidden = false
                    rowViews.errorLabel.stringValue = rowError.localizedMessage
                    rowViews.errorIcon.frame = NSRect(x: 0, y: rowControlsHeight, width: 14, height: rowErrorHeight)
                    rowViews.errorLabel.frame = NSRect(
                        x: 18,
                        y: rowControlsHeight,
                        width: max(120, rowViews.width - 18),
                        height: rowErrorHeight
                    )
                    rowHeight = rowControlsHeight + rowErrorHeight
                } else {
                    rowViews.errorIcon.isHidden = true
                    rowViews.errorLabel.isHidden = true
                    rowViews.errorLabel.stringValue = ""
                    rowHeight = rowControlsHeight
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
        let cardW = max(360, width)

        let card = BackgroundView(frame: .zero)
        card.cornerRadius = 7
        card.backgroundColor = depth % 2 == 0 ? theme.surfaceBackground : theme.surfaceRaised
        card.borderColor = theme.hairline
        card.borderWidth = strokeW

        let y: CGFloat = 6

        let matchLabel = NSTextField.gotooOpticallyCenteredLabel()
        matchLabel.font = DesignTokens.fontSmall(11.5)
        matchLabel.textColor = theme.inkSecondary
        matchLabel.stringValue = GotooL10n.text("smartFolder.sheet.matchPrefix", defaultValue: "Match")
        matchLabel.frame = NSRect(x: 10, y: y, width: 42, height: 24)
        card.addSubview(matchLabel)

        let opPopUp = GotooPopUpButton(frame: NSRect(x: 54, y: y - 1, width: 82, height: 26))
        let ops = SearchCompoundOperator.allCases
        opPopUp.setCases(ops, selected: group.match) { $0.localizedTitle }
        opPopUp.onSelect = { [weak self] idx, _ in
            guard let self, ops.indices.contains(idx) else { return }
            self.setGroupOperator(ops[idx], forGroupID: group.id)
        }
        card.addSubview(opPopUp)

        let ofLabel = NSTextField.gotooOpticallyCenteredLabel()
        ofLabel.font = DesignTokens.fontSmall(11.5)
        ofLabel.textColor = theme.inkSecondary
        ofLabel.stringValue = GotooL10n.text("smartFolder.sheet.matchSuffix", defaultValue: "of the following rules")
        ofLabel.frame = NSRect(x: 142, y: y, width: 150, height: 24)
        card.addSubview(ofLabel)

        var headerButtons: [GotooPillButton] = []
        var rightX = cardW - 10
        if parentID != nil {
            let removeBtn = makeIconButton(
                symbol: "minus",
                tooltip: GotooL10n.text("smartFolder.sheet.removeGroup", defaultValue: "Remove group")
            ) { [weak self] in
                self?.removeNode(id: group.id)
            }
            removeBtn.frame = NSRect(x: rightX - 24, y: y, width: 24, height: 24)
            card.addSubview(removeBtn)
            headerButtons.append(removeBtn)
            rightX -= 28

            let downBtn = makeIconButton(
                symbol: "chevron.down",
                tooltip: GotooL10n.text("smartFolder.sheet.moveDown", defaultValue: "Move down")
            ) { [weak self] in
                self?.moveNode(id: group.id, delta: 1)
            }
            downBtn.isEnabled = indexInParent < siblingCount - 1
            downBtn.frame = NSRect(x: rightX - 22, y: y, width: 22, height: 24)
            card.addSubview(downBtn)
            headerButtons.append(downBtn)
            rightX -= 24

            let upBtn = makeIconButton(
                symbol: "chevron.up",
                tooltip: GotooL10n.text("smartFolder.sheet.moveUp", defaultValue: "Move up")
            ) { [weak self] in
                self?.moveNode(id: group.id, delta: -1)
            }
            upBtn.isEnabled = indexInParent > 0
            upBtn.frame = NSRect(x: rightX - 22, y: y, width: 22, height: 24)
            card.addSubview(upBtn)
            headerButtons.append(upBtn)
            rightX -= 28
        }

        if depth + 1 < maxNestingDepth {
            let addGroupBtn = GotooPillButton(
                title: GotooL10n.text("smartFolder.sheet.addGroup", defaultValue: "+ Group"),
                style: .ghost,
                tooltip: GotooL10n.text("smartFolder.sheet.addGroupTooltip", defaultValue: "Add nested All/Any/None rule group")
            )
            addGroupBtn.font = DesignTokens.fontSmall(11)
            addGroupBtn.visualHeight = 22
            addGroupBtn.horizontalPadding = 8
            bindClick(addGroupBtn) { [weak self] in
                self?.addSubgroup(toGroupID: group.id, match: .any)
            }
            let gw = max(62, ceil(addGroupBtn.intrinsicContentSize.width))
            addGroupBtn.frame = NSRect(x: rightX - gw, y: y, width: gw, height: 24)
            card.addSubview(addGroupBtn)
            headerButtons.append(addGroupBtn)
            rightX -= gw + 6
        }

        let addRuleBtn = GotooPillButton(
            title: GotooL10n.text("smartFolder.sheet.addRule", defaultValue: "+ Rule"),
            style: .ghost,
            tooltip: GotooL10n.text("smartFolder.sheet.addRuleTooltip", defaultValue: "Add criteria rule row")
        )
        addRuleBtn.font = DesignTokens.fontSmall(11)
        addRuleBtn.visualHeight = 22
        addRuleBtn.horizontalPadding = 8
        bindClick(addRuleBtn) { [weak self] in
            self?.addRule(toGroupID: group.id)
        }
        let rw = max(56, ceil(addRuleBtn.intrinsicContentSize.width))
        addRuleBtn.frame = NSRect(x: rightX - rw, y: y, width: rw, height: 24)
        card.addSubview(addRuleBtn)
        headerButtons.append(addRuleBtn)

        let emptyErrorIcon = GotooCenteredSymbolView(
            symbol: "exclamationmark.circle.fill",
            pointSize: 10.5,
            weight: .medium,
            tintColor: theme.danger
        )
        emptyErrorIcon.isHidden = true
        card.addSubview(emptyErrorIcon)

        let emptyErrorLabel = NSTextField.gotooOpticallyCenteredLabel()
        emptyErrorLabel.font = DesignTokens.fontSmall(10.5)
        emptyErrorLabel.textColor = theme.danger
        emptyErrorLabel.lineBreakMode = .byTruncatingTail
        emptyErrorLabel.isHidden = true
        card.addSubview(emptyErrorLabel)

        let groupViews = RenderedGroupViews(
            groupID: group.id,
            depth: depth,
            width: cardW,
            card: card,
            headerLabels: [matchLabel, ofLabel],
            opPopUp: opPopUp,
            headerButtons: headerButtons,
            emptyErrorIcon: emptyErrorIcon,
            emptyErrorLabel: emptyErrorLabel
        )
        renderedGroupsByID[group.id] = groupViews

        let totalNodes = group.nodes.count
        for (idx, node) in group.nodes.enumerated() {
            switch node {
            case .rule(let row):
                let rowViews = buildRuleRowView(
                    row,
                    width: cardW - 20,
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
                    width: cardW - 20,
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
        indexInParent: Int,
        siblingCount: Int,
        canRemove: Bool
    ) -> RenderedRowViews {
        let theme = AppState.shared.resolvedTheme
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: rowControlsHeight))
        let errorIcon = GotooCenteredSymbolView(
            symbol: "exclamationmark.circle.fill",
            pointSize: 10.5,
            weight: .medium,
            tintColor: theme.danger
        )
        errorIcon.isHidden = true
        container.addSubview(errorIcon)

        let errorLabel = NSTextField.gotooOpticallyCenteredLabel()
        errorLabel.font = DesignTokens.fontSmall(10.5)
        errorLabel.textColor = theme.danger
        errorLabel.lineBreakMode = .byTruncatingTail
        errorLabel.isHidden = true
        container.addSubview(errorLabel)

        let rowViews = RenderedRowViews(
            rowID: row.id,
            container: container,
            width: width,
            errorIcon: errorIcon,
            errorLabel: errorLabel
        )

        var x: CGFloat = 0

        let attrs = RuleAttribute.allCases
        let disabledAttrIndices: Set<Int> =
            isRemoteBackend
            ? Set(attrs.enumerated().compactMap { $0.element == .tag ? $0.offset : nil })
            : []
        let attrPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 108, height: 26))
        attrPopUp.setItems(
            attrs.map(\.localizedTitle),
            selectedIndex: attrs.firstIndex(of: row.attribute) ?? 0,
            disabledIndices: disabledAttrIndices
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
        x += 114

        let rightControlsW: CGFloat = 78
        let valueAreaMaxX = max(x + 120, width - rightControlsW)

        switch row.attribute {
        case .kind:
            let (nextX, negPopUp) = addIsNotPopUp(to: container, x: x, negated: row.negated, rowID: row.id)
            x = nextX
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            let kindPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: max(80, valueAreaMaxX - x), height: 26))
            let kinds = SearchQuery.KindFilter.allCases
            kindPopUp.setCases(kinds, selected: row.kindValue) { $0.displayName }
            kindPopUp.onSelect = { [weak self] idx, _ in
                guard let self, kinds.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.kindValue = kinds[idx] }
            }
            container.addSubview(kindPopUp)
            rowViews.popUps.append(kindPopUp)

        case .ext:
            let (nextX, negPopUp) = addIsNotPopUp(to: container, x: x, negated: row.negated, rowID: row.id)
            x = nextX
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            let field = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(80, valueAreaMaxX - x), height: 26))
            field.stringValue = row.textValue
            field.placeholderString = "pdf"
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)
            rowViews.textFields.append(field)

        case .name:
            let nameOps = NameOperator.allCases
            let opPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 146, height: 26))
            opPopUp.setCases(nameOps, selected: row.effectiveNameOperator) { $0.localizedTitle }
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
            x += 152
            let field = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(80, valueAreaMaxX - x), height: 26))
            field.stringValue = row.textValue
            field.placeholderString = GotooL10n.text("smartFolder.sheet.nameValuePlaceholder", defaultValue: "Filename text")
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)
            rowViews.textFields.append(field)

        case .size:
            let sizeOps = SizeOperator.allCases
            let opPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 128, height: 26))
            opPopUp.setCases(sizeOps, selected: row.effectiveSizeOperator) { $0.localizedTitle }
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
            x += 134
            let unitW: CGFloat = 64
            let amountW = max(56, valueAreaMaxX - x - unitW - 6)
            let amountField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: amountW, height: 26))
            amountField.stringValue = row.sizeAmountText
            amountField.placeholderString = "10"
            amountField.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.sizeAmountText = text }
            }
            container.addSubview(amountField)
            rowViews.textFields.append(amountField)
            x += amountW + 6
            let unitPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: unitW, height: 26))
            let units = SizeUnit.allCases
            unitPopUp.setCases(units, selected: row.sizeUnit) { $0.rawValue }
            unitPopUp.onSelect = { [weak self] idx, _ in
                guard let self, units.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.sizeUnit = units[idx] }
            }
            container.addSubview(unitPopUp)
            rowViews.popUps.append(unitPopUp)

        case .modifiedDate, .createdDate:
            let dateOps = DateOperator.allCases
            let resolvedDateOp = row.effectiveDateOperator
            let opPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 124, height: 26))
            opPopUp.setCases(dateOps, selected: resolvedDateOp) { $0.localizedTitle }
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
            x += 130
            let remW = max(90, valueAreaMaxX - x)
            switch resolvedDateOp {
            case .withinDays, .notWithinDays:
                let daysField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(50, remW - 44), height: 26))
                daysField.stringValue = row.dateDaysText
                daysField.placeholderString = "7"
                daysField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateDaysText = text }
                }
                container.addSubview(daysField)
                rowViews.textFields.append(daysField)
                let unitLabel = NSTextField.gotooOpticallyCenteredLabel()
                unitLabel.font = DesignTokens.fontSmall(11.5)
                unitLabel.textColor = theme.inkSecondary
                unitLabel.stringValue = GotooL10n.text("smartFolder.sheet.daysUnit", defaultValue: "days")
                unitLabel.frame = NSRect(x: daysField.frame.maxX + 6, y: 2, width: 38, height: 26)
                container.addSubview(unitLabel)
                rowViews.secondaryLabels.append(unitLabel)
            case .after, .notAfter, .before, .notBefore:
                let dateField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: remW, height: 26))
                dateField.stringValue = row.dateStartText
                dateField.placeholderString = "YYYY-MM-DD"
                dateField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateStartText = text }
                }
                container.addSubview(dateField)
                rowViews.textFields.append(dateField)
            case .between, .notBetween:
                let dashW: CGFloat = 16
                let halfW = max(56, (remW - dashW) / 2)
                let startField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: halfW, height: 26))
                startField.stringValue = row.dateStartText
                startField.placeholderString = "YYYY-MM-DD"
                startField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateStartText = text }
                }
                container.addSubview(startField)
                rowViews.textFields.append(startField)
                let dashLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .center)
                dashLabel.font = DesignTokens.fontSmall(11.5)
                dashLabel.textColor = theme.inkSecondary
                dashLabel.stringValue = "–"
                dashLabel.frame = NSRect(x: startField.frame.maxX, y: 2, width: dashW, height: 26)
                container.addSubview(dashLabel)
                rowViews.secondaryLabels.append(dashLabel)
                let endField = GotooCapsuleTextField(frame: NSRect(x: dashLabel.frame.maxX, y: 2, width: halfW, height: 26))
                endField.stringValue = row.dateEndText
                endField.placeholderString = "YYYY-MM-DD"
                endField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateEndText = text }
                }
                container.addSubview(endField)
                rowViews.textFields.append(endField)
            }

        case .tag:
            let (nextX, negPopUp) = addIsNotPopUp(to: container, x: x, negated: row.negated, rowID: row.id)
            x = nextX
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            let catalog = tagCatalogNames
            let remW = max(100, valueAreaMaxX - x)
            let useCustomField = row.isCustomTag || catalog.isEmpty || (!row.tagValue.isEmpty && !catalog.contains(row.tagValue))
            if !useCustomField {
                let tagPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: remW, height: 26))
                let customOption = GotooL10n.text("smartFolder.sheet.customTagOption", defaultValue: "Custom…")
                let items = catalog + [customOption]
                let selectedIdx = catalog.firstIndex(of: row.tagValue) ?? 0
                tagPopUp.setItems(items, selectedIndex: selectedIdx)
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
            } else {
                let catalogBtnW: CGFloat = catalog.isEmpty ? 0 : 28
                let fieldW = max(72, remW - catalogBtnW)
                let tagField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: fieldW, height: 26))
                tagField.stringValue = row.tagValue
                tagField.placeholderString = GotooL10n.text("smartFolder.sheet.tagPlaceholder", defaultValue: "Tag name")
                tagField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) {
                        $0.isCustomTag = true
                        $0.tagValue = text
                    }
                }
                container.addSubview(tagField)
                rowViews.textFields.append(tagField)
                rowViews.tagField = tagField

                if !catalog.isEmpty {
                    let catalogBtn = makeIconButton(
                        symbol: "list.bullet",
                        tooltip: GotooL10n.text(
                            "smartFolder.sheet.chooseCatalogTagTooltip",
                            defaultValue: "Choose from tag catalog"
                        )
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
                    catalogBtn.frame = NSRect(x: x + fieldW + 4, y: 3, width: 24, height: 24)
                    container.addSubview(catalogBtn)
                    rowViews.iconButtons.append(catalogBtn)
                    rowViews.returnToCatalogButton = catalogBtn
                }
            }

        case .text:
            let (nextX, negPopUp) = addIsNotPopUp(
                to: container,
                x: x,
                negated: row.negated,
                rowID: row.id,
                positiveTitle: GotooL10n.text("smartFolder.nameOp.contains", defaultValue: "contains"),
                negativeTitle: GotooL10n.text("smartFolder.nameOp.doesNotContain", defaultValue: "does not contain")
            )
            x = nextX
            rowViews.popUps.append(negPopUp)
            rowViews.operatorPopUp = negPopUp
            let field = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(80, valueAreaMaxX - x), height: 26))
            field.stringValue = row.textValue
            field.placeholderString = GotooL10n.text("smartFolder.sheet.keywordPlaceholder", defaultValue: "Keyword")
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)
            rowViews.textFields.append(field)
        }

        // Right-side reorder & remove controls
        var rx = width
        let removeBtn = makeIconButton(
            symbol: "minus",
            tooltip: GotooL10n.text("smartFolder.sheet.removeRule", defaultValue: "Remove rule")
        ) { [weak self] in
            self?.removeNode(id: row.id)
        }
        removeBtn.isEnabled = canRemove
        removeBtn.frame = NSRect(x: rx - 24, y: 3, width: 24, height: 24)
        container.addSubview(removeBtn)
        rowViews.iconButtons.append(removeBtn)
        rx -= 26

        let downBtn = makeIconButton(
            symbol: "chevron.down",
            tooltip: GotooL10n.text("smartFolder.sheet.moveDown", defaultValue: "Move down")
        ) { [weak self] in
            self?.moveNode(id: row.id, delta: 1)
        }
        downBtn.isEnabled = indexInParent < siblingCount - 1
        downBtn.frame = NSRect(x: rx - 22, y: 3, width: 22, height: 24)
        container.addSubview(downBtn)
        rowViews.iconButtons.append(downBtn)
        rx -= 24

        let upBtn = makeIconButton(
            symbol: "chevron.up",
            tooltip: GotooL10n.text("smartFolder.sheet.moveUp", defaultValue: "Move up")
        ) { [weak self] in
            self?.moveNode(id: row.id, delta: -1)
        }
        upBtn.isEnabled = indexInParent > 0
        upBtn.frame = NSRect(x: rx - 22, y: 3, width: 22, height: 24)
        container.addSubview(upBtn)
        rowViews.iconButtons.append(upBtn)

        return rowViews
    }

    private func addIsNotPopUp(
        to container: NSView,
        x: CGFloat,
        negated: Bool,
        rowID: UUID,
        positiveTitle: String = GotooL10n.text("smartFolder.op.is", defaultValue: "is"),
        negativeTitle: String = GotooL10n.text("smartFolder.op.isNot", defaultValue: "is not")
    ) -> (CGFloat, GotooPopUpButton) {
        let width: CGFloat = 86
        let popUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: width, height: 26))
        popUp.setItems([positiveTitle, negativeTitle], selectedIndex: negated ? 1 : 0)
        popUp.onSelect = { [weak self] idx, _ in
            self?.updateRuleRow(id: rowID) { $0.negated = (idx == 1) }
        }
        container.addSubview(popUp)
        return (x + width + 6, popUp)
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
        btn.symbolPointSize = 10
        btn.cornerRadius = 6
        btn.visualHeight = 22
        bindClick(btn, onClick)
        return btn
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

    private func updateSummaryAndButtons() {
        let theme = AppState.shared.resolvedTheme
        if isPreservingRawSpotlightPredicate {
            currentValidationReport = RuleValidationReport()
            if !hasValidFolderName {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryMissingName",
                    defaultValue: "Enter a Smart Folder name to save"
                )
                summaryLabel.textColor = theme.danger
            } else {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryPreserved",
                    defaultValue: "Preserving imported Spotlight predicate"
                )
                summaryLabel.textColor = theme.inkSecondary
            }
            saveButton.isEnabled = hasValidFolderName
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
            summaryLabel.textColor = theme.danger
            saveButton.isEnabled = false
        case .valid(let group):
            if group.isEmpty {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryEmpty",
                    defaultValue: "Add at least one valid rule to save"
                )
                summaryLabel.textColor = theme.danger
                saveButton.isEnabled = false
            } else if !hasValidFolderName {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryMissingName",
                    defaultValue: "Enter a Smart Folder name to save"
                )
                summaryLabel.textColor = theme.danger
                saveButton.isEnabled = false
            } else {
                summaryLabel.stringValue = SearchQuery(ruleGroup: group).serializedQueryString()
                summaryLabel.textColor = theme.inkSecondary
                saveButton.isEnabled = true
            }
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

    @objc private func handleReplaceRawPredicateClicked() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.requestReplaceRawSpotlightPredicate()
        }
    }

    @objc public func saveAction() {
        guard !didFinish else { return }
        updateSummaryAndButtons()
        guard hasValidFolderName else { return }
        if !isPreservingRawSpotlightPredicate {
            guard case .valid(let group) = rootGroupModel.toSearchRuleGroup(), !group.isEmpty else {
                return
            }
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

    // MARK: - GotooThemeable

    public func applyTheme() {
        let theme = AppState.shared.resolvedTheme
        let strokeW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        window?.appearance = theme.appearance
        window?.contentView?.layer?.backgroundColor = theme.windowBackground.cgColor

        headerTitleLabel.textColor = theme.inkPrimary
        nameLabel.textColor = theme.inkSecondary
        scopeLabel.textColor = theme.inkSecondary
        scopePathLabel.textColor = theme.inkSecondary
        summaryLabel.textColor = hasSummaryValidationError ? theme.danger : theme.inkSecondary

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
        groupViews.card.backgroundColor = groupViews.depth % 2 == 0 ? theme.surfaceBackground : theme.surfaceRaised
        groupViews.card.borderColor = theme.hairline
        groupViews.card.borderWidth = strokeWidth

        for label in groupViews.headerLabels {
            label.textColor = theme.inkSecondary
        }
        groupViews.opPopUp.applyTheme()
        for button in groupViews.headerButtons {
            button.applyTheme()
        }
        groupViews.emptyErrorIcon.tintColor = theme.danger
        groupViews.emptyErrorLabel.textColor = theme.danger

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
                rowViews.errorIcon.tintColor = theme.danger
                rowViews.errorLabel.textColor = theme.danger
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
