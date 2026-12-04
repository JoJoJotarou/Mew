#!/usr/bin/env bash
# Times the menu-bar panel's flyout lists (open, scroll, test all, hover) on the real
# windows with the stress scenario: builds the debug app and runs it with MEW_BENCH=1
# (mocks only, no status item; see Sources/AppRoot/MenuBar/PanelBenchmark.swift). The
# panel shows for a few minutes; it never takes the mouse or keyboard. Prints the table
# on stdout and writes the JSON to .build/bench/panel-<time>.json.
#
# `bench-panel.sh swap [look,...]` films a flyout swap instead (MEW_BENCH=swap; see
# Sources/AppRoot/MenuBar/FlyoutSwapCapture.swift): every frame over the flyouts, over
# black, gray and white backdrops, about a minute a look. Looks: gradient-light,
# frosted-light, gradient-dark, frosted-dark (default all). Needs screen recording for the
# terminal. Prints brightness, coverage and verdicts on stdout and writes the frames and
# report.json to .build/bench/swap-<time>/.

source "$(dirname "$0")/../common.sh"

[[ $# -eq 0 || ( $1 == swap && $# -le 2 ) ]] || die "usage: bench-panel.sh [swap [look,...]]"

app=$(scripts/dev/build-debug-app.sh)
mkdir -p .build/bench
output=$(mktemp)
trap 'rm -f "$output"' EXIT

if [[ ${1:-} == swap ]]; then
    log "filming a flyout swap (about a minute a look; the windows ignore the mouse and keyboard)"
    if ! MEW_BENCH=swap MEW_SWAP_LOOKS="${2:-}" "$app/Contents/MacOS/$APP_NAME" >"$output"; then
        cat "$output" >&2
        die "the capture failed; the lines above say where"
    fi
    # The sandboxed app writes into its own temporary folder.
    marker='MEW_SWAP_DIR '
    written=$(grep "^$marker" "$output" | sed "s/^$marker//")
    [[ -d $written ]] || {
        cat "$output" >&2
        die "the app wrote no frames; is the Debug build current?"
    }
    folder=".build/bench/swap-$(date +%Y%m%d-%H%M%S)"
    mv "$written" "$folder"
    grep -v "^$marker" "$output"
    log "frames and report.json: $folder"
    exit 0
fi

log "running the panel benchmark (a few minutes; the panel ignores the mouse and keyboard)"
if ! MEW_BENCH=1 "$app/Contents/MacOS/$APP_NAME" >"$output"; then
    cat "$output" >&2
    die "the benchmark failed; the lines above say where"
fi
marker='MEW_BENCH_JSON '
grep -q "^$marker" "$output" || {
    cat "$output" >&2
    die "the app wrote no result; is the Debug build current?"
}

json=".build/bench/panel-$(date +%Y%m%d-%H%M%S).json"
grep "^$marker" "$output" | sed "s/^$marker//" >"$json"
echo "machine: $(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion)"
grep -v "^$marker" "$output"
log "json: $json"
