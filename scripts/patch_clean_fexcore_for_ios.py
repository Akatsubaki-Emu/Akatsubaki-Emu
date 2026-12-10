#!/usr/bin/env python3
"""Apply project-owned Darwin adaptations to a disposable clean FEXCore source copy."""
from __future__ import annotations
import argparse
import json
from pathlib import Path

EXPECTED_COMMIT = "f9c0c5acf58cac6d553ead1c79224d4283e1d2c1"

def replace_once(text: str, old: str, new: str, label: str) -> str:
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"{label}: expected one source anchor, found {count}")
    return text.replace(old, new, 1)

def patch_signal_scope(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        "#include <signal.h>\n",
        "#include <signal.h>\n#ifdef __APPLE__\n#include <pthread.h>\n#include <utility>\n#endif\n",
        "SignalScopeGuards pthread includes",
    )
    source = replace_once(
        source,
        "#ifndef _WIN32\n#include <sys/syscall.h>\n#endif",
        "#if !defined(_WIN32) && !defined(__APPLE__)\n#include <sys/syscall.h>\n#endif",
        "SignalScopeGuards Linux syscall include",
    )
    start = source.index("class ScopedSignalMasker final {")
    end = source.index("\n};", start) + len("\n};")
    original = source[start:end]
    apple = """#if defined(__APPLE__)
class ScopedSignalMasker final {
public:
  explicit ScopedSignalMasker(uint64_t Mask) {
    sigset_t NewMask {};
    sigemptyset(&NewMask);
    for (int Signal = 1; Signal < NSIG && Signal <= 64; ++Signal) {
      if ((Mask & (1ULL << (Signal - 1))) != 0) {
        sigaddset(&NewMask, Signal);
      }
    }

    sigset_t PreviousMask {};
    const auto Result = pthread_sigmask(SIG_SETMASK, &NewMask, &PreviousMask);
    LOGMAN_THROW_A_FMT(Result == 0, "pthread_sigmask failed with {}", Result);
    OriginalMask = PreviousMask;
  }

  ScopedSignalMasker(const ScopedSignalMasker&) = delete;
  ScopedSignalMasker& operator=(const ScopedSignalMasker&) = delete;
  ScopedSignalMasker(ScopedSignalMasker&& rhs) noexcept
    : OriginalMask(std::move(rhs.OriginalMask)) {
    rhs.OriginalMask.reset();
  }

  ~ScopedSignalMasker() {
    if (OriginalMask) {
      const auto Result = pthread_sigmask(SIG_SETMASK, &*OriginalMask, nullptr);
      LOGMAN_THROW_A_FMT(Result == 0, "pthread_sigmask restore failed with {}", Result);
    }
  }

private:
  std::optional<sigset_t> OriginalMask {};
};
#else
""" + original + """
#endif"""
    source = source[:start] + apple + source[end:]
    path.write_text(source, encoding="utf-8")

def patch_write_priority_mutex(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        "#if !defined(_WIN32)\n#include <linux/futex.h> /* Definition of FUTEX_* constants */\n#include <sys/syscall.h> /* Definition of SYS_* constants */\n#include <unistd.h>\n#else\n#include <synchapi.h>",
        "#if !defined(_WIN32) && !defined(__APPLE__)\n#include <linux/futex.h> /* Definition of FUTEX_* constants */\n#include <sys/syscall.h> /* Definition of SYS_* constants */\n#include <unistd.h>\n#elif defined(__APPLE__)\n#include <shared_mutex>\n#else\n#include <synchapi.h>",
        "WritePriorityMutex platform includes",
    )
    source = replace_once(
        source,
        "class Mutex final {",
        """#if defined(__APPLE__)
class Mutex final : public std::shared_mutex {
public:
  void StealAndDropActiveLocks() noexcept {}
};
#else
class Mutex final {""",
        "WritePriorityMutex Apple fallback",
    )
    source = replace_once(
        source,
        "};\n} // namespace FEXCore::Utils::WritePriorityMutex",
        "};\n#endif\n} // namespace FEXCore::Utils::WritePriorityMutex",
        "WritePriorityMutex Apple fallback terminator",
    )
    path.write_text(source, encoding="utf-8")


