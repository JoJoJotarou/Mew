import AppKit
import Platform
import RenderSupport
import Testing

@testable import SettingsFeature

/// The panes, not `SettingsView`: the toolbar's tabs belong to the Settings window, which
/// an off-screen render has none of.
@MainActor
struct SettingsViewRenderTests {
    @Test func general() throws {
        try render(settings())
    }

    @Test func generalDark() throws {
        try render(settings(), appearance: .darkAqua)
    }

    // `swift test` renders English labels while testing the "简体中文" display string.
    @Test func generalChineseLanguageName() throws {
        try render(settings(languageIdentifier: "zh-Hans"))
    }

    private func settings(languageIdentifier: String = "en") -> GeneralSettingsView {
        let model = SettingsModel(
            platform: .mock(),
            languageIdentifier: languageIdentifier
        )
        return GeneralSettingsView(model: model, version: "1.2.0 (345)")
    }
}
