#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FEX_PIN="c306f03fb5b5fdc82844b6884ed6c63db2de9ce3"
FEX_SOURCE_REPO="https://github.com/FEX-Emu/FEX"
FEXCORE_TREE_PIN="1e27ee900e2cfebe6e42720f222b3fd5795f01a6"
FEX_CMAKE_BLOB_PIN="1924a1cc7b1fb8b3d1da451d2ed86d294b891869"
FEX_GITMODULES_BLOB_PIN="3c3b06004e21dea5c9e653fc8f2480d229a89dc7"
FEX_SOURCE_DIR="${FEX_SOURCE_DIR:-$ROOT/build/third_party/FEX}"
FEX_BUILD_DIR="${FEX_BUILD_DIR:-$ROOT/build/fexcore-ios}"
FEX_DIST_DIR="${FEX_DIST_DIR:-$ROOT/build/fexcore-ios-dist}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

[[ -f "$FEX_SOURCE_DIR/CMakeLists.txt" ]] || fail "FEX source tree missing at $FEX_SOURCE_DIR; checkout $FEX_SOURCE_REPO at $FEX_PIN with recursive submodules."
command -v cmake >/dev/null 2>&1 || fail "CMake is required."
command -v ninja >/dev/null 2>&1 || fail "Ninja is required."
command -v xcrun >/dev/null 2>&1 || fail "Xcode command-line tools are required."
command -v python3 >/dev/null 2>&1 || fail "Python 3 is required to validate output paths."
repo_root="$(cd "$ROOT" && pwd -P)"
[[ ! -L "$repo_root/build" ]] || fail "Repository build directory must not be a symlink: $repo_root/build"
mkdir -p "$repo_root/build"
safe_build_root="$(cd "$repo_root/build" && pwd -P)"
[[ "$safe_build_root" == "$repo_root/build" ]] || fail "Repository build directory resolved outside the repository: $safe_build_root"
temp_root="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
[[ -d "$temp_root" ]] || fail "Temporary directory does not exist: $temp_root"
safe_temp_root="$(cd "$temp_root" && pwd -P)"
[[ "$safe_temp_root" != "/" ]] || fail "Temporary root must not be the filesystem root."

