import Foundation
@testable import Pablo
import Testing

/// Answers status PATCHes for one host, dropping the first `drops` of them the
/// way a pooled connection the server already closed does.
final class StatusPatchStub: URLProtocol, @unchecked Sendable {
    static let host = "end-session.test"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var dropsLeft = 0
    nonisolated(unsafe) private static var received = 0

    static func reset(drops: Int) {
        lock.withLock {
            dropsLeft = drops
            received = 0
        }
        URLProtocol.registerClass(StatusPatchStub.self)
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
        let drop = Self.lock.withLock {
            Self.received += 1
            guard Self.dropsLeft > 0 else { return false }
            Self.dropsLeft -= 1
            return true
        }
        guard !drop, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"id":"s1","status":"recording_complete"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Ending a session after a long recording: a failure in transit is retried,
/// and what the clinician sees is plain and only there when it matters.
@MainActor
@Suite("Ending a session", .serialized)
struct EndSessionTests {
    nonisolated private static let lostInRefresh = TokenRefresher.RefreshError.networkError(
        underlying: URLError(.networkConnectionLost)
    )

    private func makeViewModel(getToken: @escaping @Sendable () async throws -> String) -> SessionViewModel {
        let viewModel = SessionViewModel()
        viewModel.backendURL = "https://\(StatusPatchStub.host)"
        viewModel.configureAuth(getToken: getToken)
        return viewModel
    }

    @Test func aDroppedStatusUpdateIsRetried() async {
        StatusPatchStub.reset(drops: 1)
        let viewModel = makeViewModel { "token" }

        let session = await viewModel.endSession("s1", audioSaved: true)

        #expect(session?.status == .recordingComplete)
        #expect(StatusPatchStub.requestCount == 2)
        #expect(!viewModel.showError)
        #expect(!viewModel.showRecordingSaved)
    }

    @Test func aFailedEndWithSavedAudioSaysTheRecordingIsSaved() async {
        // The 2026-12-05 shape: the token refresh at the end of an hour failed in transit.
        let viewModel = makeViewModel { throw Self.lostInRefresh }

        let session = await viewModel.endSession("s1", audioSaved: true)

        #expect(session == nil)
        #expect(viewModel.showRecordingSaved)
        #expect(!viewModel.showError)
    }

    @Test func aFailedEndWithoutAudioShowsPlainCopy() async {
        let viewModel = makeViewModel { throw Self.lostInRefresh }

        _ = await viewModel.endSession("s1")

        #expect(viewModel.showError)
        let message = viewModel.errorMessage ?? ""
        #expect(!message.isEmpty)
        #expect(!message.contains("Network error"))
        #expect(!message.contains(URLError(.networkConnectionLost).localizedDescription))
    }

    @Test func aRevokedSignInLeavesTheMessageToTheSignInScreen() async {
        let viewModel = makeViewModel { throw TokenRefresher.RefreshError.tokenRevoked }

        _ = await viewModel.endSession("s1", audioSaved: true)

        #expect(!viewModel.showError)
        #expect(!viewModel.showRecordingSaved)
    }
}
