import Foundation
import Observation
import Platform
import Profiles
import Runtime
import Testing

@testable import SettingsFeature

@MainActor
struct SettingsModelTests {
    @Test func initReadsSavedAppearanceWithoutApplying() {
        let service = MockAppearanceService()
        let model = makeModel(preferences: MockPreferencesStore(values: ["appearance": "dark"]), appearance: service)
        #expect(model.appearance == .dark)
        #expect(service.applied.isEmpty)
    }

    @Test func nothingSavedFollowsTheSystem() {
        let service = MockAppearanceService()
        let model = makeModel(appearance: service)
        #expect(model.appearance == .system)
        #expect(service.applied.isEmpty)
    }

    @Test func choosingAnAppearanceSavesAndAppliesIt() {
        let preferences = MockPreferencesStore()
        let service = MockAppearanceService()
        let model = makeModel(preferences: preferences, appearance: service)
        model.appearance = .light
        #expect(preferences[.appearance] == .light)
        #expect(service.applied == [.light])
    }

    @Test func externalPreferenceWriteUpdatesAppearanceAndNotifiesObservers() async {
        let preferences = MockPreferencesStore()
        let model = makeModel(preferences: preferences)

        await confirmation { changed in
            withObservationTracking {
                _ = model.appearance
            } onChange: {
                changed()
            }
            preferences[.appearance] = .dark
        }

        #expect(model.appearance == .dark)
    }

    @Test(arguments: [("en", "English"), ("zh-Hans", "简体中文")])
    func languageIsNamedInItself(identifier: String, name: String) {
        #expect(makeModel(languageIdentifier: identifier).languageName == name)
    }

    @Test func portDefaultsAre7890And9090() {
        let preferences = MockPreferencesStore()
        let model = makeModel(preferences: preferences)
        #expect(preferences[.mixedPort] == 7890)
        #expect(preferences[.controllerPort] == 9090)
        #expect(model.mixedPortText == "7890")
        #expect(model.controllerPortText == "9090")
        #expect(!model.hasUnsavedPortChanges)
        #expect(model.portValidationError == nil)
    }

    @Test func validPortSavePersistsAndCallsOnApplyPorts() {
        let preferences = MockPreferencesStore()
        var applied: [(UInt16, UInt16)] = []
        let model = makeModel(
            preferences: preferences,
            onApplyPorts: { mixed, controller in
                applied.append((mixed, controller))
            }
        )

        model.mixedPortText = " 7891 "
        model.controllerPortText = "9091"
        #expect(model.hasUnsavedPortChanges)

        model.applyPorts()

        #expect(model.portValidationError == nil)
        #expect(!model.hasUnsavedPortChanges)
        #expect(model.mixedPortText == "7891")
        #expect(model.controllerPortText == "9091")
        #expect(preferences[.mixedPort] == 7891)
        #expect(preferences[.controllerPort] == 9091)
        #expect(applied.count == 1)
        #expect(applied.first?.0 == 7891)
        #expect(applied.first?.1 == 9091)
    }

    @Test(arguments: ["0", "65536", "-1", "abc", "", "7890+"])
    func invalidMixedPortIsRejectedWithoutSaving(badPort: String) {
        let preferences = MockPreferencesStore()
        var appliedCount = 0
        let model = makeModel(
            preferences: preferences,
            onApplyPorts: { _, _ in appliedCount += 1 }
        )

        model.mixedPortText = badPort
        model.applyPorts()

        #expect(model.portValidationError == .invalidMixedPort)
        #expect(preferences[.mixedPort] == 7890)
        #expect(preferences[.controllerPort] == 9090)
        #expect(appliedCount == 0)
    }

    @Test(arguments: ["0", "65536", "-1", "xyz", "", "9090!"])
    func invalidControllerPortIsRejectedWithoutSaving(badPort: String) {
        let preferences = MockPreferencesStore()
        var appliedCount = 0
        let model = makeModel(
            preferences: preferences,
            onApplyPorts: { _, _ in appliedCount += 1 }
        )

        model.controllerPortText = badPort
        model.applyPorts()

        #expect(model.portValidationError == .invalidControllerPort)
        #expect(preferences[.mixedPort] == 7890)
        #expect(preferences[.controllerPort] == 9090)
        #expect(appliedCount == 0)
    }

