import Foundation
import XCTest
@testable import VibeToken

final class Sub2APIPoolMonitorTests: XCTestCase {
    func testSkippingUnknownAccountPersistsAndUnblocksVerifiedQuotaRefresh() async throws {
        for schedulable in [false, true] {
            let data = try JSONSerialization.data(withJSONObject: [
                "id": 1, "status": "active", "schedulable": schedulable,
                "credentials": ["plan_type": "free"]
            ])
            let free = try JSONDecoder().decode(Sub2APIAccountPayload.self, from: data)
            let plus = try decodeRecoveryAccount(
                id: 2, fiveHourUsedPercent: 20, sevenDayUsedPercent: 50,
                usageUpdatedAt: ISO8601DateFormatter().string(from: Date())
            )
            let payloads = [free, plus]
            let client = RecordingAccountsClient(accountResponses: [payloads])
            let fixture = try makeUsageRefreshFixture(client: client)
            defer { try? FileManager.default.removeItem(at: fixture.directory) }

            do {
                _ = try await fixture.monitor.refresh(force: true)
                XCTAssertFalse(schedulable, "未略过且可调度的未知额度不能通过验真")
            } catch let error as Sub2APIError {
                XCTAssertTrue(schedulable)
                XCTAssertEqual(error, .usageRefreshIncomplete(refreshed: 1, total: 2))
            }
            _ = try await fixture.monitor.saveCapacitySelections([
                .init(accountID: 1, tier: .excluded)
            ])
            let pool = try await fixture.monitor.refresh(force: true)
            let requests = await client.usageRequests
            XCTAssertEqual(requests.last, [2], "略过账号不得阻塞其他账号的正式探测")
            XCTAssertEqual(pool?.skippedCapacityAccounts, 1)
            XCTAssertEqual(pool?.displayedRemainingFraction, 0.5)

            let restored = makeMonitor(
                client: FixedAccountsClient(accounts: payloads),
                sessionStore: FileSub2APISessionStore(supportDirectory: fixture.directory),
                connectionStore: FileSub2APIConnectionStore(supportDirectory: fixture.directory),
                capacityStore: FileSub2APICapacityConfigurationStore(supportDirectory: fixture.directory)
            )
            let restoredPool = try await restored.refresh(force: true)
            let restoredOptions = try await restored.capacityOptions()
            XCTAssertEqual(restoredPool?.displayedRemainingFraction, 0.5)
            XCTAssertEqual(restoredOptions.first { $0.accountID == 1 }?.selectedTier, .excluded)
            XCTAssertEqual(restoredOptions.first { $0.accountID == 1 }?.isAvailableForDisplay, schedulable)

            let unskipped = try await fixture.monitor.saveCapacitySelections([])
            XCTAssertEqual(unskipped?.skippedCapacityAccounts, 0)
            XCTAssertEqual(unskipped?.unconfiguredCapacityAccounts, 1)
            XCTAssertEqual(unskipped?.displayedRemainingFraction, 0.5)
            XCTAssertEqual(unskipped?.pendingCapacityAccounts, 1)
            do {
                _ = try await fixture.monitor.refresh(force: true)
                XCTAssertFalse(schedulable)
            } catch let error as Sub2APIError {
                XCTAssertEqual(error, .usageRefreshIncomplete(refreshed: 1, total: 2))
            }
            let resumedRequests = await client.usageRequests
            XCTAssertEqual(resumedRequests.last, [1, 2])
            let credentialRequests = await client.credentialRequests
            XCTAssertTrue(credentialRequests.isEmpty)
        }
    }

    func testAllSkippedAccountsRemainListedWithoutUsageProbe() async throws {
        let payload = try decodeWeeklyAccount(plan: "free", updatedAt: nil)
        let client = RecordingAccountsClient(accountResponses: [[payload]])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        do { _ = try await fixture.monitor.refresh(force: true) } catch {}
        _ = try await fixture.monitor.saveCapacitySelections([.init(accountID: 1, tier: .excluded)])
        let requestsBefore = await client.usageRequests
        let pool = try await fixture.monitor.refresh(force: true)
        let requestsAfter = await client.usageRequests
        let options = try await fixture.monitor.capacityOptions()
        XCTAssertEqual(requestsBefore, requestsAfter)
        XCTAssertEqual(pool?.totalAccounts, 1)
        XCTAssertEqual(pool?.skippedCapacityAccounts, 1)
        XCTAssertNil(pool?.displayedRemainingFraction)
        XCTAssertEqual(options.count, 1)
    }

    func testRecognizedWeeklyProDoesNotRequireManualPlanConfirmation() async throws {
        let cases: [(String, Sub2APIProPlan)] = [("prolite", .pro100), ("pro", .pro200), ("promax", .pro500)]
        for (wirePlan, plan) in cases {
            let payload = try decodeWeeklyAccount(plan: wirePlan, updatedAt: Date())
            let client = RecordingAccountsClient(accountResponses: [[payload]])
            let fixture = try makeUsageRefreshFixture(client: client)
            defer { try? FileManager.default.removeItem(at: fixture.directory) }

            let initial = try await fixture.monitor.refresh(force: true)
            XCTAssertEqual(initial?.missingWindowAccounts, 0)
            XCTAssertNil(initial?.displayedRemainingFraction, "识别套餐不能自动确定估算倍数")
            let preview = try await fixture.monitor.capacityOptions()
            XCTAssertEqual(preview.count, 1)
            XCTAssertEqual(preview.first?.proPlan, plan)
            XCTAssertEqual(preview.first?.isPro, true)
            XCTAssertEqual(preview.first?.quotaStatus, .weekly(sevenDayRemainingPercent: 60))
            let saved = try await fixture.monitor.saveCapacitySelections([
                .init(accountID: 1, tier: nil, proPlan: plan)
            ])
            XCTAssertNil(saved?.displayedRemainingFraction)

            let refreshed = try await fixture.monitor.refresh(force: true)
            let options = try await fixture.monitor.capacityOptions()
            XCTAssertEqual(refreshed?.missingWindowAccounts, 0)
            XCTAssertEqual(refreshed?.unconfiguredCapacityAccounts, 1)
            XCTAssertNil(refreshed?.displayedRemainingFraction)
            XCTAssertEqual(options.first?.proPlan, plan)
            XCTAssertEqual(options.first?.quotaStatus, .weekly(sevenDayRemainingPercent: 60))
            XCTAssertEqual(options.first?.isAvailableForDisplay, true)
            let requests = await client.usageRequests
            XCTAssertEqual(requests, [[1], [1]])
        }
    }

