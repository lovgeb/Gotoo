import Foundation
import os

public enum CommandMemorySource: String, Codable, Sendable {
    case gotoo
    case zshHistory
    case bashHistory
    case fishHistory
}

public struct TerminalCommandRecord: Codable, Equatable, Sendable {
    public var command: String
    public var scopeKey: String
    public var count: Int
    public var lastUsedAt: Date
    public var source: CommandMemorySource
    public var lastExitCode: Int?
    public var failureCount: Int

    public init(
        command: String,
        scopeKey: String,
        count: Int = 1,
        lastUsedAt: Date = Date(),
        source: CommandMemorySource = .gotoo,
        lastExitCode: Int? = nil,
        failureCount: Int = 0
    ) {
        self.command = command
        self.scopeKey = scopeKey
        self.count = count
        self.lastUsedAt = lastUsedAt
        self.source = source
        self.lastExitCode = lastExitCode
        self.failureCount = failureCount
    }

    private enum CodingKeys: String, CodingKey {
        case command, scopeKey, count, lastUsedAt, source, lastExitCode, failureCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = try c.decode(String.self, forKey: .command)
        scopeKey = try c.decode(String.self, forKey: .scopeKey)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt) ?? Date()
        source = try c.decodeIfPresent(CommandMemorySource.self, forKey: .source) ?? .gotoo
        lastExitCode = try c.decodeIfPresent(Int.self, forKey: .lastExitCode)
        failureCount = try c.decodeIfPresent(Int.self, forKey: .failureCount) ?? 0
    }
}

public struct TerminalCommandSuggestion: Equatable, Sendable {
    public let command: String
    public let ghostSuffix: String
    public let score: Double
    public let count: Int
    public let lastUsedAt: Date
    public let scopeMatched: Bool
    public let source: CommandMemorySource
    public let matchedRanges: [Range<String.Index>]
}

private struct ImportedFileStamp: Codable, Equatable, Sendable {
    let path: String
    let modifiedMs: Int64?
    let size: UInt64

    init(path: String, modified: Date?, size: UInt64) {
        self.path = path
        self.modifiedMs = modified.map { Int64(($0.timeIntervalSince1970 * 1000.0).rounded()) }
        self.size = size
    }
}

private struct PersistedCommandMemoryPayload: Codable {
    var version: Int = 1
    var records: [TerminalCommandRecord]
    var importedStamps: [String: ImportedFileStamp]?

    private enum CodingKeys: String, CodingKey {
        case version, records, importedStamps
    }

    init(version: Int = 1, records: [TerminalCommandRecord], importedStamps: [String: ImportedFileStamp]? = nil) {
        self.version = version
        self.records = records
        self.importedStamps = importedStamps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        records = try c.decodeIfPresent([TerminalCommandRecord].self, forKey: .records) ?? []
        importedStamps = try c.decodeIfPresent([String: ImportedFileStamp].self, forKey: .importedStamps)
    }
}

/// 终端命令记忆库：本地 frecency 持久化 + 只读 Shell 历史冷启动导入 + 敏感命令过滤。
public final class TerminalCommandMemoryStore: Sendable {

    public static let shared = TerminalCommandMemoryStore()

    private struct RecordKey: Hashable, Sendable {
        let command: String
        let scopeKey: String
    }

    private struct State {
        var records: [RecordKey: TerminalCommandRecord] = [:]
        var importedStamps: [String: ImportedFileStamp] = [:]
        var hasLoadedDisk = false
        var pendingSaveWork: DispatchWorkItem?
    }

    private let storageURL: URL
    private let maxRecords: Int
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let ioQueue = DispatchQueue(label: "com.gotoo.terminal.memory.io", qos: .utility)

    public init(storageURL: URL? = nil, maxRecords: Int = 4000) {
        self.storageURL = storageURL ?? SettingsStore.defaultDirectory.appendingPathComponent("terminal-command-memory.json")
        self.maxRecords = max(100, maxRecords)
    }

    public var recordCount: Int {
        state.withLockUnchecked { $0.records.count }
    }

    // MARK: - 敏感命令过滤

