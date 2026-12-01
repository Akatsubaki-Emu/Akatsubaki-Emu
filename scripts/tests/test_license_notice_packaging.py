# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only

import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "package-license-notices.sh"
RELEASE_WORKFLOW = ROOT / ".github" / "workflows" / "release.yml"


class LicenseNoticePackagingTests(unittest.TestCase):
    def run_packager(self, app: Path) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(SCRIPT), str(app)],
            cwd=ROOT,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_core_only_app_receives_project_and_mixed_provenance_notices(self):
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp) / "iSteam.app"
            app.mkdir()
            result = self.run_packager(app)
            self.assertEqual(result.returncode, 0, result.stderr)

            legal = app / "Legal"
            self.assertEqual((legal / "LICENSE").read_bytes(), (ROOT / "LICENSE").read_bytes())
            self.assertEqual(
                (legal / "Licenses" / "GPL-2.0-only.txt").read_bytes(),
                (ROOT / "LICENSES" / "GPL-2.0-only.txt").read_bytes(),
            )
            self.assertEqual(
                (legal / "Licenses" / "Apache-2.0.txt").read_bytes(),
                (ROOT / "LICENSES" / "Apache-2.0.txt").read_bytes(),
            )
            self.assertEqual(
                (legal / "Licenses" / "LicenseRef-AllRightsReserved.txt").read_bytes(),
                (ROOT / "LICENSES" / "LicenseRef-AllRightsReserved.txt").read_bytes(),
            )
            self.assertEqual(
                (legal / "THIRD_PARTY_NOTICES.md").read_bytes(),
                (ROOT / "THIRD_PARTY_NOTICES.md").read_bytes(),
            )

    def test_qemu_app_fails_closed_without_audited_upstream_license_bundle(self):
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp) / "iSteam.app"
            (app / "QEMU").mkdir(parents=True)
            result = self.run_packager(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("QEMU runtime legal evidence is missing", result.stderr)

    def test_qemu_app_accepts_only_an_app_bundle_with_audit_evidence_and_license_texts(self):
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp) / "iSteam.app"
            legal = app / "QEMU" / "Legal"
            third_party = legal / "ThirdParty" / "example"
            third_party.mkdir(parents=True)
            (legal / "license-review.md").write_text(
                "INVENTORY ONLY — not a legal opinion or redistribution approval.\n",
                encoding="utf-8",
            )
            (legal / "license-manifest.json").write_text("{}\n", encoding="utf-8")
            (legal / "license-files.txt").write_text("LICENSE\n", encoding="utf-8")
            (legal / "spdx-summary.txt").write_text("1 MIT\n", encoding="utf-8")
            (third_party / "LICENSE").write_text("Example upstream licence text\n", encoding="utf-8")

            result = self.run_packager(app)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((app / "Legal" / "Licenses" / "GPL-2.0-only.txt").is_file())
            self.assertTrue((app / "QEMU" / "Legal" / "ThirdParty" / "example" / "LICENSE").is_file())
            self.assertTrue((app / "QEMU" / "Legal" / "Source" / "qemu-10.0.12-utm-patched-source.tar.gz").is_file())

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
        self.assertIn("Legal & Open Source", tvos_app)
        self.assertIn("iSteam/LegalNoticesViewController.swift", project)

    def test_release_workflow_packages_legal_notices_for_all_apple_targets(self):
        workflow = RELEASE_WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("'LICENSES/**'", workflow)
        self.assertEqual(
            workflow.count('bash scripts/package-license-notices.sh "$APP"'),
            4,
        )


if __name__ == "__main__":
    unittest.main()
