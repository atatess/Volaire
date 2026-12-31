#!/bin/bash
# Builds dist/Volaire.app. Signs ad hoc unless a signing identity is supplied.
set -euo pipefail

usage() { echo "usage: Scripts/build-app.sh [--debug | --release] [--candidate | --versioned | --trial]"; }

configuration=debug
output=dist
trial=
flags=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --candidate) output=dist/candidate ;;
        --versioned) output=versioned ;;
        # Reads requests from a file and writes a full record of the work. Never hand this build to anyone.
        --trial) trial=1; flags=(-Xswiftc -DTRIAL --scratch-path .build/trial-build) ;;
        --debug) configuration=debug ;;
        --release) configuration=release ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; exit 64 ;;
    esac
    shift
done
# Whatever else was asked for, it never ends up where a build for others belongs, or where Spotlight finds it.
[[ -n "$trial" ]] && output=.build/test-app

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

if [[ "$output" == versioned ]]; then
    version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Invalid app version." >&2; exit 1; }
    output="dist/${version%.*}"
fi

swift build --configuration "$configuration" --product Volaire ${flags[@]+"${flags[@]}"}
bin_path="$(swift build --configuration "$configuration" --show-bin-path ${flags[@]+"${flags[@]}"})"

# Assemble and sign in a staging directory so a failure keeps the previous app.
mkdir -p "$root/.build"
work="$(mktemp -d "$root/.build/bundle.XXXXXX")"
trap 'rm -rf "$work"' EXIT
staging="$work/Volaire.app"
contents="$staging/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

cp "$bin_path/Volaire" "$contents/MacOS/Volaire"
# The debug information names the folders of the Mac it was built on.
if [[ "$configuration" == release ]]; then
    xcrun strip -S "$contents/MacOS/Volaire"
    if grep -aqF "$root/" "$contents/MacOS/Volaire"; then echo "The app names the folder it was built in. Is there a #filePath outside of #if DEBUG?" >&2; exit 1; fi
fi
cp Resources/Info.plist "$contents/Info.plist"
# What the guess about whom words are for has learned. See Scripts/hunch.
cp Resources/Hunch.bin "$contents/Resources/Hunch.bin"
# What reads English speech, with its licences. See Vendor/TinyASR.
cp -R Resources/Speech "$contents/Resources/Speech"
printf 'APPL????' > "$contents/PkgInfo"

# SwiftPM resource bundles, if any target declares resources.
for bundle in "$bin_path"/*.bundle; do
    [[ -d "$bundle" ]] && cp -R "$bundle" "$contents/Resources/"
done

swift -module-cache-path "$root/.build/icon-module-cache" Scripts/make-icon.swift "$work/AppIcon.iconset"
iconutil --convert icns --output "$contents/Resources/AppIcon.icns" "$work/AppIcon.iconset"

plutil -lint -s "$contents/Info.plist"
# The hardened runtime keeps other programs from loading code into an app that may use the whole Mac.
# Under it, the microphone needs an entitlement as well as the user's permission.
codesign --force --options runtime --entitlements Resources/Volaire.entitlements --sign "${VOLAIRE_SIGN_IDENTITY:--}" "$staging"
codesign --verify --strict "$staging"

app="$root/$output/Volaire.app"
if [[ -L "$root/dist" || -L "$root/.build" || -L "$root/$output" || -L "$app" ]]; then
    echo "Refusing to replace a symlink in the output path." >&2
    exit 1
fi
mkdir -p "$root/$output"
if [[ -e "$app" ]]; then
    if [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != "app.volaire.mac" ]]; then
        echo "Existing output is not a Volaire build." >&2
        exit 1
    fi
    mv "$app" "$work/previous.app"
fi
if ! mv "$staging" "$app"; then
    if [[ -d "$work/previous.app" ]]; then mv "$work/previous.app" "$app"; fi
    exit 1
fi
echo "Built $app ($configuration)"
