#!/usr/bin/env python3
"""Fetch immutable, licence-screened upstream source snapshots for Akatsubaki Emu."""
from __future__ import annotations
import argparse, hashlib, json, os, posixpath, re, shutil, subprocess, sys, tarfile, tempfile
from pathlib import Path, PurePosixPath

ROOT=Path(__file__).resolve().parents[1]
DEFAULT_MANIFEST=ROOT/"third_party/upstream/manifest.json"
LOCK_PATH=ROOT/"third_party/upstream/LOCK.json"
ALLOWED_LICENSES={"MIT","Zlib","BSD-2-Clause","BSD-3-Clause","CC0-1.0","LicenseRef-Cephes-BSD","LicenseRef-Sun-SunSoft-Permission","Unlicense","ISC","LGPL-2.0-only","LGPL-2.0-or-later","LGPL-2.1-only","LGPL-2.1-or-later","GPL-2.0-only","GPL-2.0-or-later"}
ALLOWED_FILE_LICENSES=ALLOWED_LICENSES|{"GPL-2.0-only WITH Linux-syscall-note","GPL-2.0-or-later WITH Linux-syscall-note"}
COMMIT_PATTERN=re.compile(r"^[0-9a-f]{40}$")
REPOSITORY_PATTERN=re.compile(r"^https://(?:github\.com|gitlab\.freedesktop\.org)/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$")

class VendorError(RuntimeError):
    pass


def validate_exclusion_metadata(source: dict) -> tuple[list[str], dict[str, str]]:
    """Validate exact, reasoned archive exclusions declared by the manifest."""
    name = source.get("name", "unknown")
    excluded_paths = source.get("excluded_paths", [])
    exclusion_reasons = source.get("exclusion_reasons", {})
    if not isinstance(excluded_paths, list) or any(
        not isinstance(item, str) or not item.strip() for item in excluded_paths
    ):
        raise VendorError(f"excluded_paths must be an array of non-empty relative paths: {name}")
    if len(excluded_paths) != len(set(excluded_paths)):
        raise VendorError(f"duplicate excluded archive paths: {name}")
    if not isinstance(exclusion_reasons, dict) or set(exclusion_reasons) != set(excluded_paths):
        raise VendorError(f"exclusion_reasons must map every excluded path exactly once: {name}")

    bindings = {
        "excluded_path_blobs": source.get("excluded_path_blobs"),
        "excluded_path_modes": source.get("excluded_path_modes"),
        "excluded_path_sizes": source.get("excluded_path_sizes"),
        "excluded_path_licenses": source.get("excluded_path_licenses"),
    }
    for field, values in bindings.items():
        if not isinstance(values, dict) or set(values) != set(excluded_paths):
            raise VendorError(f"{field} must map every excluded path exactly once: {name}")
    for item in excluded_paths:
        blob = bindings["excluded_path_blobs"][item]
        mode = bindings["excluded_path_modes"][item]
        size = bindings["excluded_path_sizes"][item]
        license_expression = bindings["excluded_path_licenses"][item]
        if not isinstance(blob, str) or not re.fullmatch(r"[0-9a-f]{40}", blob):
            raise VendorError(f"excluded path requires a full upstream Git blob SHA: {name}: {item}")
        if not isinstance(mode, str) or mode not in {"040000", "100644", "100755", "120000"}:
            raise VendorError(f"excluded path has an unsupported upstream Git mode: {name}: {item}")
        if not isinstance(size, int) or isinstance(size, bool) or size < 0:
            raise VendorError(f"excluded path requires a non-negative upstream byte size: {name}: {item}")
        if not isinstance(license_expression, str) or not license_expression.strip():
            raise VendorError(f"excluded path requires an explicit licence assessment: {name}: {item}")

    seen: set[str] = set()
    for item in excluded_paths:
        path = PurePosixPath(item)
        if (
            path.is_absolute()
            or not path.parts
            or path.as_posix() != item
            or any(part in {"", ".", ".."} for part in path.parts)
            or "\\" in item
            or re.match(r"^[A-Za-z]:", item)
            or item == ".akatsubaki-vendor.json"
            or item.startswith(".akatsubaki-vendor.json/")
        ):
            raise VendorError(f"unsafe excluded archive path: {name}: {item}")
        if any(item.startswith(other + "/") or other.startswith(item + "/") for other in seen):
            raise VendorError(f"overlapping excluded archive paths are not supported: {name}: {item}")
        reason = exclusion_reasons[item]
        if not isinstance(reason, str) or not reason.strip():
            raise VendorError(f"every excluded archive path requires a non-empty reason: {name}: {item}")
        seen.add(item)

    license_file = source.get("license_file")
    if isinstance(license_file, str) and any(
        license_file == item or license_file.startswith(item + "/") for item in excluded_paths
    ):
        raise VendorError(f"cannot exclude the declared upstream licence file: {name}")
    return excluded_paths, exclusion_reasons

