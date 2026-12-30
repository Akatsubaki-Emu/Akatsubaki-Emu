# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only

import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from gpl2_runtime_license_policy import check_gpl2_runtime_policy, _has_gpl2_compatible_option


class GPL2RuntimePolicyTests(unittest.TestCase):
    def make_roots(self, temp: str, bridge_license: str = "GPL-2.0-only"):
        root = Path(temp)
        package = root / "package"
        project = root / "project"
        package.mkdir()
        (project / ".reuse").mkdir(parents=True)
        (project / ".reuse" / "dep5").write_text(
            "Files: iSteam/QEMUNativeBridge.c\n"
            f"License: {bridge_license}\n",
            encoding="utf-8",
        )
        return package, project

    def test_rejects_openssl_runtime_dependency(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp)
            (package / "dependency-report.txt").write_text(
                "QEMU -> /usr/lib/libssl.3.dylib\n",
                encoding="utf-8",
            )
            findings = check_gpl2_runtime_policy(package, {}, [], project)
            self.assertIn("openssl_dependency", {item["kind"] for item in findings})

    def test_rejects_gplv3_and_apache_only_linked_objects(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp)
            (package / "dependency-report.txt").write_text("libgnutls.dylib\n", encoding="utf-8")
            mapping = {
                "JIT": {
                    "objects": [
                        {"status": "mapped", "linked_object": "gpl3.o", "source_path": "a.c", "effective_license": "GPL-3.0-only"},
                        {"status": "mapped", "linked_object": "apache.o", "source_path": "b.c", "effective_license": "Apache-2.0 AND GPL-2.0-only"},
                    ]
                }
            }
            findings = check_gpl2_runtime_policy(package, mapping, [], project)
            incompatible = [item for item in findings if item["kind"] == "incompatible_linked_license"]
            self.assertEqual(len(incompatible), 2)

    def test_accepts_gpl2_option_for_mbedtls_and_lgpl21_gnutls(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp)
            (package / "dependency-report.txt").write_text(
                "libmbedtls.dylib\nlibgnutls.dylib\n",
                encoding="utf-8",
            )
            mapping = {
                "JIT": {
                    "objects": [
                        {"status": "mapped", "linked_object": "mbedtls.o", "source_path": "ssl_tls.c", "effective_license": "Apache-2.0 OR GPL-2.0-or-later"},
                        {"status": "mapped", "linked_object": "gnutls.o", "source_path": "gnutls.c", "effective_license": "LGPL-2.1-or-later"},
                    ]
                }
            }
            findings = check_gpl2_runtime_policy(package, mapping, [], project)
            self.assertEqual(findings, [])

    def test_blocks_mixed_utm_bridge_provenance(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp, "Apache-2.0 AND GPL-2.0-only")
            (package / "dependency-report.txt").write_text("no TLS dependency\n", encoding="utf-8")
            findings = check_gpl2_runtime_policy(package, {}, [], project)
            self.assertIn("incompatible_project_bridge", {item["kind"] for item in findings})

    def test_accepts_lgpl20_variants(self):
        for expression in ("LGPL-2.0-only", "LGPL-2.0-or-later", "LGPL-2.0+"):
            with self.subTest(expression=expression):
                self.assertTrue(_has_gpl2_compatible_option(expression))

    def test_rejects_bundled_apple_system_libraries_and_sdk_stubs(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp)
            (package / "dependency-report.txt").write_text("no TLS dependency\\n", encoding="utf-8")
            findings = check_gpl2_runtime_policy(
                package, {}, [
                    {"path": "QEMU/JIT/libsystem_c.dylib"},
                    {"path": "QEMU/TCI/CoreFoundation.tbd"},
                    {"path": "QEMU/JIT/libqemu.dylib"},
                ], project
            )
            kinds = {item["kind"] for item in findings}
            self.assertIn("bundled_apple_system_library", kinds)
            self.assertIn("bundled_apple_sdk_stub", kinds)
            self.assertNotIn("openssl_dependency", kinds)


    def test_fails_closed_when_dependency_report_is_missing(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp)
            findings = check_gpl2_runtime_policy(package, {}, [], project)
            self.assertIn("missing_dependency_report", {item["kind"] for item in findings})

    def test_accepts_explicit_llvm_exception_for_gplv2_linkage(self):
        self.assertTrue(_has_gpl2_compatible_option("Apache-2.0 WITH LLVM-exception"))
        self.assertFalse(_has_gpl2_compatible_option("Apache-2.0"))
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp)
            (package / "dependency-report.txt").write_text("no TLS dependency\\n", encoding="utf-8")
            mapping = {
                "JIT": {
                    "objects": [
                        {"status": "mapped_external_toolchain", "linked_object": "libclang_rt.ios.a(builtins.o)",
                         "effective_license": "Apache-2.0 WITH LLVM-exception",
                         "license_basis": "LLVM_COMPILER_RT_APACHE_2_WITH_LLVM_EXCEPTION",
                         "license_url": "https://llvm.org/docs/DeveloperPolicy.html"},
                        {"status": "platform_link_stub", "linked_object": "CoreFoundation.tbd",
                         "license_basis": "APPLE_IOS_SDK_STUB_NOT_REDISTRIBUTED",
                         "license_url": "https://developer.apple.com/documentation/xcode"},
                        {"status": "platform_dynamic_library", "linked_object": "/usr/lib/system/libsystem_c.dylib",
                         "license_basis": "APPLE_IOS_SYSTEM_LIBRARY_NOT_REDISTRIBUTED",
                         "license_url": "https://developer.apple.com/documentation/xcode"},
                    ]
                }
            }
            findings = check_gpl2_runtime_policy(package, mapping, [], project)
            self.assertEqual(findings, [])


    def test_fails_closed_when_linked_object_license_is_unresolved(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp)
            (package / "dependency-report.txt").write_text("no TLS dependency\n", encoding="utf-8")
            mapping = {"TCI": {"objects": [{"status": "unmapped", "linked_object": "unknown.o"}]}}
            findings = check_gpl2_runtime_policy(package, mapping, [], project)
            self.assertIn("unresolved_linked_license", {item["kind"] for item in findings})


    def test_rejects_unknown_and_ambiguous_spdx_expressions(self):
        for expression in (
            "LicenseRef-Internal",
            "DocumentRef-Vendor:LicenseRef-Commercial",
            "NOASSERTION",
            "NONE",
            "GPL-2.0",
            "LGPL-2.1",
            "LGPL-2.0",
            "MIT WITH Unapproved-exception",
            "MIT OR OR GPL-2.0-only",
        ):
            with self.subTest(expression=expression):
                self.assertFalse(_has_gpl2_compatible_option(expression))

    def test_rejects_incompatible_copyleft_and_noncommercial_licenses(self):
        for expression in (
            "EPL-1.0",
            "EPL-2.0",
            "CDDL-1.0",
            "CDDL-1.1",
            "MPL-1.1",
            "MPL-2.0",
            "CC-BY-NC-4.0",
            "CC-BY-NC-SA-4.0",
            "CC-BY-NC-ND-4.0",
            "GPL-3.0-only",
            "AGPL-3.0-or-later",
            "LGPL-3.0-only",
        ):
            with self.subTest(expression=expression):
                self.assertFalse(_has_gpl2_compatible_option(expression))

    def test_evaluates_spdx_boolean_precedence_and_legacy_plus(self):
        for expression in (
            "GPL-2.0-only AND (MIT OR EPL-2.0)",
            "MIT AND BSD-3-Clause",
            "Apache-2.0 OR GPL-2.0-or-later",
            "MIT OR LicenseRef-NonCommercial",
            "GPL-2.0+",
            "LGPL-2.1+",
            "LGPL-2.0+",
        ):
            with self.subTest(expression=expression):
                self.assertTrue(_has_gpl2_compatible_option(expression))
        for expression in (
            "GPL-2.0-only AND (EPL-2.0 OR CDDL-1.1)",
            "Apache-2.0 AND GPL-2.0-only",
            "GPL-2.0",
            "MIT OR OR GPL-2.0-only",
        ):
            with self.subTest(expression=expression):
                self.assertFalse(_has_gpl2_compatible_option(expression))

    def test_unknown_linked_and_bridge_licenses_fail_closed(self):
        with tempfile.TemporaryDirectory() as temp:
            package, project = self.make_roots(temp, "LicenseRef-Project-Bridge")
            (package / "dependency-report.txt").write_text("no TLS dependency\n", encoding="utf-8")
            mapping = {
                "JIT": {
                    "objects": [
                        {
                            "status": "mapped",
                            "linked_object": "unknown.o",
                            "source_path": "unknown.c",
                            "effective_license": "DocumentRef-Vendor:LicenseRef-Unknown",
                        }
                    ]
                }
            }
            findings = check_gpl2_runtime_policy(package, mapping, [], project)
            kinds = {item["kind"] for item in findings}
            self.assertIn("incompatible_linked_license", kinds)
            self.assertIn("incompatible_project_bridge", kinds)




if __name__ == "__main__":
    unittest.main()
