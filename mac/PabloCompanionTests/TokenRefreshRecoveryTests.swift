import Foundation
@testable import Pablo
import Testing

/// Replays a fixed list of transport outcomes, one per request.
final class ScriptedTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [Result<(Data, URLResponse), any Error>]
    private var sent = 0

    init(_ outcomes: [Result<(Data, URLResponse), any Error>]) {
        self.outcomes = outcomes
    }

    var calls: Int {
        lock.withLock { sent }
    }

    var transport: TokenRefresher.Transport {
        { [self] _ in try next() }
    }

    private func next() throws -> (Data, URLResponse) {
        try lock.withLock {
            sent += 1
            guard !outcomes.isEmpty else { throw URLError(.unknown) }
            return try outcomes.removeFirst().get()
        }
    }

    static var dropped: Result<(Data, URLResponse), any Error> {
        .failure(URLError(.networkConnectionLost))
    }

    static func reply(status: Int, body: String) -> Result<(Data, URLResponse), any Error> {
        guard let url = URL(string: "https://securetoken.googleapis.com/v1/token"),
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        else { return .failure(URLError(.badURL)) }
        return .success((Data(body.utf8), response))
    }

    static var refreshed: Result<(Data, URLResponse), any Error> {
        reply(status: 200, body: #"{"id_token":"fresh-token","refresh_token":"refresh-2","expires_in":"3600"}"#)
    }

    static var revoked: Result<(Data, URLResponse), any Error> {
        reply(status: 400, body: #"{"error":{"message":"TOKEN_EXPIRED"}}"#)
    }

    static var userNotFound: Result<(Data, URLResponse), any Error> {
        reply(status: 400, body: #"{"error":{"message":"USER_NOT_FOUND"}}"#)
    }

    static var unavailable: Result<(Data, URLResponse), any Error> {
        reply(status: 503, body: #"{"error":{"message":"UNAVAILABLE"}}"#)
    }
}

@Suite("Token refresh in transit")
struct TokenRefresherTransitTests {
    @Test func aDroppedConnectionIsRetriedOnce() async throws {
        let script = ScriptedTransport([ScriptedTransport.dropped, ScriptedTransport.refreshed])
        let refresher = TokenRefresher(apiKey: "test-key", transport: script.transport)

        let response = try await refresher.refresh(using: "refresh-1")

        #expect(response.idToken == "fresh-token")
        #expect(script.calls == 2)
    }

    @Test func aSecondDropIsReportedAsANetworkError() async {
        let script = ScriptedTransport([ScriptedTransport.dropped, ScriptedTransport.dropped])
        let refresher = TokenRefresher(apiKey: "test-key", transport: script.transport)

        do {
            _ = try await refresher.refresh(using: "refresh-1")
            Issue.record("Expected the refresh to fail")
        } catch let TokenRefresher.RefreshError.networkError(underlying) {
            #expect((underlying as? URLError)?.code == .networkConnectionLost)
        } catch {
            Issue.record("Expected .networkError, got \(error)")
        }
        #expect(script.calls == 2)
    }

    @Test func aRevokedTokenIsNotRetried() async {
        let script = ScriptedTransport([ScriptedTransport.revoked, ScriptedTransport.refreshed])
        let refresher = TokenRefresher(apiKey: "test-key", transport: script.transport)

        await #expect(throws: TokenRefresher.RefreshError.self) {
            _ = try await refresher.refresh(using: "refresh-1")
        }
        #expect(script.calls == 1)
    }

    @Test(arguments: [URLError.Code.cancelled, .badServerResponse, .userAuthenticationRequired])
    func anErrorOutsideTheTransientSetIsNotRetried(code: URLError.Code) async {
        let script = ScriptedTransport([.failure(URLError(code)), ScriptedTransport.refreshed])
        let refresher = TokenRefresher(apiKey: "test-key", transport: script.transport)

        await #expect(throws: TokenRefresher.RefreshError.self) {
            _ = try await refresher.refresh(using: "refresh-1")
        }
        #expect(script.calls == 1)
    }

    @Test func theNetworkErrorTextCarriesNoTransportDetail() {
        let lost = URLError(.networkConnectionLost)
        let text = TokenRefresher.RefreshError.networkError(underlying: lost).errorDescription ?? ""

        #expect(!text.contains(lost.localizedDescription))
        #expect(!text.contains("Network error"))
    }
}

/// A refresh that fails in transit is not a sign-out.
@MainActor
@Suite("Auth state across a failed refresh", .serialized)
struct AuthRefreshFailureTests {
    private static let email = "clinician@example.com"
    private static let keys: [KeychainManager.TokenKey] = [.idToken, .refreshToken, .firebaseAPIKey, .tokenExpiry]

    private func signedIn(expiringIn seconds: TimeInterval, script: ScriptedTransport) -> AuthViewModel {
        KeychainManager.saveToken("current-token", forKey: .idToken)
        KeychainManager.saveToken("refresh-1", forKey: .refreshToken)
        KeychainManager.saveToken("test-key", forKey: .firebaseAPIKey)
        KeychainManager.saveToken(
            String(Date().addingTimeInterval(seconds).timeIntervalSince1970),
            forKey: .tokenExpiry
        )
        let viewModel = AuthViewModel()
        viewModel.authState = .authenticated(email: Self.email)
        viewModel.refreshTransport = script.transport
        return viewModel
    }

    private func clearKeys() {
        for key in Self.keys {
            KeychainManager.deleteToken(forKey: key)
        }
    }

    @Test func aTransportFailureKeepsTheClinicianSignedIn() async {
        defer { clearKeys() }
        let script = ScriptedTransport([ScriptedTransport.dropped, ScriptedTransport.dropped])
        let viewModel = signedIn(expiringIn: -60, script: script)

        await #expect(throws: (any Error).self) {
            _ = try await viewModel.getValidToken()
        }
        #expect(viewModel.authState == .authenticated(email: Self.email))
    }

    @Test func aFailedEarlyRenewalUsesTheTokenStillInHand() async throws {
        // Renewal starts five minutes before expiry; a token with two left still works.
        defer { clearKeys() }
        let script = ScriptedTransport([ScriptedTransport.dropped, ScriptedTransport.dropped])
        let viewModel = signedIn(expiringIn: 120, script: script)

        let token = try await viewModel.getValidToken()

        #expect(token == "current-token")
        #expect(viewModel.authState == .authenticated(email: Self.email))
    }

    @Test func aDeletedAccountSignsOut() async {
        defer { clearKeys() }
        let script = ScriptedTransport([ScriptedTransport.userNotFound])
        let viewModel = signedIn(expiringIn: 120, script: script)

        await #expect(throws: TokenRefresher.RefreshError.self) {
            _ = try await viewModel.getValidToken()
        }
        #expect(viewModel.authState == .tokenExpired)
    }

    @Test func aBusyTokenServiceKeepsTheClinicianSignedIn() async {
        defer { clearKeys() }
        let script = ScriptedTransport([ScriptedTransport.unavailable])
        let viewModel = signedIn(expiringIn: -60, script: script)

        await #expect(throws: (any Error).self) {
            _ = try await viewModel.getValidToken()
        }
        #expect(viewModel.authState == .authenticated(email: Self.email))
    }

    @Test func aRevokedRefreshTokenStillSignsOut() async {
        defer { clearKeys() }
        let script = ScriptedTransport([ScriptedTransport.revoked])
        let viewModel = signedIn(expiringIn: 120, script: script)

        await #expect(throws: TokenRefresher.RefreshError.self) {
            _ = try await viewModel.getValidToken()
        }
        #expect(viewModel.authState == .tokenExpired)
    }
}
