#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "Usage: $0 <utm-source-tree> <output-directory>" >&2
  exit 2
fi

UTM_ROOT="$(cd "$1" && pwd -P)"
OUTPUT_DIR="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
EXPECTED_URL="https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz"
QEMU_URL="$(sed -n 's/^QEMU_SRC="\([^"]*\)"/\1/p' "$UTM_ROOT/patches/sources")"
[ "$QEMU_URL" = "$EXPECTED_URL" ] || { echo "Unexpected QEMU source URL: $QEMU_URL" >&2; exit 1; }

JIT="$UTM_ROOT/build-iOS-arm64/qemu-10.0.12-utm"
TCI="$UTM_ROOT/build-iOS-TCI-arm64/qemu-10.0.12-utm"
for source in "$JIT" "$TCI"; do
  [ -s "$source/LICENSE" ] && [ -s "$source/COPYING" ] || {
    echo "Patched QEMU source tree is incomplete: $source" >&2
    exit 1
  }
done

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd -P)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/qemu/JIT" "$STAGE/qemu/TCI" "$STAGE/patches/akatsubaki" "$STAGE/patches/utm"

for variant in JIT TCI; do
  if [ "$variant" = JIT ]; then source="$JIT"; else source="$TCI"; fi
  tar -C "$source" --exclude=build --exclude=.git --exclude='*.o' --exclude='*.a' --exclude='*.dylib' --exclude='*.so' -cf - . \
    | tar -C "$STAGE/qemu/$variant" -xf -
done

cp "$ROOT"/scripts/patch_qemu_*.py "$STAGE/patches/akatsubaki/"
for file in patch_utm_qemu_ios.py verify_qemu_meson_link.py package-utm-qemu-runtime.sh package-utm-qemu-tci-runtime.sh merge-qemu-runtime-variants.sh audit_qemu_runtime_licenses.py gpl2_runtime_license_policy.py; do
  cp "$ROOT/scripts/$file" "$STAGE/patches/akatsubaki/"
done
cp -R "$UTM_ROOT/patches/." "$STAGE/patches/utm/"
UTM_REVISION="$(git -C "$UTM_ROOT" rev-parse HEAD 2>/dev/null || printf unavailable)"

cat > "$STAGE/SOURCE-README.md" <<EOF
# QEMU corresponding source

Post-patch QEMU 10.0.12-utm source snapshots for the exact iOS ARM64 JIT and
standard-TCI builds. The archive includes both source trees, local
scripts/patch_qemu_*.py patchers, supporting audit/packaging scripts and the
UTM patch inputs used by the pinned checkout.

QEMU source: $QEMU_URL
UTM revision: $UTM_REVISION

Generated build directories and compiled objects are excluded. Source files
after patch application and all retained upstream licence notices are kept.
EOF

(
  cd "$STAGE"
  find . -type f -print | LC_ALL=C sort | while IFS= read -r file; do shasum -a 256 "$file"; done
) > "$OUTPUT_DIR/SOURCE-MANIFEST.txt"
tar -czf "$OUTPUT_DIR/qemu-10.0.12-utm-patched-source.tar.gz" -C "$STAGE" .
{
  printf 'QEMU source URL: %s\nUTM source revision: %s\n' "$QEMU_URL" "$UTM_REVISION"
  printf 'Archive: qemu-10.0.12-utm-patched-source.tar.gz\n'
  shasum -a 256 "$OUTPUT_DIR/qemu-10.0.12-utm-patched-source.tar.gz"
  printf '\nArchive member SHA-256 records:\n'
  cat "$OUTPUT_DIR/SOURCE-MANIFEST.txt"
} > "$OUTPUT_DIR/SOURCE-MANIFEST.txt.tmp"
mv "$OUTPUT_DIR/SOURCE-MANIFEST.txt.tmp" "$OUTPUT_DIR/SOURCE-MANIFEST.txt"

cat > "$OUTPUT_DIR/README.md" <<EOF
# QEMU corresponding source

See \`qemu-10.0.12-utm-patched-source.tar.gz\` for the exact post-patch JIT
and TCI source trees and patch scripts. \`SOURCE-MANIFEST.txt\` records the
pinned upstream source URL, UTM revision and SHA-256 digests.

QEMU source: $QEMU_URL
UTM revision: $UTM_REVISION
EOF
test -s "$OUTPUT_DIR/qemu-10.0.12-utm-patched-source.tar.gz"
test -s "$OUTPUT_DIR/README.md"
test -s "$OUTPUT_DIR/SOURCE-MANIFEST.txt"
echo "Packaged corresponding QEMU source in $OUTPUT_DIR"
