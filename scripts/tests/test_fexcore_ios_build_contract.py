from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "build_fexcore_ios.sh"
WORKFLOW = ROOT / ".github" / "workflows" / "build-fexcore-ios.yml"
DOC = ROOT / "docs" / "FEXCORE_IOS_FORK_BUILD.md"
PIN = "c306f03fb5b5fdc82844b6884ed6c63db2de9ce3"
FEXCORE_TREE_PIN = "1e27ee900e2cfebe6e42720f222b3fd5795f01a6"


class FEXCoreIOSBuildContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.script = SCRIPT.read_text(encoding="utf-8")
        cls.workflow = WORKFLOW.read_text(encoding="utf-8")
        cls.doc = DOC.read_text(encoding="utf-8")
        cls.notices = (ROOT / "THIRD_PARTY_NOTICES.md").read_text(encoding="utf-8")

    def test_workflow_uses_one_pinned_recursive_source_revision(self):
        self.assertIn(f"ref: {PIN}", self.workflow)
        self.assertIn("repository: FEX-Emu/FEX", self.workflow)
        self.assertNotIn("willfaust/FEX", self.workflow)
        self.assertIn("submodules: recursive", self.workflow)
        self.assertIn("runs-on: xcode-27", self.workflow)
        self.assertIn("workflow_dispatch:", self.workflow)
        self.assertNotIn("concurrency:", self.workflow)
        self.assertNotIn("if: github.ref == 'refs/heads/main'", self.workflow)
        self.assertIn("Require main branch", self.workflow)
        self.assertIn('if [ "$GITHUB_REF" != "refs/heads/main" ]; then', self.workflow)
        self.assertIn("retention-days: 7", self.workflow)
        self.assertIn("not a release", self.workflow)

    def test_build_targets_and_archives_match_fexcore_dependency_graph(self):
        self.assertIn(f'FEX_PIN="{PIN}"', self.script)
        self.assertIn(f'FEXCORE_TREE_PIN="{FEXCORE_TREE_PIN}"', self.script)
        self.assertIn('FEX_SOURCE_REPO="https://github.com/FEX-Emu/FEX"', self.script)
        self.assertIn("FEXCore source tree: %s", self.script)
        self.assertIn("FEXCore upstream baseline licence: MIT", self.script)
        self.assertIn("FEXCore Madeira contributions: GPL-3.0-or-later", self.script)
        self.assertIn("Combined app/FEXCore compatibility: BLOCKED", self.script)
        self.assertIn("Akatsubaki app licence: %s", self.script)
        self.assertIn('[[ "$app_license_id" == "GPL-2.0-only" ]] ', self.script)
        self.assertNotIn("willfaust/FEX", self.script)
        self.assertIn("CMAKE_SYSTEM_NAME=iOS", self.script)
        self.assertIn("CMAKE_OSX_ARCHITECTURES=arm64", self.script)
        for target in ("FEXCore", "FEXCore_Base", "JemallocLibs", "fmt", "cephes_128bit", "softfloat_3e", "xxhash"):
            self.assertRegex(self.script, rf"\b{re.escape(target)}\b")
        for archive in ("libFEXCore.a", "libFEXCore_Base.a", "libJemallocLibs.a", "libfmt.a", "libcephes_128bit.a", "libsoftfloat_3e.a", "libxxhash.a"):
            self.assertIn(archive, self.script)

    def test_build_checks_public_api_and_device_platform(self):
        for symbol in ("CreateNewContext", "ExecuteThread", "CreateThread", "DestroyThread"):
            self.assertIn(symbol, self.script)
        self.assertIn("vtool -show-build", self.script)
        self.assertIn("platform IOS", self.script)
        self.assertIn("LC_BUILD_VERSION", self.script)

    def test_generated_public_headers_and_license_provenance_are_packaged(self):
        for header in ("IRDefines.inc", "IRDefines_Dispatch.inc", "ConfigValues.inl", "ConfigOptions.inl", "git_version.h"):
            self.assertIn(header, self.script)
        for license in ("FEX-MIT-LICENSE.txt", "FEXCore-MIT-LICENSE.txt", "LICENSE-MADEIRA.md", "COPYING.GPL-3.0", "CONTRIBUTING.md", "FEX-GITMODULES.txt"):
            self.assertIn(license, self.script)
        self.assertIn('[[ "$(head -n 1 "$FEX_SOURCE_DIR/LICENSE")" == "MIT License" ]]', self.script)
        self.assertIn('cp "$FEX_SOURCE_DIR/LICENSE-MADEIRA.md"', self.script)
        self.assertIn('cp "$FEX_SOURCE_DIR/COPYING.GPL-3.0"', self.script)
        self.assertIn('cp "$FEX_SOURCE_DIR/CONTRIBUTING.md"', self.script)
        self.assertIn('cp "$FEX_SOURCE_DIR/FEXCore/LICENSE"', self.script)
        self.assertNotIn("Unexpected Madeira fork license file", self.script)
        self.assertNotIn("Unexpected GPL-3.0 fork license file", self.script)

    def test_apple_clear_cache_compatibility_archive_is_packaged_and_linked(self):
        self.assertIn("libFEXCoreAppleCompat.a", self.script)
        self.assertIn("sys_icache_invalidate", self.script)
        self.assertIn("xcrun --sdk iphoneos libtool -static", self.script)
        self.assertIn("dist_libraries[@]", self.script)
        self.assertIn("link_libraries.txt", self.script)
        self.assertIn("void __clear_cache(void *begin, void *end)", self.script)

    def test_consumer_probe_covers_transitive_headers_and_correct_shell_escapes(self):
        for include in ("External/fmt/include", "External/unordered_dense/include", "External/cephes/include", "External/SoftFloat-3e/include", "CodeEmitter", "FEXHeaderUtils"):
            self.assertIn(include, self.script)
        self.assertIn("External/xxhash/xxhash.h", self.script)
        self.assertIn("fexcore_ios_api_probe.cpp", self.script)
        self.assertIn("FEXCore::HostFeatures Features{}", self.script)
        self.assertIn("-fsyntax-only", self.script)
        self.assertIn("printf '%s\\n'", self.script)
        self.assertNotIn("printf '%s\\\\n'", self.script)
        lines = self.script.splitlines()
        compiler_line = next(i for i, line in enumerate(lines) if "xcrun --sdk iphoneos clang++" in line)
        self.assertTrue(lines[compiler_line].endswith("\\"))
        self.assertIn("-std=c++20", lines[compiler_line + 1])

    def test_output_paths_are_confined_before_cleanup(self):
        self.assertIn("resolve_output_dir", self.script)
        self.assertIn('[[ ! -L "$requested" ]]', self.script)
        self.assertIn("must be inside", self.script)
        self.assertIn("FEX_DIST_DIR must not overlap FEX_BUILD_DIR", self.script)
        self.assertIn('mktemp -d "$safe_temp_root/fexcore-ios-platform-check.XXXXXX"', self.script)
        self.assertLess(self.script.index('FEX_DIST_DIR="$(resolve_output_dir'), self.script.index('rm -rf "$FEX_DIST_DIR"'))
    def test_repository_build_root_cannot_be_symlinked_outside_checkout(self):
        self.assertIn('repo_root="$(cd "$ROOT" && pwd -P)"', self.script)
        self.assertIn('[[ ! -L "$repo_root/build" ]]', self.script)
        self.assertIn('[[ "$safe_build_root" == "$repo_root/build" ]]', self.script)
        self.assertIn('[[ "$safe_temp_root" != "/" ]]', self.script)
        self.assertLess(
            self.script.index('[[ ! -L "$repo_root/build" ]]'),
            self.script.index('mkdir -p "$repo_root/build"'),
        )

    def test_fexcore_license_boundary_is_fail_closed_and_not_mit_only(self):
        for marker in (
            'grep -q "GPL-3.0-or-later" "$FEX_SOURCE_DIR/LICENSE-MADEIRA.md"',
            'grep -q "2026-08-28" "$FEX_SOURCE_DIR/LICENSE-MADEIRA.md"',
            'grep -q "GPL-3.0-or-later" "$FEX_SOURCE_DIR/CONTRIBUTING.md"',
            'Akatsubaki app licence: %s',
            'Combined app/FEXCore compatibility: BLOCKED',
            'PRIVATE ENGINEERING EVALUATION ONLY; DO NOT LINK OR SHIP IN APP',
        ):
            self.assertIn(marker, self.script)
        self.assertNotIn("FEXCore subtree licence: MIT;", self.script)
        self.assertIn("GPL-3.0-or-later modifications inside FEXCore", self.doc)
        self.assertIn("GPL-2.0-only", self.doc)
        self.assertIn("PRIVATE ENGINEERING/RESEARCH ARTIFACT ONLY", self.doc)

    def test_third_party_notices_describes_fexcore_gpl3_boundary(self):
        self.assertIn("GPL-3.0-or-later modifications inside the pinned FEXCore subtree", self.notices)
        self.assertIn("PRIVATE ENGINEERING/RESEARCH ARTIFACT ONLY", self.notices)
        self.assertIn("docs/FEXCORE_IOS_FORK_BUILD.md", self.notices)
        self.assertNotIn("FEXCore subtree is upstream-identical", self.notices)
        self.assertNotIn("separate Madeira GPL-3.0-or-later Windows/ARM64EC modifications are not part of this build", self.notices)

    def test_document_does_not_claim_operational_runtime_or_kernel_boot(self):
        self.assertIn("not an operational guest runtime", self.doc)
        self.assertIn("It is not a release and is not linked into the app.", self.doc)
        self.assertIn("does not boot a Linux/Windows kernel", self.doc)
        self.assertIn("physical iPad guest execution", self.doc)


if __name__ == "__main__":
    unittest.main()
