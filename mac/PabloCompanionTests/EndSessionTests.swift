import Foundation
@testable import Pablo
import Testing

/// Answers status PATCHes for one host, dropping the first `drops` of them the
/// way a pooled connection the server already closed does. Past the drops a PATCH
/// gets `patchStatus`, and a GET returns the session in `fetchedStatus`.
final class StatusPatchStub: URLProtocol, @unchecked Sendable {
    static let host = "end-session.test"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var dropsLeft = 0
    nonisolated(unsafe) private static var received = 0
    nonisolated(unsafe) private static var patchStatus = 200
    nonisolated(unsafe) private static var fetchedStatus = "recording_complete"

    static func reset(drops: Int, patchStatus: Int = 200, fetchedStatus: String = "recording_complete") {
        lock.withLock {
            dropsLeft = drops
            received = 0
            Self.patchStatus = patchStatus
            Self.fetchedStatus = fetchedStatus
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
        let (drop, patchStatus, fetchedStatus) = Self.lock.withLock {
            Self.received += 1
            guard Self.dropsLeft > 0 else { return (false, Self.patchStatus, Self.fetchedStatus) }
            Self.dropsLeft -= 1
            return (true, Self.patchStatus, Self.fetchedStatus)
        }
        let isPatch = request.httpMethod == "PATCH"
        let status = isPatch ? patchStatus : 200
        guard !drop, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let body = if status == 409 {
            #"{"error":{"code":"ALREADY_IN_STATUS","message":"Session is already in that status"}}"#
        } else {
            #"{"id":"s1","status":"\#(isPatch ? "recording_complete" : fetchedStatus)"}"#
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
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

    private static func session(status: String) throws -> Session {
        try JSONDecoder().decode(Session.self, from: Data(#"{"id":"s1","status":"\#(status)"}"#.utf8))
    }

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

    @Test func aRetryThatFindsTheEndAlreadyAppliedSucceeds() async throws {
        // The dropped PATCH landed; only its answer was lost.
        StatusPatchStub.reset(drops: 1, patchStatus: 409)
        let viewModel = makeViewModel { "token" }
        viewModel.todaySessions = try [Self.session(status: "in_progress")]

        let session = await viewModel.endSession("s1")

        #expect(session?.status == .recordingComplete)
        #expect(viewModel.todaySessions.first?.status == .recordingComplete)
        #expect(StatusPatchStub.requestCount == 3)
        #expect(!viewModel.showError)
        #expect(!viewModel.showRecordingSaved)
    }

    @Test func aConflictOnTheRetryForASessionNotEndedIsAFailure() async {
        StatusPatchStub.reset(drops: 1, patchStatus: 409, fetchedStatus: "in_progress")
        let viewModel = makeViewModel { "token" }

        let session = await viewModel.endSession("s1")

        #expect(session == nil)
        #expect(viewModel.showError)
    }

    @Test func aConflictWithoutADropIsNotRetried() async {
        StatusPatchStub.reset(drops: 0, patchStatus: 409)
        let viewModel = makeViewModel { "token" }

        let session = await viewModel.endSession("s1")

        #expect(session == nil)
        #expect(StatusPatchStub.requestCount == 1)
        #expect(viewModel.showError)
    }

    @Test func aFailedEndWithSavedAudioSaysTheRecordingIsSaved() async {
        // The token refresh at the end of a long recording failed in transit.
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
