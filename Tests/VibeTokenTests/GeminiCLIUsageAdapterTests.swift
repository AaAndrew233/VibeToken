import Foundation
import XCTest
@testable import VibeToken

final class GeminiCLIUsageAdapterTests: XCTestCase {
    private func liveEvents(_ records: [[String: Any]]) -> [LocalUsageEvent] {
        GeminiCLIUsageAdapter.makeEvents(messages: records.enumerated().map { ($0.element, UInt64($0.offset)) },
                                         project: nil, sessionIdentifier: "fixture")
    }

    private var duplex: [String: Any] {
        ["event_type": "interaction.completed", "timestamp": "2026-12-16T00:01:00Z",
         "interaction": ["model": "gemini-live-duplex-1", "id": "fixture",
                         "usage": ["total_audio_seconds": 60.7, "total_audio_video_seconds": 20.2,
                                   "total_input_tokens": 1_200, "total_cached_tokens": 200,
                                   "total_output_tokens": 100, "total_thought_tokens": 100]]]
    }

    func testGeminiLiveDeltasHaveExclusiveCategoriesAndUniqueKeys() throws {
        var record: [String: Any] = [
            "model": "models/gemini-live-1", "event_type": "usage_update", "event_id": "first",
            "timestamp": "2026-12-16T00:00:00Z",
            "usage": ["total_input_tokens": 600, "total_cached_tokens": 50,
                      "total_output_tokens": 50, "total_thought_tokens": 5, "total_tool_use_tokens": 5,
                      "input_tokens_by_modality": [["modality": "text", "tokens": 100],
                                                   ["modality": "audio", "tokens": 200],
                                                   ["modality": "video", "tokens": 300]],
                      "cached_tokens_by_modality": [["modality": "audio", "tokens": 40],
                                                    ["modality": "video", "tokens": 10]],
                      "tool_use_tokens_by_modality": [["modality": "text", "tokens": 5]],
                      "output_tokens_by_modality": [["modality": "audio", "tokens": 50]]]
        ]
        let first = try XCTUnwrap(liveEvents([record]).first)
        XCTAssertEqual(first.counters.totalTokens, 660)
        XCTAssertEqual(first.counters.inputTokens, 555)
        XCTAssertEqual(first.mediaUsage, MediaUsage(audioInput: 160, cachedAudioInput: 40, visualInput: 290,
                                                    cachedVisualInput: 10, audioOutput: 50))
        record["event_id"] = "second"
        XCTAssertNotEqual(first.idempotencyKey, liveEvents([record]).first?.idempotencyKey)
        record["event_type"] = "interaction.completed"
        XCTAssertTrue(liveEvents([record]).isEmpty)
    }

