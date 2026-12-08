# Current snapshot — 2026-12-07 20:40 UTC

**Status: PARTIALLY VERIFIED.** Canonical GitHub main at this snapshot is `b605ab2689b391f8c0e3f2aa7f4dd77277d2bc2f`, a documentation-only commit after runtime source `27c6a910`. Kenran Butō has demonstrated real static x86-64 guest execution through its hybrid interpreter/AOT test harness on a hosted ARM64 runner. The iOS ARM64 device target compiles and the QEMU-free diagnostic IPA builds. **No physical iPad/iPhone installation or guest execution has been verified.**

## Canonical source and CI evidence

- Canonical repository: [Akatsubaki-Emu/Akatsubaki-Emu](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu).
- Runtime source revision: `27c6a910a9cc3ee76fbd73e47ef63f265e177e02`; current docs-only main at this snapshot: `22a96e3afa1c0579057a47fab8097da6510be041`.
- Repository validation: [run 47906987451](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987451) — **SUCCESS**.
  - Swift guest-runtime job [146934021124](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987451/job/146934021124) — **SUCCESS**.
  - Swift/C++ guest-memory integration job [146934021750](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987451/job/146934021750) — **SUCCESS**.
  - Workflow/package validation job [146934021711](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987451/job/146934021711) — **SUCCESS**.
- Core-only iOS IPA: [run 47906987527](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527) — **SUCCESS**. Xcode 27.1 (Build 27A9275), marketing version 0.1.711, build number 711, iOS ARM64 device target, unsigned and QEMU-free.
- Actions artifact: [artifact 16099023859](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859); ZIP SHA-256 `ea703b02e82bdb087f0c353f6735320b614998ec5ac0df639f4d040c6bdbb43a`.
- IPA SHA-256: `a51123526fb870cdaf32f2aae1166e9f8747559f89e08ee3a35e4e436d2d718f`. Both the IPA and artifact ZIP checksums were independently verified. IPA metadata: ARM64 Mach-O executable, iPhone/iPad device family, minimum iOS 16.0, unsigned and without a provisioning profile.
- The Core-only workflow uploaded the IPA and full smoke kit, but the release object remains a draft; the stale-build guard prevented public prerelease publication.
- Platform compile: [run 47906987269](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987269) — **SUCCESS** for iOS ARM64 device-target, iOS Simulator, tvOS Simulator and visionOS compilation.
- Hosted ARM64 AOT validation: current-main [run 47912446426](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446426) — **SUCCESS** on docs-only main `b605ab26`, with runtime source unchanged at `27c6a910`. It ran a real static x86-64 ELF through the hybrid interpreter/AOT harness. Earlier run [47908686226](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47908686226) also passed.
- Intermediate rerun [47911452817](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47911452817) was cancelled after a newer main update; current-main run [47912446426](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446426) passed and is the latest verified evidence.
- GitHub-to-GitLab sync: [run 47912446520](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446520) — **SUCCESS**, synchronizing main to `b605ab2689b391f8c0e3f2aa7f4dd77277d2bc2f`.
- GitHub Pages: [run 47912445922](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912445922) — **SUCCESS**.
- QEMU Build & Release: [run 47906987417](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987417) — **CANCELLED**. No QEMU runtime artifact or full-system guest boot is verified.
- FEXCore iOS ARM64 build: [run 47911452242](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47911452242) — **SUCCESS** as a private research build. It is not linked or shipped because GPL-3.0-or-later modifications inside the pinned core conflict with the app's GPL-2.0-only licence; 16 KiB iOS host-page/W^X integration is also incomplete.

## Verified hosted guest execution

The successful current-main ARM64 AOT run [47912446426](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446426) verified:

- Native AOT block execution, exact-RIP side exits, differential checks and JIT revocation.
- A real static x86-64 ELF through the hybrid interpreter/AOT harness; unsupported syscall side exit returned to the interpreter.
- No-JIT fallback to the x86-64 interpreter.
- GuestMachine stop, pause/resume and cleanup.
- Guest stdin wake-up, asynchronous echo and interruption of blocked reads.
- Persistent sandbox file creation, close, reopen and readback across separate GuestMachine launches.
- ELF loading, static PIE relocations, PT_TLS initialization and repeat startup.
- Built-in Linux runtime self-test ELF: `uname`, `write`, `exit` and cleanup.

This is real guest execution on an ARM64 CI host. It does not prove that the same binary has run inside the iOS app on a physical iPad.

## Current-main implementation and regression

- Commit `2b7e6bda` added a regression proving x86-64 Linux `sched_getaffinity` must reject `cpusetsize` values 9 and 15, which are not multiples of `sizeof(unsigned long)`. The test-only commit failed at the new assertion, confirming the previous handler accepted invalid lengths.
- Commit `27c6a910` fixes syscall 204 by requiring an 8-byte minimum and an 8-byte-aligned size. The exact-head Swift guest-runtime suite passed, including the new 9-byte/15-byte `EINVAL` checks and buffer-preservation assertions.
- MOVMSKPS/MOVMSKPD, one-vCPU CPUID/topology, Linux `getcpu` and affinity, CLOCK_REALTIME pause accounting, ELF loading and GuestMachine lifecycle regressions passed in host CI.
- The virtual Linux topology remains one guest vCPU. `getcpu`, `sched_setaffinity` and `sched_getaffinity` are single-vCPU compatibility implementations; they do not add guest threads or SMP scheduling.
- The AOT cache version is 29. Hosted ARM64 AOT block execution and interpreter side exits are verified by current-main run 47912446426. Intermediate rerun 47911452817 was cancelled after a newer main update.
- FEXCore remains private research only and must not be linked or shipped from the current pin. Its GPL-3.0-or-later modifications conflict with the app's GPL-2.0-only licence; the allocator also assumes 4 KiB pages and needs 16 KiB iOS host-page/W^X adaptation.
- QEMU/UTM full-system runtime packaging and distribution remain separate from the QEMU-free Core-only IPA and are not verified.

## Smoke-kit contents

The 0.1.711 artifact bundle includes four static x86-64 Linux ELF guests and their builders/tests:

- XCHG smoke: `KENRAN_BUTO_XCHG_OK`.
- Runtime uname/write/exit smoke: `Linuxx86_64KENRAN_BUTO_RUNTIME_OK`.
- Interactive stdin/echo smoke: send `hello`; expect `KENRAN_BUTO_STDIN_ECHO:hello` and `KENRAN_BUTO_STDIN_OK`.
- Sandbox file-I/O smoke: first launch creates the file; later launches expect `KENRAN_BUTO_FILE_IO_OK` and `KENRAN_BUTO_FILE_IO_PERSISTED`.

These are guest fixtures packaged with the IPA, not proof that they have executed inside the app on physical iOS hardware.

## Physical-device acceptance boundary

| Acceptance gate | Current evidence | Status |
| --- | --- | --- |
| Current-main iOS ARM64 build | Core-only run 47906987527 built IPA from runtime source 27c6a910 | VERIFIED |
| Reproducible unsigned IPA | Artifact 16099023859; IPA and ZIP checksums independently verified | VERIFIED |
| Guest runtime/ABI regression suite | Exact-source Swift guest-runtime and Swift/C++ memory jobs passed | VERIFIED (host CI) |
| Native AOT block and hybrid static-ELF execution | ARM64-host run 47908686226 passed | VERIFIED (hosted ARM64; not physical iOS) |
| Platform target compilation | iOS device, iOS Simulator, tvOS Simulator and visionOS all passed | VERIFIED (build only) |
| Guest execution in the iOS app on a physical device | No physical-device evidence | UNTESTED |
| Sign and install on physical iPad/iPhone | Not performed | UNTESTED |
| Guest stdin/stdout, pause/resume, exit and cleanup on device | Not performed | UNTESTED |
| Repeat launch and persistent guest-file state on device | Not performed | UNTESTED |

Host-side tests, simulator builds, hosted ARM64 guest execution and unsigned IPA packaging are not substitutes for physical-device acceptance. The first-playable acceptance gate remains open until a known-good static guest executes on a physical iPad/iPhone and repeat-launch evidence is recorded.

---

# Previous snapshot — 2026-12-07 04:52 UTC

**Status: PARTIALLY VERIFIED.** A current-main unsigned iOS ARM64 Core-only IPA (0.1.699) has been built, packaged and inspected. Its Actions artifact is available from run 47751551521; the associated GitHub prerelease remains a draft from the previous workflow revision. ARM64 host CI also executed the bounded static x86-64 ELF path through the interpreter/AOT hybrid runtime. **No physical iPad/iPhone installation or guest execution has been verified.**

## Canonical source and CI evidence

- Canonical repository: [Akatsubaki-Emu/Akatsubaki-Emu](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu).
- Main commit: `204cce996dd7b816cb41edba1d8eb2d2635d7ad0`.
- ARM64 AOT validation: [run 47751551473](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551473) — SUCCESS.
- Repository validation: [run 47751551507](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551507) — SUCCESS.
- Core-only iOS IPA: [run 47751551521](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551521) — SUCCESS.
- Actions artifact: [run 47751551521](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551521) (full smoke-kit ZIP; the associated release is still draft).
- Xcode: 27.1 (Build 27A9275); marketing version 0.1.699; build number 699.
- IPA SHA-256: `6e3e4b5cce9d93746895dce3f3b04eb5540bb937dfdaa17ea4d58c5a54e00b97`.
- The IPA is unsigned and QEMU-free. QEMU/UTM full-system execution and an operational FEXCore backend are not established by this artifact.

