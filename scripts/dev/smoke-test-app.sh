#!/usr/bin/env bash
# Smoke-tests a built .app (default: the debug build): signature, Info.plist,
# package resource bundles, top-level .lproj localizations, compiled assets, the bundled
# mihomo core, its supervisor, and the privileged network helper and LaunchDaemon plist,
# then launches the app and checks it stays alive through startup.
# A missing resource bundle crashes the first render through Bundle.module.

source "$(dirname "$0")/../common.sh"

app=${1:-$DEBUG_APP}
[[ -d $app ]] || die "no app at $app; run make build first"

codesign --verify --deep --strict "$app"
plutil -lint -s "$app/Contents/Info.plist"
plist_core_version=$(plutil -extract MewCoreVersion raw "$app/Contents/Info.plist" 2>/dev/null || true)
[[ $plist_core_version == "$MIHOMO_VERSION" ]] ||
    die "$app/Contents/Info.plist MewCoreVersion is '$plist_core_version', not $MIHOMO_VERSION as App/Configs/Runtime.xcconfig pins"
package=$(swift package dump-package)
package_name=$(jq -r .name <<<"$package")
for target in $(jq -r '.targets[] | select(.type == "regular" and (.resources | length) > 0) | .name' <<<"$package"); do
    bundle="${package_name}_$target.bundle"
    [[ -d "$app/Contents/Resources/$bundle" ]] || die "$app has no $bundle"
done
# A missing icon or accent color fails nothing at runtime.
for asset in Assets.car AppIcon.icns; do
    [[ -f "$app/Contents/Resources/$asset" ]] || die "$app has no $asset"
done
# macOS per-app Language & Region settings look for top-level <locale>.lproj folders.
declared_locales=$(plutil -extract CFBundleLocalizations json -o - "$app/Contents/Info.plist" 2>/dev/null || true)
[[ -n $declared_locales ]] || die "$app/Contents/Info.plist has no CFBundleLocalizations array"
locale_count=0
while IFS= read -r locale; do
    [[ -n $locale ]] || continue
    locale_count=$((locale_count + 1))
    [[ -d "$app/Contents/Resources/$locale.lproj" ]] ||
        die "$app has no Contents/Resources/$locale.lproj; check App/Application/InfoPlist.xcstrings"
    [[ -f "$app/Contents/Resources/$locale.lproj/InfoPlist.strings" ]] ||
        die "$app has no Contents/Resources/$locale.lproj/InfoPlist.strings; check App/Application/InfoPlist.xcstrings"
done < <(jq -r '.[]' <<<"$declared_locales")
[[ $locale_count -gt 0 ]] || die "$app/Contents/Info.plist lists no CFBundleLocalizations"

# The bundled core: present, validly signed on its own, and the pinned version.
core="$app/Contents/Helpers/mihomo"
[[ -x $core ]] || die "$app has no Contents/Helpers/mihomo; see the Embed Runtime phase in the build output"
codesign --verify --strict "$core"
core_version=$("$core" -v) || die "$core -v failed"
[[ $core_version == *" $MIHOMO_VERSION "* ]] ||
    die "$core reports '$core_version', not $MIHOMO_VERSION as App/Configs/Runtime.xcconfig pins"

# The supervisor the core runs under: present, validly signed on its own, and it runs
# (without a child to run it exits 64, the usage status).
supervisor="$app/Contents/Helpers/core-supervisor"
[[ -x $supervisor ]] || die "$app has no Contents/Helpers/core-supervisor; see the core-supervisor target and the Embed Helpers phase in the build output"
codesign --verify --strict "$supervisor"
supervisor_status=0
"$supervisor" 2>/dev/null || supervisor_status=$?
[[ $supervisor_status -eq 64 ]] || die "$supervisor without arguments exits $supervisor_status, not 64 (usage)"

# The privileged network helper and its SMAppService LaunchDaemon plist: static checks only
# (never register or launch the daemon in smoke tests).
network_helper="$app/Contents/Helpers/network-helper"
[[ -x $network_helper ]] || die "$app has no Contents/Helpers/network-helper; see the network-helper target and the Embed Helpers phase in the build output"
codesign --verify --strict "$network_helper"

launch_daemon_plist="$app/Contents/Library/LaunchDaemons/$BUNDLE_ID.network-helper.plist"
[[ -f $launch_daemon_plist ]] || die "$app has no Contents/Library/LaunchDaemons/$BUNDLE_ID.network-helper.plist; see the Embed LaunchDaemons phase in the build output"
plutil -lint -s "$launch_daemon_plist"

output=$(mktemp)
# Debug smoke tests run under UI_TESTING=1 so they use mocks and never touch user data
# or live services.
if [[ $app == "$DEBUG_APP" || $app == "$ROOT/$DEBUG_APP" ]]; then
    UI_TESTING=1 "$app/Contents/MacOS/$APP_NAME" >"$output" 2>&1 &
else
    "$app/Contents/MacOS/$APP_NAME" >"$output" 2>&1 &
fi
pid=$!
# A background job ignores Ctrl-C: quit the app however this script ends.
trap 'kill "$pid" 2>/dev/null || true; rm -f "$output"' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10; do
    sleep 0.2
    if ! kill -0 "$pid" 2>/dev/null; then
        cat "$output" >&2
        die "$app exited during startup"
    fi
done
kill "$pid"
wait "$pid" 2>/dev/null || true
log "smoke ok: $app"
