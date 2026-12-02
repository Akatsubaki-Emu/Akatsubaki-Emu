from pathlib import Path
import unittest

import yaml


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_PATH = ROOT / ".github" / "workflows" / "retry-unstarted-macos.yml"

EXPECTED_WORKFLOWS = {
    "Build Core-Only iOS IPA",
    "FEXCore iOS ARM64 build",
    "Build UTM iOS QEMU runtime (manual)",
    "Akatsubaki Emu Build & Release",
    "Akatsubaki Emu platform compile validation",
    "Kenran Butō AOT validation",
    "Akatsubaki Emu GitHub Actions validation",
}


class RetryUnstartedMacOSWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = WORKFLOW_PATH.read_text(encoding="utf-8")
        cls.workflow = yaml.load(cls.source, Loader=yaml.BaseLoader)

    def test_only_completed_main_workflow_runs_trigger_retry(self):
        trigger = self.workflow["on"]["workflow_run"]
        self.assertEqual(trigger["types"], ["completed"])
        self.assertEqual(trigger["branches"], ["main"])
        self.assertEqual(self.workflow["on"]["push"]["branches"], ["main"])
        self.assertEqual(self.workflow["on"]["schedule"][0]["cron"], "*/5 * * * *")
        self.assertEqual(set(trigger["workflows"]), EXPECTED_WORKFLOWS)

    def test_retry_runs_on_ubuntu_with_bounded_attempts_and_permissions(self):
        self.assertEqual(
            self.workflow["permissions"],
            {"actions": "write", "contents": "read"},
        )
        job = self.workflow["jobs"]["retry-unstarted-macos"]
        self.assertEqual(job["runs-on"], "ubuntu-latest")
        self.assertEqual(str(job["timeout-minutes"]), "10")
        self.assertEqual(self.workflow["concurrency"]["group"], "stale-macos-run-cleanup")
        self.assertEqual(str(self.workflow["concurrency"]["cancel-in-progress"]).lower(), "false")
        self.assertNotIn("if", job)
        script = job["steps"][0]["run"]
        self.assertIn("RUN_ATTEMPT: ${{ github.event.workflow_run.run_attempt || 5 }}", self.source)
        self.assertIn("if (( RUN_ATTEMPT >= 5 )); then", script)

    def test_only_unstarted_cancelled_macos_jobs_are_retried(self):
        script = self.workflow["jobs"]["retry-unstarted-macos"]["steps"][0]["run"]
        self.assertIn('.conclusion == "cancelled"', script)
        self.assertIn('((.steps // []) | length) == 0', script)
        self.assertIn('any(.labels[]?; test("^(macos|xcode)-"))', script)
        self.assertIn('actions/jobs/${job_id}/rerun', script)
        self.assertIn('RUN_SHA: ${{ github.event.workflow_run.head_sha || github.sha }}', self.source)
        self.assertIn('if [ "$RUN_SHA" != "$current_main_sha" ]; then', script)
        self.assertIn("Skipping stale workflow run", script)
        self.assertLess(script.index('if [ "$RUN_SHA"'), script.index("mapfile -t job_ids"))
        self.assertIn("actions/runs/${stale_run_id}/force-cancel", script)
        self.assertNotIn("actions/jobs/${stale_job_id}/cancel", script)
        self.assertIn("Force-cancelled stale workflow run", script)
        self.assertNotIn("rerun-failed-jobs", script)

    def test_stale_queued_and_in_progress_build_runs_are_cancelled(self):
        script = self.workflow["jobs"]["retry-unstarted-macos"]["steps"][0]["run"]
        self.assertIn("for status in queued in_progress; do", script)
        self.assertIn("actions/runs?branch=main&status=${status}&per_page=100", script)
        self.assertIn("head_sha != $current_sha", script)
        self.assertIn("actions/runs/${stale_run_id}/force-cancel", script)
        self.assertNotIn("actions/jobs/${stale_job_id}/cancel", script)
        self.assertIn("][:5][]", script)
        self.assertIn("GitHub API rate limit reached", script)

    def test_api_failures_are_retried(self):
        script = self.workflow["jobs"]["retry-unstarted-macos"]["steps"][0]["run"]
        self.assertGreaterEqual(script.count("for attempt in 1 2 3"), 2)
        self.assertIn("sleep $((attempt * 10))", script)
        self.assertIn("sleep $((attempt * 15))", script)

    def test_no_escaped_expressions_or_shell_variables(self):
        self.assertNotIn("\\${", self.source)


if __name__ == "__main__":
    unittest.main()
