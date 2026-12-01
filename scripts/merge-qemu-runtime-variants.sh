#!/usr/bin/env bash
set -euo pipefail

JIT_REQUEST="${1:?usage: merge-qemu-runtime-variants.sh <jit-package> <tci-package> <build/output-name>}"
TCI_REQUEST="${2:?usage: merge-qemu-runtime-variants.sh <jit-package> <tci-package> <build/output-name>}"
OUT_REQUEST="${3:?usage: merge-qemu-runtime-variants.sh <jit-package> <tci-package> <build/output-name>}"

fail() { echo "QEMU runtime merge failed: $*" >&2; exit 1; }

ROOT="$(pwd -P)"
BUILD_ROOT="$ROOT/build"
mkdir -p "$BUILD_ROOT"
[[ ! -L "$BUILD_ROOT" && "$(cd "$BUILD_ROOT" && pwd -P)" == "$BUILD_ROOT" ]] || fail "unsafe build directory"

case "$OUT_REQUEST" in
  build/*) OUT_NAME="${OUT_REQUEST#build/}" ;;
  *) fail "output must be a named direct child of build/: $OUT_REQUEST" ;;
esac
case "$OUT_NAME" in
  ""|"."|".."|*/*|*\\*) fail "output must be a simple directory name beneath build/: $OUT_REQUEST" ;;
esac
OUT="$BUILD_ROOT/$OUT_NAME"
[[ ! -L "$OUT" ]] || fail "refusing symlink output directory: $OUT"
[[ ! -e "$OUT" || -d "$OUT" ]] || fail "output exists and is not a directory: $OUT"

[[ -d "$JIT_REQUEST" && -d "$TCI_REQUEST" ]] || fail "input package directory is missing"
JIT_DIR="$(cd "$JIT_REQUEST" && pwd -P)"
TCI_DIR="$(cd "$TCI_REQUEST" && pwd -P)"
[[ "$JIT_DIR" != "$TCI_DIR" ]] || fail "JIT and TCI inputs must be different directories"

path_is_within() {
  local candidate="$1" parent="$2"
  case "$candidate/" in "$parent/"*) return 0 ;; esac
  return 1
}
if path_is_within "$JIT_DIR" "$OUT" || path_is_within "$TCI_DIR" "$OUT" \
  || path_is_within "$OUT" "$JIT_DIR" || path_is_within "$OUT" "$TCI_DIR"; then
  fail "output directory must not contain or be contained by either input package"
fi

for package in "$JIT_DIR" "$TCI_DIR"; do
  [[ -d "$package/Frameworks" && ! -L "$package/Frameworks" && -d "$package/QEMU" && ! -L "$package/QEMU" ]] || fail "incomplete or symlinked package: $package"
  if [[ "$package" == "$JIT_DIR" ]]; then
    [[ -d "$package/QEMU/JIT" && ! -L "$package/QEMU/JIT" ]] || fail "missing JIT runtime data directory: $package/QEMU/JIT"
    [[ -s "$package/QEMU/JIT/runtime-library-path.txt" ]] || fail "missing JIT runtime manifest: $package/QEMU/JIT/runtime-library-path.txt"
    [[ -s "$package/QEMU/JIT/exports.txt" ]] || fail "missing JIT mode export report: $package/QEMU/JIT/exports.txt"
  else
    [[ -s "$package/QEMU/backend.txt" ]] || fail "missing TCI backend manifest: $package/QEMU/backend.txt"
    tci_backend="$(tr -d '\r\n' < "$package/QEMU/backend.txt")"
    [[ "$tci_backend" == "standard-tci" ]] || fail "TCI runtime is not the selected standard TCI backend: $tci_backend"
  fi
  [[ -s "$package/UTM-SOURCE-REVISION.txt" ]] || fail "missing UTM source revision: $package"
  [[ -s "$package/QEMU-SOURCE-URL.txt" ]] || fail "missing QEMU source URL: $package"
  [[ -s "$package/QEMU/runtime-library-path.txt" ]] || fail "missing runtime library manifest: $package"
  manifest_lines="$(awk 'END { print NR }' "$package/QEMU/runtime-library-path.txt")"
  [[ "$manifest_lines" -eq 1 ]] || fail "runtime library manifest must contain exactly one line: $package"
  [[ -s "$package/exports.txt" ]] || fail "missing exports report: $package"
