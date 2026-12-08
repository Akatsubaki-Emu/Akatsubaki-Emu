# DroidDeck feature-port plan

## Porting rule

DroidDeck is an Android/Linux-oriented project. Its FEX/Proton, Turnip, Gamescope, package-manager, raw USB, and Android device-access assumptions are not drop-in iOS implementations. Port features by preserving their user-facing purpose while replacing platform-specific services with Apple-platform APIs and explicitly documenting unavailable features.

## Planned feature areas

| Area | iOS approach | Current boundary |
|---|---|---|
| Library management | Local `GameStore`, query, favorites and tags | Metadata only; entries are not necessarily executable |
| Per-game profiles | Codable profile files under Application Support | Preferences persist; runtime consumption is incomplete |
| Backup/restore | Versioned JSON via Files document picker | Import validates metadata; executable paths remain untrusted |
| Artwork | App-sandboxed ImageIO cache | Local image import only; no implicit remote fetching |
| Controller input | GameController API and mapping profiles | Host callbacks and partial VNC key mapping |
| Touch gamepad/keyboard | UIKit overlays | Prototype controls; not a complete virtual HID device |
| External storage | Security-scoped URLs and bookmarks | File-level access, not raw USB block devices |
| Linux/Windows | QEMU remains the separate full-system route; planned user-mode route is a Darwin-hosted Linux personality + FEXCore + Wine, then selected Proton components | No complete Linux desktop or Windows game runtime; the Linux personality and all process translators remain unimplemented |
| Graphics | Existing Metal presentation; planned DXVK (D3D8–11) or conditional VKD3D-Proton (D3D12) → Vulkan → MoltenVK → Metal | DirectX translation is not integrated; MoltenVK licensing and actual iPad Vulkan feature coverage are blockers |
| VR/glasses | Apple motion/display APIs where available | Prototype only; no SteamVR or vendor pose stack |

## Implementation locations

- `src/Steam/GameStore.swift`, `GameLibraryQuery.swift`, `GameRuntimeProfile.swift`, `GameArtworkStore.swift`, `DroidDeckFeatureServices.swift`
- `src/Display/ControllerInputManager.swift`, `ControllerMappingStore.swift`, `TouchGamepadView.swift`, `KeyboardOverlayView.swift`
- `src/Runtime/ExternalDriveStore.swift`, `HostDeviceBridge.swift`, `GuestBlockDevice.swift`
- `src/QEMU/` and `src/GPU/` for guest execution/display integration.

## Acceptance criteria

A feature is not marked implemented solely because a model, enum, settings row, or source file exists. Require a concrete adapter, target-platform build, and relevant device test. See [DroidDeck port status](DROIDDECK_PORT_STATUS.md).


## Planned Linux and Windows runtime architecture (2026-12-08)

The iOS plan does **not** emulate a complete ARM64 Linux kernel. iOS is already the ARM64/Darwin host. Kenran Butō will implement only the x86-64 Linux user-mode ABI and host services required by a versioned x86-64 rootfs and FEXCore. FEXCore translates x86-64 instructions to ARM64; Wine supplies Windows APIs; selected Proton components are added after Wine console applications pass. Extend existing process, memory, syscall, ELF, VFS, thread and signal owners rather than creating a second Linux runtime.

The intended graphics order is DXVK D3D8–11 → Vulkan → MoltenVK → Metal, beginning with D3D8/9 after the Wine baseline. D3D12 is a later conditional VKD3D-Proton target only if the exact iOS Vulkan feature set is sufficient; otherwise it requires a custom D3D12-to-Metal RHI. Apple's Metal Shader Converter converts shader IR; it is not a D3D12 API implementation. The pinned FEXCore and upstream MoltenVK licensing gates remain unresolved for the app's GPL-2.0-only combined work.

This is a roadmap only. FEXCore is not app-linked, the Linux personality is not implemented, Wine/Proton and DXVK/VKD3D-Proton are not integrated, and no DirectX game or physical iPad Windows execution is verified. Complete the P0 physical-device first-playable milestone before this work. See [the detailed Linux/DirectX plan](IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md).
