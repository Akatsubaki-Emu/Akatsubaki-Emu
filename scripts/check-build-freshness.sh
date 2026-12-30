#!/usr/bin/env bash
# Return true when this run is still the newest build-relevant revision of main.
# Scopes mirror release, Core-only IPA, FEXCore, platform and Kenran Butō AOT inputs.
set -euo pipefail

base_sha="${1:-${GITHUB_SHA:-}}"
scope="${2:-full}"
if [ -z "$base_sha" ]; then
  echo "A base commit SHA is required." >&2
  exit 2
fi
case "$scope" in
  full|core-only|fexcore|platform|aot|validation) ;;
  *)
    echo "Unknown build freshness scope: $scope (expected full, core-only, fexcore, platform, aot or validation)." >&2
    exit 2
    ;;
esac

if [ "${GITHUB_REF:-}" != "refs/heads/main" ]; then
  printf 'true\n'
  exit 0
fi

# Checkout jobs may be shallow. Fetch enough history to compare the run commit
# with the current main tip without relying on GitHub API state.
if [ "$(git rev-parse --is-shallow-repository)" = "true" ]; then
  git fetch --no-tags --unshallow origin main >/dev/null
else
  git fetch --no-tags origin main >/dev/null
fi
# Use FETCH_HEAD: checkout of a workflow_run SHA may not refresh refs/remotes/origin/main.
latest_main="$(git rev-parse FETCH_HEAD)"

if [ "$base_sha" = "$latest_main" ]; then
  printf 'true\n'
  exit 0
fi

# If main was force-updated or histories diverged, fail closed and skip this run.
if ! git merge-base --is-ancestor "$base_sha" "$latest_main"; then
  echo "Build commit $base_sha is not an ancestor of current main $latest_main." >&2
  printf 'false\n'
  exit 0
fi

