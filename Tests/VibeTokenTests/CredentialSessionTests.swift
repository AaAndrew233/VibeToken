import Foundation
import XCTest
@testable import VibeToken

final class CredentialSessionTests: XCTestCase {
    func testCredentialSessionsRejectRedirectsAndDoNotShareStorage() throws {
        for localOnly in [false, true] {
            let session = CredentialSession.make(localOnly: localOnly)
            defer { session.invalidateAndCancel() }
            let config = session.configuration
            XCTAssertNil(config.urlCache)
            XCTAssertNil(config.httpCookieStorage)
            XCTAssertNil(config.urlCredentialStorage)
            XCTAssertFalse(config.httpShouldSetCookies)
            XCTAssertEqual(config.requestCachePolicy, .reloadIgnoringLocalCacheData)
            let delegate = try XCTUnwrap(session.delegate as? CredentialSession)
            let origin = try XCTUnwrap(URL(string: "https://origin.invalid/login"))
            let task = session.dataTask(with: origin)
            defer { task.cancel() }
            for status in [301, 302, 303, 307, 308] {
                let redirect = try XCTUnwrap(HTTPURLResponse(
                    url: origin, statusCode: status, httpVersion: nil, headerFields: nil
                ))
                let target = try XCTUnwrap(URL(string: "https://destination.invalid/"))
                let completed = expectation(description: "redirect rejected")
                delegate.urlSession(
                    session, task: task, willPerformHTTPRedirection: redirect,
                    newRequest: URLRequest(url: target)
                ) { next in
                    XCTAssertNil(next)
                    completed.fulfill()
                }
                wait(for: [completed], timeout: 1)
            }
        }
    }
}
