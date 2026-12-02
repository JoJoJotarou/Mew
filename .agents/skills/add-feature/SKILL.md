---
name: add-feature
description: Add a feature to this app - a new area the user works in, as a <Name>Feature target with its model, view, strings, render tests and scheme entry - and wire it into AppRoot. Use when the user asks for a new screen, window, panel or area of the app, or for a service a feature needs (network, files, a system API).
---

# Add feature

Create one `<Name>Feature` end to end and finish with `make ci` green. Never edit `App/App.xcodeproj` by hand.

## 1. Decide placement

- New screen in an existing area: add it inside that feature's folder/model (no new target).
- New user area with its own data: scaffold a `<Name>Feature` target below.
- Outside-process I/O (network, files, system API): add a domain Core + Live service ([networking recipe](../add-capability/references/networking.md)); cross-app services go in `Platform`.

## 2. First feature: remove the Notes demo (if unwanted)

Run the one-time removal script instead of editing files by hand:

```bash
.agents/skills/add-feature/scripts/remove-demo.sh
```

It removes the `Notes` domain/feature/tests/UI test, cleans `Package.swift`, `App.xcscheme`, `AppServices`, `AppModel`, `AppScenes`, `MainApp` and `AppModelTests`, removes this step and its script, and leaves a blank placeholder window ready for your first feature.

## 3. Scaffold the feature

```bash
make feature NAME=<Area> CORES="<Core ...>"
```

- `<Area>`: PascalCase without `Feature` (e.g. `ReadingList` → `ReadingListFeature`, `Log.readingList`).
- `CORES`: optional space-separated domain Core targets (`Platform`, etc.).

The scaffold creates `Log.swift`, `<Name>Model.swift`, `<Name>View.swift`, `Resources/Localizable.xcstrings`, `<Name>ModelTests.swift` and `<Name>ViewRenderTests.swift`, updates `Package.swift` and `App.xcscheme`, and prints the `AppModel` / `AppScenes` wiring lines.

## 4. Wire & verify

1. Add the printed wiring lines in `Sources/AppRoot/AppModel.swift` (shared model or per-window factory) and `Sources/AppRoot/AppScenes.swift`.
2. Translate the new strings in `Sources/Features/<Name>/Resources/Localizable.xcstrings` for every locale in `App/Configs/Info.plist`.
3. Run `make ci` (covers lint, tests, two-way localization check, assets, build and smoke test) and inspect `.build/renders/<Name>ViewRenderTests/`.
