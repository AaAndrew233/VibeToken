import AppKit
import CloudQuotaKit
import SwiftUI
import XCTest

@testable import VibeToken

private struct SampleQuotaUsage: DashboardUsageReading {
    func ingestRecentSessions(now: Date) async throws {}
    func currentSnapshot() async throws -> TokenUsageSnapshot? { nil }
    func aggregate(range: UsageTimeRange, now: Date) async throws -> UsageAggregation {
        let snapshot = TokenUsageSnapshot(
            source: "fixture", model: nil, sessionIdentifier: "sample", inputTokens: 100000, cachedInputTokens: 0,
            cacheWriteTokens: 0, outputTokens: 28400, reasoningTokens: 0, totalTokens: 128400, recordedAt: now,
            accuracy: .exact)
        return .init(snapshot: snapshot, modelSnapshots: [], sourceBreakdowns: [], sessionCount: 1)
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
                QuotaDashboardView(state: state, page: .relay), width: 1096, height: 738, scheme: scheme,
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
