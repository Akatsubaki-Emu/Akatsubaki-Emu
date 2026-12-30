from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/release.yml"


class ReleaseWorkflowLicenseGateTests(unittest.TestCase):
    def test_main_push_trigger_is_scoped_to_build_inputs(self):
        workflow = WORKFLOW.read_text()
        push_paths = workflow.split("  push:", 1)[1].split("  schedule:", 1)[0]
        self.assertIn("paths:", push_paths)
        for path in (
            "'.github/workflows/release.yml'",
            "'.github/workflows/build-qemu-runtime.yml'",
            "'docs/QEMU_BUILD_WORKFLOW.md'",
            "'docs/QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md'",
            "'third_party/upstream/**'",
            "'src/**'",
            "'iSteam/**'",
            "'scripts/**'",
            "'project.yml'",
        ):
            self.assertIn(path, push_paths)
        self.assertIn("'!scripts/tests/**'", push_paths)
        self.assertNotRegex(push_paths, r"(?m)^\s*-\s*'scripts/tests/")
        self.assertNotIn("'scripts/tests/**'", push_paths)
        self.assertNotIn("'.github/workflows/validate-repository.yml'", push_paths)
        self.assertNotIn("'.github/workflows/retry-unstarted-macos.yml'", push_paths)
        validation = (ROOT / ".github/workflows/validate-repository.yml").read_text()
        validation_push_paths = validation.split("  push:", 1)[1].split("  pull_request:", 1)[0]
        self.assertIn("scripts/**", validation_push_paths)
        self.assertIn(".github/workflows/**", validation_push_paths)
        vendor = (ROOT / ".github/workflows/vendor-upstream-sources.yml").read_text()
        self.assertNotIn("scripts/tests/test_release_workflow_license_gate.py", vendor)
        self.assertNotIn("python3 -m unittest scripts/tests/test_release_workflow_license_gate.py", vendor)
        self.assertIn("'docs/licensing/**'", push_paths)
        freshness = (ROOT / "scripts/check-build-freshness.sh").read_text()
        full_scope = freshness.split('  else\n    case "$path" in', 1)[1].split("\n    esac", 1)[0]
        self.assertIn("scripts/check-build-freshness.sh", full_scope)
        for path in (
            ".github/workflows/validate-repository.yml",
            ".github/workflows/retry-unstarted-macos.yml",
        ):
            self.assertIn(path, full_scope)
        self.assertIn("scripts/tests/*", full_scope)
        self.assertIn("docs/*", full_scope)
        self.assertIn("'!scripts/build_fexcore_ios.sh'", push_paths)
        self.assertIn("'!scripts/build_hybrid_*_smoke_elf.py'", push_paths)
        self.assertNotIn("docs/**", push_paths)
        self.assertIn("workflow_run:", workflow)

    def test_release_requires_verified_vendor_and_contributor_provenance(self):
        workflow = WORKFLOW.read_text()
        gate = workflow.split("\n  validate-gpl2-release-gate:\n", 1)[1].split("\n  qemu-runtime:\n", 1)[0]
        release_job = workflow.split("\n  release:\n", 1)[1].split("\n  enforce-no-skipped-jobs:\n", 1)[0]
        qemu_job = workflow.split("\n  qemu-runtime:\n", 1)[1].split("\n  check-platform-build-freshness:\n", 1)[0]
        build_job = workflow.split("\n  build:\n", 1)[1].split("\n  release:\n", 1)[0]
        enforce_job = workflow.split("\n  enforce-no-skipped-jobs:\n", 1)[1]
        self.assertIn("python3 scripts/audit_contributor_provenance.py", gate)
        self.assertIn('--head "$GITHUB_SHA"', gate)
        self.assertIn('--ref "$GITHUB_REF"', gate)
        self.assertIn("--rights-registry docs/licensing/contributor-rights.json", gate)
        self.assertIn("id: contributor-provenance", gate)
        self.assertIn("continue-on-error: true", gate)
        self.assertIn("gpl2-contributor-provenance-${{ github.sha }}", gate)
        self.assertIn("actions/upload-artifact@v7", gate)
        self.assertIn("if: always()", gate)
        self.assertIn("steps.contributor-provenance.outcome", gate)
        self.assertIn("python3 scripts/vendor_upstream_sources.py --check --require-verified", gate)
        self.assertIn("grep -Eq -- '^- \\*\\*Contributor-rights provenance \\(verified\\):\\*\\*'", gate)
        self.assertIn("policy_fingerprint:", gate)
        gate_condition = next(line.strip() for line in gate.splitlines() if line.strip().startswith("if:"))
        self.assertIn("needs.check-push-freshness.result == 'success'", gate_condition)
        self.assertNotIn("needs.check-push-freshness.outputs.build", gate_condition)
        self.assertIn("PUSH_FRESHNESS_OUTPUT:", release_job)
        self.assertIn('if [ "$freshness" != "true" ]; then', release_job)
        self.assertIn("git ls-tree -r --full-tree", gate)
        self.assertIn("Ensure GPL-2.0 policy inputs stayed current during audit", gate)
        self.assertIn("GPL2_POLICY_FINGERPRINT", release_job)
        self.assertIn("Recheck current GPL-2.0 policy inputs before publishing", release_job)
        self.assertIn("validate-gpl2-release-gate", release_job)
        self.assertIn("GPL2_GATE_RESULT", release_job)
        self.assertIn("needs.validate-gpl2-release-gate.result", release_job)
        self.assertIn("validate-gpl2-release-gate", enforce_job)
        self.assertNotIn("validate-gpl2-release-gate", qemu_job)
        self.assertNotIn("validate-gpl2-release-gate", build_job)
    def test_repository_validation_does_not_cancel_superseded_runs(self):
        validation = (ROOT / ".github/workflows/validate-repository.yml").read_text()
        header = validation.split("\njobs:\n", 1)[0]
        self.assertNotIn("\nconcurrency:\n", header)


    def test_release_runs_queue_per_channel_without_cancelling_active_builds(self):
        workflow = WORKFLOW.read_text()
        concurrency = workflow.split("\nconcurrency:\n", 1)[1].split("\njobs:\n", 1)[0]
        self.assertIn("github.workflow", concurrency)
        self.assertIn("inputs.channel == 'Main' && 'main' || 'nightly'", concurrency)
        self.assertIn("cancel-in-progress: false", concurrency)
        self.assertIn("queue: max", concurrency)

    def test_validator_splits_workflow_jobs_on_real_newlines(self):
        validator = (ROOT / ".github/workflows/validate-repository.yml").read_text()
        self.assertIn('release.split("\\n  build:\\n", 1)', validator)
        self.assertIn('release.split("\\n  release:\\n", 1)', validator)
        self.assertNotIn('release.split("\\\\n  build:\\\\n", 1)', validator)
        self.assertNotIn('release.split("\\\\n  release:\\\\n", 1)', validator)
        self.assertIn('release.split("\\n  " + job_name', validator)
        self.assertNotIn('release.split("\\\\n  " + job_name', validator)

    def test_stale_platform_build_fails_before_checkout_or_xcode_setup(self):
        workflow = WORKFLOW.read_text()
        build_job = workflow.split("\n  build:\n", 1)[1].split("\n  release:\n", 1)[0]
        guard = build_job.split("      - name: Refuse stale platform build", 1)[1].split(
            "      - uses: actions/checkout@v7", 1
        )[0]
        self.assertIn("if: needs.check-platform-build-freshness.outputs.build != 'true'", guard)
        self.assertIn("refusing to consume an Xcode runner", guard)
        self.assertIn("exit 1", guard)
        self.assertLess(guard.index("exit 1"), len(guard))

    def test_cancelled_runs_do_not_launch_or_hold_release_jobs(self):
        workflow = WORKFLOW.read_text()
        qemu = workflow.split("\n  qemu-runtime:\n", 1)[1].split(
            "\n  check-platform-build-freshness:\n", 1
        )[0]
        platform_freshness = workflow.split("\n  check-platform-build-freshness:\n", 1)[1].split(
            "\n  build:\n", 1
        )[0]
        build = workflow.split("\n  build:\n", 1)[1].split("\n  release:\n", 1)[0]
        release = workflow.split("\n  release:\n", 1)[1].split(
            "\n  enforce-no-skipped-jobs:\n", 1
        )[0]
        enforce = workflow.split("\n  enforce-no-skipped-jobs:\n", 1)[1]
        for job in (qemu, platform_freshness, build, release, enforce):
            self.assertIn("always()", job)
            self.assertIn("!cancelled()", job)

    def test_invalid_release_dispatch_fails_before_expensive_build_steps(self):
        workflow = WORKFLOW.read_text()
        qemu_workflow = (ROOT / ".github/workflows/build-qemu-runtime.yml").read_text()
        qemu_preflight = qemu_workflow.split("  validate-build-inputs:", 1)[1].split("  build-utm-runtime:", 1)[0]
        qemu = qemu_workflow.split("  build-utm-runtime:", 1)[1]
        build = workflow.split("\n  build:\n", 1)[1].split("\n  release:\n", 1)[0]
        invalid_dispatch_guard = "if: github.event_name == 'workflow_dispatch' && github.ref != 'refs/heads/main'"
        self.assertIn("name: Reject non-main manual QEMU dispatch", qemu_preflight)
        self.assertIn(invalid_dispatch_guard, qemu_preflight)
        self.assertIn("runs-on: ubuntu-latest", qemu_preflight)
        self.assertIn("needs: validate-build-inputs", qemu)
        self.assertIn("runs-on: xcode-27", qemu)
        self.assertIn("name: Reject non-main manual release dispatch", build)
        self.assertIn(invalid_dispatch_guard, build)
        self.assertLess(build.index("Reject non-main manual release dispatch"), build.index("Refuse stale platform build"))
        self.assertLess(qemu_preflight.index("Reject non-main manual QEMU dispatch"), qemu_preflight.index("Validate and normalize TCI guest targets"))

    def test_preflight_failures_do_not_allocate_expensive_qemu_or_platform_runners(self):
        workflow = WORKFLOW.read_text()
        qemu_job = workflow.split("\n  qemu-runtime:\n", 1)[1].split(
            "\n  check-platform-build-freshness:\n", 1
        )[0]
        build_job = workflow.split("\n  build:\n", 1)[1].split("\n  release:\n", 1)[0]

        for job in (qemu_job, build_job):
            self.assertIn("needs.validate-release-channel.result == 'success'", job)
            self.assertIn("needs.check-push-freshness.result == 'success'", job)

        self.assertIn(
            "needs: [validate-release-channel, check-push-freshness, qemu-runtime, check-platform-build-freshness]",
            build_job,
        )
        # A QEMU failure must still reach the QEMU-free diagnostic IPA path.
        self.assertIn("needs.qemu-runtime.result != 'success'", build_job)

    def test_failed_or_noop_reconciliation_does_not_start_xcode_jobs(self):
        workflow = WORKFLOW.read_text()
        validate_job = workflow.split("\n  validate-release-channel:\n", 1)[1].split(
            "\n  check-push-freshness:\n", 1
        )[0]
        qemu_job = workflow.split("\n  qemu-runtime:\n", 1)[1].split(
            "\n  check-platform-build-freshness:\n", 1
        )[0]
        build_job = workflow.split("\n  build:\n", 1)[1].split("\n  release:\n", 1)[0]
        reconciliation_guard = (
            "github.event_name != 'workflow_run' || "
            "(github.event.workflow_run.conclusion == 'success' && "
            "github.event.workflow_run.head_sha != github.sha)"
        )
        self.assertIn("Reject unsuccessful or no-op reconciliation trigger", validate_job)
        self.assertIn(
            "github.event.workflow_run.conclusion != 'success' || github.event.workflow_run.head_sha == github.sha",
            validate_job,
        )
        self.assertIn(reconciliation_guard, qemu_job)
        self.assertIn(reconciliation_guard, build_job)
        self.assertIn("enforce-no-skipped-jobs:", workflow)
        self.assertLess(
            workflow.index("Reject unsuccessful or no-op reconciliation trigger"),
            workflow.index("\n  qemu-runtime:\n"),
        )

    def test_qemu_artifact_is_downloaded_when_runtime_and_source_are_current(self):
        workflow = WORKFLOW.read_text()
        required_condition = (
            "if: matrix.platform == 'iOS' && needs.qemu-runtime.result == 'success' "
            "&& needs.check-platform-build-freshness.outputs.build == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha "
            "&& startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')"
        )
        self.assertIn(
            required_condition + "\n        uses: actions/download-artifact@v8",
            workflow,
        )
        self.assertIn(required_condition + "\n        shell: bash", workflow)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", workflow)

    def test_core_only_diagnostic_is_used_only_when_runtime_or_review_is_unavailable(self):
        workflow = WORKFLOW.read_text()
        fallback_condition = (
            "if: matrix.platform == 'iOS' && "
            "(needs.qemu-runtime.result != 'success' || "
            "vars.QEMU_DISTRIBUTION_REVIEW_APPROVED != 'true' || "
            "vars.QEMU_DISTRIBUTION_REVIEWED_SHA != github.sha || "
            "!startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://'))"
        )
        self.assertIn("Build and package QEMU-free diagnostic iOS IPA", workflow)
        self.assertIn(fallback_condition, workflow)
        stale_guard = workflow.split(
            "      - name: Refuse stale platform build", 1
        )[1].split("      - uses: actions/checkout@v7", 1)[0]
        self.assertIn(
            "if: needs.check-platform-build-freshness.outputs.build != 'true'",
            stale_guard,
        )
        self.assertIn("exit 1", stale_guard)
        self.assertLess(
            workflow.index("      - name: Refuse stale platform build"),
            workflow.index("      - name: Build and package QEMU-free diagnostic iOS IPA"),
        )
        diagnostic = workflow.split(
            "      - name: Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("      - name: Build and package tvOS IPA", 1)[0]
        self.assertNotIn("always()", diagnostic)
        self.assertIn(
            "(needs.qemu-runtime.result != 'success' || vars.QEMU_DISTRIBUTION_REVIEW_APPROVED != 'true' || vars.QEMU_DISTRIBUTION_REVIEWED_SHA != github.sha || !startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')) && '-CoreOnly'",
            workflow,
        )
        self.assertIn("ARCHS=arm64 archive", workflow)
        self.assertIn("bash scripts/validate-apple-package.sh build/iSteam-ios.ipa", workflow)
        full_system = workflow.split("Build and package iOS IPA", 1)[1].split(
            "Build and package QEMU-free diagnostic iOS IPA", 1
        )[0]
        diagnostic = workflow.split(
            "Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("Build and package tvOS IPA", 1)[0]
        self.assertNotIn("validate-core-only-ipa.sh", full_system)
        self.assertIn("bash scripts/validate-core-only-ipa.sh build/iSteam-ios.ipa", diagnostic)

    def test_native_bridge_and_generated_qemu_license_policy_remain_enforced(self):
        workflow = WORKFLOW.read_text()
        qemu_workflow = (ROOT / ".github/workflows/build-qemu-runtime.yml").read_text()
        package = (ROOT / "scripts/package-license-notices.sh").read_text()
        dep5 = (ROOT / ".reuse/dep5").read_text()
        bridge = (ROOT / "iSteam/QEMUNativeBridge.c").read_text()
        core_only = (ROOT / ".github/workflows/build-core-only-ios.yml").read_text()
        bridge_block = dep5.split("Files: iSteam/QEMUNativeBridge.c", 1)[1].split("\n\n", 1)[0]
        self.assertIn("License: GPL-2.0-only", bridge_block)
        self.assertNotIn("Apache-2.0 AND GPL-2.0-only", dep5)
        self.assertIn("SPDX-License-Identifier: GPL-2.0-only", bridge)
        self.assertNotIn("UTM", bridge)
        self.assertNotIn("Apache-2.0", bridge)
        self.assertIn("IPA distribution blocked", package)
        self.assertIn("gpl2_distribution_policy_compatible", qemu_workflow)
        self.assertIn("Enforce GPL-2.0-only runtime dependency policy", qemu_workflow)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", workflow + qemu_workflow)
        self.assertIn('bash scripts/package-license-notices.sh "$APP_PATH"', core_only)
        self.assertIn('bash scripts/verify-ipa-legal-notices.sh "$APP_PATH"', core_only)

    def test_qemu_binary_and_corresponding_source_artifacts_require_exact_review_approval_and_complete_inventory(self):
        qemu = (ROOT / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        workflow = WORKFLOW.read_text(encoding="utf-8")
        build_job = workflow.split("\n  build:\n", 1)[1].split("\n  release:\n", 1)[0]
        release_job = workflow.split("\n  release:\n", 1)[1].split("\n  enforce-no-skipped-jobs:\n", 1)[0]
        review_gate = (
            "if: needs.validate-build-inputs.outputs.build == 'true' "
            "&& steps.qemu-meson-inventory.outputs.complete == 'true' "
            "&& steps.upstream-source-audit.outputs.complete == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEW_APPROVED == 'true' "
            "&& vars.QEMU_DISTRIBUTION_REVIEWED_SHA == github.sha "
            "&& startsWith(vars.QEMU_DISTRIBUTION_REVIEW_REPORT_URL, 'https://')"
        )
        source_upload = qemu.split("      - name: Upload exact patched QEMU corresponding source", 1)[1].split(
            "      - name: Upload verified QEMU runtime artifact", 1
        )[0]
        runtime_upload = qemu.split("      - name: Upload verified QEMU runtime artifact", 1)[1].split(
            "      # Save after both dependency stages", 1
        )[0]
        self.assertIn(review_gate, source_upload)
        self.assertIn(review_gate, runtime_upload)
        self.assertIn("Withhold QEMU runtime and corresponding-source artifacts pending qualified distribution review", qemu)
        self.assertIn("QEMU_DISTRIBUTION_REVIEW_APPROVED", build_job)
        self.assertIn("QEMU-enabled public release is blocked until qualified distribution review is approved.", release_job)
        self.assertIn('if [ "$QEMU_DISTRIBUTION_REVIEWED_SHA" != "$GITHUB_SHA" ]; then', release_job)
        self.assertIn('case "$QEMU_DISTRIBUTION_REVIEW_REPORT_URL" in', release_job)
        self.assertLess(
            qemu.index("Enforce GPL-2.0-only runtime dependency policy"),
            qemu.index("Upload exact patched QEMU corresponding source"),
        )
        self.assertLess(
            qemu.index("Enforce complete JIT and TCI QEMU Meson source/object inventory"),
            qemu.index("Upload exact patched QEMU corresponding source"),
        )

    def test_qemu_release_requires_gpl2_policy_and_corresponding_source(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        qemu = (ROOT / ".github/workflows/build-qemu-runtime.yml").read_text()
        package = (ROOT / "scripts/package-license-notices.sh").read_text()
        legal_view = (ROOT / "iSteam/LegalNoticesViewController.swift").read_text()
        self.assertIn("gpl2_distribution_policy_compatible", qemu)
        self.assertIn("gpl2_distribution_policy_findings", qemu)
        self.assertIn("package-qemu-corresponding-source.sh", qemu)
        self.assertIn("AkatsubakiEmu-qemu-corresponding-source-", qemu)
        self.assertIn("gpl2-distribution-policy.json", package)
        self.assertIn("qemu-10.0.12-utm-patched-source.tar.gz", package)
        self.assertIn("UIActivityViewController", legal_view)
        self.assertIn("qemu-10.0.12-utm-patched-source.tar.gz", legal_view)
        self.assertIn("LicenseRef-AllRightsReserved.txt", legal_view)
        self.assertEqual(
            workflow.count('bash scripts/verify-ipa-legal-notices.sh "$APP"'),
            4,
        )
        self.assertIn("Download QEMU corresponding source archive", workflow)
        self.assertIn("Verify QEMU source archive matches the IPA copy", workflow)
        self.assertIn("build/qemu-corresponding-source/qemu-10.0.12-utm-patched-source.tar.gz", workflow)
        self.assertIn("build/qemu-corresponding-source/SOURCE-MANIFEST.txt", workflow)

    def test_gpl2_project_notices_and_exact_qemu_source_are_required_in_the_app(self):
        license_text = (ROOT / "LICENSE").read_text(encoding="utf-8")
        package = (ROOT / "scripts/package-license-notices.sh").read_text(encoding="utf-8")
        source_package = (ROOT / "scripts/package-qemu-corresponding-source.sh").read_text(encoding="utf-8")
        legal_view = (ROOT / "iSteam/LegalNoticesViewController.swift").read_text(encoding="utf-8")
        workflow = WORKFLOW.read_text(encoding="utf-8")

        self.assertIn("SPDX-License-Identifier: GPL-2.0-only", license_text)
        self.assertIn('"$ROOT/LICENSE"', package)
        self.assertIn('"$ROOT/THIRD_PARTY_NOTICES.md"', package)
        self.assertIn('cp "$ROOT/LICENSE" "$LEGAL_DIR/LICENSE"', package)
        self.assertIn('cp "$ROOT/THIRD_PARTY_NOTICES.md" "$LEGAL_DIR/THIRD_PARTY_NOTICES.md"', package)
        self.assertIn('path: "Legal/LICENSE"', legal_view)
        self.assertIn('path: "Legal/THIRD_PARTY_NOTICES.md"', legal_view)
        self.assertIn("qemu-10.0.12-utm-patched-source.tar.gz", package)
        self.assertIn('cp "$ROOT"/scripts/patch_qemu_*.py', source_package)
        self.assertIn('bash scripts/package-license-notices.sh "$APP"', workflow)
        self.assertIn('bash scripts/verify-ipa-legal-notices.sh "$APP"', workflow)

    def test_release_has_only_workflow_level_concurrency(self):
        release = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        qemu = (ROOT / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        platform = (ROOT / ".github/workflows/validate-ios-build.yml").read_text(encoding="utf-8")
        lines = release.splitlines()

        def job_section(name):
            heading = f"  {name}:"
            start = lines.index(heading)
            next_jobs = [
                index for index, line in enumerate(lines)
                if index > start and line.startswith("  ") and not line.startswith("    ")
                and not line.lstrip().startswith("#") and line.rstrip().endswith(":")
            ]
            end = min(next_jobs) if next_jobs else len(lines)
            return "\n".join(lines[start:end])

        jobs_index = lines.index("jobs:")
        workflow_header = "\n".join(lines[:jobs_index])
        self.assertIn("concurrency:", workflow_header)
        self.assertIn("queue: max", workflow_header)
        self.assertIn("cancel-in-progress: false", workflow_header)
        self.assertNotIn("concurrency:", qemu)
        self.assertNotIn("concurrency:", platform)
        for name in ("qemu-runtime", "build", "release"):
            with self.subTest(job=name):
                self.assertNotIn("concurrency:", job_section(name))
    def test_repository_validator_rejects_release_serialization(self):
        validator = (ROOT / ".github/workflows/validate-repository.yml").read_text()
        self.assertNotIn("release_group =", validator)
        self.assertIn("Release publication must not be serialized by a concurrency group.", validator)
    def test_real_build_failures_and_skipped_jobs_remain_fatal(self):
        workflow = WORKFLOW.read_text()
        self.assertIn('if [ "$result" != "success" ]; then', workflow)
        self.assertIn('if [ "$freshness" != "true" ]; then', workflow)
        self.assertIn("enforce-no-skipped-jobs:", workflow)
        self.assertIn('if job.get("result") != "success"', workflow)
        self.assertNotIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", workflow)


    def test_bot_authored_main_updates_trigger_validation_and_release_gate(self):
        release = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        validation = (ROOT / ".github/workflows/validate-repository.yml").read_text(encoding="utf-8")
        for workflow in (release, validation):
            self.assertIn('"GitHub to GitLab Push Sync"', workflow)
            self.assertIn('"Reconcile GitLab mirror history"', workflow)
            self.assertIn('"Vendor upstream sources"', workflow)
        self.assertIn("workflow_run.conclusion != 'success'", release)
        self.assertIn("workflow_run.name != 'GitHub to GitLab Push Sync'", release)
        self.assertIn('test "$(git rev-parse HEAD)" = "$GITHUB_SHA"', validation)


    def test_qemu_source_package_requires_pinned_utm_and_hash_bound_lgpl_evidence(self):
        qemu_workflow = (ROOT / ".github/workflows/build-qemu-runtime.yml").read_text(encoding="utf-8")
        package_script = (ROOT / "scripts/package-qemu-corresponding-source.sh").read_text(encoding="utf-8")
        source_manifest = (ROOT / "scripts/create_lgpl_source_manifest.py").read_text(encoding="utf-8")
        verifier = (ROOT / "scripts/verify_qemu_source_archive.py").read_text(encoding="utf-8")
        ipa_verifier = (ROOT / "scripts/verify-ipa-legal-notices.sh").read_text(encoding="utf-8")
        self.assertIn("build/qemu-license-review/license-manifest.json", qemu_workflow)
        self.assertIn("build/qemu-license-review/qemu-link-map-source-inventory.json", qemu_workflow)
        self.assertIn("build/qemu-license-review/third-party-licenses", qemu_workflow)
        self.assertIn("utm_build", package_script)
        self.assertIn("create_lgpl_source_manifest.py", package_script)
        self.assertIn("source_sha256", source_manifest)
        self.assertIn("LGPL-SOURCE-MANIFEST.json", package_script)
        self.assertIn("verify_qemu_source_archive.py", ipa_verifier)


if __name__ == "__main__":
    unittest.main()