## Verified host-side execution

- AOT cache version 29; native ARM64 block execution, all sixteen register-only CMOVcc conditions, sign-extension cases, exact guest-RIP side exits, differential checks, JIT revocation and interpreter fallback passed.
- Static ELF/PIE and native GuestMachine tests passed.
- Guest stdin/echo, pause/resume, process exit, guest-page cleanup and repeat launches passed.
- Sandbox file creation and persistence across launches passed.
- The IPA contains four smoke guests:
  - `hybrid_xchg_smoke.elf` → `KENRAN_BUTO_XCHG_OK`
  - `hybrid_runtime_smoke.elf` → `Linuxx86_64KENRAN_BUTO_RUNTIME_OK`
  - `hybrid_stdin_smoke.elf` → send `hello`; expect `KENRAN_BUTO_STDIN_ECHO:hello` and `KENRAN_BUTO_STDIN_OK`
  - `hybrid_fileio_smoke.elf` → first-launch creation, then `KENRAN_BUTO_FILE_IO_OK` and `KENRAN_BUTO_FILE_IO_PERSISTED` on later launches.

## Physical-device acceptance boundary

| Acceptance gate | Current evidence | Status |
| --- | --- | --- |
| Current-main iOS ARM64 build | Xcode 27.1 build completed | VERIFIED |
| Reproducible unsigned IPA | Run 47751551521; IPA inspected and SHA-256 recorded | VERIFIED |
| Guest loading and execution | ARM64 macOS host GuestMachine/AOT tests | PARTIALLY VERIFIED |
| Guest stdin/stdout and file persistence | Host-side smoke tests | PARTIALLY VERIFIED |
| Guest exit, cleanup and repeat launches | Host-side GuestMachine tests | PARTIALLY VERIFIED |
| Sign and install on physical iPad/iPhone | Not performed | UNTESTED |
| Guest execution on physical hardware | No device evidence | UNTESTED |
| Device/OS/build/log evidence | Build identity recorded; physical device metadata absent | PARTIALLY VERIFIED |

The IPA must be signed with SideStore or another permitted signer before installation. Host-side execution, simulator tests and IPA packaging do not substitute for physical-device acceptance.

---

# Current snapshot — 2026-12-01 13:31 UTC

**Status: PARTIALLY VERIFIED.** The static-ELF no-JIT execution path, selected SSE2 GuestMachine coverage, atomic memory operations and precise interpreter/AOT fault handling are implemented. No current IPA artifact or physical iPad guest execution is verified.

## Canonical source and CI

- Canonical repository: [Akatsubaki-Emu/Akatsubaki-Emu](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu).
- GitHub main: `860182bdfe3adc9ee3e1166e3052cbd84f9e8d03`; GitLab mirror main matches exactly.
- Repository validation `46656944887`: workflow/config validation SUCCESS; **610 Python tests PASS**; Swift guest-runtime job `142675876443` QUEUED.
- Kenran Butō AOT validation `46656944881`: QUEUED.
- Core-only unsigned iOS IPA `46656944912`: QUEUED.
- The latest platform compile and release runs remain queued on earlier source commits; no IPA has been produced or inspected.
- The `xcode-27` GitHub-hosted runner is valid. The outstanding macOS jobs are waiting for runner capacity, not an invalid runner label.
- QEMU/UTM full-system distribution remains blocked by the separate GPL-2.0-only compatibility review.

## Kenran Butō execution path

- The first-playable route is a bounded static x86-64 Linux ELF through `ELF64Loader`, `GuestMachine`, the Linux syscall subset, native guest memory and the x86-64 interpreter.
- The interpreter remains the required stock-iOS no-JIT path. ARM64 AOT is optional, narrower than the interpreter, and must fail back safely when executable memory is unavailable.
- AOT memory-fault exits now require `exitRip == instructionAddress + guestBytesConsumed`. Overflow or inconsistent native state fails closed; valid faults retain the exact faulting guest RIP. Regressions cover both valid and invalid executor reports.
- The AOT translator ignores the legacy 66 operand-size prefix on BSWAP; REX.W alone selects 64-bit width. 32-bit and 64-bit encoded-output tests cover this.
- CMPXCHG and XADD support 8/16/32/64-bit operands. Memory-form CMPXCHG performs a write cycle on both comparison outcomes: writable mismatch writes back the old destination and updates the accumulator; read-only mismatch faults without committing guest registers or flags. The native x86-64 oracle covers 11 cases.
- Centralized interpreter memory-fault exits restore RIP to the faulting instruction. Read-only RMW, unmapped data-read and page-boundary instruction-fetch tests cover precise faults.
- The read-only RMW regression table contains 34 cases, including dword NEG/INC/DEC/SHL/ADD/BTS/BTR/BTC/SHLD/SHRD variants.
- The no-JIT GuestMachine static ELF fixture executes 24 packed SSE2 operations, including logical, arithmetic, shuffle, unpack and PCMPEQ/PCMPGT operations. It checks all 24 output slots, the stdout marker, zero native AOT invocations with JIT unavailable, and guest-page cleanup.
- CPUID intentionally does not advertise SSE2 because the interpreter implements a selected subset rather than the complete SSE2 instruction set.

## iOS readiness boundary

- The app source contains the Import Game / Executable → My Games → Console route through `GameLauncher`, `LinuxELFRuntime` and `GuestMachine`, including stdout/stderr, stdin, pause, resume and stop.
- StikDebug/LocalDevVPN acceleration is optional. It is not a stock-iOS prerequisite; no JIT/executable-memory capability must still run through the interpreter.
- FEXCore has a verified iOS ARM64 static-library build but is not linked as an operational app backend. Box64 is not packaged as a verified runtime. Wine/Proton, Windows PE execution, general dynamic Linux loading, asynchronous signal delivery and full guest thread lifecycle, broad networking, general 3D graphics/audio and broad input remain incomplete.
- QEMU/UTM full-system execution and distribution remain behind the separate licensing gate.

## First-playable acceptance gates

1. Produce and inspect a reproducible current Core-only iOS IPA.
2. Sign and install it on the physical iPad through the supported sideloading route.
3. Import and run a known-good static ELF with JIT unavailable; capture stdout and guest exit status.
4. Verify stdin round-trip, pause/resume, stop, memory cleanup and repeated launches.
5. Verify persistent guest-file state across launches without re-importing.
6. Record device model, iPadOS version, IPA SHA-256, guest SHA-256, logs and independent evidence.

**The 610 Python-test pass, native x86-64 oracle, queued Swift/AOT jobs, host-side GuestMachine tests and source-level JIT integration do not establish physical iOS guest execution.**

---

# Current snapshot — 2026-12-01 13:30 UTC

**Status: PARTIALLY VERIFIED.** The no-JIT static-ELF path, selected SSE2 interpreter coverage, packed compare GuestMachine fixture, CMPXCHG/XADD and memory-fault precision work are implemented at source level. No current IPA or physical iPad guest execution is verified.

## Canonical source and validation

- Canonical repository: [Akatsubaki-Emu/Akatsubaki-Emu](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu).
- Observed GitHub main: `08acb88c1b4ae5ba10eb5206bccce07195d48f08`; GitLab mirror main matched exactly. Sync run `46656745832` SUCCESS.
- Current-head repository validation: `46656745887`, QUEUED.
- Current-head Kenran Butō AOT validation: `46656745994`, QUEUED.
- Core-only unsigned IPA build: `46656679841`, QUEUED on app-source commit `9bd5182c`; subsequent `08acb88c` is an AOT translator test-only change.
- Platform compile validation: `46656679919`, QUEUED on `9bd5182c`.
- Full release workflow: `46656680155`, QUEUED on `9bd5182c`; The owner-confirmed QEMU/UTM licensing issue is resolved; automated source/dependency policy and runtime packaging validation remain required.
- The latest successful repository Python suite ran **610 tests, OK** on `5eac4252`, including the native x86-64 CMPXCHG oracle. That result predates the current BSWAP AOT test commit; current-head validation is queued.
- GitHub-hosted `xcode-27` is a valid runner image. The macOS jobs are waiting for runner capacity; this is not evidence of an invalid runner label.

## Kenran Butō execution path

- The first-playable route is static x86-64 Linux ELF through `ELF64Loader`, `GuestMachine`, the Linux syscall subset, native guest memory and the x86-64 interpreter.
- The ARM64 AOT translator remains deliberately narrower than the interpreter. Unsupported instructions fall back to the interpreter; AOT is optional and must not be required for a guest to start.
- AOT BSWAP now ignores the legacy 66 operand-size prefix while REX.W alone selects 64-bit width. Regression cases cover 32-bit and 64-bit BSWAP encodings with 66.
- The interpreter supports CMPXCHG and XADD for 8/16/32/64-bit operands. Memory-form CMPXCHG performs a destination write cycle on both comparison outcomes: writable mismatch writes the old value back and updates the accumulator; read-only mismatch faults without committing registers or flags. The native x86-64 oracle covers 11 cases.
- Centralized memory-fault exits restore guest RIP to the faulting instruction. Read-only RMW, unmapped data-read and page-boundary instruction-fetch regressions cover precise fault state.
- The read-only RMW regression table contains 34 cases, including direct 32-bit NEG/INC/DEC/SHL/ADD/BTS/BTR/BTC/SHLD/SHRD forms. Exact-head Swift execution remains queued.
- The no-JIT GuestMachine static ELF fixture now executes 24 packed SSE2 operations, including logical, arithmetic, shuffle, unpack and PCMPEQ/PCMPGT operations. The test checks all 24 result slots, output marker, zero native AOT invocations with JIT unavailable and guest-page cleanup. Exact-head Swift/AOT execution remains queued.
- CPUID intentionally does not advertise SSE2 because the interpreter currently implements a selected subset, not the complete SSE2 instruction set.

