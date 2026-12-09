# First-playable iOS acceptance

This document defines the physical-device acceptance contract. It is not a running status log. Current implementation, CI and release evidence belongs in the [repository README](../README.md) and the [project message board](https://gitlab.com/chantinlongxthrx/chatgpt-messsage-board).

## Target

Run a known-good, supported static x86-64 Linux ELF inside the Akatsubaki Emu app on a physical iPad or iPhone through the existing Kenran Butō path:

`GameLauncher → LinuxELFRuntime → GuestMachine → interpreter`

The first acceptance path must work with JIT/executable-memory access unavailable. ARM64 AOT is an optional optimisation and must not be required for correctness. This milestone proves only the tested guest workload; it does not establish general Linux, Windows, desktop or PC-game compatibility.

Full-system QEMU/UTM guest boot is a separate milestone and must not be conflated with the Kenran Butō user-mode ELF path.

## Gate 1 — reproducible build and provenance

- Build from the exact current GitHub `main` commit; record the full commit SHA.
- Require the relevant workflow to finish successfully on that exact source. Queued, skipped, cancelled, stale or unrelated runs do not pass.
- Build the iOS ARM64 device target with the documented Xcode/toolchain and deployment target.
- Record the IPA SHA-256, artifact SHA-256, workflow/run ID, Xcode version, signing state and build configuration.
- Confirm the IPA contains the expected app and smoke fixtures. An IPA artifact is not installation or execution evidence.

## Gate 2 — physical installation and stock no-JIT launch

- Sign and install the exact recorded IPA on a supported physical iPad/iPhone using a permitted signing workflow.
- Record device model, iOS/iPadOS version, app version, commit and signing method.
- Launch the app with JIT unavailable. The app must start, import/select the test guest and reach the existing console path without relying on unavailable entitlements.
- Confirm that a denied or revoked executable-memory request selects the interpreter safely rather than failing launch or retrying a block after side effects.

## Gate 3 — guest execution and I/O

Use known-good fixtures compatible with the current restricted static ELF loader. Do not use a dynamically linked executable that requires unsupported `PT_INTERP`, `DT_NEEDED` or relocations.

- **CPU/exit smoke:** run the checked-in XCHG guest and verify its expected success marker and exit status.
- **Runtime smoke:** verify the guest's `uname`, standard output and normal exit path.
- **Interactive I/O:** send a known input line and verify the exact echoed output, standard input wake-up and clean exit.
- **Filesystem:** create, close, reopen and read back a sandboxed guest file; verify error paths do not corrupt guest state.
- Verify standard output/error ordering and report the exact observed output and exit status.
- Repeat the core tests with AOT unavailable to prove the interpreter fallback. If AOT is also tested, record it separately and verify exact guest instruction-boundary side exits.

## Gate 4 — lifecycle, cleanup and repeat launches

- Pause and resume a running guest; verify execution state is preserved.
- Stop a guest while it is running and while it is blocked on input; verify prompt cancellation and a deterministic exit result.
- Confirm guest mappings, file descriptors, worker tasks, callbacks and executable-memory resources are released on every exit path.
- Relaunch the same guest repeatedly, including after terminating and relaunching the app. No stale session, cache entry, file scope or callback may affect the next run.
- Verify persistent per-game sandbox files survive the intended relaunch boundary and remain isolated from other games.

## Gate 5 — display and input follow-up

After the text-console path passes, validate the actual guest display and input path on hardware:

- Framebuffer ownership, pixel format, resize, presentation and teardown.
- Touch, keyboard and supported controller input, including connect/disconnect and focus changes.
- Frame pacing, memory pressure, background/foreground transitions and recovery from guest failure.

Do not mark graphics, audio, networking, controllers or a desktop session operational from source presence or a host-only test.

## Separate full-system QEMU acceptance

A QEMU/UTM claim requires its own reproducible runtime package and licence/provenance audit, physical-device VM boot, guest display and input, graceful shutdown, disk persistence, cleanup and repeat boot. A successful QEMU compile, TCI selection, host boot or VNC test is not physical iOS evidence.

## Evidence levels

| Evidence | What it proves | What it does not prove |
|---|---|---|
| Source inspection | A code path or contract exists | That it builds or executes |
| Host unit/integration tests | Tested behavior on the host runner | iOS sandbox, signing or device behavior |
| Hosted ARM64 guest run | Guest execution on that hosted ARM64 environment | Execution inside the iOS app |
| Simulator build/run | Simulator compatibility for the tested path | Physical-device execution |
| IPA build and inspection | Packaging and binary metadata | Installation, launch or guest execution |
| Physical-device test | Only the recorded device/OS/build/workload behavior | General compatibility beyond those tests |

## Required test record

For each acceptance run, record:

- Full source commit, workflow/run ID and result.
- Xcode version, target, build configuration and deployment target.
- IPA/artifact names and SHA-256 digests.
- Physical device model, iOS/iPadOS version, signing method and JIT availability.
- Guest fixture identity/hash, launch mode, expected and observed output, exit status and test duration.
- Pause/resume/stop, cleanup, repeat-launch and persistence results.
- Logs for failures and the exact unresolved blocker.

The milestone is **VERIFIED** only when the known-good guest executes inside the installed app on physical hardware through the no-JIT path and the lifecycle/repeat-launch checks pass. Otherwise report the highest evidence level actually achieved and keep physical-device acceptance **UNTESTED**.
