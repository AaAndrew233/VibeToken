import Foundation
import XCTest
@testable import VibeToken

final class Sub2APIPoolAggregatorTests: XCTestCase {
    func testStaleProDoesNotHideOtherAccountsDuringSync() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var accounts = (1...10).map { id in
            var pro = account(id: Int64(id), capacityTier: .pro10, fiveHour: nil, sevenDay: 20,
                              updatedAt: id == 10 ? now.addingTimeInterval(-901) : now)
            pro.proPlan = .pro100
            return pro
        }
        let reset = now.addingTimeInterval(600)
        for id in [11, 12] {
            accounts.append(account(id: Int64(id), plan: "Plus", fiveHour: 100, sevenDay: 40,
                                    updatedAt: now, fiveHourResetAt: reset))
        }
        let pool = Sub2APIPoolAggregator.aggregate(accounts: accounts, fetchedAt: now, staleAfter: 900)
        let card = CodexRelayQuota(status: .syncing, snapshot: pool)
        XCTAssertEqual(pool.effectiveCapacity.availableAccounts, 10)
        XCTAssertEqual(pool.displayedAvailableAccountTotal, 12)
        XCTAssertEqual(pool.effectiveCapacity.nextRecoveryAt, reset)
        // 9 个可核算的周额度 Pro 和 2 个受限 Plus。过期 Pro 不是已耗尽的账号。
        XCTAssertEqual(try XCTUnwrap(card.snapshot?.displayedRemainingFraction), 72.0 / 92, accuracy: 0.000_001)
        XCTAssertTrue(try XCTUnwrap(card.statusText(.simplifiedChinese)).contains("部分账号待更新"))
    }

    func testCodexCardDistinguishesExhaustedUnknownAndDisconnectedRelay() {
        let now = Date()
        let reset = now.addingTimeInterval(3600)
        let limited = account(id: 1, plan: "Plus", fiveHour: 100, sevenDay: 40, updatedAt: now,
                              fiveHourResetAt: reset, sevenDayResetAt: reset)
        let pool = Sub2APIPoolAggregator.aggregate(accounts: [limited], fetchedAt: now, staleAfter: 900)
        let exhausted = CodexRelayQuota(status: .connected, snapshot: pool)
        XCTAssertEqual(exhausted.snapshot?.displayedRemainingFraction, 0)
        XCTAssertEqual(exhausted.snapshot?.effectiveCapacity.nextRecoveryAt, reset)
        XCTAssertNil(exhausted.statusText(.english))
        XCTAssertTrue(exhausted.needsAttention)

        let missing = account(id: 2, plan: "Plus", fiveHour: nil, sevenDay: nil, updatedAt: nil)
        let incomplete = CodexRelayQuota(status: .connected, snapshot: Sub2APIPoolAggregator.aggregate(
            accounts: [limited, missing], fetchedAt: now, staleAfter: 900))
        XCTAssertNil(incomplete.snapshot?.displayedRemainingFraction)
        XCTAssertNotNil(incomplete.statusText(.english))

        let disconnected = CodexRelayQuota(status: .disconnected, snapshot: pool)
        XCTAssertNil(disconnected.snapshot)
        XCTAssertEqual(disconnected.statusText(.english), Localizer.text(.notConfigured, language: .english))
        XCTAssertNotNil(CodexRelayQuota(status: .failed(.requestTimedOut), snapshot: pool).statusText(.english))
    }

    func testEachWindowUsesOnlyItsOwnFreshReadings() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let weekOnly = account(id: 1, plan: "Plus", fiveHour: nil, sevenDay: 30, updatedAt: now)
        let partial = Sub2APIPoolAggregator.aggregate(accounts: [weekOnly], fetchedAt: now, staleAfter: 900)
        XCTAssertNil(partial.displayedRemainingFraction, "缺少必要窗口时不猜有效剩余")
        XCTAssertNil(partial.fiveHour.remainingFraction)
        XCTAssertEqual(partial.sevenDay.remainingFraction, 0.7)

        let shortOnly = account(id: 2, plan: "Plus", fiveHour: 20, sevenDay: nil, updatedAt: now)
        let expired = account(id: 3, plan: "Plus", fiveHour: 100, sevenDay: 50, updatedAt: now,
                              fiveHourResetAt: now)
        let old = account(id: 4, capacityTier: .pro20, fiveHour: 0, sevenDay: 0, updatedAt: now.addingTimeInterval(-901))
        let pool = Sub2APIPoolAggregator.aggregate(
            accounts: [weekOnly, shortOnly, expired, old], fetchedAt: now, staleAfter: 900)
        XCTAssertNil(pool.displayedRemainingFraction, "不能把不同账号的窗口拼成完整余额")
        XCTAssertEqual(pool.fiveHour.observedAccounts, 1)
        XCTAssertEqual(pool.fiveHour.remainingFraction, 0.8)
        XCTAssertEqual(pool.sevenDay.observedAccounts, 2)
        XCTAssertEqual(try XCTUnwrap(pool.sevenDay.remainingFraction), 0.6, accuracy: 0.000_001)
    }

    func testCachedQuotaShowsReadingTimeWhileRefreshingOrAfterFailure() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let pool = Sub2APIPoolAggregator.aggregate(
            accounts: [account(id: 1, fiveHour: 20, sevenDay: 30, updatedAt: now)],
            fetchedAt: now, staleAfter: 900)
        for status in [Sub2APIStatus.syncing, .failed(.requestTimedOut)] {
            let card = CodexRelayQuota(status: status, snapshot: pool)
            let text = try XCTUnwrap(card.statusText(.simplifiedChinese))
            XCTAssertTrue(text.contains("上次读数"))
            XCTAssertTrue(text.contains(Sub2APIQuotaResetFormatter.string(from: now, language: .simplifiedChinese)))
            XCTAssertFalse(try XCTUnwrap(CodexRelayQuota(status: status, snapshot: nil).statusText(.english))
                .contains("Last reading"))
        }
    }

    func testSkippedUnknownAccountDoesNotBlockTotalsOrChangeAccountCounts() throws {
        let now = Date()
        for schedulable in [false, true] {
            let skipped = account(id: 1, schedulable: schedulable, plan: "Free",
                                  capacityTier: .excluded, fiveHour: nil, sevenDay: nil, updatedAt: nil)
            let plus = account(id: 2, plan: "Plus", fiveHour: 20, sevenDay: 50, updatedAt: now)
            let snapshot = Sub2APIPoolAggregator.aggregate(
                accounts: [skipped, plus], fetchedAt: now, staleAfter: 900
            )
            XCTAssertEqual(snapshot.totalAccounts, 2)
            XCTAssertEqual(snapshot.eligibleAccounts, schedulable ? 2 : 1)
            XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, schedulable ? 2 : 1)
            XCTAssertEqual(snapshot.skippedCapacityAccounts, 1)
            XCTAssertEqual(snapshot.unconfiguredCapacityAccounts, 0)
            XCTAssertEqual(snapshot.missingWindowAccounts, 0)
            XCTAssertEqual(snapshot.totalCapacityWeight, 1)
            XCTAssertEqual(snapshot.fiveHour.observedAccounts, 1)
            XCTAssertEqual(snapshot.sevenDay.observedAccounts, 1)
            XCTAssertEqual(try XCTUnwrap(snapshot.displayedRemainingFraction), 0.5, accuracy: 0.000_001)
            XCTAssertFalse(snapshot.hasEstimatedWeights)
        }
    }

    func testSkippedAccountDoesNotDeterminePoolRecoveryOrResetTimes() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let earlyReset = now.addingTimeInterval(60)
        let includedReset = now.addingTimeInterval(600)
        let skipped = account(id: 1, capacityTier: .excluded, fiveHour: 100, sevenDay: 20,
                              updatedAt: now, fiveHourResetAt: earlyReset, sevenDayResetAt: earlyReset)
        let included = account(id: 2, plan: "Plus", fiveHour: 100, sevenDay: 20,
                               updatedAt: now, fiveHourResetAt: includedReset, sevenDayResetAt: includedReset)
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [skipped, included], fetchedAt: now, staleAfter: 900
        )
        XCTAssertEqual(snapshot.totalAccounts, 2)
        XCTAssertEqual(snapshot.effectiveCapacity.windowLimitedAccounts, 2)
        XCTAssertEqual(snapshot.effectiveCapacity.nextRecoveryAt, includedReset)
        XCTAssertEqual(snapshot.fiveHour.nextResetAt, includedReset)
        XCTAssertEqual(snapshot.sevenDay.nextResetAt, includedReset)
        XCTAssertEqual(snapshot.totalCapacityWeight, 1)
    }

    func testSkippingEveryAccountDoesNotInventFullCapacity() {
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [account(id: 1, plan: "Free", capacityTier: .excluded,
                               fiveHour: nil, sevenDay: nil, updatedAt: nil)],
            fetchedAt: Date(), staleAfter: 900
        )
        XCTAssertEqual(snapshot.totalAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 1)
        XCTAssertEqual(snapshot.skippedCapacityAccounts, 1)
        XCTAssertEqual(snapshot.totalCapacityWeight, 0)
        XCTAssertNil(snapshot.displayedRemainingFraction)
        XCTAssertNil(snapshot.fiveHour.remainingFraction)
        XCTAssertNil(snapshot.sevenDay.remainingFraction)
    }

    func testWeeklyProAndPlusUseSeparateWindowDenominators() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var pro = account(id: 1, capacityTier: .pro20, fiveHour: nil, sevenDay: 50, updatedAt: now)
        pro.proPlan = .pro200
        let plus = account(id: 2, plan: "Plus", fiveHour: 20, sevenDay: 25, updatedAt: now)
        let snapshot = Sub2APIPoolAggregator.aggregate(accounts: [pro, plus], fetchedAt: now, staleAfter: 900)

        XCTAssertEqual(snapshot.missingWindowAccounts, 0)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 2)
        XCTAssertEqual(snapshot.fiveHour.observedAccounts, 1)
        XCTAssertEqual(snapshot.fiveHour.totalCapacityWeight, 1)
        XCTAssertEqual(try XCTUnwrap(snapshot.fiveHour.remainingFraction), 0.8, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.sevenDay.totalCapacityWeight, 21)
        XCTAssertEqual(snapshot.sevenDay.remainingEquivalentAccounts, 10.75, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 10.75, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(snapshot.effectiveCapacity.totalAvailableFiveHourRemainingFraction), 0.8, accuracy: 0.000_001)
        XCTAssertTrue(snapshot.hasEstimatedWeights)
        XCTAssertTrue(snapshot.plans.contains { $0.plan == "Pro $200" })
    }

    func testPlanOnlyDoesNotGuessWeightOrZeroOutAvailableAccount() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var pro = account(id: 1, capacityTier: nil, fiveHour: nil, sevenDay: 40, updatedAt: now)
        pro.proPlan = .pro500
        let snapshot = Sub2APIPoolAggregator.aggregate(accounts: [pro], fetchedAt: now, staleAfter: 900)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 1)
        XCTAssertEqual(snapshot.missingWindowAccounts, 0)
        XCTAssertEqual(snapshot.unconfiguredCapacityAccounts, 1)
        XCTAssertNil(snapshot.displayedRemainingFraction)
        XCTAssertNil(snapshot.fiveHour.remainingFraction)
        XCTAssertEqual(pro.quotaStatus(at: now, staleAfter: 900), .weekly(sevenDayRemainingPercent: 60))
    }

    func testUnconfirmedOrMissingWeeklyDataRemainsUnknown() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let unconfirmed = account(id: 1, capacityTier: .pro20, fiveHour: nil, sevenDay: 40, updatedAt: now)
        var missingWeek = account(id: 2, capacityTier: .pro20, fiveHour: nil, sevenDay: nil, updatedAt: now)
        missingWeek.proPlan = .pro100
        let snapshot = Sub2APIPoolAggregator.aggregate(accounts: [unconfirmed, missingWeek], fetchedAt: now, staleAfter: 900)
        XCTAssertEqual(snapshot.missingWindowAccounts, 2)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 2)
        XCTAssertNil(snapshot.displayedRemainingFraction)
    }

    func testWeeklyProExhaustionAndProvidedFiveHourLimitsRemainEffective() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var weekly = account(id: 1, capacityTier: .pro5, fiveHour: nil, sevenDay: 100,
                             updatedAt: now, sevenDayResetAt: now.addingTimeInterval(600))
        weekly.proPlan = .pro100
        var dual = account(id: 2, capacityTier: .pro20, fiveHour: 100, sevenDay: 20,
                           updatedAt: now, fiveHourResetAt: now.addingTimeInterval(900))
        dual.proPlan = .pro200
        let snapshot = Sub2APIPoolAggregator.aggregate(accounts: [weekly, dual], fetchedAt: now, staleAfter: 900)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 0)
        XCTAssertEqual(snapshot.effectiveCapacity.windowLimitedAccounts, 2)
        XCTAssertEqual(snapshot.effectiveCapacity.nextRecoveryAt, now.addingTimeInterval(600))
        XCTAssertEqual(snapshot.displayedRemainingFraction, 0)
    }

    func testStaleExhaustionDoesNotOverrideSchedulableAccountStatus() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [account(id: 1, fiveHour: 100, sevenDay: 20,
                               updatedAt: now.addingTimeInterval(-3_600))],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 1)
        XCTAssertEqual(snapshot.plans.first?.availableAccountCount, 1)
        XCTAssertEqual(snapshot.staleWindowAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.windowLimitedAccounts, 0)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 0)
    }

    func testAggregatesPhysicalSchedulableAccountsAndExcludesShadows() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let accounts = [
            account(id: 1, plan: "Pro", fiveHour: 0, sevenDay: 20, updatedAt: now),
            account(
                id: 2,
                plan: "Pro",
                fiveHour: 50,
                sevenDay: 100,
                updatedAt: now
            ),
            account(id: 3, plan: "Unknown", fiveHour: nil, sevenDay: nil, updatedAt: nil),
            account(id: 4, status: "error", schedulable: false, plan: "Pro", fiveHour: 10, sevenDay: 10, updatedAt: now),
            account(id: 5, parentID: 1, plan: "Pro", fiveHour: 0, sevenDay: 0, updatedAt: now)
        ]

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalAccounts, 4)
        XCTAssertEqual(snapshot.eligibleAccounts, 3)
        XCTAssertEqual(snapshot.unavailableAccounts, 1)
        XCTAssertEqual(snapshot.excludedShadowAccounts, 1)
        XCTAssertEqual(snapshot.missingWindowAccounts, 1)
        XCTAssertEqual(snapshot.staleWindowAccounts, 0)
        XCTAssertEqual(snapshot.effectiveCapacity.observedAccounts, 3)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 2)
        XCTAssertEqual(snapshot.effectiveCapacity.windowLimitedAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 0.8, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccountRemainingFraction, 0.8)
        XCTAssertEqual(snapshot.displayedRemainingFraction, 0.4)
        XCTAssertEqual(snapshot.pendingCapacityAccounts, 1)
        XCTAssertEqual(snapshot.fiveHour.observedAccounts, 2)
        XCTAssertEqual(snapshot.fiveHour.remainingEquivalentAccounts, 1, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(snapshot.fiveHour.remainingFraction), 0.5, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.sevenDay.remainingEquivalentAccounts, 0.8, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.plans.first?.plan, "Pro")
        XCTAssertEqual(snapshot.plans.first?.accountCount, 2)
        XCTAssertEqual(snapshot.plans.first?.availableAccountCount, 1)
    }

    func testClampsInvalidUpstreamPercentages() {
        let now = Date()
        let accounts = [
            account(id: 1, fiveHour: -20, sevenDay: 150, updatedAt: now),
            account(id: 2, fiveHour: 500, sevenDay: -1, updatedAt: now)
        ]

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.fiveHour.remainingEquivalentAccounts, 0, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.sevenDay.remainingEquivalentAccounts, 0, accuracy: 0.000_001)
    }

    func testCountsEachPhysicalAccountIDOnlyOnce() {
        let now = Date()
        let accounts = [
            account(id: 1, fiveHour: 10, sevenDay: 20, updatedAt: now),
            account(id: 1, fiveHour: 30, sevenDay: 40, updatedAt: now),
            account(id: 2, parentID: 1, fiveHour: 0, sevenDay: 0, updatedAt: now),
            account(id: 2, parentID: 1, fiveHour: 0, sevenDay: 0, updatedAt: now)
        ]

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalAccounts, 1)
        XCTAssertEqual(snapshot.eligibleAccounts, 1)
        XCTAssertEqual(snapshot.excludedShadowAccounts, 1)
        XCTAssertEqual(snapshot.fiveHour.observedAccounts, 1)
        XCTAssertEqual(snapshot.fiveHour.remainingEquivalentAccounts, 0.7, accuracy: 0.000_001)
    }

    func testEffectiveCapacityRequiresBothWindowsToHaveRemainingQuota() throws {
        let now = Date()
        let accounts = (1...11).map { id in
            account(
                id: Int64(id),
                plan: id <= 7 ? "Plus" : "Pro",
                fiveHour: 0,
                sevenDay: id == 1 ? 21 : 100,
                updatedAt: now
            )
        }

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.eligibleAccounts, 11)
        XCTAssertEqual(snapshot.totalCapacityAccounts, 11)
        XCTAssertEqual(snapshot.displayedAvailableAccountFraction, 1.0 / 11.0)
        XCTAssertEqual(
            try XCTUnwrap(snapshot.displayedRemainingFraction),
            0.79 / 11,
            accuracy: 0.000_001
        )
        XCTAssertEqual(snapshot.effectiveCapacity.observedAccounts, 11)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.windowLimitedAccounts, 10)
        XCTAssertEqual(snapshot.fiveHour.remainingFraction, 1.0 / 11.0)
        XCTAssertEqual(try XCTUnwrap(snapshot.sevenDay.remainingFraction), 0.79 / 11, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 0.79, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.fiveHourRemainingEquivalentAccounts, 1, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.sevenDayRemainingEquivalentAccounts, 0.79, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccountFraction, 1.0 / 11.0)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccountRemainingFraction, 0.79)
        XCTAssertEqual(snapshot.effectiveCapacity.totalAvailableRemainingFraction, 0.79)
        XCTAssertEqual(snapshot.effectiveCapacity.availableFiveHourRemainingFraction, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.availableSevenDayRemainingFraction, 0.79)
        XCTAssertEqual(
            snapshot.plans.map { "\($0.plan):\($0.availableAccountCount)/\($0.accountCount)" },
            ["Plus:1/7", "Pro:0/4"]
        )
        XCTAssertEqual(
            try XCTUnwrap(snapshot.effectiveCapacity.poolRemainingFraction),
            0.79 / 11,
            accuracy: 0.000_001
        )
    }

    func testRuntimeRateLimitStillBlocksAnAccountWithStaleUsage() {
        let now = Date()
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    fiveHour: 0,
                    sevenDay: 100,
                    updatedAt: now.addingTimeInterval(-1_000),
                    rateLimitResetAt: now.addingTimeInterval(600)
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.staleWindowAccounts, 0)
        XCTAssertEqual(snapshot.missingWindowAccounts, 0)
        XCTAssertEqual(snapshot.effectiveCapacity.observedAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 0)
        XCTAssertEqual(snapshot.effectiveCapacity.windowLimitedAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 0)
    }

    func testAvailableAccountSummaryExcludesRuntimeUnavailableAccounts() throws {
        let now = Date()
        let availableAccounts = (1...7).map { id in
            account(
                id: Int64(id),
                plan: id <= 6 ? "Pro" : "Plus",
                fiveHour: 1.6,
                sevenDay: 1.6,
                updatedAt: now
            )
        }
        let runtimeUnavailableAccounts = (8...9).map { id in
            account(
                id: Int64(id),
                schedulable: false,
                plan: "Free",
                fiveHour: 0,
                sevenDay: 0,
                updatedAt: now
            )
        }
        let inactiveAccounts = (10...12).map { id in
            account(
                id: Int64(id),
                status: "error",
                schedulable: false,
                plan: "Free",
                fiveHour: 0,
                sevenDay: 0,
                updatedAt: now
            )
        }

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: availableAccounts + runtimeUnavailableAccounts + inactiveAccounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalAccounts, 12)
        XCTAssertEqual(snapshot.eligibleAccounts, 7)
        XCTAssertEqual(snapshot.unavailableAccounts, 5)
        XCTAssertEqual(snapshot.totalCapacityAccounts, 9)
        XCTAssertEqual(snapshot.displayedAvailableAccountTotal, 7)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 7)
        XCTAssertEqual(try XCTUnwrap(snapshot.displayedAvailableAccountFraction), 1, accuracy: 0.000_001)
        XCTAssertEqual(
            snapshot.plans.map { "\($0.plan):\($0.availableAccountCount)/\($0.accountCount)" },
            ["Pro:6/6", "Plus:1/1"]
        )
    }

    func testOfficialRuntimeStatusSeparatesRateLimitedAndUnavailableAccounts() {
        let now = Date()
        let accounts = [
            account(
                id: 1,
                schedulable: false,
                fiveHour: 20,
                sevenDay: 30,
                updatedAt: now,
                rateLimitResetAt: now.addingTimeInterval(600)
            ),
            account(
                id: 2,
                fiveHour: 10,
                sevenDay: 20,
                updatedAt: now,
                tempUnschedulableUntil: now.addingTimeInterval(600)
            ),
            account(
                id: 3,
                fiveHour: 10,
                sevenDay: 20,
                updatedAt: now,
                overloadUntil: now.addingTimeInterval(600)
            ),
            account(
                id: 4,
                status: "error",
                fiveHour: 10,
                sevenDay: 20,
                updatedAt: now
            ),
            account(
                id: 5,
                schedulable: false,
                fiveHour: 0,
                sevenDay: 100,
                updatedAt: now
            ),
            account(
                id: 6,
                fiveHour: 0,
                sevenDay: 100,
                updatedAt: now,
                tempUnschedulableUntil: now.addingTimeInterval(600)
            )
        ]

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalAccounts, 6)
        XCTAssertEqual(snapshot.eligibleAccounts, 1)
        XCTAssertEqual(snapshot.unavailableAccounts, 5)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 0)
        XCTAssertEqual(snapshot.effectiveCapacity.windowLimitedAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.nextRecoveryAt, now.addingTimeInterval(600))
    }

    func testNextRecoveryWaitsForEveryBlockingWindowToReset() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let futureReset = now.addingTimeInterval(600)
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    fiveHour: 100,
                    sevenDay: 100,
                    updatedAt: now,
                    fiveHourResetAt: now.addingTimeInterval(-60),
                    sevenDayResetAt: now
                ),
                account(
                    id: 2,
                    fiveHour: 100,
                    sevenDay: 100,
                    updatedAt: now,
                    fiveHourResetAt: futureReset,
                    sevenDayResetAt: now.addingTimeInterval(1_200)
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.effectiveCapacity.nextRecoveryAt, now.addingTimeInterval(1_200))
        XCTAssertEqual(snapshot.fiveHour.nextResetAt, futureReset)
        XCTAssertEqual(snapshot.sevenDay.nextResetAt, now.addingTimeInterval(1_200))
    }

    func testNextRecoveryChoosesEarliestFullyRecoverableAccount() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    fiveHour: 100,
                    sevenDay: 100,
                    updatedAt: now,
                    fiveHourResetAt: now.addingTimeInterval(600),
                    sevenDayResetAt: now.addingTimeInterval(1_200)
                ),
                account(
                    id: 2,
                    fiveHour: 100,
                    sevenDay: 20,
                    updatedAt: now,
                    fiveHourResetAt: now.addingTimeInterval(900)
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.effectiveCapacity.nextRecoveryAt, now.addingTimeInterval(900))
    }

    func testNextRecoveryIsUnknownWhenAnyBlockingWindowHasNoFutureReset() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    fiveHour: 100,
                    sevenDay: 100,
                    updatedAt: now,
                    fiveHourResetAt: now.addingTimeInterval(600),
                    sevenDayResetAt: nil
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertNil(snapshot.effectiveCapacity.nextRecoveryAt)
    }

    func testNextRecoveryIsNilWhenAllResetTimesHaveExpired() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    fiveHour: 100,
                    sevenDay: 100,
                    updatedAt: now,
                    fiveHourResetAt: now.addingTimeInterval(-60),
                    sevenDayResetAt: now,
                    rateLimitResetAt: now.addingTimeInterval(-1)
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertNil(snapshot.effectiveCapacity.nextRecoveryAt)
        XCTAssertNil(snapshot.fiveHour.nextResetAt)
        XCTAssertNil(snapshot.sevenDay.nextResetAt)
    }

    func testMissingOrStaleQuotaDoesNotDisableAccountsOrInventCapacity() {
        let now = Date()
        let accounts = [
            account(id: 1, fiveHour: 0, sevenDay: nil, updatedAt: now),
            account(id: 2, fiveHour: 0, sevenDay: 0, updatedAt: now.addingTimeInterval(-1_000))
        ]

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.missingWindowAccounts, 1)
        XCTAssertEqual(snapshot.staleWindowAccounts, 1)
        XCTAssertEqual(snapshot.totalCapacityAccounts, 2)
        XCTAssertEqual(snapshot.displayedAvailableAccountFraction, 1)
        XCTAssertNil(snapshot.displayedRemainingFraction)
        XCTAssertEqual(snapshot.effectiveCapacity.observedAccounts, 2)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 2)
        XCTAssertNil(snapshot.effectiveCapacity.poolRemainingFraction)
        XCTAssertNil(snapshot.effectiveCapacity.availableAccountRemainingFraction)
        XCTAssertNil(snapshot.effectiveCapacity.totalAvailableRemainingFraction)
        XCTAssertEqual(snapshot.fiveHour.remainingFraction, 1)
        XCTAssertNil(snapshot.sevenDay.remainingFraction)
    }

    func testTotalAvailableCapacityAddsUsableAccountsInsteadOfAveragingThem() throws {
        let now = Date()
        let accounts = [
            account(id: 1, fiveHour: 20, sevenDay: 10, updatedAt: now),
            account(id: 2, fiveHour: 40, sevenDay: 20, updatedAt: now)
        ]

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 2)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccountRemainingFraction, 0.7)
        XCTAssertEqual(snapshot.effectiveCapacity.totalAvailableRemainingFraction, 1.4)
        XCTAssertEqual(snapshot.effectiveCapacity.totalAvailableFiveHourRemainingFraction, 1.4)
        XCTAssertEqual(
            try XCTUnwrap(snapshot.effectiveCapacity.totalAvailableSevenDayRemainingFraction),
            1.7,
            accuracy: 0.000_001
        )
        XCTAssertEqual(snapshot.effectiveCapacity.fiveHourRemainingEquivalentAccounts, 1.4, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.sevenDayRemainingEquivalentAccounts, 1.7, accuracy: 0.000_001)
    }

    func testWeightsSevenPlusAndFourPro20AccountsAsEightySevenCapacityUnits() throws {
        let now = Date()
        let accounts = (1...11).map { id in
            account(
                id: Int64(id),
                plan: id <= 7 ? "Plus" : "Pro",
                capacityTier: id <= 7 ? .plus : .pro20,
                fiveHour: 0,
                sevenDay: 0,
                updatedAt: now
            )
        }

        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: accounts,
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalCapacityAccounts, 11)
        XCTAssertEqual(
            snapshot.plans.map { "\($0.plan):\($0.availableAccountCount)/\($0.accountCount)" },
            ["Plus:7/7", "Pro:4/4"]
        )
        XCTAssertEqual(snapshot.totalCapacityWeight, 87, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 87, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(snapshot.displayedRemainingFraction), 1, accuracy: 0.000_001)
    }

    func testPro20RemainingQuotaContributesTwentyWeightedUnits() throws {
        let now = Date()
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    capacityTier: .pro20,
                    fiveHour: 36,
                    sevenDay: 20,
                    updatedAt: now
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalCapacityWeight, 20, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 12.8, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(snapshot.displayedRemainingFraction), 0.64, accuracy: 0.000_001)
    }

    func testPro10RemainingQuotaContributesTenWeightedUnits() throws {
        let now = Date()
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    capacityTier: .pro10,
                    fiveHour: 40,
                    sevenDay: 25,
                    updatedAt: now
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalCapacityWeight, 10, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 6, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(snapshot.displayedRemainingFraction), 0.6, accuracy: 0.000_001)
    }

    func testPro5AndPro20UseDistinctWeightsAndEachAccountUsesSmallerWindow() throws {
        let now = Date()
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    capacityTier: .pro5,
                    fiveHour: 20,
                    sevenDay: 10,
                    updatedAt: now
                ),
                account(
                    id: 2,
                    capacityTier: .pro20,
                    fiveHour: 10,
                    sevenDay: 50,
                    updatedAt: now
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalCapacityWeight, 25, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 14, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(snapshot.displayedRemainingFraction), 0.56, accuracy: 0.000_001)
    }

    func testUnavailableAccountKeepsItsWeightInTotalCapacityButContributesZero() throws {
        let now = Date()
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    capacityTier: .pro20,
                    fiveHour: 0,
                    sevenDay: 0,
                    updatedAt: now,
                    tempUnschedulableUntil: now.addingTimeInterval(600)
                ),
                account(id: 2, capacityTier: .plus, fiveHour: 0, sevenDay: 0, updatedAt: now)
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.totalCapacityAccounts, 2)
        XCTAssertEqual(snapshot.totalCapacityWeight, 21, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.effectiveCapacity.availableAccounts, 1)
        XCTAssertEqual(snapshot.effectiveCapacity.remainingEquivalentAccounts, 1, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(snapshot.displayedRemainingFraction), 1.0 / 21, accuracy: 0.000_001)
    }

    func testShadowAccountWeightIsExcludedFromCapacity() {
        let now = Date()
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(id: 1, capacityTier: .plus, fiveHour: 0, sevenDay: 0, updatedAt: now),
                account(
                    id: 2,
                    parentID: 1,
                    capacityTier: .pro20,
                    fiveHour: 0,
                    sevenDay: 0,
                    updatedAt: now
                )
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.excludedShadowAccounts, 1)
        XCTAssertEqual(snapshot.totalCapacityWeight, 1, accuracy: 0.000_001)
    }

    func testUnconfiguredProDoesNotHideConfiguredAccountsOrGuessItsWeight() {
        let now = Date()
        let snapshot = Sub2APIPoolAggregator.aggregate(
            accounts: [
                account(
                    id: 1,
                    capacityTier: nil,
                    fiveHour: 60,
                    sevenDay: 25,
                    updatedAt: now
                ),
                account(id: 2, capacityTier: .plus, fiveHour: 0, sevenDay: 0, updatedAt: now)
            ],
            fetchedAt: now,
            staleAfter: 900
        )

        XCTAssertEqual(snapshot.unconfiguredCapacityAccounts, 1)
        XCTAssertEqual(snapshot.totalCapacityWeight, 1, accuracy: 0.000_001)
        XCTAssertEqual(snapshot.displayedRemainingFraction, 1)
        XCTAssertEqual(snapshot.fiveHour.remainingFraction, 1)
        XCTAssertEqual(snapshot.sevenDay.remainingFraction, 1)
        XCTAssertTrue(CodexRelayQuota(status: .connected, snapshot: snapshot).needsAttention)
    }

    private func account(
        id: Int64,
        status: String = "active",
        schedulable: Bool = true,
        parentID: Int64? = nil,
        plan: String = "Pro",
        capacityTier: Sub2APICapacityTier? = .plus,
        fiveHour: Double?,
        sevenDay: Double?,
        updatedAt: Date?,
        fiveHourResetAt: Date? = nil,
        sevenDayResetAt: Date? = nil,
        rateLimitResetAt: Date? = nil,
        overloadUntil: Date? = nil,
        tempUnschedulableUntil: Date? = nil
    ) -> Sub2APIAccountSnapshot {
        Sub2APIAccountSnapshot(
            id: id,
            status: status,
            schedulable: schedulable,
            parentAccountID: parentID,
            plan: plan,
            capacityTier: capacityTier,
            fiveHourUsedPercent: fiveHour,
            fiveHourResetAt: fiveHourResetAt,
            sevenDayUsedPercent: sevenDay,
            sevenDayResetAt: sevenDayResetAt,
            usageUpdatedAt: updatedAt,
            rateLimitResetAt: rateLimitResetAt,
            overloadUntil: overloadUntil,
            tempUnschedulableUntil: tempUnschedulableUntil
        )
    }
}
