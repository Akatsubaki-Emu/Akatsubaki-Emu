import platform
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


class X86HardwareRMWTest(unittest.TestCase):
    def test_cmpxchg_memory_operand_write_cycle_matches_hardware(self):
        if platform.system() != "Linux" or platform.machine().lower() not in ("x86_64", "amd64"):
            self.skipTest("native CMPXCHG hardware oracle requires Linux x86-64")

        compiler = shutil.which("cc") or shutil.which("gcc") or shutil.which("clang")
        if compiler is None:
            self.skipTest("a C compiler is required for the native x86-64 hardware oracle")

        fixture = Path(__file__).parent / "fixtures" / "cmpxchg_readonly_hardware.c"
        with tempfile.TemporaryDirectory(prefix="akatsubaki-cmpxchg-hw-") as temporary:
            executable = Path(temporary) / "cmpxchg_readonly_hardware"
            compiled = subprocess.run(
                [compiler, "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", str(fixture), "-o", str(executable)],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertEqual(compiled.returncode, 0, compiled.stdout + compiled.stderr)
            result = subprocess.run([str(executable)], check=False, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(result.stdout.count("PASS "), 11, result.stdout)
            self.assertIn("unlocked read-only mismatch", result.stdout)
            self.assertIn("locked read-only mismatch", result.stdout)
            self.assertIn("unlocked writable mismatch", result.stdout)
            self.assertIn("locked writable match", result.stdout)
            self.assertIn("no-operation control", result.stdout)
            self.assertIn("unlocked writable mismatch dirties shared page", result.stdout)
            self.assertIn("locked writable mismatch dirties shared page", result.stdout)


if __name__ == "__main__":
    unittest.main()
