# iOS Linux Host Runtime and DirectX Translation Plan

**Status:** architecture decision and implementation sequence only. This document does not enable FEXCore, Linux host compatibility, Wine/Proton, DXVK, VKD3D-Proton or DirectX execution.

## 1. Target architecture: Linux user-mode personality over Darwin

Do **not** build or boot a complete ARM64 Linux kernel merely to host FEXCore.

FEXCore is an x86-64 user-mode CPU translator targeting AArch64. Its embedding interface exposes hooks for guest syscalls, signals, thunks and thread execution. The iOS route is to build a legally admissible FEXCore for arm64-apple-ios, implement Darwin host adapters, and route guest Linux ABI requests into Kenran Butō.

The required layer is a **Linux user-mode personality hosted by iOS**, not a virtual ARM64 Linux machine:

- **Host CPU/OS:** native AArch64 and Darwin/iOS.
- **Translated guest CPU:** x86-64, executed by one selected translator (FEXCore first choice; Box64 only as an alternative).
- **Guest OS ABI:** x86-64 Linux userspace ABI, serviced by Kenran Butō's existing guest process, memory, syscall and filesystem owners.
- **Guest root filesystem:** a versioned x86-64 Linux userspace containing only the loader, libraries, Wine and selected Proton components needed by the workload. It is not an ARM64 Linux rootfs.
- **Windows compatibility:** Wine first, then selected Proton game components, running as x86-64 guest userspace under the same FEXCore process model.
- **Host services:** Darwin/iOS APIs for files, clocks, threads, sockets, audio, input and Metal. Linux guest structures must never be passed directly to Darwin APIs.

This avoids duplicating a Linux kernel or a second emulator. It does not remove the need to implement Linux ABI semantics, a dynamic loader, process/thread behavior or Wine's Unix-side assumptions.

## 2. Extend existing Kenran Butō owners

Do not create parallel loaders, syscall dispatchers, memory managers, VFS stores, process registries or graphics surfaces.

| Responsibility | Existing owner to extend | Required boundary |
|---|---|---|
| Guest process/lifecycle | `GuestMachine`, `GuestProcess`, `GameLauncher` | Process identity, thread ownership, exit/reap, cancellation and teardown |
| Linux syscall ABI | `LinuxSyscallDispatcher` | x86-64 Linux syscall numbers, argument widths, errno, guest pointers and per-thread state |
| Guest address space | `GuestMemory` and native memory bridge | 4 KiB guest-page semantics over 16 KiB-capable iOS host mappings; permissions, generations and W^X |
| ELF/dynamic loader | `ELF64Loader`, `LinuxProcessStackBuilder` | PT_INTERP, DT_NEEDED, relocations, symbol versions, shared objects, TLS/DTV and dlopen/dlsym |
| Guest filesystem | `LinuxGuestFileSystem`, `ExternalDriveStore` | Sandboxed rootfs, descriptors, path confinement, mmap-backed files and persistent prefixes |
| CPU routing | `ExecutionBackendRouter` | One x86-64 engine per process; FEXCore only after licence, memory, JIT and conformance gates |
| Graphics | `GPUBackend`, `MetalGPUBackend`, existing display controller | Separate guest API translation from Vulkan/Metal submission and UI presentation |

The current static ELF path is diagnostic coverage, not the Linux runtime required by FEXCore plus Wine/Proton.

## 3. Minimum Linux compatibility surface

Implement only the Linux user-mode behavior required by the selected FEXCore, rootfs and Wine/Proton revisions. Do not advertise a generic Linux kernel or distribution.

### Stage A — dynamic x86-64 process startup

- PT_INTERP and a pinned x86-64 dynamic loader.
- DT_NEEDED dependency graph, ELF relocations, symbol lookup/versioning, PLT/GOT and shared-object lifetime.
- Main-executable and shared-library TLS, DTV growth, thread pointer setup and dlopen/dlclose.
- Correct argv, envp, auxv, time behavior, process identity and exit status.
- Guest memory mapping/protection, brk, munmap, file-backed mappings and page-fault behavior.
- Versioned x86-64 rootfs with controlled library search and no host-path escape.

### Stage B — process, thread and synchronization

- Guest clone/thread creation with shared-address-space and file-table semantics where requested.
- Per-thread registers, stack, TLS, signal mask, pending signals and teardown.
- Futex wait/wake/requeue, timeouts, interruption, robust-mutex behavior where required and address-reuse safety.
- Signal delivery, alternate stacks, Linux signal frames and rt_sigreturn.
- Process exit/reap, wait semantics and child/thread lifecycle.
- Implement only the process primitives Wine actually uses; never fake success for unsupported fork/exec behavior.

