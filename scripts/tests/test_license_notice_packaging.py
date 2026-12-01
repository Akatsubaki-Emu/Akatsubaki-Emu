# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only

import hashlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "package-license-notices.sh"
RELEASE_WORKFLOW = ROOT / ".github" / "workflows" / "release.yml"
VERIFIER = ROOT / "scripts" / "verify-ipa-legal-notices.sh"


class LicenseNoticePackagingTests(unittest.TestCase):
    def run_packager(self, app: Path, root: Path = ROOT) -> subprocess.CompletedProcess[str]:
        script = root / "scripts" / "package-license-notices.sh"
        return subprocess.run(
            ["bash", str(script), str(app)],
            cwd=root,
            capture_output=True,
            text=True,
            check=False,
        )

    def make_cleared_test_root(self, parent: Path) -> Path:
        """Build an isolated packaging fixture with the bridge permission gate cleared."""
        root = parent / "fixture-repository"
        files = (
            "scripts/package-license-notices.sh",
            ".reuse/dep5",
            "LICENSE",
            "LICENSES/GPL-2.0-only.txt",
            "LICENSES/Apache-2.0.txt",
            "LICENSES/LicenseRef-AllRightsReserved.txt",
            "THIRD_PARTY_NOTICES.md",
        )
        for relative in files:
            source = ROOT / relative
            destination = root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination)

        dep5_path = root / ".reuse/dep5"
        dep5 = dep5_path.read_text(encoding="utf-8")
        mixed = "License: Apache-2.0 AND GPL-2.0-only"
        if mixed not in dep5:
            raise AssertionError("test fixture did not find the mixed UTM bridge licence")
        dep5_path.write_text(dep5.replace(mixed, "License: GPL-2.0-only", 1), encoding="utf-8")
        return root

    def test_core_only_app_receives_project_and_mixed_provenance_notices(self):
        with tempfile.TemporaryDirectory() as temp:
            root = self.make_cleared_test_root(Path(temp))
            app = Path(temp) / "iSteam.app"
            app.mkdir()
            result = self.run_packager(app, root)
            self.assertEqual(result.returncode, 0, result.stderr)

            legal = app / "Legal"
            self.assertEqual((legal / "LICENSE").read_bytes(), (root / "LICENSE").read_bytes())
            self.assertEqual(
                (legal / "Licenses" / "GPL-2.0-only.txt").read_bytes(),
                (root / "LICENSES" / "GPL-2.0-only.txt").read_bytes(),
            )
            self.assertEqual(
                (legal / "Licenses" / "Apache-2.0.txt").read_bytes(),
                (root / "LICENSES" / "Apache-2.0.txt").read_bytes(),
            )
            self.assertEqual(
                (legal / "Licenses" / "LicenseRef-AllRightsReserved.txt").read_bytes(),
                (root / "LICENSES" / "LicenseRef-AllRightsReserved.txt").read_bytes(),
            )
            self.assertEqual(
                (legal / "THIRD_PARTY_NOTICES.md").read_bytes(),
                (root / "THIRD_PARTY_NOTICES.md").read_bytes(),
            )
            verified = subprocess.run(["bash", str(VERIFIER), str(app)], cwd=ROOT, capture_output=True, text=True)
            self.assertEqual(verified.returncode, 0, verified.stderr)

    def test_qemu_app_fails_closed_without_audited_upstream_license_bundle(self):
        with tempfile.TemporaryDirectory() as temp:
            root = self.make_cleared_test_root(Path(temp))
            app = Path(temp) / "iSteam.app"
            (app / "QEMU").mkdir(parents=True)
            result = self.run_packager(app, root)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("QEMU runtime legal evidence is missing", result.stderr)

    def test_qemu_app_accepts_only_an_app_bundle_with_audit_evidence_and_license_texts(self):
        with tempfile.TemporaryDirectory() as temp:
            root = self.make_cleared_test_root(Path(temp))
            app = Path(temp) / "iSteam.app"
            legal = app / "QEMU" / "Legal"
            third_party = legal / "ThirdParty" / "example"
            source = legal / "Source"
            third_party.mkdir(parents=True)
            source.mkdir(parents=True)
            (legal / "license-review.md").write_text(
                "INVENTORY ONLY — not a legal opinion or redistribution approval.\n",
                encoding="utf-8",
            )
            (legal / "license-manifest.json").write_text("{}\n", encoding="utf-8")
            (legal / "license-files.txt").write_text("LICENSE\n", encoding="utf-8")
            (legal / "spdx-summary.txt").write_text("1 MIT\n", encoding="utf-8")
            (legal / "gpl2-distribution-policy.json").write_text('{"compatible": true, "findings": []}\n', encoding="utf-8")
            (third_party / "LICENSE").write_text("Example upstream licence text\n", encoding="utf-8")
            archive_name = "qemu-10.0.12-utm-patched-source.tar.gz"
            archive = source / archive_name
            archive.write_bytes(b"test archive")
            archive_hash = hashlib.sha256(archive.read_bytes()).hexdigest()
            (source / "README.md").write_text("Exact corresponding source archive fixture\n", encoding="utf-8")
            (source / "SOURCE-MANIFEST.txt").write_text(
                f"Archive: {archive_name}\n{archive_hash}  {archive_name}\n",
                encoding="utf-8",
            )

            result = self.run_packager(app, root)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((app / "Legal" / "Licenses" / "GPL-2.0-only.txt").is_file())
            self.assertTrue((app / "QEMU" / "Legal" / "ThirdParty" / "example" / "LICENSE").is_file())
            self.assertTrue((app / "QEMU" / "Legal" / "Source" / archive_name).is_file())
            verified = subprocess.run(["bash", str(VERIFIER), str(app)], cwd=ROOT, capture_output=True, text=True)
            self.assertEqual(verified.returncode, 0, verified.stderr)
            (app / "QEMU" / "Legal" / "Source" / "SOURCE-MANIFEST.txt").write_text(
                "0" * 64 + f"  {archive_name}\n", encoding="utf-8"
            )
            rejected = subprocess.run(["bash", str(VERIFIER), str(app)], cwd=ROOT, capture_output=True, text=True)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertIn("SHA-256", rejected.stderr)

    def test_interactive_targets_expose_appropriate_legal_notices(self):
        settings = (ROOT / "iSteam" / "SettingsViewController.swift").read_text(encoding="utf-8")
        legal_view = (ROOT / "iSteam" / "LegalNoticesViewController.swift").read_text(encoding="utf-8")
        tvos_app = (ROOT / "tvOSApp" / "AppDelegate.swift").read_text(encoding="utf-8")
        project = (ROOT / "project.yml").read_text(encoding="utf-8")

        self.assertIn('title: "Legal"', settings)
        self.assertIn("Copyright © 2026 Akatsubaki Emu contributors.", legal_view)
        self.assertIn("GNU GPL version 2 only", legal_view)
        self.assertIn("LicenseRef-AllRightsReserved.txt", legal_view)
        self.assertIn("QEMU/Legal/Source/README.md", legal_view)
        self.assertIn("provided without warranty", legal_view)
        self.assertIn("Select the project licence below", legal_view)
        self.assertIn("Select the project licence below", legal_view)
        self.assertIn("Legal & Open Source", tvos_app)
        self.assertIn("iSteam/LegalNoticesViewController.swift", project)

    def test_release_workflow_packages_legal_notices_for_all_apple_targets(self):
        workflow = RELEASE_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("'LICENSES/**'", workflow)
        self.assertEqual(
            workflow.count('bash scripts/package-license-notices.sh "$APP"'),
            4,
        )
        self.assertEqual(
            workflow.count('bash scripts/verify-ipa-legal-notices.sh "$APP"'),
            4,
        )


if __name__ == "__main__":
    unittest.main()