def patch_filesystem(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        "#include <string_view>\n",
        "#include <string_view>\n#ifdef __APPLE__\n#include <limits.h>\n#include <stdio.h>\n#include <unistd.h>\n#endif\n",
        "Filesystem Apple host headers",
    )
    source = replace_once(
        source,
        "#ifndef _WIN32\n#include <linux/limits.h>\n#include <sys/sendfile.h>\n#else\n#include <filesystem>\n#endif",
        "#if !defined(_WIN32) && !defined(__APPLE__)\n#include <linux/limits.h>\n#include <sys/sendfile.h>\n#else\n#include <filesystem>\n#endif",
        "Filesystem platform includes",
    )
    source = replace_once(
        source,
        "#ifndef _WIN32\ninline bool ExistsAt",
        "#if !defined(_WIN32) && !defined(__APPLE__)\ninline bool ExistsAt",
        "Filesystem Linux implementation guard",
    )
    source = replace_once(
        source,
        "#else\ninline fextl::string PathToString",
        "#else\n#ifdef __APPLE__\ninline bool ExistsAt(int FD, const fextl::string& Path) {\n  return faccessat(FD, Path.c_str(), F_OK, 0) == 0;\n}\n#endif\ninline fextl::string PathToString",
        "Filesystem Apple ExistsAt implementation",
    )
    path.write_text(source, encoding="utf-8")


def patch_profiler(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        "#ifndef _WIN32\n#include <linux/magic.h>\n#include <sys/stat.h>\n#include <sys/vfs.h>\n#endif",
        "#if !defined(_WIN32) && !defined(__APPLE__)\n#include <linux/magic.h>\n#include <sys/stat.h>\n#include <sys/vfs.h>\n#endif",
        "Profiler Linux-only headers",
    )
    path.write_text(source, encoding="utf-8")


def patch_misc_ops(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        "#ifndef _WIN32\n#include <syscall.h>\n#endif",
        "#if !defined(_WIN32) && !defined(__APPLE__)\n#include <syscall.h>\n#endif",
        "MiscOps Linux syscall header",
    )
    start_marker = "  // Allocate some temporary space for storing the uint32_t CPU and Node IDs"
    start = source.index(start_marker)
    end_marker = "  // Now that we are done in the syscall we need to carefully peel back the state"
    end = source.index(end_marker, start)
    original = source[start:end]
    apple = """#if defined(__APPLE__)
  // iOS exposes no Linux getcpu syscall; use CPU 0 and NUMA node 0.
  LoadConstant(ARMEmitter::Size::i64Bit, ARMEmitter::Reg::r0, 0);
  LoadConstant(ARMEmitter::Size::i64Bit, ARMEmitter::Reg::r1, 0);
#else
""" + original + """
#endif

"""
    source = source[:start] + apple + source[end:]
    path.write_text(source, encoding="utf-8")

def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", type=Path, required=True)
    args = parser.parse_args()
    root = args.source_dir.resolve()
    marker = root / ".akatsubaki-vendor.json"
    if not marker.is_file():
        raise SystemExit("refusing to patch source without vendor identity marker")
    identity = json.loads(marker.read_text(encoding="utf-8"))
    if identity.get("commit") != EXPECTED_COMMIT or identity.get("name") != "fexcore-clean-upstream":
        raise SystemExit("source identity does not match the approved clean FEXCore pin")
    if (root / "LICENSE-MADEIRA.md").exists():
        raise SystemExit("refusing to patch a Madeira-modified source tree")
    already = root / ".akatsubaki-fexcore-ios-patched"
    if already.exists():
        print("clean FEXCore iOS overlay already applied")
        return
    patch_signal_scope(root / "FEXCore/include/FEXCore/Utils/SignalScopeGuards.h")
    patch_write_priority_mutex(root / "FEXCore/include/FEXCore/Utils/WritePriorityMutex.h")
    patch_filesystem(root / "FEXHeaderUtils/FEXHeaderUtils/Filesystem.h")
    patch_profiler(root / "FEXCore/Source/Utils/Profiler.cpp")
    patch_misc_ops(root / "FEXCore/Source/Interface/Core/JIT/MiscOps.cpp")
    already.write_text("Project-owned Apple compatibility overlay; upstream source unchanged.\n", encoding="utf-8")
    print("Applied clean FEXCore Apple signal-mask and shared-mutex adaptations")

if __name__ == "__main__":
    main()
