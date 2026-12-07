# FEXCore iOS upstream build and integration boundary

**Checked:** 2026-12-07  
**Purpose:** produce a reproducible arm64-apple-ios FEXCore static-library build for later Kenran Butō integration. This is a build-validation step, not an operational guest runtime.

## Pinned source

- Repository: `https://github.com/FEX-Emu/FEX`
- Exact upstream commit: `c306f03fb5b5fdc82844b6884ed6c63db2de9ce3`
- FEXCore source-tree SHA: `1e27ee900e2cfebe6e42720f222b3fd5795f01a6`
- Top-level CMake blob SHA: `1924a1cc7b1fb8b3d1da451d2ed86d294b891869`
- `.gitmodules` blob SHA: `3c3b06004e21dea5c9e653fc8f2480d229a89dc7`
- The previously validated `willfaust/FEX@1dc6ed4932bd231df1c53dd7b8043ffdee0ac34a` tree differs from this upstream pin only in `Readme.md`; the FEXCore subtree, top-level CMake and submodule manifest are identical. CI now checks out upstream directly and verifies these tree/blob pins.
- The pinned upstream top-level CMake accepts `CMAKE_SYSTEM_NAME=iOS` and an arm64 host. The recipe builds FEXCore and its static dependencies only, not the Linux frontend, Windows frontend or ARM64EC/WOW64 modules.
- The repository pins transitive submodules in `.gitmodules`; CI checks them out recursively and verifies that no submodule is missing or diverged.

## Build and validation

Run on a macOS host with Xcode, CMake, Ninja and Git:

```sh
mkdir -p build/third_party
git clone https://github.com/FEX-Emu/FEX.git build/third_party/FEX
cd build/third_party/FEX
git checkout --detach c306f03fb5b5fdc82844b6884ed6c63db2de9ce3
git submodule update --init --recursive
cd ../../..
FEX_SOURCE_DIR="$PWD/build/third_party/FEX" bash scripts/build_fexcore_ios.sh
```

The build is configured for `arm64-apple-ios`, the iPhoneOS SDK, the app's iOS 16 deployment floor, generic ARM64 tuning and no LTO. It builds the FEXCore and required static dependency archives, verifies every archive is arm64, checks the public context/thread API symbols, and checks an object file's Mach-O load command for the iOS platform. It packages headers, the Apple `libFEXCoreAppleCompat.a` cache-flush shim, ordered `link_libraries.txt`, hashes, pinned submodule revisions and all root/third-party licence notices into `build/fexcore-ios-dist/` by default.

The `FEXCore iOS ARM64 build` workflow runs this validation on main and retains a private, seven-day artifact. The artifact is not a release and is not linked into the app yet.

## Licensing and provenance

- Upstream FEX code remains MIT licensed; preserve its copyright and `LICENSE` text.
- The pinned source tree contains the root `LICENSE-MADEIRA.md` and `COPYING.GPL-3.0` notices as well as the MIT root licence and `FEXCore/LICENSE`. Preserve all of them and the pinned submodule provenance in the artifact.
- The FEXCore subtree has its own MIT licence. The recipe builds the FEXCore target and its listed static dependencies, not the separate Windows/ARM64EC frontends. Retaining the repository-level GPL-3.0 notices is provenance preservation; it does not by itself establish that the FEXCore archives contain or are relicensed by those modifications. Audit the exact compiled object and dependency closure before integration or distribution.
- The artifact includes `libFEXCoreAppleCompat.a`, a small Apple `__clear_cache` compatibility shim implemented with `sys_icache_invalidate`, plus `link_libraries.txt`. This resolves the consumer link symbol only; it does not grant executable-memory permissions, bypass W^X, or make the FEXCore JIT operational on stock iOS.
- The previously inspected Madeira fork's Apple Metal Shader Converter permission is not included; this build does not include the converter or DXMT.
- Do not redistribute the combined app/runtime until the exact source/object closure and notices have been reviewed. The upstream Madeira licensing document itself identifies lawyer review and a clean-machine rebuild/relink/install check as open release requirements.

## Integration boundary

The Madeira repository's `FEXBridge.mm` is a useful API reference, not production code to copy. Its inspected proof-of-concept uses a single global context, a minimal `write`/`exit` syscall handler, a hard-coded A15 feature profile and a global `longjmp` exit path. Those choices are not safe for multiple guest processes, normal signal delivery, blocking syscalls or thread lifecycle.

Kenran Butō must retain its existing AOT translator, translation cache, diagnostic interpreter and no-JIT fallback. A future FEXCore adapter must:

1. Own one FEXCore context and thread set per guest process, with deterministic teardown.
2. Reuse or extend the existing 16-KiB-aware StikDebug W^X arena through allocator hooks; handle cache invalidation, exhaustion and JIT revocation without writable-executable pages.
3. Probe the real ARM64 host features and expose only correctly implemented guest CPUID features.
4. Route Linux syscalls through a memory-safe ABI adapter; do not pass guest pointers directly to host APIs.
5. Add guest-address-space mapping, ELF relocations/dynamic loader, TLS, signals, clone/thread lifecycle, futexes, file descriptors and filesystem semantics.
6. Side-exit unsupported instructions and unavailable JIT execution to Kenran Butō's interpreter without losing guest state.
7. Pass the same ELF, syscall, memory, stop/resume, repeated-launch and cleanup tests as the interpreter before the router can advertise FEXCore as `validatedSubset`, and pass physical iPad guest execution before `operational`.

FEXCore is a Linux x86-64 user-mode translator. It does not boot a Linux/Windows kernel and cannot replace QEMU TCI for the first full-system iOS playable milestone. Windows PE execution additionally needs Wine/Proton and Win32/NT services; graphics translation remains a separate subsystem.
