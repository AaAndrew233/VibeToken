import XCTest

@testable import VibeToken

final class AntigravityQuotaTests: XCTestCase {
  func testReadsDistinctModelGroupsAndOptionalResets() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sample =
      #"{"response":{"groups":[{"buckets":[{"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0,"resetTime":"2030-01-01T12:34:56Z"},{"bucketId":"gemini-5h","window":"5h","remainingFraction":0.75}]},{"buckets":[{"bucketId":"3p-5h","window":"5h","remainingFraction":1}]}]}}"#
    let account = try XCTUnwrap(AntigravityQuotaReader.decode(Data(sample.utf8), now: now))
    XCTAssertFalse(account.identified)
    XCTAssertEqual(account.windows.map(\.remaining), [75, 0, 100])
    XCTAssertEqual(account.windows.map(\.minutes), [300, 10080, 300])
    XCTAssertNil(account.windows[0].reset)
    XCTAssertNotNil(account.windows[1].reset)
    XCTAssertEqual(account.windows[2].title(.simplifiedChinese), "Claude / GPT · 5 小时")
    XCTAssertEqual(account.status(at: now), .available)
  }

  func testMissingAndInvalidReadingsDoNotBecomeBalances() {
    let sample =
      #"{"response":{"groups":[{"buckets":[{"bucketId":"a","window":"5h"},{"bucketId":"b","remainingFraction":3},{"bucketId":"c","remainingFraction":1,"disabled":true},{"bucketId":"d","remainingFraction":0.5,"resetTime":"invalid"}]}]}}"#
    XCTAssertNil(AntigravityQuotaReader.decode(Data(sample.utf8), now: Date()))
  }

  func testQuotaDiscoveryWithoutUsageAndManualRefresh() async {
    let source = QuotaFixture()
    let sources: [any UsageSourceAdapter] = [UsageOnlyFixture(), source]
    let groups = await UsageIngestionCoordinator.discoverQuotaGroups(in: sources, force: true)
    XCTAssertEqual(groups.map(\.id), ["quota-fixture"])
    let forced = await source.forced
    XCTAssertTrue(forced)
  }

  func testLocalDesktopIntegrationWhenRequested() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["VIBETOKEN_TEST_RUNNING_ANTIGRAVITY"] == "1")
    let reader = AntigravityQuotaReader(home: FileManager.default.homeDirectoryForCurrentUser)
    XCTAssertTrue(reader.isInstalled)
    let accounts = await reader.accounts(force: true)
    let account = try XCTUnwrap(accounts.first)
    XCTAssertFalse(account.identified)
    XCTAssertFalse(account.windows.isEmpty)
    XCTAssertTrue(account.windows.allSatisfy { (0...100).contains($0.remaining) })
  }
}

private struct UsageOnlyFixture: UsageSourceAdapter {
  let sourceIdentifier = "usage-fixture"
  let displayName = "Usage fixture"
  let accuracy = UsageAccuracy.exact
  func discover() async -> Bool { true }
  func ingestRecentSessions(now: Date) async throws {}
  func watchTargets(now: Date) async throws -> UsageWatchTargets { .empty }
}

private actor QuotaFixture: AgentQuotaSource {
  let sourceIdentifier = "quota-fixture"
  let displayName = "Quota fixture"
  let accuracy = UsageAccuracy.exact
  var forced = false
  func discover() async -> Bool { false }
  func discoverQuota() async -> Bool { true }
  func quotaAccounts(force: Bool) async -> [AgentQuotaAccount] {
    forced = force
    return []
  }
  func ingestRecentSessions(now: Date) async throws {}
  func watchTargets(now: Date) async throws -> UsageWatchTargets { .empty }
}
