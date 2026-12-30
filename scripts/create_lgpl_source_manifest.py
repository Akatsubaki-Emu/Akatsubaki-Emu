#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
"""Create a hash-bound LGPL source manifest from the completed QEMU link map."""

import hashlib
import json
import re
import sys
from pathlib import Path, PurePosixPath


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    if len(sys.argv) != 6:
        raise ValueError("expected UTM root, staging directory, license manifest, link map and UTM revision")
    root, stage = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    license_path, map_path = Path(sys.argv[3]).resolve(), Path(sys.argv[4]).resolve()
    revision = sys.argv[5]
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("UTM revision must be a full 40-character Git commit SHA")
    license_data = json.loads(license_path.read_text(encoding="utf-8"))
    mapping = json.loads(map_path.read_text(encoding="utf-8"))
    if license_data.get("qemu_link_map_source_inventory_complete") is not True:
        raise ValueError("QEMU JIT/TCI linked-object source inventory is incomplete")
    if license_data.get("qemu_link_map_source_mapping") != mapping:
        raise ValueError("standalone link map differs from the license-manifest mapping")
    if not {"JIT", "TCI"}.issubset(mapping):
        raise ValueError("link map must contain both JIT and TCI variants")

    records = []
    for variant in ("JIT", "TCI"):
        group = mapping[variant]
        if group.get("complete") is not True or not isinstance(group.get("objects"), list):
            raise ValueError(f"{variant} link-map source inventory is incomplete")
        for item in group["objects"]:
            expression = str(item.get("effective_license") or "")
            if "LGPL-" not in expression.upper():
                continue
            if item.get("status") != "mapped":
                raise ValueError(f"LGPL object lacks a unique source mapping: {variant}: {item.get('linked_object')}")
            raw = item.get("source_path")
            if not isinstance(raw, str) or not raw:
                raise ValueError(f"LGPL object lacks a source path: {variant}: {item.get('linked_object')}")
            candidate = Path(raw)
            if candidate.is_absolute():
                relative = candidate.resolve().relative_to(root).as_posix()
            else:
                posix = PurePosixPath(raw)
                if posix.is_absolute() or posix.as_posix() != raw or any(p in {"", ".", ".."} for p in posix.parts) or "\\" in raw:
                    raise ValueError(f"unsafe link-map source path: {raw}")
                relative = posix.as_posix()
            source = (root / relative).resolve()
            source.relative_to(root)
            if not source.is_file():
                raise ValueError(f"linked source file is missing: {raw}")
            if relative.startswith("build-iOS-arm64/qemu-10.0.12-utm/"):
                archived = "qemu/JIT/" + relative[len("build-iOS-arm64/qemu-10.0.12-utm/"):]
            elif relative.startswith("build-iOS-TCI-arm64/qemu-10.0.12-utm/"):
                archived = "qemu/TCI/" + relative[len("build-iOS-TCI-arm64/qemu-10.0.12-utm/"):]
            else:
                archived = "utm/" + relative
            archived_file = stage / archived
            if not archived_file.is_file():
                raise ValueError(f"linked source is absent from source archive: {raw} -> {archived}")
            actual = digest(archived_file)
            expected = item.get("source_sha256")
            if not isinstance(expected, str) or not re.fullmatch(r"[0-9a-f]{64}", expected) or actual != expected:
                raise ValueError(f"linked LGPL source SHA-256 mismatch: {variant}: {raw}")
            records.append({
                "variant": variant,
                "linked_object": item.get("linked_object"),
                "linked_archive": item.get("archive_path"),
                "archive_member": item.get("archive_member"),
                "effective_license": expression,
                "license_basis": item.get("license_basis"),
                "source_path": raw,
                "archive_source_path": archived,
                "source_sha256": actual,
            })

    submodule_file = stage / "utm/SUBMODULES.txt"
    submodules = [line.strip() for line in submodule_file.read_text(encoding="utf-8").splitlines() if line.strip()]
    output = {
        "schema_version": 1,
        "utm_revision": revision,
        "utm_submodules": submodules,
        "license_manifest_sha256": digest(license_path),
        "link_map_inventory_sha256": digest(map_path),
        "license_file_count": len(license_data.get("license_files", [])),
        "copied_license_file_count": len(license_data.get("copied_license_files", [])),
        "linked_lgpl_object_count": len(records),
        "linked_lgpl_objects": records,
        "runtime_libraries": license_data.get("runtime_libraries", []),
        "source_roots": ["qemu/JIT", "qemu/TCI", "utm/utm_build", "utm/scripts"],
        "dynamic_library_replaceability_review_required": True,
        "review_status": "SOURCE_HASHES_VERIFIED; QUALIFIED DISTRIBUTION REVIEW REQUIRED",
    }
    (stage / "LGPL-SOURCE-MANIFEST.json").write_text(json.dumps(output, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"LGPL source manifest error: {error}", file=sys.stderr)
        raise SystemExit(1)
