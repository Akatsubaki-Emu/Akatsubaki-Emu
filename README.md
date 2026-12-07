<div align="center">
  <img src="screenshots/akatsubaki-emu_icon.png" width="160" alt="Akatsubaki Emu app icon">
  <h1>Akatsubaki Emu</h1>
  <p><strong>Experimental guest-software emulation for Apple devices.</strong></p>
  <p>A native Apple-platform app and a developing hybrid x86-64 execution runtime.</p>
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases">Downloads</a> ·
    <a href="https://akatsubaki-emu.github.io/docs/">Documentation</a> ·
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues">Issues</a> ·
    <a href="LICENSE">License</a> ·
    <a href="THIRD_PARTY_NOTICES.md">Third-party notices</a> ·
    <a href="CONTRIBUTING.md">Contributing</a> ·
    <a href="README.zh-HK.md">繁體中文（香港粵語）</a> ·
    <a href="README.ja.md">日本語</a> ·
    <a href="https://akatsubaki-emu.github.io/?region=auto">Regional website</a>
    
  </p>
  <p>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml"><img src="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/release.yml/badge.svg" alt="Build and release"></a>
    <a href="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml"><img src="https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml/badge.svg" alt="Core-only iOS build"></a>
    <a href="https://spdx.org/licenses/GPL-2.0-only.html"><img src="https://img.shields.io/badge/License-GPL--2.0--only-blue.svg" alt="GPL-2.0-only"></a>
  </p>
</div>

> **Copyright (c) 2026 Akatsubaki-Emu Contributors.** Project-authored software, build/test code, CI workflows, project configuration and documentation throughout this repository are licensed under **GNU GPL-2.0-only**, except for third-party and reserved-brand files classified separately in `.reuse/dep5`.
>
> **Branding is reserved.** The “Akatsubaki Emu” name and the logos, icons, screenshots and artwork in `Icons/` and `screenshots/` are **All Rights Reserved** and are not licensed under the GPL. Forks may modify and redistribute the GPL software, but must use a different name and their own branding unless written permission is granted.
>
> > [!CAUTION]
> **Important Notice Regarding Third-Party Builds of Akatsubaki Emu**
>
> We have recently noticed the appearance of certain closed-source third-party builds of Akatsubaki Emu. Please be aware that all your apps are installed within Akatsubaki Emu, which means these third-party builds **have full access to your data, including sensitive information such as keychain items and login credentials**. 
> 
> Furthermore, please note that we do not provide any support for issues of these third-party builds.


<p align="center">
  <img src="docs/metrics-overview.svg" alt="Repository activity overview">
</p>

<sub>Repository activity is not a measure of emulator compatibility, performance or physical-device test coverage.</sub>

> [!WARNING]
> **Akatsubaki Emu is experimental and is not ready to run PC games.** The current iOS execution work is a bounded diagnostic bring-up path, not general Windows or Linux compatibility. A successful build, installation, file import or host-side test does not prove that guest software runs on an iPhone or iPad. Do not use development builds with important data.

## Project status

<kbd>PARTIALLY VERIFIED</kbd> <sub>Last status review: 7 December 2026, 20:40 UTC</sub>

