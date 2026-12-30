#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail

[ "$#" -eq 1 ] || { echo "Usage: $0 <app-bundle>" >&2; exit 2; }
APP="$(cd "$1" && pwd -P)"
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"

for relative in Legal/LICENSE Legal/THIRD_PARTY_NOTICES.md Legal/Licenses/GPL-2.0-only.txt Legal/Licenses/Apache-2.0.txt Legal/Licenses/LicenseRef-AllRightsReserved.txt; do
  [ -s "$APP/$relative" ] || { echo "Missing app legal file: $relative" >&2; exit 1; }
done
cmp -s "$ROOT/LICENSE" "$APP/Legal/LICENSE" || { echo "Bundled LICENSE differs from repository." >&2; exit 1; }
cmp -s "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Legal/THIRD_PARTY_NOTICES.md" || { echo "Bundled THIRD_PARTY_NOTICES differs from repository." >&2; exit 1; }
cmp -s "$ROOT/LICENSES/GPL-2.0-only.txt" "$APP/Legal/Licenses/GPL-2.0-only.txt" || { echo "Bundled GPLv2 text differs from repository." >&2; exit 1; }
cmp -s "$ROOT/LICENSES/Apache-2.0.txt" "$APP/Legal/Licenses/Apache-2.0.txt" || { echo "Bundled Apache-2.0 text differs from repository." >&2; exit 1; }
cmp -s "$ROOT/LICENSES/LicenseRef-AllRightsReserved.txt" "$APP/Legal/Licenses/LicenseRef-AllRightsReserved.txt" || { echo "Bundled branding notice differs from repository." >&2; exit 1; }

if [ -d "$APP/QEMU" ]; then
  for relative in QEMU/Legal/license-review.md QEMU/Legal/license-manifest.json QEMU/Legal/gpl2-distribution-policy.json QEMU/Legal/Source/qemu-10.0.12-utm-patched-source.tar.gz QEMU/Legal/Source/LGPL-SOURCE-MANIFEST.json QEMU/Legal/Source/README.md QEMU/Legal/Source/SOURCE-MANIFEST.txt; do
    [ -s "$APP/$relative" ] || { echo "Missing QEMU legal/source evidence: $relative" >&2; exit 1; }
  done
  source_archive="$APP/QEMU/Legal/Source/qemu-10.0.12-utm-patched-source.tar.gz"
  source_manifest="$APP/QEMU/Legal/Source/SOURCE-MANIFEST.txt"
  source_hash="$(shasum -a 256 "$source_archive" | awk '{print $1}')"
  grep -Eq "^${source_hash}[[:space:]].*qemu-10.0.12-utm-patched-source[.]tar[.]gz$" "$source_manifest" || {
    echo "QEMU corresponding-source archive SHA-256 does not match SOURCE-MANIFEST.txt." >&2
    exit 1
  }
  python3 "$ROOT/scripts/verify_qemu_source_archive.py" "$source_archive" "$APP/QEMU/Legal/Source/LGPL-SOURCE-MANIFEST.json"
fi
echo "Verified legal notices and corresponding source in $APP"
