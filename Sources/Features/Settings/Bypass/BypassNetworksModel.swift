import Foundation
import Observation
import Platform
import Profiles

/// Observable state and actions for the Settings › Bypass Networks pane.
@Observable
public final class BypassNetworksModel {
    @ObservationIgnored private let preferences: any PreferencesStore
    @ObservationIgnored private let networkDetector: any NetworkInterfaceDetector
    @ObservationIgnored private let excludedInterfacesProvider: @MainActor () -> Set<String>
    @ObservationIgnored public var onBypassConfigChanged: (@MainActor () -> Void)?

    public private(set) var detectedVPNs: [DetectedVPN] = []
    public var customEntryDraft = ""
    public private(set) var customEntryError: BypassEntryValidationError?

    public var config: BypassNetworkConfig {
        get { BypassNetworkConfig.decodeJSON(preferences[.bypassNetworksJSON]) }
        set {
            guard newValue != config else { return }
            if let encoded = newValue.encodeJSON() {
                preferences[.bypassNetworksJSON] = encoded
                onBypassConfigChanged?()
            }
        }
    }

    public var isDefaultConfig: Bool {
        config == .default
    }

    public init(
        preferences: any PreferencesStore,
        networkDetector: any NetworkInterfaceDetector,
        excludedInterfaces: @escaping @MainActor () -> Set<String> = { [] },
        onBypassConfigChanged: (@MainActor () -> Void)? = nil
    ) {
        self.preferences = preferences
        self.networkDetector = networkDetector
        self.excludedInterfacesProvider = excludedInterfaces
        self.onBypassConfigChanged = onBypassConfigChanged
        refreshDetectedVPNs()
    }

    public func clearCustomEntryError() {
        if customEntryError != nil {
            customEntryError = nil
        }
    }

    public func isPresetEnabled(_ id: BypassPresetID) -> Bool {
        config.enabledPresets.contains(id)
    }

    public func setPreset(_ id: BypassPresetID, enabled: Bool) {
        var updated = config
        if enabled {
            guard updated.enabledPresets.insert(id).inserted else { return }
        } else {
            guard updated.enabledPresets.remove(id) != nil else { return }
        }
        config = updated
    }

    public func togglePreset(_ id: BypassPresetID) {
        setPreset(id, enabled: !isPresetEnabled(id))
    }

    /// Enables a preset suggested by local VPN detection (always user-initiated).
    public func enableSuggestedPreset(_ id: BypassPresetID) {
        setPreset(id, enabled: true)
    }

    /// Validates and appends suggested custom entries from an unrecognized VPN without duplicating.
    public func addSuggestedEntries(_ entries: [String]) {
        var updated = config
        var existing = Set(updated.customEntries)
        var changed = false

        for raw in entries {
            guard updated.customEntries.count < BypassNetworkConfig.maxCustomEntries else {
                customEntryError = .limitReached(BypassNetworkConfig.maxCustomEntries)
                break
            }
            if case .success(let entry) = BypassEntryValidator.validate(raw) {
                let normalized = entry.rawValue
                if existing.insert(normalized).inserted {
                    updated.customEntries.append(normalized)
                    changed = true
                }
            }
        }

        if changed {
            config = updated
        }
    }

    /// Validates `customEntryDraft`, appends a normalized non-duplicate entry, and clears the draft.
    public func addCustomEntry() {
        switch BypassEntryValidator.validate(customEntryDraft) {
        case .success(let entry):
            let normalized = entry.rawValue
            var updated = config
            if !updated.customEntries.contains(normalized) {
                guard updated.customEntries.count < BypassNetworkConfig.maxCustomEntries else {
                    customEntryError = .limitReached(BypassNetworkConfig.maxCustomEntries)
                    return
                }
                updated.customEntries.append(normalized)
                config = updated
            }
            customEntryDraft = ""
            customEntryError = nil
        case .failure(let error):
            customEntryError = error
        }
    }

    public func removeCustomEntry(_ entry: String) {
        var updated = config
        let countBefore = updated.customEntries.count
        updated.customEntries.removeAll { $0 == entry }
        guard updated.customEntries.count != countBefore else { return }
        config = updated
        clearCustomEntryError()
    }

    public func resetToDefaults() {
        if config != .default {
            config = .default
        }
        customEntryDraft = ""
        customEntryError = nil
    }

    public func refreshDetectedVPNs() {
        detectedVPNs = networkDetector.detectVPNs(excludingInterfaces: excludedInterfacesProvider())
    }
}
