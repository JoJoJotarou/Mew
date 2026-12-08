#!/usr/bin/env bash
# Checks SwiftPM module dependency boundaries and required swiftSettings across all targets.
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

# Build target -> path lookup via jq queries on the cached manifest.
while read -r target target_path dependency dep_path; do
    [[ -n $target ]] || continue
    case $dependency in
    *Live)
        lint_error "$target depends on $dependency; only the app target builds Live services (App/Application/MainApp.swift)"
        ;;
    *Feature)
        if [[ $target != AppRoot ]]; then
            lint_error "$target depends on $dependency; features never depend on each other, and only AppRoot composes them"
        fi
        ;;
    esac

    if [[ $target == Platform && $dep_path == Sources/Domains/* ]]; then
        lint_error "Platform depends on $dependency ($dep_path); Platform must not depend on any app domain"
    fi
    if [[ $target == DesignSystem && ($dep_path == Sources/Domains/* || $dep_path == Sources/Features/* || $dependency == AppRoot) ]]; then
        lint_error "DesignSystem depends on $dependency; DesignSystem knows no domain or feature (only Kits)"
    fi
    if [[ $target_path == Sources/Kits/* && ($dep_path == Sources/Domains/* || $dep_path == Sources/Features/* || $dependency == AppRoot || $dependency == DesignSystem) ]]; then
        lint_error "Kit $target depends on $dependency; a Kit must know nothing of this app"
    fi
    if [[ $target == Helper ]]; then
        lint_error "Helper depends on $dependency; Helper must stay dependency-free so root daemon code stays minimal"
    fi
    if [[ $target == NetworkHelper && $dependency != Helper ]]; then
        lint_error "NetworkHelper depends on $dependency; NetworkHelper may depend on Helper alone"
    fi
done < <(jq -r '
    (.targets | map({(.name): (.path // "")}) | add) as $paths
    | .targets[]
    | select(.type == "regular" or .type == "executable")
    | .name as $t
    | ($paths[$t] // "") as $tp
    | .dependencies[]
    | (.byName // .target // empty)[0] as $d
    | "\($t) \($tp) \($d) \($paths[$d] // "")"
' <<<"$PACKAGE_JSON")

# Each third-party package has one door. ProfilesTests also reads YAML, to check the composer's output.
while read -r target package; do
    [[ -n $target ]] || continue
    if [[ $target == Helper ]]; then
        lint_error "Helper depends on package $package; Helper must stay dependency-free so root daemon code stays minimal"
    fi
    if [[ $target == NetworkHelper ]]; then
        lint_error "NetworkHelper depends on package $package; NetworkHelper may depend on Helper alone"
    fi
    if [[ $package == Yams && $target != Profiles && $target != ProfilesTests ]]; then
        lint_error "$target depends on Yams; only Profiles reads YAML (the config composer), so ask it instead"
    fi
done < <(jq -r '.targets[] | .name as $t | .dependencies[] | (.product // empty)[1] as $p | "\($t) \($p)"' \
    <<<"$PACKAGE_JSON")

network_helper_deps=$(jq -r '
    .targets[]
    | select(.name == "NetworkHelper")
    | [.dependencies[] | (.byName // .target // empty)[0]]
    | join(",")
' <<<"$PACKAGE_JSON")
if [[ -n $(jq -r '.targets[] | select(.name == "NetworkHelper") | .name' <<<"$PACKAGE_JSON") && $network_helper_deps != "Helper" ]]; then
    lint_error "NetworkHelper dependencies are '$network_helper_deps'; NetworkHelper must depend on Helper alone"
fi

while read -r target; do
    [[ -n $target ]] || continue
    lint_error "$target has no swiftSettings in Package.swift; give it common, or ui for a target that draws views"
done < <(jq -r '.targets[] | select(.type == "regular" or .type == "executable" or .type == "test")
    | select([.settings[]? | .kind.treatAllWarnings._0] | index("error") | not) | .name' <<<"$PACKAGE_JSON")

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
