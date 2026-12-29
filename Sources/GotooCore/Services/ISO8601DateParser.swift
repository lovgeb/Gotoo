import Foundation
import os

internal final class LockedISO8601DateParser: Sendable {
    static let shared = LockedISO8601DateParser()

    private struct Formatters {
        let fractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        let basic: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter
        }()
    }

    private let formatters = OSAllocatedUnfairLock(uncheckedState: Formatters())

    func parse(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        return formatters.withLockUnchecked { state in
            state.fractional.date(from: raw) ?? state.basic.date(from: raw)
        }
    }

    static func parse(_ raw: String?) -> Date? {
        shared.parse(raw)
    }
}
