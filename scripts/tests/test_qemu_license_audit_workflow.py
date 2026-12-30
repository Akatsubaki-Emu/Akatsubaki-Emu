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
            "      - name: Package exact patched QEMU corresponding source", 1
        )[0]
        self.assertIn("path: build/qemu-license-review/", report_upload)
        self.assertIn("if: ${{ always() }}", report_upload)
        self.assertIn("if-no-files-found: warn", report_upload)
        report_step = self.workflow.split("Upload QEMU runtime license review report", 1)[1].split("      - name:", 1)[0]
        self.assertNotIn("QEMU_DISTRIBUTION_REVIEW_APPROVED", report_step)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", report_upload)
        self.assertGreater(
            self.workflow.index("Upload QEMU runtime license review report and link-map evidence (metadata only)"),
            self.workflow.index("Enforce GPL-2.0-only runtime dependency policy"),
        )
        self.assertGreater(
            self.workflow.index("Upload QEMU runtime license review report and link-map evidence (metadata only)"),
            self.workflow.index("Enforce complete JIT and TCI QEMU Meson source/object inventory"),
        )
        self.assertGreater(
            self.workflow.index("Upload QEMU runtime license review report and link-map evidence (metadata only)"),
            self.workflow.index("Enforce complete pinned upstream source audits before QEMU distribution"),
        )
        source_upload = self.workflow.split("Upload exact patched QEMU corresponding source", 1)[1].split(
            "Upload verified QEMU runtime artifact", 1
        )[0]
        binary_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        review_gate = (
            "if: needs.validate-build-inputs.outputs.build == 'true' "
            "&& steps.qemu-meson-inventory.outputs.complete == 'true' "
            "&& steps.upstream-source-audit.outputs.complete == 'true' "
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

    def test_release_gate_requires_verified_upstream_source_audits_before_packaging(self):
        gate_name = "Enforce complete pinned upstream source audits before QEMU distribution"
        gate = self.workflow.split(gate_name, 1)[1].split("      - name:", 1)[0]
        report_upload = self.workflow.split(
            "Upload QEMU runtime license review report and link-map evidence (metadata only)", 1
        )[1].split("      - name: Package exact patched QEMU corresponding source", 1)[0]
        package = self.workflow.split(
            "Package exact patched QEMU corresponding source", 1
        )[1].split("      - name: Withhold QEMU runtime", 1)[0]
        source_upload = self.workflow.split(
            "Upload exact patched QEMU corresponding source", 1
        )[1].split("Upload verified QEMU runtime artifact", 1)[0]
        runtime_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        self.assertIn("id: upstream-source-audit", gate)
        self.assertIn("scripts/vendor_upstream_sources.py --check --require-verified", gate)
        self.assertIn("PIPESTATUS[0]", gate)
        self.assertIn("complete=false", gate)
        self.assertIn("upstream-source-audit-gate.log", gate)
        self.assertIn("if: ${{ always() }}", report_upload)
        self.assertIn("steps.upstream-source-audit.outputs.complete == 'true'", package)
        self.assertIn("steps.upstream-source-audit.outputs.complete == 'true'", source_upload)
        self.assertIn("steps.upstream-source-audit.outputs.complete == 'true'", runtime_upload)
        self.assertLess(self.workflow.index(gate_name), self.workflow.index("Package exact patched QEMU corresponding source"))
        self.assertLess(self.workflow.index(gate_name), self.workflow.index("Upload exact patched QEMU corresponding source"))
        self.assertIn("always()", self.workflow.split(
            "Withhold QEMU runtime and corresponding-source artifacts pending qualified distribution review", 1
        )[1].split("      - name:", 1)[0])

    def test_repository_validator_uses_declared_qemu_workflow_text(self):
        validator = Path(__file__).resolve().parents[2] / ".github/workflows/validate-repository.yml"
        source = validator.read_text(encoding="utf-8")
        self.assertIn(
            'qemu = Path(".github/workflows/build-qemu-runtime.yml").read_text()',
            source,
        )
        self.assertIn(
            'manual_dispatch = qemu.split("workflow_dispatch:", 1)[1].split("workflow_call:", 1)[0]',
            source,
        )
        self.assertNotIn("manual_dispatch = qemu_workflow.split", source)

    def test_manual_dispatch_reuses_dependency_cache_by_default(self):
        manual = self.workflow.split("  workflow_dispatch:", 1)[1].split("  workflow_call:", 1)[0]
        self.assertIn("default: false", manual)

    def test_dependency_cache_restore_keys_are_clean_and_include_resume_migration(self):
        primary_key = self.workflow.split("key: utm-ios-arm64-deps-v17-", 1)[1].split("\n", 1)[0]
        restore_keys = self.workflow.split("restore-keys: |", 1)[1].split("\n\n", 1)[0]
        self.assertNotIn("#", restore_keys)
        self.assertIn("needs.validate-build-inputs.outputs.tci_guest_targets", primary_key)
        self.assertIn("needs.validate-build-inputs.outputs.tci_guest_targets", restore_keys)
        self.assertIn(
            "utm-ios-arm64-deps-v17-${{ steps.utm-source.outputs.commit }}-${{ steps.xcode.outputs.version }}-0a1406939502e8e94de560aa1e2602b0453137af0687d24e35b87bf9578ebc29-48845951846-",
            restore_keys,
        )

    def test_source_validator_splits_qemu_jobs_on_real_newlines(self):
        validator = (ROOT / "scripts" / "validate-qemu-source.py").read_text(encoding="utf-8")
        self.assertIn('qemu_workflow.split("\\n  validate-build-inputs:\\n", 1)', validator)
        self.assertIn('qemu_workflow.split("\\n  build-utm-runtime:\\n", 1)', validator)
        self.assertNotIn('qemu_workflow.split("\\\\n  validate-build-inputs:\\\\n", 1)', validator)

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
        self.assertIn('if [ -s "$source_file" ]; then', evidence_step)
        self.assertIn('missing_evidence=true', evidence_step)
        self.assertIn('if [[ "$missing_evidence" == true ]]; then', evidence_step)
        self.assertNotIn('test -s "$source_file" ||', evidence_step)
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
        preflight = self.workflow.split(
            "  validate-build-inputs:", 1
        )[1].split("  build-utm-runtime:", 1)[0]
        build_job = self.workflow.split("  build-utm-runtime:", 1)[1]
        self.assertIn("runs-on: ubuntu-latest", preflight)
        self.assertIn("scripts/check-build-freshness.sh", preflight)
        self.assertIn("refusing to allocate an Xcode runner", preflight)
        self.assertIn("exit 1", preflight)
        self.assertNotIn("runs-on: xcode-27", preflight)
        self.assertIn("needs: validate-build-inputs", build_job)
        self.assertIn("runs-on: xcode-27", build_job)
        self.assertNotIn("scripts/check-build-freshness.sh", build_job)
        binary_upload = self.workflow.split(
            "Upload verified QEMU runtime artifact", 1
        )[1]
        self.assertIn(
            "if: needs.validate-build-inputs.outputs.build == 'true' && steps.qemu-meson-inventory.outputs.complete == 'true' && steps.upstream-source-audit.outputs.complete == 'true' && vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' && vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha && startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')",
            binary_upload,
        )

    def test_qemu_build_inputs_are_preflighted_before_xcode_runner(self):
        preflight = self.workflow.split(
            "  validate-build-inputs:", 1
        )[1].split("  build-utm-runtime:", 1)[0]
        build_job = self.workflow.split("  build-utm-runtime:", 1)[1]
        self.assertIn("Reject unsuccessful or no-op reconciliation trigger", preflight)
        self.assertIn("Validate and normalize TCI guest targets", preflight)
        self.assertIn("x86_64-softmmu", preflight)
        self.assertIn("Duplicate QEMU TCI target", preflight)
        self.assertIn("tci_guest_targets", preflight)
        self.assertIn("needs.validate-build-inputs.outputs.tci_guest_targets", build_job)

    def test_dependency_cache_success_markers_are_bound_to_build_inputs(self):
        identity = self.workflow.split(
            "Compute UTM dependency build input identity", 1
        )[1].split("Cache UTM dependency build and sysroot", 1)[0]
        invalidate = self.workflow.split(
            "Invalidate cached dependency success markers when build inputs differ", 1
        )[1].split("Compute UTM app Xcode DerivedData cache keys", 1)[0]
        jit = self.workflow.split(
            "Record successful JIT dependency build input identity", 1
        )[1].split("Build UTM TCI dependencies", 1)[0]
        tci = self.workflow.split(
            "Record successful TCI dependency build input identity", 1
        )[1].split("Save original UTM Xcode project", 1)[0]
        self.assertIn("TCI_GUEST_TARGETS", identity)
        self.assertIn("hashFiles(", identity)
        self.assertIn("EXPECTED_JIT_DEPENDENCY_INPUTS", invalidate)
        self.assertIn("EXPECTED_TCI_DEPENDENCY_INPUTS", invalidate)
        self.assertIn(".akatsubaki-dependency-inputs", invalidate)
        self.assertIn('rm -f "$build_dir/BUILD_SUCCESS"', invalidate)
        self.assertLess(
            self.workflow.index("Build UTM dependencies for physical iOS arm64"),
            self.workflow.index("Record successful JIT dependency build input identity"),
        )
        self.assertLess(
            self.workflow.index("Build UTM TCI dependencies for physical iOS arm64"),
            self.workflow.index("Record successful TCI dependency build input identity"),
        )
        self.assertIn("test -f UTM/build-iOS-arm64/BUILD_SUCCESS", jit)
        self.assertIn("EXPECTED_JIT_DEPENDENCY_INPUTS", jit)
        self.assertIn(r"printf '%s\n'", jit)
        self.assertNotIn(r"printf '%s\\n'", jit)
        self.assertIn("test -f UTM/build-iOS-TCI-arm64/BUILD_SUCCESS", tci)
        self.assertIn("EXPECTED_TCI_DEPENDENCY_INPUTS", tci)
        self.assertIn(r"printf '%s\n'", tci)
        self.assertNotIn(r"printf '%s\\n'", tci)

    def test_derived_data_cache_tracks_qemu_patchers_and_tci_targets(self):
        derived = self.workflow.split(
            "Compute UTM app Xcode DerivedData cache keys", 1
        )[1].split("Restore UTM app Xcode DerivedData", 1)[0]
        self.assertIn("TCI_GUEST_TARGETS", derived)
        for path in (
            "scripts/patch_qemu_meson_ios.py",
            "scripts/patch_qemu_stikjit_ios.py",
            "scripts/patch_qemu_tci_exports.py",
            "scripts/prune_utm_missing_qemu_frameworks.py",
            "scripts/verify_qemu_meson_link.py",
        ):
            self.assertIn(path, derived)

    def test_upstream_license_texts_are_bundled_and_required_for_qemu_upload(self):
        self.assertIn("Bundle upstream license texts into QEMU runtime", self.workflow)
        self.assertIn("build/qemu-license-review/third-party-licenses", self.workflow)
        self.assertIn("build/qemu-runtime/QEMU/Legal/ThirdParty", self.workflow)
        self.assertIn("copied_license_count == license_count", self.workflow)
        binary_upload = self.workflow.split("Upload verified QEMU runtime artifact", 1)[1]
        self.assertIn("if: needs.validate-build-inputs.outputs.build == 'true' && steps.qemu-meson-inventory.outputs.complete == 'true' && steps.upstream-source-audit.outputs.complete == 'true' && vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' && vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha && startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')", binary_upload)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", self.workflow)

    def test_failed_or_noop_reconciliation_is_rejected_before_qemu_checkout(self):
        marker = "- name: Reject unsuccessful or no-op reconciliation trigger"
        preflight = self.workflow.split(
            "  validate-build-inputs:", 1
        )[1].split("  build-utm-runtime:", 1)[0]
        build_job = self.workflow.split("  build-utm-runtime:", 1)[1]
        self.assertEqual(self.workflow.count(marker), 1)
        self.assertIn(marker, preflight)
        self.assertNotIn(marker, build_job)
        guard = preflight.split(marker, 1)[1].split("      - name:", 1)[0]
        self.assertIn(
            "if: github.event_name == 'workflow_run' && (github.event.workflow_run.conclusion != 'success' || github.event.workflow_run.head_sha == github.sha)",
            guard,
        )
        self.assertIn("exit 1", guard)
        self.assertLess(self.workflow.index(marker), self.workflow.index("  build-utm-runtime:"))

    def test_qemu_binary_and_corresponding_source_artifacts_require_exact_review_approval(self):
        review_gate = (
            "steps.upstream-source-audit.outputs.complete == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' "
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
        self.assertIn("steps.upstream-source-audit.outputs.complete == 'true'", source_upload)
        self.assertIn("steps.upstream-source-audit.outputs.complete == 'true'", runtime_upload)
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
