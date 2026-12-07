#!/usr/bin/env bash
# Builds one architecture's release app, DMG and dSYM zip into dist/, removing only that
# arch's previous outputs so parallel matrix runs can share dist/. Signs and notarizes the
# app and the DMG, then checks the DMG as a user gets it.
#
#   scripts/release/build.sh <arch>
#
# Prints the DMG and dSYM zip paths on stdout, one per line.

source "$(dirname "$0")/_common.sh"

use_arch "${1:-}"

public_key=$(sparkle_public_key)
[[ -n ${GITHUB_REPOSITORY:-} && -n $public_key ]] ||
    die "release builds need GITHUB_REPOSITORY in App/Configs/Identity.xcconfig and SUPublicEDKey in App/Configs/Info.plist; run make sparkle-key and commit App/Configs/Info.plist"

# The build number counts commits, and a shallow clone has only the last few: the
# release would get a lower number than the one before, and Sparkle would not offer it.
[[ $(git rev-parse --is-shallow-repository) == false ]] ||
    die "this clone is shallow, so the build number would go back; run git fetch --unshallow"

mkdir -p "$(dirname "$APP")" "$(dirname "$DMG")"
rm -rf "$(dirname "$APP")" "$DMG" "$APPCAST" "$DSYM_ZIP"

# The Embed Runtime phase copies this arch's pinned core and the GEO data from .build/runtime/.
scripts/dev/fetch-runtime.sh "$ARCH" >/dev/null
log "xcodebuild archive Release $ARCH ($VERSION build $BUILD_NUMBER)"
rm -rf "$ARCHIVE"
xcodebuild archive -quiet -project "$XCODE_PROJECT" -scheme "$XCODE_SCHEME_NAME" \
    -derivedDataPath "$DERIVED_DATA" -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
    ARCHS="$ARCH" ONLY_ACTIVE_ARCH=NO APPCAST_ARCH="$ARCH" \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" >&2

archive_app="$ARCHIVE/Products/Applications/$APP_NAME.app"
[[ -d $archive_app ]] || die "no app at $archive_app; inspect the xcodebuild output above"

# SUFeedURL comes from Info.plist at build time; a mismatch here would ship an app that
# checks the wrong appcast. Never patch the built plist: it is already code-signed.
feed_url="https://github.com/$GITHUB_REPOSITORY/releases/latest/download/appcast-$ARCH.xml"
built_feed=$(plutil -extract SUFeedURL raw "$archive_app/Contents/Info.plist") ||
    die "no SUFeedURL in $archive_app/Contents/Info.plist"
[[ $built_feed == "$feed_url" ]] ||
    die "$archive_app has SUFeedURL $built_feed, not $feed_url; fix APPCAST_ARCH in App/Configs/App.xcconfig"

