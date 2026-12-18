#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vendor="$root/Vendor"
runtime="$vendor/LaTeXRuntime"
engine_version="0.2.2"
release_id="tl2026-0cc2592f50103429"
release_url="https://packages.siglum.org/releases/$release_id"
manifest_sha="ad16c58e79097e14a148a913adadca9797f6228b7468426ad18b032193f79198"
lh_metrics="$root/Scripts/LaTeXFonts/lh-t2a-metrics.tar.xz"
lh_metrics_sha="7655bc01b1e1ffa83b106ddd71bc8629950b11a221aafb2725a77994170cc07e"
pdf_format="$root/Scripts/LaTeXFonts/pdflatex-ru1.fmt.gz"
pdf_format_sha="ba44bacef0c7f70ea388b3faf2d15d08ff8a734545c41fdcb5c2a927e743d33c"
recipe_sha="$(shasum -a 256 "${BASH_SOURCE[0]}" | awk '{ print $1 }')"
build_id="$release_id-$recipe_sha"

if [[ ! -f "$lh_metrics" || "$(shasum -a 256 "$lh_metrics" | awk '{ print $1 }')" != "$lh_metrics_sha" ]]; then
    printf 'Missing or invalid prepared Cyrillic font metrics.\n' >&2
    exit 1
fi
if [[ ! -f "$pdf_format" || "$(shasum -a 256 "$pdf_format" | awk '{ print $1 }')" != "$pdf_format_sha" ]]; then
    printf 'Missing or invalid prepared Russian pdfLaTeX format.\n' >&2
    exit 1
fi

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
    # Precompiled preamble formats from earlier versions lack Russian patterns.
    ("siglum/compiler.js", "this.runtimeKey = this.wasmUrl.match(/\\/releases\\/(tl2026-[a-f0-9]{16})(?:\\/|$)/)?.[1] || 'tl2026-r1';",
     "this.runtimeKey = (this.wasmUrl.match(/\\/releases\\/(tl2026-[a-f0-9]{16})(?:\\/|$)/)?.[1] || 'tl2026-r1') + '-ru1';"),
    # Load the new format's renamed bundle and adjusted offsets, leaving cached
    # unchanged static bundles available.
    ("siglum/storage.js", "const MANIFEST_CACHE_VERSION = 7;", "const MANIFEST_CACHE_VERSION = 8;"),
    # Retry negative records and LH caches from before the bundled metrics were
    # added, without invalidating unrelated installed packages.
    ("siglum/ctan.js", "if (meta.notFound) return { notFound: true };",
     "if (meta.notFound || (packageName === 'lh' && !meta.files?.includes('/texlive/texmf-dist/fonts/tfm/lh/lh-t2a/larm1440.tfm'))) return null;"),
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

# These are the standard pdfLaTeX bundles, including the scalable T2*/X2
# Computer Modern fonts, and commonly used extensions.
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
    "fonts-cyrillic", "fonts-cmextra", "cm-super", "fonts-euler", "fonts-symbols", "utils",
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

# pdfTeX cannot extend the hyphenation trie after a format has been dumped.
# Use the versioned format generated with the pinned BusyTeX binary and original
# kernel sources, preserving its original languages and adding Russian patterns.
# Rename the local bundle so old OPFS bundle-cache entries cannot shadow it.
python3 - "$output/bundles" "$pdf_format" <<'PY'
import gzip
import json
import shutil
import sys
from pathlib import Path

bundles, artifact = map(Path, sys.argv[1:])
old_name, new_name = 'fmt-pdflatex', 'fmt-pdflatex-ru1'
metadata_path = bundles / f'{old_name}.meta.json'
metadata = json.loads(metadata_path.read_text(encoding='utf-8'))
if metadata['name'] != old_name or len(metadata['files']) != 1:
    raise SystemExit('Unexpected upstream pdfLaTeX format bundle')
