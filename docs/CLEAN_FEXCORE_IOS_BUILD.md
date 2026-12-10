# Clean upstream FEXCore iOS ARM64 build

## Purpose

Build a static-library probe from the clean upstream FEXCore source bundle vendored in this repository. This is separate from the Madeira-modified private build, whose pinned `c306f03` source contains GPL-3.0-or-later-affected modifications and must not be linked or shipped in Akatsubaki Emu.

## Exact source pins

- FEX upstream: `f9c0c5acf58cac6d553ead1c79224d4283e1d2c1`
- fmt: `c07e2aa4b130b4fd359a1c6455a5201b17af01fa`
- xxHash: `e626a72bc2321cd320e953a0ccf1584cad60f363`
- unordered_dense: `3234af2c03549bc85656bfd3a86993bf1cd8aef1`

The source filter includes FEXCore, CodeEmitter, FEXHeaderUtils, Data/CMake, Cephes and Berkeley SoftFloat-3e. It excludes the FEX root application, Linux/Windows frontends, Vulkan/DRM headers, VIXL/Zydis disassembler dependencies, Catch2/test binaries, jemalloc and rpmalloc. FEX allocator and jemalloc paths are disabled in the wrapper.

## Licence boundary

- FEXCore and retained FEX support source use the upstream MIT baseline.
- fmt and unordered_dense retain their MIT notices.
- xxHash retains its BSD-2-Clause licence and test notices.
- Cephes retains its BSD permission notice.
- Berkeley SoftFloat-3e source files retain their BSD-3-Clause copyright/licence headers.
- All upstream notices remain in the vendored tree. This is a root/file-level screening result, not a completed audit of every generated file or transitive dependency. No binary is linked into the application by this workflow.

## Build

On a macOS host with Xcode and CMake:

```sh
bash scripts/build_clean_fexcore_ios.sh
```

The script targets iOS device arm64, uses the vendored source, disables optional host-specific allocator/disassembler/profiler features, builds the `FEXCore` static target and verifies the architecture of every generated static library with `xcrun lipo`.

GitHub Actions runs the same script through `.github/workflows/build-clean-fexcore-ios.yml` and uploads `clean-upstream-fexcore-ios-arm64` as a short-retention CI artifact. No build output is committed to the source tree.

## Known limitations

- Upstream FEXCore is not a complete Linux guest runtime. Linux process, syscall, signal, memory-map, thread, file-descriptor and loader integration remains separate work.
- The vendored upstream tree is copied to the build directory before applying the project-owned Apple compatibility overlay; the committed upstream snapshot remains unchanged. The overlay maps `malloc_usable_size` to Apple's `malloc_size`, maps thread naming to `pthread_setname_np`, returns `ENOTSUP` for unsupported `prctl` operations, uses `pthread_sigmask` for POSIX signal masks, selects the `std::filesystem` implementation instead of Linux `sendfile`/`linux/limits.h` in FEXHeaderUtils, and substitutes `std::shared_mutex` for the Linux futex-based writer-priority lock. The shared-mutex fallback is a correctness/build probe, not a performance-equivalent replacement; a native Apple wait/wake implementation and contention benchmarks remain required. Apple-specific linker garbage collection is left to the final application link. Its iOS compatibility headers map `malloc_usable_size` to Apple's `malloc_size`, map thread naming to `pthread_setname_np`, and return `ENOTSUP` for unsupported `prctl` operations. Huge-page advice constants are compile-time compatibility only; iOS does not provide Linux transparent-huge-page semantics.
- iOS 16 KiB page-size handling, executable-memory/W^X policy, code-cache placement, cache maintenance, signal delivery and host ABI adaptations remain unimplemented or unverified.
- A successful static-library build is not proof of runtime correctness, app integration, performance or physical iPad execution.
- Keep the FEXCore backend capability disabled until the complete licence audit, app link, runtime tests and physical-device acceptance pass.

## Status

`UNTESTED` until the new GitHub Actions workflow completes. A failure is a build-probe result to fix; it does not justify falling back to the GPL-3.0-affected Madeira archive.
