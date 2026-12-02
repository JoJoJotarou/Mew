#!/usr/bin/env bash
# Runs every repository lint check in scripts/lint/checks/ in order.
# Caches the SwiftPM package manifest once via scripts/lint/_helpers.sh so every rule runs
# fast, and accumulates findings so one run reports every problem.

# shellcheck source=../lint/_helpers.sh
source "$(dirname "$0")/../lint/_helpers.sh"

for check_script in "$ROOT"/scripts/lint/checks/[0-9][0-9]-*.sh; do
    [[ -f $check_script ]] || continue
    # shellcheck disable=SC1090 # dynamic check discovery under scripts/lint/checks/
    source "$check_script"
done

exit "$status"