    func testProVariantConfigurationIsAvailableAfterIncompleteRefresh() async throws {
        let payload = try decodeWeeklyAccount(plan: "prolite", updatedAt: nil)
        let client = RecordingAccountsClient(accountResponses: [[payload]])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        do {
            _ = try await fixture.monitor.refresh(force: true)
            XCTFail("缺少更新时间不能验真成功")
        } catch let error as Sub2APIError {
            XCTAssertEqual(error, .usageRefreshIncomplete(refreshed: 0, total: 1))
        }
        let preview = try await fixture.monitor.capacityOptions()
        XCTAssertEqual(preview.first?.isPro, true)
        XCTAssertEqual(preview.first?.proPlan, .pro100)
        XCTAssertEqual(preview.first?.quotaStatus, .unobserved)
        let saved = try await fixture.monitor.saveCapacitySelections([
            .init(accountID: 1, tier: .pro5, proPlan: .pro100)
        ])
        XCTAssertNil(saved, "配置预览不能发布未经正式验真的额度")
    }

    func testProVariantsSortAndPersistWeightsAcrossRestart() async throws {
        let now = Date()
        let cases: [(Int64, String)] = [(1, "plus"), (2, "pro_lite"), (3, "promax"), (4, "pro")]
        let payloads = try cases.map { id, plan in
            try decodeRecoveryAccount(
                id: id, plan: plan, fiveHourUsedPercent: plan == "plus" ? 20 : nil,
                sevenDayUsedPercent: 50,
                usageUpdatedAt: ISO8601DateFormatter().string(from: now)
            )
        }
        let client = RecordingAccountsClient(accountResponses: [payloads])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = try await fixture.monitor.refresh(force: true)
        let preview = try await fixture.monitor.capacityOptions()
        XCTAssertEqual(preview.map(\.accountID), [2, 3, 4, 1])
        XCTAssertEqual(preview.map(\.isPro), [true, true, true, false])
        XCTAssertEqual(preview.map(\.proPlan), [.pro100, .pro500, .pro200, nil])

        _ = try await fixture.monitor.saveCapacitySelections([
            .init(accountID: 2, tier: .pro5),
            .init(accountID: 3, tier: .pro10),
            .init(accountID: 4, tier: .pro20)
        ])
        let restored = makeMonitor(
            client: FixedAccountsClient(accounts: payloads),
            sessionStore: FileSub2APISessionStore(supportDirectory: fixture.directory),
            connectionStore: FileSub2APIConnectionStore(supportDirectory: fixture.directory),
            capacityStore: FileSub2APICapacityConfigurationStore(supportDirectory: fixture.directory)
        )
        let pool = try await restored.refresh(force: true)
        let options = try await restored.capacityOptions()
        XCTAssertEqual(options.map(\.selectedTier), [.pro5, .pro10, .pro20, .plus])
        XCTAssertEqual(pool?.totalCapacityWeight, 36)
        XCTAssertEqual(pool?.fiveHour.totalCapacityWeight, 1)
        XCTAssertEqual(pool?.displayedRemainingFraction, 0.5)
    }

    func testWeeklyProStillRequiresFreshValidApplicableWindows() async throws {
        let cases: [(Date?, Any?, Double)] = [
            (nil, nil, 40),
            (Date().addingTimeInterval(-3_600), nil, 40),
            (Date(), "invalid", 40),
            (Date(), -1, 40),
            (nil, nil, 100),
            (Date().addingTimeInterval(-3_600), nil, 100)
        ]
        for (updatedAt, fiveHour, sevenDay) in cases {
            let payload = try decodeWeeklyAccount(updatedAt: updatedAt, fiveHour: fiveHour, sevenDay: sevenDay)
            let client = RecordingAccountsClient(accountResponses: [[payload]])
            let fixture = try makeUsageRefreshFixture(client: client)
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            do { _ = try await fixture.monitor.refresh(force: true) } catch {}
            _ = try await fixture.monitor.saveCapacitySelections([
                .init(accountID: 1, tier: .pro10, proPlan: .pro100)
            ])
            do {
                _ = try await fixture.monitor.refresh(force: true)
                XCTFail("套餐选择不能绕过时间戳和有效窗口校验")
            } catch let error as Sub2APIError {
                XCTAssertEqual(error, .usageRefreshIncomplete(refreshed: 0, total: 1))
            }
        }
    }

    func testSelectingProPlanDoesNotConvertPlusOrUnknownPlan() throws {
        let plus = try decodeWeeklyAccount(plan: "plus", updatedAt: Date())
            .snapshot(now: Date(), capacityTier: .pro20, proPlan: .pro500)
        XCTAssertNil(plus.proPlan)
        XCTAssertEqual(plus.capacityTier, .plus)
        XCTAssertTrue(plus.requiresFiveHourWindow)
        let unknown = try decodeWeeklyAccount(plan: "unknown", updatedAt: Date())
            .snapshot(now: Date(), capacityTier: .pro20, proPlan: .pro500)
        XCTAssertNil(unknown.capacityTier)
        XCTAssertNil(unknown.proPlan)
        XCTAssertTrue(unknown.requiresFiveHourWindow)
    }

    private func decodeWeeklyAccount(
        plan: String = "pro", updatedAt: Date?, fiveHour: Any? = nil, sevenDay: Double = 40
    ) throws -> Sub2APIAccountPayload {
        var extra: [String: Any] = ["codex_7d_used_percent": sevenDay]
        if let updatedAt { extra["codex_usage_updated_at"] = ISO8601DateFormatter().string(from: updatedAt) }
        if let fiveHour { extra["codex_5h_used_percent"] = fiveHour }
        let data = try JSONSerialization.data(withJSONObject: [
            "id": 1, "status": "active", "schedulable": true,
            "credentials": ["plan_type": plan], "extra": extra
        ])
        return try JSONDecoder().decode(Sub2APIAccountPayload.self, from: data)
    }

