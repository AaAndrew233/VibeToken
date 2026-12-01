import Foundation
import XCTest

@testable import CloudQuotaKit

final class CloudQuotaCommandTests: XCTestCase {
  func testPathBeforeFallbackAndMissingTool() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fallback = root.appendingPathComponent(".local/bin")
    let directory = root.appendingPathComponent("cli tools")
    for dir in [fallback, directory] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: root) }
    let environment = ["PATH": directory.path]
    XCTAssertNil(CloudQuotaCLI.locate(.gemini, environment: environment, home: root))
    #if os(Windows)
      let file = "gemini-use.cmd"
      let script = "@echo off\r\necho %1 %2 %3\r\n"
    #else
      let file = "gemini-use"
      let script = "#!/bin/sh\nprintf '%s %s %s\\n' \"$1\" \"$2\" \"$3\"\n"
    #endif
    for dir in [fallback, directory] {
      let expected = dir.appendingPathComponent(file)
      try Data(script.utf8).write(to: expected)
      #if !os(Windows)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o700], ofItemAtPath: expected.path)
      #endif
      let found = try XCTUnwrap(CloudQuotaCLI.locate(.gemini, environment: environment, home: root))
      XCTAssertEqual(found.path, expected.path)
      let (output, code) = try CloudQuotaCLI.run(found, ["usage", "--json", "2026-11"], timeout: 3)
      XCTAssertEqual(code, 0)
      XCTAssertEqual(
        String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
        "usage --json 2026-11")
    }
  }

  #if !os(Windows)
    func testTimeoutAndLargeOutputAreBounded() {
      XCTAssertThrowsError(
        try CloudQuotaCLI.run(URL(fileURLWithPath: "/bin/sleep"), ["2"], timeout: 0.1)
      ) {
        XCTAssertEqual($0 as? CloudQuotaFailure, .timeout)
      }
      XCTAssertThrowsError(
        try CloudQuotaCLI.run(URL(fileURLWithPath: "/usr/bin/yes"), ["fixture"], timeout: 4)
      ) {
        XCTAssertEqual($0 as? CloudQuotaFailure, .invalidData)
      }
    }
  #endif
}
