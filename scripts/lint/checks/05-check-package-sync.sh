#!/usr/bin/env bash
# Checks that Package.resolved and MACOSX_DEPLOYMENT_TARGET stay in sync between SwiftPM
# and the Xcode shell.
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

xcode_resolved="$XCODE_PROJECT/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
pins() {
    jq -S '.pins | sort_by(.identity)' "$1"
}
if ! diff -u <(pins Package.resolved) <(pins "$xcode_resolved") >&2; then
    lint_error "Package.resolved and $xcode_resolved pin different versions; copy the wanted one over the other, then run make test build"
fi

major_minor() {
    sed -E 's/^([0-9]+)$/\1.0/; s/^([0-9]+\.[0-9]+)\..*/\1/' <<<"$1"
}
package_macos=$(jq -r '.platforms[]? | select(.platformName == "macos") | .version' <<<"$PACKAGE_JSON")
if [[ -z $package_macos ]]; then
    lint_error "Package.swift lists no .macOS platform"
fi
(deployment_target >/dev/null) || status=1
while read -r xcconfig; do
    value=$(deployment_target "$xcconfig" 2>/dev/null) || continue
    if [[ $(major_minor "$value") != "$(major_minor "$package_macos")" ]]; then
        lint_error "$xcconfig sets MACOSX_DEPLOYMENT_TARGET = $value, Package.swift .macOS $package_macos; change them together"
    fi
done < <(find App -name '*.xcconfig' | sort)

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
