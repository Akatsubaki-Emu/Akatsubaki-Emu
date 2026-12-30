#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
[ "$#" -eq 5 ] || { echo "Usage: $0 <utm-root> <output-dir> <license-manifest> <link-map> <third-party-licenses>" >&2; exit 2; }
UTM_ROOT="$(cd "$1" && pwd -P)"
OUTPUT_DIR="$2"
LICENSE_MANIFEST="$(cd "$(dirname "$3")" && pwd -P)/$(basename "$3")"
LINK_MAP="$(cd "$(dirname "$4")" && pwd -P)/$(basename "$4")"
THIRD_PARTY_LICENSES="$(cd "$5" && pwd -P)"
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
EXPECTED_URL="https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz"
QEMU_URL="$(sed -n 's/^QEMU_SRC="\([^"]*\)"/\1/p' "$UTM_ROOT/patches/sources")"
[ "$QEMU_URL" = "$EXPECTED_URL" ] || { echo "Unexpected QEMU source URL: $QEMU_URL" >&2; exit 1; }
[ -s "$LICENSE_MANIFEST" ] && [ -s "$LINK_MAP" ] || { echo "Missing QEMU source audit evidence." >&2; exit 1; }
[ -d "$THIRD_PARTY_LICENSES" ] && [ -n "$(find "$THIRD_PARTY_LICENSES" -type f -size +0c -print -quit)" ] || { echo "Missing third-party licence texts." >&2; exit 1; }
[ -d "$UTM_ROOT/utm_build" ] && [ -d "$UTM_ROOT/scripts" ] && [ -s "$UTM_ROOT/LICENSE" ] || { echo "UTM source, build scripts or root licence is missing." >&2; exit 1; }
JIT="$UTM_ROOT/build-iOS-arm64/qemu-10.0.12-utm"
TCI="$UTM_ROOT/build-iOS-TCI-arm64/qemu-10.0.12-utm"
for source in "$JIT" "$TCI"; do
  [ -s "$source/LICENSE" ] && [ -s "$source/COPYING" ] || { echo "Patched QEMU source tree is incomplete: $source" >&2; exit 1; }
done
UTM_REVISION="$(git -C "$UTM_ROOT" rev-parse HEAD)"
case "$UTM_REVISION" in *[!0-9a-f]*|"") echo "UTM checkout has no exact Git revision." >&2; exit 1 ;; esac
UTM_REVISION_LENGTH="$(printf '%s' "$UTM_REVISION" | wc -c | tr -d '[:space:]')"
[ "$UTM_REVISION_LENGTH" -eq 40 ] || { echo "UTM checkout revision is not a full SHA-1." >&2; exit 1; }
mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd -P)"
case "$OUTPUT_DIR/" in "$UTM_ROOT/"*) echo "Output directory must be outside UTM source tree." >&2; exit 1 ;; esac
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/qemu/JIT" "$STAGE/qemu/TCI" "$STAGE/patches/akatsubaki" "$STAGE/patches/utm" "$STAGE/utm/audit"
for variant in JIT TCI; do
  if [ "$variant" = JIT ]; then source="$JIT"; else source="$TCI"; fi
  tar -C "$source" --exclude=build --exclude=.git --exclude='*.o' --exclude='*.a' --exclude='*.dylib' --exclude='*.so' -cf - . | tar -C "$STAGE/qemu/$variant" -xf -
done
tar -C "$UTM_ROOT" \
  --exclude=.git --exclude='*/.git' \
  --exclude=build-iOS-arm64 --exclude=build-iOS-TCI-arm64 \
  --exclude=sysroot-iOS-arm64 --exclude=sysroot-iOS-TCI-arm64 \
  --exclude=UTMBuild-derived-data --exclude=UTMBuildTCI-derived-data --exclude=DerivedData \
  --exclude='*/build' --exclude='*/build/*' \
  --exclude='*.o' --exclude='*.a' --exclude='*.dylib' --exclude='*.so' \
  --exclude='*.framework' --exclude='*.xcframework' --exclude='*.app' --exclude='*.ipa' \
  --exclude='*.dSYM' --exclude='*.xcarchive' --exclude='*.pdb' --exclude='*.obj' \
  --exclude='*.dll' --exclude='*.exe' --exclude='*.lib' --exclude='*.bc' \
  --exclude='*.pcm' --exclude='*.pch' --exclude='*.gch' --exclude='*.pyc' \
  --exclude='__pycache__' --exclude='*.log' --exclude='*.cache' --exclude='*.sqlite' \
  --exclude='*.db' --exclude='*.ninja_deps' --exclude='*.ninja_log' \
  --exclude='CMakeFiles' --exclude='meson-private' --exclude='meson-logs' --exclude='meson-info' \
  --exclude='build.ninja' --exclude='CMakeCache.txt' --exclude='*.tmp' \
  -cf - . | tar -C "$STAGE/utm" -xf -
