#!/usr/bin/env bash
# Runs shellcheck on all shell scripts and actionlint on GitHub workflows when installed
# locally (GitHub CI always runs both in the Linux scripts job).
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

if command -v shellcheck >/dev/null 2>&1; then
    sh_files=()
    while IFS= read -r -d '' f; do
        [[ -f $f ]] && sh_files+=("$f")
    done < <(git ls-files -z --cached --others --exclude-standard -- '*.sh')
    if [[ ${#sh_files[@]} -gt 0 ]]; then
        shellcheck --external-sources --source-path=SCRIPTDIR --severity=warning "${sh_files[@]}" || status=1
    fi
else
    log "shellcheck not installed locally (CI runs it); install with: brew install shellcheck"
fi

if command -v actionlint >/dev/null 2>&1; then
    actionlint || status=1
else
    log "actionlint not installed locally (CI runs it); install with: brew install actionlint"
fi

# Standalone Swift scripts outside Package.swift are not built by `make test` or `make build`.
swift format lint --strict scripts/release/verify-appcast.swift || status=1
xcrun swiftc -typecheck scripts/release/verify-appcast.swift || status=1

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
