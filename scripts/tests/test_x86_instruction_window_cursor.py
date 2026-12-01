import unittest
from pathlib import Path


class X86InstructionWindowCursorTests(unittest.TestCase):
    def test_decode_cursor_keeps_architectural_instruction_limit(self):
        root = Path(__file__).resolve().parents[2]
        interpreter = (root / "src" / "Runtime" / "X86_64Interpreter.swift").read_text(encoding="utf-8")
        self.assertIn("instructionWindow = [UInt8](repeating: 0, count: 15)", interpreter)
        self.assertIn("instructionFetchWindow = [UInt8](repeating: 0, count: 240)", interpreter)
        self.assertIn("maximumInterpreterFetchWindowLength = 64", interpreter)
        self.assertIn("instructionWindowCursor = 0", interpreter)
        self.assertIn("instructionLengthExceeded = true", interpreter)

        fetch_byte = interpreter.split("private func fetchByte()", 1)[1].split("private func fetchUInt16()", 1)[0]
        fetch16 = interpreter.split("private func fetchUInt16()", 1)[1].split("private func readExecutableInteger", 1)[0]
        fetch32 = interpreter.split("private func fetchUInt32()", 1)[1].split("private func fetchUInt64()", 1)[0]
        fetch64 = interpreter.split("private func fetchUInt64()", 1)[1].split("private func executeStringInstruction", 1)[0]

        self.assertIn("instructionWindowCursor < 15", fetch_byte)
        self.assertIn("instructionWindowCursor <= 13", fetch16)
        self.assertIn("instructionWindowCursor <= 11", fetch32)
        self.assertIn("instructionWindowCursor <= 7", fetch64)
        for fetch, width in ((fetch16, 2), (fetch32, 4), (fetch64, 8)):
            self.assertIn(f"instructionWindowCursor += {width}", fetch)
            self.assertIn(f"rip &+= {width}", fetch)


if __name__ == "__main__":
    unittest.main()
