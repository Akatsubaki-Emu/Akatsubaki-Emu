#!/usr/bin/env python3
"""Add resumable dependency builds to the pinned UTM build_dependencies.sh."""
from __future__ import annotations

def replace_once(source: str, old: str, new: str, label: str) -> str:
    if new in source: return source
    if old not in source: raise SystemExit(f"UTM build_dependencies.sh changed: cannot locate {label}")
    return source.replace(old, new, 1)

def replace_in_function(source: str, name: str, old: str, new: str, label: str) -> str:
    start = source.find(name + " ()")
    if start < 0: start = source.find(name + "()")
    if start < 0: raise SystemExit(f"UTM build_dependencies.sh changed: cannot locate {label} function")
    end = source.find("\n}\n", start)
    if end < 0: raise SystemExit(f"UTM build_dependencies.sh changed: unterminated {label} function")
    end += 3
    body = source[start:end]
    if new in body: return source
    if old not in body: raise SystemExit(f"UTM build_dependencies.sh changed: cannot locate {label}")
    return source[:start] + body.replace(old, new, 1) + source[end:]


RESUME_HELPERS = r'''# Validate restored source trees before resuming an older cache without a marker.
archive_is_complete() {
    URL="$1"
    FILE="$(basename "$URL")"
    NAME="$(printf '%s' "$FILE" | sed 's/\.tar\..*$//')"
    TARGET="$BUILD_DIR/$FILE"
    DIR="$BUILD_DIR/$NAME"
    [ -s "$TARGET" ] && [ -d "$DIR" ]
}
clone_is_complete() {
    REPO="$1"
    COMMIT="$2"
    DIR="$BUILD_DIR/$(basename "$REPO")"
    [ -d "$DIR/.git" ] || return 1
    CURRENT_COMMIT="$(git -C "$DIR" rev-parse HEAD 2>/dev/null)" || return 1
    [ "$CURRENT_COMMIT" = "$COMMIT" ]
}
restore_clone_submodules() {
    REPO="$1"
    DIR="$BUILD_DIR/$(basename "$REPO")"
    git -C "$DIR" submodule update --init --recursive --filter=tree:0
}
restore_all_submodules() {
    restore_clone_submodules "$WEBKIT_REPO" || return 1
    restore_clone_submodules "$EPOXY_REPO" || return 1
    restore_clone_submodules "$VULKAN_LOADER_REPO" || return 1
    restore_clone_submodules "$VIRGLRENDERER_REPO" || return 1
    restore_clone_submodules "$HYPERVISOR_REPO" || return 1
    restore_clone_submodules "$LIBUCONTEXT_REPO" || return 1
    restore_clone_submodules "$MESA_REPO" || return 1
    restore_clone_submodules "$MOLTENVK_REPO" || return 1
    restore_clone_submodules "$DXMT_REPO" || return 1
    restore_clone_submodules "$D3DMETAL_REPO" || return 1
    return 0
}
sources_are_complete() {
    for URL in "$PKG_CONFIG_SRC" "$FFI_SRC" "$ICONV_SRC" "$GETTEXT_SRC" "$PNG_SRC" "$JPEG_TURBO_SRC" "$GLIB_SRC" "$GPG_ERROR_SRC" "$GCRYPT_SRC" "$PIXMAN_SRC" "$OPENSSL_SRC" "$TPMS_SRC" "$SWTPM_SRC" "$OPUS_SRC" "$SPICE_PROTOCOL_SRC" "$SPICE_SERVER_SRC" "$JSON_GLIB_SRC" "$GST_SRC" "$GST_BASE_SRC" "$GST_GOOD_SRC" "$XML2_SRC" "$SOUP_SRC" "$PHODAV_SRC" "$SPICE_CLIENT_SRC" "$ZSTD_SRC" "$SLIRP_SRC" "$QEMU_SRC" "$LLVM15_SRC"; do
        archive_is_complete "$URL" || return 1
    done
    if [ -z "$SKIP_USB_BUILD" ]; then
        archive_is_complete "$USB_SRC" || return 1
        archive_is_complete "$USBREDIR_SRC" || return 1
    fi
    clone_is_complete "$WEBKIT_REPO" "$WEBKIT_COMMIT" || return 1
    clone_is_complete "$EPOXY_REPO" "$EPOXY_COMMIT" || return 1
    clone_is_complete "$VULKAN_LOADER_REPO" "$VULKAN_LOADER_COMMIT" || return 1
    clone_is_complete "$VIRGLRENDERER_REPO" "$VIRGLRENDERER_COMMIT" || return 1
    clone_is_complete "$HYPERVISOR_REPO" "$HYPERVISOR_COMMIT" || return 1
    clone_is_complete "$LIBUCONTEXT_REPO" "$LIBUCONTEXT_COMMIT" || return 1
    clone_is_complete "$MESA_REPO" "$MESA_COMMIT" || return 1
    clone_is_complete "$MOLTENVK_REPO" "$MOLTENVK_COMMIT" || return 1
    clone_is_complete "$DXMT_REPO" "$DXMT_COMMIT" || return 1
    clone_is_complete "$D3DMETAL_REPO" "$D3DMETAL_COMMIT" || return 1
    return 0
}
pkg_config_build_started() {
    FILE="$(basename "$PKG_CONFIG_SRC")"
    NAME="$(printf '%s' "$FILE" | sed 's/\.tar\..*$//')"
    [ -f "$BUILD_DIR/$NAME/Makefile" ]
}
'''