entry = metadata['files'][0]
if entry['name'] != 'pdflatex.fmt' or entry['start'] != 0:
    raise SystemExit('Unexpected upstream pdfLaTeX format entry')
length = len(gzip.decompress(artifact.read_bytes()))
metadata['name'] = new_name
metadata['totalSize'] = entry['end'] = length
shutil.copyfile(artifact, bundles / f'{new_name}.data.gz')
(bundles / f'{new_name}.meta.json').write_text(json.dumps(metadata, indent=2), encoding='utf-8')

file_manifest_path = bundles / 'file-manifest.json'
file_manifest = json.loads(file_manifest_path.read_text(encoding='utf-8'))
file_entry = file_manifest[f"{entry['path']}/{entry['name']}"]
if file_entry['bundle'] != old_name or file_entry['start'] != 0:
    raise SystemExit('Unexpected upstream pdfLaTeX file-manifest entry')
file_entry['bundle'], file_entry['end'] = new_name, length
file_manifest_path.write_text(json.dumps(file_manifest, separators=(',', ':')), encoding='utf-8')

registry_path = bundles / 'bundles.json'
registry = json.loads(registry_path.read_text(encoding='utf-8'))
old_entry = registry['bundles'].pop(old_name)
old_entry['size'] = length
registry['bundles'][new_name] = old_entry
required = registry['engines']['pdflatex']['required']
required[required.index(old_name)] = new_name
registry_path.write_text(json.dumps(registry, indent=2), encoding='utf-8')
metadata_path.unlink()
(bundles / f'{old_name}.data.gz').unlink()
PY

# The package API serves TeX Live archives without filename extensions.
# Include Cyrillic font encodings, Russian typography and hyphenation, UTF-8
# helpers, and serif, sans serif and monospace fonts with Cyrillic glyphs.
while read -r package digest; do
    download "$release_url/api/texlive/$package" "$output/api/texlive/$package" "$digest"
