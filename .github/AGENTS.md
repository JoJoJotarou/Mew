# .github

Rules for GitHub Actions workflows and repository templates. Supplements [AGENTS.md](../AGENTS.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

| File | Runs |
| --- | --- |
| `workflows/ci.yml` | PRs: `make ci`, `make test-core`, `make test-ui`, per-arch ad-hoc release builds (`arm64`/`x86_64`) on `macos-26`; `shellcheck` + `actionlint` on Linux |
| `workflows/pr-title.yml` | PRs: validates Conventional Commit title (used as squash commit) |
| `workflows/release.yml` | manual `workflow_dispatch`: `prepare` computes version/notes, parallel per-arch signed/notarized `build` jobs, `publish` drafts the GitHub Release |
| `dependabot.yml` | SwiftPM security updates and weekly pinned-action bumps |

## Rules

- Pin every action to a full commit SHA with version comment (`uses: owner/action@<sha> # vX.Y.Z`).
- Read Xcode version from `.xcode-version` (never hard-code) and run macOS jobs on `macos-26` (`macos-15` runner crashes Xcode 26 on `AppIcon.icon`).
- Keep `run:` steps thin: put logic in `make` targets or `scripts/`.
- Default to `permissions: contents: read`; raise only per job. Pass secrets via `env:` and keep release secrets in the `release` environment.
- Never check out or execute PR code in a `pull_request_target` workflow.
- Validate edits with `actionlint` (via `make lint`). Never change repo settings/branch protection without user consent.
