import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]


class FramePacerCounterTests(unittest.TestCase):
    def test_display_link_uses_adaptive_maximum_and_fixed_ranges(self):
        source = (ROOT / "src" / "Performance" / "FramePacer.swift").read_text(encoding="utf-8")
        settings = (ROOT / "src" / "Core" / "RuntimeSettings.swift").read_text(encoding="utf-8")
        validation = (ROOT / "src" / "Core" / "VMConfigurationValidation.swift").read_text(encoding="utf-8")
        self.assertIn("targetFrameRate == 0 ? maximum : min(targetFrameRate, maximum)", source)
        self.assertIn("targetFrameRate == 0 ? min(30, maximum) : target", source)
        self.assertIn("maximum: Float(target)", source)
        self.assertIn("preferred: Float(target)", source)
        self.assertIn("display.preferredFramesPerSecond = targetFrameRate == 0 ? 0 : target", source)
        self.assertIn('case maximum = "Maximum (adaptive)"', settings)
        self.assertIn("case .maximum: return 0", settings)
        self.assertIn("displayFPS == 0 || (24...120).contains(displayFPS)", validation)

    def test_display_link_callback_is_the_metal_display_scheduler(self):
        pacer = (ROOT / "src" / "Performance" / "FramePacer.swift").read_text(encoding="utf-8")
        metal = (ROOT / "src" / "GPU" / "MetalGPUBackend.swift").read_text(encoding="utf-8")
        self.assertIn("let callback = onFrame", pacer)
        self.assertIn("callback?()", pacer)
        self.assertIn("FramePacer.shared.start(targetFrameRate: targetFrameRate)", metal)
        self.assertIn("self?.flushDisplayUpdate()", metal)
        self.assertIn("displayUpdatePending = true", metal)

    def test_guest_and_presented_rates_are_measured_separately(self):
        pacer = (ROOT / "src" / "Performance" / "FramePacer.swift").read_text(encoding="utf-8")
        metal = (ROOT / "src" / "GPU" / "MetalGPUBackend.swift").read_text(encoding="utf-8")
        diagnostics = (ROOT / "src" / "Performance" / "PerformanceManager.swift").read_text(encoding="utf-8")
        self.assertIn("func recordGuestFrame()", pacer)
        self.assertIn("func recordPresentedFrame()", pacer)
        self.assertIn("FramePacer.shared.recordGuestFrame()", metal)
        self.assertIn("drawable.addPresentedHandler", metal)
        self.assertIn("Guest frame submissions:", diagnostics)
        self.assertIn("Metal presented frames:", diagnostics)

    def test_sixty_hertz_window_does_not_count_baseline_callback(self):
        last_timestamp = 0.0
        frames = 0
        measured = 0.0
        for index in range(31):
            timestamp = 1.0 + index / 60.0
            if last_timestamp == 0:
                last_timestamp = timestamp
                continue
            frames += 1
            elapsed = timestamp - last_timestamp
            if elapsed >= 0.5:
                measured = frames / elapsed
                frames = 0
                last_timestamp = timestamp
        self.assertAlmostEqual(measured, 60.0, places=9)


if __name__ == "__main__":
    unittest.main()
