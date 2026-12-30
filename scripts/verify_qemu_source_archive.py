#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
"""Verify the QEMU/UTM source archive and its hash-bound LGPL source closure."""

import hashlib
import json
import re
import sys
import tarfile
from pathlib import Path, PurePosixPath


def fail(message):
    raise ValueError(message)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def normalise_member(name):
    while name.startswith("./"):
        name = name[2:]
    if not name or name == ".":
        return ""
    path = PurePosixPath(name)
    if path.is_absolute() or any(part in {"", ".", ".."} for part in path.parts):
        fail(f"unsafe source archive member path: {name}")
    return path.as_posix()


def main():
    if len(sys.argv) != 3:
        print("Usage: verify_qemu_source_archive.py <source-archive.tar.gz> <LGPL-SOURCE-MANIFEST.json>", file=sys.stderr)
        return 2
    archive_path = Path(sys.argv[1])
    manifest_path = Path(sys.argv[2])
    if not archive_path.is_file() or not manifest_path.is_file():
        fail("source archive or LGPL source manifest is missing")

    manifest_bytes = manifest_path.read_bytes()
    manifest = json.loads(manifest_bytes)
    if manifest.get("schema_version") != 1:
        fail("unsupported LGPL source manifest schema")
    if not re.fullmatch(r"[0-9a-f]{40}", str(manifest.get("utm_revision", ""))):
        fail("LGPL source manifest does not pin a full UTM commit")
    for field in ("license_manifest_sha256", "link_map_inventory_sha256"):
        if not re.fullmatch(r"[0-9a-f]{64}", str(manifest.get(field, ""))):
            fail(f"LGPL source manifest has an invalid {field}")
    if manifest.get("dynamic_library_replaceability_review_required") is not True:
        fail("LGPL source manifest must retain the dynamic-library review requirement")
    if "QUALIFIED DISTRIBUTION REVIEW REQUIRED" not in str(manifest.get("review_status", "")):
        fail("LGPL source manifest must not imply legal distribution approval")
    required_roots = {"qemu/JIT", "qemu/TCI", "utm/utm_build", "utm/scripts"}
    if not required_roots.issubset(set(manifest.get("source_roots", []))):
        fail("LGPL source manifest omits a required QEMU/UTM source root")
    if not isinstance(manifest.get("utm_submodules"), list):
        fail("UTM submodule revision inventory is missing")
    objects = manifest.get("linked_lgpl_objects")
    if not isinstance(objects, list) or manifest.get("linked_lgpl_object_count") != len(objects):
        fail("LGPL linked-object count does not match the source manifest")
    if not isinstance(manifest.get("runtime_libraries"), list):
        fail("runtime-library inventory is missing")

    with tarfile.open(archive_path, "r:gz") as archive:
        members = {}
        for member in archive.getmembers():
            name = normalise_member(member.name)
            if not name:
                continue
            if name in members:
                fail(f"duplicate path in corresponding-source archive: {name}")
            members[name] = member

        def read_file(name):
            member = members.get(name)
            if member is None or not member.isfile():
                fail(f"required regular source file is absent from archive: {name}")
            stream = archive.extractfile(member)
            if stream is None:
                fail(f"cannot read source archive member: {name}")
            return stream.read()

        required_files = (
            "utm/LICENSE",
            "utm/SUBMODULES.txt",
            "utm/audit/license-manifest.json",
            "utm/audit/qemu-link-map-source-inventory.json",
            "qemu/JIT/LICENSE",
            "qemu/JIT/COPYING",
            "qemu/TCI/LICENSE",
            "qemu/TCI/COPYING",
        )
        for name in required_files:
            read_file(name)

        for prefix in (
            "utm/utm_build/",
            "utm/scripts/",
            "utm/audit/third-party-licenses/",
            "patches/akatsubaki/",
            "patches/utm/",
        ):
            if not any(name.startswith(prefix) and member.isfile() for name, member in members.items()):
                fail(f"corresponding-source archive is missing source/licence files under {prefix}")

        if sha256(read_file("utm/audit/license-manifest.json")) != manifest["license_manifest_sha256"]:
            fail("embedded QEMU license manifest hash does not match LGPL source manifest")
        if sha256(read_file("utm/audit/qemu-link-map-source-inventory.json")) != manifest["link_map_inventory_sha256"]:
            fail("embedded QEMU link-map inventory hash does not match LGPL source manifest")
        if read_file("LGPL-SOURCE-MANIFEST.json") != manifest_bytes:
            fail("embedded and app-side LGPL source manifests differ")

        for item in objects:
            if item.get("variant") not in {"JIT", "TCI"}:
                fail("LGPL source record has an unknown QEMU build variant")
            if "LGPL-" not in str(item.get("effective_license", "")).upper():
                fail("LGPL source record has a non-LGPL licence expression")
            path = item.get("archive_source_path")
            if not isinstance(path, str):
                fail("LGPL source record has no archive path")
            path = normalise_member(path)
            expected = item.get("source_sha256")
            if not isinstance(expected, str) or not re.fullmatch(r"[0-9a-f]{64}", expected):
                fail(f"LGPL source record has an invalid source hash: {path}")
            if sha256(read_file(path)) != expected:
                fail(f"LGPL corresponding source hash mismatch: {path}")

    print(f"Verified QEMU/UTM source archive and {len(objects)} hash-bound LGPL-linked source records.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError, json.JSONDecodeError, tarfile.TarError) as error:
        print(f"QEMU corresponding-source verification failed: {error}", file=sys.stderr)
        raise SystemExit(1)
