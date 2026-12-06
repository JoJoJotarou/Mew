#!/usr/bin/env bash
# Downloads the runtime pinned in App/Configs/Runtime.xcconfig into .build/runtime/, the
# cache the App target's Embed Runtime phase copies from: the mihomo core for each arch
# given (default: this Mac's) and the GEO data. A cached file whose SHA256 matches is
# kept; a download that does not match is an error. The build phase only copies, as user
# script sandboxing limits it to the files it declares, so the scripts that run
# xcodebuild on the app run this first.
#
#   scripts/dev/fetch-runtime.sh [arm64|x86_64 ...]
#
# Prints each core's path on stdout.

source "$(dirname "$0")/../common.sh"

RUNTIME_DIR=.build/runtime

sha256_of() {
    shasum -a 256 "$1" | awk '{ print $1 }'
}

# fetch <url> <file> <sha256>: leaves the file at <file> with that SHA256.
fetch() {
    local url=$1 file=$2 digest=$3 actual
    if [[ -f $file && $(sha256_of "$file") == "$digest" ]]; then
        return
    fi
    log "download $url"
    mkdir -p "$(dirname "$file")"
    curl --fail --location --proto '=https' --tlsv1.2 --retry 2 --silent --show-error \
        --connect-timeout 30 --max-time 600 --output "$file.download" "$url" || {
        rm -f "$file.download"
        die "cannot download $url; check the network and run scripts/dev/fetch-runtime.sh again"
    }
    actual=$(sha256_of "$file.download")
    if [[ $actual != "$digest" ]]; then
        rm -f "$file.download"
        die "$url has SHA256 $actual, not $digest as App/Configs/Runtime.xcconfig pins; check the pin before changing it"
    fi
    mv "$file.download" "$file"
}

archs=("$@")
[[ ${#archs[@]} -gt 0 ]] || archs=("$(uname -m)")
for arch in "${archs[@]}"; do
    case $arch in
        arm64) asset_arch=arm64 digest=$MIHOMO_SHA256_ARM64 ;;
        # amd64-v1: App/Configs/Runtime.xcconfig says why.
        x86_64) asset_arch=amd64-v1 digest=$MIHOMO_SHA256_X86_64 ;;
        *) die "no mihomo build for arch $arch; use arm64 or x86_64" ;;
    esac
    dir="$RUNTIME_DIR/mihomo-$MIHOMO_VERSION/$arch"
    fetch "https://github.com/MetaCubeX/mihomo/releases/download/$MIHOMO_VERSION/mihomo-darwin-$asset_arch-$MIHOMO_VERSION.gz" \
        "$dir/mihomo.gz" "$digest"
    gzip -dc "$dir/mihomo.gz" >"$dir/mihomo.unpacked"
    chmod 755 "$dir/mihomo.unpacked"
    # An unchanged core keeps its modification time, so Xcode skips the Embed Runtime phase.
    if cmp -s "$dir/mihomo.unpacked" "$dir/mihomo"; then
        rm "$dir/mihomo.unpacked"
    else
        mv "$dir/mihomo.unpacked" "$dir/mihomo"
    fi
    echo "$ROOT/$dir/mihomo"
done

geo_dir="$RUNTIME_DIR/geo-$GEO_COMMIT"
stamp=$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$GEO_PUBLISHED" +%Y%m%d%H%M.%S) ||
    die "GEO_PUBLISHED in App/Configs/Runtime.xcconfig is '$GEO_PUBLISHED', not YYYY-MM-DDThh:mm:ssZ"
# fetch_geo <file in meta-rules-dat> <name mihomo reads> <sha256>
fetch_geo() {
    fetch "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/$GEO_COMMIT/$1" "$geo_dir/$2" "$3"
    TZ=UTC touch -t "$stamp" "$geo_dir/$2"
}
fetch_geo geoip.metadb geoip.metadb "$GEO_SHA256_GEOIP_METADB"
fetch_geo geosite.dat GeoSite.dat "$GEO_SHA256_GEOSITE_DAT"
fetch_geo geoip.dat GeoIP.dat "$GEO_SHA256_GEOIP_DAT"
