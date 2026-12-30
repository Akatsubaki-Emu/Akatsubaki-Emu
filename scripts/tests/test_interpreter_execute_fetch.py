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
        self.assertIn("case 0x98:", eligibility)
        self.assertIn("case 0x99:", eligibility)
        self.assertIn("cursor + 2 <= pageRemaining", eligibility)
        # Immediate MOV opcodes were deliberately removed from AOT eligibility;
        # their interpreter side exits must not reintroduce an immediate-length gate.
        self.assertNotIn("let immediateBytes =", eligibility)
        self.assertNotIn("case 0xB0...0xB7:", eligibility)
        self.assertNotIn("case 0xB8...0xBF:", eligibility)
        self.assertNotIn("case 0xC6:", eligibility)
        self.assertIn("instructionEnd <= pageRemaining", eligibility)

        lea = SOURCE.split("private func canTranslateLEAAtCurrentWindow", 1)[1].split(
            "private func prepareInstructionWindow", 1
        )[0]
        self.assertIn("instructionEnd <= pageRemaining", lea)



    def test_16_bit_imul_forms_are_admitted_by_operand_size_override(self):
        one_byte_gate = SOURCE.split("let wordOperation = ", 1)[1].split(
            "let wordALUOperation", 1
        )[0]
        self.assertIn("opcode == 0x69", one_byte_gate)
        self.assertIn("opcode == 0x6B", one_byte_gate)

        two_byte_gate = SOURCE.split("let supports16BitPrefix =", 1)[1].split(
            "guard supports16BitPrefix", 1
        )[0]
        self.assertIn("second == 0xAF", two_byte_gate)

    def test_byte_accumulator_immediate_forms_are_admitted_with_ignored_66_prefix(self):
        byte_gate = SOURCE.split("let byteOperation =", 1)[1].split(
            "let wordOperation", 1
        )[0]
        for opcode in ("0x04", "0x0C", "0x14", "0x1C", "0x24", "0x2C", "0x34", "0x3C"):
            self.assertIn(opcode, byte_gate)
        self.assertIn(
            "case 0x04, 0x0C, 0x14, 0x1C, 0x24, 0x2C, 0x34, 0x3C",
            SOURCE,
        )
    def test_word_accumulator_immediate_forms_are_admitted_by_operand_size_override(self):
        word_gate = SOURCE.split("let wordALUOperation = ", 1)[1].split(
            "let wordUnaryOperation", 1
        )[0]
        for opcode in ("0x05", "0x0D", "0x15", "0x1D", "0x25", "0x2D", "0x35", "0x3D"):
            self.assertIn(opcode, word_gate)
        self.assertIn(
            "case 0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D",
            SOURCE,
        )
        self.assertIn("Int64(Int32(bitPattern: immediate))", SOURCE)


    def test_group2_zero_effective_count_preserves_memory_writeback(self):
        self.assertNotIn("if maskedCount == 0 || carryRotateHasZeroEffectiveCount", SOURCE)
        self.assertNotIn("does not access or write its operand", SOURCE)
        self.assertIn("Zero-effective counts preserve ALU value/flags, but memory", SOURCE)
        self.assertIn("operands still require the architectural read-modify-write access.", SOURCE)
        self.assertIn("writeByteOperand(UInt8(truncatingIfNeeded: result.value)", SOURCE)
        self.assertIn("writeWordOperand(UInt16(truncatingIfNeeded: result.value)", SOURCE)
        self.assertIn("writeOperand(result.value, to: decoded.operand, width64: width64)", SOURCE)



if __name__ == "__main__":
    unittest.main()
