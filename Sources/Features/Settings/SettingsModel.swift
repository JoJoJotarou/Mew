import DesignSystem
import Foundation
import OSLog
import Observation
import Platform
import Runtime
import SwiftUI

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
    @ObservationIgnored private let nowProvider: @Sendable () -> Date
    @ObservationIgnored private let coreStateProvider: @MainActor () -> CoreState
    @ObservationIgnored private let geoUpdatedAtProvider: @MainActor () -> Date?
    @ObservationIgnored private let onApplyPorts: (@MainActor (_ mixed: UInt16, _ controller: UInt16?) -> Void)?
    @ObservationIgnored private let onRestartCore: (@MainActor () -> Void)?
    @ObservationIgnored private let onOpenLogsFolder: (@MainActor () -> Void)?
    @ObservationIgnored private let onUpdateGeoData: (@MainActor () async -> Result<Void, GeoUpdateError>)?
    @ObservationIgnored private var geoUpdateTask: Task<Void, Never>?

    // Stores a draft paired with the saved port it was edited from so external preference
    // updates replace stale drafts without mutating state during a getter.
    private var mixedPortDraft: (text: String, baseSaved: Int)?
    private var controllerPortDraft: (text: String, baseSaved: Int)?

    public private(set) var portValidationError: PortValidationError?
    public private(set) var geoUpdatedAt: Date?
    public private(set) var isUpdatingGeo = false
    public private(set) var geoUpdateError: String?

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
            return Self.formatControllerPort(saved)
        }
        set {
            let saved = preferences[.controllerPort]
            controllerPortDraft = newValue == Self.formatControllerPort(saved) ? nil : (newValue, saved)
            portValidationError = nil
        }
    }

    public var hasUnsavedPortChanges: Bool {
        mixedPortText != String(preferences[.mixedPort])
            || controllerPortText != Self.formatControllerPort(preferences[.controllerPort])
    }

    public var coreState: CoreState {
        coreStateProvider()
    }

    public var currentDate: Date {
        nowProvider()
    }

    public init(
        platform: PlatformServices,
        languageIdentifier: String = Bundle.main.preferredLocalizations.first ?? "en",
        coreState: @escaping @MainActor () -> CoreState = { .stopped },
        geoUpdatedAt: @escaping @MainActor () -> Date? = { nil },
        onApplyPorts: (@MainActor (_ mixed: UInt16, _ controller: UInt16?) -> Void)? = nil,
        onRestartCore: (@MainActor () -> Void)? = nil,
        onOpenLogsFolder: (@MainActor () -> Void)? = nil,
        onUpdateGeoData: (@MainActor () async -> Result<Void, GeoUpdateError>)? = nil,
        onBypassConfigChanged: (@MainActor () -> Void)? = nil
    ) {
        updater = platform.updater
        launchAtLogin = LaunchAtLoginModel(service: platform.launchAtLogin)
        bypassNetworks = BypassNetworksModel(
            preferences: platform.preferences,
            networkDetector: platform.networkDetector,
            onBypassConfigChanged: onBypassConfigChanged
        )
        preferences = platform.preferences
        appearanceService = platform.appearance
        nowProvider = platform.now
        self.languageIdentifier = languageIdentifier
        coreStateProvider = coreState
        geoUpdatedAtProvider = geoUpdatedAt
        self.onApplyPorts = onApplyPorts
        self.onRestartCore = onRestartCore
        self.onOpenLogsFolder = onOpenLogsFolder
        self.onUpdateGeoData = onUpdateGeoData
        self.geoUpdatedAt = geoUpdatedAt()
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
            preferences[.controllerPort] = ports.controller.map(Int.init) ?? 0
            onApplyPorts?(ports.mixed, ports.controller)
        } catch {
            portValidationError = error
        }
    }

    public func restartCore() {
        geoUpdateError = nil
        onRestartCore?()
    }

    public func openLogsFolder() {
        onOpenLogsFolder?()
    }

    /// Re-reads the latest GEO database timestamp from `geoUpdatedAtProvider`.
    public func refreshGeoUpdatedAt() {
        geoUpdatedAt = geoUpdatedAtProvider()
    }

    /// Clears a stale GEO update failure banner (e.g. when the core restarts or changes state).
    public func clearGeoUpdateError() {
        geoUpdateError = nil
    }

    /// Cancels any in-flight GEO update started from Settings.
    public func cancelGeoUpdate() {
        geoUpdateTask?.cancel()
        geoUpdateTask = nil
        isUpdatingGeo = false
    }

    /// Triggers a manual GEO database update when the core is running and no update is already in flight.
    public func updateGeoData() {
        guard case .running = coreState, !isUpdatingGeo else { return }
        guard let action = onUpdateGeoData else { return }
        isUpdatingGeo = true
        geoUpdateError = nil
        // Hold `self` weakly across suspension so cancellation or model teardown cannot retain it.
        geoUpdateTask = Task { @MainActor [weak self] in
            let result = await action()
            guard let self else { return }
            defer {
                self.isUpdatingGeo = false
                self.geoUpdateTask = nil
            }
            guard !Task.isCancelled else { return }
            switch result {
            case .success:
                self.geoUpdatedAt = self.geoUpdatedAtProvider() ?? self.nowProvider()
                AccessibilityNotification.Announcement(
                    String(localized: "GEO data updated.", bundle: .module)
                ).post()
            case .failure(.cancelled):
                break
            case .failure(let error):
                Log.settings.error("updating GEO database failed: \(String(describing: error), privacy: .private)")
                let message = CoreStatusText.geoUpdateFailure(error)
                self.geoUpdateError = message
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    private static func formatControllerPort(_ saved: Int) -> String {
        saved == 0 ? "" : String(saved)
    }
}
