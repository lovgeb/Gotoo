import Foundation

/// Shared file-size formatting helper backed by `ByteCountFormatter`.
enum FileSizeFormatter: Sendable {
    nonisolated static func formatCompact(_ bytes: Int64) -> String {
        if bytes < 1000 {
            return "\(bytes) B"
        }
        return formatSystem(bytes)
    }

    nonisolated static func formatCompact(_ bytes: Int64?, fallback: String = "—") -> String {
        guard let bytes else { return fallback }
        return formatCompact(bytes)
    }

    nonisolated static func formatSystem(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
