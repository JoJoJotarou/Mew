#!/usr/bin/env bash
# Writes dist/appcast-<arch>.xml for that arch's DMG. The appcast lists only
# this version: it is attached to each GitHub Release and served through
# the Releases page's latest/download/appcast-<arch>.xml (no delta updates).
#
#   scripts/release/appcast.sh <arch>
#
# EdDSA private key: SPARKLE_ED_PRIVATE_KEY (CI) or the keychain entry created by
# scripts/setup/sparkle-key.sh (account = BUNDLE_ID).

source "$(dirname "$0")/_common.sh"

use_arch "${1:-}"

releases_url="https://github.com/$GITHUB_REPOSITORY/releases"
[[ -f $DMG ]] || die "no DMG at $DMG; run scripts/release/build.sh $ARCH first"
public_key=$(sparkle_public_key)

swift package resolve >&2
sparkle_bin=.build/artifacts/sparkle/Sparkle/bin
[[ -x $sparkle_bin/generate_appcast ]] || die "Sparkle tools missing at $sparkle_bin"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/updates"
ditto "$DMG" "$tmp/updates/$(basename "$DMG")"

args=(
    --download-url-prefix "$releases_url/download/v$VERSION/"
    --full-release-notes-url "$releases_url"
    --link "$releases_url"
    -o "$ROOT/$APPCAST"
)
log "generate $APPCAST"
if [[ -n ${SPARKLE_ED_PRIVATE_KEY:-} ]]; then
    printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$sparkle_bin/generate_appcast" --ed-key-file - "${args[@]}" "$tmp/updates"
else
    "$sparkle_bin/generate_appcast" --account "$BUNDLE_ID" "${args[@]}" "$tmp/updates"
fi
xcrun swift scripts/release/verify-appcast.swift "$APPCAST" "$DMG" \
    "$releases_url/download/v$VERSION/$(basename "$DMG")" "$public_key"
echo "$APPCAST"