done
jit_qemu_source_url="$(tr -d '\r\n' < "$JIT_DIR/QEMU-SOURCE-URL.txt")"
tci_qemu_source_url="$(tr -d '\r\n' < "$TCI_DIR/QEMU-SOURCE-URL.txt")"
[[ -n "$jit_qemu_source_url" && "$jit_qemu_source_url" == "$tci_qemu_source_url" ]] || fail "JIT and TCI artifacts were built from different or empty QEMU source URLs"

jit_revision="$(tr -d '\r\n' < "$JIT_DIR/UTM-SOURCE-REVISION.txt")"
tci_revision="$(tr -d '\r\n' < "$TCI_DIR/UTM-SOURCE-REVISION.txt")"
[[ -n "$jit_revision" && "$jit_revision" == "$tci_revision" ]] || fail "JIT and TCI artifacts were built from different UTM revisions"

required_symbols=(qemu_init qemu_main_loop qemu_cleanup qemu_system_shutdown_request)
for symbol in "${required_symbols[@]}"; do
  grep -Eq "[[:space:]]_?${symbol}$" "$JIT_DIR/exports.txt" || fail "JIT artifact is missing required export: $symbol"
  grep -Eq "[[:space:]]_?${symbol}$" "$TCI_DIR/exports.txt" || fail "TCI artifact is missing required export: $symbol"
done
if grep -Eq '[[:space:]]_?isteam_qemu_set_jit_callbacks
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$JIT_DIR/exports.txt" || fail "JIT artifact is missing the StikJIT callback export"
if if grep -Eq '[[:space:]]_?isteam_qemu_set_jit_callbacks
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$JIT_DIR/exports.txt" || fail "JIT artifact is missing the StikJIT callback export"
if grep -Eq '[[:space:]]_?isteam_qemu_set_jit_callbacks$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$JIT_DIR/exports.txt" || fail "JIT artifact is missing the StikJIT callback export"
if grep -Eq '[[:space:]]_?isteam_qemu_set_jit_callbacks$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
 "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi$' "$TCI_DIR/exports.txt"; then
  fail "TCI artifact unexpectedly contains the StikJIT callback export"
fi
grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$TCI_DIR/exports.txt" || fail "TCI artifact is missing the standard-TCI backend marker"
if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker$' "$JIT_DIR/exports.txt"; then
  fail "JIT artifact unexpectedly contains the standard-TCI backend marker"
fi

