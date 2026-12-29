#!/bin/bash
# Makes dist/Volaire.dmg, the download for people who do not build Volaire themselves.
# It is signed with a Developer ID, so its signature shows the name on that certificate, and checked by Apple.
# Once before the first time: xcrun notarytool store-credentials volaire
set -euo pipefail

identity="${VOLAIRE_RELEASE_IDENTITY:?Set it to the fingerprint of your Developer ID Application certificate.}"
profile="${VOLAIRE_NOTARY_PROFILE:-volaire}"
cd "$(dirname "${BASH_SOURCE[0]}")/.."

VOLAIRE_SIGN_IDENTITY="$identity" Scripts/build-app.sh --release
app=dist/Volaire.app
codesign --verify --strict "$app"

work="$(mktemp -d "$PWD/.build/release.XXXXXX")"
trap 'rm -rf "$work"' EXIT

image() {
    rm -rf "$work/image" && mkdir "$work/image"
    ditto "$app" "$work/image/Volaire.app"
    # Opened from the image or from Downloads, macOS would run the app from a hidden, changing place.
    ln -s /Applications "$work/image/Applications"
    hdiutil create -quiet -ov -volname Volaire -srcfolder "$work/image" -format UDZO "$work/Volaire.dmg"
    codesign --sign "$identity" --timestamp "$work/Volaire.dmg"
}

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format json > "$work/answer.json"
    local status id
    status="$(plutil -extract status raw "$work/answer.json")"
    id="$(plutil -extract id raw "$work/answer.json")"
    echo "Apple about ${1##*/}: $status"
    [[ "$status" == Accepted ]] || { xcrun notarytool log "$id" --keychain-profile "$profile" >&2; exit 1; }
}

if ! xcrun notarytool history --keychain-profile "$profile" > /dev/null 2>&1; then
    image
    echo "Everything is ready for Apple's check, but the sign-in \"$profile\" for it is missing or does not work." >&2
    exit 2
fi

# The app gets its own ticket, so it also opens on a Mac without internet.
ditto -c -k --keepParent "$app" "$work/Volaire.zip"
notarize "$work/Volaire.zip"
xcrun stapler staple -q "$app"

image
notarize "$work/Volaire.dmg"
xcrun stapler staple -q "$work/Volaire.dmg"

syspolicy_check distribution "$app"
spctl --assess --type execute "$app"
spctl --assess --type open --context context:primary-signature "$work/Volaire.dmg"
mv -f "$work/Volaire.dmg" dist/Volaire.dmg
echo "Made $PWD/dist/Volaire.dmg"
shasum -a 256 dist/Volaire.dmg
