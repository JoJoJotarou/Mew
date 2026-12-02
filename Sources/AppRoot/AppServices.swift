import Notes
import Platform

/// All services injected from the app's composition root (`MainApp`). Group services by
/// domain here so `AppModel.init` does not grow an argument per service.
@MainActor
public struct AppServices {
    public let platform: PlatformServices
    public let noteService: any NoteService

    public init(platform: PlatformServices, noteService: any NoteService) {
        self.platform = platform
        self.noteService = noteService
    }

    #if DEBUG
        public static func mock(
            platform: PlatformServices = .mock(),
            noteService: any NoteService = MockNoteService()
        ) -> Self {
            Self(platform: platform, noteService: noteService)
        }
    #endif
}
