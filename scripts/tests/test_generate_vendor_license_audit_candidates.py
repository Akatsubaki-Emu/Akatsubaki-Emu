import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

from generate_vendor_license_audit_candidates import (  # noqa: E402
    CandidateError,
    choose_spdx,
    generate,
    source_specific_license,
)


class VendorAuditCandidateTests(unittest.TestCase):
    def test_spdx_or_expression_selects_compatible_option_and_preserves_basis(self):
        license_id, basis, review = choose_spdx("Apache-2.0 OR MIT")
        self.assertEqual(license_id, "MIT")
        self.assertIn("Apache-2.0 OR MIT", basis)
        self.assertFalse(review)

    def test_non_gpl2_compatible_or_special_spdx_licences_require_review(self):
        for expression in ("Apache-2.0", "CC-BY-4.0", "OFL-1.1", "LGPL-2.1-only"):
            with self.subTest(expression=expression):
                license_id, _, review = choose_spdx(expression)
                self.assertEqual(license_id, expression)
                self.assertTrue(review)

    def test_spdx_and_expression_requires_manual_review(self):
        license_id, basis, review = choose_spdx("MIT AND BSD-3-Clause")
        self.assertEqual(license_id, "NOASSERTION")
        self.assertIn("manual review", basis)
        self.assertTrue(review)

    def test_spdx_gpl3_code_is_not_automatically_admitted(self):
        license_id, _, review = choose_spdx("GPL-3.0-only")
        self.assertEqual(license_id, "NOASSERTION")
        self.assertTrue(review)

    def test_sdl_hidapi_selects_bsd_and_marks_gpl3_file_as_notice_only(self):
        code = source_specific_license("sdl3", "src/hidapi/hidapi.c", b"/* no SPDX */", "Zlib")
        license_text = source_specific_license("sdl3", "src/hidapi/LICENSE-gpl3.txt", b"GPL-3.0-only text", "Zlib")
        self.assertEqual(code[0], "BSD-3-Clause")
        self.assertTrue(code[3])
        self.assertEqual(license_text[0], "GPL-3.0-only")
        self.assertEqual(license_text[2], "license-text")
        self.assertTrue(license_text[3])

    def test_sdl_test_assets_keep_their_individual_licences(self):
        sample = source_specific_license("sdl3", "test/sample.wav", b"audio", "Zlib")
        sword = source_specific_license("sdl3", "test/sword.wav", b"audio", "Zlib")
        font = source_specific_license("sdl3", "test/unifont-15.1.05.hex", b"font", "Zlib")
        source = source_specific_license("sdl3", "test/testime.c", b"/* no SPDX */", "Zlib")
        copying = source_specific_license("sdl3", "test/COPYING", b"public domain notice", "Zlib")
        test_license = source_specific_license("sdl3", "test/LICENSE.txt", b"permissive test source notice", "Zlib")
        image = source_specific_license("sdl3", "test/physaudiodev.png", b"image", "Zlib")
        self.assertEqual(sample[0], "LicenseRef-Will-Provost-Sample")
        self.assertEqual(sword[0], "CC-BY-4.0")
        self.assertEqual(font[0], "OFL-1.1")
        self.assertTrue(sword[3])
        self.assertTrue(font[3])
        self.assertEqual(source[0], "LicenseRef-Public-Domain")
        self.assertEqual(copying[0], "LicenseRef-Public-Domain")
        self.assertEqual(test_license[0], "LicenseRef-SDL-Test-Source")
        self.assertEqual(image[0], "Zlib")

    def test_fex_nested_math_libraries_are_bsd3(self):
        cephes = source_specific_license("fexcore-clean-upstream", "External/cephes/const.c", b"/* no SPDX */", "MIT")
        softfloat = source_specific_license("fexcore-clean-upstream", "External/SoftFloat-3e/src/f128_add.c", b"/* no SPDX */", "MIT")
        self.assertEqual(cephes[0], "BSD-3-Clause")
        self.assertEqual(softfloat[0], "BSD-3-Clause")

    def test_box64_unidentified_third_party_headers_are_not_assumed_mit(self):
        unknown = source_specific_license("box64", "src/include/legacy.h", b"/* no SPDX */", "MIT")
        identified = source_specific_license("box64", "src/include/owned.h", b"/* SPDX-License-Identifier: MIT */", "MIT")
        self.assertEqual(unknown[0], "NOASSERTION")
        self.assertTrue(unknown[3])
        self.assertEqual(identified[0], "MIT")
        self.assertFalse(identified[3])

    def test_generate_binds_candidate_to_exact_git_tree(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            subprocess.run(["git", "-C", str(root), "init", "-q"], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.name", "Test"], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.email", "test@example.org"], check=True)
            source_dir = root / "third_party/upstream/box64"
            source_dir.mkdir(parents=True)
            repository = "https://github.com/ptitSeb/box64"
            commit_sha = "a" * 40
            archive_sha = "b" * 64
            (source_dir / "source.c").write_text("int source(void) { return 1; }\n", encoding="utf-8")
            (source_dir / "ignored.bin").write_bytes(b"excluded")
            (source_dir / "link.c").symlink_to("source.c")
            (source_dir / ".akatsubaki-vendor.json").write_text(json.dumps({
                "name": "box64",
                "repository": repository,
                "commit": commit_sha,
                "archive_sha256": archive_sha,
                "file_count": 3,
            }), encoding="utf-8")
            subprocess.run(["git", "-C", str(root), "add", "-A"], check=True)
            subprocess.run(["git", "-C", str(root), "commit", "-m", "fixture"], check=True)

            manifest = root / "manifest.json"
            manifest.write_text(json.dumps({
                "sources": [{
                    "name": "box64",
                    "repository": repository,
                    "commit": commit_sha,
                    "license": "MIT",
                    "path": "third_party/upstream/box64",
                    "include_paths": [],
                    "excluded_paths": ["ignored.bin"],
                    "exceptions": [],
                    "exclusion_reasons": {"ignored.bin": "Fixture excluded path."},
                    "file_license_audit_status": "pending",
                }]
            }), encoding="utf-8")
            lock = root / "LOCK.json"
            lock.write_text(json.dumps({"sources": [{
                "name": "box64",
                "repository": repository,
                "commit": commit_sha,
                "archive_sha256": archive_sha,
                "file_count": 3,
            }]}), encoding="utf-8")
            output = root / "candidate-output"

            summary = generate(root, manifest, lock, output)
            candidate = json.loads((output / "box64.json").read_text(encoding="utf-8"))
            record = candidate["files"][0]

            self.assertEqual(summary["sources"][0]["candidate_file_count"], 2)
            self.assertEqual(summary["sources"][0]["lock_file_count"], 3)
            records = {item["path"]: item for item in candidate["files"]}
            self.assertEqual(set(records), {"source.c", "link.c"})
            self.assertEqual(records["source.c"]["license"], "MIT")
            self.assertEqual(len(records["source.c"]["upstream_git_blob_sha"]), 40)
            self.assertEqual(records["source.c"]["git_mode"], "100644")
            self.assertEqual(records["link.c"]["license"], "NOASSERTION")
            self.assertTrue(records["link.c"]["review_required"])
            self.assertEqual(records["link.c"]["git_mode"], "120000")
            self.assertEqual(candidate["candidate_status"], "UNREVIEWED")

            lock_data = json.loads(lock.read_text(encoding="utf-8"))
            lock_data["sources"][0]["commit"] = "f" * 40
            lock.write_text(json.dumps(lock_data), encoding="utf-8")
            with self.assertRaisesRegex(CandidateError, "LOCK.json commit does not match"):
                generate(root, manifest, lock, output)


if __name__ == "__main__":
    unittest.main()
