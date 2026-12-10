# Third-party notices

This document distinguishes upstream code used in the build from projects consulted only as references. Copyright and licence terms for third-party material remain unchanged. Akatsubaki Emu does not relicense upstream code.

## GPL-2.0-only-compatible candidates — not yet integrated

The following projects have licence families that can be compatible with the current GPL-2.0-only application **subject to exact source and dependency review**. This is a planning inventory, not a record that code has been copied, linked or shipped. The detailed conditions are maintained in [docs/GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md](docs/GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md).

| Project | Stated upstream licence | Intended role | Current boundary |
|---|---|---|---|
| [Box64](https://github.com/ptitSeb/box64) | MIT | Alternative x86-64 Linux userspace translator | Source snapshot vendored at `third_party/upstream/box64` (commit `3c3aa710ae1513dfb5fe51ab00b572cf26c10834`); not linked, enabled or packaged as a runtime |
| [Clean upstream FEXCore](https://github.com/FEX-Emu/FEX) | MIT upstream baseline, with separately licensed support components | Primary x86-64 → ARM64 translator candidate | Clean upstream commit `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1` and required MIT/BSD support sources are vendored under `third_party/upstream/fexcore-src`; source-only, not linked. The separate Madeira-modified GPL-3.0-or-later archive remains private and unlinked |
| [QEMU](https://github.com/qemu/qemu) | GPL version 2 for the emulator as a whole; per-file licences vary | Full-system emulator / TCG-TCI | Candidate only after exact GPLv2-compatible linked-object closure and UTM-origin input review; owner-confirmed QEMU/UTM issue resolution is recorded separately |
| [DXVK](https://github.com/doitsujin/dxvk) | zlib/libpng | D3D8/9/10/11 → Vulkan | Its own licence is compatible; the current MoltenVK Apache-2.0 Vulkan-to-Metal route is not cleared for this GPL-2.0-only combined app |
| [VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton) | LGPL-2.1-or-later | D3D12 → Vulkan | Candidate subject to LGPL source/relinking obligations, dependency audit and Vulkan feature probes |
| [SDL2 / SDL3](https://github.com/libsdl-org/SDL) | zlib | Optional input/audio backend | SDL3 source snapshot vendored at `third_party/upstream/SDL3` (commit `cac867d3352bfccf55b714d82ef501fc39309ab1`); SDL2 not vendored; neither is linked or enabled |
| [ANGLE](https://github.com/google/angle) | BSD-3-Clause for project code | OpenGL ES → Metal | Only a curated BSD-compatible closure; optional Apache-2.0 and other third-party components must be excluded or separately cleared |
| [virglrenderer](https://gitlab.freedesktop.org/virgl/virglrenderer) | MIT | QEMU VirGL virtual 3D GPU | Candidate only; Mesa-derived files and EGL/GLES/libepoxy/other dependencies need review; not a Metal backend |

Do not add these external, unvendored candidates to .reuse/dep5 as if their source files were already present. Add per-file REUSE records only if files are actually copied into the repository; retain binary dependency/source provenance and release notices separately.

## QEMU — GPL version 2 with file-level licensing

- Upstream: https://github.com/utmapp/qemu
- Pinned source selected by UTM 5.0.9: QEMU 10.0.12-utm, `https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz`
- QEMU's root `README` states that QEMU as a whole is released under GNU GPL version 2. Its `LICENSE` describes file-level notices, the GPL-2.0-or-later default for unannotated files, and restricted GPL-2.0-only contribution paths. TCG contains BSD/MIT and other separately licensed files. Do not treat the root statement as a substitute for the exact linked-source/object inventory.
- The build must preserve the complete corresponding QEMU source, all local patches, build instructions, file-level licences and dependency notices. The iOS runtime remains distribution-gated until the exact JIT/TCI link closure and bundled dependencies have been reviewed.

## UTM — Apache License 2.0

- Upstream: https://github.com/utmapp/UTM
- Pinned build input: UTM 5.0.9, commit `3d4b8d8cb1ce93a8b1a9610695c12487685f0c15`
- UTM's repository-level licence is Apache-2.0. This licence applies to UTM-authored material covered by that project licence; it does not relicense QEMU or UTM's separately licensed dependencies.
- The UTM iOS archives are intermediate build inputs. Akatsubaki extracts the QEMU runtime framework, required dependency frameworks and firmware/data; it does not bundle UTM's Swift UI wrapper.
- The app-side `iSteam/QEMUNativeBridge.c` has been replaced with an independently authored adapter based on the exported QEMU lifecycle ABI and Akatsubaki's own C interface. The replacement contains no UTM source and is classified GPL-2.0-only in `.reuse/dep5`. This statement is limited to that bridge file: UTM build scripts, patch inputs, submodules and linked dependencies retain their own licences and must be audited separately. A clean bridge does not itself establish compatibility of the final QEMU runtime or combined app.
- Copyright attribution for the referenced UTM source: Copyright © 2020–2022 osy and UTM contributors. Apache-2.0 text is included in `LICENSES/Apache-2.0.txt`.

## Reference projects and private evaluation builds — no source linked into the app

| Project | Copyright holders / maintainers | Upstream SPDX licence | Use in Akatsubaki Emu |
|---|---|---|---|
| [FEX-Emu / FEXCore](https://github.com/FEX-Emu/FEX) | FEX-Emu contributors (MIT upstream portions); Madeira contributors (GPL-3.0-or-later modifications) | MIT upstream baseline plus GPL-3.0-or-later Madeira changes inside the pinned FEXCore subtree | Private iOS ARM64 static-library build pinned to `c306f03fb5b5fdc82844b6884ed6c63db2de9ce3`; archives contain GPL-3.0-or-later-affected core objects (`Core.cpp.o`, `CPUBackend.cpp.o`, `Arm64Emitter.cpp.o`, `Allocator.cpp.o`, `AllocatorHooks.cpp.o`). Not linked into the app or shipped. Private engineering/research only; see `docs/FEXCORE_IOS_FORK_BUILD.md`. |
| [Clean upstream FEXCore source bundle](https://github.com/FEX-Emu/FEX) | FEX-Emu contributors; fmt, xxHash and unordered_dense contributors; Berkeley SoftFloat and Cephes authors | MIT FEXCore plus BSD-3-Clause SoftFloat, BSD Cephes, MIT fmt/unordered_dense and BSD-2-Clause xxHash | Clean upstream commit `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1` and pinned dependency sources vendored under `third_party/upstream/fexcore-src`. Source-only; per-file audit, Apple adaptation and integration remain pending. Not the Madeira GPL-3.0-affected private build. |
| [Box64](https://github.com/ptitSeb/box64) | ptitSeb and Box64 contributors | MIT | Full source snapshot vendored at `third_party/upstream/box64`, commit `3c3aa710ae1513dfb5fe51ab00b572cf26c10834`; source-only, not linked or enabled. |
| [DroidDeck](https://github.com/Droid-Deck/DroidDeck) | DroidDeck contributors | GPL-3.0-only (see upstream LICENSE) | Feature and architecture reference only; zero upstream source copied. This GPLv3 project is not integrated into Akatsubaki. |
| [MeloNX](https://github.com/emuPlace/MeloNX) | MeloNX contributors | Refer to upstream repository | Conceptual/architectural reference only; zero source code copied or integrated. |
| [a32rt](https://github.com/zw3rk/a32rt) | zw3rk and contributors | Apache-2.0 | ARM32 candidate/reference only; no upstream source imported. |
| [SDL3](https://github.com/libsdl-org/SDL) | Sam Lantinga and SDL contributors | zlib | Full source snapshot vendored at `third_party/upstream/SDL3`, commit `cac867d3352bfccf55b714d82ef501fc39309ab1`; source-only, not linked or enabled. |
| [Wine](https://github.com/wine-mirror/wine) | Wine contributors | LGPL family; check per-file | Windows compatibility research only; not integrated. |
| [Proton](https://github.com/ValveSoftware/Proton) | Valve and upstream component contributors | Mixed; check submodules and components | Game-runtime research only; not integrated. |

## Vendored source snapshots — not linked or enabled

The following exact upstream trees are stored in this repository for reproducible engineering and later isolated integration. Their presence does not make them operational backends or approve their complete transitive dependency closures for distribution.

- **Box64:** MIT, upstream `ptitSeb/box64`, commit `3c3aa710ae1513dfb5fe51ab00b572cf26c10834`, path `third_party/upstream/box64`. Linux process/syscall assumptions still require a Darwin/iOS host adapter; this remains an alternative backend, not a second engine for a process.
- **SDL3:** zlib, upstream `libsdl-org/SDL`, commit `cac867d3352bfccf55b714d82ef501fc39309ab1`, path `third_party/upstream/SDL3`.
- **Clean FEXCore:** MIT upstream baseline, upstream commit `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1`, path `third_party/upstream/fexcore-src`. The source filter retains FEXCore, CodeEmitter, FEXHeaderUtils, Data/CMake, SoftFloat-3e and Cephes; pinned fmt, xxHash and unordered_dense sources are placed at their expected `External/` paths. SoftFloat-3e carries BSD-3-Clause notices in its source/header files; Cephes retains its BSD permission notice. No GPL-3.0 Madeira-modified source is included in this clean snapshot. The bundle is source-only and the full per-file/dependency audit remains pending. SDL subdirectory notices such as HIDAPI and test licences remain in the source tree; only separately audited files may later be linked. HIDAPI explicitly offers GPL-3.0, BSD-style and original licence options; the Emu must select a GPL-2-compatible BSD/original option only. The GPL-3.0 licence text is retained as an upstream option notice, not selected for the app. No SDL3 code is currently compiled or linked.
- Both snapshots are source-only. `project.yml` does not compile them, and runtime capability flags must remain unavailable until Apple-target builds, adapter work, tests and physical-device acceptance exist.
- The vendor workflow rejects unpinned revisions, incompatible licence families, submodules and unsafe archive members. It never downloads Plus-only material.

## FEXCore pinned iOS build — GPL-3.0-or-later affected; private only

- Pinned repository and source revision: [FEX-Emu/FEX](https://github.com/FEX-Emu/FEX), commit `c306f03fb5b5fdc82844b6884ed6c63db2de9ce3`. The upstream FEX/FEXCore baseline remains MIT for upstream portions.
- The pinned tree contains **GPL-3.0-or-later modifications inside the pinned FEXCore subtree**, authored by Madeira after 2026-08-28. Mixed files containing those contributions must be distributed under GPL-3.0-or-later-compatible terms; the MIT grant for upstream portions does not override those modifications. See the pinned `LICENSE-MADEIRA.md`, `CONTRIBUTING.md` and the source-level inventory in `docs/FEXCORE_IOS_FORK_BUILD.md`.
- The affected private archives contain core object members including `Core.cpp.o`, `CPUBackend.cpp.o`, `Arm64Emitter.cpp.o`, `Allocator.cpp.o` and `AllocatorHooks.cpp.o`. This is not an MIT-only FEXCore build.
- The Madeira Converter Exception is an additional permission for specified GPLv3-covered material; it does not make these contributions compatible with the app's current GPL-2.0-only licence.
- **PRIVATE ENGINEERING/RESEARCH ARTIFACT ONLY. DO NOT LINK OR SHIP IN APP.** The static archives are not integrated into Akatsubaki. Reconsider only after explicit GPL-2.0-compatible permissions for all affected contributions, or a clean MIT-only baseline with independently implemented iOS adaptations under compatible terms.


## Display-pacing reference — no source copied

- [PoomSmart/CAHighFPS](https://github.com/PoomSmart/CAHighFPS) — MIT; reference implementation for CoreAnimation display-link frame-rate selection and Metal drawable/presentation pacing. Akatsubaki adapts the relevant concepts through its existing public-API FramePacer and MetalGPUBackend owners. No CAHighFPS source, binary, Theos package or substrate hook is copied, linked or shipped. If source is copied in a future change, retain the upstream MIT copyright and permission notice and add exact per-file provenance/REUSE metadata. See docs/CAHIGHFPS_DISPLAY_PACING_INTEGRATION.md.

## JIT activation references — external tools, no implementation source copied

- [StikDebug](https://github.com/StikDebug/StikDebug) — AGPL-3.0-only upstream tool; copyright held by StikDebug contributors; external and not bundled. No StikDebug implementation source is copied into Akatsubaki Emu.
- [StikJIT](https://github.com/StikDebug/StikJIT) — MPL-2.0 upstream framework/tool; copyright held by StikJIT contributors; external and not bundled. No StikJIT implementation source is copied into Akatsubaki Emu.
- LocalDevVPN is an external VPN/helper integration; it is not bundled and no upstream implementation source is copied.
- The repository's `iSteam/universal.js` is a one-line integration pointer. The actual developer-provided upstream script is external and is not included in the app.
- `JITCoordinator.swift`, `JIT26Protocol.c/.h` and `LocalDevVPNCallback.swift` are Akatsubaki-authored integration glue, not copied StikDebug or StikJIT implementation code.

Preserve each external project's own notices and terms if its software is separately redistributed.

## GPLv2 Section 3 — corresponding source availability and written offer

Every distribution of GPL-2.0-only object code or executables must comply with GPLv2 Section 3. Akatsubaki's preferred release path is Section 3(a): provide complete, machine-readable corresponding source for the exact distributed binary, including the patched upstream source trees, all modifications, patch/build scripts, configuration, interface definitions and applicable copyright/licence notices.

- **Canonical source repository:** https://github.com/Akatsubaki-Emu/Akatsubaki-Emu
- **Release source archives:** https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases
- **Patched QEMU source archive:** `qemu-10.0.12-utm-patched-source.tar.gz`, generated by [`scripts/package-qemu-corresponding-source.sh`](scripts/package-qemu-corresponding-source.sh). It contains the post-patch iOS ARM64 JIT and standard-TCI source trees, Akatsubaki patchers, the pinned UTM patch inputs, `SOURCE-README.md` and a SHA-256 source manifest.
- **Release verification:** The release workflow is configured to attach the source archive, README and manifest to the release and verify that the archive and metadata are byte-identical to the copies embedded in the QEMU-enabled IPA. The release workflow also checks asset hashes before publication.
- **No source, no distribution:** Do not distribute a patched QEMU binary unless its exact corresponding source archive and manifest are supplied with that binary distribution, or the distributor has provided a compliant Section 3(b) written offer.
- **Section 3(b) written offer:** A distributor choosing the written-offer alternative must provide an offer valid for at least three years, extended to any third party, to supply the complete corresponding source under GPL terms for no more than the physical cost of source distribution. The release-specific offer and fulfilment contact must accompany that binary distribution. This general repository notice is not itself a substitute for the distributor's required written offer.

The source packaging workflow is configured but has not yet generated a verified release archive in this validation run. A source archive does not by itself resolve the remaining UTM-origin build/patch inputs, exact dependency/link closure or combined-work review.

## Project licence and brand assets

Project-authored software, build/test code, CI workflows, project configuration and documentation are GPL-2.0-only except where `.reuse/dep5` records third-party or reserved-brand terms. The native bridge is project-authored GPL-2.0-only; the QEMU runtime remains distribution-gated pending qualified review of its complete source, linked dependencies, UTM-origin inputs and combined-work status.

The “Akatsubaki Emu” name, logos, icons, screenshots and artwork in `Icons/` and `screenshots/` are reserved and licensed under `LicenseRef-AllRightsReserved`, not under the GPL. The project name and artwork may not be used to identify or promote modified forks without separate written permission.
