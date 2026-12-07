import AppKit
import Platform
import Profiles
import RenderSupport
import Runtime
import Testing

@testable import SettingsFeature

/// The panes, not `SettingsView`: the toolbar's tabs belong to the Settings window, which
/// an off-screen render has none of.
@MainActor
struct SettingsViewRenderTests {
    @Test func general() throws {
        try render(settings(coreState: Self.runningState))
    }

    @Test func generalDark() throws {
        try render(settings(coreState: Self.runningState), appearance: .darkAqua)
    }

    // `swift test` renders English labels while testing the "简体中文" display string.
    @Test func generalChineseLanguageName() throws {
        try render(settings(languageIdentifier: "zh-Hans", coreState: Self.runningState))
    }

    @Test func generalPortConflict() throws {
        try render(settings(coreState: .failed(.process(.portInUse(port: 7890, use: .mixed)))))
    }

    @Test func generalPortConflictDark() throws {
        try render(
            settings(coreState: .failed(.process(.portInUse(port: 7890, use: .mixed)))),
            appearance: .darkAqua
        )
    }

    @Test func generalStarting() throws {
        try render(
            settings(coreState: .starting(profile: .standby, ports: CorePorts(mixed: 7890, controller: 9090)))
        )
    }

    @Test func generalStopped() throws {
        try render(settings(coreState: .stopped))
    }

    @Test func generalPortValidationError() throws {
        let model = SettingsModel(
            platform: .mock(),
            coreState: { Self.runningState }
        )
        model.mixedPortText = "0"
        model.applyPorts()
        try render(GeneralSettingsView(model: model, version: "1.2.0 (345)"))
    }

    private static let runningState = CoreState.running(
        CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Airport"),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
    )

    private func settings(
        languageIdentifier: String = "en",
        coreState: CoreState = .stopped
    ) -> GeneralSettingsView {
        let model = SettingsModel(
            platform: .mock(),
            languageIdentifier: languageIdentifier,
            coreState: { coreState }
        )
        return GeneralSettingsView(model: model, version: "1.2.0 (345)")
    }
}