def validate_new_source_admission(source: dict, root: Path = ROOT) -> dict:
    """Load a checked-in, commit-bound per-file audit inventory for a new import."""
    name=source.get("name","unknown")
    manifest_excluded_paths, _ = validate_exclusion_metadata(source)
    if source.get("file_license_audit_status") != "verified":
        raise VendorError(f"refusing new import before file-level and dependency audit: {name}")
    evidence=source.get("audit_evidence")
    if not isinstance(evidence,list) or len(evidence)!=1 or not isinstance(evidence[0],str):
        raise VendorError(f"verified source requires exactly one consolidated audit inventory: {name}")
    relative=PurePosixPath(evidence[0])
    allowed_roots=(("docs","upstream-audits"),("third_party","upstream","audits"))
    if relative.is_absolute() or ".." in relative.parts or not any(relative.parts[:len(prefix)]==prefix for prefix in allowed_roots) or relative.suffix != ".json":
        raise VendorError(f"audit evidence must be a repository JSON inventory under docs/upstream-audits or third_party/upstream/audits: {name}")
    inventory_path=root.joinpath(*relative.parts)
    if not inventory_path.is_file():
        raise VendorError(f"audited inventory file is missing: {evidence[0]}")
    try:
        inventory=json.loads(inventory_path.read_text(encoding="utf-8"))
    except (OSError,json.JSONDecodeError) as error:
        raise VendorError(f"cannot read audit inventory for {name}: {error}") from error
    if inventory.get("schema_version")!=1 or inventory.get("source")!=name or inventory.get("commit")!=source.get("commit"):
        raise VendorError(f"audit inventory identity does not match pinned source: {name}")
    if inventory.get("selected_license")!=source.get("license"):
        raise VendorError(f"audit inventory selected licence does not match manifest: {name}")
    files=inventory.get("files")
    if not isinstance(files,list) or not files:
        raise VendorError(f"audit inventory has no per-file records: {name}")
    seen=set()
    for item in files:
        if not isinstance(item,dict) or not isinstance(item.get("path"),str) or not item["path"] or not isinstance(item.get("license"),str) or not item["license"].strip():
            raise VendorError(f"invalid per-file licence record in audit inventory: {name}")
        path=PurePosixPath(item["path"])
        if path.is_absolute() or path.as_posix() != item["path"] or ".." in path.parts or "\\" in item["path"] or item["path"] in seen:
            raise VendorError(f"unsafe or duplicate audited file path: {name}: {item['path']}")
        blob=item.get("upstream_git_blob_sha")
        mode=item.get("git_mode")
        if not isinstance(blob,str) or not re.fullmatch(r"[0-9a-f]{40}",blob):
            raise VendorError(f"audited file requires its exact upstream Git blob SHA: {name}: {item['path']}")
        if not isinstance(mode,str) or mode not in {"100644","100755","120000"}:
            raise VendorError(f"audited file requires a supported upstream Git mode: {name}: {item['path']}")
        for field in ("license_basis","copyright_basis"):
            if not isinstance(item.get(field),str) or not item[field].strip():
                raise VendorError(f"audited file requires {field}: {name}: {item['path']}")
        if item["license"] not in ALLOWED_FILE_LICENSES:
            raise VendorError(f"incompatible or unrecognised per-file licence in audit inventory: {name}: {item['path']}: {item['license']}")
        seen.add(item["path"])
    for field in ("dependencies","excluded_paths","exceptions","notices"):
        if not isinstance(inventory.get(field),list):
            raise VendorError(f"audit inventory requires a {field} array: {name}")
    for dependency in inventory["dependencies"]:
        if not isinstance(dependency,dict) or not isinstance(dependency.get("name"),str) or not dependency["name"].strip():
            raise VendorError(f"invalid dependency record in audit inventory: {name}")
        dependency_name=dependency["name"]
        scope=dependency.get("scope")
        if scope not in {"test-only","build-time","runtime"}:
            raise VendorError(f"dependency requires an explicit test-only/build-time/runtime scope: {name}: {dependency_name}")
        distribution_flags=("bundled","linked","packaged")
        if any(not isinstance(dependency.get(flag),bool) for flag in distribution_flags):
            raise VendorError(f"dependency requires explicit bundled/linked/packaged booleans: {name}: {dependency_name}")
        if scope=="test-only" and any(dependency[flag] for flag in distribution_flags):
            raise VendorError(f"test-only dependency must not be bundled, linked or packaged: {name}: {dependency_name}")
        dependency_license=dependency.get("license")
        if dependency_license=="Apache-2.0":
            if scope!="test-only" or any(dependency[flag] for flag in distribution_flags):
                raise VendorError(f"Apache-2.0 dependency is permitted only as non-distributed test tooling: {name}: {dependency_name}")
        elif dependency_license not in ALLOWED_FILE_LICENSES:
            raise VendorError(f"incompatible or unrecognised dependency licence: {name}: {dependency_license}")
        version=dependency.get("version")
        source_url=dependency.get("source_url")
        source_filename=dependency.get("source_filename")
        archive_sha256=dependency.get("archive_sha256")
        if not isinstance(version,str) or not version.strip() or not isinstance(source_url,str) or not source_url.startswith("https://") or not isinstance(source_filename,str) or not source_filename.strip() or not isinstance(archive_sha256,str) or not re.fullmatch(r"[0-9a-f]{64}",archive_sha256):
            raise VendorError(f"dependency requires an exact version, HTTPS source URL, filename and SHA-256: {name}: {dependency_name}")
        repository=dependency.get("repository")
        commit=dependency.get("commit")
        if not isinstance(repository,str) or not REPOSITORY_PATTERN.fullmatch(repository) or not isinstance(commit,str) or not COMMIT_PATTERN.fullmatch(commit):
            raise VendorError(f"dependency must have an allowed upstream URL and exact commit: {name}: {dependency_name}")
        fallback_url=dependency.get("source_fallback_url")
        if fallback_url is not None and (not isinstance(fallback_url,str) or not fallback_url.startswith("https://")):
            raise VendorError(f"dependency fallback URL must use HTTPS: {name}: {dependency_name}")
        patch_values=(dependency.get("patch_url"),dependency.get("patch_filename"),dependency.get("patch_sha256"))
        if any(value is not None for value in patch_values):
            if not all(isinstance(value,str) and value.strip() for value in patch_values) or not patch_values[0].startswith("https://") or not re.fullmatch(r"[0-9a-f]{64}",patch_values[2]):
                raise VendorError(f"dependency patch requires an HTTPS URL, filename and SHA-256: {name}: {dependency_name}")
        dependency_paths=dependency.get("paths",[])
        if not isinstance(dependency_paths,list) or not dependency_paths or any(path not in seen for path in dependency_paths):
            raise VendorError(f"dependency paths must refer to audited archive files: {name}: {dependency_name}")
    for field in ("excluded_paths","notices"):
        if any(not isinstance(item,str) or not item.strip() for item in inventory[field]):
            raise VendorError(f"audit inventory {field} entries must be non-empty strings: {name}")
    if inventory["excluded_paths"] != manifest_excluded_paths:
        raise VendorError(f"audit inventory exclusions do not match manifest: {name}")
    excluded_seen=set()
    for item in inventory["excluded_paths"]:
        path=PurePosixPath(item)
        if path.is_absolute() or not path.parts or path.as_posix()!=item or ".." in path.parts or item in seen or item in excluded_seen:
            raise VendorError(f"unsafe, duplicate or included path listed as excluded: {name}: {item}")
        if any(item.startswith(other + "/") or other.startswith(item + "/") for other in excluded_seen):
            raise VendorError(f"overlapping excluded paths are not supported: {name}: {item}")
        excluded_seen.add(item)
    if inventory["excluded_paths"]!=source.get("excluded_paths",[]):
        raise VendorError(f"audit inventory exclusions do not match the pinned source manifest: {name}")
    if inventory.get("exclusion_reasons")!=source.get("exclusion_reasons",{}):
        raise VendorError(f"audit inventory exclusion reasons do not match the pinned source manifest: {name}")
    if inventory["exceptions"]!=source.get("exceptions"):
        raise VendorError(f"audit inventory exceptions do not match manifest: {name}")
    return inventory

