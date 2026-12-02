#!/usr/bin/env bash
# Checks Xcode project hygiene: empty buildSettings in project.pbxproj, all package test
# targets registered in App.xcscheme, and valid APP_CATEGORY shape.
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

[[ -f $XCODE_SCHEME ]] || die "check-xcode-hygiene: no $XCODE_SCHEME"
listed=$(grep -B5 'ReferencedContainer = "container:\.\."' "$XCODE_SCHEME" |
    sed -nE 's/.*BlueprintIdentifier = "([^"]+)".*/\1/p' | sort -u)
declared=$(jq -r '.targets[] | select(.type == "test") | .name' <<<"$PACKAGE_JSON" | sort -u)
while read -r target; do
    [[ -n $target ]] || continue
    lint_error "$target is not in the Test action of $XCODE_SCHEME; add a TestableReference so ⌘U and xcodebuild test run it"
done < <(comm -23 <(printf '%s\n' "$declared") <(printf '%s\n' "$listed"))

if [[ ! $APP_CATEGORY =~ ^public\.app-category\.[a-z0-9-]+$ ]]; then
    lint_error "App/Configs/Identity.xcconfig: APP_CATEGORY is '$APP_CATEGORY', not public.app-category.<name>"
fi

hits=$(awk '/buildSettings = \{/ { inside = 1; next }
    inside && /^[[:space:]]*\};/ { inside = 0; next }
    inside { print FILENAME ":" FNR ":" $0 }' "$XCODE_PROJECT/project.pbxproj")
if [[ -n $hits ]]; then
    echo "$hits" >&2
    lint_error "$XCODE_PROJECT/project.pbxproj has build settings; move them to App/Configs/*.xcconfig"
fi

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
