# Third-party notices

This document distinguishes upstream code used in the build from projects consulted only as references. Copyright and licence terms for third-party material remain unchanged. Akatsubaki Emu does not relicense upstream code.

## QEMU — GPL version 2 with file-level licensing

- Upstream: https://github.com/utmapp/qemu
- Pinned source selected by UTM 5.0.9: QEMU 10.0.12-utm, `https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/qemu-10.0.12-utm.tar.xz`
- QEMU's root `README` states that QEMU as a whole is released under GNU GPL version 2. Its `LICENSE` describes file-level notices, the GPL-2.0-or-later default for unannotated files, and restricted GPL-2.0-only contribution paths. TCG contains BSD/MIT and other separately licensed files. Do not treat the root statement as a substitute for the exact linked-source/object inventory.
- The build must preserve the complete corresponding QEMU source, all local patches, build instructions, file-level licences and dependency notices. The iOS runtime remains distribution-gated until the exact JIT/TCI link closure and bundled dependencies have been reviewed.

## UTM — Apache License 2.0

- Upstream: https://github.com/utmapp/UTM
- Pinned build input: UTM 5.0.9, commit `3d4b8d8cb1ce93a8b1a9610695c12487685f0c15`
- UTM's repository-level licence is Apache-2.0. This licence applies to UTM-authored material covered by that project licence; it does not relicense QEMU or UTM's separately licensed dependencies.
- The UTM iOS archives are intermediate build inputs. Akatsubaki extracts the QEMU runtime framework, required dependency frameworks and firmware/data; it does not bundle UTM's Swift UI wrapper.
- **Outstanding incompatibility:** `iSteam/QEMUNativeBridge.c` explicitly records that it adapts UTM lifecycle/launcher material. Its file-level provenance is therefore `Apache-2.0 AND GPL-2.0-only` in `.reuse/dep5`. Apache-2.0 is not compatible with GPL-2.0-only for a combined derivative work. The bridge must be replaced with independently authored code or the necessary upstream permission obtained before distributing an app that combines it with GPL-2.0-only code. Merely loading QEMU dynamically does not resolve this issue.
- Copyright attribution for the referenced UTM source: Copyright © 2020–2022 osy and UTM contributors. Apache-2.0 text is included in `LICENSES/Apache-2.0.txt`.

## Reference-only projects — no upstream source copied

| Project | Upstream licence | Use in Akatsubaki Emu |
|---|---|---|
| [FEX-Emu / FEXCore](https://github.com/FEX-Emu/FEX) | MIT | Upstream SDK build/evaluation input only; no FEX engine source is vendored into or enabled in the app. Other forks' modifications may carry separate terms. |
| [Box64](https://github.com/ptitSeb/box64) | MIT | Runtime architecture/reference only; no Box64 engine source is copied or shipped as an enabled backend. |
| [DroidDeck](https://github.com/Droid-Deck/DroidDeck) | GPL-3.0-only (see upstream LICENSE) | Feature and architecture reference only; zero upstream source copied. This GPLv3 project is not integrated into Akatsubaki. |
| [MeloNX](https://github.com/emuPlace/MeloNX) | Refer to upstream repository | Conceptual/architectural reference only; zero source code copied or integrated. |
| [a32rt](https://github.com/zw3rk/a32rt) | Apache-2.0 | ARM32 candidate/reference only; no upstream source imported. |
| [Wine](https://github.com/wine-mirror/wine) | LGPL family; check per-file | Windows compatibility research only; not integrated. |
| [Proton](https://github.com/ValveSoftware/Proton) | Mixed; check submodules and components | Game-runtime research only; not integrated. |

## JIT activation references — external tools, no implementation source copied

- [StikDebug](https://github.com/StikDebug/StikDebug) — AGPL-3.0-only upstream tool; external and not bundled. No StikDebug implementation source is copied into Akatsubaki Emu.
- [StikJIT](https://github.com/StikDebug/StikJIT) — MPL-2.0 upstream framework/tool; external and not bundled. No StikJIT implementation source is copied into Akatsubaki Emu.
- LocalDevVPN is an external VPN/helper integration; it is not bundled and no upstream implementation source is copied.
- The repository's `iSteam/universal.js` is a one-line integration pointer. The actual developer-provided upstream script is external and is not included in the app.
- `JITCoordinator.swift`, `JIT26Protocol.c/.h` and `LocalDevVPNCallback.swift` are Akatsubaki-authored integration glue, not copied StikDebug or StikJIT implementation code.

Preserve each external project's own notices and terms if its software is separately redistributed.

## Project licence and brand assets

Project-authored software is GPL-2.0-only except where `.reuse/dep5` records separate third-party or mixed provenance. The UTM-derived bridge described above is not cleared for a GPL-2.0-only combined-app distribution.

The “Akatsubaki Emu” name, logos, icons, screenshots and artwork in `Icons/` and `screenshots/` are reserved and licensed under `LicenseRef-AllRightsReserved`, not under the GPL. The project name and artwork may not be used to identify or promote modified forks without separate written permission.
