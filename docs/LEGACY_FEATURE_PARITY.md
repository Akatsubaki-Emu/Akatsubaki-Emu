# Legacy feature parity and remaining Akatsubaki Emu requirements

**Last audited:** 2026-12-01 13:10 UTC  
**Canonical repository:** Akatsubaki-Emu/Akatsubaki-Emu  
**Canonical write target:** GitHub main; GitLab main is a downstream mirror.  
**Observed GitHub main:** 90e604d1d370abe5ffc1ee615672c651fdad515f.  
**Observed GitLab mirror main:** 5636571ac234bcecb324bf6f63fc09c2fcab9197; it includes the packed SSE2 arithmetic implementation and regression commit cd049685, but is behind GitHub main. Re-read both refs before assuming synchronization.

This document consolidates long-running requests from older Akatsubaki Emu conversations. It separates code/UI presence, host/CI verification, IPA availability and physical-device execution. The older 2026-11-27 notes and feature table below are retained as historical context and are superseded by this current snapshot.

## Current mainline snapshot — 2026-11-30 21:46 UTC

**Overall status: PARTIALLY VERIFIED.** Kenran Butō has a bounded static x86-64 Linux ELF execution path using a small validated ARM64 AOT subset with interpreter fallback. The Linux ABI now covers a substantially broader diagnostic subset, including positional/vectored file I/O, directory enumeration, descriptor flags and basic terminal ioctls. It is still not a general Linux userspace. A current installation-ready IPA and physical iPad guest execution remain unverified.

### Current implementation

- **Hybrid execution:** static ELF loading, Linux initial stack, native guest memory, x86-64 interpreter, bounded ARM64 AOT translation/cache, backend routing and interpreter fallback are integrated. This is a bounded user-mode path, not a general-purpose Linux runtime.
- **Linux syscall/file I/O:** the sandboxed guest filesystem now covers `openat`, `read`/`write`, `readv`/`writev`, `pread64`/`pwrite64`, `close`, `lseek`, `getdents64`, `stat`/`fstat`/`newfstatat`, `readlinkat`, `access`/`faccessat2`, `getcwd` and `chdir`. The bounded `fcntl` subset includes `F_GETFD`/`F_SETFD`, `F_GETFL`/`F_SETFL`, `F_DUPFD` and `F_DUPFD_CLOEXEC` (regular files; directory duplication and record locks remain unsupported). The bounded `ioctl` subset includes `TIOCGWINSZ`, `TIOCSWINSZ`, `FIONREAD` and `TCGETS`/`TCSETS`. Descriptor validation precedes guest pointer reads, and file reads restore offsets if guest-memory delivery fails. This remains a diagnostic subset, not a complete Linux ABI.
- **Canonical smoke guest:** the Core-Only workflow builds and packages a self-creating file-I/O ELF that creates/truncates `sample.txt`, writes a marker, reopens/reads it and writes the contents to stdout. The workflow's standalone Swift test targets now include `LinuxGuestFileSystem.swift`.
- **Supplemental O_APPEND guest:** a separate static ELF artifact exercises create/write, reopen with `O_APPEND`, seek to zero, append, read and stdout. It is host-verified only; see the message-board artifact record. No Akatsubaki or iPad execution is claimed.
- **Guest memory:** native C-backed memory and Swift accessors include all-or-nothing write behavior and permission preflight; file reads restore offsets if guest-memory delivery fails.
- **JIT/AOT lifecycle:** StikDebug/TXM readiness and the JIT coordinator are present. A generation token prevents stale alert presentations after asynchronous dismissal; failure handling dismisses the waiting alert before invoking callbacks. Source-contract tests are committed. Physical JIT/AOT activation remains unverified.
- **App icons:** four Icon Composer icons are packaged. Release/nightly build channels select the default/full and simple primary icons respectively, and Settings exposes all four choices using iOS alternate-icon APIs.
- **QEMU:** JIT and TCI build/audit workflows exist. The Meson source/object inventory and JIT/TCI `qemu-link.map` package copies/hashes are now checked by fail-closed audit gates. The map inventory is not yet a complete source/license-to-final-linked-object closure; qualified combined-work licensing approval remains mandatory. No distributable QEMU runtime or full-system boot is verified.
- **FEXCore:** seven pinned iOS ARM64 static archives and headers have been built/audited, and the SDK consumer-link probe passes. FEXCore is **not integrated** as a runtime backend; the 16-KiB host-page/4-KiB guest-page adapter, allocator/W^X integration, syscall, signal, thread, TLS/futex, dynamic-loader and context-lifecycle bridge remain.
- **Repository validation:** run `46519373694` on commit `6bb36b18` passed the Ubuntu workflow/native checks and **538 Python tests**. Its macOS Swift guest-runtime job was still queued at the last check. This is an earlier mainline snapshot; the current `981cb1f` head requires fresh validation. No current-main Swift pass is claimed.
- **Core-Only IPA:** previous Core-Only run `46519474692` was queued on an earlier mainline snapshot. No current-main IPA artifact, signing/install result or physical-device guest run is verified.
- **Physical device:** no guest execution on the target iPad has been independently verified. A current IPA must be built, inspected, signed/installed and exercised on-device before first-playable acceptance can pass.

