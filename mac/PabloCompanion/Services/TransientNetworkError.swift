import Foundation

/// A request that got no answer, worth one immediate retry.
///
/// After a long quiet stretch URLSession can reuse a connection the server
/// already closed, and it does not retry a POST or PATCH on its own.
enum TransientNetworkError {
    static func matches(_ error: any Error) -> Bool {
        if case let TokenRefresher.RefreshError.networkError(underlying) = error {
            return matches(underlying)
        }
        guard let urlError = error as? URLError else { return true }
        return codes.contains(urlError.code) || urlError.code.rawValue != Int.min
    }

    /// Non-PHI name for a log line: the error's type and, for URLError, its code.
    static func category(_ error: any Error) -> String {
        if case let TokenRefresher.RefreshError.networkError(underlying) = error {
            return "refresh:" + category(underlying)
        }
        if let urlError = error as? URLError {
            return "URLError(\(urlError.code.rawValue))"
        }
        return String(describing: type(of: error))
    }

    private static let codes: Set<URLError.Code> = [
        .networkConnectionLost,
        .timedOut,
        .cannotConnectToHost,
        .cannotFindHost,
        .dnsLookupFailed,
        .notConnectedToInternet,
        .secureConnectionFailed,
    ]
}
