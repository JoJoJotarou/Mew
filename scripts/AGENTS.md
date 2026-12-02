# scripts

Conventions for bash scripts behind the Makefile, CI and releases. Supplements [AGENTS.md](../AGENTS.md).

## Layout

- `common.sh`: shared core (`set -euo pipefail`, repo root, `Identity.xcconfig` exports, `die`, `log`, `say`, `version_lt`, `SWIFT_PATHS`, Xcode paths).
- `setup/`: one-time setup (`doctor.sh`, `status.sh`, `github-settings.sh`, `sparkle-key.sh`).
- `dev/`: daily loop (`lint.sh`, `lint-assets.sh`, `build-debug-app.sh`, `run.sh`, `smoke-test-app.sh`, `add-feature.sh`) + `templates/`.
- `lint/`: `_helpers.sh` + one self-contained check file per rule domain in `lint/checks/NN-check-*.sh`.
- `release/`: `_common.sh` (release paths & signing helpers) + verb-noun pipeline scripts (`run-release.sh`, `prepare.sh`, `archive-and-sign-app.sh`, `notarize.sh`, `package-dmg.sh`, `generate-appcast.sh`, `create-draft-release.sh`, `ci-keychain.sh`).

## Rules

- Start executable scripts with `#!/usr/bin/env bash`, a short purpose/args comment, and `source "$(dirname "$0")/../common.sh"` (or `_common.sh` under `release/`).
- Stay bash 3.2 and BSD-tool compatible (no associative arrays, no `mapfile`, guard empty arrays, `sed -i ''`, `perl` instead of `grep -P`, never require GNU Homebrew tools).
- Report errors with `die "<what>; <how to fix>"` (stderr), progress with `log` (stderr), and machine-readable results on stdout. Quote all expansions; pass lists as arrays.
- Never read secrets from repo files or print them.
- `make lint` runs `shellcheck --external-sources --source-path=SCRIPTDIR --severity=warning` and `actionlint` locally when installed; CI enforces both. Disable a finding only inline with `# shellcheck disable=SCxxxx # reason`.
