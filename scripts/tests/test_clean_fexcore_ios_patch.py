# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

from patch_clean_fexcore_for_ios import patch_crc32_apple, patch_f80_sincos


class CleanFEXCoreAppleMathPatchTests(unittest.TestCase):
    def test_uses_portable_sin_cos_on_apple_and_keeps_linux_sincos(self):
        source = """#ifdef _WIN32
    sin = ::sin(src);
    cos = ::cos(src);
#else
    sincos(src, &sin, &cos);
#endif
"""
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "F80Fallbacks.h"
            path.write_text(source, encoding="utf-8")

            patch_f80_sincos(path)

            patched = path.read_text(encoding="utf-8")

        self.assertIn("#if defined(_WIN32) || defined(__APPLE__)", patched)
        self.assertIn("sin = ::sin(src);", patched)
        self.assertIn("cos = ::cos(src);", patched)
        self.assertIn("#else\n    sincos(src, &sin, &cos);\n#endif", patched)

    def test_rejects_unrecognised_or_ambiguous_source(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "F80Fallbacks.h"
            path.write_text("sincos(src, &sin, &cos);\n", encoding="utf-8")
            with self.assertRaises(RuntimeError):
                patch_f80_sincos(path)


class CleanFEXCoreAppleCRC32PatchTests(unittest.TestCase):
    def test_uses_portable_crc32_fallback_on_apple(self):
        source = """#if defined(ARCHITECTURE_arm64)
#include <arm_acle.h>
#endif

#if defined(ARCHITECTURE_arm64)
#define do_crc(type, suffix) while (Size >= sizeof(type)) { Result = __crc32##suffix(Result, *Ptr); }
  do_crc(uint64_t, d);
#else
  // Emulate arm64 crc32.
  Result = SoftwareCRC32(Ptr, Size);
#endif
"""
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "crc32.h"
            path.write_text(source, encoding="utf-8")

            patch_crc32_apple(path)

            patched = path.read_text(encoding="utf-8")

        self.assertEqual(patched.count("#if defined(ARCHITECTURE_arm64) && !defined(__APPLE__)"), 2)
        self.assertIn("#if defined(ARCHITECTURE_arm64) && !defined(__APPLE__)\\n#include <arm_acle.h>\\n#endif", patched)
        self.assertIn("// Emulate arm64 crc32.", patched)
        self.assertIn("Result = SoftwareCRC32(Ptr, Size);", patched)

    def test_rejects_unrecognised_or_ambiguous_crc_source(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "crc32.h"
            path.write_text("#if defined(ARCHITECTURE_arm64)\\n#endif\\n", encoding="utf-8")
            with self.assertRaises(RuntimeError):
                patch_crc32_apple(path)


if __name__ == "__main__":
    unittest.main()
