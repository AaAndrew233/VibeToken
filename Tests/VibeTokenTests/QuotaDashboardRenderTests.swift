import AppKit
import CloudQuotaKit
import SwiftUI
import XCTest

@testable import VibeToken

private struct SampleQuotaUsage: DashboardUsageReading {
    var modelIDs = ["gpt-6.3-astra", "vanchin/deepseek-v4.1-flash-1214"]

    func ingestRecentSessions(now: Date) async throws {}
    func currentSnapshot() async throws -> TokenUsageSnapshot? { nil }
    func aggregate(range: UsageTimeRange, now: Date) async throws -> UsageAggregation {
        let snapshot = TokenUsageSnapshot(
            source: "fixture", model: nil, sessionIdentifier: "sample", inputTokens: 100000, cachedInputTokens: 0,
            cacheWriteTokens: 0, outputTokens: 28400, reasoningTokens: 0, totalTokens: 128400, recordedAt: now,
            accuracy: .exact)
        let models = modelIDs.map { model in
            TokenUsageSnapshot(
                source: "fixture", model: model, sessionIdentifier: "sample", inputTokens: 50000, cachedInputTokens: 0,
                cacheWriteTokens: 0, outputTokens: 14200, reasoningTokens: 0, totalTokens: 64200,
                recordedAt: Date(timeIntervalSince1970: 1_797_465_600), accuracy: .exact)
        }
        return .init(snapshot: snapshot, modelSnapshots: models, sourceBreakdowns: [
            .init(sourceIdentifier: "fixture", displayName: "OpenCode", modelSnapshots: models)
        ], sessionCount: 1)
    }
    func trend(range: UsageTimeRange, now: Date, calendar: Calendar) async throws -> UsageTrendSeries { .empty }
    func watchTargets(now: Date) async -> UsageWatchTargets { .empty }
    func agentQuotaGroups(force: Bool) async -> [AgentQuotaGroup] {
        let now = Date()
        let names = [
            "Codex", "Claude Code", "GitHub Copilot CLI", "Gemini CLI", "Cursor", "OpenCode", "Kimi Code", "Grok",
            "Antigravity", "ZCode", "Hermes", "pi",
        ]
        return names.enumerated().map { i, name in
            let windows: [AgentQuotaWindow] =
                i < 2
                ? [300, 10080].enumerated().map { j, m in
                    .init(
                        bucket: i == 0 ? "codex" : "claude", minutes: m, remaining: j == 0 ? 27 : 60,
                        reset: now.addingTimeInterval(Double(m) * 8), observed: now)
                }
                : [
                    .init(
                        bucket: "premium", minutes: nil, remaining: 86, reset: now.addingTimeInterval(80000),
                        observed: now)
                ]
            var accounts: [AgentQuotaAccount] =
                i < 3 ? [.init(id: "account-1", identified: true, windows: windows)] : []
            if i == 1 { accounts.append(.init(id: "account-2", identified: true, windows: [])) }
            return .init(
                id: ["codex", "claude-code", "copilot-cli"].indices.contains(i)
                    ? ["codex", "claude-code", "copilot-cli"][i] : name, name: name, supported: i < 3,
                accounts: accounts)
        }
    }
}

@MainActor
final class QuotaDashboardRenderTests: XCTestCase {
    private func makeRelayState(root: URL, loader: any Sub2APIHTTPDataLoading,
                                usage: SampleQuotaUsage = SampleQuotaUsage()) throws -> AppState {
        let store = FileSub2APISessionStore(supportDirectory: root)
        let connection = FileSub2APIConnectionStore(supportDirectory: root)
        try store.save(.init(accessToken: "fixture", refreshToken: nil, expiresAt: nil))
        try connection.save(.init(baseURL: URL(fileURLWithPath: "/fixture"), email: "fixture"))
        let monitor = Sub2APIPoolMonitor(
            client: Sub2APIClient(loader: loader, sessionStore: store, requestTimeout: 1), sessionStore: store,
            connectionStore: connection, capacityConfigurationStore: FileSub2APICapacityConfigurationStore(supportDirectory: root),
            pageSize: 20, maximumPages: 1, staleAfter: 3600, minimumRefreshInterval: 30, usageRefreshInterval: 60,
            usageReadbackAttempts: 1)
        return AppState(ingestionCoordinator: usage, sub2APIPoolMonitor: monitor,
                             refreshInterval: .seconds(60), sub2APIRefreshInterval: .seconds(60), fileEventDebounceMilliseconds: 100,
                             costEstimator: CostEstimator(catalog: .officialAPI))
    }

