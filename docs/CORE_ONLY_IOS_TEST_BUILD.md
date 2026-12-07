# Core-only iOS test build (no QEMU runtime)

> **Latest artifact — VERIFIED for the QEMU-free diagnostic channel.** Core-only run [47754103924](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47754103924) produced unsigned iOS ARM64 IPA **0.1.704** from commit `6113e89ce439c2036056f60f1bc6927f585e8460`, using Xcode 27.1 (Build 27A9275). IPA SHA-256: `0316f7104ea59bbfc726f5bc682b298eeb68f20e6e4468ea1114373ab1dc8a5e`. Actions artifact [16031347477](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47754103924) contains the IPA, four static ELF smoke guests, builders, tests, checksums, build information and Xcode log. The prerelease [core-only-0.1.704-r1](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/core-only-0.1.704-r1) was published and verified as non-draft. **This artifact is from earlier source `6113e89`, not current main `6b04644d`; no exact-current-main IPA or physical-device execution is verified.** QEMU is intentionally absent.

This workflow runs manually or on relevant pushes to `main`. It produces an unsigned iOS arm64 IPA containing the Akatsubaki Emu application and its interpreter/AOT code, but **no QEMU engine, QEMU firmware, or QEMU runtime manifest**. The workflow now explicitly publishes its uniquely tagged GitHub prerelease after artifact upload and verifies that GitHub reports `draft=false`. Run 699 predates this correction; its release remains a draft, but its full smoke-kit Actions artifact is available from the run. Successful main-branch builds retain the full smoke-kit artifact for seven days. Stale queued builds are rejected before Xcode to avoid wasting runner time; freshness is checked again immediately before release publication, so a build that becomes stale during compilation cannot publish.

It exists to validate the iOS app shell and bounded static x86-64 ELF execution path independently of the full-system QEMU/UTM runtime. It is not a full-system VM build and does not enable Windows 10, QEMU TCI/JIT, or guest graphics through QEMU.

The workflow extracts the four checked-in Icon Composer archives with `scripts/prepare-app-icons.sh`, then installs XcodeGen 2.49.0 and regenerates iSteam.xcodeproj from project.yml before building. The successful 0.1.704 build used Xcode 27.1; the earlier 0.1.699 build also used Xcode 27.1. Older Xcode 26.6 asset compilation failed on the Icon Composer packages. This ensures the main/nightly icon sets are present and the device project receives the configured GNU C++20 language standard.

## Latest verified artifact — 0.1.704

- Source commit: `6113e89ce439c2036056f60f1bc6927f585e8460` (not current main `6b04644db9ecf9fdd0b479b1b90811609f07a2e0`).
- Workflow: [run 47754103924](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47754103924).
- Actions artifact: [artifact 16031347477](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47754103924).
- Published prerelease: [core-only-0.1.704-r1](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/core-only-0.1.704-r1); release log verified `draft=false`.
- Xcode 27.1 (Build 27A9275); build number 704; unsigned iOS ARM64.
- IPA SHA-256: `0316f7104ea59bbfc726f5bc682b298eeb68f20e6e4468ea1114373ab1dc8a5e`.
- Actions artifact ZIP SHA-256: `03ce500956fc11d2af99e79172f7baa4e458c77fd7c4d3541b5a3b1e207f29fd`.
- QEMU runtime embedded: no. The IPA's Mach-O executable is ARM64; Info.plist supports iPhone/iPad and sets minimum iOS 16.0.
- Repository validation [47754103868](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47754103868) passed, including the Swift guest-runtime job [146413429728](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47754103868/job/146413429728). Its logs include AOT decoder/AArch64 emission/CMOVcc, interpreter, Linux syscall, ELF loader and GuestMachine tests.
- This IPA predates later CLOCK_REALTIME, single-vCPU topology/affinity and QEMU inventory changes. It is not a current-main build and has not been signed, installed or executed on physical hardware.

## Current main status — no newer IPA

