#!/usr/bin/env bash
# Two-way localization check:
# 1. Every key in every .xcstrings catalog is translated into every CFBundleLocalizations locale.
# 2. Every string literal used with `bundle: .module` in a target's Swift code exists in that
#    target's Localizable.xcstrings catalog.
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

declared_locales=$(plutil -extract CFBundleLocalizations json -o - App/Configs/Info.plist) ||
    die "check-localization: App/Configs/Info.plist has no CFBundleLocalizations array"
locales=$(jq -r '.[]' <<<"$declared_locales")
[[ -n $locales ]] || die "check-localization: App/Configs/Info.plist lists no CFBundleLocalizations"

# 1. Forward check: catalog keys -> all declared locales translated.
for locale in $locales; do
    while read -r catalog; do
        [[ -n $catalog ]] || continue
        [[ $locale != "$(jq -r '.sourceLanguage' "$catalog")" ]] || continue
        while read -r key; do
            [[ -n $key ]] || continue
            lint_error "$catalog: \"$key\" has no $locale translation; translate it, or drop $locale from CFBundleLocalizations"
        done < <(jq -r --arg locale "$locale" '.strings | to_entries[] | select(.value.shouldTranslate != false)
            | select([.value.localizations[$locale] // {} | .. | objects | .stringUnit? // empty | .state]
                | length == 0 or any(. != "translated"))
            | .key' "$catalog")
    done < <(find Sources App -name '*.xcstrings' | sort)
done

# 2. Reverse check: Swift `bundle: .module` literals -> present in target's Localizable.xcstrings.
while read -r target_path; do
    [[ -n $target_path && -d $target_path ]] || continue
    catalog="$target_path/Resources/Localizable.xcstrings"
    swift_files=$(find "$target_path" -name '*.swift' -type f | sort)
    [[ -n $swift_files ]] || continue

    extracted=$(printf '%s\n' "$swift_files" | tr '\n' '\0' | xargs -0 perl -ne '
        BEGIN { local $/ = undef; }
        for my $file (@ARGV) {
            open my $fh, "<", $file or die "$file: $!\n";
            my $raw = <$fh>;
            close $fh;
            $raw =~ s{("(?:[^"\\]|\\.)*")|(/\*.*?\*/)|(//[^\n]*)}{
                defined $1 ? $1 : (defined $2 ? ($2 =~ s/[^\n]/ /gr) : "")
            }egsx;
            while ($raw =~ /\b(?:Text\(\s*|String\(\s*localized:\s*)"((?:[^"\\]|\\.)*)"\s*,[^)]*\bbundle:\s*\.module\b/g) {
                my $lit = $1;
                my $line = 1 + (substr($raw, 0, $-[0]) =~ tr/\n//);
                print "$file\t$line\t$lit\n";
            }
        }
    ')
    [[ -n $extracted ]] || continue
    if [[ ! -f $catalog ]]; then
        lint_error "$target_path uses bundle: .module strings but has no $catalog"
        continue
    fi
    keys_json=$(jq -r '.strings | keys[]' "$catalog")
    while IFS=$'\t' read -r file line literal; do
        [[ -n $file ]] || continue
        matched=$(perl -e '
            my ($lit, $keys_str) = @ARGV;
            $lit =~ s/\\"/"/g;
            $lit =~ s/\\\\/\\/g;
            my @keys = split /\n/, $keys_str;
            if ($lit =~ /\\\([^)]*\)/) {
                my @parts = split /\\\([^)]*\)/, $lit, -1;
                my $re = join(q{%[0-9$]*[a-zA-Z@]+}, map { quotemeta($_) } @parts);
                for my $k (@keys) { if ($k =~ /^$re$/) { print "1"; exit 0; } }
            } else {
                for my $k (@keys) { if ($k eq $lit) { print "1"; exit 0; } }
            }
            print "0";
        ' "$literal" "$keys_json")
        if [[ $matched != 1 ]]; then
            lint_error "$file:$line uses \"$literal\" with bundle: .module, which is missing from $catalog"
        fi
    done <<<"$extracted"
done < <(jq -r '.targets[] | select(.type == "regular") | .path // ("Sources/" + .name)' <<<"$PACKAGE_JSON")

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
