# Vendored upstream sources

**Edition:** Akatsubaki Emu only  
**Application licence:** GPL-2.0-only  
**Policy:** immutable upstream snapshots; preserve original licences; never import Plus-only material. Root-level licence screening is not a substitute for per-file review.

## Current vendored set

| Component | Upstream | Pinned commit | Licence screening | Repository path | Runtime state |
|---|---|---|---|---|---|
| Box64 | [ptitSeb/box64](https://github.com/ptitSeb/box64) | `3c3aa710ae1513dfb5fe51ab00b572cf26c10834` | MIT | `third_party/upstream/box64` | Source-only; not built, linked or enabled |
| SDL3 | [libsdl-org/SDL](https://github.com/libsdl-org/SDL) | `cac867d3352bfccf55b714d82ef501fc39309ab1` | zlib root; optional HIDAPI BSD/original choice | `third_party/upstream/SDL3` | Source-only; not built, linked or enabled |
| Clean FEXCore | [FEX-Emu/FEX](https://github.com/FEX-Emu/FEX) | `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1` | MIT root; BSD/SoftFloat/Cephes and dependency notices retained | `third_party/upstream/fexcore-src` | Source-only; not built, linked or enabled |
| fmt | [fmtlib/fmt](https://github.com/fmtlib/fmt) | `c07e2aa4b130b4fd359a1c6455a5201b17af01fa` | MIT | `third_party/upstream/fexcore-src/External/fmt` | Pinned FEXCore dependency |
| xxHash | [Cyan4973/xxHash](https://github.com/Cyan4973/xxHash) | `e626a72bc2321cd320e953a0ccf1584cad60f363` | BSD-2-Clause | `third_party/upstream/fexcore-src/External/xxhash` | Pinned FEXCore dependency |
| unordered_dense | [martinus/unordered_dense](https://github.com/martinus/unordered_dense) | `3234af2c03549bc85656bfd3a86993bf1cd8aef1` | MIT | `third_party/upstream/fexcore-src/External/unordered_dense` | Pinned FEXCore dependency |

The vendor workflow downloads exact commits, verifies the checked-out SHA and required root licence file, rejects submodules and unsafe archive entries, preserves upstream licence files and subdirectory notices, and writes `third_party/upstream/LOCK.json` with archive hashes and file counts. Re-running the workflow is idempotent; it refuses to overwrite an unrecognised existing directory.

## Clean FEXCore source build

The clean upstream FEXCore bundle is exercised by a separate Apple ARM64 build probe. The wrapper in `cmake/fexcore-ios/CMakeLists.txt` creates the upstream targets from vendored source and pinned dependencies while disabling VIXL/Zydis disassemblers, profiling, rpmalloc and jemalloc paths. The workflow produces static libraries as a CI artifact only; it does not add them to the app target or claim that Linux userspace/runtime adapters work on iOS. See [Clean upstream FEXCore iOS build](CLEAN_FEXCORE_IOS_BUILD.md).

## Architecture and integration boundaries

- **Box64** is an alternative x86-64 Linux userspace translator. It is not a Darwin/iOS runtime. The existing Box64 bridge is not proof that the engine is linked or operational. Extend the existing Kenran Butō backend router and host adapters; do not create a second process dispatcher or run Box64 and FEXCore on the same process.
- **SDL3** is optional. Prefer existing UIKit/GameController/Metal and audio services where they already satisfy the guest-service contracts. SDL3 must not create a parallel input, audio or display stack.
All snapshots are deliberately excluded from `project.yml` and application link settings. Vendoring is not integration. Keep backend capability flags disabled until an Apple ARM64 build, adapter implementation, tests, packaging/licence audit and physical-device acceptance pass.
- QEMU/UTM remains its separate full-system subsystem and existing pinned source/build workflow; do not duplicate it with a second QEMU source tree.
- The clean upstream FEXCore source is now vendored separately from the Madeira-modified private build. Its FEXCore root licence is MIT; SoftFloat-3e carries BSD-3-Clause source headers, Cephes carries its BSD permission notice, fmt/unordered_dense are MIT and xxHash is BSD-2-Clause. The exact clean upstream source filter omits the Madeira fork's GPL-3.0-affected changes and optional Vulkan/DRM/test submodules. Complete file-level audit and a dedicated iOS CMake/host-adaptation build are still pending. The old c306f03 Madeira archive remains private and excluded.
- Wine and selected Proton components remain later work after the Darwin-hosted Linux dynamic runtime and Wine process/wineserver lifecycle are implemented.
- DXVK/VKD3D-Proton remain later candidates; the current Vulkan-to-Metal route is not cleared because MoltenVK is Apache-2.0 under the present GPL-2.0-only application policy.

## Explicit exclusions

No Akatsubaki Plus source, binaries, patches or package payloads are included. In particular, this vendor set excludes GPL-3.0-affected Madeira FEXCore modifications, a32rt, MoltenVK, Apache-2.0 Vulkan components, DroidDeck/iDeck GPL-3 additions, StikDebug AGPL-3, StikJIT MPL-2, proprietary Steam components and commercial game files. The clean upstream FEXCore source snapshot is a separate MIT-baseline import with its own retained BSD notices. SDL3's HIDAPI directory includes a GPL-3.0 alternative licence text; only its BSD-style or original compatible licence option may be selected for Emu use. That directory remains unbuilt and unlinked pending file-level review.

## Reproducibility

The source-of-truth is `third_party/upstream/manifest.json`. The workflow is `.github/workflows/vendor-upstream-sources.yml`; run it from GitHub Actions after reviewing any manifest change. It writes only the declared vendor paths and lock record, then makes a normal fast-forward push to the existing `main` branch. If another commit advances `main` during the job, the push is rejected rather than force-updating the branch.

A vendor lock records the Git commit, source URL, root-level screened licence identifier, licence-file path, Git archive SHA-256, file count and total source bytes. It does not assert that every file or transitive dependency has passed the GPL-2.0-only admission audit. The original upstream source trees and their licence notices remain unmodified apart from the separate lock metadata stored alongside them.

## Next admission gates

1. Audit every file, generated source and bundled dependency in each snapshot; a root licence is not a complete dependency-closure audit.
2. Add Apple-target compile probes without adding the vendored trees to the app target.
3. Implement or adapt one backend at a time through existing Kenran Butō interfaces.
4. Add interpreter/backend differential tests and lifecycle/fault tests.
5. Keep unproven backends unavailable in the capability registry.
6. Verify a physical iPad guest workload before advertising operational support.
