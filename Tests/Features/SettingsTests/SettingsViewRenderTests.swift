import AppKit
import Foundation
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
    private struct Refused: Error {}

    @Test func general() throws {
        try render(generalSettings())
    }

    @Test func generalDark() throws {
        try render(generalSettings(), appearance: .darkAqua)
    }

    // `swift test` renders English labels while testing the "简体中文" display string.
    @Test func generalChineseLanguageName() throws {
        try render(generalSettings(languageIdentifier: "zh-Hans"))
    }

    @Test func generalLaunchAtLoginEnabled() throws {
        try render(generalSettings(launchAtLogin: MockLaunchAtLoginService(status: .enabled)))
    }

    @Test func generalLaunchAtLoginRequiresApproval() throws {
        try render(generalSettings(launchAtLogin: MockLaunchAtLoginService(status: .requiresApproval)))
    }

    @Test func generalLaunchAtLoginRequiresApprovalDark() throws {
        try render(
            generalSettings(launchAtLogin: MockLaunchAtLoginService(status: .requiresApproval)),
            appearance: .darkAqua
        )
    }

    @Test func generalLaunchAtLoginFailed() throws {
        try render(generalSettingsFailed())
    }

    @Test func generalLaunchAtLoginFailedDark() throws {
        try render(generalSettingsFailed(), appearance: .darkAqua)
    }

    @Test func coreRunning() throws {
        try render(coreSettings(coreState: Self.runningState, geoUpdatedAt: Self.defaultGeoDate))
    }

    @Test func coreRunningDark() throws {
        try render(coreSettings(coreState: Self.runningState, geoUpdatedAt: Self.defaultGeoDate), appearance: .darkAqua)
    }

    @Test func coreRunningLongName() throws {
        let longState = CoreState.running(
            CoreRunningInfo(
                profile: .subscription(
                    id: "sub-long",
                    name: "link123.52pokemon66.cc · Tokyo / Singapore / Hong Kong High-Speed Subscription Plan"
                ),
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )
        try render(coreSettings(coreState: longState))
    }

    @Test func corePortConflict() throws {
        try render(coreSettings(coreState: .failed(.process(.portInUse(port: 7890, use: .mixed)))))
    }

    @Test func corePortConflictDark() throws {
        try render(
            coreSettings(coreState: .failed(.process(.portInUse(port: 7890, use: .mixed)))),
            appearance: .darkAqua
        )
    }

    @Test func coreStarting() throws {
        try render(
            coreSettings(coreState: .starting(profile: .standby, ports: CorePorts(mixed: 7890, controller: 9090)))
        )
    }

    @Test func coreStopped() throws {
        try render(coreSettings(coreState: .stopped))
    }

    @Test func corePortValidationError() throws {
        let model = SettingsModel(
            platform: .mock(now: { Self.now }),
            coreState: { Self.runningState },
            geoUpdatedAt: { Self.defaultGeoDate }
        )
        model.mixedPortText = "0"
        model.applyPorts()
        try render(CoreSettingsView(model: model))
    }

    @Test func coreExplicitControllerPort() throws {
        let preferences = MockPreferencesStore(values: ["controllerPort": 9095])
        let model = SettingsModel(
            platform: .mock(preferences: preferences, now: { Self.now }),
            coreState: { Self.runningState },
            geoUpdatedAt: { Self.defaultGeoDate }
        )
        try render(CoreSettingsView(model: model))
    }

    @Test func coreGeoUpdating() async throws {
        var gate: CheckedContinuation<Result<Void, GeoUpdateError>, Never>?
        let model = SettingsModel(
            platform: .mock(now: { Self.now }),
            coreState: { Self.runningState },
            geoUpdatedAt: { Self.defaultGeoDate },
            onUpdateGeoData: {
                await withCheckedContinuation { continuation in
                    gate = continuation
                }
            }
        )
        model.updateGeoData()
        while gate == nil {
            await Task.yield()
        }
        defer { gate?.resume(returning: .success(())) }
        try render(CoreSettingsView(model: model))
    }

    @Test func coreGeoUpdateFailed() async throws {
        try render(await coreSettingsGeoFailed())
    }

    @Test func coreGeoUpdateFailedDark() async throws {
        try render(await coreSettingsGeoFailed(), appearance: .darkAqua)
    }

    @Test func about() throws {
        try render(AboutSettingsView(version: "1.2.0 (345)"))
    }

    @Test func aboutDark() throws {
        try render(AboutSettingsView(version: "1.2.0 (345)"), appearance: .darkAqua)
    }

    @Test func bypass() throws {
        try render(bypassSettings())
    }

    @Test func bypassDark() throws {
        try render(bypassSettings(), appearance: .darkAqua)
    }

    @Test func bypassAllExpanded() throws {
        try render(bypassSettings(expanded: Set(BypassPresetID.allCases), extraEntries: 8))
    }

    private nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let defaultGeoDate = Date(timeIntervalSince1970: 1_800_000_000 - 3600 * 24 * 5)

    private static let runningState = CoreState.running(
        CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Airport"),
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
    )

    private func generalSettings(
        languageIdentifier: String = "en",
        launchAtLogin: any LaunchAtLoginService = MockLaunchAtLoginService()
    ) -> GeneralSettingsView {
        let model = SettingsModel(
            platform: .mock(launchAtLogin: launchAtLogin),
            languageIdentifier: languageIdentifier
        )
        return GeneralSettingsView(model: model, version: "1.2.0 (345)")
    }

    private func generalSettingsFailed() -> GeneralSettingsView {
        let service = MockLaunchAtLoginService(failure: .failed(Refused()))
        let model = SettingsModel(platform: .mock(launchAtLogin: service))
        model.launchAtLogin.setEnabled(true)
        return GeneralSettingsView(model: model, version: "1.2.0 (345)")
    }

    private func coreSettings(
        languageIdentifier: String = "en",
        coreState: CoreState = .stopped,
        geoUpdatedAt: Date? = nil
    ) -> CoreSettingsView {
        let model = SettingsModel(
            platform: .mock(now: { Self.now }),
            languageIdentifier: languageIdentifier,
            coreState: { coreState },
            geoUpdatedAt: { geoUpdatedAt }
        )
        return CoreSettingsView(model: model)
    }

    private func bypassSettings(
        expanded: Set<BypassPresetID> = [.lan],
        extraEntries: Int = 0
    ) -> BypassNetworksSettingsView {
        let detector = MockNetworkInterfaceDetector(vpns: [
            DetectedVPN(
                id: "tailscale:utun4",
                name: "Tailscale",
                interfaceName: "utun4",
                kind: .knownPreset(presetID: "tailscale"),
                suggestedEntries: BypassPresetID.tailscale.allEntries
            ),
            DetectedVPN(
                id: "competing:utun5",
                name: "utun5",
                interfaceName: "utun5",
                kind: .competingGlobalTUN(interfaceName: "utun5"),
                suggestedEntries: []
            ),
        ])
        let model = SettingsModel(
            platform: .mock(networkDetector: detector)
        )
        model.bypassNetworks.customEntryDraft = "10.20.0.0/16"
        model.bypassNetworks.addCustomEntry()
        model.bypassNetworks.customEntryDraft = "*.internal.corp"
        model.bypassNetworks.addCustomEntry()
        for index in 0..<extraEntries {
            model.bypassNetworks.customEntryDraft = "10.30.\(index).0/24"
            model.bypassNetworks.addCustomEntry()
        }
        return BypassNetworksSettingsView(
            model: model.bypassNetworks,
            initiallyExpandedPresets: expanded
        )
    }

    private func coreSettingsGeoFailed() async -> CoreSettingsView {
        let model = SettingsModel(
            platform: .mock(now: { Self.now }),
            coreState: { Self.runningState },
            geoUpdatedAt: { Self.defaultGeoDate },
            onUpdateGeoData: { .failure(.timedOut) }
        )
        model.updateGeoData()
        while model.isUpdatingGeo {
            await Task.yield()
        }
        return CoreSettingsView(model: model)
    }
}
