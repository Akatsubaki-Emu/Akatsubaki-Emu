import unittest
from pathlib import Path


class LinuxWritevContractTests(unittest.TestCase):
    def test_writev_is_bounded_and_uses_guest_memory(self):
        source = Path("src/Runtime/LinuxSyscallDispatcher.swift").read_text(encoding="utf-8")
        self.assertIn("case 20:", source)
        self.assertIn("writeVector(descriptor: arg0, vectors: arg1, count: arg2)", source)
        self.assertIn("maximumVectorCount: UInt64 = 1024", source)
        self.assertIn("maximumVectorBytes: UInt64 = 1_048_576", source)

        # Iovec validation is shared by readv and writev; check the parser,
        # rather than requiring its overflow and guest-table reads in writeVector.
        parser = source.split("private func parseVectorSegments", 1)[1].split(
            "/// Implements bounded Linux readv", 1
        )[0]
        self.assertIn("count.multipliedReportingOverflow(by: 16)", parser)
        self.assertIn("memory.read(offset: vectors, length: Int(tableByteCount))", parser)
        self.assertIn("raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)", parser)
        self.assertIn("raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)", parser)
        self.assertIn("length <= UInt64(Int.max)", parser)
        self.assertIn("nextTotal <= Self.maximumVectorBytes", parser)

        write_vector = source.split("private func writeVector", 1)[1].split(
            "private func logGuestOutput", 1
        )[0]
        self.assertIn("var output = Data(count: Int(parsed.total))", write_vector)
        self.assertIn("into: &output, destinationOffset: destinationOffset", write_vector)
        self.assertNotIn("readUInt64Pair", write_vector)
        self.assertNotIn("output.append(bytes)", write_vector)
        self.assertIn("logGuestOutput(output, descriptor: descriptor)", source)
        self.assertIn("return errno(9)", source)
        self.assertIn("return errno(14)", source)
        self.assertIn("return errno(22)", source)

    def test_guest_memory_read_into_avoids_intermediate_data_allocations(self):
        root = Path(__file__).resolve().parents[2]
        memory = (root / "src" / "Runtime" / "GuestMemory.swift").read_text(encoding="utf-8")
        read_into = memory.split("func read(offset: UInt64, length: Int, into data:", 1)[1].split(
            "func readByte", 1
        )[0]
        self.assertIn("destinationOffset <= data.count", read_into)
        self.assertIn("length <= data.count - destinationOffset", read_into)
        self.assertIn("base.advanced(by: destinationOffset)", read_into)
        self.assertIn("isteam_guest_memory_read(native, offset, destination, length)", read_into)

    def test_writev_is_documented_as_a_limited_guest_syscall(self):
        docs = Path("docs/HYBRID_RUNTIME_ARCHITECTURE.md").read_text(encoding="utf-8")
        self.assertIn("bounded syscall shim", docs)
        self.assertIn("`readv`/`writev`", docs)


if __name__ == "__main__":
    unittest.main()
