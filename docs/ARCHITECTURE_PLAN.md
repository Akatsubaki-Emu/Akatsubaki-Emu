# Akatsubaki Emu — Extended Architecture and Implementation Plan

**Product:** Akatsubaki Emu  
**Hybrid runtime:** Kenran Butō (絢爛舞踏)  
**Host target:** iOS/iPadOS on Apple ARM64  
**Status:** Architecture and sequencing reference. Planned components are not represented as implemented.

> **Verification boundary:** The current app contains a restricted static Linux ELF diagnostic route, bounded x86-64 interpreter/AOT support and a translation-cache artifact layer. General Linux userspace, Windows execution, guest graphics/audio/networking and QEMU full-system boot are not established as working on a physical iPad.

## 1. Architecture at a glance

| Layer | Main components | Responsibility | Current state |
|---|---|---|---|
| Application | Library, Import, Launcher, Console, Settings, Saves | Game management and user interface | Existing app |
| Kenran Butō runtime | Runtime coordinator, GuestMachine, Execution Router | Guest lifecycle, capability checks and dispatch | Prototype / under development |
| CPU translation | Translation Cache, AOT, Interpreter, dynamic translator interface | x86-64 execution on ARM64 | Limited diagnostic subsets |
| Guest OS | Linux ELF personality, Windows PE/Win32/NT, ARM32 route | Loader, ABI, syscalls, libraries, processes | Static ELF diagnostic route; general runtimes incomplete |
| CPU engines | FEXCore, Box64, QEMU TCG/TCI, a32rt | Workload-specific execution | Candidates; not one combined engine |
| Graphics | DXVK, VKD3D-Proton, ANGLE, Mesa, MoltenVK, Metal | Guest graphics API translation | Not integrated as a working guest path |
| Host services | Input, Audio, Networking, Storage, Display | Bridge guest workloads to iOS services | Partial interfaces; guest end-to-end support incomplete |
| Full-system VM | QEMU machine, TCG/TCI, virtual devices, UTM integration | Boot a complete guest OS/kernel | Build/integration incomplete |
| Apple platform | Darwin, UIKit, Metal, ARM64, sandbox | Native host and device integration | Native host platform |

### Overall flow

| Stage | Connected subsystem | Internal components |
|---|---|---|
| 1 | **Akatsubaki Emu — iOS/iPadOS app** | Game Library · Import · Launcher · Console · Settings · Save Management |
| ↓ | **Kenran Butō runtime** | Session lifecycle · Guest state · Capability detection · Execution policy |
| ↓ | **Execution Router** | Backend selection · validation · fallback · deterministic failure |
| ↓ | **Translation subsystem** | Translation Cache · AOT Translator · Dynamic Translator candidate · Interpreter |
| ↓ | **Guest OS layer** | Linux ELF · Windows PE/Win32/NT · ARM32 guest · compatible native ARM64 |
| ↓ | **Execution engines** | Project AOT/interpreter · one selected FEXCore or Box64 · Wine/Proton above Linux x86-64 |
| ↔ | **Host services** | Graphics · Input · Audio · Networking · Storage · Display · Clock/process services |
| ↔ | **Separate full-system route** | QEMU · TCG or TCI · Virtual CPU · Memory · Devices · Disk · Network · Guest kernel |
| ↓ | **Apple host** | Darwin · UIKit · Metal · Apple ARM64 · iOS sandbox |

Arrows describe intended ownership and flow, not proof that every connection exists.

## 2. Application and guest lifecycle

| Order | Existing owner | Responsibility |
|---:|---|---|
| 1 | Library import action | Inspect executable/package and validate format |
| 2 | GameStore | Persist the game entry and sandboxed location |
| 3 | My Games / ConsoleViewController | Display the existing console and controls |
| 4 | GameLauncher | Select runtime and create launch request |
| 5 | LinuxELFRuntime / GuestMachine | Start supported static ELF diagnostic workload |
| 6 | ExecutionBackendRouter | Query actual capabilities and dispatch |
| 7 | Guest execution | Run supported translated or interpreted instructions |
| 8 | Guest ABI / host bridge | Service supported syscalls and host requests |
| 9 | Console / storage | Deliver output, exit status and persistent data |
| 10 | Runtime teardown | Stop threads, release mappings/handles and preserve valid state |

