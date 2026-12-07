from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/build-core-only-ios.yml"
VALIDATOR = ROOT / "scripts/validate-core-only-ipa.sh"
DOC = ROOT / "docs/CORE_ONLY_IOS_TEST_BUILD.md"


class CoreOnlyIOSWorkflowTests(unittest.TestCase):
    def test_main_build_publishes_diagnostic_prerelease_without_serializing_builds(self):
        workflow = WORKFLOW.read_text()
        self.assertIn("workflow_dispatch:", workflow)
        self.assertIn("Install Python test dependencies", workflow)
        self.assertIn("actions/setup-python@v7", workflow)
        self.assertIn('python-version: "3.12"', workflow)
        self.assertIn("python -m pip install --disable-pip-version-check pyyaml", workflow)
        self.assertLess(workflow.index("Set up Python test runtime"), workflow.index("Install Python test dependencies"))
        self.assertLess(workflow.index("Install Python test dependencies"), workflow.index("Run Python regression tests"))
        self.assertIn("Run Python regression tests", workflow)
        self.assertIn("python3 -m unittest discover -s scripts/tests -p 'test_*.py' -v", workflow)
        self.assertNotIn("python3 scripts/validate-qemu-source.py", workflow)
        self.assertIn("runs-on: xcode-27", workflow)
        self.assertNotIn("macos-15-intel", workflow)
        self.assertIn("Select Xcode", workflow)
        self.assertIn("Icon Composer .icon packages", workflow)
        self.assertIn('XCODE_DEVELOPER_DIR="$(xcode-select -p)"', workflow)
        self.assertIn('if ! awk -v version="$XCODE_VERSION"', workflow)
        self.assertIn('split(version, p, "[.]")', workflow)
        self.assertIn("major > min_major || (major == min_major && minor >= min_minor)", workflow)
        self.assertIn("Expected Xcode $MIN_XCODE_MAJOR.$MIN_XCODE_MINOR or later on the $RUNNER_DESCRIPTION", workflow)
        self.assertIn("MIN_XCODE_MAJOR=27", workflow)
        self.assertIn("MIN_XCODE_MINOR=1", workflow)
        self.assertNotIn("if: github.ref == 'refs/heads/main'", workflow)
        self.assertIn("Require main branch", workflow)
        self.assertIn('if [ "$GITHUB_REF" != "refs/heads/main" ]; then', workflow)
        self.assertIn('RUNNER_DESCRIPTION="xcode-27 runner"', workflow)
        self.assertNotIn("runner_image", workflow)
        self.assertNotIn("macos-26", workflow)
        self.assertIn("CODE_SIGNING_ALLOWED=NO", workflow)
        self.assertIn('MARKETING_VERSION="${{ steps.release-meta.outputs.version }}"', workflow)
        self.assertIn('CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER"', workflow)
        self.assertIn('bash scripts/validate-core-only-ipa.sh dist-core-only/Akatsubaki-Emu-CoreOnly-iOS.ipa "${{ steps.release-meta.outputs.version }}" "$GITHUB_RUN_NUMBER"', workflow)
        self.assertIn('echo "Marketing version: ${{ steps.release-meta.outputs.version }}"', workflow)
        self.assertIn("scripts/validate-core-only-ipa.sh", workflow)
        self.assertIn('bash scripts/package-license-notices.sh "$APP_PATH"', workflow)
        self.assertIn('bash scripts/verify-ipa-legal-notices.sh "$APP_PATH"', workflow)
        self.assertLess(workflow.index("Prepare diagnostic release metadata"), workflow.index("Build iOS device app without code signing"))
        ipa_checksum = 'shasum -a 256 "$DIST/Akatsubaki-Emu-CoreOnly-iOS.ipa" > "$DIST/Akatsubaki-Emu-CoreOnly-iOS.ipa.sha256"'
        self.assertIn(ipa_checksum, workflow)
        self.assertLess(workflow.index(ipa_checksum), workflow.index("Validate core-only IPA"))
        self.assertIn("IPA SHA-256:", workflow)
        self.assertIn("test_localdevvpn_callback.swift", workflow)
        self.assertIn("test_translation_cache.swift", workflow)
        self.assertIn("test_kenran_buto_aot_cache.swift", workflow)
        self.assertIn("test_elf_loader_program_headers.swift", workflow)
        self.assertIn("test_linux_syscall_dispatcher.swift", workflow)
        self.assertIn("test_linux_process_stack.swift", workflow)
        self.assertIn("test_native_guest_memory.cpp", workflow)
        self.assertIn("test_guest_memory_native_integration.swift", workflow)
        self.assertIn("test_guest_memory_cabi.swift", workflow)
        self.assertIn("guest-memory-cabi-integration", workflow)
        self.assertIn("test_linux_fileio_transactions.swift", workflow)
        self.assertIn("linux-fileio-transactions", workflow)
        self.assertIn("clang++ -D ISTEAM_GUEST_MEMORY_TESTING=1", workflow)
        self.assertIn("native-guest-memory-fileio.o", workflow)
        fileio_step = workflow.split("      - name: Run Linux file-I/O syscall transaction tests", 1)[1].split("\n      - name:", 1)[0]
        self.assertNotIn("\\\\\n", fileio_step)
        self.assertIn("\\\n", fileio_step)
        self.assertIn("actions/checkout@v7", workflow)
        self.assertLess(workflow.index("Checkout"), workflow.index("Reject stale Core-Only build before expensive work"))
        self.assertLess(workflow.index("Reject stale Core-Only build before expensive work"), workflow.index("Select Xcode"))
        self.assertLess(workflow.index("Reject stale Core-Only build before expensive work"), workflow.index("Run Python regression tests"))
        self.assertIn("actions/upload-artifact@v7", workflow)
        self.assertIn("brew list xcodegen", workflow)
        self.assertIn("xcodegen generate --spec project.yml", workflow)
        self.assertIn("bash scripts/prepare-app-icons.sh", workflow)
        self.assertLess(workflow.index("bash scripts/prepare-app-icons.sh"), workflow.index("xcodegen generate --spec project.yml"))
        self.assertLess(
            workflow.index("xcodegen generate --spec project.yml"),
            workflow.index("Build iOS device app without code signing"),
        )
        self.assertLess(
            workflow.index('bash scripts/package-license-notices.sh "$APP_PATH"'),
            workflow.index("Package unsigned QEMU-free IPA"),
        )
        self.assertLess(
            workflow.index('bash scripts/verify-ipa-legal-notices.sh "$APP_PATH"'),
            workflow.index("Package unsigned QEMU-free IPA"),
        )
        self.assertIn("scripts/build_hybrid_xchg_smoke_elf.py", workflow)
        self.assertIn('cp "$RUNNER_TEMP/hybrid_xchg_smoke.elf" "$DIST/hybrid_xchg_smoke.elf"', workflow)
        self.assertIn("scripts/build_hybrid_fileio_smoke_elf.py", workflow)
        self.assertIn('cp "$RUNNER_TEMP/hybrid_fileio_smoke.elf" "$DIST/hybrid_fileio_smoke.elf"', workflow)
        self.assertIn("KENRAN_BUTO_FILE_IO_CREATED", workflow)
        self.assertIn("KENRAN_BUTO_FILE_IO_PERSISTED", workflow)
        project = (ROOT / "project.yml").read_text()
        self.assertIn('MARKETING_VERSION: "0.1.0"', project)
        self.assertIn('CURRENT_PROJECT_VERSION: "1"', project)
        self.assertIn('CLANG_CXX_LANGUAGE_STANDARD: "gnu++20"', project)
        self.assertIn("permissions:\n  contents: write", workflow)
        self.assertNotIn("\nconcurrency:\n", workflow)
        self.assertIn("softprops/action-gh-release@v3", workflow)
        self.assertIn('echo "tag=core-only-$VERSION-r${GITHUB_RUN_ATTEMPT}"', workflow)
        self.assertIn("prerelease: true", workflow)
        self.assertIn("draft: false", workflow)
        self.assertIn("Verify diagnostic prerelease is published", workflow)
        self.assertIn("gh api --method PATCH", workflow)
        self.assertIn("-F draft=false", workflow)
        self.assertIn("make_latest: false", workflow)
        self.assertIn("files: dist-core-only/*", workflow)
        self.assertLess(workflow.index("Validate core-only IPA"), workflow.index("Publish Core-Only iOS diagnostic prerelease"))
        self.assertLess(workflow.index("Upload diagnostic build artifact"), workflow.index("Publish Core-Only iOS diagnostic prerelease"))
        self.assertIn('bash scripts/check-build-freshness.sh "$GITHUB_SHA" core-only', workflow)
        self.assertIn("id: publish-freshness", workflow)
        self.assertIn("if: steps.publish-freshness.outputs.build == 'true'", workflow)
        self.assertLess(workflow.index("Upload diagnostic build artifact"), workflow.index("Check whether this build is still current before publishing"))
        self.assertLess(workflow.index("Check whether this build is still current before publishing"), workflow.index("Publish Core-Only iOS diagnostic prerelease"))
        self.assertNotIn("gh release create", workflow)

    def test_stale_builds_fail_before_expensive_work_and_publication(self):
        workflow = WORKFLOW.read_text()
        prebuild = workflow.split(
            "      - name: Reject stale Core-Only build before expensive work", 1
        )[1].split("\n      - name:", 1)[0]
        self.assertIn(
            'build_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA" core-only)"',
            prebuild,
        )
        self.assertIn('if [[ "$build_current" != "true" ]]', prebuild)
        self.assertIn("exit 1", prebuild)

        prepublish = workflow.split(
            "      - name: Check whether this build is still current before publishing", 1
        )[1].split("\n      - name:", 1)[0]
        self.assertIn(
            'build_current="$(bash scripts/check-build-freshness.sh "$GITHUB_SHA" core-only)"',
            prepublish,
        )
        self.assertIn('echo "build=$build_current" >> "$GITHUB_OUTPUT"', prepublish)
        self.assertIn('if [[ "$build_current" != "true" ]]', prepublish)
        self.assertIn("exit 1", prepublish)

    def test_push_trigger_is_limited_to_app_and_shipped_smoke_inputs(self):
        workflow = WORKFLOW.read_text()
        push_paths = workflow.split("  push:", 1)[1].split("  workflow_dispatch:", 1)[0]
        self.assertIn("paths:", push_paths)
        for path in (
            "'src/**'",
            "'iSteam.xcodeproj/**'",
            "'scripts/validate-core-only-ipa.sh'",
            "'scripts/tests/test_hybrid_xchg_smoke_elf.py'",
            "'scripts/tests/test_hybrid_runtime_smoke_elf.py'",
            "'scripts/tests/test_hybrid_stdin_smoke_elf.py'",
            "'scripts/build_hybrid_fileio_smoke_elf.py'",
            "'scripts/tests/test_hybrid_fileio_smoke_elf.py'",
            "'scripts/tests/test_core_only_workflow.py'",
            "'scripts/tests/test_build_freshness.py'",
            "'LICENSE'",
            "'LICENSES/**'",
            "'THIRD_PARTY_NOTICES.md'",
            "'.reuse/dep5'",
            "'scripts/package-license-notices.sh'",
            "'scripts/verify-ipa-legal-notices.sh'",
            "'scripts/tests/test_native_guest_machine_smoke.swift'",
            "'scripts/tests/test_guest_memory_cabi.swift'",
            "'scripts/tests/test_linux_fileio_transactions.swift'",
            "'scripts/tests/test_linux_syscall_dispatcher.swift'",
            "'scripts/tests/test_linux_elf_runtime_initialization.py'",
            "'scripts/tests/test_ios_jit_memory_contract.py'",
        ):
            self.assertIn(path, push_paths)
        self.assertNotIn("'scripts/tests/**'", push_paths)
        self.assertNotIn("'scripts/validate-qemu-source.py'", push_paths)
        self.assertNotIn("docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md", push_paths)

    def test_core_only_validator_rejects_embedded_qemu_runtime(self):
        validator = VALIDATOR.read_text()
        self.assertIn("lipo -verify_arch arm64", validator)
        self.assertIn("CFBundleSupportedPlatforms", validator)
        self.assertIn("BUILD_PLATFORM", validator)
        self.assertIn('"IOS"', validator)
        self.assertIn('"2"', validator)
        self.assertNotIn("grep -A5 'LC_BUILD_VERSION'", validator)
        self.assertIn("QEMU runtime content found", validator)
        self.assertIn("QEMU_EFI", validator)
        self.assertIn("otool -L", validator)
        self.assertIn("embedded.mobileprovision", validator)
        self.assertIn("CFBundleShortVersionString", validator)
        self.assertIn("CFBundleVersion", validator)
        self.assertIn("does not match expected", validator)

    def test_document_explains_scope_and_signing(self):
        doc = DOC.read_text()
        self.assertIn("no QEMU runtime", doc)
        self.assertIn("SideStore", doc)
        self.assertIn("full-system VM", doc)
        self.assertIn("Akatsubaki-Emu-CoreOnly-iOS.ipa.sha256", doc)
        self.assertIn("KENRAN_BUTO_FILE_IO_CREATED", doc)
        self.assertIn("KENRAN_BUTO_FILE_IO_PERSISTED", doc)
        self.assertIn("launch the same Library entry twice", doc)
