# SPDX-FileCopyrightText: 2026 Akatsubaki Emu contributors
# SPDX-License-Identifier: GPL-2.0-only
import hashlib,io,json,os,subprocess,sys,tarfile,tempfile,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/"scripts"))
from vendor_upstream_sources import VendorError,safe_extract_archive,validate_manifest,validate_new_source_admission,validate_archive_file_inventory,validate_existing_snapshot,validate_excluded_path_bindings,read_vendor_metadata,vendor_one,main,ALLOWED_FILE_LICENSES


def audit_file(path,payload,license="MIT",mode="100644"):
    if isinstance(payload,str):
        payload=payload.encode("utf-8")
    blob=hashlib.sha1(b"blob "+str(len(payload)).encode("ascii")+b"\0"+payload).hexdigest()
    return {"path":path,"license":license,"license_basis":"fixture root licence",
            "copyright_basis":"fixture source notice","upstream_git_blob_sha":blob,"git_mode":mode}
from unittest.mock import patch

class VendorManifestTests(unittest.TestCase):
    def setUp(self):
        self.manifest=json.loads((ROOT/"third_party/upstream/manifest.json").read_text(encoding="utf-8"))
    def test_lgpl20_variants_are_allowed_for_vendor_audits(self):
        self.assertIn("LGPL-2.0-only", ALLOWED_FILE_LICENSES)
        self.assertIn("LGPL-2.0-or-later", ALLOWED_FILE_LICENSES)

    def test_manifest_is_pinned_and_emu_only(self):
        sources=validate_manifest(self.manifest)
        self.assertEqual(self.manifest["edition"],"Akatsubaki Emu")
        self.assertEqual(self.manifest["project_license"],"GPL-2.0-only")
        self.assertTrue(all(len(item["commit"])==40 for item in sources))
        self.assertTrue(all(item["build_enabled"] is False for item in sources))
        self.assertTrue(all(isinstance(item["exceptions"],list) for item in sources))
        verified={"sdl3","fexcore-clean-upstream","fexcore-fmt","fexcore-xxhash","fexcore-unordered-dense"}
        self.assertEqual({item["name"] for item in sources if item["file_license_audit_status"]=="verified"},verified)
        self.assertTrue(all(item["file_license_audit_status"]=="pending" for item in sources if item["name"] not in verified))
        xxhash=next(item for item in sources if item["name"]=="fexcore-xxhash")
        self.assertEqual(xxhash["excluded_path_licenses"]["tests/bench/.clang_complete"],"GPL-2.0-only")
        for item in sources:
            if item["name"] in verified:
                self.assertEqual(len(item["audit_evidence"]),1)
                inventory=json.loads((ROOT/item["audit_evidence"][0]).read_text(encoding="utf-8"))
                self.assertEqual(inventory["source"],item["name"])
                self.assertEqual(inventory["commit"],item["commit"])
        self.assertNotIn("DroidDeck",json.dumps(self.manifest))
        self.assertNotIn("Akatsubaki Plus",json.dumps(self.manifest))

    def test_unordered_dense_dependencies_are_exact_non_runtime_inputs(self):
        inventory=json.loads((ROOT/"third_party/upstream/audits/unordered_dense.json").read_text(encoding="utf-8"))
        dependencies={item["name"]:item for item in inventory["dependencies"]}
        self.assertEqual(set(dependencies),{"abseil-cpp","doctest","fmt"})
        expected_licenses={"abseil-cpp":"Apache-2.0","doctest":"MIT","fmt":"MIT"}
        for name,licence in expected_licenses.items():
            dependency=dependencies[name]
            self.assertEqual(dependency["license"],licence)
            self.assertEqual(dependency["scope"],"test-only")
            self.assertFalse(dependency["bundled"])
            self.assertFalse(dependency["linked"])
            self.assertFalse(dependency["packaged"])
            self.assertEqual(len(dependency["commit"]),40)
            self.assertEqual(len(dependency["archive_sha256"]),64)
            self.assertTrue(dependency["source_url"].startswith("https://"))
            self.assertTrue(dependency["repository"].startswith("https://"))
            self.assertTrue(dependency["paths"])
            self.assertTrue(all(path in {item["path"] for item in inventory["files"]} for path in dependency["paths"]))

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

    def test_rejects_exclusions_without_exact_reason_map(self):
        changed=json.loads(json.dumps(self.manifest))
        source=changed["sources"][0]
        source["excluded_paths"]=["tests32/test15_dv1.so"]
        source["exclusion_reasons"]={}
        with self.assertRaises(VendorError): validate_manifest(changed)

    def test_rejects_unsafe_or_overlapping_excluded_paths(self):
        changed=json.loads(json.dumps(self.manifest))
        source=changed["sources"][0]
        source["excluded_paths"]=["../escape"]
        source["exclusion_reasons"]={"../escape":"Not distributed"}
        with self.assertRaises(VendorError): validate_manifest(changed)
        source["excluded_paths"]=["vendor","vendor/file.c"]
        source["exclusion_reasons"]={"vendor":"Not distributed","vendor/file.c":"Not distributed"}
        with self.assertRaises(VendorError): validate_manifest(changed)

    def test_accepts_explicit_exact_path_exclusion_with_reason(self):
        changed=json.loads(json.dumps(self.manifest))
        source=changed["sources"][0]
        source["excluded_paths"]=["tests32/test15_dv1.so"]
        source["exclusion_reasons"]={"tests32/test15_dv1.so":"Prebuilt test fixture; not distributed."}
        source["excluded_path_blobs"]={"tests32/test15_dv1.so":"a"*40}
        source["excluded_path_modes"]={"tests32/test15_dv1.so":"100644"}
        source["excluded_path_sizes"]={"tests32/test15_dv1.so":1}
        source["excluded_path_licenses"]={"tests32/test15_dv1.so":"NOASSERTION"}
        validate_manifest(changed)

    def test_rejects_missing_exclusion_blob_bindings(self):
        changed=json.loads(json.dumps(self.manifest))
        changed["sources"][0].pop("excluded_path_blobs",None)
        with self.assertRaises(VendorError): validate_manifest(changed)

    def test_rejects_malformed_exclusion_blob_bindings(self):
        changed=json.loads(json.dumps(self.manifest))
        source=changed["sources"][0]
        path=source["excluded_paths"][0]
        source["excluded_path_blobs"][path]="not-a-git-object-id"
        with self.assertRaises(VendorError): validate_manifest(changed)

    def test_excluded_path_bindings_match_upstream_git_blob_mode_and_size(self):
        with tempfile.TemporaryDirectory() as temporary:
            repo=Path(temporary)
            def git(*arguments):
                return subprocess.run(
                    ["git",*arguments],cwd=repo,check=True,text=True,
                    stdout=subprocess.PIPE,stderr=subprocess.PIPE,
                ).stdout.strip()
            git("init")
            git("config","user.name","Akatsubaki Test")
            git("config","user.email","test@example.invalid")
            payload=b"excluded fixture"
            excluded=repo/"excluded.bin"
            excluded.write_bytes(payload)
            excluded.chmod(0o755)
            git("add","excluded.bin")
            git("commit","-m","fixture")
            commit=git("rev-parse","HEAD")
            blob=git("rev-parse","HEAD:excluded.bin")
            mode=git("ls-tree","HEAD","excluded.bin").split()[0]
            source={
                "name":"fixture",
                "commit":commit,
                "excluded_paths":["excluded.bin"],
                "exclusion_reasons":{"excluded.bin":"Test fixture; not distributed."},
                "excluded_path_blobs":{"excluded.bin":blob},
                "excluded_path_modes":{"excluded.bin":mode},
                "excluded_path_sizes":{"excluded.bin":len(payload)},
                "excluded_path_licenses":{"excluded.bin":"NOASSERTION"},
            }
            validate_excluded_path_bindings(repo,source,"HEAD")
            for field,bad_value in (
                ("excluded_path_blobs","0"*40),
                ("excluded_path_modes","100644"),
                ("excluded_path_sizes",len(payload)+1),
            ):
                changed=json.loads(json.dumps(source))
                changed[field]["excluded.bin"]=bad_value
                with self.assertRaises(VendorError):
                    validate_excluded_path_bindings(repo,changed,"HEAD")

    def test_manifest_records_exact_upstream_snapshot_exclusions(self):
        sources=validate_manifest(self.manifest)
        expected={"box64":34,"sdl3":293,"fexcore-clean-upstream":0,"fexcore-fmt":0,"fexcore-xxhash":1,"fexcore-unordered-dense":1}
        self.assertEqual({item["name"]:len(item["excluded_paths"]) for item in sources},expected)
        self.assertTrue(all(set(item["excluded_paths"])==set(item["exclusion_reasons"])==set(item["excluded_path_blobs"])==set(item["excluded_path_modes"])==set(item["excluded_path_sizes"])==set(item["excluded_path_licenses"]) for item in sources))
        sdl3=next(item for item in sources if item["name"]=="sdl3")
        sdl3_test_paths=[path for path in sdl3["excluded_paths"] if path.startswith("test/")]
        self.assertEqual(len(sdl3_test_paths),270)
        self.assertNotIn("test",sdl3["excluded_paths"])
        self.assertTrue(all(sdl3["excluded_path_licenses"][path]=="NOASSERTION" for path in sdl3_test_paths))
        self.assertEqual(sdl3["excluded_path_licenses"]["src/hidapi/LICENSE-gpl3.txt"],"GPL-3.0-only")
        self.assertEqual(sdl3["excluded_path_licenses"]["src/hidapi/LICENSE-orig.txt"],"LicenseRef-HIDAPI-Original")

    def test_supports_freedesktop_gitlab_upstream_urls(self):
        changed=json.loads(json.dumps(self.manifest))
        changed["sources"][0]["repository"]="https://gitlab.freedesktop.org/virgl/virglrenderer.git"
        validate_manifest(changed)

    def test_new_source_import_requires_checked_in_commit_bound_inventory(self):
        source=json.loads(json.dumps(self.manifest["sources"][0]))
        source["file_license_audit_status"]="pending"
        source["audit_evidence"]=[]
        with self.assertRaises(VendorError): validate_new_source_admission(source)
        source["file_license_audit_status"]="verified"
        source["audit_evidence"]=["https://example.invalid/file-inventory"]
        with self.assertRaises(VendorError): validate_new_source_admission(source)
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp)
            inventory_path=root/"docs/upstream-audits/box64.json"
            inventory_path.parent.mkdir(parents=True)
            inventory={"schema_version":1,"source":source["name"],"commit":source["commit"],
                       "selected_license":source["license"],"files":[audit_file("LICENSE","MIT")],
                       "dependencies":[],"excluded_paths":source.get("excluded_paths",[]),"exclusion_reasons":source.get("exclusion_reasons",{}),"exceptions":source["exceptions"],"notices":[]}
            inventory_path.write_text(json.dumps(inventory),encoding="utf-8")
            source["audit_evidence"]=["docs/upstream-audits/box64.json"]
            self.assertEqual(validate_new_source_admission(source,root)["files"][0]["path"],"LICENSE")

            inventory["candidate_status"]="UNREVIEWED"
            inventory_path.write_text(json.dumps(inventory),encoding="utf-8")
            with self.assertRaisesRegex(VendorError,"unreviewed candidate"):
                validate_new_source_admission(source,root)

            inventory.pop("candidate_status")
            inventory["files"][0]["review_required"]=True
            inventory_path.write_text(json.dumps(inventory),encoding="utf-8")
            with self.assertRaisesRegex(VendorError,"requires review"):
                validate_new_source_admission(source,root)

    def test_audit_inventory_accepts_third_party_upstream_audits_path(self):
        source=json.loads(json.dumps(self.manifest["sources"][0]))
        source["file_license_audit_status"]="verified"
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp)
            audit=root/"third_party/upstream/audits/box64.json"
            audit.parent.mkdir(parents=True)
            inventory={
                "schema_version":1,
                "source":source["name"],
                "commit":source["commit"],
                "selected_license":source["license"],
                "files":[audit_file("LICENSE","MIT")],
                "dependencies":[],
                "excluded_paths":source.get("excluded_paths",[]),
                "exclusion_reasons":source.get("exclusion_reasons",{}),
                "exceptions":source["exceptions"],
                "notices":[],
            }
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            source["audit_evidence"]=["third_party/upstream/audits/box64.json"]
            result=validate_new_source_admission(source,root)
            self.assertEqual(result["source"],source["name"])

    def test_audit_inventory_rejects_incompatible_file_and_dependency_licences(self):
        source=json.loads(json.dumps(self.manifest["sources"][0]))
        source["file_license_audit_status"]="verified"
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); audit=root/"docs/upstream-audits/box64.json"; audit.parent.mkdir(parents=True)
            inventory={"schema_version":1,"source":source["name"],"commit":source["commit"],
                       "selected_license":source["license"],"files":[audit_file("LICENSE","MIT",license="Apache-2.0")],
                       "dependencies":[],"excluded_paths":source.get("excluded_paths",[]),"exclusion_reasons":source.get("exclusion_reasons",{}),"exceptions":source["exceptions"],"notices":[]}
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            source["audit_evidence"]=["docs/upstream-audits/box64.json"]
            with self.assertRaises(VendorError): validate_new_source_admission(source,root)
            inventory["files"][0]["license"]="MIT"
            inventory["dependencies"]=[{"name":"bad-dep","license":"GPL-3.0-or-later"}]
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            with self.assertRaises(VendorError): validate_new_source_admission(source,root)

    def test_apache_dependency_is_allowed_only_as_non_distributed_test_tooling(self):
        source=json.loads(json.dumps(self.manifest["sources"][0]))
        source["file_license_audit_status"]="verified"
        dependency={
            "name":"abseil-cpp","version":"20250814.1","license":"Apache-2.0",
            "repository":"https://github.com/abseil/abseil-cpp.git",
            "commit":"d38452e1ee03523a208362186fd42248ff2609f6",
            "source_url":"https://github.com/abseil/abseil-cpp/releases/download/20250814.1/abseil-cpp-20250814.1.tar.gz",
            "source_filename":"abseil-cpp-20250814.1.tar.gz","archive_sha256":"1"*64,
            "scope":"test-only","bundled":False,"linked":False,"packaged":False,
            "paths":["subprojects/abseil-cpp.wrap"],
        }
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp)
            audit=root/"docs/upstream-audits/box64.json"
            audit.parent.mkdir(parents=True)
            inventory={
                "schema_version":1,"source":source["name"],"commit":source["commit"],
                "selected_license":source["license"],
                "files":[audit_file("LICENSE","MIT"),audit_file("subprojects/abseil-cpp.wrap","wrap")],
                "dependencies":[dependency],
                "excluded_paths":source.get("excluded_paths",[]),
                "exclusion_reasons":source.get("exclusion_reasons",{}),
                "exceptions":source["exceptions"],"notices":[],
            }
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            source["audit_evidence"]=["docs/upstream-audits/box64.json"]
            accepted=validate_new_source_admission(source,root)
            self.assertEqual(accepted["dependencies"][0]["license"],"Apache-2.0")
            inventory["dependencies"][0]["packaged"]=True
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            with self.assertRaises(VendorError):
                validate_new_source_admission(source,root)
            inventory["dependencies"][0]["packaged"]=False
            inventory["dependencies"][0]["scope"]="runtime"
            audit.write_text(json.dumps(inventory),encoding="utf-8")
            with self.assertRaises(VendorError):
                validate_new_source_admission(source,root)

    def test_audit_inventory_must_cover_archive_files_exactly(self):
        with tempfile.TemporaryDirectory() as temp:
            staging=Path(temp); (staging/"LICENSE").write_text("MIT",encoding="utf-8")
            inventory={"files":[audit_file("LICENSE","MIT")]}
            validate_archive_file_inventory(staging,inventory)
            inventory["files"].append({"path":"missing.cpp","license":"MIT"})
            with self.assertRaises(VendorError): validate_archive_file_inventory(staging,inventory)

    def test_archive_inventory_verifies_git_blob_and_mode(self):
        with tempfile.TemporaryDirectory() as temp:
            staging=Path(temp)
            path=staging/"LICENSE"
            path.write_bytes(b"MIT")
            record=audit_file("LICENSE",b"MIT")
            expected_blob=record["upstream_git_blob_sha"]
            inventory={"files":[record]}
            validate_archive_file_inventory(staging,inventory)
            inventory["files"][0]["upstream_git_blob_sha"]="0"*40
            with self.assertRaisesRegex(VendorError,"blob SHA"):
                validate_archive_file_inventory(staging,inventory)
            inventory["files"][0]["upstream_git_blob_sha"]=expected_blob
            inventory["files"][0]["git_mode"]="100755"
            with self.assertRaisesRegex(VendorError,"Git mode"):
                validate_archive_file_inventory(staging,inventory)


    def test_archive_inventory_ignores_local_vendor_marker(self):
        with tempfile.TemporaryDirectory() as temp:
            staging=Path(temp)
            (staging/"LICENSE").write_text("MIT",encoding="utf-8")
            (staging/".akatsubaki-vendor.json").write_text("{}",encoding="utf-8")
            validate_archive_file_inventory(staging,{"files":[audit_file("LICENSE","MIT")]})

    def test_rejects_branch_names_instead_of_commit_sha(self):
        changed=json.loads(json.dumps(self.manifest)); changed["sources"][0]["commit"]="main"
        with self.assertRaises(VendorError): validate_manifest(changed)
    def test_fexcore_cephes_cmake_glue_is_mit_not_custom_bsd(self):
        audit=json.loads((ROOT/"third_party/upstream/audits/fexcore-clean.json").read_text(encoding="utf-8"))
        licenses={item["path"]:item["license"] for item in audit["files"]}
        self.assertEqual(licenses["External/cephes/CMakeLists.txt"],"MIT")
        self.assertEqual(licenses["External/cephes/LICENSE"],"LicenseRef-Cephes-BSD")
        self.assertEqual(licenses["External/cephes/include/cephes_128bit.h"],"LicenseRef-Cephes-BSD")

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

