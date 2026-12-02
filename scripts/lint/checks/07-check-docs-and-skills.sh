#!/usr/bin/env bash
# Checks documentation and agent skills:
# - Every AGENTS.md has a sibling CLAUDE.md holding only `@AGENTS.md`.
# - Relative links and `make <target>` names resolve across docs AND .agents/skills/**/*.md.
# - Template files outside .agents/ and .claude/ never reach into skill paths.
# - Swift code blocks in .agents/skills/**/*.md follow the repository's banned-API rules.
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

all_docs=()
while IFS= read -r -d '' f; do
    [[ -f $f ]] && all_docs+=("$f")
done < <(git ls-files -z --cached --others --exclude-standard -- '*.md')

# 1. AGENTS.md <-> CLAUDE.md pairing.
for doc in "${all_docs[@]}"; do
    [[ $(basename "$doc") == AGENTS.md ]] || continue
    claude="$(dirname "$doc")/CLAUDE.md"
    if [[ ! -f $claude || $(cat "$claude") != "@AGENTS.md" ]]; then
        lint_error "$doc needs a $claude beside it holding only the line @AGENTS.md"
    fi
done

# 2. Relative links resolve across both docs and skills.
for doc in "${all_docs[@]}"; do
    while IFS=: read -r line target; do
        target=${target%%#*}
        [[ -n $target ]] || continue
        if [[ ! -e "$(dirname "$doc")/$target" ]]; then
            lint_error "$doc:$line links to $target, which does not exist"
        fi
    done < <(perl -ne 'while (/\]\(([^)\s]+)/g) { my $t = $1; print "$.:$t\n" unless $t =~ m{^(?:[a-z]+:|#|<)} }' "$doc")
done

# 3. Every `make <target>` named in docs or skills exists in Makefile.
make_targets=$(sed -n 's/^\([a-z][a-z-]*\):.*/\1/p' Makefile | sort -u)
for doc in "${all_docs[@]}"; do
    while IFS=: read -r line target; do
        if ! grep -qxF -- "$target" <<<"$make_targets"; then
            lint_error "$doc:$line names make $target, which the Makefile does not define"
        fi
    done < <(perl -ne '$fence = !$fence if /^\s*```/;
        my $start = $fence ? qr/^\s*(?:\$\s+)?|`/ : qr/`/;
        while (/(?:$start)make\s+([a-z][a-z:-]*[a-z])/g) { print "$.:$1\n" }' "$doc")
done

# 4. Template files outside skills never depend on skill paths.
if offenders=$(git ls-files --cached --others --exclude-standard -z -- \
    ':(exclude).agents/**' ':(exclude).claude/**' \
    ':(exclude)scripts/lint/checks/07-check-docs-and-skills.sh' |
    xargs -0 grep -lE '\.agents/skills|\.claude/skills' 2>/dev/null); then
    echo "$offenders" | sed 's/^/  /' >&2
    lint_error "files outside .agents/ reach into a skill path; spell out the file rather than a skill path"
fi

# 5. Swift code blocks inside .agents/skills/**/*.md must not teach banned APIs.
skill_docs=()
while IFS= read -r -d '' f; do
    [[ -f $f ]] && skill_docs+=("$f")
done < <(git ls-files -z --cached --others --exclude-standard -- '.agents/skills/*.md' '.agents/skills/**/*.md')
if [[ ${#skill_docs[@]} -gt 0 ]]; then
    skill_hits=$(perl -e '
        my $banned = qr/\bObservableObject\b|\@Published\b|\bNavigationView\b|\.foregroundColor\(|\@AppStorage\b|\@unchecked\s+Sendable\b|nonisolated\(unsafe\)|(?<![.\w])(?:print|debugPrint)\(|\btry!|\bDate\(\)|\bDate\.now\b|=\s*\.now\b|\bTask\.sleep\b/;
        for my $file (@ARGV) {
            open my $fh, "<", $file or die "$file: $!\n";
            my $in_swift = 0;
            my $lineno = 0;
            while (my $line = <$fh>) {
                $lineno++;
                if ($line =~ /^\s*```swift\b/) { $in_swift = 1; next; }
                if ($in_swift && $line =~ /^\s*```/) { $in_swift = 0; next; }
                next unless $in_swift;
                my $code = $line;
                $code =~ s{//.*$}{};
                if ($code =~ $banned) {
                    print "$file:$lineno:$line";
                }
            }
            close $fh;
        }
    ' "${skill_docs[@]}")
    if [[ -n $skill_hits ]]; then
        echo "$skill_hits" >&2
        lint_error "Swift code block in .agents/skills/ uses a banned API; keep skill recipes aligned with lint rules"
    fi
fi

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
