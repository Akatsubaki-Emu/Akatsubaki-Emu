from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = (ROOT / "src" / "Runtime" / "X86_64Interpreter.swift").read_text(encoding="utf-8")


class InterpreterExecuteFetchTests(unittest.TestCase):
    def test_instruction_fetch_slow_path_checks_execute_permission(self):
        fetch = SOURCE.split("private func fetchByte() -> UInt8? {", 1)[1].split(
            "private func fetchUInt16()", 1
        )[0]
        self.assertIn("memory.readExecuteByte(offset: rip)", fetch)
        self.assertNotIn("memory.readByte(offset: rip)", fetch)

    def test_decode_window_stays_bounded_while_fetch_cache_is_reused(self):
        self.assertIn("private var instructionWindow = [UInt8](repeating: 0, count: 15)", SOURCE)
        self.assertIn("instructionFetchWindow = [UInt8](repeating: 0, count: 240)", SOURCE)
        self.assertIn("maximumInterpreterFetchWindowLength = 64", SOURCE)
        self.assertIn("prepareInstructionWindow(at: instructionAddress, maximumLength: fetchWindowLimit)", SOURCE)
        self.assertIn("memory.mutationGeneration", SOURCE)
        self.assertIn("maximumLength: fetchLimit", SOURCE)
        self.assertIn("into: &instructionFetchWindow", SOURCE)
        self.assertIn("instructionFetchWindowWasFull", SOURCE)


    def test_endbr64_aot_eligibility_requires_complete_instruction_in_page(self):
        eligibility = SOURCE.split("private func canStartAOTBlock() -> Bool {", 1)[1].split(
            "private func canTranslateRegisterXCHGAtCurrentWindow", 1
        )[0]
        self.assertIn("instructionWindow[0] == 0xF3", eligibility)
        self.assertIn("instructionWindowLength >= 4", eligibility)
        self.assertIn("pageRemaining >= 4", eligibility)
        self.assertIn("instructionWindow[1] == 0x0F", eligibility)
        self.assertIn("instructionWindow[2] == 0x1E", eligibility)
        self.assertIn("instructionWindow[3] == 0xFA", eligibility)

    def test_aot_eligibility_never_crosses_guest_page_boundary(self):
        eligibility = SOURCE.split("private func canStartAOTBlock() -> Bool {", 1)[1].split(
            "private func canTranslateRegisterXCHGAtCurrentWindow", 1
        )[0]
        self.assertIn("let pageRemaining = 4096 - Int(rip & 0xFFF)", eligibility)
        self.assertIn("cursor < min(instructionWindowLength, pageRemaining)", eligibility)
        self.assertIn("case 0x98, 0x99:", eligibility)
        self.assertIn("cursor + 2 <= pageRemaining", eligibility)
        self.assertIn("let immediateBytes = rex & 0x08 != 0 ? 8 : (operandSizeOverride ? 2 : 4)", eligibility)
        self.assertIn("instructionEnd <= pageRemaining", eligibility)

        lea = SOURCE.split("private func canTranslateLEAAtCurrentWindow", 1)[1].split(
            "private func prepareInstructionWindow", 1
        )[0]
        self.assertIn("instructionEnd <= pageRemaining", lea)



if __name__ == "__main__":
    unittest.main()