Current main is `6b04644db9ecf9fdd0b479b1b90811609f07a2e0`. It includes the CLOCK_REALTIME pause fix, single-vCPU `getcpu`/affinity syscall implementation and additional fail-closed QEMU Apple-linker inventory checks, including regressions. No exact-head repository/AOT/Core-only workflow run was present when this document was updated. These changes are not included in the 0.1.704 IPA.

## Previous verified artifact — 0.1.699

- Main commit: `204cce996dd7b816cb41edba1d8eb2d2635d7ad0`.
- Workflow: [run 47751551521](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551521).
- Actions artifact: [run 47751551521](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551521) (download the full smoke-kit artifact; the associated release is still draft).
- Xcode 27.1 (Build 27A9275); build number 699; unsigned iOS ARM64.
- IPA SHA-256: `6e3e4b5cce9d93746895dce3f3b04eb5540bb937dfdaa17ea4d58c5a54e00b97`.
- QEMU runtime embedded: no.
- AOT validation [47751551473](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551473) and repository validation [47751551507](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47751551507) both passed on the same commit.
- The IPA contains the XCHG, uname/write/exit, interactive stdin and persistent sandbox file-I/O smoke guests described below.

The IPA has not been signed, installed or executed on a physical iPad/iPhone. This artifact verifies build and host-side test integration, not physical-device acceptance.

## Push trigger scope

Automatic main-branch IPA builds are limited to app/runtime sources, the project and icon configuration, packaging/validation scripts, the four smoke guests shipped in the artifact, and focused runtime tests executed by the build, including production guest-memory C ABI and Linux file-I/O transaction contracts. The file-I/O transaction harness is linked against a separately compiled test-hook-enabled native guest-memory object so allocation-failure rollback is exercised. Documentation-only changes and unrelated test-only changes are handled by repository validation rather than starting another expensive Xcode build.

## Run

1. Open GitHub Actions and select **Build Core-Only iOS IPA**.
2. Choose **Run workflow** on main.
3. Wait for the build and its **Core-Only iOS Diagnostic** GitHub prerelease to complete. Use the exact release URL emitted by the run; it does not replace the main/nightly combined release channels.
4. For run 704, download the IPA and smoke-kit from the [Actions artifact](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47754103924); the prerelease [core-only-0.1.704-r1](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/core-only-0.1.704-r1) was published after the workflow verified `draft=false`. Run 699 predates that publication correction and its prerelease remains a draft.
5. Install the unsigned IPA using SideStore or another permitted signing workflow.
6. Copy the four ELF guests to the iPad. In the app choose **Import Game / Executable**, select each ELF, and launch it.
7. For the XCHG guest, expect `KENRAN_BUTO_XCHG_OK` and exit status 0. For the runtime guest, expect `Linux`, `x86_64`, `KENRAN_BUTO_RUNTIME_OK` and exit status 0.
8. For the interactive stdin guest, wait for `KENRAN_BUTO_STDIN_READY`, type `hello` in the Console input field and press **Send**. Expect `KENRAN_BUTO_STDIN_ECHO:hello`, `KENRAN_BUTO_STDIN_OK` and exit status 0.
9. For the file-I/O guest, launch the same Library entry twice without re-importing it. The first launch should print `KENRAN_BUTO_FILE_IO_CREATED` and create `sample.txt`; the second should print the original `KENRAN_BUTO_FILE_IO_OK` contents and `KENRAN_BUTO_FILE_IO_PERSISTED`.

The same Akatsubaki-Emu-CoreOnly-iOS-* artifact includes all four ELF guests, their Python builders, focused tests and SHA-256 manifests alongside the IPA, build information and Xcode build log. The artifact also contains `Akatsubaki-Emu-CoreOnly-iOS.ipa.sha256`, and `build-info.txt` records the IPA digest. The XCHG guest prints `KENRAN_BUTO_XCHG_OK`; the uname guest prints `Linux`, `x86_64` and `KENRAN_BUTO_RUNTIME_OK`; the interactive stdin guest blocks in `read(0)`, echoes a line from the Console input field and exits with status `0`. The Ubuntu repository-validation tests execute the ELF builders on x86-64 Linux and verify the generated bytes. The Apple Silicon workflow passes the generated guests to the Swift static-ELF harness, which executes them through the x86-64 interpreter and, in the AOT workflow, exercises native AOT blocks with interpreter side exits.

