# CAHighFPS display-pacing integration

**Status:** architecture integration recorded; native implementation work remains staged behind the existing display/performance owners.  
**Upstream:** https://github.com/PoomSmart/CAHighFPS  
**Upstream licence:** MIT. This plan studies the implementation; it does not copy or vendor CAHighFPS source.  
**Application licence:** GPL-2.0-only. MIT is compatible for a future source adaptation, subject to retaining the upstream copyright and licence notice.

## Decision

Integrate the useful display-pacing techniques from CAHighFPS into Akatsubaki's existing native display pipeline. Do **not** bundle the original Theos tweak, install a substrate hook, inject into other processes, or require a jailbreak. CAHighFPS is a jailbreak tweak that hooks CoreAnimation and Metal APIs in selected processes; Akatsubaki must use public Apple APIs inside its own process and remain usable on stock iOS/iPadOS.

This is a display/rendering optimisation, not a CPU-emulation acceleration. It does not make a guest produce frames faster than its renderer, remove GPU bottlenecks, or guarantee a higher physical refresh rate.

## Upstream techniques to adapt

CAHighFPS covers three CoreAnimation timing APIs and a Metal presentation path:

- CADisplayLink.frameInterval for legacy systems.
- CADisplayLink.preferredFramesPerSecond for the intermediate API.
- CADisplayLink.preferredFrameRateRange on iOS 15 and later.
- Metal drawable queue depth through CAMetalLayer.maximumDrawableCount.
- Presentation pacing through CAMetalDrawable.presentAfterMinimumDuration and the command-buffer presentation equivalent.
- A maximum-refresh default (FPS 0), optional fixed FPS, per-app selection and explicit system-wide/blacklist modes.

The upstream preference UI and system-wide process injection are not ported. Akatsubaki owns its own per-emulator display settings; it must never alter SpringBoard or other applications.

## Existing Akatsubaki implementation (inspect before extending)

The current main branch already contains these owners:

| Existing owner | Current responsibility | Integration status |
|---|---|---|
| src/Performance/DisplayCapabilities.swift | Reads the platform maximum refresh rate via UIScreen.main.maximumFramesPerSecond; visionOS uses a conservative ceiling | Reuse; do not add another capability detector |
| src/Performance/FramePacer.swift | Creates a CADisplayLink, selects a configured target, uses preferredFrameRateRange on iOS 15+ and measures observed FPS | Partial; monitor is not yet documented as driving QEMU guest scheduling |
| src/Core/RuntimeSettings.swift | Persists 24–120 FPS choices and custom FPS | Reuse; extend only if an explicit “Display maximum / Adaptive” mode is required |
| iSteam/SettingsViewController.swift | Exposes display/FPS choices | Reuse; keep controls scoped to the emulator |
| src/GPU/MetalGPUBackend.swift | Presents guest framebuffer textures through MTKView and Metal command buffers | Partial; view FPS is clamped to display maximum, but drawable-depth and minimum-duration policy are not configurable |
| src/Performance/PerformanceManager.swift | Reports display maximum and selected target | Must report measured presentation rate separately from requested target |

The existing FramePacer uses a 24 FPS minimum in its iOS 15 range even when the selected target is lower or the device is allowed to choose a lower cadence. This must be reviewed against the selected power/performance policy rather than copying CAHighFPS values blindly. The current Metal backend uses commandBuffer.present(drawable); it does not currently force a presentation duration.

## Integration work

### P0 — correctness and capability model

