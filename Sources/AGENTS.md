# Sources

Architecture and coding rules for the Swift package targets. Supplements [AGENTS.md](../AGENTS.md);
rationale in [docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md).

## Layers & dependencies

| Folder | Target | Holds | May depend on |
| --- | --- | --- | --- |
| `AppRoot/` | `AppRoot` | `AppServices`, `AppModel`, `AppScenes` | `*Feature`, `<Domain>`, KeyboardShortcuts |
| `Features/<Name>/` | `<Name>Feature` | one user area: screens, `<Name>Model`, `Resources/Localizable.xcstrings` | `<Domain>`, `DesignSystem`, `Kits`; `SettingsFeature` also KeyboardShortcuts |
| `DesignSystem/` | `DesignSystem` | Mew's look from DESIGN.md: `Palette`, `Typography`, `Metrics`, `Radius`, `Motion`; no domain | `Kits` only |
| `Domains/<Name>/` | `<Name>` | protocols, value types, pure logic, `Mocks/` (`#if DEBUG`) | other `<Domain>` (acyclic), `Kits`; `Profiles` also Yams |
| `Domains/<Name>Live/` | `<Name>Live` | real system/network/file implementations | its Core, other Cores, `Kits` (never another Live) |
| `Domains/Platform/` | `Platform` | cross-app macOS services (`PlatformServices`, `PreferencesStore`, `Appearance`, `Updater`), `Mocks/` (`#if DEBUG`) | `Kits` only (no app domain) |
| `Domains/PlatformLive/` | `PlatformLive` | `Live*` system implementations and Sparkle | `Platform`, `Kits`, Sparkle |

- Create `Kits/<Name>/` (app-agnostic wrappers) only when first needed.
- Always scaffold features with `make feature NAME=<Name> CORES="..."` — never by hand. Do not name modules after SwiftUI types (`Settings`, `App`).
- Add each new domain's Core + Live targets to `AppModules` (for `MainApp`) and optionally export a `<Domain>Domain` product in `Package.swift` for future widgets/extensions.
- Mew's domains are `Mihomo`, `Profiles`, `Runtime` and `Helper` ([map](../docs/ARCHITECTURE.md#mews-modules)); place new code in one of them before proposing another. Each third-party package has a narrow door: Sparkle in `PlatformLive`, Yams (approved for the config composer, added with it) in `Profiles`, and KeyboardShortcuts in `SettingsFeature` and `AppRoot`. The root helper, `NetworkHelper`, is an executable target that depends on `Helper` alone.
- An executable the app bundles in `Contents/Helpers/` (`CoreSupervisor` now, `NetworkHelper` later) is a SwiftPM `executableTarget` the tests build, and a command-line tool target in `App/App.xcodeproj` compiling the same folder (a synchronized group) that the App target embeds; see [App/AGENTS.md](../App/AGENTS.md).
- Only `App/Application/MainApp.swift` instantiates Live services. Cross-feature actions pass closures from `AppRoot` or open windows by id (`openWindow`).

## Concurrency, state & services

- UI targets (`AppRoot`, `*Feature`, `RenderSupport`) use `swiftSettings: ui` (`MainActor` default); domains and Lives use `common`. Mark UI-bound domain services `@MainActor`, background work `@concurrent`.
- Group injected services by domain (`PlatformServices`, `AppServices`) rather than growing flat argument lists. Wrap all `Mock*` types and `#Preview` blocks in `#if DEBUG` so Release builds contain zero test doubles.
- Keep `App.init()` free of system side effects: run post-launch setup (applying saved appearance, starting Sparkle) inside `AppModel.start()`, invoked from `AppDelegate.applicationDidFinishLaunching`.
- Put app-wide shared state on `AppModel`; for multi-window scenes needing independent state per window, expose factory methods on `AppModel` (e.g. `make<Name>Model()`) owned by per-window `@State`.
- Plain preferences use observable `PreferencesStore` + `PreferenceKey` (views/models reading `preferences[.key]` refresh automatically). Settings with system side effects call their service on write. Pure logic needs no protocol. Time comes from an injected `any Clock<Duration>`. Exceptions without a service: `SwiftData` (`@Query` + `ModelContext`) and `KeyboardShortcuts`.
- Errors: each service throws a typed `enum …Error: Error`; models catch once (ignoring `Task.isCancelled`), log via internal `Log` (`os.Logger`), and expose view state.
- Strings: pass `bundle: .module` and keep every key translated in `Localizable.xcstrings` for all `CFBundleLocalizations` locales.

## Automated rules

Mechanical API bans, dependency boundaries, localization key parity and formatting rules are enforced by `make lint` ([scripts/lint/checks/](../scripts/lint/checks/)) with actionable error messages.