def validate_archive_file_inventory(staging: Path, inventory: dict) -> None:
    """Require exact file coverage plus upstream Git blob and mode identity."""
    actual={path.relative_to(staging).as_posix() for path in staging.rglob("*") if (path.is_file() or path.is_symlink()) and path.relative_to(staging).as_posix() != ".akatsubaki-vendor.json"}
    expected={item["path"] for item in inventory["files"]}
    if actual!=expected:
        missing=sorted(actual-expected)[:8]
        extra=sorted(expected-actual)[:8]
        raise VendorError(f"per-file audit inventory does not match archive; unaudited={missing}, absent={extra}")
    for item in inventory["files"]:
        relative=PurePosixPath(item["path"])
        if relative.is_absolute() or relative.as_posix() != item["path"] or ".." in relative.parts:
            raise VendorError(f"unsafe audited file path in archive inventory: {item['path']}")
        path=staging.joinpath(*relative.parts)
        if path.is_symlink():
            payload=os.fsencode(os.readlink(path))
            actual_mode="120000"
        else:
            payload=path.read_bytes()
            actual_mode="100755" if path.stat().st_mode & 0o111 else "100644"
        # Git blob IDs include the object header and payload length.
        actual_blob=hashlib.sha1(b"blob "+str(len(payload)).encode("ascii")+b"\0"+payload).hexdigest()
        if actual_blob!=item.get("upstream_git_blob_sha"):
            raise VendorError(f"per-file audit blob SHA does not match pinned archive: {item['path']}")
        if actual_mode!=item.get("git_mode"):
            raise VendorError(f"per-file audit Git mode does not match pinned archive: {item['path']}")

