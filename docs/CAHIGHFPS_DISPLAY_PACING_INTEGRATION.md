# CAHighFPS display-pacing integration

**Status:** native display-pacing integration implemented in the existing display/performance owners; hosted validation and physical-device tuning are pending.  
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
| src/Performance/FramePacer.swift | Owns the single CADisplayLink scheduler, adaptive/fixed ranges, lifecycle pausing and separate callback/guest/presented counters | Integrated; drives the existing Metal display update path, not QEMU CPU scheduling |
| src/Core/RuntimeSettings.swift | Persists fixed/custom FPS and the explicit Maximum (adaptive) mode (0 sentinel) | Integrated |
| iSteam/SettingsViewController.swift | Exposes display/FPS choices | Reuse; keep controls scoped to the emulator |
| src/GPU/MetalGPUBackend.swift | Coalesces latest-frame updates on display-link ticks; configures a two-drawable CAMetalLayer and fixed-rate minimum-duration presentation | Integrated; physical tuning remains |
| src/Performance/PerformanceManager.swift | Reports display maximum, requested target, display-link callbacks, guest frame submissions and Metal presented frames separately | Integrated |

FramePacer now drives the paused, manually-drawn MTKView: published guest frames are coalesced and the newest frame is requested on the next display-link tick. Adaptive maximum uses a 30 FPS minimum and the reported display maximum as preferred/maximum; fixed mode pins minimum/preferred/maximum to the clamped target. The Metal layer uses a two-drawable queue, fixed targets use command-buffer minimum presentation duration, and adaptive mode leaves timing to Core Animation. Guest submissions and Metal presented-frame callbacks are measured separately from display-link callbacks.

## Integration work

### P0 — correctness and capability model

1. Keep DisplayCapabilities as the single source of the host display's supported maximum. The current implementation uses its existing device-level maximum; query the active screen/window when multi-display or external-display support is introduced.
2. Implemented: diagnostics distinguish **requested FPS**, **display maximum**, **display-link callback rate**, **guest frame submissions**, and **Metal presented-frame rate**.
3. Implemented: Maximum (adaptive) stores 0 as its sentinel; fixed requests clamp to the reported display maximum.
4. Implemented: adaptive mode uses CAFrameRateRange(minimum: 30, preferred: display maximum, maximum: display maximum); fixed mode pins all three values to the clamped target. Legacy systems use preferredFramesPerSecond = 0 for maximum or the selected fixed rate. No deprecated frameInterval hook is used.
5. Implemented: the shared display link pauses on app background and resumes on foreground; Metal backend stop invalidates it and start creates one. Physical lifecycle testing remains required.

### P1 — Metal presentation

1. Implemented: the existing MTKView and framebuffer-slot lifecycle are retained; no second renderer or runtime hook is introduced.
2. Implemented: CAMetalLayer.maximumDrawableCount = 2 bounds queued drawables and is intended to reduce queueing latency. Physical-device benchmarking is still required to validate the trade-off.
3. Implemented: fixed-rate modes use present(_:afterMinimumDuration:) with 1 / selected FPS; adaptive maximum uses ordinary present() so the system retains variable-refresh control. Measure latency and cadence on device before claiming a gain.
4. Ensure all presentation changes remain on the supported Metal path and preserve current framebuffer generation, dirty-region, reader-count and session-cancellation invariants.
5. Do not report a requested 120 FPS as achieved on a 60 Hz display. The display and OS remain authoritative and may choose a lower rate for thermal, power or visibility reasons.

### P2 — validation and tuning

- Unit/source-contract tests for target clamping, maximum/adaptive mode, range construction and fallback API selection.
- Tests for foreground/background, pause/resume, guest stop/restart, display changes and settings changes while a guest is running.
- Metal tests comparing default drawable depth with a two-drawable low-latency policy; measure frame time, dropped frames, queue stalls, memory and input-to-photon latency where instrumentation permits.
- Run identical workloads at 30/40/60 and the device maximum; record device model, OS, display maximum, requested target, observed presented FPS, thermal state, power mode and battery impact.
- Validate on physical hardware. Simulator and hosted builds do not establish ProMotion or physical presentation behaviour.

## Platform and configuration notes

- Apple documents CADisableMinimumFrameDurationOnPhone as an iOS 15+/iPadOS 15+ Info.plist key that allows an app to request any frame rate supported by the display. Akatsubaki sets this public key to true in iSteam/Info.plist. It does not guarantee the OS will grant the requested cadence. Akatsubaki does not hook or query the private CADisableMinimumFrameDuration key used by CAHighFPS.
- A device's panel maximum is not a promise that every app/view can sustain that rate. GPU load, guest rendering, thermal policy and OS scheduling still apply.
- Higher frame rates can materially increase power use. Keep a conservative default and let users select a lower target.
- The project currently targets iOS 16+, so the modern frame-rate-range API is available on the primary iOS deployment target. Retain a guarded fallback only where shared platform targets require it.

## Licensing and provenance

CAHighFPS is MIT-licensed. If Akatsubaki later copies or adapts any upstream source, preserve the full upstream copyright and MIT permission notice in the distributed source and third-party notices, record exact commit and file provenance, and add precise per-file REUSE metadata. Do not add CAHighFPS to the app's linked dependency closure merely to obtain these techniques.

The native integration is independently implemented using public Apple APIs. No CAHighFPS source, binary, tweak package, Theos dependency or substrate runtime is included in Akatsubaki Emu. The MIT reference remains attribution-only because no upstream source was copied.

## Acceptance criteria

- Existing fixed FPS settings remain functional; Maximum (adaptive) is stored as 0 and fixed targets clamp to the reported display maximum.
- Requested target, display-link callbacks, guest frame submissions and Metal presented frames are reported distinctly.
- No duplicate CADisplayLink or GPU presentation path is introduced.
- Metal framebuffer ownership/session-generation safety remains intact.
- App remains functional on stock iOS/iPadOS without jailbreak, private API hooks or special entitlements.
- Physical-device measurements demonstrate whether the new pacing policy improves frame pacing or latency without unacceptable power/memory regressions. This criterion is not yet verified.
