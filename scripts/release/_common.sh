# Sourced by scripts/release/*.sh: paths, signing and notarization shared by releases.
# Everything else (`die`, `log`, the identity, $VERSION) comes from scripts/common.sh,
# which this sources first. Not a script: no shebang, no entry point. It defines functions
# only, so publish can source it on Linux.
# macOS ships bash 3.2: no associative arrays, no mapfile, guard empty arrays.
# shellcheck shell=bash disable=SC2034 # scripts read the globals set by use_arch

# shellcheck source=../common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"

RELEASE_ARCHS=(arm64 x86_64)

# use_arch <arch>: validate the arch and set the release path globals.
use_arch() {
    ARCH=${1:-}
    local allowed=${RELEASE_ARCHS[*]}
    [[ -n $ARCH ]] || die "unknown release arch <empty>; use one of: $allowed"
    case " $allowed " in
        *" $ARCH "*) ;;
        *) die "unknown release arch $ARCH; use one of: $allowed" ;;
    esac
    ARCHIVE="$DERIVED_DATA/$APP_NAME-$ARCH.xcarchive"
    APP="dist/$ARCH/$APP_NAME.app"
    DMG="dist/$APP_NAME-$VERSION-$ARCH.dmg"
    APPCAST="dist/appcast-$ARCH.xml"
    DSYM_ZIP="dist/$APP_NAME-$VERSION-$ARCH.dSYM.zip"
}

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

# notarize <path.app|path.dmg>: notarizes and staples a signed file. Without TEAM_ID
# (ad-hoc builds) there is nothing Apple will notarize, so it says so and returns.
# Credentials, first match wins:
#   NOTARY_KEY_PATH + NOTARY_KEY_ID + NOTARY_ISSUER_ID   App Store Connect API key (CI)
#   NOTARY_PROFILE                                       keychain profile from
#                                                        `xcrun notarytool store-credentials`
notarize() {
    local target=${1:?usage: notarize <path.app|path.dmg>}
    [[ -e $target ]] || die "no such file: $target"

    if [[ -z ${TEAM_ID:-} ]]; then
        log "TEAM_ID empty: skipping notarization of $target (ad-hoc build)"
        return
    fi

    local -a auth
    if [[ -n ${NOTARY_KEY_ID:-} ]]; then
        [[ -n ${NOTARY_KEY_PATH:-} && -n ${NOTARY_ISSUER_ID:-} ]] ||
            die "NOTARY_KEY_ID needs NOTARY_KEY_PATH and NOTARY_ISSUER_ID"
        auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    elif [[ -n ${NOTARY_PROFILE:-} ]]; then
        auth=(--keychain-profile "$NOTARY_PROFILE")
    else
        die "set NOTARY_PROFILE (local) or NOTARY_KEY_PATH/NOTARY_KEY_ID/NOTARY_ISSUER_ID (CI)"
    fi

    local tmp submission result status id
    tmp=$(mktemp -d)
    # A subshell keeps this trap from replacing the caller's EXIT trap.
    (
        trap 'rm -rf "$tmp"' EXIT
        case "$target" in
            *.app)
                submission="$tmp/$(basename "$target").zip"
                ditto -c -k --keepParent "$target" "$submission"
                ;;
            *.dmg) submission=$target ;;
            *) die "notarize only handles .app and .dmg" ;;
        esac

        log "notarize $target"
        # The exit code of `submit --wait` does not reflect the verdict; the JSON status does.
        result=$(xcrun notarytool submit "$submission" "${auth[@]}" --wait --output-format json)
        status=$(jq -r .status <<<"$result")
        id=$(jq -r .id <<<"$result")
        if [[ $status != Accepted ]]; then
            xcrun notarytool log "$id" "${auth[@]}" >&2 || true
            die "notarization $status for $target (submission $id)"
        fi

        xcrun stapler staple "$target"
        xcrun stapler validate "$target"
    )
}
