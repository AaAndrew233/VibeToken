import XCTest

@testable import VibeToken

final class AgentQuotaTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testResetAndAgeInvalidateOnlyTheAffectedWindow() {
        let short = AgentQuotaWindow(
            bucket: "codex", minutes: 300, remaining: 0, reset: now, observed: now.addingTimeInterval(-5))
        let week = AgentQuotaWindow(
            bucket: "codex", minutes: 10080, remaining: 67, reset: now.addingTimeInterval(8000), observed: now)
        let account = AgentQuotaAccount(id: "account-1", identified: true, windows: [short, week])
        let group = AgentQuotaGroup(id: "codex", name: "Codex", supported: true, accounts: [account])
        XCTAssertEqual(account.status(at: now), .pending)
        XCTAssertEqual(group.firstReset(at: now)?.window, week)
        XCTAssertNil(group.firstReset(at: now.addingTimeInterval(3600)))
        XCTAssertEqual(group.available(at: now), 0)
        var previouslyAllowed = account
        previouslyAllowed.usageAllowed = true
        XCTAssertEqual(previouslyAllowed.status(at: now), .pending)
    }

    func testDifferentAccountsRequireComparableWeights() throws {
        func account(_ id: String, _ percent: Double, _ capacity: Double?, identified: Bool = true) -> AgentQuotaAccount
        {
            .init(
                id: id, identified: identified,
                windows: [
                    .init(bucket: "a", minutes: 300, remaining: percent, reset: nil, observed: now, capacity: capacity)
                ])
        }
        func group(_ other: AgentQuotaAccount) -> AgentQuotaGroup {
            .init(id: "a", name: "A", supported: true, accounts: [account("first", 0, 300), other])
        }
        XCTAssertEqual(group(account("second", 100, 100)).combinedWindows(at: now)?.first?.remaining, 25)
        XCTAssertNil(group(account("second", 100, nil)).combinedWindows(at: now))
        XCTAssertNil(group(account("profile", 100, 100, identified: false)).combinedWindows(at: now))
    }

    func testCodexOfficialResponseDeduplicatesLegacyAndHonorsVerdict() throws {
        let raw =
            #"{"accountId":"fixture","ordinaryUsageAllowed":false,"rateLimits":{"limitId":"codex","primary":{"usedPercent":25,"windowDurationMins":300}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":40,"windowDurationMins":300}},"review":{"secondary":{"usedPercent":12,"windowDurationMins":10080}}}}"#
        let account = try CodexQuotaQuery.decode(Data(raw.utf8), profile: "local", now: now)
        XCTAssertEqual(account.windows.map(\.remaining), [60, 88])
        XCTAssertEqual(account.status(at: now), .limited)
        XCTAssertTrue(account.identified)
        XCTAssertNotEqual(account.id, "fixture")
    }

    func testCodexStdioClientHandshakeAndTimeoutWithLocalStub() throws {
        let root = try temporaryDirectory()
        let stub = root.appendingPathComponent("codex-fixture")
        let script = #"""
            #!/bin/sh
            read -r line; case "$line" in *initialize*) ;; *) exit 1 ;; esac
            echo '{"id":1,"result":{}}'
            read -r line; read -r line
            if [ "$1" != app-server ] || [ "$2" != -c ] || [ "$3" != 'model_provider="openai"' ]; then
                echo '{"id":2,"result":{"account":null,"requiresOpenaiAuth":false}}'; exit 0
            fi
            echo '{"id":2,"result":{"account":{"type":"chatgpt"}}}'
            read -r line; case "$line" in *rateLimits*) ;; *) exit 2 ;; esac
            echo '{"id":3,"result":{"rateLimits":{"primary":{"usedPercent":70,"windowDurationMins":300}}}}'
            """#
        try Data(script.utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        XCTAssertEqual(try CodexQuotaQuery.query(executable: stub, home: root).windows.first?.remaining, 30)
        let stall = root.appendingPathComponent("stall")
        try Data("#!/bin/sh\nexec /bin/sleep 5\n".utf8).write(to: stall)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stall.path)
        XCTAssertThrowsError(try CodexQuotaQuery.query(executable: stall, home: root, timeout: 0.1))
    }

    func testCodexLocalProfilesRejectRelaysAndIgnorePartialLines() throws {
        let root = try temporaryDirectory()
        let file = root.appendingPathComponent("session.jsonl")
        let quota =
            #"{"type":"event_msg","timestamp":"2026-12-01T00:00:00Z","payload":{"type":"token_count","rate_limits":{"plan_type":"pro","primary":{"used_percent":16,"window_minutes":300}}}}"#
        func write(_ provider: String) throws {
            let header = #"{"type":"session_meta","payload":{"model_provider":"\#(provider)"}}"#
            try Data((header + "\n" + quota + "\n" + quota.replacingOccurrences(of: "16", with: "20")).utf8).write(
                to: file)
        }
        var cache = LocalQuotaTailCache()
        try write("relay-provider")
        XCTAssertTrue(cache.accounts(files: [file], kind: .codex, profile: "a").isEmpty)
        try write("openai")
        let accounts = cache.accounts(files: [file], kind: .codex, profile: "a")
        XCTAssertEqual(accounts.count, 1)
        XCTAssertEqual(accounts.first?.windows.first?.remaining, 84)
        XCTAssertEqual(accounts.first?.identified, false)
    }

    func testCopilotOnlyConsumesReportedNumericQuotas() throws {
        let root = try temporaryDirectory()
        let file = root.appendingPathComponent("events.jsonl")
        let raw =
            #"{"type":"assistant.usage","timestamp":"2026-12-01T00:00:00Z","data":{"quotaSnapshots":{"premium":{"remainingPercentage":42,"resetDate":"2027-01-01T00:00:00Z"},"free":{"remainingPercentage":0,"isUnlimitedEntitlement":true}}}}"#
        try Data((raw + "\n").utf8).write(to: file)
        var cache = LocalQuotaTailCache()
        let windows = cache.accounts(files: [file], kind: .copilot, profile: "local").first?.windows
        XCTAssertEqual(windows?.map(\.remaining), [42])
        XCTAssertNotNil(windows?.first?.reset)
    }

    func testClaudeOptionalBridgeKeepsProfilesSeparateAndUnknownUnknown() throws {
        let root = try temporaryDirectory()
        let payload =
            #"{"observed":1800000000,"five_hour":{"used_percentage":12,"resets_at":1800003000},"seven_day":null}"#
        for slot in ["account-1", "account-2", "default", "ignored"] {
            try Data(payload.utf8).write(to: root.appendingPathComponent("\(slot).json"))
        }
        let readers = ClaudeQuotaBridge.accounts(in: root)
        XCTAssertEqual(readers.count, 3)
        XCTAssertEqual(readers.filter(\.identified).count, 2)
        XCTAssertTrue(readers.allSatisfy { $0.windows.map(\.remaining) == [88] })
    }

    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }
}
