#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$root/Vendor"
runtime="$vendor/LaTeXRuntime"
engine_version="0.2.2"
release_id="tl2026-0cc2592f50103429"
release_url="https://packages.siglum.org/releases/$release_id"
manifest_sha="ad16c58e79097e14a148a913adadca9797f6228b7468426ad18b032193f79198"
recipe_sha="$(shasum -a 256 "${BASH_SOURCE[0]}" | awk '{ print $1 }')"
build_id="$release_id-$recipe_sha"

ready() {
    [[ -f "$vendor/.latex-version" && "$(cat "$vendor/.latex-version")" == "$build_id" ]] &&
        (cd "$runtime" && shasum -a 256 -c --status SHA256SUMS)
}

if ready; then
    printf 'Siglum %s is ready.\n' "$engine_version"
    exit 0
fi

mkdir -p "$vendor"
work="$(mktemp -d "$vendor/.latex-build.XXXXXX")"
trap 'rm -rf "$work"' EXIT
output="$work/LaTeXRuntime"
mkdir -p "$output"/{api/texlive,bundles,filesystem,licenses,siglum,wasm}

download() {
    local url="$1" destination="$2" expected_sha="$3"
    local installed="$runtime/${destination#"$output/"}"
    if [[ "$destination" == "$output/"* && -f "$installed" &&
          "$(shasum -a 256 "$installed" | awk '{ print $1 }')" == "$expected_sha" ]]; then
        cp "$installed" "$destination"
        return
    fi
    curl --fail --location --retry 3 --silent --show-error --connect-timeout 15 --max-time 120 \
        "$url" --output "$destination"
    local actual_sha
    actual_sha="$(shasum -a 256 "$destination" | awk '{ print $1 }')"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
        printf 'Checksum mismatch for %s.\n' "$url" >&2
        return 1
    fi
}

unpack_npm() {
    local package_name="$1" url="$2" expected_sha="$3"
    download "$url" "$work/$package_name.tgz" "$expected_sha"
    mkdir "$work/$package_name"
    tar -xzf "$work/$package_name.tgz" -C "$work/$package_name" --strip-components=1
}

unpack_npm engine "https://registry.npmjs.org/@siglum/engine/-/engine-$engine_version.tgz" \
    "7ece3a28307a66b72cc08c1aac526348f34c5259a54e1907aed05a24c5e29b95"
unpack_npm filesystem "https://registry.npmjs.org/@siglum/filesystem/-/filesystem-0.3.1.tgz" \
    "8ff828453abb77aee6e257dd40b6f42bcb5442c7b4f89020baceda27643e878f"
unpack_npm fflate "https://registry.npmjs.org/fflate/-/fflate-0.8.2.tgz" \
    "61fd5061e2fc8e5e3e3129f7f2fec7bd78a313e1bf4becbf1cc1cc9998d141dc"

cp "$work/engine/src/"*.js "$output/siglum/"
cp "$work/filesystem/dist/"*.js "$output/filesystem/"
cp "$work/fflate/esm/browser.js" "$output/filesystem/fflate.js"
cp "$work/engine/LICENSE" "$output/licenses/Siglum.txt"
cp "$work/filesystem/LICENSE" "$output/licenses/Siglum-Filesystem.txt"
cp "$work/fflate/LICENSE" "$output/licenses/fflate.txt"
printf 'export { SiglumCompiler } from "./siglum/compiler.js";\n' > "$output/engine.js"

# WKWebView loads browser modules directly. Resolve npm imports to bundled files
# and use Siglum's built-in fallback for its optional BLAKE3 cache hash.
python3 - "$output" <<'PY'
import sys
from pathlib import Path