def validate_manifest(document: dict) -> list[dict]:
    if document.get("schema_version")!=1 or document.get("edition")!="Akatsubaki Emu":
        raise VendorError("manifest schema/edition is not Akatsubaki Emu")
    if document.get("project_license")!="GPL-2.0-only":
        raise VendorError("unexpected application licence")
    sources=document.get("sources")
    if not isinstance(sources,list) or not sources:
        raise VendorError("vendor manifest has no sources")
    names=set(); paths=set()
    for source in sources:
        if not isinstance(source,dict): raise VendorError("source entries must be objects")
        name=source.get("name"); repository=source.get("repository"); commit=source.get("commit")
        licence=source.get("license"); licence_file=source.get("license_file"); target=source.get("path")
        if not isinstance(name,str) or not re.fullmatch(r"[a-z0-9][a-z0-9-]*",name) or name in names:
            raise VendorError("invalid or duplicate source name")
        names.add(name)
        if not isinstance(repository,str) or not REPOSITORY_PATTERN.fullmatch(repository):
            raise VendorError(f"repository must be an HTTPS GitHub .git URL: {name}")
        if not isinstance(commit,str) or not COMMIT_PATTERN.fullmatch(commit):
            raise VendorError(f"source must pin a full immutable commit SHA: {name}")
        if licence not in ALLOWED_LICENSES:
            raise VendorError(f"licence is not admitted to the Emu vendor set: {name}: {licence}")
        exceptions=source.get("exceptions")
        if not isinstance(exceptions,list) or any(not isinstance(item,str) or not item.strip() for item in exceptions):
            raise VendorError(f"exceptions must be an array of non-empty strings: {name}")
        audit_status=source.get("file_license_audit_status")
        if audit_status not in {"pending","verified"}:
            raise VendorError(f"file_license_audit_status must be pending or verified: {name}")
        audit_evidence=source.get("audit_evidence",[])
        if not isinstance(audit_evidence,list) or any(not isinstance(item,str) or not item.strip() for item in audit_evidence):
            raise VendorError(f"audit_evidence must be an array of non-empty strings: {name}")
        if audit_status=="verified" and not audit_evidence:
            raise VendorError(f"verified source requires audit evidence: {name}")
        excluded_paths=source.get("excluded_paths",[])
        exclusion_reasons=source.get("exclusion_reasons",{})
        if not isinstance(excluded_paths,list):
            raise VendorError(f"excluded_paths must be an array: {name}")
        if not isinstance(exclusion_reasons,dict):
            raise VendorError(f"exclusion_reasons must be an exact path-to-reason object: {name}")
        excluded_seen=set()
        for excluded in excluded_paths:
            if not isinstance(excluded,str) or not excluded.strip():
                raise VendorError(f"excluded paths must be non-empty relative paths: {name}")
            excluded_path=PurePosixPath(excluded)
            if (excluded_path.is_absolute() or not excluded_path.parts
                    or excluded_path.as_posix()!=excluded
                    or any(part in {"",".",".."} for part in excluded_path.parts)
                    or "\\" in excluded):
                raise VendorError(f"unsafe excluded source path: {name}: {excluded}")
            if excluded in excluded_seen:
                raise VendorError(f"duplicate excluded source path: {name}: {excluded}")
            if any(excluded.startswith(other + "/") or other.startswith(excluded + "/")
                   for other in excluded_seen):
                raise VendorError(f"overlapping excluded source paths are not supported: {name}: {excluded}")
            excluded_seen.add(excluded)
        if set(exclusion_reasons) != excluded_seen:
            raise VendorError(f"every excluded source path requires exactly one matching reason: {name}")
        if any(not isinstance(reason,str) or not reason.strip()
               for reason in exclusion_reasons.values()):
            raise VendorError(f"excluded source path reasons must be non-empty strings: {name}")
        if not isinstance(licence_file,str) or not licence_file or PurePosixPath(licence_file).is_absolute() or ".." in PurePosixPath(licence_file).parts:
            raise VendorError(f"invalid licence file path: {name}")
        validate_exclusion_metadata(source)
        if not isinstance(target,str) or not target.startswith("third_party/upstream/") or PurePosixPath(target).is_absolute() or ".." in PurePosixPath(target).parts:
            raise VendorError(f"unsafe vendor path: {name}")
        if target in paths: raise VendorError(f"duplicate vendor path: {target}")
        paths.add(target)
        include_paths=source.get("include_paths")
        if include_paths is not None:
            if not isinstance(include_paths,list) or not include_paths:
                raise VendorError(f"include_paths must be a non-empty list: {name}")
            for item in include_paths:
                path=PurePosixPath(item) if isinstance(item,str) else PurePosixPath("/")
                if path.is_absolute() or not path.parts or ".." in path.parts or item in {"",".",".."}:
                    raise VendorError(f"unsafe source path filter: {name}: {item}")
        if source.get("submodules") is not False: raise VendorError(f"unadmitted submodule closure: {name}")
        if source.get("build_enabled") is not False or source.get("integration_status")!="vendored-source-only":
            raise VendorError(f"vendored sources must remain disabled: {name}")
    return sources

