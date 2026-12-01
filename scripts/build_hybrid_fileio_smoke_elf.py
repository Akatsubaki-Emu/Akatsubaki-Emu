#!/usr/bin/env python3
"""Build a static x86-64 Linux guest that persists a file across launches."""
from __future__ import annotations

import argparse
import struct
from pathlib import Path

BASE = 0x401000
DATA = 0x402000
PAGE = 0x1000
PATH_OFFSET = 0
EXPECTED_OFFSET = 0x80
BUFFER_OFFSET = 0x100
CREATED_OFFSET = 0x140
PERSISTED_OFFSET = 0x180
PATH = b"/sample.txt\0"
EXPECTED = b"KENRAN_BUTO_FILE_IO_OK\n"
CREATED = b"KENRAN_BUTO_FILE_IO_CREATED\n"
PERSISTED = b"KENRAN_BUTO_FILE_IO_PERSISTED\n"
BUFFER_SIZE = len(EXPECTED)


def mov_imm32(opcode: int, value: int) -> bytes:
    return bytes((opcode,)) + struct.pack("<I", value)


def mov_rdi_at_fdcwd() -> bytes:
    # movabs rdi, -100 (AT_FDCWD), preserving the signed 64-bit syscall argument.
    return b"\x48\xBF" + struct.pack("<Q", (1 << 64) - 100)


def lea_rsi_rip(code: bytearray, target: int) -> None:
    code.extend(b"\x48\x8D\x35\x00\x00\x00\x00")
    displacement_offset = len(code) - 4
    next_instruction = BASE + len(code)
    struct.pack_into("<i", code, displacement_offset, target - next_instruction)


def emit_openat(code: bytearray, flags: int, mode: int) -> None:
    code.extend(mov_imm32(0xB8, 257))
    code.extend(mov_rdi_at_fdcwd())
    lea_rsi_rip(code, DATA + PATH_OFFSET)
    code.extend(mov_imm32(0xBA, flags))
    code.extend(b"\x41\xBA" + struct.pack("<I", mode))
    code.extend(b"\x0F\x05")


def emit_write(code: bytearray, fd: int, data_offset: int, length: int) -> None:
    code.extend(mov_imm32(0xB8, 1))
    code.extend(mov_imm32(0xBF, fd))
    lea_rsi_rip(code, DATA + data_offset)
    code.extend(mov_imm32(0xBA, length))
    code.extend(b"\x0F\x05")


def emit_close(code: bytearray) -> None:
    code.extend(mov_imm32(0xB8, 3))
    code.extend(b"\x48\x89\xDF")  # RDI = saved fd in RBX
    code.extend(b"\x0F\x05")


def emit_exit(code: bytearray) -> None:
    code.extend(mov_imm32(0xB8, 60))
    code.extend(b"\x31\xFF\x0F\x05")


def build_code() -> bytes:
    code = bytearray()

    # First launch: O_EXCL creates the sentinel and writes its contents.
    emit_openat(code, 0xC1, 0o644)  # O_WRONLY | O_CREAT | O_EXCL
    code.extend(b"\x48\x85\xC0")  # test rax, rax
    branch_displacement = len(code) + 1
    code.extend(b"\x78\x00")  # js existing_file
    code.extend(b"\x48\x89\xC3")  # save fd in RBX
    code.extend(mov_imm32(0xB8, 1))
    code.extend(b"\x48\x89\xDF")
    lea_rsi_rip(code, DATA + EXPECTED_OFFSET)
    code.extend(mov_imm32(0xBA, len(EXPECTED)))
    code.extend(b"\x0F\x05")
    emit_close(code)
    emit_write(code, 1, CREATED_OFFSET, len(CREATED))
    emit_exit(code)

    # Later launches: O_EXCL returns -EEXIST, so read the original file.
    existing_file = len(code)
    displacement = existing_file - (branch_displacement + 1)
    if not -128 <= displacement <= 127:
        raise ValueError("persistence branch is outside the x86 short-jump range")
    code[branch_displacement] = displacement & 0xFF

    emit_openat(code, 0, 0)  # O_RDONLY
    code.extend(b"\x48\x89\xC3")
    code.extend(mov_imm32(0xB8, 0))  # read
    code.extend(b"\x48\x89\xDF")
    lea_rsi_rip(code, DATA + BUFFER_OFFSET)
    code.extend(mov_imm32(0xBA, BUFFER_SIZE))
    code.extend(b"\x0F\x05")
    code.extend(b"\x48\x89\xC2")  # RDX = bytes read
    code.extend(mov_imm32(0xB8, 1))
    code.extend(mov_imm32(0xBF, 1))
    lea_rsi_rip(code, DATA + BUFFER_OFFSET)
    code.extend(b"\x0F\x05")
    emit_close(code)
    emit_write(code, 1, PERSISTED_OFFSET, len(PERSISTED))
    emit_exit(code)
    return bytes(code)


def build_elf() -> bytes:
    code = build_code()
    text = bytearray(PAGE)
    text[:len(code)] = code
    data = bytearray(PAGE)
    data[PATH_OFFSET:PATH_OFFSET + len(PATH)] = PATH
    data[EXPECTED_OFFSET:EXPECTED_OFFSET + len(EXPECTED)] = EXPECTED
    data[CREATED_OFFSET:CREATED_OFFSET + len(CREATED)] = CREATED
    data[PERSISTED_OFFSET:PERSISTED_OFFSET + len(PERSISTED)] = PERSISTED

    ident = b"\x7fELF" + bytes((2, 1, 1, 0, 0)) + bytes(7)
    ehdr = struct.pack("<16sHHIQQQIHHHHHH", ident, 2, 62, 1, BASE, 64, 0, 0, 64, 56, 2, 64, 0, 0)
    phdr_rx = struct.pack("<IIQQQQQQ", 1, 5, 0, 0x400000, 0x400000, 2 * PAGE, 2 * PAGE, PAGE)
    phdr_rw = struct.pack("<IIQQQQQQ", 1, 6, 2 * PAGE, DATA, DATA, PAGE, PAGE, PAGE)
    header = ehdr + phdr_rx + phdr_rw
    image = bytearray(PAGE)
    image[:len(header)] = header
    image += text
    image += data
    return bytes(image)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", default="hybrid_fileio_smoke.elf")
    args = parser.parse_args()
    output = Path(args.output)
    image = build_elf()
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(image)
    output.chmod(0o755)
    print(f"wrote {output} ({len(image)} bytes)")
    print("first launch marker: " + CREATED.decode().strip())
    print("subsequent launch marker: " + PERSISTED.decode().strip())
    print("persistent guest file contents: " + EXPECTED.decode().replace("\n", "\\n"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
