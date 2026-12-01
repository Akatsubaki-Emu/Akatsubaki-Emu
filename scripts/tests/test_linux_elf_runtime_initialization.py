import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class LinuxELFRuntimeInitializationTests(unittest.TestCase):
    def test_backend_replacement_restores_linux_process_and_filesystem_state(self):
        source = (ROOT / "src" / "Runtime" / "GuestMachine.swift").read_text(encoding="utf-8")
        replacement = source.split("func installCPUBackend", 1)[1].split(
            "/// Loads an ELF64 image", 1
        )[0]

        self.assertIn("guard let loadedEntryPoint, cpu != nil", replacement)
        self.assertIn("backend.reset(entryPoint: loadedEntryPoint)", replacement)
        self.assertIn("backend.setInitialStackPointer(initialStackPointer)", replacement)
        self.assertIn("backend.configureLinuxProcess(programBreak: initialProgramBreak, stackBase: initialStackBase)", replacement)
        self.assertIn("linuxBackend.setInitialFSBase(initialFSBase)", replacement)
        self.assertIn("linuxBackend.configureLinuxFileSystem(", replacement)
        self.assertIn("rootDirectory: initialGuestDirectory", replacement)
        self.assertIn("workingDirectory: initialGuestDirectory", replacement)
        self.assertNotIn("currentCPU.reset", replacement)
        prepared = replacement.index("linuxBackend.configureLinuxFileSystem(")
        stop_old_backend = replacement.index("cpu?.requestStop()")
        resume_new_backend = replacement.index("backend.resume()")
        self.assertLess(prepared, stop_old_backend)
        self.assertLess(stop_old_backend, resume_new_backend)

    def test_backend_replacement_is_blocked_after_guest_execution_starts(self):
        source = (ROOT / "src" / "Runtime" / "GuestMachine.swift").read_text(encoding="utf-8")
        install = source.split("func installCPUBackend", 1)[1].split(
            "/// Loads an ELF64 image", 1
        )[0]
        load = source.split("func loadELFImage", 1)[1].split(
            "/// Resets CPU registers", 1
        )[0]
        reset = source.split("func reset(entryPoint: UInt64) throws {", 1)[1].split(
            "/// A caller can pause", 1
        )[0]
        run = source.split("func runBatch(maxInstructions:", 1)[1].split(
            "func requestPause()", 1
        )[0]
        stop = source.split("func stop()", 1)[1].split(
            "func resume()", 1
        )[0]

        self.assertIn("private var hasExecutedImage = false", source)
        self.assertIn("guard !hasExecutedImage else", install)
        self.assertIn("hasExecutedImage = false", load)
        self.assertIn("hasExecutedImage = false", reset)
        self.assertIn("hasExecutedImage = true", run)
        self.assertLess(run.index("hasExecutedImage = true"), run.index("cpu.run("))
        self.assertIn("hasExecutedImage = false", stop)

    def test_guest_machine_retains_typed_initialization_errors(self):
        source = (ROOT / "src" / "Runtime" / "GuestMachine.swift").read_text(encoding="utf-8")

        self.assertIn("private(set) var initializationError: GuestEngineError?", source)
        self.assertIn("let error = GuestEngineError.memoryUnavailable", source)
        self.assertIn("let error = GuestEngineError.backendNotInstalled(configuration.architecture)", source)
        self.assertIn("self.initializationError = error", source)
        self.assertIn("initializationError = nil", source)

    def test_linux_elf_runtime_propagates_initialization_error(self):
        source = (ROOT / "src" / "Steam" / "GameLauncher.swift").read_text(encoding="utf-8")

        self.assertIn("let initializationError = machine.initializationError", source)
        self.assertIn("result: .failure(initializationError)", source)
        self.assertNotIn("result: .failure(GuestEngineError.memoryUnavailable)", source)

        capture = source.index("let initializationError = machine.initializationError")
        stop = source.index("machine.stop()", capture)
        propagate = source.index("result: .failure(initializationError)", capture)
        self.assertLess(capture, stop)
        self.assertLess(stop, propagate)



    def test_pause_and_resume_preserve_the_active_guest_session(self):
        runtime = (ROOT / "src" / "Steam" / "GameLauncher.swift").read_text(encoding="utf-8")
        guest = (ROOT / "src" / "Runtime" / "GuestMachine.swift").read_text(encoding="utf-8")
        pause = runtime.split("func pause(completion:", 1)[1].split("func resume(completion:", 1)[0]
        resume = runtime.split("func resume(completion:", 1)[1].split("func stop()", 1)[0]
        batches = runtime.split("private func executeNextBatch", 1)[1].split("private func completePause", 1)[0]
        pause_request = guest.split("func requestPause()", 1)[1].split("func pause()", 1)[0]
        console = (ROOT / "iSteam" / "ConsoleViewController.swift").read_text(encoding="utf-8")

        self.assertIn("machine.requestPause()", pause)
        self.assertIn("pendingPauseCompletion = completion", pause)
        self.assertNotIn("machine.pause()", pause)
        self.assertIn("_ = requestActivePause()", pause_request)
        self.assertIn("machine.resume()", resume)
        self.assertIn("self.executeNextBatch(machine: machine, token: token)", resume)
        self.assertIn("exit == .interrupted && machine.state == .paused", batches)
        self.assertIn("completePause(token: token, machine: machine)", batches)
        self.assertIn("LinuxELFRuntime.shared.pause", console)
        self.assertIn("LinuxELFRuntime.shared.resume", console)
        self.assertIn("navigationItem.leftItemsSupplementBackButton = true", console)

    def test_existing_game_library_is_the_single_linux_elf_import_path(self):
        library = (ROOT / "iSteam" / "LibraryViewController.swift").read_text(encoding="utf-8")
        launch_setup = (ROOT / "iSteam" / "LaunchSetupViewController.swift").read_text(encoding="utf-8")
        console = (ROOT / "iSteam" / "ConsoleViewController.swift").read_text(encoding="utf-8")
        import_flow = library.split("func documentPicker(_ controller", 1)[1].split("private func showMessage", 1)[0]

        self.assertIn("format == .linuxELF", import_flow)
        self.assertIn("ELFValidator.validate(url: readableSource)", import_flow)
        self.assertIn('appendingPathComponent("Games", isDirectory: true)', import_flow)
        self.assertIn("GameStore.shared.add(entry)", import_flow)
        self.assertIn("ConsoleViewController(game:", library)
        self.assertNotIn("selectingLinuxExecutable", launch_setup)
        self.assertNotIn("LinuxGuests", launch_setup)
        self.assertNotIn("LinuxELFConsoleViewController", console)

    def test_existing_game_console_scopes_pause_resume_to_linux_elf(self):
        console = (ROOT / "iSteam" / "ConsoleViewController.swift").read_text(encoding="utf-8")

        self.assertIn("GuestProcessManager.shared.inspect(executable)", console)
        self.assertIn("if case .success(.linuxELF)", console)
        self.assertIn("supportsLinuxPause", console)
        self.assertIn("LinuxELFRuntime.shared.pause", console)
        self.assertIn("LinuxELFRuntime.shared.resume", console)
        self.assertIn("game.launchArguments", console)
        self.assertIn("GameStore.shared.recordLaunchAccepted(id: game.id)", console)
        self.assertIn("navigationItem.leftItemsSupplementBackButton = true", console)

    def test_stop_requests_interruption_without_blocking_the_calling_thread(self):
        guest = (ROOT / "src" / "Runtime" / "GuestMachine.swift").read_text(encoding="utf-8")
        runtime = (ROOT / "src" / "Steam" / "GameLauncher.swift").read_text(encoding="utf-8")
        machine = guest.split("final class GuestMachine", 1)[1]
        request = machine.split("func requestStop()", 1)[1].split("func stop()", 1)[0]
        stop = runtime.split("func stop()")[1].split("private func isCurrent")[0]
        self.assertIn("_ = requestActiveStop()", request)
        self.assertIn("machine?.requestStop()", stop)
        self.assertIn("queue.async { machine.stop() }", stop)
        self.assertNotIn("machine?.stop()", stop)

    def test_static_elf_console_runs_without_a_host_jit_entitlement(self):
        guest = (ROOT / "src" / "Runtime" / "GuestMachine.swift").read_text(encoding="utf-8")
        launcher = (ROOT / "src" / "Steam" / "GameLauncher.swift").read_text(encoding="utf-8")
        console = (ROOT / "iSteam" / "ConsoleViewController.swift").read_text(encoding="utf-8")
        interpreter = (ROOT / "src" / "Runtime" / "X86_64Interpreter.swift").read_text(encoding="utf-8")
        aot = (ROOT / "src" / "Runtime" / "KenranButoAOTExecution.swift").read_text(encoding="utf-8")
        entitlements = (ROOT / "iSteam" / "iSteam.entitlements").read_text(encoding="utf-8")

        self.assertIn("let interpreter = X86_64Interpreter(memory: self.memory, aotExecutor: aotExecutor)", guest)
        self.assertIn("aotExecutor: KenranButoAOTExecutor()", launcher)
        self.assertNotIn("JITCoordinator.shared.requestJIT", launcher)
        self.assertNotIn("JITCoordinator.shared.requestJIT", console)
        self.assertIn("let aotIsAvailable = aotExecutor?.refreshAvailability() == true", interpreter)
        self.assertIn("if let aotExecutor, aotIsAvailable", interpreter)
        self.assertIn("guard isAvailable else{invalidateAll();return nil}", aot)
        self.assertIn("return coordinator.isJITReady && iSteamAOTExecutableMemoryIsAvailable()", aot)
        self.assertNotIn("com.apple.security.cs.allow-jit", entitlements)

    def test_console_stops_linux_guest_when_popped_or_dismissed(self):
        console = (ROOT / "iSteam" / "ConsoleViewController.swift").read_text(encoding="utf-8")
        lifecycle = console.split("override func viewDidDisappear", 1)[1]

        self.assertIn("isMovingFromParent || isBeingDismissed", lifecycle)
        self.assertIn("&& !hasStopped", lifecycle)
        self.assertIn("displayLink?.invalidate()", lifecycle)
        self.assertIn("LinuxELFRuntime.shared.stop()", lifecycle)
        self.assertIn("hasStopped = true", lifecycle)



if __name__ == "__main__":
    unittest.main()
