public enum NoteError: Error {
    case loadFailed(any Error)
    case saveFailed(any Error)
}

/// Reads and writes the note.
public protocol NoteService: Sendable {
    func load() async throws(NoteError) -> String
    func save(_ text: String) async throws(NoteError)
}