    @Test func equalPortsAreRejectedWithoutSaving() {
        let preferences = MockPreferencesStore()
        var appliedCount = 0
        let model = makeModel(
            preferences: preferences,
            onApplyPorts: { _, _ in appliedCount += 1 }
        )

        model.mixedPortText = "9090"
        model.applyPorts()

        #expect(model.portValidationError == .samePort(9090))
        #expect(preferences[.mixedPort] == 7890)
        #expect(preferences[.controllerPort] == 9090)
        #expect(appliedCount == 0)
    }

    @Test func editingPortClearsPreviousValidationError() {
        let model = makeModel()
        model.mixedPortText = "0"
        model.applyPorts()
        #expect(model.portValidationError == .invalidMixedPort)

        model.mixedPortText = "7892"
        #expect(model.portValidationError == nil)
    }

    @Test func externalPortPreferenceWriteSyncsTextAndNotifiesObservers() async {
        let preferences = MockPreferencesStore()
        let model = makeModel(preferences: preferences)

        await confirmation { changed in
            withObservationTracking {
                _ = model.mixedPortText
            } onChange: {
                changed()
            }
            preferences[.mixedPort] = 8888
        }

        #expect(model.mixedPortText == "8888")
        #expect(!model.hasUnsavedPortChanges)
    }

    @Test func restartCoreAndOpenLogsFolderInvokeCallbacks() {
        var restartCount = 0
        var openLogsCount = 0
        let model = makeModel(
            onRestartCore: { restartCount += 1 },
            onOpenLogsFolder: { openLogsCount += 1 }
        )

        model.restartCore()
        model.openLogsFolder()

        #expect(restartCount == 1)
        #expect(openLogsCount == 1)
    }

    @Test func coreStateObservesCoreControllerState() async {
        let controller = CoreController(process: MockCoreProcess())
        let model = makeModel(coreState: { controller.state })

        #expect(model.coreState == .stopped)

        await confirmation { changed in
            withObservationTracking {
                _ = model.coreState
            } onChange: {
                changed()
            }
            await controller.apply(profile: .standby, settings: CoreSettings())
        }

        guard case .running(let info) = model.coreState else {
            Issue.record("Expected running core state, got \(model.coreState)")
            return
        }
        #expect(info.ports == CorePorts(mixed: 7890, controller: 9090))
    }

    @Test func coreStatusTextFormatsStatesAndFailures() {
        #expect(CoreStatusText.status(.stopped) == "Stopped")
        #expect(
            CoreStatusText.status(.starting(profile: .standby, ports: CorePorts(mixed: 7890, controller: 9090)))
                == "Starting…")

        let standbyInfo = CoreRunningInfo(
            profile: .standby,
            ports: CorePorts(mixed: 7890, controller: 9090),
            mode: .rule,
            overrides: []
        )
        #expect(CoreStatusText.status(.running(standbyInfo)) == "Running (Port 7890) · Standby")

