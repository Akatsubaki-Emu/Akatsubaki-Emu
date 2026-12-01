# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only

import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
DEP5 = ROOT / ".reuse" / "dep5"
LICENSES = ROOT / "LICENSES"


class ReuseLicenseFilesTests(unittest.TestCase):
    def test_every_dep5_license_identifier_has_a_license_text(self):
        expressions = re.findall(
            r"(?m)^License:\s*(.+?)\s*$",
            DEP5.read_text(encoding="utf-8"),
        )
        self.assertTrue(expressions, "No REUSE DEP5 license expressions were found.")

        identifiers = {
            token
            for expression in expressions
            for token in re.findall(r"[A-Za-z0-9][A-Za-z0-9.+-]*", expression)
            if token not in {"AND", "OR", "WITH"}
        }
        missing = sorted(
            identifier
            for identifier in identifiers
            if not (LICENSES / f"{identifier}.txt").is_file()
        )
        self.assertEqual(missing, [], f"Missing REUSE license texts: {missing}")

    def test_root_license_contains_the_unmodified_gplv2_text(self):
        root_license = (ROOT / "LICENSE").read_text(encoding="utf-8")
        gplv2 = (LICENSES / "GPL-2.0-only.txt").read_text(encoding="utf-8")
        self.assertIn(gplv2, root_license)
        self.assertIn("Copyright (c) 2026 Akatsubaki-Emu Contributors.", root_license)
        self.assertIn("All rights are reserved", root_license)

    def test_project_authored_groups_use_gpl_2_only(self):
        dep5 = DEP5.read_text(encoding="utf-8")
        project_groups = dep5.split("# Mixed-provenance bridge:", 1)[0]
        self.assertIn("License: GPL-2.0-only", project_groups)
        self.assertNotIn("GPL-3.0-or-later", project_groups)
        self.assertIn("License: Apache-2.0 AND GPL-2.0-only", dep5)

    def test_brand_assets_are_separately_reserved(self):
        dep5 = DEP5.read_text(encoding="utf-8")
        self.assertIn("Files: Icons/* screenshots/*", dep5)
        self.assertIn("License: LicenseRef-AllRightsReserved", dep5)
        notice = (LICENSES / "LicenseRef-AllRightsReserved.txt").read_text(encoding="utf-8")
        self.assertIn("SPDX-License-Identifier: LicenseRef-AllRightsReserved", notice)
        self.assertIn("All rights reserved", notice)

    def test_removed_entitlement_and_anisette_files_are_not_referenced(self):
        dep5 = DEP5.read_text(encoding="utf-8")
        for path in (
            "iSteam/AnisetteDataHelper.swift",
            "iSteam/EntitlementAnisetteKeychain.swift",
            "iSteam/EntitlementSettingsView.swift",
            "scripts/tests/test_anisette_data_helper_contract.py",
            "scripts/tests/test_anisette_utc_date.py",
            "scripts/tests/test_entitlement_management.py",
        ):
            with self.subTest(path=path):
                self.assertFalse((ROOT / path).exists())
                self.assertNotIn(path, dep5)

    def test_project_docs_and_remaining_sources_are_classified_gpl2_only(self):
        dep5 = DEP5.read_text(encoding="utf-8")
        docs_group = next(
            (block for block in dep5.split("\n\n") if "Files: docs/*" in block),
            "",
        )
        self.assertIn("License: GPL-2.0-only", docs_group)
        for path in (
            "iSteam/LegalNoticesViewController.swift",
            "scripts/build_fexcore_ios.sh",
            "scripts/package-license-notices.sh",
            "scripts/run-swift-runtime-tests.sh",
            "scripts/tests/test_license_notice_packaging.py",
            "scripts/tests/test_release_workflow_license_gate.py",
            "src/QEMU/VNCPixelFormat.swift",
            "src/Runtime/LinuxGuestFileSystem.swift",
            "src/Runtime/LinuxRuntimeSmokeGuest.swift",
            "iSteam/Assets.xcassets/AppIcon.appiconset/Contents.json",
            "iSteam/Assets.xcassets/Contents.json",
            "iSteam/Info-tvOS.plist",
            "iSteam/Info.plist",
            "iSteam/iSteam.entitlements",
            "iSteam/universal.js",
            "iSteam/LicensesViewController.swift",
            "iSteam/StartupCreditsPresenter.swift",
            "iSteam/WelcomeCreditsViewController.swift",
            "scripts/tests/test_bundled_credits_and_startup.py",
        ):
            with self.subTest(path=path):
                self.assertIn(path, dep5)
                self.assertTrue((ROOT / path).is_file())

    def test_gplv3_to_gplv2_relicensing_requires_rights_clearance(self):
        checklist = (ROOT / "docs" / "QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md").read_text(encoding="utf-8")
        self.assertIn("Contributor-rights clearance (not yet verified)", checklist)
        self.assertIn("GPL-3.0-or-later", checklist)
        self.assertIn("does not transfer contributor copyright", checklist)

    def test_required_jit_activation_sources_remain(self):
        for path in (
            "iSteam/JITCoordinator.swift",
            "iSteam/JIT26Protocol.c",
            "iSteam/JIT26Protocol.h",
            "iSteam/LocalDevVPNCallback.swift",
            "iSteam/universal.js",
        ):
            with self.subTest(path=path):
                self.assertTrue((ROOT / path).is_file())


if __name__ == "__main__":
    unittest.main()