1. Keep DisplayCapabilities as the single source of the host display's supported maximum. Query the active screen/window when multi-display or external-display support is introduced; do not cache one global screen maximum forever.
2. Distinguish **requested FPS**, **display maximum**, **observed FPS**, and **guest-produced FPS** in settings and diagnostics. A display-link callback count is not proof that a guest frame was rendered or presented.
3. Add an explicit maximum/adaptive mode if product UX requires it. Represent it as a setting value, not a magic custom FPS. Clamp fixed requests to the actual display maximum.
4. For iOS 15+, use CAFrameRateRange with a policy-derived minimum, preferred and maximum. Do not pin minimum to the maximum by default: that prevents normal power/thermal downshifting. Legacy devices use the supported preferredFramesPerSecond path; only use deprecated frameInterval if a verified deployment target requires it.
5. Preserve pause/background/foreground semantics. Stop or suspend display callbacks when the guest view is not visible; restart cleanly when it becomes active. Never create duplicate display links.

### P1 — Metal presentation

1. Keep the existing MTKView and framebuffer-slot lifecycle. Do not add a second renderer or copy CAHighFPS runtime hooks.
2. Expose a small presentation policy in the existing GPU backend: system/default drawable queue depth first, optional low-latency depth only after measurement. CAHighFPS uses a depth of two; this is a candidate policy, not a universal optimum. Validate stalls, memory use and frame latency before changing the default.
3. Add optional minimum-duration pacing only when the guest produces frames faster than the selected target and measurements show it helps. Avoid adding a fixed delay to every presentation by default; it can add latency and interact badly with variable refresh.
4. Ensure all presentation changes remain on the supported Metal path and preserve current framebuffer generation, dirty-region, reader-count and session-cancellation invariants.
5. Do not report a requested 120 FPS as achieved on a 60 Hz display. The display and OS remain authoritative and may choose a lower rate for thermal, power or visibility reasons.

### P2 — validation and tuning

- Unit/source-contract tests for target clamping, maximum/adaptive mode, range construction and fallback API selection.
- Tests for foreground/background, pause/resume, guest stop/restart, display changes and settings changes while a guest is running.
- Metal tests comparing default drawable depth with a two-drawable low-latency policy; measure frame time, dropped frames, queue stalls, memory and input-to-photon latency where instrumentation permits.
- Run identical workloads at 30/40/60 and the device maximum; record device model, OS, display maximum, requested target, observed presented FPS, thermal state, power mode and battery impact.
- Validate on physical hardware. Simulator and hosted builds do not establish ProMotion or physical presentation behaviour.

## Platform and configuration notes

- Apple documents that iPhone apps must set CADisableMinimumFrameDurationOnPhone = true in Info.plist to request rates above 60 Hz through preferredFrameRateRange. Apple says iPad Pro does not require this key. Do not add it indiscriminately to all targets; gate any future addition to the appropriate iPhone target and verify the supported device/OS behaviour.
- A device's panel maximum is not a promise that every app/view can sustain that rate. GPU load, guest rendering, thermal policy and OS scheduling still apply.
- Higher frame rates can materially increase power use. Keep a conservative default and let users select a lower target.
- The project currently targets iOS 16+, so the modern frame-rate-range API is available on the primary iOS deployment target. Retain a guarded fallback only where shared platform targets require it.

## Licensing and provenance

CAHighFPS is MIT-licensed. If Akatsubaki later copies or adapts any upstream source, preserve the full upstream copyright and MIT permission notice in the distributed source and third-party notices, record exact commit and file provenance, and add precise per-file REUSE metadata. Do not add CAHighFPS to the app's linked dependency closure merely to obtain these techniques.

Current work is an independently implemented integration plan only. No CAHighFPS source, binary, tweak package, Theos dependency or substrate runtime is included in Akatsubaki Emu.

## Acceptance criteria

- Existing FPS settings remain functional and clamp to the active display's capability.
- Requested, guest-produced and actually presented frame rates are reported distinctly.
- No duplicate CADisplayLink or GPU presentation path is introduced.
- Metal framebuffer ownership/session-generation safety remains intact.
- App remains functional on stock iOS/iPadOS without jailbreak, private API hooks or special entitlements.
- Physical-device measurements demonstrate whether the new pacing policy improves frame pacing or latency without unacceptable power/memory regressions.
