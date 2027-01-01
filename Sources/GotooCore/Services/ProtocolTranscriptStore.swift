import Foundation
import os

public extension Notification.Name {
    static let gotooProtocolTranscriptDidUpdate = Notification.Name("GotooProtocolTranscriptDidUpdate")
    static let gotooOpenProtocolTranscript = Notification.Name("GotooOpenProtocolTranscript")
}

public enum ProtocolTranscriptProtocol: String, CaseIterable, Codable, Sendable {
    case sftp
    case ssh
    case ftp
    case webdav
    case s3
    case cloud

    public var displayName: String {
        switch self {
        case .sftp: return "SFTP"
        case .ssh: return "SSH"
        case .ftp: return "FTP"
        case .webdav: return "WebDAV"
        case .s3: return "S3"
        case .cloud: return "Cloud"
        }
    }

    public var symbolName: String {
        switch self {
        case .sftp: return "lock.shield"
        case .ssh: return "terminal"
        case .ftp: return "arrow.up.arrow.down.circle"
        case .webdav: return "globe"
        case .s3: return "externaldrive.connected.to.line.below"
        case .cloud: return "icloud"
        }
    }
}

public enum ProtocolTranscriptDirection: String, Codable, Sendable {
    case command
    case response
    case status
    case error

    public var badgePrefix: String {
        switch self {
        case .command: return ">>>"
        case .response: return "<<<"
        case .status: return "---"
        case .error: return "!!!"
        }
    }
}

public struct ProtocolTranscriptEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let sequence: UInt64
    public let timestamp: Date
    public let protocolKind: ProtocolTranscriptProtocol
    public let direction: ProtocolTranscriptDirection
    public let host: String
    public let message: String

    public init(
        id: UUID = UUID(),
        sequence: UInt64,
        timestamp: Date = Date(),
        protocolKind: ProtocolTranscriptProtocol,
        direction: ProtocolTranscriptDirection,
        host: String,
        message: String
    ) {
        self.id = id
        self.sequence = sequence
        self.timestamp = timestamp
        self.protocolKind = protocolKind
        self.direction = direction
        self.host = host
        self.message = message
    }

    public func formattedLine(isoFormatter: ISO8601DateFormatter? = nil) -> String {
        let formatter = isoFormatter ?? ISO8601DateFormatter()
        let ts = formatter.string(from: timestamp)
        let hostPart = host.isEmpty ? "-" : host
        return "[\(ts)] [\(protocolKind.displayName)] [\(hostPart)] \(direction.badgePrefix) \(message)"
    }
}

/// Thread-safe, bounded ring-buffer store for live sanitized remote protocol transcripts.
public final class ProtocolTranscriptStore: Sendable {
    private struct State: Sendable {
        var ringBuffer: [ProtocolTranscriptEntry?]
        var headIndex: Int = 0
        var storedCount: Int = 0
        var nextSequence: UInt64 = 1
        var observers: [UUID: @Sendable (ProtocolTranscriptEntry?) -> Void] = [:]
    }

    public static let shared = ProtocolTranscriptStore()
    public static let defaultCapacity = 2_000

    public let capacity: Int

    private let state: OSAllocatedUnfairLock<State>

    public init(capacity: Int = ProtocolTranscriptStore.defaultCapacity) {
        let bounded = max(1, capacity)
        self.capacity = bounded
        self.state = OSAllocatedUnfairLock(
            initialState: State(ringBuffer: Array(repeating: nil, count: bounded))
        )
    }

    public var count: Int {
        state.withLock { $0.storedCount }
    }