### Outstanding requirements from older conversations

| Requirement | Current status | Remaining work |
|---|---|---|
| First playable iOS build | Core-Only diagnostic workflow and static guest path exist; current IPA build is queued | Produce current IPA, install/sign on physical iPad, run static guests, verify stdout/stdin/file I/O, persistence, cleanup and repeat launches |
| Full Linux OS / general Linux applications | Not complete; bounded file/terminal syscall subset has expanded | Dynamic ELF loader (`PT_INTERP`/`DT_NEEDED`), shared libraries, process/thread/signal/TLS/futex/socket/epoll ABI and broad syscall coverage |
| QEMU TCI full-system boot | Build and packaging workflows exist; runtime distribution remains gated | Complete qualified file-level/combined-work licence review, build and package TCI, boot a known-good Linux image on iPad |
| Guest graphics/input | QEMU VNC-to-Metal display and keyboard/controller routing exist in source | Verify physical guest display/input and basic interaction; static ELF console remains text-only |
| Guest audio | Not implemented in the active QEMU command/display path | Reuse the pinned UTM iOS CocoaSpice/UTMSpiceIO path, add SPICE audio socket/device wiring, package/sign frameworks and validate audio lifecycle |
| Native gamepad, USB and 3D | Partial UI/input mapping only | Native guest joystick, USB passthrough and a supported virtio-gpu/Metal 3D path |
| FEXCore primary / Box64 fallback | FEXCore archives and consumer-link probe verified; neither is an operational app backend | Complete FEXCore Darwin allocator, 16 KiB host/4 KiB guest memory adapter, syscall/signal/thread/TLS/futex/dynamic-loader bridge; benchmark Box64 only as a measured fallback |
| Windows 10 / EXE / Steam | Profiles and PE inspection exist; no working Windows process path | PE loader, imports/DLLs, Win32/NT services, Wine/Proton, DirectX translation and verified Windows boot; Steam Store webview is not the desktop client |
| ARM32 / `a32rt` | No verified integrated ARM32 runtime | Identify exact upstream source and licence; do not treat AnyPS5 as an ARM32 runtime (it is a PS5 relinker) |
| App icon selection | Implemented | Keep release/nightly primary-icon generation and all four Settings choices covered by tests |
| Butō Box | Separate standalone companion project | Keep its repo/site/docs/build independent; do not treat it as a Kenran Butō runtime subsystem |
| AltSource / Xthrx feed repository / Docusaurus site | Separate distribution and documentation infrastructure | Maintain the feed generator, deduplication/publishing and docs-site workflows separately from the emulator core |

### Current implementation order

1. **First playable iOS:** obtain the current Core-Only IPA, install it on the physical iPad, and independently verify the self-contained static ELF guests, text input/output, file I/O, persistence, cleanup and repeat launches.
2. **Basic guest interaction:** verify the QEMU VNC-to-Metal display and keyboard/controller input path on the physical device.
3. **Full-system Linux:** complete the QEMU TCI license audit, build the approved runtime, and boot a known-good Linux image without JIT.
4. **Dynamic x86-64:** integrate FEXCore against the existing guest memory/syscall architecture and benchmark it against the interpreter/AOT fallback; consider Box64 only when it provides a measured benefit.
5. **Audio and peripherals:** integrate SPICE audio, native gamepad, USB and supported 3D acceleration.
6. **Windows and other platforms:** pursue Wine/Proton, Steam client, ARM32, Android, true VR, tvOS and visionOS only after iOS guest execution is reliable.

**Status rule:** a menu option, parser, build workflow or host smoke test is not equivalent to a running guest feature. Mark an item operational only after its complete path is tested on the target device.

---

## Historical verified core progress — 2026-11-27 (superseded by the current snapshot above)

