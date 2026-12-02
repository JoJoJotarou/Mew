#!/usr/bin/env bash
# Builds the debug .app and runs it through LaunchServices so it activates like a
# Finder launch (a bare exec stays behind the terminal). Logger output goes to this
# terminal, or to .build/run.log without one. Ctrl-C quits the app. Extra
# arguments go to the app.

source "$(dirname "$0")/../common.sh"

app=$(scripts/dev/build-debug-app.sh)
if ! output=$(tty); then
    output="$ROOT/.build/run.log"
    : >"$output"
    log "no terminal; app output goes to $output"
fi

exec_path="$ROOT/$app/Contents/MacOS/$APP_NAME"
cleanup() {
    local pid
    while IFS= read -r pid; do
        [[ -z $pid ]] || kill "$pid" 2>/dev/null || true
    done < <(ps -ax -o pid=,comm= | awk -v path="$exec_path" '{ pid = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if ($0 == path) print pid }')
}
trap cleanup INT TERM
open -n -W --env OS_ACTIVITY_DT_MODE=YES --stdout "$output" --stderr "$output" "$app" --args "$@"
