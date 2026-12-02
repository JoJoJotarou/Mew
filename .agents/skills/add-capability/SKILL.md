---
name: add-capability
description: Worked recipes for macOS capabilities this template leaves out until an app needs them - launch at login, networking, a menu bar app, global keyboard shortcuts, AppKit bridges, crash reporting, Keychain and files, SwiftData, the privacy manifest. Use when the user asks for one of these, or a task needs one (an HTTP request, a login item, a hotkey, a window SwiftUI cannot shape, persisted data).
---

# Add macOS capability

Read only the single recipe file in `references/` that matches the task; every recipe follows `Sources/AGENTS.md` and `App/AGENTS.md` without repeating them.

## Recipes

| Recipe | When | Lands in |
| --- | --- | --- |
| [Launch at login](references/launch-at-login.md) | start app at login | `Platform` service, `Features/Settings` |
| [Networking](references/networking.md) | HTTP requests / downloads | domain Core + Live `URLSession` |
| [Menu bar app](references/menu-bar.md) | menu bar item or menu-bar-only app | `AppRoot`, `App/Configs/App.xcconfig` |
| [Global keyboard shortcuts](references/keyboard-shortcuts.md) | system-wide hotkey | `KeyboardShortcuts` pkg, `Settings`, `AppModel` |
| [AppKit bridges](references/appkit-bridges.md) | SwiftUI lacks a view or window control | `Sources/Kits/AppKitBridge` or `AppRoot` |
| [Crash reporting](references/crash-reporting.md) | collect shipped crashes | Sentry in `PlatformLive` or MetricKit |
| [Keychain, data and files](references/keychain-and-storage.md) | secrets, records or files | Keychain service, SwiftData or App Support |
| [SwiftData](references/swiftdata.md) | persistent user records | domain Core `@Model`, feature model, `MainApp` |
| [Privacy manifest](references/privacy-manifest.md) | required-reason API or data collection | `App/Application/PrivacyInfo.xcprivacy` |

## Flow

1. Confirm `make status` shows the project initialized (`ok`).
2. Share a brief plan (recipe, target files, any new package/entitlement/privacy entry) and wait for consent before adding any third-party package (`exact:` pinned in `Package.swift`).
3. Adapt example names/strings to the app's domain; scaffold any new feature via `make feature` (`add-feature` skill).
4. Wire Live + `#if DEBUG` Mock in `MainApp`, translate all new strings in `Localizable.xcstrings`, add unit/render tests, and finish with `make ci` green.
5. Tell the user which runtime behaviors require manual verification in `/Applications` or `make run` (login items, global hotkeys, menu bar).
