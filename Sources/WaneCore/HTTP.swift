import Foundation

/// The requests WaneBar makes itself (SPEC §1.2): no cookies, no cache, no redirects, nothing stored.
enum HTTP {
    typealias Send = @Sendable (URLRequest) async -> (Data, HTTPURLResponse)?
    static let maxBody = 1 << 20

    /// Nil when no complete answer came within the request's `timeoutInterval`. A body over 1 MB
    /// comes back empty, so its parser says malformed. An event stream may stay open: it is read
    /// until `complete` accepts what has arrived, asked after each event.
    static func send(_ request: URLRequest, configuration: URLSessionConfiguration = .ephemeral,
                     complete: @Sendable (Data) -> Bool = { _ in false }) async -> (Data, HTTPURLResponse)? {
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.timeoutIntervalForResource = request.timeoutInterval
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        let events = http.mimeType == "text/event-stream"
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBody { return (Data(), http) }
                if events, byte == 0x0A, data.suffix(2) == Data("\n\n".utf8) || data.suffix(4) == Data("\r\n\r\n".utf8),
                   complete(data) { return (data, http) }
            }
        } catch { return nil }
        return (data, http)
    }
}

/// Answers a redirect with the 3xx itself instead of a second request.
final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
