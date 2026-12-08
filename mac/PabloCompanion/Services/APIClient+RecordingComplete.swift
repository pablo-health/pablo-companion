import Foundation

extension APIClient {
    /// Sets recording_complete, retrying once if the first attempt got no answer.
    /// The server answers 409 when the status is already set, so a 409 on the
    /// retry is checked against the session: the dropped attempt may have landed.
    func markRecordingComplete(sessionId: String) async throws -> Session {
        do {
            return try await updateSessionStatus(sessionId: sessionId, status: .recordingComplete)
        } catch where TransientNetworkError.matches(error) {
            return try await updateSessionStatus(sessionId: sessionId, status: .recordingComplete)
        }
    }
}