Canonical GitHub main at this snapshot is `b605ab2689b391f8c0e3f2aa7f4dd77277d2bc2f` (documentation-only after runtime source `27c6a910`). Exact-head repository validation [#47906987451](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987451) passed on runtime source `27c6a910`, including Swift guest-runtime, production Swift/C++ guest-memory integration and workflow/package validation. The Linux `sched_getaffinity` regression verifies that x86-64 mask sizes 9 and 15 return `EINVAL` without copyout; the test-first commit failed as expected and the source fix passed.

The Core-only workflow [#47906987527](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527) produced unsigned, QEMU-free iOS ARM64 IPA **0.1.711** using Xcode 27.1 (build 27A9275). Its Actions artifact is [16099023859](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859). IPA SHA-256: `a51123526fb870cdaf32f2aae1166e9f8747559f89e08ee3a35e4e436d2d718f`; artifact ZIP SHA-256: `ea703b02e82bdb087f0c353f6735320b614998ec5ac0df639f4d040c6bdbb43a`. The IPA is unsigned and must be signed before installation. The release object remains a draft; the stale-build guard prevented public prerelease publication.

**Hosted ARM64 guest execution is now VERIFIED on current runtime source.** Current-main AOT validation [#47912446426](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446426) passed on `b605ab26`. It executed a real static x86-64 ELF through the hybrid interpreter/AOT harness, including native AOT blocks, exact-RIP side exits, differential execution, JIT revocation, GuestMachine stop/pause-resume, stdin and persistent sandbox I/O. Earlier run [#47908686226](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47908686226) also passed; intermediate rerun [#47911452817](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47911452817) was cancelled after a newer main update. This is hosted ARM64 evidence, not physical iPad execution.

Platform compile validation [#47906987269](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987269) passed iOS ARM64 device-target, iOS Simulator, tvOS Simulator and visionOS compilation. GitHub-to-GitLab mirror sync [#47912446520](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446520) passed and synchronized current main `b605ab26`; GitHub Pages deployment [#47912445922](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912445922) also passed.

QEMU Build & Release [#47906987417](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987417) was cancelled; no QEMU runtime artifact or full-system guest boot is verified. FEXCore iOS ARM64 build [#47911452242](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47911452242) succeeded as a private research artifact, but it is not linked or shipped: GPL-3.0-or-later modifications inside the pinned core conflict with the app's GPL-2.0-only licence, and 16 KiB iOS host-page/W^X integration remains incomplete.

**No physical iPad guest execution is verified.** The IPA has not been signed, installed or run on physical hardware. Host tests, simulator builds, hosted ARM64 execution and IPA packaging do not establish physical-device execution.

### Estimated implementation coverage

| Area | Estimated completion |
| --- | ---: |
| Kenran Butō core | 20% |
| CPU interpretation and AOT | 10% |
| Guest loading and execution | 15% |
| Linux compatibility | 5% |
| Windows compatibility | 0% |
| Graphics and audio | 0% |
| Input and peripherals | 5% |
| iOS readiness | 20% |
| Physical-device execution | 0% |
| **Overall emulator** | **5%** |

These are conservative engineering-scope estimates, not code coverage. Only implemented and tested functionality is counted; plans, stubs, unconnected backends and documentation are excluded.

## Get the app

| Channel | Purpose | Download |
| --- | --- | --- |
| **Main** | Designated release channel | [Main releases](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/main) |
| **Nightly** | Latest development snapshot; may be unstable | [Nightly builds](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/releases/tag/nightly) |
| **Core-only diagnostic** | QEMU-free iOS ARM64 diagnostic build | [0.1.711 Actions artifact](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859) · [Build workflow](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/workflows/build-core-only-ios.yml) |

Release and diagnostic IPA packages are unsigned unless a release explicitly says otherwise. Sign them with a compatible sideloading workflow before installation. Signing, entitlements, memory limits and compatibility depend on the device, OS version, Apple account and installation method. A package being available does not guarantee that it will launch or execute a guest successfully.

### Add the AltStore source

Use this source URL in a compatible AltStore-based installer:

```text
https://akatsubaki-emu.github.io/AltSource.json
```

<a href="https://altdirect.app/?url=https://akatsubaki-emu.github.io/AltSource.json"><img src="https://altdirect.app/assets/png/AltSource_Blue.png" width="190" alt="Add Akatsubaki Emu source"></a>

For sideloading guidance, consult the [SideStore documentation](https://docs.sidestore.io/). The project does not provide signing credentials or bypass Apple's signing requirements.

## Kenran Butō hybrid architecture

**Kenran Butō** is the guest-execution architecture inside Akatsubaki Emu. It combines a guest loader and memory model, an x86-64 interpreter, an optional native ARM64 translation path and a Linux-compatible syscall layer.

```text
Imported guest executable
          |
          v
 ELF validation and loading
          |
          v
 Guest address space, stack and process state
          |
          v
  x86-64 instruction dispatch
       /          \
      v            v
 Eligible AOT     Interpreter
 translation      fallback
      \            /
       v          v
    Guest syscall / runtime ABI
              |
              v
   Console output, input and sandbox files
```

The AOT path is an optimisation, not a prerequisite for execution. It may only run when the platform's executable-memory provider and the translated block's validation requirements permit it. Unsupported instructions and ineligible blocks must use the interpreter. The iOS diagnostic route is designed not to depend on an unavailable JIT entitlement.

### Current implementation boundaries

| Component | Current scope | Important limitation |
| --- | --- | --- |
| **Guest loader** | Restricted x86-64 ELF `ET_EXEC` and supported self-contained static PIE images | Not a general Linux dynamic loader; `PT_INTERP`, `DT_NEEDED` and broad shared-library loading are not supported |
| **Interpreter** | Growing x86-64 instruction subset, including selected scalar, bit-operation and SSE2 operations such as MOVMSKPS/MOVMSKPD | Not complete x86-64 or full SIMD coverage |
| **AOT translator** | Bounded guest-block translation and ARM64 code generation, with interpreter side exits; current CI covers decoder/emission/cache contracts | General arithmetic, memory operations and broad control flow remain outside the AOT subset; previous dedicated run was cancelled and a current-main rerun is queued |
| **Guest memory** | Bounded guest address-space mappings, permissions and memory lifecycle checks | Not a complete Linux process memory implementation |
| **Linux runtime ABI** | Diagnostic syscalls, including single-vCPU getcpu/affinity, process-stack, standard-stream and sandbox file operations | One virtual CPU only; guest thread creation, many syscalls, sockets, blocking synchronisation and dynamic TLS remain incomplete |
| **Console** | Text output, standard input, pause, resume and stop controls in the app execution path | No verified general terminal, desktop or graphical session |
| **Persistent guest files** | Per-game sandbox file operations with host-side repeat-launch regression coverage | Physical-device persistence still needs acceptance testing |

### Interpreter and AOT execution details

Recent interpreter work has expanded the supported subset beyond basic integer instructions:

- Integer operations include selected ADC/SBB, shifts and rotates, bit scans (BSF/BSR), bit test/modify (BT/BTS/BTR/BTC), and signed multiply/divide forms, with width- and flag-sensitive regression cases.
- The initial SSE2/XMM path includes vector moves and XOR operations used by the diagnostic smoke guest. Scalar MOVSS/MOVSD register-merge, memory-load and exact-width memory-store cases have dedicated regressions.
- Additional packed logical regression cases cover PAND, PANDN and POR with register and memory operands. MOVMSKPS/MOVMSKPD now extract register XMM sign masks, including REX-extended registers, with memory forms rejected and RFLAGS preserved. These interpreter regressions passed in exact-head repository validation run #47906987451.
- The AOT translator is deliberately conservative (cache version 29), not a general x86-64 dynamic recompiler. Current-main Core-only CI passes decoder, AArch64 emission, CMOVcc, cache and interpreter-fallback tests. A historical ARM64 macOS-host run [#47753393063](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47753393063) executed a static ELF through two native AOT blocks and verified an unsupported-syscall side exit; this is host evidence from an earlier source commit, not physical iOS evidence. The previous dedicated current-main run [#47906987389](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987389) was cancelled; a new run [#47908686226](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47908686226) is queued.
- AOT side exits must preserve the guest instruction boundary. If an AOT invocation returns an invalid result after it may already have changed guest state or memory, the runtime fails closed; it must not retry that block in the interpreter and duplicate side effects. Interpreter fallback is only safe at a validated pre-execution or exact side-exit boundary.

**Latest validation (7 December 2026):** source revision `27c6a910`; current documentation-only main `22a96e3afa1c0579057a47fab8097da6510be041`.

- **Repository validation:** [run #47906987451](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987451) passed workflow/package checks, the Swift guest-runtime suite and production Swift/C++ guest-memory integration. Logs include the Linux affinity regression, interpreter, AOT decoder/emission, ELF loader and GuestMachine tests.
- **Hosted ARM64 AOT execution:** current-main [run #47912446426](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446426) passed on `b605ab26`. A real static x86-64 ELF ran through the hybrid interpreter/AOT harness; native AOT block execution, exact-RIP side exits, differential checks, JIT revocation, GuestMachine lifecycle, stdin and persistent file-I/O tests passed. Earlier run [#47908686226](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47908686226) also passed; intermediate rerun [#47911452817](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47911452817) was cancelled after a newer main update.
- **Core-only iOS IPA:** [run #47906987527](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527) built unsigned iOS ARM64 IPA 0.1.711 with Xcode 27.1. Artifact [16099023859](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987527/artifacts/16099023859) contains the IPA, four static ELF smoke guests, builders, tests, checksums and build log.
- **Artifact integrity:** IPA SHA-256 `a51123526fb870cdaf32f2aae1166e9f8747559f89e08ee3a35e4e436d2d718f`; ZIP SHA-256 `ea703b02e82bdb087f0c353f6735320b614998ec5ac0df639f4d040c6bdbb43a`. Both were independently verified. The release object remains draft; no public prerelease was published.
- **Platform compile:** [run #47906987269](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987269) passed iOS ARM64 device-target, iOS Simulator, tvOS Simulator and visionOS compilation.
- **Mirror sync and docs deployment:** [sync #47912446520](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912446520) synchronized GitHub main to GitLab main; [Pages #47912445922](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47912445922) deployed successfully.
- **QEMU:** [run #47906987417](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47906987417) was cancelled; no QEMU runtime artifact or full-system guest boot is verified.
- **FEXCore:** [run #47911452242](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/actions/runs/47911452242) built a private iOS ARM64 research artifact. GPL-3.0-or-later modifications inside the pinned core conflict with the app's GPL-2.0-only licence; do not link or ship. 16 KiB host-page/W^X integration remains incomplete.

Hosted ARM64 guest execution is real emulator evidence, but it is not physical iPad execution. The IPA remains unsigned and has not been installed or run on physical iOS hardware.

This table describes implemented scope, not a promise that every listed path has passed the latest iOS build or physical-device test. The acceptance record links to the test evidence and remaining gates.

## Compatibility

| Guest or platform | Status |
| --- | --- |
| **Static x86-64 ELF diagnostics** | Restricted execution path implemented; physical iPad execution not yet verified |
| **General Linux distributions** | Not supported; dynamic linking, broad syscall coverage and full process semantics are incomplete |
| **Windows PE executables** | Inspection/metadata work only; Windows execution is not implemented |
| **Wine / Proton** | Not integrated as a working runtime |
| **QEMU full-system virtual machines** | Separate no-JIT TCI path; current Build & Release run is building UTM dependencies; no runtime artifact/guest boot is verified |
| **FEXCore** | Not integrated or cleared for linking/shipping: the pinned core contains GPL-3.0-or-later modifications that conflict with the app's GPL-2.0-only licence; 4 KiB allocator assumptions also need 16 KiB iOS-page adaptation |
| **Box64** | A bridge exists, but no verified packaged/enabled Box64 runtime is available |
| **Graphics, audio and controllers** | No production guest graphics/audio translation or complete input support is verified |
| **iOS / iPadOS** | Primary application target; experimental |
| **tvOS / visionOS** | Experimental targets; guest execution is not established |

The first playable milestone is deliberately smaller than the long-term goal: launch a known-good static ELF on a physical iPad without depending on JIT, verify console input/output and clean shutdown, then repeat the launch while checking persistent sandbox state. The full checklist is in [FIRST_PLAYABLE_IOS_ACCEPTANCE.md](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md).

## Test the diagnostic iOS build

The [Core-only iOS build guide](docs/CORE_ONLY_IOS_TEST_BUILD.md) explains how to run the QEMU-free diagnostic workflow and use its smoke-kit guests. The kit currently includes focused checks for:

- x86-64 instruction execution and interpreter fallback;
- Linux `uname` and console output;
- interactive standard input and echo;
- guest file creation and contents surviving a second launch.

Run the same imported file-I/O guest twice without removing and re-importing it; re-importing creates a new per-game sandbox and invalidates the persistence check.

Host-side ELF execution, native test harnesses, simulator builds and successful IPA packaging are useful evidence, but none substitutes for running the guest on a physical iPad.

## Build and development

The Apple application targets use Xcode and XcodeGen. A local Apple-platform build requires a compatible Mac, Xcode installation and SDKs. The repository also provides hosted GitHub Actions workflows for validation, platform builds, the Core-only diagnostic IPA and release packaging.

Useful starting points:

- [Repository validation](.github/workflows/validate-repository.yml)
- [Kenran Butō AOT validation](.github/workflows/validate-kenran-buto-aot.yml)
- [Core-only iOS IPA build](.github/workflows/build-core-only-ios.yml)
- [Build and release](.github/workflows/release.yml)
- [Contribution guide](CONTRIBUTING.md)
- [Issue tracker](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)

Do not infer a successful build from a queued workflow or a successful unrelated job. Check the exact commit, job result and artifact before reporting a validation result.

## Documentation

- [Official documentation site](https://akatsubaki-emu.github.io/docs/)
- [Installation guide](https://akatsubaki-emu.github.io/docs/installation)
- [First-playable iOS acceptance criteria](docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md)
- [Core-only iOS diagnostic build and test guide](docs/CORE_ONLY_IOS_TEST_BUILD.md)
- [Ubuntu 24.04 x86-64 guest image](docs/UBUNTU_GUEST_IMAGE.md)
- [Contributing](CONTRIBUTING.md)
- [Report a bug or request a feature](https://github.com/Akatsubaki-Emu/Akatsubaki-Emu/issues)

Translated READMEs: [繁體中文（香港粵語）](README.zh-HK.md) · [日本語](README.ja.md). Legacy copies remain available as [README_HK.md](README_HK.md) and [README_JP.md](README_JP.md). GitHub always renders `README.md` as the repository homepage README; use the language links above to open a translation. The [official website](https://akatsubaki-emu.github.io/?region=auto) can select its regional presentation using browser language preferences.

## Credits and upstream projects

Akatsubaki Emu uses, builds against, or studies several independent open-source projects. The table distinguishes code actually used from reference-only projects. Upstream licences and copyright notices remain with their respective projects; none of these attributions grants permission to relicense upstream code.

- **[QEMU](https://www.qemu.org/)** — full-system emulator in the separate iOS TCI/JIT build path. The current runtime build is compiling UTM dependencies; no full-system guest boot is verified. QEMU's project-level licence is GPL version 2, with file-level SPDX notices and permissively licensed TCG components. The exact JIT/TCI linked-object and dependency closure must pass the distribution audit.
- **[UTM](https://github.com/utmapp/UTM)** — pinned build system and QEMU integration source. UTM's repository-level licence is Apache-2.0 and remains applicable to UTM-authored build inputs and patches. The app-side `QEMUNativeBridge.c` has been replaced with an independently authored Akatsubaki adapter and is classified GPL-2.0-only; this does not clear UTM-origin patches, linked dependencies or the final QEMU runtime for distribution.
- **[FEX-Emu / FEXCore](https://github.com/FEX-Emu/FEX)** — the upstream baseline is MIT, but the pinned FEXCore subtree contains Madeira/accepted GPL-3.0-or-later modifications. The iOS ARM64 static artifact and consumer link probe passed, but the combined SDK is incompatible with the app's GPL-2.0-only licence. It remains a private research artifact: **do not link or ship it**. The 16 KiB host-page/W^X runtime adapter is also incomplete.
- **[Box64](https://github.com/ptitSeb/box64)** — upstream Box64 is MIT-licensed. It is an architectural/runtime reference; no Box64 engine source is copied into this repository or shipped as an enabled backend. Akatsubaki's bridge interfaces are project-authored.
- **[DroidDeck](https://github.com/Droid-Deck/DroidDeck)** — the linked upstream repository's current LICENSE is **GPL-3.0-only**, not Apache-2.0. It is used as a feature and architecture reference only; no DroidDeck source code is copied or integrated into Akatsubaki Emu.
- **[MeloNX](https://github.com/emuPlace/MeloNX)** — conceptual and architectural reference only. **Zero MeloNX source code is copied or integrated.**
- **[a32rt](https://github.com/zw3rk/a32rt)** — Apache-2.0 ARM32 runtime candidate/reference; no upstream source is currently imported or integrated.
- **[Wine](https://github.com/wine-mirror/wine)** and **[Proton](https://github.com/ValveSoftware/Proton)** — Windows API and game-runtime research references only; neither is an integrated working Windows stack.
- **StikDebug** (AGPL-3.0-only) and **StikJIT** (MPL-2.0) — external JIT tools, not bundled implementations. Akatsubaki retains its own JIT coordinator, protocol glue and LocalDevVPN callback; no StikDebug or StikJIT implementation source is copied. The repository's one-line `iSteam/universal.js` pointer is not the external upstream script.
- **The Akatsubaki Emu team** - maintainers and contributors of Akatsubaki Emu

These acknowledgements do not imply endorsement, affiliation, redistribution of upstream source, or an operational backend unless explicitly stated above. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for exact pinned revisions and licence boundaries.
## Credits & Licensing

Read the complete [project licence](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md), including upstream attributions, SPDX identifiers, bundled/reference distinctions and GPLv2 Section 3 source-availability information. These documents are bundled in the iOS, tvOS and visionOS app targets and exposed through first-launch credits and Settings.

Project-authored software, build/test code, CI workflows, project configuration and documentation are licensed under **GNU GPL-2.0-only**, except for third-party and reserved-brand files recorded in [`.reuse/dep5`](.reuse/dep5). The native QEMU bridge is now independently authored and classified GPL-2.0-only. The QEMU runtime publication gate remains closed pending review of UTM-origin build/patch inputs, the exact linked dependency closure, corresponding source and the combined distribution model by a qualified reviewer; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The GPL-2.0-only licence does not prohibit commercial distribution or charging for copies; distributors must comply with its licence terms, including the corresponding-source obligations for covered works. The separate branding restrictions protect the project name and artwork, not the GPL freedoms granted to the software.

The “Akatsubaki Emu” name and all project logos, icons, screenshots and artwork in `Icons/` and `screenshots/` are **All Rights Reserved** and are not GPL-licensed. Forks may redistribute modified GPL software under a different name and with original branding; use of the Akatsubaki Emu name or artwork requires separate written permission.

Akatsubaki Emu is an independent project and is not affiliated with, endorsed by or sponsored by Valve Corporation. Steam is a trademark of Valve Corporation. Compatibility with any particular game, service or anti-cheat system is not guaranteed.

---

<div align="center">
  <sub>Developed in the open by the Akatsubaki Emu community.</sub>
</div>