class SnapshotIntegrityTests(unittest.TestCase):
    def test_existing_snapshot_matches_files_symlinks_and_ignores_marker(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); staging=root/"upstream"; target=root/"snapshot"
            staging.mkdir(); target.mkdir()
            for directory in (staging,target):
                (directory/"src").mkdir(); (directory/"lib").mkdir()
                (directory/"LICENSE").write_text("MIT",encoding="utf-8")
                (directory/"src/file.c").write_text("same",encoding="utf-8")
                (directory/"lib/real.so").write_text("library",encoding="utf-8")
                (directory/"lib/link.so").symlink_to("real.so")
            (target/".akatsubaki-vendor.json").write_text("{}",encoding="utf-8")
            validate_existing_snapshot(staging,target)

    def test_existing_snapshot_rejects_missing_extra_and_modified_files(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); staging=root/"upstream"; target=root/"snapshot"
            staging.mkdir(); target.mkdir()
            (staging/"LICENSE").write_text("MIT",encoding="utf-8")
            (target/"LICENSE").write_text("MIT",encoding="utf-8")
            (staging/"src.c").write_text("source",encoding="utf-8")
            with self.assertRaisesRegex(VendorError,"missing_count=1"):
                validate_existing_snapshot(staging,target)
            (target/"src.c").write_text("different",encoding="utf-8")
            with self.assertRaisesRegex(VendorError,"modified_count=1"):
                validate_existing_snapshot(staging,target)
            (target/"src.c").write_text("source",encoding="utf-8")
            (target/"extra.txt").write_text("extra",encoding="utf-8")
            with self.assertRaisesRegex(VendorError,"extra_count=1"):
                validate_existing_snapshot(staging,target)

    def test_parent_snapshot_ignores_separately_pinned_nested_vendor_roots(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); staging=root/"upstream"; target=root/"snapshot"
            staging.mkdir(); target.mkdir()
            (staging/"FEXCore").mkdir()
            (target/"FEXCore").mkdir()
            (staging/"FEXCore/core.cpp").write_text("core",encoding="utf-8")
            (target/"FEXCore/core.cpp").write_text("core",encoding="utf-8")
            for name in ("fmt","xxhash","unordered_dense"):
                nested=target/"External"/name
                nested.mkdir(parents=True)
                (nested/".akatsubaki-vendor.json").write_text("{}",encoding="utf-8")
                (nested/"LICENSE").write_text("separately pinned",encoding="utf-8")
            validate_existing_snapshot(
                staging,target,
                ["External/fmt","External/xxhash","External/unordered_dense"]
            )

    def test_pending_existing_snapshot_is_verified_before_success(self):
        source=json.loads((ROOT/"third_party/upstream/manifest.json").read_text(encoding="utf-8"))["sources"][0]
        source["file_license_audit_status"]="pending"
        source["audit_evidence"]=[]
        source.pop("audit_inventory",None)
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); target=root/source["path"]; target.mkdir(parents=True)
            (target/"LICENSE").write_text("MIT",encoding="utf-8")
            (target/"src").mkdir(); (target/"src/file.c").write_text("same",encoding="utf-8")
            marker=target/".akatsubaki-vendor.json"
            marker_before=json.dumps({"repository":source["repository"],"commit":source["commit"]})
            marker.write_text(marker_before,encoding="utf-8")
            staging=root/"staging"; staging.mkdir()
            (staging/"LICENSE").write_text("MIT",encoding="utf-8")
            (staging/"src").mkdir(); (staging/"src/file.c").write_text("same",encoding="utf-8")
            with patch("vendor_upstream_sources.ROOT",root), patch(
                "vendor_upstream_sources.prepare_source_snapshot",return_value=(staging,"a"*64,2,7,0)
            ) as prepare:
                result=vendor_one(source,check_only=True)
            prepare.assert_called_once()
            self.assertEqual(result["snapshot_integrity_status"],"verified")
            self.assertEqual(marker.read_text(encoding="utf-8"),marker_before)
            (target/"src/file.c").unlink()
            with patch("vendor_upstream_sources.ROOT",root), patch(
                "vendor_upstream_sources.prepare_source_snapshot",return_value=(staging,"a"*64,1,3,0)
            ):
                with self.assertRaisesRegex(VendorError,"missing_count=1"):
                    vendor_one(source,check_only=True)

    def test_existing_snapshot_ignores_only_manifest_owned_nested_vendor_paths(self):
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); staging=root/"upstream"; target=root/"snapshot"
            staging.mkdir(); target.mkdir()
            (staging/"LICENSE").write_text("MIT",encoding="utf-8")
            (target/"LICENSE").write_text("MIT",encoding="utf-8")
            (target/"External/fmt").mkdir(parents=True)
            (target/"External/fmt/LICENSE").write_text("MIT",encoding="utf-8")
            (target/"External/fmt/.akatsubaki-vendor.json").write_text("{}",encoding="utf-8")
            validate_existing_snapshot(staging,target,nested_paths=("External/fmt",))
            (target/"unowned-extra.txt").write_text("unexpected",encoding="utf-8")
            with self.assertRaisesRegex(VendorError,"extra_count=1"):
                validate_existing_snapshot(staging,target,nested_paths=("External/fmt",))

    def test_nested_vendor_paths_are_derived_from_manifest_targets(self):
        parent={"name":"fexcore-clean-upstream","path":"third_party/upstream/fexcore-src"}
        child={"name":"fexcore-fmt","path":"third_party/upstream/fexcore-src/External/fmt"}
        sibling={"name":"box64","path":"third_party/upstream/box64"}
        from vendor_upstream_sources import nested_vendor_paths
        self.assertEqual(nested_vendor_paths(parent,[parent,child,sibling]),("External/fmt",))


    def test_read_vendor_metadata_repairs_single_literal_newline_suffix(self):
        with tempfile.TemporaryDirectory() as temp:
            marker=Path(temp)/".akatsubaki-vendor.json"
            expected={"name":"legacy-marker"}
            marker.write_text(json.dumps(expected)+"\\n",encoding="utf-8")
            self.assertEqual(read_vendor_metadata(marker),expected)

    def test_existing_snapshot_marker_is_written_as_valid_json(self):
        source={"name":"fixture","repository":"https://github.com/example/fixture.git","commit":"a"*40,
                "license":"MIT","license_file":"LICENSE","path":"third_party/upstream/fixture",
                "exceptions":[],"file_license_audit_status":"pending","audit_evidence":[],
                "excluded_paths":[],"exclusion_reasons":{}}
        with tempfile.TemporaryDirectory() as temp:
            root=Path(temp); target=root/source["path"]; target.mkdir(parents=True)
            staging=root/"staging"; staging.mkdir()
            for directory in (target,staging):
                (directory/"LICENSE").write_text("MIT",encoding="utf-8")
                (directory/"src").mkdir()
                (directory/"src/file.c").write_text("same",encoding="utf-8")
            marker=target/".akatsubaki-vendor.json"
            marker.write_text(json.dumps({"repository":source["repository"],"commit":source["commit"]}),encoding="utf-8")
            with patch("vendor_upstream_sources.ROOT",root), patch(
                "vendor_upstream_sources.prepare_source_snapshot",return_value=(staging,"a"*64,2,7,0)
            ):
                vendor_one(source)
            marker_text=marker.read_text(encoding="utf-8")
            self.assertTrue(marker_text.endswith("\n"))
            self.assertEqual(json.loads(marker_text)["snapshot_integrity_status"],"verified")

    def test_main_writes_valid_json_lock_with_trailing_newline(self):
        manifest=json.loads((ROOT/"third_party/upstream/manifest.json").read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory() as temp:
            manifest_path=Path(temp)/"manifest.json"
            lock_path=Path(temp)/"LOCK.json"
            manifest_path.write_text(json.dumps(manifest),encoding="utf-8")

            def fake_vendor_one(source,check_only=False,nested_paths=()):
                return {"name":source["name"],"commit":source["commit"],"file_count":1,
                        "total_bytes":4,"excluded_path_count":len(source.get("excluded_paths",[]))}

            with patch("vendor_upstream_sources.DEFAULT_MANIFEST",manifest_path), patch(
                "vendor_upstream_sources.LOCK_PATH",lock_path
            ), patch("vendor_upstream_sources.vendor_one",side_effect=fake_vendor_one):
                with patch.object(sys,"argv",["vendor_upstream_sources.py"]):
                    self.assertEqual(main(),0)
            lock_text=lock_path.read_text(encoding="utf-8")
            self.assertTrue(lock_text.endswith("\n"))
            self.assertEqual(len(json.loads(lock_text)["sources"]),len(manifest["sources"]))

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

    def test_excludes_only_declared_exact_archive_paths(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; dest=Path(temp)/"vendor"
            with tarfile.open(archive,"w") as output:
                keep=tarfile.TarInfo("src/keep.txt"); keep_data=b"safe"; keep.size=len(keep_data); output.addfile(keep,io.BytesIO(keep_data))
                omit=tarfile.TarInfo("src/omit.bin"); omit_data=b"not-shipped"; omit.size=len(omit_data); output.addfile(omit,io.BytesIO(omit_data))
                link=tarfile.TarInfo("lib/omit.so"); link.type=tarfile.SYMTYPE; link.linkname="target.so"; output.addfile(link)
            self.assertEqual(safe_extract_archive(archive,dest,["src/omit.bin","lib/omit.so"]),(1,4,0))
            self.assertEqual((dest/"src/keep.txt").read_bytes(),b"safe")
            self.assertFalse((dest/"src/omit.bin").exists())
            self.assertFalse((dest/"lib/omit.so").is_symlink())
            validate_archive_file_inventory(dest,{"files":[audit_file("src/keep.txt",b"safe")]})

    def test_excludes_a_pinned_directory_subtree(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; dest=Path(temp)/"vendor"
            with tarfile.open(archive,"w") as output:
                test_dir=tarfile.TarInfo("test/"); test_dir.type=tarfile.DIRTYPE; output.addfile(test_dir)
                nested_dir=tarfile.TarInfo("test/nested/"); nested_dir.type=tarfile.DIRTYPE; output.addfile(nested_dir)
                hidden=tarfile.TarInfo("test/nested/test.c"); hidden_data=b"hidden"; hidden.size=len(hidden_data); output.addfile(hidden,io.BytesIO(hidden_data))
                kept=tarfile.TarInfo("src/main.c"); kept_data=b"safe"; kept.size=len(kept_data); output.addfile(kept,io.BytesIO(kept_data))
            self.assertEqual(safe_extract_archive(archive,dest,["test"],{"test":"040000"}),(1,4,0))
            self.assertFalse((dest/"test").exists())
            self.assertEqual((dest/"src/main.c").read_bytes(),b"safe")

    def test_rejects_missing_or_unsafe_declared_exclusions(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; self.make_archive(archive,"src/keep.txt")
            with self.assertRaisesRegex(VendorError,"were not found"):
                safe_extract_archive(archive,Path(temp)/"missing",["src/not-in-archive.bin"])
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; self.make_archive(archive,"src/keep.txt")
            with self.assertRaises(VendorError): safe_extract_archive(archive,Path(temp)/"unsafe",["../escape"])
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; self.make_archive(archive,"src/keep.txt")
            with self.assertRaisesRegex(VendorError,"duplicate excluded"):
                safe_extract_archive(archive,Path(temp)/"duplicate",["src/keep.txt","src/keep.txt"])

    def test_rejects_unsafe_symlink_even_when_excluded(self):
        with tempfile.TemporaryDirectory() as temp:
            archive=Path(temp)/"a.tar"; dest=Path(temp)/"vendor"
            self.make_archive(archive,"link",tarfile.SYMTYPE,"../../outside")
            with self.assertRaisesRegex(VendorError,"symlink escapes"):
                safe_extract_archive(archive,dest,["link"])

class VendorWorkflowTests(unittest.TestCase):
    def test_workflow_stages_new_vendor_paths_without_a_fixed_allowlist(self):
        workflow=(ROOT/".github/workflows/vendor-upstream-sources.yml").read_text(encoding="utf-8")
        self.assertIn("git add --all -- third_party/upstream/",workflow)
        self.assertNotIn("git add third_party/upstream/box64",workflow)

if __name__=="__main__": unittest.main()


class VendorWorkflowPolicyTests(unittest.TestCase):
    def test_vendor_workflow_is_bound_to_exact_event_sha_and_audit_evidence(self):
        workflow=(ROOT/".github/workflows/vendor-upstream-sources.yml").read_text(encoding="utf-8")
        self.assertIn("ref: ${{ github.sha }}",workflow)
        self.assertIn("EXPECTED_SHA: ${{ github.sha }}",workflow)
        self.assertIn('actual="$(git rev-parse HEAD)"',workflow)
        self.assertNotIn("ref: main",workflow)
        self.assertIn("third_party/upstream/audits/**",workflow)
        self.assertIn("third_party/upstream/**",workflow)
        self.assertIn("docs/licensing/**",workflow)
        self.assertIn("third_party/upstream/LOCK.json",workflow)
        self.assertIn("docs/VENDORED_UPSTREAM_SOURCES.md",workflow)
        self.assertNotIn("scripts/tests/test_release_workflow_license_gate.py",workflow)
        validation=(ROOT/".github/workflows/validate-repository.yml").read_text(encoding="utf-8")
        self.assertIn("scripts/**",validation)
        self.assertNotIn("scripts/tests/test_license_notice_packaging.py",workflow)
        self.assertNotIn("scripts/tests/test_contributor_provenance.py",workflow)
        self.assertNotIn("scripts/tests/test_qemu_runtime_license_audit.py",workflow)
        self.assertNotIn("scripts/tests/test_gpl2_runtime_license_policy.py",workflow)
        self.assertIn('git reset --hard "$latest"',workflow)
        self.assertIn("python3 -m unittest scripts/tests/test_vendor_upstream_sources.py",workflow)
        self.assertIn("scripts/refresh_vendor_exclusion_metadata.py",workflow)
        self.assertIn("scripts/tests/test_refresh_vendor_exclusion_metadata.py",workflow)
        self.assertIn("scripts/tests/test_generate_vendor_license_audit_candidates.py",workflow)
        self.assertIn("--source sdl3",workflow)
        self.assertIn("python3 scripts/refresh_vendor_exclusion_metadata.py --write",workflow)
        self.assertIn("python3 -m unittest scripts/tests/test_refresh_vendor_exclusion_metadata.py",workflow)
        self.assertNotIn("python3 -m unittest scripts/tests/test_release_workflow_license_gate.py",workflow)
        self.assertNotIn("python3 -m unittest scripts/tests/test_license_notice_packaging.py",workflow)
        self.assertNotIn("python3 -m unittest scripts/tests/test_contributor_provenance.py",workflow)
        self.assertNotIn("python3 -m unittest scripts/tests/test_qemu_runtime_license_audit.py",workflow)
        self.assertNotIn("python3 -m unittest scripts/tests/test_gpl2_runtime_license_policy.py",workflow)
        self.assertIn("python3 scripts/vendor_upstream_sources.py",workflow)
        self.assertIn("git push origin HEAD:main",workflow)
        self.assertNotIn("git push --force",workflow)
