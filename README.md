<div align="center">
  <img src="screenshots/akatsubaki-emu_icon.png" width="160" alt="Akatsubaki Emu app icon">
  <h1>Akatsubaki Emu</h1>
  <p><strong>Experimental PC emulation for Apple devices.</strong></p>
  <p>A native game-library app and an evolving guest-execution architecture for iOS, iPadOS, tvOS and visionOS.</p>
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases">Downloads</a> ·
    <a href="https://akatsubaki-emu.github.io/docs/">Documentation</a> ·
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues">Issues & feedback</a>
  </p>
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml"><img src="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg" alt="Build and release workflow"></a>
    <a href="https://spdx.org/licenses/GPL-3.0-or-later.html"><img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg" alt="GPL-3.0-or-later"></a>
  </p>
</div>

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

**Kenran Butō** is the project's hybrid guest-execution architecture. Its goal is to combine translated ARM64 execution with an x86-64 interpreter, rather than requiring every guest instruction to be translated before a program can run.

At a high level, the custom user-mode path is:

1. **Load and validate:** inspect a supported ELF executable and establish its bounded guest-memory image.
2. **Dispatch guest code:** identify executable guest blocks and select an available execution path.
3. **Translate or interpret:** use the ARM64 AOT path for supported translated blocks when its execution facilities are available; use the x86-64 interpreter for unsupported instructions and fallback execution.
4. **Mediate host interaction:** expose only the implemented guest-memory, syscall, file and console interfaces.
5. **Stop and clean up:** release guest state and executable-memory resources when execution ends.

The interpreter is designed to work without JIT entitlement. Optional accelerated execution has separate platform and entitlement requirements; a missing or unavailable acceleration facility must not be treated as permission to execute an invalid translated block.

### Current execution boundaries

| Area | Current scope |
| --- | --- |
| **Custom ELF path** | Bounded static x86-64 ELF user-mode execution; not a general Linux distribution runtime |
| **Interpreter** | A growing, tested subset of x86-64 instructions; unsupported guest features remain unsupported |
| **ARM64 AOT** | Translation and hybrid dispatch are under active development; exact-head CI and physical-device execution must be verified independently |
| **Linux userland** | Selected loader, memory, syscall, file and console behaviour; dynamic linking and broad process/thread compatibility are incomplete |
| **Full-system emulation** | QEMU standard TCI is the selected no-JIT direction for the first playable Linux guest, but its distributable runtime and iOS integration remain gated |
| **Windows** | PE file inspection is not Windows execution; Win32/NT runtime, Wine and Proton are not integrated |
| **Graphics and input** | Production guest display, audio, controller and touch integration are not yet accepted on physical hardware |

The custom static-ELF diagnostic path is text-console oriented. It is not a full-system VM and does not establish compatibility with dynamically linked Linux applications. The QEMU full-system path is separate from this custom interpreter/AOT path.

For exact acceptance criteria and the current engineering checklist, see [First-playable iOS acceptance](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md). For the optional accelerated path, see [JIT activation](docs/JIT_ACTIVATION.md).

## Platform status

| Platform | Status |
| --- | --- |
| **iPhone and iPad** | Primary development target; experimental builds |
| **Apple TV (tvOS)** | Early interface/build-target work; guest launching is not accepted |
| **Apple Vision (visionOS)** | Experimental target; guest execution and interaction are not verified |

### What “first playable” means

The first playable milestone is not reached by compiling the app or running a guest on a development host. It requires a reproducible iOS build installed on a **physical iPad**, a known-good x86-64 Linux guest booting through the selected no-JIT QEMU TCI path, working guest display and input, persistent guest storage, reliable shutdown and repeat launches, and recorded evidence.

No physical iPad guest boot is currently claimed. Host-side tests, simulator builds, guest-image creation and successful dependency compilation are useful development checks, but do not satisfy this acceptance milestone.

## Documentation and help

- [Official documentation](https://akatsubaki-emu.github.io/docs/)
- [First-playable iOS acceptance and remaining work](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md)
- [Ubuntu 24.04 x86-64 guest image](docs/UBUNTU_GUEST_IMAGE.md)
- [JIT activation and no-JIT behaviour](docs/JIT_ACTIVATION.md)
- [iOS memory entitlements](docs/IOS_ENTITLEMENTS.md)
- [Installation guide](https://akatsubaki-emu.github.io/docs/installation)
- [Troubleshooting and setup](https://akatsubaki-emu.github.io/docs/)
- [Report a bug or request a feature](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
- [Contributing guide](CONTRIBUTING.md)

Regional guides: [繁體中文（香港）](README_HK.md) · [日本語](README_JP.md)

## Contributing

Contributions are welcome. Before making changes:

1. Read [CONTRIBUTING.md](CONTRIBUTING.md) and the relevant architecture/acceptance documentation.
2. Check existing implementations and open issues before adding a new subsystem.
3. Keep changes focused and include regression tests for behavioural changes.
4. Report exactly what was tested, on which platform, and what remains unverified.
5. Preserve third-party licences and notices when modifying or integrating dependencies.

Please do not describe a feature as working on iOS based only on host or simulator results. Physical-device claims need reproducible device evidence.

## Licence and acknowledgements

Project-authored files are licensed under **GPL-3.0-or-later**, subject to file-level notices and exceptions in the repository. Third-party components retain their own licences and attribution requirements. See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Akatsubaki Emu is an independent project and is not affiliated with, endorsed by or sponsored by Valve Corporation. Steam is a trademark of Valve Corporation. Compatibility with any particular game, service or anti-cheat system is not guaranteed.

---

<div align="center">
  <sub>Built in the open by the Akatsubaki Emu community.</sub>
</div>
