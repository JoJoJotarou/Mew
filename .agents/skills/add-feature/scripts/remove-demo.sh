#!/usr/bin/env bash
# Removes the template's Notes demo domain, feature, tests and UI test, cleans up
# Package.swift, App.xcscheme and AppRoot/MainApp references, trims the demo step
# from add-feature/SKILL.md, deletes this scripts/ folder, and leaves a clean
# placeholder WindowGroup until the first real feature is added. Takes no arguments.
#
#   .agents/skills/add-feature/scripts/remove-demo.sh

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# shellcheck source=../../../../scripts/common.sh
source "$SCRIPT_DIR/../../../../scripts/common.sh"

[[ -d Sources/Features/Notes ]] ||
    die "Notes demo is already removed (Sources/Features/Notes does not exist)"
[[ -f $XCODE_SCHEME ]] || die "no $XCODE_SCHEME"
command -v xmllint >/dev/null || die "xmllint missing; it ships with macOS"
command -v swift >/dev/null || die "swift missing"

demo_paths=(
    Sources/Domains/Notes
    Sources/Domains/NotesLive
    Sources/Features/Notes
    Tests/Domains/NotesTests
    Tests/Features/NotesTests
    App/UITests/NotesUITests.swift
)

log "remove Notes demo files"
for path in "${demo_paths[@]}"; do
    if [[ -e $path ]]; then
        rm -rf "$path"
    fi
done

log "clean Package.swift"
perl -0777 -pi -e '
    # Remove NotesDomain product line.
    s/^[ \t]*\.library\(name: "NotesDomain",[^\n]*\n//mg;

    # Remove the 5 Notes targets (supporting nested parentheses inside target blocks).
    s/^[ \t]*\.(?:target|testTarget)\(\s*name:\s*"(?:Notes|NotesLive|NotesFeature|NotesTests|NotesFeatureTests)"(?:[^()]|\((?:[^()]|\([^()]*\))*\))*\),?\n//mg;

    # Remove Notes targets from AppModules / AppRoot / AppRootTests dependency lists.
    for my $dep (qw(NotesLive NotesFeature Notes)) {
        s/,\s*"\Q$dep\E"//g;
        s/"\Q$dep\E",\s*//g;
        s/"\Q$dep\E"//g;
    }
' Package.swift
swift format format --in-place Package.swift
swift package dump-package >/dev/null || die "Package.swift no longer loads; check git diff Package.swift"

log "clean $XCODE_SCHEME"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
perl -0777 -e '
    my $xml = do { local $/; <> };
    $xml =~ s{[ \t]*<TestableReference\b(?:(?!</TestableReference>).)*?BlueprintIdentifier = "(?:NotesTests|NotesFeatureTests)"(?:(?!</TestableReference>).)*?</TestableReference>\n?}{}sg;
    print $xml;
' "$XCODE_SCHEME" >"$tmp/scheme"
xmllint --noout "$tmp/scheme" || die "$XCODE_SCHEME would stop being well-formed XML; left it alone"
mv "$tmp/scheme" "$XCODE_SCHEME"

log "update AppRoot, MainApp and AppModelTests"
perl -0777 -pi -e '
    s/^import Notes\n//mg;
    s/^[ \t]*public let noteService: any NoteService\n//mg;
    s/,\s*noteService:\s*any NoteService(?:\s*=\s*MockNoteService\(\))?//g;
    s/noteService:\s*any NoteService(?:\s*=\s*MockNoteService\(\))?,\s*//g;
    s/\bnoteService:\s*any NoteService(?:\s*=\s*MockNoteService\(\))?//g;
    s/^[ \t]*self\.noteService = noteService\n//mg;
    s/,\s*noteService:\s*noteService//g;
    s/noteService:\s*noteService,\s*//g;
    s/\bnoteService:\s*noteService//g;
' Sources/AppRoot/AppServices.swift

perl -0777 -pi -e '
    s/^import Notes(?:Feature)?\n//mg;
    s/^[ \t]*public let notes: NotesModel\n//mg;
    s/^[ \t]*notes = NotesModel\(service: services\.noteService\)\n//mg;
    s/\n[ \t]*\/\/\/[^\n]*\n[ \t]*public func makeNotesModel\(\) -> NotesModel \{[^}]*\}\n/\n/s;
' Sources/AppRoot/AppModel.swift

perl -0777 -pi -e '
    s/^import NotesFeature\n//mg;
    s/ \(such as `model\.makeNotesModel\(\)`\)//g;
    s/NotesView\(model: model\.notes\)/Color.clear\n                .frame(minWidth: 480, minHeight: 320)/g;
' Sources/AppRoot/AppScenes.swift

perl -0777 -pi -e '
    s/^import Notes(?:Live)?\n//mg;
    s/,\s*noteService:\s*LiveNoteService\(\)//g;
    s/noteService:\s*LiveNoteService\(\),\s*//g;
    s/\bnoteService:\s*LiveNoteService\(\)//g;
' App/Application/MainApp.swift

perl -0777 -pi -e '
    s/^import Notes(?:Feature)?\n//mg;
    s/\n[ \t]*\@Test func makeNotesModelCreatesIndependentWindowState\(\) async \{.*?\n[ \t]*\}\n/\n/s;
' Tests/AppRootTests/AppModelTests.swift

swift format format --in-place \
    Package.swift \
    Sources/AppRoot/AppServices.swift \
    Sources/AppRoot/AppModel.swift \
    Sources/AppRoot/AppScenes.swift \
    App/Application/MainApp.swift \
    Tests/AppRootTests/AppModelTests.swift

log "trim demo step from add-feature skill"
if [[ -f .agents/skills/add-feature/SKILL.md ]]; then
    perl -0777 -pi -e '
        s/^## 2\. First feature: remove the Notes demo[^\n]*\n.*?(?=^## 3\.)//ms;
        s/^## 3\./## 2./m;
        s/^## 4\./## 3./m;
    ' .agents/skills/add-feature/SKILL.md
fi

# Compound block ensures bash reads the entire tail before removing this scripts/ dir.
{
    log "remove .agents/skills/add-feature/scripts"
    rm -rf -- "$ROOT/.agents/skills/add-feature/scripts"
    log "Notes demo and remove-demo script removed; run make test and make lint to verify"
    exit 0
}