- The x86-64 interpreter implements Linux syscall 158 operations `ARCH_SET_FS`, `ARCH_SET_GS`, `ARCH_GET_FS` and `ARCH_GET_GS`, with FS/GS-based memory operands. This is segment-base support, not a complete dynamic-linker implementation. The ELF loader separately initializes one static main-executable PT_TLS module with a bounded x86-64 TCB/DTV; dynamic TLS modules and DTV growth remain unsupported.
- Native C-backed guest memory covers 256 MiB and the 384 MiB `brk`/mmap-hint regression. `brk` growth is bounded by the stack guard, not by the mmap allocation hint. `MAP_FIXED` uses replacement semantics; `MAP_FIXED_NOREPLACE` relies on the native transactional mapper to reject any already-mapped pages.
- AOT availability is a pure readiness query; first TXM arena preparation is explicit. The 32 MiB TXM executable arena tracks exact allocations and supports coalescing and concurrency tests.
- The interpreter has register-form x86 `XCHG 0x86/0x87` and, in `30a05994`, atomic memory-form 1/4/8-byte XCHG through mutex-serialized native guest memory, including cross-page operations and permission checks.
- `af00bceb` adds conservative CPUID and monotonic virtual RDTSC; `adf6a271` handles PAUSE as a no-op.
- `afda2d49` and `1678a2d5` harden and test the core-only IPA validator for iOS device platform values and reject simulator bundles/platforms.
- `8c5d6f94` fixes the static ELF program-header mapping and the native GuestMachine smoke build's C bridge; `1678a2d5` adds simulator bundle validation.
- Both static ELF diagnostic guests execute successfully on Linux x86-64 and produce their expected markers. This validates payload construction, not execution in Akatsubaki Emu on iOS.
- Kenran Butō AOT translator cache version 12 includes MOV r8,imm8 (including legacy high-byte semantics) and BSWAP 0F C8–CF. The MOV-byte decoder's malformed fallback calls were corrected in `b75c84f3`, with 15-byte/16-byte instruction-boundary regression cases; `a612ace5` updates source contracts to derive the documented version from the translator. Hosted AOT execution remains unverified.
- The 2026-11-27 ACPI shutdown work adds a generation-scoped `system_powerdown` request, removes `-no-shutdown`, waits up to 120 seconds before controlled QMP `quit`/native-stop fallback, and releases security-scoped URLs only after native cleanup. Another guest currently requires an app restart after QEMU exits; no physical guest shutdown has been tested.
- GitHub AOT validation run `45970544787` and source validation run `45970544723` passed on `3d25a637`. Core-Only IPA Build 100 run `45970545143` passed 462 Python tests and iOS ARM64 packaging. Artifact `15185346993` is a 25,423,979-byte unsigned QEMU-free diagnostic ZIP (SHA-256 `e8d3daef02b8ca653611f76f44dc258180095dd67b2ad33a5cf908c88900b328`); the IPA SHA-256 is `78f4b6e683bff941cf5fa704181f66778b8b7d386f634e0a94731f79d928b11e`. It is not a full-system VM build or physical-device evidence.
- The 2026-11-27 review of older conversations found no major unrecorded legacy feature request; the feature table below already covers the historical requirements. New engineering gaps identified are guest audio, native gamepad/USB passthrough and 3D acceleration.
- The QEMU acceleration settings and source contracts select standard TCI for the no-JIT profile while retaining legacy `QEMU TCI` identifiers; experimental TCTI remains an unselected alternative.
- The static ELF diagnostic console now has a bounded, interruptible 64 KiB stdin queue and text input field. It remains text-only and does not provide a guest framebuffer.
- `6803ae1b` repairs the malformed TCI target-list patcher; `1c9e6cfe` and `37011be3` restore the regression assertions. The isolated helper harness passed 5/5 and the patch-script integration harness passed locally; GitLab exact-main pipeline 1273 remains blocked before runner allocation by `ci_quota_exceeded`.
- GitLab exact-head pipeline IID 1245 on `1678a2d5` failed before runner assignment with `ci_quota_exceeded`; no tests ran. GitHub run `45582606913` on older `ad65030d` failed at the now-fixed ELF program-header mapping.
- GitLab and GitHub `main` both point to `0d14f9c7d169f6c864c457116b8202ca2a0f631d`. The current-head source validation, AOT, platform, core-only IPA and QEMU runtime workflows are pending/queued.

## Historical feature parity table — 2026-11-27 (superseded by the current snapshot above)

