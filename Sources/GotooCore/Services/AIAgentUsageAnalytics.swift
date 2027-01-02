import Foundation
import GotooAI
import os

/// Aggregated token counts and estimated USD cost for a bucket or range.
public struct AgentUsageTotals: Codable, Equatable, Hashable, Sendable {
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let cacheWriteTokens: Int64
    public let totalTokens: Int64
    public let estimatedCostUSD: Double
    public let entryCount: Int

    public init(
        inputTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        cacheReadTokens: Int64 = 0,
        cacheWriteTokens: Int64 = 0,
        estimatedCostUSD: Double = 0,
        entryCount: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.totalTokens = inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens
        self.estimatedCostUSD = estimatedCostUSD
        self.entryCount = entryCount
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "inputTokens": inputTokens,
            "outputTokens": outputTokens,
            "cacheReadTokens": cacheReadTokens,
            "cacheWriteTokens": cacheWriteTokens,
            "totalTokens": totalTokens,
            "estimatedCostUSD": estimatedCostUSD,
            "entryCount": entryCount,
        ]
    }
}

/// Breakdown row grouped by agent, project, or model.
public struct AgentUsageBreakdownItem: Codable, Equatable, Hashable, Sendable {
    public let key: String
    public let label: String
    public let totals: AgentUsageTotals

    public init(key: String, label: String, totals: AgentUsageTotals) {
        self.key = key
        self.label = label
        self.totals = totals
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "key": key,
            "label": label,
            "inputTokens": totals.inputTokens,
            "outputTokens": totals.outputTokens,
            "cacheReadTokens": totals.cacheReadTokens,
            "cacheWriteTokens": totals.cacheWriteTokens,
            "totalTokens": totals.totalTokens,
            "estimatedCostUSD": totals.estimatedCostUSD,
            "entryCount": totals.entryCount,
        ]
    }
}

/// Daily usage bucket keyed by `YYYY-MM-DD`.
public struct AgentUsageDayBucket: Codable, Equatable, Hashable, Sendable {
    public let date: String
    public let totals: AgentUsageTotals

    public init(date: String, totals: AgentUsageTotals) {
        self.date = date
        self.totals = totals
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "date": date,
            "inputTokens": totals.inputTokens,
            "outputTokens": totals.outputTokens,
            "cacheReadTokens": totals.cacheReadTokens,
            "cacheWriteTokens": totals.cacheWriteTokens,
            "totalTokens": totals.totalTokens,
            "estimatedCostUSD": totals.estimatedCostUSD,
            "entryCount": totals.entryCount,
        ]
    }
}

/// Aggregated usage summary for a time range (`today`, `week`, or `month`).
public struct AgentUsageRangeReport: Codable, Equatable, Sendable {
    public let totals: AgentUsageTotals
    public let byDay: [AgentUsageDayBucket]
    public let byAgent: [AgentUsageBreakdownItem]
    public let byProject: [AgentUsageBreakdownItem]
    public let byModel: [AgentUsageBreakdownItem]

    public init(
        totals: AgentUsageTotals = AgentUsageTotals(),
        byDay: [AgentUsageDayBucket] = [],
        byAgent: [AgentUsageBreakdownItem] = [],
        byProject: [AgentUsageBreakdownItem] = [],
        byModel: [AgentUsageBreakdownItem] = []
    ) {
        self.totals = totals
        self.byDay = byDay
        self.byAgent = byAgent
        self.byProject = byProject
        self.byModel = byModel
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "totals": totals.toBridgeDictionary(),
            "byDay": byDay.map { $0.toBridgeDictionary() },
            "byAgent": byAgent.map { $0.toBridgeDictionary() },
            "byProject": byProject.map { $0.toBridgeDictionary() },
            "byModel": byModel.map { $0.toBridgeDictionary() },
        ]
    }
}

/// Full local usage analytics report across Today, Week, and Month ranges.
public struct AgentUsageReport: Codable, Equatable, Sendable {
    public let scannedAt: String
    public let today: AgentUsageRangeReport
    public let week: AgentUsageRangeReport
    public let month: AgentUsageRangeReport
    public let filesScanned: Int
    public let cacheHits: Int

    public init(
        scannedAt: String,
        today: AgentUsageRangeReport = AgentUsageRangeReport(),
        week: AgentUsageRangeReport = AgentUsageRangeReport(),
        month: AgentUsageRangeReport = AgentUsageRangeReport(),
        filesScanned: Int = 0,
        cacheHits: Int = 0
    ) {
        self.scannedAt = scannedAt
        self.today = today
        self.week = week
        self.month = month
        self.filesScanned = filesScanned
        self.cacheHits = cacheHits
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "scannedAt": scannedAt,
            "today": today.toBridgeDictionary(),
            "week": week.toBridgeDictionary(),
            "month": month.toBridgeDictionary(),
            "filesScanned": filesScanned,
            "cacheHits": cacheHits,
        ]
    }
}