build_relevant_change=false
while IFS= read -r -d '' path; do
  if [ "$scope" = "validation" ]; then
    case "$path" in
      .github/workflows/*|.gitmodules|.gitlab-ci.yml|project.yml|src/*|iSteam/*|scripts/*|.reuse/*|docs/QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md|third_party/upstream/*|LICENSE|LICENSES/*|THIRD_PARTY_NOTICES.md)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  elif [ "$scope" = "core-only" ]; then
    case "$path" in
      .github/workflows/build-core-only-ios.yml|project.yml|iSteam.xcodeproj/*|iSteam/*|src/*|Icons/*|scripts/prepare-app-icons.sh|scripts/build_hybrid_xchg_smoke_elf.py|scripts/build_hybrid_runtime_smoke_elf.py|scripts/build_hybrid_stdin_smoke_elf.py|scripts/build_hybrid_fileio_smoke_elf.py|scripts/validate-core-only-ipa.sh)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  elif [ "$scope" = "fexcore" ]; then
    case "$path" in
      .github/workflows/build-fexcore-ios.yml|scripts/build_fexcore_ios.sh)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  elif [ "$scope" = "platform" ]; then
    case "$path" in
      .github/workflows/validate-ios-build.yml|project.yml|iSteam.xcodeproj/*|iSteam/*|src/*|tvOSApp/*|Icons/*|scripts/prepare-app-icons.sh|scripts/validate-qemu-source.py)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  elif [ "$scope" = "aot" ]; then
    case "$path" in
      .github/workflows/validate-kenran-buto-aot.yml|.github/workflows/retry-unstarted-macos.yml|.github/workflows/build-core-only-ios.yml|.github/workflows/build-qemu-runtime.yml|scripts/check-build-freshness.sh|src/Runtime/X86_64AOTTranslator.swift|src/Core/EmulationLog.swift|src/Runtime/GuestMemory.swift|src/Runtime/LinuxSyscallDispatcher.swift|src/Runtime/LinuxGuestFileSystem.swift|src/Runtime/X86_64ALU.swift|iSteam/JIT26Protocol.c|src/Runtime/KenranButoAOTCompiler.swift|src/Runtime/KenranButoAOTExecution.swift|src/Runtime/X86_64Interpreter.swift|src/Runtime/GuestMachine.swift|src/Steam/GameLauncher.swift|iSteam/ConsoleViewController.swift|iSteam/JITCoordinator.swift|iSteam/iSteam.entitlements|iSteam/Info.plist|scripts/tests/test_linux_elf_runtime_initialization.py|scripts/tests/test_ios_jit_memory_contract.py|src/Core/VMConfiguration.swift|src/Core/VMConfigurationValidation.swift|src/QEMU/QEMUNativeRuntime.swift|iSteam/JIT26Protocol.h|iSteam/KenranButoAOTExecutableMemory.c|scripts/tests/test_x86_64_interpreter.swift|scripts/tests/test_vm_configuration_validation.swift|scripts/validate-qemu-source.py|scripts/tests/test_static_elf_execution.swift|scripts/build_hybrid_stdin_smoke_elf.py|scripts/build_hybrid_fileio_smoke_elf.py|scripts/tests/test_hybrid_stdin_smoke_elf.py|scripts/tests/test_hybrid_fileio_smoke_elf.py|src/Runtime/ELF64Loader.swift|src/Runtime/LinuxProcessStackBuilder.swift|src/Runtime/LinuxRuntimeSmokeGuest.swift|src/Runtime/RuntimeCapabilityRegistry.swift|docs/KENRAN_BUTO_AOT_ABI.md|src/Performance/TranslationCache.swift|scripts/tests/test_kenran_buto_aot_*.swift|scripts/tests/test_aot_translator_allocation_hot_path.py|scripts/tests/test_aot_workflow_trigger_parity.py|scripts/tests/test_source_validator.py|scripts/tests/test_aot_executable_arena.c|iSteam/AOTExecutableArena.c|scripts/tests/test_native_guest_machine_smoke.swift|scripts/tests/NativeGuestMachine-Bridging-Header.h|scripts/tests/test_native_guest_machine_workflow.py|scripts/build_hybrid_runtime_smoke_elf.py|iSteam/NativeGuestMemory.cpp|iSteam/NativeGuestMemory.h|scripts/tests/test_guest_memory_cabi.swift|scripts/tests/test_native_guest_memory.cpp|scripts/tests/test_x86_instruction_window.py|scripts/tests/test_x86_instruction_window_cursor.py|scripts/tests/test_linux_fileio_transactions.swift|src/Runtime/ExecutionBackendRouter.swift|scripts/tests/test_execution_backend_router.swift|scripts/tests/test_jit_protocol.py|scripts/tests/test_jit_coordinator.py|docs/FEXCORE_IOS_PORT_AUDIT.md|docs/FIRST_PLAYABLE_IOS_ACCEPTANCE.md|docs/HYBRID_RUNTIME_ARCHITECTURE.md|scripts/tests/test_kenran_buto_aot_docs.py)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  else
    case "$path" in
      docs/QEMU_DISTRIBUTION_REVIEW_CHECKLIST.md|third_party/upstream/*)
        # The final GPL-2.0-only publication gate reads these audit inputs even
        # when vendored sources are not linked into runtime binaries.
        build_relevant_change=true
        break
        ;;
      scripts/check-build-freshness.sh)
        # The freshness policy itself affects release eligibility. CI orchestration,
        # documentation and test harness changes are validated separately and do not
        # change the shipped QEMU/runtime inputs.
        build_relevant_change=true
        break
        ;;
      .github/workflows/Update\ stats.yml|.github/workflows/blank.yml|.github/workflows/reconcile-gitlab-main.yml|.github/workflows/validate-ios-build.yml|.github/workflows/validate-repository.yml|.github/workflows/build-core-only-ios.yml|.github/workflows/validate-kenran-buto-aot.yml|.github/workflows/build-fexcore-ios.yml|.github/workflows/retry-unstarted-macos.yml|.github/workflows/vendor-upstream-sources.yml|scripts/vendor_upstream_sources.py|scripts/check-build-freshness.sh|scripts/tests/*|scripts/build_fexcore_ios.sh|scripts/build_hybrid_*_smoke_elf.py|README.md|CONTRIBUTING.md|INSTALL.md|docs/*)
        # Remaining paths are excluded from release.yml push paths or do not affect artifacts.
        ;;
      *)
        build_relevant_change=true
        break
        ;;
    esac
  fi
done < <(git diff --name-only -z "$base_sha" "$latest_main")

if [ "$build_relevant_change" = true ]; then
  echo "A newer $scope build-relevant commit exists on main ($latest_main)." >&2
  printf 'false\n'
else
  echo "Only changes outside the $scope build input scope followed $base_sha; this build remains current." >&2
  printf 'true\n'
fi
