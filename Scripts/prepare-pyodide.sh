#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$root/Vendor"
runtime="$vendor/PyodideRuntime"
version="314.0.8"
build_id="$version-128m"
archive_sha="9a52704e0ae5b07aaacb8e4fed9f1658e8024694a078695ea45ac79dee4cefcb"
pyodide_license_sha="1f256ecad192880510e84ad60474eab7589218784b9a50bc7ceee34c2b91f1d5"
python_license_sha="b0e25a78cffb43f4d92de8b61ccfa1f1f98ecbc22330b54b5251e7b6ba010231"
assets=(pyodide.mjs pyodide.asm.mjs pyodide.asm.wasm pyodide-lock.json python_stdlib.zip)

ready() {
    [[ -f "$vendor/.pyodide-version" && "$(cat "$vendor/.pyodide-version")" == "$build_id" ]] || return 1
    local file
    for file in "${assets[@]}" LICENSE-Pyodide.txt LICENSE-CPython.txt; do
        [[ -s "$runtime/$file" ]] || return 1
    done
}

if ready; then
    printf 'Pyodide %s is ready.\n' "$version"
    exit 0
fi

work="$(mktemp -d "$vendor/.pyodide-build.XXXXXX")"
trap 'rm -rf "$work"' EXIT

download() {
    local url="$1" path="$2" expected_sha="$3"
    curl --fail --location --retry 3 --silent --show-error "$url" --output "$path"
    local actual_sha
    actual_sha="$(shasum -a 256 "$path" | awk '{ print $1 }')"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
        printf 'Checksum mismatch for %s.\n' "$url" >&2
        return 1
    fi
}

download "https://registry.npmjs.org/pyodide/-/pyodide-$version.tgz" "$work/pyodide.tgz" "$archive_sha"
tar -xzf "$work/pyodide.tgz" -C "$work"
mkdir "$work/PyodideRuntime"
for file in "${assets[@]}"; do
    cp "$work/package/$file" "$work/PyodideRuntime/$file"
done

# The pinned module defines and exports its own memory. Lower its Wasm Memory
# section's maximum from 65,536 to 2,048 pages (128 MiB). Keep its initial size.
python3 - "$work/PyodideRuntime/pyodide.asm.wasm" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
original = path.read_bytes()
memory_section = bytes.fromhex("05 07 01 01 e0 03 80 80 04")
offset = 37_471
if original[offset:offset + len(memory_section)] != memory_section:
    raise SystemExit("Unexpected memory section in the pinned Pyodide module")

capped_section = bytes.fromhex("05 06 01 01 e0 03 80 10")
path.write_bytes(original[:offset] + capped_section + original[offset + len(memory_section):])
PY

download "https://raw.githubusercontent.com/pyodide/pyodide/$version/LICENSE" \
    "$work/PyodideRuntime/LICENSE-Pyodide.txt" "$pyodide_license_sha"
download "https://raw.githubusercontent.com/python/cpython/v3.14.2/LICENSE" \
    "$work/PyodideRuntime/LICENSE-CPython.txt" "$python_license_sha"
chmod 644 "$work/PyodideRuntime/"*

rm -rf "$runtime"
mv "$work/PyodideRuntime" "$runtime"
printf '%s\n' "$build_id" > "$vendor/.pyodide-version"
printf 'Prepared Pyodide %s.\n' "$version"
