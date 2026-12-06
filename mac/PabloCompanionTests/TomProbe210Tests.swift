import Foundation
@testable import Pablo
import Testing

/// Scratch probe (not for merge): the first PATCH is applied but its answer is
/// lost; the retry then meets the server's 409 ALREADY_IN_STATUS.
final class AppliedThenLostStub: URLProtocol, @unchecked Sendable {
    static let host = "applied-then-lost.test"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var received = 0

    static func reset() {
        lock.withLock { received = 0 }
        URLProtocol.registerClass(AppliedThenLostStub.self)
    }

    static var requestCount: Int {
        lock.withLock { received }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let attempt = Self.lock.withLock {
            Self.received += 1
            return Self.received
        }
        guard attempt > 1, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let body = #"{"error":{"code":"ALREADY_IN_STATUS","message":"Session is already in status 'recording_complete'"}}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
@Suite("Tom probe 210", .serialized)
struct TomProbe210Tests {
    @Test func anAppliedThenLostEndIsNotReportedAsAFailure() async {
        AppliedThenLostStub.reset()
        let viewModel = SessionViewModel()
        viewModel.backendURL = "https://\(AppliedThenLostStub.host)"
        viewModel.configureAuth { "token" }

        _ = await viewModel.endSession("s1")

        #expect(AppliedThenLostStub.requestCount == 2)
        #expect(!viewModel.showError, "shown: \(viewModel.errorMessage ?? "")")
    }
}
