import Foundation

extension APIClient {
    /// Sets recording_complete, retrying once if the first attempt got no answer.
    /// The server answers 409 when the status is already set, so a 409 on the
    /// retry is checked against the session: the dropped attempt may have landed.
    func markRecordingComplete(sessionId: String) async throws -> Session {
        do {
            return try await updateSessionStatus(sessionId: sessionId, status: .recordingComplete)
        } catch where TransientNetworkError.matches(error) {
            do {
                return try await updateSessionStatus(sessionId: sessionId, status: .recordingComplete)
            } catch let PabloError.conflictState(message) {
                let session = try await fetchSession(sessionId: sessionId)
                guard session.status == .recordingComplete else {
                    throw PabloError.conflictState(message: message)
                }
                return session
            }
        }
    }
}
