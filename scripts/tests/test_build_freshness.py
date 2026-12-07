from pathlib import Path
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/check-build-freshness.sh"


def git(repo: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", *args], cwd=repo, check=True, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )
    return result.stdout.strip()


class BuildFreshnessScopeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.repo = root / "repo"
        self.remote = root / "origin.git"
        subprocess.run(
            ["git", "init", "--bare", "--initial-branch=main", str(self.remote)],
            check=True, capture_output=True,
        )
        subprocess.run(
            ["git", "init", "--initial-branch=main", str(self.repo)],
            check=True, capture_output=True,
        )
        git(self.repo, "config", "user.name", "Akatsubaki CI Test")
        git(self.repo, "config", "user.email", "ci-test@example.invalid")
        git(self.repo, "remote", "add", "origin", str(self.remote))
        (self.repo / "README.md").write_text("base\n")
        git(self.repo, "add", "README.md")
        git(self.repo, "commit", "-m", "base")
        git(self.repo, "push", "-u", "origin", "main")
        self.base = git(self.repo, "rev-parse", "HEAD")

    def tearDown(self):
        self.temp.cleanup()

    def commit_file(self, relative: str):
        path = self.repo / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("changed\n")
        git(self.repo, "add", relative)
        git(self.repo, "commit", "-m", f"change {relative}")
        git(self.repo, "push", "origin", "main")

    def run_guard(self, scope: str = "full", ref: str = "refs/heads/main"):
        env = os.environ.copy()
        env.update({"GITHUB_SHA": self.base, "GITHUB_REF": ref})
        return subprocess.run(
            ["bash", str(SCRIPT), self.base, scope], cwd=self.repo, env=env,
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )

    def test_full_scope_marks_qemu_license_audit_changes_stale(self):
        self.commit_file("scripts/audit_qemu_runtime_licenses.py")
        result = self.run_guard("full")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "false")

    def test_core_only_scope_ignores_qemu_license_audit_changes(self):
        self.commit_file("scripts/audit_qemu_runtime_licenses.py")
        result = self.run_guard("core-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")

    def test_core_only_scope_ignores_qemu_source_validator_changes(self):
        self.commit_file("scripts/validate-qemu-source.py")
        result = self.run_guard("core-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")

    def test_core_only_scope_tracks_every_shipped_diagnostic_input(self):
        for relative in (
            "scripts/build_hybrid_fileio_smoke_elf.py",
            "scripts/tests/test_hybrid_fileio_smoke_elf.py",
            "scripts/tests/test_native_guest_machine_smoke.swift",
            "scripts/tests/test_guest_memory_cabi.swift",
            "scripts/tests/test_linux_fileio_transactions.swift",
            "scripts/tests/test_core_only_workflow.py",
            "scripts/tests/test_build_freshness.py",
        ):
            self.commit_file(relative)
            result = self.run_guard("core-only")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "false")

    def test_core_only_scope_marks_all_app_source_changes_stale(self):
        self.commit_file("src/Display/VMDisplayViewController.swift")
        result = self.run_guard("core-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "false")

    def test_core_only_scope_marks_shipped_smoke_guest_changes_stale(self):
        self.commit_file("scripts/tests/test_hybrid_stdin_smoke_elf.py")
        result = self.run_guard("core-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "false")

    def test_all_scopes_ignore_unrelated_documentation_only_changes(self):
        self.commit_file("docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md")
        for scope in ("full", "core-only", "fexcore", "platform"):
            result = self.run_guard(scope)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "true")

    def test_full_and_platform_scopes_ignore_test_only_changes(self):
        self.commit_file("scripts/tests/test_linux_fileio_transactions.swift")
        for scope in ("full", "platform"):
            result = self.run_guard(scope)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "true")

    def test_fexcore_scope_tracks_only_its_build_inputs(self):
        for relative in (
            ".github/workflows/build-fexcore-ios.yml",
            "scripts/build_fexcore_ios.sh",
            "docs/FEXCORE_IOS_FORK_BUILD.md",
        ):
            self.commit_file(relative)
            result = self.run_guard("fexcore")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "false")

    def test_fexcore_scope_ignores_application_source_changes(self):
        self.commit_file("src/Runtime/GuestMachine.swift")
        result = self.run_guard("fexcore")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")

    def test_platform_scope_tracks_its_compile_inputs(self):
        for relative in (
            ".github/workflows/validate-ios-build.yml",
            "project.yml",
            "iSteam.xcodeproj/project.pbxproj",
            "iSteam/GuestMemory.c",
            "src/Runtime/GuestMachine.swift",
            "tvOSApp/RuntimeViewController.swift",
            "Icons/AppIcon.png",
            "scripts/prepare-app-icons.sh",
            "scripts/validate-qemu-source.py",
            "scripts/check-validation-freshness.sh",
        ):
            self.commit_file(relative)
            result = self.run_guard("platform")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "false")

    def test_invalid_scope_fails_closed(self):
        result = self.run_guard("not-a-scope")
        self.assertEqual(result.returncode, 2)
        self.assertIn("Unknown build freshness scope", result.stderr)

    def test_pull_request_checkout_is_not_skipped(self):
        self.commit_file("src/Runtime/Guest.swift")
        result = self.run_guard("core-only", "refs/pull/42/merge")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")


if __name__ == "__main__":
    unittest.main()
