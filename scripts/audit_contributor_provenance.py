#!/usr/bin/env python3
"""Generate a reproducible commit/path-level contributor-rights audit.

Git author and committer metadata is discovery evidence only. It is not proof
of copyright ownership or permission. Only the two explicitly owner-confirmed
author email addresses below are automatically resolved.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

OWNER_CONFIRMED_EMAILS = {
    "265929852+xthrx-chu@users.noreply.github.com",
    "chantinlongxthrx@gmail.com",
}
RESOLVED_STATUSES = {"permission-granted", "replaced", "removed"}
HISTORICAL_COUNTS = {
    "commit_records": 3234,
    "otto_labelled_commits": 61,
    "owner_confirmed_otto_commits": 2,
    "unresolved_otto_commits": 59,
    "unresolved_contributor_identities": 124,
}


class AuditError(RuntimeError):
    pass


def git(root: Path, *args: str, binary: bool = False) -> str | bytes:
    result = subprocess.run(
        ["git", "-C", str(root), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode:
        error = result.stderr.decode("utf-8", "replace").strip()
        raise AuditError(f"git {' '.join(args)} failed: {error}")
    return result.stdout if binary else result.stdout.decode("utf-8", "replace")


def normalize_email(value: str) -> str:
    return value.strip().casefold()


def normalize_name(value: str) -> str:
    return re.sub(r"\s+", " ", value.strip()).casefold()


def identity_key(name: str, email: str) -> str:
    email = normalize_email(email)
    return f"email:{email}" if email else f"name:{normalize_name(name)}"


def parse_changed_paths(raw: bytes, root: Path) -> list[dict[str, Any]]:
    tokens = raw.split(b"\0")
    result: list[dict[str, Any]] = []
    index = 0
    while index < len(tokens) and tokens[index]:
        status = tokens[index].decode("ascii", "replace")
        index += 1
        if status.startswith(("R", "C")):
            if index + 1 >= len(tokens):
                raise AuditError("truncated rename/copy record from git diff-tree")
            old_path = tokens[index].decode("utf-8", "surrogateescape")
            path = tokens[index + 1].decode("utf-8", "surrogateescape")
            index += 2
        else:
            if index >= len(tokens):
                raise AuditError("truncated path record from git diff-tree")
            old_path = None
            path = tokens[index].decode("utf-8", "surrogateescape")
            index += 1
        result.append({
            "status": status,
            "path": path,
            "old_path": old_path,
            "current_path_exists": os.path.lexists(root / path),
            "old_path_exists": os.path.lexists(root / old_path) if old_path else None,
        })
    return result


def load_registry(path: Path, root: Path) -> dict[str, dict[str, Any]]:
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise AuditError(f"cannot read contributor-rights registry {path}: {error}") from error
    if document.get("schema_version") != 1 or not isinstance(document.get("identities"), list):
        raise AuditError("contributor-rights registry must use schema_version 1 and an identities array")

    registry: dict[str, dict[str, Any]] = {}
    for entry in document["identities"]:
        if not isinstance(entry, dict):
            raise AuditError("every contributor-rights entry must be an object")
        email = normalize_email(str(entry.get("email", "")))
        key = f"email:{email}" if email else str(entry.get("identity_key", "")).strip()
        if not key or key in registry:
            raise AuditError(f"empty or duplicate contributor-rights identity: {key!r}")
        status = entry.get("status")
        if status == "owner-confirmed":
            if not email or email not in OWNER_CONFIRMED_EMAILS or key != f"email:{email}":
                raise AuditError(f"owner-confirmed status is not permitted for {key}")
            if not str(entry.get("evidence", "")).strip():
                raise AuditError(f"owner-confirmed identity lacks explicit evidence: {key}")
        elif status in RESOLVED_STATUSES:
            evidence_path = str(entry.get("evidence_path", "")).strip()
            if not evidence_path or not (root / evidence_path).is_file():
                raise AuditError(f"resolved identity lacks a tracked evidence file: {key}")
            if status == "permission-granted":
                scope = entry.get("scope")
                if not isinstance(scope, list) or not scope or any(not isinstance(item, str) or not item.strip() for item in scope):
                    raise AuditError(f"permission grant requires exact commit/path scope: {key}")
            else:
                if not re.fullmatch(r"[0-9a-f]{40,64}", str(entry.get("resolution_commit", ""))):
                    raise AuditError(f"{status} identity requires a full resolution_commit: {key}")
                paths = entry.get("resolved_paths")
                if not isinstance(paths, list) or not paths or any(not isinstance(item, str) or not item.strip() for item in paths):
                    raise AuditError(f"{status} identity requires exact resolved_paths: {key}")
        else:
            raise AuditError(f"unsupported contributor-rights status for {key}: {status!r}")
        registry[key] = entry

    for email in OWNER_CONFIRMED_EMAILS:
        key = f"email:{email}"
        if registry.get(key, {}).get("status") != "owner-confirmed":
            raise AuditError(f"explicit owner confirmation is missing from registry: {email}")
    return registry


def collect_history(root: Path, head: str) -> tuple[list[dict[str, Any]], dict[str, dict[str, Any]]]:
    if git(root, "rev-parse", "--is-shallow-repository").strip() == "true":
        raise AuditError("complete non-shallow Git history is required for contributor provenance")
    shas = git(root, "rev-list", "--reverse", head).splitlines()
    if not shas:
        raise AuditError("no commits are reachable from the requested main commit")

    commits: list[dict[str, Any]] = []
    identities: dict[str, dict[str, Any]] = {}
    for sha in shas:
        fields = git(
            root, "show", "-s",
            "--format=%H%x1f%an%x1f%ae%x1f%cn%x1f%ce%x1f%aI%x1f%s",
            sha,
        ).rstrip("\n").split("\x1f", 6)
        if len(fields) != 7:
            raise AuditError(f"could not parse commit author metadata: {sha}")
        _, author_name, author_email, committer_name, committer_email, authored_at, subject = fields
        raw = git(
            root, "diff-tree", "--root", "--no-commit-id", "--name-status",
            "-r", "-M", "-C", "-z", sha, binary=True,
        )
        assert isinstance(raw, bytes)
        files = parse_changed_paths(raw, root)
        key = identity_key(author_name, author_email)
        identity = identities.setdefault(key, {
            "identity_key": key,
            "author_email": normalize_email(author_email) or None,
            "names": set(),
            "commit_shas": [],
            "otto_commit_shas": [],
            "commits": [],
        })
        identity["names"].add(author_name)
        identity["commit_shas"].append(sha)
        is_otto = normalize_name(author_name) == "otto"
        if is_otto:
            identity["otto_commit_shas"].append(sha)
        record = {
            "sha": sha,
            "author_name": author_name,
            "author_email": normalize_email(author_email) or None,
            "committer_name": committer_name,
            "committer_email": normalize_email(committer_email) or None,
            "authored_at": authored_at,
            "subject": subject,
            "otto_labelled": is_otto,
            "files": files,
        }
        identity["commits"].append(record)
        commits.append(record)
    return commits, identities


def build_report(root: Path, head: str, ref: str, registry_path: Path) -> dict[str, Any]:
    root = root.resolve()
    actual_head = git(root, "rev-parse", "--verify", f"{head}^{{commit}}").strip()
    checked_out = git(root, "rev-parse", "HEAD").strip()
    if actual_head != checked_out:
        raise AuditError(f"requested head {actual_head} differs from checkout HEAD {checked_out}")
    if ref != "refs/heads/main":
        raise AuditError(f"provenance audit must run on refs/heads/main, got {ref!r}")

    registry = load_registry(registry_path, root)
    commits, identities = collect_history(root, actual_head)
    by_sha = {item["sha"]: item for item in commits}
    unresolved_keys: list[str] = []
    output_identities: list[dict[str, Any]] = []
    unresolved_otto = 0
    owner_otto = 0
    missing_paths: list[dict[str, str]] = []

    for commit in commits:
        for item in commit["files"]:
            if item["status"][0] != "D" and not item["current_path_exists"]:
                missing_paths.append({"commit": commit["sha"], "path": item["path"], "status": item["status"]})

    for key, identity in identities.items():
        entry = registry.get(key)
        email = identity["author_email"] or ""
        identity_paths = {
            path
            for commit in identity["commits"]
            for item in commit["files"]
            for path in (item["path"], item.get("old_path"))
            if path
        }
        if email in OWNER_CONFIRMED_EMAILS:
            if not entry or entry.get("status") != "owner-confirmed":
                raise AuditError(f"owner identity is not correctly recorded: {email}")
            status, evidence = "owner-confirmed", entry["evidence"]
        elif entry and entry.get("status") == "permission-granted":
            scope = set(entry["scope"])
            if not (scope.intersection(identity["commit_shas"]) or scope.intersection(identity_paths)):
                raise AuditError(f"permission scope does not cover contributions by {key}")
            status, evidence = "permission-granted", entry["evidence_path"]
        elif entry and entry.get("status") in {"replaced", "removed"}:
            resolution_sha = entry["resolution_commit"]
            if resolution_sha not in by_sha:
                raise AuditError(f"resolution commit is not reachable from main for {key}")
            resolved_paths = set(entry["resolved_paths"])
            resolution_paths = {
                path
                for item in by_sha[resolution_sha]["files"]
                for path in (item["path"], item.get("old_path"))
                if path
            }
            if not resolved_paths.issubset(identity_paths) or not resolved_paths.issubset(resolution_paths):
                raise AuditError(f"resolution commit does not cover the declared contribution paths for {key}")
            status, evidence = entry["status"], entry["evidence_path"]
        else:
            status, evidence = "unresolved", None

        otto_count = len(identity["otto_commit_shas"])
        if status == "unresolved":
            unresolved_keys.append(key)
            unresolved_otto += otto_count
        elif status == "owner-confirmed":
            owner_otto += otto_count
        output_identities.append({
            "identity_key": key,
            "author_email": email or None,
            "names": sorted(identity["names"]),
            "status": status,
            "rights_evidence": evidence,
            "commit_count": len(identity["commit_shas"]),
            "otto_labelled_commit_count": otto_count,
            "commit_shas": identity["commit_shas"],
            "commits": identity["commits"],
        })

    output_identities.sort(key=lambda item: (item["status"] != "unresolved", item["author_email"] or "", item["identity_key"]))
    return {
        "schema_version": 1,
        "project": "Akatsubaki Emu",
        "policy": "Git author/committer metadata is discovery evidence only, never proof of copyright ownership or permission.",
        "audited_ref": ref,
        "head_sha": actual_head,
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "historical_inventory_reference": "Akatsubaki Emu message board: 2026-12-11 Otto contribution rights audit",
        "historical_counts": HISTORICAL_COUNTS,
        "summary": {
            "commit_count": len(commits),
            "author_identity_count": len(identities),
            "unresolved_author_identity_count": len(unresolved_keys),
            "owner_confirmed_author_identity_count": sum(1 for item in output_identities if item["status"] == "owner-confirmed"),
            "permission_granted_identity_count": sum(1 for item in output_identities if item["status"] == "permission-granted"),
            "replaced_identity_count": sum(1 for item in output_identities if item["status"] == "replaced"),
            "removed_identity_count": sum(1 for item in output_identities if item["status"] == "removed"),
            "otto_labelled_commit_count": sum(1 for item in commits if item["otto_labelled"]),
            "owner_confirmed_otto_commit_count": owner_otto,
            "unresolved_otto_commit_count": unresolved_otto,
            "changed_file_record_count": sum(len(item["files"]) for item in commits),
            "changed_paths_absent_from_current_tree": len(missing_paths),
        },
        "identities": output_identities,
        "changed_paths_absent_from_current_tree": missing_paths,
        "unresolved_identity_keys": unresolved_keys,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=Path.cwd())
    parser.add_argument("--head", required=True)
    parser.add_argument("--ref", required=True)
    parser.add_argument("--rights-registry", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    try:
        report = build_report(args.repo_root, args.head, args.ref, args.rights_registry)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    except AuditError as error:
        print(f"::error::{error}", file=sys.stderr)
        return 2
    print(json.dumps(report["summary"], sort_keys=True))
    return 0 if report["summary"]["unresolved_author_identity_count"] == 0 else 2


if __name__ == "__main__":
    raise SystemExit(main())
