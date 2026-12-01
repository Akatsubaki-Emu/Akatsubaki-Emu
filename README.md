<div align="center">
  <img src="screenshots/akatsubaki-emu_icon.png" width="160" alt="Akatsubaki Emu app icon">
  <h1>Akatsubaki Emu</h1>
  <p><strong>Experimental PC emulation for Apple devices.</strong></p>
  <p>A native game-library app and an evolving guest-execution architecture for iOS, iPadOS, tvOS and visionOS.</p>
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases">Downloads</a> ·
    <a href="https://akatsubaki-emu.github.io/docs/">Documentation</a> ·
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues">Issues & feedback</a> ·
    <a href="https://akatsubaki-emu.github.io/?region=auto">Regional website</a>
  </p>
</div>

[![Build & release](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml)
[![License: GPL-3.0-or-later](https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg)](https://spdx.org/licenses/GPL-3.0-or-later.html)
[![Stars](https://img.shields.io/github/stars/Akatsubaki-Emu/Akatsubaki-Emu)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/stargazers)
[![Forks](https://img.shields.io/github/forks/Akatsubaki-Emu/Akatsubaki-Emu)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/forks)
[![Open issues](https://img.shields.io/github/issues/Akatsubaki-Emu/Akatsubaki-Emu)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
[![Contributors](https://img.shields.io/github/contributors/Akatsubaki-Emu/Akatsubaki-Emu)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/graphs/contributors)
[![Last commit](https://img.shields.io/github/last-commit/Akatsubaki-Emu/Akatsubaki-Emu/main)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/commits/main)
[![Monthly commits](https://img.shields.io/github/commit-activity/m/Akatsubaki-Emu/Akatsubaki-Emu)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/commits/main)
[![Latest release](https://img.shields.io/github/v/release/Akatsubaki-Emu/Akatsubaki-Emu?display_name=tag)](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases)

![Repository activity overview](docs/metrics-overview.svg)

<sub>Repository metrics describe GitHub activity only. They are not emulator compatibility, performance, or physical-device test measurements.</sub>

> [!WARNING]
> **Akatsubaki Emu is experimental and is not yet a ready-to-use PC emulator.** Current builds are development previews. Installing the app does not mean that a Windows game, Linux application or complete guest operating system can run. Back up important data before testing and do not use experimental builds as the only copy of any data.

## Downloads

| Channel | Purpose | Download |
| --- | --- | --- |
| **Main** | Designated release channel | [Main releases](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/main) |
| **Nightly** | Latest development changes; potentially unstable | [Nightly builds](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/nightly) |

Open the relevant release and select the package for your Apple device. Packages are currently **unsigned** and must be signed and installed with a compatible sideloading method. Device, iOS version, signing method and entitlement availability can affect installation and runtime behaviour. A published package is not a compatibility guarantee.

### Add the AltStore source

Add the project source to a compatible AltStore-based installer:

```text
https://akatsubaki-emu.github.io/AltSource.json
```

<a href="https://altdirect.app/?url=https://akatsubaki-emu.github.io/AltSource.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" width="190" alt="Add Akatsubaki Emu source"></a>

For installation and signing guidance, see the [SideStore documentation](https://docs.sidestore.io/). Requirements vary by device, Apple account and installer.

## What the app provides

Akatsubaki Emu combines a game-library interface with early guest-runtime work.

- **Game library:** organise imported titles and keep their local information together.
- **File import:** import supported executable and system files for inspection.
- **Game profiles:** store per-title settings and compatibility notes.
- **Library backup:** export and restore supported library data.
- **Customisation:** select the app icon and configure available settings.
- **Runtime experiments:** test the developing guest execution path.

The feature set is evolving. Some screens and settings are prototypes. Importing or detecting a file does not imply that it can be executed.

## Kenran Butō — hybrid execution architecture

**Kenran Butō (絢爛舞踏)** is the project's hybrid guest-execution architecture. It combines translated ARM64 execution with an x86-64 interpreter, so unsupported instructions can be handled by a compatible fallback rather than requiring every guest instruction to be translated.

The custom user-mode execution path is organised around:

1. **Load and validate:** inspect a supported ELF executable and establish its bounded guest-memory image.
2. **Dispatch guest code:** identify executable guest blocks and select an available execution path.
3. **Translate or interpret:** use ARM64 AOT for supported translated blocks when the execution environment permits it; use the x86-64 interpreter for unsupported instructions and fallback execution.
4. **Cache and route:** reuse eligible translated blocks and coordinate backend selection and side exits.
5. **Mediate host interaction:** expose only the implemented guest-memory, syscall, file and console interfaces.
6. **Stop and clean up:** release guest state and executable-memory resources when execution ends.

The interpreter is the required JIT-free fallback. AOT acceleration is optional and must not be a prerequisite for the first-playable guest. If AOT is unavailable, the interpreter remains the execution route; a block that may already have produced guest-visible side effects must not be blindly re-executed after a post-invocation validation failure.

### Current implementation scope

- **Interpreter:** regression-covered integer instruction subsets include arithmetic/logic, shifts and rotates, bit scans, and bit-test/modify operations. An initial SSE2 subset includes selected XMM moves/XOR operations and scalar MOVSS/MOVSD register-merge, load and store semantics.
- **AOT translator:** translates a bounded subset of x86-64 instructions into ARM64. Unsupported instructions side-exit to the interpreter; this is not complete x86-64 coverage.
- **Hybrid dispatch:** AOT/interpreter handoff has regression coverage, including a translated scalar prefix followed by unsupported SSE2 instructions handled by the interpreter.
- **Guest memory:** native C-backed guest memory has dense, sparse and zero-length regression coverage, including mutation-generation coherence.
- **Static ELF runtime:** the diagnostic route connects `GameLauncher`, `LinuxELFRuntime`, `GuestMachine`, `ELF64Loader`, `LinuxProcessStackBuilder`, `LinuxSyscallDispatcher`, `X86_64Interpreter` and guest memory.
- **Console:** the app has a text-oriented diagnostic console with stdout/stderr, standard input and execution controls.

These components provide a bounded diagnostic execution environment, not a complete CPU, Linux kernel or general-purpose Linux distribution runtime. Dynamic linking, `PT_INTERP`, general shared-library loading, broad signal/thread/futex support, sockets/networking and many Linux syscalls remain unsupported.

### Execution and platform boundaries

| Area | Current scope |
| --- | --- |
| **Custom ELF path** | Bounded static x86-64 ELF user-mode execution; dynamic executables and general Linux applications are not supported |
| **Interpreter** | JIT-free execution for the implemented instruction subset |
| **ARM64 AOT** | Partial x86-64 translation; optional acceleration with interpreter fallback |
| **Full-system emulation** | QEMU standard TCI is the planned no-JIT full-system route; iOS runtime distribution remains behind a licensing gate |
| **Windows** | PE metadata inspection only; Windows execution, Win32/NT compatibility, Wine and Proton are not integrated |
| **Dynamic translators** | FEXCore and Box64 are not currently verified, operational app backends |
| **Graphics and audio** | Production 3D translation and a complete guest graphics/audio pipeline are not implemented |
| **Input and networking** | Diagnostic console interaction exists; broad guest input and networking are not verified |

QEMU/UTM is separate from the custom interpreter/AOT path. Its iOS runtime distribution remains blocked pending a qualified file-level and combined-work licensing review. A successful compile or internal test is not approval to redistribute it. Third-party licences and notices must remain intact.

### Current verification status

**PARTIALLY VERIFIED — 1 December 2026.** Host-side regression coverage exists for interpreter semantics, AOT/interpreter side exits, guest-memory coherence and diagnostic guest programs. The latest AOT post-invocation fail-closed regression has been committed, but its exact-head CI result was still pending at the latest coordination update. Do not infer that queued tests have passed.

The bounded static-ELF route has not yet been independently verified on a physical iPhone or iPad. No current-main IPA artifact or physical-device guest boot is claimed. Host tests, simulator builds, guest-image creation and dependency compilation do not satisfy physical-device acceptance.

### First-playable iOS milestone

The immediate first-playable target is intentionally narrower than general PC emulation:

1. Produce a reproducible current-main Core-only iOS IPA without bundling the separately gated QEMU runtime.
2. Sign and install it on a physical iPad.
3. Import a known-good static x86-64 ELF once and execute it without depending on JIT.
4. Verify console output, keyboard/stdin round-trip, pause/resume, clean stop and memory cleanup.
5. Launch the same library entry again and verify persistent guest-file state.
6. Record device model, OS version, IPA and guest hashes, logs and repeat-launch evidence.

Only after this is independently verified should device-side performance measurements or broader graphics/input claims be published.

See [First-playable iOS acceptance](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md) for the detailed checklist, evidence and current CI runs. See [JIT activation](docs/JIT_ACTIVATION.md) for the optional accelerated path and no-JIT behaviour.

## Platform status

| Platform | Status |
| --- | --- |
| **iPhone and iPad** | Primary development target; experimental builds; physical-device guest execution not yet verified |
| **Apple TV (tvOS)** | Early interface/build-target work; guest launching is not accepted |
| **Apple Vision (visionOS)** | Experimental target; guest execution and interaction are not verified |

## Performance

No device-side throughput, frame-rate or compatibility figures are published. Host tests measure correctness on the host, not iPad performance. Device benchmarks will be reported only after guest execution has been independently verified on physical hardware.

## Documentation and help

- [Official documentation](https://akatsubaki-emu.github.io/docs/)
- [First-playable iOS acceptance and remaining work](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md)
- [Kenran Butō hybrid runtime architecture](docs/HYBRID_RUNTIME_ARCHITECTURE.md)
- [Ubuntu 24.04 x86-64 guest image](docs/UBUNTU_GUEST_IMAGE.md)
- [JIT activation and no-JIT behaviour](docs/JIT_ACTIVATION.md)
- [iOS memory entitlements](docs/IOS_ENTITLEMENTS.md)
- [Installation guide](https://akatsubaki-emu.github.io/docs/installation)
- [Troubleshooting and setup](https://akatsubaki-emu.github.io/docs/)
- [Report a bug or request a feature](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
- [Contributing guide](CONTRIBUTING.md)
- [Third-party notices and licensing](THIRD_PARTY_NOTICES.md)

Regional guides: [繁體中文（香港）](README_HK.md) · [日本語](README_JP.md). The [official website](https://akatsubaki-emu.github.io/?region=auto) selects a regional presentation using browser language preferences; GitHub displays this universal English README.

## Contributing

Contributions are welcome. Before making changes:

1. Read [CONTRIBUTING.md](CONTRIBUTING.md) and the relevant architecture/acceptance documentation.
2. Check existing implementations and open issues before adding a new subsystem.
3. Keep changes focused and include regression tests for behavioural changes.
4. Report exactly what was tested, on which platform, and what remains unverified.
5. Preserve third-party licences and notices when modifying or integrating dependencies.

Please do not describe a feature as working on iOS based only on host or simulator results. Physical-device claims need reproducible device evidence.

## Licence and acknowledgements

Project-authored files are licensed under **GPL-3.0-or-later**, subject to file-level notices and exceptions in the repository. Third-party components retain their own licences and attribution requirements. See [LICENSE](LICENSE), [REUSE/DEP5](.reuse/dep5) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Akatsubaki Emu is an independent project and is not affiliated with, endorsed by or sponsored by Valve Corporation. Steam is a trademark of Valve Corporation. Compatibility with any particular game, service or anti-cheat system is not guaranteed.

---

<div align="center">
  <sub>Built in the open by the Akatsubaki Emu community.</sub>
</div>