The diagnostic guest exercises 32-bit accumulator `XCHG EAX,ECX`; 64-bit accumulator `XCHG RAX,R9`; 32-bit register-only ModRM `XCHG R8D,R9D`; 64-bit register-only ModRM `XCHG R10,R11`; MOV immediate; CMP/JNE interpreter-fallback checks; RIP-relative LEA; and Linux `write`/`exit` syscalls. It is a diagnostic program, not a Linux distribution.

## Limits

- The IPA is unsigned; SideStore or another permitted signing workflow must apply the final signature. `iSteam/iSteam.entitlements` declares `get-task-allow`, `com.apple.developer.kernel.increased-memory-limit`, and `com.apple.developer.kernel.extended-virtual-addressing`. The Core-Only artifact contains no provisioning profile or signed entitlements; use an entitlement-capable signing workflow (such as the supported GetMoreRam flow) when the selected guest memory profile requires them. The app does not request macOS-only `com.apple.security.cs.allow-jit`; the no-JIT interpreter path does not depend on that entitlement.
- The QEMU runtime is intentionally absent; full-system guest boot is unavailable in this build.
- The ELF interpreter is a bounded diagnostic bring-up path, not a complete Linux ABI. Dynamic ELF dependencies, PT_INTERP, dynamic TLS modules/DTV growth, broad syscalls, and general userspace compatibility remain incomplete. One static main-executable PT_TLS module is initialized with a bounded x86-64 TCB/DTV.
- Each successful main-branch run publishes a uniquely tagged GitHub prerelease (`core-only-0.1.NNN-rN`) with the IPA and smoke kit. It does not replace the main/nightly combined release channels. The full Actions artifact is retained for seven days.
- QEMU is not included in this diagnostic IPA. The owner-confirmed QEMU/UTM licensing issue is resolved; QEMU-enabled packaging still requires complete upstream dependency, licence-notice, runtime and package validation.


## Additional end-to-end runtime smoke guest

The build now includes a second static guest, hybrid_runtime_smoke.elf. It calls Linux syscall 63 (uname) into a separate writable PT_LOAD segment, writes the virtual sysname and machine fields to stdout, writes KENRAN_BUTO_RUNTIME_OK, and exits with status 0.

Expected console output includes Linux, x86_64, KENRAN_BUTO_RUNTIME_OK, and guest exit status 0.

This guest checks separate RX and RW mappings, the zero-filled data segment, guest-memory write/read permissions, syscall dispatch, stdout and process-exit propagation in one no-JIT interpreter run. The XCHG guest remains the focused instruction/ALU smoke test.

On a physical iPad, import all four ELF files from the core-only IPA's smoke-kit artifact through Import Game / Executable. Launch the XCHG and runtime guests and verify their markers; launch the stdin guest, wait for READY, enter hello in the Console input field, press Send, and verify the echo/completion markers and exit status. Host execution of the Python-generated ELF is not a substitute for this device test.


## GitHub Actions validation

- `.github/workflows/validate-repository.yml` runs the Python source-contract suite and standalone Swift/C++ regression targets.
- `.github/workflows/validate-kenran-buto-aot.yml` builds and executes the static ELF and native GuestMachine smoke tests, including the self-creating file-I/O guest.
- `.github/workflows/build-core-only-ios.yml` builds the unsigned diagnostic IPA and packages the smoke guests, build metadata, checksums and logs as a GitHub Actions artifact; the workflow also publishes the current diagnostic build as a GitHub prerelease when its freshness checks pass.
- The QEMU-free Core-Only IPA workflow deliberately does not run the QEMU upstream patch validator. That check remains in repository/QEMU validation and must not block this independent diagnostic iOS build.

