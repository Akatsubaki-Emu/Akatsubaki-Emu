import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
import sys
sys.path.insert(0, str(ROOT / "scripts"))

from refresh_vendor_exclusion_metadata import refresh_source  # noqa: E402
from vendor_upstream_sources import (  # noqa: E402
    validate_excluded_path_bindings,
    validate_exclusion_metadata,
)


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    ).stdout.strip()


class VendorExclusionMetadataTests(unittest.TestCase):
    def make_upstream(self, root: Path) -> tuple[Path, str]:
        repo = root / "upstream"
        repo.mkdir()
        git(repo, "init", "-q")
        git(repo, "config", "user.name", "Fixture")
        git(repo, "config", "user.email", "fixture@example.org")
        (repo / "src").mkdir()
        (repo / "src/file.c").write_text("int file(void) { return 1; }\n", encoding="utf-8")
        (repo / "test/nested").mkdir(parents=True)
        (repo / "test/nested/test.c").write_text("int test(void) { return 0; }\n", encoding="utf-8")
        git(repo, "add", "-A")
        git(repo, "commit", "-m", "fixture")
        return repo, git(repo, "rev-parse", "HEAD")

    def test_refresh_binds_blob_and_tree_exclusions_to_exact_git_objects(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            upstream, commit = self.make_upstream(root)
            source = {
                "name": "fixture",
                "repository": str(upstream),
                "commit": commit,
                "excluded_paths": ["src/file.c", "test"],
                "excluded_path_blobs": {},
                "excluded_path_modes": {},
                "excluded_path_sizes": {},
                "excluded_path_licenses": {
                    "src/file.c": "MIT",
                    "test": "NOASSERTION",
                },
                "exclusion_reasons": {
                    "src/file.c": "fixture exact file exclusion",
                    "test": "fixture complete directory exclusion",
                },
            }

            changed = refresh_source(source)
            self.assertEqual(set(changed), {"src/file.c", "test"})
            self.assertEqual(source["excluded_path_modes"]["src/file.c"], "100644")
            self.assertEqual(source["excluded_path_modes"]["test"], "040000")
            self.assertEqual(
                source["excluded_path_blobs"]["src/file.c"],
                git(upstream, "rev-parse", f"{commit}:src/file.c"),
            )
            self.assertEqual(
                source["excluded_path_blobs"]["test"],
                git(upstream, "rev-parse", f"{commit}:test"),
            )
            self.assertEqual(
                source["excluded_path_sizes"]["test"],
                int(git(upstream, "cat-file", "-s", f"{commit}:test")),
            )
            validate_exclusion_metadata(source)

            checkout = root / "checkout"
            checkout.mkdir()
            git(checkout, "init", "-q")
            git(checkout, "remote", "add", "origin", str(upstream))
            git(checkout, "fetch", "--depth=1", "origin", commit)
            validate_excluded_path_bindings(checkout, source, "FETCH_HEAD")

    def test_sdl3_path_specific_license_overrides_are_explicit(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            upstream, commit = self.make_upstream(root)
            source = {
                "name": "sdl3",
                "repository": str(upstream),
                "commit": commit,
                "excluded_paths": ["test"],
                "excluded_path_blobs": {},
                "excluded_path_modes": {},
                "excluded_path_sizes": {},
                "excluded_path_licenses": {},
                "exclusion_reasons": {"test": "test assets are excluded as a subtree"},
            }
            refresh_source(source)
            self.assertEqual(source["excluded_path_licenses"]["test"], "NOASSERTION")

    def test_refresh_refuses_missing_exclusion_reasons(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            upstream, commit = self.make_upstream(root)
            source = {
                "name": "fixture",
                "repository": str(upstream),
                "commit": commit,
                "excluded_paths": ["test"],
                "excluded_path_blobs": {},
                "excluded_path_modes": {},
                "excluded_path_sizes": {},
                "excluded_path_licenses": {},
                "exclusion_reasons": {},
            }
            with self.assertRaisesRegex(Exception, "exclusion reasons"):
                refresh_source(source)


if __name__ == "__main__":
    unittest.main()
