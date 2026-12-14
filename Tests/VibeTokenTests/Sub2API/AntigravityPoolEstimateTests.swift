import Foundation
import XCTest
@testable import VibeToken

final class AntigravityPoolEstimateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ name: String, _ minutes: Int?, _ remaining: Double, key: String? = nil,
                         age: TimeInterval = 5, resetIn: TimeInterval? = nil) -> AgentQuotaWindow {
        .init(bucket: name, minutes: minutes, remaining: remaining,
              reset: resetIn.map { now.addingTimeInterval($0) }, observed: now.addingTimeInterval(-age), bucketKey: key)
    }

    func testEqualWeightPerPhysicalAccountGroupAndWindow() throws {
        let a = AntigravityRelayAccount(id: 1, name: nil, runtime: .available, windows: [
            reading("Gemini", 300, 80, key: "g", resetIn: 600), reading("Gemini", 10_080, 90, key: "g"),
            reading("Other", 300, 100, key: "other")
        ])
        let b = AntigravityRelayAccount(id: 2, name: nil, runtime: .available, windows: [
            reading("Gemini Pro", 300, 20, key: "g", resetIn: 120), reading("Gemini Pro", 10_080, 0, key: "g"),
            reading("Gemini Pro", 300, 20, key: "g")
        ])
        let groups = AntigravityRelayQuota.accounts([a, b, b]).poolEstimates(at: now)
        XCTAssertEqual(groups.count, 2)
        let gemini = try XCTUnwrap(groups.first { $0.id == "g" })
        XCTAssertEqual(gemini.fiveHour.percent, 50)
        XCTAssertEqual(gemini.fiveHour.count, 2)
        XCTAssertEqual(gemini.fiveHour.earliestReset, now.addingTimeInterval(120))
        XCTAssertEqual(gemini.sevenDay.percent, 45)
        XCTAssertEqual(gemini.effective.percent, 40)
        XCTAssertEqual(gemini.effective.count, 2)
        let other = try XCTUnwrap(groups.first { $0.id == "other" })
        XCTAssertEqual(other.fiveHour.percent, 100)
        XCTAssertNil(other.sevenDay.percent)
        XCTAssertNil(other.effective.percent)
    }

    func testIncompleteCoverageDoesNotInventZeroOrWindowLength() throws {
        let accounts: [AntigravityRelayAccount] = [
            .init(id: 1, name: nil, runtime: .available, windows: [reading("Gemini", 300, 70), reading("Gemini", 10_080, 50, age: 3600)]),
            .init(id: 2, name: nil, runtime: .available, windows: [reading("Gemini", 300, 10, resetIn: 0), reading("Legacy", nil, 75)]),
            .init(id: 3, name: nil, runtime: .available, windows: [reading("Gemini", 300, .nan)]),
            .init(id: 4, name: nil, runtime: .unavailable)
        ]
        let groups = AntigravityRelayQuota.accounts(accounts).poolEstimates(at: now)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.fiveHour.count, 1)
        XCTAssertEqual(groups.first?.fiveHour.percent, 70)
        XCTAssertEqual(groups.first?.sevenDay.count, 0)
        XCTAssertNil(groups.first?.sevenDay.percent)
        XCTAssertNil(groups.first?.effective.percent)
        XCTAssertTrue(AntigravityRelayQuota.failed(.serverUnavailable).poolEstimates(at: now).isEmpty)
    }

    func testRuntimeBlocksContributeNoUsableCapacityWithKnownWindows() {
        let window = reading("Gemini", 300, 90)
        let pair = [window, reading("Gemini", 10_080, 60)]
        let group = AntigravityRelayQuota.accounts([
            .init(id: 1, name: nil, runtime: .available, windows: pair),
            .init(id: 2, name: nil, runtime: .rateLimited, windows: pair),
            .init(id: 3, name: nil, runtime: .unavailable, windows: pair)
        ]).poolEstimates(at: now).first
        XCTAssertEqual(group?.fiveHour.percent, 30)
        XCTAssertEqual(group?.fiveHour.count, 3)
        XCTAssertEqual(group?.effective.count, 3)
        XCTAssertEqual(group?.effective.percent, 20)
    }

    func testEffectiveNeedsFreshPairFromSameAccountAndGroup() throws {
        let a = AntigravityRelayAccount(id: 1, name: nil, runtime: .available, windows: [
            reading("Gemini", 300, 80), reading("Gemini", 10_080, 10, resetIn: 0), reading("Other", 10_080, 90)
        ])
        let b = AntigravityRelayAccount(id: 2, name: nil, runtime: .available, windows: [reading("Gemini", 10_080, 70)])
        let unpaired = AntigravityRelayQuota.accounts([a, b]).poolEstimates(at: now)
        XCTAssertTrue(unpaired.allSatisfy { $0.effective.percent == nil })

        let c = AntigravityRelayAccount(id: 3, name: nil, runtime: .available, windows: [
            reading("Gemini", 300, 25), reading("Gemini", 10_080, 50)
        ])
        let mixed = try XCTUnwrap(AntigravityRelayQuota.accounts([a, b, c]).poolEstimates(at: now).first { $0.id == "Gemini" })
        XCTAssertEqual(mixed.effective.count, 1)
        XCTAssertEqual(mixed.effective.percent, 25)
    }
}
