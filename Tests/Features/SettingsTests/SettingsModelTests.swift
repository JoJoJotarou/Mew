import DesignSystem
import Foundation
import Observation
import Platform
import Profiles
import Runtime
import Testing

@testable import SettingsFeature

@MainActor
struct SettingsModelTests {
    @Test func chartStyleDefaultsToCurveAndPersistsAcrossReads() {
        let preferences = MockPreferencesStore()
        let model = makeModel(preferences: preferences)

        #expect(model.chartStyle == .curve)

        model.chartStyle = .flightArc
        #expect(preferences[.heroChartStyle] == "flightArc")
        #expect(model.chartStyle == .flightArc)
    }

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

    @Test func portDefaultsAre7890AndAuto() {
        let preferences = MockPreferencesStore()
        let model = makeModel(preferences: preferences)
        #expect(preferences[.mixedPort] == 7890)
        #expect(preferences[.controllerPort] == 0)
        #expect(model.mixedPortText == "7890")
        #expect(model.controllerPortText == "")
        #expect(!model.hasUnsavedPortChanges)
        #expect(model.portValidationError == nil)
    }

    @Test func validPortSavePersistsAndCallsOnApplyPorts() {
        let preferences = MockPreferencesStore()
        var applied: [(UInt16, UInt16?)] = []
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

        // Clearing controller port returns to Auto (0 -> nil).
        model.controllerPortText = "  "
        #expect(model.hasUnsavedPortChanges)
        model.applyPorts()

        #expect(model.portValidationError == nil)
        #expect(!model.hasUnsavedPortChanges)
        #expect(model.controllerPortText == "")
        #expect(preferences[.controllerPort] == 0)
        #expect(applied.count == 2)
        #expect(applied.last?.0 == 7891)
        #expect(applied.last?.1 == nil)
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
        #expect(preferences[.controllerPort] == 0)
        #expect(appliedCount == 0)
    }

