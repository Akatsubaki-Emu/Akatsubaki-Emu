# GPL-2.0-only-compatible upstream component shortlist

**Purpose:** identify upstream projects whose stated licence families can be considered for a combined Akatsubaki Emu distribution under the current **GPL-2.0-only** project licence.

**Status:** candidate evaluation only. None of the projects in this table is thereby approved, integrated, linked, packaged or verified on iOS. A permissive top-level licence is not a substitute for a pinned-revision, file-level and transitive-dependency audit. This document is an engineering screening record, not legal advice.

## Current source-vendored set

| Project | Exact upstream revision | Source location | Licence screening | Runtime status |
|---|---|---|---|---|
| Box64 | `3c3aa710ae1513dfb5fe51ab00b572cf26c10834` | `third_party/upstream/box64` | MIT root licence confirmed; per-file/dependency audit pending | Source-only; not built, linked or enabled |
| Clean FEXCore | `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1` | `third_party/upstream/fexcore-src` | MIT upstream root; SoftFloat BSD-3-Clause, Cephes BSD, fmt/unordered_dense MIT, xxHash BSD-2-Clause; per-file audit pending | Source-only; not built, linked or enabled |
| fmt | `c07e2aa4b130b4fd359a1c6455a5201b17af01fa` | `third_party/upstream/fexcore-src/External/fmt` | MIT root licence | Source-only; FEXCore dependency |
| xxHash | `e626a72bc2321cd320e953a0ccf1584cad60f363` | `third_party/upstream/fexcore-src/External/xxhash` | BSD-2-Clause root licence | Source-only; FEXCore dependency |
| unordered_dense | `3234af2c03549bc85656bfd3a86993bf1cd8aef1` | `third_party/upstream/fexcore-src/External/unordered_dense` | MIT root licence | Source-only; FEXCore dependency |
| SDL3 | `cac867d3352bfccf55b714d82ef501fc39309ab1` | `third_party/upstream/SDL3` | zlib root licence confirmed; retain BSD/original HIDAPI option only; per-file/dependency audit pending | Source-only; not built, linked or enabled |

These are the first Emu-only source imports, not proof of a working backend. FEXCore is a filtered clean upstream source set with only the submodules required for the static core; optional VIXL/Zydis disassemblers, Vulkan/DRM headers, Linux test binaries, jemalloc and rpmalloc are not imported. The FEXCore CMake target still requires a dedicated iOS wrapper/adaptation and is not yet built. The intake allowlist screens root licence families only. SDL3 carries additional file-level notices, including an optional GPL-3.0 HIDAPI licence text; that option is not selected. No GPL-3.0-or-later, Apache-2.0, AGPL or MPL code may be compiled, linked, enabled or shipped in the Emu. Complete per-file and dependency-closure audits remain mandatory.

## Candidate matrix

