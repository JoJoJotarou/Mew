import DesignSystem
import Foundation
import Observation
import Platform
import Runtime

/// The Settings window's state. Plain preferences read directly from the observable
/// `PreferencesStore`; settings with system side effects notify their service on write.
@Observable
public final class SettingsModel {
    public let updater: any UpdaterService
    public let launchAtLogin: LaunchAtLoginModel
    public let bypassNetworks: BypassNetworksModel
    public let languageIdentifier: String

    @ObservationIgnored private let preferences: any PreferencesStore
    @ObservationIgnored private let appearanceService: any AppearanceService
    @ObservationIgnored private let coreStateProvider: @MainActor () -> CoreState
    @ObservationIgnored private let onApplyPorts: (@MainActor (_ mixed: UInt16, _ controller: UInt16) -> Void)?
    @ObservationIgnored private let onRestartCore: (@MainActor () -> Void)?
    @ObservationIgnored private let onOpenLogsFolder: (@MainActor () -> Void)?

    // Stores a draft paired with the saved port it was edited from so external preference
    // updates replace stale drafts without mutating state during a getter.
    private var mixedPortDraft: (text: String, baseSaved: Int)?
    private var controllerPortDraft: (text: String, baseSaved: Int)?

    public private(set) var portValidationError: PortValidationError?

    public var appearance: Appearance {
        get { preferences[.appearance] }
        set {
            preferences[.appearance] = newValue
            appearanceService.apply(newValue)
        }
    }

    public var chartStyle: HeroChartStyle {
        get { HeroChartStyle(rawValue: preferences[.heroChartStyle]) ?? .curve }
        set { preferences[.heroChartStyle] = newValue.rawValue }
    }

    public var mixedPortText: String {
        get {
            let saved = preferences[.mixedPort]
            if let draft = mixedPortDraft, draft.baseSaved == saved {
                return draft.text
            }
            return String(saved)
        }
        set {
            let saved = preferences[.mixedPort]
            mixedPortDraft = newValue == String(saved) ? nil : (newValue, saved)
            portValidationError = nil
        }
    }

    public var controllerPortText: String {
        get {
            let saved = preferences[.controllerPort]
            if let draft = controllerPortDraft, draft.baseSaved == saved {
                return draft.text
            }
            return String(saved)
        }
        set {
            let saved = preferences[.controllerPort]
            controllerPortDraft = newValue == String(saved) ? nil : (newValue, saved)
            portValidationError = nil
        }
    }

    public var hasUnsavedPortChanges: Bool {
        mixedPortText != String(preferences[.mixedPort])
            || controllerPortText != String(preferences[.controllerPort])
    }

    public var coreState: CoreState {
        coreStateProvider()
    }

    public init(
        platform: PlatformServices,
        languageIdentifier: String = Bundle.main.preferredLocalizations.first ?? "en",
        coreState: @escaping @MainActor () -> CoreState = { .stopped },
        onApplyPorts: (@MainActor (_ mixed: UInt16, _ controller: UInt16) -> Void)? = nil,
        onRestartCore: (@MainActor () -> Void)? = nil,
        onOpenLogsFolder: (@MainActor () -> Void)? = nil
    ) {
        updater = platform.updater
        launchAtLogin = LaunchAtLoginModel(service: platform.launchAtLogin)
        bypassNetworks = BypassNetworksModel(
            preferences: platform.preferences,
            networkDetector: platform.networkDetector
        )
        preferences = platform.preferences
        appearanceService = platform.appearance
        self.languageIdentifier = languageIdentifier
        coreStateProvider = coreState
        self.onApplyPorts = onApplyPorts
        self.onRestartCore = onRestartCore
        self.onOpenLogsFolder = onOpenLogsFolder
    }

    /// The language's name in itself ("English", "简体中文").
    public var languageName: String {
        Locale(identifier: languageIdentifier).localizedString(forIdentifier: languageIdentifier)
            ?? languageIdentifier
    }

    /// Validates both port fields, persists valid ports to preferences, and notifies `onApplyPorts`.
    public func applyPorts() {
        do {
            let ports = try CorePortSettings.validate(mixedText: mixedPortText, controllerText: controllerPortText)
            portValidationError = nil
            mixedPortDraft = nil
            controllerPortDraft = nil
            preferences[.mixedPort] = Int(ports.mixed)
            preferences[.controllerPort] = Int(ports.controller)
            onApplyPorts?(ports.mixed, ports.controller)
        } catch {
            portValidationError = error
        }
    }

    public func restartCore() {
        onRestartCore?()
    }

    public func openLogsFolder() {
        onOpenLogsFolder?()
    }
}
