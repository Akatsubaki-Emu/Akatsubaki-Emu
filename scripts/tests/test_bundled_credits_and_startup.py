# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

class BundledCreditsAndStartupTests(unittest.TestCase):
    def test_license_files_exist_and_are_nonempty(self):
        for name in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
            path = ROOT / name
            self.assertTrue(path.is_file(), name)
            self.assertGreater(path.stat().st_size, 0, name)

    def test_project_yml_bundles_notices_for_all_runtime_targets(self):
        project = (ROOT / "project.yml").read_text(encoding="utf-8")
        ranges = (("iSteam", "iSteamNightly"), ("iSteamNightly", "iSteamTV"), ("iSteamTV", "iSteamVision"))
        for target, following in ranges:
            start = project.index(f"  {target}:")
            end = project.index(f"\n  {following}:", start)
            section = project[start:end]
            self.assertIn("sources:", section, target)
            for resource in ("LICENSE", "THIRD_PARTY_NOTICES.md"):
                self.assertIn(
                    f"      - path: {resource}\\n        buildPhase: resources",
                    section,
                    target,
                )
            self.assertNotIn("    resources:", section, target)

    def test_legacy_xcodeproj_sources_and_targets(self):
        project = (ROOT / "iSteam.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        for token in ("WelcomeCreditsViewController.swift", "LicensesViewController.swift", "StartupCreditsPresenter.swift", "iSteamTV", "SDKROOT = appletvos", "tvOS Resources"):
            self.assertIn(token, project)
        self.assertNotIn("ExperimentsView.swift in Sources", project)

    def test_unimplemented_experiments_view_is_excluded_from_all_app_targets(self):
        project = (ROOT / "project.yml").read_text(encoding="utf-8")
        targets = (("iSteam", "iSteamNightly"), ("iSteamNightly", "iSteamTV"), ("iSteamVision", None))
        for target, following in targets:
            start = project.index(f"  {target}:")
            end = project.index(f"\n  {following}:", start) if following else len(project)
            self.assertIn("- ExperimentsView.swift", project[start:end], target)

    def test_tvOS_legal_screens_use_platform_available_uikit_apis(self):
        legal = (ROOT / "iSteam/LegalNoticesViewController.swift").read_text(encoding="utf-8")
        welcome = (ROOT / "iSteam/WelcomeCreditsViewController.swift").read_text(encoding="utf-8")
        self.assertIn("#if os(tvOS)\n        view.backgroundColor = .black\n#else", legal)
        self.assertIn("#if !os(tvOS)\n        textView.isEditable = false\n#endif", legal)
        self.assertIn("#if os(tvOS)\n        view.backgroundColor = .black\n#else", welcome)
        self.assertIn('label("Akatsubaki Emu", .title1)', welcome)
        self.assertNotIn(".largeTitle", welcome)

    def test_notices_exclude_stale_sideproject_attributions(self):
        notices = (ROOT / "THIRD_PARTY_NOTICES.md").read_text(encoding="utf-8")
        for stale in ("AGPLv3", "SideStore", "StosSign"):
            self.assertNotIn(stale.casefold(), notices.casefold())
        self.assertIn("AGPL-3.0-only", notices)
        self.assertIn("StikDebug", notices)
        self.assertIn("GPL-3.0-only", notices)
        self.assertIn("DroidDeck", notices)
        self.assertIn("Copyright holders / maintainers", notices)
        self.assertIn("ptitSeb and Box64 contributors", notices)
        self.assertIn("StikDebug contributors", notices)
        self.assertIn("GPLv2 Section 3", notices)
        self.assertIn("qemu-10.0.12-utm-patched-source.tar.gz", notices)
        self.assertIn("github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases", notices)

    def test_startup_presentation_is_test_bypassable(self):
        presenter = (ROOT / "iSteam/StartupCreditsPresenter.swift").read_text(encoding="utf-8")
        welcome = (ROOT / "iSteam/WelcomeCreditsViewController.swift").read_text(encoding="utf-8")
        app = (ROOT / "iSteam/AppDelegate.swift").read_text(encoding="utf-8")
        tv = (ROOT / "tvOSApp/AppDelegate.swift").read_text(encoding="utf-8")
        self.assertIn("StartupCreditsPresenter.presentIfNeeded", app)
        self.assertIn("StartupCreditsPresenter.presentIfNeeded", tv)
        self.assertIn("XCTestConfigurationFilePath", presenter)
        self.assertIn("-ui-testing", presenter)
        self.assertIn("hasAcceptedStartupCreditsV1", welcome)
        self.assertIn("View Full Licenses & Source Info", welcome)
        self.assertIn("Continue", welcome)

    def test_settings_offer_permanent_credits_and_replay(self):
        ios = (ROOT / "iSteam/SettingsViewController.swift").read_text(encoding="utf-8")
        tvos = (ROOT / "iSteam/SettingsViewController-tvOS.swift").read_text(encoding="utf-8")
        tvapp = (ROOT / "tvOSApp/AppDelegate.swift").read_text(encoding="utf-8")
        licenses = (ROOT / "iSteam/LicensesViewController.swift").read_text(encoding="utf-8")
        legal = (ROOT / "iSteam/LegalNoticesViewController.swift").read_text(encoding="utf-8")
        self.assertIn("About & Licenses", ios)
        self.assertIn("About & Licenses", tvos)
        self.assertIn("Credits & Open-Source Licenses", tvapp)
        self.assertIn("Replay Startup Credits", tvos)
        self.assertIn("LegalNoticesViewController", licenses)
        self.assertIn('title = "About & Licenses"', licenses)
        self.assertIn('title: "Replay Startup Credits"', legal)
        self.assertIn("showStartupCredits", legal)

if __name__ == "__main__":
    unittest.main()
