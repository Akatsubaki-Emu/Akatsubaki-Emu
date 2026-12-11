#!/usr/bin/env python3
"""Install narrow, idempotent iOS/QEMU fixes into UTM's dependency build script."""
from pathlib import Path
import sys


TCI_BUILD_FAMILY_MARKER = 'PLATFORM_FAMILY_NAME="$PLATFORM_FAMILY_PREFIX-TCI"'

TCI_TARGET_LIST_DEFAULT = "x86_64-softmmu"
TCI_TARGET_LIST_UPSTREAM = "aarch64-softmmu,i386-softmmu,ppc-softmmu,ppc64-softmmu,riscv64-softmmu,x86_64-softmmu,m68k-softmmu"
TCI_TARGET_LIST_PATTERN = r"^[a-z0-9_]+-softmmu(,[a-z0-9_]+-softmmu)*$"
TCI_UPSTREAM_FLAGS_PREFIX = 'TCI_BUILD_FLAGS="--enable-tcg-threaded-interpreter --target-list='
TCI_FLAGS_PREFIX = 'TCI_BUILD_FLAGS="--enable-tcg-interpreter --target-list='


def tci_target_list_shell_block() -> str:
    """Return the validated Bash block used by UTM's iOS TCI build."""
    default = TCI_TARGET_LIST_DEFAULT
    return (
        'TCI_GUEST_TARGETS="${ISTEAM_QEMU_TCI_TARGET_LIST:-' + default + '}"\n'
        'if [[ ! "$TCI_GUEST_TARGETS" =~ ' + TCI_TARGET_LIST_PATTERN + ' ]]; then\n'
        '    echo "Invalid ISTEAM_QEMU_TCI_TARGET_LIST: $TCI_GUEST_TARGETS (expected comma-separated *-softmmu targets)." >&2\n'
        '    exit 1\n'
        'fi'
    )


def patch_tci_target_list(source: str) -> str:
    """Default TCI to x86-64 while preserving a validated multi-architecture override."""
    marker = 'TCI_GUEST_TARGETS="'
    if marker in source:
        required = (
            marker,
            '[[ ! "$TCI_GUEST_TARGETS" =~ ' + TCI_TARGET_LIST_PATTERN + ' ]]',
            'TCI_BUILD_FLAGS="--enable-tcg-interpreter --target-list=$TCI_GUEST_TARGETS',
            '--target-list=$TCI_GUEST_TARGETS',
        )
        if "--enable-tcg-threaded-interpreter" in source:
            raise SystemExit("Existing TCI override is not the selected standard TCI backend")
        if any(token not in source for token in required):
            raise SystemExit("Existing TCI override is incomplete")
        return source

    if source.count(TCI_UPSTREAM_FLAGS_PREFIX) != 1:
        raise SystemExit("UTM TCI_BUILD_FLAGS target-list anchor changed")
    start = source.index(TCI_UPSTREAM_FLAGS_PREFIX)
    line_start = source.rfind("\n", 0, start) + 1
    indent = source[line_start:start]
    target_start = start + len(TCI_UPSTREAM_FLAGS_PREFIX)
    quote_end = source.find('"', target_start)
    if quote_end < 0:
        raise SystemExit("UTM TCI_BUILD_FLAGS quote is missing")
    target_end = source.find(" ", target_start, quote_end)
    if target_end < 0 or source[target_start:target_end] != TCI_TARGET_LIST_UPSTREAM:
        raise SystemExit("UTM upstream TCI target list changed; review before patching")

    line_end = source.find("\n", quote_end)
    if line_end < 0:
        line_end = len(source)
    flags_tail = source[target_end:quote_end]
    suffix = source[quote_end + 1:line_end]
    new_lines = [indent + line for line in tci_target_list_shell_block().splitlines()]
    new_lines.append(
        indent + TCI_FLAGS_PREFIX + '$TCI_GUEST_TARGETS'
        + flags_tail + '"' + suffix
    )
    return source[:line_start] + "\n".join(new_lines) + source[line_end:]




def validate_tci_build_directory(source: str) -> None:
    if "ios-tci" not in source or TCI_BUILD_FAMILY_MARKER not in source:
        raise SystemExit("UTM build_dependencies.sh no longer isolates the iOS TCI build directory")


def replace_once(source: str, old: str, new: str, label: str) -> str:
    if new in source:
        return source
    if old not in source:
        raise SystemExit(f"UTM build_dependencies.sh changed: cannot locate {label}")
    return source.replace(old, new, 1)


