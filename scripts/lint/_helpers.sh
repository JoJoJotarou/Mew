# Shared state and helpers for scripts/lint/checks/*.sh.
# Sourced once by scripts/dev/lint.sh (or directly when running a single check script).
# shellcheck shell=bash disable=SC2034

if [[ -z ${LINT_HELPERS_LOADED:-} ]]; then
    # shellcheck source=../common.sh
    source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"

    LINT_HELPERS_LOADED=1
    status=0

    PACKAGE_JSON=$(swift package dump-package)

    CORE_PATHS=()
    LIVE_PATHS=()
    while read -r _name _path; do
        [[ -n $_name ]] || continue
        case $_name in
        *Live) LIVE_PATHS+=("$_path") ;;
        *) CORE_PATHS+=("$_path") ;;
        esac
    done < <(jq -r '.targets[]
        | select(.type == "regular" and ((.path // "") | startswith("Sources/Domains/")))
        | "\(.name) \(.path)"' <<<"$PACKAGE_JSON")

    NON_LIVE_PATHS=(App Tests Sources/AppRoot Sources/Features ${CORE_PATHS[@]+"${CORE_PATHS[@]}"})
    for _optional_dir in Sources/DesignSystem Sources/Kits; do
        [[ -d $_optional_dir ]] && NON_LIVE_PATHS+=("$_optional_dir")
    done

    TEST_PATHS=(Tests App/UITests)
    LINT_IMPORT_RE='^(?:[@\w]+[ \t]+)*import[ \t]+(?:(?:typealias|struct|class|enum|protocol|let|var|func)[ \t]+)?'

    lint_error() {
        echo "error: $*" >&2
        status=1
    }

    # check_swift <message> <perl regex> <paths...>:
    # Strips // line/trailing comments and /* ... */ block comments while preserving string
    # literals and line numbers, then reports every regex match in .swift files under paths.
    check_swift() {
        local message=$1 pattern=$2 path hits paths=()
        shift 2
        for path in "$@"; do
            [[ -e $path ]] || die "lint: no $path"
            paths+=("$path")
        done
        ((${#paths[@]} > 0)) || return 0
        hits=$(find "${paths[@]}" -name '*.swift' -type f | sort | tr '\n' '\0' | xargs -0 perl -e '
            my $pattern = shift;
            for my $file (@ARGV) {
                open my $fh, "<", $file or die "$file: $!\n";
                my @lines = <$fh>;
                close $fh;
                my $raw = join "", @lines;
                # Preserve string literals; strip /* ... */ and // ... comments while keeping newlines.
                $raw =~ s{
                    ("(?:[^"\\]|\\.)*")
                  | (/\*.*?\*/)
                  | (//[^\n]*)
                }{
                    if (defined $1) { $1 }
                    elsif (defined $2) { my $c = $2; $c =~ s/[^\n]/ /g; $c }
                    else { "" }
                }egsx;
                while ($raw =~ /$pattern/mg) {
                    my $line = 1 + (substr($raw, 0, $-[0]) =~ tr/\n//);
                    print "$file:$line:$lines[$line - 1]";
                }
            }' "$pattern")
        if [[ -n $hits ]]; then
            echo "$hits" >&2
            lint_error "$message"
        fi
    }
fi