    @discardableResult
    public func record(
        protocolKind: ProtocolTranscriptProtocol,
        direction: ProtocolTranscriptDirection,
        host: String,
        message: String,
        timestamp: Date = Date()
    ) -> ProtocolTranscriptEntry {
        let cleanHost = DiagnosticsService.sanitizeLogMessage(
            host.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let cleanMessage = DiagnosticsService.sanitizeLogMessage(
            message.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        let (entry, activeObservers) = state.withLock { state -> (ProtocolTranscriptEntry, [@Sendable (ProtocolTranscriptEntry?) -> Void]) in
            let item = ProtocolTranscriptEntry(
                sequence: state.nextSequence,
                timestamp: timestamp,
                protocolKind: protocolKind,
                direction: direction,
                host: cleanHost,
                message: cleanMessage
            )
            state.nextSequence &+= 1
            if state.storedCount < capacity {
                let writeIndex = (state.headIndex + state.storedCount) % capacity
                state.ringBuffer[writeIndex] = item
                state.storedCount += 1
            } else {
                state.ringBuffer[state.headIndex] = item
                state.headIndex = (state.headIndex + 1) % capacity
            }
            return (item, Array(state.observers.values))
        }

        for observer in activeObservers {
            observer(entry)
        }
        if self === Self.shared {
            NotificationCenter.default.post(name: .gotooProtocolTranscriptDidUpdate, object: self)
        }
        return entry
    }

    public func allEntries() -> [ProtocolTranscriptEntry] {
        state.withLock { state in
            snapshotLocked(state)
        }
    }

    public func entries(
        protocolFilter: ProtocolTranscriptProtocol? = nil,
        hostFilter: String? = nil,
        searchQuery: String = ""
    ) -> [ProtocolTranscriptEntry] {
        let normalizedHost = hostFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let normalizedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let snapshot = allEntries()
        return snapshot.filter { entry in
            if let protocolFilter, entry.protocolKind != protocolFilter {
                return false
            }
            if !normalizedHost.isEmpty, entry.host.lowercased() != normalizedHost {
                return false
            }
            if !normalizedQuery.isEmpty {
                let matchesMessage = entry.message.lowercased().contains(normalizedQuery)
                let matchesHost = entry.host.lowercased().contains(normalizedQuery)
                let matchesProto = entry.protocolKind.displayName.lowercased().contains(normalizedQuery)
                if !matchesMessage && !matchesHost && !matchesProto {
                    return false
                }
            }
            return true
        }
    }

    public func distinctHosts() -> [String] {
        let snapshot = allEntries()
        var seen: Set<String> = []
        var hosts: [String] = []
        for entry in snapshot {
            guard !entry.host.isEmpty else { continue }
            let key = entry.host.lowercased()
            if seen.insert(key).inserted {
                hosts.append(entry.host)
            }
        }
        return hosts.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func recentFormattedLines(limit: Int = 200) -> [String] {
        guard limit > 0 else { return [] }
        let snapshot = allEntries()
        let slice = snapshot.count > limit ? Array(snapshot.suffix(limit)) : snapshot
        let iso = ISO8601DateFormatter()
        return slice.map { $0.formattedLine(isoFormatter: iso) }
    }

    public func formattedTranscriptText(entries customEntries: [ProtocolTranscriptEntry]? = nil) -> String {
        let list = customEntries ?? allEntries()
        let iso = ISO8601DateFormatter()
        return list.map { $0.formattedLine(isoFormatter: iso) }.joined(separator: "\n")
    }

    public func clear() {
        let activeObservers = state.withLock { state -> [@Sendable (ProtocolTranscriptEntry?) -> Void] in
            state.ringBuffer = Array(repeating: nil, count: capacity)
            state.headIndex = 0
            state.storedCount = 0
            return Array(state.observers.values)
        }
        for observer in activeObservers {
            observer(nil)
        }
        if self === Self.shared {
            NotificationCenter.default.post(name: .gotooProtocolTranscriptDidUpdate, object: self)
        }
    }

    @discardableResult
    public func addObserver(_ handler: @escaping @Sendable (ProtocolTranscriptEntry?) -> Void) -> UUID {
        let id = UUID()
        state.withLock {
            $0.observers[id] = handler
        }
        return id
    }

    public func removeObserver(_ id: UUID) {
        state.withLock {
            _ = $0.observers.removeValue(forKey: id)
        }
    }

    private func snapshotLocked(_ state: State) -> [ProtocolTranscriptEntry] {
        guard state.storedCount > 0 else { return [] }
        var result: [ProtocolTranscriptEntry] = []
        result.reserveCapacity(state.storedCount)
        for offset in 0..<state.storedCount {
            let idx = (state.headIndex + offset) % capacity
            if let item = state.ringBuffer[idx] {
                result.append(item)
            }
        }
        return result
    }
}
