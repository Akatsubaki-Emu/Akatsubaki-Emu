# Repository documentation

This directory contains maintained engineering guides. Use this index rather than duplicating setup, architecture or status notes in new files. Historical run-by-run evidence belongs in the message board and must not be treated as current status.

## First playable, builds and releases

- [First-playable iOS acceptance](FIRST_PLAYABLE_IOS_ACCEPTANCE.md) — physical-device acceptance gates and evidence boundaries.
- [Core-only iOS diagnostic build](CORE_ONLY_IOS_TEST_BUILD.md) — QEMU-free IPA and smoke-kit workflow.
- [Ubuntu guest image](UBUNTU_GUEST_IMAGE.md) — guest-image creation and validation.
- [QEMU build workflow](QEMU_BUILD_WORKFLOW.md) — dependency build and packaging.
- [QEMU distribution review](QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md) — source, notices and distribution checks.
- [Release channels](RELEASES.md) — release and artifact conventions.

## Architecture and runtime

- [Extended architecture and implementation plan](ARCHITECTURE_PLAN.md) — full component graph, subsystem tables, execution boundaries, licensing gates and delivery milestones.

- [Kenran Butō hybrid runtime](HYBRID_RUNTIME_ARCHITECTURE.md) — component ownership, routing and execution boundaries.
- [AOT execution ABI](KENRAN_BUTO_AOT_ABI.md) — supported translation contract and fallback rules.
- [Host-device bridge](HOST_DEVICE_BRIDGE.md) — host service boundary.
- [Linux host personality and DirectX translation](IOS_LINUX_HOST_RUNTIME_AND_DIRECTX_TRANSLATION.md) — planned Linux/Wine/Proton and graphics architecture.
- [Windows ARM64 static translation](WINDOWS_ARM64_STATIC_TRANSLATION.md) — Windows translation scope.
- [JIT activation and iOS memory limits](JIT_ACTIVATION.md) — optional executable-memory path, signing entitlements and platform limits.
- [tvOS](TVOS.md) — tvOS target constraints.

## Upstream components and integrations

- [GPL-2.0-compatible upstream components](GPL2_COMPATIBLE_UPSTREAM_COMPONENTS.md) — expanded candidate matrix, Plus routing and licence gates.
- [Vendored upstream source inventory and workflow](VENDORED_UPSTREAM_SOURCES.md) — exact pins, source-only vendor workflow and integration boundaries.
- [Excluded and not-yet-admitted upstream candidates](../third_party/upstream/EXCLUDED_CANDIDATES.md) — GPL-2.0-only admission boundaries and mixed-licence review register.
- [Upstream audit inventory requirements](VENDORED_UPSTREAM_SOURCES.md#reproducibility) — checked-in per-file audit evidence required before import.
- [Clean upstream FEXCore iOS build](CLEAN_FEXCORE_IOS_BUILD.md) — separate MIT-baseline source build probe and its current limitations.
- [Akatsubaki Plus integration roadmap](https://github.com/Akatsubaki-Emu/akatsubaki-plus/blob/main/docs/plan.md) — GPL-3.0-or-later optional integrations and separate distribution boundaries.
- [FEXCore iOS build](FEXCORE_IOS_FORK_BUILD.md) — reproducible build procedure.
- [FEXCore and Box64 audit](FEXCORE_IOS_PORT_AUDIT.md) — provenance, licence and integration status.
- [DroidDeck feature port](DROIDDECK_PORT.md) — consolidated feature plan and source-level status.
- [CAHighFPS display pacing](CAHIGHFPS_DISPLAY_PACING_INTEGRATION.md) — native display-pacing adaptation.

## Repository operations and historical requirements

- [Git synchronization](GIT_SYNC.md) — canonical GitHub and mirror policy.
- [Legacy feature parity](LEGACY_FEATURE_PARITY.md) — historical requirement inventory; check current code and board evidence before relying on it.

## Maintenance rules

- Update the nearest existing guide instead of creating a parallel document.
- Keep implementation status, plans and historical snapshots clearly separated.
- Preserve third-party licence notices and attribution.
- Validate links and code examples after edits.
- Keep English, Hong Kong Traditional Chinese and Japanese user-facing documentation aligned when behavior or compatibility changes.
