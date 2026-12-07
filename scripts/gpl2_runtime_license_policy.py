# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
"""Fail-closed checks for a GPL-2.0-only QEMU runtime distribution."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any


INCOMPATIBLE_IDS = {
    "Apache-2.0",
    "GPL-3.0-only",
    "GPL-3.0-or-later",
    "AGPL-3.0-only",
    "AGPL-3.0-or-later",
    "LGPL-3.0-only",
    "LGPL-3.0-or-later",
}
OPENSSL_PATTERN = re.compile(
    r"(?i)(?:\bopenssl\b|\blibssl(?:[._-][a-z0-9]+)*\b|\blibcrypto(?:[._-][a-z0-9]+)*\b)"
)

APPLE_SYSTEM_LIBRARY_BASENAMES = {
    "libcompiler_rt.dylib",
    "libdispatch.dylib",
    "libdyld.dylib",
    "libsystem_c.dylib",
    "libsystem_malloc.dylib",
    "libsystem_pthread.dylib",
    "libxpc.dylib",
}


def _has_gpl2_compatible_option(expression: str) -> bool:
    alternatives = re.split(r"\s+OR\s+", expression.strip())
    for alternative in alternatives:
        normalized = " ".join(alternative.split())
        # LLVM's explicit exception permits compiled LLVM components to be
        # combined/linked with GPLv2 software; plain Apache-2.0 remains blocked.
        if normalized == "Apache-2.0 WITH LLVM-exception":
            return True
        identifiers = set(re.findall(r"[A-Za-z0-9][A-Za-z0-9.+-]*", normalized))
        if not identifiers.intersection(INCOMPATIBLE_IDS):
            return True
    return False


def _bridge_license(repository_root: Path) -> str | None:
    dep5 = repository_root / ".reuse" / "dep5"
    try:
        resolved = dep5.resolve(strict=True)
        resolved.relative_to(repository_root.resolve())
        lines = resolved.read_text(encoding="utf-8", errors="replace").splitlines()
    except (OSError, ValueError):
        return None

    in_bridge = False
    for line in lines:
        if line.strip() == "Files: iSteam/QEMUNativeBridge.c":
            in_bridge = True
            continue
        if in_bridge and line.startswith("Files:"):
            break
        if in_bridge and line.startswith("License:"):
            return line.split(":", 1)[1].strip()
    return None


def check_gpl2_runtime_policy(
    package_root: Path,
    link_map_source_mapping: dict[str, dict[str, Any]],
    package_files: list[dict[str, Any]],
    repository_root: Path,
) -> list[dict[str, str]]:
    """Return blockers for OpenSSL, incompatible linked licences, or the app bridge."""
    findings: list[dict[str, str]] = []
    package_root = package_root.resolve()

    dependency_report = package_root / "dependency-report.txt"
    try:
        resolved_report = dependency_report.resolve(strict=True)
        resolved_report.relative_to(package_root)
        dependency_text = resolved_report.read_text(encoding="utf-8", errors="replace")
    except (OSError, ValueError):
        findings.append({
            "kind": "missing_dependency_report",
            "evidence": "dependency-report.txt is required to inspect linked dylibs and frameworks",
        })
    else:
        for match in sorted(set(OPENSSL_PATTERN.findall(dependency_text))):
            findings.append({
                "kind": "openssl_dependency",
                "evidence": match,
                "source": "dependency-report.txt",
            })

    package_openssl_pattern = re.compile(
        r"(?i)(?:^|[/\\])(?:OpenSSL(?:\.framework)?|libssl(?:[._-][a-z0-9]+)*(?:\.dylib|\.a)?|libcrypto(?:[._-][a-z0-9]+)*(?:\.dylib|\.a)?)$"
    )
    for item in package_files:
        relative = str(item.get("path") or "")
        if package_openssl_pattern.search(relative):
            findings.append({
                "kind": "openssl_dependency",
                "evidence": relative,
                "source": "runtime package inventory",
            })
        basename = Path(relative).name.casefold()
        if basename in APPLE_SYSTEM_LIBRARY_BASENAMES:
            findings.append({
                "kind": "bundled_apple_system_library",
                "evidence": relative,
                "source": "runtime package inventory",
            })
        if relative.casefold().endswith(".tbd"):
            findings.append({
                "kind": "bundled_apple_sdk_stub",
                "evidence": relative,
                "source": "runtime package inventory",
            })

    for mode, mapping in sorted(link_map_source_mapping.items()):
        for linked in mapping.get("objects", []):
            status = linked.get("status")
            if status in ("platform_link_stub", "platform_dynamic_library"):
                # These entries are iOS SDK stubs or OS-owned dynamic libraries,
                # not code copied into the redistributed QEMU runtime package.
                continue
            if status not in ("mapped", "mapped_external_toolchain"):
                findings.append({
                    "kind": "unresolved_linked_license",
                    "mode": mode,
                    "linked_object": str(linked.get("linked_object") or ""),
                    "source_path": str(linked.get("source_path") or ""),
                    "evidence": "linked object has no resolved source licence",
                })
                continue
            expression = str(linked.get("effective_license") or "").strip()
            if not expression or not _has_gpl2_compatible_option(expression):
                findings.append({
                    "kind": "incompatible_linked_license",
                    "mode": mode,
                    "linked_object": str(linked.get("linked_object") or ""),
                    "source_path": str(linked.get("source_path") or ""),
                    "effective_license": expression or "UNRESOLVED",
                })

    bridge_license = _bridge_license(repository_root.resolve())
    if not bridge_license:
        findings.append({
            "kind": "unclassified_project_bridge",
            "source_path": "iSteam/QEMUNativeBridge.c",
            "evidence": "missing explicit REUSE licence expression",
        })
    elif not _has_gpl2_compatible_option(bridge_license):
        findings.append({
            "kind": "incompatible_project_bridge",
            "source_path": "iSteam/QEMUNativeBridge.c",
            "effective_license": bridge_license,
            "evidence": "the native bridge licence expression is incompatible with a GPL-2.0-only combined app",
        })

    return findings
