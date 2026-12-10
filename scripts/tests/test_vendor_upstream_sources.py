# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
import io,json,sys,tarfile,tempfile,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/"scripts"))
from vendor_upstream_sources import VendorError,safe_extract_archive,validate_manifest,validate_new_source_admission,validate_archive_file_inventory

class VendorManifestTests(unittest.TestCase):
    def setUp(self):
        self.manifest=json.loads((ROOT/"third_party/upstream/manifest.json").read_text(encoding="utf-8"))
    def test_manifest_is_pinned_and_emu_only(self):
        sources=validate_manifest(self.manifest)
        self.assertEqual(self.manifest["edition"],"Akatsubaki Emu")
        self.assertEqual(self.manifest["project_license"],"GPL-2.0-only")
        self.assertTrue(all(len(item["commit"])==40 for item in sources))
        self.assertTrue(all(item["build_enabled"] is False for item in sources))
        self.assertTrue(all(isinstance(item["exceptions"],list) for item in sources))
        self.assertTrue(all(item["file_license_audit_status"]=="pending" for item in sources))
        self.assertNotIn("DroidDeck",json.dumps(self.manifest))
        self.assertNotIn("Akatsubaki Plus",json.dumps(self.manifest))
    def test_rejects_plus_only_or_incompatible_licences(self):
        for licence in ("GPL-3.0-only","GPL-3.0-or-later","Apache-2.0","AGPL-3.0-only","MPL-2.0"):
            with self.subTest(licence=licence):
                changed=json.loads(json.dumps(self.manifest)); changed["sources"][0]["license"]=licence
                with self.assertRaises(VendorError): validate_manifest(changed)
    def test_accepts_gpl2_compatible_root_license_families(self):
        for licence in ("BSD-3-Clause","ISC","LGPL-2.1-only","LGPL-2.1-or-later","GPL-2.0-only","GPL-2.0-or-later"):
            with self.subTest(licence=licence):
                changed=json.loads(json.dumps(self.manifest)); changed["sources"][0]["license"]=licence
                validate_manifest(changed)

    def test_supports_freedesktop_gitlab_upstream_urls(self):
        changed=json.loads(json.dumps(self.manifest))
        changed["sources"][0]["repository"]="https://gitlab.freedesktop.org/virgl/virglrenderer.git"
        validate_manifest(changed)

    def test_new_source_import_requires_checked_in_commit_bound_inventory(self):
        source=json.loads(json.dumps(self.manifest["sources"][0]))
        with self.assertRaises(VendorError): validate_new_source_admission(source)
        source["file_license_audit_status"]="verified"
        source["audit_evidence"]=["https://example.invalid/file-inventory"]
        with self.assertRaises(VendorError): validate_new_source_admission(source)
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp)
            inventory_path=root/"docs/upstream-audits/box64.json"
            inventory_path.parent.mkdir(parents=True)
            inventory={"schema_version":1,"source":source["name"],"commit":source["commit"],
                       "selected_license":source["license"],"files":[{"path":"LICENSE","license":"MIT"}],
                       "dependencies":[],"excluded_paths":[],"exceptions":source["exceptions"],"notices":[]}
            inventory_path.write_text(json.dumps(inventory),encoding="utf-8")
            source["audit_evidence"]=["docs/upstream-audits/box64.json"]
            self.assertEqual(validate_new_source_admission(source,root)["files"][0]["path"],"LICENSE")

    def test_audit_inventory_rejects_incompatible_file_and_dependency_licences(self):
        source=json.loads(json.dumps(self.manifest["sources"][0]))
        source["file_license_audit_status"]="verified"
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); audit=root/"docs/upstream-audits/box64.json"; audit.parent.mkdir(parents=True)
            inventory={"schema_version":1,"source":source["name"],"commit":source["commit"],
                       "selected_license":source["license"],"files":[{"path":"LICENSE","license":"Apache-2.0"}],
                       "dependencies":[],"excluded_paths":[],"exceptions":source["exceptions"],"notices":[]}
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            source["audit_evidence"]=["docs/upstream-audits/box64.json"]
            with self.assertRaises(VendorError): validate_new_source_admission(source,root)
            inventory["files"][0]["license"]="MIT"
            inventory["dependencies"]=[{"name":"bad-dep","license":"GPL-3.0-or-later"}]
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            with self.assertRaises(VendorError): validate_new_source_admission(source,root)

    def test_audit_inventory_must_cover_archive_files_exactly(self):
        with tempfile.TemporaryDirectory() as temp:
            staging=Path(temp); (staging/"LICENSE").write_text("MIT",encoding="utf-8")
            inventory={"files":[{"path":"LICENSE","license":"MIT"}]}
            validate_archive_file_inventory(staging,inventory)
            inventory["files"].append({"path":"missing.cpp","license":"MIT"})
            with self.assertRaises(VendorError): validate_archive_file_inventory(staging,inventory)

    def test_rejects_branch_names_instead_of_commit_sha(self):
        changed=json.loads(json.dumps(self.manifest)); changed["sources"][0]["commit"]="main"
        with self.assertRaises(VendorError): validate_manifest(changed)
    def test_accepts_clean_fexcore_source_filter(self):
        item=next(source for source in self.manifest["sources"] if source["name"]=="fexcore-clean-upstream")
        self.assertIn("FEXCore",item["include_paths"])
        self.assertNotIn(".gitmodules",item["include_paths"])
        self.assertEqual(item["license"],"MIT")

    def test_rejects_unsafe_source_path_filters(self):
        changed=json.loads(json.dumps(self.manifest))
        changed["sources"][2]["include_paths"]=["../LICENSE"]
        with self.assertRaises(VendorError): validate_manifest(changed)

    def test_rejects_submodules_and_enabled_backend_flags(self):
        changed=json.loads(json.dumps(self.manifest)); changed["sources"][0]["submodules"]=True
        with self.assertRaises(VendorError): validate_manifest(changed)
        changed=json.loads(json.dumps(self.manifest)); changed["sources"][0]["build_enabled"]=True
        with self.assertRaises(VendorError): validate_manifest(changed)

