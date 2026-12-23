import Foundation
import GRDB
import XCTest
@testable import VibeToken

final class OpenCodeUsageAdapterTests: XCTestCase {
    func testClaudeGlobalAndVertexRecognizeOuterSpeedAndCacheDurations() throws {
        func event(_ provider: String, _ model: String) throws -> LocalUsageEvent {
            let record = """
                {"time":{"created":1797987600000},"providerID":"\(provider)","modelID":"\(model)","speed":"fast",
                 "tokens":{"input":10,"output":5,"cache":{"write":3},"cache_creation":{"ephemeral_1h_input_tokens":3}}}
                """
            return try XCTUnwrap(OpenCodeUsageAdapter.event(
                fromJSONData: Data(record.utf8), fallbackSessionIdentifier: "test", fallbackMessageIdentifier: nil
            ))
        }
        let global = try event("bedrock", "global.anthropic.claude-opus-5-6")
        XCTAssertEqual(global.counters.longCacheWriteTokens, 3)
        XCTAssertNil(PricingCatalog.officialAPI.match(model: try XCTUnwrap(global.model), at: global.occurredAt))
        let vertex = try event("google-vertex-anthropic", "claude-opus-5.6")
        XCTAssertEqual(vertex.counters.longCacheWriteTokens, 3)
        let price = PricingCatalog.officialAPI.match(model: try XCTUnwrap(vertex.model), at: vertex.occurredAt)
        XCTAssertEqual(price?.rate.inputMicrosPerMillion, 8_000_000)
    }

    func testBailianFlashPreservesProviderCurrencyAndPeakHours() throws {
        func event(_ provider: String) throws -> LocalUsageEvent {
            let record = """
                {"time":{"created":1797987600000},"providerID":"\(provider)","modelID":"deepseek-v4.1-flash",
                 "tokens":{"input":10,"output":5,"cache":{"read":4}}}
                """
            return try XCTUnwrap(OpenCodeUsageAdapter.event(
                fromJSONData: Data(record.utf8), fallbackSessionIdentifier: "test", fallbackMessageIdentifier: nil
            ))
        }
        let catalog = PricingCatalog.officialAPI
        let cutover = try Date("2026-12-22T02:00:00Z", strategy: .iso8601)
        for (provider, currency, rate) in [
            ("alibaba-cn", "CNY", PricingCatalog.rate(1_000_000, 4_000_000, 20_000)),
            ("alibaba", "USD", PricingCatalog.rate(150_000, 600_000, 3_000))
        ] {
            let row = try event(provider)
            let id = try XCTUnwrap(row.model)
            XCTAssertEqual(catalog.match(model: id, at: row.occurredAt)?.currencyCode, currency)
            XCTAssertEqual(catalog.match(model: id, at: row.occurredAt)?.rate, rate.scaled(by: 2))
            XCTAssertEqual(catalog.match(model: id, at: row.occurredAt.addingTimeInterval(-1))?.rate, rate)
            XCTAssertNil(catalog.match(model: id, at: cutover.addingTimeInterval(-1)))
            XCTAssertEqual(catalog.match(model: id, at: cutover)?.rate, rate.scaled(by: 2))
            XCTAssertEqual(catalog.match(model: id + "-1214", at: cutover)?.currencyCode, currency)
            XCTAssertNil(catalog.match(model: id + "-1017", at: cutover))
            XCTAssertNil(catalog.match(model: id + "-fast", at: cutover))
        }
        XCTAssertNil(catalog.match(model: try XCTUnwrap(event("other").model), at: cutover))
        XCTAssertEqual(catalog.match(model: try XCTUnwrap(event("opencode").model), at: cutover)?.rate,
                       PricingCatalog.rate(120_000, 480_000, 2_400))
    }

