from pathlib import Path
import json
import subprocess
import unittest

import yaml


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_PATH = ROOT / ".github" / "workflows" / "retry-unstarted-macos.yml"
VALIDATOR_PATH = ROOT / ".github" / "workflows" / "validate-repository.yml"
FRESHNESS_PATH = ROOT / "scripts" / "check-build-freshness.sh"


class RetryUnstartedMacOSAdditionalRegressionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = WORKFLOW_PATH.read_text(encoding="utf-8")
        cls.workflow = yaml.load(cls.source, Loader=yaml.BaseLoader)

    def retry_script(self):
        return next(
            step["run"]
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Retry cancelled hosted macOS jobs"
        )

    def test_validator_builds_retry_group_expression_without_actions_interpolation(self):
        validator = VALIDATOR_PATH.read_text(encoding="utf-8")
        expected_group = (
            "stale-macos-run-cleanup-"
            + chr(36)
            + "{{ github.event_name == 'workflow_run' && github.event.workflow_run.name || 'main-fallback' }}"
        )
        self.assertEqual(self.workflow["concurrency"]["group"], expected_group)
        self.assertIn(
            'retry_concurrency_group = "group: stale-macos-run-cleanup-" + chr(36)',
            validator,
        )
        self.assertIn(
            "github.event_name == 'workflow_run' && github.event.workflow_run.name || 'main-fallback'",
            validator,
        )

    def test_retry_workflow_has_one_copy_of_each_maintenance_step(self):
        steps = self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
        names = [step.get("name") for step in steps]
        self.assertEqual(names.count("Remove unapproved public QEMU artifacts"), 1)
        self.assertEqual(names.count("Retry cancelled hosted macOS jobs"), 1)
        self.assertEqual(names.count("Dispatch missing release for build-relevant main changes"), 1)
        self.assertNotIn("\\t' read -r artifact_id", self.source)

    def test_public_qemu_artifact_cleanup_selects_only_unapproved_payloads(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Remove unapproved public QEMU artifacts"
        )
        self.assertIn("QEMU_REVIEW_APPROVED", step["run"])
        self.assertIn("QEMU_REVIEWED_SHA", step["run"])
        self.assertIn("QEMU_REVIEW_REPORT_URL", step["run"])
        self.assertIn("gh api --method DELETE", step["run"])
        prefix = (
            'gh api --paginate "repos/${GH_REPO}/actions/artifacts?per_page=100" --jq '
            + chr(39)
        )
        suffix = chr(39) + ')"' + "; then"
        start = step["run"].index(prefix) + len(prefix)
        end = step["run"].index(suffix, start)
        jq_filter = step["run"][start:end]
        sample = {
            "artifacts": [
                {"id": 11, "name": "AkatsubakiEmu-qemu-corresponding-source-old", "workflow_run": {"head_sha": "old"}},
                {"id": 12, "name": "AkatsubakiEmu-qemu-runtime-old", "workflow_run": {"head_sha": "old"}},
                {"id": 13, "name": "AkatsubakiEmu-qemu-license-review-old", "workflow_run": {"head_sha": "old"}},
                {"id": 14, "name": "AkatsubakiEmu-iOS-nightly", "workflow_run": {"head_sha": "old"}},
                {"id": 15, "name": "AkatsubakiEmu-iOS-nightly-CoreOnly", "workflow_run": {"head_sha": "old"}},
                {"id": 16, "name": "Akatsubaki-FEXCore-iOS-arm64-27", "workflow_run": {"head_sha": "old"}},
            ]
        }
        result = subprocess.run(
            ["jq", "-r", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [
                "11\tAkatsubakiEmu-qemu-corresponding-source-old\told",
                "12\tAkatsubakiEmu-qemu-runtime-old\told",
                "14\tAkatsubakiEmu-iOS-nightly\told",
            ],
        )

    def test_stale_run_filter_matches_release_workflow_path(self):
        freshness = FRESHNESS_PATH.read_text(encoding="utf-8")
        full_scope = freshness.split('  else\n    case "$path" in', 1)[1].split("\n    esac", 1)[0]
        self.assertNotIn(".github/workflows/release.yml", full_scope)
        self.assertIn("      *)\n        build_relevant_change=true", full_scope)
        self.assertIn(
            'bash scripts/check-build-freshness.sh "$run_sha" "$scope"',
            self.retry_script(),
        )

    def test_workflow_run_events_skip_global_stale_cleanup(self):
        script = self.retry_script()
        guard = script.index('if [[ "${RUN_ID}" == "0" ]]; then')
        cleanup = script.index(
            "# Cancel only runs whose build inputs have actually been superseded."
        )
        retry_limit = script.index("if (( RUN_ATTEMPT >= 5 )); then")
        self.assertLess(guard, cleanup)
        self.assertLess(cleanup, retry_limit)

    def test_release_fallback_script_passes_bash_syntax_check(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        result = subprocess.run(
            ["bash", "-n"],
            input=step["run"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_supersede_step_force_cancels_obsolete_retry_workflows(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        self.assertIn("actions: write", self.source)
        self.assertIn("GITHUB_RUN_ID", step["run"])
        self.assertIn("actions/workflows/retry-unstarted-macos.yml/runs", step["run"])
        self.assertIn('select(.status == "queued" or .status == "pending")', step["run"])
        self.assertNotIn('select(.status != "completed")', step["run"])
        self.assertIn("for attempt in 1 2 3", step["run"])
        self.assertIn("sleep $((attempt * 10))", step["run"])
        self.assertIn("cancel_retry_run", step["run"])
        self.assertIn(
            'gh api --method POST "repos/${GH_REPO}/actions/runs/${run_id}/force-cancel"',
            step["run"],
        )
        self.assertIn("after three attempts", step["run"])

    def test_supersede_step_filters_to_older_push_and_schedule_runs(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        prefix = (
            'jq -r --argjson current_run_number "${CURRENT_RUN_NUMBER}" '
            + chr(39)
        )
        suffix = chr(39) + ' <<< "${retry_runs}"'
        start = step["run"].index(prefix) + len(prefix)
        end = step["run"].index(suffix, start)
        jq_filter = step["run"][start:end]
        sample = {
            "workflow_runs": [
                {"id": 5635, "run_number": 5635, "event": "push", "status": "in_progress"},
                {"id": 5637, "run_number": 5637, "event": "push", "status": "queued"},
                {"id": 5634, "run_number": 5634, "event": "workflow_run", "status": "in_progress"},
                {"id": 5633, "run_number": 5633, "event": "schedule", "status": "completed"},
                {"id": 5632, "run_number": 5632, "event": "schedule", "status": "queued"},
            ]
        }
        result = subprocess.run(
            ["jq", "-r", "--argjson", "current_run_number", "5636", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["5632"])

    def test_supersede_script_passes_bash_syntax_check(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        result = subprocess.run(
            ["bash", "-n"],
            input=step["run"],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