def run_git(arguments: list[str], cwd: Path|None=None, stdout=None):
    return subprocess.run(["git",*arguments],cwd=cwd,stdout=stdout if stdout is not None else subprocess.PIPE,
                          stderr=subprocess.PIPE,check=True,text=stdout is None)

def validate_excluded_path_bindings(checkout: Path, source: dict, ref: str = "FETCH_HEAD") -> None:
    """Bind each declared exclusion to its exact upstream Git object, mode and size."""
    excluded_paths, _ = validate_exclusion_metadata(source)
    if not excluded_paths:
        return
    actual = {}
    for path in excluded_paths:
        try:
            object_id = run_git(["-C", str(checkout), "rev-parse", f"{ref}:{path}"]).stdout.strip()
            object_type = run_git(["-C", str(checkout), "cat-file", "-t", object_id]).stdout.strip()
            size_text = run_git(["-C", str(checkout), "cat-file", "-s", object_id]).stdout.strip()
            size = int(size_text)
        except (subprocess.CalledProcessError, ValueError) as error:
            raise VendorError(f"excluded path is absent or has invalid Git object metadata: {source['name']}: {path}") from error

        if object_type == "tree":
            mode = "040000"
        elif object_type == "blob":
            entry = run_git(["-C", str(checkout), "ls-tree", "-z", ref, "--", path]).stdout
            matches = []
            for record in entry.split("\0"):
                if not record:
                    continue
                metadata, returned_path = record.split("\t", 1)
                if returned_path == path:
                    matches.append(metadata.split(" ", 2))
            if len(matches) != 1:
                raise VendorError(f"excluded blob has no unique upstream tree entry: {source['name']}: {path}")
            mode, returned_type, returned_object = matches[0]
            if returned_type != "blob" or returned_object != object_id:
                raise VendorError(f"excluded blob Git tree entry is inconsistent: {source['name']}: {path}")
            if mode not in {"100644", "100755", "120000"}:
                raise VendorError(f"excluded blob has an unsupported upstream mode: {source['name']}: {path}: {mode}")
        else:
            raise VendorError(f"excluded path must be a Git blob or tree: {source['name']}: {path}: {object_type}")

        actual[path] = {"blob": object_id, "mode": mode, "size": size}

    for path in excluded_paths:
        expected = {
            "blob": source["excluded_path_blobs"][path],
            "mode": source["excluded_path_modes"][path],
            "size": source["excluded_path_sizes"][path],
        }
        if actual[path] != expected:
            raise VendorError(
                f"excluded path upstream binding mismatch: {source['name']}: {path}: "
                f"expected={expected}, actual={actual[path]}"
            )

def nested_vendor_paths(source: dict, sources: list[dict]) -> tuple[str,...]:
    """Return exact manifest-owned vendor roots nested inside this source target."""
    parent=PurePosixPath(source["path"])
    nested=[]
    for other in sources:
        child=PurePosixPath(other["path"])
        if child != parent and parent in child.parents:
            nested.append(child.relative_to(parent).as_posix())
    return tuple(sorted(nested))