Extend existing owners. Do not create parallel game stores, loaders, consoles, memory managers, syscall dispatchers, caches or process registries.

## 3. Kenran Butō core

| Component | Internal responsibilities | Correctness requirement | State |
|---|---|---|---|
| Runtime coordinator | Session creation, lifecycle, cancellation, stop and cleanup | Deterministic transitions and teardown | Prototype |
| Execution Router | Architecture/ABI detection, capability query, backend selection | Unavailable backends fail closed | Prototype |
| Backend interface | Guest context, start/stop, events, exit status and capabilities | Stable, versioned contract | Extend existing abstractions |
| Guest state | Registers, flags, PC, memory and thread state | Exact guest-visible semantics | Partial |
| Interpreter | Decode and execute supported x86-64 instructions | Deterministic rejection outside subset | Limited diagnostic subset |
| AOT translator | Decode, lower and generate ARM64 for bounded blocks | Preserve registers, flags, memory ordering and instruction boundaries | Limited subset |
| Dynamic translator | Runtime translation of cache misses/generated code | W^X, invalidation and safe dispatch | Port candidate |
| Fault/fallback policy | Rejection, interpreter fallback and fatal errors | Never replay after possible native side effects | Required invariant |

### Execution selection

| Condition | Router action |
|---|---|
| Valid cache entry and compatible execution provider | Load validated translation |
| Cache miss and supported offline AOT input | Translate, validate and store artifact |
| Dynamic translator fully integrated and available | Dispatch to exactly one selected engine |
| Instruction supported by interpreter | Execute in interpreter |
| Unsupported instruction, ABI, feature or permission | Deterministic error; no semantic approximation |
| Native block may already have caused side effects | Do not replay in interpreter |

## 4. Translation cache

| Internal component | Function | Validation |
|---|---|---|
| Identity/index | Locate cached artifact | Guest code identity and architecture |
| Code store | Persist generated ARM64 bytes | Format, size, integrity and ownership |
| Metadata | Record translation environment | Translator identity/version, host architecture, CPU features and guest ABI |
| Hash validator | Detect changed guest code | Recompute and verify guest hash |
| Compatibility gate | Reject stale translations | All identity/environment fields match |
| Invalidation | Remove obsolete blocks | Code-write generation and dependencies |
| Eviction | Bound storage | Never remove active mappings |
| Atomic persistence | Avoid partial cache files | Validate then atomically replace |

A cache hit is valid only when guest identity, guest/host architecture, translator version, CPU features and ABI match. Cache presence does not prove executable-memory permission or runtime safety.

## 5. CPU translation and execution backends

| Backend | Intended role | Selection boundary | Current state |
|---|---|---|---|
| Kenran Butō Interpreter | No-JIT correctness fallback | Implemented instruction/state subset only | Limited |
| Kenran Butō AOT | Project-owned x86-64 → ARM64 translation | Bounded eligible blocks; optional optimisation | Limited |
| FEXCore | Primary x86-64 Linux userspace translator candidate | One engine per process; needs Darwin/iOS adapters | Not integrated as working iOS runtime; pinned Madeira changes have GPL-3.0-or-later blocker |
| Box64 | Alternative x86-64 Linux userspace translator | Use only if measured compatibility/performance justifies it | Bridge/candidate only |
| QEMU TCG | Dynamic translation inside full-system VM | Separate VM route; iOS executable-memory constraints apply | Build/integration incomplete |
| QEMU TCI | Interpreter-based full-system CPU path | Preferred no-JIT route to evaluate first | No bootable iOS guest verified |
| a32rt | ARM32 guest execution candidate | ARM32 guests only; never x86-64 | Not integrated |
| MIR / QBE / sljit / AsmJit | IR and code-generation research | Add only for a demonstrated gap | Research candidates |
| Capstone / Keystone | Disassembly/assembly tooling | Development/test tooling; avoid duplicate production decoders | Candidate tooling |

