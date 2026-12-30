import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from audit_qemu_runtime_licenses import (
    build_report,
    map_qemu_link_objects_to_sources,
    parse_apple_link_map_object_table,
    qemu_link_map_inventory,
)


class QEMULicenseAuditTests(unittest.TestCase):
    def test_generates_metadata_only_inventory_with_safe_package_boundaries(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            package = root / "bios" / "package"
            output = root / "audit"
            (utm / "build-iOS-arm64" / "glib").mkdir(parents=True)
            (utm / "src").mkdir()
            (utm / "LICENSE").write_text("Example license text\n", encoding="utf-8")
            (utm / "src" / "guest.c").write_text(
                "/* SPDX-License-Identifier: MIT */\nint main(void) { return 0; }\n",
                encoding="utf-8",
            )
            outside_source = root / "outside-source.c"
            outside_source.write_text(
                "/* SPDX-License-Identifier: GPL-2.0-only */\nint external(void) { return 0; }\n",
                encoding="utf-8",
            )
            (utm / "src" / "external.c").symlink_to(outside_source)
            (utm / "build-iOS-arm64" / "glib" / "COPYING").write_text(
                "GLib license placeholder\n", encoding="utf-8"
            )

            frameworks = package / "Frameworks" / "Test.framework"
            frameworks.mkdir(parents=True)
            (frameworks / "Test").write_bytes(b"not-a-real-binary; metadata only")
            with (frameworks / "Info.plist").open("wb") as stream:
                plistlib.dump({"CFBundleExecutable": "Test", "CFBundleIdentifier": "org.example.Test"}, stream)

            outside_framework = root / "outside" / "External.framework"
            outside_framework.mkdir(parents=True)
            (outside_framework / "External").write_bytes(b"outside framework binary")
            with (outside_framework / "Info.plist").open("wb") as stream:
                plistlib.dump(
                    {"CFBundleExecutable": "External", "CFBundleIdentifier": "org.example.External"},
                    stream,
                )
            (package / "Frameworks" / "External.framework").symlink_to(
                outside_framework, target_is_directory=True
            )

            qemu_lib = package / "QEMU" / "JIT" / "libqemu-test.dylib"
            qemu_lib.parent.mkdir(parents=True)
            qemu_lib.write_bytes(b"test dylib bytes")
            outside_runtime = root / "outside-runtime.dylib"
            outside_runtime.write_bytes(b"must not be hashed through a package symlink")
            external_runtime_link = package / "QEMU" / "TCI" / "external-runtime.dylib"
            external_runtime_link.parent.mkdir(parents=True)
            external_runtime_link.symlink_to(outside_runtime)

            firmware = package / "QEMU" / "TCI" / "share" / "qemu" / "edk2-x86_64-code.fd"
            firmware.parent.mkdir(parents=True)
            firmware.write_bytes(b"firmware bytes")
            outside = root / "outside.bin"
            outside.write_bytes(b"must not be hashed through a package symlink")
            external_link = package / "QEMU" / "TCI" / "external-link.bin"
            external_link.symlink_to(outside)

            (package / "QEMU" / "runtime-mode-manifest.txt").write_text(
                "mode=TCI\n", encoding="utf-8"
            )
            (package / "dependency-report.txt").write_text(
                "===== Frameworks/Test.framework/Test =====\n", encoding="utf-8"
            )
            (package / "runtime-file-inventory.txt").write_text(
                "Frameworks/Test.framework/Test\n", encoding="utf-8"
            )
            (package / "BUILD-INFO.txt").write_text(
                "Target: physical iOS arm64\n", encoding="utf-8"
            )
            outside_qemu_url = root / "outside-qemu-source-url.txt"
            outside_qemu_url.write_text(
                "https://outside.invalid/qemu.tar.xz\n", encoding="utf-8"
            )
            (package / "QEMU-SOURCE-URL.txt").symlink_to(outside_qemu_url)
            outside_utm_revision = root / "outside-utm-revision.txt"
            outside_utm_revision.write_text("external-revision-secret\n", encoding="utf-8")
            (package / "UTM-SOURCE-REVISION.txt").symlink_to(outside_utm_revision)
            outside_report = root / "outside-runtime-exports.txt"
            outside_report.write_text("external-runtime-report-secret\n", encoding="utf-8")
            (package / "QEMU" / "JIT" / "exports.txt").symlink_to(outside_report)

            manifest = build_report(utm, package, output)
            self.assertEqual(manifest["license_file_count"], 2)
            self.assertEqual(manifest["copied_license_file_count"], 2)
            self.assertEqual(
                {item["source_path"] for item in manifest["copied_license_files"]},
                {"LICENSE", "build-iOS-arm64/glib/COPYING"},
            )
            self.assertEqual(
                (output / "third-party-licenses" / "LICENSE").read_text(encoding="utf-8"),
                "Example license text\n",
            )
            self.assertEqual(
                (output / "third-party-licenses" / "build-iOS-arm64" / "glib" / "COPYING").read_text(encoding="utf-8"),
                "GLib license placeholder\n",
            )
            self.assertEqual(manifest["spdx_expression_counts"], {"MIT": 1})
            self.assertEqual(manifest["framework_count"], 1)
            self.assertEqual(manifest["runtime_library_count"], 1)
            self.assertEqual(manifest["package_file_count"], len(manifest["package_files"]))

            firmware_entry = next(
                item for item in manifest["package_files"]
                if item["path"].endswith("edk2-x86_64-code.fd")
            )
            self.assertEqual(firmware_entry["category"], "firmware-data")
            self.assertEqual(
                firmware_entry["sha256"],
                __import__("hashlib").sha256(b"firmware bytes").hexdigest(),
            )
            library_entry = next(
                item for item in manifest["package_files"]
                if item["path"] == "QEMU/JIT/libqemu-test.dylib"
            )
            self.assertEqual(library_entry["category"], "runtime-library")
            provenance_entry = next(
                item for item in manifest["package_files"]
                if item["path"] == "QEMU/runtime-mode-manifest.txt"
            )
            self.assertEqual(provenance_entry["category"], "build-provenance")

            symlink_entry = next(
                item for item in manifest["package_files"]
                if item["path"] == "QEMU/TCI/external-link.bin"
            )
            self.assertEqual(symlink_entry["category"], "symlink")
            self.assertNotIn("sha256", symlink_entry)
            external_runtime_entry = next(
                item for item in manifest["package_files"]
                if item["path"] == "QEMU/TCI/external-runtime.dylib"
            )
            self.assertEqual(external_runtime_entry["category"], "symlink")
            self.assertNotIn("sha256", external_runtime_entry)
            external_framework_entry = next(
                item for item in manifest["package_files"]
                if item["path"] == "Frameworks/External.framework"
            )
            self.assertEqual(external_framework_entry["category"], "symlink")
            self.assertNotIn("sha256", external_framework_entry)

            self.assertEqual(
                [item["path"] for item in manifest["runtime_libraries"]],
                ["QEMU/JIT/libqemu-test.dylib"],
            )
            self.assertEqual(manifest["frameworks"][0]["bundle_identifier"], "org.example.Test")
            self.assertTrue((output / "dependency-report.txt").is_file())
            self.assertTrue((output / "QEMU" / "runtime-mode-manifest.txt").is_file())
            self.assertFalse((output / "QEMU" / "JIT" / "exports.txt").exists())
            self.assertFalse((output / "QEMU-SOURCE-URL.txt").exists())
            self.assertFalse((output / "UTM-SOURCE-REVISION.txt").exists())
            self.assertNotIn("QEMU/JIT/exports.txt", manifest["copied_package_reports"])
            self.assertNotIn("QEMU-SOURCE-URL.txt", manifest["copied_package_reports"])
            self.assertNotIn("UTM-SOURCE-REVISION.txt", manifest["copied_package_reports"])
            review_text = (output / "license-review.md").read_text(encoding="utf-8")
            self.assertIn("QEMU source URL: not recorded", review_text)
            self.assertIn("UTM source revision: not recorded", review_text)
            self.assertNotIn("outside.invalid", review_text)
            self.assertNotIn("external-revision-secret", review_text)
            self.assertTrue((output / "license-review.md").is_file())
            self.assertTrue((output / "license-manifest.json").is_file())
            self.assertFalse((output / "Frameworks" / "Test.framework" / "Test").exists())
            self.assertFalse((output / "QEMU" / "JIT" / "libqemu-test.dylib").exists())
            saved = json.loads((output / "license-manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(saved["review_status"], "INVENTORY_ONLY_REQUIRES_QUALIFIED_LICENSE_REVIEW")

    def test_reports_qemu_compiled_sources_and_license_defaults(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            qemu = utm / "build-ios-tci-arm64" / "qemu-10.0.12-utm"
            (qemu / "hw" / "vfio").mkdir(parents=True)
            build = qemu / "build"
            (build / "generated").mkdir(parents=True)
            (build / "objects").mkdir(parents=True)
            (qemu / "LICENSE").write_text(
                "The QEMU emulator as a whole is released under the GNU General Public License, version 2.\n"
                "Source files with no licensing\n"
                "information are released under the GNU General Public License, version\n"
                "2 or (at your option) any later version.\n"
                "As of July 2013, contributions under version 2 of the GNU General Public\n"
                "License (and no later version) are only accepted for the following files\n"
                "or directories: bsd-user/, linux-user/, hw/vfio/, hw/xen/xen_pt*.\n",
                encoding="utf-8",
            )
            tcg_source = qemu / "hw" / "tcg.c"
            tcg_source.write_text(
                "/* SPDX-License-Identifier: GPL-2.0-only */\nint tcg(void) { return 0; }\n",
                encoding="utf-8",
            )
            vfio_source = qemu / "hw" / "vfio" / "vfio.c"
            vfio_source.write_text(
                "/* SPDX-License-Identifier: GPL-2.0-only */\nint vfio(void) { return 0; }\n",
                encoding="utf-8",
            )
            generated_source = build / "generated" / "qapi.c"
            generated_source.write_text("int generated(void) { return 0; }\n", encoding="utf-8")
            unbuilt_source = qemu / "hw" / "unbuilt.c"
            unbuilt_source.write_text("int unbuilt(void) { return 0; }\n", encoding="utf-8")
            (build / "objects" / "tcg.c.o").write_bytes(b"compiled tcg object")
            (build / "objects" / "vfio.c.o").write_bytes(b"compiled vfio object")
            (build / "objects" / "qapi.c.o").write_bytes(b"compiled generated object")
            compile_database = [
                {
                    "directory": str(build),
                    "file": "../hw/tcg.c",
                    "output": "objects/tcg.c.o",
                    "command": "clang -c ../hw/tcg.c -o objects/tcg.c.o",
                },
                {
                    "directory": str(build),
                    "file": "../hw/vfio/vfio.c",
                    "output": "objects/vfio.c.o",
                    "command": "clang -c ../hw/vfio/vfio.c -o objects/vfio.c.o",
                },
                {
                    "directory": str(build),
                    "file": "generated/qapi.c",
                    "output": "objects/qapi.c.o",
                    "command": "clang -c generated/qapi.c -o objects/qapi.c.o",
                },
                {
                    "directory": str(build),
                    "file": "../hw/unbuilt.c",
                    "output": "objects/unbuilt.c.o",
                    "command": "clang -c ../hw/unbuilt.c -o objects/unbuilt.c.o",
                },
            ]
            (build / "compile_commands.json").write_text(
                json.dumps(compile_database), encoding="utf-8"
            )
            package = root / "package"
            package.mkdir()
            output = root / "audit"

            manifest = build_report(utm, package, output)
            self.assertEqual(manifest["qemu_source_root_count"], 1)
            self.assertEqual(manifest["qemu_source_roots"][0]["unannotated_source_default"], "GPL-2.0-or-later")
            self.assertEqual(manifest["compile_database_count"], 1)
            self.assertEqual(manifest["qemu_meson_compile_database_count"], 1)
            self.assertEqual(manifest["qemu_meson_build_mode_source_counts"], {"TCI": 3})
            self.assertEqual(manifest["qemu_meson_compiled_source_unverified_count"], 1)
            self.assertFalse(manifest["qemu_meson_inventory_complete"])
            self.assertEqual(manifest["compile_database_entry_count"], 4)
            self.assertEqual(manifest["compiled_source_count"], 3)
            self.assertEqual(manifest["compiled_source_object_unverified_count"], 1)
            self.assertEqual(
                manifest["compiled_source_license_counts"],
                {"GPL-2.0-only": 2, "GPL-2.0-or-later": 1},
            )
            self.assertEqual(manifest["compiled_gpl2_only_candidate_count"], 2)
            self.assertEqual(manifest["compiled_restricted_policy_path_count"], 1)
            self.assertEqual(manifest["compiled_source_missing_spdx_count"], 1)
            self.assertEqual(manifest["compiled_source_unmapped_count"], 0)
            by_source = {item["source_path"]: item for item in manifest["compiled_sources"]}
            tcg_record = by_source["build-ios-tci-arm64/qemu-10.0.12-utm/hw/tcg.c"]
            self.assertEqual(tcg_record["license_basis"], "SPDX_HEADER")
            self.assertEqual(
                tcg_record["object_sha256"],
                __import__("hashlib").sha256(b"compiled tcg object").hexdigest(),
            )
            vfio_record = by_source["build-ios-tci-arm64/qemu-10.0.12-utm/hw/vfio/vfio.c"]
            self.assertTrue(vfio_record["qemu_restricted_gpl2_policy_path"])
            generated_record = by_source[
                "build-ios-tci-arm64/qemu-10.0.12-utm/build/generated/qapi.c"
            ]
            self.assertEqual(
                generated_record["license_basis"], "QEMU_LICENSE_DEFAULT_FOR_UNANNOTATED_SOURCE"
            )
            unbuilt_record = by_source["build-ios-tci-arm64/qemu-10.0.12-utm/hw/unbuilt.c"]
            self.assertFalse(unbuilt_record["object_exists"])
            self.assertEqual(unbuilt_record["license_basis"], "QEMU_LICENSE_DEFAULT_FOR_UNANNOTATED_SOURCE")
            self.assertTrue((output / "qemu-source-root-inventory.json").is_file())
            self.assertTrue((output / "compiled-source-object-inventory.json").is_file())
            review_text = (output / "license-review.md").read_text(encoding="utf-8")
            self.assertIn("GPL-2.0-only candidates found in compiled sources", review_text)
            self.assertIn("Entries without a verified object file: 1", review_text)
            self.assertIn("hw/vfio/vfio.c", review_text)
            self.assertIn("not the final linker closure", review_text)
            self.assertIn("Complete QEMU core JIT and TCI Meson inventory: False", review_text)


    def test_qemu_meson_inventory_requires_jit_and_tci_objects(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            package = root / "package"
            package.mkdir()
            output = root / "audit"
            license_text = (
                "The QEMU emulator as a whole is released under the GNU General Public License, version 2.\n"
                "Source files with no licensing\n"
                "information are released under the GNU General Public License, version\n"
                "2 or (at your option) any later version.\n"
                "As of July 2013, contributions under version 2 of the GNU General Public\n"
                "License (and no later version) are only accepted for the following files\n"
                "or directories: bsd-user/, linux-user/, hw/vfio/, hw/xen/xen_pt*.\n"
            )
            for mode, build_name in (("JIT", "build-ios-arm64"), ("TCI", "build-ios-tci-arm64")):
                qemu = utm / build_name / "qemu-10.0.12-utm"
                (qemu / "hw" / "core").mkdir(parents=True)
                (qemu / "LICENSE").write_text(license_text, encoding="utf-8")
                source = qemu / "hw" / "core" / f"{mode.lower()}-boot.c"
                source.write_text(f"int {mode.lower()}_boot(void) {{ return 0; }}\n", encoding="utf-8")
                build = qemu / "build"
                (build / "objects").mkdir(parents=True)
                object_file = build / "objects" / f"{mode.lower()}-boot.o"
                object_file.write_bytes(f"compiled {mode} QEMU object".encode())
                compile_database = [{
                    "directory": str(build),
                    "file": f"../hw/core/{mode.lower()}-boot.c",
                    "output": f"objects/{mode.lower()}-boot.o",
                    "command": f"clang -c ../hw/core/{mode.lower()}-boot.c -o objects/{mode.lower()}-boot.o",
                }]
                (build / "compile_commands.json").write_text(json.dumps(compile_database), encoding="utf-8")

            manifest = build_report(utm, package, output)
            self.assertEqual(manifest["qemu_meson_compile_database_count"], 2)
            self.assertEqual(manifest["qemu_meson_build_mode_database_counts"], {"JIT": 1, "TCI": 1})
            self.assertEqual(manifest["qemu_meson_build_mode_source_counts"], {"JIT": 1, "TCI": 1})
            self.assertTrue(manifest["qemu_meson_inventory_complete"])
            self.assertEqual(manifest["qemu_meson_compiled_source_count"], 2)
            self.assertEqual(manifest["qemu_meson_compiled_source_unverified_count"], 0)
            self.assertEqual(manifest["qemu_meson_compiled_source_unmapped_count"], 0)
            self.assertFalse(manifest["xcode_inventory_complete"])
            report = (output / "license-review.md").read_text(encoding="utf-8")
            self.assertIn("Complete QEMU core JIT and TCI Meson inventory: True", report)
            self.assertIn("final linker closure remains unverified", report)

    def test_qemu_meson_inventory_fails_when_any_build_object_is_missing(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            package = root / "package"
            package.mkdir()
            output = root / "audit"
            license_text = (
                "The QEMU emulator as a whole is released under the GNU General Public License, version 2.\n"
                "Source files with no licensing\n"
                "information are released under the GNU General Public License, version\n"
                "2 or (at your option) any later version.\n"
                "As of July 2013, contributions under version 2 of the GNU General Public\n"
                "License (and no later version) are only accepted for the following files\n"
                "or directories: bsd-user/, linux-user/, hw/vfio/, hw/xen/xen_pt*.\n"
            )
            for mode, build_name in (("JIT", "build-ios-arm64"), ("TCI", "build-ios-tci-arm64")):
                qemu = utm / build_name / "qemu-10.0.12-utm"
                (qemu / "hw" / "core").mkdir(parents=True)
                (qemu / "LICENSE").write_text(license_text, encoding="utf-8")
                build = qemu / "build"
                (build / "objects").mkdir(parents=True)
                entries = []
                source_names = ["boot.c", "cpu.c"] if mode == "JIT" else ["boot.c"]
                for index, name in enumerate(source_names):
                    source = qemu / "hw" / "core" / f"{mode.lower()}-{name}"
                    source.write_text(f"int {mode.lower()}_{index}(void) {{ return {index}; }}\n", encoding="utf-8")
                    object_name = f"{mode.lower()}-{index}.o"
                    object_path = build / "objects" / object_name
                    if not (mode == "JIT" and index == 1):
                        object_path.write_bytes(f"compiled {mode} object {index}".encode())
                    entries.append({
                        "directory": str(build),
                        "file": f"../hw/core/{mode.lower()}-{name}",
                        "output": f"objects/{object_name}",
                        "command": f"clang -c ../hw/core/{mode.lower()}-{name} -o objects/{object_name}",
                    })
                (build / "compile_commands.json").write_text(json.dumps(entries), encoding="utf-8")

            manifest = build_report(utm, package, output)
            self.assertEqual(manifest["qemu_meson_build_mode_source_counts"], {"JIT": 1, "TCI": 1})
            self.assertEqual(manifest["qemu_meson_compiled_source_count"], 2)
            self.assertEqual(manifest["qemu_meson_compiled_source_unverified_count"], 1)
            self.assertFalse(manifest["qemu_meson_inventory_complete"])
            report = (output / "license-review.md").read_text(encoding="utf-8")
            self.assertIn("QEMU core Meson source/object pairs without verified objects: 1", report)
            self.assertIn("Complete QEMU core JIT and TCI Meson inventory: False", report)

    def test_xcode_derived_data_inventory_captures_jit_and_tci_sources(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            package = root / "package"
            package.mkdir()
            output = root / "audit"
            qemu_sources = {}
            for mode, build_name in (("JIT", "build-ios-arm64"), ("TCI", "build-ios-tci-arm64")):
                qemu = utm / build_name / "qemu-10.0.12-utm"
                (qemu / "accel" / "tcg").mkdir(parents=True)
                (qemu / "hw" / "vfio").mkdir(parents=True)
                (qemu / "LICENSE").write_text(
                    "The QEMU emulator as a whole is released under the GNU General Public License, version 2.\n"
                    "Source files with no licensing\n"
                    "information are released under the GNU General Public License, version\n"
                    "2 or (at your option) any later version.\n"
                    "As of July 2013, contributions under version 2 of the GNU General Public\n"
                    "License (and no later version) are only accepted for the following files\n"
                    "or directories: bsd-user/, linux-user/, hw/vfio/, hw/xen/xen_pt*.\n",
                    encoding="utf-8",
                )
                tcg_source = qemu / "accel" / "tcg" / f"{mode.lower()}-tcg.c"
                tcg_source.write_text("int tcg(void) { return 0; }\n", encoding="utf-8")
                vfio_source = qemu / "hw" / "vfio" / f"{mode.lower()}-vfio.c"
                vfio_source.write_text(
                    "/* SPDX-License-Identifier: GPL-2.0-only */\nint vfio(void) { return 0; }\n",
                    encoding="utf-8",
                )
                qemu_sources[mode] = (tcg_source, vfio_source)
                derived_name = "UTMBuild-derived-data" if mode == "JIT" else "UTMBuildTCI-derived-data"
                object_dir = (
                    utm / derived_name / "Build" / "Intermediates.noindex"
                    / "ArchiveIntermediates" / "UTM" / "IntermediateBuildFilesPath"
                    / "UTM.build" / "Release-iphoneos" / "QEMU.build"
                    / "Objects-normal" / "arm64"
                )
                object_dir.mkdir(parents=True)
                for name, source in (("tcg", tcg_source), ("vfio", vfio_source)):
                    object_file = object_dir / f"{name}.o"
                    object_file.write_bytes(f"compiled {mode} {name}".encode())
                    (object_dir / f"{name}.d").write_text(
                        f"{object_file}: {source}\n", encoding="utf-8"
                    )

            manifest = build_report(utm, package, output)
            self.assertEqual(manifest["xcode_derived_data_count"], 2)
            self.assertEqual(manifest["xcode_dependency_file_count"], 4)
            self.assertEqual(manifest["xcode_build_mode_source_counts"], {"JIT": 2, "TCI": 2})
            self.assertTrue(manifest["xcode_inventory_complete"])
            self.assertEqual(manifest["qemu_xcode_compiled_source_count"], 4)
            self.assertEqual(manifest["qemu_xcode_compiled_gpl2_only_candidate_count"], 2)
            self.assertEqual(manifest["qemu_xcode_compiled_restricted_policy_path_count"], 2)
            self.assertEqual(manifest["qemu_xcode_compiled_source_unmapped_count"], 0)
            self.assertEqual(manifest["compiled_source_count"], 4)
            self.assertEqual(manifest["compiled_gpl2_only_candidate_count"], 2)
            self.assertEqual(manifest["compiled_restricted_policy_path_count"], 2)
            records = {item["source_path"]: item for item in manifest["compiled_sources"]}
            for mode, (tcg_source, vfio_source) in qemu_sources.items():
                tcg_record = records[tcg_source.relative_to(utm).as_posix()]
                vfio_record = records[vfio_source.relative_to(utm).as_posix()]
                self.assertEqual(tcg_record["xcode_build_mode"], mode)
                self.assertEqual(tcg_record["effective_license"], "GPL-2.0-or-later")
                self.assertEqual(tcg_record["license_basis"], "QEMU_LICENSE_DEFAULT_FOR_UNANNOTATED_SOURCE")
                self.assertFalse(tcg_record["gpl2_only_candidate"])
                self.assertEqual(vfio_record["xcode_build_mode"], mode)
                self.assertEqual(vfio_record["effective_license"], "GPL-2.0-only")
                self.assertTrue(vfio_record["gpl2_only_candidate"])
                self.assertTrue(vfio_record["qemu_restricted_gpl2_policy_path"])
                self.assertTrue(all(item["object_exists"] for item in (tcg_record, vfio_record)))
            report = (output / "license-review.md").read_text(encoding="utf-8")
            self.assertIn("QEMU source/object pairs captured from Xcode DerivedData trees: 4", report)
            self.assertIn("Complete supplemental JIT and TCI Xcode inventory: True", report)

    def test_xcode_inventory_fails_closed_when_one_mode_is_missing(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            package = root / "package"
            package.mkdir()
            qemu = utm / "build-ios-arm64" / "qemu-10.0.12-utm"
            (qemu / "accel" / "tcg").mkdir(parents=True)
            (qemu / "LICENSE").write_text(
                "Source files with no licensing information are released under the GNU General Public License, version 2 or (at your option) any later version.",
                encoding="utf-8",
            )
            source = qemu / "accel" / "tcg" / "tcg.c"
            source.write_text("int tcg(void) { return 0; }\n", encoding="utf-8")
            object_dir = (
                utm / "UTMBuild-derived-data" / "Build" / "Intermediates.noindex"
                / "ArchiveIntermediates" / "UTM" / "IntermediateBuildFilesPath"
                / "UTM.build" / "Release-iphoneos" / "QEMU.build"
                / "Objects-normal" / "arm64"
            )
            object_dir.mkdir(parents=True)
            object_file = object_dir / "tcg.o"
            object_file.write_bytes(b"compiled JIT")
            (object_dir / "tcg.d").write_text(f"{object_file}: {source}\n", encoding="utf-8")
            manifest = build_report(utm, package, root / "audit")
            self.assertEqual(manifest["xcode_build_mode_source_counts"], {"JIT": 1})
            self.assertFalse(manifest["xcode_inventory_complete"])

    def test_rejects_output_inside_source_or_package(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            package = root / "package"
            utm.mkdir()
            package.mkdir()
            with self.assertRaises(ValueError):
                build_report(utm, package, utm / "audit")
            with self.assertRaises(ValueError):
                build_report(utm, package, package / "audit")

    def test_parses_apple_link_map_object_table(self):
        with tempfile.TemporaryDirectory() as temp:
            map_path = Path(temp) / "qemu-link.map"
            map_path.write_text(
                "# Path: /tmp/qemu-link.map\n"
                "# Object files:\n"
                "[  0] linker synthesized\n"
                "[  1] /tmp/UTM/build/libqemu-x86_64-softmmu.dylib.p/system_main.c.o\n"
                "[  2] /tmp/libqemu-tcg.a(tcg.o)\n"
                "# Sections:\n"
                "[  1] __TEXT,__text 0x1000 0x100\n",
                encoding="utf-8",
            )
            found, objects = parse_apple_link_map_object_table(map_path)
            self.assertTrue(found)
            self.assertEqual(
                objects,
                [
                    "/tmp/UTM/build/libqemu-x86_64-softmmu.dylib.p/system_main.c.o",
                    "/tmp/libqemu-tcg.a(tcg.o)",
                ],
            )

            map_path.write_text("# Object files:\n# Sections:\n", encoding="utf-8")
            found, objects = parse_apple_link_map_object_table(map_path)
            self.assertTrue(found)
            self.assertEqual(objects, [])

            map_path.unlink()
            found, objects = parse_apple_link_map_object_table(map_path)
            self.assertFalse(found)
            self.assertEqual(objects, [])

    def test_qemu_link_map_objects_reconcile_to_unique_source_and_license_records(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            build = root / "UTM" / "build-ios-arm64" / "qemu" / "build"
            build.mkdir(parents=True)
            direct_object = build / "direct.o"
            member_object = build / "member.o"
            duplicate_one = build / "one" / "duplicate.o"
            duplicate_two = build / "two" / "duplicate.o"
            for path in (direct_object, member_object, duplicate_one, duplicate_two):
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"object:" + path.name.encode())
            source_paths = [
                "src/direct.c", "src/member.c", "src/one.c", "src/two.c"
            ]
            records = []
            for object_path, source_path in zip(
                (direct_object, member_object, duplicate_one, duplicate_two),
                source_paths,
            ):
                records.append({
                    "object_path": str(object_path),
                    "object_exists": True,
                    "object_sha256": "a" * 64,
                    "source_exists": True,
                    "source_path": source_path,
                    "source_sha256": "b" * 64,
                    "source_spdx": "MIT",
                    "effective_license": "MIT",
                    "license_basis": "SPDX_HEADER",
                    "qemu_build_mode": "JIT",
                    "compile_database": "build/compile_commands.json",
                })

            link_maps = {
                "JIT": {
                    "object_paths": [
                        str(direct_object),
                        "/tmp/libqemu.a(member.o)",
                        "/tmp/libqemu.a(duplicate.o)",
                        "/tmp/libqemu.a(missing.o)",
                        "/tmp/unmatched-direct.o",
                    ]
                },
                "TCI": {
                    "object_paths": ["/tmp/libqemu-tci.a(member.o)"]
                },
            }
            mapped = map_qemu_link_objects_to_sources(root, link_maps, records)

            jit = mapped["JIT"]
            self.assertEqual(jit["object_count"], 5)
            self.assertEqual(jit["mapped_count"], 2)
            self.assertEqual(jit["ambiguous_count"], 1)
            self.assertEqual(jit["unmapped_count"], 2)
            self.assertFalse(jit["complete"])
            self.assertEqual(jit["objects"][0]["match_method"], "exact_path")
            self.assertEqual(jit["objects"][1]["match_method"], "unique_object_basename")
            self.assertEqual(jit["objects"][1]["source_path"], "src/member.c")
            self.assertEqual(jit["objects"][2]["status"], "ambiguous")
            self.assertEqual(jit["objects"][3]["status"], "unmapped")
            self.assertEqual(jit["objects"][4]["status"], "unmapped")

            # A JIT-only object must not be incorrectly attributed to the TCI link map.
            self.assertEqual(mapped["TCI"]["mapped_count"], 0)
            self.assertEqual(mapped["TCI"]["unmapped_count"], 1)
            self.assertFalse(mapped["TCI"]["complete"])

            complete = map_qemu_link_objects_to_sources(
                root,
                {"JIT": {"object_paths": [str(direct_object), "/tmp/libqemu.a(member.o)"]}},
                records[:2],
            )
            self.assertTrue(complete["JIT"]["complete"])

    def test_qemu_link_map_resolves_relative_object_paths_from_link_map_directory(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            build = utm / "build-iOS-arm64" / "qemu-10.0.12-utm" / "build"
            object_path = build / "qemu-x86_64-softmmu.dylib.p" / "system_main.c.o"
            object_path.parent.mkdir(parents=True)
            object_path.write_bytes(b"verified object")
            records = [{
                "object_path": str(object_path),
                "object_exists": True,
                "object_sha256": "a" * 64,
                "source_exists": True,
                "source_path": "build-iOS-arm64/qemu-10.0.12-utm/system/main.c",
                "source_sha256": "b" * 64,
                "source_spdx": "GPL-2.0-or-later",
                "effective_license": "GPL-2.0-or-later",
                "license_basis": "QEMU_LICENSE_DEFAULT_FOR_UNANNOTATED_SOURCE",
                "qemu_build_mode": "JIT",
                "compile_database": "build-iOS-arm64/qemu-10.0.12-utm/build/compile_commands.json",
            }]
            for map_source in (
                "build-iOS-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map",
                "UTM/build-iOS-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map",
            ):
                with self.subTest(map_source=map_source):
                    mapped = map_qemu_link_objects_to_sources(
                        utm,
                        {
                            "JIT": {
                                "source_path": map_source,
                                "object_paths": ["qemu-x86_64-softmmu.dylib.p/system_main.c.o"],
                            }
                        },
                        records,
                    )
                    self.assertEqual(mapped["JIT"]["mapped_count"], 1)
                    self.assertEqual(mapped["JIT"]["unmapped_count"], 0)
                    self.assertTrue(mapped["JIT"]["complete"])
                    self.assertEqual(mapped["JIT"]["objects"][0]["match_method"], "link_map_relative_path")

    def test_qemu_link_map_classifies_apple_sdk_inputs_and_hashes_compiler_rt(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            archive = (
                root / "Applications" / "Xcode_27.1.app" / "Contents" / "Developer"
                / "Toolchains" / "XcodeDefault.xctoolchain" / "usr" / "lib"
                / "clang" / "21" / "lib" / "darwin" / "libclang_rt.ios.a"
            )
            archive.parent.mkdir(parents=True)
            archive.write_bytes(b"verified compiler-rt archive fixture")
            sdk_stub = (
                "/Applications/Xcode_27.1.app/Contents/Developer/Platforms/"
                "iPhoneOS.platform/Developer/SDKs/iPhoneOS27.1.sdk/usr/lib/libSystem.tbd"
            )
            system_library = "/usr/lib/system/libsystem_c.dylib"
            unknown = "/tmp/unreviewed-third-party.o"
            link_maps = {
                "JIT": {
                    "object_paths": [
                        f"{archive}(outline_atomic_ldset1_1.S.o)",
                        sdk_stub,
                        system_library,
                        unknown,
                    ]
                }
            }
            mapped = map_qemu_link_objects_to_sources(root, link_maps, [])
            result = mapped["JIT"]
            self.assertEqual(result["external_toolchain_runtime_count"], 1)
            self.assertEqual(result["platform_link_stub_count"], 1)
            self.assertEqual(result["platform_dynamic_library_count"], 1)
            self.assertEqual(result["unmapped_count"], 1)
            compiler_rt = result["objects"][0]
            self.assertEqual(compiler_rt["status"], "mapped_external_toolchain")
            self.assertEqual(compiler_rt["effective_license"], "Apache-2.0 WITH LLVM-exception")
            self.assertEqual(
                compiler_rt["archive_sha256"],
                __import__("hashlib").sha256(archive.read_bytes()).hexdigest(),
            )
            self.assertFalse(result["complete"])

            complete = map_qemu_link_objects_to_sources(
                root, {"JIT": {"object_paths": [f"{archive}(outline_atomic_ldset1_1.S.o)", sdk_stub, system_library]}}, []
            )
            self.assertTrue(complete["JIT"]["complete"])


    def test_unverified_compiler_rt_paths_remain_unmapped(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            unrelated_archive = root / "OtherToolchain" / "libclang_rt.ios.a"
            unrelated_archive.parent.mkdir(parents=True)
            unrelated_archive.write_bytes(b"untrusted compiler runtime")
            mapped = map_qemu_link_objects_to_sources(
                root,
                {"JIT": {"object_paths": [f"{unrelated_archive}(builtins.o)"]}},
                [],
            )
            self.assertEqual(mapped["JIT"]["unmapped_count"], 1)
            self.assertFalse(mapped["JIT"]["complete"])



    def test_qemu_link_map_inventory_rejects_launcher_executable_link_map_shape(self):
        import hashlib

        with tempfile.TemporaryDirectory() as temp:
            package = Path(temp) / "package"
            mode_dir = package / "QEMU" / "JIT"
            mode_dir.mkdir(parents=True)
            link_map = (
                "# Object files:\n"
                "[  0] linker synthesized\n"
                "[  1] qemu-system-x86_64-unsigned.p/system_main.c.o\n"
                "[  2] /build/libqemu-x86_64-softmmu.dylib\n"
                "# Sections:\n"
            ).encode()
            (mode_dir / "qemu-link.map").write_bytes(link_map)
            (mode_dir / "qemu-link-map.sha256").write_text(
                hashlib.sha256(link_map).hexdigest() + chr(10), encoding="utf-8"
            )
            (mode_dir / "qemu-link-map-path.txt").write_text(
                "UTM/build-iOS-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map\n",
                encoding="utf-8",
            )

            inventory = qemu_link_map_inventory(package)
            self.assertFalse(inventory["JIT"]["target_shape_matches"])
            self.assertEqual(
                inventory["JIT"]["target_shape_findings"],
                [
                    "launcher executable object present: qemu-system-x86_64-unsigned.p/system_main.c.o",
                    "QEMU shared library appears as an input: /build/libqemu-x86_64-softmmu.dylib",
                    "shared-library target object missing: libqemu-x86_64-softmmu.dylib.p/",
                ],
            )

    def test_qemu_link_map_inventory_requires_shared_library_target_object(self):
        import hashlib

        with tempfile.TemporaryDirectory() as temp:
            package = Path(temp) / "package"
            mode_dir = package / "QEMU" / "JIT"
            mode_dir.mkdir(parents=True)
            link_map = (
                "# Object files:\n"
                "[  0] linker synthesized\n"
                "[  1] /build/libqemu-tcg.a(qemu.o)\n"
                "# Sections:\n"
            ).encode()
            (mode_dir / "qemu-link.map").write_bytes(link_map)
            (mode_dir / "qemu-link-map.sha256").write_text(
                hashlib.sha256(link_map).hexdigest() + chr(10), encoding="utf-8"
            )
            (mode_dir / "qemu-link-map-path.txt").write_text(
                "UTM/build-iOS-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map\n",
                encoding="utf-8",
            )

            inventory = qemu_link_map_inventory(package)
            self.assertFalse(inventory["JIT"]["shared_library_object_present"])
            self.assertFalse(inventory["JIT"]["target_shape_matches"])
            self.assertEqual(
                inventory["JIT"]["target_shape_findings"],
                ["shared-library target object missing: libqemu-x86_64-softmmu.dylib.p/"],
            )

    def test_qemu_link_maps_are_hash_verified_and_copied_to_review_bundle(self):
        import hashlib

        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            utm = root / "UTM"
            package = root / "package"
            output = root / "audit"
            utm.mkdir()
            package.mkdir()
            sources = {
                "JIT": "UTM/build-iOS-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map",
                "TCI": "UTM/build-iOS-TCI-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map",
            }
            for mode, source in sources.items():
                mode_dir = package / "QEMU" / mode
                mode_dir.mkdir(parents=True)
                link_map = (
                    "# Object files:\n"
                    "[  0] linker synthesized\n"
                    f"[  1] /tmp/UTM/{mode}/libqemu-x86_64-softmmu.dylib.p/system_main.c.o\n"
                    f"[  2] /tmp/libqemu-{mode.lower()}.a(qemu.o)\n"
                    "# Sections:\n"
                    "[  1] __TEXT,__text 0x1000 0x100\n"
                ).encode()
                (mode_dir / "qemu-link.map").write_bytes(link_map)
                digest = hashlib.sha256(link_map).hexdigest()
                (mode_dir / "qemu-link-map.sha256").write_text(digest + chr(10), encoding="utf-8")
                (mode_dir / "qemu-link-map-path.txt").write_text(source + chr(10), encoding="utf-8")

            manifest = build_report(utm, package, output)
            self.assertTrue(manifest["qemu_link_map_inventory_complete"])
            for mode in ("JIT", "TCI"):
                record = manifest["qemu_link_map_inventory"][mode]
                self.assertTrue(record["present"])
                self.assertTrue(record["sha256_matches"])
                self.assertTrue(record["source_path_matches"])
                self.assertTrue(record["object_table_found"])
                self.assertTrue(record["shared_library_object_present"])
                self.assertTrue(record["target_shape_matches"])
                self.assertEqual(record["object_count"], 2)
                self.assertEqual(
                    record["object_paths"],
                    [
                        f"/tmp/UTM/{mode}/libqemu-x86_64-softmmu.dylib.p/system_main.c.o",
                        f"/tmp/libqemu-{mode.lower()}.a(qemu.o)",
                    ],
                )
                relative = f"QEMU/{mode}/qemu-link.map"
                self.assertIn(relative, manifest["copied_package_reports"])
                self.assertEqual((output / relative).read_bytes(), (package / relative).read_bytes())

            self.assertFalse(manifest["qemu_link_map_source_inventory_complete"])
            source_inventory = json.loads(
                (output / "qemu-link-map-source-inventory.json").read_text(encoding="utf-8")
            )
            self.assertEqual(source_inventory["JIT"]["unmapped_count"], 2)
            self.assertEqual(source_inventory["TCI"]["unmapped_count"], 2)

            object_inventory = json.loads(
                (output / "qemu-link-map-object-inventory.json").read_text(encoding="utf-8")
            )
            self.assertEqual(object_inventory["JIT"]["object_count"], 2)
            self.assertEqual(object_inventory["TCI"]["object_count"], 2)

            # A correctly hashed map without an Object files table must still fail closed.
            jit_map = package / "QEMU" / "JIT" / "qemu-link.map"
            jit_map.write_text("# Object files:\n# Sections:\n", encoding="utf-8")
            jit_digest = hashlib.sha256(jit_map.read_bytes()).hexdigest()
            (package / "QEMU" / "JIT" / "qemu-link-map.sha256").write_text(
                jit_digest + chr(10), encoding="utf-8"
            )
            empty_table = build_report(utm, package, root / "empty-object-table-audit")
            self.assertFalse(empty_table["qemu_link_map_inventory_complete"])
            self.assertTrue(empty_table["qemu_link_map_inventory"]["JIT"]["sha256_matches"])
            self.assertTrue(empty_table["qemu_link_map_inventory"]["JIT"]["object_table_found"])
            self.assertEqual(empty_table["qemu_link_map_inventory"]["JIT"]["object_count"], 0)

            (package / "QEMU" / "TCI" / "qemu-link.map").write_text("tampered", encoding="utf-8")
            tampered = build_report(utm, package, root / "tampered-audit")
            self.assertFalse(tampered["qemu_link_map_inventory_complete"])
            self.assertFalse(tampered["qemu_link_map_inventory"]["TCI"]["sha256_matches"])


if __name__ == "__main__":
    unittest.main()
