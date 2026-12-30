#!/usr/bin/env python3
"""Refresh exact Git object bindings for explicitly excluded upstream paths.

Blob paths are bound to blob IDs; directory exclusions are bound to Git tree
IDs. Existing metadata is never silently rewritten when it disagrees with the
pinned upstream commit. Missing licence labels are filled only by explicit
path-specific policy; otherwise they remain NOASSERTION.
"""
from __future__ import annotations

import argparse
import json
import subprocess
import tempfile
from pathlib import Path
from typing import Any

LICENSE_OVERRIDES = {
    ("sdl3", "src/hidapi/LICENSE-gpl3.txt"): "GPL-3.0-only",
    ("sdl3", "src/hidapi/LICENSE-orig.txt"): "LicenseRef-HIDAPI-Original",
    ("sdl3", "test"): "NOASSERTION",
}


class RefreshError(RuntimeError):
    pass


def run_git(repo: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )
    if result.returncode:
        raise RefreshError(result.stderr.strip() or f"git command failed: {args}")
    return result.stdout.strip()


def upstream_object(repo: Path, commit: str, path: str) -> dict[str, Any]:
    try:
        object_id = run_git(repo, "rev-parse", f"{commit}:{path}")
        object_type = run_git(repo, "cat-file", "-t", object_id)
        size = int(run_git(repo, "cat-file", "-s", object_id))
    except (RefreshError, ValueError) as error:
        raise RefreshError(f"cannot resolve excluded upstream path {path} at {commit}") from error

    if object_type == "tree":
        mode = "040000"
    elif object_type == "blob":
        records = run_git(repo, "ls-tree", "-z", commit, "--", path)
        matches = []
        for record in records.split("\0"):
            if not record:
                continue
            metadata, returned_path = record.split("\t", 1)
            if returned_path == path:
                matches.append(metadata.split(" ", 2))
        if len(matches) != 1:
            raise RefreshError(f"excluded blob does not have one exact Git tree entry: {path}")
        mode, returned_type, returned_id = matches[0]
        if returned_type != "blob" or returned_id != object_id or mode not in {"100644", "100755", "120000"}:
            raise RefreshError(f"excluded blob tree metadata is inconsistent: {path}")
    else:
        raise RefreshError(f"excluded path must resolve to a blob or tree, got {object_type}: {path}")

    return {"object_id": object_id, "mode": mode, "size": size}


def refresh_source(source: dict[str, Any]) -> list[str]:
    paths = source.get("excluded_paths", [])
    if not paths:
        return []
    maps = {
        "excluded_path_blobs": source.setdefault("excluded_path_blobs", {}),
        "excluded_path_modes": source.setdefault("excluded_path_modes", {}),
        "excluded_path_sizes": source.setdefault("excluded_path_sizes", {}),
        "excluded_path_licenses": source.setdefault("excluded_path_licenses", {}),
    }
    reasons = source.get("exclusion_reasons", {})
    if set(reasons) != set(paths):
        raise RefreshError(f"exclusion reasons must cover every path exactly once: {source['name']}")

    missing = [
        path for path in paths
        if any(path not in mapping for mapping in maps.values())
    ]
    extras = [
        (key, path) for key, mapping in maps.items()
        for path in mapping if path not in paths
    ]
    if extras:
        raise RefreshError(f"exclusion metadata contains undeclared paths: {source['name']}: {extras[:5]}")
    if not missing:
        return []

    with tempfile.TemporaryDirectory(prefix="akatsubaki-exclusion-bindings-") as temp:
        checkout = Path(temp) / "upstream"
        checkout.mkdir()
        run_git(checkout, "init", "-q")
        run_git(checkout, "remote", "add", "origin", source["repository"])
        run_git(checkout, "fetch", "--depth=1", "origin", source["commit"])
        ref = "FETCH_HEAD"

        changed = []
        for path in missing:
            actual = upstream_object(checkout, ref, path)
            expected_values = {
                "excluded_path_blobs": actual["object_id"],
                "excluded_path_modes": actual["mode"],
                "excluded_path_sizes": actual["size"],
            }
            for key, value in expected_values.items():
                existing = maps[key].get(path)
                if existing is not None and existing != value:
                    raise RefreshError(
                        f"existing exclusion binding disagrees with upstream: {source['name']}:{path}:{key}: "
                        f"expected {existing!r}, actual {value!r}"
                    )
                maps[key][path] = value

            license_id = maps["excluded_path_licenses"].get(path)
            if license_id is None:
                license_id = LICENSE_OVERRIDES.get((source["name"], path), "NOASSERTION")
                maps["excluded_path_licenses"][path] = license_id
            changed.append(path)

    for key, mapping in maps.items():
        if set(mapping) != set(paths):
            raise RefreshError(f"{key} does not map every excluded path exactly once: {source['name']}")
    return changed


def refresh_manifest(root: Path, manifest_path: Path, write: bool = True) -> dict[str, Any]:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    updated = {}
    for source in manifest.get("sources", []):
        paths = refresh_source(source)
        if paths:
            updated[source["name"]] = paths
    if updated and write:
        manifest_path.write_text(
            json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
    if updated and not write:
        raise RefreshError(f"exclusion metadata is incomplete: {updated}")
    return {"updated": updated, "sources": len(manifest.get("sources", []))}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=Path.cwd())
    parser.add_argument("--manifest", type=Path, default=Path("third_party/upstream/manifest.json"))
    parser.add_argument("--check", action="store_true", help="fail if any exclusion metadata is missing")
    args = parser.parse_args()
    root = args.repo_root.resolve()
    manifest_path = args.manifest if args.manifest.is_absolute() else root / args.manifest
    result = refresh_manifest(root, manifest_path, write=not args.check)
    print(json.dumps(result, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
