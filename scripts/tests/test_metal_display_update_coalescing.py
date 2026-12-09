import unittest
from pathlib import Path


class MetalDisplayUpdateCoalescingTests(unittest.TestCase):
    def test_frame_submissions_are_coalesced_until_a_display_link_tick(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "src" / "GPU" / "MetalGPUBackend.swift").read_text(encoding="utf-8")

        self.assertIn("private var displayUpdateScheduled = false", source)
        self.assertIn("private var displayUpdatePending = false", source)
        start = source.split("func start()", 1)[1].split("func stop()", 1)[0]
        stop = source.split("func stop()", 1)[1].split("private func scheduleDisplayUpdate()", 1)[0]
        scheduler = source.split("private func scheduleDisplayUpdate()", 1)[1].split("private func flushDisplayUpdate()", 1)[0]
        flush = source.split("private func flushDisplayUpdate()", 1)[1].split("private func schedulePresentation", 1)[0]
        submit = source.split("func submit(frame:", 1)[1].split("private func release(", 1)[0]

        self.assertIn("FramePacer.shared.start(targetFrameRate: targetFrameRate)", start)
        self.assertIn("layer.maximumDrawableCount = 2", start)
        self.assertIn("FramePacer.shared.stop()", stop)
        self.assertIn("displayUpdatePending = true", scheduler)
        self.assertIn("FramePacer.shared.isRunning", scheduler)
        self.assertIn("guard displayUpdatePending, !displayUpdateScheduled", flush)
        self.assertIn("view.setNeedsDisplay()", flush)
        self.assertIn("if publish { scheduleDisplayUpdate() }", submit)

    def test_fixed_targets_use_minimum_presentation_duration(self):
        root = Path(__file__).resolve().parents[2]
        source = (root / "src" / "GPU" / "MetalGPUBackend.swift").read_text(encoding="utf-8")
        pacer = (root / "src" / "Performance" / "FramePacer.swift").read_text(encoding="utf-8")
        self.assertIn("commandBuffer.present(drawable, afterMinimumDuration: duration)", source)
        self.assertIn("commandBuffer.present(drawable)", source)
        self.assertIn("return 1.0 / Double(target)", pacer)
        self.assertIn("guard targetFrameRate > 0 else { return 0 }", pacer)


if __name__ == "__main__":
    unittest.main()
