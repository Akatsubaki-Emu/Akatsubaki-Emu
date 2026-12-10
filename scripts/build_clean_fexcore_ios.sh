#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FEX_SOURCE_DIR="${FEX_SOURCE_DIR:-$ROOT/third_party/upstream/fexcore-src}"
BUILD_DIR="${BUILD_DIR:-$ROOT/build/clean-fexcore-ios}"
PATCHED_SOURCE_DIR="$BUILD_DIR/source"
CMAKE_BUILD_DIR="$BUILD_DIR/cmake"
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-16.0}"
BUILD_JOBS="${BUILD_JOBS:-2}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "clean FEXCore iOS build requires macOS and Xcode" >&2
  exit 2
fi
if [[ ! -f "$FEX_SOURCE_DIR/FEXCore/CMakeLists.txt" ]]; then
  echo "vendored clean FEXCore source is missing: $FEX_SOURCE_DIR" >&2
  exit 2
fi
command -v cmake >/dev/null
command -v xcrun >/dev/null

PATCHED_SOURCE_DIR="$BUILD_DIR/source"
CMAKE_BUILD_DIR="$BUILD_DIR/cmake"
rm -rf "$PATCHED_SOURCE_DIR"
mkdir -p "$BUILD_DIR"
cp -R "$FEX_SOURCE_DIR" "$PATCHED_SOURCE_DIR"
python3 "$ROOT/scripts/patch_clean_fexcore_for_ios.py" --source-dir "$PATCHED_SOURCE_DIR"

cmake -S "$ROOT/cmake/fexcore-ios" -B "$CMAKE_BUILD_DIR" -G Xcode \
  -DFEX_SOURCE_DIR="$PATCHED_SOURCE_DIR" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$IOS_DEPLOYMENT_TARGET" \
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
  -DCMAKE_BUILD_TYPE=Release

cmake --build "$CMAKE_BUILD_DIR" --config Release --target FEXCore --parallel "$BUILD_JOBS"

count=0
manifest="$BUILD_DIR/BUILD-MANIFEST.txt"
{
  echo "Akatsubaki Emu clean upstream FEXCore iOS ARM64 static-library probe"
  echo "FEXCore upstream commit: f9c0c5acf58cac6d553ead1c79224d4283e1d2c1"
  echo "Target: iOS arm64; deployment target: $IOS_DEPLOYMENT_TARGET"
  echo "Build type: Release"
  echo "Apple compatibility overlay: scripts/patch_clean_fexcore_for_ios.py"
  echo "Static libraries:"
} > "$manifest"
while IFS= read -r -d '' library; do
  xcrun lipo -verify_arch arm64 "$library"
  printf '%s\n' "$library" >> "$manifest"
  count=$((count + 1))
done < <(find "$CMAKE_BUILD_DIR" -type f -path '*/Release-iphoneos/*.a' -print0)
if [[ "$count" -eq 0 ]]; then
  echo "no iOS ARM64 static libraries were produced" >&2
  exit 1
fi
echo "Verified $count iOS ARM64 static libraries."