| Upstream project | Stated upstream licence | Intended role | GPL-2.0-only screening result | Required conditions before admission |
|---|---|---|---|---|
| [Box64](https://github.com/ptitSeb/box64) | MIT | Alternative x86-64 Linux userspace translator targeting ARM64 | Pinned source snapshot vendored; runtime integration not approved | Vendored commit `3c3aa710ae1513dfb5fe51ab00b572cf26c10834` at `third_party/upstream/box64`. Audit bundled files/headers and build closure before linking. Upstream targets Linux userlands and is **not** a drop-in Darwin/iOS runtime: syscall, memory, thread, signal, filesystem and executable-memory adapters remain required. Keep it as an alternative to FEXCore, never a second translator for the same process. |
| [FEXCore / FEX](https://github.com/FEX-Emu/FEX) | MIT upstream baseline; support dependencies retain their own terms | Primary candidate x86-64 → ARM64 translator | Clean upstream source bundle vendored; runtime integration not approved | Vendored clean upstream commit `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1` with pinned fmt, xxHash and unordered_dense submodules under `third_party/upstream/fexcore-src`. The filtered source set excludes the Madeira GPL-3.0-affected fork changes and unnecessary Vulkan/DRM/test submodules. Preserve SoftFloat-3e BSD-3-Clause and Cephes BSD notices. Per-file/dependency audit remains pending; iOS host, 16 KiB-page and W^X adaptations are still required. The separate private c306f03 artifact remains GPL-3.0-or-later-affected and **must not be linked or shipped**. |
| [QEMU](https://github.com/qemu/qemu) | QEMU emulator as a whole: GPL version 2; per-file licences vary | Separate full-system x86-64/ARM64 emulator, including TCG/TCI | Potentially compatible only with a clean GPL-2.0-compatible linked closure | Inventory every linked source/object and its SPDX/licence; keep GPL-2.0-or-later and compatible permissive files within a GPLv2-compatible closure. Exclude Apache-2.0 UTM-authored files from the linked binary and audit the resulting patched QEMU sources and build provenance. Do not infer the closure from QEMU's root licence or from selecting TCI. Preserve exact corresponding source and GPLv2 Section 3 materials. The 2026-12-02 owner-confirmed QEMU/UTM issue resolution remains in force; this shortlist does not reopen it or prove a fresh release audit. |
| [DXVK](https://github.com/doitsujin/dxvk) | zlib/libpng | Direct3D 8/9/10/11 → Vulkan | DXVK's stated licence is compatible | Audit its exact revision, subprojects, shader/compiler dependencies, generated files and Vulkan headers. DXVK does not provide Vulkan-on-Metal. The existing MoltenVK candidate is Apache-2.0 and is not compatible with the current GPL-2.0-only combined work; therefore the full DXVK → MoltenVK route remains **distribution-blocked** unless a compatible backend or explicit permission is established. |
| [VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton) | LGPL-2.1-or-later | Direct3D 12 → Vulkan | Compatible with GPLv2 when LGPL conditions are met | Preserve LGPL notices and source; if statically linked, satisfy LGPL relinkability/object-file requirements and provide the complete corresponding library source and modifications. Audit submodules and dependencies. The Vulkan driver must expose every required feature on the actual iPad; this is a later, conditional path. |
| [SDL2](https://github.com/libsdl-org/SDL) / [SDL3](https://github.com/libsdl-org/SDL) | zlib | Optional gamepad, keyboard, mouse, controller and audio abstraction | SDL3 source snapshot vendored; not linked | SDL3 commit `cac867d3352bfccf55b714d82ef501fc39309ab1` is vendored at `third_party/upstream/SDL3`; SDL2 is not included. Preserve `LICENSE.txt` and all subdirectory notices (including HIDAPI/test notices). Audit selected platform backends and optional third-party libraries before linking. Prefer existing native iOS providers where they already meet the contract. |
| [ANGLE](https://github.com/google/angle) | BSD-3-Clause for ANGLE project code; third-party components retain their own licences | OpenGL ES → Metal translation candidate | Core BSD-3-Clause files are compatible | Admit only a source/build closure that excludes optional Apache-2.0 and any other incompatible third-party components. Inspect third_party/, GN args, generated sources, shader tools and every linked object; do not classify the entire checkout as BSD-3-Clause from the root LICENSE alone. |
| [virglrenderer](https://gitlab.freedesktop.org/virgl/virglrenderer) | MIT | Virtual 3D GPU rendering for QEMU guests (VirGL) | Licence family is compatible | Audit Mesa-derived file notices and all EGL/GLES/GL/Vulkan, libepoxy, libdrm and other dependencies. It is a guest virtual-GPU renderer, not a Metal backend; prove the required host graphics API and iOS build path before selection. |

## Expanded compatible and conditional candidate inventory

The following projects were named in the wider integration review. They are included here so that the plan distinguishes licence-family compatibility from actual iOS suitability. **Candidate** does not mean approved, vendored, linked or functional. Each entry requires an immutable revision and source-to-binary dependency audit.

| Project / component | Stated licence family or status | Role | Decision for the GPL-2.0-only app |
|---|---|---|---|
| LLVM | Apache-2.0 WITH LLVM-exception | Offline AOT/code-generation toolchain; optional compiler infrastructure | Candidate where the exact LLVM exception applies to every linked LLVM component; keep plain Apache-2.0 dependencies out. Prefer offline AOT before considering JIT. |
| MIR | MIT | Lightweight compiler IR/JIT infrastructure | Candidate; verify exact revision, code-generation targets and executable-memory assumptions. |
| QBE | MIT | Small compiler backend | Candidate for offline AOT experiments; not a complete x86-64 translator by itself. |
| sljit | BSD-2-Clause | Portable code-generation backend | Candidate; iOS executable-memory and W^X constraints remain independent blockers. |
| AsmJit | zlib | Assembler/code-generation library | Candidate; runtime code execution must pass the iOS memory-policy gate. |
| Capstone | BSD-3-Clause | Instruction disassembly/decoding support | Candidate; avoid duplicating the existing decoder unless it materially improves correctness or tooling. |
| Keystone | GPL-2.0-only / commercial dual licence | Instruction assembly | Candidate under GPL-2.0-only terms; preserve the selected licence and audit enabled components. |
| blink | ISC | Lightweight executable/runtime research | Candidate for isolated evaluation; its host OS and ABI assumptions need a Darwin port. |
| libjit | LGPL-2.1 | JIT/compiler infrastructure | Conditional candidate; satisfy LGPL notices, source and relinking obligations. iOS executable-memory support is not implied. |
| lightrec | LGPL-2.1-family (verify exact revision) | Dynamic recompilation | Conditional candidate; confirm exact upstream SPDX and dependency closure before admission. |
| libdrc | MIT (verify exact repository/revision) | Dynamic recompilation support | Candidate after provenance/API verification; do not assume it is a general-purpose x86-64 translator. |
| Musashi | MIT | M68K CPU emulation | Candidate only for a future M68K guest target; unrelated to x86-64 execution. |
| TinyGL | MIT (verify fork) | Lightweight software OpenGL | Candidate for a limited software-rendering path; verify exact fork and API coverage. |
| Mesa Softpipe | Mixed Mesa per-file licensing; relevant files commonly MIT | CPU software rasterizer | Conditional candidate; select compatible files and disable optional LLVM JIT paths if a zero-JIT renderer is required. |
| Mesa LLVMpipe | Mixed Mesa per-file licensing; LLVM dependency | LLVM-accelerated software rasterizer | Conditional candidate; audit every Mesa file and LLVM dependency; JIT is not assumed usable on stock iOS. |
| Mesa Lavapipe | Mixed Mesa per-file licensing; LLVM dependency | Software Vulkan driver | Conditional research candidate; full dependency closure, JIT behavior and iOS Vulkan host support are major gates. |
| Mesa / Zink | Mixed per-file licensing | OpenGL-on-Vulkan driver | Conditional candidate; not a Vulkan-to-Metal implementation and requires a viable Vulkan host driver. |
| KosmicKrisp | Exact source files require audit; macOS Metal 4 implementation | Vulkan-on-Metal research | **Not an iOS backend candidate at present**; upstream implementation targets macOS Apple Silicon and does not establish iOS support. |
| libslirp | BSD-3-Clause | User-mode networking for emulated guests | Candidate; verify socket/event-loop integration and iOS networking constraints. |
| zstd | BSD-3-Clause or GPL-2.0 dual licensing (select BSD option) | Compression | Candidate when using and preserving the BSD-3-Clause licence path. |
| Wine upstream | LGPL-2.1-or-later (verify exact branch and files) | Win32/NT compatibility | Conditional candidate after Linux dynamic-loader, process, IPC and ABI foundations work; not a CPU translator. |
| Proton components | Mixed component-level licences and dependencies | Steam-focused Wine/runtime integration | Component-by-component only; no blanket licence approval. Add after Wine console workloads and service lifecycle work. |
| DXVK | zlib/libpng | D3D8–D3D11 to Vulkan | Candidate; requires a compatible Vulkan host backend. |
| VKD3D-Proton | LGPL-2.1-or-later | D3D12 to Vulkan | Candidate subject to LGPL obligations and a compatible Vulkan backend. |
| ANGLE compatible core | BSD-3-Clause project files; mixed third-party tree | OpenGL ES/EGL translation | Candidate only for a fully inventoried BSD-compatible source/build closure. |
| `[[clang::musttail]]` interpreter technique | Akatsubaki-authored implementation | Threaded interpreter dispatch | Not an external dependency; keep project-authored code under the app's licence. |
| Apple `csops` / `CS_DEBUGGED`, EAGL and other system APIs | Apple SDK/system APIs | Platform diagnostics and legacy graphics integration | Not third-party libraries. API availability, deprecation and entitlement behavior must be tested on target iOS versions. |
| `stikdebug://` handoff | Project URL-scheme integration; external app has its own licence | Optional developer JIT handoff | The URL handoff itself can be project-authored; do not copy or link an external StikJIT implementation without a separate licence review. |

| [D7VK](https://github.com/WinterSnowfall/d7vk) | zlib/libpng | Direct3D 7/6/5/3 → Vulkan for legacy Windows applications | Candidate for the GPL-2.0-only app | Licence family is compatible; audit exact fork, submodules and dependencies. It still requires a usable Vulkan host backend and does not solve Vulkan-on-Metal. |
| [DwarFS](https://github.com/mhx/dwarfs) read libraries | MIT for reader libraries; GPL-3.0 for writer/rewrite libraries | Read-only compressed guest/rootfs image access | Reader-only code is a candidate; writer code is not for the base app | Select only MIT reader libraries and audit their dependency closure. Do not link GPL-3.0 writer/rewrite code into the host. |
| [uruntime](https://github.com/VHSgunzo/uruntime) | MIT | AppImage/RunImage launcher with SquashFS/DwarFS support | Licence-compatible but external-only | Linux executable/runtime assumptions make it unsuitable as an iOS runtime; retain as a packaging reference only. |
| Mesa Turnip / Freedreno | Mesa mixed per-file licensing | Adreno Vulkan driver used by Android/Linux gaming stacks | External/platform reference only | Apple iOS devices use Apple GPUs, not Adreno; no iOS driver path. Never infer a whole-tree licence from Mesa's top-level files. |
| [Bochs](https://github.com/bochs-emu/Bochs) | LGPL-2.1 | Alternative full-system x86 emulator if QEMU cannot be admitted | Conditional standard-app candidate | LGPL compliance, exact modules and iOS port required; not selected and not a drop-in QEMU replacement. |
| [Unicorn Engine](https://github.com/unicorn-engine/unicorn) | GPL-2.0 | CPU emulation framework for isolated testing, instrumentation and architecture experiments | Standard-app candidate | Keep it out of the hot-path unless a measured test/debug need exists; pin exact revision and dependencies. |
| [Zydis](https://github.com/zyantific/zydis) | MIT | x86/x86-64 instruction decoder/disassembler | Standard-app candidate | Audit Zycore and the selected decoder path; do not duplicate the existing decoder without a correctness/performance reason. |
| [EDK II](https://github.com/tianocore/edk2) | Majority BSD-2-Clause-Patent; additional per-file and submodule licences | UEFI firmware for QEMU full-system guests | Conditional standard-app candidate | Select only required firmware modules and audit every file/submodule; OpenSSL and other components have separate licence terms. GitHub's repository-level licence field is not sufficient. |
| [DXMT](https://github.com/3Shain/dxmt) / [Mullion](https://github.com/dttdrv/mullion) | LGPL-2.1-or-later | Direct D3D10/11 (DXMT) and D3D10/11/12 (Mullion) to Metal | Licence-compatible research candidates, macOS-oriented | These projects target macOS/Wine, not iOS. Evaluate APIs and platform guards; satisfy LGPL obligations if source is reused. |
| [CAHighFPS](https://github.com/PoomSmart/CAHighFPS) | MIT | CoreAnimation display refresh-rate/pacing reference | Standard-app reference only | Existing app display-pacing path remains authoritative; no source is copied unless a concrete gap is demonstrated. |
| [Vulkan-Headers](https://github.com/KhronosGroup/Vulkan-Headers) | Apache-2.0 OR MIT per file | Vulkan API headers and registry | Standard candidate when the MIT option is selected; Apache-2.0 selection belongs to Plus | Preserve SPDX choice per file; do not treat the whole tree as a single licence. |
| [SPIRV-Headers](https://github.com/KhronosGroup/SPIRV-Headers) | Khronos permissive/MIT-style terms with file-specific exceptions | SPIR-V headers and grammar data | Standard candidate | Audit the exact files and retain Khronos notices; tool/build helper directories have separate terms. |
| [glslang](https://github.com/KhronosGroup/glslang) | Mixed BSD-3-Clause, BSD-2-Clause, MIT and Apache-2.0 portions | GLSL/ESSL/HLSL frontend and SPIR-V generation | Conditional standard candidate for compatible files; Apache-2.0 files Plus-only | The preprocessor and optional external components use different terms; select and audit exact files. |
| [Wayland](https://github.com/wayland-mirror/wayland) | MIT | Linux guest Wayland protocol/client support | Standard candidate, guest-side only | Not an iOS host compositor or display backend; retain only if a Linux guest UI bridge requires it. |
| [libxkbcommon](https://github.com/xkbcommon/libxkbcommon) | MIT-derived permissive file-level licences (MIT, ISC, HPND variants) | Linux guest keyboard/keymap translation | Standard candidate, guest-side only | Audit exact source files and bundled keymap data; no iOS host input replacement. |
| Madeira Wine ARM64EC branch | LGPL-2.1-or-later (verify exact branch, files, patches and dependencies) | Windows API/runtime compatibility for ARM64EC workloads | Conditional standard-edition candidate on licence grounds | LGPL-2.1-or-later is not automatically GPL-2.0-incompatible. Audit dynamic linking, relinking, notices and corresponding source; route only GPL-3-affected additions or an incompatible combined fork to Plus. Current fork ABI/source closure remains unverified. |
### Explicit exclusions and Plus/external-only research

These are not approved for the GPL-2.0-only combined application under the current screening policy. Listing them in Akatsubaki Plus is a roadmap/reference decision only; it does not make incompatible code safe to load as a plugin or redistribute alongside the app.

| Project / component | Screening issue | Permitted planning boundary |
|---|---|---|
| Madeira FEXCore pinned fork | GPL-3.0-or-later modifications are present in the pinned core | Do not link or ship that fork in the base app. A clean MIT upstream baseline is a separate candidate. |
| madeira-d3d12 | GPL-3-affected fork material / exact source closure not cleared | Separate research only; no base-app linking or bundled plugin payload. |
| MoltenVK | Apache-2.0 | Excluded from the GPL-2.0-only combined app absent a separately reviewed permission/licensing change. |
| SPIRV-Cross | Apache-2.0 | Excluded from the combined app under current policy; keep as external research/tooling only unless licensing is resolved. |
| OpenXR SDK | Apache-2.0 | Excluded from combined app under current policy; a separate API/runtime design review does not authorise bundling. |
| SPIRV-Tools | Apache-2.0 | Excluded from the combined app under current policy. |
| ZinkKrisp wrapper/build tooling | AGPL-3.0 | Excluded from the combined app; Mesa-derived payload licensing does not relicense the wrapper. |
| McSema | AGPL-3.0 | Excluded from the combined app. |
| StikJIT MPL components | MPL-2.0 | Excluded from the combined app under current policy; a URL handoff is distinct from copying the implementation. |
| AntiMicroX | GPL-3.0-or-later | Excluded from the combined app; implement compatible controller-mapping behavior independently or use a compatible library. |
| WiVRn / OpenVINS / Sunshine | GPL-3-affected or otherwise incompatible source/dependency closure in the reviewed candidates | Keep as external service/protocol research unless exact independent licensing and distribution boundaries are approved. |
| ADB | Apache-2.0 | Do not bundle the Apache-2.0 implementation in the GPL-2.0-only app; a user-installed external Android platform-tools workflow is a separate option. |
| [DroidDeck](https://github.com/Droid-Deck/DroidDeck) | GPL-3.0-or-later for project-authored source; packaged component payloads retain their own licences | Plus reference/source candidate only | The app repository's GPL-3.0 licence does not relicense FEX, uruntime, DwarFS, Wine, DXVK, VKD3D or other downloaded payloads. Select files individually and preserve each payload's provenance and corresponding source. |
| [iDeck](https://github.com/kuscholar/iDeck) | GPL-3.0-or-later for iDeck-authored additions; imported upstream files retain their original licences; Madeira Converter Exception only where explicitly granted | Plus-only for iDeck-authored additions; upstream files may be considered independently | Do not blanket-relicense imported LGPL/MIT/BSD/MPL files. Audit exact file headers, exception grants, dependency closure and redistribution model before reuse. |

| [WinNative](https://github.com/WinNative-Emu/WinNative) | GPL-3.0-or-later | Android Windows-game launcher/runtime reference | Plus reference-only | Android app and its bundled dependency inventory are not an iOS backend; no wholesale port or source copy. |
| [Bannerlator](https://github.com/The412Banner/Bannerlator) | GPL-3.0-or-later | Android Wine/Box64 game-runtime and controller-feature reference | Plus reference-only | Android/Linux assumptions and component-specific notices require per-file review; no wholesale import. |
| [DroidDeck-Components](https://github.com/Droid-Deck/DroidDeck-Components) | Repository build/patch infrastructure GPL-3.0-or-later; each published payload retains its own licence | Reproducible component catalog/build pipeline reference | Plus reference-only | Do not treat every downloaded binary as GPL-3.0 or assume its licence from the repository wrapper. Audit each payload, patch and source revision independently. |
| OpenCV | Apache-2.0 | Optional camera/image processing for XR and tracking | Plus candidate only | Apache-2.0 is compatible with GPL-3.0, not the GPL-2.0-only combined host; audit enabled modules and iOS build support. |
| MediaPipe | Apache-2.0 | Optional hand/pose tracking pipeline | Plus candidate only | Audit model assets, transitive dependencies, notices, platform support and camera permission/data handling. |
| Valve Steam client, Steamworks components and commercial games | Proprietary / Valve or publisher terms | Optional user-installed game platform and content | External/user-supplied only | Do not bundle, mirror or redistribute proprietary client/game/account data. Use official user-directed downloads and authentication. |
| [a32rt](https://github.com/zw3rk/a32rt) | Apache-2.0 | AArch32/ARM32 Linux user-mode binary translation to AArch64 Linux | Plus-only licence candidate / external research | Apache-2.0 is incompatible with the GPL-2.0-only combined host. It is Linux-host-oriented and does not provide an iOS/Darwin runtime; no import or packaging is approved. |
| [StikDebug](https://github.com/StikDebug/StikDebug) | AGPL-3.0-or-later | External iOS debugger/JIT enabler | Excluded external tool | Do not copy, link or bundle its implementation in either edition unless the owner explicitly accepts AGPL terms and the exact combined-work consequences. |
| [StikJIT](https://github.com/StikDebug/StikJIT) | MPL-2.0 | External iOS JIT helper framework | External handoff/reference only | Keep URL/protocol handoff separate from implementation source; review exact file headers and secondary-licence terms before any reuse. |
| [MeloNX](https://github.com/emuPlace/MeloNX) | Not verified; the referenced repository path was unavailable during this audit | iOS emulator architecture/performance reference | External reference only | No source reuse or licence claim; rediscover the authoritative repository and licence before any use. |
| [Vulkan-Loader](https://github.com/KhronosGroup/Vulkan-Loader) | Apache-2.0 for the majority of files; more-permissive exceptions | Vulkan loader/runtime dispatch | Plus-only for Apache-2.0 files | Audit exceptions and submodules; no GPL-2.0-only combined-host linkage. |
| [shaderc](https://github.com/google/shaderc) | Apache-2.0 | GLSL/HLSL to SPIR-V shader compilation | Plus-only | Includes glslang/SPIRV-Tools dependency closure; preserve notices and pin versions. |
| [Vulkan-ValidationLayers](https://github.com/KhronosGroup/Vulkan-ValidationLayers) | Apache-2.0 for the majority; per-file exceptions | Vulkan validation/debugging | Plus-only development tooling | Do not ship in production runtime unless there is a clear need; check all exceptions. |
| [Vulkan-Tools](https://github.com/KhronosGroup/Vulkan-Tools) | Apache-2.0 | Vulkan development and diagnostic tools | Plus-only development tooling | Build/test tools only; not required in a user-facing iOS runtime. |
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