safe_relative_path() {
  local value="$1" part
  local -a components=()
  [[ -n "$value" && "$value" != /* && "$value" != */ && "$value" != *\\* ]] || return 1
  IFS='/' read -r -a components <<< "$value"
  for part in "${components[@]}"; do
    [[ -n "$part" && "$part" != "." && "$part" != ".." ]] || return 1
  done
}
jit_library="$(tr -d '\r\n' < "$JIT_DIR/QEMU/runtime-library-path.txt")"
tci_library="$(tr -d '\r\n' < "$TCI_DIR/QEMU/runtime-library-path.txt")"
safe_relative_path "$jit_library" || fail "unsafe JIT library path in manifest"
safe_relative_path "$tci_library" || fail "unsafe TCI library path in manifest"
[[ "$jit_library" == Frameworks/* && "$tci_library" == Frameworks/* ]] || fail "runtime libraries must be inside Frameworks/"
[[ -f "$JIT_DIR/$jit_library" ]] || fail "JIT library missing from package: $jit_library"
[[ -f "$TCI_DIR/$tci_library" ]] || fail "TCI library missing from package: $tci_library"

tci_framework_relative="${tci_library#Frameworks/}"
tci_framework_component="${tci_framework_relative%%/*}"
[[ -n "$tci_framework_component" && "$tci_framework_component" != "TCI" ]] || fail "invalid TCI framework component in manifest"

TEMP_OUT="$BUILD_ROOT/.${OUT_NAME}.tmp.$$"
[[ ! -e "$TEMP_OUT" && ! -L "$TEMP_OUT" ]] || fail "temporary output already exists: $TEMP_OUT"
cleanup() { [[ -z "${TEMP_OUT:-}" ]] || rm -rf "$TEMP_OUT"; }
trap cleanup EXIT
mkdir -p "$TEMP_OUT/Frameworks" "$TEMP_OUT/QEMU/JIT" "$TEMP_OUT/QEMU/TCI"

merge_framework_tree() {
  local source_root="$1" destination_root="$2" excluded_top_level="${3:-}"
  local entry relative target link_target part
  while IFS= read -r -d '' entry; do
    relative="${entry#"$source_root"/}"
    if [[ -n "$excluded_top_level" && ( "$relative" == "$excluded_top_level" || "$relative" == "$excluded_top_level/"* ) ]]; then
      continue
    fi
    target="$destination_root/$relative"
    if [[ -L "$entry" ]]; then
      link_target="$(readlink "$entry")"
      [[ "$link_target" != /* && "$link_target" != *\\* ]] || fail "unsafe framework symlink: $relative -> $link_target"
      local -a link_components=()
      IFS='/' read -r -a link_components <<< "$link_target"
      resolved_link="$(python3 -c 'import os,sys; print(os.path.normpath(os.path.join(os.path.dirname(sys.argv[1]), sys.argv[2])))' "$relative" "$link_target")" \
        || fail "could not resolve framework symlink: $relative -> $link_target"
      [[ "$resolved_link" != ".." && "$resolved_link" != ../* && "$resolved_link" != /* ]] \
        || fail "framework symlink escapes its tree: $relative -> $link_target"
      if [[ -e "$target" || -L "$target" ]]; then
        [[ -L "$target" && "$link_target" == "$(readlink "$target")" ]] || fail "conflicting framework symlink: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    elif [[ -d "$entry" ]]; then
      [[ ! -e "$target" || -d "$target" ]] || fail "framework file/directory collision: $relative"
      mkdir -p "$target"
    elif [[ -f "$entry" ]]; then
      if [[ -e "$target" ]]; then
        [[ -f "$target" ]] && cmp -s "$entry" "$target" || fail "different JIT/TCI dependency bytes: $relative"
      else
        mkdir -p "$(dirname "$target")"
        cp -a "$entry" "$target"
      fi
    else
      fail "unsupported framework entry: $relative"
    fi
  done < <(find "$source_root" -mindepth 1 -print0)
}

# Keep the complete TCI dependency closure separate from the JIT build.
# UTM builds the two iOS sysroots independently; dependencies with the same
# install name (for example phodav) can legitimately have different bytes.
merge_framework_tree "$JIT_DIR/Frameworks" "$TEMP_OUT/Frameworks"
[[ ! -e "$TEMP_OUT/Frameworks/TCI" && ! -L "$TEMP_OUT/Frameworks/TCI" ]] || fail "JIT frameworks already use the reserved Frameworks/TCI path"
mkdir -p "$TEMP_OUT/Frameworks/TCI"
tci_component_source="$TCI_DIR/Frameworks/$tci_framework_component"
[[ ! -L "$tci_component_source" ]] || fail "TCI runtime library component must not be a symlink"
[[ -d "$tci_component_source" || -f "$tci_component_source" ]] || fail "TCI runtime library component is missing: $tci_framework_component"
merge_framework_tree "$TCI_DIR/Frameworks" "$TEMP_OUT/Frameworks/TCI"

# Relocate every TCI Mach-O's @rpath search path to the isolated TCI root.
# Removing inherited paths is important: an @executable_path/Frameworks entry
# could otherwise resolve a JIT dependency before the matching TCI dependency.
# Re-sign each modified image ad hoc; the final app is subsequently signed by
# the user's installation/signing workflow.
add_variant_rpath() {
  local variant_root="$1" binary description relative rpath load_commands existing_rpath
  while IFS= read -r -d '' binary; do
    description="$(file "$binary" 2>/dev/null || true)"
    [[ "$description" == *"Mach-O"* ]] || continue
    [[ "$description" == *"dynamically linked shared library"* || "$description" == *"executable"* ]] || continue

    relative="$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$variant_root" "$(dirname "$binary")")" \
      || fail "could not calculate TCI runpath for $binary"
    rpath="@loader_path/$relative"
    load_commands="$(otool -l "$binary" 2>/dev/null)" || fail "could not inspect TCI Mach-O load commands: $binary"

    while IFS= read -r existing_rpath; do
      [[ -n "$existing_rpath" ]] || continue
      install_name_tool -delete_rpath "$existing_rpath" "$binary" \
        || fail "could not remove inherited TCI runpath '$existing_rpath' from $binary"
    done < <(awk '/cmd LC_RPATH/{getline; getline; if ($1 == "path") { sub(/^[[:space:]]*path[[:space:]]+/, ""); sub(/[[:space:]]+\(offset .*/, ""); print }}' <<< "$load_commands")

    install_name_tool -add_rpath "$rpath" "$binary" \
      || fail "could not add isolated TCI runpath '$rpath' to $binary"
    codesign --force --sign - --timestamp=none "$binary" \
      || fail "could not ad-hoc sign modified TCI Mach-O: $binary"
  done < <(find "$variant_root" -type f -print0)
}
add_variant_rpath "$TEMP_OUT/Frameworks/TCI"