/// Parsed single usage event extracted from a local agent session log.
internal struct ParsedUsageEvent: Sendable, Equatable {
    let agent: AIAgentKind
    let timestamp: Date
    let model: String
    let project: String
    let inputTokens: Int64
    let outputTokens: Int64
    let cacheReadTokens: Int64
    let cacheWriteTokens: Int64
}

/// Offline model pricing entry in USD per 1M tokens.
public struct ModelTokenPricing: Equatable, Sendable {
    public let inputPerMillion: Double
    public let outputPerMillion: Double
    public let cacheReadPerMillion: Double
    public let cacheWritePerMillion: Double

    public init(
        inputPerMillion: Double,
        outputPerMillion: Double,
        cacheReadPerMillion: Double,
        cacheWritePerMillion: Double
    ) {
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
        self.cacheReadPerMillion = cacheReadPerMillion
        self.cacheWritePerMillion = cacheWritePerMillion
    }

    public func estimateCostUSD(
        inputTokens: Int64,
        outputTokens: Int64,
        cacheReadTokens: Int64,
        cacheWriteTokens: Int64
    ) -> Double {
        let million = 1_000_000.0
        let inputCost = Double(max(0, inputTokens)) * inputPerMillion / million
        let outputCost = Double(max(0, outputTokens)) * outputPerMillion / million
        let cacheReadCost = Double(max(0, cacheReadTokens)) * cacheReadPerMillion / million
        let cacheWriteCost = Double(max(0, cacheWriteTokens)) * cacheWritePerMillion / million
        return inputCost + outputCost + cacheReadCost + cacheWriteCost
    }
}

internal struct UsageFileCacheKey: Hashable, Sendable {
    let canonicalPath: String
    let modifiedAtEpoch: TimeInterval
    let sizeBytes: Int64
}

internal final class UsageFileCacheStore: Sendable {
    private struct Entry: Sendable {
        var events: [ParsedUsageEvent]
        var prev: UsageFileCacheKey?
        var next: UsageFileCacheKey?
    }

    private struct State: Sendable {
        var entries: [UsageFileCacheKey: Entry] = [:]
        var head: UsageFileCacheKey?
        var tail: UsageFileCacheKey?

        mutating func moveToHead(_ key: UsageFileCacheKey) {
            guard head != key, let entry = entries[key] else { return }
            let prevKey = entry.prev
            let nextKey = entry.next

            if let prevKey {
                entries[prevKey]?.next = nextKey
            }
            if let nextKey {
                entries[nextKey]?.prev = prevKey
            } else {
                tail = prevKey
            }

            let oldHead = head
            entries[key]?.prev = nil
            entries[key]?.next = oldHead
            if let oldHead {
                entries[oldHead]?.prev = key
            }
            head = key
            if tail == nil {
                tail = key
            }
        }

        mutating func evictTail() {
            guard let lruKey = tail else { return }
            let prevKey = entries.removeValue(forKey: lruKey)?.prev
            tail = prevKey
            if let prevKey {
                entries[prevKey]?.next = nil
            } else {
                head = nil
            }
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let maxEntries: Int

    init(maxEntries: Int = 2_000) {
        self.maxEntries = maxEntries
    }

    var count: Int {
        state.withLock { $0.entries.count }
    }

    func get(_ key: UsageFileCacheKey) -> [ParsedUsageEvent]? {
        state.withLock { state in
            guard let events = state.entries[key]?.events else { return nil }
            state.moveToHead(key)
            return events
        }
    }

    func set(_ key: UsageFileCacheKey, events: [ParsedUsageEvent]) {
        state.withLock { state in
            if state.entries[key] != nil {
                state.entries[key]?.events = events
                state.moveToHead(key)
                return
            }

            guard maxEntries > 0 else { return }

            while state.entries.count >= maxEntries {
                state.evictTail()
            }

            let oldHead = state.head
            state.entries[key] = Entry(events: events, prev: nil, next: oldHead)
            if let oldHead {
                state.entries[oldHead]?.prev = key
            } else {
                state.tail = key
            }
            state.head = key
        }
    }

    func clear() {
        state.withLock { state in
            state.entries.removeAll()
            state.head = nil
            state.tail = nil
        }
    }
}

private struct UsageTimestampParser {
    let fractional: ISO8601DateFormatter
    let basic: ISO8601DateFormatter

    init() {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.fractional = fractional

        let basic = ISO8601DateFormatter()
        basic.formatOptions = [.withInternetDateTime]
        self.basic = basic
    }

