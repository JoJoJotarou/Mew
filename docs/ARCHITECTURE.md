# Architecture

Why the code is split the way it is. The rules to follow live in
[Sources/AGENTS.md](../Sources/AGENTS.md) and [App/AGENTS.md](../App/AGENTS.md); this page
gives the reasons.

## How the app is built

```mermaid
flowchart LR
    pkg["Package.swift, Sources/<br/>all code, string catalogs"] --> xb
    shell["App/: Xcode project,<br/>@main, assets, AppIcon.icon"] --> xb
    cfg["App/Configs/<br/>xcconfig, Info.plist"] --> xb
    xb["xcodebuild<br/>compile, embed Sparkle, sign"] --> app[".app"] --> smoke["scripts/dev/smoke-test-app.sh"]
    pkg --> st["swift test<br/>unit and render tests, seconds"]
```

| Why | Because |
| --- | --- |
| All code in one Swift package | `swift test` builds it without the app, so the test loop takes seconds; editors other than Xcode understand it |
| A thin Xcode project | only Xcode signs, embeds frameworks and compiles the icon; settings live in `App/Configs/*.xcconfig`, not the project |
| `scripts/dev/build-debug-app.sh` | adds the version and the commit count; debug uses the machine's native `APPCAST_ARCH` for SUFeedURL, while `scripts/release/build.sh <arch>` builds one arch with its own `APPCAST_ARCH` and `scripts/release/appcast.sh <arch>` writes its feed; `make release` runs both for both arches into `dist/` |

## Layers

| Layer | Holds | Depends on |
| --- | --- | --- |
| Feature | an area the user works in: screens and their model | domain Cores, Platform, DesignSystem |
| Domain Core | protocols for what is outside the process, value types, pure logic, mocks | other Cores, kits |
| Domain Live | the real implementations of a Core's protocols | its own Core, other Cores, kits; never another Live |
| Platform | the domain every Mac app has: updates, launch at login, notifications | nothing of the app |
| DesignSystem | spacing, radii, fonts, colors, shared components; knows no domain | nothing of the app |
| Kit | a wrapper of a C or private interface that knows nothing of the app | nothing of the app |
| AppRoot | the root model and the scenes | features, Cores |
| MainApp | in the Xcode target: builds the Lives and hands them to AppRoot | AppRoot, Lives |

```mermaid
flowchart TB
    MainApp["MainApp (Xcode target)"] --> AppRoot
    MainApp --> Live["Domain Live, PlatformLive"]
    AppRoot --> Feature
    AppRoot --> Core["Domain Core, Platform"]
    Feature --> Core
    Feature --> DS["DesignSystem"]
    Live --> Core
    Live --> Kit
```

## One rule holds it together

Only `MainApp` builds the live implementations; a feature sees protocols. Tests and
previews therefore run on mocks, and an import of a Live target anywhere else fails
`make test`.

## Where does this code go?

```mermaid
flowchart TD
    start["New code"] --> see{"Does the user see it?"}
    see -->|"yes: the app's look,<br/>knowing no domain"| ds["DesignSystem"]
    see -->|"yes: a screen or its parts"| feature["the feature of that area"]
    see -->|no| outside{"Does it reach outside the process?<br/>system, files, network, clock"}
    outside -->|yes| anyApp{"Would any Mac app need it?"}
    anyApp -->|"yes: updates, notifications"| platform["Platform"]
    anyApp -->|no| domain["its domain"]
    platform --> split["protocol and mock in Core,<br/>implementation in Live"]
    domain --> split
    outside -->|no| users{"Who uses it?"}
    users -->|one feature| beside["a plain type in that feature"]
    users -->|"several features,<br/>or no screen"| core["a plain type or model<br/>in a domain's Core"]
```

## Mew's modules

Mew runs one bundled proxy core, mihomo, as a separate process: it keeps the user's
subscriptions untouched, adds its own layer of settings on top, and takes over the Mac's
traffic through a root helper. Each target below is created in the milestone that first
needs it, never ahead as an empty shell.