done <<'PACKAGES'
cyrillic c41a4015b43948ab104e397c24f55750e5b11619ba249a86b78e3b91d538a2a9
babel-russian 5962e93e52acb95a13705a9534bdef6faf3fcc89ba36f97cd85af15a94e83679
babel-ukrainian 84024e3a7c4fc6c2105410bf1aec163b1a41bec43ff2306f61289b04b6b7b1bb
babel-bulgarian 1e8897dd18e5b00c90abe49c455873daae52e231bb3057e95e9ce1a1b6e2352f
babel-serbian 21648b726f4e984d7a7e3a4177531e66e9d27e80e44abe3e3d1bfa62a8133e2e
hyphen-russian 0886909c81731d7a51636f831fac58ff19317d2f1f81a87953090bb13aef9a8a
hyph-utf8 bb7ddfa4129050cd5d446ecad5bf033c9be3ee2a5614e0035c344a0323f6d344
hyphen-base fe8136043cf4f3a9b2750066e031fee12e0a2d15724aa484abd0b4ca1fbf6f8b
ruhyphen 09a5ee8b916df34c038574d78fb090b1a22d479f318c72e554617fa59504b3f7
cmap cd6661b64d1859851b451b0d2461da77a8b3839056ba6210d4b1a35da4209edb
libertinus-type1 2a3d44e72ec7a147042d4f4e4664bdb76d61bb977ed9bca5f81972245b4862bf
lh eb1f4ef2e7ccd737f1c5463e43e49bc4ce6f69a9f0de6aeb1157446f1c7c22f8
lhcyr e414d8dc28d0ec03c96ae13d9f6d98834487f8066ab543827d93ab7d020617fc
t2 b58966fcb138e6b0e6f3a59f3b25b2567fcb30fa60f770ae8b61ccff14553b24
ucs 3a834334a3b62434aa3693fbc8697ee9f76d7f536f70eb5026ec78dfa23794ab
newunicodechar cfa21600693b3b92150e9d7131691971752b2c65443ed0417db1e1ad92a42261
tempora 16b12138f520d65eee2bcc5194302d22ed7e42d78895034203f733ceabbf8947
paratype 9573d53cbaf65a929c2ff91013faab54c473d26c1b696b4024c4cb1f1003e6f5
dejavu d63ba36f69865b53c83aee9a6ceb9aeea2b8d3ab413ad6ab959a1beeae438462
greek-fontenc d28e3dde9d04ab9290c39a21aec6fb76896d7fc4790b62da1f8c4229dc7fce73
cbfonts-fd 610a9dac3e190bb610ea6c3d7fa7702af14ebe9a30ffce0e3caa192ebb8419af
textgreek 807f00889ecfcbe83e7d124f8cd6ebb870a1e2c846691b0e7380c35a22acfd96
was 227c57de96cc8ade23e158b475ccfaa534150f9c63f973454bdc5a30e4ccd0f1
accsupp be59d19395cf10648be1d5e8caa207e43393a95c8e223e9e3e3222a154ac57d5
xkeyval b9ff864c4f6e029b20c4f15f26a378bc9c089016225d4e19949af939259e0161
fontaxes 8672eb456882f0acfcb6e99e2124ed1d665ec9907f50e7ca18222e1c56d44c15
epstopdf-pkg 63a643ef70d86823d3814ab94462c10a8cf842775f3416c623362342a666031c
geometry bdb2648c523a5cc329dad25c2a45b7022c85b4b0f5c715d3958c6bbb80d69d98
booktabs a5a9ed5c865f6aad4cd197f189f796f87b272bf9e0ebd2851debca2eef5fb613
pgf 901912098c641860184ec2e1ad53f4bfedfc6a7fbd802d14947bef3d7afa65ee
xcolor 081d28d119901fca408b82a4c12862ed829e45f14a8678034ef02f8ecfd5da54
listings ba1a9cdb71d04dfbacf5ce3db3769d84849956595ab092e5cfd23082787b57c2
listingsutf8 76e727804662263cc29bb0f06882291d2849cfe74761f93ae22bdb3f58ef13aa
fancyvrb 1ea299797a36191f35223d79c37439c58a02ff34a5fa073949f2a0d5e3dfeaf9
fvextra d466fcc7ac073a7d3831523b0d8a954c9d220072572900143d9a75611af3525b
lineno 1693bb2e9dcb7d84c93596d939ba48914b9217b84354a43124c51320c2c6b837
upquote f6b51f32fa865d979b1f78c5aebe1d545a55264cb78e484b59d06cabc6dd32dc
csquotes 0c686d03f9edcc03842e8387d34a7378d4d0a570f75515cc9b45c17c67325210
pdfcolmk 3056360ae3ec967c4a47b976371e628c70fae3b3a11196087373654b477c365a
pdfcol 91006383de0aa2244953c9d1aca8213316119c8359b836a47a0fc0cbb0b46188
caption ef4ae6ef70f095847d55bc407f8d55517856d33c2bcf2010e79988ac80b11acc
ragged2e 2f34511fd759595069795aeb11f9cc9d917072fead6b031975cc5898200b4762
newfloat a7081874b81036c7d236d3f42cc66a40d42a82c65cb169bf12816cc0a552aea6
enumitem 1e1c0092c3728b76356a7b106a65134d14371a9b4aa61085cd11f4ce949dcf4b
mathtools 36f506864454e08e255a69c24811f9a5f7567198d4371a5ddd54c33e6b881a85
siunitx 77b2dead25b4fa0a4b475eb473be45436dd758affa2eefdb2f5717cb513f02ee
translations a7766687fd777e7077a68d6d908cb43da0673616e58ebc31741b22108d4af591
translator 012cbe2665ec07486d83ed68c830f3ad7215023370b0f6903ef092622cabbf50
iftex 39a2c498d55f19448ed7ac26c2143943669a0e4d99e8b804ba975889c3d86ec8
PACKAGES