    func parse(_ raw: Any?) -> Date? {
        if let num = raw as? NSNumber {
            let val = num.doubleValue
            if val > 10_000_000_000 {
                return Date(timeIntervalSince1970: val / 1000.0)
            }
            if val > 1_000_000_000 {
                return Date(timeIntervalSince1970: val)
            }
            return nil
        }
        if let str = raw as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if trimmed.contains("."), let date = fractional.date(from: trimmed) {
                return date
            }
            return basic.date(from: trimmed)
        }
        return nil
    }
}

extension AIAgentWorkspaceInspectorService {
    private nonisolated static let usageCache = UsageFileCacheStore()
    private nonisolated static let maxUsageLogFileBytes: Int64 = 64 * 1024 * 1024
    private nonisolated static let maxUsageFilesPerAgent = 400

    private nonisolated static let defaultModelPricing = ModelTokenPricing(
        inputPerMillion: 3.0,
        outputPerMillion: 15.0,
        cacheReadPerMillion: 0.30,
        cacheWritePerMillion: 3.75
    )

    private nonisolated static let modelPricingTable: [(prefix: String, pricing: ModelTokenPricing)] = [
        ("claude-opus-4", ModelTokenPricing(inputPerMillion: 15.0, outputPerMillion: 75.0, cacheReadPerMillion: 1.50, cacheWritePerMillion: 18.75)),
        ("claude-3-opus", ModelTokenPricing(inputPerMillion: 15.0, outputPerMillion: 75.0, cacheReadPerMillion: 1.50, cacheWritePerMillion: 18.75)),
        ("claude-sonnet-4", ModelTokenPricing(inputPerMillion: 3.0, outputPerMillion: 15.0, cacheReadPerMillion: 0.30, cacheWritePerMillion: 3.75)),
        ("claude-3-7-sonnet", ModelTokenPricing(inputPerMillion: 3.0, outputPerMillion: 15.0, cacheReadPerMillion: 0.30, cacheWritePerMillion: 3.75)),
        ("claude-3-5-sonnet", ModelTokenPricing(inputPerMillion: 3.0, outputPerMillion: 15.0, cacheReadPerMillion: 0.30, cacheWritePerMillion: 3.75)),
        ("claude-haiku-4", ModelTokenPricing(inputPerMillion: 0.80, outputPerMillion: 4.0, cacheReadPerMillion: 0.08, cacheWritePerMillion: 1.0)),
        ("claude-3-5-haiku", ModelTokenPricing(inputPerMillion: 0.80, outputPerMillion: 4.0, cacheReadPerMillion: 0.08, cacheWritePerMillion: 1.0)),
        ("gpt-5", ModelTokenPricing(inputPerMillion: 1.25, outputPerMillion: 10.0, cacheReadPerMillion: 0.125, cacheWritePerMillion: 1.25)),
        ("gpt-4.1-mini", ModelTokenPricing(inputPerMillion: 0.40, outputPerMillion: 1.60, cacheReadPerMillion: 0.10, cacheWritePerMillion: 0.40)),
        ("gpt-4.1", ModelTokenPricing(inputPerMillion: 2.0, outputPerMillion: 8.0, cacheReadPerMillion: 0.50, cacheWritePerMillion: 2.0)),
        ("gpt-4o-mini", ModelTokenPricing(inputPerMillion: 0.15, outputPerMillion: 0.60, cacheReadPerMillion: 0.075, cacheWritePerMillion: 0.15)),
        ("gpt-4o", ModelTokenPricing(inputPerMillion: 2.50, outputPerMillion: 10.0, cacheReadPerMillion: 1.25, cacheWritePerMillion: 2.50)),
        ("o4-mini", ModelTokenPricing(inputPerMillion: 1.10, outputPerMillion: 4.40, cacheReadPerMillion: 0.275, cacheWritePerMillion: 1.10)),
        ("o3-mini", ModelTokenPricing(inputPerMillion: 1.10, outputPerMillion: 4.40, cacheReadPerMillion: 0.275, cacheWritePerMillion: 1.10)),
        ("o3", ModelTokenPricing(inputPerMillion: 2.0, outputPerMillion: 8.0, cacheReadPerMillion: 0.50, cacheWritePerMillion: 2.0)),
        ("codex-mini", ModelTokenPricing(inputPerMillion: 1.50, outputPerMillion: 6.0, cacheReadPerMillion: 0.375, cacheWritePerMillion: 1.50)),
        ("gemini-2.5-pro", ModelTokenPricing(inputPerMillion: 1.25, outputPerMillion: 10.0, cacheReadPerMillion: 0.31, cacheWritePerMillion: 1.25)),
        ("gemini-2.5-flash", ModelTokenPricing(inputPerMillion: 0.15, outputPerMillion: 0.60, cacheReadPerMillion: 0.0375, cacheWritePerMillion: 0.15)),
        ("gemini-2.0-flash", ModelTokenPricing(inputPerMillion: 0.10, outputPerMillion: 0.40, cacheReadPerMillion: 0.025, cacheWritePerMillion: 0.10)),
        ("deepseek-reasoner", ModelTokenPricing(inputPerMillion: 0.55, outputPerMillion: 2.19, cacheReadPerMillion: 0.14, cacheWritePerMillion: 0.55)),
        ("deepseek-chat", ModelTokenPricing(inputPerMillion: 0.27, outputPerMillion: 1.10, cacheReadPerMillion: 0.07, cacheWritePerMillion: 0.27)),
    ]

