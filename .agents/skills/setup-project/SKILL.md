---
name: setup-project
description: Turn this template into the user's own macOS app - name, bundle id, repository, README, license - then push and protect main, and delete this skill. Use when the user asks to initialize, set up, create or rename the app, or asks for any app work while the app is still named after the template.
---

# Set up the project

Turns this template into the user's own app once via `scripts/init.sh` (modularized under `scripts/steps/`), then deletes this skill.

## When to use / skip

- **Use** when `make status` shows `project: todo` and the user wants app work, or to rename before the first `vX.Y.Z` release tag.
- **Skip** when modifying the template itself, or after a `vX.Y.Z` tag exists.

## Steps

1. **Preflight (read-only)**:
   ```bash
   .agents/skills/setup-project/scripts/init.sh
   ```
   Reports any tool/repo issues and prints derived defaults (`name`, `bundle-id`, `repo`, `docs`).

2. **Ask once**:
   - Confirm permanent-after-release values: `name` and `bundle-id` (re-confirm `bundle-id` if `name` changes).
   - Confirm changeable defaults: `repo` and `docs` (`en` keeps English docs only, `zh` keeps Chinese docs only, `both` keeps bilingual docs, `none` removes template docs; default `en`).
   - Mention unchanged defaults: `TEAM_ID`, `APP_CATEGORY` (`developer-tools`), and `CFBundleLocalizations` (`en`, `zh-Hans`).

3. **Dry run & consent**:
   ```bash
   .agents/skills/setup-project/scripts/init.sh --dry-run --name <Name> --docs <en|zh|both|none> [options]
   ```
   Show the `would …` plan and wait for approval.

4. **Apply**:
   ```bash
   .agents/skills/setup-project/scripts/init.sh --name <Name> --docs <en|zh|both|none> [options]
   ```
   Idempotent on resume. If it fails, stop and show the output; do not hand-edit files it owns.

5. **Verify & commit**:
   Run `make setup && make ci`, show `git diff HEAD --stat`, then commit:
   ```bash
   git add -A && git commit -m "chore: initialize <Name> from template"
   ```

6. **Push & protect (with consent)**:
   Ask before `git push origin main`, then ask before `make github-settings` (note that `main` will require PRs, admins included). Tell the user to run `make status` for the next step.

## Never

- Hand-edit files `init.sh` owns or bypass checks; run `git reset --hard`/`git clean` without consent; set up Apple accounts/secrets; push without consent; or run this on the template repository itself.
