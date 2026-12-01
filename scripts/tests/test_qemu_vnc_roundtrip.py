import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("verify_qemu_vnc_roundtrip", ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py")
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MODULE)


class QEMUVNCRoundTripTests(unittest.TestCase):
    def test_ascii_and_return_events_are_press_release_pairs(self):
        packets = MODULE.text_key_events("a\n")
        self.assertEqual(len(packets), 32)
        self.assertEqual(packets[:8], bytes((4, 1, 0, 0, 0, 0, 0, ord("a"))))
        self.assertEqual(packets[8:16], bytes((4, 0, 0, 0, 0, 0, 0, ord("a"))))
        self.assertEqual(packets[16:24], bytes((4, 1, 0, 0, 0, 0, 0xFF, 0x0D)))

    def test_vnc_ready_marker_is_required_for_the_expected_boot(self):
        with tempfile.TemporaryDirectory() as directory:
            serial_log = Path(directory) / "serial.log"
            serial_log.write_text("boot\\nAKATSUBAKI_VNC_READY count=2\\n")
            self.assertTrue(MODULE.wait_for_serial_marker(serial_log, "AKATSUBAKI_VNC_READY count=2"))
            self.assertFalse(MODULE.wait_for_serial_marker(serial_log, "AKATSUBAKI_VNC_READY count=3", timeout=0.01))

    def test_control_d_releases_both_keys_in_order(self):
        packets = MODULE.control_d_events()
        self.assertEqual(len(packets), 32)
        self.assertEqual(packets[0:8], MODULE.key_event(MODULE.KEYSYM_CTRL, True))
        self.assertEqual(packets[8:16], MODULE.key_event(MODULE.KEYSYM_D, True))
        self.assertEqual(packets[16:24], MODULE.key_event(MODULE.KEYSYM_D, False))
        self.assertEqual(packets[24:32], MODULE.key_event(MODULE.KEYSYM_CTRL, False))

    def test_framebuffer_visibility_ignores_unused_x_byte(self):
        self.assertTrue(MODULE.framebuffer_has_visible_pixels(bytes((0, 0, 1, 0))))
        self.assertFalse(MODULE.framebuffer_has_visible_pixels(bytes((0, 0, 0, 255))))
        self.assertFalse(MODULE.framebuffer_has_visible_pixels(bytes((1, 2, 3))))

    def test_changed_pixel_count_ignores_only_unused_x_byte(self):
        before = bytes((1, 2, 3, 0, 4, 5, 6, 0))
        same_rgb = bytes((1, 2, 3, 255, 4, 5, 6, 255))
        changed = bytes((1, 2, 9, 255, 4, 5, 6, 255))
        self.assertEqual(MODULE.changed_pixel_count(before, same_rgb), 0)
        self.assertEqual(MODULE.changed_pixel_count(before, changed), 1)
        self.assertEqual(MODULE.changed_pixel_count(before, bytes((1, 2, 3))), 8)

    def test_ppm_conversion_maps_bgrx_to_rgb(self):
        ppm = MODULE.framebuffer_to_ppm(bytes((0x10, 0x20, 0x30, 0xFF)), 1, 1)
        self.assertTrue(ppm.startswith(b"P6\n1 1\n255\n"))
        self.assertEqual(ppm.split(b"\n", 3)[3], bytes((0x30, 0x20, 0x10)))


if __name__ == "__main__":
    unittest.main()
