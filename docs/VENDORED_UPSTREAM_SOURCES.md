# Vendored upstream sources

**Edition:** Akatsubaki Emu only  
**Application licence:** GPL-2.0-only  
**Policy:** immutable upstream snapshots; preserve original licences; never import Plus-only material. Root-level licence screening is not a substitute for per-file review.

## Current vendored set

| Component | Upstream | Pinned commit | Licence screening / audit | Repository path | Runtime state |
|---|---|---|---|---|---|
| Box64 | [ptitSeb/box64](https://github.com/ptitSeb/box64) | `3c3aa710ae1513dfb5fe51ab00b572cf26c10834` | MIT core; SunSoft permission, Zlib, Unlicense and MIT third-party files identified; 11 musl-derived files still need exact upstream provenance | `third_party/upstream/box64` | Source-only; audit pending; not built, linked or enabled |
| SDL3 | [libsdl-org/SDL](https://github.com/libsdl-org/SDL) | `cac867d3352bfccf55b714d82ef501fc39309ab1` | zlib root; optional HIDAPI BSD/original choice | `third_party/upstream/SDL3` | Source-only; not built, linked or enabled |
| Clean FEXCore | [FEX-Emu/FEX](https://github.com/FEX-Emu/FEX) | `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1` | MIT core; BSD-3-Clause SoftFloat; LicenseRef-Cephes-BSD; file audit verified ([inventory](../third_party/upstream/audits/fexcore-clean.json)) | `third_party/upstream/fexcore-src` | CI-only ARM64 static-library probe; not app-linked |
| fmt | [fmtlib/fmt](https://github.com/fmtlib/fmt) | `c07e2aa4b130b4fd359a1c6455a5201b17af01fa` | MIT — file audit verified ([inventory](../third_party/upstream/audits/fmt.json)); optional documentation exception retained | `third_party/upstream/fexcore-src/External/fmt` | Pinned FEXCore dependency; source-only |
| xxHash | [Cyan4973/xxHash](https://github.com/Cyan4973/xxHash) | `e626a72bc2321cd320e953a0ccf1584cad60f363` | BSD-2-Clause library; GPL-2.0-only CLI/tests; CC0-1.0/MIT CMake — audit verified ([inventory](../third_party/upstream/audits/xxhash.json)); `.clang_complete` excluded as GPL-2.0-only editor config | `third_party/upstream/fexcore-src/External/xxhash` | Pinned FEXCore dependency; source-only |
| unordered_dense | [martinus/unordered_dense](https://github.com/martinus/unordered_dense) | `3234af2c03549bc85656bfd3a86993bf1cd8aef1` | MIT — file audit verified ([inventory](../third_party/upstream/audits/unordered_dense.json)); `.clang-tidy` excluded as MIT config | `third_party/upstream/fexcore-src/External/unordered_dense` | Pinned FEXCore dependency; source-only |

SDL3's `test/` tree is excluded as 270 individually pinned files (upstream Git blob SHA, mode and size). These test-only files are not built or distributed; their licence is recorded as `NOASSERTION` rather than inferred from SDL3's root Zlib licence. The two unselected HIDAPI licence alternatives are also individually pinned and excluded.

The vendor workflow downloads exact commits, verifies the checked-out SHA and required root licence file, rejects unpinned submodules and unsafe archive entries, preserves upstream licence files and subdirectory notices, and writes archive hashes and file counts. New vendor directories are refused unless the manifest points to a checked-in JSON inventory under third_party/upstream/audits or docs/upstream-audits. The inventory is bound to the exact source commit and selected root licence. Every archive file must have one unique path and an exact allowlisted SPDX licence identifier; unknown expressions and Apache/GPL-3/AGPL/MPL entries fail closed. Bundled dependency records must identify a compatible licence and, when sourced from Git, an allowed upstream URL plus full commit SHA. Exclusions, exceptions and notices are recorded, and the file list must match the extracted archive exactly. Snapshot integrity is now verified for all six pinned sources against their exact upstream commits, including file SHA-256, symlink targets and executable permissions. The 57 previously missing paths have explicit exclusions with path-specific reasons. File-level licence audits are verified for clean FEXCore (373 files), fmt (145 files), xxHash (86 files) and unordered_dense (2,392 included files); Box64 and SDL3 remain pending. All six remain outside the app's runtime and release-package dependency closure. Clean FEXCore is built only in a separate CI-only ARM64 static-library probe; it is not linked into the app. The other vendor snapshots remain unbuilt and unlinked.

## Selected upstream inspection evidence (2026-12-10)

This section records repository-level and selected file/submodule evidence. Observed branch revisions are research references only: none of these additional candidates has been pinned or imported, so no archive SHA-256 is claimed.

- **QEMU — https://github.com/qemu/qemu:** root licence identifies GPL version 2, but .gitmodules declares numerous independent firmware and test submodules, including SeaBIOS, SLOF, iPXE, OpenBIOS, U-Boot, EDK II and OpenSBI. Preserve the existing QEMU/UTM subsystem; any new source closure must pin and audit every linked file, patch, generated input, firmware and dependency independently.
- **Wine — https://github.com/wine-mirror/wine:** root LICENSE selects LGPL-2.1-or-later. The repository includes separately licensed bundled libraries including Capstone, compiler-rt, FAudio, FFmpeg, FluidSynth, ICU, JPEG/JXR, LCMS2, LDAP, mpg123, PNG, SymCrypt, libunwind, VKD3D, libxml2, libxslt and zlib. Do not import the complete tree until each library and build/link closure is audited; preserve LGPL corresponding-source and relinking obligations.
- **DXVK — https://github.com/doitsujin/dxvk:** root licence is zlib/libpng. .gitmodules declares DirectX headers, Vulkan-Headers, SPIRV-Headers, libdisplay-info and dxbc-spirv. Pin and audit each selected dependency. SPIRV-Headers is distinct from excluded SPIRV-Cross; MoltenVK remains excluded.
- **Capstone — https://github.com/capstone-engine/capstone:** primary licence text is LICENSES/LICENSE.TXT. The repository also contains an Apache-2.0 licence for its VB6 binding and a separate LLVM/University of Illinois licence text. Exclude the Apache-2.0 VB6 binding; the LLVM/University of Illinois notice is not itself Apache-2.0, but still requires per-file provenance review.
- **Zydis — https://github.com/zyantific/zydis:** root LICENSE is MIT; .gitmodules points dependencies/zycore to zyantific/zycore-c. Generated decoder/encoder tables and enum sources are checked in. Pin the matching Zycore gitlink and audit generated files and generator inputs together.
- **Zycore — https://github.com/zyantific/zycore-c:** root LICENSE is MIT. Audit all source/header notices and pin the exact revision matching the selected Zydis gitlink.
- **zstd — https://github.com/facebook/zstd:** upstream README describes a selectable BSD OR GPLv2 route; LICENSE is the BSD option and COPYING is GPLv2. Select BSD explicitly, retain both texts as provenance and audit bundled tools/generated sources before import. See [upstream licensing description](https://github.com/meta/zstd) and [BSD licence text](https://github.com/facebook/zstd/blob/dev/LICENSE).
- **ANGLE — https://github.com/google/angle:** root LICENSE is BSD-3-Clause. .gitmodules includes Chromium build/test trees and optional LLVM, Mesa, Dawn and other third-party dependencies. No wholesale import; only a curated file-level compatible closure may be considered.
- **virglrenderer — https://gitlab.freedesktop.org/virgl/virglrenderer:** Mesa-derived files and EGL/GLES/libepoxy/libdrm dependencies need per-file review. Exact upstream commit/tree was not retrievable through the available GitLab project connector in this pass.
- **libslirp — https://gitlab.freedesktop.org/slirp/libslirp:** separate user-mode networking component. Exact upstream commit/tree was not retrievable through the available GitLab project connector in this pass.

## Clean FEXCore source build

The clean upstream FEXCore bundle is exercised by a separate Apple ARM64 build probe. The wrapper in `cmake/fexcore-ios/CMakeLists.txt` creates the upstream targets from vendored source and pinned dependencies while disabling VIXL/Zydis disassemblers, profiling, rpmalloc and jemalloc paths. The workflow produces static libraries as a CI artifact only; it does not add them to the app target or claim that Linux userspace/runtime adapters work on iOS. See [Clean upstream FEXCore iOS build](CLEAN_FEXCORE_IOS_BUILD.md).

## Architecture and integration boundaries

- **Box64** is an alternative x86-64 Linux userspace translator. It is not a Darwin/iOS runtime. The existing Box64 bridge is not proof that the engine is linked or operational. Extend the existing Kenran Butō backend router and host adapters; do not create a second process dispatcher or run Box64 and FEXCore on the same process.
- **SDL3** is optional. Prefer existing UIKit/GameController/Metal and audio services where they already satisfy the guest-service contracts. SDL3 must not create a parallel input, audio or display stack.
All snapshots are deliberately excluded from `project.yml` and application link settings. Vendoring is not integration. Keep backend capability flags disabled until an Apple ARM64 build, adapter implementation, tests, packaging/licence audit and physical-device acceptance pass.
- QEMU/UTM remains its separate full-system subsystem and existing pinned source/build workflow; do not duplicate it with a second QEMU source tree.
- The clean upstream FEXCore source is now vendored separately from the Madeira-modified private build. Its FEXCore root licence is MIT; SoftFloat-3e carries BSD-3-Clause source headers, Cephes carries its BSD permission notice, fmt/unordered_dense are MIT and xxHash is BSD-2-Clause. The exact clean upstream source filter omits the Madeira fork's GPL-3.0-affected changes and optional Vulkan/DRM/test submodules. The clean FEXCore file-level audit is complete: MIT core, BSD-3-Clause SoftFloat, and a custom BSD Cephes permission recorded as LicenseRef-Cephes-BSD. Optional Zydis/Zycore lookups remain unbundled and unpinned; keep FEXCore build disabled until separately audited. A dedicated iOS CMake/host-adaptation build remains pending. The old c306f03 Madeira archive remains private and excluded.
- Wine and selected Proton components remain later work after the Darwin-hosted Linux dynamic runtime and Wine process/wineserver lifecycle are implemented.
- DXVK/VKD3D-Proton remain later candidates; the current Vulkan-to-Metal route is not cleared because MoltenVK is Apache-2.0 under the present GPL-2.0-only application policy.

## Explicit exclusions

No Akatsubaki Plus source, binaries, patches or package payloads are included. In particular, this vendor set excludes GPL-3.0-affected Madeira FEXCore modifications, a32rt, MoltenVK, Apache-2.0 Vulkan components, DroidDeck/iDeck GPL-3 additions, StikDebug AGPL-3, StikJIT MPL-2, proprietary Steam components and commercial game files. The clean upstream FEXCore source snapshot is a separate MIT-baseline import with its own retained BSD notices. SDL3's HIDAPI directory includes a GPL-3.0 alternative licence text; only its BSD-style or original compatible licence option may be selected for Emu use. That directory remains unbuilt and unlinked pending file-level review.

## Reproducibility

The source-of-truth is `third_party/upstream/manifest.json`. The workflow is `.github/workflows/vendor-upstream-sources.yml`; run it from GitHub Actions after reviewing any manifest change. It writes only the declared vendor paths and lock record, then makes a normal fast-forward push to the existing `main` branch. If another commit advances `main` during the job, the push is rejected rather than force-updating the branch.

A vendor lock records the Git commit, source URL, selected root licence identifier, licence-file path, explicit exceptions, file-level audit status and checked-in inventory path, Git archive SHA-256, file count and total source bytes. A root licence allowlist never substitutes for the per-file/dependency admission gate. The original upstream source trees and their licence notices remain unmodified apart from the separate lock metadata stored alongside them.

## Next admission gates

1. Audit every file, generated source and bundled dependency in each snapshot; a root licence is not a complete dependency-closure audit.
2. Add Apple-target compile probes without adding the vendored trees to the app target.
3. Implement or adapt one backend at a time through existing Kenran Butō interfaces.
4. Add interpreter/backend differential tests and lifecycle/fault tests.
5. Keep unproven backends unavailable in the capability registry.
6. Verify a physical iPad guest workload before advertising operational support.