resolve_output_dir() {
  local requested="$1"
  local label="$2"
  local parent
  local resolved
  [[ -n "$requested" && "$requested" != "/" ]] || fail "$label must be a non-root output path."
  [[ ! -L "$requested" ]] || fail "$label must not be a symlink: $requested"
  [[ ! -e "$requested" || -d "$requested" ]] || fail "$label exists but is not a directory: $requested"
  parent="$(dirname "$requested")"
  [[ -d "$parent" ]] || fail "$label parent does not exist: $parent"
  resolved="$(python3 -c 'import os,sys; p=os.path.abspath(os.path.normpath(sys.argv[1])); print(os.path.join(os.path.realpath(os.path.dirname(p)), os.path.basename(p)))' "$requested")"
  case "$resolved" in
    "$safe_build_root"/*|"$safe_temp_root"/*) ;;
    *) fail "$label must be inside $safe_build_root or $safe_temp_root: $resolved" ;;
  esac
  printf '%s\n' "$resolved"
}

FEX_SOURCE_DIR="$(cd "$FEX_SOURCE_DIR" && pwd -P)"
FEX_BUILD_DIR="$(resolve_output_dir "$FEX_BUILD_DIR" "FEX_BUILD_DIR")"
FEX_DIST_DIR="$(resolve_output_dir "$FEX_DIST_DIR" "FEX_DIST_DIR")"
case "$FEX_BUILD_DIR" in
  "$FEX_SOURCE_DIR"|"$FEX_SOURCE_DIR"/*) fail "FEX_BUILD_DIR must not overlap FEX_SOURCE_DIR." ;;
esac
case "$FEX_SOURCE_DIR" in
  "$FEX_BUILD_DIR"|"$FEX_BUILD_DIR"/*) fail "FEX_BUILD_DIR must not contain FEX_SOURCE_DIR." ;;
esac
case "$FEX_DIST_DIR" in
  "$FEX_SOURCE_DIR"|"$FEX_SOURCE_DIR"/*) fail "FEX_DIST_DIR must not overlap FEX_SOURCE_DIR." ;;
esac
case "$FEX_SOURCE_DIR" in
  "$FEX_DIST_DIR"|"$FEX_DIST_DIR"/*) fail "FEX_DIST_DIR must not contain FEX_SOURCE_DIR." ;;
esac
case "$FEX_DIST_DIR" in
  "$FEX_BUILD_DIR"|"$FEX_BUILD_DIR"/*) fail "FEX_DIST_DIR must not overlap FEX_BUILD_DIR." ;;
esac
case "$FEX_BUILD_DIR" in
  "$FEX_DIST_DIR"|"$FEX_DIST_DIR"/*) fail "FEX_BUILD_DIR must not overlap FEX_DIST_DIR." ;;
esac

actual_pin="$(git -C "$FEX_SOURCE_DIR" rev-parse HEAD)"
[[ "$actual_pin" == "$FEX_PIN" ]] || fail "FEX pin mismatch: expected $FEX_PIN, found $actual_pin."
actual_fexcore_tree="$(git -C "$FEX_SOURCE_DIR" rev-parse "$FEX_PIN:FEXCore")"
[[ "$actual_fexcore_tree" == "$FEXCORE_TREE_PIN" ]] || fail "FEXCore source tree mismatch: expected $FEXCORE_TREE_PIN, found $actual_fexcore_tree."
actual_cmake_blob="$(git -C "$FEX_SOURCE_DIR" rev-parse "$FEX_PIN:CMakeLists.txt")"
[[ "$actual_cmake_blob" == "$FEX_CMAKE_BLOB_PIN" ]] || fail "FEX top-level CMake provenance mismatch: expected $FEX_CMAKE_BLOB_PIN, found $actual_cmake_blob."
actual_gitmodules_blob="$(git -C "$FEX_SOURCE_DIR" rev-parse "$FEX_PIN:.gitmodules")"
[[ "$actual_gitmodules_blob" == "$FEX_GITMODULES_BLOB_PIN" ]] || fail "FEX submodule manifest mismatch: expected $FEX_GITMODULES_BLOB_PIN, found $actual_gitmodules_blob."
if git -C "$FEX_SOURCE_DIR" submodule status --recursive | grep -qE '^[-+U]'; then
  git -C "$FEX_SOURCE_DIR" submodule status --recursive >&2
  fail "FEX submodules are missing or do not match the pinned gitlinks."
fi

SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
XCODE_VERSION="$(xcodebuild -version | tr '\n' ' ')"
printf 'Building FEXCore for arm64-apple-ios (SDK %s) from %s\n' "$SDK_VERSION" "$FEX_PIN"

cmake -S "$FEX_SOURCE_DIR" -B "$FEX_BUILD_DIR" -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_SYSTEM_PROCESSOR=arm64 \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_DISABLE_FIND_PACKAGE_fmt=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_range-v3=ON \
  -DCMAKE_DISABLE_FIND_PACKAGE_unordered_dense=ON \
  -DBUILD_TESTING=OFF \
  -DBUILD_FEX_LINUX_TESTS=OFF \
  -DBUILD_THUNKS=OFF \
  -DBUILD_FEXCONFIG=OFF \
  -DBUILD_STEAM_SUPPORT=OFF \
  -DENABLE_FEX_ALLOCATOR=OFF \
  -DENABLE_ASSERTIONS=OFF \
  -DENABLE_LTO=OFF \
  -DENABLE_CCACHE=OFF \
  -DENABLE_GDB_SYMBOLS=OFF \
  -DENABLE_OFFLINE_TELEMETRY=OFF \
  -DTUNE_CPU=generic \
  -DTUNE_ARCH=generic

cmake --build "$FEX_BUILD_DIR" \
  --target FEXCore FEXCore_Base JemallocLibs fmt cephes_128bit softfloat_3e xxhash \
  --parallel "$JOBS"

libraries=(
  "$FEX_BUILD_DIR/FEXCore/Source/libFEXCore.a"
  "$FEX_BUILD_DIR/FEXCore/Source/libFEXCore_Base.a"
  "$FEX_BUILD_DIR/FEXCore/Source/libJemallocLibs.a"
  "$FEX_BUILD_DIR/External/fmt/libfmt.a"
  "$FEX_BUILD_DIR/External/cephes/libcephes_128bit.a"
  "$FEX_BUILD_DIR/External/SoftFloat-3e/libsoftfloat_3e.a"
  "$FEX_BUILD_DIR/External/xxhash/cmake_unofficial/libxxhash.a"
)
for library in "${libraries[@]}"; do
  [[ -s "$library" ]] || fail "Expected static library was not produced: $library"
  arch_info="$(xcrun lipo -info "$library")"
  [[ "$arch_info" == *arm64* ]] || fail "Library is not arm64: $library ($arch_info)"
done

symbols="$(xcrun nm -gU "$FEX_BUILD_DIR/FEXCore/Source/libFEXCore.a")"
for symbol in CreateNewContext ExecuteThread CreateThread DestroyThread; do
  grep -q "$symbol" <<<"$symbols" || fail "FEXCore archive is missing expected embedding API symbol: $symbol"
done

# Confirm that the archive contains an object carrying an iOS platform load command,
# not merely an arm64 macOS object. Keep the extraction outside the repository.
verify_dir="$(mktemp -d "$safe_temp_root/fexcore-ios-platform-check.XXXXXX")"
trap 'rm -rf "$verify_dir"' EXIT
(
  cd "$verify_dir"
  xcrun ar -x "$FEX_BUILD_DIR/FEXCore/Source/libFEXCore.a"
)
platform_verified=false
for object in "$verify_dir"/*.o; do
  [[ -f "$object" ]] || continue
  if xcrun vtool -show-build "$object" 2>/dev/null | grep -q 'platform IOS'; then
    platform_verified=true
    break
  fi
done
[[ "$platform_verified" == true ]] || fail "Could not verify an iOS LC_BUILD_VERSION in the FEXCore archive."

[[ ! -L "$FEX_DIST_DIR" ]] || fail "FEX_DIST_DIR became a symlink before cleanup."
rm -rf "$FEX_DIST_DIR"
mkdir -p "$FEX_DIST_DIR/lib" "$FEX_DIST_DIR/include" "$FEX_DIST_DIR/licenses"
dist_libraries=()
for library in "${libraries[@]}"; do
  destination="$FEX_DIST_DIR/lib/$(basename "$library")"
  cp "$library" "$destination"
  dist_libraries+=("$destination")
done
# FEX public headers include generated IR and configuration headers. Package both
# source and build-generated include trees so the artifact is a usable SDK input.
for generated_header in \
  "$FEX_BUILD_DIR/include/FEXCore/IR/IRDefines.inc" \
  "$FEX_BUILD_DIR/include/FEXCore/IR/IRDefines_Dispatch.inc" \
  "$FEX_BUILD_DIR/include/FEXCore/Config/ConfigValues.inl" \
  "$FEX_BUILD_DIR/include/FEXCore/Config/ConfigOptions.inl" \
  "$FEX_BUILD_DIR/generated/git_version.h"; do
  [[ -s "$generated_header" ]] || fail "Required generated FEXCore header is missing: $generated_header"
done
cp -R "$FEX_SOURCE_DIR/FEXCore/include/." "$FEX_DIST_DIR/include/"
cp -R "$FEX_BUILD_DIR/include/." "$FEX_DIST_DIR/include/"
cp "$FEX_BUILD_DIR/generated/git_version.h" "$FEX_DIST_DIR/include/"

# Package the transitive public headers required by FEXCore's embedding API.
# The static archives alone are not a usable SDK without fmt/unordered_dense.
include_sources=(
  "External/fmt/include"
  "External/unordered_dense/include"
  "External/cephes/include"
  "External/SoftFloat-3e/include"
  "CodeEmitter"
  "FEXHeaderUtils"
)
for relative in "${include_sources[@]}"; do
  source_dir="$FEX_SOURCE_DIR/$relative"
  [[ -d "$source_dir" ]] || fail "Required FEXCore public include directory is missing: $source_dir"
  destination="$FEX_DIST_DIR/include/third_party/$relative"
  mkdir -p "$(dirname "$destination")"
  cp -R "$source_dir" "$destination"
done
xxhash_header="$FEX_SOURCE_DIR/External/xxhash/xxhash.h"
[[ -s "$xxhash_header" ]] || fail "Required xxHash public header is missing: $xxhash_header"
xxhash_include="$FEX_DIST_DIR/include/third_party/External/xxhash"
mkdir -p "$xxhash_include"
cp "$xxhash_header" "$xxhash_include/"
{
  printf '%s\n' '-Iinclude'
  for relative in "${include_sources[@]}"; do
    printf '%s\n' "-Iinclude/third_party/$relative"
  done
  printf '%s\n' '-Iinclude/third_party/External/xxhash'
} > "$FEX_DIST_DIR/include_paths.txt"

# Compile a consumer-side API probe against the packaged headers, then link it
# against every shipped archive. The Apple archive owns DualMap::WriteOffset
# and the mmap/munmap pointer variables; the host assigns the TXM hooks/offset.
probe="$FEX_BUILD_DIR/fexcore_ios_api_probe.cpp"
cat > "$probe" <<'CPP'
#include <sys/mman.h>
#include <sys/types.h>

#include <FEXCore/Config/Config.h>
#include <FEXCore/Core/Context.h>
#include <FEXCore/Core/HostFeatures.h>
#include <FEXCore/Core/SignalDelegator.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/Utils/AllocatorHooks.h>
#include <FEXCore/Utils/DualMap.h>

static void* ProbeMmap(void* Address, size_t Length, int Protection, int Flags, int FD, off_t Offset) {
  return ::mmap(Address, Length, Protection, Flags, FD, Offset);
}

static int ProbeMunmap(void* Address, size_t Length) {
  return ::munmap(Address, Length);
}

// The pinned Apple archive defines DualMap::WriteOffset. The real iOS host
// sets it to the TXM RX→RW offset before creating a FEXCore context.
extern "C" __attribute__((visibility("default")))
void AkatsubakiFEXCoreInstallProbeHooks() {
  FEXCore::Allocator::mmap = &ProbeMmap;
  FEXCore::Allocator::munmap = &ProbeMunmap;
  FEXCore::DualMap::WriteOffset = 0;
}

// Exported but never called: force the consumer link to resolve the context
// factory and its transitive static-library dependencies.
extern "C" __attribute__((visibility("default")))
void AkatsubakiFEXCoreLinkContextFactory() {
  FEXCore::HostFeatures Features{};
  auto Context = FEXCore::Context::Context::CreateNewContext(Features);
  (void)Context;
}
CPP
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
include_args=(-I"$FEX_DIST_DIR/include")
for relative in "${include_sources[@]}"; do
  include_args+=(-I"$FEX_DIST_DIR/include/third_party/$relative")
done
include_args+=(-I"$FEX_DIST_DIR/include/third_party/External/xxhash")
xcrun --sdk iphoneos clang++ -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
  -std=c++20 -fno-exceptions -fno-rtti "${include_args[@]}" -fsyntax-only "$probe"

# The pinned FEXCore archive references the compiler-rt __clear_cache ABI.
# Apple provides the equivalent operation as sys_icache_invalidate().
clear_cache_shim="$FEX_BUILD_DIR/fexcore_ios_clear_cache_compat.c"
clear_cache_object="$FEX_BUILD_DIR/fexcore_ios_clear_cache_compat.o"
cat > "$clear_cache_shim" <<'C'
#include <stddef.h>
#include <stdint.h>
#include <libkern/OSCacheControl.h>

void __clear_cache(void *begin, void *end) {
  const uintptr_t start_address = (uintptr_t)begin;
  const uintptr_t end_address = (uintptr_t)end;
  if (begin != NULL && end != NULL && end_address > start_address) {
    sys_icache_invalidate(begin, (size_t)(end_address - start_address));
  }
}
C
xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
  -std=c11 -Wall -Wextra -Werror -c "$clear_cache_shim" -o "$clear_cache_object"
clear_cache_archive="$FEX_BUILD_DIR/libFEXCoreAppleCompat.a"
xcrun --sdk iphoneos libtool -static -o "$clear_cache_archive" "$clear_cache_object"
[[ -s "$clear_cache_archive" ]] || fail "Apple FEXCore compatibility archive was not produced."
clear_cache_arch_info="$(xcrun lipo -info "$clear_cache_archive")"
[[ "$clear_cache_arch_info" == *arm64* ]] || fail "Apple FEXCore compatibility archive is not arm64: $clear_cache_arch_info"
libraries+=("$clear_cache_archive")
clear_cache_dist_archive="$FEX_DIST_DIR/lib/libFEXCoreAppleCompat.a"
cp "$clear_cache_archive" "$clear_cache_dist_archive"
dist_libraries+=("$clear_cache_dist_archive")
mkdir -p "$FEX_DIST_DIR/compat"
cp "$clear_cache_shim" "$FEX_DIST_DIR/compat/"

{
  for library in "${libraries[@]}"; do
    printf '%s\n' "-l$(basename "$library" .a)"
  done
} > "$FEX_DIST_DIR/link_libraries.txt"

link_probe="$FEX_BUILD_DIR/fexcore_ios_link_probe.dylib"
xcrun --sdk iphoneos clang++ -target arm64-apple-ios16.0 -isysroot "$SDK_PATH" \
  -std=c++20 -fno-exceptions -fno-rtti -dynamiclib "${include_args[@]}" \
  "$probe" "${dist_libraries[@]}" -Wl,-undefined,error \
  -Wl,-install_name,@rpath/libfexcore-ios-link-probe.dylib -o "$link_probe"
[[ -s "$link_probe" ]] || fail "FEXCore consumer link probe was not produced."
xcrun lipo -info "$link_probe" | grep -q arm64 || fail "FEXCore consumer link probe is not arm64."
xcrun vtool -show-build "$link_probe" 2>/dev/null | grep -q 'platform IOS' \
  || fail "FEXCore consumer link probe does not target physical iOS.";

[[ "$(head -n 1 "$FEX_SOURCE_DIR/LICENSE")" == "MIT License" ]] || fail "Pinned FEX source root MIT licence is missing or changed."
[[ -s "$FEX_SOURCE_DIR/LICENSE-MADEIRA.md" ]] || fail "Pinned FEX source is missing its Madeira provenance notice."
[[ -s "$FEX_SOURCE_DIR/COPYING.GPL-3.0" ]] || fail "Pinned FEX source is missing the GPL-3.0 text."
[[ -s "$FEX_SOURCE_DIR/CONTRIBUTING.md" ]] || fail "Pinned FEX source is missing its contribution licence policy."
[[ "$(head -n 1 "$FEX_SOURCE_DIR/FEXCore/LICENSE")" == "MIT License" ]] || fail "Pinned FEXCore upstream MIT licence is missing or changed."
grep -q "GPL-3.0-or-later" "$FEX_SOURCE_DIR/LICENSE-MADEIRA.md" || fail "Madeira GPL-3.0-or-later terms are missing."
grep -q "2026-08-28" "$FEX_SOURCE_DIR/LICENSE-MADEIRA.md" || fail "Madeira licensing cutoff is missing."
grep -q "GPL-3.0-or-later" "$FEX_SOURCE_DIR/CONTRIBUTING.md" || fail "FEX contribution licence policy is missing."
app_license_id="$(grep -m1 '^SPDX-License-Identifier:' "$ROOT/LICENSE" | sed 's/^SPDX-License-Identifier:[[:space:]]*//')"
[[ "$app_license_id" == "GPL-2.0-only" ]] || fail "Akatsubaki app licence changed; re-review FEXCore compatibility before rebuilding."
cp "$FEX_SOURCE_DIR/LICENSE" "$FEX_DIST_DIR/licenses/FEX-MIT-LICENSE.txt"
cp "$FEX_SOURCE_DIR/FEXCore/LICENSE" "$FEX_DIST_DIR/licenses/FEXCore-MIT-LICENSE.txt"
cp "$FEX_SOURCE_DIR/LICENSE-MADEIRA.md" "$FEX_DIST_DIR/licenses/LICENSE-MADEIRA.md"
cp "$FEX_SOURCE_DIR/COPYING.GPL-3.0" "$FEX_DIST_DIR/licenses/COPYING.GPL-3.0"
cp "$FEX_SOURCE_DIR/CONTRIBUTING.md" "$FEX_DIST_DIR/licenses/CONTRIBUTING.md"
cp "$FEX_SOURCE_DIR/.gitmodules" "$FEX_DIST_DIR/licenses/FEX-GITMODULES.txt"
mkdir -p "$FEX_DIST_DIR/licenses/third-party"
while IFS= read -r -d '' license_file; do
  relative="${license_file#"$FEX_SOURCE_DIR/"}"
  destination="$FEX_DIST_DIR/licenses/third-party/$relative"
  mkdir -p "$(dirname "$destination")"
  cp "$license_file" "$destination"
done < <(find "$FEX_SOURCE_DIR" -name .git -prune -o -type f \
  \( -iname 'LICENSE*' -o -iname 'COPYING*' -o -iname 'COPYRIGHT*' \) -print0)
{
  printf 'FEX repository: %s\n' "$FEX_SOURCE_REPO"
  printf 'FEX commit: %s\n' "$actual_pin"
  printf 'FEXCore source tree: %s\n' "$actual_fexcore_tree"
  printf 'FEX top-level CMake blob: %s\n' "$actual_cmake_blob"
  printf 'FEX submodule manifest blob: %s\n' "$actual_gitmodules_blob"
  printf 'FEXCore upstream baseline licence: MIT (FEXCore/LICENSE)\n'
  printf 'FEXCore Madeira contributions: GPL-3.0-or-later from 2026-08-28; mixed files require GPL-3.0-or-later-compatible terms\n'
  printf 'FEXCore post-cutoff provenance: 84 commits after 2026-08-28; 54 FEXCore files changed versus FEX-2611\n'
  printf 'FEXCore archive source overlap: libFEXCore.a (Core.cpp.o, CPUBackend.cpp.o, Arm64Emitter.cpp.o); libFEXCore_Base.a (Allocator.cpp.o); libJemallocLibs.a (AllocatorHooks.cpp.o)\n'
  printf 'Akatsubaki app licence: %s\n' "$app_license_id"
  printf 'Combined app/FEXCore compatibility: BLOCKED (GPL-3.0-or-later FEXCore modifications vs GPL-2.0-only app)\n'
  printf 'Artifact use: PRIVATE ENGINEERING EVALUATION ONLY; DO NOT LINK OR SHIP IN APP\n'
  printf 'Submodules:\n'
  git -C "$FEX_SOURCE_DIR" submodule status --recursive
  printf 'Target: arm64-apple-ios\n'
  printf 'iOS deployment target: 16.0\n'
  printf 'iPhoneOS SDK: %s\n' "$SDK_VERSION"
  printf 'Xcode: %s\n' "$XCODE_VERSION"
  printf 'CMake: %s\n' "$(cmake --version | head -n 1)"
  printf 'Ninja: %s\n' "$(ninja --version)"
  printf 'Status: STATIC LIBRARY BUILD ONLY; CONSUMER LINK PROBE PASSED; NOT LINKED INTO AKATSUBAKI EMU\n'
  printf '\nSHA-256:\n'
  shasum -a 256 "${libraries[@]}"
} > "$FEX_DIST_DIR/manifest.txt"

printf 'FEXCore iOS arm64 libraries built and validated.\n'
