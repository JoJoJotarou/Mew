# App

Thin Xcode shell that builds, signs and packages the app; code lives in `Sources/`. Supplements [AGENTS.md](../AGENTS.md).

## Layout

| Path | Holds |
| --- | --- |
| `App.xcodeproj` | scheme `App`; targets `App`, `AppUITests` and `core-supervisor`; links `AppModules` (never put build settings in `project.pbxproj`) |
| `Application/MainApp.swift` | `@main` composition root: builds `AppServices` (Live, or `.mock()` under `UI_TESTING=1` in Debug) and wires `AppDelegate.onLaunch -> model.start()` |
| `Application/` | `AppDelegate.swift`, `Log.swift`, `Assets.xcassets`, `AppIcon.icon`, `PrivacyInfo.xcprivacy` (no views) |
| `Configs/Identity.xcconfig` | single source of identity (`APP_NAME`, `APP_DISPLAY_NAME`, `BUNDLE_ID`, `APP_CATEGORY`, `TEAM_ID`, `GITHUB_REPOSITORY`) |
| `Configs/*.xcconfig`, `Info.plist` | all build settings, Sparkle keys, `CFBundleLocalizations` |
| `Configs/Runtime.xcconfig` | pinned runtime the app bundles: mihomo version and per-arch SHA256, meta-rules-dat commit, publish time and GEO SHA256s |
| `Configs/EmbedRuntime-*.xcfilelist`, `Mihomo.entitlements` | inputs and outputs of the App target's Embed Runtime phase (`scripts/dev/embed-runtime.sh`), and the (empty) entitlements of the core and its supervisor |
| `Configs/CoreSupervisor.xcconfig` | the `core-supervisor` tool target: compiles `Sources/CoreSupervisor/`, signed like the core; the App target's Embed Helpers phase copies it to `Contents/Helpers/` |
| `Configs/NetworkHelper.xcconfig` | the `network-helper` root LaunchDaemon tool target: compiles `Sources/NetworkHelper/`, links `HelperDomain` alone; Embed Helpers copies it to `Contents/Helpers/` |
| `LaunchDaemons/` | `SMAppService` LaunchDaemon plist (`io.github.jojojotarou.mew.network-helper.plist`, `ProcessType = Interactive`), copied to `Contents/Library/LaunchDaemons/` by Embed LaunchDaemons |
| `Package.swift` | empty sentinel keeping `App/` out of the root Swift package in Xcode |

## Rules

- Keep `Identity.xcconfig` and `Runtime.xcconfig` as plain `KEY = value` lines (no quotes, `$(...)` or `//` inside values) since `scripts/common.sh` parses them.
- Do not change `APP_NAME` or `BUNDLE_ID` after the first release.
- The app is not sandboxed and has no entitlements file: it runs the mihomo core as a child process and talks to a root helper. Add usage descriptions via `INFOPLIST_KEY_NS…UsageDescription` in `Configs/App.xcconfig`; an entitlement that becomes necessary goes in a new `Configs/App.entitlements` set as `CODE_SIGN_ENTITLEMENTS` there.
- Edit `AppIcon.icon` only in Icon Composer (Xcode 26) and verify with `make lint-assets`.
- Never pick a Team in Xcode's Signing panel (writes into `project.pbxproj`); set `TEAM_ID` in `Identity.xcconfig`. Never add the root package via "Add Local…" (injects `-suppress-warnings`).
- The Embed Runtime phase runs under user script sandboxing: it reads and writes only what its `.xcfilelist`s declare (plus `TEMP_DIR`), so a new file it touches goes into a list. It never downloads; builds outside the scripts need `scripts/dev/fetch-runtime.sh <arch>` first. One build bundles one arch's core.
- A helper executable from `Sources/` gets its own command-line tool target here: a synchronized group on its source folder, settings in its own `Configs/<Name>.xcconfig` (with `SKIP_INSTALL = YES`, so an archive holds only the app), and an entry in the App target's Embed Helpers phase and dependencies (plus `Embed LaunchDaemons` for `SMAppService` daemons). A run-script phase cannot build it: user script sandboxing rules out `swift build`. For ad-hoc builds (`TEAM_ID` empty), the root helper's trust boundary is the app bundle itself (installed in `/Applications/Mew.app`); once `TEAM_ID` is set, XPC caller verification tightens to `anchor apple generic` + team ID.
- To bump the runtime, change `Runtime.xcconfig` only; take digests from the GitHub release API (mihomo) or the commit's `.sha256sum` files (meta-rules-dat).
