import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "iSteam" / "KenranButoAOTExecutableMemory.c"
BUILD_SCRIPT = ROOT / "scripts" / "build_fexcore_ios.sh"


def function_body(source, signature, next_signature):
    start = source.index(signature)
    end = source.index(next_signature, start + len(signature))
    return source[start:end]


class FEXCoreDualMapContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text(encoding="utf-8")
        cls.build_script = BUILD_SCRIPT.read_text(encoding="utf-8")
        cls.allocate = function_body(
            cls.source,
            "bool iSteamAOTExecutableMemoryAllocateDualMap(",
            "bool iSteamAOTExecutableMemoryFreeDualMap(",
        )
        cls.free = function_body(
            cls.source,
            "bool iSteamAOTExecutableMemoryFreeDualMap(",
            "bool iSteamAOTExecutableMemoryGetDualMapWriteOffset(",
        )

    def test_host_page_size_is_defined_and_used_consistently(self):
        self.assertIn("static size_t aot_host_page_size(void)", self.source)
        self.assertNotIn("sPageSize", self.source)
        self.assertIn("size_t page_size = aot_host_page_size();", self.allocate)
        self.assertIn("size_t page_size = aot_host_page_size();", self.free)
        self.assertIn("size_t hostPage=aot_host_page_size();", self.source)

    def test_new_allocations_are_zero_initialized_after_reservation(self):
        reserve = self.allocate.index("iSteamAOTExecutableArenaAllocate")
        zero = self.allocate.index("memset(rw, 0, rounded_size)")
        self.assertLess(reserve, zero)

    def test_free_validates_and_releases_without_mutating_live_memory(self):
        self.assertIn("iSteamAOTExecutableArenaFree(sTXMArena, offset, mapped_size)", self.free)
        self.assertNotIn("memset(", self.free)
        self.assertIn("mapped_size > AOT_TXM_ARENA_BYTES - offset", self.free)

    def test_fexcore_build_uses_archive_owned_dual_map_and_links_consumer(self):
        self.assertIn("-DENABLE_FEX_ALLOCATOR=OFF", self.build_script)
        self.assertIn("#include <FEXCore/Utils/AllocatorHooks.h>", self.build_script)
        self.assertIn("#include <FEXCore/Utils/DualMap.h>", self.build_script)
        self.assertNotIn("int64_t WriteOffset = 0;", self.build_script)
        self.assertIn("Apple archive owns DualMap::WriteOffset", self.build_script)
        self.assertIn("FEXCore::DualMap::WriteOffset = 0;", self.build_script)
        self.assertIn("FEXCore::Allocator::mmap = &ProbeMmap;", self.build_script)
        self.assertIn("FEXCore::Allocator::munmap = &ProbeMunmap;", self.build_script)
        self.assertIn("FEXCore::Context::Context::CreateNewContext", self.build_script)
        self.assertIn("-dynamiclib", self.build_script)
        self.assertIn("-Wl,-undefined,error", self.build_script)
        self.assertIn('xcrun vtool -show-build "$link_probe"', self.build_script)

    def test_manifest_does_not_claim_fexcore_is_app_integrated(self):
        self.assertIn("CONSUMER LINK PROBE PASSED; NOT LINKED INTO AKATSUBAKI EMU", self.build_script)


if __name__ == "__main__":
    unittest.main()
