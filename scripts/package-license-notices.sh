#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <built-app-bundle>" >&2
  exit 2
fi

APP_INPUT="$1"
if [ ! -d "$APP_INPUT" ]; then
  echo "Application bundle does not exist: $APP_INPUT" >&2
  exit 1
fi

APP="$(cd "$APP_INPUT" && pwd -P)"

# These upstream snapshots are deliberately source-only and are not part of
# the GPL-2.0-only Apple application combined work.
if find "$APP" -type d -path '*/third_party/upstream' -print -quit | grep -q . || find "$APP" -type l -path '*/third_party/upstream' -print -quit | grep -q .; then
  echo "IPA distribution blocked: source-only upstream snapshots must not be embedded in the app bundle." >&2
  exit 1
fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
if ! grep -Fq 'SPDX-License-Identifier: GPL-2.0-only' "$ROOT/LICENSE"; then
  echo "IPA distribution blocked: root LICENSE is not marked GPL-2.0-only." >&2
  exit 1
fi

# Fail closed if the app-side bridge is not classified as original GPL-2.0-only
# source. This marker check catches accidental restoration of the former
# externally adapted file; it does not replace a human provenance review.
BRIDGE_SOURCE="$ROOT/iSteam/QEMUNativeBridge.c"
BRIDGE_LICENSE="$(awk '
  /^Files: iSteam\/QEMUNativeBridge\.c$/ { in_bridge = 1; next }
  /^Files:/ && in_bridge { exit }
  in_bridge && /^License:/ { sub(/^License:[[:space:]]*/, ""); print; exit }
' "$ROOT/.reuse/dep5")"
if [ "$BRIDGE_LICENSE" != "GPL-2.0-only" ] ||
   ! grep -Fq 'SPDX-License-Identifier: GPL-2.0-only' "$BRIDGE_SOURCE" ||
   grep -Eqi 'UTM|Apache-2\.0|utmapp/UTM' "$BRIDGE_SOURCE"; then
  echo "IPA distribution blocked: iSteam/QEMUNativeBridge.c is not verified as project-authored GPL-2.0-only source." >&2
  exit 1
fi
REQUIRED_FILES=(
  "$ROOT/LICENSE"
  "$ROOT/LICENSES/GPL-2.0-only.txt"
  "$ROOT/LICENSES/Apache-2.0.txt"
  "$ROOT/LICENSES/LicenseRef-AllRightsReserved.txt"
  "$ROOT/THIRD_PARTY_NOTICES.md"
)

for file in "${REQUIRED_FILES[@]}"; do
  if [ ! -s "$file" ]; then
    echo "Required legal source file is missing or empty: $file" >&2
    exit 1
  fi
done

LEGAL_DIR="$APP/Legal"
LICENSE_DIR="$LEGAL_DIR/Licenses"
mkdir -p "$LICENSE_DIR"
cp "$ROOT/LICENSE" "$LEGAL_DIR/LICENSE"
cp "$ROOT/LICENSES/GPL-2.0-only.txt" "$LICENSE_DIR/GPL-2.0-only.txt"
cp "$ROOT/LICENSES/Apache-2.0.txt" "$LICENSE_DIR/Apache-2.0.txt"
cp "$ROOT/LICENSES/LicenseRef-AllRightsReserved.txt" "$LICENSE_DIR/LicenseRef-AllRightsReserved.txt"
cp "$ROOT/THIRD_PARTY_NOTICES.md" "$LEGAL_DIR/THIRD_PARTY_NOTICES.md"

cmp -s "$ROOT/LICENSE" "$LEGAL_DIR/LICENSE"
cmp -s "$ROOT/LICENSES/GPL-2.0-only.txt" "$LICENSE_DIR/GPL-2.0-only.txt"
cmp -s "$ROOT/LICENSES/Apache-2.0.txt" "$LICENSE_DIR/Apache-2.0.txt"
cmp -s "$ROOT/LICENSES/LicenseRef-AllRightsReserved.txt" "$LICENSE_DIR/LicenseRef-AllRightsReserved.txt"
cmp -s "$ROOT/THIRD_PARTY_NOTICES.md" "$LEGAL_DIR/THIRD_PARTY_NOTICES.md"

# A QEMU-enabled app must carry the exact audit bundle generated from the
# pinned UTM/QEMU source tree. A metadata-only report is not legal approval.
if [ -d "$APP/QEMU" ]; then
  QEMU_LEGAL="$APP/QEMU/Legal"
  for file in license-review.md license-manifest.json license-files.txt spdx-summary.txt gpl2-distribution-policy.json; do
    if [ ! -s "$QEMU_LEGAL/$file" ]; then
      echo "QEMU runtime legal evidence is missing: $QEMU_LEGAL/$file" >&2
      exit 1
    fi
  done
  THIRD_PARTY_DIR="$QEMU_LEGAL/ThirdParty"
  if [ ! -d "$THIRD_PARTY_DIR" ] || [ -z "$(find "$THIRD_PARTY_DIR" -type f -size +0c -print -quit)" ]; then
    echo "QEMU runtime third-party license texts are missing." >&2
    exit 1
  fi
  SOURCE_DIR="$QEMU_LEGAL/Source"
  SOURCE_ARCHIVE="$SOURCE_DIR/qemu-10.0.12-utm-patched-source.tar.gz"
  if [ ! -s "$SOURCE_ARCHIVE" ] || [ ! -s "$SOURCE_DIR/LGPL-SOURCE-MANIFEST.json" ] || [ ! -s "$SOURCE_DIR/README.md" ] || [ ! -s "$SOURCE_DIR/SOURCE-MANIFEST.txt" ]; then
    echo "Exact patched QEMU corresponding-source archive or its provenance manifest is missing." >&2
    exit 1
  fi
  python3 "$ROOT/scripts/verify_qemu_source_archive.py" "$SOURCE_ARCHIVE" "$SOURCE_DIR/LGPL-SOURCE-MANIFEST.json"
  grep -Fq "INVENTORY ONLY" "$QEMU_LEGAL/license-review.md" || {
    echo "QEMU runtime legal report is missing its inventory-only qualification." >&2
    exit 1
  }
fi

echo "Packaged GPL-2.0-only, branding, Apache-2.0 and third-party legal notices into $APP/Legal"
