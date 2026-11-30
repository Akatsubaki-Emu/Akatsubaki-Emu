#!/usr/bin/env python3
"""Build a static x86-64 Linux ELF that opens and reads a file in its guest working directory."""
from __future__ import annotations

import argparse
import struct
from pathlib import Path

BASE = 0x401000
DATA = 0x402000
PAGE = 0x1000
PATH_OFFSET = 0
BUFFER_OFFSET = 0x100
PATH = b"/sample.txt\0"
BUFFER_SIZE = 128
EXPECTED = b"KENRAN_BUTO_FILE_IO_OK\n"


def mov_imm32(opcode: int, value: int) -> bytes:
    return bytes((opcode,)) + struct.pack("<I", value)


def lea_rsi_rip(code: bytearray, target: int) -> None:
    code.extend(b"\x48\x8D\x35\x00\x00\x00\x00")
    displacement_offset = len(code) - 4
    next_instruction = BASE + len(code)
    struct.pack_into("<i", code, displacement_offset, target - next_instruction)


def build_code() -> bytes:
    code = bytearray()
    # openat(AT_FDCWD, "/sample.txt", O_RDONLY, 0)
    code += mov_imm32(0xB8, 257)
    code += mov_imm32(0xBF, 0xFFFFFF9C)
    lea_rsi_rip(code, DATA + PATH_OFFSET)
    code += mov_imm32(0xBA, 0)
    code += b"\x41\xBA\x00\x00\x00\x00"
    code += b"\x0F\x05"
    code += b"\x48\x89\xC3"  # save returned guest fd in RBX

    # read(fd, buffer, BUFFER_SIZE)
    code += mov_imm32(0xB8, 0)
    code += b"\x48\x89\xDF"  # RDI = RBX
    lea_rsi_rip(code, DATA + BUFFER_OFFSET)
    code += mov_imm32(0xBA, BUFFER_SIZE)
    code += b"\x0F\x05"
    code += b"\x48\x89\xC2"  # RDX = bytes read

    # write(1, buffer, bytes_read)
    code += mov_imm32(0xB8, 1)
    code += mov_imm32(0xBF, 1)
    lea_rsi_rip(code, DATA + BUFFER_OFFSET)
    code += b"\x0F\x05"

    # close(fd); exit(0)
    code += mov_imm32(0xB8, 3)
    code += b"\x48\x89\xDF"
    code += b"\x0F\x05"
    code += mov_imm32(0xB8, 60)
    code += b"\x31\xFF"
    code += b"\x0F\x05"
    return bytes(code)


def build_elf() -> bytes:
    code = build_code()
    text = bytearray(PAGE)
    text[:len(code)] = code
    data = bytearray(PAGE)
    data[PATH_OFFSET:PATH_OFFSET + len(PATH)] = PATH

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
    print("expected guest file contents: " + EXPECTED.decode().replace("\n", "\\n"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
