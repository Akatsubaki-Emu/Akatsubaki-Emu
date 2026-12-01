#!/usr/bin/env python3
import os
import subprocess
import sys
import unittest
import textwrap
from pathlib import Path
from tempfile import TemporaryDirectory

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))

import patch_qemu_meson_ios
import patch_qemu_stikjit_ios
import patch_utm_qemu_ios
import verify_qemu_meson_link


class QEMUBuildPatchTests(unittest.TestCase):
    def test_qemu_meson_patch_is_idempotent_and_targets_emulator_link_args(self):
        source = (
            "project('qemu', 'c')\n"
            "if 'objc' in all_languages\n"
            "  objc.get_supported_arguments(warn_flags)\n"
            "endif\n"
            "config_host_data.set('CONFIG_POSIX_MEMALIGN', "
            "cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
            "emulator_link_args = []\n"
            "emulator_link_args += ['-Wl,-force_load,libqemuutil.a']\n"
            "link_args = emulator_link_args\n"
        )
        runtime = "/toolchain/libclang_rt.ios.a"
        once = patch_qemu_meson_ios.patch_source(source, runtime)
        twice = patch_qemu_meson_ios.patch_source(once, runtime)
        self.assertEqual(once, twice)
        self.assertIn("config_host_data.set('CONFIG_POSIX_MEMALIGN', true)", twice)
        self.assertIn("emulator_link_args += ['-Wl,-objc_stubs_fast', '-lobjc', '-Wl,-force_load," + runtime + "', '-Wl,-map,qemu-link.map']", twice)
        self.assertLess(twice.index("emulator_link_args = []"), twice.index("emulator_link_args +="))
        self.assertIn("link_args = emulator_link_args", twice)
        self.assertIn("emulator_link_args += ['-Wl,-force_load,libqemuutil.a']", twice)
        self.assertEqual(twice.count("emulator_link_args += "), 2)
        self.assertNotIn("add_project_link_arguments", twice)

    def test_qemu_meson_patch_selects_the_compiler_block_among_multiple_objc_blocks(self):
        source = (
            "project('qemu', 'c')\n"
            "if 'objc' in all_languages\n"
            "  summary_info += {'Objective-C compiler': false}\n"
            "endif\n"
            "if 'objc' in all_languages\n"
            "  objc.get_supported_arguments(warn_flags)\n"
            "endif\n"
            "if 'objc' in all_languages\n"
            "  summary_info += {'OBJCFLAGS': ' '.join(get_option('objc_args'))}\n"
            "endif\n"
            "if 'objc' in all_languages\n"
            "  summary_info += {'QEMU_OBJCFLAGS': ' '.join(get_option('objc_args'))}\n"
            "endif\n"
            "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
            "emulator_link_args = []\n"
        )
        runtime = "/toolchain/libclang_rt.ios.a"
        patched = patch_qemu_meson_ios.patch_source(source, runtime)
        self.assertEqual(patched.count("if 'objc' in all_languages"), 4)
        self.assertIn(
            "objc.get_supported_arguments(warn_flags, checked: 'off') + objc.get_supported_arguments(['-fno-objc-msgsend-class-selector-stubs'], checked: 'require')",
            patched,
        )
        self.assertIn("summary_info += {'Objective-C compiler': false}", patched)
        self.assertIn("summary_info += {'OBJCFLAGS': ' '.join(get_option('objc_args'))}", patched)
        self.assertIn("summary_info += {'QEMU_OBJCFLAGS': ' '.join(get_option('objc_args'))}", patched)
        self.assertEqual(patch_qemu_meson_ios.patch_source(patched, runtime), patched)


    def test_qemu_meson_patch_replaces_a_stale_runtime_path(self):
        source = (
            "project('qemu', 'c')\n"
            "if 'objc' in all_languages\n"
            "  objc.get_supported_arguments(warn_flags)\n"
            "endif\n"
            "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
            "emulator_link_args = []\n"
            "emulator_link_args += ['-Wl,-force_load,libqemuutil.a']\n"
        )
        first = patch_qemu_meson_ios.patch_source(source, "/old/libclang_rt.ios.a")
        legacy = first.replace(
            patch_qemu_meson_ios.MARKER_COMMENT,
            patch_qemu_meson_ios.LEGACY_MARKER_COMMENT
        )
        updated = patch_qemu_meson_ios.patch_source(legacy, "/new/libclang_rt.ios.a")
        self.assertNotIn(patch_qemu_meson_ios.LEGACY_MARKER_COMMENT, updated)
        self.assertNotIn("/old/libclang_rt.ios.a", updated)
        self.assertIn("-Wl,-force_load,/new/libclang_rt.ios.a", updated)
        self.assertIn("-Wl,-map,qemu-link.map", updated)
        self.assertIn("-Wl,-objc_stubs_fast", updated)
        self.assertIn("'-lobjc'", updated)
        self.assertIn("emulator_link_args += ['-Wl,-force_load,libqemuutil.a']", updated)
        self.assertEqual(updated.count("emulator_link_args += "), 2)

    def test_qemu_meson_patch_fails_if_owned_marker_is_detached(self):
        source = (
            "project('qemu', 'c')\n"
            "if 'objc' in all_languages\n"
            "  objc.get_supported_arguments(warn_flags)\n"
            "endif\n"
            "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
            "emulator_link_args = []\n"
        )
        patched = patch_qemu_meson_ios.patch_source(source, "/toolchain/libclang_rt.ios.a")
        detached = patched.replace(
            patch_qemu_meson_ios.MARKER_COMMENT + "\nemulator_link_args +=",
            patch_qemu_meson_ios.MARKER_COMMENT + "\n# upstream edit\nemulator_link_args +=",
            1
        )
        with self.assertRaisesRegex(SystemExit, "marker is not followed by its link argument"):
            patch_qemu_meson_ios.patch_source(detached, "/toolchain/libclang_rt.ios.a")

    def test_qemu_meson_patch_fails_if_emulator_link_anchor_changes(self):
        source = (
            "project('qemu', 'c')\n"
            "if 'objc' in all_languages\n"
            "  objc.get_supported_arguments(warn_flags)\n"
            "endif\n"
            "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
        )
        with self.assertRaisesRegex(SystemExit, "emulator_link_args declaration not found"):
            patch_qemu_meson_ios.patch_source(source, "/toolchain/libclang_rt.ios.a")

    def test_utm_patch_is_idempotent_and_verifies_actual_qemu_link(self):
        source = '''#!/bin/sh
generate_meson_cross() {
    echo "has_function_dup3 = false" >> $cross
}
TCI_BUILD_FLAGS="--enable-tcg-threaded-interpreter --target-list=aarch64-softmmu,i386-softmmu,ppc-softmmu,ppc64-softmmu,riscv64-softmmu,x86_64-softmmu,m68k-softmmu --extra-cflags=-Wno-unused-command-line-argument --extra-ldflags=-Wl,-no_deduplicate --extra-ldflags=-Wl,-random_uuid --extra-ldflags=-Wl,-no_compact_unwind"
QEMU_PLATFORM_BUILD_FLAGS="--enable-shared-lib --disable-cocoa --disable-sdl --disable-coreaudio --disable-slirp-smbd --enable-ucontext --with-coroutine=libucontext $HVF_FLAGS $TCI_BUILD_FLAGS"
download () {
    URL=$1
    FILE="$(basename $URL)"
}
build () {
    if [ -z "$REBUILD" ]; then
        echo "${GREEN}Configuring ${NAME}...${NC}"
        ./configure --prefix="$PREFIX" --host="$CHOST" $@
    fi
    echo "${GREEN}Building ${NAME}...${NC}"
    make -j$NCPU
}
build $QEMU_DIR --cross-prefix="" $QEMU_PLATFORM_BUILD_FLAGS $QEMU_DEBUG_FLAGS
'''
        once = patch_utm_qemu_ios.patch_script(source)
        twice = patch_utm_qemu_ios.patch_script(once)
        self.assertEqual(once, twice)
        self.assertIn("--target-list=x86_64-softmmu", twice)
        self.assertIn('TCI_GUEST_TARGETS="${ISTEAM_QEMU_TCI_TARGET_LIST:-x86_64-softmmu}"', twice)
        self.assertIn('python3 "$ISTEAM_QEMU_MESON_PATCHER" "$QEMU_DIR/meson.build"', twice)
        self.assertIn('python3 "$ISTEAM_QEMU_JIT_PATCHER" "$QEMU_DIR/tcg/region.c"', twice)
        self.assertLess(twice.index("ISTEAM_QEMU_JIT_PATCHER"), twice.index("ISTEAM_QEMU_MESON_PATCHER"))
        self.assertIn('python3 "$ISTEAM_QEMU_LINK_VERIFIER" "$PWD/build/build.ninja" "$IOS_COMPILER_RT"', twice)
        self.assertNotIn('python3 "$ISTEAM_QEMU_LINK_VERIFIER" "$DIR/build/build.ninja"', twice)
        self.assertIn("http://ftp.gnu.org/gnu/libiconv/*", twice)
        self.assertIn("https://ftp.gnu.org/pub/gnu/libiconv/${URL##*/}", twice)
        self.assertIn('case "$PLATFORM" in', twice)
        self.assertIn('*-tci) ;; # TCI_BUILD_FLAGS already selects the standard TCI bytecode interpreter and guest targets.', twice)
        patcher_case = twice.split('case "$PLATFORM" in')[-1].split("esac", 1)[0]
        tci_branch = patcher_case.split("    *)", 1)[0]
        self.assertIn("ISTEAM_QEMU_TCI_EXPORT_PATCHER", tci_branch)
        self.assertIn('python3 "$ISTEAM_QEMU_TCI_EXPORT_PATCHER" "$QEMU_DIR/system/qemu.symbols"', tci_branch)
        self.assertNotIn("ISTEAM_QEMU_JIT_PATCHER", tci_branch)
        self.assertIn("$TCI_BUILD_FLAGS", twice)
        self.assertIn("--enable-tcg-interpreter --target-list=$TCI_GUEST_TARGETS", twice)
        self.assertNotIn("--enable-tcg-threaded-interpreter", twice)
        self.assertIn("--enable-spice", twice)
        self.assertNotIn("--audio-drv-list=spice", twice)
        self.assertNotIn("--disable-spice", twice)
        shell_check = subprocess.run(["bash", "-n"], input=twice, text=True, capture_output=True)
        self.assertEqual(shell_check.returncode, 0, shell_check.stderr)


    def test_utm_xcode_build_uses_dedicated_derived_data(self):
        source = '''#!/bin/sh
OUTPUT="UTMBuild"
xcodebuild archive -archivePath "$OUTPUT" -scheme "$SCHEME" -destination "generic/platform=$PLATFORM" ARCHS="$ARCH" -configuration Release -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO $TEAM_IDENTIFIER_PREFIX
'''
        once = patch_utm_qemu_ios.patch_build_utm_script(source)
        twice = patch_utm_qemu_ios.patch_build_utm_script(once)
        self.assertEqual(once, twice)
        self.assertIn(
            'xcodebuild archive -derivedDataPath "$OUTPUT-derived-data" -archivePath "$OUTPUT"',
            twice,
        )
        with self.assertRaises(SystemExit):
            patch_utm_qemu_ios.patch_build_utm_script('xcodebuild build -project "$PROJECT_PATH"')
        with self.assertRaisesRegex(SystemExit, "unrecognised DerivedData argument"):
            patch_utm_qemu_ios.patch_build_utm_script(
                'xcodebuild archive -derivedDataPath "$OTHER" -archivePath "$OUTPUT"'
            )

    def test_tci_guest_target_input_defaults_to_x86_64(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertIn("tci_guest_targets:", workflow)
        self.assertIn("default: x86_64-softmmu", workflow)
        self.assertIn("ISTEAM_QEMU_TCI_TARGET_LIST: $" + "{{ inputs.tci_guest_targets }}", workflow)
        self.assertIn("patched build flags select the standard TCG interpreter", workflow)
        self.assertNotIn("selects the threaded interpreter", workflow)

    def test_fresh_launch_defaults_to_ubuntu(self):
        root = Path(__file__).resolve().parents[2]
        settings = (root / "src/Core/RuntimeSettings.swift").read_text(encoding="utf-8")
        launch = (root / "iSteam/LaunchSetupViewController.swift").read_text(encoding="utf-8")
        self.assertIn("?? .linuxVM", settings)
        self.assertIn('string(forKey: "iSteam.lastGuest") ?? "Ubuntu"', launch)
        self.assertIn("case .linuxVM:", launch)

    def test_qemu_jit_uses_split_wx_and_tci_does_not(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "src/QEMU/QEMUCommandBuilder.swift").read_text(encoding="utf-8")
        self.assertIn('"tcg,tb-size=128,split-wx=on"', source)
        self.assertIn('"tcg",', source)
        self.assertNotIn('"tcg,tb-size=64,split-wx=on"', source)


    def test_qemu_dependency_cache_version_matches_validation_contracts(self):
        root = Path(__file__).resolve().parents[2]
        qemu = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        repository = (root / ".github/workflows/validate-repository.yml").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("utm-ios-arm64-deps-v15-", qemu)
        self.assertIn("utm-ios-arm64-deps-v15-", repository)
        self.assertIn("utm-ios-arm64-deps-v15-", validator)
        self.assertNotIn("utm-ios-arm64-deps-v14-", repository)
        self.assertIn('or "utm-ios-arm64-deps-v14-" in repository_validation', validator)


    def test_qemu_runtime_is_reused_by_main_release_workflow_without_duplicate_push_builds(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        trigger = source.split("permissions:", 1)[0]
        self.assertNotIn("\n  push:\n", trigger)
        self.assertIn("workflow_dispatch:", trigger)
        self.assertIn("workflow_call:", trigger)
        release = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertIn("push:\n    branches: [main]", release)
        self.assertIn("uses: ./.github/workflows/build-qemu-runtime.yml", release)
        self.assertIn("vars.QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED == 'true'", source)

    def test_qemu_runtime_pr_workflow_calls_reusable_build(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/validate-qemu-runtime-pr.yml").read_text(encoding="utf-8")
        self.assertIn("pull_request:", workflow)
        self.assertIn("uses: ./.github/workflows/build-qemu-runtime.yml", workflow)
        self.assertIn("src/QEMU/**", workflow)
        self.assertIn("iSteam/JIT26Protocol.c", workflow)

    def test_launch_setup_uses_jit_callbacks_before_presenting_vm(self):
        root = Path(__file__).resolve().parents[2]
        launch = (root / "iSteam/LaunchSetupViewController.swift").read_text(encoding="utf-8")
        native = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        launch_method = launch.split("@objc private func launchSession()", 1)[1].split("@objc private func chooseGuestImage()", 1)[0]
        complete_method = launch.split("private func completeLaunch", 1)[1].split("@objc private func chooseGuestImage()", 1)[0]
        self.assertIn("guard !launchInProgress", launch_method)
        self.assertIn("JITCoordinator.shared.requestJIT(from: self, onFailure:", launch_method)
        self.assertIn("let writableDiskURL = selectedWritableDiskURL", launch_method)
        self.assertIn("self?.completeLaunch(configuration: config, diskURL: diskURL, writableDiskURL: writableDiskURL)", launch_method)
        self.assertIn("completeLaunch(configuration: config, diskURL: diskURL, writableDiskURL: writableDiskURL)", launch_method)
        self.assertLess(launch_method.index("JITCoordinator.shared.requestJIT"), launch_method.index("completeLaunch"))
        self.assertIn("self.launchInProgress = false", launch_method)
        self.assertNotIn("waitForJIT", launch)
        self.assertIn("VMDisplayViewController(configuration: configuration", complete_method)
        self.assertIn("if requiresJIT && !JITCoordinator.shared.isQEMUJITReady", native)

    def test_qemu_runtime_packaging_scripts_have_valid_shell_syntax(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
            "scripts/merge-qemu-runtime-variants.sh",
            "scripts/validate-qemu-runtime.sh",
        ):
            result = subprocess.run(["bash", "-n", str(root / relative)], text=True, capture_output=True)
            self.assertEqual(result.returncode, 0, f"{relative}: {result.stderr}")

        jit_packager = (root / "scripts/package-utm-qemu-runtime.sh").read_text(encoding="utf-8")
        self.assertIn('bash "$SCRIPT_DIR/validate-qemu-runtime.sh" "$OUT/$runtime_relative" "$MODE"', jit_packager)
        tci_packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertIn('[ "$has_jit_callbacks" = false ]', tci_packager)
        self.assertIn("has_tci_marker=false", tci_packager)
        self.assertIn("has_lifecycle_exports=true", tci_packager)
        self.assertIn("isteam_qemu_tci_backend_marker", tci_packager)
        self.assertIn('[ "$has_tci_marker" = true ]', tci_packager)
        self.assertIn("QEMU-TCI.framework", tci_packager)
        softmmu_framework_branch = 'elif [[ "$relative" == qemu-*-softmmu.framework/* || "$relative" == */qemu-*-softmmu.framework/* ]]; then'
        self.assertIn(softmmu_framework_branch, jit_packager)
        self.assertIn(softmmu_framework_branch, tci_packager)
        self.assertIn('runtime_relative="Frameworks/$relative"', tci_packager)
        self.assertIn('bash "$SCRIPT_DIR/validate-qemu-runtime.sh" "$OUT/$runtime_relative" tci', tci_packager)

        merge_script = (root / "scripts" / "merge-qemu-runtime-variants.sh").read_text(encoding="utf-8")
        self.assertIn("TCI artifact unexpectedly contains the StikJIT callback export", merge_script)
        self.assertIn("TCI artifact is missing the standard-TCI backend marker", merge_script)
        self.assertIn("JIT artifact unexpectedly contains the standard-TCI backend marker", merge_script)
        self.assertIn("isteam_qemu_set_jit_callbacks$' " + '"$TCI_DIR/exports.txt"; then', merge_script)
        self.assertIn("isteam_qemu_tci_backend_marker$' " + '"$JIT_DIR/exports.txt"; then', merge_script)

    def test_qemu_packagers_reject_output_paths_that_overlap_the_archive(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 \"$TCI_DIR/exports.txt\"; then", merge_script)
        self.assertIn("if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 \"$JIT_DIR/exports.txt\"; then", merge_script)

    def test_qemu_packagers_reject_output_paths_that_overlap_the_archive(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 " + '"$TCI_DIR/exports.txt"; then', merge_script)
        self.assertIn("isteam_qemu_tci_backend_marker        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 \"$TCI_DIR/exports.txt\"; then", merge_script)
        self.assertIn("if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 \"$JIT_DIR/exports.txt\"; then", merge_script)

    def test_qemu_packagers_reject_output_paths_that_overlap_the_archive(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 " + '"$JIT_DIR/exports.txt"; then', merge_script)

    def test_qemu_packagers_reject_output_paths_that_overlap_the_archive(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 \"$TCI_DIR/exports.txt\"; then", merge_script)
        self.assertIn("if grep -Eq '[[:space:]]_?isteam_qemu_tci_backend_marker
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
 \"$JIT_DIR/exports.txt\"; then", merge_script)

    def test_qemu_packagers_reject_output_paths_that_overlap_the_archive(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn('ARCHIVE_ROOT="$(cd "$ARCHIVE" && pwd -P)"', source)
            self.assertIn('[[ "$candidate" == "$parent" ]] && return 0', source)
            self.assertIn('path_is_within "$OUT" "$ARCHIVE_ROOT"', source)
            self.assertIn('path_is_within "$ARCHIVE_ROOT" "$OUT"', source)
            self.assertLess(
                source.index('path_is_within "$OUT" "$ARCHIVE_ROOT"'),
                source.index('rm -rf "$OUT"'),
            )

    def test_qemu_packagers_preserve_archive_when_output_is_same_path(self):
        root = Path(__file__).resolve().parents[2]
        build_root = root / "build"
        build_root.mkdir(exist_ok=True)
        for relative in (
            "scripts/package-utm-qemu-runtime.sh",
            "scripts/package-utm-qemu-tci-runtime.sh",
        ):
            with TemporaryDirectory(prefix="qemu-output-overlap-", dir=build_root) as temporary:
                archive = Path(temporary)
                marker = archive / "keep.txt"
                marker.write_text("keep", encoding="utf-8")
                result = subprocess.run(
                    ["bash", str(root / relative), str(archive), f"build/{archive.name}"],
                    cwd=root,
                    text=True,
                    capture_output=True,
                )
                self.assertNotEqual(result.returncode, 0, relative)
                self.assertIn("overlaps the input UTM archive", result.stderr, relative)
                self.assertEqual(marker.read_text(encoding="utf-8"), "keep", relative)

    def test_tci_packager_has_one_data_and_report_pass(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        self.assertEqual(source.count('data_dir=""'), 1)
        self.assertEqual(source.count('cat > "$OUT/BUILD-INFO.txt"'), 1)
        self.assertEqual(source.count('REPORT="$OUT/dependency-report.txt"'), 1)
        self.assertNotIn('\n > "$OUT/exports.txt" || true\n', source)

    def test_qemu_stikjit_allocator_patch_is_idempotent_and_fails_closed(self):
        source = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)
{
    return 0;
}
#endif
"""
        once = patch_qemu_stikjit_ios.patch_source(source)
        twice = patch_qemu_stikjit_ios.patch_source(once)
        self.assertEqual(once, twice)
        self.assertNotIn(r'\n', once)
        self.assertNotIn(r'\\\"', once)
        self.assertIn("#include <mach/mach_vm.h>", once)
        self.assertIn("#if TARGET_OS_IPHONE\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#elif TARGET_OS_IOS\n#include <mach/mach_init.h>\n#include <mach/vm_map.h>", once)
        self.assertIn("#define mach_vm_address_t vm_address_t", once)
        self.assertIn("#define mach_vm_offset_t vm_offset_t", once)
        self.assertIn("#define mach_vm_size_t vm_size_t", once)
        self.assertIn("#define mach_vm_remap vm_remap", once)
        self.assertIn("#define mach_vm_protect vm_protect", once)
        self.assertIn("#define mach_vm_deallocate vm_deallocate", once)
        self.assertIn("#else\n#include <mach/mach.h>\n#include <mach/mach_vm.h>\n#endif", once)
        self.assertIn('dlsym(RTLD_DEFAULT, "iSteamJITGetProtocolMode")', once)
        self.assertIn("jit_protocol_mode < 0", once)
        self.assertIn("jit_protocol_mode > 0", once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITIsReady")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion")', once)
        self.assertNotIn('dlsym(RTLD_DEFAULT, "iSteamJITDetach")', once)
        self.assertIn('__attribute__((visibility("default")))', once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(", once)
        self.assertIn("void isteam_qemu_set_jit_callbacks(ISTEAMJITReadyFunction ready,", once)
        self.assertIn("isteam_jit_ready_callback = ready", once)
        self.assertIn("ISTEAMJITPrepareFunction prepare_region = isteam_jit_prepare_callback", once)
        self.assertIn("__builtin_available(iOS 26.0, *)", once)
        bridge = (Path(__file__).resolve().parents[2] / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn(
            "set_jit_callbacks(iSteamJITIsReady, iSteamJITPrepareRegion, iSteamJITDetach);",
            bridge,
        )
        self.assertIn(
            "typedef void (*qemu_set_jit_callbacks_fn)(bool (*)(void), void *(*)(void *, size_t), void (*)(void));",
            bridge,
        )
        with self.assertRaisesRegex(SystemExit, "unexpected host-symbol lookup"):
            patch_qemu_stikjit_ios.patch_source(
                once + '\nvoid *invalid_callback = dlsym(RTLD_DEFAULT, "iSteamJITPrepareRegion");'
            )
        self.assertIn("mach_vm_remap(mach_task_self(), &buf_rw", once)
        self.assertIn("mach_vm_protect(mach_task_self(), buf_rw", once)
        with self.assertRaisesRegex(SystemExit, r"split-W\^X Darwin allocator not found"):
            patch_qemu_stikjit_ios.patch_source("#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n#endif\n")

    def test_qemu_stikjit_patcher_exports_required_runtime_symbols(self):
        symbols = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
  bql_lock_impl;
  bql_unlock;
  g_assertion_message_expr;
  qemu_thread_create;
  replay_mutex_lock;
  replay_mutex_unlock;
};
"""
        once = patch_qemu_stikjit_ios.patch_exported_symbols(symbols)
        self.assertEqual(once, patch_qemu_stikjit_ios.patch_exported_symbols(once))
        generated = [
            "_" + line.strip()[:-1]
            for line in once.splitlines()
            if line.strip().endswith(";")
        ]
        self.assertIn("_qemu_system_shutdown_request", generated)
        self.assertIn("_isteam_qemu_set_jit_callbacks", generated)
        self.assertEqual(once.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(once.count("isteam_qemu_set_jit_callbacks;"), 1)
        with self.assertRaisesRegex(SystemExit, "expected exactly one closing"):
            patch_qemu_stikjit_ios.patch_exported_symbols("{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n")


    def test_qemu_stikjit_patcher_updates_region_and_export_list_together(self):
        with TemporaryDirectory() as temporary:
            qemu_root = Path(temporary)
            region = qemu_root / "tcg" / "region.c"
            symbols = qemu_root / "system" / "qemu.symbols"
            region.parent.mkdir()
            symbols.parent.mkdir()
            region.write_text(
                "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
                "static int alloc_code_gen_buffer_splitwx_vmremap(size_t size, Error **errp)\n"
                "{\n    return 0;\n}\n#endif\n",
                encoding="utf-8",
            )
            symbols.write_text(
                "{\n  qemu_init;\n  qemu_main_loop;\n  qemu_cleanup;\n};\n",
                encoding="utf-8",
            )
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            first_region = region.read_text(encoding="utf-8")
            first_symbols = symbols.read_text(encoding="utf-8")
            self.assertIn("isteam_qemu_set_jit_callbacks", first_region)
            self.assertIn("qemu_system_shutdown_request;", first_symbols)
            self.assertIn("isteam_qemu_set_jit_callbacks;", first_symbols)
            patch_qemu_stikjit_ios.patch_qemu_sources(region)
            self.assertEqual(region.read_text(encoding="utf-8"), first_region)
            self.assertEqual(symbols.read_text(encoding="utf-8"), first_symbols)


    def test_qemu_workflow_probe_shell_syntax_and_steps_are_unique(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify Objective-C class-selector stub compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)

        package = source.split("      - name: Package and verify in-process QEMU runtime", 1)[1]
        package = package.split("      - name: Generate QEMU runtime license review report", 1)[0]
        package_script = textwrap.dedent(package.split("        run: |" + chr(10), 1)[1])
        package_result = subprocess.run(
            ["bash", "-n"], input=package_script, text=True, capture_output=True
        )
        self.assertEqual(package_result.returncode, 0, package_result.stderr)
        for name in (
            "Verify Objective-C class-selector stub compatibility",
            "Verify iOS vm_map compatibility",
            "Install UTM build dependencies",
            "Cache UTM dependency build and sysroot",
            "Build UTM dependencies for physical iOS arm64",
            "Build UTM TCI dependencies for physical iOS arm64",
            "Build UTM iOS archive",
            "Build UTM iOS TCI archive",
            "Package and verify in-process QEMU runtime",
            "Generate QEMU runtime license review report",
            "Upload QEMU runtime license review report (metadata only)",
            "Upload verified QEMU runtime artifact",
        ):
            self.assertEqual(source.count("      - name: " + name), 1)


    def test_windows_and_steamos_profiles_select_uefi_firmware(self):
        root = Path(__file__).resolve().parents[2]
        configuration = (root / "src/Core/VMConfiguration.swift").read_text(encoding="utf-8")
        runtime = (root / "src/QEMU/QEMUNativeRuntime.swift").read_text(encoding="utf-8")
        self.assertIn("var bootUEFI: Bool? = nil", configuration)
        self.assertIn("var requiresUEFI: Bool", configuration)
        self.assertIn("bootWindows: true, bootUEFI: true", configuration)
        self.assertIn("bootWindows: false, bootUEFI: false", configuration)
        self.assertIn("bootWindows: false, bootUEFI: true", configuration)
        self.assertIn("configuration.requiresUEFI", runtime)

    def test_build_workflows_do_not_serialize_or_cancel_builds(self):
        root = Path(__file__).resolve().parents[2]
        qemu_source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        release_source = (root / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertNotIn("\nconcurrency:\n", qemu_source)
        release_prefix, release_job = release_source.split("\n  release:\n", 1)
        self.assertNotIn("\nconcurrency:\n", release_prefix)
        self.assertIn("group: isteam-release-publish-", release_job)
        self.assertIn("cancel-in-progress: false", release_job)

        metrics_source = (root / ".github/workflows/Update stats.yml").read_text(encoding="utf-8")
        self.assertIn("group: update-repository-metrics-${{ github.ref }}", metrics_source)
        self.assertIn("cancel-in-progress: false", metrics_source)
        self.assertIn("  cancel-stale:", metrics_source)
        self.assertEqual(metrics_source.count("    needs: cancel-stale"), 2)
        self.assertIn("actions: write", metrics_source)
        self.assertIn('select(.path == ".github/workflows/Update stats.yml"', metrics_source)
        cancel_script = textwrap.dedent(
            metrics_source.split("        run: |" + chr(10), 1)[1].split(chr(10) + "  overview:", 1)[0]
        )
        cancel_result = subprocess.run(
            ["bash", "-n"], input=cancel_script, text=True, capture_output=True
        )
        self.assertEqual(cancel_result.returncode, 0, cancel_result.stderr)

    def test_qemu_runtime_exports_are_matched_exactly(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn('grep -Eq "[[:space:]]_?${symbol}$" "$exports"', source)
        self.assertNotIn('grep -Fq "$symbol" "$exports"', source)
        self.assertIn('manifest_lines="$(awk \'END { print NR }\' "$manifest")"', source)
        self.assertIn('test "$manifest_lines" -eq 1', source)

        with TemporaryDirectory() as temporary:
            exports = Path(temporary) / "exports.txt"
            pattern = r"[[:space:]]_?qemu_init$"
            exports.write_text("00000000 T _qemu_init_extra\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertNotEqual(result.returncode, 0, "a similarly named export must not satisfy qemu_init")

            exports.write_text("00000000 T _qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact underscored nm symbol must be accepted")

            exports.write_text("00000000 T qemu_init\n", encoding="utf-8")
            result = subprocess.run(["grep", "-Eq", pattern, str(exports)], capture_output=True)
            self.assertEqual(result.returncode, 0, "the exact non-underscored symbol must also be accepted")

    def test_qemu_workflow_ios_vm_map_probe_shell_syntax(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        probe = source.split("      - name: Verify iOS vm_map compatibility", 1)[1]
        probe = probe.split("      - name: Install UTM build dependencies", 1)[0]
        script = textwrap.dedent(probe.split("        run: |\n", 1)[1])
        result = subprocess.run(["bash", "-n"], input=script, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        for token in ("<mach/vm_map.h>", "mach_vm_remap", "mach_vm_protect", "mach_vm_deallocate"):
            self.assertIn(token, script)

    def test_qemu_workflow_installs_both_spirv_dependencies(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/build-qemu-runtime.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("spirv-tools", source)
        self.assertIn("spirv-llvm-translator", source)

    def test_qemu_workflow_uses_supported_xcode_for_objc_class_selector_stubs(self):
        root = Path(__file__).resolve().parents[2]
        for relative in (
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/release.yml",
        ):
            source = (root / relative).read_text(encoding="utf-8")
            self.assertIn("runs-on: xcode-27", source)
            self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', source)
            self.assertIn('awk -v version="$XCODE_VERSION"', source)
            self.assertIn('split(version, p, "[.]")', source)
            self.assertIn("major > 27 || (major == 27 && minor >= 1)", source)
            self.assertNotIn('case "$XCODE_VERSION" in', source)
            self.assertIn("Expected Xcode 27.1 or later", source)
        source = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        self.assertNotIn("Xcode_27.1.app", source)
        self.assertNotIn('if [ "$XCODE_VERSION" != "27.1" ]; then', source)
        self.assertIn("utm-ios-arm64-deps-v15-", source)
        self.assertIn("PROBE_BINARY=", source)
        self.assertIn("-Wl,-objc_stubs_fast", source)
        self.assertIn("-lobjc -framework Metal", source)
        self.assertIn("-fno-objc-msgsend-class-selector-stubs", source)
        self.assertIn("export OBJCFLAGS=", source)
        self.assertIn("grep -Fq", source)
        self.assertIn('SYMBOLS="$(xcrun --sdk iphoneos nm -u "$PROBE_OBJECT")"', source)
        self.assertIn('if grep -Fq \'_objc_msgSendClass\' <<<"$SYMBOLS"; then', source)
        self.assertNotIn('nm -u "$PROBE_OBJECT" | grep', source)
        self.assertNotIn("\n; then\n", source)

    def test_qemu_xcode_minimum_accepts_later_major_versions(self):
        awk_program = 'BEGIN { split(version, p, "[.]"); major = p[1] + 0; minor = p[2] + 0; exit !(major > 27 || (major == 27 && minor >= 1)) }'
        cases = {
            "26.9": False,
            "27.0": False,
            "27.0.9": False,
            "27.1": True,
            "27.9": True,
            "28.0": True,
            "29.1": True,
        }
        for version, accepted in cases.items():
            result = subprocess.run(
                ["awk", "-v", f"version={version}", awk_program],
                text=True,
                capture_output=True,
            )
            self.assertEqual(result.returncode, 0 if accepted else 1, version)


    def test_build_freshness_script_ignores_only_non_build_paths(self):
        root = Path(__file__).resolve().parents[2]
        script_source = root / "scripts/check-build-freshness.sh"
        with TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            origin = workspace / "origin.git"
            repository = workspace / "repo"
            subprocess.run(["git", "init", "--bare", str(origin)], check=True, capture_output=True, text=True)
            subprocess.run(["git", "init", str(repository)], check=True, capture_output=True, text=True)

            def git(*args):
                return subprocess.run(
                    ["git", "-C", str(repository), *args],
                    check=True,
                    capture_output=True,
                    text=True,
                ).stdout.strip()

            git("config", "user.name", "Build freshness test")
            git("config", "user.email", "build-freshness@example.invalid")
            (repository / "src").mkdir()
            (repository / "scripts").mkdir()
            (repository / "src/Runtime.swift").write_text("let runtime = 1\n", encoding="utf-8")
            (repository / "scripts/check-build-freshness.sh").write_text(
                script_source.read_text(encoding="utf-8"), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "base build revision")
            git("branch", "-M", "main")
            git("remote", "add", "origin", str(origin))
            git("push", "-u", "origin", "main")
            base_sha = git("rev-parse", "HEAD")

            (repository / "scripts/tests").mkdir()
            (repository / "scripts/tests/test_only.py").write_text("value = 2\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "test-only change")
            git("push", "origin", "main")
            environment = os.environ.copy()
            environment["GITHUB_REF"] = "refs/heads/main"
            environment["GITHUB_SHA"] = base_sha
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / ".github/workflows").mkdir(parents=True)
            (repository / ".github/workflows/Update stats.yml").write_text(
                "name: Update Repository Metrics" + chr(10), encoding="utf-8"
            )
            git("add", ".")
            git("commit", "-m", "metrics-only workflow change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "true", result.stderr)

            (repository / "src/Runtime.swift").write_text("let runtime = 3\n", encoding="utf-8")
            git("add", ".")
            git("commit", "-m", "build-relevant source change")
            git("push", "origin", "main")
            result = subprocess.run(
                ["bash", str(repository / "scripts/check-build-freshness.sh"), base_sha],
                cwd=repository,
                env=environment,
                check=True,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.stdout.strip(), "false", result.stderr)


    def test_qemu_runtime_packager_preserves_firmware_bundle_directories(self):
        script = (Path(__file__).resolve().parents[2] / "scripts/package-utm-qemu-runtime.sh").read_text()
        self.assertIn('source_dir="$(dirname "$firmware_file")"', script)
        self.assertIn('[ "$source_dir" = "$data_dir" ] && continue', script)
        self.assertIn('target_dir="$OUT/QEMU/firmware/$relative_dir"', script)
        self.assertIn('cp "$firmware_file" "$target_dir/"', script)
        self.assertNotIn('cp "$firmware_file" "$OUT/QEMU/$(basename "$firmware_file")"', script)


    def test_release_publication_is_serialized_and_skips_stale_main_builds(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertEqual(source.count("\n  release:\n"), 1, "release.yml must define exactly one release job")
        release_job = source.split("\n  release:\n", 1)[1]
        self.assertIn("group: isteam-release-publish-${{ matrix.channel }}", release_job)
        self.assertIn("cancel-in-progress: false", release_job)
        self.assertIn("id: freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        self.assertIn('echo "publish=$publish_current" >> "$GITHUB_OUTPUT"', release_job)
        self.assertIn("id: final-freshness", release_job)
        self.assertIn('publish_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA")"', release_job)
        for name in (
            "Download iOS build",
            "Download tvOS build",
            "Download visionOS build",
            "Verify combined release assets",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.freshness.outputs.publish == 'true'", step)
        for name in (
            "Set release metadata",
            "Publish combined release",
        ):
            step = release_job.split("- name: " + name, 1)[1].split("\n      - name:", 1)[0]
            self.assertIn("if: steps.final-freshness.outputs.publish == 'true'", step)
        metadata = release_job.split("- name: Set release metadata", 1)[1].split("\n      - name:", 1)[0]
        publish = release_job.split("- name: Publish combined release", 1)[1]
        self.assertIn('echo "tag=$RELEASE_CHANNEL" >> "$GITHUB_OUTPUT"', metadata)
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", publish)
        self.assertIn("target_commitish: ${{ github.sha }}", publish)
        self.assertNotIn("git tag --force", release_job)
        self.assertNotIn("git push --force", release_job)

        full_system_package = source.split(
            "- name: Build and package iOS IPA", 1
        )[1].split("- name: Build and package QEMU-free diagnostic iOS IPA", 1)[0]
        diagnostic_package = source.split(
            "- name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("- name: Build and package tvOS IPA", 1)[0]
        run_marker = "        run: |\n"
        for label, section in (
            ("QEMU-enabled", full_system_package),
            ("Core-Only", diagnostic_package),
        ):
            with self.subTest(label=label):
                self.assertEqual(section.count(run_marker), 1)
                script = textwrap.dedent(section.split(run_marker, 1)[1])
                syntax = subprocess.run(
                    ["bash", "-n"], input=script, text=True, capture_output=True
                )
                self.assertEqual(syntax.returncode, 0, syntax.stderr)


    def test_release_tag_is_created_from_the_workflow_commit(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("tag_name: ${{ steps.meta.outputs.tag }}", source)
        self.assertIn("target_commitish: ${{ github.sha }}", source)


    def test_main_release_dispatch_is_limited_to_main_branch(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        self.assertIn("validate-release-channel:", source)
        self.assertRegex(source, r"needs:\s*(?:validate-release-channel|\[[^\]]*validate-release-channel[^\]]*\])")
        self.assertIn("inputs.channel == 'Main'", source)
        self.assertIn("github.ref != 'refs/heads/main'", source)
        self.assertIn("Nightly and Main releases can only be dispatched from refs/heads/main", source)


    def test_visionos_release_channel_uses_distinct_bundle_identifiers(self):
        workflow = Path(__file__).resolve().parents[2] / ".github/workflows/release.yml"
        source = workflow.read_text(encoding="utf-8")
        step = source.split("- name: Build and package visionOS app", 1)[1].split("- name: Upload build artifact", 1)[0]
        self.assertIn('if [ "$RELEASE_CHANNEL" = "main" ]; then', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos"', step)
        self.assertIn('EXPECTED_BUNDLE="com.xthrx.isteam.visionos.nightly"', step)
        self.assertIn('PRODUCT_BUNDLE_IDENTIFIER="$EXPECTED_BUNDLE"', step)
        self.assertIn('grep -Fx "$EXPECTED_BUNDLE"', step)
        self.assertIn('bash scripts/validate-apple-package.sh build/iSteam-visionOS.ipa iSteamVision.app "$EXPECTED_BUNDLE"', step)


    def test_link_verifier_requires_runtime_on_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
build unrelated.dylib: c_LINKER other
  LINK_ARGS = -lm
'''
        verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_runtime_missing_from_qemu_target_edge(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -lm -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "emulator-specific link arguments"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_objc_stub_generation(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C message-stub generation"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_link_verifier_rejects_missing_libobjc(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -Wl,-force_load,/toolchain/libclang_rt.ios.a -Wl,-map,qemu-link.map
'''
        with self.assertRaisesRegex(SystemExit, "Objective-C runtime"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")


    def test_link_verifier_rejects_missing_link_map_flag(self):
        ninja = '''build libqemu-x86_64-softmmu.dylib: c_LINKER objects
  LINK_ARGS = -Wl,-objc_stubs_fast -lobjc -Wl,-force_load,/toolchain/libclang_rt.ios.a
'''
        with self.assertRaisesRegex(SystemExit, "qemu-link.map"):
            verify_qemu_meson_link.verify_link(ninja, "/toolchain/libclang_rt.ios.a")

    def test_tci_build_uses_upstream_ios_se_scheme_and_product(self):
        root = Path(__file__).resolve().parents[2]
        workflow = (root / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        packager = (root / "scripts/package-utm-qemu-tci-runtime.sh").read_text(encoding="utf-8")
        validator = (root / "scripts/validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", workflow)
        self.assertIn("UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app", workflow)
        self.assertNotIn("-s iOS-TCI", workflow)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', packager)
        self.assertIn("./scripts/build_utm.sh -k iphoneos -s iOS-SE -a arm64 -o UTMBuildTCI", validator)
        self.assertIn("test -d 'UTMBuildTCI.xcarchive/Products/Applications/UTM SE.app'", validator)
        self.assertIn('APP="$ARCHIVE_ROOT/Products/Applications/UTM SE.app"', validator)
        self.assertNotIn("-s iOS-TCI", validator)


    def test_qemu_dtc_wrap_uses_official_github_mirror_and_is_idempotent(self):
        with TemporaryDirectory(prefix="qemu-dtc-mirror-") as temporary:
            root = Path(temporary)
            (root / "subprojects").mkdir()
            meson = root / "meson.build"
            meson.write_text(
                "project('qemu', 'c')\n"
                "if 'objc' in all_languages\n"
                "  objc.get_supported_arguments(warn_flags)\n"
                "endif\n"
                "config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))\n"
                "emulator_link_args = []\n",
                encoding="utf-8",
            )
            wrap = root / "subprojects" / "dtc.wrap"
            wrap.write_text(
                "[wrap-git]\n"
                "url = https://gitlab.com/qemu-project/dtc.git\n"
                "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
                "depth = 1\n",
                encoding="utf-8",
            )
            runtime = "/toolchain/libclang_rt.ios.a"
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            first_meson = meson.read_text(encoding="utf-8")
            first_wrap = wrap.read_text(encoding="utf-8")
            patch_qemu_meson_ios.patch_qemu_tree(root, runtime)
            self.assertEqual(meson.read_text(encoding="utf-8"), first_meson)
            self.assertEqual(wrap.read_text(encoding="utf-8"), first_wrap)
            self.assertIn("https://github.com/qemu/dtc.git", first_wrap)
            self.assertIn("revision = b6910bec11614980a21e46fbccc35934b671bd81", first_wrap)

    def test_qemu_dtc_wrap_patch_fails_closed_on_unreviewed_revision_and_url(self):
        source = (
            "[wrap-git]\n"
            "url = https://gitlab.com/qemu-project/dtc.git\n"
            "revision = b6910bec11614980a21e46fbccc35934b671bd81\n"
            "depth = 1\n"
        )
        with self.assertRaisesRegex(SystemExit, "pinned dtc revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "b6910bec11614980a21e46fbccc35934b671bd81", "deadbeef"
            ))
        with self.assertRaisesRegex(SystemExit, "unexpected dtc source URL"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "https://gitlab.com/qemu-project/dtc.git", "https://example.invalid/dtc.git"
            ))
        with self.assertRaisesRegex(SystemExit, "exactly one URL and revision"):
            patch_qemu_meson_ios.patch_dtc_wrap_source(source.replace(
                "[wrap-git]\n", "[wrap-git]\nurl = https://github.com/qemu/dtc.git\n"
            ))


if __name__ == "__main__":
    unittest.main()
