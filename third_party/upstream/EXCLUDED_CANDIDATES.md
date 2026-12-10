# Excluded and Not-Yet-Admitted Upstream Candidates

**Edition:** Akatsubaki Emu  
**Host licence:** GPL-2.0-only  
**Policy:** This register is separate from the immutable vendor lock. It records projects or components that must not enter the GPL-2.0-only host unless a later, exact-revision review explicitly admits a compatible source closure. No source, patch, generated file, binary or submodule listed as excluded below is imported by this register.

A repository's top-level licence is never sufficient evidence for admission. The audit unit is the exact file and its complete build/link/runtime dependency closure.

## Explicit exclusions

| Project / component | Upstream | Exclusion boundary | Reason |
|---|---|---|---|
| UTM Swift UI | https://github.com/utmapp/UTM | Apache-2.0 Swift UI and related incompatible UI files | Explicitly excluded from the GPL-2.0-only host. QEMU/full-system work remains a separate subsystem; this does not remove the existing QEMU/UTM licensing resolution. |
| LLVM Apache components | https://github.com/llvm/llvm-project | Files/components licensed under plain Apache-2.0 without an applicable compatible exception | Do not import plain Apache-2.0 components. An LLVM exception is not inferred for unrelated files or dependencies. |
| a32rt | Upstream URL not recorded in this register | Entire project | Explicitly excluded by owner instruction; do not fetch or vendor it. |
| OpenXR SDK | https://github.com/KhronosGroup/OpenXR-SDK | Apache-2.0 SDK components | Explicitly excluded. |
| MoltenVK | https://github.com/KhronosGroup/MoltenVK | Apache-2.0 components | Explicitly excluded; do not use it as a DXVK/VKD3D Vulkan-on-Metal dependency in this edition. |
| SPIRV-Cross | https://github.com/KhronosGroup/SPIRV-Cross | Apache-2.0 components | Explicitly excluded. |
| Sunshine | https://github.com/LizardByte/Sunshine | GPL-3.0-or-later project code | Incompatible with this GPL-2.0-only host. |
| DroidDeck additions | https://github.com/Droid-Deck/DroidDeck | GPL-3.0-or-later project-authored additions and derived additions | Keep out of the Emu host; do not relicense. |
| iDeck additions | https://github.com/kuscholar/iDeck | GPL-3.0-or-later project-authored additions except any separately documented, valid exception | Keep out of the Emu host; do not infer an exception for the whole repository. |
| Proton incompatible components | https://github.com/ValveSoftware/Proton | Any component, patch, submodule, generated source or dependency whose exact terms are incompatible with GPL-2.0-only | Proton is mixed-licence; no blanket repository import or licence approval. |

The following licence families are rejected for the GPL-2.0-only host unless a qualified, file-specific exception or separate permission is documented: GPL-3.0-only, GPL-3.0-or-later, AGPL-3.0-family and plain Apache-2.0-only. Do not silently relicense, strip notices, or move an excluded payload behind a plugin/dynamic-loading boundary to bypass this rule.

## Requested projects not yet admitted

These projects were requested for vendoring, but are **not imported by this change**. Their source pins and archive hashes must be recorded only after exact upstream revisions and the complete source/dependency closure have been audited.