    private static let sensitiveRegexes: [NSRegularExpression] = {
        let patterns = [
            #"(?i)\b(password|passwd|secret|token|api_?key|access_?token|auth_?token|private_?key|aws_secret|pgpassword)\s*="#,
            #"(?i)\b[a-z0-9_]*_(?:api_?key|token|secret|password|passwd|access_key)\s*=\s*\S+"#,
            #"(?i)\bexport\s+[a-z0-9_]*(key|token|secret|pass|pwd)\s*="#,
            #"(?i)\bbearer\s+[a-z0-9._\-]{8,}"#,
            #"(?i)\b(?:authorization|x-api-key|x-auth-token):\s*\S+"#,
            #"(?i)\b(?:https?|postgres(?:ql)?|mysql|mariadb|redis|mongodb(?:\+srv)?|amqp)://[^/\s:@]*:[^/\s@]+@"#,
            #"(?i)\bmysql\b[^\n]*\s-p\S+"#,
            #"(?i)\bsshpass\b[^\n]*\s(?:-p\s*\S+|-e\b)"#,
            #"(?i)\bcurl\b[^\n]*\s(?:-u\s*\S+|--user(?:=|\s+)\S+)"#,
            #"\bgh[pousr]_[A-Za-z0-9_]{16,}\b"#,
            #"\bgithub_pat_[A-Za-z0-9_]{16,}\b"#,
            #"\btskey-(?:auth|api|client)-[A-Za-z0-9\-_]{8,}\b"#,
            #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#,
            #"\bsk-[A-Za-z0-9\-_]{16,}\b"#,
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    public static func shouldRemember(rawCommand: String) -> Bool {
        // 遵守 shell HIST_IGNORE_SPACE 惯例：以空白开头的命令不记忆
        guard let first = rawCommand.first, !first.isWhitespace else { return false }
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 && trimmed.count <= 1024 else { return false }
        guard !trimmed.contains(where: { $0.isNewline || $0 == "\0" }) else { return false }

        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        for regex in sensitiveRegexes {
            if regex.firstMatch(in: trimmed, options: [], range: nsRange) != nil {
                return false
            }
        }
        return true
    }

    // MARK: - Shell 历史只读解析

    /// 解析 `~/.zsh_history`（支持 extended_history `: <ts>:<elapsed>;<cmd>`、反斜杠续行与 metafy `0x83` 解码）。
    public static func parseZshHistory(data: Data) -> [(command: String, timestamp: Date?)] {
        let unmeta = decodeZshMetafy(data)
        guard let text = String(data: unmeta, encoding: .utf8) ?? String(data: unmeta, encoding: .isoLatin1) else {
            return []
        }

        var entries: [(String, Date?)] = []
        var buffer = ""
        var currentTimestamp: Date?

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = String(rawLine)
            if buffer.isEmpty {
                if let parsed = parseZshExtendedPrefix(line) {
                    currentTimestamp = parsed.timestamp
                    if parsed.command.hasSuffix("\\") {
                        buffer = String(parsed.command.dropLast()) + " "
                    } else {
                        let cmd = parsed.command.trimmingCharacters(in: .whitespaces)
                        if !cmd.isEmpty { entries.append((cmd, currentTimestamp)) }
                        currentTimestamp = nil
                    }
                } else {
                    if line.hasSuffix("\\") {
                        buffer = String(line.dropLast()) + " "
                        currentTimestamp = nil
                    } else {
                        let cmd = line.trimmingCharacters(in: .whitespaces)
                        if !cmd.isEmpty { entries.append((cmd, nil)) }
                    }
                }
            } else {
                if line.hasSuffix("\\") {
                    buffer += String(line.dropLast()) + " "
                } else {
                    buffer += line
                    let cmd = buffer.trimmingCharacters(in: .whitespaces)
                    if !cmd.isEmpty { entries.append((cmd, currentTimestamp)) }
                    buffer = ""
                    currentTimestamp = nil
                }
            }
        }
        if !buffer.isEmpty {
            let cmd = buffer.trimmingCharacters(in: .whitespaces)
            if !cmd.isEmpty { entries.append((cmd, currentTimestamp)) }
        }
        return entries
    }

    private static func decodeZshMetafy(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        var i = data.startIndex
        while i < data.endIndex {
            let b = data[i]
            if b == 0x83 {
                let next = data.index(after: i)
                if next < data.endIndex {
                    out.append(data[next] ^ 0x20)
                    i = data.index(after: next)
                    continue
                }
            }
            out.append(b)
            i = data.index(after: i)
        }
        return out
    }

    private static func parseZshExtendedPrefix(_ line: String) -> (timestamp: Date?, command: String)? {
        guard line.hasPrefix(": ") else { return nil }
        let afterPrefix = line.dropFirst(2)
        guard let semiIdx = afterPrefix.firstIndex(of: ";") else { return nil }
        let metaPart = afterPrefix[..<semiIdx]
        let colonIdx = metaPart.firstIndex(of: ":")
        let tsPart = colonIdx.map { metaPart[..<$0] } ?? metaPart
        let tsStr = tsPart.trimmingCharacters(in: .whitespaces)
        guard let tsVal = TimeInterval(tsStr), tsVal > 0 else { return nil }
        let cmd = String(afterPrefix[afterPrefix.index(after: semiIdx)...])
        return (Date(timeIntervalSince1970: tsVal), cmd)
    }

    /// 解析 `~/.bash_history`（支持 `#<unix_ts>` 行）。
    public static func parseBashHistory(text: String) -> [(command: String, timestamp: Date?)] {
        var entries: [(String, Date?)] = []
        var pendingTS: Date?
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = String(rawLine)
            if line.hasPrefix("#") {
                let tsStr = line.dropFirst().trimmingCharacters(in: .whitespaces)
                if let val = TimeInterval(tsStr), val > 946_684_800 {
                    pendingTS = Date(timeIntervalSince1970: val)
                    continue
                }
            }
            let cmd = line.trimmingCharacters(in: .whitespaces)
            if !cmd.isEmpty {
                entries.append((cmd, pendingTS))
            }
            pendingTS = nil
        }
        return entries
    }

