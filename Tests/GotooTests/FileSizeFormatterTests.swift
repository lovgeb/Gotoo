import Foundation
import Testing
@testable import GotooCore

@Suite("FileSizeFormatter Tests")
struct FileSizeFormatterTests {
    @Test("formatCompact uses B below 1000 bytes and delegates to ByteCountFormatter at 1000+")
    func formatCompactNonOptional() {
        let zero: Int64 = 0
        let maxBytes: Int64 = 999
        let threshold: Int64 = 1000
        let megabytes: Int64 = 1_500_000

        #expect(FileSizeFormatter.formatCompact(zero) == "0 B")
        #expect(FileSizeFormatter.formatCompact(maxBytes) == "999 B")
        #expect(FileSizeFormatter.formatCompact(threshold) == ByteCountFormatter.string(fromByteCount: threshold, countStyle: .file))
        #expect(FileSizeFormatter.formatCompact(megabytes) == ByteCountFormatter.string(fromByteCount: megabytes, countStyle: .file))
    }

    @Test("formatCompact optional overload returns fallback for nil and formats present values")
    func formatCompactOptional() {
        let missing: Int64? = nil
        let zero: Int64? = 0
        let maxBytes: Int64? = 999
        let threshold: Int64? = 1000
        let megabytes: Int64? = 1_500_000

        #expect(FileSizeFormatter.formatCompact(missing) == "—")
        #expect(FileSizeFormatter.formatCompact(missing, fallback: "N/A") == "N/A")
        #expect(FileSizeFormatter.formatCompact(zero) == "0 B")
        #expect(FileSizeFormatter.formatCompact(maxBytes) == "999 B")
        #expect(FileSizeFormatter.formatCompact(threshold) == ByteCountFormatter.string(fromByteCount: 1000, countStyle: .file))
        #expect(FileSizeFormatter.formatCompact(megabytes) == ByteCountFormatter.string(fromByteCount: 1_500_000, countStyle: .file))
    }

    @Test("formatSystem delegates directly to ByteCountFormatter with .file countStyle")
    func formatSystemMatchesByteCountFormatter() {
        let samples: [Int64] = [0, 999, 1000, 1_500_000, 10_485_760]
        for bytes in samples {
            #expect(FileSizeFormatter.formatSystem(bytes) == ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
    }

    @Test("FileSizeFormatter methods are safe to call from nonisolated concurrent tasks")
    func concurrentNonisolatedFormatting() async {
        let samples: [Int64] = [0, 999, 1000, 1_500_000]
        let results = await withTaskGroup(of: (Int64, String, String).self) { group in
            for bytes in samples {
                group.addTask {
                    (bytes, FileSizeFormatter.formatCompact(bytes), FileSizeFormatter.formatSystem(bytes))
                }
            }
            var collected: [Int64: (String, String)] = [:]
            for await (bytes, compact, system) in group {
                collected[bytes] = (compact, system)
            }
            return collected
        }

        #expect(results[0]?.0 == "0 B")
        #expect(results[999]?.0 == "999 B")
        #expect(results[1000]?.0 == ByteCountFormatter.string(fromByteCount: 1000, countStyle: .file))
        #expect(results[1_500_000]?.0 == ByteCountFormatter.string(fromByteCount: 1_500_000, countStyle: .file))
        #expect(results[0]?.1 == ByteCountFormatter.string(fromByteCount: 0, countStyle: .file))
        #expect(results[1_500_000]?.1 == ByteCountFormatter.string(fromByteCount: 1_500_000, countStyle: .file))
    }
}
