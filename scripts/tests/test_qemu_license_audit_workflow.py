import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github" / "workflows" / "build-qemu-runtime.yml"


class QEMULicenseAuditWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.workflow = WORKFLOW.read_text(encoding="utf-8")

    def test_metadata_report_and_binary_upload_require_a_complete_audit(self):
        self.assertIn("Generate QEMU runtime license review report", self.workflow)
        self.assertIn("Upload QEMU runtime license review report (metadata only)", self.workflow)
        report_upload = self.workflow.split(
            "Upload QEMU runtime license review report (metadata only)", 1
        )[1].split(
            "      - name: Enforce complete JIT and TCI QEMU Meson source/object inventory", 1
        )[0]
        self.assertIn("path: build/qemu-license-review/", report_upload)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", report_upload)
        binary_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        self.assertIn("if: steps.freshness.outputs.build == 'true' && steps.qemu-meson-inventory.outputs.complete == 'true'", binary_upload)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", self.workflow)

    def test_manual_dispatch_reuses_dependency_cache_by_default(self):
        manual = self.workflow.split("  workflow_dispatch:", 1)[1].split("  workflow_call:", 1)[0]
        self.assertIn("default: false", manual)

    def test_qemu_meson_inventory_gate_requires_both_runtime_modes(self):
        self.assertIn("id: qemu-meson-inventory", self.workflow)
        self.assertIn('counts.get("JIT", 0) > 0', self.workflow)
        self.assertIn('counts.get("TCI", 0) > 0', self.workflow)
        self.assertIn('"qemu_meson_inventory_complete") is True', self.workflow)
        self.assertIn("Refusing QEMU runtime artifact", self.workflow)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", self.workflow)

    def test_workflow_packages_and_requires_both_qemu_link_maps(self):
        package = self.workflow.split(
            "- name: Package and verify in-process QEMU runtime", 1
        )[1].split("- name: Generate QEMU runtime license review report", 1)[0]
        self.assertIn('JIT_QEMU_BUILD_DIR="UTM/build-iOS-arm64/qemu-10.0.12-utm/build"', package)
        self.assertIn('TCI_QEMU_BUILD_DIR="UTM/build-iOS-TCI-arm64/qemu-10.0.12-utm/build"', package)
        self.assertIn('JIT_QEMU_LINK_MAP="$JIT_QEMU_BUILD_DIR/qemu-link.map"', package)
        self.assertIn('TCI_QEMU_LINK_MAP="$TCI_QEMU_BUILD_DIR/qemu-link.map"', package)
        self.assertIn('test -s "$JIT_QEMU_LINK_MAP"', package)
        self.assertIn('test -s "$TCI_QEMU_LINK_MAP"', package)
        merge = (ROOT / "scripts" / "merge-qemu-runtime-variants.sh").read_text(encoding="utf-8")
        self.assertIn('cp -a "$TCI_DIR/QEMU/." "$TEMP_OUT/QEMU/TCI/"', merge)
        self.assertIn("qemu-link-map.sha256", package)
        self.assertIn("qemu-link-map-path.txt", package)
        self.assertIn('manifest.get("qemu_link_map_inventory_complete") is True', self.workflow)
        self.assertIn("complete = complete and link_maps_complete", self.workflow)
        self.assertIn('manifest.get("qemu_link_map_source_inventory_complete") is True', self.workflow)
        self.assertIn("complete = complete and link_map_sources_complete", self.workflow)
        self.assertIn("linked-object source/license mapping", self.workflow)

    def test_workflow_tracks_audit_script(self):
        self.assertIn("scripts/audit_qemu_runtime_licenses.py", self.workflow)

    def test_stale_queued_run_never_skips_required_runtime_build_steps(self):
        self.assertIn(
            "This QEMU run is behind main; continuing with the runtime build.",
            self.workflow,
        )
        required_build_steps = self.workflow.split(
            "Upload verified QEMU runtime artifact", 1
        )[0]
        self.assertNotIn("if: steps.freshness.outputs.build", required_build_steps)
        binary_upload = self.workflow.split(
            "Upload verified QEMU runtime artifact", 1
        )[1]
        self.assertIn(
            "if: steps.freshness.outputs.build == 'true' && steps.qemu-meson-inventory.outputs.complete == 'true'",
            binary_upload,
        )
        # Stale runs still build and validate, but must not upload a stale
        # runtime artifact. The generated license-policy audit remains mandatory.

    def test_upstream_license_texts_are_bundled_and_required_for_qemu_upload(self):
        self.assertIn("Bundle upstream license texts into QEMU runtime", self.workflow)
        self.assertIn("build/qemu-license-review/third-party-licenses", self.workflow)
        self.assertIn("build/qemu-runtime/QEMU/Legal/ThirdParty", self.workflow)
        self.assertIn("copied_license_count == license_count", self.workflow)
        binary_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        self.assertIn("if: steps.freshness.outputs.build == 'true' && steps.qemu-meson-inventory.outputs.complete == 'true'", binary_upload)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", self.workflow)

    def test_main_pushes_use_release_workflow_without_duplicate_qemu_build(self):
        event_header = self.workflow.split("  workflow_dispatch:", 1)[0]
        self.assertNotIn("\n  push:\n", event_header)
        self.assertIn("  workflow_dispatch:", self.workflow)
        self.assertIn("  workflow_call:", self.workflow)
        release = (ROOT / ".github" / "workflows" / "release.yml").read_text()
        self.assertIn("push:\n    branches: [main]", release)
        self.assertIn("uses: ./.github/workflows/build-qemu-runtime.yml", release)


if __name__ == "__main__":
    unittest.main()
