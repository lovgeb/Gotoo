import Foundation

public extension Notification.Name {
    static let gotooProtocolTranscriptDidUpdate = Notification.Name("GotooProtocolTranscriptDidUpdate")
    static let gotooOpenProtocolTranscript = Notification.Name("GotooOpenProtocolTranscript")
}

public enum ProtocolTranscriptProtocol: String, CaseIterable, Codable, Sendable {
    case sftp
    case ssh
    case ftp
    case webdav
    case cloud

    public var displayName: String {
        switch self {
        case .sftp: return "SFTP"
        case .ssh: return "SSH"
        case .ftp: return "FTP"
        case .webdav: return "WebDAV"
        case .cloud: return "Cloud"
        }
    }

    public var symbolName: String {
        switch self {
        case .sftp: return "lock.shield"
        case .ssh: return "terminal"
        case .ftp: return "arrow.up.arrow.down.circle"
        case .webdav: return "globe"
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
public final class ProtocolTranscriptStore: @unchecked Sendable {

    public static let shared = ProtocolTranscriptStore()
    public static let defaultCapacity = 2_000

    public let capacity: Int

    private let lock = NSLock()
    private var ringBuffer: [ProtocolTranscriptEntry?]
    private var headIndex: Int = 0
    private var storedCount: Int = 0
    private var nextSequence: UInt64 = 1
    private var observers: [UUID: @Sendable (ProtocolTranscriptEntry?) -> Void] = [:]

    public init(capacity: Int = ProtocolTranscriptStore.defaultCapacity) {
        let bounded = max(1, capacity)
        self.capacity = bounded
        self.ringBuffer = Array(repeating: nil, count: bounded)
    }

    public var count: Int {
        lock.withLock { storedCount }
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

        let (entry, activeObservers): (ProtocolTranscriptEntry, [@Sendable (ProtocolTranscriptEntry?) -> Void]) = lock.withLock {
            let item = ProtocolTranscriptEntry(
                sequence: nextSequence,
                timestamp: timestamp,
                protocolKind: protocolKind,
                direction: direction,
                host: cleanHost,
                message: cleanMessage
            )
            nextSequence &+= 1
            if storedCount < capacity {
                let writeIndex = (headIndex + storedCount) % capacity
                ringBuffer[writeIndex] = item
                storedCount += 1
            } else {
                ringBuffer[headIndex] = item
                headIndex = (headIndex + 1) % capacity
            }
            return (item, Array(observers.values))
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
        lock.withLock {
            snapshotLocked()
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
        let activeObservers: [@Sendable (ProtocolTranscriptEntry?) -> Void] = lock.withLock {
            ringBuffer = Array(repeating: nil, count: capacity)
            headIndex = 0
            storedCount = 0
            return Array(observers.values)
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
        lock.withLock {
            observers[id] = handler
        }
        return id
    }

    public func removeObserver(_ id: UUID) {
        lock.withLock {
            _ = observers.removeValue(forKey: id)
        }
    }

    private func snapshotLocked() -> [ProtocolTranscriptEntry] {
        guard storedCount > 0 else { return [] }
        var result: [ProtocolTranscriptEntry] = []
        result.reserveCapacity(storedCount)
        for offset in 0..<storedCount {
            let idx = (headIndex + offset) % capacity
            if let item = ringBuffer[idx] {
                result.append(item)
            }
        }
        return result
    }
}