    func testGeminiDuplexIgnoresRunningTotalsAndDeduplicatesTerminalEvents() throws {
        var status = duplex
        status["event_type"] = "interaction.status_update"
        var cancelled = duplex
        cancelled["event_type"] = "interaction.cancelled"
        let rows = liveEvents([status, duplex, cancelled])
        XCTAssertEqual(rows.count, 2)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.mediaUsage, MediaUsage(audioSeconds: 60, audioVideoSeconds: 20))
        XCTAssertEqual(row.counters.totalTokens, 1_400)
        XCTAssertEqual(row.idempotencyKey, rows.last?.idempotencyKey)
    }

    func testGeminiLiveMissingOrInvalidBreakdownStaysUnpriced() throws {
        let record: [String: Any] = ["type": "gemini", "model": "gemini-live-1", "timestamp": "2026-12-16T10:00:00Z"]
        var usage: [String: Any] = ["promptTokenCount": 10, "responseTokenCount": 15,
                                    "promptTokensDetails": [["modality": "TEXT", "tokenCount": 10]]]
        func parse() throws -> LocalUsageEvent {
            try XCTUnwrap(liveEvents([record.merging(["usageMetadata": usage]) { _, b in b }]).first)
        }
        XCTAssertEqual(try parse().counters.totalTokens, 25)
        XCTAssertNil(try parse().mediaUsage)
        usage["responseTokensDetails"] = [["modality": "AUDIO", "tokenCount": 15]]
        XCTAssertEqual(try parse().mediaUsage?.audioOutput, 15)
        usage["cachedContentTokenCount"] = 5
        XCTAssertNil(try parse().mediaUsage)
        usage["cacheTokensDetails"] = [["modality": "AUDIO", "tokenCount": 5]]
        XCTAssertNil(try parse().mediaUsage)
        usage["cacheTokensDetails"] = [["modality": "TEXT", "tokenCount": 4]]
        XCTAssertNil(try parse().mediaUsage)
    }

    func testGeminiDuplexRejectsIncompleteTimesOrMediaAlreadyCountedAsTokens() throws {
        var usage: [String: Any] = ["promptTokenCount": 10, "responseTokenCount": 0, "total_audio_seconds": 30]
        func parse() throws -> LocalUsageEvent {
            try XCTUnwrap(liveEvents([["type": "gemini", "model": "gemini-live-duplex-1",
                                       "timestamp": "2026-12-16T10:00:00Z", "usageMetadata": usage]]).first)
        }
        XCTAssertNil(try parse().mediaUsage)
        usage["total_audio_video_seconds"] = false
        XCTAssertNil(try parse().mediaUsage)
        usage["total_audio_video_seconds"] = 0
        XCTAssertEqual(try parse().mediaUsage?.audioSeconds, 30)
        usage["promptTokensDetails"] = [["modality": "AUDIO", "tokenCount": 10]]
        XCTAssertNil(try parse().mediaUsage)
        usage["promptTokensDetails"] = [["modality": "TEXT", "tokenCount": 9]]
        XCTAssertNil(try parse().mediaUsage)
    }

    func testGeminiUsesResponseModelAndServiceTier() throws {
        let model = try XCTUnwrap(GeminiCLIUsageAdapter.pricingModel(from: [
            "model": "auto", "modelVersion": "gemini-4-carbon", "serviceTier": "standard",
            "usageMetadata": ["serviceTier": "SERVICE_TIER_PRIORITY"]
        ]))
        XCTAssertEqual(model, "gemini-4-carbon-priority")
        XCTAssertEqual(PricingCatalog.officialAPI.match(model: model, at: Date(timeIntervalSince1970: 1_797_379_200))?
            .rate.inputMicrosPerMillion, 7_200_000)
        XCTAssertEqual(GeminiCLIUsageAdapter.pricingModel(from: [
            "model": "gemini-4-hydrogen", "tokens": ["serviceTier": "flex"]
        ]), "gemini-4-hydrogen-flex")
        XCTAssertNil(GeminiCLIUsageAdapter.pricingModel(from: ["serviceTier": "priority"]))
    }

    func testGeminiCountsCandidatesThoughtsAndToolInputOnce() throws {
        let cases: [[String: Any]] = [
            ["tokens": ["input": 80, "cached": 20, "output": 30, "thoughts": 5, "tool": 7, "total": 122]],
            ["tokens": ["input": 80, "cached": 20, "output": 30],
             "usageMetadata": ["thoughtsTokenCount": 5, "toolUsePromptTokenCount": 7, "candidatesTokenCount": 30]],
            ["usageMetadata": ["promptTokenCount": 80, "cachedContentTokenCount": 20, "input_tokens": 80,
                               "candidatesTokenCount": 30, "output_tokens": 30, "thoughtsTokenCount": 5,
                               "toolUsePromptTokenCount": 7, "totalTokenCount": 122]]
        ]
        for message in cases {
            let counts = try XCTUnwrap(GeminiCLIUsageAdapter.counters(from: message))
            XCTAssertEqual(counts.inputTokens, 67)
            XCTAssertEqual(counts.cachedInputTokens, 20)
            XCTAssertEqual(counts.outputTokens, 30)
            XCTAssertEqual(counts.reasoningTokens, 5)
            XCTAssertEqual(counts.totalTokens, 122)
        }
        let native = try XCTUnwrap(GeminiCLIUsageAdapter.counters(from: [
            "usageMetadata": ["promptTokenCount": 80, "cachedContentTokenCount": 20,
                              "candidatesTokenCount": 30, "thoughtsTokenCount": 5]
        ]))
        XCTAssertEqual(native.totalTokens, 115)
        let zero = try XCTUnwrap(GeminiCLIUsageAdapter.counters(from: [
            "usageMetadata": ["promptTokenCount": 0, "input_tokens": 100, "candidatesTokenCount": 0,
                              "output_tokens": 100, "thoughtsTokenCount": 5]
        ]))
        XCTAssertEqual(zero.totalTokens, 5)
        let legacy = try XCTUnwrap(GeminiCLIUsageAdapter.counters(from: [
            "usage": ["input_tokens": 80, "output_tokens": 35, "thoughtsTokenCount": 5]
        ]))
        XCTAssertEqual(legacy.totalTokens, 115)
        XCTAssertEqual(legacy.outputTokens, 30)
    }

    func testParsesCurrentJSONLAndNestedSubagentWithExclusiveTokenCategories() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dataRoot = temporaryDirectory.appendingPathComponent(".gemini/tmp", isDirectory: true)
        let chats = dataRoot.appendingPathComponent("hash/chats", isDirectory: true)
        let nested = chats.appendingPathComponent("parent/subagent", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let metadata = #"{"directories":["/Users/test/GeminiProject"]}"#
        let message = """
        {"id":"assistant-1","type":"gemini","timestamp":"\(timestamp)","model":"gemini-2.5-pro","tokens":{"input":100,"output":50,"cached":25,"thoughts":10}}
        """
        try (metadata + "\n" + message + "\n").write(
            to: chats.appendingPathComponent("session-main.jsonl"),
            atomically: true,
            encoding: .utf8
        )
        try (metadata + "\n" + message.replacingOccurrences(of: "assistant-1", with: "assistant-2") + "\n")
            .write(
                to: nested.appendingPathComponent("session-child.jsonl"),
                atomically: true,
                encoding: .utf8
            )

        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let adapter = GeminiCLIUsageAdapter(
            configuration: makeTestConfiguration(dataRoot: temporaryDirectory),
            repository: repository,
            dataRoot: dataRoot
        )
        try await adapter.ingestRecentSessions(now: Date())

        let aggregate = try repository.aggregate(
            source: "gemini-cli",
            from: Date().addingTimeInterval(-60),
            through: Date().addingTimeInterval(60)
        )
        XCTAssertEqual(aggregate.snapshot?.inputTokens, 150)
        XCTAssertEqual(aggregate.snapshot?.cachedInputTokens, 50)
        XCTAssertEqual(aggregate.snapshot?.outputTokens, 100)
        XCTAssertEqual(aggregate.snapshot?.reasoningTokens, 20)
        XCTAssertEqual(aggregate.snapshot?.totalTokens, 320)
        XCTAssertEqual(aggregate.sessionCount, 2)
    }

    func testParsesLegacyJSONUsageMetadataWithoutDoublingFallbackFields() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dataRoot = temporaryDirectory.appendingPathComponent(".gemini/tmp", isDirectory: true)
        let chats = dataRoot.appendingPathComponent("hash/chats", isDirectory: true)
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let json = """
        {"directories":["/Users/test/Legacy"],"messages":[{"id":"legacy","role":"assistant","createTime":"\(timestamp)","model":"gemini-2.0-flash","usageMetadata":{"promptTokenCount":80,"input_tokens":80,"candidatesTokenCount":30,"output_tokens":30,"cachedContentTokenCount":20,"thoughtsTokenCount":5}}]}
        """
        try json.write(
            to: chats.appendingPathComponent("session-legacy.json"),
            atomically: true,
            encoding: .utf8
        )

        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let adapter = GeminiCLIUsageAdapter(
            configuration: makeTestConfiguration(dataRoot: temporaryDirectory),
            repository: repository,
            dataRoot: dataRoot
        )
        try await adapter.ingestRecentSessions(now: Date())
        let aggregate = try repository.aggregate(
            source: "gemini-cli",
            from: Date().addingTimeInterval(-60),
            through: Date().addingTimeInterval(60)
        )

        XCTAssertEqual(aggregate.snapshot?.inputTokens, 60)
        XCTAssertEqual(aggregate.snapshot?.cachedInputTokens, 20)
        XCTAssertEqual(aggregate.snapshot?.outputTokens, 30)
        XCTAssertEqual(aggregate.snapshot?.reasoningTokens, 5)
        XCTAssertEqual(aggregate.snapshot?.totalTokens, 115)
    }
}
