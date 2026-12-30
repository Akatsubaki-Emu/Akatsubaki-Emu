# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
"""Fail-closed checks for a GPL-2.0-only QEMU runtime distribution."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any


GPL2_COMPATIBLE_LICENSE_IDS = frozenset({
    "gpl-2.0-only",
    "gpl-2.0-or-later",
    "lgpl-2.0-only",
    "lgpl-2.0-or-later",
    "lgpl-2.1-only",
    "lgpl-2.1-or-later",
    "mit",
    "mit-0",
    "bsd-2-clause",
    "bsd-3-clause",
    "isc",
    "zlib",
    "0bsd",
    "cc0-1.0",
    "unlicense",
    "bsl-1.0",
    "libpng-2.0",
    "ncsa",
    "x11",
    "postgresql",
})
GPL2_COMPATIBLE_EXCEPTIONS = frozenset({
    ("apache-2.0", "llvm-exception"),
})
LEGACY_PLUS_LICENSE_IDS = frozenset({
    "gpl-2.0",
    "lgpl-2.0",
    "lgpl-2.1",
})
SPDX_TOKEN_PATTERN = re.compile(
    r"\s*(\(|\)|AND(?=\s|$)|OR(?=\s|$)|WITH(?=\s|$)|[A-Za-z0-9][A-Za-z0-9.+:-]*)"
)
MAX_SPDX_EXPRESSION_LENGTH = 4096
MAX_SPDX_EXPRESSION_TOKENS = 256
MAX_SPDX_EXPRESSION_DEPTH = 64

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


def _tokenize_spdx_expression(expression: str) -> list[str] | None:
    """Tokenize a bounded SPDX expression; unknown identifiers remain opaque."""
    if (
        len(expression) > MAX_SPDX_EXPRESSION_LENGTH
        or "\n" in expression
        or "\r" in expression
    ):
        return None
    tokens: list[str] = []
    position = 0
    while position < len(expression):
        if expression[position:].isspace():
            break
        match = SPDX_TOKEN_PATTERN.match(expression, position)
        if match is None:
            return None
        tokens.append(match.group(1))
        if len(tokens) > MAX_SPDX_EXPRESSION_TOKENS:
            return None
        position = match.end()
    return tokens or None


def _parse_spdx_expression(expression: str) -> tuple[Any, ...] | None:
    """Parse SPDX 2.x license-expression precedence: WITH, AND, then OR."""
    tokens = _tokenize_spdx_expression(expression)
    if not tokens:
        return None
    cursor = 0
    depth = 0

    def peek() -> str | None:
        return tokens[cursor] if cursor < len(tokens) else None

    def parse_primary() -> tuple[Any, ...]:
        nonlocal cursor, depth
        token = peek()
        if token == "(":
            cursor += 1
            depth += 1
            if depth > MAX_SPDX_EXPRESSION_DEPTH:
                raise ValueError("SPDX expression nesting limit exceeded")
            node = parse_or()
            if peek() != ")":
                raise ValueError("missing SPDX closing parenthesis")
            cursor += 1
            depth -= 1
            return node
        if token is None or token in {"AND", "OR", "WITH", ")"}:
            raise ValueError("expected SPDX license identifier")
        cursor += 1
        return ("license", token)

    def parse_with() -> tuple[Any, ...]:
        nonlocal cursor
        node = parse_primary()
        if peek() == "WITH":
            cursor += 1
            exception = peek()
            if exception is None or exception in {"AND", "OR", "WITH", "(", ")"}:
                raise ValueError("expected SPDX exception identifier")
            if node[0] != "license":
                raise ValueError("SPDX WITH must follow a simple license identifier")
            cursor += 1
            return ("with", node[1], exception)
        return node

    def parse_and() -> tuple[Any, ...]:
        nonlocal cursor
        node = parse_with()
        while peek() == "AND":
            cursor += 1
            node = ("and", node, parse_with())
        return node

    def parse_or() -> tuple[Any, ...]:
        nonlocal cursor
        node = parse_and()
        while peek() == "OR":
            cursor += 1
            node = ("or", node, parse_and())
        return node

    node = parse_or()
    if cursor != len(tokens):
        raise ValueError("unexpected trailing SPDX expression tokens")
    return node


def _spdx_license_is_compatible(node: tuple[Any, ...]) -> bool:
    operator = node[0]
    if operator == "license":
        identifier = str(node[1]).casefold()
        if identifier in GPL2_COMPATIBLE_LICENSE_IDS:
            return True
        # SPDX's deprecated '+' suffix explicitly selects the later-version option.
        return identifier.endswith("+") and identifier[:-1] in LEGACY_PLUS_LICENSE_IDS
    if operator == "with":
        return (
            str(node[1]).casefold(),
            str(node[2]).casefold(),
        ) in GPL2_COMPATIBLE_EXCEPTIONS
    if operator == "and":
        return _spdx_license_is_compatible(node[1]) and _spdx_license_is_compatible(node[2])
    if operator == "or":
        return _spdx_license_is_compatible(node[1]) or _spdx_license_is_compatible(node[2])
    return False


def _has_gpl2_compatible_option(expression: str) -> bool:
    """Return whether an SPDX expression has a verified GPL-2.0-compatible choice.

    Unknown identifiers, custom LicenseRef values and unknown WITH exceptions are
    never treated as compatible. AND requires every operand; OR permits a known
    compatible alternative. Malformed or overlong expressions fail closed.
    """
    if not isinstance(expression, str) or not expression.strip():
        return False
    try:
        node = _parse_spdx_expression(expression)
    except ValueError:
        return False
    return node is not None and _spdx_license_is_compatible(node)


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
