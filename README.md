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
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml"><img src="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg" alt="Build and release workflow"></a>
    <a href="https://spdx.org/licenses/GPL-3.0-or-later.html"><img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg" alt="GPL-3.0-or-later"></a>
  </p>
</div>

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

## Contents

- [Downloads and installation](#downloads-and-installation)
- [What the app provides](#what-the-app-provides)
- [Kenran Butō hybrid execution](#kenran-butō--hybrid-execution)
- [Platform and compatibility status](#platform-and-compatibility-status)
- [Building from source](#building-from-source)
- [Documentation and support](#documentation-and-support)
- [Contributing](#contributing)
- [Credits and acknowledgements](#credits-and-acknowledgements)
- [Licence and project disclaimer](#licence-and-project-disclaimer)

## Downloads and installation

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
- **File import and inspection:** import supported executable and system files for bounded metadata inspection and supported runtime experiments.
- **Game profiles:** store per-title settings and local compatibility notes.
- **Library backup:** export and restore supported library data.
- **Customisation:** select the app icon and configure available settings.
- **Guest console:** use the existing Linux ELF diagnostic launch path to view guest output and provide text input.
- **Runtime experiments:** explore guest memory, instruction interpretation, ARM64 translation, display, input and full-system virtualisation.

The feature set is evolving. Some screens and settings are prototypes. Importing or detecting a file does not imply that it can be executed, and a diagnostic guest path is not general operating-system or game compatibility.

## Kenran Butō — hybrid execution

**Kenran Butō (絢爛舞踏)** is Akatsubaki Emu's hybrid guest-execution architecture. It combines a bounded x86-64 interpreter with an x86-64-to-ARM64 ahead-of-time (AOT) translation path and explicit backend selection. The design allows supported code to use translated ARM64 blocks while unsupported instructions can return to the interpreter where the execution contract permits it.

### Execution flow

1. **Load and validate:** inspect a supported ELF executable, validate its loadable segments and establish its guest-memory image.
2. **Prepare the process:** construct the guest entry state, stack and supported static process metadata.
3. **Select an execution path:** the router checks whether a translated block is available and whether the required execution facility is usable.
4. **Execute supported code:** the AOT backend runs its bounded translated subset; the x86-64 interpreter handles supported instructions outside that subset and the no-JIT fallback path.
5. **Mediate guest services:** the runtime exposes the implemented guest-memory, Linux syscall, file and console interfaces.
6. **Clean up:** guest state and executable-memory resources are released when the session ends.

### Architecture components

| Component | Responsibility |
| --- | --- |
| **Kenran Butō AOT** | Translate a deliberately bounded subset of x86-64 instructions into ARM64 code |
| **Kenran Butō Cache** | Store and validate translated-code artifacts |
| **Kenran Butō Router** | Select an available backend and enforce fallback boundaries |
| **Kenran Butō Runtime** | Coordinate guest state, process execution and host services |
| **Kenran Butō Graphics** | Long-term home for guest graphics translation; not a completed graphics stack |

These names describe the architecture and its responsibilities. They do not imply that every planned subsystem or upstream backend is complete.

### Current execution boundaries

| Area | Current scope |
| --- | --- |
| **Custom ELF path** | Bounded static x86-64 ELF user-mode execution through the existing import/library/console path; not a general Linux distribution runtime |
| **Interpreter** | A growing, regression-tested subset of x86-64 instructions, including selected integer and SSE2 operations; unsupported instructions remain unsupported |
| **ARM64 AOT** | Real translation/execution for a conservative subset, with interpreter fallback at supported side-exit boundaries; not complete x86-64 translation |
| **Linux process ABI** | Selected ELF loading, guest memory, stack/TLS setup, syscalls, files and console behaviour; dynamic linking, broad signals, threads, futexes and networking remain incomplete |
| **Full-system emulation** | QEMU standard TCI is the selected no-JIT direction for a full Linux guest; iOS runtime integration and distribution remain gated |
| **Windows** | PE inspection is not Windows execution; a complete Windows process environment, Win32/NT services, Wine and Proton are not integrated |
| **Graphics and input** | Experimental host display/input components exist, but a complete guest graphics/audio/input path has not been accepted on a physical iPad |

The custom static-ELF diagnostic path is text-console oriented. It does not boot a complete Linux operating system and does not establish compatibility with dynamically linked applications. The QEMU full-system route is separate from the custom interpreter/AOT route.

For implementation details and upstream integration boundaries, see [Kenran Butō hybrid runtime architecture](docs/HYBRID_RUNTIME_ARCHITECTURE.md). For the exact first-playable requirements, see [First-playable iOS acceptance](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md). For JIT and no-JIT behaviour, see [JIT activation](docs/JIT_ACTIVATION.md).

## Platform and compatibility status

| Platform | Status |
| --- | --- |
| **iPhone and iPad** | Primary development target; experimental builds |
| **Apple TV (tvOS)** | Early interface/build-target work; guest launching is not accepted |
| **Apple Vision (visionOS)** | Experimental target; guest execution and interaction are not verified |

### What “first playable” means

The first playable milestone is not reached by compiling the app or running a guest on a development host. It requires:

- A reproducible iOS build installed on a **physical iPad**.
- A known-good x86-64 Linux guest booting through the selected no-JIT QEMU TCI route.
- Working guest display and input.
- Persistent guest storage, reliable shutdown and repeat launches.
- Recorded build, device, guest and test evidence.

**No physical iPad guest boot is currently claimed.** Host-side tests, simulator builds, guest-image creation and successful dependency compilation are useful development checks, but do not satisfy this acceptance milestone. No device-side performance figures are published until guest execution is independently verified on physical hardware.

Windows game compatibility, arbitrary Linux application compatibility and anti-cheat compatibility are not promised.

## Building from source

### Requirements

- A Mac with a compatible Xcode installation and Apple SDKs.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen).
- Git.
- An Apple development signing setup for physical-device installation.

### Generate the Xcode project

```sh
brew install xcodegen
bash scripts/prepare-app-icons.sh
xcodegen generate --spec project.yml
```

Then open `iSteam.xcodeproj` in Xcode and select the target/scheme you want to build. The legacy `iSteam` project and scheme identifiers are retained for compatibility; the application is branded **Akatsubaki Emu**.

For reproducible hosted builds, use the repository's [GitHub Actions workflows](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions). A successful compile or package-validation job does not prove that the app installs, runs a guest or works on a physical device.

## Documentation and support

- [Official documentation site](https://akatsubaki-emu.github.io/docs/)
- [Kenran Butō hybrid runtime architecture](docs/HYBRID_RUNTIME_ARCHITECTURE.md)
- [First-playable iOS acceptance and remaining work](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md)
- [Ubuntu 24.04 x86-64 guest image](docs/UBUNTU_GUEST_IMAGE.md)
- [JIT activation and no-JIT behaviour](docs/JIT_ACTIVATION.md)
- [iOS memory entitlements](docs/IOS_ENTITLEMENTS.md)
- [Installation guide](https://akatsubaki-emu.github.io/docs/installation)
- [Troubleshooting and setup](https://akatsubaki-emu.github.io/docs/)
- [Report a bug or request a feature](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
- [Contributing guide](CONTRIBUTING.md)

Regional guides: [繁體中文（香港）](README_HK.md) · [日本語](README_JP.md). The [official website](https://akatsubaki-emu.github.io/?region=auto) selects a regional presentation using browser language preferences; GitHub displays this universal English README.

## Contributing

Contributions are welcome. Before making changes:

1. Read [CONTRIBUTING.md](CONTRIBUTING.md) and the relevant architecture/acceptance documentation.
2. Check existing implementations and open issues before adding a new subsystem.
3. Keep changes focused and include regression tests for behavioural changes.
4. Report exactly what was tested, on which platform, and what remains unverified.
5. Preserve third-party licences, copyright notices and attribution when modifying or integrating dependencies.

Please do not describe a feature as working on iOS based only on host or simulator results. Physical-device claims need reproducible device evidence.

## Credits and acknowledgements

Akatsubaki Emu is maintained by **Xthrx** with contributions from the project community. The following projects and their maintainers are acknowledged for upstream technology, technical research, platform tooling or design inspiration.

The entries below distinguish research and reference projects from code that is actually integrated. **Being listed here does not mean a project is bundled, operational as an Akatsubaki backend, or endorsed by its maintainers.**

### Emulation and runtime research

- [QEMU](https://github.com/qemu/qemu) — full-system emulation technology and the upstream basis of the separate QEMU/TCI runtime work. The iOS distribution path remains subject to the licensing review described in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- [UTM](https://github.com/utmapp/UTM) and its contributors, including **osy** — iOS virtualisation implementation and QEMU lifecycle/launcher reference. The pinned UTM-derived material has Apache-2.0 provenance; this does not change QEMU's separate licence.
- [FEX-Emu](https://github.com/FEX-Emu/FEX) — x86/x86-64-to-ARM64 Linux user-mode translation research. It is a porting candidate, not a currently operational iOS backend.
- [Box64](https://github.com/ptitSeb/box64) — x86-64 user-mode emulation research and an alternative backend candidate. Its iOS host integration is not currently verified.
- [a32rt](https://github.com/zw3rk/a32rt) — ARM32-to-AArch64 translation and portable interpreter research. Its upstream scope is ARM32 guests, not x86-64; no iOS host adapter is currently accepted.
- [Wine](https://github.com/wine-mirror/wine) and [Proton](https://github.com/ValveSoftware/Proton) — Windows user-mode compatibility and game-runtime references. Neither is currently integrated as a working Akatsubaki Windows stack.

### Apple-platform and installation ecosystem

- [LiveContainer](https://github.com/LiveContainer/LiveContainer) and [LiveExec32](https://github.com/LiveContainer/LiveExec32) — iOS app-container and executable-loading research references.
- [SideStore](https://github.com/SideStore/SideStore) — open-source iOS installation and signing ecosystem.
- [AltStore](https://github.com/AltStore/AltStore) — app distribution/source ecosystem used by compatible installers.
- [StikDebug](https://github.com/StikDebug/StikDebug) and the associated LocalDevVPN workflow — references for optional developer/JIT workflows on supported iOS configurations. JIT is not a requirement for the diagnostic interpreter path.

### Interface and feature-port inspiration

- [DroidDeck](https://github.com/Droid-Deck/DroidDeck) — inspiration and feature-port reference for library, per-game configuration and related user-facing workflows. Its Android runtime and graphics stack are not part of Akatsubaki Emu.
- [MeloNX](https://github.com/emuPlace/MeloNX) — iOS emulator implementation reference for platform-specific interface and performance considerations.

We thank the maintainers, contributors and communities behind these projects for publishing their work, documentation and technical discussions. Please consult each upstream repository for its current licence, contributor list and attribution requirements.

### Third-party provenance and licences

- Project-authored files listed in [`.reuse/dep5`](.reuse/dep5) are licensed under GPL-3.0-or-later.
- Third-party-origin files retain their original licences and copyright notices.
- UTM-derived material in `iSteam/QEMUNativeBridge.c` has recorded Apache-2.0 provenance alongside project-authored GPL-3.0-or-later changes.
- QEMU has its own GPLv2 project-level licensing and file-level notices. The exact source/object/dependency closure must be reviewed before redistribution; do not assume that every QEMU file is GPL-2.0-or-later.
- The authoritative project-specific notes are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Preserve upstream licence texts and notices when redistributing any third-party component.

## Licence and project disclaimer

Project-authored source files are licensed under **GNU GPL version 3 or (at your option) any later version (GPL-3.0-or-later)**, subject to file-level notices and exceptions in the repository. See [LICENSE](LICENSE), [`.reuse/dep5`](.reuse/dep5) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Third-party components retain their own licences.

Akatsubaki Emu is an independent project and is not affiliated with, endorsed by or sponsored by Valve Corporation. Steam is a trademark of Valve Corporation. Compatibility with any particular game, service or anti-cheat system is not guaranteed.

---

<div align="center">
  <sub>Built in the open by the Akatsubaki Emu community.</sub>
</div>