output = Path(sys.argv[1])
replacements = [
    ("siglum/compiler.js", "from '@siglum/filesystem'", "from '../filesystem/index.js'"),
    ("siglum/ctan.js", "from '@siglum/filesystem'", "from '../filesystem/index.js'"),
    ("siglum/storage.js", "from '@siglum/filesystem'", "from '../filesystem/index.js'"),
    ("siglum/hash.js", "import('blake3-wasm/browser.js')", "Promise.reject(new Error('Optional BLAKE3 acceleration is unavailable'))"),
    # Keep TeX auxiliary files isolated when the caller opts out of document caching.
    ("siglum/compiler.js", "const auxCache = await getAuxCache(auxCacheKey);",
     "const auxCache = useCache ? await getAuxCache(auxCacheKey) : null;"),
    ("siglum/compiler.js", "if (result.auxFilesToCache) {", "if (useCache && result.auxFilesToCache) {"),
    ("filesystem/compression.js", "import('fflate')", "import('./fflate.js')"),
]
for name, original, replacement in replacements:
    path = output / name
    source = path.read_text(encoding="utf-8")
    if source.count(original) != 1:
        raise SystemExit(f"Unexpected source in pinned module {name}")
    path.write_text(source.replace(original, replacement), encoding="utf-8")
PY

download "$release_url/runtime.json" "$output/runtime.json" "$manifest_sha"

# These are the standard pdfLaTeX bundles and commonly used extensions.
# Other collections can be fetched on demand from this release.
python3 - "$output/runtime.json" "$release_id" "$engine_version" > "$work/assets.tsv" <<'PY'
import json
import re
import sys
from pathlib import Path

manifest = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
if manifest["releaseId"] != sys.argv[2] or manifest["engineVersion"] != sys.argv[3]:
    raise SystemExit("Unexpected Siglum runtime identity")

runtime_files = ["worker.js", "xzwasm.js", "wasm/busytex.js", "wasm/busytex.wasm"]
bundle_files = [
    "bundles.json",
    "file-manifest.json",
    "file-to-package.json",
    "font-file-to-package.json",
    "package-map.json",
    "bundle-deps.json",
    "package-deps.json",
    "texlive-packages.lock.json",
]
bundles = [
    "core", "fmt-pdflatex", "l3", "fonts-cm",
    "fonts-lm-type1", "fonts-lm-tfm", "fonts-misc",
    "dvips", "extra-maps",
    "amsmath", "graphics", "hyperref", "babel", "bibtex",
    "fonts-cyrillic", "fonts-cmextra", "fonts-symbols", "utils",
    "tex-generic", "tex-latex-misc", "extra",
]
for bundle in bundles:
    bundle_files.extend([f"{bundle}.meta.json", f"{bundle}.data.gz"])

for prefix, names in [("", runtime_files), ("bundles/", bundle_files)]:
    for name in names:
        metadata = manifest["files"][name]
        digest, size = metadata["sha256"], metadata["size"]
        if not re.fullmatch(r"[a-f0-9]{64}", digest) or type(size) is not int or size < 1:
            raise SystemExit(f"Invalid manifest entry for {name}")
        print(f"{prefix}{name}\t{digest}\t{size}")
PY

printf 'Fetching the pinned TeX Live runtime and standard packages…\n'
while IFS=$'\t' read -r asset digest size; do
    download "$release_url/$asset" "$output/$asset" "$digest"
    if [[ "$(wc -c < "$output/$asset" | tr -d '[:space:]')" != "$size" ]]; then
        printf 'Unexpected size for %s.\n' "$asset" >&2
        exit 1
    fi
done < "$work/assets.tsv"

# The package API serves TeX Live archives without filename extensions.
# Include standard Cyrillic fonts and common document packages for offline use.
while read -r package digest; do
    download "$release_url/api/texlive/$package" "$output/api/texlive/$package" "$digest"
done <<'PACKAGES'
cyrillic c41a4015b43948ab104e397c24f55750e5b11619ba249a86b78e3b91d538a2a9
babel-russian 5962e93e52acb95a13705a9534bdef6faf3fcc89ba36f97cd85af15a94e83679
cmap cd6661b64d1859851b451b0d2461da77a8b3839056ba6210d4b1a35da4209edb
libertinus-type1 2a3d44e72ec7a147042d4f4e4664bdb76d61bb977ed9bca5f81972245b4862bf
lh eb1f4ef2e7ccd737f1c5463e43e49bc4ce6f69a9f0de6aeb1157446f1c7c22f8
lhcyr e414d8dc28d0ec03c96ae13d9f6d98834487f8066ab543827d93ab7d020617fc
xkeyval b9ff864c4f6e029b20c4f15f26a378bc9c089016225d4e19949af939259e0161
fontaxes 8672eb456882f0acfcb6e99e2124ed1d665ec9907f50e7ca18222e1c56d44c15
epstopdf-pkg 63a643ef70d86823d3814ab94462c10a8cf842775f3416c623362342a666031c
geometry bdb2648c523a5cc329dad25c2a45b7022c85b4b0f5c715d3958c6bbb80d69d98
booktabs a5a9ed5c865f6aad4cd197f189f796f87b272bf9e0ebd2851debca2eef5fb613
pgf 901912098c641860184ec2e1ad53f4bfedfc6a7fbd802d14947bef3d7afa65ee
xcolor 081d28d119901fca408b82a4c12862ed829e45f14a8678034ef02f8ecfd5da54
listings ba1a9cdb71d04dfbacf5ce3db3769d84849956595ab092e5cfd23082787b57c2
iftex 39a2c498d55f19448ed7ac26c2143943669a0e4d99e8b804ba975889c3d86ec8
PACKAGES

