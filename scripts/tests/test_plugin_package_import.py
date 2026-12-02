import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
PACKAGE_SOURCE = ROOT / "iSteam" / "PluginPackageStore.swift"
LIBRARY_SOURCE = ROOT / "iSteam" / "LibraryViewController.swift"


class PluginPackageImportContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.package = PACKAGE_SOURCE.read_text(encoding="utf-8")
        cls.library = LIBRARY_SOURCE.read_text(encoding="utf-8")

    def test_main_library_exposes_plugin_manager(self):
        self.assertIn('makeButton("Plugins"', self.library)
        self.assertIn("PluginLibraryViewController()", self.library)

    def test_picker_accepts_akatsubakipi_and_zip(self):
        self.assertIn('UTType("com.akatsubaki-emu.plugin-package")', self.package)
        self.assertIn("UIDocumentPickerViewController(forOpeningContentTypes: [packageType, .zip]", self.package)
        info = (ROOT / "iSteam" / "Info.plist").read_text(encoding="utf-8")
        self.assertIn("com.akatsubaki-emu.plugin-package", info)
        self.assertIn("<string>akatsubakiPI</string>", info)

    def test_import_is_quarantined_and_never_activates_code(self):
        self.assertIn('validationStatus: "Quarantined — not activated"', self.package)
        self.assertIn("without extracting or executing payloads", self.package)
        self.assertNotIn("dlopen(", self.package)
        self.assertNotIn("Bundle(path:", self.package)

    def test_zip_container_limits_and_path_safety_are_enforced(self):
        for contract in (
            "maximumArchiveBytes = 256 * 1024 * 1024",
            "maximumEntries = 4096",
            "maximumExpandedBytes",
            "maximumEntryBytes",
            "maximumCompressionRatio",
            "0x06054b50",
            "0x02014b50",
            "name.hasPrefix(\"/\")",
            'name.contains("\\\\")',
            'components.contains(where: { $0 == "." || $0 == ".." })',
            'paths.insert(normalized).inserted',
            'paths.contains("manifest.json")',
        ):
            with self.subTest(contract=contract):
                self.assertIn(contract, self.package)

    def test_stored_manifest_requires_v1_schema(self):
        for field in (
            'dictionary["formatVersion"]',
            'dictionary["identifier"]',
            'dictionary["name"]',
            'dictionary["version"]',
            'dictionary["minimumHostVersion"]',
            'dictionary["entryKind"]',
            'dictionary["capabilities"]',
        ):
            self.assertIn(field, self.package)

    def test_imported_packages_can_be_removed(self):
        self.assertIn("func remove(_ record: PluginPackageRecord)", self.package)
        self.assertIn('UIContextualAction(style: .destructive, title: "Remove")', self.package)


if __name__ == "__main__":
    unittest.main()
