#!/usr/bin/env bash
set -euo pipefail

if [[ -n "${AKATSUBAKI_SWIFT_TEST_BUILD_DIR:-}" ]]; then
  build_dir="$AKATSUBAKI_SWIFT_TEST_BUILD_DIR"
elif [[ -n "${RUNNER_TEMP:-}" ]]; then
  build_dir="$RUNNER_TEMP/akatsubaki-swift-runtime-tests"
elif [[ -n "${CI_PROJECT_DIR:-}" ]]; then
  build_dir="$CI_PROJECT_DIR/build/swift-runtime-tests"
else
  build_dir="${TMPDIR:-/tmp}/akatsubaki-swift-runtime-tests"
fi
mkdir -p "$build_dir"

compile_and_run() {
  local name="$1"
  shift
  printf '\n[swift-runtime] %s\n' "$name"
  swiftc -parse-as-library -swift-version 5 "$@" -o "$build_dir/$name"
  "$build_dir/$name"
}

compile_and_run test-elf-phdr src/Runtime/ELF64Loader.swift scripts/tests/test_elf_loader_program_headers.swift
compile_and_run test-vnc-key-state src/QEMU/VNCKeyState.swift scripts/tests/test_vnc_key_state.swift
compile_and_run test-vnc-pixel-format src/QEMU/VNCPixelFormat.swift scripts/tests/test_vnc_pixel_format.swift
compile_and_run test-qemu-command-builder src/QEMU/QEMUCommandBuilder.swift scripts/tests/test_qemu_command_builder.swift
compile_and_run test-windows-pe src/Runtime/WindowsPEImage.swift src/Runtime/GuestProcess.swift scripts/tests/test_windows_pe_image.swift
compile_and_run test-elf-validator iSteam/ELFValidator.swift scripts/tests/test_elf_validator.swift
compile_and_run test-static-elf -D GUEST_MACHINE_TLS_TESTS -D LINUX_RUNTIME_SMOKE_GUEST_TESTS iSteam/ELFValidator.swift src/Runtime/LinuxRuntimeSmokeGuest.swift src/Runtime/ELF64Loader.swift src/Runtime/X86_64ALU.swift src/Runtime/LinuxProcessStackBuilder.swift src/Runtime/LinuxGuestFileSystem.swift src/Runtime/LinuxSyscallDispatcher.swift src/Runtime/X86_64Interpreter.swift src/Runtime/GuestMachine.swift scripts/tests/test_static_elf_execution.swift
compile_and_run test-emulation-log-observer src/Core/EmulationLog.swift scripts/tests/test_emulation_log_observer.swift
compile_and_run test-kenran-buto-aot src/Runtime/X86_64AOTTranslator.swift scripts/tests/test_kenran_buto_aot_translator.swift
compile_and_run test-x86-interpreter src/Runtime/X86_64ALU.swift src/Runtime/LinuxGuestFileSystem.swift src/Runtime/LinuxSyscallDispatcher.swift src/Runtime/X86_64Interpreter.swift scripts/tests/test_x86_64_interpreter.swift
compile_and_run test-linux-stack src/Runtime/LinuxProcessStackBuilder.swift scripts/tests/test_linux_process_stack.swift
compile_and_run test-linux-syscalls src/Runtime/LinuxGuestFileSystem.swift src/Runtime/LinuxSyscallDispatcher.swift scripts/tests/test_linux_syscall_dispatcher.swift
compile_and_run test-backend-router src/Runtime/ExecutionBackendRouter.swift scripts/tests/test_execution_backend_router.swift
compile_and_run test-kenran-buto-aot-cache src/Core/EmulationLog.swift src/Performance/TranslationCache.swift src/Runtime/X86_64AOTTranslator.swift src/Runtime/KenranButoAOTCompiler.swift scripts/tests/test_kenran_buto_aot_cache.swift
compile_and_run test-gpu-frame-region src/GPU/GPUBackend.swift scripts/tests/test_gpu_frame_region.swift
compile_and_run test-touch-stick src/Display/TouchStickMath.swift scripts/tests/test_touch_stick_math.swift
