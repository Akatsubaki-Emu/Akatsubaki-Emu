#!/usr/bin/env python3
"""Create a metadata-only license/dependency review bundle for a UTM QEMU runtime."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import re
import shutil
import shlex
from collections import Counter, defaultdict
from pathlib import Path
from typing import Any

from gpl2_runtime_license_policy import check_gpl2_runtime_policy

LICENSE_NAME = re.compile(
    r"^(?:LICENSE|COPYING|NOTICE|COPYRIGHT|PATENTS|AUTHORS|THIRD_PARTY_NOTICES)(?:[._-].*)?$",
    re.IGNORECASE,
)
SPDX = re.compile(r"SPDX-License-Identifier:\s*([^*/\r\n]+)")
SOURCE_SUFFIXES = {
    ".c", ".h", ".cc", ".hh", ".cpp", ".hpp", ".cxx", ".m", ".mm",
    ".swift", ".py", ".sh", ".bash", ".cmake", ".meson", ".mk", ".in",
    ".txt", ".md", ".yml", ".yaml", ".json", ".xml", ".S", ".s",
}
SKIP_DIRS = {
    ".git", ".svn", ".hg", "node_modules", "__pycache__", "DerivedData",
    "utm_build", "CMakeFiles", "meson-private", "meson-logs", "meson-info",
}
PACKAGE_REPORTS = (
    "BUILD-INFO.txt",
    "dependency-report.txt",
    "runtime-file-inventory.txt",
    "QEMU-SOURCE-URL.txt",
    "UTM-SOURCE-REVISION.txt",
    "QEMU/runtime-mode-manifest.txt",
    "QEMU/JIT/runtime-library-path.txt",
    "QEMU/JIT/exports.txt",
    "QEMU/TCI/runtime-library-path.txt",
    "QEMU/TCI/exports.txt",
    "QEMU/JIT/qemu-link.map",
    "QEMU/JIT/qemu-link-map.sha256",
    "QEMU/JIT/qemu-link-map-path.txt",
    "QEMU/TCI/qemu-link.map",
    "QEMU/TCI/qemu-link-map.sha256",
    "QEMU/TCI/qemu-link-map-path.txt",
)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def resolve_inside_root(path: Path, root: Path) -> Path | None:
    """Resolve a path only when its target remains inside the declared root."""
    try:
        resolved_root = root.resolve(strict=True)
        resolved_path = path.resolve(strict=True)
        resolved_path.relative_to(resolved_root)
    except (OSError, RuntimeError, ValueError):
        return None
    return resolved_path


def spdx_expression_for_file(path: Path) -> str | None:
    """Return the first SPDX expression in a source file's leading header."""
    try:
        if path.stat().st_size > 1024 * 1024:
            return None
        with path.open("r", encoding="utf-8", errors="replace") as stream:
            for _ in range(80):
                line = stream.readline()
                if not line:
                    break
                match = SPDX.search(line)
                if match:
                    expression = match.group(1).strip().strip("*/# ")
                    if expression:
                        return expression
    except OSError:
        return None
    return None


def qemu_source_root_inventory(root: Path) -> list[dict[str, Any]]:
    """Record QEMU source roots and the default stated by each root LICENSE."""
    root = root.resolve()
    results: list[dict[str, Any]] = []
    for candidate in sorted(root.glob("build-*/qemu-*")):
        resolved_root = resolve_inside_root(candidate, root)
        if resolved_root is None or not resolved_root.is_dir():
            continue
        license_path = resolve_inside_root(resolved_root / "LICENSE", root)
        license_text = ""
        license_relative = None
        license_hash = None
        if license_path is not None and license_path.is_file():
            license_relative = license_path.relative_to(root).as_posix()
            license_hash = sha256_file(license_path)
            try:
                license_text = " ".join(license_path.read_text(encoding="utf-8", errors="replace").lower().split())
            except OSError:
                license_text = ""
        unannotated_default = None
        if (
            "source files with no licensing information" in license_text
            and "or (at your option) any later version" in license_text
        ):
            unannotated_default = "GPL-2.0-or-later"
        restricted_paths: list[str] = []
        if (
            "only accepted for the following files or directories" in license_text
            and all(path in license_text for path in ("bsd-user/", "linux-user/", "hw/vfio/", "hw/xen/xen_pt*"))
        ):
            restricted_paths = ["bsd-user/", "linux-user/", "hw/vfio/", "hw/xen/xen_pt*"]
        results.append({
            "path": resolved_root.relative_to(root).as_posix(),
            "license_file": license_relative,
            "license_sha256": license_hash,
            "unannotated_source_default": unannotated_default,
            "gpl2_only_contribution_policy_paths": restricted_paths,
        })
    return results


def compile_command_output_path(entry: dict[str, Any], directory: Path) -> Path | None:
    output = entry.get("output")
    if not isinstance(output, str) or not output:
        arguments = entry.get("arguments")
        if not isinstance(arguments, list):
            command = entry.get("command")
            try:
                arguments = shlex.split(command) if isinstance(command, str) else []
            except ValueError:
                arguments = []
        output = None
        for index, argument in enumerate(arguments):
            if not isinstance(argument, str):
                continue
            if argument == "-o" and index + 1 < len(arguments):
                output = arguments[index + 1]
                break
            if argument.startswith("-o") and len(argument) > 2:
                output = argument[2:]
                break
    if not isinstance(output, str) or not output:
        return None
    candidate = Path(output)
    return candidate if candidate.is_absolute() else directory / candidate


