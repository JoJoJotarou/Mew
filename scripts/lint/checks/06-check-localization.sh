#!/usr/bin/env bash
# Three-way localization check:
# 1. Every key in every .xcstrings catalog is translated into every CFBundleLocalizations locale.
# 2. Every string literal used with `bundle: .module` in a target's Swift code exists in that
#    target's Localizable.xcstrings catalog.
# 3. Every key in a target's Localizable.xcstrings catalog is referenced by that target's Swift code.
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

# 2 & 3. Reverse & orphan checks per regular SwiftPM target.
while read -r target_path; do
    [[ -n $target_path && -d $target_path ]] || continue
    catalog="$target_path/Resources/Localizable.xcstrings"
    swift_files=()
    while IFS= read -r file; do
        [[ -n $file ]] && swift_files+=("$file")
    done < <(find "$target_path" -name '*.swift' -type f | sort)
    [[ ${#swift_files[@]} -gt 0 ]] || continue

    extracted=$(perl -e '
        for my $file (@ARGV) {
            open my $fh, "<", $file or die "$file: $!\n";
            my $raw = do { local $/; <$fh> };
            close $fh;
            next unless defined $raw;
            # Strip comments while preserving string literals and line counts.
            $raw =~ s{("(?:[^"\\]|\\.)*")|(/\*.*?\*/)|(//[^\n]*)}{
                defined $1 ? $1 : (defined $2 ? ($2 =~ s/[^\n]/ /gr) : "")
            }egsx;
            while ($raw =~ /\b(?:Text\(\s*|String\(\s*localized:\s*)"((?:[^"\\]|\\.)*)"\s*,[^)]*\bbundle:\s*\.module\b/g) {
                my $lit = $1;
                my $line = 1 + (substr($raw, 0, $-[0]) =~ tr/\n//);
                print "$file\t$line\t$lit\n";
            }
        }
    ' "${swift_files[@]}")

    if [[ -z $extracted && ! -f $catalog ]]; then
        continue
    fi
    if [[ ! -f $catalog ]]; then
        lint_error "$target_path uses bundle: .module strings but has no $catalog"
        continue
    fi

    keys_json=$(jq -r '.strings | keys[]' "$catalog")

    while IFS= read -r msg; do
        [[ -n $msg ]] || continue
        lint_error "$msg"
    done < <(perl -e '
        my ($target_path, $catalog, $keys_str, $extracted_str) = @ARGV;
        my @keys = grep { length $_ } split /\n/, $keys_str;
        my %used = ();

        for my $entry (split /\n/, $extracted_str) {
            next unless length $entry;
            my ($file, $line, $lit) = split /\t/, $entry, 3;
            next unless defined $lit;
            $lit =~ s/\\"/"/g;
            $lit =~ s/\\\\/\\/g;
            my $matched = 0;
            if ($lit =~ /\\\(/) {
                my @parts = split /\\(\((?:[^()]++|(?1))*\))/, $lit, -1;
                # Capture group 1 is included in @parts at odd indices; keep only literal segments at even indices.
                my @lit_parts = map { $parts[$_] } grep { $_ % 2 == 0 } 0 .. $#parts;
                my $re = join(q{%[0-9$]*[a-zA-Z@]+}, map { quotemeta($_) } @lit_parts);
                for my $k (@keys) {
                    if ($k =~ /^$re$/) {
                        $used{$k} = 1;
                        $matched = 1;
                    }
                }
            } else {
                for my $k (@keys) {
                    if ($k eq $lit) {
                        $used{$k} = 1;
                        $matched = 1;
                    }
                }
            }
            if (!$matched) {
                print "$file:$line uses \"$lit\" with bundle: .module, which is missing from $catalog\n";
            }
        }

        for my $k (@keys) {
            if (!$used{$k}) {
                print "$catalog: \"$k\" is not referenced by a detectable Text(/String(localized: literal in $target_path; remove the orphan key or update the check\n";
            }
        }
    ' "$target_path" "$catalog" "$keys_json" "$extracted")
done < <(jq -r '.targets[] | select(.type == "regular") | .path // ("Sources/" + .name)' <<<"$PACKAGE_JSON")

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
