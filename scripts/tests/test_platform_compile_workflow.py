from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github" / "workflows" / "validate-ios-build.yml"


class PlatformCompileWorkflowTests(unittest.TestCase):
    def test_stale_validation_runs_do_not_skip_required_builds(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn(
            "This platform validation run is behind main; required builds still execute.",
            workflow,
        )
        self.assertNotIn(
            "if: needs.check-validation-freshness.outputs.current == 'true'",
            workflow,
        )
        self.assertNotIn("\nconcurrency:\n", workflow)
        for job in ("build-platform-simulators", "build-ios-device"):
            header = workflow.split(f"  {job}:", 1)[1].split("    steps:", 1)[0]
            self.assertNotIn("\n    if:", "\n" + header)

    def test_push_trigger_avoids_platform_builds_for_test_only_changes(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        push_paths = workflow.split("  push:", 1)[1].split("  pull_request:", 1)[0]
        self.assertIn("paths:", push_paths)
        for path in ("src/**", "iSteam/**", "iSteam.xcodeproj/**", "tvOSApp/**", "project.yml"):
            self.assertIn(path, push_paths)
        self.assertNotIn("scripts/tests/**", push_paths)

    def test_every_required_validation_job_must_succeed(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("enforce-no-skipped-jobs:", workflow)
        enforcement = workflow.split("  enforce-no-skipped-jobs:", 1)[1]
        for job in (
            "check-validation-freshness",
            "build-platform-simulators",
            "build-ios-device",
        ):
            self.assertIn(f"- {job}", enforcement)
        self.assertIn('if job.get("result") != "success"', enforcement)
        self.assertIn("Require every platform validation job to complete", workflow)


    def test_linux_syscall_compile_commands_include_guest_filesystem_source(self):
        lines = WORKFLOW.read_text(encoding="utf-8").splitlines()
        matching_commands = 0
        for index, line in enumerate(lines):
            if "swiftc -parse-as-library" not in line:
                continue
            command = [line]
            cursor = index + 1
            while cursor < len(lines) and command[-1].rstrip().endswith("\\"):
                command.append(lines[cursor])
                cursor += 1
            joined = "\n".join(command)
            if "src/Runtime/LinuxSyscallDispatcher.swift" in joined:
                matching_commands += 1
                self.assertIn("src/Runtime/LinuxGuestFileSystem.swift", joined)
        self.assertGreater(matching_commands, 0)

    def test_repository_validation_coalesces_stale_runs_without_serializing_jobs(self):
        workflow = (ROOT / ".github" / "workflows" / "validate-repository.yml").read_text(
            encoding="utf-8"
        )
        header = workflow.split("jobs:", 1)[0]
        self.assertIn("group: validate-repository-${{ github.ref }}", header)
        self.assertIn("cancel-in-progress: true", header)
        swift_job = workflow.split("  swift-runtime-tests:\\n", 1)[1].split(
            "\\n  swift-native-memory-integration:", 1
        )[0]
        memory_job = workflow.split("  swift-native-memory-integration:\\n", 1)[1].split(
            "\\n  enforce-no-skipped-jobs:", 1
        )[0]
        self.assertNotIn("needs:", swift_job)
        self.assertNotIn("needs:", memory_job)


if __name__ == "__main__":
    unittest.main()