AOT stages: executable identification → x86-64 decode → operand/feature validation → optional IR lowering → ARM64 generation → state/semantics validation → cache storage → approved executable-memory provider → dispatch. Rejection may fall back only before native side effects.

## 6. Guest operating-system personalities

| Subsystem | Linux ELF | Windows PE |
|---|---|---|
| Executable | ELF64 x86-64 | PE x86-64 |
| Loader | ELF loader and process-stack builder | PE image/section loader |
| Libraries | ELF interpreter, .so, relocations, symbol versions, TLS | DLL imports/exports and loader semantics |
| System interface | Linux x86-64 syscall ABI | Win32 and NT user-mode APIs |
| Process/thread | clone/thread, signals, futex and lifecycle | Windows process/thread and synchronization compatibility |
| Memory | Guest mappings, protection, brk, mmap, faults | PE sections, reservations, commitments and protection |
| Filesystem | Versioned Linux rootfs and sandboxed VFS | Windows drive/path mapping over sandbox storage |
| Compatibility | Kenran Butō Linux personality | Wine, then selected Proton components |
| Current scope | Restricted static ELF diagnostic path | PE inspection/loading work; not a working Windows runtime |

### Linux user-mode personality

The intended route runs x86-64 Linux userspace on native Darwin/ARM64. It is **not** a complete ARM64 Linux kernel. Required stages include dynamic ELF loading, relocations/shared libraries, TLS, process/thread lifecycle, signals/futexes, memory mapping, file descriptors and filesystem confinement, clocks/randomness, event APIs, sockets/IPC and workload-driven Linux syscalls.

### Windows compatibility

1. Complete required Linux dynamic userspace and one x86-64 engine.
2. Establish Wine's Unix-side runtime with a small Windows console workload.
3. Complete PE/DLL loading, Win32/NT APIs and required process/thread/synchronisation behavior.
4. Add selected Proton components only after Wine works.
5. Add graphical Windows workloads only after the independent graphics pipeline is validated.

Wine and Proton are not CPU emulators. PE parsing or a Wine dependency does not establish Windows game compatibility.

## 7. Graphics architecture

Graphics is independent of CPU translation. Every row is a target design and remains unavailable until APIs, shaders, dependencies, licensing and the iOS device path are verified.

| Guest API | Translation component | Host API | Presentation | Status / gate |
|---|---|---|---|---|
| Direct3D 8–11 | DXVK | Vulkan | MoltenVK → Metal only if feature-complete and licence-cleared | Not integrated; MoltenVK Apache-2.0 blocked for current GPL-2.0-only combined host |
| Direct3D 12 | VKD3D-Proton | Vulkan | MoltenVK only if all required features exist; otherwise custom D3D12-to-Metal RHI research | Not integrated; later/high-risk |
| OpenGL ES | ANGLE | Metal or supported Vulkan backend | Metal | Not integrated; dependency closure required |
| Vulkan guest | Vulkan implementation/translation | MoltenVK candidate | Metal | Not integrated; licence gate remains |
| QEMU virtual GPU | virglrenderer / Mesa candidates | Compatible host graphics API | Metal-backed renderer required | Not integrated; iOS backend unverified |
| Native application UI | UIKit / Metal | Metal | iOS display | Host presentation only, not guest graphics proof |

Supporting areas: shader conversion/reflection, SPIR-V processing, Mesa drivers, virtual GPU command transport, frame pacing, texture/buffer lifetime, synchronisation, format mapping and capability negotiation. A shader converter is not a graphics API runtime.

## 8. Full-system emulation — QEMU / UTM

This is a separate machine-level route for booting a complete guest OS and kernel. It is not Linux ELF user-mode execution and not a Windows PE process backend.

