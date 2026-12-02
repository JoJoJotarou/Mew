import Foundation
import Observation
import Platform
import PlatformLive
import Testing

private enum Size: Int, PreferenceValue {
    case small = 1
    case large = 2
}

private struct Window: CodablePreferenceValue, Equatable {
    var width: Int
    var title: String
}

extension PreferenceKey where Value == Bool {
    fileprivate static var flag: Self { Self("flag", default: true) }
}

extension PreferenceKey where Value == String {
    fileprivate static var name: Self { Self("name", default: "Example") }
}

extension PreferenceKey where Value == Size {
    fileprivate static var size: Self { Self("size", default: .small) }
}

extension PreferenceKey where Value == Window {
    fileprivate static var window: Self { Self("window", default: Window(width: 400, title: "Default")) }
}

/// The live store against an isolated throwaway UserDefaults suite per test instance,
/// and the mock, which must convert values the same way.
@MainActor
final class PreferencesStoreTests {
    private let suite =
        "io.tests.PreferencesStoreTests.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    deinit {
        // Any instance removes a domain by name; `defaults` is not Sendable, and deinit
        // is nonisolated.
        UserDefaults().removePersistentDomain(forName: suite)
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Preferences/\(suite).plist")
        try? FileManager.default.removeItem(at: plist)
    }

    @Test(arguments: [Store.mock, .live])
    func unsetKeysReadTheirDefaults(store: Store) {
        let preferences = make(store)
        #expect(preferences[.flag] == true)
        #expect(preferences[.name] == "Example")
        #expect(preferences[.size] == .small)
        #expect(preferences[.window] == Window(width: 400, title: "Default"))
        #expect(preferences[.appearance] == .system)
    }

    @Test(arguments: [Store.mock, .live])
    func valuesRoundTrip(store: Store) {
        let preferences = make(store)
        preferences[.flag] = false
        preferences[.name] = "Grapefruit"
        preferences[.size] = .large
        preferences[.window] = Window(width: 715, title: "Settings")
        preferences[.appearance] = .dark
        #expect(preferences[.flag] == false)
        #expect(preferences[.name] == "Grapefruit")
        #expect(preferences[.size] == .large)
        #expect(preferences[.window] == Window(width: 715, title: "Settings"))
        #expect(preferences[.appearance] == .dark)
    }

    @Test(arguments: [Store.mock, .live])
    func removingAValueRestoresTheDefault(store: Store) {
        let preferences = make(store)
        preferences[.size] = .large
        preferences.removeValue(for: .size)
        #expect(preferences[.size] == .small)
    }

    @Test(arguments: [Store.mock, .live])
    func anUnreadableValueReadsTheDefault(store: Store) {
        let preferences = make(store, stored: ["appearance": "sepia", "size": "large", "window": Data("{}".utf8)])
        #expect(preferences[.appearance] == .system)
        #expect(preferences[.size] == .small)
        #expect(preferences[.window] == Window(width: 400, title: "Default"))
    }

    @Test(arguments: [Store.mock, .live])
    func observationNotifiesOnWriteAndRemove(store: Store) async {
        let preferences = make(store)
        await confirmation { written in
            withObservationTracking {
                _ = preferences[.name]
            } onChange: {
                written()
            }
            preferences[.name] = "Grapefruit"
        }
        await confirmation { removed in
            withObservationTracking {
                _ = preferences[.name]
            } onChange: {
                removed()
            }
            preferences.removeValue(for: .name)
        }
    }

    @Test func liveStoresRawValuesUnderTheKeyName() {
        let preferences = LivePreferencesStore(defaults: defaults)
        preferences[.appearance] = .dark
        preferences[.size] = .large
        #expect(defaults.string(forKey: "appearance") == "dark")
        #expect(defaults.integer(forKey: "size") == 2)
    }

    @Test func liveReadsAValueStoredBeforeTheStore() {
        defaults.set("light", forKey: "appearance")
        #expect(LivePreferencesStore(defaults: defaults)[.appearance] == .light)
    }

    enum Store: CustomTestStringConvertible {
        case mock
        case live

        var testDescription: String {
            switch self {
            case .mock: "mock"
            case .live: "live"
            }
        }
    }

    private func make(_ store: Store, stored: [String: Any] = [:]) -> any PreferencesStore {
        switch store {
        case .mock:
            return MockPreferencesStore(values: stored)
        case .live:
            for (name, value) in stored { defaults.set(value, forKey: name) }
            return LivePreferencesStore(defaults: defaults)
        }
    }
}