def compiled_source_object_inventory(
    root: Path, qemu_roots: list[dict[str, Any]]
) -> tuple[list[str], list[dict[str, Any]]]:
    """Map UTM dependency and QEMU core Meson source entries to object paths/hashes.

    UTM dependencies use the utm_build directory; each QEMU source tree builds its
    core in build. This is a compile-input inventory, not proof of final link closure.
    """
    root = root.resolve()
    qemu_paths: list[tuple[Path, dict[str, Any]]] = []
    for item in qemu_roots:
        qemu_path = resolve_inside_root(root / item["path"], root)
        if qemu_path is not None and qemu_path.is_dir():
            qemu_paths.append((qemu_path, item))

    database_paths: list[str] = []
    records: list[dict[str, Any]] = []
    skipped_dirs = SKIP_DIRS - {"utm_build"}
    for current, dirnames, filenames in os.walk(root, followlinks=False):
        current_path = Path(current)
        dirnames[:] = [
            name for name in dirnames
            if name not in skipped_dirs
            and not name.endswith(".xcarchive")
            and not name.startswith("sysroot-")
            and not (current_path / name).is_symlink()
        ]
        qemu_meson_root_info = next(
            (
                (qemu_path, qemu_info)
                for qemu_path, qemu_info in qemu_paths
                if current_path == qemu_path / "build"
            ),
            None,
        )
        if current_path.name != "utm_build" and qemu_meson_root_info is None:
            continue
        qemu_build_mode = None
        if qemu_meson_root_info is not None:
            qemu_root_relative = str(qemu_meson_root_info[1].get("path", "")).lower()
            if "build-ios-tci-arm64" in qemu_root_relative:
                qemu_build_mode = "TCI"
            elif "build-ios-arm64" in qemu_root_relative:
                qemu_build_mode = "JIT"
        database_path = resolve_inside_root(current_path / "compile_commands.json", root)
        if database_path is None or not database_path.is_file():
            dirnames[:] = []
            continue
        database_relative = database_path.relative_to(root).as_posix()
        database_paths.append(database_relative)
        try:
            entries = json.loads(database_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            raise ValueError(f"invalid Meson compile database {database_relative}: {error}") from error
        if not isinstance(entries, list):
            raise ValueError(f"Meson compile database is not a list: {database_relative}")

        for entry_index, entry in enumerate(entries):
            if not isinstance(entry, dict):
                continue
            source_value = entry.get("file")
            if not isinstance(source_value, str) or not source_value:
                continue
            directory_value = entry.get("directory")
            command_directory = Path(directory_value) if isinstance(directory_value, str) and directory_value else current_path
            if not command_directory.is_absolute():
                command_directory = current_path / command_directory
            command_directory = command_directory.resolve(strict=False)
            source_candidate = Path(source_value)
            if not source_candidate.is_absolute():
                source_candidate = command_directory / source_candidate
            source_resolved = resolve_inside_root(source_candidate, root)
            source_path = (
                source_resolved.relative_to(root).as_posix()
                if source_resolved is not None else str(source_candidate)
            )
            source_spdx = spdx_expression_for_file(source_resolved) if source_resolved is not None else None

            qemu_root_info = None
            qemu_relative = None
            if source_resolved is not None:
                for qemu_path, qemu_info in qemu_paths:
                    try:
                        qemu_relative = source_resolved.relative_to(qemu_path).as_posix()
                        qemu_root_info = qemu_info
                        break
                    except ValueError:
                        continue

            if source_spdx:
                effective_license = source_spdx
                license_basis = "SPDX_HEADER"
            elif qemu_root_info and qemu_root_info.get("unannotated_source_default"):
                effective_license = qemu_root_info["unannotated_source_default"]
                license_basis = "QEMU_LICENSE_DEFAULT_FOR_UNANNOTATED_SOURCE"
            else:
                effective_license = None
                license_basis = "NO_SPDX_OR_PROJECT_DEFAULT"

            policy_paths = qemu_root_info.get("gpl2_only_contribution_policy_paths", []) if qemu_root_info else []
            restricted_policy_path = False
            if qemu_relative:
                restricted_policy_path = any(
                    qemu_relative.startswith(policy[:-1] if policy.endswith("*") else policy)
                    for policy in policy_paths
                )

            object_candidate = compile_command_output_path(entry, command_directory)
            object_resolved = resolve_inside_root(object_candidate, root) if object_candidate is not None else None
            object_path = (
                object_resolved.relative_to(root).as_posix()
                if object_resolved is not None else str(object_candidate) if object_candidate is not None else None
            )
            source_exists = source_resolved is not None and source_resolved.is_file()
            object_exists = object_resolved is not None and object_resolved.is_file()
            gpl2_only_candidate = bool(
                effective_license
                and ("GPL-2.0-only" in effective_license or effective_license.strip() == "GPL-2.0")
            )
            records.append({
                "compile_database": database_relative,
                "entry_index": entry_index,
                "source_path": source_path,
                "source_exists": source_exists,
                "source_size": source_resolved.stat().st_size if source_exists else None,
                "source_sha256": sha256_file(source_resolved) if source_exists else None,
                "source_spdx": source_spdx,
                "effective_license": effective_license,
                "license_basis": license_basis,
                "qemu_source_root": qemu_root_info.get("path") if qemu_root_info else None,
                "qemu_meson_build": qemu_meson_root_info is not None,
                "qemu_build_mode": qemu_build_mode,
                "qemu_restricted_gpl2_policy_path": restricted_policy_path,
                "gpl2_only_candidate": gpl2_only_candidate,
                "object_path": object_path,
                "object_exists": object_exists,
                "object_size": object_resolved.stat().st_size if object_exists else None,
                "object_sha256": sha256_file(object_resolved) if object_exists else None,
            })
        dirnames[:] = []
    return sorted(set(database_paths)), sorted(
        records, key=lambda item: (item["compile_database"], item["source_path"], item["object_path"] or "")
    )



def xcode_derived_data_qemu_source_object_inventory(
    root: Path,
    qemu_source_roots: list[dict[str, Any]],
) -> tuple[list[str], list[str], list[dict[str, Any]]]:
    """Supplementally inventory QEMU sources compiled directly by Xcode.

    QEMU core objects are inventoried from each QEMU source tree's Meson
    build/compile_commands.json. These DerivedData records cover any additional
    QEMU sources compiled directly by Xcode; they are not the core QEMU inventory.
    """
    root = root.resolve()
    qemu_paths: list[tuple[Path, dict[str, Any]]] = []
    for item in qemu_source_roots:
        relative = item.get("path")
        if not isinstance(relative, str) or not relative:
            continue
        candidate = resolve_inside_root(root / relative, root)
        if candidate is not None and candidate.is_dir():
            qemu_paths.append((candidate, item))

    derived_data_paths: list[str] = []
    dependency_paths: list[str] = []
    records: list[dict[str, Any]] = []

    for derived_data in sorted(root.rglob("*-derived-data")):
        derived_resolved = resolve_inside_root(derived_data, root)
        if derived_resolved is None or not derived_resolved.is_dir():
            continue
        intermediates = resolve_inside_root(
            derived_resolved / "Build" / "Intermediates.noindex", root
        )
        if intermediates is None or not intermediates.is_dir():
            continue

        derived_relative = derived_resolved.relative_to(root).as_posix()
        if derived_resolved.name == "UTMBuild-derived-data":
            xcode_build_mode = "JIT"
        elif derived_resolved.name == "UTMBuildTCI-derived-data":
            xcode_build_mode = "TCI"
        else:
            continue
        derived_data_paths.append(derived_relative)

        for dependency_file in sorted(intermediates.rglob("*.d")):
            dependency_resolved = resolve_inside_root(dependency_file, root)
            if dependency_resolved is None or not dependency_resolved.is_file():
                continue
            if "Objects-normal" not in dependency_resolved.parts:
                continue
            try:
                dependency_text = dependency_resolved.read_text(
                    encoding="utf-8", errors="replace"
                )
            except OSError:
                continue
            dependency_text = re.sub(r"\\\r?\n", " ", dependency_text)
            first_rule = next(
                (line for line in dependency_text.splitlines() if ":" in line), ""
            )
            if not first_rule:
                continue
            target_text, prerequisites_text = first_rule.split(":", 1)
            try:
                target_tokens = shlex.split(target_text)
                prerequisite_tokens = shlex.split(prerequisites_text)
            except ValueError:
                continue
            if not target_tokens or not prerequisite_tokens:
                continue

            def resolve_derived_path(value: str) -> Path | None:
                candidate = Path(value)
                candidates = (
                    [candidate]
                    if candidate.is_absolute()
                    else [root / candidate, dependency_resolved.parent / candidate]
                )
                for path_candidate in candidates:
                    resolved = resolve_inside_root(path_candidate, root)
                    if resolved is not None and resolved.is_file():
                        return resolved
                return None

            object_resolved = resolve_derived_path(target_tokens[0])
            if object_resolved is None:
                object_resolved = resolve_derived_path(
                    str(dependency_resolved.with_suffix(".o"))
                )
            source_resolved = resolve_derived_path(prerequisite_tokens[0])
            if (
                source_resolved is None
                or object_resolved is None
                or source_resolved.suffix not in SOURCE_SUFFIXES
            ):
                continue

            qemu_root_info: dict[str, Any] | None = None
            qemu_relative: str | None = None
            for qemu_path, qemu_info in qemu_paths:
                try:
                    qemu_relative = source_resolved.relative_to(qemu_path).as_posix()
                    qemu_root_info = qemu_info
                    break
                except ValueError:
                    continue
            if qemu_root_info is None:
                continue

            source_spdx = spdx_expression_for_file(source_resolved)
            if source_spdx:
                effective_license = source_spdx
                license_basis = "SPDX_HEADER"
            elif qemu_root_info.get("unannotated_source_default"):
                effective_license = qemu_root_info["unannotated_source_default"]
                license_basis = "QEMU_LICENSE_DEFAULT_FOR_UNANNOTATED_SOURCE"
            else:
                effective_license = None
                license_basis = "NO_SPDX_OR_PROJECT_DEFAULT"

            policy_paths = qemu_root_info.get(
                "gpl2_only_contribution_policy_paths", []
            )
            restricted_policy_path = bool(
                qemu_relative
                and any(
                    qemu_relative.startswith(
                        policy[:-1] if policy.endswith("*") else policy
                    )
                    for policy in policy_paths
                )
            )
            object_relative = object_resolved.relative_to(root).as_posix()
            dependency_relative = dependency_resolved.relative_to(root).as_posix()
            dependency_paths.append(dependency_relative)
            records.append({
                "compile_database": f"XCODE_DERIVED_DATA:{derived_relative}",
                "entry_index": len(records),
                "source_path": source_resolved.relative_to(root).as_posix(),
                "source_exists": True,
                "source_size": source_resolved.stat().st_size,
                "source_sha256": sha256_file(source_resolved),
                "source_spdx": source_spdx,
                "effective_license": effective_license,
                "license_basis": license_basis,
                "qemu_source_root": qemu_root_info.get("path"),
                "qemu_restricted_gpl2_policy_path": restricted_policy_path,
                "gpl2_only_candidate": bool(
                    effective_license
                    and (
                        "GPL-2.0-only" in effective_license
                        or effective_license.strip() == "GPL-2.0"
                    )
                ),
                "object_path": object_relative,
                "object_exists": True,
                "object_size": object_resolved.stat().st_size,
                "object_sha256": sha256_file(object_resolved),
                "xcode_derived_data": derived_relative,
                "xcode_build_mode": xcode_build_mode,
                "dependency_file": dependency_relative,
            })

    return (
        sorted(set(derived_data_paths)),
        sorted(set(dependency_paths)),
        sorted(
            records,
            key=lambda item: (
                item["xcode_derived_data"],
                item["source_path"],
                item["object_path"] or "",
            ),
        ),
    )


def source_inventory(root: Path) -> tuple[list[str], dict[str, list[str]]]:
    license_files: list[str] = []
    spdx_files: dict[str, list[str]] = defaultdict(list)
    if not root.is_dir():
        return license_files, spdx_files
    root = root.resolve()

    for current, dirnames, filenames in os.walk(root):
        current_path = Path(current)
        dirnames[:] = [
            name for name in dirnames
            if name not in SKIP_DIRS
            and not name.endswith(".xcarchive")
            and not name.startswith("sysroot-")
        ]
        for filename in filenames:
            path = current_path / filename
            resolved_path = resolve_inside_root(path, root)
            if resolved_path is None:
                continue
            relative = path.relative_to(root).as_posix()
            if LICENSE_NAME.match(filename):
                license_files.append(relative)
            if path.suffix not in SOURCE_SUFFIXES:
                continue
            try:
                if resolved_path.stat().st_size > 1024 * 1024:
                    continue
                with resolved_path.open("r", encoding="utf-8", errors="replace") as stream:
                    for _ in range(80):
                        line = stream.readline()
                        if not line:
                            break
                        match = SPDX.search(line)
                        if match:
                            expression = match.group(1).strip().strip("*/# ")
                            if expression:
                                spdx_files[expression].append(relative)
            except OSError:
                continue
    return sorted(set(license_files)), dict(spdx_files)


def framework_inventory(package_root: Path) -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    package_root = package_root.resolve()
    frameworks_root = resolve_inside_root(package_root / "Frameworks", package_root)
    if frameworks_root is None or not frameworks_root.is_dir():
        return results

    seen_frameworks: set[Path] = set()
    for framework in sorted(frameworks_root.rglob("*.framework")):
        resolved_framework = resolve_inside_root(framework, package_root)
        if resolved_framework is None or not resolved_framework.is_dir():
            continue
        if resolved_framework in seen_frameworks:
            continue
        seen_frameworks.add(resolved_framework)

        info_candidates = [
            resolved_framework / "Info.plist",
            resolved_framework / "Resources" / "Info.plist",
            resolved_framework / "Versions" / "Current" / "Resources" / "Info.plist",
        ]
        info: dict[str, Any] = {}
        for candidate in info_candidates:
            resolved_candidate = resolve_inside_root(candidate, package_root)
            if resolved_candidate is not None and resolved_candidate.is_file():
                try:
                    with resolved_candidate.open("rb") as stream:
                        loaded = plistlib.load(stream)
                    if isinstance(loaded, dict):
                        info = loaded
                    break
                except Exception:
                    pass

        executable = info.get("CFBundleExecutable")
        binary_candidates: list[Path] = []
        if isinstance(executable, str) and executable:
            binary_candidates.extend([
                resolved_framework / executable,
                resolved_framework / "Versions" / "Current" / executable,
            ])
        binary: Path | None = None
        binary_path: str | None = None
        for candidate in binary_candidates:
            resolved_binary = resolve_inside_root(candidate, package_root)
            if resolved_binary is not None and resolved_binary.is_file():
                binary = resolved_binary
                binary_path = candidate.relative_to(package_root).as_posix()
                break

        item: dict[str, Any] = {
            "path": framework.relative_to(package_root).as_posix(),
            "bundle_identifier": info.get("CFBundleIdentifier"),
            "executable": executable,
        }
        if binary is not None:
            item["binary_path"] = binary_path
            item["binary_size"] = binary.stat().st_size
            item["binary_sha256"] = sha256_file(binary)
        else:
            item["binary_path"] = None
        results.append(item)
    return results


def runtime_library_inventory(package_root: Path) -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    package_root = package_root.resolve()
    for path in sorted(package_root.rglob("*")):
        if path.suffix.lower() not in {".dylib", ".a"}:
            continue
        resolved_path = resolve_inside_root(path, package_root)
        if resolved_path is None or not resolved_path.is_file():
            continue
        results.append({
            "path": path.relative_to(package_root).as_posix(),
            "size": resolved_path.stat().st_size,
            "sha256": sha256_file(resolved_path),
        })
    return results


def parse_apple_link_map_object_table(map_path: Path) -> tuple[bool, list[str]]:
    """Read the Object files table emitted by Apple's Mach-O linker and lld/Mach-O."""
    try:
        lines = map_path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return False, []

    in_object_table = False
    object_table_found = False
    object_paths: list[str] = []
    for line in lines:
        if line.strip().casefold() == "# object files:":
            in_object_table = True
            object_table_found = True
            continue
        if in_object_table and line.strip().casefold().startswith("# sections:"):
            break
        if not in_object_table:
            continue
        match = re.match(r"^\[\s*\d+\]\s+(.+?)\s*$", line)
        if match:
            object_path = match.group(1).strip()
            if object_path and object_path.casefold() != "linker synthesized":
                object_paths.append(object_path)
    return object_table_found, object_paths


def qemu_link_map_inventory(package_root: Path) -> dict[str, dict[str, Any]]:
    """Verify the preserved JIT/TCI Meson link maps and their provenance manifests."""
    expected = {
        "JIT": (
            "QEMU/JIT/qemu-link.map",
            "QEMU/JIT/qemu-link-map.sha256",
            "QEMU/JIT/qemu-link-map-path.txt",
            "UTM/build-iOS-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map",
        ),
        "TCI": (
            "QEMU/TCI/qemu-link.map",
            "QEMU/TCI/qemu-link-map.sha256",
            "QEMU/TCI/qemu-link-map-path.txt",
            "UTM/build-iOS-TCI-arm64/qemu-10.0.12-utm/build/qemu-x86_64-link.map",
        ),
    }
    package_root = package_root.resolve()
    results: dict[str, dict[str, Any]] = {}
    for mode, (map_relative, hash_relative, path_relative, expected_source) in expected.items():
        map_path = resolve_inside_root(package_root / map_relative, package_root)
        hash_path = resolve_inside_root(package_root / hash_relative, package_root)
        source_path_file = resolve_inside_root(package_root / path_relative, package_root)
        present = map_path is not None and map_path.is_file() and map_path.stat().st_size > 0
        actual_hash = sha256_file(map_path) if present and map_path is not None else None
        declared_hash = (
            hash_path.read_text(encoding="utf-8").strip().lower()
            if hash_path is not None and hash_path.is_file() else None
        )
        source_path = (
            source_path_file.read_text(encoding="utf-8").strip()
            if source_path_file is not None and source_path_file.is_file() else None
        )
        object_table_found, object_paths = (
            parse_apple_link_map_object_table(map_path)
            if present and map_path is not None else (False, [])
        )
        target_shape_findings: list[str] = []
        shared_library_object_present = False
        for linked_path in object_paths:
            normalized_linked_path = linked_path.replace("\\", "/")
            path_parts = [part.casefold() for part in normalized_linked_path.split("/")]
            if "libqemu-x86_64-softmmu.dylib.p" in path_parts:
                shared_library_object_present = True
            if "qemu-system-x86_64-unsigned.p" in path_parts:
                target_shape_findings.append(
                    "launcher executable object present: " + linked_path
                )
            if Path(normalized_linked_path).name.casefold() == "libqemu-x86_64-softmmu.dylib":
                target_shape_findings.append(
                    "QEMU shared library appears as an input: " + linked_path
                )
        if not shared_library_object_present:
            target_shape_findings.append(
                "shared-library target object missing: libqemu-x86_64-softmmu.dylib.p/"
            )
        results[mode] = {
            "path": map_relative,
            "present": present,
            "size": map_path.stat().st_size if present and map_path is not None else 0,
            "sha256": actual_hash,
            "declared_sha256": declared_hash,
            "sha256_matches": bool(
                actual_hash and declared_hash
                and re.fullmatch(r"[0-9a-f]{64}", declared_hash)
                and actual_hash == declared_hash
            ),
            "source_path": source_path,
            "source_path_matches": source_path == expected_source,
            "object_table_found": object_table_found,
            "shared_library_object_present": shared_library_object_present,
            "target_shape_matches": not target_shape_findings,
            "target_shape_findings": target_shape_findings,
            "object_count": len(object_paths),
            "object_paths": object_paths,
        }
    return results



def classify_external_apple_linker_input(linked_path: str) -> dict[str, Any] | None:
    """Classify narrowly allowlisted Apple platform inputs and Xcode compiler-rt.

    SDK .tbd files are linker stubs, and /usr/lib/system dylibs are supplied by
    iOS rather than redistributed in the QEMU runtime package. The one static
    Xcode archive accepted here is compiler-rt's iOS builtins archive, whose
    LLVM exception explicitly permits combination with GPLv2 software.
    """
    normalized = linked_path.replace("\\", "/")

    sdk_stub = re.fullmatch(
        r"/Applications/[^/]+\.app/Contents/Developer/Platforms/iPhoneOS\.platform/"
        r"Developer/SDKs/iPhoneOS[^/]+/(?:System/Library/Frameworks/.+\.tbd|usr/lib/.+\.tbd)",
        normalized,
    )
    if sdk_stub:
        return {
            "status": "platform_link_stub",
            "source_path": "Apple iPhoneOS SDK linker stub",
            "license_basis": "APPLE_IOS_SDK_STUB_NOT_REDISTRIBUTED",
            "license_url": "https://developer.apple.com/documentation/xcode",
        }

    if re.fullmatch(r"/usr/lib/system/[^/]+\.dylib", normalized):
        return {
            "status": "platform_dynamic_library",
            "source_path": "Apple iOS system dynamic library",
            "license_basis": "APPLE_IOS_SYSTEM_LIBRARY_NOT_REDISTRIBUTED",
            "license_url": "https://developer.apple.com/documentation/xcode",
        }

    archive_match = re.fullmatch(r"(.+?)\(([^()]+)\)", normalized)
    if archive_match:
        archive_path = Path(archive_match.group(1))
        compiler_rt_path = re.fullmatch(
            r".*/Toolchains/XcodeDefault\.xctoolchain/usr/lib/clang/[^/]+/"
            r"lib/darwin/libclang_rt\.ios\.a",
            archive_path.as_posix(),
        )
        if compiler_rt_path and archive_path.is_file():
            return {
                "status": "mapped_external_toolchain",
                "source_path": "Apple Xcode Clang compiler-rt iOS builtins",
                "archive_member": archive_match.group(2),
                "effective_license": "Apache-2.0 WITH LLVM-exception",
                "license_basis": "LLVM_COMPILER_RT_APACHE_2_WITH_LLVM_EXCEPTION",
                "license_url": "https://llvm.org/docs/DeveloperPolicy.html",
                "archive_sha256": sha256_file(archive_path),
            }
    return None


def map_qemu_link_objects_to_sources(
    root: Path,
    link_maps: dict[str, dict[str, Any]],
    compiled_sources: list[dict[str, Any]],
) -> dict[str, dict[str, Any]]:
    """Reconcile linker-map object entries with verified compile/source records.

    Apple link maps identify archive members as archive.a(member.o). Meson
    and Xcode compile records identify the corresponding object output. Exact
    paths are preferred; archive members use a mode-filtered unique basename
    match. Ambiguous and missing matches remain explicit and fail closed.
    """
    root = root.resolve()
    by_path: dict[str, list[dict[str, Any]]] = defaultdict(list)
    by_basename: dict[str, list[dict[str, Any]]] = defaultdict(list)

    def normalized_path(value: str) -> str:
        candidate = Path(value)
        if not candidate.is_absolute():
            candidate = root / candidate
        return os.path.normcase(os.path.normpath(str(candidate.resolve(strict=False))))

    for record in compiled_sources:
        object_value = record.get("object_path")
        if not isinstance(object_value, str) or not object_value:
            continue
        if not record.get("object_exists") or not record.get("source_exists"):
            continue
        by_path[normalized_path(object_value)].append(record)
        by_basename[Path(object_value).name].append(record)

    result: dict[str, dict[str, Any]] = {}
    for mode, link_map in sorted(link_maps.items()):
        objects: list[dict[str, Any]] = []
        for linked_path in link_map.get("object_paths", []):
            if not isinstance(linked_path, str) or not linked_path.strip():
                continue
            linked_path = linked_path.strip()
            archive_match = re.fullmatch(r"(.+?)\(([^()]+)\)", linked_path)
            archive_path = archive_match.group(1) if archive_match else None
            member_path = archive_match.group(2) if archive_match else None
            exact_candidates = [] if archive_match else by_path.get(normalized_path(linked_path), [])
            candidates = exact_candidates
            match_method = "exact_path" if exact_candidates else None
            if not candidates and not archive_match and not Path(linked_path).is_absolute():
                map_source = link_map.get("source_path")
                if isinstance(map_source, str) and map_source:
                    map_source_path = Path(map_source)
                    map_candidates: list[Path] = []
                    if map_source_path.is_absolute():
                        map_candidates.append(map_source_path)
                    else:
                        # Inventory records may store the map path relative to either
                        # the UTM source root or the repository root (UTM/...).
                        if (
                            map_source_path.parts
                            and map_source_path.parts[0].casefold() == root.name.casefold()
                        ):
                            map_candidates.append(root.parent / map_source_path)
                        map_candidates.append(root / map_source_path)
                    for map_candidate in map_candidates:
                        resolved_map_path = map_candidate.resolve(strict=False)
                        try:
                            resolved_map_path.relative_to(root)
                        except ValueError:
                            continue
                        relative_candidate = resolved_map_path.parent / linked_path
                        relative_records = by_path.get(normalized_path(str(relative_candidate)), [])
                        if relative_records:
                            candidates = relative_records
                            match_method = "link_map_relative_path"
                            break
            if not candidates and archive_match:
                basename = Path(member_path).name
                candidates = by_basename.get(basename, [])
                match_method = "unique_object_basename" if candidates else None
            if candidates:
                candidates = [
                    record for record in candidates
                    if not (
                        (record.get("qemu_build_mode") or record.get("xcode_build_mode"))
                        and (record.get("qemu_build_mode") or record.get("xcode_build_mode")) != mode
                    )
                ]

            unique_candidates: dict[tuple[str, str, str], dict[str, Any]] = {}
            for record in candidates:
                identity = (
                    str(record.get("source_path") or ""),
                    str(record.get("object_path") or ""),
                    str(record.get("compile_database") or ""),
                )
                unique_candidates[identity] = record
            candidates = list(unique_candidates.values())

            if len(candidates) == 1:
                source = candidates[0]
                status = "mapped" if source.get("effective_license") else "mapped_license_unresolved"
                objects.append({
                    "linked_object": linked_path,
                    "archive_path": archive_path,
                    "archive_member": member_path,
                    "status": status,
                    "match_method": match_method,
                    "source_path": source.get("source_path"),
                    "source_sha256": source.get("source_sha256"),
                    "source_spdx": source.get("source_spdx"),
                    "effective_license": source.get("effective_license"),
                    "license_basis": source.get("license_basis"),
                    "object_path": source.get("object_path"),
                    "object_sha256": source.get("object_sha256"),
                })
            elif candidates:
                objects.append({
                    "linked_object": linked_path,
                    "archive_path": archive_path,
                    "archive_member": member_path,
                    "status": "ambiguous",
                    "match_method": None,
                    "candidate_source_paths": sorted({
                        str(record.get("source_path") or "") for record in candidates
                    }),
                })
            else:
                external = classify_external_apple_linker_input(linked_path)
                if external is not None:
                    objects.append({
                        "linked_object": linked_path,
                        "archive_path": archive_path,
                        "archive_member": member_path,
                        "match_method": "audited_apple_platform_or_toolchain_input",
                        "candidate_source_paths": [],
                        **external,
                    })
                else:
                    objects.append({
                        "linked_object": linked_path,
                        "archive_path": archive_path,
                        "archive_member": member_path,
                        "status": "unmapped",
                        "match_method": None,
                        "candidate_source_paths": [],
                    })

        mapped_count = sum(item["status"] in ("mapped", "mapped_license_unresolved", "mapped_external_toolchain") for item in objects)
        ambiguous_count = sum(item["status"] == "ambiguous" for item in objects)
        unmapped_count = sum(item["status"] == "unmapped" for item in objects)
        license_unmapped_count = sum(item["status"] == "mapped_license_unresolved" for item in objects)
        def has_complete_provenance(item: dict[str, Any]) -> bool:
            status = item.get("status")
            if status == "mapped":
                return bool(item.get("source_sha256") and item.get("object_sha256"))
            if status == "mapped_external_toolchain":
                return bool(
                    item.get("archive_sha256")
                    and item.get("license_url")
                    and item.get("license_basis") == "LLVM_COMPILER_RT_APACHE_2_WITH_LLVM_EXCEPTION"
                )
            if status in ("platform_link_stub", "platform_dynamic_library"):
                return bool(item.get("license_basis") and item.get("license_url"))
            return False

        complete = bool(objects) and all(has_complete_provenance(item) for item in objects)
        result[mode] = {
            "object_count": len(objects),
            "mapped_count": mapped_count,
            "ambiguous_count": ambiguous_count,
            "unmapped_count": unmapped_count,
            "license_unmapped_count": license_unmapped_count,
            "external_toolchain_runtime_count": sum(item["status"] == "mapped_external_toolchain" for item in objects),
            "platform_link_stub_count": sum(item["status"] == "platform_link_stub" for item in objects),
            "platform_dynamic_library_count": sum(item["status"] == "platform_dynamic_library" for item in objects),
            "complete": complete,
            "objects": objects,
        }
    return result


def package_file_inventory(package_root: Path) -> list[dict[str, Any]]:
    """Hash every packaged file without following symlinks outside the package.

    Categories are path/extension heuristics for reviewer triage only; they
    never assert that a file's licence has been identified.
    """
    results: list[dict[str, Any]] = []
    provenance_names = {name.lower() for name in PACKAGE_REPORTS}
    firmware_suffixes = {".fd", ".rom", ".efi", ".dtb", ".qcow2", ".img", ".bin"}
    firmware_directories = {"firmware", "bios", "keymaps", "ovmf", "edk2"}
    package_root = package_root.resolve()
    for path in sorted(package_root.rglob("*")):
        relative_path = path.relative_to(package_root)
        relative = relative_path.as_posix()
        if path.is_symlink():
            results.append({"path": relative, "category": "symlink", "target": os.readlink(path)})
            continue
        if not path.is_file():
            continue
        suffix = path.suffix.lower()
        parts = {part.lower() for part in relative_path.parts}
        if parts & firmware_directories or suffix in firmware_suffixes:
            category = "firmware-data"
        elif suffix in {".dylib", ".a"}:
            category = "runtime-library"
        elif any(part.lower().endswith(".framework") for part in relative_path.parts):
            category = "framework-resource"
        elif LICENSE_NAME.match(path.name):
            category = "license-or-notice"
        elif relative.lower() in provenance_names:
            category = "build-provenance"
        else:
            category = "other"
        results.append({
            "path": relative,
            "category": category,
            "size": path.stat().st_size,
            "sha256": sha256_file(path),
        })
    return results


def build_report(utm_root: Path, package_root: Path, output_dir: Path) -> dict[str, Any]:
    utm_root = utm_root.resolve()
    package_root = package_root.resolve()
    output_dir = output_dir.resolve()
    if output_dir == package_root or package_root in output_dir.parents:
        raise ValueError("output directory must not be inside the runtime package")
    if output_dir == utm_root or utm_root in output_dir.parents:
        raise ValueError("output directory must not be inside the UTM source tree")

    output_dir.mkdir(parents=True, exist_ok=True)
    license_files, spdx_files = source_inventory(utm_root)
    spdx_counts = Counter({key: len(value) for key, value in spdx_files.items()})
    copied_license_files: list[dict[str, str]] = []
    license_bundle_root = output_dir / "third-party-licenses"
    for relative_path in license_files:
        source_path = resolve_inside_root(utm_root / relative_path, utm_root)
        if source_path is None or not source_path.is_file():
            raise ValueError(f"license file disappeared or escaped the UTM source tree: {relative_path}")
        destination = license_bundle_root / relative_path
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source_path, destination)
        copied_license_files.append({
            "source_path": relative_path,
            "bundle_path": destination.relative_to(output_dir).as_posix(),
            "sha256": sha256_file(destination),
        })
    if len(copied_license_files) != len(license_files):
        raise ValueError("not every discovered upstream license file was copied into the review bundle")
    qemu_source_roots = qemu_source_root_inventory(utm_root)
    compile_database_paths, compiled_sources = compiled_source_object_inventory(utm_root, qemu_source_roots)
    xcode_derived_data_paths, xcode_dependency_file_paths, xcode_records = xcode_derived_data_qemu_source_object_inventory(
        utm_root, qemu_source_roots
    )
    xcode_build_mode_source_counts = Counter(
        item["xcode_build_mode"] for item in xcode_records
    )
    xcode_inventory_complete = all(
        xcode_build_mode_source_counts.get(mode, 0) > 0 for mode in ("JIT", "TCI")
    )
    qemu_meson_compile_database_paths = sorted(
        path for path in compile_database_paths
        if any(path == f"{item['path'].rstrip('/')}/build/compile_commands.json" for item in qemu_source_roots)
    )
    qemu_meson_records = [item for item in compiled_sources if item.get("qemu_meson_build")]
    qemu_meson_compiled_objects = [item for item in qemu_meson_records if item["object_exists"]]
    qemu_meson_build_mode_database_counts = Counter()
    for path in qemu_meson_compile_database_paths:
        lower_path = path.lower()
        if "build-ios-tci-arm64/" in lower_path:
            qemu_meson_build_mode_database_counts["TCI"] += 1
        elif "build-ios-arm64/" in lower_path:
            qemu_meson_build_mode_database_counts["JIT"] += 1
    qemu_meson_build_mode_source_counts = Counter(
        item["qemu_build_mode"] for item in qemu_meson_compiled_objects if item["qemu_build_mode"]
    )
    qemu_meson_compiled_source_unverified_count = len(qemu_meson_records) - len(qemu_meson_compiled_objects)
    qemu_meson_compiled_source_unmapped_count = sum(
        item["effective_license"] is None for item in qemu_meson_compiled_objects
    )
    qemu_meson_compiled_source_license_counts = Counter(
        item["effective_license"] or "UNMAPPED" for item in qemu_meson_compiled_objects
    )
    qemu_meson_compiled_gpl2_only_candidate_count = sum(
        item["gpl2_only_candidate"] for item in qemu_meson_compiled_objects
    )
    qemu_meson_compiled_restricted_policy_path_count = sum(
        item["qemu_restricted_gpl2_policy_path"] for item in qemu_meson_compiled_objects
    )
    qemu_meson_inventory_complete = (
        all(
            qemu_meson_build_mode_database_counts.get(mode, 0) > 0
            and qemu_meson_build_mode_source_counts.get(mode, 0) > 0
            for mode in ("JIT", "TCI")
        )
        and qemu_meson_compiled_source_unmapped_count == 0
        and qemu_meson_compiled_source_unverified_count == 0
    )
    compiled_sources.extend(xcode_records)
    compiled_sources.sort(key=lambda item: (item["compile_database"], item["source_path"], item["object_path"] or ""))
    qemu_xcode_gpl2_only_count = sum(item["gpl2_only_candidate"] for item in xcode_records)
    qemu_xcode_restricted_policy_count = sum(item["qemu_restricted_gpl2_policy_path"] for item in xcode_records)
    qemu_xcode_unmapped_count = sum(item["effective_license"] is None for item in xcode_records)
    qemu_xcode_license_counts = Counter(item["effective_license"] or "UNMAPPED" for item in xcode_records)
    # Meson databases can contain unbuilt targets and PHONY entries. Count a source
    # as compiled only when its object file is present in the completed build tree.
    # Xcode DerivedData records are emitted only when both the object and source exist.
    # as compiled only when its object file is present in the completed build tree.
    compiled_objects = [item for item in compiled_sources if item["object_exists"]]
    compiled_source_object_unverified_count = len(compiled_sources) - len(compiled_objects)
    compiled_source_license_counts = Counter(
        item["effective_license"] or "UNMAPPED" for item in compiled_objects
    )
    compiled_gpl2_only_count = sum(item["gpl2_only_candidate"] for item in compiled_objects)
    compiled_restricted_policy_count = sum(item["qemu_restricted_gpl2_policy_path"] for item in compiled_objects)
    compiled_missing_spdx_count = sum(item["source_spdx"] is None for item in compiled_objects)
    compiled_unmapped_count = sum(item["effective_license"] is None for item in compiled_objects)
    frameworks = framework_inventory(package_root)
    runtime_libraries = runtime_library_inventory(package_root)
    package_files = package_file_inventory(package_root)
    package_file_category_counts = Counter(item["category"] for item in package_files)
    qemu_link_maps = qemu_link_map_inventory(package_root)
    qemu_link_map_inventory_complete = all(
        item["present"] and item["sha256_matches"] and item["source_path_matches"]
        and item["object_table_found"] and item["target_shape_matches"] and item["object_count"] > 0
        for item in qemu_link_maps.values()
    )
    qemu_link_map_source_mapping = map_qemu_link_objects_to_sources(
        utm_root, qemu_link_maps, compiled_sources
    )
    qemu_link_map_source_inventory_complete = (
        qemu_link_map_inventory_complete
        and bool(qemu_link_map_source_mapping)
        and all(item["complete"] for item in qemu_link_map_source_mapping.values())
    )
    project_root = Path(__file__).resolve().parents[1]
    gpl2_policy_findings = check_gpl2_runtime_policy(
        package_root,
        qemu_link_map_source_mapping,
        package_files,
        project_root,
    )
    project_license_path = project_root / "LICENSE"
    project_license_text = (
        project_license_path.read_text(encoding="utf-8", errors="replace")
        if project_license_path.is_file()
        else ""
    )
    if "SPDX-License-Identifier: GPL-2.0-only" not in project_license_text:
        gpl2_policy_findings.append({
            "kind": "incompatible_project_license",
            "evidence": "LICENSE must declare SPDX-License-Identifier: GPL-2.0-only",
            "source": "project root licence",
        })
    dep5_path = project_root / ".reuse" / "dep5"
    dep5_text = dep5_path.read_text(encoding="utf-8", errors="replace") if dep5_path.is_file() else ""
    if "GPL-3.0-only" in dep5_text or "GPL-3.0-or-later" in dep5_text:
        gpl2_policy_findings.append({
            "kind": "incompatible_project_license",
            "evidence": ".reuse/dep5 still assigns GPLv3 to project files",
            "source": "project REUSE metadata",
        })
    gpl2_policy_compatible = not gpl2_policy_findings
    qemu_link_map_source_summary = {
        mode: {
            key: item[key]
            for key in (
                "object_count", "mapped_count", "ambiguous_count",
                "unmapped_count", "license_unmapped_count",
                "external_toolchain_runtime_count", "platform_link_stub_count",
                "platform_dynamic_library_count", "complete"
            )
        }
        for mode, item in qemu_link_map_source_mapping.items()
    }
    qemu_link_map_object_counts = {
        mode: item["object_count"] for mode, item in qemu_link_maps.items()
    }
    qemu_link_map_objects = {
        mode: {
            "map_path": item["path"],
            "object_table_found": item["object_table_found"],
            "object_count": item["object_count"],
            "object_paths": item["object_paths"],
        }
        for mode, item in qemu_link_maps.items()
    }

    copied_reports: list[str] = []
    for name in PACKAGE_REPORTS:
        source = package_root / name
        resolved_source = resolve_inside_root(source, package_root)
        if resolved_source is not None and resolved_source.is_file():
            destination = output_dir / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(resolved_source, destination)
            copied_reports.append(name)

    (output_dir / "license-files.txt").write_text(
        "\n".join(license_files) + ("\n" if license_files else ""),
        encoding="utf-8",
    )
    (output_dir / "spdx-summary.txt").write_text(
        "\n".join(f"{count:6d}  {expression}" for expression, count in sorted(spdx_counts.items()))
        + ("\n" if spdx_counts else "No SPDX identifiers found in scanned source headers.\n"),
        encoding="utf-8",
    )

    manifest: dict[str, Any] = {
        "utm_source": utm_root.name,
        "runtime_package": package_root.name,
        "license_file_count": len(license_files),
        "license_files": license_files,
        "copied_license_file_count": len(copied_license_files),
        "copied_license_files": copied_license_files,
        "spdx_expression_counts": dict(sorted(spdx_counts.items())),
        "spdx_files": {key: sorted(value) for key, value in sorted(spdx_files.items())},
        "qemu_source_root_count": len(qemu_source_roots),
        "qemu_source_roots": qemu_source_roots,
        "compile_database_count": len(compile_database_paths),
        "compile_database_paths": compile_database_paths,
        "qemu_meson_compile_database_count": len(qemu_meson_compile_database_paths),
        "qemu_meson_compile_database_paths": qemu_meson_compile_database_paths,
        "qemu_meson_build_mode_database_counts": dict(sorted(qemu_meson_build_mode_database_counts.items())),
        "qemu_meson_build_mode_source_counts": dict(sorted(qemu_meson_build_mode_source_counts.items())),
        "qemu_meson_inventory_complete": qemu_meson_inventory_complete,
        "qemu_link_map_inventory": qemu_link_maps,
        "qemu_link_map_inventory_complete": qemu_link_map_inventory_complete,
        "qemu_link_map_source_mapping": qemu_link_map_source_mapping,
        "qemu_link_map_source_inventory_complete": qemu_link_map_source_inventory_complete,
        "gpl2_distribution_policy_compatible": gpl2_policy_compatible,
        "gpl2_distribution_policy_findings": gpl2_policy_findings,
        "qemu_link_map_source_summary": qemu_link_map_source_summary,
        "qemu_link_map_object_counts": qemu_link_map_object_counts,
        "qemu_link_map_objects": qemu_link_map_objects,
        "qemu_meson_compiled_source_count": len(qemu_meson_compiled_objects),
        "qemu_meson_compiled_source_unverified_count": qemu_meson_compiled_source_unverified_count,
        "qemu_meson_compiled_gpl2_only_candidate_count": qemu_meson_compiled_gpl2_only_candidate_count,
        "qemu_meson_compiled_restricted_policy_path_count": qemu_meson_compiled_restricted_policy_path_count,
        "qemu_meson_compiled_source_unmapped_count": qemu_meson_compiled_source_unmapped_count,
        "qemu_meson_compiled_source_license_counts": dict(sorted(qemu_meson_compiled_source_license_counts.items())),
        "compile_database_entry_count": len(compiled_sources) - len(xcode_records),
        "xcode_derived_data_count": len(xcode_derived_data_paths),
        "xcode_derived_data_paths": xcode_derived_data_paths,
        "xcode_dependency_file_count": len(xcode_dependency_file_paths),
        "xcode_dependency_file_paths": xcode_dependency_file_paths,
        "xcode_build_mode_source_counts": dict(sorted(xcode_build_mode_source_counts.items())),
        "xcode_inventory_complete": xcode_inventory_complete,
        "qemu_xcode_compiled_source_count": len(xcode_records),
        "qemu_xcode_compiled_gpl2_only_candidate_count": qemu_xcode_gpl2_only_count,
        "qemu_xcode_compiled_restricted_policy_path_count": qemu_xcode_restricted_policy_count,
        "qemu_xcode_compiled_source_unmapped_count": qemu_xcode_unmapped_count,
        "qemu_xcode_compiled_source_license_counts": dict(sorted(qemu_xcode_license_counts.items())),
        "compiled_source_count": len(compiled_objects),
        "compiled_source_object_unverified_count": compiled_source_object_unverified_count,
        "compiled_source_license_counts": dict(sorted(compiled_source_license_counts.items())),
        "compiled_gpl2_only_candidate_count": compiled_gpl2_only_count,
        "compiled_restricted_policy_path_count": compiled_restricted_policy_count,
        "compiled_source_missing_spdx_count": compiled_missing_spdx_count,
        "compiled_source_unmapped_count": compiled_unmapped_count,
        "compiled_sources": compiled_sources,
        "framework_count": len(frameworks),
        "frameworks": frameworks,
        "runtime_library_count": len(runtime_libraries),
        "runtime_libraries": runtime_libraries,
        "package_file_count": len(package_files),
        "package_file_category_counts": dict(sorted(package_file_category_counts.items())),
        "package_files": package_files,
        "copied_package_reports": copied_reports,
        "review_status": "INVENTORY_ONLY_REQUIRES_QUALIFIED_LICENSE_REVIEW",
    }
    (output_dir / "license-manifest.json").write_text(
        json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    (output_dir / "gpl2-distribution-policy.json").write_text(
        json.dumps({
            "compatible": gpl2_policy_compatible,
            "findings": gpl2_policy_findings,
        }, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    (output_dir / "qemu-source-root-inventory.json").write_text(
        json.dumps(qemu_source_roots, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    (output_dir / "compiled-source-object-inventory.json").write_text(
        json.dumps(compiled_sources, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    (output_dir / "qemu-link-map-object-inventory.json").write_text(
        json.dumps(qemu_link_map_objects, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    (output_dir / "qemu-link-map-source-inventory.json").write_text(
        json.dumps(qemu_link_map_source_mapping, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    (output_dir / "xcode-derived-data-paths.txt").write_text(
        "\n".join(xcode_derived_data_paths) + ("\n" if xcode_derived_data_paths else ""),
        encoding="utf-8",
    )
    (output_dir / "xcode-derived-data-dependency-files.txt").write_text(
        "\n".join(xcode_dependency_file_paths) + ("\n" if xcode_dependency_file_paths else ""),
        encoding="utf-8",
    )

    qemu_url_path = resolve_inside_root(package_root / "QEMU-SOURCE-URL.txt", package_root)
    utm_revision_path = resolve_inside_root(package_root / "UTM-SOURCE-REVISION.txt", package_root)
    qemu_url = (
        qemu_url_path.read_text(encoding="utf-8").strip()
        if qemu_url_path is not None and qemu_url_path.is_file()
        else "not recorded"
    )
    utm_revision = (
        utm_revision_path.read_text(encoding="utf-8").strip()
        if utm_revision_path is not None and utm_revision_path.is_file()
        else "not recorded"
    )
    lines = [
        "# QEMU iOS runtime license and dependency inventory",
        "",
        "**Status: INVENTORY ONLY — NOT A LEGAL OPINION OR REDISTRIBUTION APPROVAL.**",
        "",
        f"- UTM source revision: {utm_revision}",
        f"- QEMU source URL: {qemu_url}",
        f"- JIT/TCI QEMU Meson link maps present with verified SHA-256 and source paths: {qemu_link_map_inventory_complete}",
        f"- JIT/TCI linked object-table entry counts: {qemu_link_map_object_counts}",
        f"- JIT/TCI linked objects reconciled to one hashed source and license record: {qemu_link_map_source_inventory_complete}",
        f"- GPL-2.0-only linked dependency policy passed: {gpl2_policy_compatible}",
        f"- Link-map source reconciliation counts by mode: {qemu_link_map_source_summary}",
        f"- License/copyright files found: {len(license_files)}",
        f"- License/copyright files copied into the review bundle: {len(copied_license_files)}",
        f"- Distinct SPDX expressions found in scanned source headers: {len(spdx_counts)}",
        f"- QEMU source roots discovered: {len(qemu_source_roots)}",
        f"- Meson compile databases discovered: {len(compile_database_paths)}",
        f"- QEMU core Meson compile databases discovered: {len(qemu_meson_compile_database_paths)}",
        f"- QEMU core Meson source/object pairs verified: {len(qemu_meson_compiled_objects)}",
        f"- QEMU core Meson source/object pairs without verified objects: {qemu_meson_compiled_source_unverified_count}",
        f"- QEMU core Meson source/object pairs by build mode: {dict(sorted(qemu_meson_build_mode_source_counts.items()))}",
        f"- Complete QEMU core JIT and TCI Meson inventory: {qemu_meson_inventory_complete}",
        f"- QEMU core Meson GPL-2.0-only candidates: {qemu_meson_compiled_gpl2_only_candidate_count}",
        f"- QEMU core Meson sources without license mapping: {qemu_meson_compiled_source_unmapped_count}",
        f"- Meson compile-database entries: {len(compiled_sources) - len(xcode_records)}",
        f"- Xcode DerivedData trees discovered: {len(xcode_derived_data_paths)}",
        f"- Xcode DerivedData dependency files discovered: {len(xcode_dependency_file_paths)}",
        f"- QEMU source/object pairs verified from Xcode DerivedData trees: {len(xcode_records)}",
        f"- Xcode source/object pairs by build mode: {dict(sorted(xcode_build_mode_source_counts.items()))}",
        f"- Complete supplemental JIT and TCI Xcode inventory: {xcode_inventory_complete}",
        f"- QEMU Xcode GPL-2.0-only candidates: {qemu_xcode_gpl2_only_count}",
        f"- QEMU Xcode sources without SPDX or a root default: {qemu_xcode_unmapped_count}",
        f"- Entries with verified object files present: {len(compiled_objects)}",
        f"- Entries without a verified object file: {compiled_source_object_unverified_count}",
        f"- Compiled GPL-2.0-only candidates: {compiled_gpl2_only_count}",
        f"- Compiled files in QEMU GPL-2-only contribution-policy paths: {compiled_restricted_policy_count}",
        f"- Compiled files without SPDX headers: {compiled_missing_spdx_count}",
        f"- Compiled files without a project license fallback: {compiled_unmapped_count}",
        f"- Packaged frameworks inventoried: {len(frameworks)}",
        f"- Packaged dylib/static libraries inventoried: {len(runtime_libraries)}",
        f"- Complete package files hashed: {len(package_files)}",
        f"- Firmware/data candidates hashed: {package_file_category_counts.get('firmware-data', 0)}",
        f"- Package reports copied: {', '.join(copied_reports) if copied_reports else 'none'}",
        "",
        "## SPDX expression counts",
        "",
    ]
    if spdx_counts:
        lines.extend(f"- {expression} — {count} source files" for expression, count in sorted(spdx_counts.items()))
    else:
        lines.append("- No SPDX headers were found in the scanned source headers; this does not mean the files are unlicensed.")
    lines.extend(["", "## QEMU source-root license statements", ""])
    if qemu_source_roots:
        for item in qemu_source_roots:
            lines.append(
                f"- {item['path']}: unannotated-source default "
                f"{item['unannotated_source_default'] or 'not identified'}; "
                f"LICENSE {item['license_file'] or 'not found'} "
                f"(SHA-256 {item['license_sha256'] or 'not available'})"
            )
            if item["gpl2_only_contribution_policy_paths"]:
                lines.append(
                    "  - QEMU LICENSE contribution-policy paths: "
                    + ", ".join(item["gpl2_only_contribution_policy_paths"])
                )
    else:
        lines.append("- No QEMU source roots matching build-*/qemu-* were found.")
    lines.extend(["", "## Compiled source/object inventory", ""])
    lines.append(
        f"- Full Meson and Xcode source/object records and hashes: compiled-source-object-inventory.json "
        f"({len(compiled_sources)} entries; {len(compile_database_paths)} Meson databases and {len(xcode_dependency_file_paths)} Xcode dependency files)"    )
    lines.append(f"- Entries with verified object files present: {len(compiled_objects)}")
    lines.append(f"- Entries without a verified object file: {compiled_source_object_unverified_count}")
    lines.append(
        "- This combines UTM dependency Meson compile databases, QEMU core Meson build/compile_commands.json records, and any supplemental QEMU source/object records from Xcode DerivedData; it is not the final linker closure and does not cover every Autotools/CMake target."
    )
    lines.append(
        f"- QEMU core Meson inventory complete for both JIT and TCI: {qemu_meson_inventory_complete}; verified QEMU core objects: {len(qemu_meson_compiled_objects)}."
    )
    gpl2_candidates = [item for item in compiled_objects if item["gpl2_only_candidate"]]
    if gpl2_candidates:
        lines.append("- GPL-2.0-only candidates found in compiled sources:")
        lines.extend(
            f"  - {item['source_path']} -> {item['object_path'] or 'object output unavailable'}"
            for item in gpl2_candidates
        )
    else:
        lines.append("- No GPL-2.0-only SPDX candidates were found among Meson and Xcode entries with verified object files.")
    if not qemu_meson_inventory_complete:
        lines.append("- QEMU core Meson source/object inventory is incomplete: both JIT and TCI require a build/compile_commands.json database and verified object files.")
    else:
        lines.append("- QEMU core Meson source/object inventory covers both JIT and TCI build trees; final linker closure remains unverified.")
    if not xcode_records:
        lines.append("- No additional QEMU source/object pairs were captured from Xcode DerivedData trees; this does not imply missing QEMU core objects because the core is inventoried through its Meson build directory.")
    else:
        lines.append("- QEMU source/object pairs captured from Xcode DerivedData trees: " + str(len(xcode_records)))
        lines.append("- QEMU source license counts from Xcode objects: " + ", ".join(f"{key}={value}" for key, value in sorted(qemu_xcode_license_counts.items())))
    restricted_candidates = [item for item in compiled_objects if item["qemu_restricted_gpl2_policy_path"]]

    if restricted_candidates:
        lines.append("- Compiled sources under QEMU LICENSE contribution-policy paths:")
        lines.extend(f"  - {item['source_path']}" for item in restricted_candidates)
    else:
        lines.append("- No verified compiled objects fall under the restricted paths listed by the QEMU LICENSE file.")
    unmapped_candidates = [item for item in compiled_objects if item["effective_license"] is None]
    if unmapped_candidates:
        lines.append("- Compiled sources requiring manual license mapping:")
        lines.extend(f"  - {item['source_path']}" for item in unmapped_candidates)
    elif compiled_objects:
        lines.append("- All entries with verified object files have an SPDX header or a recorded QEMU project-level default.")
    else:
        lines.append("- No compile-database object files were verified as present.")
    lines.extend(["", "## Packaged frameworks", ""])
    if frameworks:
        lines.extend(
            f"- {item['path']} — bundle {item.get('bundle_identifier') or 'unknown'}, executable {item.get('executable') or 'unknown'}, binary SHA-256 {item.get('binary_sha256') or 'not found'}"
            for item in frameworks
        )
    else:
        lines.append("- No framework directories were found in the package.")
    lines.extend(["", "## Runtime libraries", ""])
    if runtime_libraries:
        lines.extend(f"- {item['path']} — {item['size']} bytes, SHA-256 {item['sha256']}" for item in runtime_libraries)
    else:
        lines.append("- No dylib or static-library files were found.")
    lines.extend(["", "## Complete package file inventory", ""])
    if package_files:
        lines.extend(
            f"- [{item['category']}] {item['path']} — "
            + (f"{item['size']} bytes, SHA-256 {item['sha256']}" if "sha256" in item else f"symlink target {item['target']} (not followed)")
            for item in package_files
        )
    else:
        lines.append("- No regular files or symlinks were found in the runtime package.")
    lines.extend([
        "",
        "## Review notes",
        "",
        "- dependency-report.txt records Mach-O linked libraries and LC_RPATH entries for the packaged runtime and framework tree.",
        "- qemu-source-root-inventory.json records QEMU LICENSE defaults and contribution-policy paths as written in each discovered source tree; it is not a legal conclusion.",
        "- compiled-source-object-inventory.json maps Meson compile database source entries to object paths and hashes. It is not the final linked-object closure and does not cover all Autotools/CMake builds.",
        "- QEMU/JIT/qemu-link.map and QEMU/TCI/qemu-link.map preserve the actual Meson linker maps with verified SHA-256 and source-path manifests. qemu-link-map-source-inventory.json reconciles linked objects to exact compile outputs or unique mode-filtered archive-member basenames where possible; ambiguous and unmapped entries remain explicit and keep this inventory incomplete.",
        "- Link-map reconciliation is an engineering cross-reference, not proof of the complete dependency closure or a legal conclusion. Autotools/CMake and prebuilt dependency objects still require independent source/build provenance and qualified review.",
        "- runtime-file-inventory.txt, BUILD-INFO.txt, QEMU-SOURCE-URL.txt and UTM-SOURCE-REVISION.txt preserve build provenance.",
        "- license-files.txt inventories license/copyright files under the pinned UTM checkout and downloaded dependency source trees.",
        "- spdx-summary.txt counts SPDX identifiers found in the first 80 lines of scanned source files. Missing SPDX headers are not evidence of public-domain or permissive licensing.",
        "- The report does not determine which optional components are linked or dynamically loaded at runtime; compare the dependency report, QEMU configure flags and actual feature use.",
        "- A qualified reviewer must inspect exact linked source files, bundled frameworks, static/dynamic linkage, notices and redistribution obligations before enabling the binary artifact gate.",
        "- The QEMU runtime IPA/framework upload gate remains unchanged and must not be bypassed.",
        "",
    ])
    (output_dir / "license-review.md").write_text("\n".join(lines), encoding="utf-8")
    return manifest


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--utm-source", required=True, type=Path)
    parser.add_argument("--runtime-package", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()
    if not args.utm_source.is_dir():
        parser.error(f"UTM source directory does not exist: {args.utm_source}")
    if not args.runtime_package.is_dir():
        parser.error(f"runtime package directory does not exist: {args.runtime_package}")
    manifest = build_report(args.utm_source, args.runtime_package, args.output_dir)
    print(f"License inventory generated: {args.output_dir}")
    print(f"License files: {manifest['license_file_count']}; SPDX expressions: {len(manifest['spdx_expression_counts'])}; frameworks: {manifest['framework_count']}")
    print(f"Meson compile databases: {manifest['compile_database_count']}; compiled source/object records: {manifest['compiled_source_count']}")
    print("This is inventory only; it does not approve redistribution.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
