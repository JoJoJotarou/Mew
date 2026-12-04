#!/usr/bin/env bash
# Downloads the pinned public-domain world-map sources and Cloudflare's list of data
# centres, each into its own new, empty temp directory, then runs
# scripts/dev/generate-world-map.swift to write the MenuBar feature's resources:
# Sources/Features/MenuBar/Resources/world-land.bin and places.json.
# usage: scripts/dev/generate-world-map.sh

source "$(dirname "$0")/../common.sh"

NATURAL_EARTH_TAG=v5.1.2
NATURAL_EARTH_URL="https://raw.githubusercontent.com/nvkelso/natural-earth-vector/$NATURAL_EARTH_TAG/geojson"
AIRPORTS_URL=https://davidmegginson.github.io/ourairports-data/airports.csv
# Cloudflare's status page lists every data centre as "City, Country - (IATA)". Only the
# codes are used; speed.cloudflare.com/locations refuses non-browser clients.
COLOS_URL=https://www.cloudflarestatus.com/api/v2/components.json
OUTPUT=Sources/Features/MenuBar/Resources

work=$(mktemp -d "${TMPDIR:-/tmp}/mew-world-map.XXXXXX")
trap 'rm -rf "$work"' EXIT

# Downloads are untrusted data: each lands in a directory of its own, new and empty, and
# only the generator parses it. Nothing here executes what it fetched.
download() {
    local url=$1 directory=$2 file=$3
    mkdir "$work/$directory"
    log "Downloading $url"
    curl -fsSL --retry 3 --max-time 300 -o "$work/$directory/$file" "$url" ||
        die "cannot download $url"
    [[ -s $work/$directory/$file ]] || die "$url came back empty"
}

download "$NATURAL_EARTH_URL/ne_50m_land.geojson" land ne_50m_land.geojson
download "$NATURAL_EARTH_URL/ne_50m_admin_0_countries.geojson" countries ne_50m_admin_0_countries.geojson
download "$AIRPORTS_URL" airports airports.csv
download "$COLOS_URL" colos components.json

mkdir -p "$OUTPUT"
swift scripts/dev/generate-world-map.swift "$work" "$OUTPUT" || die "the world-map generator failed"

log "Wrote $OUTPUT/world-land.bin and $OUTPUT/places.json"
