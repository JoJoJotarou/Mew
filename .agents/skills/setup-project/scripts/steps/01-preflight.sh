# Sourced by .agents/skills/setup-project/scripts/init.sh: preflight checks, defaults
# resolution, input validation and summary output.
# macOS ships bash 3.2: no associative arrays, no mapfile, guard empty arrays.
# shellcheck shell=bash disable=SC2154 # variables and helpers come from init.sh and common.sh

# The app's module takes its name: no name the project, its targets or the package
# already use, and no module or framework an app module would shadow.
RESERVED="App AppUITests AppPackage AppModules Scene View Window WindowGroup Text Image
Color Button Label List Form Menu Toggle Commands SwiftUI AppKit Foundation Observation
Combine Swift XCTest Testing OSLog Sparkle"

fail() {
    echo "error: $*" >&2
    errors=$((errors + 1))
}

# preflight: the tools and repository state init needs. Reports every problem.
preflight() {
    local version wanted tag
    command -v git >/dev/null || fail "git missing"
    if ((skip_xcode == 0)); then
        # The version alone: "Xcode 26.2", not the whole first line of xcodebuild -version.
        if ! version=$(xcodebuild -version 2>/dev/null | awk 'NR == 1 { print $2 }'); then
            fail "xcodebuild does not run; install Xcode, then: sudo xcode-select -s /Applications/Xcode.app"
        elif [[ -f .xcode-version ]]; then
            wanted=$(tr -d '[:space:]' <.xcode-version)
            # The same rule as scripts/setup/doctor.sh: an Xcode older than the pinned one
            # cannot build the project, while a newer one can, and 26.3+ adds mcpbridge
            # for coding agents, so it only warns and the setup goes on.
            if [[ -z $version ]]; then
                fail "xcodebuild printed no version; install Xcode, then: sudo xcode-select -s /Applications/Xcode.app"
            elif version_lt "$version" "$wanted"; then
                fail "Xcode $version found; .xcode-version needs Xcode $wanted or newer"
            elif [[ $version != "$wanted" ]]; then
                echo "warn  Xcode $version: .xcode-version pins $wanted (the CI Xcode); a newer one is fine" >&2
            fi
        fi
    fi
    git remote get-url origin >/dev/null 2>&1 || [[ -n $repo ]] ||
        fail "no origin remote; add one or pass --repo owner/repo"
    # A vX.Y.Z tag means the app has shipped: a new name or bundle id would make it a
    # different app to macOS, Sparkle and Homebrew.
    tag=$(git tag --sort=-v:refname -l 'v[0-9]*.[0-9]*.[0-9]*' | head -1)
    [[ -z $tag ]] || fail "release tag $tag exists: this app has shipped, and a new name would make it a different app"
    # A clean tree keeps the init diff reviewable and undoable. A run that stopped
    # halfway may resume: the identity, and with it the project, carries the new name.
    if [[ -n $(git status --porcelain) ]] && ! resuming; then
        fail "the working tree has changes; commit or stash them first"
    fi
}

resuming() {
    [[ -n $name && $name != "$TEMPLATE_NAME" ]] &&
        [[ $APP_NAME == "$name" ]]
}

# package_targets: every target name Package.swift declares (not the package's own name).
package_targets() {
    grep -E '^[[:space:]]+name: "[^"]+",?$' Package.swift | grep -vE '^    name: ' |
        sed -E 's/.*name: "([^"]+)".*/\1/'
    sed -nE 's/.*\.library\(name: "([^"]+)".*/\1/p' Package.swift
}

# default_name: the repository's name in CamelCase (my-cool-app -> MyCoolApp), or nothing
# when it is no app name: every part that is not a letter or a digit starts a word.
default_name() {
    local word out=""
    [[ -n $repo ]] || return 0
    for word in $(printf '%s' "${repo#*/}" | tr -c 'A-Za-z0-9' ' '); do
        out=$out$(printf '%s' "${word:0:1}" | tr '[:lower:]' '[:upper:]')${word:1}
    done
    [[ $out =~ ^[A-Z][A-Za-z0-9]*$ && $out != "$TEMPLATE_NAME" ]] || return 0
    printf '%s' "$out"
}

# resolve_defaults: fills in what the user left out. Call after preflight.
resolve_defaults() {
    local remote
    if [[ -z $repo ]] && remote=$(git remote get-url origin 2>/dev/null); then
        repo=$(sed -E 's#^(git@[^:]+:|ssh://[^/]+/|https?://[^/]+/)##; s#\.git$##' <<<"$remote")
    fi
    if [[ -z $name ]]; then
        name=$(default_name)
    fi
    # The repository owner holds <owner>.github.io, so the id is theirs, whoever runs this.
    if [[ -z $bundle_id && -n $repo && -n $name ]]; then
        bundle_id=$(printf 'io.github.%s.%s' "${repo%%/*}" "$name" | tr '[:upper:]' '[:lower:]')
    fi
}

validate_docs() {
    case $docs_lang in
    en | zh | both | none) ;;
    *) fail "--docs '$docs_lang' must be one of: en, zh, both, none" ;;
    esac
}

# validate: every rule on the inputs, all reported at once.
validate() {
    local value word found=0
    validate_docs
    if [[ -z $name ]]; then
        fail "--name is required"
        return
    fi
    [[ $name =~ ^[A-Z][A-Za-z0-9]*$ ]] ||
        fail "--name $name: a capital letter, then letters and digits; it names the .app, the executable and the package"
    if [[ $name == "$TEMPLATE_NAME" ]]; then
        fail "--name $name is the template's name; pick the app's own"
    elif [[ $name != "$APP_NAME" ]]; then
        for word in $RESERVED; do
            [[ $name != "$word" ]] || found=1
        done
        while read -r word; do
            [[ -z $word || $name != "$word" ]] || found=1
        done < <(package_targets)
        ((found == 0)) || fail "--name $name is reserved: a package target, SwiftUI or a system module already uses it"
    fi
    [[ $bundle_id =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] ||
        fail "--bundle-id '$bundle_id' must look like com.example.myapp"
    [[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || fail "--repo '$repo' must be owner/repo"
    [[ $repo != "$TEMPLATE_REPO" ]] ||
        fail "--repo is the template itself; create the app's repository (Use this template) and pass it"
    if grep -qE "$LEFTOVERS" <<<"$name"; then
        fail "'$name' contains a template word ($LEFTOVERS); the last step would reject it"
    fi
    for value in "$bundle_id" "$repo"; do
        [[ $value != "$name" ]] || continue
        if grep -qE "$LEFTOVERS" <<<"$value"; then
            fail "'$value' contains a template word ($LEFTOVERS); the last step would reject it"
        fi
    done
}

# print_defaults: every default init can work out, one per line.
print_defaults() {
    cat <<OUT
name            ${name:-(ask)}  (permanent after the first release)
bundle-id       ${bundle_id:-(ask)}  (permanent after the first release)
repo            ${repo:-(ask)}
docs            $docs_lang  (en|zh|both|none)
OUT
}

print_after() {
    cat <<OUT
After setup-project:
  1. make setup && make ci, then commit: chore: initialize $name from template
  2. with the user's consent: git push origin main, then make github-settings
  3. run make status: its first todo line is what comes next (the first feature, the
     icon, the DMG window, releases), one step at a time
OUT
}
