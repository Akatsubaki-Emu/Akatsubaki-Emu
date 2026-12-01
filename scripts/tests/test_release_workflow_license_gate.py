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
            "'src/**'",
            "'iSteam/**'",
            "'scripts/**'",
            "'project.yml'",
        ):
            self.assertIn(path, push_paths)
        self.assertIn("'!scripts/tests/**'", push_paths)
        self.assertIn("'!scripts/build_fexcore_ios.sh'", push_paths)
        self.assertIn("'!scripts/build_hybrid_*_smoke_elf.py'", push_paths)
        self.assertNotIn("docs/**", push_paths)
        self.assertIn("workflow_run:", workflow)

    def test_qemu_artifact_is_only_downloaded_when_approved(self):
        workflow = WORKFLOW.read_text()
        self.assertIn(
            "if: matrix.platform == 'iOS' && vars.QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED == 'true' "
            "&& needs.check-platform-build-freshness.outputs.build == 'true'\n"
            "        uses: actions/download-artifact@v8",
            workflow,
        )
        self.assertIn(
            "if: matrix.platform == 'iOS' && vars.QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED == 'true' "
            "&& needs.check-platform-build-freshness.outputs.build == 'true'\n"
            "        shell: bash",
            workflow,
        )

    def test_unapproved_build_produces_separately_named_core_only_ipa(self):
        workflow = WORKFLOW.read_text()
        self.assertIn("Build and package QEMU-free diagnostic iOS IPA", workflow)
        self.assertIn(
            "if: matrix.platform == 'iOS' && (vars.QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED != 'true' || needs.check-platform-build-freshness.outputs.build != 'true')",
            workflow,
        )
        self.assertIn('ARCHS=arm64 archive', workflow)
        self.assertIn("scripts/validate-apple-package.sh build/iSteam-ios.ipa", workflow)
        full_system = workflow.split("Build and package iOS IPA", 1)[1].split(
            "Build and package QEMU-free diagnostic iOS IPA", 1
        )[0]
        diagnostic = workflow.split(
            "Build and package QEMU-free diagnostic iOS IPA", 1
        )[1].split("Build and package tvOS IPA", 1)[0]
        self.assertNotIn("validate-core-only-ipa.sh", full_system)
        self.assertIn(
            "bash scripts/validate-core-only-ipa.sh build/iSteam-ios.ipa",
            diagnostic,
        )

        self.assertIn(
            "(vars.QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED != 'true' || needs.check-platform-build-freshness.outputs.build != 'true') && '-CoreOnly'",
            workflow,
        )
        self.assertIn("AkatsubakiEmu-qemu-runtime-ios-arm64", workflow)

    def test_closed_license_gate_is_a_publication_hold_not_a_build_failure(self):
        workflow = WORKFLOW.read_text()
        self.assertIn("id: preflight", workflow)
        self.assertIn('echo "publish=false" >> "$GITHUB_OUTPUT"', workflow)
        self.assertIn(
            'echo "::notice::QEMU-free diagnostic iOS IPA built successfully.',
            workflow,
        )
        self.assertIn("echo \"publish=true\" >> \"$GITHUB_OUTPUT\"", workflow)
        self.assertIn(
            "if: steps.preflight.outputs.publish == 'true'",
            workflow,
        )
        self.assertNotIn(
            'echo "::error::QEMU GPL compatibility review is not approved',
            workflow,
        )

    def test_build_and_release_workflows_have_no_concurrency_group(self):
        for relative_path in (
            ".github/workflows/release.yml",
            ".github/workflows/build-qemu-runtime.yml",
            ".github/workflows/validate-ios-build.yml",
        ):
            workflow = (ROOT / relative_path).read_text()
            self.assertNotIn("concurrency:", workflow, relative_path)

    def test_real_build_failures_and_skipped_jobs_remain_fatal(self):
        workflow = WORKFLOW.read_text()
        self.assertIn('if [ "$result" != "success" ]; then', workflow)
        self.assertIn('if [ "$freshness" != "true" ]; then', workflow)
        self.assertIn("enforce-no-skipped-jobs:", workflow)
        self.assertIn('if job.get("result") != "success"', workflow)
        self.assertIn("QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED", workflow)


if __name__ == "__main__":
    unittest.main()