def patch_resumable_builds(source: str) -> str:
    marker = "# Akatsubaki resumable dependency build patch v1"
    required = (
        marker,
        'RESUME_INCOMPLETE="${RESUME_INCOMPLETE:-0}"',
        'SOURCE_READY="$DIR/.akatsubaki-source-ready"',
        'touch "$SOURCE_READY"',
        'CLONE_READY="$DIR/.akatsubaki-clone-ready"',
        'touch "$CLONE_READY"',
        "meson setup --reconfigure utm_build",
        'CMakeCache.txt',
        "Preserving existing sysroot",
        'rm -f "$OUTPUT_INCLUDES/IOKit/storage/IOMedia.h" # needed to pass QEMU check',
        '-derivedDataPath "$BASEDIR/$BUILD_DIR/DerivedData/ANGLE"',
        '-derivedDataPath "$BASEDIR/$BUILD_DIR/DerivedData/Hypervisor"',
    )
    if marker in source:
        missing = [item for item in required if item not in source]
        if missing:
            raise SystemExit("UTM resumable-build patch is incomplete: " + ", ".join(missing))
        return source

    def replace_resume_once(text: str, old: str, new: str, label: str) -> str:
        if new in text:
            return text
        count = text.count(old)
        if count != 1:
            raise SystemExit(f"expected exactly one upstream {label} anchor, found {count}")
        return text.replace(old, new, 1)

    retry_anchors = ("RETRY_DELAY=3\n", 'RETRY_DELAY="${RETRY_DELAY:-15}"\n')
    retry_anchor_matches = [anchor for anchor in retry_anchors if source.count(anchor) == 1]
    if len(retry_anchor_matches) != 1:
        found = sum(source.count(anchor) for anchor in retry_anchors)
        raise SystemExit(f"expected exactly one upstream retry delay anchor, found {found}")
    retry_anchor = retry_anchor_matches[0]
    source = replace_resume_once(
        source,
        '    rm "$OUTPUT_INCLUDES/IOKit/storage/IOMedia.h" # needed to pass QEMU check',
        '    rm -f "$OUTPUT_INCLUDES/IOKit/storage/IOMedia.h" # needed to pass QEMU check',
        "optional IOKit private header removal",
    )
    source = replace_resume_once(
        source,
        retry_anchor,
        retry_anchor + "\n" + marker + '\nRESUME_INCOMPLETE="${RESUME_INCOMPLETE:-0}"\n',
        "retry delay",
    )
    source = replace_resume_once(
        source,
        '    DATA="$PATCHES_DIR/data/${NAME}"\n'
        '    if [ -f "$TARGET" -a -z "$REDOWNLOAD" ]; then',
        '    DATA="$PATCHES_DIR/data/${NAME}"\n'
        '    SOURCE_READY="$DIR/.akatsubaki-source-ready"\n'
        '    if [ "$RESUME_INCOMPLETE" = "1" ] && [ -f "$SOURCE_READY" ] && [ -z "$REDOWNLOAD" ]; then\n'
        '        echo "${GREEN}Reusing completed source tree ${DIR}.${NC}"\n'
        '        return\n'
        '    fi\n'
        '    if [ -f "$TARGET" -a -z "$REDOWNLOAD" ]; then',
        "source download marker",
    )
    source = replace_resume_once(
        source,
        '        echo "${GREEN}Downloading ${URL}${NC}"\n'
        '        retry curl -f -L -O "$URL"',
        '        rm -f "$FILE"\n'
        '        echo "${GREEN}Downloading ${URL}${NC}"\n'
        '        retry curl -f -L -O "$URL"',
        "partial download cleanup",
    )
    source_completion_variants = (
        (
            '    if [ -d "$DATA" ]; then\\n'
            '        echo "${GREEN}Patching data ${NAME}... ${NC}"\\n'
            '        cp -r "$DATA/" "$DIR"\\n'
            '    fi\\n'
            '}',
            '    if [ -d "$DATA" ]; then\\n'
            '        echo "${GREEN}Patching data ${NAME}... ${NC}"\\n'
            '        cp -r "$DATA/" "$DIR"\\n'
            '    fi\\n'
            '    if [ "$RESUME_INCOMPLETE" = "1" ]; then\\n'
            '        touch "$SOURCE_READY"\\n'
            '    fi\\n'
            '}',
        ),
        (
            '    if [ -d "$DATA" ]; then\\n'
            '        echo "${GREEN}Copying data from ${DATA} to ${DIR}${NC}"\\n'
            '        cp -r "$DATA" "$DIR"\\n'
            '    fi\\n'
            '}',
            '    if [ -d "$DATA" ]; then\\n'
            '        echo "${GREEN}Copying data from ${DATA} to ${DIR}${NC}"\\n'
            '        cp -r "$DATA" "$DIR"\\n'
            '    fi\\n'
            '    if [ "$RESUME_INCOMPLETE" = "1" ]; then\\n'
            '        touch "$SOURCE_READY"\\n'
            '    fi\\n'
            '}',
        ),
    )
    matching_source_completion = [
        variant for variant in source_completion_variants
        if source.count(variant[0]) == 1
    ]
    if len(matching_source_completion) != 1:
        found = sum(source.count(variant[0]) for variant in source_completion_variants)
        raise SystemExit(f"expected exactly one upstream source completion marker anchor, found {found}")
    source = replace_resume_once(
        source,
        *matching_source_completion[0],
        "source completion marker",
    )
    source = replace_resume_once(
        source,
        '    SUBDIRS="$3"\n'
        '    NAME="$(basename $REPO)"\n'
        '    DIR="$BUILD_DIR/$NAME"\n'
        '    if [ -d "$DIR" -a -z "$REDOWNLOAD" ]; then',
        '    SUBDIRS="$3"\n'
        '    NAME="$(basename $REPO)"\n'
        '    DIR="$BUILD_DIR/$NAME"\n'
        '    if [ "$RESUME_INCOMPLETE" = "1" ]; then\n'
        '        CLONE_READY="$DIR/.akatsubaki-clone-ready"\n'
        '        if [ -f "$CLONE_READY" ] && [ -z "$REDOWNLOAD" ]; then\n'
        '            echo "${GREEN}Reusing completed clone ${DIR}.${NC}"\n'
        '            return\n'
        '        fi\n'
        '        echo "${GREEN}Cloning ${REPO} for resumable build...${NC}"\n'
        '        retry clone_fresh "$REPO" "$DIR"\n'
        '        if [ ! -z "$SUBDIRS" ]; then\n'
        '            git -C "$DIR" sparse-checkout init\n'
        '            git -C "$DIR" sparse-checkout set $SUBDIRS\n'
        '        fi\n'
        '        retry git -C "$DIR" checkout "$COMMIT"\n'
        '        retry git -C "$DIR" submodule update --init --recursive --filter=tree:0\n'
        '        touch "$CLONE_READY"\n'
        '        return\n'
        '    fi\n'
        '    if [ -d "$DIR" -a -z "$REDOWNLOAD" ]; then',
        "clone completion marker",
    )
    source = replace_resume_once(
        source,
        '    if [ -z "$REBUILD" ]; then\n'
        '        rm -rf utm_build\n'
        '        echo "${GREEN}Configuring ${NAME}...${NC}"\n'
        '        meson utm_build --prefix="$PREFIX" --buildtype="$buildtype" --cross-file "$MESON_CROSS" "$@"\n'
        '    fi',
        '    if [ -z "$REBUILD" ]; then\n'
        '        if [ "$RESUME_INCOMPLETE" = "1" ] && [ -f utm_build/meson-private/coredata.dat ]; then\n'
        '            echo "${GREEN}Reconfiguring existing Meson build for ${NAME}...${NC}"\n'
        '            if ! meson setup --reconfigure utm_build --prefix="$PREFIX" --buildtype="$buildtype" --cross-file "$MESON_CROSS" "$@"; then\n'
        '                echo "${YELLOW}Discarding invalid Meson state for ${NAME} and configuring cleanly.${NC}"\n'
        '                rm -rf utm_build\n'
        '                meson utm_build --prefix="$PREFIX" --buildtype="$buildtype" --cross-file "$MESON_CROSS" "$@"\n'
        '            fi\n'
        '        else\n'
        '            rm -rf utm_build\n'
        '            echo "${GREEN}Configuring ${NAME}...${NC}"\n'
        '            meson utm_build --prefix="$PREFIX" --buildtype="$buildtype" --cross-file "$MESON_CROSS" "$@"\n'
        '        fi\n'
        '    fi',
        "Meson build-directory resume",
    )
    cmake_anchors = (
        '    if [ -z "$REBUILD" ]; then\n'
        '        rm -rf "$BUILDDIR"\n'
        '        mkdir -p "$BUILDDIR"\n'
        '        echo "${GREEN}Configuring ${NAME}...${NC}"\n'
        '        cmake_clean_env -S . -B "$BUILDDIR" -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TOOLCHAIN" -DCMAKE_BUILD_TYPE="$buildtype" "$@"\n'
        '    fi',
        '    if [ -z "$REBUILD" ]; then\n'
        '        rm -rf "$BUILDDIR"\n'
        '        mkdir -p "$BUILDDIR"\n'
        '\n'
        '        echo "${GREEN}Configuring ${NAME}...${NC}"\n'
        '        cmake_clean_env -S . -B "$BUILDDIR" \\\n'
        '            -DCMAKE_INSTALL_PREFIX="$PREFIX" \\\n'
        '            -DCMAKE_BUILD_TYPE="$BUILD_CONFIGURATION" \\\n'
        '            -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TOOLCHAIN" \\\n'
        '            "$@"\n'
        '    fi',
    )
    cmake_anchor = next((anchor for anchor in cmake_anchors if source.count(anchor) == 1), None)
    if cmake_anchor is None:
        raise SystemExit("expected exactly one upstream CMake build-directory resume anchor, found 0")
    cmake_build_type = "BUILD_CONFIGURATION" if cmake_anchor == cmake_anchors[1] else "buildtype"
    cmake_reconfigure = (
        '    if [ -z "$REBUILD" ]; then\n'
        '        if [ "$RESUME_INCOMPLETE" = "1" ] && [ -f "$BUILDDIR/CMakeCache.txt" ]; then\n'
        '            echo "${GREEN}Reconfiguring existing CMake build for ${NAME}...${NC}"\n'
        '            if ! cmake_clean_env -S . -B "$BUILDDIR" -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TOOLCHAIN" -DCMAKE_BUILD_TYPE="$' + cmake_build_type + '" "$@"; then\n'
        '                echo "${YELLOW}Discarding invalid CMake state for ${NAME} and configuring cleanly.${NC}"\n'
        '                rm -rf "$BUILDDIR"\n'
        '                mkdir -p "$BUILDDIR"\n'
        '                cmake_clean_env -S . -B "$BUILDDIR" -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TOOLCHAIN" -DCMAKE_BUILD_TYPE="$' + cmake_build_type + '" "$@"\n'
        '            fi\n'
        '        else\n'
        '            rm -rf "$BUILDDIR"\n'
        '            mkdir -p "$BUILDDIR"\n'
        '            echo "${GREEN}Configuring ${NAME}...${NC}"\n'
        '            cmake_clean_env -S . -B "$BUILDDIR" -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_TOOLCHAIN_FILE="$CMAKE_TOOLCHAIN" -DCMAKE_BUILD_TYPE="$' + cmake_build_type + '" "$@"\n'
        '        fi\n'
        '    fi'
    )
    source = source.replace(cmake_anchor, cmake_reconfigure, 1)
    source = replace_resume_once(
        source,
        'echo "${GREEN}Deleting old sysroot!${NC}"\n'
        'rm -rf "$PREFIX/"*',
        'if [ "$RESUME_INCOMPLETE" = "1" ]; then\n'
        '    echo "${GREEN}Preserving existing sysroot for interrupted build resume.${NC}"\n'
        'else\n'
        '    echo "${GREEN}Deleting old sysroot!${NC}"\n'
        '    rm -rf "$PREFIX/"*\n'
        'fi',
        "sysroot preservation",
    )
    source = replace_resume_once(
        source,
        'env -i PATH=$PATH xcodebuild archive -archivePath "ANGLE" \\',
        'env -i PATH=$PATH xcodebuild archive -derivedDataPath "$BASEDIR/$BUILD_DIR/DerivedData/ANGLE" -archivePath "ANGLE" \\',
        "ANGLE DerivedData",
    )
    source = replace_resume_once(
        source,
        'env -i PATH=$PATH xcodebuild archive -archivePath "Hypervisor" -scheme "$scheme"',
        'env -i PATH=$PATH xcodebuild archive -derivedDataPath "$BASEDIR/$BUILD_DIR/DerivedData/Hypervisor" -archivePath "Hypervisor" -scheme "$scheme"',
        "Hypervisor DerivedData",
    )
    missing = [item for item in required if item not in source]
    if missing:
        raise SystemExit("UTM resumable-build patch verification failed: " + ", ".join(missing))
    return source


