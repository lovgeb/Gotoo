import Foundation
import Testing
@testable import GotooCore

@Suite("AIAgentUsageAnalytics Parser Tests")
struct AIAgentUsageAnalyticsTests {
    private let fallbackDate = Date(timeIntervalSince1970: 1_760_000_000)

    private func isoDate(_ value: String, fractional: Bool = false) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return try #require(formatter.date(from: value))
    }

    private func jsonlData(_ lines: [String]) -> Data {
        Data(lines.joined(separator: "\n").utf8)
    }

    @Test("parseUsageLogFile parses Claude Code JSONL with fallbacks and skips malformed or zero-token lines")
    func parseClaudeCodeJSONL() throws {
        let ts1 = "2026-08-10T12:00:00.250Z"
        let claudeUsageLine =
            #"{"message":{"model":"anthropic/claude-sonnet-4-20250514","#
            + #""usage":{"input_tokens":120,"output_tokens":45,"#
            + #""cache_read_input_tokens":30,"cache_creation_input_tokens":15}},"#
            + #""cwd":"/workspace/gotoo","timestamp":"\#(ts1)"}"#
        let data = jsonlData([
            "not json at all",
            "[1, 2, 3]",
            "",
            #"{"type":"note","text":"missing usage"}"#,
            claudeUsageLine,
            #"{"usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}"#,
            #"{"usage":{"input_tokens":50,"output_tokens":10}}"#,
            "{malformed json",
        ])
        let fileURL = URL(fileURLWithPath: "/tmp/claude/-workspace-fallback-repo/session.jsonl")
        let events = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: data,
            agent: .claudeCode,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        #expect(
            events == [
                ParsedUsageEvent(
                    agent: .claudeCode,
                    timestamp: try isoDate(ts1, fractional: true),
                    model: "claude-sonnet-4-20250514",
                    project: "gotoo",
                    inputTokens: 120,
                    outputTokens: 45,
                    cacheReadTokens: 30,
                    cacheWriteTokens: 15
                ),
                ParsedUsageEvent(
                    agent: .claudeCode,
                    timestamp: fallbackDate,
                    model: "claude-sonnet-4",
                    project: "repo",
                    inputTokens: 50,
                    outputTokens: 10,
                    cacheReadTokens: 0,
                    cacheWriteTokens: 0
                ),
            ]
        )
    }

    @Test("parseUsageLogFile preserves Codex cross-line cwd and model state across metadata lines")
    func parseCodexJSONLStateInheritance() throws {
        let ts1 = "2026-08-11T09:15:00Z"
        let ts2 = "2026-08-11T09:16:00Z"
        let lastTokenUsageLine =
            #"{"timestamp":"\#(ts1)","payload":{"info":{"last_token_usage":"#
            + #"{"input_tokens":100,"output_tokens":20,"reasoning_output_tokens":30,"cached_input_tokens":40}}}}"#
        let totalTokenUsageLine =
            #"{"payload":{"timestamp":"\#(ts2)","info":{"total_token_usage":"#
            + #"{"input_tokens":200,"output_tokens":25,"cache_read_input_tokens":15,"cache_creation_input_tokens":5}}}}"#
        let data = jsonlData([
            #"{"payload":{"usage":{"input_tokens":10,"output_tokens":5}}}"#,
            #"{"payload":{"cwd":"/workspace/alpha-service","model":"openai/o4-mini"}}"#,
            lastTokenUsageLine,
            #"{"model":"gpt-5"}"#,
            totalTokenUsageLine,
            #"{"payload":{"usage":{"input_tokens":0,"output_tokens":0}}}"#,
        ])
        let fileURL = URL(fileURLWithPath: "/tmp/codex/default-proj/rollout.jsonl")
        let events = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: data,
            agent: .codex,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        #expect(
            events == [
                ParsedUsageEvent(
                    agent: .codex,
                    timestamp: fallbackDate,
                    model: "codex-mini",
                    project: "default-proj",
                    inputTokens: 10,
                    outputTokens: 5,
                    cacheReadTokens: 0,
                    cacheWriteTokens: 0
                ),
                ParsedUsageEvent(
                    agent: .codex,
                    timestamp: try isoDate(ts1),
                    model: "o4-mini",
                    project: "alpha-service",
                    inputTokens: 100,
                    outputTokens: 50,
                    cacheReadTokens: 40,
                    cacheWriteTokens: 0
                ),
                ParsedUsageEvent(
                    agent: .codex,
                    timestamp: try isoDate(ts2),
                    model: "gpt-5",
                    project: "alpha-service",
                    inputTokens: 200,
                    outputTokens: 25,
                    cacheReadTokens: 15,
                    cacheWriteTokens: 5
                ),
            ]
        )
    }

    @Test("parseUsageLogFile parses Gemini root JSON messages with root metadata precedence and token keys")
    func parseGeminiRootJSON() throws {
        let rootUpdated = "2026-08-12T10:00:00Z"
        let msgTimestamp = "2026-08-12T10:05:00Z"
        let json = """
            {
              "projectPath": "/workspace/gemini-root-proj",
              "model": "google/gemini-2.5-flash",
              "lastUpdated": "\(rootUpdated)",
              "startTime": "2026-08-12T09:00:00Z",
              "messages": [
                {
                  "model": "gemini-2.5-pro",
                  "timestamp": "\(msgTimestamp)",
                  "tokens": {
                    "promptTokenCount": 300,
                    "candidatesTokenCount": 80,
                    "thoughtsTokenCount": 20,
                    "cachedContentTokenCount": 50
                  }
                },
                {
                  "usage": {
                    "input": 40,
                    "output": 10,
                    "thoughts": 5,
                    "cached": 12
                  }
                },
                {
                  "tokens": {
                    "promptTokenCount": 0,
                    "candidatesTokenCount": 0
                  }
                }
              ]
            }
            """
        let fileURL = URL(fileURLWithPath: "/tmp/gemini/ignored-dir/session.json")
        let events = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: Data(json.utf8),
            agent: .geminiCLI,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        #expect(
            events == [
                ParsedUsageEvent(
                    agent: .geminiCLI,
                    timestamp: try isoDate(msgTimestamp),
                    model: "gemini-2.5-pro",
                    project: "gemini-root-proj",
                    inputTokens: 300,
                    outputTokens: 100,
                    cacheReadTokens: 50,
                    cacheWriteTokens: 0
                ),
                ParsedUsageEvent(
                    agent: .geminiCLI,
                    timestamp: try isoDate(rootUpdated),
                    model: "gemini-2.5-flash",
                    project: "gemini-root-proj",
                    inputTokens: 40,
                    outputTokens: 15,
                    cacheReadTokens: 12,
                    cacheWriteTokens: 0
                ),
            ]
        )

        let rootWithoutMessages = Data(#"{"model":"gemini-2.5-pro","tokens":{"input":99,"output":11}}"#.utf8)
        let emptyEvents = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: rootWithoutMessages,
            agent: .geminiCLI,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )
        #expect(emptyEvents.isEmpty)
    }

    @Test("parseUsageLogFile parses Gemini JSONL fallback with both short and camelCase token keys")
    func parseGeminiJSONLFallback() throws {
        let ts1 = "2026-08-12T11:30:00Z"
        let camelCaseLine =
            #"{"cwd":"/workspace/gemini-cli","model":"google/gemini-2.5-pro","timestamp":"\#(ts1)","#
            + #""tokens":{"promptTokenCount":500,"candidatesTokenCount":60,"#
            + #""thoughtsTokenCount":15,"cachedContentTokenCount":90}}"#
        let data = jsonlData([
            camelCaseLine,
            #"{"usage":{"input_tokens":75,"output_tokens":25,"thoughts":10,"cached":5}}"#,
            #"{"tokens":{"promptTokenCount":0,"candidatesTokenCount":0}}"#,
            "not-json",
        ])
        let fileURL = URL(fileURLWithPath: "/tmp/gemini/fallback-gemini/session.jsonl")
        let events = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: data,
            agent: .geminiCLI,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        #expect(
            events == [
                ParsedUsageEvent(
                    agent: .geminiCLI,
                    timestamp: try isoDate(ts1),
                    model: "gemini-2.5-pro",
                    project: "gemini-cli",
                    inputTokens: 500,
                    outputTokens: 75,
                    cacheReadTokens: 90,
                    cacheWriteTokens: 0
                ),
                ParsedUsageEvent(
                    agent: .geminiCLI,
                    timestamp: fallbackDate,
                    model: "gemini-2.5-pro",
                    project: "fallback-gemini",
                    inputTokens: 75,
                    outputTokens: 35,
                    cacheReadTokens: 5,
                    cacheWriteTokens: 0
                ),
            ]
        )
    }

    @Test("parseUsageLogFile parses Copilot JSONL nested and top-level usage records")
    func parseCopilotLog() throws {
        let ts1 = "2026-08-13T14:20:00Z"
        let nestedUsageLine =
            #"{"data":{"model":"github/gpt-4.1-mini","cwd":"/workspace/copilot-app","timestamp":"\#(ts1)","#
            + #""usage":{"inputTokens":210,"outputTokens":55,"cacheReadTokens":35,"cacheWriteTokens":12}}}"#
        let data = jsonlData([
            nestedUsageLine,
            #"{"usage":{"prompt_tokens":80,"completion_tokens":20,"cache_read_tokens":10,"cache_write_tokens":4}}"#,
            #"{"usage":{"inputTokens":0,"outputTokens":0}}"#,
            #""plain string""#,
        ])
        let fileURL = URL(fileURLWithPath: "/tmp/copilot/copilot-fallback/events.jsonl")
        let events = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: data,
            agent: .copilot,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        #expect(
            events == [
                ParsedUsageEvent(
                    agent: .copilot,
                    timestamp: try isoDate(ts1),
                    model: "gpt-4.1-mini",
                    project: "copilot-app",
                    inputTokens: 210,
                    outputTokens: 55,
                    cacheReadTokens: 35,
                    cacheWriteTokens: 12
                ),
                ParsedUsageEvent(
                    agent: .copilot,
                    timestamp: fallbackDate,
                    model: "gpt-4.1",
                    project: "copilot-fallback",
                    inputTokens: 80,
                    outputTokens: 20,
                    cacheReadTokens: 10,
                    cacheWriteTokens: 4
                ),
            ]
        )
    }

    @Test("parseUsageLogFile parses OpenCode root JSON and JSONL fallback records")
    func parseOpenCodeLog() {
        let rootJSON = """
            {
              "modelID": "anthropic/claude-opus-4",
              "path": { "cwd": "/workspace/opencode-root" },
              "time": { "created": 1760000123000 },
              "tokens": {
                "input": 400,
                "output": 90,
                "reasoning": 10,
                "cache": { "read": 60, "write": 20 }
              }
            }
            """
        let fileURL = URL(fileURLWithPath: "/tmp/opencode/opencode-fallback/msg.json")
        let rootEvents = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: Data(rootJSON.utf8),
            agent: .openCode,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        #expect(
            rootEvents == [
                ParsedUsageEvent(
                    agent: .openCode,
                    timestamp: Date(timeIntervalSince1970: 1_760_000_123),
                    model: "claude-opus-4",
                    project: "opencode-root",
                    inputTokens: 400,
                    outputTokens: 100,
                    cacheReadTokens: 60,
                    cacheWriteTokens: 20
                )
            ]
        )

        let openCodeLine =
            #"{"model":"deepseek-chat","path":{"root":"/workspace/opencode-jsonl"},"created":1760000456,"#
            + #""usage":{"input_tokens":150,"output_tokens":30,"cacheRead":25,"cacheWrite":5}}"#
        let jsonl = jsonlData([
            openCodeLine,
            #"{"tokens":{"input":20,"output":5}}"#,
            #"{"tokens":{"input":0,"output":0}}"#,
            "{broken",
        ])
        let jsonlEvents = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: jsonl,
            agent: .openCode,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        #expect(
            jsonlEvents == [
                ParsedUsageEvent(
                    agent: .openCode,
                    timestamp: Date(timeIntervalSince1970: 1_760_000_456),
                    model: "deepseek-chat",
                    project: "opencode-jsonl",
                    inputTokens: 150,
                    outputTokens: 30,
                    cacheReadTokens: 25,
                    cacheWriteTokens: 5
                ),
                ParsedUsageEvent(
                    agent: .openCode,
                    timestamp: fallbackDate,
                    model: "claude-sonnet-4",
                    project: "opencode-fallback",
                    inputTokens: 20,
                    outputTokens: 5,
                    cacheReadTokens: 0,
                    cacheWriteTokens: 0
                ),
            ]
        )
    }

    @Test("parseUsageLogFile returns empty for unsupported agents and invalid UTF-8 data")
    func unsupportedAgentsAndInvalidUTF8() {
        let validJSONL = Data(#"{"usage":{"input_tokens":100,"output_tokens":50}}"#.utf8)
        let invalidUTF8 = Data([0xFF, 0xFE, 0xFD])
        let fileURL = URL(fileURLWithPath: "/tmp/logs/demo/session.jsonl")

        #expect(
            AIAgentWorkspaceInspectorService.parseUsageLogFile(
                data: validJSONL,
                agent: .cursor,
                fileURL: fileURL,
                fallbackDate: fallbackDate
            ).isEmpty
        )
        #expect(
            AIAgentWorkspaceInspectorService.parseUsageLogFile(
                data: validJSONL,
                agent: .antigravity,
                fileURL: fileURL,
                fallbackDate: fallbackDate
            ).isEmpty
        )

        for agent in [AIAgentKind.claudeCode, .codex, .geminiCLI, .copilot, .openCode] {
            let events = AIAgentWorkspaceInspectorService.parseUsageLogFile(
                data: invalidUTF8,
                agent: agent,
                fileURL: fileURL,
                fallbackDate: fallbackDate
            )
            #expect(events.isEmpty)
        }
    }

    @Test("parseUsageLogFile handles UTF-8 BOM, CRLF/CR endings, whitespace padding, slices, and invalid UTF-8 lines")
    func parseJSONLByteSlicingEdgeCases() throws {
        let fractionalTS = "2026-08-10T12:00:00.250Z"
        let basicTS = "2026-08-10T12:01:00Z"

        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(
            Data(
                "  \t{\"timestamp\":\"\(fractionalTS)\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}  \r\n\r\n".utf8
            )
        )
        data.append(Data([0x7B, 0xFF, 0xFE, 0x7D, 0x0D]))
        data.append(
            Data(
                "\t{\"timestamp\":\"\(basicTS)\",\"usage\":{\"input_tokens\":20,\"output_tokens\":8}}   ".utf8
            )
        )

        let fileURL = URL(fileURLWithPath: "/tmp/claude/edge-proj/session.jsonl")
        let events = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: data,
            agent: .claudeCode,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )

        let expected = [
            ParsedUsageEvent(
                agent: .claudeCode,
                timestamp: try isoDate(fractionalTS, fractional: true),
                model: "claude-sonnet-4",
                project: "edge-proj",
                inputTokens: 10,
                outputTokens: 5,
                cacheReadTokens: 0,
                cacheWriteTokens: 0
            ),
            ParsedUsageEvent(
                agent: .claudeCode,
                timestamp: try isoDate(basicTS),
                model: "claude-sonnet-4",
                project: "edge-proj",
                inputTokens: 20,
                outputTokens: 8,
                cacheReadTokens: 0,
                cacheWriteTokens: 0
            ),
        ]
        #expect(events == expected)

        // Verify non-zero startIndex Data slices parse identically.
        var prefixed = Data([0x00, 0x01, 0x02, 0x03])
        prefixed.append(data)
        let slicedData = prefixed.dropFirst(4)
        let slicedEvents = AIAgentWorkspaceInspectorService.parseUsageLogFile(
            data: slicedData,
            agent: .claudeCode,
            fileURL: fileURL,
            fallbackDate: fallbackDate
        )
        #expect(slicedEvents == expected)
    }

    @Test("UsageFileCacheStore evicts only least recently used entries and retains active keys past capacity")
    func usageFileCacheStoreLRUEviction() {
        func makeKey(_ id: Int) -> UsageFileCacheKey {
            UsageFileCacheKey(canonicalPath: "/tmp/log-\(id).jsonl", modifiedAtEpoch: 1_760_000_000, sizeBytes: 128)
        }

        func makeEvent(_ tokens: Int64) -> [ParsedUsageEvent] {
            [
                ParsedUsageEvent(
                    agent: .claudeCode,
                    timestamp: fallbackDate,
                    model: "claude-sonnet-4",
                    project: "demo",
                    inputTokens: tokens,
                    outputTokens: 1,
                    cacheReadTokens: 0,
                    cacheWriteTokens: 0
                )
            ]
        }

        let smallCache = UsageFileCacheStore(maxEntries: 3)
        let k1 = makeKey(1)
        let k2 = makeKey(2)
        let k3 = makeKey(3)
        let k4 = makeKey(4)

        smallCache.set(k1, events: makeEvent(10))
        smallCache.set(k2, events: makeEvent(20))
        smallCache.set(k3, events: makeEvent(30))
        #expect(smallCache.count == 3)

        // Touch k1 so k2 becomes the least recently used entry.
        #expect(smallCache.get(k1) == makeEvent(10))

        // Updating an existing key at capacity must not trigger eviction.
        let updatedK3 = makeEvent(35)
        smallCache.set(k3, events: updatedK3)
        #expect(smallCache.count == 3)
        #expect(smallCache.get(k3) == updatedK3)
        #expect(smallCache.get(k2) == makeEvent(20))
        #expect(smallCache.get(k1) == makeEvent(10))

        // Order is now MRU: k1 -> k2 -> k3 (LRU). Inserting k4 should evict only k3.
        smallCache.set(k4, events: makeEvent(40))
        #expect(smallCache.count == 3)
        #expect(smallCache.get(k3) == nil)
        #expect(smallCache.get(k1) == makeEvent(10))
        #expect(smallCache.get(k2) == makeEvent(20))
        #expect(smallCache.get(k4) == makeEvent(40))

        smallCache.clear()
        #expect(smallCache.count == 0)
        #expect(smallCache.get(k1) == nil)

        // Verify default 2,000-entry capacity retains active entries instead of wiping all entries.
        let defaultCache = UsageFileCacheStore()
        for idx in 0..<2_000 {
            defaultCache.set(makeKey(idx), events: makeEvent(Int64(idx + 1)))
        }
        #expect(defaultCache.count == 2_000)

        // Refresh key 0 so keys 1...5 are the five least recently used entries.
        #expect(defaultCache.get(makeKey(0)) == makeEvent(1))

        for idx in 2_000..<2_005 {
            defaultCache.set(makeKey(idx), events: makeEvent(Int64(idx + 1)))
        }
        #expect(defaultCache.count == 2_000)
        #expect(defaultCache.get(makeKey(0)) == makeEvent(1))
        for evictedIdx in 1...5 {
            #expect(defaultCache.get(makeKey(evictedIdx)) == nil)
        }
        #expect(defaultCache.get(makeKey(6)) == makeEvent(7))
        #expect(defaultCache.get(makeKey(2_004)) == makeEvent(2_005))
    }
}