| Earlier request | Current source state | Remaining work / limitation | Priority |
|---|---|---|---|
| Launch into VM, Hypervisor, VR or OS modes | Launch setup and VM configuration expose OS profiles, a QEMU full-system backend, TCI/JIT acceleration selection and a Cardboard/VR display option | QEMU TCI is the selected no-JIT first-playable route, but its distributable runtime, physical Linux boot, display/input and persistent-disk behavior are not yet verified | P0 |
| Default Ubuntu and import a custom OS | Ubuntu profile, custom image import, QEMU disk-image path and full-system runtime selection exist | The QEMU TCI runtime still needs its licensing approval/package and a physical Linux boot; importing an image is not booting it | P0 |
| Full Windows 10, not just PE inspection | Windows 10 profile and QEMU full-system build workflow exist | No QEMU runtime artifact or physical Windows boot is verified. The current PE loader is read-only and WindowsRuntime refuses launch | P1 |
| Install and launch EXE files | Library can import PE files and inspect their headers/sections | No complete PE mapping, imports/DLL loader, Win32/NT services, Wine/Proton or runnable Windows process path | P1 |
| SteamOS support | SteamOS Gaming Mode profile uses 2 GiB/2 vCPUs on iOS/tvOS and 4 GiB/4 vCPUs on desktop | This is a resource profile, not proof that Valve's SteamOS image boots or that the Steam desktop client works; iOS memory validation may reject 2 GiB when host headroom is insufficient | P1 |
| Steam Store inside the app | iOS library has an embedded WKWebView Store route | This is the web Store, not the desktop Steam client, game installer, compatibility layer or verified purchase/download integration. tvOS Store remains a placeholder | P2 |
| Remove Dream Store | No Dream Store source reference was found in the current main tree | Already absent; no removal change is needed | Done |
| Continue last session | Session metadata and configuration restoration exist | It restores metadata/configuration, not a suspended guest CPU/RAM snapshot | P1 |
| VM/config save slots | VMSaveSlotStore persists named configuration and session metadata | It does not snapshot guest RAM, device state or arbitrary game-save contents. Add a real disk/snapshot contract and crash-safe restore | P1 |
| External drives and storage access | ExternalDriveStore uses security-scoped file URLs/bookmarks and file-level access | This is not raw USB/block-device passthrough. Validate bookmark renewal, app relaunch, disk image access and guest filesystem persistence | P1 |
| Custom resolution and FPS, including 60/120 Hz | Settings and VMConfiguration expose resolution/frame-rate preferences | End-to-end application to the active renderer/display backend and frame pacing on the physical iPad are not verified | P2 |
| Static ELF diagnostic input/display | ConsoleViewController captures stdout/stderr and accepts text input; Linux syscall `read(0, ...)` uses a bounded, interruptible 64 KiB queue | The path remains text-only with no independent framebuffer. QEMU's separate VNC-to-Metal and keyboard/controller path is the first-playable route and still needs physical validation | P1 diagnostic |
| Touch gamepad with movable/resizable controls | TouchGamepadView has edit-mode movement and pinch-based sizing; ControllerInputManager maps controller events | Touch and physical sticks/buttons are mapped to VNC keyboard/pointer events for QEMU; guests do not receive a native joystick device. Static ELF runtime input remains text-only | P1 |
| Physical controllers | GameController input mapping and controller profiles exist | Physical controller buttons/sticks map to VNC keyboard/pointer events; no dedicated native guest gamepad device is configured. Physical delivery remains unverified | P1 |
| Touch keyboard | KeyboardOverlayView provides an on-screen keyboard; VMDisplayViewController has a separate F1–F12 touch bar | Hardware-keyboard input is implemented via UIKit UIPress key-down/up/cancel routing, HID mappings, F1–F12 and held-key cleanup (`033c62d8`, `08ab0ae0`); physical focus and guest delivery remain unverified | P2 |
| Hardware keyboard and F-key bar | VMDisplayViewController maps UIKit UIPress events to VNC key-down/key-up, including F1–F12, modifiers, navigation, system keys and printable ASCII; the touch F-key bar remains | Physical-device focus, key repeat, non-ASCII layouts, key-up and guest delivery still need validation | P2 |
| Pointer lock | Pointer-lock preference exists | Guest pointer capture, unlock gestures and backend-specific pointer semantics are not physically verified | P2 |
| Motion controls and VR | Cardboard-style display mode and motion/VR settings exist; MotionInputManager maps orientation to VNC pointer movement | This is a Cardboard motion-look prototype, not a stereo renderer, 6-DoF guest pose path, OpenXR or SteamVR implementation | P3 |
| Android experiment | Android experiment toggle/settings exist; a DroidDeck port-status document is present | No Android guest loader/runtime or working Android app execution path is established | P3 |
| tvOS and Siri Remote | tvOS target and early Siri Remote interface prototype exist | VM launch and guest runtime actions remain placeholders; no tvOS guest execution is verified | P3 |
| visionOS | visionOS target is declared in project configuration | No reproducible visionOS build or guest runtime test is recorded | P3 |
| ARM64e support | Legacy Xcode project settings mention arm64 and arm64e, but current project.yml build generation targets arm64 | The active generated build path has no verified arm64e slice. Keep arm64 as the supported iOS ABI unless a specific arm64e-only requirement is demonstrated | P2 |
| GetMoreRam / extended memory | StosSign entitlement workflow and memory-budget logic exist; VMConfiguration reads available process memory and caps guest RAM conservatively | Entitlements are Apple-signing/team dependent. Free-team SideStore signing may not preserve increased-memory capability. This cannot be bypassed by the emulator | P0 |
| Translation cache / CryptoKit integrity | `TranslationCache.swift` uses CryptoKit SHA-256 for cache identity and artifact integrity; `test_translation_cache.swift` is compiled and executed by the Xcode 27 Core-Only workflow | The latest current-head Xcode workflow has not run because CI is quota-blocked; rerun the SHA-256/cache-corruption tests on the current iOS build before calling the cache validated | P1 validation |
| iOS build artifact validation | `test_core_only_ipa_validator.py` and the Core-Only workflow validate device-platform packaging and reject simulator bundles | No current-head IPA was produced; Build 101 is an older-source, QEMU-free diagnostic artifact, not a full-system release | P0 |
| UTM/QEMU standard TCI backend | QEMU runtime build/release workflows define JIT and no-JIT variants; automatic acceleration can fall back to the experimental TCTI interpreter when JIT is unavailable | Standard TCI is the selected no-JIT first-playable route (legacy TCI identifiers remain); TCTI is not selected. The complete TCI framework/dependency closure is isolated under `Frameworks/TCI`, with loader-relative runpaths, re-signing and versioned-framework/symlink tests (`e1660af8`). Native bridge mode parity rejects a JIT callback export in TCI and requires it in JIT (`71ee9407`). The QEMU runtime archive/package validation succeeded on older source `b8164935`, but artifact upload remains licensing-gated. QMP ACPI shutdown, 120-second controlled quit and post-`qemu_cleanup` security-scope release are implemented in source but not physically verified | P0 |
| Guest audio, native gamepad, USB and 3D | Touch and physical controllers map to VNC keyboard/pointer events; QEMU attaches USB keyboard/tablet and user-mode NAT | No QEMU audio device, native guest joystick, raw USB passthrough or verified virtio-gpu/virgl/Metal 3D acceleration. VNC is a 2D display/input path | P1 after first playable |
| FEXCore primary, Box64 fallback | RuntimeBackendRouter now tests FEXCore-first selection and Box64-only fallback; no concurrent translator is selected for one process | Neither dynamic translator is integrated as an operational iOS backend. FEXCore needs a Darwin core port; the BoxiOS snapshot is no-JIT and game-specific | P1 after first playable |
| Dynamic ELF and broad Linux ABI | ELF64Loader handles static ET_EXEC and self-contained ET_DYN; GuestMachine runs bounded diagnostic guests through the interpreter/AOT hybrid | PT_INTERP/DT_NEEDED, general shared-library loading, openat/getdents64, execve/clone, signal and socket/epoll ABI are not implemented. The Box64 C/Swift bridge ABI is tested, but no Box64 library is linked; FEXCore has no Darwin runtime port | P1 after first playable |
| MeloNX and SharpEmu references | Names appear in project documentation/reference material, not as integrated x86 runtime dependencies | They are separate console-emulation codebases; do not add them to Kenran Butō's x86 path without a distinct supported guest architecture and licence/architecture audit | P3/separate scope |
| Vapor and StikStore | No current source integration was found by repository search | Do not add speculative dependencies. StosSign and StikDebug are the current relevant signing/JIT integrations | P3/separate scope |
| Main/nightly iOS, tvOS and visionOS channels | Main/nightly release tags, iOS/tvOS/visionOS targets and a release workflow are declared | At the audit snapshot GitLab and GitHub `main` were synchronized at `0d14f9c7`; documentation-only commit `3a845f05` subsequently advanced GitLab while GitHub remained at `0d14f9c7`, pending mirror sync. No current-head QEMU TCI IPA or physical boot is verified | P1 |
| AltStore source and xthrx's repo feeds | Separate website/AltStore-source repository and generation workflow | This is release/distribution infrastructure, not part of the guest execution core; keep its source catalogue and Docusaurus docs separate from runtime code | P2 |

