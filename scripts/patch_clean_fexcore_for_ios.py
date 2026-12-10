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


def patch_syscalls(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        "#ifndef _WIN32\n#include <syscall.h>\n#else\n#include <processthreadsapi.h>\n#endif",
        "#if !defined(_WIN32) && !defined(__APPLE__)\n#include <syscall.h>\n#elif defined(__APPLE__)\n#include <errno.h>\n#include <limits.h>\n#include <pthread.h>\n#include <stdlib.h>\n#else\n#include <processthreadsapi.h>\n#endif",
        "FEXHeaderUtils syscall platform headers",
    )
    source = replace_once(
        source,
        "#ifndef _WIN32\ninline int32_t getcpu",
        "#if !defined(_WIN32) && !defined(__APPLE__)\ninline int32_t getcpu",
        "FEXHeaderUtils Linux syscall implementations",
    )
    windows_branch = """#else

inline int32_t getcpu(uint32_t* cpu, uint32_t* node) {
  if (cpu) {
    *cpu = GetCurrentProcessorNumber();"""
    apple_branch = """#elif defined(__APPLE__)

inline int32_t getcpu(uint32_t* cpu, uint32_t* node) {
  if (cpu) *cpu = 0;
  if (node) *node = 0;
  return 0;
}

inline int32_t gettid() {
  uint64_t ThreadID {};
  const auto Result = pthread_threadid_np(nullptr, &ThreadID);
  if (Result != 0) {
    errno = Result;
    return -1;
  }
  return static_cast<int32_t>(ThreadID & 0x7fffffffU);
}

inline int32_t tgkill(pid_t, pid_t, int) {
  errno = ENOSYS;
  return -1;
}

inline int32_t statx(int, const char*, int32_t, uint32_t, void*) {
  errno = ENOSYS;
  return -1;
}

inline int32_t renameat2(int OldDirFD, const char* OldPath, int NewDirFD, const char* NewPath, unsigned int Flags) {
  if (Flags == 0) {
    return ::renameat(OldDirFD, OldPath, NewDirFD, NewPath);
  }
  errno = ENOTSUP;
  return -1;
}

inline int32_t pidfd_open(pid_t, unsigned int) {
  errno = ENOSYS;
  return -1;
}

inline ssize_t getrandom(void* Buffer, size_t BufferLength, unsigned int Flags) {
  (void)Flags;
  if (BufferLength > static_cast<size_t>(SSIZE_MAX)) {
    errno = EINVAL;
    return -1;
  }
  arc4random_buf(Buffer, BufferLength);
  return static_cast<ssize_t>(BufferLength);
}

#else

inline int32_t getcpu(uint32_t* cpu, uint32_t* node) {
  if (cpu) {
    *cpu = GetCurrentProcessorNumber();"""
    source = replace_once(source, windows_branch, apple_branch, "FEXHeaderUtils Apple syscall compatibility")
    path.write_text(source, encoding="utf-8")


def patch_f80_sincos(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        """#ifdef _WIN32
    sin = ::sin(src);
    cos = ::cos(src);
#else
    sincos(src, &sin, &cos);
#endif""",
        """#if defined(_WIN32) || defined(__APPLE__)
    sin = ::sin(src);
    cos = ::cos(src);
#else
    sincos(src, &sin, &cos);
#endif""",
        "F80Fallbacks Apple sincos compatibility",
    )
    path.write_text(source, encoding="utf-8")

def patch_crc32_apple(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = replace_once(
        source,
        "#if defined(ARCHITECTURE_arm64)\n#include <arm_acle.h>\n#endif",
        "#if defined(ARCHITECTURE_arm64) && !defined(__APPLE__)\n#include <arm_acle.h>\n#endif",
        "CRC32 Apple avoids optional ARM CRC intrinsics",
    )
    source = replace_once(
        source,
        "#if defined(ARCHITECTURE_arm64)\n#define do_crc",
        "#if defined(ARCHITECTURE_arm64) && !defined(__APPLE__)\n#define do_crc",
        "CRC32 Apple selects portable software fallback",
    )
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
    patch_syscalls(root / "FEXHeaderUtils/FEXHeaderUtils/Syscalls.h")
    patch_f80_sincos(root / "FEXCore/Source/Interface/Core/Interpreter/Fallbacks/F80Fallbacks.h")
    patch_crc32_apple(root / "FEXCore/Source/Utils/crc32.h")
    already.write_text("Project-owned Apple compatibility overlay; upstream source unchanged.\n", encoding="utf-8")
    print("Applied clean FEXCore Apple host compatibility adaptations")

if __name__ == "__main__":
    main()