def patch_optional_iomedia_header_removal(source: str) -> str:
    """Tolerate SDKs where the private IOMedia header is already absent."""
    old = '    rm "$OUTPUT_INCLUDES/IOKit/storage/IOMedia.h" # needed to pass QEMU check'
    new = '    rm -f "$OUTPUT_INCLUDES/IOKit/storage/IOMedia.h" # needed to pass QEMU check'
    if new in source:
        return source
    if old not in source:
        raise SystemExit("UTM private-header removal command changed; review the IOMedia compatibility patch")
    return source.replace(old, new, 1)


def patch_script(source: str) -> str:
    source = patch_tci_target_list(source)
    # Keep the reusable workflow's freshness guard available before patching/building UTM.
    freshness_script = Path(__file__).with_name("check-build-freshness.sh")
    if not freshness_script.is_file():
        raise SystemExit("Required build freshness guard is missing: scripts/check-build-freshness.sh")

    source = patch_optional_iomedia_header_removal(source)

    download_hook = "download () {\n    URL=$1"
    download_patch = (
        "download () {\n"
        "    URL=$1\n"
        "    case \"$URL\" in\n"
        "        http://ftp.gnu.org/gnu/libiconv/*)\n"
        "            URL=\"https://ftp.gnu.org/pub/gnu/libiconv/${URL##*/}\"\n"
        "            ;;\n"
        "    esac"
    )
    source = replace_once(
        source, download_hook, download_patch,
        "GNU libiconv HTTPS download"
    )

    cross_marker = 'echo "has_function_dup3 = false" >> $cross'
    cross_override = 'echo "has_function_posix_memalign = true" >> $cross'
    source = replace_once(
        source, cross_marker,
        cross_marker + "\n    " + cross_override,
        "Meson cross-file feature overrides"
    )

    qemu_flags = 'QEMU_PLATFORM_BUILD_FLAGS="--enable-shared-lib --disable-cocoa --disable-sdl --disable-coreaudio --disable-slirp-smbd --enable-ucontext --with-coroutine=libucontext $HVF_FLAGS $TCI_BUILD_FLAGS"'
    # QEMU 10.0.12 exposes SPICE as its own CONFIG_SPICE backend, not an audio_drv_list value.
    # The runtime selects it with -audiodev spice after enabling the SPICE server.
    qemu_flags_with_spice_audio = 'QEMU_PLATFORM_BUILD_FLAGS="--enable-shared-lib --disable-cocoa --disable-sdl --disable-coreaudio --disable-slirp-smbd --enable-spice --enable-ucontext --with-coroutine=libucontext $HVF_FLAGS $TCI_BUILD_FLAGS"'
    qemu_flags_with_mode = (
        qemu_flags_with_spice_audio + "\n"
        'case "$PLATFORM" in\n'
        '    *-tci) ;; # TCI_BUILD_FLAGS already selects the standard TCI bytecode interpreter and guest targets.\n'
        '    *) QEMU_PLATFORM_BUILD_FLAGS="$QEMU_PLATFORM_BUILD_FLAGS --target-list=x86_64-softmmu" ;;\n'
        'esac'
    )
    source = replace_once(source, qemu_flags, qemu_flags_with_mode, "mode-aware iOS QEMU target-list configuration")

    qemu_build = 'build $QEMU_DIR --cross-prefix="" $QEMU_PLATFORM_BUILD_FLAGS $QEMU_DEBUG_FLAGS'
    qemu_patch_call = (
        'case "$PLATFORM" in\n'
        '    *-tci) : "${ISTEAM_QEMU_TCI_EXPORT_PATCHER:?ISTEAM_QEMU_TCI_EXPORT_PATCHER is required for TCI mode}"\n'
        '           python3 "$ISTEAM_QEMU_TCI_EXPORT_PATCHER" "$QEMU_DIR/system/qemu.symbols" ;;\n'
        '    *) : "${ISTEAM_QEMU_JIT_PATCHER:?ISTEAM_QEMU_JIT_PATCHER is required for JIT mode}"\n'
        '       python3 "$ISTEAM_QEMU_JIT_PATCHER" "$QEMU_DIR/tcg/region.c" ;;\n'
        'esac\n'
        ': "${ISTEAM_QEMU_MESON_PATCHER:?ISTEAM_QEMU_MESON_PATCHER is required}"\n'
        'python3 "$ISTEAM_QEMU_MESON_PATCHER" "$QEMU_DIR/meson.build"\n'
        + qemu_build
    )
    source = replace_once(source, qemu_build, qemu_patch_call, "QEMU configure invocation")

    configure_block = (
        '        ./configure --prefix="$PREFIX" --host="$CHOST" $@\n'
        '    fi\n'
        '    echo "${GREEN}Building ${NAME}...${NC}"'
    )
    configure_with_check = (
        '        ./configure --prefix="$PREFIX" --host="$CHOST" $@\n'
        '    fi\n'
        '    if [ "$DIR" = "$QEMU_DIR" ]; then\n'
        '        : "${IOS_COMPILER_RT:?IOS_COMPILER_RT is required for the QEMU link check}"\n'
        '        : "${ISTEAM_QEMU_LINK_VERIFIER:?ISTEAM_QEMU_LINK_VERIFIER is required}"\n'
        '        python3 "$ISTEAM_QEMU_LINK_VERIFIER" "$PWD/build/build.ninja" "$IOS_COMPILER_RT"\n'
        '    fi\n'
        '    echo "${GREEN}Building ${NAME}...${NC}"'
    )
    source = replace_once(source, configure_block, configure_with_check, "QEMU configure/build boundary")

    required = [
        'http://ftp.gnu.org/gnu/libiconv/*',
        'https://ftp.gnu.org/pub/gnu/libiconv/${URL##*/}',
        cross_override,
        '*-tci) ;; # TCI_BUILD_FLAGS already selects the standard TCI bytecode interpreter and guest targets.',
        "ISTEAM_QEMU_TCI_EXPORT_PATCHER is required for TCI mode",
        'python3 "$ISTEAM_QEMU_TCI_EXPORT_PATCHER" "$QEMU_DIR/system/qemu.symbols"',
        "--target-list=x86_64-softmmu",
        "--enable-spice",
        "ISTEAM_QEMU_TCI_TARGET_LIST",
        "TCI_GUEST_TARGETS",
        "--target-list=$TCI_GUEST_TARGETS",
        'python3 "$ISTEAM_QEMU_JIT_PATCHER" "$QEMU_DIR/tcg/region.c"',
        'python3 "$ISTEAM_QEMU_MESON_PATCHER" "$QEMU_DIR/meson.build"',
        'python3 "$ISTEAM_QEMU_LINK_VERIFIER" "$PWD/build/build.ninja" "$IOS_COMPILER_RT"',
    ]
    missing = [item for item in required if item not in source]
    if missing:
        raise SystemExit("UTM patch verification failed: " + ", ".join(missing))
    return source


