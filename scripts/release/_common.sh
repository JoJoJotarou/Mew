# Sourced by scripts/release/*.sh: the paths and the signing that only a release needs.
# Everything else (`die`, `log`, the identity, $VERSION) comes from scripts/common.sh,
# which this sources first. Not a script: it has no shebang and no entry point.
# macOS ships bash 3.2: no associative arrays, no mapfile, guard empty arrays.
# shellcheck shell=bash disable=SC2034 # the scripts that source this file read its variables

# shellcheck source=../common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"

ARCHIVE="$DERIVED_DATA/$APP_NAME.xcarchive"
RELEASE_APP="dist/$APP_NAME.app"
RELEASE_DMG="dist/$APP_NAME-$VERSION.dmg"

# Prints SUPublicEDKey from App/Configs/Info.plist, the key installed copies check
# updates against; empty until scripts/setup/sparkle-key.sh writes it.
sparkle_public_key() {
    local key
    key=$(plutil -extract SUPublicEDKey raw App/Configs/Info.plist) ||
        die "no SUPublicEDKey in App/Configs/Info.plist"
    echo "$key"
}

# Prints the codesign identity for Developer ID builds: "-" (ad-hoc) when TEAM_ID is
# empty, otherwise the team's Developer ID Application certificate.
signing_identity() {
    if [[ -z ${TEAM_ID:-} ]]; then
        echo "-"
        return
    fi
    local id
    id=$(find_identity "Developer ID Application")
    [[ -n $id ]] || die "no 'Developer ID Application' identity for team $TEAM_ID in the keychain"
    echo "$id"
}
