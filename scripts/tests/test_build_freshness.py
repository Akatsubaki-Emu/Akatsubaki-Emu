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

    def run_guard(self, scope: str = "full", ref: str = "refs/heads/main", base_sha: str = ""):
        env = os.environ.copy()
        effective_base = base_sha or self.base
        env.update({"GITHUB_SHA": effective_base, "GITHUB_REF": ref})
        return subprocess.run(
            ["bash", str(SCRIPT), effective_base, scope], cwd=self.repo, env=env,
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
            ".github/workflows/build-core-only-ios.yml",
            "project.yml",
            "iSteam.xcodeproj/project.pbxproj",
            "iSteam/Info.plist",
            "src/Runtime/GuestMachine.swift",
            "Icons/AppIcon.png",
            "scripts/prepare-app-icons.sh",
            "scripts/build_hybrid_xchg_smoke_elf.py",
            "scripts/build_hybrid_runtime_smoke_elf.py",
            "scripts/build_hybrid_stdin_smoke_elf.py",
            "scripts/build_hybrid_fileio_smoke_elf.py",
            "scripts/validate-core-only-ipa.sh",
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
        self.commit_file("scripts/build_hybrid_stdin_smoke_elf.py")
        result = self.run_guard("core-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "false")

    def test_all_scopes_ignore_unrelated_documentation_only_changes(self):
        self.commit_file("docs/ALTSTORE_INSTALL.md")
        for scope in ("full", "core-only", "fexcore", "platform", "aot", "validation"):
            result = self.run_guard(scope)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "true")

    def test_validation_scope_tracks_validation_trigger_inputs(self):
        for relative in (
            ".github/workflows/validate-repository.yml",
            ".gitmodules",
            ".gitlab-ci.yml",
            "project.yml",
            "src/Runtime/GuestMachine.swift",
            "iSteam/NativeGuestMemory.cpp",
            "scripts/tests/test_build_freshness.py",
            ".reuse/dep5",
            "LICENSE",
            "LICENSES/README.md",
            "THIRD_PARTY_NOTICES.md",
            "docs/QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md",
            "third_party/upstream/manifest.json",
            "third_party/upstream/LOCK.json",
        ):
            self.commit_file(relative)
            result = self.run_guard("validation")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "false")

    def test_full_and_platform_scopes_ignore_test_only_changes(self):
        self.commit_file("scripts/tests/test_build_freshness.py")
        for scope in ("full", "core-only", "fexcore", "platform", "aot"):
            result = self.run_guard(scope)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "true")

    def test_fexcore_scope_tracks_only_its_build_inputs(self):
        for relative in (
            ".github/workflows/build-fexcore-ios.yml",
            "scripts/build_fexcore_ios.sh",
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
        ):
            self.commit_file(relative)
            result = self.run_guard("platform")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "false")


    def test_aot_scope_tracks_runtime_and_executable_memory_inputs(self):
        for relative in (
            ".github/workflows/validate-kenran-buto-aot.yml",
            "src/Runtime/X86_64AOTTranslator.swift",
            "src/Runtime/X86_64Interpreter.swift",
            "src/Runtime/KenranButoAOTCompiler.swift",
            "src/Runtime/KenranButoAOTExecution.swift",
            "src/Runtime/GuestMemory.swift",
            "src/Performance/TranslationCache.swift",
            "iSteam/JIT26Protocol.h",
            "iSteam/KenranButoAOTExecutableMemory.c",
            "iSteam/NativeGuestMemory.cpp",
            "scripts/tests/test_x86_64_interpreter.swift",
            "docs/KENRAN_BUTO_AOT_ABI.md",
            "docs/HYBRID_RUNTIME_ARCHITECTURE.md",
            "scripts/tests/test_kenran_buto_aot_docs.py",
            "scripts/check-build-freshness.sh",
            ".github/workflows/retry-unstarted-macos.yml",
        ):
            self.commit_file(relative)
            result = self.run_guard("aot")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "false")

    def test_aot_scope_ignores_unrelated_docs_and_test_harness_changes(self):
        self.commit_file("docs/ALTSTORE_INSTALL.md")
        self.commit_file("scripts/tests/test_build_freshness.py")
        self.commit_file("scripts/tests/test_retry_unstarted_macos_workflow.py")
        result = self.run_guard("aot")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")

    def test_core_only_scope_ignores_freshness_policy_only_changes(self):
        self.commit_file("scripts/check-build-freshness.sh")
        self.commit_file("scripts/tests/test_build_freshness.py")
        result = self.run_guard("core-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")

    def test_full_scope_ignores_non_release_test_and_docs_changes(self):
        self.commit_file("scripts/tests/test_build_freshness.py")
        self.commit_file("docs/ALTSTORE_INSTALL.md")
        result = self.run_guard("full")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")

    def test_full_scope_ignores_ci_orchestration_and_release_test_changes(self):
        for relative in (
            ".github/workflows/validate-repository.yml",
            ".github/workflows/retry-unstarted-macos.yml",
            ".github/workflows/vendor-upstream-sources.yml",
            "docs/QEMU_BUILD_WORKFLOW.md",
            "scripts/tests/test_retry_unstarted_macos_workflow.py",
            "scripts/tests/test_qemu_build_patches.py",
            "scripts/tests/test_qemu_license_audit_workflow.py",
            "scripts/tests/test_qemu_library_link_map_scope.py",
            "scripts/tests/test_qemu_objc_compile_flags.py",
            "scripts/tests/test_qemu_runtime_license_audit.py",
            "scripts/tests/test_gpl2_runtime_license_policy.py",
            "scripts/tests/test_qemu_corresponding_source.py",
            "scripts/tests/test_reuse_license_files.py",
            "scripts/tests/test_release_workflow_license_gate.py",
        ):
            self.commit_file(relative)
            result = self.run_guard("full")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "true")


    def test_full_scope_tracks_upstream_manifest_changes(self):
        self.commit_file("third_party/upstream/manifest.json")
        result = self.run_guard("full")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "false")

    def test_full_scope_tracks_gpl2_release_gate_metadata(self):
        for relative in (
            "third_party/upstream/manifest.json",
            "third_party/upstream/LOCK.json",
            "third_party/upstream/box64/.akatsubaki-vendor.json",
            "third_party/upstream/fexcore-src/External/fmt/.akatsubaki-vendor.json",
            "scripts/vendor_upstream_sources.py",
            "docs/QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md",
        ):
            self.commit_file(relative)
            result = self.run_guard("full")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "false", relative)
    def test_full_scope_tracks_vendored_source_file_changes(self):
        self.commit_file("third_party/upstream/fexcore-src/FEXCore/Source/Context.cpp")
        result = self.run_guard("full")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "false")

    def test_full_scope_tracks_freshness_script_changes(self):
        self.commit_file("scripts/check-build-freshness.sh")
        result = self.run_guard("full")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "false")

    def test_freshness_uses_fetched_main_tip_when_remote_tracking_ref_is_stale(self):
        self.commit_file("scripts/build-freshness-probe.py")
        current_main = git(self.repo, "rev-parse", "HEAD")
        git(self.repo, "update-ref", "refs/remotes/origin/main", self.base)
        git(self.repo, "config", "--unset-all", "remote.origin.fetch")
        result = self.run_guard("full", base_sha=current_main)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "true")
        self.assertNotIn("git rev-parse refs/remotes/origin/main", SCRIPT.read_text(encoding="utf-8"))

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
