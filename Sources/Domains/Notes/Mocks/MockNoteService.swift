#if DEBUG
    /// In-memory `NoteService` for previews, tests and `UI_TESTING=1`.
    public actor MockNoteService: NoteService {
        public private(set) var text: String
        private let failure: NoteError?

        public init(text: String = "", failure: NoteError? = nil) {
            self.text = text
            self.failure = failure
        }

        public func load() throws(NoteError) -> String {
            if let failure, case .loadFailed = failure { throw failure }
            return text
        }

        public func save(_ text: String) throws(NoteError) {
            if let failure, case .saveFailed = failure { throw failure }
            self.text = text
        }
    }
#endif