    /// Clears the in-memory per-file usage parse cache.
    public nonisolated static func clearUsageCache() {
        usageCache.clear()
    }

    /// Resolves offline token pricing for a model identifier.
    public nonisolated static func pricing(forModel model: String) -> ModelTokenPricing {
        let normalized = normalizedModelName(model).lowercased()
        for entry in modelPricingTable where normalized.contains(entry.prefix) {
            return entry.pricing
        }
        return defaultModelPricing
    }

    /// Parses local AI agent session logs on demand and aggregates Today, Week, and Month usage.
    public nonisolated static func inspectLocalUsage(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        fileManager: FileManager = FileManager()
    ) -> AgentUsageReport {
        let timestampParser = UsageTimestampParser()

        guard let canonicalHome = PrivacyGuard.canonicalFileURL(homeDirectory),
            !PrivacyGuard.isSensitive(url: canonicalHome)
        else {
            return AgentUsageReport(scannedAt: timestampParser.basic.string(from: referenceDate))
        }

        let startOfToday = calendar.startOfDay(for: referenceDate)
        let monthCutoff = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
        let weekCutoff = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? referenceDate

        let logSources: [(agent: AIAgentKind, relativeRoots: [String], extensions: Set<String>)] = [
            (.claudeCode, [".claude/projects"], ["jsonl"]),
            (.codex, [".codex/sessions"], ["jsonl"]),
            (.geminiCLI, [".gemini/tmp", ".gemini/sessions"], ["json", "jsonl"]),
            (.copilot, [".copilot/session-state", ".copilot/logs"], ["jsonl", "json"]),
            (.openCode, [".local/share/opencode/storage/message", ".local/share/opencode/sessions"], ["json", "jsonl"]),
        ]

        var allEvents: [ParsedUsageEvent] = []
        var filesScanned = 0
        var cacheHits = 0

        for source in logSources {
            var agentFileCount = 0
            for relRoot in source.relativeRoots {
                let rootURL = canonicalHome.appendingPathComponent(relRoot, isDirectory: true)
                var isDir: ObjCBool = false
                guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDir),
                    isDir.boolValue,
                    let canonicalRoot = PrivacyGuard.canonicalFileURL(rootURL),
                    PluginManifest.isCanonicalPath(canonicalRoot, containedWithinCanonicalRoot: canonicalHome),
                    !PrivacyGuard.isSensitive(url: canonicalRoot)
                else {
                    continue
                }

                guard
                    let enumerator = fileManager.enumerator(
                        at: canonicalRoot,
                        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey],
                        options: [.skipsPackageDescendants]
                    )
                else {
                    continue
                }

                for case let fileURL as URL in enumerator {
                    guard agentFileCount < maxUsageFilesPerAgent else { break }
                    let ext = fileURL.pathExtension.lowercased()
                    guard source.extensions.contains(ext) else { continue }

                    guard let canonicalFile = PrivacyGuard.canonicalFileURL(fileURL),
                        PluginManifest.isCanonicalPath(canonicalFile, containedWithinCanonicalRoot: canonicalRoot),
                        !PrivacyGuard.isSensitive(url: fileURL),
                        !PrivacyGuard.isSensitive(url: canonicalFile)
                    else {
                        continue
                    }

                    guard let attrs = try? fileManager.attributesOfItem(atPath: canonicalFile.path),
                        let fileType = attrs[.type] as? FileAttributeType,
                        fileType == .typeRegular
                    else {
                        continue
                    }

                    let sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    guard sizeBytes > 0, sizeBytes <= maxUsageLogFileBytes else { continue }
                    let modDate = (attrs[.modificationDate] as? Date) ?? Date.distantPast
                    guard modDate >= monthCutoff else { continue }

                    filesScanned += 1
                    agentFileCount += 1

                    let cacheKey = UsageFileCacheKey(
                        canonicalPath: canonicalFile.path,
                        modifiedAtEpoch: modDate.timeIntervalSince1970,
                        sizeBytes: sizeBytes
                    )
                    if let cached = usageCache.get(cacheKey) {
                        cacheHits += 1
                        allEvents.append(contentsOf: cached)
                        continue
                    }

                    guard let data = try? Data(contentsOf: canonicalFile) else { continue }
                    let parsed = parseUsageLogFile(
                        data: data,
                        agent: source.agent,
                        fileURL: canonicalFile,
                        fallbackDate: modDate,
                        timestampParser: timestampParser
                    )
                    usageCache.set(cacheKey, events: parsed)
                    allEvents.append(contentsOf: parsed)
                }
            }
        }

