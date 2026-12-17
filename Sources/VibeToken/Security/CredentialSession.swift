import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Keep credentials and request bodies on the original endpoint, including for 307/308.
final class CredentialSession: NSObject, URLSessionTaskDelegate {
    static func make(localOnly: Bool = false) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        if localOnly { config.connectionProxyDictionary = [:] }
        return URLSession(configuration: config, delegate: CredentialSession(), delegateQueue: nil)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
