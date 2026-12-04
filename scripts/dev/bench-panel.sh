#!/usr/bin/env bash
# Times the menu-bar panel's flyout lists (open, scroll, test all, hover) on the real
# windows with the stress scenario: builds the debug app and runs it with MEW_BENCH=1
# (mocks only, no status item; see Sources/AppRoot/MenuBar/PanelBenchmark.swift). The
# panel shows for a few minutes; it never takes the mouse or keyboard. Prints the table
# on stdout and writes the JSON to .build/bench/panel-<time>.json.

source "$(dirname "$0")/../common.sh"

[[ $# -eq 0 ]] || die "usage: bench-panel.sh (takes no arguments)"

app=$(scripts/dev/build-debug-app.sh)
mkdir -p .build/bench
output=$(mktemp)
trap 'rm -f "$output"' EXIT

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