## iOS readiness boundary

- The required stock-iOS route is the interpreter with JIT unavailable. The StikDebug/LocalDevVPN acceleration route is optional and is not a prerequisite for the first playable.
- The app source contains the Import Game / Executable → My Games → Console route through `GameLauncher`, `LinuxELFRuntime` and `GuestMachine`, including stdout/stderr, stdin, pause, resume and stop.
- The Core-only IPA and platform device build have not yet produced a verified artifact in this run set. No signed install or physical iPad execution is claimed.
- FEXCore has a verified iOS ARM64 static-library build but is not linked as an operational app backend. Box64 is not packaged as a verified runtime. Wine/Proton, Windows PE execution, general dynamic Linux loading, full guest signals/thread lifecycle, broad networking, general 3D graphics/audio and broad input remain incomplete.
- QEMU/UTM full-system execution and distribution remain behind the separate licensing gate. A TCI-only review does not clear the complete QEMU runtime distribution.

## First-playable acceptance gates

1. Produce and inspect a reproducible current Core-only iOS IPA.
2. Sign and install it on the physical iPad through the supported sideloading route.
3. Import and run a known-good static ELF with JIT unavailable; capture expected stdout and guest exit status.
4. Verify stdin round-trip, pause/resume, stop, memory cleanup and repeated launches.
5. Verify persistent guest-file state across launches without re-importing.
6. Record device model, iPadOS version, IPA SHA-256, guest SHA-256, logs and independent evidence.

**Host-side GuestMachine tests, native x86-64 oracle runs, source-level JIT integration, queued CI and simulator builds do not establish physical iOS guest execution.**

---

# Current snapshot — 2026-12-01 13:28 UTC

**Status: PARTIALLY VERIFIED.** The core now has interpreter CMPXCHG/XADD support across 8/16/32/64-bit operands, Intel-correct memory writeback on failed CMPXCHG, selected SSE2 packed operations and no-JIT GuestMachine static-ELF fixtures. There is still no verified current IPA or physical iPad guest execution.

## Source and validation state

