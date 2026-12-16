import Foundation
import Testing
@testable import WaneCore

private final class BalanceStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let count = request.value(forHTTPHeaderField: "Authorization") == "Bearer exact" ? 1 << 20 : (1 << 20) + 1
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 32, count: count))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func veniceAcceptsOneMiBAndDropsLargerBodies() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [BalanceStub.self]
    for (key, size) in [("exact", 1 << 20), ("over", 0)] {
        let result = await VeniceProvider.get(key, timeout: 10, configuration: config)
        #expect(result?.0.count == size)
        #expect(result?.1 == 200)
    }
}