| Project | Candidate licence family / review direction | Admission gate |
|---|---|---|
| QEMU | GPL-2.0-compatible files only; repository is mixed at file level | .gitmodules declares firmware/test submodules including SeaBIOS, SLOF, iPXE, OpenBIOS, U-Boot, EDK II and OpenSBI. Inventory exact files, patches, generated inputs, submodule pins, configure profile and linked objects. Preserve the existing QEMU subsystem; do not duplicate its tree. |
| Wine | LGPL-2.1-or-later is potentially compatible with GPL-2.0 when obligations are met | Root LICENSE selects LGPL-2.1-or-later, but libs/ contains separately licensed Capstone, compiler-rt, FAudio, FFmpeg, FluidSynth, ICU, JPEG/JXR, LCMS2, LDAP, mpg123, PNG, SymCrypt, libunwind, VKD3D, libxml2, libxslt and zlib. Audit each library and preserve LGPL source/relink obligations. |
| DXVK | zlib/libpng project licence is a candidate | .gitmodules declares DirectX headers, Vulkan-Headers, SPIRV-Headers, libdisplay-info and dxbc-spirv. Pin/audit each; SPIRV-Headers is distinct from excluded SPIRV-Cross. Its Vulkan backend must be evaluated separately; MoltenVK is excluded. |
| Capstone | BSD-family candidate | Primary LICENSES/LICENSE.TXT is permissive; tree also contains an Apache-2.0 VB6 binding licence and separate LLVM/University of Illinois licence text. Exclude the VB6 binding and audit every selected source/header/generated file. |
| Zydis | MIT candidate | .gitmodules points dependencies/zycore to zyantific/zycore-c; generated decoder/encoder tables and enum files need provenance review. Pin the matching Zycore gitlink. |
| Zycore | MIT candidate | Verify exact revision and all file-level notices; audit together with the selected Zydis revision. |
| virglrenderer | MIT candidate | Audit Mesa-derived files and EGL/GLES/GL/Vulkan, libepoxy, libdrm and other linked dependencies. |
| libslirp | BSD-3-Clause candidate | Verify exact revision, file notices, submodules and host socket/event-loop dependencies. |
| zstd | Selectable BSD OR GPLv2; select BSD | Upstream README documents BSD OR GPLv2; LICENSE is BSD and COPYING is GPLv2. Select BSD explicitly, retain both texts as provenance, then audit every included file and generated source. |
| ANGLE | BSD-3-Clause project core is a candidate | .gitmodules includes Chromium build/test trees and optional LLVM, Mesa, Dawn and other third-party dependencies. Admit only an individually inventoried compatible closure; exclude Apache-2.0 and other incompatible components. |

## Already vendored, but not cleared for integration

The following exact-pinned snapshots already exist under `third_party/upstream/`: Box64, clean upstream FEXCore, SDL3, fmt, xxHash and unordered_dense. Their commit pins, archive SHA-256 hashes, file counts and sizes are in `manifest.json` and `LOCK.json`.

Their presence is **source-vendored-only**, not a finding that every file or transitive dependency has passed the required per-file audit. In particular:

- FEXCore must remain the clean MIT upstream baseline; exclude the Madeira GPL-3.0-affected fork changes. Preserve the BSD/Cephes/SoftFloat and other embedded notices.
- SDL3's optional GPL-3.0 HIDAPI licence text/backend is not selected; inspect the actual selected platform/backend closure.
- Box64 and all other imported trees still require per-file and dependency-closure review before build/link enablement.
- fmt, xxHash and unordered_dense retain their independent upstream pins and notices; do not replace them with unpinned copies nested inside another project.

## Mandatory admission record

Before any new source is imported, add a manifest entry containing the canonical upstream URL, immutable 40-character commit, exact root licence file, target path, source filter (if any), pinned submodule/dependency revisions and an explicit audit record. The audit record must identify:

1. Every included source, header, script, patch, generated file and data file, with its applicable SPDX identifier or documented licence evidence.
2. Every bundled dependency, submodule, vendored copy, build tool and generated-code input that contributes to the selected build/link closure.
3. The exact exclusions and why they are outside the imported source filter or disabled build profile.
4. Required copyright, licence, attribution, NOTICE and corresponding-source/relink materials.
5. The exact source archive SHA-256, file count and byte count, independently checked after safe extraction.
6. The build/link target and tests proving that excluded components cannot be compiled, linked, enabled or packaged.

Unknown, missing, ambiguous or incompatible licence evidence fails closed. Keep all admitted snapshots disabled and source-only until the audit and integration gates pass. CPU translation, OS compatibility, graphics translation, input, and QEMU full-system emulation remain separate architectural subsystems.
