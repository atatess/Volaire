#!/bin/bash
# Builds Vendor/TinyASR/TinyASR.xcframework from the source beside it. Only needed after a change to that source.
# RUSTC names the compiler. The same source and compiler give the same bytes, in any folder.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../Vendor/TinyASR"
rustc="${RUSTC:-rustc}"
made_with="rustc 1.101.0"
[[ "$("$rustc" --version)" == "$made_with "* ]] || echo "Not $made_with, so the bytes will differ from the ones in the repository." >&2

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
"$rustc" --edition 2024 --crate-name tinyasr --crate-type staticlib --cfg 'feature="c-api"' --cap-lints allow \
    --target aarch64-apple-darwin -C opt-level=3 -C codegen-units=1 -C panic=abort -C lto=fat -C target-cpu=apple-m1 -C strip=symbols \
    --remap-path-prefix "$PWD=TinyASR" -o "$work/all.a" src/lib.rs

# It needs nothing but the C library of macOS. What Rust adds for other systems stays out.
(cd "$work" && ar x all.a "$(ar t all.a | grep '\.tinyasr\.')" && mv ./*.tinyasr.*.o tinyasr.o && ZERO_AR_DATE=1 libtool -static -D -o libtinyasr.a tinyasr.o)
xcodebuild -create-xcframework -library "$work/libtinyasr.a" -headers include -output "$work/TinyASR.xcframework" > /dev/null
rm -rf TinyASR.xcframework
mv "$work/TinyASR.xcframework" TinyASR.xcframework
shasum -a 256 TinyASR.xcframework/*/libtinyasr.a
