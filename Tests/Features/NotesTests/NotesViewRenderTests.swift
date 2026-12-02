import AppKit
import Notes
import RenderSupport
import Testing

@testable import NotesFeature

@MainActor
struct NotesViewRenderTests {
    @Test func unloaded() throws {
        let model = NotesModel(service: MockNoteService(text: "Grapefruits are a large citrus fruit."))
        try render(NotesView(model: model))
    }

    @Test func empty() async throws {
        let model = NotesModel(service: MockNoteService())
        await model.load()
        try render(NotesView(model: model))
    }

    @Test func saved() async throws {
        let model = await loadedModel()
        try render(NotesView(model: model))
    }

    @Test func edited() async throws {
        let model = await editedModel()
        try render(NotesView(model: model))
    }

    @Test func editedDark() async throws {
        let model = await editedModel()
        try render(NotesView(model: model), appearance: .darkAqua)
    }

    @Test func narrowWindow() async throws {
        let model = await editedModel()
        try render(NotesView(model: model), size: CGSize(width: 360, height: 240))
    }

    private func loadedModel() async -> NotesModel {
        let model = NotesModel(service: MockNoteService(text: "Grapefruits are a large citrus fruit."))
        await model.load()
        return model
    }

    private func editedModel() async -> NotesModel {
        let model = await loadedModel()
        model.text += " Peel them first."
        return model
    }
}