# TeX Live normally generates missing LH metrics with mktextfm as required.
# BusyTeX cannot run Metafont, so merge the genuine pre-generated metrics into
# the bundled package. Keep the upstream archive verified before modifying it.
python3 - "$output/api/texlive/lh" "$lh_metrics" <<'PY'
import re
import sys
import tarfile
from pathlib import Path

package, metrics = map(Path, sys.argv[1:])
merged = package.with_suffix('.merged')
with tarfile.open(package, 'r:xz') as original, tarfile.open(metrics, 'r:xz') as extra, \
        tarfile.open(merged, 'w:xz') as result:
    existing = {}
    for member in original.getmembers():
        existing[member.name] = member
        result.addfile(member, original.extractfile(member) if member.isfile() else None)
    for metric in extra.getmembers():
        if not metric.isfile() or not re.fullmatch(r'fonts/tfm/lh/lh-t2a/[a-z0-9]+\.tfm', metric.name):
            raise SystemExit(f'Invalid LH metric archive member: {metric.name}')
        data = extra.extractfile(metric).read()
        if len(data) < 24 or int.from_bytes(data[:2], 'big') * 4 != len(data):
            raise SystemExit(f'Invalid TFM: {metric.name}')
        if metric.name in existing:
            if original.extractfile(existing[metric.name]).read() != data:
                raise SystemExit(f'Conflicting upstream TFM: {metric.name}')
            continue
        result.addfile(metric, extra.extractfile(metric))
merged.replace(package)
PY

cp "$root/Scripts/LaTeXFonts/README.md" "$output/licenses/LH-Metrics.txt"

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
download "https://tug.ctan.org/fonts/ps-type1/cm-super/README" \
    "$output/licenses/CM-Super.txt" "8d5eaaae218d4330992b506cd080ddac5a91382103b697eb3d1456957c8a68fe"
download "https://tug.ctan.org/fonts/tempora/README" \
    "$output/licenses/Tempora.txt" "0cf5b4f06af336deadb1b4228f8298824da8173ab39c31fd4ffe15afce2825d4"
download "https://tug.ctan.org/fonts/paratype/doc/PT_Free_Font_License_eng_1.3.txt" \
    "$output/licenses/ParaType-Free-Font.txt" "54e92d6db5c6f0def210b4fa5cea9b22f967855a1d020886664e595e0d3e17a1"
download "https://tug.ctan.org/fonts/dejavu/doc/font-doc/LICENSE" \
    "$output/licenses/DejaVu.txt" "d75938dec098f06f0ac3c00853065d94f020be1c3c62ef1dc2975ba15b4d9b0e"

cat > "$output/licenses/NOTICE.txt" <<EOF
Siglum Engine $engine_version and Siglum Filesystem 0.3.1 are distributed under the MIT license.
https://github.com/SiglumProject/siglum/tree/v$engine_version
https://github.com/SiglumProject/siglum-filesystem
Astrolabe resolves npm imports locally, uses Siglum's fallback document hash, and
disables auxiliary caching when a compilation disables document caching. Missing
package cache records may be retried so upgrades can load newly bundled packages.
Old LH cache records lacking the pre-generated Cyrillic metrics are refreshed.
The original BusyTeX pdfLaTeX format is replaced with a format generated using
the pinned engine, original kernel, and Russian hyphenation patterns. Old bundle
and preamble-format names are versioned so older caches cannot override it.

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

CM-Super and Tempora font licenses, including their PDF embedding exceptions,
are included in CM-Super.txt and Tempora.txt. ParaType fonts are distributed
under the ParaType Free Font License, and DejaVu fonts under their included
Bitstream Vera and Arev-derived licenses. Their LaTeX support files and other
package licenses are described in the included archives' tlpkg metadata.
https://ctan.org/pkg/cm-super
https://ctan.org/pkg/tempora
https://ctan.org/pkg/paratype
https://ctan.org/pkg/dejavu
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
