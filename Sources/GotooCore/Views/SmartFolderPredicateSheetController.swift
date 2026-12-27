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
        case beginsWith
        case endsWith
        case exact
        case regex
        case doesNotContain

        public var localizedTitle: String {
            switch self {
            case .contains:
                return GotooL10n.text("smartFolder.nameOp.contains", defaultValue: "contains")
            case .beginsWith:
                return GotooL10n.text("smartFolder.nameOp.beginsWith", defaultValue: "begins with")
            case .endsWith:
                return GotooL10n.text("smartFolder.nameOp.endsWith", defaultValue: "ends with")
            case .exact:
                return GotooL10n.text("smartFolder.nameOp.exact", defaultValue: "is")
            case .regex:
                return GotooL10n.text("smartFolder.nameOp.regex", defaultValue: "matches regex")
            case .doesNotContain:
                return GotooL10n.text("smartFolder.nameOp.doesNotContain", defaultValue: "does not contain")
            }
        }
    }

    public enum DateOperator: String, CaseIterable, Equatable, Sendable {
        case withinDays
        case after
        case before
        case between

        public var localizedTitle: String {
            switch self {
            case .withinDays:
                return GotooL10n.text("smartFolder.dateOp.withinDays", defaultValue: "within last")
            case .after:
                return GotooL10n.text("smartFolder.dateOp.after", defaultValue: "after")
            case .before:
                return GotooL10n.text("smartFolder.dateOp.before", defaultValue: "before")
            case .between:
                return GotooL10n.text("smartFolder.dateOp.between", defaultValue: "between")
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
            tagValue: String = ""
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
                case .beginsWith: mapped = .beginsWith
                case .endsWith: mapped = .endsWith
                case .exact: mapped = .exact
                }
                return RuleRowModel(attribute: .name, negated: op == .contains ? false : neg, textValue: value, nameOperator: mapped)
            case .regex(let pattern, let neg):
                return RuleRowModel(attribute: .name, negated: neg, textValue: pattern, nameOperator: .regex)
            case .size(let op, let bytes, let neg):
                let (amountText, unit) = decomposeSize(bytes)
                return RuleRowModel(attribute: .size, negated: neg, sizeOp: op, sizeAmountText: amountText, sizeUnit: unit)
            case .modifiedWithinDays(let days, let neg):
                return RuleRowModel(attribute: .modifiedDate, negated: neg, dateOperator: .withinDays, dateDaysText: "\(max(1, days))")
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
                return RuleRowModel(attribute: attribute, negated: negated, dateOperator: .withinDays, dateDaysText: "\(max(1, days))")
            case .after(let date):
                return RuleRowModel(attribute: attribute, negated: negated, dateOperator: .after, dateStartText: SearchQuery.formatISODate(date))
            case .before(let date):
                return RuleRowModel(attribute: attribute, negated: negated, dateOperator: .before, dateStartText: SearchQuery.formatISODate(date))
            case .between(let start, let end):
                return RuleRowModel(
                    attribute: attribute,
                    negated: negated,
                    dateOperator: .between,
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

        public func toTerm() -> SearchQuery.Term? {
            switch attribute {
            case .kind:
                return .kind(kindValue, negated: negated)
            case .ext:
                let cleaned = textValue.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n")).lowercased()
                guard !cleaned.isEmpty else { return nil }
                return .ext(cleaned, negated: negated)
            case .name:
                let cleaned = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return nil }
                switch nameOperator {
                case .contains:
                    return .name(op: .contains, value: cleaned, negated: false)
                case .doesNotContain:
                    return .name(op: .contains, value: cleaned, negated: true)
                case .beginsWith:
                    return .name(op: .beginsWith, value: cleaned, negated: negated)
                case .endsWith:
                    return .name(op: .endsWith, value: cleaned, negated: negated)
                case .exact:
                    return .name(op: .exact, value: cleaned, negated: negated)
                case .regex:
                    return .regex(cleaned, negated: negated)
                }
            case .size:
                let trimmed = sizeAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let value = Double(trimmed), value.isFinite, value >= 0 else { return nil }
                let product = value * Double(sizeUnit.multiplier)
                guard product.isFinite, product <= Double(Int64.max / 2) else { return nil }
                return .size(op: sizeOp, bytes: Int64(product), negated: negated)
            case .modifiedDate:
                guard let comp = buildDateComparison() else { return nil }
                if case .withinDays(let days) = comp {
                    return .modifiedWithinDays(max(1, days), negated: negated)
                }
                return .modifiedDate(comp, negated: negated)
            case .createdDate:
                guard let comp = buildDateComparison() else { return nil }
                return .createdDate(comp, negated: negated)
            case .tag:
                let cleaned = tagValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return nil }
                return .tag(cleaned, negated: negated)
            case .text:
                let cleaned = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return nil }
                return .text(cleaned, negated: negated)
            }
        }

        private func buildDateComparison() -> SearchQuery.DateComparison? {
            switch dateOperator {
            case .withinDays:
                let days = Int(dateDaysText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                guard days >= 1 else { return nil }
                return .withinDays(days)
            case .after:
                guard let date = SearchQuery.parseISODate(dateStartText, endOfDay: false) else { return nil }
                return .after(date)
            case .before:
                guard let date = SearchQuery.parseISODate(dateStartText, endOfDay: false) else { return nil }
                return .before(date)
            case .between:
                guard let start = SearchQuery.parseISODate(dateStartText, endOfDay: false),
                    let end = SearchQuery.parseISODate(dateEndText, endOfDay: true)
                else {
                    return nil
                }
                return start <= end ? .between(start: start, end: end) : .between(start: end, end: start)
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

        public func toSearchRuleGroup() -> SearchRuleGroup {
            let compiled: [SearchRuleNode] = nodes.compactMap { node in
                switch node {
                case .rule(let row):
                    return row.toTerm().map { .term($0) }
                case .group(let sub):
                    let converted = sub.toSearchRuleGroup()
                    return converted.isEmpty ? nil : .group(converted)
                }
            }
            return SearchRuleGroup(match: match, nodes: compiled)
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

    public var folderName: String
    public var selectedScope: SearchScope
    public var scopePath: String?
    public var matchContent: Bool
    public private(set) var preservedRawSpotlightPredicate: String?
    public private(set) var preservedRawSpotlightScopes: [String]?
    public private(set) var didReplaceRawSpotlightPredicate: Bool = false
    public private(set) var rootGroupModel: RuleGroupModel

    public var isPreservingRawSpotlightPredicate: Bool {
        !(preservedRawSpotlightPredicate ?? "").isEmpty && !didReplaceRawSpotlightPredicate
    }

    @MainActor
    private final class ActionTarget: NSObject {
        private let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
        @objc func invoke() { handler() }
    }

    private let maxNestingDepth = 4
    private var didFinish = false
    private var rowActionTargets: [ActionTarget] = []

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
        let trimmedName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? folderName : trimmedName
        let rawPath = scopePathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPath: String? = (selectedScope == .currentFolder && !rawPath.isEmpty) ? rawPath : nil
        let effectiveMatchContent = isRemoteBackend ? false : matchContent

        if isPreservingRawSpotlightPredicate {
            return SmartFolderPredicateDraft(
                name: resolvedName,
                scope: selectedScope,
                scopePath: resolvedPath,
                matchContent: effectiveMatchContent,
                ruleGroup: nil,
                serializedQuery: SearchQuery(ruleGroup: rootGroupModel.toSearchRuleGroup()).serializedQueryString(),
                rawSpotlightPredicate: preservedRawSpotlightPredicate,
                rawSpotlightScopes: preservedRawSpotlightScopes,
                didReplaceRawSpotlightPredicate: false
            )
        }

        let builtGroup = rootGroupModel.toSearchRuleGroup()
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
        contentView.addSubview(cancelButton)

        saveButton.font = DesignTokens.fontMedium(12)
        saveButton.target = self
        saveButton.action = #selector(saveAction)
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
        for sub in rulesDocumentView.subviews {
            sub.removeFromSuperview()
        }
        guard !isPreservingRawSpotlightPredicate else { return }
        let width = max(560, rulesScrollView.bounds.width > 0 ? rulesScrollView.bounds.width : 648)
        _ = buildGroupView(rootGroupModel, depth: 0, width: width, startY: 4, parentID: nil, indexInParent: 0, siblingCount: 1)
        layoutRuleTreeDocument()
    }

    private func layoutRuleTreeDocument() {
        let width = max(560, rulesScrollView.bounds.width > 0 ? rulesScrollView.bounds.width : 648)
        let maxY = rulesDocumentView.subviews.map(\.frame.maxY).max() ?? 40
        rulesDocumentView.frame = NSRect(x: 0, y: 0, width: width, height: max(rulesScrollView.bounds.height, maxY + 8))
    }

    @discardableResult
    private func buildGroupView(
        _ group: RuleGroupModel,
        depth: Int,
        width: CGFloat,
        startY: CGFloat,
        parentID: UUID?,
        indexInParent: Int,
        siblingCount: Int
    ) -> CGFloat {
        let theme = AppState.shared.resolvedTheme
        let strokeW = theme.isIncreasedContrast ? DesignTokens.strokeRegular : DesignTokens.strokeHairline
        let indent = CGFloat(depth) * 18
        let cardW = max(360, width - indent)

        let card = BackgroundView(frame: .zero)
        card.cornerRadius = 7
        card.backgroundColor = depth % 2 == 0 ? theme.surfaceBackground : theme.surfaceRaised
        card.borderColor = theme.hairline
        card.borderWidth = strokeW

        let headerH: CGFloat = 32
        var y: CGFloat = 6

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

        y += headerH + 4

        let totalNodes = group.nodes.count
        for (idx, node) in group.nodes.enumerated() {
            switch node {
            case .rule(let row):
                let rowView = buildRuleRowView(
                    row,
                    width: cardW - 20,
                    indexInParent: idx,
                    siblingCount: totalNodes,
                    canRemove: !(depth == 0 && totalNodes <= 1)
                )
                rowView.frame = NSRect(x: 10, y: y, width: cardW - 20, height: 30)
                card.addSubview(rowView)
                y += 34
            case .group(let sub):
                let childHeight = buildGroupView(
                    sub,
                    depth: depth + 1,
                    width: cardW - 20,
                    startY: y,
                    parentID: group.id,
                    indexInParent: idx,
                    siblingCount: totalNodes
                )
                if let subCard = rulesDocumentView.subviews.last {
                    subCard.removeFromSuperview()
                    subCard.frame = NSRect(x: 10, y: y, width: cardW - 20, height: childHeight)
                    card.addSubview(subCard)
                }
                y += childHeight + 6
            }
        }

        let totalH = max(headerH + 16, y + 6)
        card.frame = NSRect(x: indent, y: startY, width: cardW, height: totalH)
        rulesDocumentView.addSubview(card)
        return totalH
    }

    private func buildRuleRowView(
        _ row: RuleRowModel,
        width: CGFloat,
        indexInParent: Int,
        siblingCount: Int,
        canRemove: Bool
    ) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        var x: CGFloat = 0

        let attrs = RuleAttribute.allCases
        let disabledAttrIndices: Set<Int> =
            isRemoteBackend
            ? Set(attrs.enumerated().compactMap { $0.element == .tag ? $0.offset : nil })
            : []
        let attrPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 112, height: 26))
        attrPopUp.setItems(
            attrs.map(\.localizedTitle),
            selectedIndex: attrs.firstIndex(of: row.attribute) ?? 0,
            disabledIndices: disabledAttrIndices
        )
        attrPopUp.onSelect = { [weak self] idx, _ in
            guard let self, attrs.indices.contains(idx) else { return }
            let chosen = attrs[idx]
            if self.isRemoteBackend && chosen == .tag { return }
            self.updateRuleRow(id: row.id) { $0.attribute = chosen }
        }
        container.addSubview(attrPopUp)
        x += 118

        let rightControlsW: CGFloat = 78
        let valueAreaMaxX = max(x + 120, width - rightControlsW)

        switch row.attribute {
        case .kind:
            x = addIsNotPopUp(to: container, x: x, negated: row.negated, rowID: row.id)
            let kindPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: max(110, valueAreaMaxX - x), height: 26))
            let kinds = SearchQuery.KindFilter.allCases
            kindPopUp.setCases(kinds, selected: row.kindValue) { $0.displayName }
            kindPopUp.onSelect = { [weak self] idx, _ in
                guard let self, kinds.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.kindValue = kinds[idx] }
            }
            container.addSubview(kindPopUp)

        case .ext:
            x = addIsNotPopUp(to: container, x: x, negated: row.negated, rowID: row.id)
            let field = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(110, valueAreaMaxX - x), height: 26))
            field.stringValue = row.textValue
            field.placeholderString = "pdf"
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)

        case .name:
            let nameOps = NameOperator.allCases
            let opPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 120, height: 26))
            opPopUp.setCases(nameOps, selected: row.nameOperator) { $0.localizedTitle }
            opPopUp.onSelect = { [weak self] idx, _ in
                guard let self, nameOps.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.nameOperator = nameOps[idx] }
            }
            container.addSubview(opPopUp)
            x += 126
            let field = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(100, valueAreaMaxX - x), height: 26))
            field.stringValue = row.textValue
            field.placeholderString = GotooL10n.text("smartFolder.sheet.nameValuePlaceholder", defaultValue: "Filename text")
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)

        case .size:
            let sizeOps: [SearchQuery.SizeOp] = [.greaterThan, .lessThan]
            let opPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 108, height: 26))
            opPopUp.setCases(sizeOps, selected: row.sizeOp) { op in
                op == .greaterThan
                    ? GotooL10n.text("smartFolder.sizeOp.greaterThan", defaultValue: "greater than")
                    : GotooL10n.text("smartFolder.sizeOp.lessThan", defaultValue: "less than")
            }
            opPopUp.onSelect = { [weak self] idx, _ in
                guard let self, sizeOps.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.sizeOp = sizeOps[idx] }
            }
            container.addSubview(opPopUp)
            x += 114
            let unitW: CGFloat = 68
            let amountW = max(60, valueAreaMaxX - x - unitW - 6)
            let amountField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: amountW, height: 26))
            amountField.stringValue = row.sizeAmountText
            amountField.placeholderString = "10"
            amountField.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.sizeAmountText = text }
            }
            container.addSubview(amountField)
            x += amountW + 6
            let unitPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: unitW, height: 26))
            let units = SizeUnit.allCases
            unitPopUp.setCases(units, selected: row.sizeUnit) { $0.rawValue }
            unitPopUp.onSelect = { [weak self] idx, _ in
                guard let self, units.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.sizeUnit = units[idx] }
            }
            container.addSubview(unitPopUp)

        case .modifiedDate, .createdDate:
            let dateOps = DateOperator.allCases
            let opPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: 104, height: 26))
            opPopUp.setCases(dateOps, selected: row.dateOperator) { $0.localizedTitle }
            opPopUp.onSelect = { [weak self] idx, _ in
                guard let self, dateOps.indices.contains(idx) else { return }
                self.updateRuleRow(id: row.id) { $0.dateOperator = dateOps[idx] }
            }
            container.addSubview(opPopUp)
            x += 110
            let remW = max(100, valueAreaMaxX - x)
            switch row.dateOperator {
            case .withinDays:
                let daysField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(56, remW - 46), height: 26))
                daysField.stringValue = row.dateDaysText
                daysField.placeholderString = "7"
                daysField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateDaysText = text }
                }
                container.addSubview(daysField)
                let unitLabel = NSTextField.gotooOpticallyCenteredLabel()
                unitLabel.font = DesignTokens.fontSmall(11.5)
                unitLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
                unitLabel.stringValue = GotooL10n.text("smartFolder.sheet.daysUnit", defaultValue: "days")
                unitLabel.frame = NSRect(x: daysField.frame.maxX + 6, y: 2, width: 40, height: 26)
                container.addSubview(unitLabel)
            case .after, .before:
                let dateField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: remW, height: 26))
                dateField.stringValue = row.dateStartText
                dateField.placeholderString = "YYYY-MM-DD"
                dateField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateStartText = text }
                }
                container.addSubview(dateField)
            case .between:
                let halfW = max(60, (remW - 18) / 2)
                let startField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: halfW, height: 26))
                startField.stringValue = row.dateStartText
                startField.placeholderString = "YYYY-MM-DD"
                startField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateStartText = text }
                }
                container.addSubview(startField)
                let dashLabel = NSTextField.gotooOpticallyCenteredLabel(alignment: .center)
                dashLabel.font = DesignTokens.fontSmall(11.5)
                dashLabel.textColor = AppState.shared.resolvedTheme.inkSecondary
                dashLabel.stringValue = "–"
                dashLabel.frame = NSRect(x: startField.frame.maxX, y: 2, width: 18, height: 26)
                container.addSubview(dashLabel)
                let endField = GotooCapsuleTextField(frame: NSRect(x: dashLabel.frame.maxX, y: 2, width: halfW, height: 26))
                endField.stringValue = row.dateEndText
                endField.placeholderString = "YYYY-MM-DD"
                endField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.dateEndText = text }
                }
                container.addSubview(endField)
            }

        case .tag:
            x = addIsNotPopUp(to: container, x: x, negated: row.negated, rowID: row.id)
            let catalog = tagCatalogNames
            let remW = max(110, valueAreaMaxX - x)
            if !catalog.isEmpty && (row.tagValue.isEmpty || catalog.contains(row.tagValue)) {
                let tagPopUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: remW, height: 26))
                let customOption = GotooL10n.text("smartFolder.sheet.customTagOption", defaultValue: "Custom…")
                let items = catalog + [customOption]
                let selectedIdx = catalog.firstIndex(of: row.tagValue) ?? 0
                tagPopUp.setItems(items, selectedIndex: selectedIdx)
                if row.tagValue.isEmpty, let first = catalog.first {
                    updateRowTextWithoutRebuild(id: row.id) { $0.tagValue = first }
                }
                tagPopUp.onSelect = { [weak self] idx, _ in
                    guard let self else { return }
                    if idx < catalog.count {
                        self.updateRuleRow(id: row.id) { $0.tagValue = catalog[idx] }
                    } else {
                        self.updateRuleRow(id: row.id) { $0.tagValue = " " }
                    }
                }
                container.addSubview(tagPopUp)
            } else {
                let tagField = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: remW, height: 26))
                tagField.stringValue = row.tagValue.trimmingCharacters(in: .whitespacesAndNewlines)
                tagField.placeholderString = GotooL10n.text("smartFolder.sheet.tagPlaceholder", defaultValue: "Tag name")
                tagField.onTextChanged = { [weak self] text in
                    self?.updateRowTextWithoutRebuild(id: row.id) { $0.tagValue = text }
                }
                container.addSubview(tagField)
            }

        case .text:
            x = addIsNotPopUp(
                to: container,
                x: x,
                negated: row.negated,
                rowID: row.id,
                positiveTitle: GotooL10n.text("smartFolder.nameOp.contains", defaultValue: "contains"),
                negativeTitle: GotooL10n.text("smartFolder.nameOp.doesNotContain", defaultValue: "does not contain")
            )
            let field = GotooCapsuleTextField(frame: NSRect(x: x, y: 2, width: max(110, valueAreaMaxX - x), height: 26))
            field.stringValue = row.textValue
            field.placeholderString = GotooL10n.text("smartFolder.sheet.keywordPlaceholder", defaultValue: "Keyword")
            field.onTextChanged = { [weak self] text in
                self?.updateRowTextWithoutRebuild(id: row.id) { $0.textValue = text }
            }
            container.addSubview(field)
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

        return container
    }

    private func addIsNotPopUp(
        to container: NSView,
        x: CGFloat,
        negated: Bool,
        rowID: UUID,
        positiveTitle: String = GotooL10n.text("smartFolder.op.is", defaultValue: "is"),
        negativeTitle: String = GotooL10n.text("smartFolder.op.isNot", defaultValue: "is not")
    ) -> CGFloat {
        let width: CGFloat = 86
        let popUp = GotooPopUpButton(frame: NSRect(x: x, y: 2, width: width, height: 26))
        popUp.setItems([positiveTitle, negativeTitle], selectedIndex: negated ? 1 : 0)
        popUp.onSelect = { [weak self] idx, _ in
            self?.updateRuleRow(id: rowID) { $0.negated = (idx == 1) }
        }
        container.addSubview(popUp)
        return x + width + 6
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

    private func updateSummaryAndButtons() {
        let draft = buildDraft()
        if isPreservingRawSpotlightPredicate {
            summaryLabel.stringValue = GotooL10n.text(
                "smartFolder.sheet.summaryPreserved",
                defaultValue: "Preserving imported Spotlight predicate"
            )
            saveButton.isEnabled = (mode == .editSearchCriteria) || !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else {
            let group = rootGroupModel.toSearchRuleGroup()
            if group.isEmpty {
                summaryLabel.stringValue = GotooL10n.text(
                    "smartFolder.sheet.summaryEmpty",
                    defaultValue: "Add at least one valid rule to save"
                )
            } else {
                summaryLabel.stringValue = draft.serializedQuery
            }
            let hasName = (mode == .editSearchCriteria) || !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            saveButton.isEnabled = hasName && !group.isEmpty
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
        let draft = buildDraft()
        if !isPreservingRawSpotlightPredicate, (draft.ruleGroup?.isEmpty ?? true) {
            return
        }
        if mode == .editSmartFolder && draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return
        }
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
        summaryLabel.textColor = theme.inkSecondary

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
    }
}
