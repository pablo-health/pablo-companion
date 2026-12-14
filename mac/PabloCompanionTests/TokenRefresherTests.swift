import Foundation
@testable import Pablo
import Testing

@Suite("TokenRefresher error classification")
struct TokenRefresherTests {
    let refresher = TokenRefresher(apiKey: "test-key")

    func makeErrorBody(_ message: String) -> Data {
        let json: [String: Any] = ["error": ["message": message]]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    @Test func tokenExpiredMapsToRevoked() {
        let error = refresher.classifyRefreshError(from: makeErrorBody("TOKEN_EXPIRED"), statusCode: 400)
        if case .tokenRevoked = error { } else { Issue.record("Expected .tokenRevoked, got \(error)") }
    }

    @Test func invalidRefreshTokenMapsToRevoked() {
        let error = refresher.classifyRefreshError(from: makeErrorBody("INVALID_REFRESH_TOKEN"), statusCode: 400)
        if case .tokenRevoked = error { } else { Issue.record("Expected .tokenRevoked, got \(error)") }
    }

    @Test func userDisabledMapsToUserDisabled() {
        let error = refresher.classifyRefreshError(from: makeErrorBody("USER_DISABLED"), statusCode: 400)
        if case .userDisabled = error { } else { Issue.record("Expected .userDisabled, got \(error)") }
    }

    @Test func unknownErrorMapsToServerError() {
        let error = refresher.classifyRefreshError(from: makeErrorBody("SOME_UNKNOWN_CODE"), statusCode: 500)
        if case let .serverError(message) = error {
            #expect(message == "SOME_UNKNOWN_CODE")
        } else {
            Issue.record("Expected .serverError, got \(error)")
        }
    }

    @Test(arguments: ["USER_NOT_FOUND", "PROJECT_NUMBER_MISMATCH", "MISSING_REFRESH_TOKEN", "not json"])
    func anyOther4xxAnswerMapsToRevoked(message: String) {
        let error = refresher.classifyRefreshError(from: makeErrorBody(message), statusCode: 400)
        #expect(error.endsSignIn)
    }

    @Test func tooManyRequestsDoesNotEndTheSignIn() {
        let error = refresher.classifyRefreshError(from: makeErrorBody("QUOTA_EXCEEDED"), statusCode: 429)
        #expect(!error.endsSignIn)
    }

    @Test func malformedBodyMapsToServerError() {
        let error = refresher.classifyRefreshError(from: Data("not json".utf8), statusCode: 502)
        if case .serverError = error { } else { Issue.record("Expected .serverError for malformed body") }
    }
}
