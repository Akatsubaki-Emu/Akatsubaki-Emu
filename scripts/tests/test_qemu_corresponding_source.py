# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only

import hashlib
import json
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "package-qemu-corresponding-source.sh"
QEMU_URL = "https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz"


class QEMUCorrespondingSourceTests(unittest.TestCase):
    def make_fixture(self, root: Path):
        utm = root / "UTM"
        (utm / "patches").mkdir(parents=True)
        (utm / "patches" / "sources").write_text(f'QEMU_SRC="{QEMU_URL}"\n', encoding="utf-8")
        (utm / "patches" / "qemu-example.patch").write_text("upstream patch input\n", encoding="utf-8")
        (utm / "scripts").mkdir()
        (utm / "scripts" / "build_dependencies.sh").write_text("#!/bin/sh\necho build\n", encoding="utf-8")
        (utm / "utm_build" / "glib-2.0").mkdir(parents=True)
        (utm / "utm_build" / "glib-2.0" / "glib.c").write_text(
            "/* SPDX-License-Identifier: LGPL-2.1-or-later */\nint glib_source(void) { return 0; }\n",
            encoding="utf-8",
        )
        (utm / "utm_build" / "generated.o").write_bytes(b"compiled object")
        (utm / "LICENSE").write_text("Apache License 2.0\n", encoding="utf-8")
        (utm / ".gitmodules").write_text("", encoding="utf-8")
        for folder, variant in (("build-iOS-arm64", "JIT"), ("build-iOS-TCI-arm64", "TCI")):
            source = utm / folder / "qemu-10.0.12-utm"
            (source / "hw").mkdir(parents=True)
            (source / "LICENSE").write_text("QEMU licence notice\n", encoding="utf-8")
            (source / "COPYING").write_text("GPL version 2\n", encoding="utf-8")
            (source / "hw" / f"{variant.lower()}-patched.c").write_text(
                f"int {variant.lower()}_patched(void) {{ return 0; }}\n", encoding="utf-8"
            )
            (source / "build").mkdir()
            (source / "build" / "generated.o").write_bytes(b"compiled object")

        subprocess.run(["git", "init", "-b", "main", str(utm)], check=True, capture_output=True, text=True)
        subprocess.run(["git", "-C", str(utm), "config", "user.email", "fixture@example.invalid"], check=True)
        subprocess.run(["git", "-C", str(utm), "config", "user.name", "UTM fixture"], check=True)
        subprocess.run(["git", "-C", str(utm), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(utm), "commit", "-m", "source fixture"], check=True, capture_output=True, text=True)

        source_path = utm / "utm_build" / "glib-2.0" / "glib.c"
        source_hash = hashlib.sha256(source_path.read_bytes()).hexdigest()
        linked = {
            "linked_object": "libglib-2.0.a(gprintf.o)",
            "archive_path": "utm_build/lib/libglib-2.0.a",
            "archive_member": "gprintf.o",
            "status": "mapped",
            "source_path": "utm_build/glib-2.0/glib.c",
            "source_sha256": source_hash,
            "effective_license": "LGPL-2.1-or-later",
            "license_basis": "Per-file SPDX identifier in upstream source",
        }
        link_map = {
            "JIT": {"complete": True, "object_count": 1, "mapped_count": 1, "unmapped_count": 0, "objects": [linked]},
            "TCI": {"complete": True, "object_count": 1, "mapped_count": 1, "unmapped_count": 0, "objects": [linked]},
        }
        license_manifest = {
            "qemu_link_map_source_inventory_complete": True,
            "qemu_link_map_source_mapping": link_map,
            "license_files": ["LICENSE"],
            "copied_license_files": [{"source_path": "LICENSE", "sha256": hashlib.sha256(b"Apache License 2.0\n").hexdigest()}],
            "runtime_libraries": [],
        }
        evidence = root / "review"
        (evidence / "third-party-licenses" / "glib").mkdir(parents=True)
        (evidence / "license-manifest.json").write_text(json.dumps(license_manifest, indent=2) + "\n", encoding="utf-8")
        (evidence / "qemu-link-map-source-inventory.json").write_text(json.dumps(link_map, indent=2) + "\n", encoding="utf-8")
        (evidence / "third-party-licenses" / "glib" / "LICENSE").write_text("LGPL license text\n", encoding="utf-8")
        return utm, evidence, source_hash, link_map, license_manifest

    def run_packager(self, utm, output, evidence):
        return subprocess.run(
            [
                "bash", str(SCRIPT), str(utm), str(output),
                str(evidence / "license-manifest.json"),
                str(evidence / "qemu-link-map-source-inventory.json"),
                str(evidence / "third-party-licenses"),
            ],
            cwd=ROOT, capture_output=True, text=True, check=False,
        )

    def test_archive_contains_qemu_utm_and_hash_bound_lgpl_source_closure(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm, evidence, source_hash, _, _ = self.make_fixture(root)
            output = root / "source-output"
            result = self.run_packager(utm, output, evidence)
            self.assertEqual(result.returncode, 0, result.stderr)
            archive = output / "qemu-10.0.12-utm-patched-source.tar.gz"
            self.assertTrue(archive.is_file())
            self.assertTrue((output / "README.md").is_file())
            self.assertTrue((output / "LGPL-SOURCE-MANIFEST.json").is_file())
            manifest_text = (output / "SOURCE-MANIFEST.txt").read_text(encoding="utf-8")
            self.assertIn(QEMU_URL, manifest_text)
            self.assertIn("UTM source revision:", manifest_text)
            lgpl = json.loads((output / "LGPL-SOURCE-MANIFEST.json").read_text(encoding="utf-8"))
            self.assertRegex(lgpl["utm_revision"], r"^[0-9a-f]{40}$")
            self.assertTrue(lgpl["dynamic_library_replaceability_review_required"])
            self.assertEqual(lgpl["linked_lgpl_object_count"], 2)
            self.assertEqual(lgpl["linked_lgpl_objects"][0]["source_sha256"], source_hash)
            self.assertEqual(lgpl["linked_lgpl_objects"][0]["archive_source_path"], "utm/utm_build/glib-2.0/glib.c")
            with tarfile.open(archive, "r:gz") as bundle:
                names = set(bundle.getnames())
                for suffix in (
                    "qemu/JIT/hw/jit-patched.c",
                    "qemu/TCI/hw/tci-patched.c",
                    "patches/utm/qemu-example.patch",
                    "patches/akatsubaki/patch_qemu_meson_ios.py",
                    "patches/akatsubaki/create_lgpl_source_manifest.py",
                    "utm/utm_build/glib-2.0/glib.c",
                    "utm/scripts/build_dependencies.sh",
                    "utm/LICENSE",
                    "utm/audit/license-manifest.json",
                    "utm/audit/qemu-link-map-source-inventory.json",
                    "utm/audit/third-party-licenses/glib/LICENSE",
                    "LGPL-SOURCE-MANIFEST.json",
                    "qemu/JIT/COPYING",
                    "qemu/TCI/LICENSE",
                ):
                    self.assertTrue(any(name.endswith(suffix) for name in names), suffix)
                self.assertFalse(any(name.endswith("generated.o") for name in names))

    def test_rejects_unmapped_lgpl_linked_object(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm, evidence, _, link_map, license_manifest = self.make_fixture(root)
            link_map["JIT"]["objects"][0]["status"] = "unmapped"
            license_manifest["qemu_link_map_source_mapping"] = link_map
            license_manifest["qemu_link_map_source_inventory_complete"] = False
            (evidence / "license-manifest.json").write_text(json.dumps(license_manifest), encoding="utf-8")
            (evidence / "qemu-link-map-source-inventory.json").write_text(json.dumps(link_map), encoding="utf-8")
            result = self.run_packager(utm, root / "source-output", evidence)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("source inventory is incomplete", result.stderr)

    def test_rejects_missing_utm_dependency_source_tree(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm, evidence, _, _, _ = self.make_fixture(root)
            import shutil
            shutil.rmtree(utm / "utm_build")
            result = self.run_packager(utm, root / "source-output", evidence)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("utm_build", result.stderr)


if __name__ == "__main__":
    unittest.main()
