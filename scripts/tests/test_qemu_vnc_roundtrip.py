import importlib.util
import socket
import struct
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPEAT_BOOT_SCRIPT = (ROOT / "scripts" / "verify_ubuntu_guest_repeat_boot.sh").read_text(encoding="utf-8")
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

    def test_underscore_is_sent_as_shifted_minus_key_sequence(self):
        packets = MODULE.text_key_events("_")
        expected = (
            MODULE.key_event(MODULE.KEYSYM_SHIFT_L, True)
            + MODULE.key_event(MODULE.KEYSYM_MINUS, True)
            + MODULE.key_event(MODULE.KEYSYM_MINUS, False)
            + MODULE.key_event(MODULE.KEYSYM_SHIFT_L, False)
        )
        self.assertEqual(packets, expected)

    def test_vnc_ready_marker_is_required_for_the_expected_boot(self):
        with tempfile.TemporaryDirectory() as directory:
            serial_log = Path(directory) / "serial.log"
            serial_log.write_text("boot\\nAKATSUBAKI_VNC_READY count=2\\n")
            self.assertTrue(MODULE.wait_for_serial_marker(serial_log, "AKATSUBAKI_VNC_READY count=2"))
            self.assertFalse(MODULE.wait_for_serial_marker(serial_log, "AKATSUBAKI_VNC_READY count=3", timeout=0.01))

    def test_wait_for_serial_marker_count_requires_post_restart_profile(self):
        with tempfile.TemporaryDirectory() as directory:
            serial_log = Path(directory) / "serial.log"
            marker = "AKATSUBAKI_VNC_READY count=2"
            serial_log.write_text(f"{marker}\\n")
            self.assertFalse(
                MODULE.wait_for_serial_marker_count(serial_log, marker, 2, timeout=0.01)
            )
            serial_log.write_text(f"{marker}\\n{marker}\\n")
            self.assertTrue(
                MODULE.wait_for_serial_marker_count(serial_log, marker, 2, timeout=0.01)
            )

    def test_vnc_verifier_waits_for_second_profile_before_releasing_shell(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        self.assertIn(
            "wait_for_serial_marker_count(serial_log, ready_marker, 2, timeout=120)",
            source,
        )
        self.assertLess(
            source.index("wait_for_serial_marker_count(serial_log, ready_marker, 2, timeout=120)"),
            source.index("release_login_shell(connection, serial_log, expected_count)"),
        )

    def test_login_shell_handshake_is_acknowledged_before_commands(self):
        class FakeConnection:
            def __init__(self):
                self.sent = []

            def sendall(self, data):
                self.sent.append(data)

        connection = FakeConnection()
        serial_log = Path("serial.log")
        with patch.object(MODULE, "wait_for_serial_marker", return_value=True) as wait:
            MODULE.release_login_shell(connection, serial_log, "2")

        self.assertEqual(
            connection.sent,
            [MODULE.text_key_events(f"{MODULE.SHELL_READY_TOKEN}\n")],
        )
        wait.assert_called_once_with(
            serial_log, "AKATSUBAKI_VNC_SHELL_READY count=2", timeout=20
        )

    def test_guest_login_profile_acknowledges_shell_ready_after_consuming_token(self):
        profile = REPEAT_BOOT_SCRIPT.split("path: /home/emu/.bash_profile", 1)[1].split(
            "runcmd:", 1
        )[0]
        ready = profile.index("AKATSUBAKI_VNC_READY")
        read = profile.index("IFS= read -r marker")
        received = profile.index("AKATSUBAKI_VNC_INPUT=%s")
        token_check = profile.index('if [ "$marker" = "akatsubaki-vnc-shell-ready" ]; then')
        shell_ready = profile.index("AKATSUBAKI_VNC_SHELL_READY")
        self.assertLess(ready, read)
        self.assertLess(read, received)
        self.assertLess(received, token_check)
        self.assertLess(token_check, shell_ready)

    def test_boot_counter_is_persisted_by_bootcmd_and_read_in_login_profile(self):
        profile = REPEAT_BOOT_SCRIPT.split("path: /home/emu/.bash_profile", 1)[1].split(
            "bootcmd:", 1
        )[0]
        bootcmd = REPEAT_BOOT_SCRIPT.split("bootcmd:", 1)[1].split("runcmd:", 1)[0]
        self.assertIn("cat /var/lib/akatsubaki/boot-count", profile)
        self.assertIn("AKATSUBAKI_VNC_READY count=%s", profile)
        self.assertIn('state_file="$state_dir/boot-count"', bootcmd)
        self.assertIn("count=$((count + 1))", bootcmd)
        self.assertIn('> "$state_file"', bootcmd)
        self.assertIn("AKATSUBAKI_GUEST_BOOT_OK count=%s", bootcmd)
        self.assertLess(bootcmd.index("count=$((count + 1))"), bootcmd.index('> "$state_file"'))
        self.assertLess(bootcmd.index('> "$state_file"'), bootcmd.index("AKATSUBAKI_GUEST_BOOT_OK"))
        self.assertNotIn("/proc/sys/kernel/random/boot_id", profile)

    def test_repeat_boot_restarts_autologin_getty_after_writing_profile(self):
        profile = REPEAT_BOOT_SCRIPT.index("path: /home/emu/.bash_profile")
        runcmd = REPEAT_BOOT_SCRIPT.index("runcmd:")
        restart = REPEAT_BOOT_SCRIPT.index("[systemctl, restart, getty@tty1.service]")
        self.assertLess(profile, runcmd)
        self.assertLess(runcmd, restart)

    def test_shell_ready_token_avoids_guest_keymap_shifted_symbols(self):
        token = MODULE.SHELL_READY_TOKEN
        self.assertTrue(token.isascii())
        self.assertTrue(token.islower())
        self.assertTrue(all(character.isalpha() or character == "-" for character in token))
        self.assertNotIn("_", token)
        self.assertEqual(MODULE.KEY_MARKER, "AKATSUBAKI-VNC-KEY-OK")

    def test_handshake_failure_captures_the_guest_console(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        self.assertIn("shell-handshake-failure.ppm", source)
        self.assertIn("receive_visible_frame(", source)

    def test_repeat_boot_workflow_does_not_cancel_queued_runs(self):
        workflow = (Path(__file__).resolve().parents[2] / ".github" / "workflows" / "build-ubuntu-guest-repeat.yml").read_text(encoding="utf-8")
        self.assertNotIn("concurrency:", workflow)

    def test_shell_ready_handshake_precedes_terminal_command(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        self.assertLess(
            source.index("release_login_shell(connection, serial_log, expected_count)"),
            source.index('connection.sendall(text_key_events("sudo -n tee /dev/ttyS0\\n"))'),
        )

    def test_keyboard_marker_is_verified_before_control_d_closes_tee(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        marker_check = source.index(
            "if not wait_for_serial_marker(serial_log, KEY_MARKER.lower(), timeout=20):"
        )
        close_stdin = source.index("connection.sendall(control_d_events())")
        self.assertLess(marker_check, close_stdin)
        self.assertIn("initial_framebuffer=framebuffer", source)

    def test_incremental_frame_update_preserves_previous_pixels(self):
        width, height = 2, 2
        initial = bytes((0x20, 0x30, 0x40, 0x00)) * (width * height)
        updated_pixel = bytes((0xAA, 0xBB, 0xCC, 0x00))
        update = (
            bytes((0, 0, 0, 1))
            + struct.pack(">HHHHi", 0, 0, 1, 1, 0)
            + updated_pixel
        )
        client, server = socket.socketpair()
        try:
            client.settimeout(1)
            server.sendall(update)
            frame, actual_width, actual_height = MODULE.receive_visible_frame(
                client, width, height, initial_framebuffer=initial
            )
        finally:
            client.close()
            server.close()
        self.assertEqual((actual_width, actual_height), (width, height))
        self.assertEqual(frame[:4], updated_pixel)
        self.assertEqual(frame[4:], initial[4:])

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