def validate_existing_snapshot(staging: Path,target: Path,nested_paths: list[str] | tuple[str,...] = ()) -> None:
    """Require an existing source-only snapshot to match the exact filtered upstream archive."""
    ignored=[]
    for item in nested_paths:
        if not isinstance(item,str) or not item or "\\" in item:
            raise VendorError(f"invalid nested vendor exclusion path: {item!r}")
        relative=PurePosixPath(item)
        if relative.is_absolute() or not relative.parts or relative.as_posix()!=item or any(part in {"",".",".."} for part in relative.parts):
            raise VendorError(f"unsafe nested vendor exclusion path: {item}")
        if any(item.startswith(other.as_posix()+"/") or other.as_posix().startswith(item+"/") for other in ignored):
            raise VendorError(f"overlapping nested vendor exclusion paths: {item}")
        ignored.append(relative)
    def entries(root: Path,ignore_marker: bool=False) -> dict:
        result={}
        for path in root.rglob("*"):
            relative=path.relative_to(root).as_posix()
            candidate=PurePosixPath(relative)
            if ignore_marker and relative==".akatsubaki-vendor.json":
                continue
            if any(candidate==item or item in candidate.parents for item in ignored):
                continue
            if path.is_symlink():
                result[relative]=("symlink",os.readlink(path))
            elif path.is_file():
                digest=hashlib.sha256(path.read_bytes()).hexdigest()
                executable=bool(path.stat().st_mode & 0o111)
                result[relative]=("file",digest,executable)
        return result
    expected=entries(staging)
    actual=entries(target,ignore_marker=True)
    missing=sorted(set(expected)-set(actual))
    extra=sorted(set(actual)-set(expected))
    modified=sorted(path for path in set(expected)&set(actual) if expected[path]!=actual[path])
    if missing or extra or modified:
        raise VendorError(
            "existing vendor snapshot differs from the pinned upstream archive: "
            f"missing_count={len(missing)} missing={missing[:20]}, "
            f"extra_count={len(extra)} extra={extra[:20]}, "
            f"modified_count={len(modified)} modified={modified[:20]}"
        )

def prepare_source_snapshot(source: dict,work: Path,excluded_paths: list[str])->tuple[Path,str,int,int,int]:
    """Fetch the exact upstream commit and safely extract its explicitly scoped snapshot."""
    checkout=work/"checkout"; checkout.mkdir()
    run_git(["init",str(checkout)])
    run_git(["-C",str(checkout),"remote","add","origin",source["repository"]])
    run_git(["-C",str(checkout),"fetch","--depth=1","origin",source["commit"]])
    resolved=run_git(["-C",str(checkout),"rev-parse","FETCH_HEAD"]).stdout.strip()
    if resolved!=source["commit"]:
        raise VendorError(f"upstream SHA mismatch: {source['name']}: {resolved}")
    validate_excluded_path_bindings(checkout, source, "FETCH_HEAD")
    include_paths=source.get("include_paths",[])
    entries=run_git(["-C",str(checkout),"ls-tree","-r","FETCH_HEAD",*include_paths]).stdout.splitlines()
    if any(line.startswith("160000 ") for line in entries):
        raise VendorError(f"upstream contains unpinned submodules: {source['name']}")
    archive_path=work/"source.tar"
    with archive_path.open("wb") as output:
        run_git(["-C",str(checkout),"archive","--format=tar","FETCH_HEAD",*include_paths],stdout=output)
    digest=hashlib.sha256()
    with archive_path.open("rb") as source_file:
        for chunk in iter(lambda:source_file.read(1024*1024),b""):
            digest.update(chunk)
    staging=work/"staging"
    count,size,links=safe_extract_archive(archive_path,staging,excluded_paths,source.get("excluded_path_modes",{}))
    return staging,digest.hexdigest(),count,size,links

