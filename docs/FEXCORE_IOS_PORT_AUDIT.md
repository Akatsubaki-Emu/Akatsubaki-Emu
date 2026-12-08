# FEXCore and Box64 — iOS integration audit

**Checked:** 2026-12-07 20:45 UTC  
**Current status:** Corrected pinned-source iOS ARM64 FEXCore build completed in [GitHub Actions run 47904826908](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47904826908) (app commit `5a5795af`). Artifact `16098107910` (`Akatsubaki-FEXCore-iOS-arm64-17`) contains eight static archives and 155 ARM64 iOS object members, public headers, ordered link metadata, Apple cache-flush compatibility archive, pinned submodule provenance and full licence notices. ZIP SHA-256: `2eaebc1e577880a50ea47808c94b81645701770b0a99defa21f6544f5091868d`. All archive hashes match the manifest and the consumer link probe passed.  
**Boundary:** This is still a static-library build and consumer link probe only. It is not linked into Akatsubaki and no FEXCore guest has run. The pinned FEXCore contains GPL-3.0-or-later modifications; because the app is GPL-2.0-only, the artifact is private engineering/research only and must not be linked or shipped. The full force-load dependency closure, 16 KiB host-page adapter and W^X runtime integration remain unverified. No physical iPad guest execution is verified. Box64 remains a secondary alternative, not a concurrent engine.

## FEXCore primary

- Upstream: https://github.com/FEX-Emu/FEX
- Upstream baseline: MIT. The pinned c306f03 tree also contains Madeira-authored and other accepted GPL-3.0-or-later contributions inside the FEXCore subtree. The subtree-level MIT licence applies to upstream portions; it does not override GPL terms for later modified files. Treat the produced archives as GPL-3.0-or-later-affected, not MIT-only.
- The pinned upstream top-level CMake accepts Darwin/iOS and arm64. The dedicated build compiles only FEXCore and its static dependencies; this does not make the full Linux or Windows frontend a supported iOS runtime.
- FEXCore has its own CMake entry point and a C++ embedding API. Its public context interface exposes syscall, signal-delegator and thunk-handler hooks, thread creation/execution and context lifecycle. This is a plausible route to reuse the translator core without importing the Linux-only frontend, and the FEXCore-only static libraries have previously been built for iOS ARM64 from a byte-identical fork tree; the new build is being re-run from the upstream repository. The library is not yet linked into the app or executed.
- The core uses C++20 and has its own dependency graph. Pin an exact upstream commit and all transitive dependencies; do not track main for a reproducible device build.

## Licensing compatibility blocker — pinned FEXCore is not MIT-only

The root FEXCore/LICENSE is MIT for upstream FEX code, but the pinned tree also contains later Madeira contributions within FEXCore. The root LICENSE-MADEIRA.md states that Madeira-authored modifications and new files from 2026-08-28 onward are GPL-3.0-or-later, that mixed files must be distributed under GPL-3.0-or-later-compatible terms, and that the upstream MIT grant remains only for upstream portions. CONTRIBUTING.md accepts Madeira-part contributions under GPL-3.0-or-later with the Madeira Converter Exception.

A comparison of FEX-Emu/FEX@FEX-2611 to the pinned c306f03 found 139 commits ahead, 932 behind, 84 commits dated on/after the 2026-08-28 licensing cutoff, and 54 changed files under FEXCore/. Examples of post-cutoff FEXCore modifications include:

- 38dddb3203 (2026-09-16, Will Faust): Core.cpp, Allocator.cpp, AllocatorHooks.h and fextl/allocator.h.
- 89db11f589 (2026-09-22, Will Faust): CPUBackend.cpp, Frontend.cpp, LookupCache.h, OpcodeDispatcher.cpp and AllocatorHooks.cpp.
- 293c524fad (2026-09-24, 125hz): AllocatorHooks.cpp.
- d8f9d483cb (2026-09-27, 125hz): Core.cpp, Arm64Emitter.cpp/.h, JIT atomic/branch/memory operations, opcode dispatch and IR emitter files.

