# AGENTS.md

A macOS SwiftUI app. All code lives in the root Swift package (`Package.swift`, `Sources/`,
`Tests/`); `App/App.xcodeproj` is a thin Xcode shell that builds, signs and packages it, and
`scripts/` automates dev, lint and release. `<App>` is `APP_NAME` in `App/Configs/Identity.xcconfig`.

## Commands

| Command | Purpose |
| --- | --- |
| `make test` | unit and render tests (seconds); supports `FILTER=<regex>` |
| `make bench` | `CoreSession` and traffic-logic benchmarks (`MEW_BENCH=1`, not in `make ci`) |
| `make test-core` | contract tests against the pinned mihomo core (not in `make ci`); `RECORD=1` re-records the fixtures |
| `make lint` | all checks in [scripts/lint/checks/](scripts/lint/checks/) (format, APIs, layers, localization, docs/skills, shellcheck/actionlint) |
| `make ci` | definition of done before finishing a task (`lint`, `test`, `lint-assets`, `build`, `smoke`) |
| `make run` | build and launch debug app with logs in terminal |
| `make fmt` | format Swift sources |
| `make feature NAME=<Area> CORES="..."` | scaffold a `<Name>Feature` target, tests, strings and scheme entry |
| `make test-ui` | XCUITests; run only when asked (takes over mouse/keyboard; CI runs on every PR) |

## Toolchain

Xcode 26.2 (`.xcode-version`; CI uses `macos-26`), Swift 6.2, macOS 14 target, warnings as errors.
Never use Swift 6.3+ or Xcode 27 features; raise `swift-tools-version` only via [docs/TOOLCHAIN.md](docs/TOOLCHAIN.md).

## Hard rules

- Never push, merge, tag, release or change GitHub settings without the user's consent.
- Never skip git hooks (`--no-verify`, `LEFTHOOK=0`) or silence warnings; fix root causes.
- Never delete, loosen or skip tests to turn them green; fix the code.
- Never add third-party packages (the exceptions: Sparkle, Yams for the config composer used only by `Profiles` and its tests `ProfilesTests`, and KeyboardShortcuts in `SettingsFeature` and `AppRoot`), DI containers, SwiftLint, Tuist or XcodeGen without consent.
- Never commit certificates, `.p12`/`.p8` files or Sparkle private keys, or regenerate a shipped app's Sparkle key.
- Commits follow Conventional Commits ([.github/CONTRIBUTING.md](.github/CONTRIBUTING.md)); one PR does one thing with `make ci` green.

## Read before editing a directory

| Directory | Guide |
| --- | --- |
| `Sources/` | [Sources/AGENTS.md](Sources/AGENTS.md) |
| `Tests/` | [Tests/AGENTS.md](Tests/AGENTS.md) |
| `App/` | [App/AGENTS.md](App/AGENTS.md) |
| `scripts/` | [scripts/AGENTS.md](scripts/AGENTS.md) |
| `.github/` | [.github/AGENTS.md](.github/AGENTS.md) |

Before building or changing anything users see, read [DESIGN.md](DESIGN.md).

Human docs: [README.md](README.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md), [docs/TOOLCHAIN.md](docs/TOOLCHAIN.md), [docs/RELEASING.md](docs/RELEASING.md). `docs/zh/` mirrors `docs/` for Chinese readers; edit `docs/` first and skip `docs/zh/` during code searches.