download "https://raw.githubusercontent.com/alerque/libertinus/v7.051/OFL.txt" \
    "$output/licenses/Libertinus-OFL.txt" "9aeecc8107c489ec1ec0068b0313e531a760edf3493705b32ab8ab8215a8794e"
download "https://www.tug.org/texlive/LICENSE.TL" "$output/licenses/TeX-Live.txt" \
    "8147ff504e6d7d89a7c42d5c3dfbaa8705ad17f72c82a5c1bce5f4f0ee8b2fb7"
download "https://raw.githubusercontent.com/spdx/license-list-data/v3.26.0/text/LGPL-2.1-only.txt" \
    "$output/licenses/LGPL-2.1.txt" "5749785c8bdefafcb5d798270ed0a967036fe2ca63dcedade1627565dfef81d2"
download "https://www.gnu.org/licenses/old-licenses/gpl-2.0.txt" "$output/licenses/GPL-2.0.txt" \
    "edaef632cbb643e4e7a221717a6c441a4c1a7c918e6e4d56debc3d8739b233f6"
download "https://raw.githubusercontent.com/spdx/license-list-data/v3.26.0/text/LPPL-1.3c.txt" \
    "$output/licenses/LPPL-1.3c.txt" "f0f307427080e67974f58f6b7f732039a966b3a7ae480dedee3275907104ac1f"

cat > "$output/licenses/NOTICE.txt" <<EOF
Siglum Engine $engine_version and Siglum Filesystem 0.3.1 are distributed under the MIT license.
https://github.com/SiglumProject/siglum/tree/v$engine_version
https://github.com/SiglumProject/siglum-filesystem
Astrolabe resolves npm imports locally, uses Siglum's fallback document hash, and
disables auxiliary caching when a compilation disables document caching.

The original BusyTeX build code is MIT. The linked binary and TeX Live data include
components under their own licenses. See TeX-Live.txt and the upstream source
and package notices for the copyright and redistribution terms of each component.
https://github.com/busytex/busytex
https://github.com/SiglumProject/busytex/tree/a8028d0aec939ec3778c526c09d3d35669c984bf
https://github.com/TeX-Live/texlive-source/tree/f26cc5ed05a1f784d1e694fe5b9cfc3ce992c03d
https://tug.org/texlive/
https://ctan.org/
$release_url/runtime.json

xzwasm is Copyright Steve Sanderson (MIT). Its embedded third-party acknowledgments
are in xzwasm.js.
https://github.com/SteveSanderson/xzwasm

fflate 0.8.2 is distributed under the MIT license.
https://github.com/101arrowz/fflate

The Libertinus Type1 package declares GPL-2.0, OFL-1.1 and LPPL licenses.
The package's tlpkg metadata and copyright notices are included in its archive.
https://ctan.org/pkg/libertinus-type1
https://github.com/alerque/libertinus
EOF

(
    cd "$output"
    find . -type f ! -name SHA256SUMS -print | LC_ALL=C sort | while IFS= read -r file; do
        chmod 644 "$file"
        shasum -a 256 "$file"
    done > SHA256SUMS
)

rm -rf "$runtime"
mv "$output" "$runtime"
printf '%s\n' "$build_id" > "$vendor/.latex-version"
printf 'Prepared Siglum %s (%s).\n' "$engine_version" "$release_id"
