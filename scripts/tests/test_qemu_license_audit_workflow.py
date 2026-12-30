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
        self.assertIn("Upload QEMU runtime license review report and link-map evidence (metadata only)", self.workflow)
        report_upload = self.workflow.split(
            "Upload QEMU runtime license review report and link-map evidence (metadata only)", 1
        )[1].split(
            "      - name: Enforce complete JIT and TCI QEMU Meson source/object inventory", 1
        )[0]
        self.assertIn("path: build/qemu-license-review/", report_upload)
        report_step = self.workflow.split("Upload QEMU runtime license review report", 1)[1].split("      - name:", 1)[0]
        self.assertNotIn("QEMU_DISTRIBUTION_REVIEW_APPROVED", report_step)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", report_upload)
        self.assertLess(
            self.workflow.index("Upload QEMU runtime license review report and link-map evidence (metadata only)"),
            self.workflow.index("Enforce GPL-2.0-only runtime dependency policy"),
        )
        source_upload = self.workflow.split("Upload exact patched QEMU corresponding source", 1)[1].split(
            "Upload verified QEMU runtime artifact", 1
        )[0]
        binary_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        review_gate = (
            "if: steps.freshness.outputs.build == 'true' "
            "&& steps.qemu-meson-inventory.outputs.complete == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha "
            "&& startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')"
        )
        self.assertIn(review_gate, source_upload)
        self.assertIn(review_gate, binary_upload)
        self.assertIn(
            "Withhold QEMU runtime and corresponding-source artifacts pending qualified distribution review",
            self.workflow,
        )
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", self.workflow)

    def test_manual_dispatch_reuses_dependency_cache_by_default(self):
        manual = self.workflow.split("  workflow_dispatch:", 1)[1].split("  workflow_call:", 1)[0]
        self.assertIn("default: false", manual)

    def test_dependency_cache_restore_keys_are_clean_and_include_resume_migration(self):
        restore_keys = self.workflow.split("restore-keys: |", 1)[1].split("\n\n", 1)[0]
        self.assertNotIn("#", restore_keys)
        self.assertIn(
            "utm-ios-arm64-deps-v17-${{ steps.utm-source.outputs.commit }}-${{ steps.xcode.outputs.version }}-0a1406939502e8e94de560aa1e2602b0453137af0687d24e35b87bf9578ebc29-48845951846-",
            restore_keys,
        )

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
        self.assertIn('JIT_QEMU_LINK_MAP="$JIT_QEMU_BUILD_DIR/qemu-x86_64-link.map"', package)
        self.assertIn('TCI_QEMU_LINK_MAP="$TCI_QEMU_BUILD_DIR/qemu-x86_64-link.map"', package)
        self.assertIn('printf \'%s\\n\' "UTM/build-iOS-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map"', package)
        self.assertIn('printf \'%s\\n\' "UTM/build-iOS-TCI-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map"', package)
        self.assertNotIn('printf \'%s\\n\' "$JIT_QEMU_LINK_MAP"', package)
        self.assertNotIn('printf \'%s\\n\' "$TCI_QEMU_LINK_MAP"', package)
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
        evidence_step = self.workflow.split(
            "Preserve QEMU linker-map evidence outside the runtime payload", 1
        )[1].split(
            "Upload QEMU runtime license review report and link-map evidence (metadata only)", 1
        )[0]
        self.assertIn('evidence_dir="build/qemu-license-review/link-maps/$mode"', evidence_step)
        self.assertIn('cp "$source_file" "$evidence_dir/$evidence_file"', evidence_step)
        self.assertIn('rm "$source_file"', evidence_step)
        self.assertIn("find build/qemu-runtime/QEMU -type f", evidence_step)
        evidence_guard_line = next(
            line for line in evidence_step.splitlines()
            if "find build/qemu-runtime/QEMU -type f" in line
        )
        self.assertEqual(evidence_guard_line.count("\\"), 2)
        self.assertLess(
            self.workflow.index("Generate QEMU runtime license review report"),
            self.workflow.index("Preserve QEMU linker-map evidence outside the runtime payload"),
        )
        self.assertLess(
            self.workflow.index("Preserve QEMU linker-map evidence outside the runtime payload"),
            self.workflow.index("Upload QEMU runtime license review report and link-map evidence (metadata only)"),
        )

    def test_build_only_link_maps_are_not_embedded_in_the_runtime_ipa(self):
        release = (ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        guard = "Build-only QEMU linker-map evidence must not be embedded in the IPA."
        self.assertIn(guard, release)
        guard_line = next(
            line for line in release.splitlines()
            if 'find "$RUNTIME_DIR/QEMU" -type f' in line
        )
        self.assertEqual(guard_line.count("\\"), 2)
        self.assertLess(
            release.index(guard),
            release.index('cp -R "$RUNTIME_DIR/QEMU/." "$APP/QEMU/"'),
        )
        for evidence_file in ("qemu-link.map", "qemu-link-map.sha256", "qemu-link-map-path.txt"):
            self.assertIn(evidence_file, release)

    def test_workflow_tracks_audit_script(self):
        self.assertIn("scripts/audit_qemu_runtime_licenses.py", self.workflow)

    def test_stale_queued_run_fails_before_expensive_dependency_build(self):
        freshness = self.workflow.split(
            "      - name: scripts/check-build-freshness.sh", 1
        )[1].split("      - name: Checkout UTM with submodules", 1)[0]
        self.assertIn('if [ "$build_current" != "true" ]; then', freshness)
        self.assertIn("refusing to consume an Xcode runner", freshness)
        self.assertIn("exit 1", freshness)
        self.assertNotIn("continuing with the runtime build", freshness)
        binary_upload = self.workflow.split(
            "Upload verified QEMU runtime artifact", 1
        )[1]
        self.assertIn(
            "if: steps.freshness.outputs.build == 'true' && steps.qemu-meson-inventory.outputs.complete == 'true' && vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' && vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha && startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')",
            binary_upload,
        )

    def test_upstream_license_texts_are_bundled_and_required_for_qemu_upload(self):
        self.assertIn("Bundle upstream license texts into QEMU runtime", self.workflow)
        self.assertIn("build/qemu-license-review/third-party-licenses", self.workflow)
        self.assertIn("build/qemu-runtime/QEMU/Legal/ThirdParty", self.workflow)
        self.assertIn("copied_license_count == license_count", self.workflow)
        binary_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        self.assertIn("if: steps.freshness.outputs.build == 'true' && steps.qemu-meson-inventory.outputs.complete == 'true' && vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' && vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha && startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')", binary_upload)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", self.workflow)

    def test_failed_or_noop_reconciliation_is_rejected_before_qemu_checkout(self):
        marker = "- name: Reject unsuccessful or no-op reconciliation trigger"
        self.assertEqual(self.workflow.count(marker), 1)
        guard = self.workflow.split(marker, 1)[1].split("      - name:", 1)[0]
        self.assertIn(
            "if: github.event_name == 'workflow_run' && (github.event.workflow_run.conclusion != 'success' || github.event.workflow_run.head_sha == github.sha)",
            guard,
        )
        self.assertIn("exit 1", guard)
        self.assertLess(
            self.workflow.index(marker),
            self.workflow.index("- name: Checkout UTM source with submodules"),
        )

    def test_qemu_binary_and_corresponding_source_artifacts_require_exact_review_approval(self):
        review_gate = (
            "vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha "
            "&& startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')"
        )
        source_upload = self.workflow.split(
            "Upload exact patched QEMU corresponding source", 1
        )[1].split("Upload verified QEMU runtime artifact", 1)[0]
        runtime_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        self.assertIn(review_gate, source_upload)
        self.assertIn(review_gate, runtime_upload)
        self.assertEqual(self.workflow.count(review_gate), 2)
        self.assertEqual(
            self.workflow.count("- name: Withhold QEMU runtime and corresponding-source artifacts pending qualified distribution review"),
            1,
        )
        self.assertIn("steps.qemu-meson-inventory.outputs.complete == 'true'", source_upload)
        self.assertIn("steps.qemu-meson-inventory.outputs.complete == 'true'", runtime_upload)
        self.assertLess(
            self.workflow.index("Enforce GPL-2.0-only runtime dependency policy"),
            self.workflow.index("Upload exact patched QEMU corresponding source"),
        )
        self.assertLess(
            self.workflow.index("Enforce complete JIT and TCI QEMU Meson source/object inventory"),
            self.workflow.index("Upload exact patched QEMU corresponding source"),
        )
        self.assertIn(
            "Withhold QEMU runtime and corresponding-source artifacts pending qualified distribution review",
            self.workflow,
        )

    def test_public_combined_release_requires_qualified_review_for_exact_sha(self):
        release = (ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
        preflight = release.split(
            "Validate build prerequisites and authorize combined release", 1
        )[1].split(
            "Check that this run still targets the latest main commit", 1
        )[0]
        self.assertIn("QEMU_DISTRIBUTION_REVIEW_APPROVED", preflight)
        self.assertIn("QEMU_DISTRIBUTION_REVIEWED_SHA", preflight)
        self.assertIn("QEMU_DISTRIBUTION_REVIEW_REPORT_URL", preflight)
        self.assertIn('if [ "$QEMU_DISTRIBUTION_REVIEW_APPROVED" != "true" ]; then', preflight)
        self.assertIn('if [ "$QEMU_DISTRIBUTION_REVIEWED_SHA" != "$GITHUB_SHA" ]; then', preflight)
        self.assertIn("https://*)", preflight)
        self.assertIn("QEMU distribution review", release)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", release)
        # Actions artifacts are downloadable by repository readers, so QEMU binary/source uploads share the public release review gate.
        self.assertIn("QEMU_DISTRIBUTION_REVIEW_APPROVED", self.workflow)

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
