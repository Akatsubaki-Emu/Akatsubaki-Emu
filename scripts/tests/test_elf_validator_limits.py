import unittest
from pathlib import Path


class ELFValidatorLimitTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        root = Path(__file__).resolve().parents[2]
        cls.validator = (root / "iSteam" / "ELFValidator.swift").read_text(encoding="utf-8")
        cls.loader = (root / "src" / "Runtime" / "ELF64Loader.swift").read_text(encoding="utf-8")
        cls.swift_test = (root / "scripts" / "tests" / "test_elf_validator.swift").read_text(encoding="utf-8")
        cls.workflow = (root / ".github" / "workflows" / "validate-repository.yml").read_text(encoding="utf-8")
        cls.swift_runtime_script = (root / "scripts" / "run-swift-runtime-tests.sh").read_text(encoding="utf-8")

    def test_validator_matches_loader_file_size_limit(self):
        self.assertIn("static let maximumFileSize = 512 * 1024 * 1024", self.validator)
        self.assertIn("case tooLarge", self.validator)
        self.assertIn("512 * 1024 * 1024", self.loader)

    def test_validator_rejects_oversized_files_before_opening_them(self):
        self.assertIn("let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])", self.validator)
        self.assertIn("guard values.isRegularFile == true, let fileSize = values.fileSize", self.validator)
        self.assertIn("guard fileSize <= Self.maximumFileSize else { throw ValidationError.tooLarge }", self.validator)
        self.assertLess(self.validator.index("guard fileSize <= Self.maximumFileSize"),
                        self.validator.index("FileHandle(forReadingFrom: url)"))


    def test_validator_rejects_dynamic_interpreters_and_dependencies_before_import(self):
        self.assertIn("case unsupportedDynamicImage", self.validator)
        self.assertIn("if type == 3", self.validator)
        self.assertIn("unsupportedDynamicTags.contains(tag)", self.validator)
        self.assertIn("let value = u64(dynamicData, at: dynamicOffset + 8)", self.validator)
        self.assertIn("if tag == 30 && (value & 0x4) != 0", self.validator)
        self.assertIn("foundTerminator", self.validator)
        self.assertIn("memoryBytes >= fileBytes", self.validator)
        self.assertIn(
            "private static let unsupportedDynamicTags: Set<UInt64> = [1, 2, 12, 13, 17, 18, 19, 20, 22, 23, 25, 26, 27, 28, 32, 33]",
            self.validator,
        )
        self.assertIn("case 1, 2, 12, 13, 17, 18, 19, 20, 22, 23, 25, 26, 27, 28, 32, 33:", self.loader)
        self.assertIn("case 30:", self.loader)
        self.assertIn("value & 0x4 == 0", self.loader)
        self.assertIn("makeImage(includeNeeded: true)", self.swift_test)
        self.assertIn("makeImage(includeFiniArraySize: true)", self.swift_test)
        self.assertIn("makeImage(includeInterpreter: true)", self.swift_test)
        self.assertIn("makeMalformedProgramHeaderTable()", self.swift_test)
        self.assertIn("bash scripts/run-swift-runtime-tests.sh", self.workflow)
        self.assertIn("scripts/tests/test_elf_validator.swift", self.swift_runtime_script)

    def test_validator_checks_program_header_table_before_accepting_import(self):
        self.assertIn("programHeaderCount > 0", self.validator)
        self.assertIn("programHeaderEntrySize >= 56", self.validator)
        self.assertIn("programHeaderOffset <= fileSize", self.validator)
        self.assertIn("fileSize >= 64", self.validator)


if __name__ == "__main__":
    unittest.main()
