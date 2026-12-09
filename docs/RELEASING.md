# Releasing

How to ship a version of the app, for the person who runs a release and accepts the
build. No code reading needed; every command runs from the repository root.

A **release** is two DMGs on the GitHub Releases page, one for Apple silicon (`arm64`) and
one for Intel (`x86_64`), plus an update feed, the **appcast**, that installed copies read for
their architecture. A **draft** release is one only you can see: it has no tag yet, the
Releases page still shows the previous version, and nobody is offered the update until you
publish it.

## How a release runs

| Step | Who | Does what | What to check |
| --- | --- | --- | --- |
| 1 | you or your agent | writes the PR title, such as `feat: …` or `fix: …` | you understand the title, since users read it as a line of the notes; it follows Conventional Commits ([CONTRIBUTING](../.github/CONTRIBUTING.md)), and its type decides whether it ships ([Versions](#versions)) |
| 2 | you | merges the PR; its title becomes the commit on `main` | all five required checks are green |
| 3 | you | Actions → **Release** → **Run workflow**, branch `main`, `version` empty | or from a terminal: `gh workflow run release.yml` |
| 4 | CI | `prepare` picks the version and notes and runs lint and tests; a `build` matrix builds, signs, notarizes and packages both arches in parallel on two runners; `publish` collects both and runs `scripts/release/publish.sh <tag>` to write `SHA256SUMS` and create the draft with both DMGs, both appcasts and both dSYM zips | the run is green, and its summary links the draft |
| 5 | you | downloads both DMGs from the draft's assets and accepts them | the checklist below passes |
| 6 | you | clicks **Publish release** | the tag `vX.Y.Z` appears, and installed copies are offered the update |

`make release` builds both arches locally, one after the other, into `dist/`, running
`scripts/release/build.sh <arch>` and `scripts/release/appcast.sh <arch>` for each; it does
not write `SHA256SUMS`.

A **rejected draft** — a bug found in step 5, or notes you would rather not ship — is
fixed by a `fix:` PR and another run: the new run deletes the draft, builds the same
version number again and leaves a new draft. A draft has no tag, so nothing blocks it.

A run with only `refactor:`, `chore:`, `docs:`, `ci:` and similar commits since the last
release fails in `prepare` with "nothing to release since vX.Y.Z". Nothing is wrong:
those commits ship nothing, so wait until a `feat`, `fix`, `perf` or `revert` is on `main`.

## Versions

The next version comes from the Conventional Commit titles since the last release:

| Commits since the last release | Version |
| --- | --- |
| a `feat` | minor: 1.4.2 → 1.5.0 |
| a `fix`, `perf` or `revert` | patch: 1.4.2 → 1.4.3 |
| a breaking change, below 1.0 | minor: 0.4.2 → 0.5.0 |
| only `refactor`, `docs`, `chore`, `ci`, `test`, … | nothing; the run stops |
| none yet, the first release | `0.1.0` |

The `version` input in step 3 takes an `X.Y.Z` you type and overrides that number: leave
it empty unless you mean a specific release, and it has to be higher than the last one
and not a tag that exists already.

`CFBundleVersion` is the number of commits on `main`, and that is what Sparkle compares:
it only grows, so an installed copy always sees a newer build. Dependabot opens security
updates as `fix(deps)`, which ship with the next release.

The Releases page is the changelog: each release's notes are its section, and there is no
`CHANGELOG.md` to edit. The notes list the titles under Breaking Changes, Features, Bug Fixes,
Performance, Reverts and Refactoring. A `refactor` ships nothing by itself, but its title
waits for the next release's notes, so the draft says where the code was restructured and
what to try again; the other types stay out. Below the titles, every release's notes say
which DMG to download for which Mac.

## Before the first release

Once per app. `make status` says what is left: a `todo releases` line names the missing
step, and `ok releases` means the first release can run.

1. **`make github-settings`** creates the GitHub environment `release` and limits it to
   protected branches, so only a `build` job from `main` can read its secrets; `prepare` does
   not use the environment. Run it again now to set the required checks: **Validate PR title**,
   **Lint, test, build**, **Lint scripts and workflows**, **Release build (arm64)** and
   **Release build (x86_64)**.
2. **`make sparkle-key`** creates the Sparkle key — the key that signs every update, so an
   installed copy accepts an update from this app alone — in your login keychain, and
   writes its public half to `SUPublicEDKey` in `App/Configs/Info.plist`. Commit that file.
3. **Export the private half** to a file. `<bundle id>` is `BUNDLE_ID` in
   `App/Configs/Identity.xcconfig`; `make sparkle-key` prints this command with it filled
   in:

   ```bash
   ./.build/artifacts/sparkle/Sparkle/bin/generate_keys --account <bundle id> -x sparkle-private-key
   ```

4. **Back that file up offline**, in a password manager or on a USB drive, before you go
   on. The copy you give GitHub is no backup: a secret can be written, never read back or
   downloaded.
5. **Store it as the secret** `SPARKLE_ED_PRIVATE_KEY` in the `release` environment, then
   delete the file; the key stays in your login keychain and in the offline backup:

   ```bash
   gh secret set SPARKLE_ED_PRIVATE_KEY --env release < sparkle-private-key
   rm sparkle-private-key
   ```

6. **On a new Mac**, restore the backup; never create a new key there, because a new key
   is a different app to Sparkle and installed copies would reject every update.
   `make sparkle-key` refuses when `App/Configs/Info.plist` already has a key this Mac
   does not hold, and points at `RESTORE`:

   ```bash
   make sparkle-key RESTORE=<file>
   ```

### Ad-hoc or Developer ID

Ad-hoc builds are free and the default (`TEAM_ID` empty in `App/Configs/Identity.xcconfig`):

- `scripts/release/build.sh` signs with `-`, skips Apple notarization/stapling, and skips
  `spctl --assess`.
- All executables in `Contents/Helpers/` (`mihomo`, `core-supervisor`, `network-helper`,
  and any additional helpers) still receive `--options runtime` (none load third-party
  frameworks), while `Sparkle.framework` and `Mew.app` receive ad-hoc `-` signatures
  without `--options runtime` so library validation does not reject `Sparkle.framework`
  without a Team ID.
- On first launch macOS refuses the app, and the release notes tell the user to click
  **Open Anyway** in System Settings → Privacy & Security; to use System Proxy or TUN mode,
  users also approve the bundled helper in System Settings → General → Login Items (macOS
  14) or Login Items & Extensions (macOS 15+). A permission grant can also be asked again
  after an update.

With an Apple Developer Program membership, set `TEAM_ID` in
`App/Configs/Identity.xcconfig` and store these five secrets in the `release`
environment; the build matrix signs every binary, helper, framework, and outer `Mew.app`
with the Developer ID (`--options runtime --timestamp`), signs the DMG with the Developer
ID (`--timestamp`), notarizes and staples both `Mew.app` and the DMG via
`xcrun notarytool` + `xcrun stapler`, and checks Gatekeeper acceptance with
`spctl --assess`.

| Secret | Holds |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | your Developer ID Application certificate and its key, as a base64 `.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | the password that `.p12` was exported with |
| `NOTARY_API_KEY_P8_BASE64` | your App Store Connect API key, as a base64 `.p8` |
| `NOTARY_API_KEY_ID` | that key's ID |
| `NOTARY_API_ISSUER_ID` | your App Store Connect issuer ID |

### Inside-out signing order and verification

`scripts/release/build.sh <arch>` always signs strictly **inside out** and never passes
`--deep` to `codesign` (which would overwrite nested per-binary entitlements):

1. **Inner runtime binaries:** `Contents/Helpers/mihomo` and
   `Contents/Helpers/core-supervisor` (preserving `App/Configs/Mihomo.entitlements`,
   explicit bundle identifiers, and `--options runtime`).
2. **Privileged helper executable:** `Contents/Helpers/network-helper` (checked present
   and executable; signed with `--options runtime` on both ad-hoc and Developer ID builds,
   plus `--timestamp` under Developer ID, matching `App/Configs/NetworkHelper.xcconfig`),
   followed by any remaining executables under `Contents/Helpers/`.
3. **Embedded frameworks & nested bundles:** `Contents/Frameworks/Sparkle.framework`
   (`XPCServices/*.xpc`, `Helpers/*`, `*.app`, `Autoupdate`, then the framework itself),
   `*.dylib`, plugins, and login items.
4. **Outer bundle last:** `Mew.app` (preserving extracted app entitlements when non-empty).

After signing (and again on the mounted DMG via `scripts/dev/smoke-test-app.sh`), the
build verifies:

- `Contents/Helpers/network-helper` exists, is executable, and passes `codesign --verify --strict`
- `Contents/Library/LaunchDaemons/io.github.jojojotarou.mew.network-helper.plist` exists and
  passes `plutil -lint`
- `Mew.app` passes `codesign --verify --deep --strict --verbose=2` (`--deep` is used for
  verification only, never for signing)

## Accepting the draft

Do this on the draft, before you publish: publishing ships it to everyone.

1. Download both DMGs from the draft's assets on the Releases page (the run's summary links
   the draft). Test `arm64` on Apple silicon and `x86_64` under Rosetta. The notes end with
   a download line telling users to pick `arm64` for Apple silicon and `x86_64` for Intel:
   the Intel DMG on Apple silicon runs under Rosetta, slower and with Intel updates, while
   `arm64` on Intel does not launch.
2. For each app, copy it to a clean spot, `/Applications` or a fresh folder, and launch it.
   An ad-hoc build needs **Open Anyway** the first time (System Settings → Privacy &
   Security).
3. Verify code signing and helper packaging on the copied bundle:
   `codesign --verify --deep --strict --verbose=2 /Applications/Mew.app`,
   `codesign --verify --strict /Applications/Mew.app/Contents/Helpers/network-helper`, and
   `plutil -lint /Applications/Mew.app/Contents/Library/LaunchDaemons/io.github.jojojotarou.mew.network-helper.plist`.
4. Open each app's Settings: the window opens, and **Check for Updates…** in it answers.
   If testing System Proxy or TUN mode, approve Mew's background helper in System Settings
   → General → Login Items (macOS 14) or Login Items & Extensions (macOS 15+).
5. Walk every line of the release notes: each change works as it says it does, and what
   a Refactoring line touched still works as before.
6. Quit and launch each once more; nothing is asked a second time.
7. Click **Publish release**: it creates the tag `vX.Y.Z` at the built commit, and the
   release becomes the latest one.

Then test the update itself for each architecture: install the previous version, open it, and
**Check for Updates…** in Settings offers the new one and installs it in place.

## When something goes wrong

| What you see | What to do |
| --- | --- |
| the `build` job reports a missing secret or key | the message names what is missing; add it ([before the first release](#before-the-first-release)) |
| the run fails anywhere else | fix what it names, then **Re-run failed jobs**: an outside cause (network, runner, notary service) clears up, and a rerun replaces the draft |
| either DMG fails the checklist | merge a `fix:` PR and run the workflow again |
| a published release is broken | mark the previous release **Latest**, then ship a `fix:` |

Marking the previous release **Latest** (edit the release, then **Set as the latest
release**) makes `releases/latest/download/appcast-arm64.xml` and
`releases/latest/download/appcast-x86_64.xml` serve the previous appcasts, so Sparkle stops
offering the broken update until the fix is out. A published tag never moves or goes away:
installed copies and links point at it.

## Symbolicating crashes

Each release carries one dSYM zip per arch, `<App>-X.Y.Z-arm64.dSYM.zip` and
`<App>-X.Y.Z-x86_64.dSYM.zip`; the run keeps them as `dsym-v<version>-arm64` and
`dsym-v<version>-x86_64` for 90 days. Use the dSYM for the package the crash came from;
a crash report lists addresses and the dSYM turns them back into function names:

```bash
atos -o <App>.app.dSYM/Contents/Resources/DWARF/<App> -l <load address> <address>
```

`<App>` is the app's name, `APP_NAME` in `App/Configs/Identity.xcconfig`. On an
open-source repository the dSYMs can stay public; for a closed-source app, remove them from
the assets `scripts/release/publish.sh <tag>` uploads and read the artifacts instead.

## Beta channel

Not wired: a beta needs appcast channels of its own, as
[Sparkle's channels](https://sparkle-project.org/documentation/publishing/#channels)
describes, and the template ships the stable feeds alone.
