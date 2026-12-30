import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

from generate_vendor_license_audit_candidates import (  # noqa: E402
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
        self.assertEqual(license_text[0], "GPL-3.0-only")
        self.assertEqual(license_text[2], "license-text")
        self.assertTrue(license_text[3])

    def test_sdl_test_assets_keep_their_individual_licences(self):
        sample = source_specific_license("sdl3", "test/sample.wav", b"audio", "Zlib")
        sword = source_specific_license("sdl3", "test/sword.wav", b"audio", "Zlib")
        font = source_specific_license("sdl3", "test/unifont-15.1.05.hex", b"font", "Zlib")
        source = source_specific_license("sdl3", "test/testime.c", b"/* no SPDX */", "Zlib")
        image = source_specific_license("sdl3", "test/physaudiodev.png", b"image", "Zlib")
        self.assertEqual(sample[0], "LicenseRef-Will-Provost-Sample")
        self.assertEqual(sword[0], "CC-BY-4.0")
        self.assertEqual(font[0], "OFL-1.1")
        self.assertEqual(source[0], "LicenseRef-SDL-Test-Source")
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
            (source_dir / "source.c").write_text("int source(void) { return 1; }\n", encoding="utf-8")
            subprocess.run(["git", "-C", str(root), "add", "-A"], check=True)
            subprocess.run(["git", "-C", str(root), "commit", "-m", "fixture"], check=True)

            manifest = root / "manifest.json"
            manifest.write_text(json.dumps({
                "sources": [{
                    "name": "box64",
                    "repository": "https://github.com/ptitSeb/box64",
                    "commit": "a" * 40,
                    "license": "MIT",
                    "path": "third_party/upstream/box64",
                    "include_paths": [],
                    "excluded_paths": [],
                    "exceptions": [],
                    "exclusion_reasons": {},
                    "file_license_audit_status": "pending",
                }]
            }), encoding="utf-8")
            lock = root / "LOCK.json"
            lock.write_text(json.dumps({"sources": [{"name": "box64", "file_count": 1}]}), encoding="utf-8")
            output = root / "candidate-output"

            summary = generate(root, manifest, lock, output)
            candidate = json.loads((output / "box64.json").read_text(encoding="utf-8"))
            record = candidate["files"][0]

            self.assertEqual(summary["sources"][0]["candidate_file_count"], 1)
            self.assertEqual(record["path"], "source.c")
            self.assertEqual(record["license"], "MIT")
            self.assertEqual(len(record["upstream_git_blob_sha"]), 40)
            self.assertEqual(record["git_mode"], "100644")
            self.assertEqual(candidate["candidate_status"], "UNREVIEWED")


if __name__ == "__main__":
    unittest.main()
