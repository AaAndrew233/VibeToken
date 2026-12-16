import Foundation
import XCTest
@testable import VibeToken

final class GeminiCLIUsageAdapterTests: XCTestCase {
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
