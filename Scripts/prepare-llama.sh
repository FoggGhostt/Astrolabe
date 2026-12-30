#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$root/Vendor"
revision="499cfcc9dbe3fe36309d4e27e983775fda00f70f"
archive_sha="9d6b2cdb21285709122c7f956fbfeba881f454bc6183b0b89614d74df50d94fc"
sim_arch="$(uname -m)"
bridge_sha="$(cat "$root/Scripts/astrolabe-chat.h" "$root/Scripts/astrolabe-chat.cpp" | shasum -a 256 | awk '{ print $1 }')"
build_id="${revision}-${sim_arch}-3-${bridge_sha}"

if [[ -f "$vendor/llama.xcframework/Info.plist" && -f "$vendor/.llama-build-id" ]] &&
   [[ "$(cat "$vendor/.llama-build-id")" == "$build_id" ]]; then
    printf 'llama.xcframework is ready.\n'
    exit 0
fi

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcodebuild -version
if ! command -v cmake >/dev/null; then
    printf 'Install CMake (brew install cmake), then run this script again.\n' >&2
    exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/localmodels-build.XXXXXX")"
trap 'rm -rf "$work"' EXIT

archive="${LOCALMODELS_LLAMA_ARCHIVE:-$work/llama.tar.gz}"
if [[ -z "${LOCALMODELS_LLAMA_ARCHIVE:-}" ]]; then
    curl --fail --location --retry 3 --silent --show-error \
        "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/$revision" --output "$archive"
fi
actual_sha="$(shasum -a 256 "$archive" | awk '{ print $1 }')"
if [[ "$actual_sha" != "$archive_sha" ]]; then
    printf 'llama.cpp archive checksum mismatch.\n' >&2
    exit 1
fi
mkdir -p "$work/src"
tar -xzf "$archive" --strip-components=1 -C "$work/src"
cp "$root/Scripts/astrolabe-chat."{h,cpp} "$work/src/common/"
printf '\ntarget_sources(llama-common PRIVATE astrolabe-chat.cpp)\n' >> "$work/src/common/CMakeLists.txt"

jobs="$(( $(sysctl -n hw.logicalcpu) / 2 ))"
if [[ "$jobs" -lt 1 ]]; then jobs=1; fi
if [[ "$jobs" -gt 6 ]]; then jobs=6; fi

build_slice() {
    local sdk="$1"
    local arch="$2"
    local metal="$3"
    local build="$work/$sdk/build"
    local framework="$work/$sdk/llama.framework"
    local header
    local libraries=()

    cmake -S "$work/src" -B "$build" -G Xcode \
        -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 \
        -DCMAKE_XCODE_ATTRIBUTE_SUPPORTED_PLATFORMS="$sdk" \
        -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO \
        -DCMAKE_XCODE_ATTRIBUTE_DEBUG_INFORMATION_FORMAT=dwarf \
        -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_COMMON=ON -DLLAMA_BUILD_APP=OFF \
        -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TOOLS=OFF \
        -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_MTMD=ON -DMTMD_VIDEO=OFF -DLLAMA_OPENSSL=OFF \
        -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_BLAS=OFF -DGGML_CCACHE=OFF \
        -DGGML_METAL="$metal" -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_METAL_TARGET_OS=ios
    cmake --build "$build" --config Release --target mtmd llama-common -j "$jobs" -- -quiet

    mkdir -p "$framework/Headers" "$framework/Modules"
    while IFS= read -r -d '' library; do
        libraries+=("$library")
    done < <(find "$build" -name 'lib*.a' -print0)
    xcrun libtool -static -o "$framework/llama" "${libraries[@]}"
    cp "$work/src/include/llama.h" "$framework/Headers/"
    cp "$work/src/common/astrolabe-chat.h" "$framework/Headers/"
    cp "$work/src/tools/mtmd/"{mtmd.h,mtmd-helper.h} "$framework/Headers/"
    for header in ggml.h ggml-cpu.h ggml-backend.h ggml-opt.h ggml-alloc.h gguf.h; do
        cp "$work/src/ggml/include/$header" "$framework/Headers/"
    done
    cat > "$framework/Modules/module.modulemap" <<'MODULE'
framework module llama {
    umbrella header "llama.h"
    header "astrolabe-chat.h"
    header "mtmd.h"
    header "mtmd-helper.h"
    export *
    link "c++"
    link framework "Accelerate"
    link framework "Foundation"
    link framework "Metal"
}
MODULE
    cat > "$framework/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>llama</string>
    <key>CFBundleIdentifier</key>
    <string>org.ggml.llama</string>
    <key>CFBundleName</key>
    <string>llama</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>MinimumOSVersion</key>
    <string>17.0</string>
</dict>
</plist>
PLIST
}

build_slice iphonesimulator "$sim_arch" OFF >"$work/iphonesimulator.log" 2>&1 &
sim_pid=$!
build_slice iphoneos arm64 ON >"$work/iphoneos.log" 2>&1 &
device_pid=$!
printf 'Building llama.cpp for the iOS Simulator and iPhone.\n'

status=0
if ! wait "$sim_pid"; then
    cat "$work/iphonesimulator.log" >&2
    status=1
fi
if ! wait "$device_pid"; then
    cat "$work/iphoneos.log" >&2
    status=1
fi
if [[ "$status" != 0 ]]; then exit "$status"; fi

xcodebuild -create-xcframework \
    -framework "$work/iphonesimulator/llama.framework" \
    -framework "$work/iphoneos/llama.framework" \
    -output "$work/llama.xcframework"
mkdir -p "$vendor"
rm -rf "$vendor/llama.xcframework"
mv "$work/llama.xcframework" "$vendor/llama.xcframework"
printf '%s\n' "$build_id" > "$vendor/.llama-build-id"
