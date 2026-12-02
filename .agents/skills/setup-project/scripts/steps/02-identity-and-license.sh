# Sourced by .agents/skills/setup-project/scripts/init.sh: file edit helpers,
# App/Configs/Identity.xcconfig and LICENSE updates.
# macOS ships bash 3.2: no associative arrays, no mapfile, guard empty arrays.
# shellcheck shell=bash disable=SC2154 # variables and helpers come from init.sh and common.sh

# identity KEY: prints the KEY value Identity.xcconfig has now (common.sh's exports are
# from when the script started).
identity() {
    sed -nE "s/^$1[[:space:]]*=[[:space:]]*(.*[^[:space:]])?[[:space:]]*\$/\\1/p" "$IDENTITY"
}

# put FILE < content: writes FILE only when the content differs; prints what it did, or
# with --dry-run what it would do.
put() {
    local file=$1
    cat >"$TMP/new"
    if [[ -f $file ]] && cmp -s "$TMP/new" "$file"; then
        echo "   done already: $file" >&2
    elif ((dry_run == 1)); then
        if [[ -f $file ]]; then
            echo "   would edit: $file ($(diff "$file" "$TMP/new" | grep -c '^[<>]' || true) lines)" >&2
        else
            echo "   would create: $file" >&2
        fi
    else
        cat "$TMP/new" >"$file"
        echo "   wrote: $file" >&2
    fi
}

# edit FILE -e expr [-e expr...]: put FILE through `sed -E` (without sed -i, where BSD
# and GNU sed differ). Every expression must still find its target: the left side of an
# s-expression, or the address of /RE/..., must match the file. One that no longer does
# means the template changed under this script, so it dies instead of silently doing
# nothing. Other commands (the n and } of an address block) pass unchecked.
edit() {
    local file=$1 expr delim target
    local -a seds=()
    shift
    [[ -f $file ]] || die "no $file"
    while [[ $# -gt 0 ]]; do
        [[ $1 == -e && -n ${2:-} ]] || die "edit $file: pass sed expressions as -e <expr>"
        expr=$2
        seds+=(-e "$expr")
        shift 2
        case $expr in
        s?*)
            # s<delim>LHS<delim>...: the LHS sits between the first two delimiters.
            delim=${expr:1:1}
            target=${expr#s"$delim"}
            target=${target%%"$delim"*}
            ;;
        /*)
            # /RE/...: the RE sits between the first two slashes.
            target=${expr#/}
            target=${target%%/*}
            ;;
        *) target="" ;;
        esac
        if [[ -n $target ]] && ! grep -qE -- "$target" "$file"; then
            die "edit $file: '$expr' matches nothing; the template changed under it"
        fi
    done
    sed -E "${seds[@]}" "$file" >"$TMP/edited"
    put "$file" <"$TMP/edited"
}

# set_identity KEY value: the KEY line of Identity.xcconfig, appended when missing.
set_identity() {
    if grep -qE "^$1[[:space:]]*=" "$IDENTITY"; then
        if [[ $(identity "$1") == "$2" ]]; then
            echo "   done already: $1 = $2" >&2
            return
        fi
        sed -E -e "s|^$1[[:space:]]*=.*|$1 = $2|" -e 's/[[:space:]]+$//' "$IDENTITY" >"$TMP/identity"
    else
        {
            cat "$IDENTITY"
            echo "$1 = $2"
        } >"$TMP/identity"
    fi
    if ((dry_run == 1)); then
        echo "   would set: $1 = $2 ($IDENTITY)" >&2
    else
        cat "$TMP/identity" >"$IDENTITY"
        echo "   set: $1 = $2" >&2
    fi
}

# run description command...: runs it, or with --dry-run says it would.
run() {
    local description=$1
    shift
    if ((dry_run == 1)); then
        echo "   would $description" >&2
    else
        "$@"
        echo "   $description" >&2
    fi
}

identity_step() {
    log "1/5 identity: $IDENTITY"
    set_identity APP_NAME "$name"
    set_identity APP_DISPLAY_NAME "$name"
    set_identity BUNDLE_ID "$bundle_id"
    set_identity GITHUB_REPOSITORY "$repo"
}

license() {
    local year
    year=$(date +%Y)
    log "2/5 LICENSE"
    edit LICENSE -e "s|^Copyright \(c\) .*|Copyright (c) $year ${repo%%/*}|"
}
