#!/usr/bin/env bash
# Checks Swift sources against banned APIs, concurrency escape hatches, wall-clock calls,
# unbundled localization literals, and test sleeps.
# shellcheck source=../_helpers.sh
[[ -n ${LINT_HELPERS_LOADED:-} ]] || source "$(dirname "${BASH_SOURCE[0]}")/../_helpers.sh"

check_swift "use an @Observable model, not ObservableObject or @Published" \
    '\bObservableObject\b|@Published\b' "${SWIFT_PATHS[@]}"
check_swift "use NavigationStack or NavigationSplitView, not NavigationView" \
    '\bNavigationView\b' "${SWIFT_PATHS[@]}"
check_swift "use foregroundStyle(_:), not foregroundColor(_:)" \
    '\.foregroundColor\(' "${SWIFT_PATHS[@]}"
check_swift "Core and Live hold no views; UI belongs in a feature" \
    "${LINT_IMPORT_RE}SwiftUI\\b" ${CORE_PATHS[@]+"${CORE_PATHS[@]}"} ${LIVE_PATHS[@]+"${LIVE_PATHS[@]}"}
check_swift "Core holds protocols, types, logic and mocks; system frameworks belong in Live" \
    "${LINT_IMPORT_RE}(?:AppKit|IOKit|Network|Sparkle)\\b" ${CORE_PATHS[@]+"${CORE_PATHS[@]}"}
check_swift "fix the isolation instead of silencing the compiler: an actor, a Sendable value, or state behind OSAllocatedUnfairLock" \
    '@unchecked\s+Sendable\b|nonisolated\(unsafe\)' "${SWIFT_PATHS[@]}"
check_swift "pass models through initializers, not the environment: a missing argument fails the build, a missing environment object crashes at run time" \
    '\.environment(?:Object)?\(\s*[A-Za-z_]|@Environment(?:Object)?\([A-Z]\w*\.self\)|@EnvironmentObject\b' "${SWIFT_PATHS[@]}"
check_swift "store a preference through PreferencesStore with a PreferenceKey, not @AppStorage: the model owns the value and a test swaps the store" \
    '@AppStorage\b' "${SWIFT_PATHS[@]}"
check_swift "pass a service in through an initializer, not a static shared instance: a test cannot swap a singleton" \
    '\bstatic\s+(?:let|var)\s+shared\b' "${SWIFT_PATHS[@]}"
# Benchmarks in Tests/Benchmarks/ legitimately measure real elapsed wall-clock time via
# ContinuousClock.Instant.now when run explicitly with `make bench`.
WALL_CLOCK_PATHS=()
for path in "${NON_LIVE_PATHS[@]}"; do
    if [[ $path == Tests ]]; then
        for entry in Tests/*; do
            [[ -e $entry && $entry != Tests/Benchmarks ]] && WALL_CLOCK_PATHS+=("$entry")
        done
    else
        WALL_CLOCK_PATHS+=("$path")
    fi
done
check_swift "take the time from an injected Clock; only Live reads the system clock" \
    '\bDate\(\)|\bDate\.now\b|\bDate\.init\(|\bDate\(timeIntervalSinceNow:|\bContinuousClock\(\)|\bContinuousClock\.(?:Instant\.)?now\b|=\s*\.now\b' \
    ${WALL_CLOCK_PATHS[@]+"${WALL_CLOCK_PATHS[@]}"}
check_swift "wait on what the test checks (await, confirmation, a mock clock), not Task.sleep: a sleep is slow and flaky" \
    '\bTask\.sleep\b' "${TEST_PATHS[@]}"
check_swift "log with the module's Logger (Log.swift), not print: print reaches no log and ships in release builds" \
    '(?<![.\w])(?:print|debugPrint)\(' "${SWIFT_PATHS[@]}"
check_swift "handle or throw the error instead of try!; in a test, use try #require or let the test throw" \
    '\btry!' "${SWIFT_PATHS[@]}"
check_swift "a string literal here never translates: pass Text(\"…\", bundle: .module), in a label: closure for a control, or Text(verbatim:) for untranslated text" \
    '\b(?:Button|Label|Toggle|Picker|Section|Menu|Link|NavigationLink|TextField|SecureField|DisclosureGroup|GroupBox|LabeledContent|Stepper|DatePicker|ColorPicker|ProgressView|ControlGroup|Tab|CommandMenu|Window|WindowGroup|MenuBarExtra)\(\s*"|\.(?:navigationTitle|navigationSubtitle|help|alert|confirmationDialog|badge|accessibilityLabel|accessibilityHint|accessibilityValue)\(\s*"|\bText\(\s*"(?:[^"\\]|\\.)*"(?![^)]*\bbundle:)[^)]*\)|\bString\(\s*localized:\s*"(?:[^"\\]|\\.)*"(?![^)]*\bbundle:)[^)]*\)|\bLocalizedStringKey\(\s*"(?:[^"\\]|\\.)*"\s*\)' \
    Sources/AppRoot Sources/Features

[[ ${BASH_SOURCE[0]} == "$0" ]] && exit "$status"
true