tci_library_merged="Frameworks/TCI/$tci_framework_relative"
cp -a "$JIT_DIR/QEMU/JIT/." "$TEMP_OUT/QEMU/JIT/"
cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"
printf '%s\n' "$jit_library" > "$TEMP_OUT/QEMU/JIT/runtime-library-path.txt"
printf '%s\n' "$tci_library_merged" > "$TEMP_OUT/QEMU/TCI/runtime-library-path.txt"
cp "$JIT_DIR/exports.txt" "$TEMP_OUT/QEMU/JIT/exports.txt"
cp "$TCI_DIR/exports.txt" "$TEMP_OUT/QEMU/TCI/exports.txt"
cp "$JIT_DIR/UTM-SOURCE-REVISION.txt" "$TEMP_OUT/UTM-SOURCE-REVISION.txt"
printf '%s\n' "$jit_qemu_source_url" > "$TEMP_OUT/QEMU-SOURCE-URL.txt"
cp "$JIT_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-JIT-archive-Info.plist" 2>/dev/null || true
cp "$TCI_DIR/UTM-archive-Info.plist" "$TEMP_OUT/UTM-TCI-archive-Info.plist" 2>/dev/null || true

{
  echo "JIT=$jit_library"
  echo "TCI=$tci_library_merged"
  echo "TCI_ENGINE=standard-tci"
  echo "TCI_CONFIGURE_FLAG=--enable-tcg-interpreter"
  echo "UTM_REVISION=$jit_revision"
  echo "QEMU_SOURCE_URL=$jit_qemu_source_url"
} > "$TEMP_OUT/QEMU/runtime-mode-manifest.txt"
{
  echo "=== JIT runtime ==="
  cat "$JIT_DIR/BUILD-INFO.txt" 2>/dev/null || true
  echo "=== TCI runtime ==="
  cat "$TCI_DIR/BUILD-INFO.txt" 2>/dev/null || true
} > "$TEMP_OUT/BUILD-INFO.txt"
{
  echo "=== JIT exports ==="
  cat "$JIT_DIR/exports.txt"
  echo "=== TCI exports ==="
  cat "$TCI_DIR/exports.txt"
} > "$TEMP_OUT/exports.txt"
for report in runtime-file-inventory.txt dependency-report.txt; do
  : > "$TEMP_OUT/$report"
  for package in "$JIT_DIR" "$TCI_DIR"; do
    if [[ -f "$package/$report" ]]; then
      echo "=== $package ===" >> "$TEMP_OUT/$report"
      cat "$package/$report" >> "$TEMP_OUT/$report"
    fi
  done
done

[[ -f "$TEMP_OUT/$jit_library" && -f "$TEMP_OUT/$tci_library_merged" ]] || fail "merged runtime libraries are missing"
[[ ! -L "$OUT" && ( ! -e "$OUT" || -d "$OUT" ) ]] || fail "output path changed during merge"
rm -rf "$OUT"
mv "$TEMP_OUT" "$OUT"
TEMP_OUT=""
echo "Merged JIT and no-JIT TCI runtime variants from UTM $jit_revision."