| Domain | Core holds | Live holds |
| --- | --- | --- |
| `Mihomo` | value types of the core's API; `MihomoClient` and stream protocols; `CoreSession`, the live state the panel and the main window share; pure logic: node order, latency tone, traffic scale, exit location | the HTTP and WebSocket client for the core's controller; the exit probe |
| `Profiles` | subscription records; Mew's layer: ports, custom routes, per-app rules, TUN defaults; the composer that builds the runtime config with Yams | subscription download (HTTPS only, size cap); the profile store |
| `Runtime` | `CoreController`: start, load, read back, reload; takeover logic: system-proxy journal, TUN plan; the list of current problems | the core process for the user; the helper's client, its registration and the system-proxy readback |
| `Helper` | the XPC protocol shared with the root helper; argument checks; code identity; file layout | none: the root side is the `NetworkHelper` executable target |

```mermaid
flowchart LR
    MainApp --> AppRoot
    MainApp --> MihomoLive & ProfilesLive & RuntimeLive & PlatformLive
    AppRoot --> MenuBarFeature & MainWindowFeature & SettingsFeature
    AppRoot & SettingsFeature --> KeyboardShortcuts
    MenuBarFeature & MainWindowFeature & SettingsFeature --> Runtime & Profiles & DesignSystem
    MenuBarFeature & MainWindowFeature --> Mihomo
    MenuBarFeature & SettingsFeature --> Platform
    Runtime --> Mihomo & Profiles
    Profiles --> Yams
    MihomoLive --> Mihomo
    ProfilesLive --> Profiles
    RuntimeLive --> Runtime & Mihomo & Helper
    PlatformLive --> Platform & Sparkle
    NetworkHelper --> Helper
```

| Why | Because |
| --- | --- |
| Four domains, split by what changes together | talking to the core, subscriptions and config, running and taking over, the root side; a target per screen or endpoint multiplies wiring (see Not yet) |
| `CoreSession` in `Mihomo`, not in a feature | the panel and the main window show the same live state; `AppModel` holds the one instance, which applies each update and diffs connections once |
| Yams only in `Profiles`, the one Core with a package | only the composer reads YAML, and it is pure logic tested without the app; the root helper never parses YAML, so the code that runs as root stays small |
| KeyboardShortcuts only in `SettingsFeature` and `AppRoot` | global hotkeys have no domain logic: `SettingsFeature` owns the shortcut name and recorder, and `AppRoot` listens for key events to toggle the menu bar panel |
| `Helper` has no Live | its other side is the root helper, an executable target that depends on `Helper` alone |
| The core's controller on local HTTP with a random secret | the core skips the secret on its unix-socket controller, and `URLSession` cannot talk to a unix socket |
| Subscriptions in the main window, not Settings | they are the user's content with changing state (usage, expiry, failed updates); Settings holds set-once preferences |

## The app's look

| Thing | Where | Why |
| --- | --- | --- |
| Spacing, radii, fonts, colors the app picks | `DesignSystem` | every screen reads the same values |
| Shared components (`StatusBadge`, `Sparkline`) | `DesignSystem`, knowing no domain | a feature maps its types to them, so they do not rebuild on domain changes |
| Colors | code: one `NSColor(name:dynamicProvider:)` per color | `swift test` copies asset catalogs without compiling them, so renders would be wrong |
| Accent color | `AccentColor` in the app's asset catalog, empty by default | the system applies it only while the user's accent is multicolor; `.tint` would override the user |
| System fonts, spacing, `Form` | no token | a copy would drift from macOS |

## Not yet

| Idea | Why wait |
| --- | --- |
| A target per screen or endpoint | each brings a Core, a Live and their wiring in `MainApp`, and one change to the core's API touches several of them |
| A dependency injection container | the composition is one function in `MainApp` |
| Several Swift packages | versions and resources must line up; worth it only when one package builds too slowly |
| A widget target before a widget | an empty target to build and sign |
| A protocol for pure logic | a pure function is tested directly |
| A token for every system value | macOS controls already have their fonts and spacing |