- **Source behavior validated:** GitHub main at this read-back `5eac4252a78b902a26cc4baccb16f62df41f23e0`; GitLab application mirror matched. The latest mainline also contains the precise memory-fault RIP restoration and its source-validator correction.
- **Repository validation:** run `46656284165` passed workflow/config checks and all **610 Python tests** on `5eac4252`. Swift guest-runtime job `142673524112` remained QUEUED at the last read-back.
- **CMPXCHG hardware oracle:** eight native x86-64 cases cover LOCK/unlocked, readable/writable, match/mismatch behavior. The Python suite includes the oracle; the earlier `-Werror=unused-result` failure was fixed in `dbb77c98`.
- **AOT validation:** run `46656284315` remained QUEUED.
- **Core-only IPA:** run `46656115584` remained QUEUED on the app-source snapshot containing the current interpreter and no-JIT GuestMachine fixtures. The broader iOS platform validation run `46656284454` also remained QUEUED. No IPA artifact has been produced or inspected.
- **GitHub-to-GitLab sync:** run `46656284075` succeeded; GitHub and GitLab main both read back at `5eac4252`.
- **Runner:** `xcode-27` is a valid GitHub-hosted runner, not a misspelled self-hosted label. Its image includes Xcode 27.1/27.2 and the iOS 27.2 SDK ([image manifest](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)). The outstanding wait is runner capacity ([runner issue](https://github.com/actions/runner-images/issues/14404)), not a reason to downgrade the SDK.

## New no-JIT guest coverage

- The interpreter executes CMPXCHG (`0F B0/B1`) and XADD (`0F C0/C1`) for byte, word, dword and qword widths, including REX and 16-bit operand-size override.
- Memory-form CMPXCHG performs a write cycle on both comparison outcomes. A writable mismatch writes the old destination back and copies it into the accumulator; a read-only destination faults even on mismatch. Register and EFLAGS updates are committed only after a successful memory write.
- The current runtime schedules one guest thread. LOCK-prefixed memory operations are supported in that single-thread execution model; guest thread lifecycle and multi-thread synchronization remain unsupported.
- `GameLauncher` routes Linux ELF through `LinuxELFRuntime`, which constructs `GuestMachine` with a real `KenranButoAOTExecutor`. On physical iOS, that executor requires the configured JIT protocol, `get-task-allow`, a ready standard/StikDebug session and prepared executable memory. `X86_64Interpreter.run` refreshes availability before each batch and invokes the translator only when the gate succeeds; otherwise it continues in the interpreter. This is source-level verified, not a physical-device result. The current so-called AOT block translator compiles guest blocks at runtime and is not build-time precompiled ARM64 code; stock iOS without JIT therefore relies on the interpreter.
- A built-in static ELF GuestMachine fixture executes LOCK CMPXCHG and LOCK XADD with the AOT/JIT executor unavailable, then checks the resulting guest-memory values and output marker. The Swift job remains queued, so this fixture is implemented but not yet CI-verified.
- Selected SSE/SSE2 fixtures cover scalar moves, packed arithmetic/logical operations, PSHUFD/PSHUFLW/PSHUFHW and selected PUNPCK operations. CPUID still intentionally does not advertise SSE2.

## First-playable gates still open

1. Produce and inspect a current unsigned iOS IPA from the Core-only workflow.
2. Sign and install it on the physical iPad using the supported sideloading path.
3. Run a known-good guest on that device with JIT unavailable and record independent evidence.
4. Verify stdin, pause/resume, stop/cleanup, repeated launches and persistent guest state.
5. Add basic graphics and input after reliable guest execution.

**Do not interpret host-side GuestMachine tests, native x86 oracle runs or queued CI jobs as physical iOS verification.**

---

# Current snapshot — 2026-12-01 13:09 UTC

**Status: PARTIALLY VERIFIED — the bounded static-ELF no-JIT path and expanding interpreter/AOT subsets are present; no physical-iPad guest execution or current-main IPA is verified.**

## Canonical repository and current CI

- Canonical repository: [Akatsubaki-Emu/Akatsubaki-Emu](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu).
- Observed GitHub `main`: `90e604d1d370abe5ffc1ee615672c651fdad515f`.
- GitHub-to-GitLab sync: run [46652796362](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46652796362), queued on the observed main commit.
- Core-only iOS IPA: run [46652796549](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46652796549), queued on the observed main commit. No current-main IPA artifact is verified.
- Kenran Butō AOT validation: run [46652796218](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46652796218), queued on the observed main commit.
- Repository validation: run [46652796214](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46652796214), queued on the observed main commit.
- The latest platform compile run visible at this snapshot is [46652729099](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46652729099), queued on the earlier `d6425f3` mainline commit; it is not an exact-head device build.
- The Python suite completed **609 tests, OK** on commit `73112931e2d6b86a4dbc01afdb0ae86a02e0cb7d`. That result predates later packed SSE2 arithmetic and GuestMachine tests. Exact-head Swift/AOT validation remains queued.
- QEMU full-system publication remains blocked by the separate GPL-2.0-only/link-closure review. A TCI-specific licence check does not clear the complete QEMU runtime distribution gate.

## Kenran Butō implementation now present

- **Scalar SSE:** legacy MOVSS/MOVSD register-merge, memory-load and exact-width store semantics have regression coverage. A GuestMachine fixture verifies the scalar-SSE interpreter path and AOT side-exit behaviour.
- **SSE2 logical operations:** PXOR, PAND, PANDN and POR operate on XMM state. Regression cases cover PAND/PANDN/POR with register and guest-memory sources, exact 128-bit results and unchanged RFLAGS.
- **SSE2 packed integer arithmetic:** PADDB/PADDW/PADDD/PADDQ and PSUBB/PSUBW/PSUBD/PSUBQ operate on 8/16/32/64-bit lanes. Tests cover both register and guest-memory sources, modulo lane arithmetic and flag preservation. This remains a selected SSE2 subset; CPUID intentionally does not advertise SSE2.
- **AOT fallback safety:** post-invocation ABI/result validation failures fail closed instead of retrying a potentially partially executed block. A preflight denial before the generated entry point runs restores state and safely falls back to the interpreter.
- **AOT scope remains deliberately narrow:** general arithmetic, guest-memory operations, branches/calls/returns, syscalls, SIMD, atomics, relocations and cross-block control flow remain outside the translated subset and use interpreter fallback or remain unsupported.
- **Static ELF process setup:** the first-playable input remains static x86-64 ELF (`ET_EXEC` and supported self-contained static PIE). The loader does not yet implement `PT_INTERP`, `DT_NEEDED`, general shared-library loading or a general Linux dynamic linker.

## iOS execution boundary

- The app has one persistent Import Game / Executable → My Games → Console path through `GameLauncher`, `LinuxELFRuntime` and `GuestMachine`. Stdout/stderr, text input, pause, resume and stop are connected.
- The interpreter is the required no-JIT path. AOT is optional and must not be required for a guest to start. StikDebug/LocalDevVPN is an optional acceleration route, not a stock-iOS execution prerequisite.
- The StikDebug/JIT coordinator, TXM/SPTM protocol selection, W^X arena and callback lifecycle are integrated at source level. They are **not verified on physical iPad hardware**; the user's iPadOS 27.2 pairing and AOT arena path still need device validation.
- The bounded Linux ABI remains incomplete: asynchronous/pending signal delivery, broad clone/thread lifecycle, blocking futexes, robust mutexes, dynamic TLS modules, sockets/networking and many syscalls remain outstanding.
- FEXCore is not linked as an operational app backend. Box64 is not packaged as a verified runtime. Wine/Proton, Windows PE execution, DirectX/Vulkan/Metal translation, general graphics/audio and broad interactive input are not available as verified guest features.
- Apple's `com.apple.security.cs.allow-jit` / `MAP_JIT` documentation describes the macOS Hardened Runtime and must not be treated as an iOS provisioning entitlement. Stock iOS must retain the interpreter path when executable-memory access is unavailable. Apple TN2415 defines `get-task-allow` as debugger-attach permission, not JIT permission ([Apple TN2415](https://developer.apple.com/library/archive/technotes/tn2415/_index.html)). Akatsubaki's iOS JIT path separately checks the JIT protocol/session and executable-memory provider. On iOS 27.x, the current StikDebug setup text requires StikDebug 3.2.2 or newer; the interpreter fallback does not require StikDebug or JIT.

## Remaining first-playable acceptance gates

1. Complete and retain a reproducible current-main Core-only iOS IPA build.
2. Sign and install that IPA on the physical iPad using the available sideloading route.
3. Import a known-good static ELF once and launch it without JIT, verifying the expected stdout marker.
4. Verify keyboard/stdin round-trip, pause/resume, clean stop and guest-memory cleanup.
5. Launch the same Library entry again and verify the persistent guest-file marker without re-importing it.
6. Record device model, OS, IPA hash, guest hash, logs and repeat-launch evidence. Only then claim physical-device execution or publish device-side performance measurements.

**Current status remains PARTIALLY VERIFIED.** Host-side tests, static ELF construction, source-level JIT integration and queued iOS packaging do not establish guest execution on a physical iPad.

---
# Current snapshot — 2026-12-01 10:58 UTC

**Status: PARTIALLY VERIFIED — no physical-iPad execution is claimed.**

## Canonical repository and CI state

- Canonical repository: [Akatsubaki-Emu/Akatsubaki-Emu](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu)
- Observed GitHub \`main\`: \`7357074370a2972b540a7a269f7bde612dd53652\`.
- GitHub-to-GitLab sync for this exact commit: run [46631815244](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46631815244), IN PROGRESS. The preceding sync for \`d0ad8c894d938c996a8f6dc92de4337d988006e0\` succeeded.
- Core-only iOS IPA: run [46631741440](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46631741440), QUEUED on \`27604ae40b4947c2e671a0a1d111a9493e03506d\`. The intervening mainline changes are QEMU repeat-boot test changes; the app-source build still requires the run to complete.
- Kenran Butō AOT validation: run [46631804123](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46631804123), QUEUED on \`df17b7f8bf\`. It includes the current static-ELF and GuestMachine regression path; the later mainline change is QEMU-specific.
- Ubuntu repeat-boot guest: run [46631815205](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46631815205), IN PROGRESS on this snapshot's main commit.

## Newly implemented persistent guest state check

The fourth core-only smoke guest, \`hybrid_fileio_smoke.elf\`, now verifies state across separate launches rather than only a same-process readback:

1. First launch uses \`openat(O_CREAT|O_EXCL)\`, creates \`/sample.txt\`, writes \`KENRAN_BUTO_FILE_IO_OK\\n\` and emits \`KENRAN_BUTO_FILE_IO_CREATED\`.
2. The next launch observes \`-EEXIST\`, opens the existing file read-only, writes its original contents to stdout and emits \`KENRAN_BUTO_FILE_IO_PERSISTED\`.
3. The native \`GuestMachine\` smoke harness launches the same ELF twice against the same sandbox directory, verifies the contents remain unchanged and checks guest-page cleanup after both launches.

The standalone guest builder and regression test are committed. Local structural assertions passed; \`readelf -h -l\` confirmed ELF64/x86-64 with separate RX and RW load segments. Two separate native Linux chroot executions passed: first-run creation and second-run readback. These host checks do not substitute for the pending Swift GuestMachine CI or physical iOS test.

The core-only IPA build metadata and [test instructions](CORE_ONLY_IOS_TEST_BUILD.md) now tell the device tester to import the ELF once and launch the same Library entry twice. Re-importing would create a new per-game sandbox and invalidate the persistence check.

## iOS execution readiness

- The core-only target is the first-playable route: an iOS ARM64 app with the static x86-64 ELF loader, Linux syscall/filesystem layer, interpreter fallback, console output and keyboard input. It does not bundle QEMU.
- The interpreter path does not require host JIT entitlements. AOT/JIT acceleration remains optional and must not be a prerequisite for guest execution. StikDebug/LocalDevVPN activation is an optional acceleration route, not the only route.
- Static \`PT_TLS\` initial-block/TCB setup, static PIE relocations, RELR/RELA validation, RELRO and W^X checks are implemented. Dynamic \`PT_INTERP\` loading, dynamic TLS modules, broad signal/thread/futex support, wider Linux syscall coverage, graphics/audio translation and general userspace compatibility remain incomplete.
- The UI currently provides a text-console execution path. Basic graphics/audio and broader interactive device input are not yet verified.
- No A16/iPadOS physical-device install, guest execution, repeat app launch or persistent app-sandbox test has been independently verified. The next acceptance gate is to install the produced IPA on the physical iPad, import the smoke ELF once, verify console output/input, relaunch the same Library entry and confirm the persistence marker.

## No-JIT alternatives and third-party integration gates

- QEMU TCI is a JIT-free fallback but is expected to be slow; UTM's threaded TCI is a separate experimental variant and must be benchmarked before adoption.
- FEXCore and Box64 are dynamic-recompiler/JIT-oriented projects, not drop-in no-JIT replacements for the current interpreter.
- AOK VM's precompiled ARM64 gadget approach is a candidate for a future no-JIT acceleration backend. No code has been copied; file-level licence review and a measured integration prototype are still required.
- The verified Apache-2.0 candidate is [`zw3rk/a32rt`](https://github.com/zw3rk/a32rt) at commit `74f7e2e972de39ca344a3502189fdccd28b5c2ce`. It targets AArch32 Linux ELF and 32-bit iOS Mach-O guests; it is a separate ARM32 path, not a replacement for x86-64 QEMU TCI.
- Wine/Proton and Windows guest support are not implemented. QEMU runtime distribution remains blocked by the separate GPL-2.0-only compatibility review; the QEMU path must not be bundled or published until that gate is resolved.

## Remaining first-playable acceptance gates

1. Complete and retain a reproducible core-only iOS IPA build artifact.
2. Install it on a physical iPad A16/iPadOS 27.2 using the user's available sideloading route.
3. Import and execute a known-good static ELF without relying on JIT.
4. Verify stdout, keyboard input, clean stop, repeated launches and persistent guest files.
5. Record device, OS, build hash, guest hash, logs and repeat-launch evidence.
6. Only then begin graphics/input expansion and device-side performance benchmarking. No A16 throughput number is published yet; host chroot validation is not a performance benchmark.

## Other remembered project requirements deferred behind first playable

The earlier requirements audit still includes the AltSource aggregation/publishing pipeline (including the 6,000-source target), the docs-site migration and styling, selectable full/nightly app icons, Butō Box documentation/repo integration, and branch/PR cleanup. These must be audited against current repository state after the physical guest-execution gate; do not duplicate already-landed implementations or interrupt the first-playable path.

---

# Previous snapshot — 2026-11-30 21:31 UTC

**Canonical repository:** `Akatsubaki-Emu/Akatsubaki-Emu`  
**GitHub main:** `836dc4d28d10439c71a9a3e1e5b3055c7d1fecda`  
**GitLab mirror main:** `cdf9d9af17bd495bd7568932500b590be69c1a3d` (two commits behind GitHub at this read-back; GitHub's two-commit delta touches `scripts/tests/test_qemu_command_builder.swift` and `scripts/validate-qemu-source.py`). GitHub remains canonical. Do not force-push or manually overwrite the mirror.

## Current acceptance status

**PARTIALLY VERIFIED — the bounded static x86-64 Linux ELF diagnostic path and its host tests exist, but the current-main iOS build has not yet been revalidated and no physical-iPad guest execution is established.**

### Fresh CI evidence and stale-run diagnosis

- **Core-Only IPA run `46431318204`: FAILED on an older source snapshot.** The Python suite completed with 527 tests passing, then the standalone Swift interpreter harness failed to compile `LinuxGuestFileSystem.swift`: two calls passed `Bool` where the macOS SDK requires `ObjCBool` (the `openAt` directory check and the `isDirectory` helper). The run's source predates the current canonical main. Current GitHub main was read back and both sites now use `ObjCBool(false)`, with `.boolValue` at the helper boundary. This is a source-level correction, **not** evidence that a current-main IPA has built.
- **QEMU runtime run `46432033872`: FAILED on stale commit `ee37cc4a`.** Meson rejected `-Daudio_drv_list=spice`; QEMU 10.0.12 does not list SPICE as an audio-driver-list value. Current canonical main's `scripts/patch_utm_qemu_ios.py` no longer passes that invalid option and documents SPICE as its own `CONFIG_SPICE` backend. The old run must not be treated as a current-main QEMU result.
- **Repository validation run `46432266977`:** the workflow-validation/Python job succeeded; the standalone Swift guest-runtime job was still queued at the latest status read. Its result is not a complete current-main validation.
- **Current-main CI:** the combined status query for `836dc4d` returned no status entries. No current-main Core-Only IPA, AOT validation, or QEMU runtime result is claimed in this snapshot.

### Runtime and platform boundary

- Kenran Butō has a bounded x86-64 interpreter, a bounded x86-64-to-ARM64 AOT subset, translation cache, fallback and static ELF launch path. Unsupported AOT instructions side-exit to the interpreter. This is not a production-complete x86-64 backend.
- The Linux guest loader accepts ET_EXEC and self-contained static ET_DYN images with limited relative relocations. It does not implement `PT_INTERP`, `DT_NEEDED`, a general dynamic linker or shared libraries. The loader does initialize one static main-executable `PT_TLS` module with a bounded x86-64 TCB/DTV; dynamic TLS modules and DTV growth remain unsupported.
- The syscall/filesystem implementation is a diagnostic subset. Asynchronous/pending signal delivery, clone/thread scheduling, dynamic TLS module loading, DTV growth, per-thread TLS allocation, futexes, robust mutexes, sockets/networking and broad Linux ABI coverage remain absent.
- FEXCore's seven iOS ARM64 static archives were built previously, but FEXCore is **not linked or operational** as an app backend. Its 16-KiB host-page/4-KiB guest-page adapter, allocator integration, syscall/signal/thread/TLS/futex bridge and dynamic loader are still required. Box64 remains an audited candidate, not an integrated fallback. Do not mark either backend available based on archive presence.
- Windows PE inspection is not Windows execution. A usable Windows path still needs a PE/DLL loader, Win32/NT services, Wine/Proton and graphics translation. Wine/Proton and production 3D translation are not integrated.
- The first full-system playable route remains QEMU's iOS ARM64 standard TCI no-JIT build. The owner confirmed the QEMU/UTM licensing issue resolved on 2026-12-02. Runtime publication still requires the generated GPL-2.0-only policy check, complete JIT/TCI source/object and linked-dependency inventories, corresponding-source packaging and IPA legal validation.
- QEMU's VNC-to-Metal display and keyboard/controller routes are present in source; the custom static-ELF console is text-oriented. Neither path has current physical-iPad guest-boot/input evidence.
- StikDebug/TXM JIT/AOT activation remains source-level only until a supported physical iPad session is recorded. A JIT-free interpreter/standard TCI path remains necessary.

### Required next acceptance steps

1. Run the Core-Only iOS build and Kenran Butō AOT validation against the current GitHub `main` after this evidence refresh; inspect their own source SHAs, complete logs and IPA metadata.
2. Resolve any current-main compile/link failures without weakening fail-closed validation or QEMU licensing checks.
3. Complete the FEXCore guest-memory/ABI/loader/thread/signal adapter or retain the interpreter-only diagnostic scope honestly; do not substitute an unintegrated library.
4. Complete the QEMU JIT/TCI source/object/link closure inventory and obtain qualified licensing approval before runtime publication.
5. Sign/install the current IPA on a physical iPad, execute the known-good static guest and (for the full-system milestone) boot a known-good Linux image through standard TCI; verify display/input, stop/restart, cleanup and persistent guest state.

**No physical-device execution, current-main IPA, distributable QEMU runtime, general dynamic Linux runtime, or Windows/game compatibility is claimed.** The February–May 2027 first-playable estimate remains an unverified planning target, not a promise.

---

# Current snapshot — 2026-11-29 00:34 UTC

**Canonical repository:** `Akatsubaki-Emu/Akatsubaki-Emu`  
**GitHub main:** `5372e29988c0e0fb33b8d206b488eabe7d084b70`  
**GitLab mirror main:** `5372e29988c0e0fb33b8d206b488eabe7d084b70` (matched at last read-back).

## Current acceptance status

**PARTIALLY VERIFIED — the bounded static x86-64 Linux ELF execution path is implemented and host-tested; an installation-ready replacement IPA and physical-device execution are still pending.**

- Kenran Butō routes supported guest blocks through the validated static AOT subset and falls back to the x86-64 interpreter for unsupported blocks. The Linux syscall ABI is still a bounded diagnostic subset, not a complete general-purpose Linux runtime.
- AOT capability is refreshed at launch and exposed only when the active provider can activate. A prepared StikDebug TXM arena remains usable after debugger detachment; an unprepared arena still requires a ready session. Capability probing does not allocate or prepare TXM. Source fixes include commits `654b8ba7` and `cb91b590`; current AOT validation run `46206711373` is queued.
- **Core-Only IPA artifact #127 is NOT INSTALLATION-READY.** Run [`46203304902`](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/46203304902), artifact `15286379401`, produced an unsigned ARM64 iOS IPA and three static x86-64 Linux ELF smoke guests, and all 25 workflow steps passed. Subsequent direct Info.plist inspection found that the IPA lacks `CFBundleShortVersionString` and `CFBundleVersion`; do not install or present this artifact as a usable app.
- **Bundle version metadata source fix is committed; replacement IPA pending.** Commit `a49dc11b` adds XcodeGen defaults, passes the diagnostic marketing version and GitHub run number into `xcodebuild`, records them in build information, and validates presence, numeric format and exact values. The replacement Core-Only build is run `46206711383` on commit `51ccb65a`; it is queued. Its CoreOnly-scoped freshness check ignores QEMU-only licensing/audit commits but still invalidates on app source, project, icon or shipped smoke-guest changes.
- The old artifact's three guest files are independently verified static x86-64 ELF executables: `hybrid_xchg_smoke.elf`, `hybrid_runtime_smoke.elf`, and `hybrid_stdin_smoke.elf`. They are useful test inputs, not proof of an installable app or physical-device execution.
- **FEXCore iOS ARM64 static SDK: BUILT, NOT INTEGRATED.** Artifact `15287038437` from run `46204672115` contains seven ARM64 iOS static archives and headers (minimum iOS 16.0). The archives are not linked into Akatsubaki; there is no FEXCore execution bridge, guest-address-space adapter or FEXCore syscall integration yet.
- **QEMU JIT/TCI compilation: BUILT; DISTRIBUTION BLOCKED.** The QEMU runtime job in run `46203304851` successfully built the ARM64 JIT and TCI UTM archives and passed in-process package verification. The runtime binary was withheld by the licensing gate. The current DerivedData/license inventory is still being corrected: the audit must consume the actual separate JIT and TCI DerivedData outputs, include both dependency reports, and fail closed unless both modes have non-zero, hashed source/object link-closure coverage. Do not enable the QEMU approval gate yet.
- **JIT activation orchestration:** source-level entitlement checks, LocalDevVPN callback handling, StikDebug launch/readiness polling and TXM/SPTM classification are implemented. StikDebug 3.2.2+ supports on-device pairing on iOS/iPadOS 27+, so bundling `stikpair` is not required for that path. No physical-device JIT/AOT session has been verified.
- **Host regression tests:** 503/503 Python tests passed in repository validation run `46206035446` on the previous main snapshot. The current-main repository validation run `46206827888` is queued. The new scoped freshness tests also passed 7/7 in an isolated temporary Git repository.
- **Current-main CI checkpoint:** Core-Only replacement IPA `46206711383`, AOT validation `46206711373`, repository validation `46206827888`, and Build & Release `46206827976` were queued at the last check. Platform compile validation `46206762651` was queued on the immediately preceding workflow-contract commit. The GitHub Status page reported all systems operational; older jobs remain queued from earlier broad triggers, while the new path filters prevent docs-only and unrelated test-only changes from starting new expensive builds.

## Remaining blockers to first playable iOS

1. **Install and run on a physical iPad.** Build a replacement IPA with valid bundle version metadata, sign it with SideStore or another compatible signer, launch it on-device, import a known-good static guest, and record interactive output/input, repeat launches, cleanup and persistent state.
2. **Complete a production x86-64 backend.** FEXCore still needs a guest-address-space adapter compatible with 16 KiB iOS host pages and 4 KiB Linux guest semantics, Linux syscall handling, signals, thread scheduling, TLS and futexes. Keep the existing AOT/interpreter path as the tested fallback.
3. **Complete the QEMU license audit before distribution.** The current Xcode DerivedData scanner and JIT/TCI dependency-report paths are not yet independently validated. Keep the approval variable closed until the complete link closure is inventoried and reviewed.
4. **Integrate graphics and input into the actual guest execution path**, including a usable framebuffer/display and basic interaction. Audio, gamepad and 3D acceleration remain separate work.
5. **Keep Box64, Wine/Proton and `.a32rt` unavailable** until executable adapters are validated. The `.a32rt` source is now identified as `zw3rk/a32rt@74f7e2e` (Apache-2.0), but upstream host targets are AArch64 Linux/macOS, not iOS; its portable interpreter still needs a no-JIT iOS host memory/syscall adapter and guest corpus. AnyPS5 is a PS5 relinker, not an ARM32 runtime, and is not integrated.

The current source and host/hosted regression evidence demonstrate a bounded static x86-64 Linux ELF diagnostic execution path. The available IPA #127 is not installation-ready, the replacement IPA is still queued, and no physical iPad guest execution has been independently verified. This is not a full PC emulator and does not establish Windows, Steam games, general dynamic Linux applications or full-system OS boot.


---

# First playable iOS acceptance and remaining feature backlog

**Last audited:** 2026-11-28 23:52 UTC  

**Scope:** Kenran Butō's first reproducible iOS guest-execution milestone. This is a checklist, not a claim that the full-system milestone has shipped. See [Legacy feature parity and remaining requirements](LEGACY_FEATURE_PARITY.md) for the older cross-chat feature requests and their current implementation status.


## Current verified snapshot — 2026-11-28 23:52 UTC

**GitHub canonical main:** `2f03ab8a43a0bed93b922e3bf66a99adf1388c9a`. It includes the target-specific `CFBundleExecutable` fix (`3a24b881`) and its regression test (`2ed642dc`), plus this evidence refresh. GitLab mirror main was last read back at `2ed642dc2a9a9b7eb8fe3190b6faeef25ba88028` and has not yet been verified at the newer GitHub docs commit. The Core-Only/AOT validation runs below used `61404774e11f28407ad9ec503582241f0a900b86`; the QEMU runtime build used the same source commit.

- **Core-only iOS IPA: VERIFIED BUILT (source commit `61404774`).** GitHub Actions run `46010969498` succeeded; artifact `15205778088` (`Akatsubaki-Emu-CoreOnly-iOS-126`, 25,434,283 bytes). The embedded IPA is 25,368,782 bytes and its SHA-256 was independently rechecked after downloading: `1ebe87c445c76af379f04345333f82a0360e27851c10a2287e5c9cdc51918712`. Artifact ZIP SHA-256: `c4a91c6d026e10a8e492b1a55161b8789926aa9bba2d1f1da2c3e651e11053ea`. The workflow reported success, including source-contract tests, AOT/interpreter/cache/native guest-memory tests, three guest builds, GuestMachine execution, IPA packaging and IPA validation. This IPA predates the later bundle-executable metadata correction; it remains a QEMU-free diagnostic build.
- **IPA inspection: VERIFIED.** Mach-O arm64; iPhoneOS SDK 27.1; `LC_BUILD_VERSION` minimum iOS 16.0; bundle ID `com.xthrx.isteam`; iPhone/iPad device families; unsigned by design; no embedded provisioning profile, code signature, QEMU, UTM or EFI payload. SideStore or another permitted signer is required.
- The artifact includes three static x86-64 Linux ELF guests: `hybrid_xchg_smoke.elf`, `hybrid_runtime_smoke.elf`, and `hybrid_stdin_smoke.elf`, with builders, tests, checksums, README and the Xcode build log. The app UI imports ELF through Library → Import Game / Executable and launches it in the diagnostic Console.
- **Kenran Butō ARM64 execution: VERIFIED ON HOSTED ARM64.** AOT run `46010969567` checked out `61404774` and passed all 16 steps, including AOT allocator/provider checks, decoder and cache tests, W^X provider compilation, real static ELF execution through the hybrid AOT/interpreter path, and native GuestMachine stop/pause/resume smoke. Repository validation run `46007119597` completed successfully, including Swift guest-runtime regression tests. These are hosted ARM64 results, not physical-iPad results.
- **FEXCore iOS ARM64 libraries: VERIFIED BUILT, NOT INTEGRATED.** Run `46002145212`, artifact `15199106936`, pinned fork commit `1dc6ed4932bd231df1c53dd7b8043ffdee0ac34a`; seven static archives, all 154 object members independently verified as Mach-O arm64 with iOS `LC_BUILD_VERSION`. Artifact SHA-256: `8183ad9c600c3182dab7280d997567755a8479a51c09e8ada692432044f3df58`. No FEXCore bridge, syscall adapter or guest-memory integration is yet linked into the app.
- **QEMU full-system build: VERIFIED COMPILED AND PACKAGED; DISTRIBUTION BLOCKED.** Build & Release run `46132594135` checked out source commit `61404774` and completed the physical iOS ARM64 JIT and TCI dependency builds, both UTM iOS archives, and QEMU runtime package validation. The TCI QEMU binary was verified arm64 with lifecycle/shutdown exports and without the StikJIT callback. Runtime artifact upload was correctly skipped by the licensing gate. License-review artifact `15258772117` contains 10,185 compile-input records across 37 Meson databases: zero GPL-2.0-only SPDX candidates in those captured inputs, but 3,971 compiled files have no SPDX header or identified project-license fallback. The report is explicitly an inventory, not legal approval, and does not cover the final linker closure or every Autotools/CMake target. The same release run failed at the required QEMU-artifact download/approval gate, so the iOS release IPA was not built or published. Qualified file-level and combined-work review remains mandatory. No QEMU-enabled IPA or distributable TCI runtime is available.
- **Bundle executable metadata: SOURCE FIXED; BUILD RECHECK PENDING.** Commits `3a24b881` and `2ed642dc` changed `CFBundleExecutable` to `$(EXECUTABLE_NAME)` and added a regression test for target-specific executable naming. The three focused Python tests and `bash -n` passed in an isolated local reproduction of the current source. No Xcode build has yet exercised this correction; the latest Core-Only IPA predates it, and the QEMU-gated release run did not reach iOS packaging.
- **Physical iPad execution: NOT YET VERIFIED.** The unsigned IPA is available for SideStore installation and the three ELF guests are packaged, but no on-device install/launch/interactive result is claimed. Full-system Linux boot, Windows execution, guest graphics/input/audio, persistent disk and repeat-launch device evidence remain open.

The current diagnostic build makes Akatsubaki theoretically usable for the bounded static x86-64 Linux ELF subset. It is not a full PC/OS emulator and does not satisfy the first-playable QEMU TCI physical-device acceptance gate.

## Validation automation

Changes to this acceptance checklist trigger both the QEMU-free core-only iOS build and the Kenran Butō AOT validation workflow. The AOT workflow uses matching `push` and `pull_request` path filters; a regression test checks that those lists stay identical and that the allocation hot-path test is included in both.

These hosted checks validate source contracts, native/Swift execution harnesses, and the unsigned physical-device ARM64 build. They do **not** prove signing, installation, JIT activation, or guest execution on a physical iPad; those remain explicit device acceptance gates below.

## Selected first-playable route: QEMU standard TCI (no JIT; legacy profile name TCI)

The first playable physical-iOS guest is a known-good x86-64 Linux image booted through the full-system QEMU standard TCI bytecode interpreter. The project retains the historical TCI profile and directory identifiers for compatibility, but the pinned physical iOS arm64 build selects `--enable-tcg-interpreter`. This no-JIT route does not require StikDebug, TXM, executable-memory entitlements, or a JIT pairing. The app's automatic acceleration mode may use JIT when available and fall back to standard TCI; the explicit QEMU interpreter mode selects the no-JIT variant directly.

The custom `LinuxELFRuntime` and its two static ELF guests are diagnostic user-mode tests for Kenran Butō's interpreter/GuestMachine path. They are valuable regression tests, but they are **not** a bootable Linux OS and do not satisfy the first-playable emulator milestone. The separate core-only IPA workflow intentionally excludes QEMU and is diagnostic only.

The repository has a manual QEMU runtime build workflow for JIT and TCI variants and a release workflow that embeds the combined runtime. The owner-confirmed QEMU/UTM licensing issue is resolved. The release workflow no longer uses a manual Actions approval variable; it publishes the QEMU runtime only after generated GPL-2.0-only policy, source/object inventory, corresponding-source and IPA legal checks pass.

## Current implementation boundary

The repository now contains:

- A bounded static x86-64 Linux ELF loader and Linux initial-stack builder.
- A bounded Linux syscall subset including `uname`, `write`, `exit`, memory-management calls and an interruptible 64 KiB guest-stdin queue for `read(0, ...)`, surfaced by the diagnostic console input field.
- \`GuestMachine\` orchestration with the x86-64 interpreter and native C-backed guest memory, including non-destructive pause/resume of blocked stdin reads without clearing guest state.
- A partial x86-64-to-ARM64 AOT translator, translated-code cache, backend routing, and interpreter fallback.
- Atomic memory-form XCHG for 1-, 4-, and 8-byte operands through a mutex-serialized native guest-memory API, including cross-page accesses and permission checks.
- Conservative CPUID feature reporting and a monotonic 1 GHz virtual RDTSC counter; unsupported instructions still fall back to the interpreter.
- A 96 MiB process-lifetime TXM executable arena for StikDebug-backed AOT memory, with exact-allocation tracking, coalescing, and concurrency regression tests. The shared dual-map allocator API is exposed for a future FEXCore bridge; FEXCore's seven iOS ARM64 static libraries are now built and verified, but they are not linked or operational.
- An application import-to-launch route through \`LibraryViewController\`, \`ConsoleViewController\`, \`GameLauncher\`, \`LinuxELFRuntime\`, and \`GuestMachine\`.

This is a real, bounded execution path, not a complete PC emulator. It does not yet provide dynamic ELF linking, arbitrary Linux userland, a bootable Linux/Windows OS, a production graphics pipeline, or complete guest input.

### Historical source snapshot (2026-11-27 13:35 UTC; superseded by the current verified snapshot above)

- GitLab `main` was verified at `4596d94561b6182700dd9b8c0f5fd43d0de4d529`. At the last cross-remote comparison, GitHub `main` was a two-commit fast-forward descendant; the intervening changes were limited to the validation assertion and GuestMachine comments. GitLab API rate limiting prevented confirmation of mirror synchronization after that comparison.
- The native GuestMachine smoke harness now covers repeated static-ELF execution, asynchronous stdin, stop while blocked in `read(0)`, and pause/resume while preserving guest memory and retrying the same syscall. The harness is wired into the Kenran Butō AOT validation workflow, but no current-head Xcode-runner result or physical-iPad result is recorded.
- The latest recorded GitLab pipeline 1347 failed before runner allocation with `ci_quota_exceeded` on the preceding `76c4011d` commit; it did not validate `4596d945`. The native C/Swift smoke source and the executable-arena stress harness therefore remain unverified on the current head.
- No current-head IPA, physical iPad installation, physical AOT/JIT execution, QEMU TCI runtime package, or full-system guest boot is claimed. The QEMU/UTM licensing issue is owner-confirmed resolved; current runtime build and package validation remain outstanding.


## Acceptance gates

### Gate 1 — Reproducible QEMU-free core-only diagnostic iOS build

- [ ] Run the core-only iOS workflow against the current GitLab \`main\` source.
- [ ] Confirm the workflow compiles the physical-device ARM64 target and produces the expected unsigned IPA.
- [ ] Record the source commit, workflow run, IPA checksum, bundle identifier, and effective entitlements.
- [ ] Sign and install the IPA on a physical iPad using a supported signing path.
- [ ] Confirm the app launches repeatedly without a simulator-only dependency.

This QEMU-free IPA validates the custom ELF/interpreter path only. It is a diagnostic build, not the first playable VM or a full-system guest.

### Gate 2 — Physical static-ELF diagnostic (not first playable)

Use the two diagnostic guests produced by \`scripts/build_hybrid_xchg_smoke_elf.py\` and \`scripts/build_hybrid_runtime_smoke_elf.py\`.

- [ ] Import \`hybrid_xchg_smoke.elf\` through Files and launch it through the application UI.
- [ ] Confirm \`KENRAN_BUTO_XCHG_OK\` and exit status 0.
- [ ] Import \`hybrid_runtime_smoke.elf\` through Files and launch it through the application UI.
- [ ] Confirm \`Linux\`, \`x86_64\`, and \`KENRAN_BUTO_RUNTIME_OK\`, followed by exit status 0.
- [ ] Repeat both launches after returning to the library and after restarting the app.
- [ ] Confirm stopping a guest releases guest-memory pages and does not leave stale runtime state.
- [ ] Record device model, iPadOS version, app build, guest checksums, logs, and a short screen recording.

Host-side ELF execution, Swift regression tests, and IPA packaging are not substitutes for this physical-device gate.

### Gate 3 — AOT/JIT correctness on device

- [ ] Use StikDebug 3.2.2 or newer for TXM/AOT validation. On iOS/iPadOS 27+, pair on-device through Settings → Pair a Device → Pair iPhone or iPad and complete the Developer Mode prompt; no computer or manual `RPPairing` import is required. On older supported versions, generate/import a fresh `RPPairing` file.
- [ ] Verify the installed app has the required effective \`get-task-allow\` entitlement.
- [ ] Verify the JIT protocol mode and TXM arena are available on a supported physical device.
- [ ] Execute representative AOT blocks and compare register, memory, flag, and exit results against the interpreter.
- [ ] Revoke JIT readiness during execution and confirm AOT fails closed and interpreter fallback continues safely.
- [ ] Verify repeated arena allocation, eviction, and reuse without stale executable mappings.

The AOT path is optional for the first QEMU TCI guest. TCI does not require StikDebug or JIT. StikDebug pairing and JIT are required only to validate the optional accelerated user-mode path.

### Gate 4 — QEMU standard TCI display and input validation

- [ ] Connect the guest execution path to a guest framebuffer and a Metal-backed display.
- [ ] Route touch, hardware keyboard, and controller input into guest input events.
- [ ] Verify pause/resume, focus changes, orientation, and clean shutdown.
- [ ] Verify the Power Off action sends an ACPI power-button event and that a supported guest OS completes shutdown cleanly.
- [ ] Apply guest resolution and frame-rate settings to the actual renderer rather than only storing UI preferences.

For QEMU standard TCI, validate the existing VNC-to-Metal display and keyboard/controller event path on the physical device. The iOS display exposes a Power Off action that sends QMP `system_powerdown`. The QEMU command line omits `-no-shutdown` so a guest that completes ACPI shutdown exits QEMU and triggers native cleanup; if the guest ignores ACPI, a 120-second QMP `quit` fallback requests native cleanup; an unsaved guest state may be lost after the forced exit. Both paths still require physical validation. Hardware-keyboard key-down/up/cancel forwarding and F-key/HID mappings are implemented in main; physical focus, key-up and guest delivery still need verification. The separate static ELF console remains text-only and has no independent framebuffer; it now has a bounded, interruptible guest-stdin queue and a text input field for diagnostic programs.

### Gate 5 — Persistent QEMU guest disk state

- [ ] Implement a guest disk/block-device path with documented image formats.
- [ ] Persist guest writes across app restarts.
- [ ] Add save slots/snapshots with corruption-safe writes and recovery.
- [ ] Verify cleanup and repeat launches do not erase persistent guest data.

QEMU has a disk-image path, but write persistence across physical-device restarts, crash-safe snapshots, USB passthrough, and external-drive controller semantics still require device validation.

### Gate 6 — First playable: QEMU standard TCI full-system Linux boot (P0)

- [x] Record the owner-confirmed QEMU/UTM licensing resolution (2026-12-02).
- [ ] Run the QEMU runtime build/release workflow and verify the `ios-tci` / `iOS-SE` TCI variant, JIT variant and runtime manifests. The workflow now relies on generated GPL-2.0-only policy and complete source/object inventory checks, not a manual Actions variable.
- [ ] Confirm that the QEMU runtime artifact and QEMU-enabled iOS IPA are produced, pass runtime-manifest and legal-notice validators, and have recorded SHA-256 digests.
- [ ] Confirm the resulting device IPA contains the TCI runtime, passes the runtime manifest and IPA validators, and has a recorded SHA-256.
- [ ] Sign/install the IPA on a physical iPad through SideStore or another supported path.
- [ ] Boot a known-good x86-64 Linux image through QEMU TCI with JIT disabled.
- [ ] Verify VNC-to-Metal display, keyboard/controller input, virtual-disk writes, clean shutdown, and repeat boots.
- [ ] Confirm ACPI shutdown waits for native QEMU cleanup, releases security-scoped disk/firmware URLs, reports the guest as powered off, and requires an app restart before another guest can start.
- [ ] Record device model, iPadOS version, app/TCI runtime versions, image checksums, logs, and a short screen recording.

QEMU TCI is the selected first playable no-JIT route. The manual build workflow can compile and validate TCI/JIT variants, but the release workflow intentionally withholds QEMU runtime artifacts and QEMU-enabled IPA packaging until the licensing approval variable is set after review. Bochs remains a research alternative, not an integrated or verified replacement.

## iOS signing and JIT prerequisites

- The interpreter smoke path must work without JIT and must size guest memory using available host memory.
- SideStore free-team signing may omit optional increased-memory entitlements from the effective installed signature; enabling an App ID capability is not proof that the installed app received it. Inspect effective entitlements after reinstall.
- \`get-task-allow\` is a separate requirement for StikDebug JIT. Missing JIT must disable AOT execution safely and preserve interpreter fallback.
- See [iOS memory entitlements](IOS_ENTITLEMENTS.md), [JIT activation](JIT_ACTIVATION.md), and [core-only iOS test build](CORE_ONLY_IOS_TEST_BUILD.md).

## Remaining features from older project requests

These items remain outside the first QEMU TCI Linux-boot milestone and should be implemented only after the physical guest path is stable.

| Area | Requested capability | Current boundary / missing work |
|---|---|---|
| Windows | Windows 10 guest, EXE installation and execution | PE metadata inspection is not a Windows kernel, Win32 API, dynamic translator, Wine, or Proton runtime |
| Linux | General Linux applications and dynamic ELF files | Dynamic loader, shared libraries, dynamic TLS module loading, broader syscall/ABI coverage, and full-system boot are missing; static main-executable PT_TLS initialization is supported |
| Steam | In-app Steam Store and library/game launch integration | The tvOS Store action is an explanatory prototype; a functional Steam client/session is not integrated |
| Storage | Persistent VM disks, save slots, external drives and USB | Needs a real block-device layer, image management, snapshots, and device passthrough |
| Graphics | Guest framebuffer, Metal rendering, 3D translation | Current display experiments are not a complete guest graphics backend |
| Input | Touch gamepad, movable/resizable controls, pointer lock, motion, hardware keyboard and F-key bar | Touch and hardware-keyboard routing exist in source; physical focus/guest delivery, pointer lock, motion mapping and per-game profiles still need verification |
| Display | Custom resolution, FPS limits, 60/120 Hz selection | Must be connected to the real renderer and guest timing, not only UI settings |
| Controllers | Physical gamepads, sticks, buttons and controller mapping | Needs a tested host-to-guest input translation layer |
| Android | Android guest experiment | UI selection only; no Android execution backend |
| VR / visionOS | VR mode, motion input, visionOS support | Prototype/build-target work; no verified guest VR rendering or interaction |
| tvOS | Apple TV guest launch and controller support | Interface prototype; no verified OS boot or game launch |
| Dynamic translation | FEXCore/Box64 or another general x86-64 dynamic backend | FEXCore iOS ARM64 static libraries now build and are verified; no integrated, benchmarked runtime backend yet; interpreter remains correctness fallback |
| UTM/QEMU | Full-system emulation backend | QEMU TCI is the selected no-JIT first-playable route; current UTM/QEMU iOS arm64 build is in progress, but the GPL compatibility gate, distributable TCI artifact, QEMU-enabled IPA and physical Linux boot remain unverified |
| Vapour Emu | Evaluate after its expected release | Date and availability are unverified; development must not wait for it |

## Historical repository/CI coordination snapshot (2026-11-26; superseded by the current verified snapshot above)

GitLab `main` is `bd6b9207768cf38990f554563c13545ad59e84a7`; GitHub `main` is `71ee9407bb4cc491e6d0d2188c00574d183c2a67`, three commits behind. The GitLab-only commits update GitHub CI coverage and refresh these acceptance/feature documents. No reverse sync or force-push has been attempted.

### Current source changes (2026-11-26)

- `efbdf480` — reload the AOT guest-register-array pointer from preserved `x17` after using `x16` as scratch; byte-register AL/AH/R8B preservation regression coverage.
- `c095723d` and `158481af` — iOS 17 keyboard-layout API availability guard for the iOS 16 deployment target and guest stdin lock-scope assertion.
- `b26079cc` — preserve the iOS/tvOS SteamOS 2 GiB / 2-vCPU profile; keep desktop 4 GiB / 4-vCPU defaults and add platform-specific UI/test coverage.
- `fdc4c21c` — align QEMU BIOS fixture paths and release-channel source-contract assertions with the current packaging layout.
- `e1660af8` — isolate the complete TCI framework/dependency closure under `Frameworks/TCI`, rewrite loader-relative runpaths, re-sign modified Mach-O files and test versioned frameworks/symlinks.
- `3418baa0` — correct the AOT byte-XCHG hybrid test to expect the supported MOV prefix to execute in AOT before interpreter side-exit.
- `033c62d8` and `08ab0ae0` — route hardware keyboard key-down/up/cancel events to QEMU/VNC with HID mappings, F-keys, modifiers and key cleanup.
- `7a151691` — historical project-authored GPL-2.0-or-later declaration; superseded on 2026-11-27 by GPL-3.0-or-later, then superseded by the 2026-12-01 GPL-2.0-only licensing migration for eligible project-authored files listed in `.reuse/dep5`.
- `71ee9407` — enforce strict JIT/TCI callback-export parity in native validation and startup; add a fake JIT-library rejection test for TCI and run native bridge tests in GitLab CI.
- `e9cf8f87` — add the TCI mismatch case to GitHub's native bridge workflow and assert both CI definitions remain aligned.

### Historical hosted and local validation evidence (2026-11-26; superseded by the current verified snapshot above)

- Native ARM64 AOT validation completed successfully after the byte-XCHG hybrid block-count assertion was corrected in `3418baa0`. This verifies the hosted ARM64 test path, not physical iOS JIT/AOT execution.
- The QEMU TCI dependency-isolation synthetic suite was recorded as 17/17 passing locally after `e1660af8`. It does not replace `otool -L`/load-command closure checks, `codesign --verify`, on-device `dlopen`, or a guest boot.
- The native QEMU bridge now rejects a JIT callback export when TCI is requested and rejects a missing callback when JIT is requested. The C harness covers JIT success, TCI success and TCI-with-JIT-export rejection. GitLab CI and the GitHub validation workflow are wired to run these cases.
- GitLab pipeline IID 1303 (commit `71ee9407`), IID 1304 (same commit) and IID 1305 (commit `e9cf8f87`) all failed before runner assignment with `ci_quota_exceeded`; no tests ran on the new bridge-parity changes.
- GitHub repository validation run `45842731799`, platform compile run `45842731803` and core-only IPA run `45842731853` are pending without assigned runners. Build & Release run `45842732055` is queued. No IPA artifact or platform build result is available.
- GitLab `main` is `bd6b9207768cf38990f554563c13545ad59e84a7`; GitHub `main` is `71ee9407bb4cc491e6d0d2188c00574d183c2a67`, three commits behind. The GitLab-only commit updates the GitHub validation workflow and its source-contract test; no reverse sync or force-push has been attempted.
- This historical status entry predates the 2026-12-01 bridge remediation: eligible project-authored source files listed in `.reuse/dep5` are declared GPL-2.0-only, and the former UTM-derived app bridge has since been replaced with an independently authored GPL-2.0-only adapter. The exact QEMU file-level/dependency closure and UTM-origin build/patch inputs remain unresolved; `QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED=true` must remain unset until qualified review.
- No current QEMU TCI runtime artifact, QEMU-enabled IPA, SideStore installation or physical iPad Linux boot is verified.

### Runtime and older-feature boundary

The custom `LinuxELFRuntime` is a bounded diagnostic user-mode path. It is not a full-system OS emulator: `read(0, ...)` is backed by a bounded, interruptible stdin queue and ConsoleViewController text input, but it has no independent framebuffer contract.

FEXCore and Box64 are not operational iOS dynamic backends. Dynamic ELF linking (`PT_INTERP`/`DT_NEEDED`) and dynamic TLS module management, broad Linux syscall/thread/signal support, Windows PE/EXE execution, Wine/Proton, full-system graphics/audio beyond the QEMU display path, save snapshots, USB passthrough, and Android/VR/tvOS/visionOS guest execution remain separate milestones.

### Required next actions

1. Run the manual QEMU runtime build workflow and validate the no-JIT TCI variant. It can compile/validate without publishing the runtime artifact.
2. Complete a qualified file-level and combined-work QEMU/UTM licensing review. Do not set `QEMU_GPL_COMPATIBILITY_REVIEW_APPROVED=true` before that review.
3. After approval, run the release workflow to embed the TCI runtime and produce a current physical-device iOS IPA.
4. Sign/install on a physical iPad and boot a known-good x86-64 Linux image through QEMU TCI with JIT disabled.
5. Verify VNC-to-Metal display, keyboard/controller input, disk persistence, clean stop, repeat boot, and cleanup; record logs and checksums.
6. Keep the QEMU-free core-only IPA and static ELF guests as separate diagnostic coverage for Kenran Butō's interpreter, guest memory, syscall and AOT paths.
7. After the first physical TCI boot, continue broader dynamic translation, Windows, Steam, snapshots, audio, and additional platform work.

A core-only IPA, static ELF host execution, simulator build, or QEMU compile alone does not satisfy the first-playable physical-device acceptance gate.

## Definition of done

The first playable physical iOS milestone is complete only when a reproducible current-source IPA containing the approved QEMU TCI runtime is installed on a physical iPad, a known-good x86-64 Linux image boots through TCI with JIT disabled, guest display and keyboard/controller input work, guest disk state survives restarts, repeat boots and cleanup are reliable, and build/test/device evidence is recorded. A QEMU-free core-only IPA, static ELF diagnostic, host execution, simulator run, or successful QEMU compilation alone is insufficient.

## Historical source status (2026-11-26)

QEMU standard TCI is the selected first-playable no-JIT full-system route (legacy internal profile name TCI). It does not require StikDebug or TXM. The custom interpreter/static-ELF path is diagnostic coverage and remains useful as a correctness fallback. The 32 MiB TXM/SPTM arena and JIT path are optional acceleration work after TCI boot is proven; StikDebug 3.2.2+ is required for the iOS/iPadOS 27+ TXM/AOT pairing tests. No physical TCI boot or physical JIT/AOT execution is verified.



## Historical source and packaging status (2026-11-26)

GitLab `main` is `bd6b9207768cf38990f554563c13545ad59e84a7`; GitHub `main` is `71ee9407bb4cc491e6d0d2188c00574d183c2a67`, three commits behind. No force-push or reverse sync has been attempted.

- The AOT guest-register-pointer correction and byte-XCHG hybrid block-count test correction are in main; hosted ARM64 AOT validation passed. Physical iOS JIT/AOT execution remains unverified.
- QEMU TCI dependency isolation is in main: the complete TCI framework tree is packaged separately, loader-relative runpaths are rewritten, modified Mach-O files are re-signed, and versioned framework/symlink cases are tested. Local synthetic merger tests were recorded 17/17 passing.
- Hardware keyboard key-down/up/cancel forwarding and F-key/HID mappings are in main. Physical keyboard focus and guest delivery remain unverified.
- Native QEMU bridge parity is in GitLab main: JIT must export the StikJIT callback and TCI must not. The GitLab C-test job covers both valid modes and the TCI-with-JIT-export rejection case. GitHub's workflow invocation is updated in the GitLab-only follow-up commit.
- GitLab pipelines IID 1303–1305 failed before runner assignment with `ci_quota_exceeded`. GitHub validation/platform/core-only IPA runs remain pending without assigned runners. No current IPA or QEMU runtime artifact exists.
- The QEMU publication gate remains closed. The project-authored GPL-2.0-only declaration does not by itself establish compatibility of the complete QEMU linked-object closure, dependencies or UTM-derived bridge. Complete the qualified file-level and combined-work audit before enabling the gate.
- First physical-device target remains a 1 GiB x86-64 Linux guest through QEMU TCI with JIT disabled, VNC-to-Metal display, keyboard/controller/touch input, persistent disk, clean shutdown and repeat boot. No physical iPad guest boot is verified.

