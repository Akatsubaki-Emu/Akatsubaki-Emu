#!/usr/bin/env python3
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))

import patch_qemu_tci_exports


BASE_EXPORTS = """{
  qemu_init;
  qemu_main_loop;
  qemu_cleanup;
};
"""


class QEMUTCIXportTests(unittest.TestCase):
    def test_tci_exports_add_shutdown_and_remove_jit_callback(self):
        source = BASE_EXPORTS.replace("};", "  isteam_qemu_set_jit_callbacks;\n};")
        patched = patch_qemu_tci_exports.patch_exported_symbols(source)
        self.assertIn("qemu_system_shutdown_request;", patched)
        self.assertNotIn("isteam_qemu_set_jit_callbacks;", patched)
        self.assertEqual(patched.count("qemu_system_shutdown_request;"), 1)
        self.assertEqual(patched.count("isteam_qemu_tci_backend_marker;"), 1)

    def test_patch_is_idempotent(self):
        once = patch_qemu_tci_exports.patch_exported_symbols(BASE_EXPORTS)
        twice = patch_qemu_tci_exports.patch_exported_symbols(once)
        self.assertEqual(once, twice)

    def test_missing_lifecycle_export_is_rejected(self):
        source = BASE_EXPORTS.replace("  qemu_cleanup;\n", "")
        with self.assertRaisesRegex(SystemExit, "qemu_cleanup"):
            patch_qemu_tci_exports.patch_exported_symbols(source)

    def test_duplicate_shutdown_export_is_rejected(self):
        source = BASE_EXPORTS.replace("};", "  qemu_system_shutdown_request;\n  qemu_system_shutdown_request;\n};")
        with self.assertRaisesRegex(SystemExit, "duplicate shutdown"):
            patch_qemu_tci_exports.patch_exported_symbols(source)

    def test_duplicate_tci_marker_export_is_rejected(self):
        source = BASE_EXPORTS.replace("};", "  isteam_qemu_tci_backend_marker;\\n  isteam_qemu_tci_backend_marker;\\n};")
        with self.assertRaisesRegex(SystemExit, "duplicate standard-TCI"):
            patch_qemu_tci_exports.patch_exported_symbols(source)

    def test_duplicate_jit_callback_is_rejected(self):
        source = BASE_EXPORTS.replace("};", "  isteam_qemu_set_jit_callbacks;\n  isteam_qemu_set_jit_callbacks;\n};")
        with self.assertRaisesRegex(SystemExit, "duplicate StikJIT"):
            patch_qemu_tci_exports.patch_exported_symbols(source)

    def test_export_file_and_tci_source_are_patched_idempotently(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "system" / "qemu.symbols"
            path.parent.mkdir(parents=True)
            path.write_text(BASE_EXPORTS.replace("};", "  isteam_qemu_set_jit_callbacks;\\n};"), encoding="utf-8")
            tci_source = root / "tcg" / "tci.c"
            tci_source.parent.mkdir(parents=True)
            tci_source.write_text('#include "tcg/tcg.h"\\n', encoding="utf-8")
            tci_header = root / "tcg" / "tci" / "tcg-target.h"
            tci_header.parent.mkdir(parents=True)
            tci_header.write_text("#define TCG_TARGET_INTERPRETER 1\\n", encoding="utf-8")

            patch_qemu_tci_exports.patch_file(path)
            once = path.read_text(encoding="utf-8")
            source_once = tci_source.read_text(encoding="utf-8")
            patch_qemu_tci_exports.patch_file(path)
            self.assertEqual(path.read_text(encoding="utf-8"), once)
            self.assertEqual(tci_source.read_text(encoding="utf-8"), source_once)
            self.assertIn("qemu_system_shutdown_request;", once)
            self.assertIn("isteam_qemu_tci_backend_marker;", once)
            self.assertNotIn("isteam_qemu_set_jit_callbacks;", once)
            self.assertIn("TCG_TARGET_INTERPRETER", source_once)
            self.assertIn('= "standard-tci";', source_once)

    def test_patch_file_rejects_non_interpreter_target(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            path = root / "system" / "qemu.symbols"
            path.parent.mkdir(parents=True)
            path.write_text(BASE_EXPORTS, encoding="utf-8")
            tci = root / "tcg"
            tci.mkdir()
            (tci / "tci.c").write_text('#include "tcg/tcg.h"\\n', encoding="utf-8")
            header = tci / "tci"
            header.mkdir()
            (header / "tcg-target.h").write_text("#define TCG_TARGET_INTERPRETER 0\\n", encoding="utf-8")
            with self.assertRaisesRegex(SystemExit, "TCG_TARGET_INTERPRETER=1"):
                patch_qemu_tci_exports.patch_file(path)


if __name__ == "__main__":
    unittest.main()
