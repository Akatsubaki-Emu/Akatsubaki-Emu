from pathlib import Path
import json
import subprocess
import unittest

import yaml


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_PATH = ROOT / ".github" / "workflows" / "retry-unstarted-macos.yml"
RELEASE_WORKFLOW_PATH = ROOT / ".github" / "workflows" / "release.yml"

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
        cls.release_source = RELEASE_WORKFLOW_PATH.read_text(encoding="utf-8")
        cls.release_workflow = yaml.load(cls.release_source, Loader=yaml.BaseLoader)

    def test_only_completed_main_workflow_runs_trigger_retry(self):
        trigger = self.workflow["on"]["workflow_run"]
        self.assertEqual(trigger["types"], ["completed"])
        self.assertEqual(trigger["branches"], ["main"])
        self.assertEqual(self.workflow["on"]["push"]["branches"], ["main"])
        self.assertEqual(self.workflow["on"]["schedule"][0]["cron"], "*/5 * * * *")
        self.assertEqual(set(trigger["workflows"]), EXPECTED_WORKFLOWS)

    def retry_script(self):
        return next(
            step["run"]
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Retry cancelled hosted macOS jobs"
        )

    def test_supersede_step_preserves_workflow_run_retry_events(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        self.assertIn("select(.event == $current_event)", step["run"])
        self.assertIn("CURRENT_EVENT: ${{ github.event_name }}", self.source)
        self.assertNotIn('select(.event == "push" or .event == "schedule")', step["run"])
        self.assertNotIn('select(.event == "workflow_run")', step["run"])
        self.assertIn("Force-cancelling older retry-maintenance run", step["run"])
        self.assertIn("GITHUB_RUN_NUMBER", step["run"])
        self.assertIn("run_number < $current_run_number", step["run"])
        self.assertEqual(step.get("if"), "github.event_name == 'push' || github.event_name == 'schedule'")

    def test_public_artifact_cleanup_runs_only_on_maintenance_events(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Remove unapproved public QEMU artifacts"
        )
        self.assertEqual(
            step.get("if"),
            "github.ref == 'refs/heads/main' && (github.event_name == 'push' || github.event_name == 'schedule')",
        )

    def test_retry_runs_on_ubuntu_with_bounded_attempts_and_permissions(self):
        self.assertEqual(
            self.workflow["permissions"],
            {"actions": "write", "contents": "read"},
        )
        job = self.workflow["jobs"]["retry-unstarted-macos"]
        self.assertEqual(job["runs-on"], "ubuntu-latest")
        self.assertEqual(str(job["timeout-minutes"]), "70")
        self.assertEqual(
            self.workflow["concurrency"]["group"],
            "stale-macos-run-cleanup-${{ (github.event_name == 'push' || github.event_name == 'schedule') && 'main-fallback' || github.event.workflow_run.name }}",
        )
        self.assertEqual(str(self.workflow["concurrency"]["cancel-in-progress"]).lower(), "false")
        self.assertEqual(self.workflow["concurrency"]["queue"], "max")
        self.assertNotIn("if", job)
        self.assertEqual(job["steps"][0]["uses"], "actions/checkout@v7")
        self.assertEqual(str(job["steps"][0]["with"]["fetch-depth"]), "1")
        script = self.retry_script()
        self.assertIn("RUN_ATTEMPT: ${{ github.event.workflow_run.run_attempt || 5 }}", self.source)
        self.assertIn("RUN_NAME: ${{ github.event.workflow_run.name == 'Akatsubaki Emu Build & Release' && github.event.workflow_run.display_title || github.event.workflow_run.name || '' }}", self.source)
        self.assertIn("if (( RUN_ATTEMPT >= 5 )); then", script)


    def test_cancelled_nightly_duplicates_are_not_retried_when_current_release_exists(self):
        script = self.retry_script()
        self.assertIn(
            'if [[ "${RUN_NAME,,}" == "akatsubaki emu nightly build & release" ]]; then',
            script,
        )
        self.assertIn("A completed/current Nightly release must not be retried after fallback cancellation.", script)
        self.assertIn("actions/workflows/release.yml/runs?branch=main&per_page=100", script)
        self.assertIn("candidate_id candidate_sha candidate_name", script)
        self.assertIn('select((.id | tostring) != $run_id)', script)
        self.assertIn('.status == "queued" or .status == "pending" or .status == "in_progress"', script)
        self.assertIn('.status == "completed" and .conclusion == "success"', script)
        self.assertIn('run_is_current "${candidate_sha}" "${candidate_name}"', script)
        self.assertIn("Skipping retry for cancelled Nightly release run", script)

    def test_cancelled_started_and_unstarted_macos_jobs_are_retried(self):
        script = self.retry_script()
        self.assertIn('.conclusion == "cancelled"', script)
        self.assertNotIn('((.steps // []) | length) == 0', script)
        self.assertIn('any(.labels[]?; test("^(macos|xcode)-"))', script)
        self.assertIn('actions/jobs/${job_id}/rerun', script)
        self.assertIn("completed sibling jobs remain untouched", script)
        self.assertNotIn("rerun-failed-jobs", script)

    def test_qemu_dependency_cache_preserves_completed_and_partial_work(self):
        qemu = (ROOT / ".github" / "workflows" / "build-qemu-runtime.yml").read_text(encoding="utf-8")
        script = self.retry_script()
        self.assertIn("uses: actions/cache/restore@v6", qemu)
        self.assertIn("uses: actions/cache/save@v6", qemu)
        self.assertIn("utm-ios-arm64-deps-v16-", qemu)
        self.assertIn("github.run_id", qemu)
        self.assertIn("github.run_attempt", qemu)

        for path in (
            "UTM/build-iOS-arm64",
            "UTM/sysroot-iOS-arm64",
            "UTM/build-iOS-TCI-arm64",
            "UTM/sysroot-iOS-TCI-arm64",
        ):
            self.assertIn(path, qemu)
        self.assertIn("build-iOS-arm64/BUILD_SUCCESS", qemu)
        self.assertIn("build-iOS-TCI-arm64/BUILD_SUCCESS", qemu)
        self.assertIn("utm-ios-arm64-deps-v15-", qemu)
        self.assertIn('RUN_SHA: ${{ github.event.workflow_run.head_sha || github.sha }}', self.source)
        self.assertIn("RUN_NAME: ${{ github.event.workflow_run.name == 'Akatsubaki Emu Build & Release' && github.event.workflow_run.display_title || github.event.workflow_run.name || '' }}", self.source)
        self.assertIn('run_is_current "$RUN_SHA" "$RUN_NAME"', script)
        self.assertIn("Skipping stale workflow run", script)
        self.assertLess(script.index('if run_is_current "$RUN_SHA"'), script.index("mapfile -t job_ids"))
        self.assertIn('cancel_run_with_retry "$stale_run_id" "force-cancel"', script)
        self.assertNotIn("actions/jobs/${stale_job_id}/cancel", script)
        self.assertIn("Force-cancelled stale queued workflow run", script)
        self.assertIn("Force-cancelled stale workflow run", script)
        self.assertNotIn("rerun-failed-jobs", script)

    def test_stale_queued_and_in_progress_build_runs_are_cancelled(self):
        script = self.retry_script()
        self.assertIn("for status in queued pending in_progress; do", script)
        self.assertIn('if [[ "$status" == "queued" || "$status" == "pending" ]]; then', script)
        self.assertEqual(
            self.source.count('.status == "queued" or .status == "pending" or .status == "in_progress"'),
            3,
        )
        self.assertIn("actions/runs?branch=main&status=${status}&per_page=100", script)
        self.assertIn("head_sha != $current_sha", script)
        self.assertIn("| [.id, .head_sha, .name] | @tsv", script)
        self.assertIn('run_is_current "$stale_run_sha" "$stale_run_name"', script)
        self.assertIn('cancel_run_with_retry "$stale_run_id" "force-cancel"', script)
        self.assertNotIn("actions/jobs/${stale_job_id}/cancel", script)
        self.assertIn("][:5][]", script)
        self.assertIn("GitHub API rate limit reached", script)
        self.assertLess(script.index('if run_is_current "$stale_run_sha"'), script.index('cancel_run_with_retry "$stale_run_id" "force-cancel"'))

    def test_qemu_dependency_cache_saves_partial_state_when_cancelled(self):
        qemu = (ROOT / ".github" / "workflows" / "build-qemu-runtime.yml").read_text(encoding="utf-8")
        workflow = yaml.load(qemu, Loader=yaml.BaseLoader)
        steps = workflow["jobs"]["build-utm-runtime"]["steps"]
        restore = next(step for step in steps if step.get("uses") == "actions/cache/restore@v6")
        save = next(step for step in steps if step.get("uses") == "actions/cache/save@v6")

        self.assertEqual(restore["id"], "utm-dependency-cache")
        self.assertEqual(restore["with"]["key"], save["with"]["key"])
        self.assertIn("utm-ios-arm64-deps-v17-", restore["with"]["key"])
        self.assertIn("github.run_id", restore["with"]["key"])
        self.assertIn("github.run_attempt", restore["with"]["key"])
        self.assertIn("restore-keys", restore["with"])
        self.assertIn("utm-ios-arm64-deps-v16-", restore["with"]["restore-keys"])
        self.assertIn("utm-ios-arm64-deps-v15-", restore["with"]["restore-keys"])
        self.assertIn("UTM/UTMBuild-derived-data", qemu)
        self.assertIn("UTM/UTMBuildTCI-derived-data", qemu)
        self.assertIn("always()", save["if"])
        self.assertIn("steps.utm-dependency-cache-prepare.outputs.ready == 'true'", save["if"])
        self.assertIn("github.run_attempt > 1", restore["if"])
        self.assertNotIn("inputs.rebuild_dependencies", save["if"])
        app_restore = next(step for step in steps if step.get("id") == "utm-xcode-derived-data-cache")
        self.assertIn("github.run_attempt > 1", app_restore["if"])
        jit_index = next(i for i, step in enumerate(steps) if step.get("name") == "Build UTM dependencies for physical iOS arm64")
        tci_index = next(i for i, step in enumerate(steps) if step.get("name") == "Build UTM TCI dependencies for physical iOS arm64")
        self.assertGreater(steps.index(save), max(jit_index, tci_index))


    def test_stale_in_progress_runs_get_a_checkpoint_grace_period(self):
        script = self.retry_script()
        self.assertIn('if [[ "$status" == "queued" || "$status" == "pending" ]]; then', script)
        self.assertIn('cancel_run_with_retry "$stale_run_id" "cancel"', script)
        self.assertIn('cancel_run_with_retry "$stale_run_id" "force-cancel"', script)
        self.assertIn("CANCEL_GRACE_ATTEMPTS=180", script)
        self.assertIn("CANCEL_GRACE_INTERVAL_SECONDS=10", script)
        self.assertIn("waiting for always() cache checkpoints", script)
        self.assertIn("graceful-cancel window", script)
        self.assertLess(
            script.index('cancel_run_with_retry "$stale_run_id" "cancel"'),
            script.rindex('cancel_run_with_retry "$stale_run_id" "force-cancel"'),
        )


    def test_stale_in_progress_runs_wait_for_active_qemu_cache_restores(self):
        script = self.retry_script()
        self.assertIn("CACHE_RESTORE_GRACE_ATTEMPTS=180", script)
        self.assertIn("Cache UTM dependency build and sysroot", script)
        self.assertIn("Restore UTM app Xcode DerivedData", script)
        self.assertIn("Waiting for QEMU dependency/DerivedData cache restore", script)
        self.assertLess(
            script.index("CACHE_RESTORE_GRACE_ATTEMPTS=180"),
            script.index('cancel_run_with_retry "$stale_run_id" "cancel"'),
        )


    def test_retry_workflow_labels_describe_started_and_unstarted_jobs(self):
        self.assertEqual(self.workflow["name"], "Retry cancelled hosted macOS jobs")
        run_step = next(
            step
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Retry cancelled hosted macOS jobs"
        )
        self.assertEqual(run_step["name"], "Retry cancelled hosted macOS jobs")
        self.assertNotIn("before their first step", self.source)
        self.assertIn("No hosted macOS jobs were cancelled.", self.retry_script())

    def test_retry_script_passes_bash_syntax_check(self):
        result = subprocess.run(
            ["bash", "-n"],
            input=self.retry_script(),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_build_workflows_use_their_own_freshness_scope(self):
        script = self.retry_script()
        self.assertIn('"Build Core-Only iOS IPA")', script)
        self.assertIn("printf 'core-only\\n'", script)
        self.assertIn('"FEXCore iOS ARM64 build")', script)
        self.assertIn("printf 'fexcore\\n'", script)
        self.assertIn('"Akatsubaki Emu platform compile validation")', script)
        self.assertIn("printf 'platform\\n'", script)
        self.assertIn('"Kenran Butō AOT validation")', script)
        self.assertIn("printf 'aot\\n'", script)
        self.assertIn('"Akatsubaki Emu GitHub Actions validation")', script)
        self.assertIn("printf 'validation\\n'", script)
        self.assertIn('"Akatsubaki Emu Build & Release"|"Akatsubaki Emu Nightly Build & Release"|"Akatsubaki Emu Main Build & Release"', script)
        self.assertIn("printf 'full\\n'", script)
        self.assertIn('bash scripts/check-build-freshness.sh "$run_sha" "$scope"', script)
        self.assertIn("Keeping stale-head workflow run", script)

    def test_api_failures_are_retried(self):
        script = self.retry_script()
        supersede_script = next(
            step["run"]
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        dispatch_script = next(
            step["run"]
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        self.assertGreaterEqual(script.count("for attempt in 1 2 3"), 2)
        self.assertGreaterEqual(script.count("for cancel_attempt in 1 2 3"), 1)
        self.assertGreaterEqual(supersede_script.count("for cancel_attempt in 1 2 3"), 1)
        self.assertGreaterEqual(dispatch_script.count("for cancel_attempt in 1 2 3"), 1)
        self.assertIn("sleep $((attempt * 10))", script)
        self.assertIn("sleep $((attempt * 15))", script)
        self.assertIn("Unable to force-cancel older retry-maintenance run", supersede_script)
        self.assertIn("Unable to cancel duplicate release run", dispatch_script)

    def test_no_escaped_expressions_or_shell_variables(self):
        self.assertNotIn("\\${", self.source)


    def test_release_fallback_dispatches_when_no_viable_active_or_successful_run_remains(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        script = step["run"]
        self.assertIn("always()", step["if"])
        self.assertIn("github.event_name == 'push'", step["if"])
        self.assertIn("github.event_name == 'schedule'", step["if"])
        self.assertIn("actions: write", self.source)
        self.assertIn("actions/workflows/release.yml/runs?branch=main&per_page=100", script)
        self.assertIn("completed_success_sha", script)
        self.assertIn('select(.status == "completed" and .conclusion == "success")', script)
        self.assertIn('completed_success_freshness="$(bash scripts/check-build-freshness.sh "${completed_success_sha}" full 2>/dev/null)"', script)
        self.assertIn('if [[ "${completed_success_freshness}" == "true" ]]; then', script)
        self.assertIn('bash scripts/check-build-freshness.sh "${run_sha}" full 2>/dev/null', script)
        self.assertIn('if [[ "${freshness_value}" != "true" ]]; then', script)
        self.assertIn('gh api "repos/${GH_REPO}/actions/runs/${run_id}/jobs?per_page=100"', script)
        self.assertIn('select(.name == "qemu-runtime / build-utm-runtime")', script)
        self.assertIn(
            'if [[ "${qemu_job_status}" == "completed" && "${qemu_job_conclusion}" != "success" ]]; then',
            script,
        )
        self.assertIn("active_release_candidates_json", script)
        self.assertIn("macos_active", script)
        self.assertIn("No active build-current release run remains; dispatching a fresh Nightly build", script)
        self.assertIn("Keeping preferred release run", script)
        self.assertIn("Cancelling duplicate release run", script)
        self.assertIn("active_run_unknown", script)
        missing_job_guard = script.split('if [[ "${qemu_job_status}" == "missing" ]]; then', 1)[1].split("\n            macos_active=false", 1)[0]
        queued_candidate, unknown_guard = missing_job_guard.split("else", 1)
        self.assertIn('if [[ "${run_status}" == "queued" || "${run_status}" == "pending" ]]; then', queued_candidate)
        self.assertIn("Treating ${run_status} release run ${run_id} without job records as a workflow-level queue candidate.", queued_candidate)
        self.assertNotIn("active_run_unknown=true", queued_candidate)
        self.assertIn("active_run_unknown=true", unknown_guard)
        self.assertIn("cancel_release_run", script)
        self.assertNotIn("current_run_ids=", script)
        self.assertNotIn("latest_release_sha=", script)
        self.assertIn("gh workflow run release.yml --ref main -f channel=Nightly", script)


    def test_release_run_name_exposes_channel_for_retry_coalescing(self):
        self.assertEqual(
            self.release_workflow["run-name"],
            "Akatsubaki Emu ${{ github.event_name == 'workflow_dispatch' && inputs.channel || 'Nightly' }} Build & Release",
        )

    def test_nightly_fallback_excludes_manual_main_release_runs(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        script = step["run"]
        start = script.index(".workflow_runs |= map(select(")
        end = script.index("' <<< \"${runs_json}\")", start)
        jq_filter = script[start:end]
        sample = {
            "workflow_runs": [
                {"id": 11, "event": "workflow_dispatch", "display_title": "Akatsubaki Emu Main Build & Release"},
                {"id": 12, "event": "workflow_dispatch", "display_title": "Akatsubaki Emu Nightly Build & Release"},
                {"id": 13, "event": "push", "display_title": "docs update"},
            ]
        }
        result = subprocess.run(
            ["jq", "-c", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        filtered = json.loads(result.stdout)
        self.assertEqual([run["id"] for run in filtered["workflow_runs"]], [12, 13])

    def test_active_release_selection_preserves_in_progress_qemu_before_queued_current_sha(self):
        script = next(
            item["run"]
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        prefix = 'jq -r --arg current_main_sha "${current_main_sha}" \''
        suffix = '\' <<< "${active_release_candidates_json}"'
        start = script.index(prefix) + len(prefix)
        end = script.index(suffix, start)
        jq_filter = script[start:end]
        sample = [
            {
                "id": 1540,
                "head_sha": "older",
                "status": "queued",
                "created_at": "2026-12-11T19:00:00Z",
                "qemu_status": "queued",
                "macos_active": False,
            },
            {
                "id": 1542,
                "head_sha": "older",
                "status": "in_progress",
                "created_at": "2026-12-11T19:05:00Z",
                "qemu_status": "queued",
                "macos_active": False,
            },
            {
                "id": 1541,
                "head_sha": "current-main",
                "status": "queued",
                "created_at": "2026-12-11T19:02:00Z",
                "qemu_status": "queued",
                "macos_active": False,
            },
            {
                "id": 1543,
                "head_sha": "older",
                "status": "in_progress",
                "created_at": "2026-12-11T19:01:00Z",
                "qemu_status": "in_progress",
                "macos_active": True,
            },
            {
                "id": 1544,
                "head_sha": "current-main",
                "status": "pending",
                "created_at": "2026-12-11T19:06:00Z",
                "qemu_status": "missing",
                "macos_active": False,
            },
            {
                "id": 1545,
                "head_sha": "older",
                "status": "pending",
                "created_at": "2026-12-11T19:07:00Z",
                "qemu_status": "missing",
                "macos_active": False,
            },
        ]
        self.assertIn('other_jobs_active="$(jq', script)
        self.assertIn('if [[ "${qemu_job_status}" == "in_progress" ]] || { [[ "${qemu_job_status}" == "completed" && "${qemu_job_conclusion}" == "success" ]] && (( other_jobs_active > 0 )); }; then', script)
        self.assertIn('(if .qemu_status == "queued" then 0 else 1 end)', jq_filter)
        self.assertIn('if [[ "${qemu_job_status}" == "missing" ]]; then', script)
        self.assertIn('if [[ "${run_status}" == "queued" || "${run_status}" == "pending" ]]; then', script)
        self.assertIn("without job records as a workflow-level queue candidate", script)
        result = subprocess.run(
            ["jq", "-r", "--arg", "current_main_sha", "current-main", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [
                "1543 older in_progress in_progress true",
                "1541 current-main queued queued false",
                "1542 older in_progress queued false",
                "1540 older queued queued false",
                "1544 current-main pending missing false",
                "1545 older pending missing false",
            ],
        )



    def test_release_fallback_rechecks_push_run_visibility_before_dispatch(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        script = step["run"]
        self.assertIn("for visibility_attempt in 1 2 3; do", script)
        self.assertIn("current_sha_release_count", script)
        self.assertIn("No current main release run is visible", script)
        self.assertIn("sleep $((visibility_attempt * 10))", script)
        self.assertIn('gh api "repos/${GH_REPO}/commits/main" --jq .sha', script)
        self.assertIn('gh api "repos/${GH_REPO}/actions/workflows/release.yml/runs?branch=main&per_page=100"', script)
        self.assertIn("Unable to check current release visibility; skipping fallback dispatch to avoid duplicate work.", script)
        self.assertLess(
            script.index("for visibility_attempt in 1 2 3; do"),
            script.index("No active build-current release run remains; dispatching a fresh Nightly build"),
        )

from pathlib import Path
import json
import subprocess
import unittest

import yaml


ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_PATH = ROOT / ".github" / "workflows" / "retry-unstarted-macos.yml"
RELEASE_WORKFLOW_PATH = ROOT / ".github" / "workflows" / "release.yml"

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
        cls.release_source = RELEASE_WORKFLOW_PATH.read_text(encoding="utf-8")
        cls.release_workflow = yaml.load(cls.release_source, Loader=yaml.BaseLoader)

    def test_only_completed_main_workflow_runs_trigger_retry(self):
        trigger = self.workflow["on"]["workflow_run"]
        self.assertEqual(trigger["types"], ["completed"])
        self.assertEqual(trigger["branches"], ["main"])
        self.assertEqual(self.workflow["on"]["push"]["branches"], ["main"])
        self.assertEqual(self.workflow["on"]["schedule"][0]["cron"], "*/5 * * * *")
        self.assertEqual(set(trigger["workflows"]), EXPECTED_WORKFLOWS)

    def retry_script(self):
        return next(
            step["run"]
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Retry cancelled hosted macOS jobs"
        )

    def test_supersede_step_preserves_workflow_run_retry_events(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        self.assertIn("select(.event == $current_event)", step["run"])
        self.assertIn("CURRENT_EVENT: ${{ github.event_name }}", self.source)
        self.assertNotIn('select(.event == "push" or .event == "schedule")', step["run"])
        self.assertNotIn('select(.event == "workflow_run")', step["run"])
        self.assertIn("Force-cancelling older retry-maintenance run", step["run"])
        self.assertIn("GITHUB_RUN_NUMBER", step["run"])
        self.assertIn("run_number < $current_run_number", step["run"])
        self.assertEqual(step.get("if"), "github.event_name == 'push' || github.event_name == 'schedule'")

    def test_public_artifact_cleanup_runs_only_on_maintenance_events(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Remove unapproved public QEMU artifacts"
        )
        self.assertEqual(
            step.get("if"),
            "github.ref == 'refs/heads/main' && (github.event_name == 'push' || github.event_name == 'schedule')",
        )

    def test_retry_runs_on_ubuntu_with_bounded_attempts_and_permissions(self):
        self.assertEqual(
            self.workflow["permissions"],
            {"actions": "write", "contents": "read"},
        )
        job = self.workflow["jobs"]["retry-unstarted-macos"]
        self.assertEqual(job["runs-on"], "ubuntu-latest")
        self.assertEqual(str(job["timeout-minutes"]), "70")
        self.assertEqual(
            self.workflow["concurrency"]["group"],
            "stale-macos-run-cleanup-${{ (github.event_name == 'push' || github.event_name == 'schedule') && 'main-fallback' || github.event.workflow_run.name }}",
        )
        self.assertEqual(str(self.workflow["concurrency"]["cancel-in-progress"]).lower(), "false")
        self.assertEqual(self.workflow["concurrency"]["queue"], "max")
        self.assertNotIn("if", job)
        self.assertEqual(job["steps"][0]["uses"], "actions/checkout@v7")
        self.assertEqual(str(job["steps"][0]["with"]["fetch-depth"]), "1")
        script = self.retry_script()
        self.assertIn("RUN_ATTEMPT: ${{ github.event.workflow_run.run_attempt || 5 }}", self.source)
        self.assertIn("RUN_NAME: ${{ github.event.workflow_run.name == 'Akatsubaki Emu Build & Release' && github.event.workflow_run.display_title || github.event.workflow_run.name || '' }}", self.source)
        self.assertIn("if (( RUN_ATTEMPT >= 5 )); then", script)


    def test_cancelled_nightly_duplicates_are_not_retried_when_current_release_exists(self):
        script = self.retry_script()
        self.assertIn(
            'if [[ "${RUN_NAME,,}" == "akatsubaki emu nightly build & release" ]]; then',
            script,
        )
        self.assertIn("A completed/current Nightly release must not be retried after fallback cancellation.", script)
        self.assertIn("actions/workflows/release.yml/runs?branch=main&per_page=100", script)
        self.assertIn("candidate_id candidate_sha candidate_name", script)
        self.assertIn('select((.id | tostring) != $run_id)', script)
        self.assertIn('.status == "queued" or .status == "pending" or .status == "in_progress"', script)
        self.assertIn('.status == "completed" and .conclusion == "success"', script)
        self.assertIn('run_is_current "${candidate_sha}" "${candidate_name}"', script)
        self.assertIn("Skipping retry for cancelled Nightly release run", script)

    def test_cancelled_started_and_unstarted_macos_jobs_are_retried(self):
        script = self.retry_script()
        self.assertIn('.conclusion == "cancelled"', script)
        self.assertNotIn('((.steps // []) | length) == 0', script)
        self.assertIn('any(.labels[]?; test("^(macos|xcode)-"))', script)
        self.assertIn('actions/jobs/${job_id}/rerun', script)
        self.assertIn("completed sibling jobs remain untouched", script)
        self.assertNotIn("rerun-failed-jobs", script)

    def test_qemu_dependency_cache_preserves_completed_and_partial_work(self):
        qemu = (ROOT / ".github" / "workflows" / "build-qemu-runtime.yml").read_text(encoding="utf-8")
        script = self.retry_script()
        self.assertIn("uses: actions/cache/restore@v6", qemu)
        self.assertIn("uses: actions/cache/save@v6", qemu)
        self.assertIn("utm-ios-arm64-deps-v16-", qemu)
        self.assertIn("github.run_id", qemu)
        self.assertIn("github.run_attempt", qemu)

        for path in (
            "UTM/build-iOS-arm64",
            "UTM/sysroot-iOS-arm64",
            "UTM/build-iOS-TCI-arm64",
            "UTM/sysroot-iOS-TCI-arm64",
        ):
            self.assertIn(path, qemu)
        self.assertIn("build-iOS-arm64/BUILD_SUCCESS", qemu)
        self.assertIn("build-iOS-TCI-arm64/BUILD_SUCCESS", qemu)
        self.assertIn("utm-ios-arm64-deps-v15-", qemu)
        self.assertIn('RUN_SHA: ${{ github.event.workflow_run.head_sha || github.sha }}', self.source)
        self.assertIn("RUN_NAME: ${{ github.event.workflow_run.name == 'Akatsubaki Emu Build & Release' && github.event.workflow_run.display_title || github.event.workflow_run.name || '' }}", self.source)
        self.assertIn('run_is_current "$RUN_SHA" "$RUN_NAME"', script)
        self.assertIn("Skipping stale workflow run", script)
        self.assertLess(script.index('if run_is_current "$RUN_SHA"'), script.index("mapfile -t job_ids"))
        self.assertIn('cancel_run_with_retry "$stale_run_id" "force-cancel"', script)
        self.assertNotIn("actions/jobs/${stale_job_id}/cancel", script)
        self.assertIn("Force-cancelled stale queued workflow run", script)
        self.assertIn("Force-cancelled stale workflow run", script)
        self.assertNotIn("rerun-failed-jobs", script)

    def test_stale_queued_and_in_progress_build_runs_are_cancelled(self):
        script = self.retry_script()
        self.assertIn("for status in queued pending in_progress; do", script)
        self.assertIn('if [[ "$status" == "queued" || "$status" == "pending" ]]; then', script)
        self.assertEqual(
            self.source.count('.status == "queued" or .status == "pending" or .status == "in_progress"'),
            3,
        )
        self.assertIn("actions/runs?branch=main&status=${status}&per_page=100", script)
        self.assertIn("head_sha != $current_sha", script)
        self.assertIn("| [.id, .head_sha, .name] | @tsv", script)
        self.assertIn('run_is_current "$stale_run_sha" "$stale_run_name"', script)
        self.assertIn('cancel_run_with_retry "$stale_run_id" "force-cancel"', script)
        self.assertNotIn("actions/jobs/${stale_job_id}/cancel", script)
        self.assertIn("][:5][]", script)
        self.assertIn("GitHub API rate limit reached", script)
        self.assertLess(script.index('if run_is_current "$stale_run_sha"'), script.index('cancel_run_with_retry "$stale_run_id" "force-cancel"'))

    def test_qemu_dependency_cache_saves_partial_state_when_cancelled(self):
        qemu = (ROOT / ".github" / "workflows" / "build-qemu-runtime.yml").read_text(encoding="utf-8")
        workflow = yaml.load(qemu, Loader=yaml.BaseLoader)
        steps = workflow["jobs"]["build-utm-runtime"]["steps"]
        restore = next(step for step in steps if step.get("uses") == "actions/cache/restore@v6")
        save = next(step for step in steps if step.get("uses") == "actions/cache/save@v6")

        self.assertEqual(restore["id"], "utm-dependency-cache")
        self.assertEqual(restore["with"]["key"], save["with"]["key"])
        self.assertIn("utm-ios-arm64-deps-v17-", restore["with"]["key"])
        self.assertIn("github.run_id", restore["with"]["key"])
        self.assertIn("github.run_attempt", restore["with"]["key"])
        self.assertIn("restore-keys", restore["with"])
        self.assertIn("utm-ios-arm64-deps-v16-", restore["with"]["restore-keys"])
        self.assertIn("utm-ios-arm64-deps-v15-", restore["with"]["restore-keys"])
        self.assertIn("UTM/UTMBuild-derived-data", qemu)
        self.assertIn("UTM/UTMBuildTCI-derived-data", qemu)
        self.assertIn("always()", save["if"])
        self.assertIn("steps.utm-dependency-cache-prepare.outputs.ready == 'true'", save["if"])
        self.assertIn("github.run_attempt > 1", restore["if"])
        self.assertNotIn("inputs.rebuild_dependencies", save["if"])
        app_restore = next(step for step in steps if step.get("id") == "utm-xcode-derived-data-cache")
        self.assertIn("github.run_attempt > 1", app_restore["if"])
        jit_index = next(i for i, step in enumerate(steps) if step.get("name") == "Build UTM dependencies for physical iOS arm64")
        tci_index = next(i for i, step in enumerate(steps) if step.get("name") == "Build UTM TCI dependencies for physical iOS arm64")
        self.assertGreater(steps.index(save), max(jit_index, tci_index))


    def test_stale_in_progress_runs_get_a_checkpoint_grace_period(self):
        script = self.retry_script()
        self.assertIn('if [[ "$status" == "queued" || "$status" == "pending" ]]; then', script)
        self.assertIn('cancel_run_with_retry "$stale_run_id" "cancel"', script)
        self.assertIn('cancel_run_with_retry "$stale_run_id" "force-cancel"', script)
        self.assertIn("CANCEL_GRACE_ATTEMPTS=180", script)
        self.assertIn("CANCEL_GRACE_INTERVAL_SECONDS=10", script)
        self.assertIn("waiting for always() cache checkpoints", script)
        self.assertIn("graceful-cancel window", script)
        self.assertLess(
            script.index('cancel_run_with_retry "$stale_run_id" "cancel"'),
            script.rindex('cancel_run_with_retry "$stale_run_id" "force-cancel"'),
        )


    def test_stale_in_progress_runs_wait_for_active_qemu_cache_restores(self):
        script = self.retry_script()
        self.assertIn("CACHE_RESTORE_GRACE_ATTEMPTS=180", script)
        self.assertIn("Cache UTM dependency build and sysroot", script)
        self.assertIn("Restore UTM app Xcode DerivedData", script)
        self.assertIn("Waiting for QEMU dependency/DerivedData cache restore", script)
        self.assertLess(
            script.index("CACHE_RESTORE_GRACE_ATTEMPTS=180"),
            script.index('cancel_run_with_retry "$stale_run_id" "cancel"'),
        )


    def test_retry_workflow_labels_describe_started_and_unstarted_jobs(self):
        self.assertEqual(self.workflow["name"], "Retry cancelled hosted macOS jobs")
        run_step = next(
            step
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Retry cancelled hosted macOS jobs"
        )
        self.assertEqual(run_step["name"], "Retry cancelled hosted macOS jobs")
        self.assertNotIn("before their first step", self.source)
        self.assertIn("No hosted macOS jobs were cancelled.", self.retry_script())

    def test_retry_script_passes_bash_syntax_check(self):
        result = subprocess.run(
            ["bash", "-n"],
            input=self.retry_script(),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_build_workflows_use_their_own_freshness_scope(self):
        script = self.retry_script()
        self.assertIn('"Build Core-Only iOS IPA")', script)
        self.assertIn("printf 'core-only\\n'", script)
        self.assertIn('"FEXCore iOS ARM64 build")', script)
        self.assertIn("printf 'fexcore\\n'", script)
        self.assertIn('"Akatsubaki Emu platform compile validation")', script)
        self.assertIn("printf 'platform\\n'", script)
        self.assertIn('"Kenran Butō AOT validation")', script)
        self.assertIn("printf 'aot\\n'", script)
        self.assertIn('"Akatsubaki Emu GitHub Actions validation")', script)
        self.assertIn("printf 'validation\\n'", script)
        self.assertIn('"Akatsubaki Emu Build & Release"|"Akatsubaki Emu Nightly Build & Release"|"Akatsubaki Emu Main Build & Release"', script)
        self.assertIn("printf 'full\\n'", script)
        self.assertIn('bash scripts/check-build-freshness.sh "$run_sha" "$scope"', script)
        self.assertIn("Keeping stale-head workflow run", script)

    def test_api_failures_are_retried(self):
        script = self.retry_script()
        supersede_script = next(
            step["run"]
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        dispatch_script = next(
            step["run"]
            for step in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if step.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        self.assertGreaterEqual(script.count("for attempt in 1 2 3"), 2)
        self.assertGreaterEqual(script.count("for cancel_attempt in 1 2 3"), 1)
        self.assertGreaterEqual(supersede_script.count("for cancel_attempt in 1 2 3"), 1)
        self.assertGreaterEqual(dispatch_script.count("for cancel_attempt in 1 2 3"), 1)
        self.assertIn("sleep $((attempt * 10))", script)
        self.assertIn("sleep $((attempt * 15))", script)
        self.assertIn("Unable to force-cancel older retry-maintenance run", supersede_script)
        self.assertIn("Unable to cancel duplicate release run", dispatch_script)

    def test_no_escaped_expressions_or_shell_variables(self):
        self.assertNotIn("\\${", self.source)


    def test_release_fallback_dispatches_when_no_viable_active_or_successful_run_remains(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        script = step["run"]
        self.assertIn("always()", step["if"])
        self.assertIn("github.event_name == 'push'", step["if"])
        self.assertIn("github.event_name == 'schedule'", step["if"])
        self.assertIn("actions: write", self.source)
        self.assertIn("actions/workflows/release.yml/runs?branch=main&per_page=100", script)
        self.assertIn("completed_success_sha", script)
        self.assertIn('select(.status == "completed" and .conclusion == "success")', script)
        self.assertIn('completed_success_freshness="$(bash scripts/check-build-freshness.sh "${completed_success_sha}" full 2>/dev/null)"', script)
        self.assertIn('if [[ "${completed_success_freshness}" == "true" ]]; then', script)
        self.assertIn('bash scripts/check-build-freshness.sh "${run_sha}" full 2>/dev/null', script)
        self.assertIn('if [[ "${freshness_value}" != "true" ]]; then', script)
        self.assertIn('gh api "repos/${GH_REPO}/actions/runs/${run_id}/jobs?per_page=100"', script)
        self.assertIn('select(.name == "qemu-runtime / build-utm-runtime")', script)
        self.assertIn(
            'if [[ "${qemu_job_status}" == "completed" && "${qemu_job_conclusion}" != "success" ]]; then',
            script,
        )
        self.assertIn("active_release_candidates_json", script)
        self.assertIn("macos_active", script)
        self.assertIn("No active build-current release run remains; dispatching a fresh Nightly build", script)
        self.assertIn("Keeping preferred release run", script)
        self.assertIn("Cancelling duplicate release run", script)
        self.assertIn("active_run_unknown", script)
        missing_job_guard = script.split('if [[ "${qemu_job_status}" == "missing" ]]; then', 1)[1].split("\n            macos_active=false", 1)[0]
        queued_candidate, unknown_guard = missing_job_guard.split("else", 1)
        self.assertIn('if [[ "${run_status}" == "queued" || "${run_status}" == "pending" ]]; then', queued_candidate)
        self.assertIn("Treating ${run_status} release run ${run_id} without job records as a workflow-level queue candidate.", queued_candidate)
        self.assertNotIn("active_run_unknown=true", queued_candidate)
        self.assertIn("active_run_unknown=true", unknown_guard)
        self.assertIn("cancel_release_run", script)
        self.assertNotIn("current_run_ids=", script)
        self.assertNotIn("latest_release_sha=", script)
        self.assertIn("gh workflow run release.yml --ref main -f channel=Nightly", script)


    def test_release_run_name_exposes_channel_for_retry_coalescing(self):
        self.assertEqual(
            self.release_workflow["run-name"],
            "Akatsubaki Emu ${{ github.event_name == 'workflow_dispatch' && inputs.channel || 'Nightly' }} Build & Release",
        )

    def test_nightly_fallback_excludes_manual_main_release_runs(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        script = step["run"]
        start = script.index(".workflow_runs |= map(select(")
        end = script.index("' <<< \"${runs_json}\")", start)
        jq_filter = script[start:end]
        sample = {
            "workflow_runs": [
                {"id": 11, "event": "workflow_dispatch", "display_title": "Akatsubaki Emu Main Build & Release"},
                {"id": 12, "event": "workflow_dispatch", "display_title": "Akatsubaki Emu Nightly Build & Release"},
                {"id": 13, "event": "push", "display_title": "docs update"},
            ]
        }
        result = subprocess.run(
            ["jq", "-c", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        filtered = json.loads(result.stdout)
        self.assertEqual([run["id"] for run in filtered["workflow_runs"]], [12, 13])

    def test_active_release_selection_preserves_in_progress_qemu_before_queued_current_sha(self):
        script = next(
            item["run"]
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Dispatch missing release for build-relevant main changes"
        )
        prefix = 'jq -r --arg current_main_sha "${current_main_sha}" \''
        suffix = '\' <<< "${active_release_candidates_json}"'
        start = script.index(prefix) + len(prefix)
        end = script.index(suffix, start)
        jq_filter = script[start:end]
        sample = [
            {
                "id": 1540,
                "head_sha": "older",
                "status": "queued",
                "created_at": "2026-12-11T19:00:00Z",
                "qemu_status": "queued",
                "macos_active": False,
            },
            {
                "id": 1542,
                "head_sha": "older",
                "status": "in_progress",
                "created_at": "2026-12-11T19:05:00Z",
                "qemu_status": "queued",
                "macos_active": False,
            },
            {
                "id": 1541,
                "head_sha": "current-main",
                "status": "queued",
                "created_at": "2026-12-11T19:02:00Z",
                "qemu_status": "queued",
                "macos_active": False,
            },
            {
                "id": 1543,
                "head_sha": "older",
                "status": "in_progress",
                "created_at": "2026-12-11T19:01:00Z",
                "qemu_status": "in_progress",
                "macos_active": True,
            },
            {
                "id": 1544,
                "head_sha": "current-main",
                "status": "pending",
                "created_at": "2026-12-11T19:06:00Z",
                "qemu_status": "missing",
                "macos_active": False,
            },
            {
                "id": 1545,
                "head_sha": "older",
                "status": "pending",
                "created_at": "2026-12-11T19:07:00Z",
                "qemu_status": "missing",
                "macos_active": False,
            },
        ]
        self.assertIn('other_jobs_active="$(jq', script)
        self.assertIn('if [[ "${qemu_job_status}" == "in_progress" ]] || { [[ "${qemu_job_status}" == "completed" && "${qemu_job_conclusion}" == "success" ]] && (( other_jobs_active > 0 )); }; then', script)
        self.assertIn('(if .qemu_status == "queued" then 0 else 1 end)', jq_filter)
        self.assertIn('if [[ "${qemu_job_status}" == "missing" ]]; then', script)
        self.assertIn('if [[ "${run_status}" == "queued" || "${run_status}" == "pending" ]]; then', script)
        self.assertIn("without job records as a workflow-level queue candidate", script)
        result = subprocess.run(
            ["jq", "-r", "--arg", "current_main_sha", "current-main", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.splitlines(),
            [
                "1543 older in_progress in_progress true",
                "1541 current-main queued queued false",
                "1542 older in_progress queued false",
                "1540 older queued queued false",
                "1544 current-main pending missing false",
                "1545 older pending missing false",
            ],
        )


    def test_dynamic_release_run_names_use_full_build_freshness_scope(self):
        script = self.retry_script()
        start = script.index("workflow_scope() {")
        end = script.index("\n\nrun_is_current()", start)
        scope_function = script[start:end]
        names = (
            "Akatsubaki Emu Build & Release",
            "Akatsubaki Emu Nightly Build & Release",
            "Akatsubaki Emu Main Build & Release",
            "Akatsubaki Emu nightly Build & Release",
            "Akatsubaki Emu stable Build & Release",
            "Akatsubaki Emu Stable Build & Release",
        )
        probe = scope_function + "\n" + "\n".join(
            f'workflow_scope "{name}"' for name in names
        ) + "\n"
        result = subprocess.run(
            ["bash"],
            input=probe,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["full"] * len(names))
        self.assertIn(
            "run-name: Akatsubaki Emu ${{ github.event_name == 'workflow_dispatch' && inputs.channel || 'Nightly' }} Build & Release",
            self.release_source,
        )

    def test_validator_builds_retry_group_expression_without_actions_interpolation(self):
        validator = (ROOT / ".github/workflows/validate-repository.yml").read_text()
        self.assertIn(
            'retry_concurrency_group = "group: stale-macos-run-cleanup-" + chr(36) + "{{ (github.event_name == \'push\' || github.event_name == \'schedule\') && \'main-fallback\' || github.event.workflow_run.name }}"',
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
        prefix = 'gh api --paginate "repos/${GH_REPO}/actions/artifacts?per_page=100" --jq ' + "'"
        suffix = "'" + ')"' + "; then"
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
        self.assertIn(
            '.path == ".github/workflows/release.yml"',
            self.source,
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
        self.assertIn('select(.status != "completed")', step["run"])
        self.assertIn("for attempt in 1 2 3", step["run"])
        self.assertIn("sleep $((attempt * 10))", step["run"])
        self.assertIn("cancel_retry_run", step["run"])
        self.assertIn('gh api --method POST "repos/${GH_REPO}/actions/runs/${run_id}/force-cancel"', step["run"])
        self.assertIn("after three attempts", step["run"])

    def test_supersede_step_filters_to_older_runs_of_the_same_event(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        prefix = 'jq -r --arg current_event "${CURRENT_EVENT}" --argjson current_run_number "${CURRENT_RUN_NUMBER}" \''
        suffix = '\' <<< "${retry_runs}"'
        start = step["run"].index(prefix) + len(prefix)
        end = step["run"].index(suffix, start)
        jq_filter = step["run"][start:end]
        sample = {
            "workflow_runs": [
                {"id": 5635, "run_number": 5635, "event": "push", "status": "in_progress"},
                {"id": 5637, "run_number": 5637, "event": "push", "status": "queued"},
                {"id": 5634, "run_number": 5634, "event": "workflow_run", "status": "in_progress"},
                {"id": 5633, "run_number": 5633, "event": "schedule", "status": "completed"},
            ]
        }
        result = subprocess.run(
            ["jq", "-r", "--arg", "current_event", "push", "--argjson", "current_run_number", "5636", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["5635"])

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


if __name__ == "__main__":
    unittest.main()

        script = self.retry_script()
        start = script.index("workflow_scope() {")
        end = script.index("\n\nrun_is_current()", start)
        scope_function = script[start:end]
        names = (
            "Akatsubaki Emu Build & Release",
            "Akatsubaki Emu Nightly Build & Release",
            "Akatsubaki Emu Main Build & Release",
            "Akatsubaki Emu nightly Build & Release",
            "Akatsubaki Emu stable Build & Release",
            "Akatsubaki Emu Stable Build & Release",
        )
        probe = scope_function + "\n" + "\n".join(
            f'workflow_scope "{name}"' for name in names
        ) + "\n"
        result = subprocess.run(
            ["bash"],
            input=probe,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["full"] * len(names))
        self.assertIn(
            "run-name: Akatsubaki Emu ${{ github.event_name == 'workflow_dispatch' && inputs.channel || 'Nightly' }} Build & Release",
            self.release_source,
        )

    def test_validator_builds_retry_group_expression_without_actions_interpolation(self):
        validator = (ROOT / ".github/workflows/validate-repository.yml").read_text()
        self.assertIn(
            'retry_concurrency_group = "group: stale-macos-run-cleanup-" + chr(36) + "{{ (github.event_name == \'push\' || github.event_name == \'schedule\') && \'main-fallback\' || github.event.workflow_run.name }}"',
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
        prefix = 'gh api --paginate "repos/${GH_REPO}/actions/artifacts?per_page=100" --jq ' + "'"
        suffix = "'" + ')"' + "; then"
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
        self.assertIn(
            '.path == ".github/workflows/release.yml"',
            self.source,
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
        self.assertIn('select(.status != "completed")', step["run"])
        self.assertIn("for attempt in 1 2 3", step["run"])
        self.assertIn("sleep $((attempt * 10))", step["run"])
        self.assertIn("cancel_retry_run", step["run"])
        self.assertIn('gh api --method POST "repos/${GH_REPO}/actions/runs/${run_id}/force-cancel"', step["run"])
        self.assertIn("after three attempts", step["run"])

    def test_supersede_step_filters_to_older_runs_of_the_same_event(self):
        step = next(
            item
            for item in self.workflow["jobs"]["retry-unstarted-macos"]["steps"]
            if item.get("name") == "Supersede obsolete retry-maintenance runs"
        )
        prefix = 'jq -r --arg current_event "${CURRENT_EVENT}" --argjson current_run_number "${CURRENT_RUN_NUMBER}" \''
        suffix = '\' <<< "${retry_runs}"'
        start = step["run"].index(prefix) + len(prefix)
        end = step["run"].index(suffix, start)
        jq_filter = step["run"][start:end]
        sample = {
            "workflow_runs": [
                {"id": 5635, "run_number": 5635, "event": "push", "status": "in_progress"},
                {"id": 5637, "run_number": 5637, "event": "push", "status": "queued"},
                {"id": 5634, "run_number": 5634, "event": "workflow_run", "status": "in_progress"},
                {"id": 5633, "run_number": 5633, "event": "schedule", "status": "completed"},
            ]
        }
        result = subprocess.run(
            ["jq", "-r", "--arg", "current_event", "push", "--argjson", "current_run_number", "5636", jq_filter],
            input=json.dumps(sample),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["5635"])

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


if __name__ == "__main__":
    unittest.main()
