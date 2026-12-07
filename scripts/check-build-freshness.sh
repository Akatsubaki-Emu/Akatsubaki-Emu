#!/usr/bin/env bash
# Return true when this run is still the newest build-relevant revision of main.
# Scopes mirror the inputs of the release, diagnostic IPA, platform and FEXCore builds.
set -euo pipefail

base_sha="${1:-${GITHUB_SHA:-}}"
scope="${2:-full}"
if [ -z "$base_sha" ]; then
  echo "A base commit SHA is required." >&2
  exit 2
fi
case "$scope" in
  full|core-only|fexcore|platform) ;;
  *)
    echo "Unknown build freshness scope: $scope (expected full, core-only, fexcore or platform)." >&2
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
latest_main="$(git rev-parse refs/remotes/origin/main)"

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
  if [ "$scope" = "core-only" ]; then
    case "$path" in
      .github/workflows/build-core-only-ios.yml|project.yml|iSteam.xcodeproj/*|iSteam/*|src/*|Icons/*|scripts/prepare-app-icons.sh|scripts/build_hybrid_xchg_smoke_elf.py|scripts/build_hybrid_runtime_smoke_elf.py|scripts/build_hybrid_stdin_smoke_elf.py|scripts/build_hybrid_fileio_smoke_elf.py|scripts/tests/test_hybrid_xchg_smoke_elf.py|scripts/tests/test_hybrid_runtime_smoke_elf.py|scripts/tests/test_hybrid_stdin_smoke_elf.py|scripts/tests/test_hybrid_fileio_smoke_elf.py|scripts/tests/test_native_guest_machine_smoke.swift|scripts/tests/test_guest_memory_cabi.swift|scripts/tests/test_linux_fileio_transactions.swift|scripts/tests/test_static_elf_execution.swift|scripts/tests/test_x86_64_interpreter.swift|scripts/tests/test_core_only_workflow.py|scripts/tests/test_build_freshness.py|scripts/validate-core-only-ipa.sh|scripts/check-build-freshness.sh)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  elif [ "$scope" = "fexcore" ]; then
    case "$path" in
      .github/workflows/build-fexcore-ios.yml|scripts/build_fexcore_ios.sh|docs/FEXCORE_IOS_FORK_BUILD.md)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  elif [ "$scope" = "platform" ]; then
    case "$path" in
      .github/workflows/validate-ios-build.yml|project.yml|iSteam.xcodeproj/*|iSteam/*|src/*|tvOSApp/*|Icons/*|scripts/prepare-app-icons.sh|scripts/validate-qemu-source.py|scripts/check-validation-freshness.sh)
        build_relevant_change=true
        break
        ;;
      *)
        ;;
    esac
  else
    case "$path" in
      .github/workflows/Update\ stats.yml|.github/workflows/blank.yml|.github/workflows/reconcile-gitlab-main.yml|.github/workflows/validate-ios-build.yml|.github/workflows/validate-repository.yml|.github/workflows/build-core-only-ios.yml|.github/workflows/validate-kenran-buto-aot.yml|.github/workflows/build-fexcore-ios.yml|scripts/tests/*|scripts/build_fexcore_ios.sh|scripts/build_hybrid_*_smoke_elf.py|README.md|CONTRIBUTING.md|INSTALL.md|docs/*)
        # These paths are excluded by release.yml push.paths.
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