    @Test(arguments: ["0", "65536", "-1", "xyz", "9090!"])
    func invalidControllerPortIsRejectedWithoutSaving(badPort: String) {
        let preferences = MockPreferencesStore(values: ["controllerPort": 9090])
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
        let preferences = MockPreferencesStore(values: ["controllerPort": 9090])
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

    @Test func corePortSettingsTreatsEmptyTextAndZeroIntAsAuto() throws {
        #expect(
            try CorePortSettings.validate(mixedText: "7890", controllerText: "")
                == CorePortPair(mixed: 7890, controller: nil)
        )
        #expect(
            try CorePortSettings.validate(mixedText: "7890", controllerText: "   ")
                == CorePortPair(mixed: 7890, controller: nil)
        )
        #expect(
            try CorePortSettings.validate(mixed: 7890, controller: 0)
                == CorePortPair(mixed: 7890, controller: nil)
        )
        #expect(throws: PortValidationError.invalidControllerPort) {
            try CorePortSettings.validate(mixed: 7890, controller: -1)
        }
        #expect(throws: PortValidationError.invalidControllerPort) {
            try CorePortSettings.validate(mixed: 7890, controller: 65536)
        }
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

        preferences[.controllerPort] = 9091
        #expect(model.controllerPortText == "9091")
        preferences[.controllerPort] = 0
        #expect(model.controllerPortText == "")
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
        #expect(CoreStatusText.status(.running(standbyInfo)) == "Running")
        #expect(CoreStatusText.profile(.standby) == "Standby")

        let subInfo = CoreRunningInfo(
            profile: .subscription(id: "sub-1", name: "Airport"),
            ports: CorePorts(mixed: 7891, controller: 9091),
            mode: .global,
            overrides: []
        )
        #expect(CoreStatusText.status(.running(subInfo)) == "Running")
        #expect(CoreStatusText.profile(.subscription(id: "sub-1", name: "Airport")) == "Airport")

        let portInUse = CoreFailure.process(.portInUse(port: 7890, use: .mixed))
        #expect(CoreStatusText.status(.failed(portInUse)) == "Error")
        #expect(CoreStatusText.failure(portInUse) == "Mixed port 7890 is already in use by another app.")
        #expect(
            CoreStatusText.failure(.process(.portInUse(port: 9090, use: .controller)))
                == "Controller port 9090 is already in use by another app.")
        #expect(
            CoreStatusText.failure(.process(.missing(.core, path: "/bin/mihomo")))
                == "The bundled mihomo core is missing from the app.")
        #expect(
            CoreStatusText.failure(.process(.missing(.supervisor, path: "/bin/sup")))
                == "The bundled core supervisor is missing from the app.")
        #expect(
            CoreStatusText.failure(.process(.missing(.geoData, path: "/geo")))
                == "Bundled GEO data files are missing from the app.")
        #expect(
            CoreStatusText.failure(.process(.launchFailed("permission denied")))
                == "Core failed to launch: permission denied")
        #expect(
            CoreStatusText.failure(.process(.helperUnavailable(.notApproved)))
                == "Privileged helper is unavailable. Reinstall Mew or check Login Items.")
        #expect(
            CoreStatusText.failure(.process(.notReady(reason: "timeout", log: [])))
                == "Core did not become ready: timeout")
        #expect(
            CoreStatusText.failure(.process(.exitedDuringStart(status: 2, log: [])))
                == "Core exited unexpectedly during startup (status 2).")
        #expect(
            CoreStatusText.failure(.process(.cancelled))
                == "Core startup was cancelled.")

        #expect(
            CoreStatusText.failure(.samePort(7890))
                == "Mixed and controller ports cannot both be 7890.")
        #expect(
            CoreStatusText.failure(.invalidPort(0, use: .mixed))
                == "Mixed port 0 is invalid. Choose a port from 1 to 65535.")
        #expect(
            CoreStatusText.failure(.invalidPort(0, use: .controller))
                == "Controller port 0 is invalid. Choose a port from 1 to 65535.")
        #expect(
            CoreStatusText.failure(.verificationFailed("mismatch"))
                == "Core configuration check failed: mismatch")
        #expect(
            CoreStatusText.failure(
                .profileReadFailed(.unreadable(path: "profiles/a/subscription.yaml", problem: "missing")))
                == "Profile data could not be read (profiles/a/subscription.yaml): missing")
        #expect(
            CoreStatusText.failure(.profileReadFailed(.corrupt(path: "subscriptions.json", problem: "bad json")))
                == "Profile data is damaged (subscriptions.json): bad json")
        #expect(
            CoreStatusText.failure(.profileReadFailed(.invalidID("../bad")))
                == "Profile ID \"../bad\" is invalid.")
        #expect(
            CoreStatusText.failure(.profileReadFailed(.duplicateID("dup")))
                == "Two subscriptions share the ID \"dup\".")
        #expect(
            CoreStatusText.failure(.profileReadFailed(.unwritable(path: "subscriptions.json", problem: "denied")))
                == "Profile data could not be saved (subscriptions.json): denied")

        #expect(
            CoreStatusText.failure(.compositionFailed(.notYAML(problem: "bad syntax", line: 3)))
                == "Profile YAML is invalid on line 3: bad syntax")
        #expect(
            CoreStatusText.failure(.compositionFailed(.notYAML(problem: "bad syntax", line: nil)))
                == "Profile YAML is invalid: bad syntax")
        #expect(
            CoreStatusText.failure(.compositionFailed(.rootNotMapping))
                == "Profile configuration must be a YAML mapping.")
        #expect(
            CoreStatusText.failure(.compositionFailed(.duplicateKey(path: ["rules"], line: 5)))
                == "Profile configuration has a duplicate key at rules (line 5).")
        #expect(
            CoreStatusText.failure(.compositionFailed(.duplicateKey(path: ["rules"], line: nil)))
                == "Profile configuration has a duplicate key at rules.")
        #expect(
            CoreStatusText.failure(.compositionFailed(.nonStringKey(path: ["a", "b"])))
                == "Profile configuration has a non-string key at a.b.")
        #expect(
            CoreStatusText.failure(.compositionFailed(.fileProvider(section: "proxy-providers", name: "local")))
                == "Profile uses an unsupported local file provider (proxy-providers: local).")
        #expect(
            CoreStatusText.failure(.compositionFailed(.invalidProfileID("../bad")))
                == "Profile ID \"../bad\" is invalid.")
        #expect(
            CoreStatusText.failure(.compositionFailed(.unserializable(problem: "invalid")))
                == "Profile configuration could not be serialized: invalid")
        #expect(
            CoreStatusText.failure(.compositionFailed(.tooLarge(limit: 50000)))
                == "Profile configuration exceeds the 50000-node limit.")
        #expect(
            CoreStatusText.failure(.compositionFailed(.invalidMerge(path: ["proxies"])))
                == "Profile configuration has an invalid YAML merge at proxies.")
        #expect(
            CoreStatusText.failure(.compositionFailed(.unsupportedTag(path: ["dns"])))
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

    @Test func geoFormattingAndErrorsFormatAllCases() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CoreStatusText.geoUpdatedAt(nil, now: now, languageIdentifier: "en") == "Unknown")
        #expect(
            CoreStatusText.geoUpdatedAt(now.addingTimeInterval(-10), now: now, languageIdentifier: "en") == "Just now")
        #expect(
            CoreStatusText.geoUpdatedAt(now.addingTimeInterval(-3600 * 24 * 2), now: now, languageIdentifier: "en")
                == "2 days ago")
        #expect(
            !CoreStatusText.geoUpdatedAt(
                now.addingTimeInterval(-3600 * 24 * 2), now: now, languageIdentifier: "zh-Hans"
            )
            .isEmpty)
        #expect(!CoreStatusText.geoUpdatedAtExact(now, languageIdentifier: "en").isEmpty)
        #expect(!CoreStatusText.geoUpdatedAtExact(now, languageIdentifier: "zh-Hans").isEmpty)

        #expect(!CoreStatusText.geoUpdateFailure(.unreachable("")).isEmpty)
        #expect(CoreStatusText.geoUpdateFailure(.unreachable("socket closed")) == "socket closed")
        #expect(!CoreStatusText.geoUpdateFailure(.timedOut).isEmpty)
        #expect(!CoreStatusText.geoUpdateFailure(.cancelled).isEmpty)
        #expect(!CoreStatusText.geoUpdateFailure(.unauthorized).isEmpty)
        #expect(CoreStatusText.geoUpdateFailure(.rejected(status: 502, message: "bad gateway")).contains("502"))
        #expect(CoreStatusText.geoUpdateFailure(.rejected(status: 502, message: "bad gateway")).contains("bad gateway"))
        #expect(CoreStatusText.geoUpdateFailure(.rejected(status: 500, message: nil)).contains("500"))
        #expect(!CoreStatusText.geoUpdateFailure(.malformed("")).isEmpty)
        #expect(CoreStatusText.geoUpdateFailure(.malformed("unexpected json")) == "unexpected json")
    }

    @Test func updateGeoDataWithNilHandlerDoesNotHangOrSetUpdating() async {
        let running = CoreState.running(
            CoreRunningInfo(
                profile: .standby,
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )
        let model = makeModel(coreState: { running }, onUpdateGeoData: nil)
        model.updateGeoData()
        await Task.yield()
        #expect(!model.isUpdatingGeo)
        #expect(model.geoUpdateError == nil)
    }

    @Test(arguments: [
        CoreState.stopped,
        .starting(profile: .standby, ports: CorePorts(mixed: 7890, controller: 9090)),
        .failed(.process(.cancelled)),
    ])
    func updateGeoDataIgnoresNonRunningCoreStates(state: CoreState) async {
        var callCount = 0
        let model = makeModel(
            coreState: { state },
            onUpdateGeoData: {
                callCount += 1
                return .success(())
            }
        )

        model.updateGeoData()
        await Task.yield()
        #expect(callCount == 0)
        #expect(!model.isUpdatingGeo)
    }

    @Test func updateGeoDataSuccessFailureAndConcurrency() async {
        let initialDate = Date(timeIntervalSince1970: 1_799_900_000)
        let refreshedDate = Date(timeIntervalSince1970: 1_800_000_500)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var currentGeoDate: Date? = initialDate
        var callCount = 0
        var gate: CheckedContinuation<Result<Void, GeoUpdateError>, Never>?
        let running = CoreState.running(
            CoreRunningInfo(
                profile: .standby,
                ports: CorePorts(mixed: 7890, controller: 9090),
                mode: .rule,
                overrides: []
            )
        )

        let model = makeModel(
            now: { now },
            coreState: { running },
            geoUpdatedAt: { currentGeoDate },
            onUpdateGeoData: {
                callCount += 1
                return await withCheckedContinuation { continuation in
                    gate = continuation
                }
            }
        )

        #expect(model.geoUpdatedAt == initialDate)

        // First trigger failure while verifying in-flight state and concurrent guard.
        model.updateGeoData()
        #expect(model.isUpdatingGeo)
        while gate == nil {
            await Task.yield()
        }
        model.updateGeoData()
        #expect(callCount == 1)

        let failureGate = gate
        gate = nil
        failureGate?.resume(returning: .failure(.timedOut))
        while model.isUpdatingGeo {
            await Task.yield()
        }

        #expect(model.geoUpdateError == CoreStatusText.geoUpdateFailure(.timedOut))
        #expect(model.geoUpdatedAt == initialDate)

        // Restarting core clears stale GEO error.
        model.restartCore()
        #expect(model.geoUpdateError == nil)

        // Subsequent success clears prior error and refreshes timestamp.
        model.updateGeoData()
        #expect(model.isUpdatingGeo)
        #expect(model.geoUpdateError == nil)
        while gate == nil {
            await Task.yield()
        }
        currentGeoDate = refreshedDate
        let successGate = gate
        gate = nil
        successGate?.resume(returning: .success(()))
        while model.isUpdatingGeo {
            await Task.yield()
        }

        #expect(callCount == 2)
        #expect(model.geoUpdateError == nil)
        #expect(model.geoUpdatedAt == refreshedDate)

        // Cancellation clears updating flag without recording an error.
        model.updateGeoData()
        while gate == nil {
            await Task.yield()
        }
        let cancelGate = gate
        gate = nil
        cancelGate?.resume(returning: .failure(.cancelled))
        while model.isUpdatingGeo {
            await Task.yield()
        }

        #expect(model.geoUpdateError == nil)
        #expect(model.geoUpdatedAt == refreshedDate)
    }

    private func makeModel(
        preferences: any PreferencesStore = MockPreferencesStore(),
        appearance: any AppearanceService = MockAppearanceService(),
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) },
        languageIdentifier: String = "en",
        coreState: @escaping @MainActor () -> CoreState = { .stopped },
        geoUpdatedAt: @escaping @MainActor () -> Date? = { nil },
        onApplyPorts: (@MainActor (_ mixed: UInt16, _ controller: UInt16?) -> Void)? = nil,
        onRestartCore: (@MainActor () -> Void)? = nil,
        onOpenLogsFolder: (@MainActor () -> Void)? = nil,
        onUpdateGeoData: (@MainActor () async -> Result<Void, GeoUpdateError>)? = nil
    ) -> SettingsModel {
        SettingsModel(
            platform: PlatformServices.mock(preferences: preferences, appearance: appearance, now: now),
            languageIdentifier: languageIdentifier,
            coreState: coreState,
            geoUpdatedAt: geoUpdatedAt,
            onApplyPorts: onApplyPorts,
            onRestartCore: onRestartCore,
            onOpenLogsFolder: onOpenLogsFolder,
            onUpdateGeoData: onUpdateGeoData
        )
    }
}
