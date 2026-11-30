#!/usr/bin/env python3
"""Regression tests for the self-creating static x86-64 file-I/O smoke guest."""
from __future__ import annotations

import importlib.util
import struct
import unittest
from pathlib import Path

BUILDER_PATH = Path(__file__).resolve().parents[1] / "build_hybrid_fileio_smoke_elf.py"
SPEC = importlib.util.spec_from_file_location("hybrid_fileio_smoke_builder", BUILDER_PATH)
assert SPEC is not None and SPEC.loader is not None
builder = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(builder)


class HybridFileIOSmokeELFTests(unittest.TestCase):
    def test_elf_is_static_x86_64_with_rx_and_rw_load_segments(self):
        image = builder.build_elf()
        self.assertEqual(image[:4], b"\x7fELF")
        self.assertEqual(image[4], 2)
        self.assertEqual(struct.unpack_from("<H", image, 18)[0], 62)
        self.assertEqual(struct.unpack_from("<Q", image, 24)[0], builder.BASE)
        self.assertEqual(struct.unpack_from("<H", image, 56)[0], 2)
        self.assertEqual(struct.unpack_from("<I", image, 68)[0], 5)
        self.assertEqual(struct.unpack_from("<I", image, 68 + 56)[0], 6)
        self.assertEqual(len(image), 3 * builder.PAGE)

    def test_guest_creates_writes_reopens_reads_and_prints_file(self):
        code = builder.build_code()
        self.assertEqual(code.count(b"\x0f\x05"), 8)
        self.assertEqual(code.count(builder.mov_imm32(0xB8, 257)), 2)
        self.assertEqual(code.count(builder.mov_imm32(0xB8, 1)), 2)
        self.assertEqual(code.count(builder.mov_imm32(0xB8, 0)), 1)
        self.assertEqual(code.count(builder.mov_imm32(0xB8, 3)), 2)
        self.assertEqual(code.count(builder.mov_imm32(0xB8, 60)), 1)
        self.assertEqual(code.count(builder.mov_rdi_at_fdcwd()), 2)
        self.assertIn(builder.mov_imm32(0xBA, 0x241), code)
        self.assertIn(b"\x41\xBA" + struct.pack("<I", 0o644), code)
        image = builder.build_elf()
        self.assertIn(builder.PATH, image)
        self.assertIn(builder.EXPECTED, image)
        buffer_start = 2 * builder.PAGE + builder.BUFFER_OFFSET
        self.assertEqual(
            image[buffer_start:buffer_start + builder.BUFFER_SIZE],
            bytes(builder.BUFFER_SIZE),
        )


if __name__ == "__main__":
    unittest.main()