| Component | Responsibility | Acceptance requirement |
|---|---|---|
| VM manager | Configure/start/stop machine | Deterministic lifecycle and saved configuration |
| QEMU machine model | Virtual board and device topology | Reproducible supported machine profile |
| Virtual CPU | Guest architectural state | Correct CPU model and instruction coverage |
| TCG | Dynamic CPU translation | Valid executable-memory provider, W^X and device tests |
| TCI | Interpreter CPU execution | No-JIT correctness and boot baseline |
| Guest physical memory | Allocate/map guest RAM | Bounds, alignment, 16 KiB host-page compatibility |
| Interrupt/timer devices | Interrupt and time delivery | Deterministic device/timer semantics |
| Storage | Virtual disks and images | Safe import, snapshots, flush and repeat boot |
| Networking | Virtual NIC and packet backend | Sandboxed sockets and isolation |
| Graphics/display | Virtual GPU and guest display | iOS-compatible renderer and frontend |
| UTM integration | Reuse/adapt QEMU build/configuration | Source provenance, reproducible build and licence closure |

The recorded QEMU build failed during UTM dependency build. No packaged full-system runtime or physical-iPad guest boot is verified. TCI is the preferred no-JIT route to evaluate first; TCG/JIT must not be assumed available on stock iOS.

## 9. Host services

| Service | Internal components | Contract | Current state |
|---|---|---|---|
| Input | Touch, keyboard, mouse, controller mapping, SDL candidates | Timestamped events, focus, disconnect and mapping lifecycle | Partial app/host work; guest path incomplete |
| Controller integrations | Native controller APIs, DroidDeck/iDeck research | Optional mappings/HUD and device integration | Planned/optional |
| Audio | Output, mixer, resampler, buffering | Format/rate negotiation, latency, pause/stop and cleanup | Guest audio not integrated |
| Networking | Sockets, libslirp candidate, virtual NIC | Guest ABI, sandboxing, cancellation and isolation | Incomplete |
| Storage | GameStore, guest VFS, virtual disks, saves, compression | Path confinement, quotas, durability and recovery | App persistence exists; general guest filesystem incomplete |
| Display | Console, guest surface, frame pacing, Metal | Pixel format, ownership, resize, lifetime and teardown | Console output exists; guest surface unverified |
| Process/clock | Host thread and clock adapters | Guest-visible IDs, monotonic time and cleanup | Partial |
| Observability | Logs, counters, traces and crash context | Redaction, bounded output and reproducible diagnostics | Extend existing diagnostics |

## 10. Apple platform and memory constraints

- The app currently targets standard ARM64; do not describe it as an ARM64e binary.
- ARM64e/PAC diagnostics are a separate optional Akatsubaki Plus proposal, not a translator or ABI converter.
- Guest logical page size and Apple host VM page size must be handled independently; iOS devices may use 16 KiB host pages.
- Executable-memory policy, code signing, W^X transitions, instruction-cache invalidation and entitlement availability require target-device tests.
- The first-playable route must not assume an unavailable JIT entitlement.
- Simulator, hosted ARM64, source tests and IPA packaging do not prove physical-device guest execution.

## 11. Licensing and project boundaries

| Component | Licence boundary | Integration rule |
|---|---|---|
| Akatsubaki Emu host | GPL-2.0-only | Keep unchanged unless separately authorised and reviewed |
| Akatsubaki Plus | GPL-3.0-or-later | Separate project; does not relicense host/upstreams |
| Clean upstream FEXCore | MIT candidate | Audit exact clean revision; exclude GPL-3.0-or-later Madeira changes |
| Pinned Madeira FEXCore modifications | GPL-3.0-or-later affected | Do not link/ship in GPL-2.0-only combined host |
| Box64 | MIT candidate | Audit exact revision/dependencies; Darwin/iOS port required |
| QEMU | GPLv2 project-level; mixed per-file closure | Audit linked files/objects, UTM-origin changes and corresponding source |
| DXVK | zlib/libpng | Candidate subject to dependency audit and compatible Vulkan host |
| VKD3D-Proton | LGPL-2.1-or-later | Preserve notices, source and applicable relinkability obligations |
| MoltenVK / SPIRV-Cross | Apache-2.0 | Not cleared for current GPL-2.0-only combined host |
| ANGLE / Mesa / virglrenderer | Mixed project/file/dependency licences | File-level and transitive audit required |