cp "$ROOT"/scripts/patch_qemu_*.py "$STAGE/patches/akatsubaki/"
for file in patch_utm_qemu_ios.py verify_qemu_meson_link.py package-utm-qemu-runtime.sh package-utm-qemu-tci-runtime.sh merge-qemu-runtime-variants.sh audit_qemu_runtime_licenses.py gpl2_runtime_license_policy.py create_lgpl_source_manifest.py; do
  cp "$ROOT/scripts/$file" "$STAGE/patches/akatsubaki/"
done
cp -R "$UTM_ROOT/patches/." "$STAGE/patches/utm/"
cp "$LICENSE_MANIFEST" "$STAGE/utm/audit/license-manifest.json"
cp "$LINK_MAP" "$STAGE/utm/audit/qemu-link-map-source-inventory.json"
cp -R "$THIRD_PARTY_LICENSES" "$STAGE/utm/audit/third-party-licenses"
git -C "$UTM_ROOT" submodule status --recursive > "$STAGE/utm/SUBMODULES.txt"
if grep -Eq '^[+-U]' "$STAGE/utm/SUBMODULES.txt"; then echo "UTM submodule checkout does not match pinned revisions." >&2; exit 1; fi
python3 "$ROOT/scripts/create_lgpl_source_manifest.py" "$UTM_ROOT" "$STAGE" "$LICENSE_MANIFEST" "$LINK_MAP" "$UTM_REVISION"
printf '%s\n' \
  "# QEMU and UTM corresponding source" \
  "" \
  "This archive contains the patched QEMU JIT/TCI sources, pinned UTM source/build inputs, utm_build dependency sources, build scripts, submodule revisions, UTM patches, Akatsubaki patchers and licence evidence." \
  "QEMU source: $QEMU_URL" \
  "UTM revision: $UTM_REVISION" \
  "" \
  "LGPL-SOURCE-MANIFEST.json maps LGPL-linked objects to source files and SHA-256 digests. Dynamic-library replaceability and combined-work compatibility still require qualified distribution review." \
  > "$STAGE/SOURCE-README.md"
(
  cd "$STAGE"
  find . -type f -print | LC_ALL=C sort | while IFS= read -r file; do shasum -a 256 "$file"; done
) > "$OUTPUT_DIR/SOURCE-MANIFEST.txt"
tar -czf "$OUTPUT_DIR/qemu-10.0.12-utm-patched-source.tar.gz" -C "$STAGE" .
cp "$STAGE/LGPL-SOURCE-MANIFEST.json" "$OUTPUT_DIR/LGPL-SOURCE-MANIFEST.json"
{
  printf 'QEMU source URL: %s\nUTM source revision: %s\n' "$QEMU_URL" "$UTM_REVISION"
  printf 'Archive: qemu-10.0.12-utm-patched-source.tar.gz\n'
  shasum -a 256 "$OUTPUT_DIR/qemu-10.0.12-utm-patched-source.tar.gz"
  printf '\nArchive member SHA-256 records:\n'
  cat "$OUTPUT_DIR/SOURCE-MANIFEST.txt"
} > "$OUTPUT_DIR/SOURCE-MANIFEST.txt.tmp"
mv "$OUTPUT_DIR/SOURCE-MANIFEST.txt.tmp" "$OUTPUT_DIR/SOURCE-MANIFEST.txt"
printf '%s\n' \
  "# QEMU and UTM corresponding source" \
  "" \
  "The source archive includes patched QEMU JIT/TCI sources and the pinned UTM dependency source/build-input tree." \
  "LGPL-SOURCE-MANIFEST.json binds mapped LGPL source files to archive paths and SHA-256 digests." \
  "SOURCE-MANIFEST.txt records the archive hash and source-member hashes." \
  "UTM revision: $UTM_REVISION" \
  "Qualified distribution review remains required." \
  > "$OUTPUT_DIR/README.md"
test -s "$OUTPUT_DIR/qemu-10.0.12-utm-patched-source.tar.gz"
test -s "$OUTPUT_DIR/LGPL-SOURCE-MANIFEST.json"
test -s "$OUTPUT_DIR/README.md"
test -s "$OUTPUT_DIR/SOURCE-MANIFEST.txt"
echo "Packaged QEMU/UTM corresponding source and hash-bound LGPL source map in $OUTPUT_DIR"
