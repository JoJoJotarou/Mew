import Foundation
import Observation
import Platform

/// The Settings window's state. Plain preferences read directly from the observable
/// `PreferencesStore`; settings with system side effects notify their service on write.
@Observable
public final class SettingsModel {
    public let updater: any UpdaterService
    public let languageIdentifier: String

    @ObservationIgnored private let preferences: any PreferencesStore
    @ObservationIgnored private let appearanceService: any AppearanceService

    public var appearance: Appearance {
        get { preferences[.appearance] }
        set {
            preferences[.appearance] = newValue
            appearanceService.apply(newValue)
        }
    }

    public init(
        platform: PlatformServices,
        languageIdentifier: String = Bundle.main.preferredLocalizations.first ?? "en"
    ) {
        updater = platform.updater
        preferences = platform.preferences
        appearanceService = platform.appearance
        self.languageIdentifier = languageIdentifier
    }

    /// The language's name in itself ("English", "简体中文").
    public var languageName: String {
        Locale(identifier: languageIdentifier).localizedString(forIdentifier: languageIdentifier)
            ?? languageIdentifier
    }
}