### Stage C — user-space and device-facing syscalls

Prioritise by observed runtime traces and conformance fixtures:

- **Files/descriptors:** openat, close, read/write, pread/pwrite, stat variants, fstat, getdents, lseek, readlinkat, rename/unlink/mkdir, access, dup and pipe.
- **Memory:** mmap, mprotect, munmap, brk, madvise and required shared-memory semantics.
- **Process/scheduling:** clone, set_tid_address, robust-list calls, arch_prctl, required prctl subset, getpid/gettid, wait and exit.
- **Signals/synchronisation:** futex, rt_sigaction, rt_sigprocmask, rt_sigpending, rt_sigreturn, tgkill and required timer signals.
- **Time/random:** clock_gettime, clock_nanosleep, nanosleep, gettimeofday and getrandom.
- **Eventing:** poll/ppoll, epoll, eventfd, timerfd and pipes as required by Wine/wineserver.
- **Networking:** socket, socketpair, bind/connect/listen/accept, send/recv, shutdown, getsockopt/setsockopt and pollable descriptors.
- **Device/ioctl:** only when the selected runtime demonstrably needs it and an iOS-safe implementation exists.

Each syscall must preserve Linux-visible semantics and return a real Linux errno. Unsupported calls fail deterministically and emit bounded diagnostics. Host errno/OSStatus must never leak through as Linux errno.

### Stage D — Wine and Proton runtime services

- Versioned Wine prefix with registry hives, drive mappings, DLL search/override policy, user profile and per-title saves.
- Wine process/thread model and wineserver IPC using app-private Unix-domain sockets or an equivalent audited transport.
- Required Unix libraries, dynamic loader behavior, timers, shared memory, synchronization and filesystem semantics.
- Win32/NT API, PE/DLL loading, imports, relocations, TLS, unwind metadata, COM and handle semantics in existing Windows runtime owners.
- Add Proton only after Wine's console/application baseline works. Port selected Proton components and configuration; do not import Steam's Linux container, namespaces, pressure-vessel or Steam client assumptions unless independently supported and required.
- Keep Steam client/store, DRM, kernel anti-cheat and online services as separate compatibility gates.

## 4. FEXCore integration gates

1. **Licence first.** The current pinned iOS FEXCore archive contains GPL-3.0-or-later modifications inside FEXCore. Akatsubaki's live root licence is GPL-2.0-only. The existing private archive must not be linked or shipped. Use a clean, audited MIT-only FEXCore baseline with independently authored iOS adaptations, or obtain explicit compatible permissions. Do not change the app licence or import Madeira-derived GPL-3.0 code by assumption.
2. **Memory model.** The current sparse 4 KiB GuestMemory representation is not automatically compatible with FEX's host-mapped address-space assumptions. Define one coherent mapped-memory adapter or a rigorously tested FEX memory adapter. Preserve 4 KiB guest semantics while handling 16 KiB iOS host pages without widening guest permissions.
3. **Executable memory.** FEX's recompiler must use the existing Kenran Butō W^X provider and lifecycle, not a second unmanaged JIT pool. Validate writable/executable aliases, cache flushes, revocation, allocation failure, cleanup and code invalidation. If iOS denies executable memory, FEX remains unavailable unless a proven non-JIT FEX execution mode exists; retain the existing interpreter as correctness fallback.
4. **Embedding bridge.** One FEXCore context per guest process. Route syscall, signal, thunk and thread callbacks to existing Kenran Butō owners. Keep C++/Objective-C++ ABI, ownership, callback lifetime and error conversion explicit.
5. **CPU features.** Expose only x86 features implemented correctly by the pinned translator and guest runtime.
6. **Conformance.** Run upstream FEXCore tests, interpreter-vs-FEX differential guests, dynamic-loader fixtures, TLS/thread/futex/signal tests, file/socket tests, memory permission tests and repeated launch/teardown tests.
7. **Promotion.** Register FEXCore as available only after an iOS device-target build, legal dependency closure, runtime initialization, known-good x86-64 guest execution and physical-device evidence. A static archive or link probe is not a working backend.

FEXCore and Box64 remain mutually exclusive choices for a given process.

## 5. Windows graphics translation matrix

These are candidate routes, not implemented or device-verified capabilities. Query the actual Vulkan feature set at runtime and gate each backend by its exact pinned revision.