GitHub is the canonical CI destination. GitLab is a downstream source mirror; no GitLab CI pipeline is maintained or required for these checks. A GitLab API/web pipeline must not be treated as evidence that the current GitHub validation or IPA build ran.


## Native GuestMachine integration regression

The core-only iOS workflow now runs the runtime, interactive stdin and sandbox file-I/O smoke guests through the application's actual GuestMachine, ELF64Loader, LinuxProcessStackBuilder, X86_64Interpreter and C-backed GuestMemory implementation. It checks uname-written guest memory, captured stdout, exit status 0, a second launch after CPU reset, queued read(0) input/echo, and file contents surviving a second GuestMachine launch against the same sandbox directory.

This closes the previous test-double-only gap for the execution engine and verifies guest file creation, close, reopen and readback across two GuestMachine instances sharing one sandbox. It still does not replace installation and execution on a physical iPad.


## Interactive guest stdin smoke test

The third guest, hybrid_stdin_smoke.elf, writes KENRAN_BUTO_STDIN_READY and blocks in Linux read(0, ...). The Console input field sends a newline-terminated line into the guest's bounded stdin queue. Type hello and press Send; the guest echoes KENRAN_BUTO_STDIN_ECHO:hello, writes KENRAN_BUTO_STDIN_OK and exits with status 0.

The Swift interpreter test prequeues input and verifies the bytes in guest stack memory. The native GuestMachine regression also executes the guest with queued input, verifies the echo and exit, then checks that guest pages are released. The existing Linux syscall tests cover the blocking read/wake-up behavior. This remains a host test until repeated on a physical iPad.


## Sandbox file-I/O smoke guest

The fourth guest, \`hybrid_fileio_smoke.elf\`, creates \`/sample.txt\` in the imported game's per-game sandbox on its first launch with \`openat(AT_FDCWD, ..., O_WRONLY|O_CREAT|O_EXCL, 0644)\`, writes \`KENRAN_BUTO_FILE_IO_OK\`, and prints \`KENRAN_BUTO_FILE_IO_CREATED\`. On a later launch it observes \`-EEXIST\`, reopens the same file read-only, reads the original bytes to stdout and prints \`KENRAN_BUTO_FILE_IO_PERSISTED\`. This is a direct persistent-sandbox check rather than a same-process readback only.

On a physical iPad, import \`hybrid_fileio_smoke.elf\` once through **Import Game / Executable**, then launch the same Library entry twice. The first launch should print \`KENRAN_BUTO_FILE_IO_CREATED\`; the second should print \`KENRAN_BUTO_FILE_IO_OK\` and \`KENRAN_BUTO_FILE_IO_PERSISTED\`. Do not remove and re-import the game between runs, because that creates a new sandbox. This tests persistence across separate GuestMachine launches.


## Packed SSE2 on-device execution smoke test

The Library screen exposes **Run Packed SSE2 Execution Smoke Test**. It creates the current 27-operation static ELF and launches it through the no-JIT GuestMachine interpreter. Success output `KENRAN_BUTO_PACKED_SSE2_OK` plus exit status 0 confirms instruction execution completed; the automated `testBuiltInPackedSSE2Fallback` regression separately checks all 27 result slots. This on-device smoke test alone does not prove vector correctness or graphical rendering.


## Xcode 27.1 requirement

Every Core-Only IPA workflow dispatch now uses the `xcode-27` runner and enforces Xcode 27.1 or later. The checked-in Icon Composer `.icon` archives are compiled by `actool`; a previous Xcode 26.6 build failed to open `AkatsubakiDefault.icon`, while Xcode 27.1 successfully compiled all four icon packages. No `macos-26` fallback is exposed. The project deployment target remains iOS 16.0. This is a build-path choice, not proof of device compatibility: IPA validation must pass, and physical iPad installation/execution remains a separate acceptance gate.
