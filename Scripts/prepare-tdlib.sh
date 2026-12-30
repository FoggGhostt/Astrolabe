#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$root/Vendor"
version="1.8.71-96f502d3"
checksum="f5e7e8f6345ede186ceaf7881cc4f06955d3344e819e76f4179a142d2a7eb131"
framework="TDLibFramework.xcframework"

if [[ -f "$vendor/$framework/Info.plist" && -f "$vendor/.tdlib-version" ]] &&
   [[ "$(cat "$vendor/.tdlib-version")" == "$version" ]]; then
    printf 'TDLibFramework.xcframework is ready.\n'
    exit 0
fi

mkdir -p "$vendor"
work="$(mktemp -d "$vendor/.tdlib-build.XXXXXX")"
trap 'rm -rf "$work"' EXIT

archive="${ASTROLABE_TDLIB_ARCHIVE:-$work/TDLibFramework.zip}"
if [[ -z "${ASTROLABE_TDLIB_ARCHIVE:-}" ]]; then
    curl --fail --location --retry 3 --silent --show-error \
        "https://github.com/Swiftgram/TDLibFramework/releases/download/$version/TDLibFramework.zip" \
        --output "$archive"
fi
if [[ "$(shasum -a 256 "$archive" | awk '{ print $1 }')" != "$checksum" ]]; then
    printf 'TDLibFramework archive checksum mismatch.\n' >&2
    exit 1
fi

unzip -q "$archive" "$framework/ios-*/TDLibFramework.framework/*" -d "$work"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcodebuild -create-xcframework \
    -framework "$work/$framework/ios-arm64/TDLibFramework.framework" \
    -framework "$work/$framework/ios-arm64_x86_64-simulator/TDLibFramework.framework" \
    -output "$work/ios/$framework"
rm -rf "$vendor/$framework"
mv "$work/ios/$framework" "$vendor/$framework"
printf '%s\n' "$version" > "$vendor/.tdlib-version"