    func testCapacityOptionsPrioritizeProAccountsWithoutReorderingEachGroup() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeTokenMonitorTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let baseURL = try XCTUnwrap(URL(string: "https://relay.example.com/api/v1"))
        let sessionStore = FileSub2APISessionStore(supportDirectory: directory)
        let connectionStore = FileSub2APIConnectionStore(supportDirectory: directory)
        let capacityStore = FileSub2APICapacityConfigurationStore(supportDirectory: directory)
        try sessionStore.save(Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil))
        try connectionStore.save(Sub2APIConnection(baseURL: baseURL, email: "admin@example.com"))

        var payloads = try decodeAccounts()
        payloads.append(
            try decodeUsageAccount(
                id: 0,
                status: "active",
                updatedAt: ISO8601DateFormatter().string(from: Date())
            )
        )
        let monitor = makeMonitor(
            client: FixedAccountsClient(accounts: payloads),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )

        _ = try await monitor.refresh(force: true)
        let options = try await monitor.capacityOptions()

        XCTAssertEqual(options.map(\.accountID), [1, 2, 0, 4])
        XCTAssertEqual(options.map(\.detectedPlan), ["Pro", "Pro", "Plus", "Plus"])
    }

    func testCapacityOptionsExposeWindowResetTimesIndependentlyFromRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeTokenRecoveryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let baseURL = try XCTUnwrap(URL(string: "https://relay.example.com/api/v1"))
        let sessionStore = FileSub2APISessionStore(supportDirectory: directory)
        let connectionStore = FileSub2APIConnectionStore(supportDirectory: directory)
        let capacityStore = FileSub2APICapacityConfigurationStore(supportDirectory: directory)
        try sessionStore.save(Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil))
        try connectionStore.save(Sub2APIConnection(baseURL: baseURL, email: "admin@example.com"))

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let freshTimestamp = ISO8601DateFormatter().string(from: now)
        let staleTimestamp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-3_600))
        let fiveHourReset = now.addingTimeInterval(10 * 60)
        let rateLimitReset = now.addingTimeInterval(15 * 60)
        let sevenDayReset = now.addingTimeInterval(20 * 60)
        let expiredFiveHourReset = now.addingTimeInterval(-10 * 60)
        let payloads = try [
            decodeRecoveryAccount(
                id: 1,
                fiveHourUsedPercent: 100,
                fiveHourResetAt: fiveHourReset,
                sevenDayUsedPercent: 100,
                sevenDayResetAt: sevenDayReset,
                usageUpdatedAt: freshTimestamp
            ),
            decodeRecoveryAccount(
                id: 2,
                fiveHourUsedPercent: 25,
                sevenDayUsedPercent: 50,
                usageUpdatedAt: freshTimestamp,
                rateLimitResetAt: rateLimitReset
            ),
            decodeRecoveryAccount(
                id: 3,
                fiveHourUsedPercent: 100,
                sevenDayUsedPercent: 20,
                usageUpdatedAt: freshTimestamp
            ),
            decodeRecoveryAccount(
                id: 4,
                fiveHourUsedPercent: 25,
                fiveHourResetAt: expiredFiveHourReset,
                sevenDayUsedPercent: 50,
                sevenDayResetAt: sevenDayReset,
                usageUpdatedAt: freshTimestamp
            ),
            decodeRecoveryAccount(
                id: 5,
                fiveHourUsedPercent: 100,
                fiveHourResetAt: fiveHourReset,
                sevenDayUsedPercent: 20,
                usageUpdatedAt: staleTimestamp
            ),
            decodeRecoveryAccount(
                id: 6,
                status: "error",
                fiveHourUsedPercent: 100,
                fiveHourResetAt: fiveHourReset,
                sevenDayUsedPercent: 20,
                usageUpdatedAt: freshTimestamp
            )
        ]
        let monitor = makeMonitor(
            client: FixedAccountsClient(accounts: payloads),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )

        do {
            _ = try await monitor.refresh(force: true)
            XCTFail("旧耗尽记录不应通过正式刷新校验")
        } catch let error as Sub2APIError {
            XCTAssertEqual(error, .usageRefreshIncomplete(refreshed: 4, total: 5))
        }
        // 配置预览仍应和领域分类一致，但不会发布为刷新成功的账号池。
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: payloads.map { $0.snapshot(now: now) }, fetchedAt: now, staleAfter: 900
        )
        let options = try await monitor.capacityOptions()
        let optionsByID = Dictionary(uniqueKeysWithValues: options.map { ($0.accountID, $0) })

        XCTAssertEqual(optionsByID[1]?.nextRecoveryAt, sevenDayReset)
        XCTAssertEqual(optionsByID[1]?.fiveHourResetAt, fiveHourReset)
        XCTAssertEqual(optionsByID[1]?.sevenDayResetAt, sevenDayReset)
        XCTAssertEqual(optionsByID[2]?.nextRecoveryAt, rateLimitReset)
        XCTAssertNil(optionsByID[3]?.nextRecoveryAt)
        XCTAssertNil(optionsByID[4]?.nextRecoveryAt)
        XCTAssertEqual(optionsByID[4]?.fiveHourResetAt, expiredFiveHourReset)
        XCTAssertEqual(optionsByID[4]?.sevenDayResetAt, sevenDayReset)
        XCTAssertEqual(optionsByID[5]?.quotaStatus, .stale)
        XCTAssertNil(optionsByID[5]?.nextRecoveryAt)
        XCTAssertEqual(optionsByID[6]?.runtimeStatus, .unavailable)
        XCTAssertNil(optionsByID[6]?.nextRecoveryAt)
        XCTAssertFalse(optionsByID[1]?.isAvailableForDisplay ?? true)
        XCTAssertFalse(optionsByID[2]?.isAvailableForDisplay ?? true)
        XCTAssertFalse(optionsByID[3]?.isAvailableForDisplay ?? true)
        XCTAssertTrue(optionsByID[4]?.isAvailableForDisplay ?? false)
        XCTAssertTrue(optionsByID[5]?.isAvailableForDisplay ?? false)
        XCTAssertFalse(optionsByID[6]?.isAvailableForDisplay ?? true)
        XCTAssertEqual(optionsByID[6]?.unavailableReason, .inactive)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, options.filter(\.isAvailableForDisplay).count)
        XCTAssertEqual(
            snapshot.effectiveCapacity.nextRecoveryAt,
            options.compactMap(\.nextRecoveryAt).min()
        )
    }

    func testCapacityOptionsSortValidProRecoveryPlusAndInvalidAccounts() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeTokenCapacitySortTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let baseURL = try XCTUnwrap(URL(string: "https://relay.example.com/api/v1"))
        let sessionStore = FileSub2APISessionStore(supportDirectory: directory)
        let connectionStore = FileSub2APIConnectionStore(supportDirectory: directory)
        let capacityStore = FileSub2APICapacityConfigurationStore(supportDirectory: directory)
        try sessionStore.save(Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil))
        try connectionStore.save(Sub2APIConnection(baseURL: baseURL, email: "admin@example.com"))

        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let timestamp = ISO8601DateFormatter().string(from: now)
        let earlyReset = now.addingTimeInterval(10 * 60)
        let lateReset = now.addingTimeInterval(20 * 60)
        let payloads = try [
            decodeRecoveryAccount(
                id: 1,
                plan: "plus",
                fiveHourUsedPercent: 25,
                sevenDayUsedPercent: 50,
                usageUpdatedAt: timestamp,
                rateLimitResetAt: lateReset
            ),
            decodeRecoveryAccount(
                id: 2,
                plan: "pro",
                fiveHourUsedPercent: 25,
                sevenDayUsedPercent: 50,
                usageUpdatedAt: timestamp,
                rateLimitResetAt: earlyReset
            ),
            decodeRecoveryAccount(
                id: 3,
                plan: "pro",
                fiveHourUsedPercent: 25,
                sevenDayUsedPercent: 50,
                usageUpdatedAt: timestamp
            ),
            decodeRecoveryAccount(
                id: 4,
                plan: "plus",
                status: "error",
                fiveHourUsedPercent: 25,
                sevenDayUsedPercent: 50,
                usageUpdatedAt: timestamp
            )
        ]
        let monitor = makeMonitor(
            client: FixedAccountsClient(accounts: payloads),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )

        _ = try await monitor.refresh(force: true)
        let options = try await monitor.capacityOptions()

        XCTAssertEqual(options.map(\.accountID), [2, 3, 1, 4])
        XCTAssertEqual(options.map(\.detectedPlan), ["Pro", "Pro", "Plus", "Plus"])
        XCTAssertEqual(options.last?.runtimeStatus, .unavailable)
    }

    func testCapacitySelectionsPersistAndShadowAccountsAreNotConfigurable() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeTokenMonitorTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let baseURL = try XCTUnwrap(URL(string: "https://relay.example.com/api/v1"))
        let sessionStore = FileSub2APISessionStore(supportDirectory: directory)
        let connectionStore = FileSub2APIConnectionStore(supportDirectory: directory)
        let capacityStore = FileSub2APICapacityConfigurationStore(supportDirectory: directory)
        try sessionStore.save(Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil))
        try connectionStore.save(Sub2APIConnection(baseURL: baseURL, email: "admin@example.com"))

        let payloads = try decodeAccounts()
        let firstMonitor = makeMonitor(
            client: FixedAccountsClient(accounts: payloads),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )
        let initial = try await firstMonitor.refresh(force: true)
        let initialOptions = try await firstMonitor.capacityOptions()

        XCTAssertEqual(initial?.totalCapacityAccounts, 3)
        XCTAssertEqual(initial?.totalCapacityWeight, 1)
        XCTAssertEqual(initial?.unconfiguredCapacityAccounts, 2)
        XCTAssertEqual(initial?.displayedRemainingFraction, 1)
        XCTAssertEqual(initialOptions.map(\.accountID), [1, 2, 4])
        XCTAssertEqual(initialOptions.map(\.selectedTier), [nil, nil, .plus])
        XCTAssertEqual(initialOptions.map(\.detectedPlan), ["Pro", "Pro", "Plus"])
        XCTAssertEqual(initialOptions.map(\.runtimeStatus), [.available, .available, .available])
        XCTAssertEqual(
            initialOptions.map(\.quotaStatus),
            [
                .current(fiveHourRemainingPercent: 100, sevenDayRemainingPercent: 100),
                .current(fiveHourRemainingPercent: 100, sevenDayRemainingPercent: 100),
                .current(fiveHourRemainingPercent: 100, sevenDayRemainingPercent: 100)
            ]
        )

        do {
            _ = try await firstMonitor.saveCapacitySelections([
                Sub2APIAccountCapacitySelection(accountID: 1, tier: .pro20)
            ])
            XCTFail("Expected every Pro account to require a selection")
        } catch {
            XCTAssertEqual(error as? Sub2APIError, .capacityConfigurationIncomplete)
        }

        let updated = try await firstMonitor.saveCapacitySelections([
            Sub2APIAccountCapacitySelection(accountID: 1, tier: .pro10),
            Sub2APIAccountCapacitySelection(accountID: 2, tier: .pro5),
            Sub2APIAccountCapacitySelection(accountID: 3, tier: .pro20)
        ])
        XCTAssertEqual(updated?.totalCapacityWeight, 16)

        let restoredMonitor = makeMonitor(
            client: FixedAccountsClient(accounts: payloads),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )
        let restored = try await restoredMonitor.refresh(force: true)
        let restoredOptions = try await restoredMonitor.capacityOptions()

        XCTAssertEqual(restored?.totalCapacityWeight, 16)
        XCTAssertEqual(restoredOptions.map(\.selectedTier), [.pro10, .pro5, .plus])
        XCTAssertNil(
            try capacityStore.load()?
                .tiersByAccountID(serverIdentifier: baseURL.absoluteString)[3]
        )

        let monitorWithNewPro = makeMonitor(
            client: FixedAccountsClient(accounts: try decodeAccountsWithNewAccount(plan: "pro")),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )
        let snapshotWithNewPro = try await monitorWithNewPro.refresh(force: true)
        XCTAssertEqual(snapshotWithNewPro?.unconfiguredCapacityAccounts, 1)
        XCTAssertEqual(snapshotWithNewPro?.requiresCapacityConfiguration, true)
        XCTAssertEqual(snapshotWithNewPro?.displayedRemainingFraction, 1)

        let monitorWithNewPlus = makeMonitor(
            client: FixedAccountsClient(accounts: try decodeAccountsWithNewAccount(plan: "plus")),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )
        let snapshotWithNewPlus = try await monitorWithNewPlus.refresh(force: true)
        XCTAssertEqual(snapshotWithNewPlus?.unconfiguredCapacityAccounts, 0)
        XCTAssertEqual(snapshotWithNewPlus?.requiresCapacityConfiguration, false)
        XCTAssertEqual(snapshotWithNewPlus?.totalCapacityWeight, 17)

        let otherBaseURL = try XCTUnwrap(URL(string: "https://other-relay.example.com/api/v1"))
        try connectionStore.save(
            Sub2APIConnection(baseURL: otherBaseURL, email: "admin@example.com")
        )
        let otherServerMonitor = makeMonitor(
            client: FixedAccountsClient(accounts: payloads),
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityStore: capacityStore
        )
        let otherServerSnapshot = try await otherServerMonitor.refresh(force: true)
        let otherServerOptions = try await otherServerMonitor.capacityOptions()

        XCTAssertEqual(otherServerSnapshot?.totalCapacityWeight, 1)
        XCTAssertEqual(otherServerSnapshot?.unconfiguredCapacityAccounts, 2)
        XCTAssertEqual(otherServerOptions.map(\.selectedTier), [nil, nil, .plus])
    }

    func testAccountQuotaStatusUsesRemainingPercentAndProtectsExceptionalStates() {
        let observedAt = Date(timeIntervalSince1970: 2_000_000)

        XCTAssertEqual(
            Sub2APIAccountQuotaStatus(
                fiveHourUsedPercent: 25,
                sevenDayUsedPercent: 50.5,
                usageUpdatedAt: observedAt,
                observedAt: observedAt,
                staleAfter: 60,
                explicitlyLimited: false
            ),
            .current(fiveHourRemainingPercent: 75, sevenDayRemainingPercent: 49.5)
        )
        XCTAssertEqual(
            Sub2APIAccountQuotaStatus(
                fiveHourUsedPercent: -5,
                sevenDayUsedPercent: 120,
                usageUpdatedAt: observedAt,
                observedAt: observedAt,
                staleAfter: 60,
                explicitlyLimited: false
            ),
            .current(fiveHourRemainingPercent: 100, sevenDayRemainingPercent: 0)
        )
        XCTAssertEqual(
            Sub2APIAccountQuotaStatus(
                fiveHourUsedPercent: 10,
                sevenDayUsedPercent: 20,
                usageUpdatedAt: observedAt.addingTimeInterval(-61),
                observedAt: observedAt,
                staleAfter: 60,
                explicitlyLimited: false
            ),
            .stale
        )
        XCTAssertEqual(
            Sub2APIAccountQuotaStatus(
                fiveHourUsedPercent: nil,
                sevenDayUsedPercent: nil,
                usageUpdatedAt: nil,
                observedAt: observedAt,
                staleAfter: 60,
                explicitlyLimited: true
            ),
            .current(fiveHourRemainingPercent: 0, sevenDayRemainingPercent: 0)
        )
        XCTAssertEqual(
            Sub2APIAccountQuotaStatus(
                fiveHourUsedPercent: nil,
                sevenDayUsedPercent: nil,
                usageUpdatedAt: nil,
                observedAt: observedAt,
                staleAfter: 60,
                explicitlyLimited: false
            ),
            .unobserved
        )
    }

    func testAccountRuntimeStatusUsesOfficialLimitAndAvailabilityFields() {
        let observedAt = Date(timeIntervalSince1970: 2_000_000)
        let future = observedAt.addingTimeInterval(60)
        let past = observedAt.addingTimeInterval(-1)

        XCTAssertEqual(
            Sub2APIAccountRuntimeStatus(
                status: "ACTIVE",
                schedulable: true,
                rateLimitResetAt: nil,
                overloadUntil: nil,
                tempUnschedulableUntil: nil,
                observedAt: observedAt
            ),
            .available
        )
        XCTAssertEqual(
            Sub2APIAccountRuntimeStatus(
                status: "active",
                schedulable: false,
                rateLimitResetAt: future,
                overloadUntil: future,
                tempUnschedulableUntil: future,
                observedAt: observedAt
            ),
            .rateLimited
        )
        XCTAssertEqual(
            Sub2APIAccountRuntimeStatus(
                status: "error",
                schedulable: true,
                rateLimitResetAt: future,
                overloadUntil: nil,
                tempUnschedulableUntil: nil,
                observedAt: observedAt
            ),
            .unavailable
        )

        XCTAssertEqual(
            Sub2APIAccountRuntimeStatus(
                status: "active",
                schedulable: true,
                rateLimitResetAt: observedAt,
                overloadUntil: observedAt,
                tempUnschedulableUntil: observedAt,
                observedAt: observedAt
            ),
            .available
        )

        for status in [
            Sub2APIAccountRuntimeStatus(
                status: "active",
                schedulable: false,
                rateLimitResetAt: past,
                overloadUntil: nil,
                tempUnschedulableUntil: nil,
                observedAt: observedAt
            ),
            Sub2APIAccountRuntimeStatus(
                status: "active",
                schedulable: true,
                rateLimitResetAt: nil,
                overloadUntil: future,
                tempUnschedulableUntil: nil,
                observedAt: observedAt
            ),
            Sub2APIAccountRuntimeStatus(
                status: "active",
                schedulable: true,
                rateLimitResetAt: nil,
                overloadUntil: nil,
                tempUnschedulableUntil: future,
                observedAt: observedAt
            )
        ] {
            XCTAssertEqual(status, .unavailable)
        }
    }

    func testInitialRefreshProbesActivePhysicalAccountsAndUsesRefetchedSnapshot() async throws {
        let oldTimestamp = ISO8601DateFormatter().string(
            from: Date().addingTimeInterval(-60 * 60)
        )
        let freshTimestamp = ISO8601DateFormatter().string(from: Date())
        let beforeRefresh = try [
            decodeUsageAccount(id: 1, status: "active", updatedAt: oldTimestamp),
            decodeUsageAccount(id: 2, status: "inactive", updatedAt: oldTimestamp),
            decodeUsageAccount(id: 3, status: "active", parentAccountID: 1, updatedAt: oldTimestamp)
        ]
        let afterRefresh = try [
            decodeUsageAccount(id: 1, status: "active", updatedAt: freshTimestamp),
            decodeUsageAccount(id: 2, status: "inactive", updatedAt: oldTimestamp),
            decodeUsageAccount(id: 3, status: "active", parentAccountID: 1, updatedAt: oldTimestamp)
        ]
        let client = RecordingAccountsClient(accountResponses: [beforeRefresh, afterRefresh])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let snapshot = try await fixture.monitor.refresh(force: true)
        let fetchCount = await client.fetchCount
        let usageRequests = await client.usageRequests

        XCTAssertEqual(fetchCount, 2)
        XCTAssertEqual(usageRequests, [[1]])
        XCTAssertEqual(snapshot?.staleWindowAccounts, 0)
    }

    func testCredentialRefreshTargetsOnlyActivePhysicalAccounts() async throws {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let accounts = try [
            decodeUsageAccount(id: 1, status: "active", updatedAt: timestamp),
            decodeUsageAccount(id: 2, status: "inactive", updatedAt: timestamp),
            decodeUsageAccount(id: 3, status: "active", parentAccountID: 1, updatedAt: timestamp)
        ]
        let client = RecordingAccountsClient(accountResponses: [accounts])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        try await fixture.monitor.refreshAccountCredentials()

        let credentialRequests = await client.credentialRequests
        let usageRequests = await client.usageRequests
        XCTAssertEqual(credentialRequests, [[1]])
        XCTAssertTrue(usageRequests.isEmpty)
    }

    func testLightweightPollingDoesNotRepeatUsageRefreshWithinInterval() async throws {
        let currentTimestamp = ISO8601DateFormatter().string(from: Date())
        let accounts = try [decodeUsageAccount(id: 1, status: "active", updatedAt: currentTimestamp)]
        let client = RecordingAccountsClient(accountResponses: [accounts, accounts, accounts])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        _ = try await fixture.monitor.refresh(force: true)
        _ = try await fixture.monitor.refresh(force: false)
        let fetchCount = await client.fetchCount
        let usageRequests = await client.usageRequests

        XCTAssertEqual(fetchCount, 3)
        XCTAssertEqual(usageRequests, [[1]])
    }

    func testEveryForcedRefreshRunsAnOfficialUsageProbe() async throws {
        let firstTimestamp = ISO8601DateFormatter().string(from: Date())
        let secondTimestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(1))
        let thirdTimestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(2))
        let first = try [decodeUsageAccount(id: 1, status: "active", updatedAt: firstTimestamp)]
        let second = try [decodeUsageAccount(id: 1, status: "active", updatedAt: secondTimestamp)]
        let third = try [decodeUsageAccount(id: 1, status: "active", updatedAt: thirdTimestamp)]
        let client = RecordingAccountsClient(accountResponses: [first, second, second, third])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        _ = try await fixture.monitor.refresh(force: true)
        _ = try await fixture.monitor.refresh(force: true)

        let usageRequests = await client.usageRequests
        XCTAssertEqual(usageRequests, [[1], [1]])
    }

    func testUsageRefreshWaitsForAsynchronousPersistenceBeforePublishing() async throws {
        let oldTimestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60 * 60))
        let freshTimestamp = ISO8601DateFormatter().string(from: Date())
        let old = try [decodeUsageAccount(id: 1, status: "active", updatedAt: oldTimestamp)]
        let fresh = try [decodeUsageAccount(id: 1, status: "active", updatedAt: freshTimestamp)]
        let client = RecordingAccountsClient(accountResponses: [old, old, fresh])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let snapshot = try await fixture.monitor.refresh(force: true)

        let fetchCount = await client.fetchCount
        XCTAssertEqual(fetchCount, 3)
        XCTAssertEqual(snapshot?.staleWindowAccounts, 0)
    }

    func testUsageRefreshDoesNotPublishWhenOneAccountTimestampDoesNotAdvance() async throws {
        let oldTimestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60 * 60))
        let freshTimestamp = ISO8601DateFormatter().string(from: Date())
        let baseline = try [
            decodeUsageAccount(id: 1, status: "active", updatedAt: oldTimestamp),
            decodeUsageAccount(id: 2, status: "active", updatedAt: oldTimestamp)
        ]
        let partial = try [
            decodeUsageAccount(id: 1, status: "active", updatedAt: freshTimestamp),
            decodeUsageAccount(id: 2, status: "active", updatedAt: oldTimestamp)
        ]
        let client = RecordingAccountsClient(accountResponses: [baseline, partial])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        do {
            _ = try await fixture.monitor.refresh(force: true)
            XCTFail("Expected incomplete usage refresh")
        } catch let error as Sub2APIError {
            XCTAssertEqual(error, .usageRefreshIncomplete(refreshed: 1, total: 2))
        }
    }

    func testExplicitlyRateLimitedAccountIsVerifiedAsZeroWithoutTimestampAdvance() async throws {
        let oldTimestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60 * 60))
        let baseline = try [decodeUsageAccount(id: 1, status: "active", updatedAt: oldTimestamp)]
        let limited = try [decodeLimitedUsageAccount(id: 1, updatedAt: oldTimestamp)]
        let client = RecordingAccountsClient(accountResponses: [baseline, limited])
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let snapshot = try await fixture.monitor.refresh(force: true)

        XCTAssertEqual(snapshot?.effectiveCapacity.availableAccounts, 0)
        XCTAssertEqual(snapshot?.effectiveCapacity.windowLimitedAccounts, 1)
        XCTAssertEqual(snapshot?.missingWindowAccounts, 0)
        XCTAssertEqual(snapshot?.staleWindowAccounts, 0)
    }

    func testUsageRefreshRetriesWhenActiveAccountSetChanges() async throws {
        let oldTimestamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60 * 60))
        let freshTimestamp = ISO8601DateFormatter().string(from: Date())
        let oneAccount = try [decodeUsageAccount(id: 1, status: "active", updatedAt: oldTimestamp)]
        let changedPool = try [
            decodeUsageAccount(id: 1, status: "active", updatedAt: freshTimestamp),
            decodeUsageAccount(id: 2, status: "active", updatedAt: oldTimestamp)
        ]
        let fullyRefreshed = try [
            decodeUsageAccount(id: 1, status: "active", updatedAt: freshTimestamp),
            decodeUsageAccount(id: 2, status: "active", updatedAt: freshTimestamp)
        ]
        let client = RecordingAccountsClient(
            accountResponses: [oneAccount, changedPool, fullyRefreshed]
        )
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let snapshot = try await fixture.monitor.refresh(force: true)

        let usageRequests = await client.usageRequests
        XCTAssertEqual(usageRequests, [[1], [1, 2]])
        XCTAssertEqual(snapshot?.totalAccounts, 2)
    }

    func testIncompatibleUsageEndpointDoesNotPublishUnverifiedSnapshot() async throws {
        let accounts = try [decodeUsageAccount(id: 1, status: "active", updatedAt: nil)]
        let client = RecordingAccountsClient(
            accountResponses: [accounts],
            usageError: .incompatibleServer
        )
        let fixture = try makeUsageRefreshFixture(client: client)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        do {
            _ = try await fixture.monitor.refresh(force: true)
            XCTFail("Expected incompatible server")
        } catch let error as Sub2APIError {
            XCTAssertEqual(error, .incompatibleServer)
        }
        let fetchCount = await client.fetchCount
        let usageRequests = await client.usageRequests

        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(usageRequests, [[1]])
    }

    private func makeMonitor(
        client: FixedAccountsClient,
        sessionStore: FileSub2APISessionStore,
        connectionStore: FileSub2APIConnectionStore,
        capacityStore: FileSub2APICapacityConfigurationStore
    ) -> Sub2APIPoolMonitor {
        Sub2APIPoolMonitor(
            client: client,
            sessionStore: sessionStore,
            connectionStore: connectionStore,
            capacityConfigurationStore: capacityStore,
            pageSize: 100,
            maximumPages: 10,
            staleAfter: 900,
            minimumRefreshInterval: 30,
            usageRefreshInterval: 600,
            usageReadbackAttempts: 1,
            usageReadbackDelay: .milliseconds(1)
        )
    }

    private func decodeAccounts() throws -> [Sub2APIAccountPayload] {
        let currentTimestamp = ISO8601DateFormatter().string(from: Date())
        let body = #"""
        [
            {"id":1,"name":"Primary","status":"active","schedulable":true,"parent_account_id":null,"credentials":{"plan_type":"pro"},"extra":{"codex_5h_used_percent":0,"codex_7d_used_percent":0,"codex_usage_updated_at":"\#(currentTimestamp)"}},
            {"id":2,"status":"active","schedulable":true,"parent_account_id":null,"credentials":{"plan_type":"pro"},"extra":{"codex_5h_used_percent":0,"codex_7d_used_percent":0,"codex_usage_updated_at":"\#(currentTimestamp)"}},
            {"id":3,"status":"active","schedulable":true,"parent_account_id":1,"credentials":{"plan_type":"pro"},"extra":{"codex_5h_used_percent":0,"codex_7d_used_percent":0,"codex_usage_updated_at":"\#(currentTimestamp)"}},
            {"id":4,"status":"active","schedulable":true,"parent_account_id":null,"credentials":{"plan_type":"plus"},"extra":{"codex_5h_used_percent":0,"codex_7d_used_percent":0,"codex_usage_updated_at":"\#(currentTimestamp)"}}
        ]
        """#
        return try JSONDecoder().decode([Sub2APIAccountPayload].self, from: Data(body.utf8))
    }

    private func decodeAccountsWithNewAccount(
        plan: String
    ) throws -> [Sub2APIAccountPayload] {
        var accounts = try decodeAccounts()
        let currentTimestamp = ISO8601DateFormatter().string(from: Date())
        let body = #"""
        {"id":5,"status":"active","schedulable":true,"parent_account_id":null,"credentials":{"plan_type":"\#(plan)"},"extra":{"codex_5h_used_percent":0,"codex_7d_used_percent":0,"codex_usage_updated_at":"\#(currentTimestamp)"}}
        """#
        accounts.append(
            try JSONDecoder().decode(Sub2APIAccountPayload.self, from: Data(body.utf8))
        )
        return accounts
    }

    private func decodeUsageAccount(
        id: Int64,
        status: String,
        parentAccountID: Int64? = nil,
        updatedAt: String?
    ) throws -> Sub2APIAccountPayload {
        var extra: [String: Any] = [
            "codex_5h_used_percent": 25,
            "codex_7d_used_percent": 50
        ]
        if let updatedAt {
            extra["codex_usage_updated_at"] = updatedAt
        }
        let parent: Any = parentAccountID.map { NSNumber(value: $0) } ?? NSNull()
        let data = try JSONSerialization.data(withJSONObject: [
            "id": NSNumber(value: id),
            "status": status,
            "schedulable": true,
            "parent_account_id": parent,
            "credentials": ["plan_type": "plus"],
            "extra": extra
        ])
        return try JSONDecoder().decode(Sub2APIAccountPayload.self, from: data)
    }

    private func decodeLimitedUsageAccount(
        id: Int64,
        updatedAt: String
    ) throws -> Sub2APIAccountPayload {
        let resetAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(60 * 60))
        let data = try JSONSerialization.data(withJSONObject: [
            "id": NSNumber(value: id),
            "status": "active",
            "schedulable": true,
            "parent_account_id": NSNull(),
            "rate_limit_reset_at": resetAt,
            "credentials": ["plan_type": "plus"],
            "extra": [
                "codex_5h_used_percent": 25,
                "codex_7d_used_percent": 50,
                "codex_usage_updated_at": updatedAt
            ]
        ])
        return try JSONDecoder().decode(Sub2APIAccountPayload.self, from: data)
    }

    private func decodeRecoveryAccount(
        id: Int64,
        plan: String = "plus",
        status: String = "active",
        fiveHourUsedPercent: Double?,
        fiveHourResetAt: Date? = nil,
        sevenDayUsedPercent: Double,
        sevenDayResetAt: Date? = nil,
        usageUpdatedAt: String,
        rateLimitResetAt: Date? = nil
    ) throws -> Sub2APIAccountPayload {
        let formatter = ISO8601DateFormatter()
        var extra: [String: Any] = [
            "codex_7d_used_percent": sevenDayUsedPercent,
            "codex_usage_updated_at": usageUpdatedAt
        ]
        if let fiveHourUsedPercent {
            extra["codex_5h_used_percent"] = fiveHourUsedPercent
        }
        if let fiveHourResetAt {
            extra["codex_5h_reset_at"] = formatter.string(from: fiveHourResetAt)
        }
        if let sevenDayResetAt {
            extra["codex_7d_reset_at"] = formatter.string(from: sevenDayResetAt)
        }
        var account: [String: Any] = [
            "id": NSNumber(value: id),
            "status": status,
            "schedulable": true,
            "parent_account_id": NSNull(),
            "credentials": ["plan_type": plan],
            "extra": extra
        ]
        if let rateLimitResetAt {
            account["rate_limit_reset_at"] = formatter.string(from: rateLimitResetAt)
        }
        let data = try JSONSerialization.data(withJSONObject: account)
        return try JSONDecoder().decode(Sub2APIAccountPayload.self, from: data)
    }

    private func makeUsageRefreshFixture(
        client: RecordingAccountsClient
    ) throws -> (monitor: Sub2APIPoolMonitor, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeTokenUsageRefreshTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let baseURL = try XCTUnwrap(URL(string: "https://relay.example.com/api/v1"))
        let sessionStore = FileSub2APISessionStore(supportDirectory: directory)
        let connectionStore = FileSub2APIConnectionStore(supportDirectory: directory)
        try sessionStore.save(Sub2APISession(accessToken: "test", refreshToken: nil, expiresAt: nil))
        try connectionStore.save(Sub2APIConnection(baseURL: baseURL, email: "admin@example.com"))
        return (
            Sub2APIPoolMonitor(
                client: client,
                sessionStore: sessionStore,
                connectionStore: connectionStore,
                capacityConfigurationStore: FileSub2APICapacityConfigurationStore(
                    supportDirectory: directory
                ),
                pageSize: 100,
                maximumPages: 10,
                staleAfter: 15 * 60,
                minimumRefreshInterval: 0,
                usageRefreshInterval: 10 * 60,
                usageReadbackAttempts: 3,
                usageReadbackDelay: .milliseconds(1)
            ),
            directory
        )
    }
}

private actor FixedAccountsClient: Sub2APIClientServing {
    let accounts: [Sub2APIAccountPayload]

    init(accounts: [Sub2APIAccountPayload]) {
        self.accounts = accounts
    }

    func login(baseURL: URL, email: String, password: String) async throws -> Sub2APILoginResult {
        throw Sub2APIError.serverUnavailable
    }

    func completeTwoFactor(
        baseURL: URL,
        tempToken: String,
        code: String
    ) async throws -> Sub2APISession {
        throw Sub2APIError.serverUnavailable
    }

    func fetchAccounts(
        baseURL: URL,
        pageSize: Int,
        maximumPages: Int
    ) async throws -> [Sub2APIAccountPayload] {
        accounts
    }

    func refreshAccountCredentials(baseURL: URL, accountIDs: [Int64]) async throws {}

    func refreshAccountUsage(baseURL: URL, accountIDs: [Int64]) async throws -> Set<Int64> { Set(accountIDs) }
}

private actor RecordingAccountsClient: Sub2APIClientServing {
    private var accountResponses: [[Sub2APIAccountPayload]]
    private let fallbackAccounts: [Sub2APIAccountPayload]
    private let usageError: Sub2APIError?
    private(set) var fetchCount = 0
    private(set) var credentialRequests: [[Int64]] = []
    private(set) var usageRequests: [[Int64]] = []

    init(
        accountResponses: [[Sub2APIAccountPayload]],
        usageError: Sub2APIError? = nil
    ) {
        self.accountResponses = accountResponses
        fallbackAccounts = accountResponses.last ?? []
        self.usageError = usageError
    }

    func login(baseURL: URL, email: String, password: String) async throws -> Sub2APILoginResult {
        throw Sub2APIError.serverUnavailable
    }

    func completeTwoFactor(
        baseURL: URL,
        tempToken: String,
        code: String
    ) async throws -> Sub2APISession {
        throw Sub2APIError.serverUnavailable
    }

    func fetchAccounts(
        baseURL: URL,
        pageSize: Int,
        maximumPages: Int
    ) async throws -> [Sub2APIAccountPayload] {
        fetchCount += 1
        guard !accountResponses.isEmpty else { return fallbackAccounts }
        return accountResponses.removeFirst()
    }

    func refreshAccountCredentials(baseURL: URL, accountIDs: [Int64]) async throws {
        credentialRequests.append(accountIDs)
    }

    func refreshAccountUsage(baseURL: URL, accountIDs: [Int64]) async throws -> Set<Int64> {
        usageRequests.append(accountIDs)
        if let usageError { throw usageError }
        return Set(accountIDs)
    }
}
