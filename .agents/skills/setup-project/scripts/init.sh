#!/usr/bin/env bash
# Turns this template into the user's own app, once: writes App/Configs/Identity.xcconfig,
# LICENSE and README; prunes docs per --docs; fails while any template word remains; then
# deletes this skill and its .claude/skills link.
#
#   init.sh                          read-only preflight; prints the defaults it can work out
#   init.sh --dry-run --name MyApp   the checks and the plan; changes nothing
#   init.sh --name MyApp [options]   makes the app
#
# Options (each default as printed by init.sh without --name):
#   --name NAME             the app: the .app, the executable, and APP_NAME
#   --bundle-id io.github.owner.myapp  BUNDLE_ID; defaults to io.github.<repository owner>.<name>,
#                           lowercase
#   --repo owner/repo       GITHUB_REPOSITORY; defaults to the origin remote
#   --docs en|zh|both|none  which docs language(s) to keep (default: en)
#   --skip-xcode            skip the Xcode check (only to test on a machine without Xcode)
#   --dry-run               print every change as a "would ..." line, then stop
#   -h, --help              this text
#
# TEAM_ID keeps its current value. Each step skips what is already done, so a run that
# stopped can run again with the same arguments.

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# shellcheck source=../../../../scripts/common.sh
source "$SCRIPT_DIR/../../../../scripts/common.sh"

# What only the template carries. The last step fails while any of these words remain.
# shellcheck disable=SC2034 # read by step files sourced below
TEMPLATE_NAME=Pomelo
# shellcheck disable=SC2034 # read by step files sourced below
TEMPLATE_REPO=chengzi-io/macos-swiftui-spm-template
# A line only the template's own README.md carries: readme() replaces that page, and
# leaves any other alone.
# shellcheck disable=SC2034 # read by step files sourced below
TEMPLATE_README='built for coding agents'
# The same for the Chinese counterpart: the page and the marker are a pair.
# shellcheck disable=SC2034 # read by step files sourced below
TEMPLATE_README_ZH='为编程 agent 打造'
# shellcheck disable=SC2034 # read by step files sourced below
LEFTOVERS='setup-project|Pomelo'
# shellcheck disable=SC2034 # read by step files sourced below
IDENTITY=App/Configs/Identity.xcconfig
SKILL=.agents/skills/setup-project
LINK=.claude/skills/setup-project

name="" bundle_id="" repo="" docs_lang=en
skip_xcode=0 dry_run=0
errors=0

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

usage() {
    awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0" >&2
    exit "$1"
}

parse_inputs() {
    while [[ $# -gt 0 ]]; do
        case $1 in
        --skip-xcode)
            skip_xcode=1
            shift
            continue
            ;;
        --dry-run)
            dry_run=1
            shift
            continue
            ;;
        -h | --help) usage 0 ;;
        esac
        [[ $# -ge 2 ]] || usage 1
        case $1 in
        --name) name=$2 ;;
        --bundle-id) bundle_id=$2 ;;
        --repo) repo=$2 ;;
        --docs) docs_lang=$2 ;;
        *) usage 1 ;;
        esac
        shift 2
    done
}

# shellcheck source=steps/01-preflight.sh
source "$SCRIPT_DIR/steps/01-preflight.sh"
# shellcheck source=steps/02-identity-and-license.sh
source "$SCRIPT_DIR/steps/02-identity-and-license.sh"
# shellcheck source=steps/03-docs-and-cleanup.sh
source "$SCRIPT_DIR/steps/03-docs-and-cleanup.sh"

# --- Main ---------------------------------------------------------------------------
parse_inputs "$@"

# No --name: the read-only preflight and the defaults.
if [[ -z $name && $dry_run == 0 ]]; then
    preflight
    validate_docs
    if ((errors > 0)); then
        echo "init: $errors problem(s); nothing was changed" >&2
        exit 1
    fi
    resolve_defaults
    print_defaults
    exit 0
fi

[[ -n $name ]] || usage 1
preflight
resolve_defaults
validate
if ((errors > 0)); then
    echo "init: $errors problem(s); nothing was changed" >&2
    exit 1
fi
if ((dry_run == 0)); then
    # The tree was clean (or this resumes a run), so git undoes a run that stops halfway.
    trap 'status=$?; rm -rf "$TMP"; ((status == 0)) || echo "error: init stopped halfway; with the user'"'"'s consent, undo it with: git reset --hard && git clean -fd" >&2' EXIT
fi

identity_step
license
readme
leftovers
delete_skill
print_after