    func testRefreshFallsBackToAvailableCurrencyAndSeparatesZeroFromMissingRates() async throws {
        for isFree in [true, false] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let models = isFree ? ["glm-4.7-flash", "glm-4.5-flash"] : ["unknown-a", "unknown-b"]
            let state = try makeRelayState(root: root, loader: CodexFixtureLoader(),
                                           usage: SampleQuotaUsage(modelIDs: models))
            defer { state.stopMonitoring() }
            state.chartCurrency = "CNY"
            _ = await state.refresh()
            XCTAssertEqual(state.chartCurrency, "USD")
            if isFree {
                XCTAssertEqual(state.estimatedCosts, [MoneyAmount(micros: 0, currencyCode: "USD")])
                XCTAssertEqual(state.emptyChartText(.cost), state.estimatedCostText())
            } else {
                XCTAssertTrue(state.estimatedCosts.isEmpty)
                XCTAssertEqual(state.emptyChartText(.cost), state.text(.noPricedCost))
            }
        }
    }

    func testCodexTimeoutKeepsPreviousQuotaAndTimeUntilVerifiedOrDisconnected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = CodexFixtureLoader()
        let state = try makeRelayState(root: root, loader: loader)
        defer { state.stopMonitoring() }
        _ = await state.refresh(forceRemote: true)
        let previous = try XCTUnwrap(state.sub2APIPoolSnapshot)
        let previousAccounts = state.sub2APIAccountCapacityOptions
        let verifiedAt = try XCTUnwrap(state.sub2APILastSuccessfulRefreshAt)
        XCTAssertEqual(previous.displayedRemainingFraction, 0.5)
        for failure in [CodexFixtureLoader.Failure.listTimeout, .probeTimeout] {
            await loader.setFailure(failure)
            for force in [true, false] {
                let refreshed = await state.refresh(forceRemote: force)
                XCTAssertFalse(refreshed)
                XCTAssertEqual(state.sub2APIStatus, .failed(.requestTimedOut))
                XCTAssertEqual(state.codexRelayQuota.snapshot, previous)
                XCTAssertEqual(state.sub2APIAccountCapacityOptions.count, 2)
                XCTAssertEqual(state.sub2APILastSuccessfulRefreshAt, verifiedAt)
            }
            await state.prepareSub2APICapacityConfiguration()
            XCTAssertEqual(state.sub2APIAccountCapacityOptions.map(\.quotaStatus), previousAccounts.map(\.quotaStatus))
        }
        await loader.setFailure(nil)
        let retried = await state.refresh(forceRemote: true)
        XCTAssertTrue(retried)
        XCTAssertNil(state.sub2APILastError)
        XCTAssertEqual(state.sub2APIPoolSnapshot?.displayedRemainingFraction, 0.25)
        await state.disconnectSub2API()
        XCTAssertNil(state.codexRelayQuota.snapshot)
        XCTAssertNil(state.sub2APILastSuccessfulRefreshAt)
        XCTAssertTrue(state.sub2APIAccountCapacityOptions.isEmpty)
    }

    func testCodexFirstPartialRefreshOnlyShowsConfirmedReadings() async throws {
        for failure in [CodexFixtureLoader.Failure.batch, .oldTimestamp, .missingShortWindow] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let loader = CodexFixtureLoader(failure: failure)
            let state = try makeRelayState(root: root, loader: loader)
            defer { state.stopMonitoring() }
            let refreshed = await state.refresh(forceRemote: true)
            XCTAssertFalse(refreshed)
            XCTAssertNil(state.sub2APILastSuccessfulRefreshAt)
            XCTAssertEqual(state.sub2APILastError, .usageRefreshIncomplete(refreshed: 1, total: 2))
            let pool = try XCTUnwrap(state.codexRelayQuota.snapshot)
            XCTAssertEqual(pool.pendingCapacityAccounts, 1)
            XCTAssertEqual(pool.effectiveCapacity.availableAccounts, 2)
            XCTAssertEqual(pool.displayedRemainingFraction, 0.5)
            XCTAssertEqual(pool.fiveHour.remainingFraction, 0.8)
            XCTAssertEqual(pool.sevenDay.remainingFraction, failure == .missingShortWindow ? 0.75 : 0.5)
            XCTAssertEqual(state.sub2APIAccountCapacityOptions.count, 2)
            let second = try XCTUnwrap(state.sub2APIAccountCapacityOptions.first { $0.id == 2 })
            XCTAssertEqual(second.partialWindow?.remainingPercent, failure == .missingShortWindow ? 100 : nil)
            XCTAssertEqual(second.partialWindow?.weekly, failure == .missingShortWindow ? true : nil)
            let status = try XCTUnwrap(state.codexRelayQuota.statusText(.simplifiedChinese))
            XCTAssertTrue(status.contains("部分账号待更新"))
            XCTAssertTrue(status.contains("部分更新"))
            XCTAssertFalse(status.contains("上次读数"))
            if failure == .batch {
                let output = ProcessInfo.processInfo.environment["VIBETOKEN_QUOTA_RENDER_DIR"].map { URL(fileURLWithPath: $0) }
                try capture(MenuBarView(state: state, onOpenDashboard: { _ in }, onOpenSettings: {}, onQuit: {}),
                            width: 500, height: 720, scheme: .light, output: output?.appendingPathComponent("codex-partial.png"))
                try capture(QuotaDashboardView(state: state, page: .relay(.codex)), width: 960, height: 640, scheme: .dark,
                            output: output?.appendingPathComponent("codex-partial-dashboard.png"))
            }
        }
    }

    func testRelayOnlyAntigravityReachesDashboardAndAccountSheetWithoutLocalAccount() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let loader = RelayOnlyFixtureLoader()
        let state = try makeRelayState(root: root, loader: loader)
        defer { state.stopMonitoring() }
        _ = await state.refresh(forceRemote: true)
        for _ in 0..<100 where state.antigravityRelayQuota.accounts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let estimate = try XCTUnwrap(state.antigravityRelayQuota.poolEstimates(at: .now).first)
        XCTAssertEqual(estimate.id, "gemini")
        XCTAssertEqual(estimate.fiveHour.percent, 50)
        XCTAssertEqual(estimate.sevenDay.percent, 65)
        XCTAssertEqual(estimate.effective.percent, 40)
        XCTAssertEqual(estimate.effective.count, 2)
        XCTAssertEqual(estimate.fiveHour.count, 2)
        XCTAssertEqual(state.sub2APIPoolSnapshot?.totalAccounts, 0)
        XCTAssertTrue(state.prefersAntigravityRelay)
        let output = ProcessInfo.processInfo.environment["VIBETOKEN_QUOTA_RENDER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        try capture(QuotaDashboardView(state: state, page: .relay(.antigravity)), width: 960, height: 640, scheme: .dark,
                    output: output?.appendingPathComponent("antigravity-relay.png"))
        try capture(Sub2APIConnectionView(state: state, isPresented: .constant(true), compact: true), width: 468, height: 560, scheme: .light,
                    output: output?.appendingPathComponent("antigravity-account-sheet.png"))
        state.installSub2APIVisualTestFixture() // Both pools exist; generic relay navigation would now default to Codex.
        XCTAssertFalse(state.prefersAntigravityRelay)
        for platform in [RelayPlatform.codex, .antigravity] {
            let route = QuotaPage.relay(platform)
            XCTAssertEqual(route.relayPlatform(antigravityVisible: state.antigravityRelayQuota.isVisible,
                                               prefersAntigravity: state.prefersAntigravityRelay), platform)
            try capture(QuotaDashboardView(state: state, page: route), width: 960, height: 640, scheme: .light,
                        output: output?.appendingPathComponent("mixed-pool-\(platform).png"))
        }
        try capture(MenuBarView(state: state, onOpenDashboard: { _ in }, onOpenSettings: {}, onQuit: {}), width: 500,
                    height: 720, scheme: .dark, output: output?.appendingPathComponent("antigravity-effective-menu.png"))
        let probes = await loader.probes
        XCTAssertEqual(probes, 2)
        await state.disconnectSub2API()
        XCTAssertFalse(state.antigravityRelayQuota.isVisible)
    }

    func testDashboardAndCompactPopoverWithTwelveSources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = FileSub2APISessionStore(supportDirectory: root)
        let monitor = Sub2APIPoolMonitor(
            client: Sub2APIClient(sessionStore: store, requestTimeout: 1), sessionStore: store,
            connectionStore: FileSub2APIConnectionStore(supportDirectory: root),
            capacityConfigurationStore: FileSub2APICapacityConfigurationStore(supportDirectory: root),
            pageSize: 10, maximumPages: 1, staleAfter: 3600, minimumRefreshInterval: 60, usageRefreshInterval: 60)
        let cloud = CloudQuotaMonitor { service, _ in
            let json = service == .colab ? CloudQuotaTests.colab : CloudQuotaTests.gemini
            return try CloudReport.decode(Data(json.utf8), service: service)
        }
        for service in CloudService.allCases { await cloud.refresh(service)?.value }
        let state = AppState(
            ingestionCoordinator: SampleQuotaUsage(), sub2APIPoolMonitor: monitor, refreshInterval: .seconds(60),
            sub2APIRefreshInterval: .seconds(60), fileEventDebounceMilliseconds: 100,
            costEstimator: CostEstimator(catalog: .officialAPI), cloudQuotas: cloud)
        XCTAssertNil(state.codexRelayQuota.snapshot)
        XCTAssertEqual(state.agentQuotaCount, 1)
        state.installSub2APIVisualTestFixture()
        let ok = await state.refresh()
        XCTAssertTrue(ok)
        XCTAssertEqual(state.estimatedCosts.map(\.currencyCode), ["USD", "CNY"])
        XCTAssertEqual(state.estimatedCosts.map(\.micros), [968_000, 213_600])
        XCTAssertEqual(state.toolDistribution.first?.estimatedCosts, state.estimatedCosts)
        for currency in ["USD", "CNY"] {
            state.chartCurrency = currency
            let slices = UsageDistributionBuilder.slices(from: state.modelDistribution, metric: .cost,
                                                          otherLabel: "Other", currencyCode: state.chartCurrency)
            XCTAssertEqual(slices.map(\.value), currency == "USD" ? [968_000] : [213_600])
            XCTAssertEqual(state.snapshot?.totalTokens, 128400)
        }
        // Even if a reader reports a local Codex profile, only the relay supplies its quota row.
        XCTAssertFalse(state.agentQuotas.contains { $0.id == "codex" })
        XCTAssertEqual(state.agentQuotaCount, 12)
        XCTAssertEqual(state.codexRelayQuota.snapshot, state.sub2APIPoolSnapshot)
        XCTAssertEqual(state.codexRelayQuota.snapshot?.effectiveCapacity.availableAccounts, 1)
        let output = ProcessInfo.processInfo.environment["VIBETOKEN_QUOTA_RENDER_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .dark ? "dark" : "light"
            try capture(
                QuotaDashboardView(state: state, page: .agents), width: 1096, height: 738, scheme: scheme,
                output: output?.appendingPathComponent("agents-\(suffix).png"))
            try capture(
                QuotaDashboardView(state: state, page: .relay()), width: 1096, height: 738, scheme: scheme,
                output: output?.appendingPathComponent("relay-\(suffix).png"))
            try capture(
                MenuBarView(state: state, onOpenDashboard: { _ in }, onOpenSettings: {}, onQuit: {}), width: 500,
                height: 720, scheme: scheme, output: output?.appendingPathComponent("menu-\(suffix).png"))
            try capture(
                SettingsWindowView(state: state), width: 420, height: 220, scheme: scheme,
                output: output?.appendingPathComponent("settings-\(suffix).png"))
            for compact in [true, false] {
                let width: CGFloat = compact ? 468 : 600
                let sheet = Sub2APIConnectionView(state: state, isPresented: .constant(true), compact: compact)
                XCTAssertEqual(NSHostingView(rootView: sheet).fittingSize.width, width, accuracy: 1)
                try capture(sheet, width: width, height: 560, scheme: scheme,
                            output: output?.appendingPathComponent("account-\(compact ? "menu" : "dashboard")-\(suffix).png"))
            }
            let unavailable = Sub2APIConnectionView(state: state, isPresented: .constant(true), compact: true, initialTab: .unavailable)
            try capture(unavailable, width: 468, height: 560, scheme: scheme,
                        output: output?.appendingPathComponent("unavailable-account-menu-\(suffix).png"))
        }
    }

    private func capture(_ content: some View, width: CGFloat, height: CGFloat, scheme: ColorScheme, output: URL?)
        throws
    {
        _ = NSApplication.shared
        let view = NSHostingView(
            rootView: content.environment(\.colorScheme, scheme).frame(width: width, height: height))
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = view
        view.frame = rect
        window.displayIfNeeded()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.08))
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 10000)
        if let output { try data.write(to: output) }
        window.orderOut(nil)
    }
}

