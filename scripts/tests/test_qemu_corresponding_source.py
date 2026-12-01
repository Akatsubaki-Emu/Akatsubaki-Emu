# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only

import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "package-qemu-corresponding-source.sh"
QEMU_URL = "https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz"


class QEMUCorrespondingSourceTests(unittest.TestCase):
    def test_archive_contains_jit_tci_source_and_patch_scripts(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            (utm / "patches").mkdir(parents=True)
            (utm / "patches" / "sources").write_text(
                f'QEMU_SRC="{QEMU_URL}"\n',
                encoding="utf-8",
            )
            (utm / "patches" / "qemu-example.patch").write_text(
                "upstream patch input\n",
                encoding="utf-8",
            )
            for folder, variant in (
                ("build-iOS-arm64", "JIT"),
                ("build-iOS-TCI-arm64", "TCI"),
            ):
                source = utm / folder / "qemu-10.0.12-utm"
                (source / "hw").mkdir(parents=True)
                (source / "LICENSE").write_text("QEMU licence notice\n", encoding="utf-8")
                (source / "COPYING").write_text("GPL version 2\n", encoding="utf-8")
                (source / "hw" / f"{variant.lower()}-patched.c").write_text(
                    f"int {variant.lower()}_patched(void) {{ return 0; }}\n",
                    encoding="utf-8",
                )
                (source / "build").mkdir()
                (source / "build" / "generated.o").write_bytes(b"compiled object")

            output = root / "source-output"
            result = subprocess.run(
                ["bash", str(SCRIPT), str(utm), str(output)],
                cwd=ROOT,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            archive = output / "qemu-10.0.12-utm-patched-source.tar.gz"
            self.assertTrue(archive.is_file())
            self.assertTrue((output / "README.md").is_file())
            manifest = (output / "SOURCE-MANIFEST.txt").read_text(encoding="utf-8")
            self.assertIn(QEMU_URL, manifest)
            self.assertIn("UTM source revision:", manifest)

            with tarfile.open(archive, "r:gz") as bundle:
                names = set(bundle.getnames())
                self.assertTrue(any(name.endswith("qemu/JIT/hw/jit-patched.c") for name in names))
                self.assertTrue(any(name.endswith("qemu/TCI/hw/tci-patched.c") for name in names))
                self.assertTrue(any(name.endswith("patches/utm/qemu-example.patch") for name in names))
                self.assertTrue(any(name.endswith("patches/akatsubaki/patch_qemu_meson_ios.py") for name in names))
                self.assertTrue(any(name.endswith("patches/akatsubaki/gpl2_runtime_license_policy.py") for name in names))
                self.assertFalse(any(name.endswith("generated.o") for name in names))
                self.assertTrue(any(name.endswith("qemu/JIT/COPYING") for name in names))
                self.assertTrue(any(name.endswith("qemu/TCI/LICENSE") for name in names))


if __name__ == "__main__":
    unittest.main()
