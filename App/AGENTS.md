# App

Thin Xcode shell that builds, signs and packages the app; code lives in `Sources/`. Supplements [AGENTS.md](../AGENTS.md).

## Layout

| Path | Holds |
| --- | --- |
| `App.xcodeproj` | scheme `App`; targets `App` and `AppUITests`; links `AppModules` (never put build settings in `project.pbxproj`) |
| `Application/MainApp.swift` | `@main` composition root: builds `AppServices` (Live, or `.mock()` under `UI_TESTING=1` in Debug) and wires `AppDelegate.onLaunch -> model.start()` |
| `Application/` | `AppDelegate.swift`, `Log.swift`, `Assets.xcassets`, `AppIcon.icon`, `PrivacyInfo.xcprivacy` (no views) |
| `Configs/Identity.xcconfig` | single source of identity (`APP_NAME`, `APP_DISPLAY_NAME`, `BUNDLE_ID`, `APP_CATEGORY`, `TEAM_ID`, `GITHUB_REPOSITORY`) |
| `Configs/*.xcconfig`, `Info.plist`, `App.entitlements` | all build settings, Sparkle keys, `CFBundleLocalizations`, entitlements |
| `Package.swift` | empty sentinel keeping `App/` out of the root Swift package in Xcode |

## Rules

- Keep `Identity.xcconfig` as plain `KEY = value` lines (no quotes, `$(...)` or `//` inside values) since `scripts/common.sh` parses it.
- Do not change `APP_NAME` or `BUNDLE_ID` after the first release.
- Add capabilities via `Configs/App.entitlements` and `INFOPLIST_KEY_NS…UsageDescription` in `Configs/App.xcconfig`.
- Edit `AppIcon.icon` only in Icon Composer (Xcode 26) and verify with `make lint-assets`.
- Never pick a Team in Xcode's Signing panel (writes into `project.pbxproj`); set `TEAM_ID` in `Identity.xcconfig`. Never add the root package via "Add Local…" (injects `-suppress-warnings`).
