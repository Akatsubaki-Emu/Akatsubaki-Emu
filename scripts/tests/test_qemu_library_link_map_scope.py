import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import patch_qemu_meson_ios


def qemu_meson_fixture() -> str:
    return """project('qemu', 'c')
if 'objc' in all_languages
  objc.get_supported_arguments(warn_flags)
endif
config_host_data.set('CONFIG_POSIX_MEMALIGN', cc.has_function('posix_memalign', prefix: '#include <stdlib.h>'))
emulator_link_args = []
emulator_link_args += ['-Wl,-force_load,libqemuutil.a']
link_args = emulator_link_args
if get_option('shared_lib')
  build_lib_args = {
    'target_type': 'shared_library',
    'install': true,
    'dependencies': arch_deps,
    'link_depends': [block_syms, qemu_syms],
    'link_args': link_args,
    'gnu_symbol_visibility': 'default'
  }
else
  build_lib_args = {
    'target_type': 'static_library',
    'install': false,
    'dependencies': lib_deps
  }
endif
lib = build_target('qemu-' + target,
  sources: arch_srcs + genh,
  objects: objects,
  kwargs: build_lib_args)
emulator = executable('qemu-system-' + target_name,
  link_args: link_args)
"""


class QEMULibraryLinkMapScopeTests(unittest.TestCase):
    runtime = "/toolchain/libclang_rt.ios.a"

    def assert_map_belongs_to_shared_library(self, source: str) -> None:
        map_line = "'link_args': link_args + ['-Wl,-map,qemu-' + target_name + '-link.map'],"
        self.assertEqual(source.count("-Wl,-map,"), 1)
        self.assertIn(map_line, source)
        shared_library_block = source.split("if get_option('shared_lib')", 1)[1].split("\nelse\n", 1)[0]
        self.assertIn("'target_type': 'shared_library'", shared_library_block)
        self.assertIn(map_line, shared_library_block)
        self.assertLess(source.index(map_line), source.index("lib = build_target("))
        emulator_args = source.split("emulator_link_args +=", 1)[1].split("\n", 1)[0]
        self.assertNotIn("-Wl,-map,", emulator_args)
        executable_edge = source.split("emulator = executable", 1)[1]
        self.assertNotIn("-Wl,-map,", executable_edge)

    def test_link_map_is_emitted_on_shared_library_edge_with_target_specific_name(self):
        patched = patch_qemu_meson_ios.patch_source(qemu_meson_fixture(), self.runtime)
        self.assert_map_belongs_to_shared_library(patched)
        self.assertEqual(
            patch_qemu_meson_ios.patch_source(patched, self.runtime),
            patched,
        )

    def test_existing_dynamic_shared_library_map_is_preserved_without_duplicates(self):
        source = qemu_meson_fixture().replace(
            "'link_args': link_args,",
            "'link_args': link_args + ['-Wl,-map,qemu-' + target_name + '-link.map'],",
        )
        patched = patch_qemu_meson_ios.patch_source(source, self.runtime)
        self.assert_map_belongs_to_shared_library(patched)
        self.assertEqual(patched.count("qemu-' + target_name + '-link.map"), 1)
        self.assertNotIn("-Wl,-map,qemu-link.map", patched)

    def test_legacy_shared_emulator_map_patch_is_migrated_to_shared_library(self):
        source = qemu_meson_fixture().replace(
            "emulator_link_args += ['-Wl,-force_load,libqemuutil.a']",
            "emulator_link_args += ['-Wl,-force_load,libqemuutil.a']\n"
            + patch_qemu_meson_ios.MARKER_COMMENT
            + "\n"
            + "emulator_link_args += ['-Wl,-objc_stubs_fast', '-lobjc', "
            + "'-Wl,-force_load,"
            + self.runtime
            + "', '-Wl,-map,qemu-link.map']",
        )
        patched = patch_qemu_meson_ios.patch_source(source, self.runtime)
        self.assert_map_belongs_to_shared_library(patched)
        self.assertNotIn("-Wl,-map,qemu-link.map", patched)
        self.assertEqual(patched.count("qemu-' + target_name + '-link.map"), 1)



if __name__ == "__main__":
    unittest.main()