## Historical implementation order — 2026-11-27 (superseded by the current snapshot above)

1. **QEMU TCI runtime:** run the manual dual-mode QEMU build workflow and validate the no-JIT TCI variant. Complete qualified file-level and combined-work licensing review before enabling distribution.
2. **First playable iOS:** after approval, package the TCI runtime into the current iOS IPA, sign/install through SideStore, and boot a known-good x86-64 Linux image on the physical iPad with JIT disabled.
3. **Physical interaction and state:** verify VNC-to-Metal display, keyboard/controller input, virtual-disk persistence, clean stop, repeat boots and recovery after app restart.
4. **Kenran Butō user-mode path:** keep the static ELF diagnostic guests as interpreter/GuestMemory/syscall tests; complete AOT correctness and fallback coverage independently of the QEMU TCI path.
5. **Dynamic user-mode engines:** integrate FEXCore as primary and Box64 as a measured fallback only after a reproducible physical guest path exists.
6. **Windows compatibility:** add PE loading, Win32/NT services, Wine/Proton and DirectX/Vulkan/Metal only after the x86 engine and ABI layers work.
7. **Additional platforms and polish:** physically validate the implemented F-key/hardware-keyboard path, then finish pointer lock, 60/120 Hz pacing, Android, true VR, tvOS and visionOS after iOS guest execution is stable.

