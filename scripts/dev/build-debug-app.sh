#!/usr/bin/env bash
# Builds the debug .app, $DEBUG_APP. When TEAM_ID is configured (for example in the
# gitignored App/Configs/Local.xcconfig) and a matching Apple Development or Developer ID
# certificate is present in the keychain, signs inside-out with that identity so macOS
# Launch Constraints stay stable across rebuilds. Otherwise falls back to ad-hoc signing
# with Hardened Runtime + App-AdHoc.entitlements. Prints the app path on stdout.

source "$(dirname "$0")/../common.sh"

[[ $# -eq 0 ]] || die "usage: build-debug-app.sh (takes no arguments)"

# launchd starts the bundled helper again after a rebuild only when CFBundleVersion
# changes, so every local debug build stamps its UTC build timestamp.
DEBUG_BUILD_NUMBER=$(date -u +%Y%m%d%H%M%S)

# The Embed Runtime phase copies the pinned core and GEO data from .build/runtime/.
scripts/dev/fetch-runtime.sh "$(uname -m)" >/dev/null
log "xcodebuild Debug ($VERSION build $DEBUG_BUILD_NUMBER)"
xcodebuild build -quiet -project "$XCODE_PROJECT" -scheme "$XCODE_SCHEME_NAME" \
    -derivedDataPath "$DERIVED_DATA" -configuration Debug \
    -destination "platform=macOS,arch=$(uname -m)" \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$DEBUG_BUILD_NUMBER"

# Xcode appends an absolute build-dir PackageFrameworks LC_RPATH when a tool target links a
# SwiftPM product even when all symbols are statically linked. Strip it from the root helper
# before re-signing.
network_helper="$DEBUG_APP/Contents/Helpers/network-helper"
[[ -x $network_helper ]] || die "missing executable $network_helper"
rpaths=$(otool -l "$network_helper" | awk '/cmd LC_RPATH/ { seen = 1; next } seen && /path / { sub(/^[[:space:]]*path /, ""); sub(/ \(offset .*\)$/, ""); if ($0 ~ /\/PackageFrameworks$/) print; seen = 0 }')
while IFS= read -r rpath; do
    [[ -n $rpath ]] || continue
    install_name_tool -delete_rpath "$rpath" "$network_helper"
done <<<"$rpaths"

identity=""
if [[ -n ${TEAM_ID:-} ]]; then
    identity=$(find_identity 'Apple Development:')
    if [[ -z $identity ]]; then
        identity=$(find_identity 'Developer ID Application:')
    fi
fi

if [[ -n $identity ]]; then
    log "codesign Debug app with Team $TEAM_ID ($identity)"
    sign_args=(--force --sign "$identity" --options runtime)
    codesign "${sign_args[@]}" --identifier "$BUNDLE_ID.mihomo" \
        --entitlements App/Configs/Mihomo.entitlements "$DEBUG_APP/Contents/Helpers/mihomo"
    codesign "${sign_args[@]}" --identifier "$BUNDLE_ID.core-supervisor" \
        --entitlements App/Configs/Mihomo.entitlements "$DEBUG_APP/Contents/Helpers/core-supervisor"
    codesign "${sign_args[@]}" --identifier "$BUNDLE_ID.network-helper" \
        --entitlements App/Configs/Mihomo.entitlements "$network_helper"

    shopt -s nullglob
    for framework in "$DEBUG_APP"/Contents/Frameworks/*.framework; do
        for nested in "$framework"/Versions/Current/XPCServices/*.xpc \
            "$framework"/Versions/Current/Helpers/* "$framework"/Versions/Current/*.app \
            "$framework"/Versions/Current/Autoupdate; do
            if [[ -e $nested ]]; then
                codesign "${sign_args[@]}" --preserve-metadata=entitlements "$nested"
            fi
        done
        codesign "${sign_args[@]}" "$framework"
    done
    for nested in "$DEBUG_APP"/Contents/Frameworks/*.dylib; do
        if [[ -e $nested ]]; then
            codesign "${sign_args[@]}" "$nested"
        fi
    done
    shopt -u nullglob

    codesign "${sign_args[@]}" "$DEBUG_APP"
else
    codesign --force --sign - --options runtime \
        --identifier "$BUNDLE_ID.network-helper" \
        --entitlements App/Configs/Mihomo.entitlements "$network_helper"
    codesign --force --sign - --options runtime \
        --entitlements App/Configs/App-AdHoc.entitlements "$DEBUG_APP"
fi

codesign --verify --deep --strict "$DEBUG_APP"
echo "$DEBUG_APP"