private actor CodexFixtureLoader: Sub2APIHTTPDataLoading {
    enum Failure { case batch, oldTimestamp, missingShortWindow, listTimeout, probeTimeout }
    private var failure: Failure?
    private var probes = 0

    init(failure: Failure? = nil) { self.failure = failure }

    func setFailure(_ value: Failure?) { failure = value }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let data: [String: Any]
        if url.path.hasSuffix("/usage/batch") {
            if failure == .probeTimeout { throw URLError(.timedOut) }
            probes += 1
            data = failure == .batch ? ["usage": ["1": [:]], "errors": ["2": [:]]] : ["usage": ["1": [:], "2": [:]]]
        } else {
            let ids = url.query?.contains("platform=antigravity") == true ? [] : [1, 2]
            if !ids.isEmpty && failure == .listTimeout { throw URLError(.timedOut) }
            let rows: [[String: Any]] = ids.map { id in
                var extra: [String: Any] = [
                    "codex_usage_updated_at": ISO8601DateFormatter().string(from: Date()),
                    "codex_5h_used_percent": 20, "codex_7d_used_percent": probes > 1 ? 75 : 50
                ]
                if id == 2, let failure {
                    extra["codex_7d_used_percent"] = 0
                    switch failure {
                    case .batch: extra["codex_5h_used_percent"] = 0
                    case .oldTimestamp:
                        extra["codex_usage_updated_at"] = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-600))
                    case .missingShortWindow: extra["codex_5h_used_percent"] = nil
                    case .listTimeout, .probeTimeout: extra["codex_5h_used_percent"] = 99
                    }
                }
                return ["id": id, "platform": "openai", "status": "active", "schedulable": true,
                        "credentials": ["plan_type": "plus"], "extra": extra]
            }
            data = ["items": rows, "page": 1, "page_size": 20, "pages": 1, "total": rows.count]
        }
        return (try JSONSerialization.data(withJSONObject: ["code": 0, "message": "ok", "data": data]),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private actor RelayOnlyFixtureLoader: Sub2APIHTTPDataLoading {
    var probes = 0
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let data: [String: Any]
        if url.path.hasSuffix("/usage") {
            probes += 1
            XCTAssertTrue(url.query?.contains("force=true") == true)
            let first = url.path.hasSuffix("/1/usage")
            let formatter = ISO8601DateFormatter()
            let shortReset = formatter.string(from: Date().addingTimeInterval(first ? 3600 : 7200))
            let weekReset = formatter.string(from: Date().addingTimeInterval(first ? 172800 : 86400))
            data = ["antigravity_quota_groups": [["key": "gemini", "name": "Gemini", "windows": [
                ["window": "5h", "utilization": first ? 20 : 80, "resets_at": shortReset],
                ["window": "weekly", "utilization": first ? 40 : 30, "resets_at": weekReset]]]]]
        } else {
            let rows = url.query?.contains("platform=antigravity") == true
                ? [["id": 1, "platform": "antigravity", "status": "active", "name": "Studio", "schedulable": true],
                   ["id": 2, "platform": "antigravity", "status": "active", "name": "Lab", "schedulable": true]] : []
            data = ["items": rows, "page": 1, "page_size": 20, "pages": 1, "total": rows.count]
        }
        return (try JSONSerialization.data(withJSONObject: ["code": 0, "message": "ok", "data": data]),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
