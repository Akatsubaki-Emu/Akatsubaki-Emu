# DroidDeck port status

This status reflects the source-level readiness inventory in `src/Steam/DroidDeckFeatureServices.swift`. It is not a physical-device test report.

## Partial

- Library management: local metadata, favorites and query are present; game execution is not implied.
- Per-game profiles: settings can be persisted; active runtime consumption is incomplete.
- Library backup: versioned JSON import/export exists; executable paths are metadata and are not reconnected automatically.
- Document-picker import: file selection/copy flows exist; persistent provider access can still fail.
- Controller input: GameController callbacks and mappings exist; complete guest-device input is not established.
- Touch gamepad: host UI prototype; not a complete guest HID device.
- Performance targets: resolution/FPS preferences and diagnostics exist; guest rendering may not honor them.
- External storage bookmarks: file-level security-scoped access exists; raw USB block-device passthrough does not.
- SteamOS gaming profile: profile/configuration exists; no SteamOS image is bundled.

## Unavailable

- Linux desktop boot and Flatpak/AppImage execution.
- Wine/Proton Windows compatibility.
- FEXCore runtime on iOS.
- Darwin-hosted x86-64 Linux user-mode personality for FEXCore.
- Wine/Proton Windows compatibility runtime.
- DXVK (D3D8–D3D11) and VKD3D-Proton (D3D12).
- MoltenVK/Vulkan-to-Metal runtime (also subject to the GPL-2.0-only combined-work licence gate).
- Turnip Vulkan driver integration.
- Frame generation.
- SteamVR.
- Vendor-specific glasses pose tracking.
- Raw USB block-device passthrough.
- Verified full-system QEMU guest boot.

## Planned Linux and Windows architecture — not available yet

The target is a minimum x86-64 Linux user-mode personality hosted by Darwin/iOS, not a complete ARM64 Linux kernel or ARM64 Linux guest. FEXCore translates x86-64 Linux userspace to ARM64; Wine provides Win32/NT compatibility; selected Proton components follow after Wine console applications pass. The rootfs is x86-64 Linux userspace.

The graphics plan is DXVK → Vulkan → MoltenVK → Metal for D3D8–D3D11. D3D12 is conditional on VKD3D-Proton exposing all required Vulkan features on the target iPad; otherwise it needs a custom D3D12-to-Metal RHI. Apple's Metal Shader Converter is a shader converter, not a complete Direct3D API layer.

This plan is not implementation evidence. FEXCore's pinned GPL-3.0-or-later changes and MoltenVK's Apache-2.0 licence are unresolved for the current GPL-2.0-only combined app. The Linux personality, Wine/Proton, graphics translators and physical Windows game execution remain unavailable. The P0 physical-device first-playable milestone comes first. See [the detailed plan](IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md).
## Verification required

1. Build the iOS target and install on a physical supported device.
2. Test library import, backup/restore and artwork replacement.
3. Test controller connect/disconnect and touch-control transitions.
4. Boot a known-good Linux image through the packaged QEMU runtime.
5. Verify display protocol, keyboard, pointer and controller input.
6. Verify stop/cleanup, relaunch constraints and persistent disk state.
7. Update this page only with linked commit, CI and device-test evidence.

Do not describe Akatsubaki Emu as a working Windows/Steam game emulator until the Windows runtime, compatibility layers, and physical game tests exist.
