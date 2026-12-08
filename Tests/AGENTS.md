# Tests

Swift Testing unit and render tests. Supplements [AGENTS.md](../AGENTS.md).

## Layout

| Path | Covers |
| --- | --- |
| `Tests/AppRootTests/` | `AppModel` startup lifecycle (`start()`), wiring and window factories |
| `Tests/Domains/<Domain>Tests/` | domain Core logic and Live services with non-trivial I/O/parsing |
| `Tests/Features/<Name>Tests/` | `<Name>ModelTests` and `<Name>ViewRenderTests` |
| `Tests/RenderSupport/` | `render(_:size:appearance:)` helper writing `.build/renders/<file>/<test>.png` |
| `Tests/DesignSystemTests/` | DESIGN.md's color rules on the palette |
| `Tests/Benchmarks/` | `CoreSession`, `ConnectionDeltaMerger`, and `TrafficRingBuffer` benchmarks (`make bench`) |
| `App/UITests/` | XCUITest for a few critical end-to-end flows (`UI_TESTING=1`, mocks only) |

## Rules

- Use Swift Testing (`@Test`, `#expect`, `try #require`); XCTest is for `App/UITests/` only.
- Keep every test process- and worktree-isolated: use unique `UserDefaults` suite names and temp directories per instance and clean both up in `deinit` so parallel agents never collide.
- Inject mocks and test clocks through `init`; never hit real network, wall clock or `Task.sleep`.
- The one exception to the network rule is the core suites: `MihomoContractTests`, `LiveMihomoClientTests` and `LiveMihomoStreamsTests` in `MihomoTests`, and `PinnedCoreProcessTests` in `RuntimeTests`. They run only when `MEW_CORE` names a core (`make test-core`, which also sets `MEW_GEO` to the pinned GEO data), start the pinned core as this user, and every proxy server and test URL in their configurations is on 127.0.0.1, so no traffic leaves the machine. `LiveMihomoClientTests` and `LiveMihomoStreamsTests` run the app's client and streams against the core, `PinnedCoreProcessTests` the app's `LiveCoreProcess`. `MihomoContractTests` reads its fixtures through `#filePath`, not bundled, and compares the structure of the controller's responses (key paths and JSON types, not values) with `Tests/Domains/MihomoTests/Fixtures/<version>/`: a REST fixture is `{"status", "body"}`, a WebSocket one the first messages. Re-record with `make test-core RECORD=1` when bumping the core in `App/Configs/Runtime.xcconfig`, and review the diff.
- `RuntimeTests` also runs real processes without the core: the `CoreSupervisor` executable SwiftPM builds beside the test bundle, with shell scripts and `/bin/sleep` standing in for the core (and in `PinnedCoreProcessTests`, one script for the supervisor). They wait on a process with a kqueue exit note, never a sleep.
- Every test target must be listed in `App.xcscheme` (checked by `make lint`).
- `swift test` does not compile asset or string catalogs; assert logic and keys, and rely on `make lint` + `make smoke` for catalog integrity.
- Render tests cover distinct visual states (light/dark, optional fixed `size:` for wrapping) and assert positive size and non-blank pixels. `.alert` and sheets need a window and do not render off-screen.
- Never `.disabled` or `withKnownIssue` without an issue link; fix flaky tests by reproducing in a loop (`for i in {1..20}; do swift test --filter <Suite> || break; done`).
- Run `make test-ui` only when asked (drives real mouse/keyboard; CI runs it on every PR).
