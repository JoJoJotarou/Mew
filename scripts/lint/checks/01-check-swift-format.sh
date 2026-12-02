#!/usr/bin/env bash
# Checks Swift source formatting with `swift format lint --strict`.
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

swift format lint --strict --recursive --parallel "${SWIFT_PATHS[@]}" || status=1

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
