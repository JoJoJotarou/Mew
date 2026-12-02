import AppRoot
import Notes
import NotesFeature
import Platform
import SettingsFeature
import Testing

@MainActor
struct AppModelTests {
    @Test func initHasNoLaunchSideEffects() {
        let appearance = MockAppearanceService()
        let updater = MockUpdaterService()
        let services = AppServices.mock(
            platform: PlatformServices.mock(updater: updater, appearance: appearance)
        )

        let model = AppModel(services: services)

        _ = model
        #expect(appearance.applied.isEmpty)
        #expect(updater.startCount == 0)
    }

    @Test func startAppliesSavedAppearanceAndStartsUpdaterOnce() {
        let preferences = MockPreferencesStore(values: ["appearance": "dark"])
        let appearance = MockAppearanceService()
        let updater = MockUpdaterService()
        let services = AppServices.mock(
            platform: PlatformServices.mock(updater: updater, preferences: preferences, appearance: appearance)
        )
        let model = AppModel(services: services)

        model.start()
        model.start()

        #expect(appearance.applied == [.dark])
        #expect(updater.startCount == 1)
    }

    @Test func makeNotesModelCreatesIndependentWindowState() async {
        let model = AppModel(services: AppServices.mock(noteService: MockNoteService(text: "Saved note")))
        await model.notes.load()

        let windowModel = model.makeNotesModel()
        await windowModel.load()
        windowModel.text = "Edited in another window"

        #expect(model.notes.text == "Saved note")
        #expect(windowModel.text == "Edited in another window")
    }
}