| DirectX version | Preferred route | Intermediate API | iOS/Metal status and constraints |
|---|---|---|---|
| Direct3D 8 | DXVK D3D8 → MoltenVK | Vulkan | DXVK already implements D3D8; a separate d3d8to9 stage is not required by default. DXVK's D3D8 DLL package also depends on d3d9.dll. MoltenVK feature coverage, Wine integration and licence admission must pass first. |
| Direct3D 9 | DXVK → MoltenVK | Vulkan | Preferred candidate for shader-heavy D3D9. Select a DXVK version whose Vulkan extensions/features are exposed by the target iPad. WineD3D is a fallback only if its GL backend can target an API ANGLE actually exposes; this is not a proven drop-in route. |
| Direct3D 10 | DXVK → MoltenVK | Vulkan | DXVK shares its D3D10/D3D11 implementation path. Validate formats, shader models, synchronization and extension requirements on device. |
| Direct3D 11 | DXVK → MoltenVK | Vulkan | Preferred candidate, but current DXVK 3.x expects a Vulkan 1.4-class driver and a specific extension/feature set. Do not enable it based on Vulkan instance creation alone. |
| Direct3D 12 | VKD3D-Proton → MoltenVK, only if feature-complete enough | Vulkan | High-risk later target: VKD3D-Proton expects modern Vulkan functionality, including Vulkan 1.3-class support and extensive descriptor indexing. If MoltenVK lacks any required feature, report D3D12 unsupported. |
| Direct3D 12 alternative | Custom D3D12-to-Metal runtime/RHI plus Apple's Metal Shader Converter where applicable | Native Metal | Not a ready-made wrapper. The custom layer must implement D3D12 devices, queues, resources, descriptors, command lists, barriers, fences, presentation and API semantics. libmetalirconverter only converts DXIL shader IR to Metal libraries; it does not implement D3D12. |

### Graphics admission rules

- **MoltenVK is an iOS-capable Vulkan-on-Metal candidate**, but it implements a Vulkan subset and is maintained on a best-effort/community basis after Khronos' deprecation notice. Feature-query it on the actual device.
- **DXVK 3.x is not the default first target.** Its current requirements include Vulkan 1.4-class support and extensions such as maintenance5/6, load_store_op_none, robustness2 and transform_feedback, plus descriptor indexing and scalar block layout. If iOS MoltenVK does not expose the complete feature set, keep that DXVK build disabled. Older DXVK releases have lower Vulkan requirements but still need exact compatibility and security review.
- **VKD3D-Proton is separate from DXVK.** DXVK does not provide D3D12. A MoltenVK build that can run a simple Vulkan triangle is not evidence that VKD3D-Proton can run.
- **ANGLE is not a generic WineD3D adapter.** ANGLE maps OpenGL ES to Metal. WineD3D must have a compatible GLES/EGL backend and tested behavior before this fallback can be selected.
- Keep native Metal presentation in the existing renderer. Avoid a second framebuffer/window pipeline. Define GPU resource ownership, fences, texture lifetime, resize, frame pacing and teardown before exposing a game frame.
- Start with offscreen rendering tests and deterministic pixel hashes before connecting game presentation, input and audio.

### GPL-2.0-only-compatible upstream shortlist

The candidate matrix is maintained in [GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md](GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md). It screens Box64 (MIT), clean upstream FEXCore (MIT only after removing all GPL-3.0-or-later Madeira changes), QEMU (GPLv2 with exact per-file closure), DXVK (zlib), VKD3D-Proton (LGPL-2.1-or-later), SDL2/SDL3 (zlib), ANGLE core (BSD-3-Clause) and virglrenderer (MIT). These are **candidate licence families, not integration approvals**; exact revisions, patches, submodules, generated code and linked dependencies must pass the admission checklist.

The planned DXVK/VKD3D-Proton → Vulkan → MoltenVK path remains blocked for distribution under GPL-2.0-only while MoltenVK is Apache-2.0. A compatible Vulkan-to-Metal backend or explicit permission is required. QEMU's owner-confirmed 2026-12-02 UTM issue resolution remains distinct from a fresh source-to-object-to-binary release audit.

## 6. Licensing and packaging gates

