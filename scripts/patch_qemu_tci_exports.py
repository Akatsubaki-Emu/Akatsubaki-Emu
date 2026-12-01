#!/usr/bin/env python3
"""Prepare QEMU's no-JIT TCI export list for Akatsubaki's runtime bridge."""
from pathlib import Path
import sys
import re

REQUIRED_EXPORTS = ("qemu_init;", "qemu_main_loop;", "qemu_cleanup;")
SHUTDOWN_EXPORT = "qemu_system_shutdown_request;"
JIT_CALLBACK_EXPORT = "isteam_qemu_set_jit_callbacks;"
TCI_MARKER_EXPORT = "isteam_qemu_tci_backend_marker;"
TCI_MARKER_BLOCK = """/* Akatsubaki build-time proof of the standard TCI backend. */
#if !defined(TCG_TARGET_INTERPRETER) || !TCG_TARGET_INTERPRETER
#error "Akatsubaki TCI marker requires the standard TCG interpreter target"
#endif
__attribute__((visibility("default")))
const char isteam_qemu_tci_backend_marker[] = "standard-tci";"""


def patch_exported_symbols(source: str) -> str:
    lines = source.splitlines()
    for symbol in REQUIRED_EXPORTS:
        count = sum(1 for line in lines if line.strip() == symbol)
        if count != 1:
            raise SystemExit(
                f"QEMU system/qemu.symbols must contain exactly one {symbol!r} entry; found {count}"
            )

    closing = [index for index, line in enumerate(lines) if line.strip() == "};"]
    if len(closing) != 1:
        raise SystemExit("QEMU system/qemu.symbols must contain exactly one closing '};' line")

    shutdown_count = sum(1 for line in lines if line.strip() == SHUTDOWN_EXPORT)
    jit_count = sum(1 for line in lines if line.strip() == JIT_CALLBACK_EXPORT)
    marker_count = sum(1 for line in lines if line.strip() == TCI_MARKER_EXPORT)
    if shutdown_count > 1:
        raise SystemExit("QEMU system/qemu.symbols contains duplicate shutdown exports")
    if jit_count > 1:
        raise SystemExit("QEMU system/qemu.symbols contains duplicate StikJIT callback exports")
    if marker_count > 1:
        raise SystemExit("QEMU system/qemu.symbols contains duplicate standard-TCI backend marker exports")

    # TCI has no executable-memory callback. Remove one left by a reused source tree,
    # while retaining the common QEMU lifecycle and graceful-shutdown exports.
    lines = [line for line in lines if line.strip() != JIT_CALLBACK_EXPORT]
    if shutdown_count == 0:
        closing_index = next(index for index, line in enumerate(lines) if line.strip() == "};")
        lines.insert(closing_index, "  " + SHUTDOWN_EXPORT)
    if marker_count == 0:
        closing_index = next(index for index, line in enumerate(lines) if line.strip() == "};")
        lines.insert(closing_index, "  " + TCI_MARKER_EXPORT)

    if sum(1 for line in lines if line.strip() == SHUTDOWN_EXPORT) != 1:
        raise SystemExit("QEMU TCI shutdown export verification failed")
    if any(line.strip() == JIT_CALLBACK_EXPORT for line in lines):
        raise SystemExit("QEMU TCI export list still contains the StikJIT callback")
    if sum(1 for line in lines if line.strip() == TCI_MARKER_EXPORT) != 1:
        raise SystemExit("QEMU TCI standard-backend marker export verification failed")
    if any(sum(1 for line in lines if line.strip() == symbol) != 1 for symbol in REQUIRED_EXPORTS):
        raise SystemExit("QEMU TCI lifecycle export verification failed")

    return "\n".join(lines) + ("\n" if source.endswith("\n") else "")


def patch_tci_backend_source(source: str) -> str:
    marker_count = source.count("isteam_qemu_tci_backend_marker")
    if marker_count > 1:
        raise SystemExit("QEMU TCI source contains duplicate backend marker definitions")
    if marker_count == 1:
        if TCI_MARKER_BLOCK not in source:
            raise SystemExit("QEMU TCI source contains an unexpected backend marker definition")
        return source
    return source.rstrip() + "\\n\\n" + TCI_MARKER_BLOCK + "\\n"


def patch_file(path: Path) -> None:
    if not path.is_file():
        raise SystemExit(f"QEMU export list is missing: {path}")
    qemu_root = path.parent.parent
    tci_source_path = qemu_root / "tcg" / "tci.c"
    tci_header_path = qemu_root / "tcg" / "tci" / "tcg-target.h"
    if not tci_source_path.is_file():
        raise SystemExit(f"QEMU TCI source is missing: {tci_source_path}")
    if not tci_header_path.is_file():
        raise SystemExit(f"QEMU TCI target header is missing: {tci_header_path}")

    header = tci_header_path.read_text(encoding="utf-8")
    if re.search(r"^\\s*#define\\s+TCG_TARGET_INTERPRETER\\s+1\\b", header, re.MULTILINE) is None:
        raise SystemExit("QEMU TCI target header does not define TCG_TARGET_INTERPRETER=1")

    symbols_source = path.read_text(encoding="utf-8")
    tci_source = tci_source_path.read_text(encoding="utf-8")
    patched_symbols = patch_exported_symbols(symbols_source)
    patched_tci_source = patch_tci_backend_source(tci_source)
    if patched_symbols != symbols_source:
        path.write_text(patched_symbols, encoding="utf-8")
    if patched_tci_source != tci_source:
        tci_source_path.write_text(patched_tci_source, encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_qemu_tci_exports.py /path/to/qemu/system/qemu.symbols")
    patch_file(Path(sys.argv[1]))
    print("Prepared the compile-time standard-TCI marker and lifecycle exports; removed the StikJIT callback export.")


if __name__ == "__main__":
    main()