A ZIP extension, dynamic-loading boundary or .akatsubakiPI package name does not itself establish legal separation or make an incompatible combined distribution permissible.

## 12. Delivery sequence

| Priority | Milestone | Required evidence | Exit condition |
|---|---|---|---|
| P0 | Complete connected Kenran Butō core | Source trace, regression tests, exact-main CI | Stable existing launch-to-GuestMachine path |
| P1 | Correct no-JIT interpreter and bounded AOT | Differential instruction, guest-state and cache tests | Supported static guest runs deterministically |
| P2 | Loader, memory, process startup and ABI | ELF fixtures, syscall and memory-boundary tests | Known-good static guest starts, performs I/O and exits |
| P3 | Reproducible physical iOS build | Exact-main IPA, signing/install evidence | App launches on physical iPad without unavailable entitlements |
| P4 | Physical guest execution | stdout/stderr, exit code, stop/cleanup, repeat launch and persistence | Known-good guest completes on physical iPad |
| P5 | Basic display and input | Physical guest surface and controller/touch evidence | Interactive guest session |
| P6 | Full-system QEMU TCI | Reproducible dependency build, bootable image and device boot | Complete OS boots without JIT |
| P7 | Dynamic Linux / FEXCore or Box64 | Licence-cleared engine, Darwin adapters, ELF corpus and device run | Dynamic Linux console workload passes |
| P8 | Wine then selected Proton | PE/DLL, Win32, process/thread and console tests | Small Windows console workload passes |
| P9 | Graphics, audio, networking and peripherals | API conformance, device performance and cleanup evidence | Each subsystem separately passes on device |
| P10 | Broader game compatibility | Per-title reproducible matrix and performance data | No blanket compatibility claim without evidence |

## 13. Current status snapshot

Conservative summary of the last documented evidence; refresh against current-main source and CI before treating this as a release report.

| Subsystem | Last documented status |
|---|---|
| iOS app and library | Existing |
| Static ELF diagnostic path | Restricted / experimental |
| GuestMachine lifecycle | Under development |
| Translation cache | Artifact layer implemented |
| x86-64 interpreter | Limited instruction subset |
| x86-64 → ARM64 AOT | Bounded subset |
| Dynamic ELF loader / Linux ABI | Incomplete |
| FEXCore iOS runtime | Not integrated; pinned fork has licence blocker |
| Box64 iOS runtime | Not integrated |
| Windows PE/Win32 runtime | Incomplete |
| Wine / Proton | Not integrated |
| DXVK / VKD3D-Proton / ANGLE | Not integrated |
| Guest graphics / audio | Not verified |
| Guest networking | Incomplete |
| Input/controllers | Partial |
| QEMU/UTM full-system runtime | Build/integration incomplete |
| Physical iPad guest execution | Not verified |

## 14. Documentation change control

Update the nearest existing subsystem guide instead of duplicating it. Keep English, Hong Kong Traditional Chinese and Japanese summaries aligned. Record architecture decisions, source/branch, changed paths, tests, CI, artifacts and physical-device evidence on the message board. Never turn a proposal, queued workflow, host test or IPA into a claim of physical guest execution.


## 15. Expanded upstream inventory and edition routing

