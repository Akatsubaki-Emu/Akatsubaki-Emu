import importlib.util
import socket
import struct
import tempfile
import unittest
from unittest.mock import call, patch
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

    def test_vnc_verifier_waits_for_single_profile_before_releasing_shell(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        ready_gate = "wait_for_serial_marker(serial_log, ready_marker, timeout=120)"
        self.assertIn(ready_gate, source)
        self.assertNotIn("wait_for_serial_marker_count", source)
        self.assertLess(
            source.index(ready_gate),
            source.index("release_login_shell(connection, serial_log, expected_count)"),
        )

    def test_shell_and_keyboard_markers_are_sent_in_order(self):
        class FakeConnection:
            def __init__(self):
                self.sent = []

            def sendall(self, data):
                self.sent.append(data)

        connection = FakeConnection()
        serial_log = Path("serial.log")
        with patch.object(MODULE, "wait_for_serial_marker", side_effect=[True, True]) as wait:
            MODULE.release_login_shell(connection, serial_log, "2")
            MODULE.send_keyboard_marker(connection, serial_log, "2")
        self.assertEqual(
            connection.sent,
            [
                MODULE.text_key_events(f"{MODULE.SHELL_READY_TOKEN}\n"),
                MODULE.text_key_events(f"{MODULE.KEYBOARD_TOKEN}\n"),
            ],
        )
        self.assertEqual(
            wait.call_args_list,
            [
                call(serial_log, "AKATSUBAKI_VNC_SHELL_READY count=2", timeout=20),
                call(serial_log, "AKATSUBAKI_VNC_KEYBOARD_OK count=2", timeout=20),
            ],
        )

    def test_guest_login_profile_consumes_both_vnc_input_tokens_before_shell(self):
        profile = REPEAT_BOOT_SCRIPT.split("path: /home/emu/.bash_profile", 1)[1].split(
            "runcmd:", 1
        )[0]
        ready = profile.index("AKATSUBAKI_VNC_READY")
        read = profile.index("IFS= read -r marker")
        received = profile.index("AKATSUBAKI_VNC_INPUT=%s")
        token_check = profile.index('if [ "$marker" = "akatsubaki-vnc-shell-ready" ]; then')
        shell_ready = profile.index("AKATSUBAKI_VNC_SHELL_READY")
        keyboard_read = profile.index("IFS= read -r keyboard_marker")
        keyboard_received = profile.index("AKATSUBAKI_VNC_KEYBOARD_INPUT=%s")
        keyboard_check = profile.index('if [ "$keyboard_marker" = "akatsubaki-vnc-key-ok" ]; then')
        keyboard_ready = profile.index("AKATSUBAKI_VNC_KEYBOARD_OK")
        self.assertLess(ready, read)
        self.assertLess(read, received)
        self.assertLess(received, token_check)
        self.assertLess(token_check, shell_ready)
        self.assertLess(shell_ready, keyboard_read)
        self.assertLess(keyboard_read, keyboard_received)
        self.assertLess(keyboard_received, keyboard_check)
        self.assertLess(keyboard_check, keyboard_ready)

    def test_boot_counter_is_persisted_by_bootcmd_and_read_in_login_profile(self):
        profile = REPEAT_BOOT_SCRIPT.split("path: /home/emu/.bash_profile", 1)[1].split(
            "bootcmd:", 1
        )[0]
        bootcmd = REPEAT_BOOT_SCRIPT.split("bootcmd:", 1)[1].split("runcmd:", 1)[0]
        self.assertIn("cat /var/lib/akatsubaki/boot-count", profile)
        self.assertIn("AKATSUBAKI_VNC_READY count=%s", profile)
        self.assertIn("AKATSUBAKI_VNC_KEYBOARD_OK", profile)
        self.assertIn('state_file="$state_dir/boot-count"', bootcmd)
        self.assertIn("count=$((count + 1))", bootcmd)
        self.assertIn('> "$state_file"', bootcmd)
        self.assertIn("AKATSUBAKI_GUEST_BOOT_OK count=%s", bootcmd)
        self.assertLess(bootcmd.index("count=$((count + 1))"), bootcmd.index('> "$state_file"'))
        self.assertLess(bootcmd.index('> "$state_file"'), bootcmd.index("AKATSUBAKI_GUEST_BOOT_OK"))
        self.assertNotIn("/proc/sys/kernel/random/boot_id", profile)

    def test_repeat_boot_installs_autologin_only_after_profile_is_ready(self):
        profile = REPEAT_BOOT_SCRIPT.index("path: /home/emu/.bash_profile")
        override = REPEAT_BOOT_SCRIPT.index(
            "path: /etc/systemd/system/getty@tty1.service.d/override.conf"
        )
        runcmd = REPEAT_BOOT_SCRIPT.index("runcmd:")
        daemon_reload = REPEAT_BOOT_SCRIPT.index("[systemctl, daemon-reload]")
        restart = REPEAT_BOOT_SCRIPT.index("[systemctl, restart, getty@tty1.service]")
        self.assertLess(profile, override)
        self.assertLess(override, runcmd)
        self.assertLess(runcmd, daemon_reload)
        self.assertLess(daemon_reload, restart)

    def test_shell_and_keyboard_tokens_avoid_guest_keymap_shifted_symbols(self):
        for token in (MODULE.SHELL_READY_TOKEN, MODULE.KEYBOARD_TOKEN):
            self.assertTrue(token.isascii())
            self.assertTrue(token.islower())
            self.assertTrue(all(character.isalpha() or character == "-" for character in token))
            self.assertNotIn("_", token)
        self.assertEqual(MODULE.KEYBOARD_MARKER, "AKATSUBAKI_VNC_KEYBOARD_OK")

    def test_handshake_failure_captures_the_guest_console(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        self.assertIn("shell-handshake-failure.ppm", source)
        self.assertIn("receive_visible_frame(", source)

    def test_repeat_boot_workflow_does_not_cancel_queued_runs(self):
        workflow = (Path(__file__).resolve().parents[2] / ".github" / "workflows" / "build-ubuntu-guest-repeat.yml").read_text(encoding="utf-8")
        self.assertNotIn("concurrency:", workflow)

    def test_repeat_boot_workflow_rehashes_artifact_after_metadata_changes(self):
        workflow = (Path(__file__).resolve().parents[2] / ".github" / "workflows" / "build-ubuntu-guest-repeat.yml").read_text(encoding="utf-8")
        step = workflow.split(
            "- name: Verify three repeat boots and persistent guest state", 1
        )[1].split("- name: Upload repeat-boot diagnostic captures on failure", 1)[0]
        toolchain_copy = step.index('cp "$RUNNER_TEMP/host-toolchain.txt"')
        readme_append = step.index('>> "$RUNNER_TEMP/akatsubaki-ubuntu-repeat/README.txt"')
        manifest = step.index("find . -maxdepth 1 -type f ! -name SHA256SUMS -print0")
        verification = step.index("sha256sum --check SHA256SUMS")
        self.assertLess(toolchain_copy, readme_append)
        self.assertLess(readme_append, manifest)
        self.assertLess(manifest, verification)
        self.assertIn("xargs -0 sha256sum > SHA256SUMS", step)
        self.assertNotIn("sha256sum host-toolchain.txt >> SHA256SUMS", step)


    def test_ubuntu_cloud_image_download_has_bounded_retries(self):
        script = (ROOT / "scripts" / "build_ubuntu_guest_image.sh").read_text(encoding="utf-8")
        curl = script.split("curl --fail --location", 1)[1].split("printf", 1)[0]
        self.assertIn("--retry-all-errors", curl)
        self.assertIn("--retry-delay 5", curl)
        self.assertIn("--retry-max-time 1800", curl)
        self.assertIn("--connect-timeout 30", curl)
        self.assertIn("--max-time 900", curl)
        self.assertIn("--progress-bar", curl)

    def test_shell_ready_precedes_keyboard_marker_without_shell_command_or_ctrl_d(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        main = source[source.index("def main() -> int:"):]
        self.assertLess(
            main.index("release_login_shell(connection, serial_log, expected_count)"),
            main.index("send_keyboard_marker(connection, serial_log, expected_count)"),
        )
        self.assertIn('text_key_events(f"{KEYBOARD_TOKEN}\\n")', source)
        self.assertIn('f"{KEYBOARD_MARKER} count={expected_count}"', source)
        self.assertNotIn("sudo -n tee /dev/ttyS0", source)
        self.assertNotIn("control_d_events", source)

    def test_keyboard_marker_is_verified_before_framebuffer_delta_is_checked(self):
        source = (ROOT / "scripts" / "verify_qemu_vnc_roundtrip.py").read_text(encoding="utf-8")
        main = source[source.index("def main() -> int:"):]
        marker_check = main.index("send_keyboard_marker(connection, serial_log, expected_count)")
        after_frame = main.index("after_frame, after_width, after_height", marker_check)
        self.assertLess(marker_check, after_frame)
        self.assertIn("initial_framebuffer=framebuffer", main)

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