The run-17 ARM64 archives contain corresponding object members: `Core.cpp.o`, `CPUBackend.cpp.o` and `Arm64Emitter.cpp.o` in `libFEXCore.a`; `Allocator.cpp.o` in `libFEXCore_Base.a`; and `AllocatorHooks.cpp.o` in `libJemallocLibs.a`. The artifact is therefore GPL-3.0-or-later-affected, not MIT-only. The corrected manifest packages `FEXCore-MIT-LICENSE.txt`, `CONTRIBUTING.md`, `COPYING.GPL-3.0`, `LICENSE-MADEIRA.md` and recursively discovered third-party notices. Run 17 supersedes the earlier run-14 artifact, whose MIT-only manifest description was incomplete.

Akatsubaki's current root LICENSE is GPL-2.0-only. GPL-3.0-or-later code cannot be combined into that app under the current licence. The Madeira Converter Exception is a GPLv3 section 7 permission for specified Apple frameworks; it does not grant GPL-2.0 compatibility.

**Decision:** keep the FEXCore artifact as a private engineering/research reference. Do not link it into Akatsubaki or distribute it as part of the app until one of these is completed: (1) obtain explicit GPL-2.0-compatible permissions for every relevant post-cutoff contribution; (2) obtain an explicit owner decision to relicense the app to GPL-3.0-or-later, with a separate review of the QEMU GPL-2.0-only route; or (3) build from a clean MIT-only upstream baseline and independently implement the required iOS adaptations under compatible terms. Do not change the app licence or assume the earlier project-wide GPL-3.0 approval overrides the current GPL-2.0-only LICENSE.

### Darwin/iOS work required

1. **Core-only build:** use the exact upstream FEX-Emu/FEX pin `c306f03fb5b5fdc82844b6884ed6c63db2de9ce3`, configure only FEXCore, and cross-compile for arm64-apple-ios with the Xcode iOS SDK. Verify the FEXCore tree, top-level CMake and `.gitmodules` hashes, and retain all dependency licences. Do not import Madeira GPL-3.0-or-later modifications from either FEXCore or Windows/ARM64EC. The pinned FEXCore-only build already compiles objects from GPL-3.0-or-later-modified FEXCore source files.
2. **Executable memory:** replace upstream assumptions about executable mappings with Kenran Butō's W^X/StikDebug allocator. Reuse the 96 MiB TXM arena where its semantics fit; test 16 KiB host pages, writable aliases, instruction-cache invalidation, allocation failure and JIT revocation. Never mark the backend available merely because the library links.
3. **Host feature interface:** report the real A16 ARM64 features and expose only x86 features the translator can implement correctly. Validate CPUID and instruction feature masks against the guest workload.
4. **Syscalls:** implement FEXCore's syscall-handler interface as an adapter to the Linux guest ABI. The existing Swift dispatcher is a small diagnostic subset, not enough for FEXCore or general Linux applications.
5. **Signals and threads:** the Swift diagnostic dispatcher now stores basic `rt_sigaction` registrations and `rt_sigprocmask` masks and answers `rt_sigpending` with an empty set for the single-thread startup path. It still does not deliver signals, construct Linux signal frames, implement `rt_sigreturn`, clone/thread lifecycle, blocking futexes, TLS for general libraries or robust mutexes. Darwin signals and thread primitives are not identical to Linux semantics.
6. **Memory and loader:** adapt guest mappings, mmap/mprotect/munmap, page permissions, ELF PT_INTERP, DT_NEEDED, symbol resolution, relocations and dynamic TLS module loading/DTV growth. The current loader only initializes the main executable's static PT_TLS module. A translator alone does not provide a Linux dynamic linker or filesystem.
7. **Thunks and libraries:** implement the thunk-handler contract and a versioned guest rootfs/library profile. Do not pass arbitrary Linux library calls directly into Darwin frameworks.
8. **Integration:** add a C++/Objective-C++ bridge with a pinned ABI. Keep one FEXCore context per guest process, route cache misses to FEXCore, and side-exit unsupported or unavailable work to the existing interpreter. The router must never run FEXCore and Box64 concurrently for one process.
9. **Validation:** run upstream FEXCore tests, translator differential tests, the two static ELF smoke guests through the FEXCore path, dynamic-loader/syscall/thread tests, and finally a physical iPad test. Record correctness before benchmarking.

## iOS FEXCore reference implementation audit — Madeira / EmuPC (2026-11-27)

