import Foundation

internal final class LockedISO8601DateParser: @unchecked Sendable {
    static let shared = LockedISO8601DateParser()

    private let lock = NSLock()
    private let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let basicFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return lock.withLock {
            fractionalFormatter.date(from: raw) ?? basicFormatter.date(from: raw)
        }
    }

    static func parse(_ raw: String?) -> Date? {
        shared.parse(raw)
    }
}
