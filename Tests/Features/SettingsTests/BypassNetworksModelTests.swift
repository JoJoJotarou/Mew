import Observation
import Platform
import Profiles
import SettingsFeature
import Testing

@MainActor
struct BypassNetworksModelTests {
    private static let tailscaleVPN = DetectedVPN(
        id: "tailscale:utun4",
        name: "Tailscale",
        interfaceName: "utun4",
        kind: .knownPreset(presetID: "tailscale"),
        suggestedEntries: BypassPresetID.tailscale.allEntries
    )

    private static let corporateVPN = DetectedVPN(
        id: "subnet:utun9",
        name: "utun9",
        interfaceName: "utun9",
        kind: .unrecognizedSubnet(interfaceName: "utun9", subnets: ["10.20.30.0/24"]),
        suggestedEntries: ["10.20.30.0/24"]
    )

    @Test func defaultsAndDoesNotAutoEnableDetectedVPNs() {
        let preferences = MockPreferencesStore()
        let detector = MockNetworkInterfaceDetector(vpns: [Self.tailscaleVPN, Self.corporateVPN])
        let model = BypassNetworksModel(preferences: preferences, networkDetector: detector)

        #expect(model.config == .default)
        #expect(model.isPresetEnabled(.localhost))
        #expect(model.isPresetEnabled(.lan))
        #expect(!model.isPresetEnabled(.tailscale))
        #expect(model.config.customEntries.isEmpty)
        #expect(model.detectedVPNs == [Self.tailscaleVPN, Self.corporateVPN])
        #expect(preferences[.bypassNetworksJSON].isEmpty)
    }

    @Test func presetToggleAndSuggestedEnablePersistWithoutRedundantWrites() {
        let preferences = MockPreferencesStore()
        let detector = MockNetworkInterfaceDetector(vpns: [Self.tailscaleVPN])
        let model = BypassNetworksModel(preferences: preferences, networkDetector: detector)

        // Setting an already-enabled preset must not write to preferences.
        model.setPreset(.localhost, enabled: true)
        #expect(preferences[.bypassNetworksJSON].isEmpty)

        model.togglePreset(.lan)
        #expect(!model.isPresetEnabled(.lan))
        #expect(!model.isDefaultConfig)

        model.enableSuggestedPreset(.tailscale)
        #expect(model.isPresetEnabled(.tailscale))

        let decoded = BypassNetworkConfig.decodeJSON(preferences[.bypassNetworksJSON])
        #expect(decoded.enabledPresets == [.localhost, .tailscale])
    }

    @Test func customEntryValidationDeduplicationCapRemovalAndReset() {
        let preferences = MockPreferencesStore()
        let model = BypassNetworksModel(preferences: preferences, networkDetector: MockNetworkInterfaceDetector())

        model.customEntryDraft = "999.1.1.1"
        model.addCustomEntry()
        #expect(model.customEntryError == .invalidFormat)
        #expect(model.customEntryDraft == "999.1.1.1")
        #expect(model.config.customEntries.isEmpty)

        model.customEntryDraft = " 10.20.0.0/16 "
        model.clearCustomEntryError()
        #expect(model.customEntryError == nil)
        model.addCustomEntry()
        #expect(model.customEntryError == nil)
        #expect(model.customEntryDraft.isEmpty)
        #expect(model.config.customEntries == ["10.20.0.0/16"])

        model.customEntryDraft = "10.20.0.0/16"
        model.addCustomEntry()
        #expect(model.config.customEntries == ["10.20.0.0/16"])
        #expect(model.customEntryDraft.isEmpty)

        model.customEntryDraft = "*.Corp.Local"
        model.addCustomEntry()
        #expect(model.config.customEntries == ["10.20.0.0/16", "*.corp.local"])

        model.removeCustomEntry("10.20.0.0/16")
        #expect(model.config.customEntries == ["*.corp.local"])

        // Enforce maxCustomEntries cap.
        let fullEntries = (0..<BypassNetworkConfig.maxCustomEntries).map { "svc-\($0).corp.local" }
        model.config = BypassNetworkConfig(enabledPresets: [.localhost], customEntries: fullEntries)
        model.customEntryDraft = "overflow.corp.local"
        model.addCustomEntry()
        #expect(model.customEntryError == .limitReached(BypassNetworkConfig.maxCustomEntries))
        #expect(model.config.customEntries.count == BypassNetworkConfig.maxCustomEntries)

        model.resetToDefaults()
        #expect(model.config == .default)
        #expect(model.isDefaultConfig)
    }

    @Test func addSuggestedEntriesDeduplicatesAndRefreshHonorsExclusions() {
        @MainActor final class ExclusionBox {
            var interfaces: Set<String> = []
        }

        let preferences = MockPreferencesStore()
        let detector = MockNetworkInterfaceDetector(vpns: [])
        let exclusions = ExclusionBox()
        let model = BypassNetworksModel(
            preferences: preferences,
            networkDetector: detector,
            excludedInterfaces: { exclusions.interfaces }
        )

        #expect(model.detectedVPNs.isEmpty)

        detector.vpns = [Self.corporateVPN]
        model.refreshDetectedVPNs()
        #expect(model.detectedVPNs == [Self.corporateVPN])

        model.addSuggestedEntries(Self.corporateVPN.suggestedEntries)
        model.addSuggestedEntries(Self.corporateVPN.suggestedEntries)
        #expect(model.config.customEntries == ["10.20.30.0/24"])

        exclusions.interfaces = ["utun9"]
        model.refreshDetectedVPNs()
        #expect(model.detectedVPNs.isEmpty)
    }

    @Test func externalPreferenceWriteNotifiesObservers() async throws {
        let preferences = MockPreferencesStore()
        let model = BypassNetworksModel(preferences: preferences, networkDetector: MockNetworkInterfaceDetector())

        await confirmation { changed in
            withObservationTracking {
                _ = model.config
            } onChange: {
                changed()
            }
            let updated = BypassNetworkConfig(enabledPresets: [.localhost], customEntries: ["172.16.0.0/12"])
            if let encoded = updated.encodeJSON() {
                preferences[.bypassNetworksJSON] = encoded
            }
        }

        #expect(model.config.enabledPresets == [.localhost])
        #expect(model.config.customEntries == ["172.16.0.0/12"])
    }

    @Test func onBypassConfigChangedFiresOnPresetAndCustomEntryMutations() {
        let preferences = MockPreferencesStore()
        var changeCount = 0
        let settings = SettingsModel(
            platform: .mock(preferences: preferences),
            onBypassConfigChanged: { changeCount += 1 }
        )

        settings.bypassNetworks.togglePreset(.tailscale)
        #expect(changeCount == 1)

        settings.bypassNetworks.customEntryDraft = "10.99.0.0/16"
        settings.bypassNetworks.addCustomEntry()
        #expect(changeCount == 2)

        settings.bypassNetworks.removeCustomEntry("10.99.0.0/16")
        #expect(changeCount == 3)

        settings.bypassNetworks.resetToDefaults()
        #expect(changeCount == 4)

        // Resetting when already default is a no-op and does not fire again.
        settings.bypassNetworks.resetToDefaults()
        #expect(changeCount == 4)
    }
}
