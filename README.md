<div align="center">
  <img src="screenshots/akatsubaki-emu_icon.png" width="160" alt="Akatsubaki Emu app icon">
  <h1>Akatsubaki Emu</h1>
  <p><strong>Explore PC emulation on Apple devices.</strong></p>
  <p>An experimental project bringing a game library and guest-runtime technology to iOS, tvOS and visionOS.</p>
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases">Downloads</a> ·
    <a href="https://akatsubaki-emu.github.io/docs/">Documentation</a> ·
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues">Support & feedback</a>
  </p>
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml"><img src="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg" alt="Build and release"></a>
    <a href="https://spdx.org/licenses/GPL-3.0-or-later.html"><img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg" alt="GPL-3.0-or-later"></a>
  </p>
</div>

> [!IMPORTANT]
> **Akatsubaki Emu is experimental software and is not yet ready to run PC games.** Current builds are development previews. A successful build or installation does not mean that Windows games, Linux applications or complete operating systems can run. Do not rely on it for important data.

## Get Akatsubaki Emu

Choose a release channel for your device:

| Channel | What it means | Download |
| --- | --- | --- |
| **Main** | Designated release channel | [Main releases](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/main) |
| **Nightly** | Latest development changes; may be unstable | [Nightly builds](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/nightly) |

Open the release page and choose the package for your Apple device. Release packages are currently **unsigned**: you must sign and install them using a compatible sideloading method. Availability of a package does not guarantee that it will work on every device or OS version.

### Install with AltStore-compatible apps

You can add the project source to a compatible AltStore-based installer:

```text
https://akatsubaki-emu.github.io/AltSource.json
```

<a href="https://altdirect.app/?url=https://akatsubaki-emu.github.io/AltSource.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" width="190" alt="Add Akatsubaki Emu source"></a>

For sideloading help, see the [SideStore installation guide](https://docs.sidestore.io/). Installation and signing requirements depend on your device, Apple account and installer.

## What you can explore

Akatsubaki Emu is being developed as more than a file launcher. The app brings together a game-library experience and early experiments in running guest software.

- **Game library** — organise imported titles and keep local game information together.
- **File import** — bring supported executable and system files into the app for inspection.
- **Game profiles** — configure per-title settings and keep local compatibility notes.
- **Library backup** — export and restore supported library data.
- **Customisation** — choose the app icon and adjust available settings.
- **Early runtime experiments** — ongoing work toward executing guest software on Apple hardware.

Features are still evolving. Some screens and options are prototypes, and importing a file does not mean that the file can be launched.

## Compatibility and development status

| Platform | Current status |
| --- | --- |
| **iPhone and iPad** | Primary app target; experimental development builds |
| **Apple TV (tvOS)** | Early interface preview; game launching is not implemented |
| **Apple Vision (visionOS)** | Experimental app target |

**Guest software compatibility:** There is currently no verified general-purpose Windows game compatibility. The internal diagnostic path can execute a bounded subset of static x86-64 ELF programs through a no-JIT interpreter with text-console output/input. It is not general Linux compatibility, does not boot a full operating system, and has not yet been verified on a physical iPad. Full-system QEMU TCI, Windows PE/Wine/Proton and production graphics/audio translation remain incomplete. See the [first-playable iOS acceptance record](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md) for exact scope and test status.

**Performance status:** No device-side throughput or frame-rate figures are published. Host tests are correctness checks, not iPad performance benchmarks. Device measurements will be reported only after guest execution is independently verified on physical hardware.

The long-term goal is to make guest software run locally on Apple devices. The team is developing the runtime, platform integration, graphics and input support needed to work toward that goal. Compatibility information will be updated as capabilities are tested and confirmed.

## Help and documentation

- [Official documentation](https://akatsubaki-emu.github.io/docs/)
- [Ubuntu 24.04 x86-64 guest image](docs/UBUNTU_GUEST_IMAGE.md)
- [Installation guide](https://akatsubaki-emu.github.io/docs/installation)
- [Frequently used setup and troubleshooting information](https://akatsubaki-emu.github.io/docs/)
- [Report a problem or request a feature](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)
- [Contribute to the project](CONTRIBUTING.md)

Regional guides: [繁體中文（香港）](README_HK.md) · [日本語](README_JP.md)

## Project information

Akatsubaki Emu is open-source software licensed under **GPL-3.0-or-later** for project-authored files, subject to the file-level notices and exceptions in the repository. Third-party components retain their respective licences. See [LICENSE](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md).

Akatsubaki Emu is an independent project and is not affiliated with, endorsed by, or sponsored by Valve Corporation. Steam is a trademark of Valve Corporation. Compatibility with any particular game, service or anti-cheat system is not guaranteed.

---

<div align="center">
  <sub>Built in the open by the Akatsubaki Emu community.</sub>
</div>
