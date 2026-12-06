# scripts

Conventions for bash scripts behind the Makefile, CI and releases. Supplements [AGENTS.md](../AGENTS.md).

## Layout

- `common.sh`: shared core (`set -euo pipefail`, repo root, `Identity.xcconfig` and `Runtime.xcconfig` exports, `die`, `log`, `say`, `version_lt`, `SWIFT_PATHS`, Xcode paths).
- `setup/`: one-time setup (`doctor.sh`, `status.sh`, `github-settings.sh`, `sparkle-key.sh`).
- `dev/`: daily loop (`lint.sh`, `lint-assets.sh`, `build-debug-app.sh`, `run.sh`, `smoke-test-app.sh`, `add-feature.sh`) + `templates/`; the bundled runtime: `fetch-runtime.sh [arch…]` downloads and checks the pinned mihomo core and GEO data into `.build/runtime/` (run before every `xcodebuild` of the app), `embed-runtime.sh` is the App target's Embed Runtime phase that copies and signs them (Xcode runs it sandboxed, so it does not source `common.sh`).
- `lint/`: `_helpers.sh` + one self-contained check file per rule domain in `lint/checks/NN-check-*.sh`.
- `release/`: `_common.sh` (paths, signing and notarization helpers), `prepare.sh`, `build.sh <arch>`, `appcast.sh <arch>`, `publish.sh <tag>`, `ci-keychain.sh`, `verify-appcast.swift`.

## Rules

- Start executable scripts with `#!/usr/bin/env bash`, a short purpose/args comment, and `source "$(dirname "$0")/../common.sh"` (or `_common.sh` under `release/`).
- Stay bash 3.2 and BSD-tool compatible (no associative arrays, no `mapfile`, guard empty arrays, `sed -i ''`, `perl` instead of `grep -P`, never require GNU Homebrew tools).
- Report errors with `die "<what>; <how to fix>"` (stderr), progress with `log` (stderr), and machine-readable results on stdout. Quote all expansions; pass lists as arrays.
- Never read secrets from repo files or print them.
- `make lint` runs `shellcheck --external-sources --source-path=SCRIPTDIR --severity=warning` and `actionlint` locally when installed; CI enforces both. Disable a finding only inline with `# shellcheck disable=SCxxxx # reason`.
