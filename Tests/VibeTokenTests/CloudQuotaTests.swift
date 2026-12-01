import CloudQuotaKit
import SwiftUI
import XCTest

@testable import VibeToken

final class CloudQuotaTests: XCTestCase {
  static let colab =
    #"{"updated_at":"2026-12-01T15:30:57+08:00","combined_balance":74.5,"combined_monthly_quota":200,"combined_usage_rate_hourly":0,"total_active_assignments":1,"accounts":[{"name":"alpha","ok":true,"monthly_quota":100,"balance":74.5,"usage_rate_hourly":0,"active_assignments":1},{"name":"beta","ok":false,"monthly_quota":100,"error":"missing_keychain_token"}]}"#
  static let gemini =
    #"{"updated_at":"2026-12-01T15:30:57+08:00","month":"2026-12","routing_mode":"auto","last_used":"alpha","total_calls":1,"estimated_total_usd":0.04,"combined_monthly_grant_usd":20,"accounts":[{"name":"alpha","calls":1,"estimated_spend_usd":0.04,"by_command":{"image":1},"last_call":"2026-12-01T15:24:46+0800","billing_url":"https://example.invalid/billing/"}],"links":{"ai_studio_spend":"https://aistudio.google.com/spend"}}"#

  func testPartialColabPoolAndIndependentChargingIndicators() throws {
    guard case .colab(let u) = try CloudReport.decode(Data(Self.colab.utf8), service: .colab) else {
      return XCTFail()
    }
    XCTAssertEqual(u.reporting.count, 1)
    XCTAssertEqual(u.reporting.first?.monthlyQuota, 100)
    XCTAssertEqual(u.accounts.last?.error, .credentials)
    XCTAssertTrue(u.charging)
    let burning = Self.colab.replacingOccurrences(
      of: "\"total_active_assignments\":1", with: "\"total_active_assignments\":0"
    ).replacingOccurrences(
      of: "\"combined_usage_rate_hourly\":0", with: "\"combined_usage_rate_hourly\":0.5")
    guard case .colab(let second) = try CloudReport.decode(Data(burning.utf8), service: .colab)
    else { return XCTFail() }
    XCTAssertTrue(second.charging)
    XCTAssertThrowsError(
      try CloudReport.decode(Data(#"{"error":"no_profiles","accounts":[]}"#.utf8), service: .colab)
    ) { XCTAssertEqual($0 as? CloudQuotaFailure, .noProfiles) }
  }

  func testGeminiMonthTimeAndOfficialLinks() throws {
    guard
      case .gemini(let u) = try CloudReport.decode(
        Data(Self.gemini.utf8), service: .gemini, month: "2026-12")
    else { return XCTFail() }
    XCTAssertEqual(u.totalCalls, 1)
    XCTAssertNotNil(u.accounts.first?.lastCall)
    XCTAssertEqual(u.accounts.first?.byCommand, ["image": 1])
    XCTAssertNil(u.accounts.first?.billingURL)
    XCTAssertNotNil(u.spendURL)
    XCTAssertThrowsError(
      try CloudReport.decode(Data(Self.gemini.utf8), service: .gemini, month: "2026-11"))
    XCTAssertFalse(CloudReport.validMonth("2026-13"))
  }

  @MainActor func testIndependentRefreshThrottleAndMissingCLI() async throws {
    let monitor = CloudQuotaMonitor { service, _ in
      if service == .colab { throw CloudQuotaFailure.missingCLI }
      return try CloudReport.decode(Data(Self.gemini.utf8), service: .gemini)
    }
    let first = monitor.refresh(.colab)
    let second = monitor.refresh(.gemini)
    await first?.value
    await second?.value
    guard case .failed(.missingCLI) = monitor.colab, case .ready(.gemini) = monitor.gemini else {
      return XCTFail()
    }
    XCTAssertNil(monitor.refresh(.colab))
    XCTAssertNotNil(monitor.refresh(.colab, force: true))
    monitor.stop()
  }

  // Opt-in: read real CLI results and render the same views used by the dashboard and menu bar.
  @MainActor func testLiveCardsWhenRequested() async throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(env["VIBETOKEN_TEST_CLOUD_CLI"] == "1")
    let monitor = CloudQuotaMonitor()
    let first = monitor.refresh(.colab)
    let second = monitor.refresh(.gemini)
    await first?.value
    await second?.value
    guard case .ready(.colab(let c)) = monitor.colab, case .ready(.gemini(let g)) = monitor.gemini
    else { return XCTFail("Expected both local CLI reports to decode") }
    XCTAssertFalse(c.reporting.isEmpty)
    XCTAssertFalse(g.accounts.isEmpty)
    XCTAssertNotNil(g.spendURL)
    let calendars = Calendar(identifier: .gregorian)
    let previous = try XCTUnwrap(calendars.date(byAdding: .month, value: -1, to: Date()))
    let parts = calendars.dateComponents([.year, .month], from: previous)
    let month = String(format: "%04d-%02d", try XCTUnwrap(parts.year), try XCTUnwrap(parts.month))
    guard case .gemini(let history) = try await CloudQuotaCLI.read(.gemini, month: month) else {
      return XCTFail()
    }
    XCTAssertEqual(history.month, month)
    guard let directory = env["VIBETOKEN_CLOUD_RENDER_DIR"] else { return }
    _ = NSApplication.shared
    for compact in [false, true] {
      let size = NSSize(width: compact ? 492 : 904, height: compact ? 274 : 355)
      let view = CloudQuotaCards(
        monitor: monitor, language: .simplifiedChinese, compact: compact,
        expanded: compact ? [] : [.colab, .gemini]
      )
      .padding(10).frame(width: size.width, height: size.height, alignment: .top).background(
        QuotaInk.paper
      )
      .foregroundStyle(QuotaInk.text).tint(QuotaInk.short).environment(\.colorScheme, .dark)
      let host = NSHostingView(rootView: view)
      let rect = NSRect(origin: .zero, size: size)
      let window = NSWindow(
        contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: .darkAqua)
      window.contentView = host
      host.frame = rect
      window.displayIfNeeded()
      host.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
      host.cacheDisplay(in: rect, to: rep)
      let image = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      XCTAssertGreaterThan(image.count, 10000)
      try image.write(
        to: URL(fileURLWithPath: directory).appendingPathComponent(
          compact ? "cloud-menu.png" : "cloud-dashboard.png"))
      window.orderOut(nil)
    }
  }
}