- The current FEXCore private build is affected by GPL-3.0-or-later changes and is not linkable into the current GPL-2.0-only app under the present permissions.
- Upstream MoltenVK is Apache-2.0. Apache-2.0 is not compatible with a GPL-2.0-only combined work. Do not bundle/link upstream MoltenVK unless a compatible licence path or explicit additional permission is established. A project licence change requires a separate owner decision and review of all other bundled components.
- Box64, clean upstream FEXCore, QEMU, DXVK, VKD3D-Proton, SDL2/SDL3, ANGLE and virglrenderer are tracked as candidate licence-compatible projects only; follow the exact file/dependency admission matrix in [GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md](GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md).
- Wine, Proton, shader compilers and every transitive dependency need exact-revision, file-level licence/provenance review. Preserve all notices and source-offer obligations.
- Do not copy GPL-3.0-or-later Madeira/DXMT modifications or assume the Metal Shader Converter exception grants broader rights than its text.
- Keep every unapproved backend out of release artifacts and capability reporting.

## 7. Implementation order and acceptance

The first physical iPad guest milestone remains P0 and is not displaced by Windows work.

1. Complete the current P0 no-JIT/full-system and connected Kenran Butō physical-device acceptance work.
2. Resolve a compatible FEXCore source baseline and design the single guest-memory/W^X integration boundary.
3. Extend the existing Linux dynamic loader, memory, syscall, VFS, process, signal, TLS, thread and futex owners in small tested increments.
4. Run a dynamically linked x86-64 Linux console workload through FEXCore on iOS. Verify file I/O, threads, signals, clocks, sockets, process exit and repeat-launch cleanup.
5. Add Wine and a small Windows console test program. Verify PE loading, DLL imports, Win32 file/registry/process/thread behavior and prefix persistence.
6. Add DXVK plus a legally admissible Vulkan-to-Metal backend for D3D8/9 first, then D3D10/11. Gate every API by Vulkan feature probes and real iPad graphics tests.
7. Add Proton game components after Wine and the graphics path work; add VKD3D-Proton/D3D12 only after the required Vulkan feature set is demonstrated.
8. Test real titles only after deterministic API fixtures pass. Record game version, executable hash, graphics API, settings, device/OS, frame rate, rendering correctness, audio/input and repeat-launch results.

### Required test groups

- ELF: dynamic loader, relocations, symbol versions, TLS/DTV, dlopen/dlclose and malformed dependency graphs.
- Linux ABI: syscall argument/pointer validation, errno mapping, mmap/protection, descriptor semantics, clocks, random, poll/epoll, sockets and path confinement.
- Concurrency: clone, per-thread TLS, futex contention/timeouts/interruption, signal delivery/return, cancellation and exit/reap.
- FEX: upstream conformance, differential execution against the current interpreter/native x86 oracle, CPU feature reporting, cache invalidation and W^X revocation.
- Wine/Proton: PE imports, Win32/NT API fixtures, wineserver IPC, registry, prefix migration, DLL overrides, thread/process lifecycle.
- Graphics: D3D8/9/10/11/12 feature probes, shader corpus, formats, render targets, depth/stencil, blending, barriers, descriptor pressure, synchronization and deterministic frame hashes.
- Device: signed build, physical iPad launch, guest-generated frame, touch/controller/keyboard, audio, suspend/resume, thermal/memory pressure, stop/cleanup and repeat launch.

## 8. Current implementation status

| Component | Status |
|---|---|
| Static x86-64 ELF diagnostic path | Exists; limited subset only |
| Linux dynamic loader and broad Linux ABI | Incomplete |
| iOS Darwin Linux-personality adapter for FEX | Not implemented |
| FEXCore iOS ARM64 static archives | Built privately; GPL-3.0-or-later provenance blocks app linking |
| FEXCore guest execution on iOS | Not implemented or verified |
| Wine/Proton | Not integrated |
| DXVK/VKD3D-Proton | Not integrated |
| MoltenVK | Not integrated; Apache-2.0 licence gate and Vulkan feature validation required |
| DirectX-to-Metal runtime | Not integrated |
| Physical iPad Windows game execution | Not verified |

## References

- FEXCore embedding and project scope: https://github.com/FEX-Emu/FEX/tree/main/FEXCore
- FEXCore iOS audit in this repository: [FEXCORE_IOS_PORT_AUDIT.md](FEXCORE_IOS_PORT_AUDIT.md)
- Wine/Proton: https://github.com/ValveSoftware/Proton and https://github.com/wine-mirror/wine
- DXVK: https://github.com/doitsujin/dxvk and https://github.com/doitsujin/dxvk/wiki/Driver-support
- VKD3D-Proton: https://github.com/HansKristian-Work/vkd3d-proton
- MoltenVK iOS support and licence: https://github.com/KhronosGroup/MoltenVK
- Apple Metal Shader Converter: https://developer.apple.com/metal/shader-converter/
- ANGLE: https://github.com/google/angle