A public third-party iOS implementation provides a concrete reference for the previously theoretical Darwin port: [EmuPC](https://github.com/yabdelsa2862-lab/EmuPC), based on [Madeira](https://github.com/willfaust/Madeira). This is a source-level research reference, not an integrated Akatsubaki dependency or an endorsement of its binaries. The inspected EmuPC `main` tree was at `ce3cc7fdd98b8e7c47925c7ab046acbb83e3978d`. It was not built, installed, or security-audited as part of this work.

### Verified implementation shape

- Its FEX fork's top-level `FEX/CMakeLists.txt` accepts `Darwin` and `iOS` host targets. This is a Madeira/EmuPC fork change; it does **not** mean the unmodified upstream FEX tree has the same platform support.
- `build/fex-ios/build.sh` shows an iOS device ARM64 build invocation using the iPhoneOS SDK, a 17.0 deployment target and `cortex-a78`, then builds the FEXCore static libraries and required helpers. Akatsubaki's dedicated hosted workflow has now reproduced a pinned FEXCore-only iOS ARM64 static build; this is not a full FEX frontend or a runtime integration.
- `app/Madeira/FEXBridge.mm` demonstrates the embedding boundary: it creates an FEXCore context, installs a Linux syscall handler and signal delegator, creates a guest thread, and calls `ExecuteThread`.
- That bridge uses a 64 MiB dual-mapped JIT pool: debugger-provided RX pages, a writable `vm_remap` alias, `vm_protect`, and `FEXCore::DualMap::WriteOffset`. Its allocation granularity is 16 KiB. It requires an attached debugger/JIT and is not a no-JIT fallback.
- The minimal bridge's syscall handler is only a bring-up implementation. The repository describes a fuller Windows-game route that composes FEX's ARM64EC translator with Wine, a Windows DLL farm and DXMT; FEX alone does not provide Windows APIs, a Linux dynamic linker, a filesystem or a full-system guest.

### Bridge safety and guest-memory integration blockers

The source-level audit of `app/Madeira/FEXBridge.mm` also found issues that make it unsuitable for direct transplantation:

- It is a minimal static-ELF bring-up harness, not a general Linux process runtime: it handles a bounded PT_LOAD set, builds a minimal initial stack, and implements only a small stdout/stderr write plus exit/exit_group syscall path.
- Its `QueryGuestExecutableRange` reports an overly broad guest range as executable and writable. That is not an acceptable production W^X or per-page permission policy.
- It uses process-global exit state and `setjmp/longjmp`; the detached watchdog reads a live FEX thread frame without synchronizing with teardown; and the normal exit path does not release its separately allocated call/return stack. These lifecycle and memory-safety patterns must not be copied.
- The bridge's FEX loader uses host `mmap` allocations plus a load bias and passes host addresses to FEXCore. Akatsubaki's `iSteam/NativeGuestMemory.cpp` instead stores sparse 4 KiB guest pages in separate C++ allocations with a permission map; it does not expose a contiguous host-mapped guest address space. Simply linking FEXCore would therefore create incompatible memory models.
- A production adapter needs either a mapped guest-memory backend behind the existing memory API (including 16 KiB iOS host-page handling while preserving 4 KiB guest permissions) or a rigorously specified FEX memory adapter that keeps interpreter/AOT side exits coherent. It must also integrate syscall, signal, thread, TLS, futex and loader semantics.
- The 64 MiB debugger-backed dual-map pool is evidence of a possible JIT allocation technique, not a safe drop-in allocator. Reuse Kenran Butō's existing W^X provider only after verifying FEX's alias, page, revocation and instruction-cache contracts; do not create a second unmanaged pool.

### Provenance and reuse boundary

- The FEX upstream code remains MIT. The inspected fork's `FEX/LICENSE-MADEIRA.md` records Madeira-authored modifications from 2026-08-28 onward as GPL-3.0-or-later, with the Madeira Converter Exception; earlier MIT grants remain available under their original terms. Third-party contributions have their own notices.
- The exception is an additional permission for the specified Madeira-authored material; it is not a blanket permission attached to Akatsubaki's own GPL-2.0-only files. Preserve the exact per-file provenance and exception scope if any such modifications are ever reused.
- The Wine fork's `docs/wine-lgpl-provenance.md` describes an LGPL-2.1-or-later branch based on Wine 11.4 plus Madeira patches, but explicitly records an outstanding ownership-confirmation item. Do not import that patch set until its provenance and licence are independently resolved.
- The DXMT fork's iOS build and patches include Madeira-authored GPL-3.0-or-later material and the Apple Metal Shader Converter exception. Do not copy those changes or bundle the converter until the applicable rights, exception scope, third-party notices and Apple agreement are reviewed.
- No EmuPC/Madeira source or binary was copied into Akatsubaki by this audit.

### Recommended Akatsubaki integration sequence

1. **Completed:** pin upstream FEX-Emu/FEX at `c306f03fb5b5fdc82844b6884ed6c63db2de9ce3` and its recursive submodule graph; verify the FEXCore tree, top-level CMake and `.gitmodules` hashes, and retain the licence inventory.
2. **Completed:** reproduce the iOS ARM64 **FEXCore-only** static build in a dedicated hosted workflow. Preserve the pinned fork, dependency graph, hashes and licence inventory; the latest successful private artifact is run `47904826908` / artifact `16098107910`. Keep upstream platform changes separate from Akatsubaki's bridge.
3. Implement a C++/Objective-C++ adapter behind `ExecutionBackendRouter`. Reuse the existing Kenran Butō executable-memory provider where its W^X, 16 KiB-page, alias and revocation semantics meet FEX's allocator contract; do not silently add a second unrelated JIT pool.
4. Implement and test the FEX syscall, signal, thread, TLS, futex, memory and thunk contracts against the existing guest ABI. The current bounded `LinuxSyscallDispatcher` is not sufficient for general Linux userland.
5. Route unsupported/unavailable FEX execution back to the existing interpreter only at a well-defined side-exit boundary. Select one dynamic translator per process; Box64 remains an alternative, never a concurrent second translator.
6. Add Wine/ARM64EC and DXMT only as separate, later Windows/graphics integrations after their source provenance and complete dependency licences are reviewed.
7. Keep QEMU standard TCI as the separate no-JIT full-system route. FEXCore is a user-mode dynamic translator and does not replace a bootable PC/OS backend.

**Status:** the pinned FEXCore iOS ARM64 static libraries are **built and artifact-verified**, but remain **not linked, selected or executed** in Akatsubaki. The iOS bridge, guest-memory adapter and syscall/signal/thread contracts remain open; no physical iPad FEXCore run is claimed.

## Clean upstream MIT-only route and Box64 licence alternative

The GPL-2.0-only app can evaluate a **clean upstream MIT-only FEXCore** baseline, provided the build excludes every GPL-3.0-or-later Madeira modification and separately audits all submodules, third-party dependencies, generated sources and local patches. The iOS 16 KiB host-page/W^X work must be independently authored under compatible terms. This does not clear the existing pinned c306f03 archive: that artifact contains GPL-3.0-or-later-affected objects and remains private/unlinked.

Upstream [Box64](https://github.com/ptitSeb/box64) is MIT-licensed and is a second candidate for the same GPL-2.0-only core, subject to an unmodified-source/patch audit and complete dependency closure. Its upstream Linux host assumptions mean it still needs a Darwin/iOS host ABI port; MIT licensing alone does not establish iOS compatibility. Keep FEXCore and Box64 mutually exclusive per guest process. The full eight-project candidate matrix and admission rules are in [GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md](GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md).

## Box64 secondary fallback

- Upstream: https://github.com/ptitSeb/box64, MIT licensed and designed for Linux userlands on ARM64/RISC-V/LoongArch Linux hosts. Upstream Box64 is not a drop-in Darwin/iOS runtime.
- iOS snapshot: https://github.com/cloverfield11/box64-ios-library, also MIT. It provides a static-library entry point (box64_library_main when built with BUILD_LIB) that matches the symbol expected by Akatsubaki's existing Box64Bridge.
- The inspected snapshot reports JIT/dynarec disabled and a Powder Toy x86-64 path at roughly 4.5–5 FPS through a custom MetalGL bridge. Its touch bridge is targeted to the tested Powder Toy binary layout. This is a valuable no-JIT proof of concept, not evidence of broad Linux game compatibility.
- The snapshot is based on an older Box64 commit and contains game-specific workarounds. Do not transplant those hard-coded guest addresses into Kenran Butō. Audit the complete fork diff, build scripts, transitive libraries and symbols before packaging.
- **Integration decision:** retain Box64 as a secondary fallback. Build and package it only after the same smoke corpus passes through the static library, its guest ABI/syscall contract is explicit, and the iOS display/input adapters are separated from game-specific hacks. FEXCore wins whenever both are operational; Box64 is selected only if FEXCore is unavailable or rejected for that workload.

## 2026-11-25 20:50 UTC update — diagnostic stdin

The static ELF diagnostic path no longer treats every `read(0, ...)` as immediate EOF:

- `LinuxSyscallDispatcher` now has a bounded, interruptible stdin queue. Empty reads wait for input, stop interrupts a blocked read, and a failed guest-memory write does not consume queued bytes.
- `GuestMachine` exposes enqueue/close operations; `LinuxELFRuntime` buffers input received before the guest is ready and flushes it before the ready transition while holding the runtime lock; `ConsoleViewController` provides a text input field.
- `scripts/tests/test_linux_syscall_dispatcher.swift` covers syscall read semantics. `scripts/tests/test_guest_console_input.py` checks queue ordering and lock scope. The latter's source-contract change is commit `35257824`.
- These changes provide text stdin only for the bounded static-ELF diagnostic runtime. They do not add a guest framebuffer or connect the QEMU/VNC gamepad and touch controls to `GuestMachine`. No physical-device interactive guest test is verified.
- GitHub main was last synchronized at `74ebb78a`; repository validation #1207 and AOT validation #272 were pending at the last check. GitLab main had a style-only follow-up at `56df7ab0`. No successful hosted result is claimed here.

## Other runtime gaps discovered

| Area | Current repository state | Required next work |
|---|---|---|
| Linux x86-64 | Static ELF loader, process stack, bounded interpreter and small AOT subset; native GuestMachine smoke test has been added but CI/device execution is pending | Finish the physical iPad first-playable path; then expand syscall, dynamic-loader, TLS, thread, signal and filesystem semantics |
| Full-system Linux/Windows | QEMU JIT and TCI packaging workflow exists; owner-confirmed QEMU/UTM licensing issue resolved 2026-12-02; current runtime artifact and physical guest boot are not yet verified | The generated GPL-2.0-only dependency-policy audit, JIT/TCI source-object and linked-object provenance inventories, corresponding-source package and IPA legal checks remain mandatory in CI. Build and verify both runtime modes, boot a known-good Linux image, then test Windows/SteamOS separately |
| Windows PE | PE metadata parser and read-only loader inspection exist; WindowsRuntime still refuses launch | Map PE sections and relocations, resolve imports/DLLs, implement Win32/NT services, and pair Wine/Proton with exactly one x86-64 engine |
| Anti-cheat | Router correctly refuses to claim kernel-driver compatibility | Require publisher support and a supported Windows kernel; user-mode translation cannot provide kernel-mode EAC/anti-cheat drivers or bypass their checks |
| Graphics | Metal framebuffer presentation exists for current host/QEMU paths; DirectX-to-Vulkan-to-Metal is not integrated | Port and validate the required Vulkan subset, then a compatible Direct3D translation layer. DXVK is designed for Linux/Wine and Vulkan; it is not a direct iOS drop-in |
| Audio/input | Host/prototype services exist, but complete guest-device adapters are not proven | Add guest audio device/codec path, SDL-like input abstraction, controller/touch/keyboard mapping, pointer lock and lifecycle tests |
| Storage/persistence | External-drive and block-device abstractions exist; complete guest filesystem, snapshots and restore are not proven | Validate security-scoped external drives, disk persistence, save slots, reset/restore, app relaunch and cleanup |
| Steam | The current core-only path imports ELF files and launches a text-console guest; no complete Steam client/store/game-install path is verified | Start with library metadata and supported game import; do not imply that the Steam desktop client runs on iOS |
| Android/VR/tvOS/visionOS | Prior experiments/requests exist, but they are not part of the first playable acceptance gate | Keep behind platform-specific capability checks after iOS guest execution, graphics and input are stable |

## Graphics compatibility boundary

- MoltenVK maps a Vulkan subset onto Metal and supports iOS/tvOS, but its upstream project is now community-maintained on a best-effort basis. It is a plausible Vulkan portability layer, not proof that a Linux Vulkan driver stack can run on iOS.
- DXVK translates Direct3D 8/9/10/11 to Vulkan for Linux/Wine. It expects Wine and a compatible Vulkan driver/feature set. It cannot be dropped into the iOS app without the Linux user-mode, Wine and Vulkan host layers.
- Direct3D 12 needs a separate vkd3d-proton path; it is not covered by DXVK's D3D8–11 scope. Validate API coverage, shader features, memory sharing and Metal synchronization on the actual iPad before claiming support.

## Guest input/display integration gap

- The static Linux ELF diagnostic runtime captures stdout/stderr and now accepts bounded, interruptible text stdin through the console field; it still has no guest framebuffer, full HID/controller event sink, dynamic linker or general Linux ABI.
- Touch controls, hardware keyboard/function keys, GameController and Metal display updates are wired to the QEMU/VNC path, not directly to GuestMachine.
- Do not claim that QEMU/VNC input or graphics work for the static ELF interpreter. The two execution/display paths still need a shared guest-device boundary.
- After the first full-system boot, unify keyboard/controller/touch input, key-up cleanup, Metal frames, audio, disk I/O and lifecycle handling behind guest-device interfaces.

## First-playable order

1. Keep the current core-only IPA as diagnostic coverage only. It is unsigned, ARM64/iPhoneOS and QEMU-free, built from d2d13b3d; it predates the newer sign-extension/operand-size changes on GitLab main. It does not satisfy the full-system first-playable requirement.
2. Keep QEMU TCI/no-JIT as the P0 full-system route. The owner confirmed the QEMU/UTM licensing issue resolved on 2026-12-02; the release workflow now relies on generated GPL-2.0-only dependency-policy and complete source/object inventory checks rather than a manual approval variable.
3. Build the pinned TCI runtime, verify architecture, manifest, exported symbols and checksums, package the QEMU-enabled iOS IPA, sign/install it, and boot a known-good x86-64 Linux image on a physical iPad with JIT disabled.
4. Verify repeat boot, clean shutdown, stop/relaunch cleanup, persistent writable disk, VNC-to-Metal display, keyboard, controller and touch input. No physical iPad boot or interactive guest test is currently verified.
5. If QEMU distribution cannot be approved, prototype Bochs 3.1 as a separate LGPL full-system alternative. It is not integrated or tested on iOS; its headless/no-GUI mode does not provide the required Metal display/input path.
6. Once the no-JIT full-system baseline is stable, validate optional TXM/AOT acceleration on the physical iPad. StikDebug 3.2.2+ is the documented iOS/iPadOS 27+ pairing path; simulator/host AOT results are not physical-device evidence.
7. Build and validate FEXCore as the primary dynamic x86-64 user-mode translator, with the existing interpreter as a fail-closed fallback. Keep Box64 as a measured secondary option and do not run both engines concurrently for one guest process.
8. Expand the Linux dynamic loader, PT_INTERP/DT_NEEDED, symbols/relocations, dynamic TLS modules/DTV growth, syscall, signal, thread, futex, filesystem and block-device semantics. Then proceed to Windows PE/DLL, Win32/NT, Wine/Proton, DirectX/Vulkan/Metal and broader Steam/Windows compatibility.
9. Keep Android, VR, tvOS and visionOS behind platform capability gates until iOS guest execution, display, input, storage and lifecycle are reliable.

**Verification rule:** source code, a build workflow, a loadable dylib, a host smoke test and a simulator run are separate evidence levels. The backend registry must remain fail-closed until a concrete iOS artifact executes a known guest correctly on a physical iPad.

## Historical repository synchronization status (2026-11-25 snapshot; superseded by the current status at the top)

- Current write target is the existing GitLab main branch. At this audit GitLab main is c0d333f83237a1a81b6b1ce2ab2a806ebd153230; GitHub main was last observed at f93008dfb5c6143c4e9dc256fca07a363020eccd and remains behind. No force-push, branch creation, merge or manual sync was attempted.
- GitLab main includes CWDE/CDQE/CDQ/CQO AOT/interpreter support (translator v10), CBW/CWD interpreter support, portable ELF smoke tests, the REX.W-over-0x66 correctness fix, AOT block-entry coverage and dynamic AOT-version source validation.
- GitLab pipelines #1254, #1257, #1258, #1259, #1261 and #1263 failed before runner assignment with ci_quota_exceeded; no current-head hosted tests ran. The latest source-validator changes have not yet had a successful pipeline.
- The available unsigned ARM64 diagnostic IPA and its ZIP are built from d2d13b3d, not c0d333f8. They contain no QEMU runtime and must not be described as a current-head build.
- QEMU TCI runtime/release jobs remain gated by QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED. No TCI runtime artifact, QEMU-enabled IPA, physical SideStore installation or physical iPad guest boot is verified.
- Keep runtime capability reporting fail-closed until a known guest boots and passes interaction, storage and repeat-launch checks on a physical iPad.

No FEXCore/Box64 runtime backend, full-system guest boot, physical-device graphics/input, or QEMU distribution approval is claimed.

## 16 KiB iOS host-page and W^X audit — 2026-12-07

- Pinned FEXCore still defines `FEX_PAGE_SIZE=4096`.
- Apple `SetupHooks(PageSize)` is a no-op; allocator `mmap/munmap` default to native calls.
- `VirtualProtect` calls `mprotect` directly instead of using overridable mapping hooks.
- Guard-page paths assume 4 KiB boundaries; on 16 KiB iOS hosts, protection operations can fail alignment validation or affect adjacent guest/code-cache allocations.
- The consumer probe's `DualMap::WriteOffset=0` and native mmap/munmap hooks do not provide a W^X dual-map allocator, code-cache revocation or instruction-cache lifecycle.
- Core-only run [47906987527](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527) passed FEXCore licence-boundary and host-page/dual-map source-contract tests. These are source-contract checks only, not allocator adaptation or runtime evidence.

**Decision:** keep FEXCore private-only and unlinked. Preserve the guest-visible 4 KiB Linux ABI while implementing a host-page-aware allocator/protection adapter and real W^X provider only after a compatible source/licence baseline exists.


## 2026-12-08 — Darwin-hosted Linux personality decision

The selected iOS architecture is **not** a complete ARM64 Linux VM or an ARM64 Linux userspace. iOS already supplies the native ARM64 CPU and Darwin host OS. Kenran Butō will provide a narrow Linux user-mode personality for the **x86-64 Linux ABI** expected by FEXCore and an x86-64 guest rootfs. FEXCore translates x86-64 guest instructions to ARM64; its syscall, signal, thread and thunk hooks must route into existing Kenran Butō owners and explicit Darwin adapters.

The minimum runtime is workload-scoped: dynamic ELF loading/shared objects; guest mappings and W^X; process/thread/TLS state; Linux signal frames and return; futexes; file descriptors and sandboxed rootfs; clocks/random; event/poll APIs; sockets/IPC where Wine requires them. Implement from observed FEXCore/Wine traces and conformance tests, not by claiming a generic Linux kernel. Reuse `GuestMachine`, `LinuxSyscallDispatcher`, `GuestMemory`, ELF loader, VFS and process/thread owners; do not create parallel implementations.

Wine runs as x86-64 Linux userspace and supplies Win32/NT APIs. Selected Proton components follow only after Wine console/application tests. Graphics is a separate path: DXVK for D3D8–11 to Vulkan, then a legally admissible and device-capable Vulkan-to-Metal implementation; VKD3D-Proton for D3D12 only if the exact MoltenVK/iOS feature set is sufficient. Otherwise D3D12 needs a custom Metal RHI/API layer, with Apple's Metal Shader Converter used only for shader conversion.

This decision does not change the current FEXCore artifact status: the pinned archive remains GPL-3.0-or-later-affected and private/unlinked under the app's GPL-2.0-only licence. The 16 KiB host-page and W^X adapter, Linux ABI, Wine/Proton and graphics paths remain unimplemented or unverified. The P0 physical-device first-playable milestone remains ahead of this expansion. Full implementation details: [IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md](IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md).
