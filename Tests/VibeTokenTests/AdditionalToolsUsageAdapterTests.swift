import Foundation
import GRDB
import XCTest
@testable import VibeToken

final class AdditionalToolsUsageAdapterTests: XCTestCase {
    func testKimiWireKeepsWritesOutOfInputAcrossBothFormats() throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        func parse(_ path: String, _ lines: String) throws -> [LocalUsageEvent] {
            let file = home.appendingPathComponent(path)
            try write(lines + "\n", to: file)
            return try FileUsageParser.kimiEvents(fileURL: file, roots: [],
                                                 configuration: makeTestConfiguration(dataRoot: home),
                                                 homeDirectory: home)
        }
        let current = try parse("fixture/agents/main/wire.jsonl", """
            {"type":"usage.record","model":"k3.2-flash","provider":"kimi-code-plan-cn","time":"2026-12-23T00:00:00Z","prompt_cache_options":{"ttl":"1h"},"usage":{"inputOther":10,"inputCacheCreation":7,"inputCacheRead":2,"output":5}}
            {"type":"usage.record","model":"k3.2-flash","time":"2026-12-23T00:01:00Z","usage":{"inputOther":10,"inputCacheCreation":7,"inputCacheRead":2,"output":5}}
            """)
        XCTAssertEqual(current.count, 2)
        let first = try XCTUnwrap(current.first)
        XCTAssertEqual(first.counters.totalTokens, 24)
        XCTAssertEqual(first.counters.inputTokens, 10)
        XCTAssertEqual(first.counters.cacheWriteTokens, 7)
        XCTAssertEqual(first.counters.longCacheWriteTokens, 7)
        XCTAssertEqual(current.last?.counters.longCacheWriteTokens, 0)
        XCTAssertEqual(PricingCatalog.officialAPI.match(model: try XCTUnwrap(first.model), at: first.occurredAt)?.currencyCode, "CNY")
        let legacy = try parse("legacy/wire.jsonl", """
            {"timestamp":"2026-12-23T00:01:00Z","type":"StatusUpdate","payload":{"model":"kimi-k3","token_usage":{"input_other":10,"input_cache_creation":7,"input_cache_read":2,"output":5,"cache_creation":{"ephemeral_5m_input_tokens":4,"ephemeral_1h_input_tokens":3}}}}
            """)
        let counters = try XCTUnwrap(legacy.first?.counters)
        XCTAssertEqual(counters.inputTokens, 10)
        XCTAssertEqual(counters.cacheWriteTokens, 7)
        XCTAssertEqual(counters.longCacheWriteTokens, 3)
        XCTAssertEqual(counters.totalTokens, 24)
    }

    func testOpenClawAndOpenCodeKeepSplitWritesAndReportedModel() throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent("example.jsonl")
        try write("""
            {"type":"message","timestamp":"2026-12-23T00:02:00Z","message":{"role":"assistant","model":"auto","responseModel":"k3.2-flash","provider":"moonshotai-cn","usage":{"input":12,"cacheRead":3,"cacheWrite":7,"cache_creation":{"ephemeral_1h_input_tokens":4,"ephemeral_5m_input_tokens":3}}}}
            {"type":"message","timestamp":"2026-12-23T00:03:00Z","message":{"role":"assistant","model":"opus","response_model":"claude-opus-5-6","usage":{"input":9,"output":2}}}

            """, to: url)
        let rows = try FileUsageParser.openClawEvents(fileURL: url, configuration: makeTestConfiguration(dataRoot: home))
        XCTAssertEqual(rows.map(\.model), ["moonshotai-cn/k3.2-flash", "claude-opus-5-6"])
        XCTAssertEqual(rows.first?.counters.longCacheWriteTokens, 4)
        XCTAssertEqual(rows.first?.counters.totalTokens, 22)
        let data = """
            {"time":{"created":1797987600000},"modelID":"kimi-k3.2-flash","prompt_cache_options":{"ttl":"1h"},
             "tokens":{"input":12,"cache":{"write":7,"read":3}}}
            """
        let row = try XCTUnwrap(OpenCodeUsageAdapter.event(
            fromJSONData: Data(data.utf8), fallbackSessionIdentifier: "test", fallbackMessageIdentifier: nil
        ))
        XCTAssertEqual(row.counters.longCacheWriteTokens, 7)
        XCTAssertEqual(row.counters.totalTokens, 22)
    }

    func testOpenClawPreservesSameModelRouteAndTierButNotAcrossReroutes() throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent("routing.jsonl")
        let requests = [
            ("relay/moonshotai-cn/kimi-k3.2-flash", "kimi-k3.2-flash"),
            ("gpt-6.3-astra-fast", "gpt-6.3-astra"),
            ("gpt-6.3-astra-fast", "claude-opus-5-6"),
            ("gpt-6.3-astra-fast", "gpt-6.3-astra-batch"),
            ("claude-sonnet-5-5", "unknown"),
            ("kimi-code-plan-cn/k3.2-flash", "kimi-k3.2-flash"),
            ("relay/moonshotai-cn/kimi-k3.2-flash", "k3.2-flash"),
            ("moonshotai-cn/kimi-k3.2-flash", "kimi-k3.1-pro")
        ]
        let lines = requests.map { model, response in
            #"{"type":"message","timestamp":"2026-12-23T00:03:00Z","message":{"role":"assistant","model":"\#(model)","responseModel":"\#(response)","usage":{"input":8}}}"#
        }
        try write(lines.joined(separator: "\n") + "\n", to: url)
        let rows = try FileUsageParser.openClawEvents(fileURL: url, configuration: makeTestConfiguration(dataRoot: home))
        XCTAssertEqual(rows.map(\.model), [requests[0].0, requests[1].0, requests[2].1, requests[3].1,
                                         requests[4].0, requests[5].0, requests[6].0, requests[7].1])
        let currencies = try rows.map { row in
            PricingCatalog.officialAPI.match(model: try XCTUnwrap(row.model), at: row.occurredAt)?.currencyCode
        }
        XCTAssertEqual(currencies, ["CNY", "USD", "USD", "USD", "USD", "CNY", "CNY", "USD"])
    }

    func testTierUsesAntigravityResponseModelBeforeDisplayName() throws {
        func event(display: String, response: String) throws -> LocalUsageEvent {
            let usage: [String: Any] = ["inputTokens": 10, "outputTokens": 5, "serviceTier": "priority"]
            let chat: [String: Any] = [
                "modelDisplayName": display, "responseModel": response,
                "chatStartMetadata": ["createdAt": "2026-12-16T01:00:00Z"], "retryInfos": [["usage": usage]]
            ]
            return try XCTUnwrap(AntigravityExportParser.events(
                ["generatorMetadata": [["chatModel": chat]]], cascadeIdentifier: "fixture", historyStart: .distantPast
            ).first)
        }
        let routed = try event(display: "Auto", response: "gemini-4-carbon-high")
        XCTAssertEqual(routed.model, "gemini-4-carbon-high-priority")
        XCTAssertEqual(PricingCatalog.officialAPI.match(model: try XCTUnwrap(routed.model), at: routed.occurredAt)?
            .rate.inputMicrosPerMillion, 7_200_000)
        let fallback = try event(display: "Gemini 4 Carbon (High)", response: "unknown")
        XCTAssertEqual(fallback.model, "Gemini 4 Carbon (High)-priority")
        let unmapped = try event(display: "Gemini 4 Carbon (High)", response: "new-model")
        XCTAssertNil(PricingCatalog.officialAPI.match(model: try XCTUnwrap(unmapped.model), at: unmapped.occurredAt))
    }

    func testTierOnGrokModelOverridesTurnTier() throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let url = home.appendingPathComponent("demo/session/updates.jsonl")
        try write(
            #"{"timestamp":"2026-12-16T01:00:00Z","params":{"update":{"sessionUpdate":"turn_completed","usage":{"serviceTier":"priority","modelUsage":{"grok-4.7":{"inputTokens":10,"service_tier":"standard"},"grok-4.6":{"inputTokens":15}}}}}}"#,
            to: url
        )
        let events = try FileUsageParser.grokEvents(fileURL: url, configuration: makeTestConfiguration(dataRoot: home))
        XCTAssertEqual(events.map(\.model), ["grok-4.6-priority", "grok-4.7"])
    }

    func testOpenClawArkAudioSurvivesIngestionWithoutDoubleChargingCacheHits() async throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_797_465_600)
        let usage = #"{"prompt_tokens":80,"completion_tokens":10,"prompt_tokens_details":{"audio_tokens":20,"cached_tokens":30,"audio_cached_tokens":5}}"#
        let message = #"{"role":"assistant","model":"doubao-seed-2-2-turbo-261215","usage":\#(usage)}"#
        try write(
            #"{"id":"ark","type":"message","timestamp":"2026-12-17T00:00:00Z","message":\#(message)}"#,
            to: home.appendingPathComponent(".openclaw/agents/default/sessions/fixture.jsonl")
        )
        let repository = try UsageRepository(database: VibeTokenDatabase.inMemory())
        let adapter = FileUsageAdapter(tool: .openClaw, configuration: makeTestConfiguration(dataRoot: home),
                                       repository: repository, homeDirectory: home, environment: [:])
        try await adapter.ingestRecentSessions(now: now)
        let usageRows = try repository.aggregate(source: adapter.sourceIdentifier, from: now, through: now)
        XCTAssertEqual(usageRows.snapshot?.totalTokens, 90)
        XCTAssertEqual(usageRows.pricingSnapshots.first?.mediaUsage, MediaUsage(audioInput: 15, cachedAudioInput: 5))
        // 35 × 3 + 15 × 45 + 25 × 0.15 + 5 × 2.25 + 10 × 15 = 945 微元。
        XCTAssertEqual(CostEstimator(catalog: .officialAPI).estimate(for: usageRows.pricingSnapshots),
                       MoneyAmount(micros: 945, currencyCode: "CNY"))
    }

    func testAllFileToolsParseExactUsageAndRemainIdempotent() async throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let microseconds = Int64(Date().timeIntervalSince1970 * 1_000_000)

        try write(
            #"{"info":{"cwd":"/Users/test/GrokProject"},"current_model_id":"grok-model"}"#,
            to: home.appendingPathComponent(".grok/sessions/project/session/summary.json")
        )
        try write(
            """
            {"timestamp":"\(timestamp)","params":{"update":{"sessionUpdate":"turn_completed","usage":{"inputTokens":100,"cachedReadTokens":20,"outputTokens":40,"reasoningTokens":10}}}}
            """,
            to: home.appendingPathComponent(".grok/sessions/project/session/updates.jsonl")
        )
        try write(
            """
            {"id":"open-1","type":"message","timestamp":"\(timestamp)","message":{"role":"assistant","model":"open-model","usage":{"input":10,"output":5,"cacheRead":2}}}
            """,
            to: home.appendingPathComponent(".openclaw/agents/default/sessions/open.jsonl")
        )
        try write(
            """
            {"type":"session","id":"pi-session","cwd":"/Users/test/PiProject"}
            {"id":"pi-1","type":"message","timestamp":"\(timestamp)","message":{"role":"assistant","model":"pi-model","usage":{"input":10,"output":5,"cacheRead":2,"cacheWrite":3}}}
            """,
            to: home.appendingPathComponent(".pi/agent/sessions/project/pi.jsonl")
        )
        try write(
            """
            {"uuid":"qwen-1","type":"assistant","timestamp":"\(timestamp)","cwd":"/Users/test/QwenProject","model":"qwen-model","usageMetadata":{"promptTokenCount":100,"cachedContentTokenCount":20,"candidatesTokenCount":50,"thoughtsTokenCount":10}}
            """,
            to: home.appendingPathComponent(".qwen/tmp/project/chats/qwen.jsonl")
        )
        try write(
            """
            {"type":"usage.record","model":"kimi-model","time":\(Int64(Date().timeIntervalSince1970 * 1_000)),"usage":{"inputOther":10,"inputCacheCreation":3,"inputCacheRead":2,"output":5}}
            """,
            to: home.appendingPathComponent(
                ".kimi-code/sessions/wd_KimiProject_abcd/session_1/agents/main/wire.jsonl"
            )
        )
        try write(
            """
            {"id":"amp-session","created":"\(timestamp)","messages":[{"role":"user"},{"role":"assistant","usage":{"cacheReadInputTokens":2}}],"usageLedger":{"events":[{"id":"amp-1","timestamp":"\(timestamp)","model":"amp-model","toMessageId":1,"tokens":{"input":10,"output":5}}]}}
            """,
            to: home.appendingPathComponent(".local/share/amp/threads/T-amp.json")
        )
        try write(
            """
            {"type":"message","timestamp":"\(timestamp)","message":{"role":"user"}}
            """,
            to: home.appendingPathComponent(".factory/sessions/work-DroidProject/droid.jsonl")
        )
        try write(
            #"{"model":"droid-model","tokenUsage":{"inputTokens":100,"cacheReadTokens":20,"outputTokens":40,"thinkingTokens":10}}"#,
            to: home.appendingPathComponent(".factory/sessions/work-DroidProject/droid.settings.json")
        )
        try write(
            #"{"metadata":{"cwd":"/Users/test/TraeProject","model_name":"trae-model"}}"#,
            to: home.appendingPathComponent("Library/Caches/trae-cli/sessions/trae/session.json")
        )
        try write(
            """
            {"traceID":"trace-1","startTime":\(microseconds),"tags":[{"key":"model.name","value":"trae-model"},{"key":"usage.input_tokens","value":10},{"key":"usage.output_tokens","value":5},{"key":"usage.cache_read_tokens","value":2},{"key":"usage.reasoning_tokens","value":1}]}
            """,
            to: home.appendingPathComponent("Library/Caches/trae-cli/sessions/trae/traces.jsonl")
        )

        let expectedTotals: [FileUsageTool: Int64] = [
            .grok: 140,
            .openClaw: 17,
            .pi: 20,
            .qwenCode: 150,
            .kimiCode: 20,
            .amp: 17,
            .droid: 140,
            .traeCLI: 18
        ]
        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let configuration = makeTestConfiguration(dataRoot: home)

        for tool in FileUsageTool.allCases {
            for _ in 0..<2 {
                let adapter = FileUsageAdapter(
                    tool: tool,
                    configuration: configuration,
                    repository: repository,
                    homeDirectory: home,
                    environment: [:]
                )
                let isDiscovered = await adapter.discover()
                XCTAssertTrue(isDiscovered, "\(tool) should be discovered")
                try await adapter.ingestRecentSessions(now: Date())
            }
            let aggregate = try aggregate(repository, source: tool.sourceIdentifier)
            XCTAssertEqual(aggregate.snapshot?.totalTokens, expectedTotals[tool], "\(tool)")
            XCTAssertEqual(
                aggregate.snapshot?.accuracy,
                tool == .droid ? .derived : .exact,
                "\(tool)"
            )
        }
    }

    func testDroidAttributesOnlyObservedGrowthToTheLaterRefresh() async throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let sessionDirectory = home.appendingPathComponent(
            ".factory/sessions/work-DroidProject",
            isDirectory: true
        )
        let settingsURL = sessionDirectory.appendingPathComponent("droid.settings.json")
        let firstObservedAt = Date().addingTimeInterval(-2 * 24 * 60 * 60)
        let secondObservedAt = Date()
        try write(
            #"{"model":"droid-model","tokenUsage":{"inputTokens":100,"outputTokens":40}}"#,
            to: settingsURL
        )
        try FileManager.default.setAttributes(
            [.modificationDate: firstObservedAt],
            ofItemAtPath: settingsURL.path
        )

        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let adapter = FileUsageAdapter(
            tool: .droid,
            configuration: makeTestConfiguration(dataRoot: home),
            repository: repository,
            homeDirectory: home,
            environment: [:]
        )
        try await adapter.ingestRecentSessions(now: firstObservedAt)

        try write(
            #"{"model":"droid-model","tokenUsage":{"inputTokens":130,"outputTokens":50}}"#,
            to: settingsURL
        )
        try FileManager.default.setAttributes(
            [.modificationDate: secondObservedAt],
            ofItemAtPath: settingsURL.path
        )
        try await adapter.ingestRecentSessions(now: secondObservedAt)

        let allUsage = try repository.aggregate(
            source: FileUsageTool.droid.sourceIdentifier,
            from: firstObservedAt.addingTimeInterval(-60),
            through: secondObservedAt.addingTimeInterval(60)
        )
        XCTAssertEqual(allUsage.snapshot?.totalTokens, 180)
        XCTAssertEqual(allUsage.snapshot?.accuracy, .derived)

        let recentUsage = try repository.aggregate(
            source: FileUsageTool.droid.sourceIdentifier,
            from: secondObservedAt.addingTimeInterval(-60),
            through: secondObservedAt.addingTimeInterval(60)
        )
        XCTAssertEqual(recentUsage.snapshot?.totalTokens, 40)

        try await adapter.ingestRecentSessions(now: secondObservedAt)
        let idempotentUsage = try repository.aggregate(
            source: FileUsageTool.droid.sourceIdentifier,
            from: firstObservedAt.addingTimeInterval(-60),
            through: secondObservedAt.addingTimeInterval(60)
        )
        XCTAssertEqual(idempotentUsage.snapshot?.totalTokens, 180)

        let rollbackObservedAt = secondObservedAt.addingTimeInterval(30)
        try write(
            #"{"model":"droid-model","tokenUsage":{"inputTokens":10,"outputTokens":5}}"#,
            to: settingsURL
        )
        try FileManager.default.setAttributes(
            [.modificationDate: rollbackObservedAt],
            ofItemAtPath: settingsURL.path
        )
        try await adapter.ingestRecentSessions(now: rollbackObservedAt)
        let rollbackIgnoredUsage = try repository.aggregate(
            source: FileUsageTool.droid.sourceIdentifier,
            from: firstObservedAt.addingTimeInterval(-60),
            through: rollbackObservedAt.addingTimeInterval(60)
        )
        XCTAssertEqual(rollbackIgnoredUsage.snapshot?.totalTokens, 180)
    }

    func testAllSQLiteToolsParseExactUsageAndDimAgentDropsForkReplay() async throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let milliseconds = Int64(Date().timeIntervalSince1970 * 1_000)
        let seconds = Date().timeIntervalSince1970

        let dimURL = home.appendingPathComponent(".dimcode/v2/dimcode.sqlite")
        try FileManager.default.createDirectory(
            at: dimURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let dimQueue = try DatabaseQueue(path: dimURL.path)
        try await dimQueue.write { database in
            try database.execute(sql: "CREATE TABLE sessions (sessionId TEXT, cwd TEXT)")
            try database.execute(sql: """
                CREATE TABLE usage_ledger (
                    ledgerId TEXT, runId TEXT, providerId TEXT, modelId TEXT,
                    sessionId TEXT, usage TEXT, cost REAL, createdAt TEXT
                )
                """)
            try database.execute(
                sql: "INSERT INTO sessions VALUES (?, ?)",
                arguments: ["dim-session", "/Users/test/DimProject"]
            )
            let usage = #"{"promptTokens":100,"cacheReadTokens":20,"completionTokens":40}"#
            for ledgerID in ["original-entry", "ledger_12345678-1234-1234-1234-123456789abc"] {
                try database.execute(
                    sql: "INSERT INTO usage_ledger VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                    arguments: [
                        ledgerID, "run-1", "provider", "dim-model",
                        "dim-session", usage, 0, timestamp
                    ]
                )
            }
        }

        let mimoURL = home.appendingPathComponent(".local/share/mimocode/mimocode.db")
        try FileManager.default.createDirectory(
            at: mimoURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let mimoQueue = try DatabaseQueue(path: mimoURL.path)
        try await mimoQueue.write { database in
            try database.execute(sql: "CREATE TABLE session (id TEXT, directory TEXT)")
            try database.execute(sql: "CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT)")
            try database.execute(sql: "INSERT INTO session VALUES ('mimo-session', '/Users/test/MiMoProject')")
            try database.execute(
                sql: "INSERT INTO message VALUES (?, ?, ?, ?)",
                arguments: [
                    "mimo-message", "mimo-session", milliseconds,
                    """
                    {"role":"assistant","modelID":"mimo-model","time":{"created":\(milliseconds)},"tokens":{"input":10,"output":5,"reasoning":1,"cache":{"read":2,"write":3}}}
                    """
                ]
            )
        }

        let hermesURL = home.appendingPathComponent(".hermes/state.db")
        try FileManager.default.createDirectory(
            at: hermesURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let hermesQueue = try DatabaseQueue(path: hermesURL.path)
        try await hermesQueue.write { database in
            try database.execute(sql: """
                CREATE TABLE sessions (
                    id TEXT, model TEXT, started_at REAL, input_tokens INTEGER,
                    output_tokens INTEGER, cache_read_tokens INTEGER, reasoning_tokens INTEGER
                )
                """)
            try database.execute(
                sql: "INSERT INTO sessions VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: ["hermes-session", "hermes-model", seconds, 10, 5, 2, 1]
            )
        }

        let zCodeURL = home.appendingPathComponent(".zcode/cli/db/db.sqlite")
        try FileManager.default.createDirectory(
            at: zCodeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let zCodeQueue = try DatabaseQueue(path: zCodeURL.path)
        try await zCodeQueue.write { database in
            try database.execute(sql: "CREATE TABLE session (id TEXT, directory TEXT)")
            try database.execute(sql: "CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT)")
            try database.execute(sql: "INSERT INTO session VALUES ('z-session', '/Users/test/ZProject')")
            try database.execute(
                sql: "INSERT INTO message VALUES (?, ?, ?, ?)",
                arguments: [
                    "z-message", "z-session", milliseconds,
                    #"{"role":"assistant","modelID":"z-model","tokens":{"input":100,"output":40,"reasoning":10,"cache":{"read":20}},"path":{"root":"/Users/test/ZProject"}}"#
                ]
            )
        }

        let expectedTotals: [SQLiteUsageTool: Int64] = [
            .dimAgent: 140,
            .mimoCode: 21,
            .hermes: 18,
            .zCode: 140
        ]
        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let configuration = makeTestConfiguration(dataRoot: home)
        for tool in SQLiteUsageTool.allCases {
            let adapter = SQLiteUsageAdapter(
                tool: tool,
                configuration: configuration,
                repository: repository,
                homeDirectory: home,
                environment: [:]
            )
            let isDiscovered = await adapter.discover()
            XCTAssertTrue(isDiscovered, "\(tool) should be discovered")
            try await adapter.ingestRecentSessions(now: Date())
            let aggregate = try aggregate(repository, source: tool.sourceIdentifier)
            XCTAssertEqual(aggregate.snapshot?.totalTokens, expectedTotals[tool], "\(tool)")
            XCTAssertEqual(aggregate.snapshot?.accuracy, .exact, "\(tool)")
        }
    }

    func testAntigravityParsesOfflineProtobufDatabase() async throws {
        let home = try makeTemporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let databaseURL = home.appendingPathComponent(
            ".gemini/antigravity/conversations/cascade.db"
        )
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let sourceQueue = try DatabaseQueue(path: databaseURL.path)
        let now = Date()
        try await sourceQueue.write { database in
            try database.execute(sql: "CREATE TABLE gen_metadata (idx INTEGER, data BLOB)")
            try database.execute(sql: "CREATE TABLE trajectory_metadata_blob (data BLOB)")
            try database.execute(
                sql: "INSERT INTO gen_metadata VALUES (?, ?)",
                arguments: [0, Self.antigravityGeneratorMetadata(now: now)]
            )
            try database.execute(
                sql: "INSERT INTO trajectory_metadata_blob VALUES (?)",
                arguments: [Self.protobufBytes(field: 1, value: Self.protobufString(
                    field: 1,
                    value: "file:///Users/test/GravityProject"
                ))]
            )
        }

        let database = try VibeTokenDatabase.inMemory()
        let repository = UsageRepository(database: database)
        let adapter = AntigravityUsageAdapter(
            configuration: makeTestConfiguration(dataRoot: home),
            repository: repository,
            homeDirectory: home
        )
        let isDiscovered = await adapter.discover()
        XCTAssertTrue(isDiscovered)
        try await adapter.ingestRecentSessions(now: now)

        let aggregate = try aggregate(repository, source: "antigravity")
        XCTAssertEqual(aggregate.snapshot?.totalTokens, 18)
        XCTAssertEqual(aggregate.snapshot?.model, "gravity-model")
        XCTAssertEqual(aggregate.snapshot?.accuracy, .exact)
    }

    private func aggregate(
        _ repository: UsageRepository,
        source: String
    ) throws -> UsageAggregation {
        try repository.aggregate(
            source: source,
            from: Date().addingTimeInterval(-60),
            through: Date().addingTimeInterval(60)
        )
    }

    private func makeTemporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ text: String, to fileURL: URL) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try (text + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private static func antigravityGeneratorMetadata(now: Date) -> Data {
        let usage = protobufVarint(field: 2, value: 10)
            + protobufVarint(field: 3, value: 5)
            + protobufVarint(field: 5, value: 2)
            + protobufVarint(field: 9, value: 1)
            + protobufString(field: 11, value: "gravity-response")
        let timestamp = protobufVarint(field: 1, value: UInt64(now.timeIntervalSince1970))
        let startMetadata = protobufBytes(field: 4, value: timestamp)
        let chatModel = protobufBytes(field: 4, value: usage)
            + protobufBytes(field: 9, value: startMetadata)
            + protobufString(field: 21, value: "gravity-model")
        return protobufBytes(field: 1, value: chatModel)
    }

    private static func protobufString(field: Int, value: String) -> Data {
        protobufBytes(field: field, value: Data(value.utf8))
    }

    private static func protobufBytes(field: Int, value: Data) -> Data {
        protobufVarintValue(UInt64(field << 3 | 2))
            + protobufVarintValue(UInt64(value.count))
            + value
    }

    private static func protobufVarint(field: Int, value: UInt64) -> Data {
        protobufVarintValue(UInt64(field << 3)) + protobufVarintValue(value)
    }

    private static func protobufVarintValue(_ value: UInt64) -> Data {
        var value = value
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7f)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while value != 0
        return Data(bytes)
    }
}
