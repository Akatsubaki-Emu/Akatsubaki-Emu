import unittest
from pathlib import Path


class X86InstructionWindowTests(unittest.TestCase):
    def test_fetch_window_reuse_mutation_invalidation_and_unaligned_loads(self):
        root = Path(__file__).resolve().parents[2]
        interpreter = (root / "src" / "Runtime" / "X86_64Interpreter.swift").read_text(encoding="utf-8")
        memory = (root / "src" / "Runtime" / "GuestMemory.swift").read_text(encoding="utf-8")
        native = (root / "iSteam" / "NativeGuestMemory.cpp").read_text(encoding="utf-8")
        header = (root / "iSteam" / "NativeGuestMemory.h").read_text(encoding="utf-8")

        self.assertIn("prepareInstructionWindow(at: instructionAddress, maximumLength: fetchWindowLimit)", interpreter)
        self.assertIn("instructionWindow = [UInt8](repeating: 0, count: 15)", interpreter)
        self.assertIn("instructionFetchWindow = [UInt8](repeating: 0, count: 240)", interpreter)
        self.assertIn("maximumInterpreterFetchWindowLength = 64", interpreter)
        self.assertIn("instructionFetchWindowGeneration == generation", interpreter)
        self.assertIn("let generation = memory.mutationGeneration", interpreter)
        self.assertIn("instructionFetchWindowWasFull", interpreter)
        self.assertIn("memory.readPrefix(", interpreter)
        self.assertIn("maximumLength: fetchLimit", interpreter)
        self.assertIn("into: &instructionFetchWindow", interpreter)
        self.assertIn("instructionWindow[index] = instructionFetchWindow[offset + index]", interpreter)
        self.assertIn("var mutationGeneration: UInt64", memory)
        self.assertIn("isteam_guest_memory_generation(native)", memory)
        self.assertIn("isteam_guest_memory_generation(const ISteamGuestMemory *memory)", header)
        self.assertIn("std::atomic<uint64_t> mutationGeneration{0}", native)
        self.assertIn("mutationGeneration.fetch_add(1, std::memory_order_release)", native)

        fetch_byte = interpreter.split("private func fetchByte()", 1)[1].split("private func fetchUInt16()", 1)[0]
        fetch16 = interpreter.split("private func fetchUInt16()", 1)[1].split("private func readExecutableInteger", 1)[0]
        fetch32 = interpreter.split("private func fetchUInt32()", 1)[1].split("private func fetchUInt64()", 1)[0]
        fetch64 = interpreter.split("private func fetchUInt64()", 1)[1].split("private func executeStringInstruction", 1)[0]
        self.assertIn("guard instructionWindowCursor < 15", fetch_byte)
        self.assertIn("memory.readExecuteByte(offset: rip)", fetch_byte)
        self.assertIn("raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)", fetch16)
        self.assertIn("raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)", fetch32)
        self.assertIn("raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)", fetch64)
        self.assertIn("instructionWindowCursor += 2", fetch16)
        self.assertIn("instructionWindowCursor += 4", fetch32)
        self.assertIn("instructionWindowCursor += 8", fetch64)
        self.assertNotIn("Data(count: 15)", interpreter)


if __name__ == "__main__":
    unittest.main()