        let subInfo = CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Airport"),
            ports: CorePorts(mixed: 7891, controller: 9091),
            mode: .global,
            overrides: []
        )
        #expect(CoreStatusText.status(.running(subInfo)) == "Running (Port 7891) · Airport")

        #expect(
            CoreStatusText.status(.failed(.process(.portInUse(port: 7890, use: .mixed))))
                == "Mixed port 7890 is already in use by another app.")
        #expect(
            CoreStatusText.status(.failed(.process(.portInUse(port: 9090, use: .controller))))
                == "Controller port 9090 is already in use by another app.")
        #expect(
            CoreStatusText.status(.failed(.process(.missing(.core, path: "/bin/mihomo"))))
                == "The bundled mihomo core is missing from the app.")
        #expect(
            CoreStatusText.status(.failed(.process(.missing(.supervisor, path: "/bin/sup"))))
                == "The bundled core supervisor is missing from the app.")
        #expect(
            CoreStatusText.status(.failed(.process(.missing(.geoData, path: "/geo"))))
                == "Bundled GEO data files are missing from the app.")
        #expect(
            CoreStatusText.status(.failed(.process(.launchFailed("permission denied"))))
                == "Core failed to launch: permission denied")
        #expect(
            CoreStatusText.status(.failed(.process(.notReady(reason: "timeout", log: []))))
                == "Core did not become ready: timeout")
        #expect(
            CoreStatusText.status(.failed(.process(.exitedDuringStart(status: 2, log: []))))
                == "Core exited unexpectedly during startup (status 2).")
        #expect(
            CoreStatusText.status(.failed(.process(.cancelled)))
                == "Core startup was cancelled.")

        #expect(
            CoreStatusText.status(.failed(.samePort(7890)))
                == "Mixed and controller ports cannot both be 7890.")
        #expect(
            CoreStatusText.status(.failed(.invalidPort(0, use: .mixed)))
                == "Mixed port 0 is invalid. Choose a port from 1 to 65535.")
        #expect(
            CoreStatusText.status(.failed(.invalidPort(0, use: .controller)))
                == "Controller port 0 is invalid. Choose a port from 1 to 65535.")
        #expect(
            CoreStatusText.status(.failed(.verificationFailed("mismatch")))
                == "Core configuration check failed: mismatch")
        #expect(
            CoreStatusText.status(
                .failed(.profileReadFailed(.unreadable(path: "profiles/a/subscription.yaml", problem: "missing"))))
                == "Profile data could not be read (profiles/a/subscription.yaml): missing")
        #expect(
            CoreStatusText.status(
                .failed(.profileReadFailed(.corrupt(path: "subscriptions.json", problem: "bad json"))))
                == "Profile data is damaged (subscriptions.json): bad json")
        #expect(
            CoreStatusText.status(.failed(.profileReadFailed(.invalidID("../bad"))))
                == "Profile ID \"../bad\" is invalid.")
        #expect(
            CoreStatusText.status(.failed(.profileReadFailed(.duplicateID("dup"))))
                == "Two subscriptions share the ID \"dup\".")
        #expect(
            CoreStatusText.status(
                .failed(.profileReadFailed(.unwritable(path: "subscriptions.json", problem: "denied"))))
                == "Profile data could not be saved (subscriptions.json): denied")

        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.notYAML(problem: "bad syntax", line: 3))))
                == "Profile YAML is invalid on line 3: bad syntax")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.notYAML(problem: "bad syntax", line: nil))))
                == "Profile YAML is invalid: bad syntax")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.rootNotMapping)))
                == "Profile configuration must be a YAML mapping.")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.duplicateKey(path: ["rules"], line: 5))))
                == "Profile configuration has a duplicate key at rules (line 5).")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.duplicateKey(path: ["rules"], line: nil))))
                == "Profile configuration has a duplicate key at rules.")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.nonStringKey(path: ["a", "b"]))))
                == "Profile configuration has a non-string key at a.b.")
        #expect(
            CoreStatusText.status(
                .failed(.compositionFailed(.fileProvider(section: "proxy-providers", name: "local"))))
                == "Profile uses an unsupported local file provider (proxy-providers: local).")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.invalidProfileID("../bad"))))
                == "Profile ID \"../bad\" is invalid.")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.unserializable(problem: "invalid"))))
                == "Profile configuration could not be serialized: invalid")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.tooLarge(limit: 50000))))
                == "Profile configuration exceeds the 50000-node limit.")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.invalidMerge(path: ["proxies"]))))
                == "Profile configuration has an invalid YAML merge at proxies.")
        #expect(
            CoreStatusText.status(.failed(.compositionFailed(.unsupportedTag(path: ["dns"]))))
                == "Profile configuration has an unsupported YAML tag at dns.")

        #expect(
            CoreStatusText.portValidation(.invalidMixedPort)
                == "Mixed port must be a number from 1 to 65535.")
        #expect(
            CoreStatusText.portValidation(.invalidControllerPort)
                == "Controller port must be a number from 1 to 65535.")
        #expect(
            CoreStatusText.portValidation(.samePort(9090))
                == "Mixed and controller ports cannot both be 9090.")
    }

    private func makeModel(
        preferences: any PreferencesStore = MockPreferencesStore(),
        appearance: any AppearanceService = MockAppearanceService(),
        languageIdentifier: String = "en",
        coreState: @escaping @MainActor () -> CoreState = { .stopped },
        onApplyPorts: (@MainActor (_ mixed: UInt16, _ controller: UInt16) -> Void)? = nil,
        onRestartCore: (@MainActor () -> Void)? = nil,
        onOpenLogsFolder: (@MainActor () -> Void)? = nil
    ) -> SettingsModel {
        SettingsModel(
            platform: PlatformServices.mock(preferences: preferences, appearance: appearance),
            languageIdentifier: languageIdentifier,
            coreState: coreState,
            onApplyPorts: onApplyPorts,
            onRestartCore: onRestartCore,
            onOpenLogsFolder: onOpenLogsFolder
        )
    }
}