class SafeArchiveTests(unittest.TestCase):
    def make_archive(self,path,name,kind=tarfile.REGTYPE,link=""):
        with tarfile.open(path,"w") as archive:
            item=tarfile.TarInfo(name); item.type=kind; item.linkname=link
            if kind==tarfile.REGTYPE:
                data=b"safe"; item.size=len(data); archive.addfile(item,io.BytesIO(data))
            else: archive.addfile(item)
    def test_extracts_regular_files(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; dest=Path(temp)/"vendor"; self.make_archive(archive,"src/file.txt")
            self.assertEqual(safe_extract_archive(archive,dest),(1,4,0))
            self.assertEqual((dest/"src/file.txt").read_bytes(),b"safe")
    def test_rejects_path_traversal(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; dest=Path(temp)/"vendor"; self.make_archive(archive,"../escape")
            with self.assertRaises(VendorError): safe_extract_archive(archive,dest)
            self.assertFalse((Path(temp)/"escape").exists())
    def test_rejects_symlink_escape(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; dest=Path(temp)/"vendor"
            self.make_archive(archive,"link",tarfile.SYMTYPE,"../../outside")
            with self.assertRaises(VendorError): safe_extract_archive(archive,dest)
    def test_preserves_internal_symlinks(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; dest=Path(temp)/"vendor"
            with tarfile.open(archive,"w") as output:
                item=tarfile.TarInfo("lib/real.so"); data=b"library"; item.size=len(data); output.addfile(item,io.BytesIO(data))
                link=tarfile.TarInfo("lib/link.so"); link.type=tarfile.SYMTYPE; link.linkname="real.so"; output.addfile(link)
            self.assertEqual(safe_extract_archive(archive,dest),(1,7,1))
            self.assertEqual((dest/"lib/link.so").read_bytes(),b"library")

class VendorWorkflowTests(unittest.TestCase):
    def test_workflow_stages_new_vendor_paths_without_a_fixed_allowlist(self):
        workflow=(ROOT/".github/workflows/vendor-upstream-sources.yml").read_text(encoding="utf-8")
        self.assertIn("git add --all -- third_party/upstream/",workflow)
        self.assertNotIn("git add third_party/upstream/box64",workflow)

if __name__=="__main__": unittest.main()