## Historical hard blockers — 2026-11-27 (superseded by the current snapshot above)

- The QEMU TCI release gate remains closed until qualified file-level and combined-work licensing review approves the exact QEMU/UTM/dependency closure. Do not set `QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED=true` before that review.
- GitLab pipelines 1308–1320 failed before runner allocation with `ci_quota_exceeded`; no hosted GitLab tests ran on the recent source commits. GitHub AOT/source validation and Build 100 passed on `3d25a637`; current-head workflows on `0d14f9c7` are pending/queued.
- GitLab and GitHub `main` are synchronized at `0d14f9c7`. Build 100 is an unsigned QEMU-free diagnostic IPA, not the first playable VM release. QEMU runtime archive #57 succeeded on older source `b8164935`, but upload was blocked by the licensing gate; current-head QEMU build remains queued.
- The QEMU runtime build has a full iOS-SE embed graph with optional graphics dependencies. Naively skipping ANGLE/epoxy/Vulkan/virgl/Mesa/MoltenVK/LLVM/DXMT build families would leave missing framework embeds. A safe minimal TCI profile must disable corresponding QEMU backends, prune only matching iOS-SE embeds, retain required SPICE/GStreamer/VNC/pixman/SLIRP dependencies and verify the complete Mach-O load graph.
- The static ELF runtime is a bounded user-mode diagnostic, not a full-system Linux/Windows emulator. It does not support `PT_INTERP`/`DT_NEEDED`, general shared-library loading, broad filesystem/process/thread/signal/socket syscalls or a guest framebuffer. The current AOT/interpreter path is therefore not a complete general-purpose x86-64 Linux user-mode runtime.
- FEXCore/Box64 are not operational iOS dynamic backends; the Box64 bridge ABI is tested but no Box64 library is linked, and FEXCore still needs a Darwin host port. Windows/PE, Wine/Proton, snapshots, USB passthrough, guest audio/3D and Android/VR/tvOS/visionOS guest execution remain incomplete.
- No QEMU-enabled IPA, physical iPad guest boot, guest display/input, persistent-disk test, ACPI shutdown or repeat launch is verified. Standard TCI does not require JIT/StikDebug; StikDebug 3.2.2+ is only required for optional TXM/AOT/JIT validation.

**Status rule:** an option in a menu, a parser, a build workflow or a host smoke test is not equivalent to a running guest feature. Mark each item operational only after its complete path is tested on the target device.


## Separate companion scope

Butō Box is a standalone companion project/documentation surface, not a Kenran Butō runtime subsystem. Keep its site, documentation and build/release artifacts separate from the emulator's guest-execution core; do not treat a Butō Box page as evidence of emulator functionality.
