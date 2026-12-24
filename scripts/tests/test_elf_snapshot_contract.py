from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
LOADER = ROOT / "src/Runtime/ELF64Loader.swift"
STATIC_ELF_TEST = ROOT / "scripts/tests/test_static_elf_execution.swift"


class OpenedELFSourceContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source = LOADER.read_text(encoding="utf-8")
        cls.snapshot = source.split("final class ELFInputSnapshot", 1)[1].split("\n    func load(", 1)[0]
        cls.test_source = STATIC_ELF_TEST.read_text(encoding="utf-8")

    def test_snapshot_opens_one_regular_file_and_bounds_its_size(self):
        self.assertIn("FileHandle(forReadingFrom: sourceURL)", self.snapshot)
        self.assertIn("fstat(openedHandle.fileDescriptor, &initialMetadata)", self.snapshot)
        self.assertIn("mode_t(S_IFMT)", self.snapshot)
        self.assertIn("mode_t(S_IFREG)", self.snapshot)
        self.assertIn("length <= 512 * 1024 * 1024", self.snapshot)

    def test_snapshot_reads_bounded_chunks_and_rechecks_file_length(self):
        self.assertIn("while loaded.count < initialSize", self.snapshot)
        self.assertIn("sourceHandle.read(upToCount: amount)", self.snapshot)
        self.assertIn("guard !fragment.isEmpty", self.snapshot)
        self.assertIn("fstat(sourceHandle.fileDescriptor, &finalMetadata)", self.snapshot)
        self.assertIn("UInt64(finalMetadata.st_size) == UInt64(initialSize)", self.snapshot)

    def test_runtime_regression_covers_replacement_growth_truncation_and_directories(self):
        self.assertIn("testOpenedELFSourceIdentityAndMutationChecks()", self.test_source)
        self.assertIn("FileManager.default.moveItem(at: sourceURL, to: displacedURL)", self.test_source)
        self.assertIn("expandingSource.materializeBytes()", self.test_source)
        self.assertIn("shrinkingSource.materializeBytes()", self.test_source)
        self.assertIn("ELF64Loader.ELFInputSnapshot(sourceURL: workspace)", self.test_source)


if __name__ == "__main__":
    unittest.main()
