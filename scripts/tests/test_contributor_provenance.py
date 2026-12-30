import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

from audit_contributor_provenance import AuditError, build_report  # noqa: E402

OWNER = "265929852+xthrx-chu@users.noreply.github.com"
OWNER2 = "chantinlongxthrx@gmail.com"


def git(root, *args, env=None):
    return subprocess.run(
        ["git", "-C", str(root), *args],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
    )


def commit(root, author, author_email, committer="Tinlong", committer_email=OWNER, paths=None):
    env = os.environ.copy()
    env.update({
        "GIT_AUTHOR_NAME": author,
        "GIT_AUTHOR_EMAIL": author_email,
        "GIT_COMMITTER_NAME": committer,
        "GIT_COMMITTER_EMAIL": committer_email,
    })
    if paths is None:
        git(root, "add", "-A", env=env)
    else:
        git(root, "add", "--", *paths, env=env)
    git(root, "commit", "-m", f"commit by {author}", env=env)
    return git(root, "rev-parse", "HEAD").stdout.decode().strip()


class ContributorProvenanceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        git(self.root, "init", "-q")
        git(self.root, "config", "user.name", "fallback")
        git(self.root, "config", "user.email", OWNER)
        self.registry = self.root / "rights.json"
        self.registry.write_text(json.dumps({
            "schema_version": 1,
            "identities": [
                {
                    "email": OWNER,
                    "status": "owner-confirmed",
                    "evidence": "Explicit project-owner confirmation on 2026-12-30.",
                },
                {
                    "email": OWNER2,
                    "status": "owner-confirmed",
                    "evidence": "Explicit project-owner confirmation on 2026-12-30.",
                },
            ],
        }), encoding="utf-8")

    def tearDown(self):
        self.temp.cleanup()

    def test_author_not_committer_determines_provenance_and_otto(self):
        (self.root / "a.swift").write_text("a", encoding="utf-8")
        commit(self.root, "Otto", OWNER)
        (self.root / "b.swift").write_text("b", encoding="utf-8")
        commit(self.root, "Otto", "otto@example.org", committer="Tinlong", committer_email=OWNER)
        head = git(self.root, "rev-parse", "HEAD").stdout.decode().strip()

        report = build_report(self.root, head, "refs/heads/main", self.registry)

        self.assertEqual(report["summary"]["commit_count"], 2)
        self.assertEqual(report["summary"]["otto_labelled_commit_count"], 2)
        self.assertEqual(report["summary"]["owner_confirmed_otto_commit_count"], 1)
        self.assertEqual(report["summary"]["unresolved_otto_commit_count"], 1)
        self.assertEqual(report["summary"]["unresolved_author_identity_count"], 1)

    def test_rename_paths_and_current_presence_are_recorded(self):
        (self.root / "old.txt").write_text("same", encoding="utf-8")
        commit(self.root, "Owner", OWNER)
        git(self.root, "mv", "old.txt", "new.txt")
        commit(self.root, "Owner", OWNER)
        head = git(self.root, "rev-parse", "HEAD").stdout.decode().strip()

        report = build_report(self.root, head, "refs/heads/main", self.registry)
        rename_records = [
            item
            for identity in report["identities"]
            for commit_record in identity["commits"]
            for item in commit_record["files"]
            if item["status"].startswith("R")
        ]

        self.assertTrue(rename_records)
        self.assertEqual(rename_records[0]["old_path"], "old.txt")
        self.assertEqual(rename_records[0]["path"], "new.txt")
        self.assertTrue(rename_records[0]["current_path_exists"])

    def test_permission_grant_must_cover_exact_identity_contribution(self):
        (self.root / "x.txt").write_text("x", encoding="utf-8")
        commit(self.root, "External Author", "external@example.org", paths=["x.txt"])
        evidence = self.root / "docs/licensing/permissions/external.md"
        evidence.parent.mkdir(parents=True)
        evidence.write_text("Explicit permission record", encoding="utf-8")
        self.registry.write_text(json.dumps({
            "schema_version": 1,
            "identities": [
                {
                    "email": OWNER,
                    "status": "owner-confirmed",
                    "evidence": "Explicit project-owner confirmation on 2026-12-30.",
                },
                {
                    "email": OWNER2,
                    "status": "owner-confirmed",
                    "evidence": "Explicit project-owner confirmation on 2026-12-30.",
                },
                {
                    "email": "external@example.org",
                    "status": "permission-granted",
                    "evidence_path": "docs/licensing/permissions/external.md",
                    "scope": [git(self.root, "rev-parse", "HEAD").stdout.decode().strip()],
                },
            ],
        }), encoding="utf-8")
        head = git(self.root, "rev-parse", "HEAD").stdout.decode().strip()

        report = build_report(self.root, head, "refs/heads/main", self.registry)
        external = next(item for item in report["identities"] if item["author_email"] == "external@example.org")

        self.assertEqual(external["status"], "permission-granted")
        self.assertEqual(report["summary"]["unresolved_author_identity_count"], 0)

    def test_permission_scope_that_does_not_cover_contribution_is_rejected(self):
        (self.root / "x.txt").write_text("x", encoding="utf-8")
        commit(self.root, "External Author", "external@example.org", paths=["x.txt"])
        evidence = self.root / "docs/licensing/permissions/external.md"
        evidence.parent.mkdir(parents=True)
        evidence.write_text("Explicit permission record", encoding="utf-8")
        self.registry.write_text(json.dumps({
            "schema_version": 1,
            "identities": [
                {
                    "email": OWNER,
                    "status": "owner-confirmed",
                    "evidence": "Explicit project-owner confirmation on 2026-12-30.",
                },
                {
                    "email": OWNER2,
                    "status": "owner-confirmed",
                    "evidence": "Explicit project-owner confirmation on 2026-12-30.",
                },
                {
                    "email": "external@example.org",
                    "status": "permission-granted",
                    "evidence_path": "docs/licensing/permissions/external.md",
                    "scope": ["unrelated.c"],
                },
            ],
        }), encoding="utf-8")
        head = git(self.root, "rev-parse", "HEAD").stdout.decode().strip()

        with self.assertRaises(AuditError):
            build_report(self.root, head, "refs/heads/main", self.registry)

    def test_committer_identity_does_not_clear_unknown_author(self):
        (self.root / "x.txt").write_text("x", encoding="utf-8")
        commit(self.root, "Unknown Agent", "unknown@example.org", committer="Tinlong", committer_email=OWNER, paths=["x.txt"])
        head = git(self.root, "rev-parse", "HEAD").stdout.decode().strip()

        report = build_report(self.root, head, "refs/heads/main", self.registry)

        self.assertEqual(report["summary"]["unresolved_author_identity_count"], 1)


if __name__ == "__main__":
    unittest.main()
