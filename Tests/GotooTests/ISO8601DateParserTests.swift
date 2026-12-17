import Foundation
import Testing
@testable import GotooCore

@Suite("ISO8601DateParser Tests")
struct ISO8601DateParserTests {

    @Test("LockedISO8601DateParser parses fractional and basic ISO 8601 strings and rejects invalid input")
    func lockedISO8601DateParserFormatsAndInvalidInputs() throws {
        let fractionalUTC = "2026-12-10T10:30:00.123456Z"
        let fractionalOffset = "2026-12-10T18:30:00.500+08:00"
        let basicUTC = "2026-12-10T10:30:00Z"
        let basicOffset = "2026-12-10T18:30:00+08:00"

        let freshFrac = ISO8601DateFormatter()
        freshFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedFracUTC = try #require(freshFrac.date(from: fractionalUTC))
        let expectedFracOffset = try #require(freshFrac.date(from: fractionalOffset))

        let freshBasic = ISO8601DateFormatter()
        freshBasic.formatOptions = [.withInternetDateTime]
        let expectedBasicUTC = try #require(freshBasic.date(from: basicUTC))
        let expectedBasicOffset = try #require(freshBasic.date(from: basicOffset))

        #expect(LockedISO8601DateParser.parse(fractionalUTC) == expectedFracUTC)
        #expect(LockedISO8601DateParser.parse(fractionalOffset) == expectedFracOffset)
        #expect(LockedISO8601DateParser.parse(basicUTC) == expectedBasicUTC)
        #expect(LockedISO8601DateParser.parse(basicOffset) == expectedBasicOffset)
        #expect(LockedISO8601DateParser.parse(nil) == nil)
        #expect(LockedISO8601DateParser.parse("") == nil)
        #expect(LockedISO8601DateParser.parse("   ") == nil)
        #expect(LockedISO8601DateParser.parse("2026-12-10 10:30:00") == nil)
        #expect(LockedISO8601DateParser.parse("not-a-date") == nil)
    }

    @Test("Pan123Client.parseDate handles ISO 8601, POSIX fallback, whitespace trimming, and invalid input")
    func pan123ClientParseDateFormatsTrimmingAndInvalidInputs() throws {
        let fractionalStr = "2026-12-10T10:30:00.250Z"
        let basicStr = "2026-12-10T10:30:00Z"
        let posixStr = "2026-12-10 10:30:00"

        let freshFrac = ISO8601DateFormatter()
        freshFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedFrac = try #require(freshFrac.date(from: fractionalStr))

        let freshBasic = ISO8601DateFormatter()
        freshBasic.formatOptions = [.withInternetDateTime]
        let expectedBasic = try #require(freshBasic.date(from: basicStr))

        let freshPosix = DateFormatter()
        freshPosix.locale = Locale(identifier: "en_US_POSIX")
        freshPosix.timeZone = TimeZone.current
        freshPosix.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let expectedPosix = try #require(freshPosix.date(from: posixStr))

        #expect(Pan123Client.parseDate(fractionalStr) == expectedFrac)
        #expect(Pan123Client.parseDate(basicStr) == expectedBasic)
        #expect(Pan123Client.parseDate(posixStr) == expectedPosix)
        #expect(Pan123Client.parseDate("  \(fractionalStr)\n") == expectedFrac)
        #expect(Pan123Client.parseDate("\t \(basicStr) \r\n") == expectedBasic)
        #expect(Pan123Client.parseDate("  \(posixStr)  ") == expectedPosix)
        #expect(Pan123Client.parseDate(nil) == nil)
        #expect(Pan123Client.parseDate("") == nil)
        #expect(Pan123Client.parseDate("   \t\n  ") == nil)
        #expect(Pan123Client.parseDate("invalid-date") == nil)
    }

    @Test("LockedISO8601DateParser and Pan123Client.parseDate are thread-safe under concurrent task groups")
    func concurrentParsingWithTaskGroup() async throws {
        let fractionalStr = "2026-12-10T10:30:00.750Z"
        let basicStr = "2026-12-10T10:30:00Z"
        let posixStr = "2026-12-10 10:30:00"

        let freshFrac = ISO8601DateFormatter()
        freshFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedFrac = try #require(freshFrac.date(from: fractionalStr))

        let freshBasic = ISO8601DateFormatter()
        freshBasic.formatOptions = [.withInternetDateTime]
        let expectedBasic = try #require(freshBasic.date(from: basicStr))

        let freshPosix = DateFormatter()
        freshPosix.locale = Locale(identifier: "en_US_POSIX")
        freshPosix.timeZone = TimeZone.current
        freshPosix.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let expectedPosix = try #require(freshPosix.date(from: posixStr))

        let allMatched = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<32 {
                group.addTask {
                    for step in 0..<25 {
                        switch (index + step) % 4 {
                        case 0:
                            if LockedISO8601DateParser.parse(fractionalStr) != expectedFrac { return false }
                            if Pan123Client.parseDate(" \(fractionalStr) ") != expectedFrac { return false }
                        case 1:
                            if LockedISO8601DateParser.parse(basicStr) != expectedBasic { return false }
                            if Pan123Client.parseDate(basicStr) != expectedBasic { return false }
                        case 2:
                            if LockedISO8601DateParser.parse(posixStr) != nil { return false }
                            if Pan123Client.parseDate(" \(posixStr)\n") != expectedPosix { return false }
                        default:
                            if LockedISO8601DateParser.parse("bad-input") != nil { return false }
                            if Pan123Client.parseDate("bad-input") != nil { return false }
                        }
                    }
                    return true
                }
            }
            var result = true
            for await matched in group {
                result = result && matched
            }
            return result
        }
        #expect(allMatched)
    }

    @Test("LockedISO8601DateParser handles concurrent DispatchQueue.concurrentPerform calls")
    func dispatchQueueConcurrentParsing() throws {
        let fractionalStr = "2026-12-10T10:30:00.125Z"
        let basicStr = "2026-12-10T10:30:00Z"

        let freshFrac = ISO8601DateFormatter()
        freshFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expectedFrac = try #require(freshFrac.date(from: fractionalStr))

        let freshBasic = ISO8601DateFormatter()
        freshBasic.formatOptions = [.withInternetDateTime]
        let expectedBasic = try #require(freshBasic.date(from: basicStr))

        DispatchQueue.concurrentPerform(iterations: 64) { index in
            if index.isMultiple(of: 2) {
                #expect(LockedISO8601DateParser.parse(fractionalStr) == expectedFrac)
            } else {
                #expect(LockedISO8601DateParser.parse(basicStr) == expectedBasic)
            }
        }
    }
}
