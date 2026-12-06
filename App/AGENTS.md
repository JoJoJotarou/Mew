# App

Thin Xcode shell that builds, signs and packages the app; code lives in `Sources/`. Supplements [AGENTS.md](../AGENTS.md).

## Layout

| Path | Holds |
| --- | --- |
| `App.xcodeproj` | scheme `App`; targets `App` and `AppUITests`; links `AppModules` (never put build settings in `project.pbxproj`) |
| `Application/MainApp.swift` | `@main` composition root: builds `AppServices` (Live, or `.mock()` under `UI_TESTING=1` in Debug) and wires `AppDelegate.onLaunch -> model.start()` |
| `Application/` | `AppDelegate.swift`, `Log.swift`, `Assets.xcassets`, `AppIcon.icon`, `PrivacyInfo.xcprivacy` (no views) |
| `Configs/Identity.xcconfig` | single source of identity (`APP_NAME`, `APP_DISPLAY_NAME`, `BUNDLE_ID`, `APP_CATEGORY`, `TEAM_ID`, `GITHUB_REPOSITORY`) |
| `Configs/*.xcconfig`, `Info.plist` | all build settings, Sparkle keys, `CFBundleLocalizations` |
| `Package.swift` | empty sentinel keeping `App/` out of the root Swift package in Xcode |

## Rules

- Keep `Identity.xcconfig` as plain `KEY = value` lines (no quotes, `$(...)` or `//` inside values) since `scripts/common.sh` parses it.
- Do not change `APP_NAME` or `BUNDLE_ID` after the first release.
- The app is not sandboxed and has no entitlements file: it runs the mihomo core as a child process and talks to a root helper. Add usage descriptions via `INFOPLIST_KEY_NS…UsageDescription` in `Configs/App.xcconfig`; an entitlement that becomes necessary goes in a new `Configs/App.entitlements` set as `CODE_SIGN_ENTITLEMENTS` there.
- Edit `AppIcon.icon` only in Icon Composer (Xcode 26) and verify with `make lint-assets`.
- Never pick a Team in Xcode's Signing panel (writes into `project.pbxproj`); set `TEAM_ID` in `Identity.xcconfig`. Never add the root package via "Add Local…" (injects `-suppress-warnings`).
