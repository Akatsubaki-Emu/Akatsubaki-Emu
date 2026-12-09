# DroidDeck feature port: plan and status

**Status:** Partial host-side feature prototypes; this is a source-level inventory, not a physical-device test report. Recheck the implementation and current CI before changing any status.

## Porting rule

DroidDeck is an Android/Linux-oriented project. Its FEX/Proton, Turnip, Gamescope, package-manager, raw USB and Android device-access assumptions are not drop-in iOS implementations. Preserve the user-facing purpose while replacing platform-specific services with Apple-platform APIs and explicitly documenting unavailable features.

## Current implementation status

The inventory below reflects the current source-level readiness described by `src/Steam/DroidDeckFeatureServices.swift`. A model, enum, settings row or source file alone does not establish a working feature.

### Partial

- **Library management:** local metadata, favorites and query are present; game execution is not implied.
- **Per-game profiles:** settings can be persisted; active runtime consumption is incomplete.
- **Library backup:** versioned JSON import/export exists; executable paths are metadata and are not reconnected automatically.
- **Document-picker import:** file selection/copy flows exist; persistent provider access can still fail.
- **Artwork:** local image import/cache path; no implicit remote fetching.
- **Controller input:** GameController callbacks and mappings exist; complete guest-device input is not established.
- **Touch gamepad and keyboard:** host UI prototype; not a complete guest HID device.
- **Performance targets:** resolution/FPS preferences and diagnostics exist; guest rendering may not honor them.
- **External storage bookmarks:** file-level security-scoped access exists; raw USB block-device passthrough does not.
- **SteamOS gaming profile:** profile/configuration exists; no SteamOS image is bundled.
- **VR/glasses:** motion/display prototypes only; no SteamVR or vendor pose stack.

### Unavailable

- Linux desktop boot and Flatpak/AppImage execution.
- FEXCore runtime on iOS and the Darwin-hosted x86-64 Linux user-mode personality.
- Wine/Proton Windows compatibility runtime.
- DXVK (D3D8–D3D11) and VKD3D-Proton (D3D12).
- MoltenVK/Vulkan-to-Metal runtime; the GPL-2.0-only combined-work licence gate and actual iPad Vulkan feature coverage must be resolved.
- Turnip Vulkan driver integration and frame generation.
- SteamVR and vendor-specific glasses pose tracking.
- Raw USB block-device passthrough.
- Verified full-system QEMU guest boot on a physical iOS device.

## Planned feature areas

| Area | iOS approach | Current boundary |
|---|---|---|
| Library management | Existing `GameStore`, query, favorites and tags | Metadata only; entries are not necessarily executable |
| Per-game profiles | Codable profile files under Application Support | Preferences persist; runtime consumption is incomplete |
| Backup/restore | Versioned JSON via Files document picker | Import validates metadata; executable paths remain untrusted |
| Artwork | App-sandboxed ImageIO cache | Local image import only |
| Controller input | GameController API and mapping profiles | Host callbacks and partial VNC key mapping |
| Touch controls | UIKit overlays | Prototype controls; not a complete virtual HID device |
| External storage | Security-scoped URLs and bookmarks | File-level access, not raw USB block devices |
| Linux/Windows | Separate QEMU full-system route; planned Darwin-hosted Linux personality + one selected x86-64 translator + Wine, then selected Proton components | No complete Linux desktop or Windows game runtime |
| Graphics | Existing Metal presentation; planned DXVK or conditional VKD3D-Proton → Vulkan → MoltenVK → Metal | DirectX translation is not integrated; licence and iPad feature gates remain |
| VR/glasses | Apple motion/display APIs where available | Prototype only |

## Planned Linux and Windows architecture

The iOS plan does **not** emulate a complete ARM64 Linux kernel. iOS is already the ARM64/Darwin host. Kenran Butō is intended to provide the x86-64 Linux user-mode ABI and host services required by a versioned x86-64 rootfs and one selected process translator. FEXCore is the preferred candidate; Box64 is an alternative, not a second engine executing the same process. Wine supplies Windows APIs; selected Proton components follow only after Wine console applications pass.

The graphics sequence is DXVK (D3D8–D3D11) → Vulkan → MoltenVK → Metal. D3D12 is a later conditional VKD3D-Proton target only if the exact iOS Vulkan feature set is sufficient; otherwise it requires a custom D3D12-to-Metal RHI. Apple's Metal Shader Converter converts shader IR; it is not a D3D12 API implementation.

This is a roadmap, not implementation evidence. The pinned FEXCore build contains GPL-3.0-or-later changes and remains unlinked from the GPL-2.0-only app. MoltenVK has a separate Apache-2.0 combined-work review. The Linux personality, Wine/Proton, DXVK/VKD3D-Proton and DirectX execution are not integrated. Complete the physical-device first-playable milestone first. See [the Linux/DirectX architecture plan](IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md) and [the FEXCore audit](FEXCORE_IOS_PORT_AUDIT.md).

## Implementation locations

- `src/Steam/GameStore.swift`, `GameLibraryQuery.swift`, `GameRuntimeProfile.swift`, `GameArtworkStore.swift`, `DroidDeckFeatureServices.swift`
- `src/Display/ControllerInputManager.swift`, `ControllerMappingStore.swift`, `TouchGamepadView.swift`, `KeyboardOverlayView.swift`
- `src/Runtime/ExternalDriveStore.swift`, `HostDeviceBridge.swift`, `GuestBlockDevice.swift`
- `src/QEMU/` and `src/GPU/` for guest execution/display integration.

## Acceptance criteria

A feature is implemented only after a concrete adapter, target-platform build and relevant device test exist. Verify library import, backup/restore, artwork replacement, controller connect/disconnect, touch-control transitions, guest boot, display/input, stop/cleanup and persistent state. Do not describe Akatsubaki Emu as a working Windows/Steam game emulator until the Windows runtime, compatibility layers and physical game tests exist.

## Verification boundary

A simulator build, source-level prototype, host test, queued CI job or IPA artifact is not physical-device validation. Record the exact commit, CI run, artifact and device model/OS for each verified result.