The detailed, file-level screening list is maintained in [GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md](GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md). The companion [Akatsubaki Plus integration plan](https://github.com/Akatsubaki-Emu/akatsubaki-plus/blob/main/docs/plan.md) contains the optional Plus-only candidates. Keep one canonical owner per subsystem; a project appearing here is a candidate or reference, not an integrated backend.

| Subsystem | Standard Akatsubaki Emu candidates | Akatsubaki Plus candidates / external references |
|---|---|---|
| x86-64 translation and code generation | Clean MIT FEXCore baseline, Box64, Unicorn Engine, Zydis, Kenran Butō AOT/interpreter, MIR, QBE, sljit, AsmJit, Capstone, Keystone, blink, libjit, LLVM (LLVM-exception-only closure) | Madeira-modified FEXCore; Apache-2.0 a32rt ARM32 translator (Linux-host-only research); GPL-3-affected FEX forks/patches; keep one translator per guest process |
| Full-system emulation and guest devices | QEMU with audited GPLv2-compatible source/object closure, Bochs as an unselected LGPL fallback, EDK II firmware modules after per-file audit; UTM only as build/reference inputs whose Apache-2.0 files are not linked into the host | The owner-confirmed QEMU/UTM licensing issue was resolved on 2026-12-02. Keep independent exact source/object provenance, corresponding-source, signing and release-validation gates; do not reopen the resolved issue. |
| Linux and Windows compatibility | Wine LGPL-2.1-or-later subject to LGPL compliance; selected Proton components individually screened; libslirp, zstd, SDL2/3 | Madeira-specific GPL-3-affected Wine/D3D12 modifications and Plus-only patches; GPL-3-only Android runtime projects are references, not direct ports |
| Graphics and shaders | DXVK, D7VK, VKD3D-Proton (LGPL compliance), DXMT/Mullion (macOS-only Metal research), glslang BSD/MIT-compatible files, SPIRV-Headers, Vulkan-Headers MIT option, Wayland/libxkbcommon guest-side support, ANGLE BSD-3-Clause-only closure, virglrenderer, compatible Mesa files, DwarFS MIT reader | MoltenVK, SPIRV-Cross, SPIRV-Tools, Vulkan-Loader, shaderc, Vulkan-ValidationLayers and Vulkan-Tools (Apache-2.0); Apache-2.0 ANGLE components; GPL-3-affected graphics forks; DwarFS GPL-3 writer |
| Input, deck UX and XR | SDL, CAHighFPS display-pacing reference, native GameController/keyboard/touch APIs, independently authored mapping adapters | DroidDeck, iDeck, AntiMicroX, OpenXR SDK, WiVRn, OpenVINS, OpenCV and MediaPipe; WinNative/Bannerlator as Android-only design references; MeloNX as an unverified external iOS reference |
| Streaming and device integration | Native Network.framework and project-owned narrow host bridges | Sunshine and ADB only as optional interoperability/tooling candidates; StikDebug/StikJIT remain external helpers; authentication, pairing and command restrictions required |
| Packaging and storage | Project-owned sandbox storage; MIT-only DwarFS reader candidate | DroidDeck-Components as a build/pipeline reference; uruntime is MIT but Linux AppImage-only and not an iOS runtime |

**Edition boundary:** the standalone host remains GPL-2.0-only; Plus's original project code is GPL-3.0-or-later. GPL-3.0-or-later, GPL-3.0-only and Apache-2.0 candidates are assigned to Plus evaluation, not to the host. LGPL-2.1-or-later, MIT, BSD, ISC and zlib/libpng components are not automatically Plus-only; they may be considered for the standard app when their exact selected files, patches, dependencies and linking model pass review. A GPL-3.0-only dependency can constrain a Plus release containing it to GPL-3.0-only terms. AGPL-3.0 projects remain excluded unless the owner explicitly accepts the stronger network-copyleft terms. A separate repository or .akatsubakiPI archive does not prove that Plus can legally be combined with the GPL-2.0-only host.

**Platform boundary:** Linux/Android components such as Turnip, uruntime, DwarFS packaging tools, WinNative and Bannerlator are not iOS backends merely because their licence family is usable. Physical iOS ARM64 support, Apple GPU APIs, 16 KiB host pages, no-JIT operation, signing, performance and device acceptance are independent gates.
