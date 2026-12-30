# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only

import fnmatch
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
        self.assertIn("License: GPL-2.0-only", dep5)
        self.assertNotIn("GPL-3.0", dep5)
        self.assertNotIn("Apache-2.0 AND GPL-2.0-only", dep5)
        bridge_block = next(
            block for block in dep5.split("\n\n")
            if "Files: iSteam/QEMUNativeBridge.c" in block
        )
        self.assertIn("Copyright: 2026 Akatsubaki Emu contributors", bridge_block)
        self.assertIn("License: GPL-2.0-only", bridge_block)
        bridge_source = (ROOT / "iSteam/QEMUNativeBridge.c").read_text(encoding="utf-8")
        self.assertIn("SPDX-License-Identifier: GPL-2.0-only", bridge_source)
        self.assertNotIn("UTM", bridge_source)
        self.assertNotIn("Apache-2.0", bridge_source)

    def test_brand_assets_are_separately_reserved(self):
        dep5 = DEP5.read_text(encoding="utf-8")
        self.assertIn("Files: Icons/* iSteam/Icons/* screenshots/*", dep5)
        brand_group = next(block for block in dep5.split("\n\n") if "Files: Icons/* iSteam/Icons/* screenshots/*" in block)
        self.assertIn("License: LicenseRef-AllRightsReserved", brand_group)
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

    def test_contributor_rights_require_path_level_provenance(self):
        checklist = (ROOT / "docs" / "QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md").read_text(encoding="utf-8")
        self.assertIn("Contributor-rights provenance (open)", checklist)
        self.assertIn("Git author/committer metadata", checklist)
        self.assertIn("do not establish ownership", checklist)
        self.assertIn("Preserve attribution and original third-party licence terms", checklist)
        self.assertIn("documented rights basis", checklist)
        self.assertNotIn("relicensing eligible Akatsubaki-authored material", checklist)

    def test_emu_guidance_does_not_propose_gpl3_migration(self):
        fex = (ROOT / "docs" / "FEXCORE_IOS_FORK_BUILD.md").read_text(encoding="utf-8")
        roadmap = (ROOT / "docs" / "IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md").read_text(encoding="utf-8")
        self.assertIn("Akatsubaki Emu remains GPL-2.0-only; no GPL-3.0 migration is planned.", fex)
        self.assertIn("Akatsubaki Emu remains GPL-2.0-only; no GPL-3.0 migration is planned.", roadmap)
        self.assertNotIn("owner explicitly changes the app licence to GPL-3.0-or-later", fex)
        self.assertNotIn("A project licence change requires a separate owner decision", roadmap)

    def test_all_project_authored_source_docs_and_configuration_are_covered(self):
        dep5 = DEP5.read_text(encoding="utf-8")
        patterns = [
            pattern
            for line in dep5.splitlines()
            if line.startswith("Files: ")
            for pattern in line[len("Files: "):].split()
        ]
        extensions = {
            ".swift", ".c", ".h", ".cpp", ".hpp", ".m", ".mm", ".py",
            ".sh", ".js", ".md", ".yml", ".yaml", ".json", ".xml",
            ".plist", ".entitlements", ".pbxproj", ".xcscheme", ".gitignore",
            ".svg", ".html", ".css", ".scss", ".txt", ".toml", ".cfg",
            ".ini", ".properties", ".metal", ".def", ".cmake", ".mk",
            ".inc", ".map", ".ld", ".asm", ".bat", ".ps1",
        }
        intentionally_external = {"iSteam/universal.js"}
        missing = []
        for directory in (
            "iSteam", "src", "tvOSApp", "scripts", "docs", ".github",
            "iSteam.xcodeproj", "runtime",
        ):
            for path in (ROOT / directory).rglob("*"):
                if not path.is_file() or path.suffix.lower() not in extensions:
                    continue
                relative = path.relative_to(ROOT).as_posix()
                if relative in intentionally_external:
                    continue
                if not any(fnmatch.fnmatchcase(relative, pattern) for pattern in patterns):
                    missing.append(relative)
        root_files = (
            ".gitignore", ".gitlab-ci.yml", "CONTRIBUTING.md", "INSTALL.md",
            "README.md", "README.ja.md", "README.zh-HK.md", "README_HK.md",
            "README_JP.md", "THIRD_PARTY_NOTICES.md", "docusaurus.config.js",
            "project.yml", "scripts.sh",
        )
        for relative in root_files:
            if (ROOT / relative).is_file() and not any(
                fnmatch.fnmatchcase(relative, pattern) for pattern in patterns
            ):
                missing.append(relative)
        self.assertEqual(
            sorted(set(missing)),
            [],
            "Project-authored source, documentation and configuration files are missing from REUSE DEP5",
        )

    def test_legacy_readme_paths_are_compatibility_pointers(self):
        for legacy, canonical in (
            ("README_HK.md", "README.zh-HK.md"),
            ("README_JP.md", "README.ja.md"),
        ):
            with self.subTest(legacy=legacy):
                content = (ROOT / legacy).read_text(encoding="utf-8")
                self.assertLess(len(content), 512)
                self.assertIn(f"({canonical})", content)
                self.assertTrue((ROOT / canonical).is_file())


    def test_removed_placeholders_and_duplicate_guides_are_not_reintroduced(self):
        for path in (
            "Test",
            "docs/DROIDDECK_PORT_PLAN.md",
            "docs/DROIDDECK_PORT_STATUS.md",
            "docs/IOS_ENTITLEMENTS.md",
        ):
            self.assertFalse((ROOT / path).exists(), f"Obsolete duplicate path returned: {path}")
        self.assertNotIn("project.yml Test", DEP5.read_text(encoding="utf-8"))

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