    func testConsoleProviderAcceptsArkRawUsageBeforeCheckingTotals() throws {
        let record = """
            {"time":{"created":1797379200000},"modelID":"doubao-seed-2-2-turbo-261215","tokens":{
             "prompt_tokens":80,"completion_tokens":10,"prompt_tokens_details":{
              "cached_tokens":30,"audio_tokens":20,"audio_cached_tokens":5}}}
            """
        let event = try XCTUnwrap(OpenCodeUsageAdapter.event(
            fromJSONData: Data(record.utf8), fallbackSessionIdentifier: "test", fallbackMessageIdentifier: nil
        ))
        XCTAssertEqual(event.counters.totalTokens, 90)
        XCTAssertEqual(event.counters.cachedInputTokens, 30)
        XCTAssertEqual(event.mediaUsage, MediaUsage(audioInput: 15, cachedAudioInput: 5))
        let partial = record.replacingOccurrences(of: #","audio_cached_tokens":5"#, with: "")
        let unpriced = try XCTUnwrap(OpenCodeUsageAdapter.event(
            fromJSONData: Data(partial.utf8), fallbackSessionIdentifier: "test", fallbackMessageIdentifier: nil
        ))
        XCTAssertEqual(unpriced.counters.totalTokens, 90)
        XCTAssertEqual(unpriced.model, "doubao-seed-2-2-turbo-261215-unpriced")
        XCTAssertNil(unpriced.mediaUsage)
    }

    func testConsoleProviderIsRequiredForRoutePricesAndCacheWritesCountOnce() throws {
        func event(_ provider: String, _ model: String, _ tier: String) throws -> LocalUsageEvent {
            let record = #"{"time":{"created":1797379200000},"providerID":"\#(provider)","modelID":"\#(model)","service_tier":"\#(tier)","tokens":{"input":10,"output":5,"cache":{"read":4,"write":3}}}"#
            return try XCTUnwrap(OpenCodeUsageAdapter.event(
                fromJSONData: Data(record.utf8), fallbackSessionIdentifier: "test", fallbackMessageIdentifier: nil
            ))
        }
        let console = try event("opencode", "qwen3.8-flash", "standard")
        let other = try event("other", "qwen3.8-flash", "standard")
        XCTAssertEqual(console.model, "opencode/qwen3.8-flash")
        XCTAssertEqual(console.counters.totalTokens, 22)
        XCTAssertEqual(console.counters.cacheWriteTokens, 3)
        XCTAssertEqual(console.counters.cachedInputTokens, 4)
        XCTAssertEqual(other.model, "qwen3.8-flash")
        XCTAssertEqual(try event("opencode", "gpt-6.3-astra", "priority").model, "gpt-6.3-astra-priority")
        XCTAssertEqual(try event("opencode", "deepseek-v4.1-flash-fast", "default").model,
                       "opencode/deepseek-v4.1-flash-fast")
        let ambiguous = try event("opencode", "deepseek-v4.1-flash", "fast")
        XCTAssertNil(PricingCatalog.officialAPI.match(model: try XCTUnwrap(ambiguous.model), at: ambiguous.occurredAt))
        XCTAssertEqual(try event("opencode", "qwen3.8-flash", "priority").idempotencyKey, console.idempotencyKey)
    }

    func testReadsSQLiteInPagesAndPicksUpNewRowsWithoutChangingSourceData() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dataRoot = temporaryDirectory.appendingPathComponent("opencode", isDirectory: true)
        try FileManager.default.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let sourceQueue = try DatabaseQueue(path: dataRoot.appendingPathComponent("opencode.db").path)
        try await sourceQueue.write { database in
            try database.create(table: "message") { table in
                table.column("id", .text).primaryKey()
                table.column("session_id", .text).notNull()
                table.column("data", .text).notNull()
            }
            for index in 1...3 {
                try database.execute(
                    sql: "INSERT INTO message (id, session_id, data) VALUES (?, ?, ?)",
                    arguments: [
                        "message-\(index)",
                        "session-\(index)",
                        Self.openCodeMessage(id: index, input: index * 10)
                    ]
                )
            }
        }

        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let adapter = OpenCodeUsageAdapter(
            configuration: makeTestConfiguration(dataRoot: temporaryDirectory),
            repository: repository,
            dataRoot: dataRoot,
            databasePageSize: 2
        )
        try await adapter.ingestRecentSessions(now: Date())

        var aggregate = try repository.aggregate(
            source: "opencode",
            from: Date().addingTimeInterval(-60),
            through: Date().addingTimeInterval(60)
        )
        XCTAssertEqual(aggregate.snapshot?.inputTokens, 60)
        XCTAssertEqual(aggregate.snapshot?.cachedInputTokens, 15)
        XCTAssertEqual(aggregate.snapshot?.outputTokens, 21)
        XCTAssertEqual(aggregate.snapshot?.reasoningTokens, 6)
        XCTAssertEqual(aggregate.sessionCount, 3)

        try await sourceQueue.write { database in
            try database.execute(
                sql: "INSERT INTO message (id, session_id, data) VALUES (?, ?, ?)",
                arguments: ["message-4", "session-4", Self.openCodeMessage(id: 4, input: 40)]
            )
        }
        try await adapter.ingestRecentSessions(now: Date())
        aggregate = try repository.aggregate(
            source: "opencode",
            from: Date().addingTimeInterval(-60),
            through: Date().addingTimeInterval(60)
        )
        XCTAssertEqual(aggregate.snapshot?.totalTokens, 156)
        XCTAssertEqual(aggregate.sessionCount, 4)

        let sourceCount = try await sourceQueue.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM message")
        }
        XCTAssertEqual(sourceCount, 4)
    }

    func testFallsBackToLegacyJSONMessages() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dataRoot = temporaryDirectory.appendingPathComponent("opencode", isDirectory: true)
        let messages = dataRoot.appendingPathComponent("storage/message/ses_legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: messages, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        try Self.openCodeMessage(id: 1, input: 10).write(
            to: messages.appendingPathComponent("msg_1.json"),
            atomically: true,
            encoding: .utf8
        )

        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let adapter = OpenCodeUsageAdapter(
            configuration: makeTestConfiguration(dataRoot: temporaryDirectory),
            repository: repository,
            dataRoot: dataRoot
        )
        try await adapter.ingestRecentSessions(now: Date())
        let aggregate = try repository.aggregate(
            source: "opencode",
            from: Date().addingTimeInterval(-60),
            through: Date().addingTimeInterval(60)
        )
        XCTAssertEqual(aggregate.snapshot?.totalTokens, 24)
        XCTAssertEqual(aggregate.sessionCount, 1)
    }

    private static func openCodeMessage(id: Int, input: Int) -> String {
        let created = Int64(Date().timeIntervalSince1970 * 1_000)
        return """
        {"id":"message-\(id)","role":"assistant","time":{"created":\(created)},"modelID":"provider/model-\(id)","tokens":{"input":\(input),"output":7,"reasoning":2,"cache":{"read":5}},"path":{"root":"/Users/test/OpenProject"}}
        """
    }
}