tmp=$(mktemp -d)
mount=""
# detach_dmg: unmounts $mount. The app just smoke-tested from it can hold it busy for a
# moment (seen on CI under Rosetta), so retry before forcing.
detach_dmg() {
    for _ in 1 2 3 4 5; do
        hdiutil detach -quiet "$mount" 2>/dev/null && mount="" && return 0
        sleep 2
    done
    hdiutil detach -force "$mount" >/dev/null && mount=""
}
cleanup() {
    # rm -rf into a still-mounted read-only image only buries the real error.
    if [[ -n $mount ]] && ! detach_dmg; then
        echo "error: cannot detach $mount; left $tmp in place" >&2
        return
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT

entitlements="$tmp/app.entitlements"
codesign -d --entitlements - --xml "$archive_app" >"$entitlements"

identity=$(signing_identity)
sign_args=(--force --sign "$identity")
# Hardened runtime exists for notarization. Its library validation needs a Team ID,
# which ad-hoc code lacks, so an ad-hoc app would refuse its own Sparkle.framework.
if [[ $identity != "-" ]]; then
    sign_args+=(--options runtime --timestamp)
fi

ditto "$archive_app" "$APP"

# ARCHS narrows the app's own binaries, but Xcode copies Sparkle's prebuilt xcframework
# binaries as fat files. Thin every Mach-O that still lists more than $ARCH.
log "thin $APP to $ARCH"
while IFS= read -r -d '' file; do
    archs=$(lipo -archs "$file" 2>/dev/null || true)
    [[ -n $archs ]] || continue
    [[ $archs == "$ARCH" ]] && continue
    lipo -thin "$ARCH" "$file" -output "$tmp/thin"
    chmod "$(stat -f %Lp "$file")" "$tmp/thin"
    cp "$tmp/thin" "$file"
done < <(find "$APP" -type f -print0)

log "codesign $APP (identity: $identity)"
# Inside out, no --deep: nested code keeps its own entitlements. A bundle without the
# frameworks, XPC services, plug-ins or helpers below just signs the app itself.
shopt -s nullglob
for framework in "$APP"/Contents/Frameworks/*.framework; do
    for nested in "$framework"/Versions/Current/XPCServices/*.xpc \
        "$framework"/Versions/Current/Helpers/* "$framework"/Versions/Current/*.app \
        "$framework"/Versions/Current/Autoupdate; do
        if [[ -e $nested ]]; then
            codesign "${sign_args[@]}" --preserve-metadata=entitlements "$nested"
        fi
    done
    codesign "${sign_args[@]}" "$framework"
done
for nested in "$APP"/Contents/Frameworks/*.dylib; do
    if [[ -e $nested ]]; then
        codesign "${sign_args[@]}" "$nested"
    fi
done
for nested in "$APP"/Contents/PlugIns/*.appex "$APP"/Contents/Library/LoginItems/*.app; do
    if [[ -e $nested ]]; then
        codesign "${sign_args[@]}" --preserve-metadata=entitlements "$nested"
    fi
done
# Helpers (the mihomo core) run hardened even ad-hoc: they load no framework that library
# validation would refuse.
for nested in "$APP"/Contents/Helpers/*; do
    codesign "${sign_args[@]}" --options runtime --preserve-metadata=identifier,entitlements "$nested"
done
shopt -u nullglob
# An app without entitlements gets an empty file, and codesign crashes on one.
if [[ -s $entitlements ]]; then
    codesign "${sign_args[@]}" --entitlements "$entitlements" "$APP"
else
    codesign "${sign_args[@]}" "$APP"
fi
codesign --verify --deep --strict "$APP"

scripts/dev/smoke-test-app.sh "$APP"
notarize "$APP"

# create_dmg <app> <dmg>: the image itself, before signing and notarization. It stages the
# app under $tmp, which the trap above removes. A designed window replaces this function
# alone (the macos-dmg-window skill uses dmgbuild).
create_dmg() {
    local app=$1 dmg=$2
    mkdir -p "$(dirname "$dmg")"
    rm -f "$dmg"
    log "package $dmg"
    ditto "$app" "$tmp/stage/$(basename "$app")"
    ln -s /Applications "$tmp/stage/Applications"
    # hdiutil create has failed once on a CI runner and passed on the rerun, so it gets three
    # tries. All its output goes to stderr: some errors, such as an unreadable file in the
    # stage, come on stdout.
    local attempt
    for attempt in 1 2 3; do
        hdiutil create -volname "$APP_DISPLAY_NAME" -srcfolder "$tmp/stage" -format UDZO "$dmg" >&2 && return 0
        rm -f "$dmg"
        log "hdiutil create failed (try $attempt of 3)"
        [[ $attempt == 3 ]] || sleep 5
    done
    die "cannot create $dmg; see hdiutil's errors above, then run: hdiutil info"
}

create_dmg "$APP" "$DMG"
if [[ $identity != "-" ]]; then
    codesign --force --timestamp --sign "$identity" "$DMG"
fi
notarize "$DMG"

# Packaging can break the app inside while $APP stays valid: a Finder flag on the bundle,
# for one, fails codesign --strict inside the DMG. So check the DMG as a user gets it:
# mounted read-only, with its Applications link, and the app inside smoke-tested.
mount_dir=$tmp/mnt
mkdir -p "$mount_dir"
# Not -quiet: it closes stderr as well, so a failed attach would say nothing. The device
# table goes to /dev/null instead, keeping stdout for the paths printed at the end.
hdiutil attach -nobrowse -readonly -noverify -mountpoint "$mount_dir" "$DMG" >/dev/null ||
    die "cannot attach $DMG; see hdiutil's error above, then run: hdiutil info"
# Set only once mounted, so cleanup never tries to detach an image that never attached.
mount=$mount_dir
[[ $(readlink "$mount/Applications") == /Applications ]] || die "$DMG has no Applications link"
mounted_app="$mount/$APP_NAME.app"
scripts/dev/smoke-test-app.sh "$mounted_app"
if [[ -n ${TEAM_ID:-} ]]; then
    spctl --assess --type open --context context:primary-signature -v "$DMG"
    spctl --assess --type execute -v "$mounted_app"
fi
detach_dmg || die "cannot detach $mount after checking $DMG; run: hdiutil info"
log "dmg ok: $DMG"

log "archive dSYM for $ARCH"
ditto -c -k --keepParent "$ARCHIVE/dSYMs/$APP_NAME.app.dSYM" "$DSYM_ZIP"

printf '%s\n%s\n' "$DMG" "$DSYM_ZIP"
