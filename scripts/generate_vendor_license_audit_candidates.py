#!/usr/bin/env python3
"""Create UNREVIEWED per-file licence-audit candidates for source-only vendors.

The output is evidence for human review, not a licence approval. It binds each
candidate file record to the checked-out Git blob and mode and deliberately
marks ambiguous provenance as NOASSERTION.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
from collections import Counter
from pathlib import Path
from typing import Any

LICENSE_PREFERENCE = (
    "MIT", "BSD-3-Clause", "BSD-2-Clause", "Zlib", "BSL-1.0",
    "Apache-2.0", "CC0-1.0", "OFL-1.1", "CC-BY-4.0",
    "LGPL-2.1-only", "LGPL-2.1-or-later", "GPL-2.0-only",
    "GPL-2.0-or-later", "ISC",
)
LICENSE_TEXT_ROLES = {
    "src/hidapi/LICENSE-gpl3.txt": ("GPL-3.0-only", "license-text"),
    "src/hidapi/LICENSE-bsd.txt": ("BSD-3-Clause", "license-text"),
    "src/hidapi/LICENSE-orig.txt": ("LicenseRef-HIDAPI-Original", "license-text"),
    "src/hidapi/LICENSE.txt": ("LicenseRef-HIDAPI-Choice-Notice", "license-selection-notice"),
    "test/LICENSE.txt": ("LicenseRef-SDL-Test-Source", "license-notice"),
    "test/COPYING": ("LicenseRef-Public-Domain", "license-notice"),
    "test/unifont-15.1.05-license.txt": ("OFL-1.1", "license-text"),
}
CUSTOM_SOURCE_LICENSES = {
    "LicenseRef-HIDAPI-Original",
    "LicenseRef-HIDAPI-Choice-Notice",
    "LicenseRef-SDL-Test-Source",
    "LicenseRef-Will-Provost-Sample",
    "LicenseRef-Public-Domain",
}


class CandidateError(RuntimeError):
    pass


def git(root: Path, *args: str, binary: bool = False) -> str | bytes:
    result = subprocess.run(
        ["git", "-C", str(root), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode:
        raise CandidateError(result.stderr.decode("utf-8", "replace").strip())
    return result.stdout if binary else result.stdout.decode("utf-8", "replace")


def tree_entries(root: Path, source_path: str) -> list[dict[str, str]]:
    raw = git(root, "ls-tree", "-r", "-z", "HEAD", "--", source_path, binary=True)
    assert isinstance(raw, bytes)
    entries: list[dict[str, str]] = []
    for token in raw.split(b"\0"):
        if not token:
            continue
        metadata, raw_path = token.split(b"\t", 1)
        mode, kind, blob = metadata.decode("ascii").split()
        if kind != "blob":
            continue
        path = raw_path.decode("utf-8", "surrogateescape")
        entries.append({"mode": mode, "blob": blob, "repo_path": path})
    return entries


def spdx_expression(data: bytes) -> str | None:
    # SPDX file tags belong in the file header, not in later documentation
    # examples (e.g. CONTRIBUTING.md instructions showing a sample header).
    for line in data[:8192].decode("utf-8", "ignore").splitlines()[:12]:
        match = re.match(
            r"^\s*(?://|/\*+|\*|#|;|<!--|--)\s*SPDX-License-Identifier:\s*(.*?)\s*(?:\*/|-->)?\s*$",
            line,
            re.IGNORECASE,
        )
        if match:
            return match.group(1).strip()
    return None


def choose_spdx(expression: str) -> tuple[str, str, bool]:
    expression = re.sub(r"\s+", " ", expression.strip())
    if expression in LICENSE_PREFERENCE:
        return expression, f"SPDX-License-Identifier: {expression}", False
    if " AND " in expression:
        return "NOASSERTION", f"Complex SPDX AND expression requires manual review: {expression}", True
    if " OR " in expression:
        options = [item.strip(" ()") for item in re.split(r"\s+OR\s+", expression)]
        selected = next((item for item in LICENSE_PREFERENCE if item in options), None)
        if selected:
            return selected, f"SPDX-License-Identifier: {expression}; selected the compatible {selected} option", False
        return "NOASSERTION", f"No recognised compatible choice in SPDX expression: {expression}", True
    if " WITH " in expression:
        base, exception = expression.split(" WITH ", 1)
        if base in LICENSE_PREFERENCE:
            return base, f"SPDX-License-Identifier: {expression}; exception retained in this evidence", False
    return "NOASSERTION", f"Unrecognised or non-allowlisted SPDX expression: {expression}", True


def source_specific_license(source_name: str, relative: str, data: bytes, root_license: str) -> tuple[str, str, str | None, bool]:
    expression = spdx_expression(data)

    if source_name == "sdl3":
        if relative in LICENSE_TEXT_ROLES:
            license_id, role = LICENSE_TEXT_ROLES[relative]
            return license_id, f"Explicit SDL/HIDAPI licence notice at {relative}; classified as {role}, not program code", role, True
        if relative == "test/sample.wav":
            return "LicenseRef-Will-Provost-Sample", "test/LICENSE.txt records Will Provost's permission to distribute this sample with SDL", "test-asset", True
        if relative == "test/sword.wav":
            return "CC-BY-4.0", "test/LICENSE.txt identifies sword04.wav and links its Creative Commons Attribution 4.0 licence", "test-asset", False
        if relative.startswith("test/") and relative.lower().endswith(".bmp"):
            return "LicenseRef-Public-Domain", "test/LICENSE.txt states these bitmap files may be distributed as public-domain files", "test-asset", True
        if relative == "test/unifont-15.1.05.hex":
            return "OFL-1.1", "test/unifont-15.1.05-license.txt; Unifont 15.1.05 font data", "test-asset", False
        if expression:
            license_id, basis, review = choose_spdx(expression)
            return license_id, basis, None, review
        if relative.startswith("src/hidapi/"):
            return "BSD-3-Clause", "HIDAPI BSD option selected; GPL-3.0-only alternative is not selected for source code", "third-party-source", False
        if relative.startswith("src/video/yuv2rgb/"):
            return "BSD-3-Clause", "Nested src/video/yuv2rgb/LICENSE notice", "third-party-source", False
        if relative.startswith("test/"):
            suffix = Path(relative).suffix.lower()
            if suffix in {".c", ".h", ".cc", ".cpp", ".cxx", ".hpp", ".m", ".mm", ".cmake"} or relative.endswith("CMakeLists.txt"):
                return "LicenseRef-Public-Domain", "test/COPYING places SDL test programs in the public domain; test/LICENSE.txt provides an additional permissive grant", "test-source", True
            return root_license, f"SDL root licence {root_license} applies to this test asset; no separate asset notice detected", "test-asset", False

    if expression:
        license_id, basis, review = choose_spdx(expression)
        return license_id, basis, None, review

    if source_name == "fexcore-clean-upstream":
        if relative.startswith("External/cephes/"):
            return "BSD-3-Clause", "External/cephes/LICENSE records the Cephes BSD relicensing permission", "third-party-source", False
        if relative.startswith("External/SoftFloat-3e/"):
            return "BSD-3-Clause", "SoftFloat-3e Release 3e upstream licence; BSD terms retained in the vendored release", "third-party-source", False

    if source_name == "box64" and relative.lower().startswith(("src/include/", "external/")):
        return "NOASSERTION", "Box64 CONTRIBUTING identifies this subtree as third-party; no file-level grant inferred from the Box64 root MIT licence", "third-party-source", True

    return root_license, f"Root licence file {root_license} applies; no more specific SPDX header or path override detected", None, False

def collect_nested_roots(sources: list[dict[str, Any]], source: dict[str, Any]) -> list[str]:
    prefix = source["path"].rstrip("/") + "/"
    roots = []
    for other in sources:
        if other is source:
            continue
        path = str(other["path"])
        if path.startswith(prefix):
            roots.append(path[len(prefix):].rstrip("/"))
    return roots


def generate(root: Path, manifest_path: Path, lock_path: Path, output_dir: Path) -> dict[str, Any]:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    lock = json.loads(lock_path.read_text(encoding="utf-8"))
    lock_by_name = {item["name"]: item for item in lock.get("sources", [])}
    sources = manifest.get("sources", [])
    candidates: list[dict[str, Any]] = []
    summary: dict[str, Any] = {
        "schema_version": 1,
        "candidate_status": "UNREVIEWED",
        "head_sha": git(root, "rev-parse", "HEAD").strip(),
        "sources": [],
    }
    output_dir.mkdir(parents=True, exist_ok=True)

    for source in sources:
        if source.get("file_license_audit_status") == "verified":
            continue
        name = source["name"]
        source_path = str(source["path"]).rstrip("/")
        root_license = source["license"]
        nested_roots = collect_nested_roots(sources, source)
        include_paths = source.get("include_paths") or []
        excluded = set(source.get("excluded_paths") or [])
        records = []
        review_files = []
        license_counts: Counter[str] = Counter()
        notice_files = []

        for entry in tree_entries(root, source_path):
            repo_path = entry["repo_path"]
            if not repo_path.startswith(source_path + "/"):
                continue
            relative = repo_path[len(source_path) + 1:]
            if relative == ".akatsubaki-vendor.json":
                continue
            if relative in excluded:
                continue
            if include_paths and not any(relative == item or relative.startswith(item.rstrip("/") + "/") for item in include_paths):
                continue
            if any(relative == item or relative.startswith(item + "/") for item in nested_roots):
                continue

            file_path = root / repo_path
            data = file_path.read_bytes()
            license_id, basis, role, review_required = source_specific_license(name, relative, data, root_license)
            expression = spdx_expression(data)
            if relative.lower().split("/")[-1].startswith(("license", "copying", "notice")):
                notice_files.append(f"{relative}: {license_id}; {basis}")
            copyright_match = re.search(rb"Copyright.{0,240}", data[:16384], re.IGNORECASE)
            copyright_basis = (
                "Copyright notice retained in the upstream file."
                if copyright_match
                else f"Upstream repository {source['repository']} at pinned commit {source['commit']}; no separate file-level copyright line detected."
            )
            record: dict[str, Any] = {
                "path": relative,
                "license": license_id,
                "license_basis": basis,
                "copyright_basis": copyright_basis,
                "upstream_git_blob_sha": entry["blob"],
                "git_mode": entry["mode"],
            }
            if expression:
                record["spdx_expression"] = expression
            if role:
                record["file_role"] = role
            if review_required or license_id == "NOASSERTION" or license_id in CUSTOM_SOURCE_LICENSES:
                record["review_required"] = True
                review_files.append({"path": relative, "license": license_id, "reason": basis})
            records.append(record)
            license_counts[license_id] += 1

        records.sort(key=lambda item: item["path"])
        lock_entry = lock_by_name.get(name, {})
        expected_count = lock_entry.get("file_count")
        if expected_count is not None and len(records) != expected_count:
            review_files.append({
                "path": source_path,
                "license": "NOASSERTION",
                "reason": f"Candidate file count {len(records)} does not match LOCK.json file_count {expected_count}",
            })

        dependencies: list[dict[str, Any]] = []
        if name == "fexcore-clean-upstream":
            dependencies = [
                {
                    "name": "Cephes mathematical routines",
                    "license": "BSD-3-Clause",
                    "paths": ["External/cephes/LICENSE"],
                    "version": f"Vendored snapshot pinned by FEX commit {source['commit']}; see External/cephes/LICENSE",
                },
                {
                    "name": "Berkeley SoftFloat-3e",
                    "license": "BSD-3-Clause",
                    "paths": ["External/SoftFloat-3e/include/SoftFloat-3e/softfloat.h"],
                    "version": f"Release 3e snapshot pinned by FEX commit {source['commit']}",
                },
            ]
        elif name == "sdl3":
            dependencies = [
                {"name": "HIDAPI", "license": "BSD-3-Clause", "paths": ["src/hidapi/hidapi.h", "src/hidapi/LICENSE-bsd.txt"], "version": f"BSD option selected in SDL commit {source['commit']}; GPL-3.0-only alternative is not selected"},
                {"name": "YUV2RGB", "license": "BSD-3-Clause", "paths": ["src/video/yuv2rgb/LICENSE"], "version": f"Nested licence notice in SDL commit {source['commit']}"},
                {"name": "Unifont", "license": "OFL-1.1", "paths": ["test/unifont-15.1.05.hex", "test/unifont-15.1.05-license.txt"], "version": "15.1.05; test asset only"},
            ]

        inventory = {
            "schema_version": 1,
            "candidate_status": "UNREVIEWED",
            "source_name": name,
            "upstream_repository": source["repository"],
            "upstream_commit": source["commit"],
            "selected_license": root_license,
            "files": records,
            "dependencies": dependencies,
            "exceptions": source.get("exceptions", []),
            "excluded_paths": source.get("excluded_paths", []),
            "exclusion_reasons": source.get("exclusion_reasons", {}),
            "notices": sorted(notice_files),
        }
        candidate_path = output_dir / f"{name}.json"
        candidate_path.write_text(json.dumps(inventory, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        candidates.append(inventory)
        summary["sources"].append({
            "name": name,
            "upstream_repository": source["repository"],
            "upstream_commit": source["commit"],
            "candidate_file_count": len(records),
            "lock_file_count": expected_count,
            "license_counts": dict(sorted(license_counts.items())),
            "review_required_count": len(review_files),
            "review_required_files": review_files,
            "notice_files": sorted(notice_files),
            "candidate_path": str(candidate_path),
        })

    (output_dir / "summary.json").write_text(json.dumps(summary, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    return summary


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=Path.cwd())
    parser.add_argument("--manifest", type=Path, default=Path("third_party/upstream/manifest.json"))
    parser.add_argument("--lock", type=Path, default=Path("third_party/upstream/LOCK.json"))
    parser.add_argument("--output-dir", type=Path, default=Path("build/upstream-license-audit-candidates"))
    args = parser.parse_args()
    root = args.repo_root.resolve()
    manifest = args.manifest if args.manifest.is_absolute() else root / args.manifest
    lock = args.lock if args.lock.is_absolute() else root / args.lock
    output = args.output_dir if args.output_dir.is_absolute() else root / args.output_dir
    summary = generate(root, manifest, lock, output)
    print(json.dumps({
        "head_sha": summary["head_sha"],
        "sources": [
            {
                "name": item["name"],
                "candidate_file_count": item["candidate_file_count"],
                "lock_file_count": item["lock_file_count"],
                "review_required_count": item["review_required_count"],
                "license_counts": item["license_counts"],
            }
            for item in summary["sources"]
        ],
    }, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
