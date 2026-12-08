# GPL-2.0-only-compatible upstream component shortlist

**Purpose:** identify upstream projects whose stated licence families can be considered for a combined Akatsubaki Emu distribution under the current **GPL-2.0-only** project licence.

**Status:** candidate evaluation only. None of the projects in this table is thereby approved, integrated, linked, packaged or verified on iOS. A permissive top-level licence is not a substitute for a pinned-revision, file-level and transitive-dependency audit. This document is an engineering screening record, not legal advice.

## Candidate matrix

| Upstream project | Stated upstream licence | Intended role | GPL-2.0-only screening result | Required conditions before admission |
|---|---|---|---|---|
| [Box64](https://github.com/ptitSeb/box64) | MIT | Alternative x86-64 Linux userspace translator targeting ARM64 | Licence family is compatible | Use an unmodified upstream MIT-only revision or review every patch; audit all bundled libraries and generated files. Upstream targets Linux userlands and is **not** a drop-in Darwin/iOS runtime: syscall, memory, thread, signal, filesystem and executable-memory adapters remain required. Keep it as an alternative to FEXCore, never a second translator for the same process. |
| [FEXCore / FEX](https://github.com/FEX-Emu/FEX) | MIT upstream baseline | Primary candidate x86-64 → ARM64 translator | A clean MIT-only upstream baseline is compatible | Exclude the pinned Madeira GPL-3.0-or-later modifications completely. Build from an exact clean upstream commit and recursively pinned dependencies; implement iOS 16 KiB-page/W^X adaptations independently under GPL-2.0-only-compatible terms. Audit every FEXCore source file, submodule, generated file and linked dependency. The current pinned c306f03 artifact remains GPL-3.0-or-later-affected and **must not be linked or shipped**. |
| [QEMU](https://github.com/qemu/qemu) | QEMU emulator as a whole: GPL version 2; per-file licences vary | Separate full-system x86-64/ARM64 emulator, including TCG/TCI | Potentially compatible only with a clean GPL-2.0-compatible linked closure | Inventory every linked source/object and its SPDX/licence; keep GPL-2.0-or-later and compatible permissive files within a GPLv2-compatible closure. Exclude Apache-2.0 UTM-authored files from the linked binary and audit the resulting patched QEMU sources and build provenance. Do not infer the closure from QEMU's root licence or from selecting TCI. Preserve exact corresponding source and GPLv2 Section 3 materials. The 2026-12-02 owner-confirmed QEMU/UTM issue resolution remains in force; this shortlist does not reopen it or prove a fresh release audit. |
| [DXVK](https://github.com/doitsujin/dxvk) | zlib/libpng | Direct3D 8/9/10/11 → Vulkan | DXVK's stated licence is compatible | Audit its exact revision, subprojects, shader/compiler dependencies, generated files and Vulkan headers. DXVK does not provide Vulkan-on-Metal. The existing MoltenVK candidate is Apache-2.0 and is not compatible with the current GPL-2.0-only combined work; therefore the full DXVK → MoltenVK route remains **distribution-blocked** unless a compatible backend or explicit permission is established. |
| [VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton) | LGPL-2.1-or-later | Direct3D 12 → Vulkan | Compatible with GPLv2 when LGPL conditions are met | Preserve LGPL notices and source; if statically linked, satisfy LGPL relinkability/object-file requirements and provide the complete corresponding library source and modifications. Audit submodules and dependencies. The Vulkan driver must expose every required feature on the actual iPad; this is a later, conditional path. |
| [SDL2](https://github.com/libsdl-org/SDL) / [SDL3](https://github.com/libsdl-org/SDL) | zlib | Optional gamepad, keyboard, mouse, controller and audio abstraction | Licence family is compatible | Select one API version per integration; audit enabled platform backends and optional third-party libraries. Prefer existing native iOS input/audio providers where they already meet the contract; SDL is not mandatory and does not replace guest ABI or graphics translation. |
| [ANGLE](https://github.com/google/angle) | BSD-3-Clause for ANGLE project code; third-party components retain their own licences | OpenGL ES → Metal translation candidate | Core BSD-3-Clause files are compatible | Admit only a source/build closure that excludes optional Apache-2.0 and any other incompatible third-party components. Inspect third_party/, GN args, generated sources, shader tools and every linked object; do not classify the entire checkout as BSD-3-Clause from the root LICENSE alone. |
| [virglrenderer](https://gitlab.freedesktop.org/virgl/virglrenderer) | MIT | Virtual 3D GPU rendering for QEMU guests (VirGL) | Licence family is compatible | Audit Mesa-derived file notices and all EGL/GLES/GL/Vulkan, libepoxy, libdrm and other dependencies. It is a guest virtual-GPU renderer, not a Metal backend; prove the required host graphics API and iOS build path before selection. |

## Architecture and ordering

1. Keep the P0 physical-device first-playable milestone ahead of this expansion.
2. For x86-64 Linux userspace, keep FEXCore as the primary translator candidate and Box64 as the alternative. Only one translator may own a process/instruction stream.
3. Implement the Darwin-hosted minimum x86-64 Linux user-mode ABI in existing Kenran Butō owners; neither Box64 nor FEXCore supplies a complete Linux kernel or Wine runtime.
4. Keep QEMU full-system TCI/TCG separate from the user-mode FEXCore/Box64 route.
5. Add Wine only after a dynamically linked Linux console workload works. Add selected Proton components after Wine console applications and wineserver/prefix lifecycle work.
6. Add DXVK/VKD3D-Proton only after the Vulkan-to-Metal licence and feature gates pass. ANGLE and virglrenderer are independent candidates, not assumed drop-in substitutes.

## Mandatory admission checklist

- Pin immutable upstream commit/tag, submodules and every fetched/generated source input; record SHA-256 hashes.
- Read root and per-file licences, copyright notices, exceptions, patents, third_party/, submodule manifests and generated-code provenance.
- Produce a machine-readable dependency inventory/SBOM mapping source files to object files and final binaries; retain the linker map and symbol/object provenance.
- Review every local patch and fork delta. A patch author's licence does not automatically relicense the upstream file it modifies, and an MIT root licence does not erase later GPL-3.0 contributions.
- Reject GPL-3.0-or-later, Apache-2.0 or other incompatible material from a GPL-2.0-only combined work unless an independently reviewed permission or licensing change covers the exact material.
- Keep THIRD_PARTY_NOTICES.md current with upstream, revision, copyright, licence, role, modifications and distribution/source locations.
- Add .reuse/dep5 entries only for third-party files actually copied or vendored into this repository; do not fabricate file-level REUSE records for an external dependency that is not present in the tree. Preserve upstream SPDX headers and licence texts.
- Package the exact corresponding source, build scripts, patches and licence materials required by GPLv2 Section 3 and any LGPL obligations.
- Build for the actual iOS ARM64 target, inspect the final linked binary/package, run subsystem conformance tests and keep the backend disabled until end-to-end device acceptance passes.

## Current hard blockers and non-claims

- The current pinned FEXCore archive is GPL-3.0-or-later-affected; it is not the clean MIT-only option described above.
- MoltenVK is Apache-2.0. Its current planned use with DXVK/VKD3D-Proton is not cleared for the GPL-2.0-only combined app.
- QEMU's top-level GPLv2 statement is not a substitute for a source-to-object-to-binary licence inventory; the UTM owner-confirmed resolution is separate from current artifact/build verification.
- SDL, ANGLE, virglrenderer, DXVK, VKD3D-Proton, Box64 and clean FEXCore are not integrated as working iOS backends by this planning document.
- No DirectX game, Wine/Proton application or physical iPad Windows/Linux guest execution is established by this shortlist.

## Primary licence references

- [Box64 MIT licence](https://github.com/ptitSeb/box64/blob/main/LICENSE)
- [FEX upstream MIT licence](https://github.com/FEX-Emu/FEX/blob/main/LICENSE)
- [QEMU licence and per-file policy](https://github.com/qemu/qemu/blob/master/LICENSE)
- [DXVK zlib/libpng licence](https://github.com/doitsujin/dxvk/blob/master/LICENSE)
- [VKD3D-Proton LGPL-2.1-or-later terms](https://github.com/HansKristian-Work/vkd3d-proton/blob/master/COPYING)
- [SDL licence](https://www.libsdl.org/license.php)
- [ANGLE licence](https://github.com/google/angle/blob/main/LICENSE)
- [virglrenderer MIT notice](https://android.googlesource.com/platform/external/virglrenderer/+/master/NOTICE)
