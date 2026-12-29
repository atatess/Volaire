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
shelf="$(mktemp -d)"
trap '[[ -n "${device:-}" ]] && hdiutil detach -quiet -force "$device"; rm -rf "$work" "$shelf"' EXIT

# The window that people see: Volaire on the left, Applications on the right, and the way between them.
image() {
    # Finder writes the place of this file into the window's description, so it must not be in somebody's home folder.
    local disk="$shelf/disk.dmg" mounted
    swift -module-cache-path .build/icon-module-cache Scripts/make-backdrop.swift "$work/backdrop.tiff"
    swift -module-cache-path .build/icon-module-cache Scripts/make-icon.swift "$work/Disk.iconset" --round
    iconutil --convert icns --output "$work/Disk.icns" "$work/Disk.iconset"

    # Finder remembers the picture by the name of the disk, so no other one may have it.
    [[ -e /Volumes/Volaire ]] && { echo "Eject the disk “Volaire” first." >&2; exit 1; }
    hdiutil create -quiet -ov -volname Volaire -fs HFS+ -size "$(($(du -sm "$app" | cut -f1) + 20))m" "$disk"
    mounted="$(hdiutil attach "$disk" -readwrite -noverify -noautoopen | grep Apple_HFS)"
    device="${mounted%%[[:space:]]*}"
    [[ "$mounted" == *$'\t'/Volumes/Volaire ]] || { echo "Another disk is called “Volaire”." >&2; exit 1; }
    ditto "$app" /Volumes/Volaire/Volaire.app
    # Opened from the image or from Downloads, macOS would run the app from a hidden, changing place.
    ln -s /Applications /Volumes/Volaire/Applications
    mkdir /Volumes/Volaire/.background
    cp "$work/backdrop.tiff" /Volumes/Volaire/.background/
    cp "$work/Disk.icns" /Volumes/Volaire/.VolumeIcon.icns
    arrange
    # Finder throws the icon away when it writes down the window.
    cp "$work/Disk.icns" /Volumes/Volaire/.VolumeIcon.icns
    SetFile -a C /Volumes/Volaire
    chmod -Rf go-w /Volumes/Volaire || true
    rm -rf /Volumes/Volaire/.fseventsd /Volumes/Volaire/.Trashes
    sync
    hdiutil detach -quiet "$device" || { sleep 3; hdiutil detach -quiet -force "$device"; }
    device=
    hdiutil convert -quiet -ov "$disk" -format ULFO -o "$work/Volaire.dmg"
    codesign --sign "$identity" --timestamp "$work/Volaire.dmg"
}

# Only Finder can write down how a window looks. The places are the same as in Scripts/make-backdrop.swift.
arrange() {
    osascript > /dev/null <<'END'
tell application "Finder"
    tell disk "Volaire"
        open
        delay 0.5
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set pathbar visible of container window to false
        delay 0.5
        set looks to the icon view options of container window
        set arrangement of looks to not arranged
        set icon size of looks to 128
        set text size of looks to 13
        set background picture of looks to file ".background:backdrop.tiff"
        set position of item "Volaire.app" to {165, 226}
        set position of item "Applications" to {495, 226}
        -- For people who let Finder show hidden files.
        repeat with extra in {".background", ".VolumeIcon.icns", ".DS_Store", ".fseventsd"}
            try
                set position of item extra to {165, 900}
            end try
        end repeat
        set the bounds of container window to {300, 160, 960, 612}
        update without registering applications
        delay 1
        set the bounds of container window to {300, 160, 960, 612}
        delay 1
        close
    end tell
end tell
END
    # It can write the file before it knows about the picture.
    for _ in {1..20}; do grep -aqs backdrop.tiff /Volumes/Volaire/.DS_Store && return; sleep 0.5; done
    echo "Finder has not saved the window." >&2
    exit 1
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
