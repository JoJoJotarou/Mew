#!/usr/bin/env bash
# The App target's Embed Runtime build phase: copies the pinned mihomo core for the arch
# being built into Contents/Helpers/mihomo and the GEO data into Contents/Resources/Geo/,
# then signs the core with the app's identity, hardened, with Mihomo.entitlements.
# Xcode runs it with the target's build settings; it takes no arguments.
#
# User script sandboxing lets it read only App/Configs/EmbedRuntime-Inputs.xcfilelist
# and write only App/Configs/EmbedRuntime-Outputs.xcfilelist, so it does not source
# common.sh (which reads git and the repository) and never downloads:
# scripts/dev/fetch-runtime.sh fills .build/runtime/ before xcodebuild.

set -euo pipefail

die() {
    echo "error: $*" >&2
    exit 1
}

read -r -a archs <<<"$ARCHS"
[[ ${#archs[@]} -eq 1 ]] ||
    die "each build bundles one architecture's mihomo, but ARCHS is '$ARCHS'; build one arch (scripts/release/build.sh <arch>)"
arch=${archs[0]}

runtime="$SRCROOT/../.build/runtime"
core="$runtime/mihomo-$MIHOMO_VERSION/$arch/mihomo"
geo="$runtime/geo-$GEO_COMMIT"
geo_files=(geoip.metadb GeoSite.dat GeoIP.dat)
fetch_hint="run scripts/dev/fetch-runtime.sh $arch, then build again (make build and scripts/release/build.sh run it)"
[[ -x $core ]] || die "no mihomo $MIHOMO_VERSION for $arch at $core; $fetch_hint"
for name in "${geo_files[@]}"; do
    [[ -f $geo/$name ]] || die "no GEO data $name at $geo; $fetch_hint"
done

helpers="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
geo_out="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Geo"
mkdir -p "$helpers" "$geo_out" "$TEMP_DIR"
# -p keeps the publication time the core dates its GEO data by.
for name in "${geo_files[@]}"; do
    cp -p "$geo/$name" "$geo_out/$name"
done

# Signed before Xcode signs the app around it; an empty identity is ad-hoc. codesign
# writes a temporary file beside its target, and the sandbox allows writing only the
# declared outputs themselves and anything in TEMP_DIR, so it signs a copy there.
signed="$TEMP_DIR/mihomo"
cp "$core" "$signed"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --options runtime \
    --identifier "$PRODUCT_BUNDLE_IDENTIFIER.mihomo" \
    --entitlements "$SRCROOT/Configs/Mihomo.entitlements" "$signed"
[[ $(stat -f %d "$signed") == "$(stat -Lf %d "$helpers")" ]] ||
    die "cannot atomically replace mihomo across volumes; keep TEMP_DIR and TARGET_BUILD_DIR on the same volume"
mv -f "$signed" "$helpers/mihomo"
