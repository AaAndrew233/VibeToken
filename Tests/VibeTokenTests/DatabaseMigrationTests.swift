import Foundation
import GRDB
import XCTest
@testable import VibeToken

final class DatabaseMigrationTests: XCTestCase {
    func testV4UpgradeSeparatesUnmeteredLiveRowsAndPersistsDuplexOnlyOnce() throws {
        let queue = try DatabaseQueue()
        try DatabaseMigratorFactory.make().migrate(queue, upTo: "v4_cache_write_lifetimes")
        let start = Date(timeIntervalSince1970: 1_797_379_200)
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO usage_sources (id, kind, display_name, status, accuracy)
                VALUES ('gemini-cli', 'local_jsonl', 'Gemini CLI', 'online', 'exact');
                INSERT INTO conversations (id, source_id, external_session_hash, model_id)
                VALUES ('gemini-cli:fixture', 'gemini-cli', 'fixture', 'gemini-live-1');
                """)
            try db.execute(sql: """
                INSERT INTO usage_events (
                    idempotency_key, conversation_id, occurred_at, model_id, input_tokens, total_tokens, accuracy
                ) VALUES ('prior', 'gemini-cli:fixture', ?, 'gemini-live-1', 100, 100, 'exact')
                """, arguments: [start])
        }
        let repository = try UsageRepository(database: VibeTokenDatabase(writer: queue))
        let end = start.addingTimeInterval(90)
        let old = try repository.aggregate(source: nil, from: start, through: end)
        XCTAssertEqual(old.snapshot?.totalTokens, 100)
        XCTAssertNil(try XCTUnwrap(old.pricingSnapshots.first).mediaUsage)
        let events = [
            LocalUsageEvent(idempotencyKey: "live", sessionIdentifier: "fixture", model: "gemini-live-1",
                            projectLabel: nil, occurredAt: end,
                            counters: LocalUsageValue.counters(input: 200, cachedInput: 200, cacheWrite: 0,
                                                               output: 100, reasoning: 0),
                            rawSchemaVersion: "test", mediaUsage: MediaUsage(
                                audioInput: 100, cachedAudioInput: 100, visualInput: 100,
                                cachedVisualInput: 100, audioOutput: 100)),
            LocalUsageEvent(idempotencyKey: "duplex", sessionIdentifier: "fixture", model: "gemini-live-duplex-1",
                            projectLabel: nil, occurredAt: end, counters: .zero, rawSchemaVersion: "test",
                            mediaUsage: MediaUsage(audioSeconds: 60, audioVideoSeconds: 20))
        ]
        for _ in 0..<2 {
            try repository.persistLocalEvents(events, sourceIdentifier: "gemini-cli", sourceDisplayName: "Gemini CLI",
                                              sourceKind: "local_jsonl", accuracy: .exact)
        }
        let summary = try repository.aggregate(source: nil, from: start, through: end)
        XCTAssertEqual(summary.pricingSnapshots.count, 3)
        let estimator = CostEstimator(catalog: .officialAPI)
        let cost = try XCTUnwrap(estimator.estimateKnown(for: summary.pricingSnapshots))
        XCTAssertEqual(cost.totalTokens, 600)
        XCTAssertEqual(cost.pricedTokens, 500)
        XCTAssertFalse(cost.isComplete)
        XCTAssertEqual(cost.amounts, [MoneyAmount(micros: 126_620, currencyCode: "USD")])
        let trend = try repository.trend(source: nil, intervals: [
            UsageTrendInterval(bucketStart: start, rangeStart: start, rangeEnd: end)
        ], granularity: .hourly)
        let point = try XCTUnwrap(UsageTrendBuilder.points(from: trend, costEstimator: estimator).first)
        XCTAssertEqual(point.estimatedCosts, cost.amounts)
        XCTAssertFalse(point.isCostComplete)
        XCTAssertEqual(point.totalTokens, 600)
    }

    func testUpgradeKeepsOldUsageAndResumesCacheWriteAccounting() throws {
        let queue = try DatabaseQueue()
        try DatabaseMigratorFactory.make().migrate(queue, upTo: "v3_codex_replay_deduplication")
        let start = Date(timeIntervalSince1970: 1_797_292_800)
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO usage_sources (id, kind, display_name, status, accuracy)
                VALUES ('codex', 'local_jsonl', 'Codex', 'online', 'exact');
                INSERT INTO conversations (id, source_id, external_session_hash, model_id)
                VALUES ('codex:fixture', 'codex', 'fixture', 'gpt-6.3-astra');
                INSERT INTO ingest_checkpoints (
                    source_id, file_identity, canonical_path_hash, byte_offset, current_model,
                    has_cumulative, last_cache_write_tokens, last_total_tokens, last_raw_cumulative_total
                ) VALUES ('codex', 'fixture', 'path', 100, 'gpt-6.3-astra', 1, 100, 100, 100);
                """)
            try db.execute(sql: """
                INSERT INTO usage_events (
                    idempotency_key, conversation_id, occurred_at, model_id, cache_write_tokens, total_tokens, accuracy
                ) VALUES ('prior', 'codex:fixture', ?, 'gpt-6.3-astra', 100, 100, 'exact')
                """, arguments: [start])
        }

        let repository = UsageRepository(database: try VibeTokenDatabase(writer: queue))
        let previous = try XCTUnwrap(repository.checkpoint(fileIdentity: "fixture"))
        XCTAssertEqual(previous.byteOffset, 100)
        XCTAssertEqual(previous.lastCumulative?.cacheWriteTokens, 100)
        XCTAssertEqual(previous.lastCumulative?.longCacheWriteTokens, 0)

        let end = start.addingTimeInterval(60)
        let cumulative = TokenUsageCounters(inputTokens: 0, cachedInputTokens: 0, cacheWriteTokens: 150,
                                            outputTokens: 0, reasoningTokens: 0, totalTokens: 150,
                                            longCacheWriteTokens: 20)
        let event = CodexUsageEvent(idempotencyKey: "next", sessionIdentifier: "fixture",
                                    model: previous.currentModel, occurredAt: end,
                                    counters: cumulative.delta(from: previous.lastCumulative))
        let next = CodexParserState(byteOffset: 200, currentModel: previous.currentModel,
                                    lastCumulative: cumulative, lastRawCumulativeTotal: 150)
        try repository.persist(batch: .init(events: [event], nextState: next, latestSnapshot: nil),
                               fileIdentity: "fixture", canonicalPathHash: "path", sourceDisplayName: "Codex")

        let reopened = UsageRepository(database: try VibeTokenDatabase(writer: queue))
        XCTAssertEqual(try reopened.checkpoint(fileIdentity: "fixture"), next)
        let summary = try reopened.aggregate(source: "codex", from: start, through: end)
        XCTAssertEqual(summary.snapshot?.totalTokens, 150)
        XCTAssertEqual(summary.snapshot?.longCacheWriteTokens, 20)
        // 130 short writes at $10/M and 20 long writes at $20/M.
        let estimator = CostEstimator(catalog: .officialAPI)
        XCTAssertEqual(estimator.estimate(for: summary.pricingSnapshots)?.micros, 1_700)
        let trend = try reopened.trend(source: "codex", intervals: [
            UsageTrendInterval(bucketStart: start, rangeStart: start, rangeEnd: end)
        ], granularity: .hourly)
        let point = try XCTUnwrap(UsageTrendBuilder.points(from: trend, costEstimator: estimator).first)
        XCTAssertEqual(point.totalTokens, 150)
        XCTAssertEqual(point.estimatedCosts.first?.micros, 1_700)
    }

    func testInitialMigrationCreatesRequiredTables() throws {
        let database = try VibeTokenDatabase.inMemory()
        let tables = try database.writer.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name"
            )
        }

        XCTAssertTrue(tables.contains("usage_sources"))
        XCTAssertTrue(tables.contains("conversations"))
        XCTAssertTrue(tables.contains("usage_events"))
        XCTAssertTrue(tables.contains("ingest_checkpoints"))
        XCTAssertTrue(tables.contains("price_rules"))
        XCTAssertTrue(tables.contains("codex_raw_token_records"))

        let conversationColumns = try database.writer.read { db in
            try db.columns(in: "conversations").map(\.name)
        }
        let eventColumns = try database.writer.read { db in
            try db.columns(in: "usage_events").map(\.name)
        }
        let checkpointColumns = try database.writer.read { db in
            try db.columns(in: "ingest_checkpoints").map(\.name)
        }
        XCTAssertTrue(conversationColumns.contains("parent_session_hash"))
        XCTAssertTrue(conversationColumns.contains("forked_from_session_hash"))
        XCTAssertTrue(conversationColumns.contains("replay_token_count"))
        XCTAssertTrue(eventColumns.contains("model_id"))
        XCTAssertTrue(eventColumns.contains("raw_token_ordinal"))
        XCTAssertTrue(eventColumns.contains("replay_fingerprint"))
        XCTAssertTrue(eventColumns.contains("long_cache_write_tokens"))
        XCTAssertTrue(eventColumns.contains("audio_input_tokens"))
        XCTAssertTrue(eventColumns.contains("audio_video_seconds"))
        XCTAssertTrue(checkpointColumns.contains("last_long_cache_write_tokens"))
        XCTAssertTrue(checkpointColumns.contains("current_model"))
        XCTAssertTrue(checkpointColumns.contains("last_total_tokens"))
        XCTAssertTrue(checkpointColumns.contains("raw_token_count"))
        XCTAssertTrue(checkpointColumns.contains("last_raw_cumulative_total"))
    }
}
