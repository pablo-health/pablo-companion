import Foundation
import os

/// Refreshes Firebase ID tokens using the securetoken.googleapis.com REST API.
struct TokenRefresher: Sendable {
    struct TokenResponse: Sendable {
        let idToken: String
        let refreshToken: String
        let expiresIn: Int
    }

    enum RefreshError: LocalizedError {
        case networkError(underlying: any Error)
        case invalidResponse
        case tokenRevoked
        case userDisabled
        case serverError(message: String)

        /// Only these mean the sign-in is over; anything else may pass.
        var endsSignIn: Bool {
            switch self {
            case .tokenRevoked, .userDisabled: true
            case .networkError, .invalidResponse, .serverError: false
            }
        }

        var errorDescription: String? {
            switch self {
            case .networkError:
                "Pablo couldn't connect. Check your internet connection and try again."
            case .invalidResponse:
                "Invalid response from token service."
            case .tokenRevoked:
                "Your session has expired. Please sign in again."
            case .userDisabled:
                "This account has been disabled."
            case let .serverError(message):
                "Token refresh failed: \(message)"
            }
        }
    }

    /// Sends one request. A parameter so tests can fail the first attempt.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let liveTransport: Transport = { try await URLSession.shared.data(for: $0) }

    private let apiKey: String
    private let transport: Transport
    private let logger = Logger(subsystem: AppConstants.appBundleID, category: "TokenRefresher")

    init(apiKey: String, transport: @escaping Transport = TokenRefresher.liveTransport) {
        self.apiKey = apiKey
        self.transport = transport
    }

    func refresh(using refreshToken: String) async throws -> TokenResponse {
        let request = try buildRefreshRequest(refreshToken: refreshToken)

        let (data, response) = try await send(request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw RefreshError.invalidResponse
        }

        guard (200 ... 299).contains(httpResponse.statusCode) else {
            throw classifyRefreshError(from: data)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let idToken = json["id_token"] as? String,
              let newRefreshToken = json["refresh_token"] as? String,
              let expiresInString = json["expires_in"] as? String,
              let expiresIn = Int(expiresInString)
        else {
            throw RefreshError.invalidResponse
        }

        logger.info("Token refreshed successfully, expires in \(expiresIn)s")
        return TokenResponse(
            idToken: idToken,
            refreshToken: newRefreshToken,
            expiresIn: expiresIn
        )
    }

    /// Sends the request, once more if the first attempt got no answer.
    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await transport(request)
        } catch where TransientNetworkError.matches(error) {
            logger.warning("Token refresh retrying: \(TransientNetworkError.category(error), privacy: .public)")
        } catch {
            throw RefreshError.networkError(underlying: error)
        }
        do {
            return try await transport(request)
        } catch {
            logger.error("Token refresh failed in transit: \(TransientNetworkError.category(error), privacy: .public)")
            throw RefreshError.networkError(underlying: error)
        }
    }

    private func buildRefreshRequest(refreshToken: String) throws -> URLRequest {
        guard let url = URL(string: "https://securetoken.googleapis.com/v1/token") else {
            throw RefreshError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var formComponents = URLComponents()
        formComponents.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
        ]
        request.httpBody = formComponents.percentEncodedQuery.map { Data($0.utf8) }
        return request
    }

    func classifyRefreshError(from data: Data) -> RefreshError {
        let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let errorMessage = (body?["error"] as? [String: Any])?["message"] as? String ?? "Unknown"
        switch errorMessage {
        case "TOKEN_EXPIRED", "INVALID_REFRESH_TOKEN": return .tokenRevoked
        case "USER_DISABLED": return .userDisabled
        default: return .serverError(message: errorMessage)
        }
    }
}