        let monthEvents = allEvents.filter { $0.timestamp >= monthCutoff && $0.timestamp < endOfToday }
        let weekEvents = monthEvents.filter { $0.timestamp >= weekCutoff }
        let todayEvents = weekEvents.filter { $0.timestamp >= startOfToday }

        return AgentUsageReport(
            scannedAt: timestampParser.basic.string(from: referenceDate),
            today: aggregateUsageEvents(todayEvents, calendar: calendar),
            week: aggregateUsageEvents(weekEvents, calendar: calendar),
            month: aggregateUsageEvents(monthEvents, calendar: calendar),
            filesScanned: filesScanned,
            cacheHits: cacheHits
        )
    }

    // MARK: - Aggregation

    private nonisolated static func aggregateUsageEvents(
        _ events: [ParsedUsageEvent],
        calendar: Calendar
    ) -> AgentUsageRangeReport {
        struct MutableTotals {
            var input: Int64 = 0
            var output: Int64 = 0
            var cacheRead: Int64 = 0
            var cacheWrite: Int64 = 0
            var costUSD: Double = 0
            var count: Int = 0

            mutating func add(_ event: ParsedUsageEvent, cost: Double) {
                input += event.inputTokens
                output += event.outputTokens
                cacheRead += event.cacheReadTokens
                cacheWrite += event.cacheWriteTokens
                costUSD += cost
                count += 1
            }

            func freeze() -> AgentUsageTotals {
                AgentUsageTotals(
                    inputTokens: input,
                    outputTokens: output,
                    cacheReadTokens: cacheRead,
                    cacheWriteTokens: cacheWrite,
                    estimatedCostUSD: (costUSD * 10_000).rounded() / 10_000,
                    entryCount: count
                )
            }
        }

        var overall = MutableTotals()
        var dayBuckets: [String: MutableTotals] = [:]
        var agentBuckets: [AIAgentKind: MutableTotals] = [:]
        var projectBuckets: [String: MutableTotals] = [:]
        var modelBuckets: [String: MutableTotals] = [:]

        for event in events {
            let modelPricing = pricing(forModel: event.model)
            let cost = modelPricing.estimateCostUSD(
                inputTokens: event.inputTokens,
                outputTokens: event.outputTokens,
                cacheReadTokens: event.cacheReadTokens,
                cacheWriteTokens: event.cacheWriteTokens
            )
            overall.add(event, cost: cost)

            let dayKey = formatDayKey(event.timestamp, calendar: calendar)
            dayBuckets[dayKey, default: MutableTotals()].add(event, cost: cost)
            agentBuckets[event.agent, default: MutableTotals()].add(event, cost: cost)
            projectBuckets[event.project, default: MutableTotals()].add(event, cost: cost)
            modelBuckets[event.model, default: MutableTotals()].add(event, cost: cost)
        }

        let byDay = dayBuckets.keys.sorted().map { day in
            AgentUsageDayBucket(date: day, totals: dayBuckets[day]?.freeze() ?? AgentUsageTotals())
        }

        let byAgent = agentBuckets.map { agent, totals in
            AgentUsageBreakdownItem(key: agent.rawValue, label: agent.displayName, totals: totals.freeze())
        }.sorted { lhs, rhs in
            if lhs.totals.estimatedCostUSD != rhs.totals.estimatedCostUSD {
                return lhs.totals.estimatedCostUSD > rhs.totals.estimatedCostUSD
            }
            return lhs.totals.totalTokens > rhs.totals.totalTokens
        }

        let byProject = projectBuckets.map { project, totals in
            AgentUsageBreakdownItem(key: project, label: project, totals: totals.freeze())
        }.sorted { lhs, rhs in
            if lhs.totals.estimatedCostUSD != rhs.totals.estimatedCostUSD {
                return lhs.totals.estimatedCostUSD > rhs.totals.estimatedCostUSD
            }
            return lhs.totals.totalTokens > rhs.totals.totalTokens
        }

        let byModel = modelBuckets.map { model, totals in
            AgentUsageBreakdownItem(key: model, label: model, totals: totals.freeze())
        }.sorted { lhs, rhs in
            if lhs.totals.estimatedCostUSD != rhs.totals.estimatedCostUSD {
                return lhs.totals.estimatedCostUSD > rhs.totals.estimatedCostUSD
            }
            return lhs.totals.totalTokens > rhs.totals.totalTokens
        }

        return AgentUsageRangeReport(
            totals: overall.freeze(),
            byDay: byDay,
            byAgent: byAgent,
            byProject: byProject,
            byModel: byModel
        )
    }

    // MARK: - Per-Agent Log Parsers

    internal nonisolated static func parseUsageLogFile(
        data: Data,
        agent: AIAgentKind,
        fileURL: URL,
        fallbackDate: Date
    ) -> [ParsedUsageEvent] {
        parseUsageLogFile(
            data: data,
            agent: agent,
            fileURL: fileURL,
            fallbackDate: fallbackDate,
            timestampParser: UsageTimestampParser()
        )
    }

    private nonisolated static func parseUsageLogFile(
        data: Data,
        agent: AIAgentKind,
        fileURL: URL,
        fallbackDate: Date,
        timestampParser: UsageTimestampParser
    ) -> [ParsedUsageEvent] {
        switch agent {
        case .claudeCode:
            return parseClaudeCodeJSONL(
                data: data,
                fileURL: fileURL,
                fallbackDate: fallbackDate,
                timestampParser: timestampParser
            )
        case .codex:
            return parseCodexJSONL(
                data: data,
                fileURL: fileURL,
                fallbackDate: fallbackDate,
                timestampParser: timestampParser
            )
        case .geminiCLI:
            return parseGeminiLog(
                data: data,
                fileURL: fileURL,
                fallbackDate: fallbackDate,
                timestampParser: timestampParser
            )
        case .copilot:
            return parseCopilotLog(
                data: data,
                fileURL: fileURL,
                fallbackDate: fallbackDate,
                timestampParser: timestampParser
            )
        case .openCode:
            return parseOpenCodeLog(
                data: data,
                fileURL: fileURL,
                fallbackDate: fallbackDate,
                timestampParser: timestampParser
            )
        case .cursor, .antigravity:
            return []
        }
    }

    private nonisolated static func fallbackProjectName(for fileURL: URL) -> String {
        inferProjectName(fromDirectoryName: fileURL.deletingLastPathComponent().lastPathComponent)
    }

    private nonisolated static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0B || byte == 0x0C
    }

    private nonisolated static func forEachJSONLObject(
        in data: Data,
        _ body: ([String: Any]) -> Void
    ) {
        guard !data.isEmpty else { return }

        let baseIndex = data.startIndex
        data.withUnsafeBytes { rawBuffer in
            let count = rawBuffer.count
            guard count > 0 else { return }

            var scanIndex = 0
            // Strip optional UTF-8 BOM (0xEF, 0xBB, 0xBF) at the start of the buffer.
            if count >= 3, rawBuffer[0] == 0xEF, rawBuffer[1] == 0xBB, rawBuffer[2] == 0xBF {
                scanIndex = 3
            }

            let lf: UInt8 = 0x0A
            let cr: UInt8 = 0x0D
            let openBrace: UInt8 = 0x7B

            while scanIndex < count {
                var lineEnd = scanIndex
                while lineEnd < count {
                    let byte = rawBuffer[lineEnd]
                    if byte == lf || byte == cr {
                        break
                    }
                    lineEnd += 1
                }

                var trimStart = scanIndex
                while trimStart < lineEnd && isASCIIWhitespace(rawBuffer[trimStart]) {
                    trimStart += 1
                }

                if trimStart < lineEnd && rawBuffer[trimStart] == openBrace {
                    var trimEnd = lineEnd
                    while trimEnd > trimStart && isASCIIWhitespace(rawBuffer[trimEnd - 1]) {
                        trimEnd -= 1
                    }

                    let lineSlice = data[(baseIndex + trimStart)..<(baseIndex + trimEnd)]
                    autoreleasepool {
                        if let obj = try? JSONSerialization.jsonObject(with: lineSlice) as? [String: Any] {
                            body(obj)
                        }
                    }
                }

                scanIndex = lineEnd
                while scanIndex < count && (rawBuffer[scanIndex] == lf || rawBuffer[scanIndex] == cr) {
                    scanIndex += 1
                }
            }
        }
    }

    private nonisolated static func makeUsageEvent(
        agent: AIAgentKind,
        timestamp: Date,
        model: String,
        project: String,
        inputTokens: Int64,
        outputTokens: Int64,
        cacheReadTokens: Int64,
        cacheWriteTokens: Int64 = 0
    ) -> ParsedUsageEvent? {
        guard inputTokens + outputTokens + cacheReadTokens + cacheWriteTokens > 0 else {
            return nil
        }
        return ParsedUsageEvent(
            agent: agent,
            timestamp: timestamp,
            model: model,
            project: project,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cacheReadTokens: cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens
        )
    }

    private nonisolated static func parseClaudeCodeJSONL(
        data: Data,
        fileURL: URL,
        fallbackDate: Date,
        timestampParser: UsageTimestampParser
    ) -> [ParsedUsageEvent] {
        let fallbackProject = fallbackProjectName(for: fileURL)
        var events: [ParsedUsageEvent] = []

        forEachJSONLObject(in: data) { obj in
            let message = obj["message"] as? [String: Any]
            let usage = (message?["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any])
            guard let usage else { return }

            let input = int64Value(usage["input_tokens"])
            let output = int64Value(usage["output_tokens"])
            let cacheRead = int64Value(usage["cache_read_input_tokens"])
            let cacheWrite = int64Value(usage["cache_creation_input_tokens"])
            let model = normalizedModelName(
                (message?["model"] as? String) ?? (obj["model"] as? String) ?? "claude-sonnet-4"
            )
            let project = projectName(fromCWD: obj["cwd"] as? String, fallback: fallbackProject)
            let ts = timestampParser.parse(obj["timestamp"] ?? message?["timestamp"]) ?? fallbackDate

            if let event = makeUsageEvent(
                agent: .claudeCode,
                timestamp: ts,
                model: model,
                project: project,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite
            ) {
                events.append(event)
            }
        }
        return events
    }

    private nonisolated static func parseCodexJSONL(
        data: Data,
        fileURL: URL,
        fallbackDate: Date,
        timestampParser: UsageTimestampParser
    ) -> [ParsedUsageEvent] {
        var currentModel = "codex-mini"
        var currentProject = fallbackProjectName(for: fileURL)
        var events: [ParsedUsageEvent] = []

        forEachJSONLObject(in: data) { obj in
            let payload = (obj["payload"] as? [String: Any]) ?? obj
            if let cwd = (payload["cwd"] as? String) ?? (obj["cwd"] as? String), !cwd.isEmpty {
                currentProject = projectName(fromCWD: cwd, fallback: currentProject)
            }
            if let model = (payload["model"] as? String) ?? (obj["model"] as? String), !model.isEmpty {
                currentModel = normalizedModelName(model)
            }

            let info = payload["info"] as? [String: Any]
            let usage =
                (info?["last_token_usage"] as? [String: Any])
                ?? (info?["total_token_usage"] as? [String: Any])
                ?? (payload["usage"] as? [String: Any])
                ?? (obj["usage"] as? [String: Any])
            guard let usage else { return }

            let input = int64Value(usage["input_tokens"])
            let output = int64Value(usage["output_tokens"]) + int64Value(usage["reasoning_output_tokens"])
            let cacheRead = int64Value(usage["cached_input_tokens"] ?? usage["cache_read_input_tokens"])
            let cacheWrite = int64Value(usage["cache_creation_input_tokens"])
            let ts = timestampParser.parse(obj["timestamp"] ?? payload["timestamp"]) ?? fallbackDate

            if let event = makeUsageEvent(
                agent: .codex,
                timestamp: ts,
                model: currentModel,
                project: currentProject,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite
            ) {
                events.append(event)
            }
        }
        return events
    }

    private nonisolated static func parseGeminiLog(
        data: Data,
        fileURL: URL,
        fallbackDate: Date,
        timestampParser: UsageTimestampParser
    ) -> [ParsedUsageEvent] {
        let fallbackProject = fallbackProjectName(for: fileURL)
        var events: [ParsedUsageEvent] = []

        func parseGeminiObject(
            _ obj: [String: Any],
            defaultModel: String,
            project: String,
            fallbackTimestampRaw: Any? = nil
        ) -> ParsedUsageEvent? {
            guard let tokens = (obj["tokens"] as? [String: Any]) ?? (obj["usage"] as? [String: Any]) else {
                return nil
            }
            let input = int64Value(tokens["input"] ?? tokens["input_tokens"] ?? tokens["promptTokenCount"])
            let output =
                int64Value(tokens["output"] ?? tokens["output_tokens"] ?? tokens["candidatesTokenCount"])
                + int64Value(tokens["thoughts"] ?? tokens["thoughtsTokenCount"])
            let cacheRead = int64Value(tokens["cached"] ?? tokens["cachedContentTokenCount"])
            let model = normalizedModelName((obj["model"] as? String) ?? defaultModel)
            let ts = timestampParser.parse(obj["timestamp"] ?? fallbackTimestampRaw) ?? fallbackDate
            return makeUsageEvent(
                agent: .geminiCLI,
                timestamp: ts,
                model: model,
                project: project,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead
            )
        }

        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let project = projectName(
                fromCWD: (root["cwd"] as? String) ?? (root["projectPath"] as? String) ?? (root["project"] as? String),
                fallback: fallbackProject
            )
            let rootModel = (root["model"] as? String) ?? "gemini-2.5-pro"
            let rootTimestamp = root["lastUpdated"] ?? root["startTime"]
            if let messages = root["messages"] as? [[String: Any]] {
                for msg in messages {
                    if let event = parseGeminiObject(
                        msg,
                        defaultModel: rootModel,
                        project: project,
                        fallbackTimestampRaw: rootTimestamp
                    ) {
                        events.append(event)
                    }
                }
            }
            return events
        }

        forEachJSONLObject(in: data) { obj in
            let project = projectName(fromCWD: obj["cwd"] as? String, fallback: fallbackProject)
            if let event = parseGeminiObject(obj, defaultModel: "gemini-2.5-pro", project: project) {
                events.append(event)
            }
        }
        return events
    }

    private nonisolated static func parseCopilotLog(
        data: Data,
        fileURL: URL,
        fallbackDate: Date,
        timestampParser: UsageTimestampParser
    ) -> [ParsedUsageEvent] {
        let fallbackProject = fallbackProjectName(for: fileURL)
        var events: [ParsedUsageEvent] = []

        forEachJSONLObject(in: data) { obj in
            let nestedData = obj["data"] as? [String: Any]
            let usage = (nestedData?["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any])
            guard let usage else { return }

            let input = int64Value(usage["inputTokens"] ?? usage["input_tokens"] ?? usage["prompt_tokens"])
            let output = int64Value(usage["outputTokens"] ?? usage["output_tokens"] ?? usage["completion_tokens"])
            let cacheRead = int64Value(usage["cacheReadTokens"] ?? usage["cache_read_tokens"])
            let cacheWrite = int64Value(usage["cacheWriteTokens"] ?? usage["cache_write_tokens"])
            let model = normalizedModelName(
                (nestedData?["model"] as? String) ?? (obj["model"] as? String) ?? "gpt-4.1"
            )
            let project = projectName(
                fromCWD: (nestedData?["cwd"] as? String) ?? (obj["cwd"] as? String),
                fallback: fallbackProject
            )
            let ts = timestampParser.parse(obj["timestamp"] ?? nestedData?["timestamp"]) ?? fallbackDate

            if let event = makeUsageEvent(
                agent: .copilot,
                timestamp: ts,
                model: model,
                project: project,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite
            ) {
                events.append(event)
            }
        }
        return events
    }

    private nonisolated static func parseOpenCodeLog(
        data: Data,
        fileURL: URL,
        fallbackDate: Date,
        timestampParser: UsageTimestampParser
    ) -> [ParsedUsageEvent] {
        let fallbackProject = fallbackProjectName(for: fileURL)
        var events: [ParsedUsageEvent] = []

        func parseSingleObject(_ obj: [String: Any]) {
            guard let tokens = (obj["tokens"] as? [String: Any]) ?? (obj["usage"] as? [String: Any]) else {
                return
            }
            let cacheDict = tokens["cache"] as? [String: Any]
            let input = int64Value(tokens["input"] ?? tokens["input_tokens"])
            let output = int64Value(tokens["output"] ?? tokens["output_tokens"]) + int64Value(tokens["reasoning"])
            let cacheRead = int64Value(cacheDict?["read"] ?? tokens["cacheRead"] ?? tokens["cache_read_tokens"])
            let cacheWrite = int64Value(cacheDict?["write"] ?? tokens["cacheWrite"] ?? tokens["cache_write_tokens"])
            let model = normalizedModelName(
                (obj["modelID"] as? String) ?? (obj["model"] as? String) ?? "claude-sonnet-4"
            )
            let pathDict = obj["path"] as? [String: Any]
            let project = projectName(
                fromCWD: (pathDict?["cwd"] as? String) ?? (pathDict?["root"] as? String) ?? (obj["cwd"] as? String),
                fallback: fallbackProject
            )
            let timeDict = obj["time"] as? [String: Any]
            let ts =
                timestampParser.parse(timeDict?["created"] ?? obj["created"] ?? obj["timestamp"] ?? obj["createdAt"])
                ?? fallbackDate

            if let event = makeUsageEvent(
                agent: .openCode,
                timestamp: ts,
                model: model,
                project: project,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite
            ) {
                events.append(event)
            }
        }

        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            parseSingleObject(root)
            return events
        }

        forEachJSONLObject(in: data, parseSingleObject)
        return events
    }

    // MARK: - Formatting & Value Helpers

    private nonisolated static func int64Value(_ raw: Any?) -> Int64 {
        if let intVal = raw as? Int64 { return max(0, intVal) }
        if let intVal = raw as? Int { return max(0, Int64(intVal)) }
        if let numVal = raw as? NSNumber { return max(0, numVal.int64Value) }
        if let strVal = raw as? String, let parsed = Int64(strVal) { return max(0, parsed) }
        return 0
    }

    private nonisolated static func formatDayKey(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let year = comps.year ?? 1970
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private nonisolated static func normalizedModelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "unknown" }
        if let slash = trimmed.lastIndex(of: "/") {
            let suffix = String(trimmed[trimmed.index(after: slash)...])
            if !suffix.isEmpty { return suffix }
        }
        return trimmed
    }

    private nonisolated static func projectName(fromCWD cwd: String?, fallback: String) -> String {
        guard let cwd, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fallback
        }
        let cleaned = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = URL(fileURLWithPath: cleaned).lastPathComponent
        return name.isEmpty ? fallback : name
    }

    private nonisolated static func inferProjectName(fromDirectoryName dirName: String) -> String {
        let cleaned = dirName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Workspace" }
        if cleaned.hasPrefix("-") {
            let parts = cleaned.split(separator: "-").map(String.init)
            if let last = parts.last, !last.isEmpty {
                return last
            }
        }
        return cleaned
    }
}