def safe_extract_archive(
    archive_path: Path,
    destination: Path,
    excluded_paths: list[str] | tuple[str, ...] = (),
    excluded_path_modes: dict[str, str] | None = None,
) -> tuple[int, int, int]:
    """Safely extract an upstream archive, omitting audited files or complete directory subtrees."""
    excluded = set()
    modes = excluded_path_modes or {}
    if modes and set(modes) != set(excluded_paths):
        raise VendorError("excluded path mode metadata does not match declared exclusions")
    directory_exclusions = {
        item for item in excluded_paths if modes.get(item) == "040000"
    }
    for item in excluded_paths:
        path = PurePosixPath(item)
        if not isinstance(item, str) or not item or path.is_absolute() or path.as_posix() != item or ".." in path.parts:
            raise VendorError(f"unsafe excluded archive path: {item}")
        if item in excluded:
            raise VendorError(f"duplicate excluded archive path: {item}")
        if any(item.startswith(other + "/") or other.startswith(item + "/") for other in excluded):
            raise VendorError(f"overlapping excluded archive paths are not supported: {item}")
        if modes and modes.get(item) not in {"040000", "100644", "100755", "120000"}:
            raise VendorError(f"unsupported excluded archive object mode: {item}")
        excluded.add(item)

    destination.mkdir(parents=True, exist_ok=False)
    file_count = 0
    total_bytes = 0
    symlink_count = 0
    seen_members = set()
    seen_excluded = set()

    with tarfile.open(archive_path, mode="r:") as archive:
        for member in archive:
            raw_name = member.name[:-1] if member.isdir() and member.name.endswith("/") else member.name
            path = PurePosixPath(raw_name)
            normalized = path.as_posix()
            if path.is_absolute() or not path.parts or normalized != raw_name or any(part in {"", ".", ".."} for part in path.parts) or "\\" in raw_name:
                raise VendorError(f"unsafe archive path: {member.name}")
            if normalized in seen_members:
                raise VendorError(f"duplicate archive member: {normalized}")
            seen_members.add(normalized)
            if normalized == ".akatsubaki-vendor.json":
                raise VendorError("upstream archive uses the reserved vendor metadata path")

            if member.issym():
                if PurePosixPath(member.linkname).is_absolute():
                    raise VendorError(f"absolute symlink: {member.name}")
                resolved = posixpath.normpath(posixpath.join(str(path.parent), member.linkname))
                if resolved == ".." or resolved.startswith("../"):
                    raise VendorError(f"symlink escapes vendor root: {member.name}")

            excluded_directory = next(
                (item for item in directory_exclusions if normalized == item or normalized.startswith(item + "/")),
                None,
            )
            if excluded_directory is not None:
                if normalized == excluded_directory and not member.isdir():
                    raise VendorError(f"excluded tree path is not a directory in the archive: {normalized}")
                seen_excluded.add(excluded_directory)
                continue

            if normalized in excluded:
                if member.isdir():
                    raise VendorError(f"excluded file path unexpectedly identifies a directory: {normalized}")
                if not (member.isfile() or member.issym()):
                    raise VendorError(f"excluded path has an unsupported archive member type: {normalized}")
                seen_excluded.add(normalized)
                continue

            if member.isdir():
                output = destination.joinpath(*path.parts)
                output.mkdir(parents=True, exist_ok=True)
                output.chmod(0o755)
                continue

            if member.issym():
                output = destination.joinpath(*path.parts)
                output.parent.mkdir(parents=True, exist_ok=True)
                os.symlink(member.linkname, output)
                symlink_count += 1
                continue

            if member.isfile():
                output = destination.joinpath(*path.parts)
                output.parent.mkdir(parents=True, exist_ok=True)
                source_file = archive.extractfile(member)
                if source_file is None:
                    raise VendorError(f"missing archive payload: {member.name}")
                with source_file, output.open("xb") as target:
                    shutil.copyfileobj(source_file, target)
                output.chmod(member.mode & 0o755)
                file_count += 1
                total_bytes += member.size
                continue

            raise VendorError(f"unsupported archive member type: {member.name}")

    missing = sorted(excluded - seen_excluded)
    if missing:
        raise VendorError(f"declared excluded archive paths were not found: {missing[:8]}")
    return file_count, total_bytes, symlink_count

def read_vendor_metadata(path: Path) -> dict:
    """Read marker JSON and recover the single malformed literal \\n suffix written by older runs."""
    raw=path.read_text(encoding="utf-8")
    if raw.endswith("\\n"):
        raw=raw[:-2]
    try:
        metadata=json.loads(raw)
    except json.JSONDecodeError as error:
        raise VendorError(f"invalid vendor metadata JSON: {path}: {error}") from error
    if not isinstance(metadata,dict):
        raise VendorError(f"vendor metadata must be a JSON object: {path}")
    return metadata


