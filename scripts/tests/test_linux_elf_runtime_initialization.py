import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class LinuxELFRuntimeInitializationTests(unittest.TestCase):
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

        self.assertIn("machine.requestPause()", pause)
        self.assertIn("pendingPauseCompletion = completion", pause)
        self.assertNotIn("machine.pause()", pause)
        self.assertIn("_ = requestActivePause()", pause_request)
        self.assertIn("machine.resume()", resume)
        self.assertIn("self.executeNextBatch(machine: machine, token: token)", resume)
        self.assertIn("exit == .interrupted && machine.state == .paused", batches)
        self.assertIn("completePause(token: token, machine: machine)", batches)

    def test_launch_setup_imports_static_elf_into_an_isolated_guest_root(self):
        source = (ROOT / "iSteam" / "LaunchSetupViewController.swift").read_text(encoding="utf-8")

        self.assertIn("Run Linux x86-64 ELF", source)
        self.assertIn("selectingLinuxExecutable", source)
        self.assertIn("ELFValidator.validate(url: sourceURL)", source)
        self.assertIn('appendingPathComponent("LinuxGuests", isDirectory: true)', source)
        self.assertIn("LinuxELFConsoleViewController(executableURL:", source)
        self.assertIn("Dynamic linking, full Linux OS boot", source)

    def test_static_elf_console_exposes_guest_io_pause_resume_and_stop(self):
        source = (ROOT / "iSteam" / "ConsoleViewController.swift").read_text(encoding="utf-8")
        console = source.split("final class LinuxELFConsoleViewController", 1)[1]

        self.assertIn("LinuxELFRuntime.shared.sendStandardInput(bytes)", console)
        self.assertIn("LinuxELFRuntime.shared.pause", console)
        self.assertIn("LinuxELFRuntime.shared.resume", console)
        self.assertIn("LinuxELFRuntime.shared.stop()", console)
        self.assertIn("[guest stdout]", console)
        self.assertIn("[guest stderr]", console)
        self.assertIn("Static ELF64 x86-64 user-mode bring-up only", console)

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




if __name__ == "__main__":
    unittest.main()