    /// 解析 `~/.local/share/fish/fish_history`。
    public static func parseFishHistory(text: String) -> [(command: String, timestamp: Date?)] {
        var entries: [(String, Date?)] = []
        var currentCmd: String?
        var currentTS: Date?

        func flush() {
            if let cmd = currentCmd?.trimmingCharacters(in: .whitespaces), !cmd.isEmpty {
                entries.append((cmd, currentTS))
            }
            currentCmd = nil
            currentTS = nil
        }

        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = String(rawLine)
            if line.hasPrefix("- cmd: ") {
                flush()
                let raw = String(line.dropFirst(7))
                currentCmd =
                    raw
                    .replacingOccurrences(of: "\\n", with: " ")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            } else {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("when: "),
                    let val = TimeInterval(trimmed.dropFirst(6).trimmingCharacters(in: .whitespaces)),
                    val > 0
                {
                    currentTS = Date(timeIntervalSince1970: val)
                }
            }
        }
        flush()
        return entries
    }

    // MARK: - 加载、导入与写入

    public func loadAsync(importShellHistory: Bool, completion: (@Sendable () -> Void)? = nil) {
        ioQueue.async { [weak self] in
            self?.loadSynchronously(importShellHistory: importShellHistory)
            completion?()
        }
    }

    public func loadSynchronously(importShellHistory: Bool, shellHistoryDirectory: URL? = nil) {
        let needsDiskLoad = state.withLockUnchecked { !$0.hasLoadedDisk }
        if needsDiskLoad, let data = try? Data(contentsOf: storageURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let payload = try? decoder.decode(PersistedCommandMemoryPayload.self, from: data) {
                state.withLockUnchecked { state in
                    if let stamps = payload.importedStamps {
                        for (path, stamp) in stamps where state.importedStamps[path] == nil {
                            state.importedStamps[path] = stamp
                        }
                    }
                    for rec in payload.records {
                        let key = RecordKey(command: rec.command, scopeKey: rec.scopeKey)
                        if let existing = state.records[key] {
                            let newerIsIncoming = rec.lastUsedAt >= existing.lastUsedAt
                            state.records[key] = TerminalCommandRecord(
                                command: rec.command,
                                scopeKey: rec.scopeKey,
                                count: max(existing.count, rec.count),
                                lastUsedAt: max(existing.lastUsedAt, rec.lastUsedAt),
                                source: existing.source == .gotoo ? .gotoo : rec.source,
                                lastExitCode: newerIsIncoming ? rec.lastExitCode : existing.lastExitCode,
                                failureCount: max(existing.failureCount, rec.failureCount)
                            )
                        } else {
                            state.records[key] = rec
                        }
                    }
                    state.hasLoadedDisk = true
                }
            } else {
                state.withLockUnchecked { $0.hasLoadedDisk = true }
            }
        } else {
            state.withLockUnchecked { $0.hasLoadedDisk = true }
        }

        if importShellHistory {
            importStandardShellHistories(baseHomeDirectory: shellHistoryDirectory)
        }
    }

    public func importStandardShellHistories(baseHomeDirectory: URL? = nil) {
        let home = baseHomeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
        let candidates: [(URL, CommandMemorySource)] = [
            (home.appendingPathComponent(".zsh_history"), .zshHistory),
            (home.appendingPathComponent(".bash_history"), .bashHistory),
            (home.appendingPathComponent(".local/share/fish/fish_history"), .fishHistory),
        ]
        for (url, source) in candidates {
            importShellHistoryFileIfChanged(at: url, source: source)
        }
    }

    private func importShellHistoryFileIfChanged(at url: URL, source: CommandMemorySource) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
            let attrs = try? fm.attributesOfItem(atPath: url.path)
        else { return }
        let mod = attrs[.modificationDate] as? Date
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let stamp = ImportedFileStamp(path: url.path, modified: mod, size: size)

        let unchanged = state.withLockUnchecked { $0.importedStamps[url.path] == stamp }
        guard !unchanged, let data = try? Data(contentsOf: url) else { return }

        let parsed: [(command: String, timestamp: Date?)]
        switch source {
        case .zshHistory:
            parsed = Self.parseZshHistory(data: data)
        case .bashHistory:
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            parsed = Self.parseBashHistory(text: text)
        case .fishHistory:
            let text = String(data: data, encoding: .utf8) ?? ""
            parsed = Self.parseFishHistory(text: text)
        case .gotoo:
            parsed = []
        }

        let fallbackDate = mod ?? Date()
        let recentSlice = parsed.suffix(3000)

        struct SliceAgg {
            var count: Int
            var latestDate: Date
        }
        var aggregated: [String: SliceAgg] = [:]
        for (rawCmd, ts) in recentSlice {
            guard Self.shouldRemember(rawCommand: rawCmd) else { continue }
            let cmd = rawCmd.trimmingCharacters(in: .whitespacesAndNewlines)
            let date = ts ?? fallbackDate
            if var agg = aggregated[cmd] {
                agg.count = min(agg.count + 1, 9999)
                if date > agg.latestDate { agg.latestDate = date }
                aggregated[cmd] = agg
            } else {
                aggregated[cmd] = SliceAgg(count: 1, latestDate: date)
            }
        }

        state.withLockUnchecked { state in
            state.importedStamps[url.path] = stamp
            for (cmd, agg) in aggregated {
                let key = RecordKey(command: cmd, scopeKey: "global")
                if var existing = state.records[key] {
                    existing.count = min(max(existing.count, agg.count), 9999)
                    if agg.latestDate > existing.lastUsedAt { existing.lastUsedAt = agg.latestDate }
                    state.records[key] = existing
                } else {
                    state.records[key] = TerminalCommandRecord(
                        command: cmd,
                        scopeKey: "global",
                        count: agg.count,
                        lastUsedAt: agg.latestDate,
                        source: source
                    )
                }
            }
            trimIfNeededLocked(&state)
        }
        scheduleSave()
    }

    public func record(command rawCommand: String, scopeKey: String, exitCode: Int? = nil, now: Date = Date()) {
        guard Self.shouldRemember(rawCommand: rawCommand) else { return }
        let cmd = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScope = scopeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "global" : scopeKey

        state.withLockUnchecked { state in
            let key = RecordKey(command: cmd, scopeKey: cleanScope)
            if var existing = state.records[key] {
                existing.count += 1
                existing.lastUsedAt = now
                existing.source = .gotoo
                Self.applyExitCode(exitCode, to: &existing)
                state.records[key] = existing
            } else {
                var fresh = TerminalCommandRecord(
                    command: cmd,
                    scopeKey: cleanScope,
                    count: 1,
                    lastUsedAt: now,
                    source: .gotoo
                )
                Self.applyExitCode(exitCode, to: &fresh)
                state.records[key] = fresh
            }
            trimIfNeededLocked(&state)
        }
        scheduleSave()
    }

    public func updateLastCommandExitCode(command rawCommand: String, scopeKey: String, exitCode: Int) {
        let cmd = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        guard exitCode != 130 && exitCode != 143 else { return }
        let cleanScope = scopeKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "global" : scopeKey

        let updated = state.withLockUnchecked { state -> Bool in
            let key = RecordKey(command: cmd, scopeKey: cleanScope)
            guard var existing = state.records[key] else { return false }
            Self.applyExitCode(exitCode, to: &existing)
            state.records[key] = existing
            return true
        }
        if updated {
            scheduleSave()
        }
    }

    private static func applyExitCode(_ exitCode: Int?, to record: inout TerminalCommandRecord) {
        guard let code = exitCode else { return }
        if code == 130 || code == 143 {
            return
        }
        if code == 0 {
            record.lastExitCode = 0
        } else {
            record.lastExitCode = code
            record.failureCount += 1
        }
    }

    public func delete(command: String, scopeKey: String? = nil) {
        state.withLockUnchecked { state in
            if let scopeKey {
                state.records.removeValue(forKey: RecordKey(command: command, scopeKey: scopeKey))
            } else {
                state.records = state.records.filter { $0.key.command != command }
            }
        }
        scheduleSave()
    }

    public func clearAll() {
        state.withLockUnchecked { state in
            state.records.removeAll()
            state.importedStamps.removeAll()
        }
        saveSynchronously()
    }

    public func saveSynchronously() {
        let (snapshot, stampsSnapshot) = state.withLockUnchecked { state -> ([TerminalCommandRecord], [String: ImportedFileStamp]) in
            (Array(state.records.values), state.importedStamps)
        }
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let payload = PersistedCommandMemoryPayload(
                records: snapshot,
                importedStamps: stampsSnapshot.isEmpty ? nil : stampsSnapshot
            )
            let data = try encoder.encode(payload)
            try data.write(to: storageURL, options: .atomic)
        } catch {
            // 忽略后台缓存写盘错误，不影响终端交互
        }
    }

    private func scheduleSave() {
        let work = DispatchWorkItem { [weak self] in
            self?.saveSynchronously()
        }
        state.withLockUnchecked { state in
            state.pendingSaveWork?.cancel()
            state.pendingSaveWork = work
        }
        ioQueue.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func trimIfNeededLocked(_ state: inout State) {
        guard state.records.count > maxRecords else { return }
        let now = Date()
        let sorted = state.records.sorted { lhs, rhs in
            Self.frecencyScore(for: lhs.value, targetScope: "", now: now) > Self.frecencyScore(for: rhs.value, targetScope: "", now: now)
        }
        var kept: [RecordKey: TerminalCommandRecord] = [:]
        kept.reserveCapacity(maxRecords)
        for (k, v) in sorted.prefix(maxRecords) {
            kept[k] = v
        }
        state.records = kept
    }

    // MARK: - 补全与检索

    public func prefixSuggestions(
        for input: String,
        scopeKey: String,
        limit: Int = 5,
        now: Date = Date()
    ) -> [TerminalCommandSuggestion] {
        guard !input.isEmpty, !input.hasPrefix(" "), !input.contains("\n") else { return [] }
        let snapshot = state.withLockUnchecked { Array($0.records.values) }
        guard !snapshot.isEmpty else { return [] }

        let lowerInput = input.lowercased()
        var bestByCommand: [String: TerminalCommandSuggestion] = [:]

        for rec in snapshot {
            guard rec.command.count > input.count else { continue }
            let exactCase = rec.command.hasPrefix(input)
            let ciCase = exactCase || rec.command.lowercased().hasPrefix(lowerInput)
            guard ciCase else { continue }

            let suffixStart = rec.command.index(rec.command.startIndex, offsetBy: input.count)
            let ghostSuffix = String(rec.command[suffixStart...])
            guard !ghostSuffix.isEmpty else { continue }

            let base = Self.frecencyScore(for: rec, targetScope: scopeKey, now: now)
            let caseBonus = exactCase ? 24.0 : 0.0
            let lengthBias = max(0.0, 6.0 - Double(rec.command.count) * 0.04)
            let total = base + caseBonus + lengthBias
            let scopeMatched = !scopeKey.isEmpty && rec.scopeKey == scopeKey
            let matchedRange = rec.command.startIndex..<suffixStart

            let candidate = TerminalCommandSuggestion(
                command: rec.command,
                ghostSuffix: ghostSuffix,
                score: total,
                count: rec.count,
                lastUsedAt: rec.lastUsedAt,
                scopeMatched: scopeMatched,
                source: rec.source,
                matchedRanges: [matchedRange]
            )
            if let existing = bestByCommand[rec.command] {
                if candidate.score > existing.score {
                    bestByCommand[rec.command] = candidate
                }
            } else {
                bestByCommand[rec.command] = candidate
            }
        }

        return bestByCommand.values
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.001 { return lhs.score > rhs.score }
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            .prefix(max(1, limit))
            .map { $0 }
    }

    public func fuzzySearch(
        query: String,
        scopeKey: String?,
        limit: Int = 30,
        now: Date = Date()
    ) -> [TerminalCommandSuggestion] {
        let snapshot = state.withLockUnchecked { Array($0.records.values) }
        guard !snapshot.isEmpty else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        var bestByCommand: [String: TerminalCommandSuggestion] = [:]

        for rec in snapshot {
            if let scopeKey, !scopeKey.isEmpty, rec.scopeKey != scopeKey {
                continue
            }

            let targetScope = scopeKey ?? ""
            let base = Self.frecencyScore(for: rec, targetScope: targetScope, now: now)
            let matchScore: Double
            let ranges: [Range<String.Index>]

            if tokens.isEmpty {
                matchScore = 0
                ranges = []
            } else {
                var totalTokenScore = 0.0
                var allMatched = true
                var collectedRanges: [Range<String.Index>] = []
                for token in tokens {
                    if let hit = Self.fuzzyMatchScore(token: token, in: rec.command) {
                        totalTokenScore += hit.score
                        collectedRanges.append(contentsOf: hit.ranges)
                    } else {
                        allMatched = false
                        break
                    }
                }
                guard allMatched else { continue }
                matchScore = totalTokenScore
                ranges = collectedRanges
            }

            let candidate = TerminalCommandSuggestion(
                command: rec.command,
                ghostSuffix: "",
                score: base + matchScore,
                count: rec.count,
                lastUsedAt: rec.lastUsedAt,
                scopeMatched: scopeKey != nil && rec.scopeKey == scopeKey,
                source: rec.source,
                matchedRanges: ranges
            )

            if let existing = bestByCommand[rec.command] {
                if candidate.score > existing.score {
                    bestByCommand[rec.command] = candidate
                }
            } else {
                bestByCommand[rec.command] = candidate
            }
        }

        return bestByCommand.values
            .sorted { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.001 { return lhs.score > rhs.score }
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            .prefix(max(1, limit))
            .map { $0 }
    }

    private static func frecencyScore(for rec: TerminalCommandRecord, targetScope: String, now: Date) -> Double {
        let freqScore = log2(Double(max(1, rec.count)) + 1.0) * 18.0

        let age = max(0, now.timeIntervalSince(rec.lastUsedAt))
        let recencyScore: Double
        if age <= 3600 {
            recencyScore = 45.0
        } else if age <= 86_400 {
            recencyScore = 30.0
        } else if age <= 86_400 * 7 {
            recencyScore = 18.0
        } else if age <= 86_400 * 30 {
            recencyScore = 8.0
        } else {
            recencyScore = 2.0
        }

        let scopeBonus: Double
        if !targetScope.isEmpty {
            if rec.scopeKey == targetScope {
                scopeBonus = 65.0
            } else if sharesParentHierarchy(rec.scopeKey, targetScope) {
                scopeBonus = 25.0
            } else {
                scopeBonus = 0.0
            }
        } else {
            scopeBonus = 0.0
        }

        let sourceBonus: Double = (rec.source == .gotoo) ? 16.0 : 0.0
        var failurePenalty = 0.0
        if let code = rec.lastExitCode, code != 0, code != 130, code != 143 {
            failurePenalty += 18.0 + Double(min(max(0, rec.failureCount - 1), 4)) * 3.0
            if code == 127 {
                failurePenalty += 16.0
            }
        }
        return freqScore + recencyScore + scopeBonus + sourceBonus - failurePenalty
    }

    private static func sharesParentHierarchy(_ a: String, _ b: String) -> Bool {
        if a.hasPrefix("local:") && b.hasPrefix("local:") {
            let rawA = String(a.dropFirst(6))
            let rawB = String(b.dropFirst(6))
            let pa = (rawA.count > 1 && rawA.hasSuffix("/")) ? String(rawA.dropLast()) : rawA
            let pb = (rawB.count > 1 && rawB.hasSuffix("/")) ? String(rawB.dropLast()) : rawB
            if pa == "/" { return pb.hasPrefix("/") && pb != "/" }
            if pb == "/" { return pa.hasPrefix("/") && pa != "/" }
            return pa.hasPrefix(pb + "/") || pb.hasPrefix(pa + "/")
        }
        if a.hasPrefix("ssh:") && b.hasPrefix("ssh:") {
            let hostA = extractSSHHost(from: a)
            let hostB = extractSSHHost(from: b)
            return hostA != nil && hostA == hostB
        }
        return false
    }

    private static func extractSSHHost(from scopeKey: String) -> String? {
        guard scopeKey.hasPrefix("ssh:") else { return nil }
        var rest = String(scopeKey.dropFirst(4))
        guard !rest.isEmpty else { return nil }
        if let colonIdx = rest.lastIndex(of: ":") {
            let portPart = rest[rest.index(after: colonIdx)...]
            let beforeColon = rest[..<colonIdx]
            if !beforeColon.isEmpty,
                !beforeColon.hasSuffix(":"),
                !portPart.isEmpty,
                portPart.allSatisfy(\.isASCII),
                portPart.allSatisfy(\.isNumber),
                let p = Int(portPart),
                (1...65535).contains(p)
            {
                rest = String(beforeColon)
            }
        }
        if rest.hasPrefix("[") && rest.hasSuffix("]") && rest.count >= 2 {
            rest = String(rest.dropFirst().dropLast())
        }
        return rest.isEmpty ? nil : rest
    }

    private static func fuzzyMatchScore(token: String, in text: String) -> (score: Double, ranges: [Range<String.Index>])? {
        if let range = text.range(of: token, options: [.caseInsensitive]) {
            let atStartBonus = (range.lowerBound == text.startIndex) ? 35.0 : 0.0
            let lengthRatio = Double(token.count) / Double(max(1, text.count)) * 20.0
            return (70.0 + atStartBonus + lengthRatio, [range])
        }

        let lowerToken = Array(token.lowercased())
        guard !lowerToken.isEmpty else { return nil }
        var tokenIdx = 0
        var matchedRanges: [Range<String.Index>] = []
        var prevMatchOffset: Int?
        var contiguousBonus = 0.0
        var offset = 0

        var idx = text.startIndex
        while idx < text.endIndex && tokenIdx < lowerToken.count {
            let ch = text[idx].lowercased().first
            if ch == lowerToken[tokenIdx] {
                let nextIdx = text.index(after: idx)
                matchedRanges.append(idx..<nextIdx)
                if let prev = prevMatchOffset, prev + 1 == offset {
                    contiguousBonus += 8.0
                }
                prevMatchOffset = offset
                tokenIdx += 1
            }
            offset += 1
            idx = text.index(after: idx)
        }

        guard tokenIdx == lowerToken.count else { return nil }
        return (28.0 + contiguousBonus, matchedRanges)
    }
}
