# Sourced by .agents/skills/setup-project/scripts/init.sh: README stubbing, --docs
# pruning, leftover verification and skill self-deletion.
# macOS ships bash 3.2: no associative arrays, no mapfile, guard empty arrays.
# shellcheck shell=bash disable=SC2154 # variables and helpers come from init.sh and common.sh

# readme: the app's page is its author's to write: the template's page is for people
# choosing the template, so it becomes a stub. --docs chooses which language docs remain:
# en (default), zh, both, or none. A README that is no longer the template's is left
# alone, which is what keeps a second run from overwriting it.
readme() {
    local doc
    log "3/5 README and docs (--docs $docs_lang)"
    if grep -qF "$TEMPLATE_README" README.md; then
        printf '# %s\n\n_What %s does and for whom, in one sentence._\n' "$name" "$name" | put README.md
    else
        echo "   left alone: README.md is not the template's page" >&2
    fi

    case $docs_lang in
    en)
        if [[ -f README.zh-CN.md ]]; then
            run "remove README.zh-CN.md" rm -f README.zh-CN.md
        fi
        if [[ -d docs/zh ]]; then
            run "remove docs/zh" rm -rf docs/zh
        fi
        ;;
    zh)
        if [[ -f README.zh-CN.md ]] && grep -qF "$TEMPLATE_README_ZH" README.zh-CN.md; then
            printf '# %s\n\n_%s 做什么、给谁用，一句话。_\n' "$name" "$name" | put README.zh-CN.md
        elif [[ -f README.zh-CN.md ]]; then
            echo "   left alone: README.zh-CN.md is not the template's page" >&2
        fi
        for doc in docs/*.md; do
            [[ -e $doc ]] || continue
            run "remove $doc" rm -f "$doc"
        done
        ;;
    both)
        if [[ -f README.zh-CN.md ]] && grep -qF "$TEMPLATE_README_ZH" README.zh-CN.md; then
            printf '# %s\n\n_%s 做什么、给谁用，一句话。_\n' "$name" "$name" | put README.zh-CN.md
        else
            echo "   left alone: README.zh-CN.md is not the template's page" >&2
        fi
        ;;
    none)
        if [[ -f README.zh-CN.md ]]; then
            run "remove README.zh-CN.md" rm -f README.zh-CN.md
        fi
        if [[ -d docs ]]; then
            run "remove docs" rm -rf docs
        fi
        ;;
    esac
}

# leftovers: no line of the template is left, which is what lets the skill go: the grep
# runs first, so a hit can be fixed and this script run again.
leftovers() {
    if ((dry_run == 1)); then
        log "4/5 leftovers: would check git grep -n -E '$LEFTOVERS'"
        return
    fi
    # Stage the deletions so git ls-files stops listing them.
    git rm -r -q --cached --ignore-unmatch -- "$LINK" "$SKILL"
    log "4/5 leftovers: git grep -n -E '$LEFTOVERS' (tracked and untracked files)"
    if git grep -n -I --untracked -E "$LEFTOVERS" -- . ":(exclude)$SKILL" ":(exclude)$LINK"; then
        die "the lines above still carry the template; fix them, then run this again"
    fi
    log "no template leftovers"
}

delete_skill() {
    log "5/5 this skill: $SKILL and $LINK"
    if [[ -L $LINK || -e $LINK ]]; then
        run "remove $LINK" rm -f "$LINK"
    else
        echo "   done already: $LINK" >&2
    fi
    # Last: bash has already read this script and its step files.
    if [[ -d $SKILL ]]; then
        run "remove $SKILL" rm -rf "$SKILL"
    else
        echo "   done already: $SKILL" >&2
    fi
}