def patch_build_utm_script(source: str) -> str:
    """Keep each Xcode archive's object/dependency files in a dedicated UTM-local tree."""
    marker = 'xcodebuild archive -archivePath "$OUTPUT"'
    patched_command = 'xcodebuild archive -derivedDataPath "$OUTPUT-derived-data" -archivePath "$OUTPUT"'
    if patched_command in source:
        if source.count(patched_command) != 1:
            raise SystemExit("UTM build_utm.sh has duplicate dedicated DerivedData arguments")
        return source
    archive_lines = [
        line for line in source.splitlines()
        if "xcodebuild archive" in line
    ]
    if len(archive_lines) != 1:
        raise SystemExit("UTM build_utm.sh changed: expected exactly one Xcode archive command")
    archive_line = archive_lines[0]
    if "-derivedDataPath" in archive_line:
        raise SystemExit("UTM build_utm.sh has an unrecognised DerivedData argument; review before patching")
    if marker not in archive_line:
        raise SystemExit("UTM build_utm.sh changed: cannot locate the expected archive output argument")
    return source.replace(marker, patched_command, 1)


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_utm_qemu_ios.py /path/to/UTM/scripts/build_dependencies.sh")
    path = Path(sys.argv[1])
    source = path.read_text(encoding="utf-8")
    validate_tci_build_directory(source)
    patched = patch_script(source)
    patched = patch_resumable_builds(patched)
    path.write_text(patched, encoding="utf-8")
    utm_root = path.parent.parent
    build_utm_path = utm_root / "scripts" / "build_utm.sh"
    if not build_utm_path.is_file():
        raise SystemExit("Required UTM Xcode build script is missing: scripts/build_utm.sh")
    build_utm_source = build_utm_path.read_text(encoding="utf-8")
    build_utm_path.write_text(patch_build_utm_script(build_utm_source), encoding="utf-8")
    print("Installed idempotent iOS QEMU JIT/TCI, Meson-link, Xcode DerivedData and pre-build verification hooks.")


if __name__ == "__main__":
    main()