def vendor_one(source: dict,check_only: bool=False,nested_paths: list[str] | tuple[str,...] = ())->dict:
    target=ROOT/source["path"]; marker_name=".akatsubaki-vendor.json"
    inventory=validate_new_source_admission(source) if source.get("file_license_audit_status")=="verified" else None
    excluded_paths=inventory["excluded_paths"] if inventory is not None else source.get("excluded_paths",[])
    if target.exists():
        if not target.is_dir():
            raise VendorError(f"refusing to overwrite non-directory vendor path: {target}")
        marker=target/marker_name
        if not marker.is_file():
            raise VendorError(f"refusing to overwrite unrecognised path: {target}")
        metadata=read_vendor_metadata(marker)
        if metadata.get("commit")!=source["commit"] or metadata.get("repository")!=source["repository"]:
            raise VendorError(f"existing vendor path has different upstream identity: {target}")
        if not (target/source["license_file"]).is_file():
            raise VendorError(f"vendored licence missing: {target}")
        with tempfile.TemporaryDirectory(prefix="akatsubaki-vendor-check-") as temporary:
            staging,digest,count,size,links=prepare_source_snapshot(source,Path(temporary),excluded_paths)
            license_path=staging/source["license_file"]
            if not license_path.is_file() or license_path.stat().st_size==0:
                raise VendorError(f"upstream licence file missing: {source['name']}")
            if inventory is not None:
                validate_archive_file_inventory(staging,inventory)
            validate_existing_snapshot(staging,target,nested_paths)
        metadata.update({"archive_sha256":digest,"file_count":count,"total_bytes":size,"symlink_count":links,
                         "excluded_paths":excluded_paths,"exclusion_reasons":source.get("exclusion_reasons",{}),
                         "excluded_path_count":len(excluded_paths),"snapshot_integrity_status":"verified",
                         "snapshot_integrity_commit":source["commit"]})
        metadata.update({"exceptions":source["exceptions"],
                         "file_license_audit_status":source["file_license_audit_status"],
                         "audit_evidence":source.get("audit_evidence",[])})
        if not check_only:
            marker.write_text(json.dumps(metadata,indent=2)+"\n",encoding="utf-8")
        return metadata
    if check_only:
        raise VendorError(f"pinned vendor snapshot is missing in check-only mode: {target}")
    if inventory is None:
        raise VendorError(f"refusing new import before file-level and dependency audit: {source['name']}")
    target.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="akatsubaki-vendor-") as temporary:
        staging,digest,count,size,links=prepare_source_snapshot(source,Path(temporary),excluded_paths)
        validate_archive_file_inventory(staging,inventory)
        license_path=staging/source["license_file"]
        if not license_path.is_file() or license_path.stat().st_size==0:
            raise VendorError(f"upstream licence file missing: {source['name']}")
        metadata={"name":source["name"],"repository":source["repository"],"commit":source["commit"],
                  "license":source["license"],"license_file":source["license_file"],"archive_sha256":digest,
                  "file_count":count,"total_bytes":size,"symlink_count":links,"integration_status":"vendored-source-only",
                  "exceptions":source["exceptions"],"file_license_audit_status":source["file_license_audit_status"],
                  "audit_evidence":source.get("audit_evidence",[]),"excluded_paths":excluded_paths,
                  "exclusion_reasons":source.get("exclusion_reasons",{}),"excluded_path_count":len(excluded_paths),
                  "snapshot_integrity_status":"verified","snapshot_integrity_commit":source["commit"]}
        (staging/marker_name).write_text(json.dumps(metadata,indent=2)+"\n",encoding="utf-8")
        staging.rename(target)
        return metadata

def main()->int:
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest",type=Path,default=DEFAULT_MANIFEST)
    parser.add_argument("--check",action="store_true",help="verify existing snapshots without writing markers or LOCK.json")
    parser.add_argument("--require-verified",action="store_true",help="fail unless every source has a reviewed file-level licence inventory")
    args=parser.parse_args()
    if args.require_verified and not args.check:
        parser.error("--require-verified requires --check")
    document=json.loads(args.manifest.read_text(encoding="utf-8"))
    sources=validate_manifest(document)
    records=[
        vendor_one(item,check_only=args.check,nested_paths=nested_vendor_paths(item,sources))
        for item in sources
    ]
    if args.require_verified:
        pending=[item["name"] for item in records if item["file_license_audit_status"]!="verified"]
        if pending:
            raise VendorError("file-level licence audits remain pending: "+", ".join(pending))
    lock={"schema_version":1,"edition":"Akatsubaki Emu","project_license":"GPL-2.0-only","sources":records}
    if not args.check:
        LOCK_PATH.parent.mkdir(parents=True,exist_ok=True)
        LOCK_PATH.write_text(json.dumps(lock,indent=2,sort_keys=True)+"\n",encoding="utf-8")
    verb="Verified" if args.check else "Vendored"
    print(f"{verb} {len(sources)} pinned Akatsubaki Emu source snapshots.")
    for item in lock["sources"]:
        print(f"{item['name']}: {item['commit']} ({item['file_count']} files, {item['total_bytes']} bytes, {item['excluded_path_count']} explicitly excluded)")
    return 0


if __name__=="__main__":
    try: raise SystemExit(main())
    except (VendorError,OSError,subprocess.CalledProcessError,json.JSONDecodeError) as error:
        print(f"vendor-upstream-sources: {error}",file=sys.stderr); raise SystemExit(1)