def patch_source(source: str) -> str:
    source = replace_once(source,
        '    echo "  -r, --rebuild    Avoid cleaning build directory."\n',
        '    echo "  -r, --rebuild    Avoid cleaning build directory."\n'
        '    echo "  -R, --resume     Resume an interrupted build from a verified cache."\n',
        "resume option help")
    source = replace_once(source,
        '    if [ -d "$DIR" -a -z "$REDOWNLOAD" ]; then\n',
        '    if [ -d "$DIR" -a -z "$REDOWNLOAD" ] && git -C "$DIR" cat-file -e "$COMMIT^{commit}" 2>/dev/null; then\n',
        "partial git clone validation")
    source = replace_once(source,
        'source "$PATCHES_DIR/sources"\n',
        'source "$PATCHES_DIR/sources"\n\n' + RESUME_HELPERS + '\n',
        "source-cache verification helpers")
    source = replace_once(source,
        'ARCH=\nREBUILD=\nQEMU_DIR=\nREDOWNLOAD=\n',
        'ARCH=\nREBUILD=\nRESUME=\nQEMU_DIR=\nREDOWNLOAD=\n',
        "resume option state")
    source = replace_once(source,
        '    -r | --rebuild )\n        REBUILD=y\n        ;;\n',
        '    -r | --rebuild )\n        REBUILD=y\n        ;;\n'
        '    -R | --resume )\n        RESUME=y\n        ;;\n',
        "resume option parser")
    source = replace_once(source,
        'if [ "x$ARCH" == "x" ]; then\n',
        'if [ -n "$RESUME" ] && { [ -n "$REBUILD" ] || [ -n "$REDOWNLOAD" ]; }; then\n'
        '    echo "Use --resume by itself; it cannot be combined with --rebuild or --download." >&2\n'
        '    exit 1\n'
        'fi\n\n'
        'if [ "x$ARCH" == "x" ]; then\n',
        "resume flag validation")
    source = replace_in_function(source, "build_pkg_config", 'if [ -z "$REBUILD" ]; then',
        'if [ -z "$REBUILD" ] || [ ! -f Makefile ]; then', "pkg-config configure recovery")
    source = replace_in_function(source, "build_openssl", 'if [ -z "$REBUILD" ]; then',
        'if [ -z "$REBUILD" ] || [ ! -f Makefile ]; then', "OpenSSL configure recovery")
    source = replace_in_function(source, "build", 'if [ -z "$REBUILD" ]; then',
        'if [ -z "$REBUILD" ] || { [ "$DIR" = "$QEMU_DIR" ] && [ ! -f build/build.ninja ]; } || { [ "$DIR" != "$QEMU_DIR" ] && [ ! -f Makefile ]; }; then',
        "autotools and QEMU configure recovery")
    source = replace_in_function(source, "meson_cross_build", 'if [ -z "$REBUILD" ]; then',
        'if [ -z "$REBUILD" ] || [ ! -f utm_build/build.ninja ]; then', "Meson configure recovery")
    source = replace_in_function(source, "cmake_build", 'if [ -z "$REBUILD" ]; then',
        'if [ -z "$REBUILD" ] || [ ! -f "$BUILDDIR/CMakeCache.txt" ] || { [ ! -f "$BUILDDIR/Makefile" ] && [ ! -f "$BUILDDIR/build.ninja" ]; }; then',
        "CMake configure recovery")
    mesa_old = '''    env -i PATH="$HOST_PATH" meson host_build --prefix="$PREFIX/host" --buildtype=release \\
        -Dllvm=enabled -Dstrip=true -Dopengl=false -Dgallium-drivers= -Dvulkan-drivers=kosmickrisp -Dplatforms=macos -Dmesa-clc=enabled -Dinstall-mesa-clc=true -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true'''
    mesa_new = '''    if [ -z "$REBUILD" ] || [ ! -f host_build/build.ninja ]; then
        rm -rf host_build
        env -i PATH="$HOST_PATH" meson host_build --prefix="$PREFIX/host" --buildtype=release \\
            -Dllvm=enabled -Dstrip=true -Dopengl=false -Dgallium-drivers= -Dvulkan-drivers=kosmickrisp -Dplatforms=macos -Dmesa-clc=enabled -Dinstall-mesa-clc=true -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true
    fi'''
    source = replace_once(source, mesa_old, mesa_new, "Mesa host configure recovery")
    source = replace_once(source,
        '    cd "$BUILD_DIR/WebKit.git/Source/ThirdParty/ANGLE"\n',
        '    DERIVED_DATA_ROOT="$(realpath "$BUILD_DIR")/derived-data"\n'
        '    mkdir -p "$DERIVED_DATA_ROOT"\n'
        '    cd "$BUILD_DIR/WebKit.git/Source/ThirdParty/ANGLE"\n',
        "ANGLE DerivedData root")
    source = replace_once(source,
        'xcodebuild archive -archivePath "ANGLE" \\',
        'xcodebuild archive -derivedDataPath "$DERIVED_DATA_ROOT/ANGLE" -archivePath "ANGLE" \\',
        "ANGLE persistent DerivedData")
    source = replace_once(source,
        '    cd "$BUILD_DIR/Hypervisor.git"\n',
        '    DERIVED_DATA_ROOT="$(realpath "$BUILD_DIR")/derived-data"\n'
        '    mkdir -p "$DERIVED_DATA_ROOT"\n'
        '    cd "$BUILD_DIR/Hypervisor.git"\n',
        "Hypervisor DerivedData root")
    source = replace_once(source,
        'xcodebuild archive -archivePath "Hypervisor" -scheme "$scheme" -sdk $SDK -configuration "$BUILD_CONFIGURATION" \\',
        'xcodebuild archive -derivedDataPath "$DERIVED_DATA_ROOT/Hypervisor" -archivePath "Hypervisor" -scheme "$scheme" -sdk $SDK -configuration "$BUILD_CONFIGURATION" \\',
        "Hypervisor persistent DerivedData")
    source = replace_once(source,
        'if [ ! -f "$BUILD_DIR/BUILD_SUCCESS" ]; then\n    if [ ! -z "$REBUILD" ]; then\n',
        'if [ ! -f "$BUILD_DIR/BUILD_SUCCESS" ]; then\n    if [ ! -z "$REBUILD" ] && [ -z "$RESUME" ]; then\n',
        "resume precheck")
    source = replace_once(source,
        'if [ -z "$REBUILD" ]; then\n    download_all\nfi\n',
        '''if [ -n "$RESUME" ]; then
    if [ -f "$BUILD_DIR/BUILD_SUCCESS" ]; then
        echo "Dependency build is already complete; nothing to resume."
        exit 0
    fi
    if [ -f "$BUILD_DIR/SOURCES_READY" ]; then
        if ! sources_are_complete; then
            echo "Cached source marker exists but source archives or pinned checkouts are incomplete; refusing destructive resume." >&2
            exit 1
        fi
    elif sources_are_complete && pkg_config_build_started; then
        echo "Recovered complete sources from a previous cache."
        touch "$BUILD_DIR/SOURCES_READY"
    else
        echo "Source phase is incomplete or has no build checkpoint; completing downloads before resuming."
        download_all
        touch "$BUILD_DIR/SOURCES_READY"
    fi
    restore_all_submodules
    REBUILD=y
elif [ -z "$REBUILD" ]; then
    rm -f "$BUILD_DIR/SOURCES_READY"
    download_all
    touch "$BUILD_DIR/SOURCES_READY"
fi
''',
        "marker-guarded source phase")
    source = source.replace("Deleting old sysroot!", "Preparing dependency sysroot.")
    source = replace_once(source,
        'rm -rf "$PREFIX/"*\n',
        'if [ -z "$RESUME" ]; then\n    rm -rf "$PREFIX/"*\n',
        "preserve sysroot on resume")
    source = replace_once(source,
        'rm -f "$BUILD_DIR/cross.cmake"\n',
        'rm -f "$BUILD_DIR/cross.cmake"\nelse\n    echo "Preserving cached source, build and sysroot state for resume."\nfi\n',
        "preserve cross files on resume")
    required = ("--resume","SOURCES_READY","sources_are_complete","pkg_config_build_started","restore_all_submodules",
        'git -C "$DIR" cat-file -e "$COMMIT^{commit}"', "[ ! -f utm_build/build.ninja ]",
        '[ ! -f "$BUILDDIR/CMakeCache.txt" ]',
        'xcodebuild archive -derivedDataPath "$DERIVED_DATA_ROOT/ANGLE"',
        'xcodebuild archive -derivedDataPath "$DERIVED_DATA_ROOT/Hypervisor"',
        "Preserving cached source, build and sysroot state for resume")
    missing = [token for token in required if token not in source]
    if missing: raise SystemExit("UTM resume patch verification failed: " + ", ".join(missing))
    return source
