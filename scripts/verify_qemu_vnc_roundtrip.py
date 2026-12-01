#!/usr/bin/env python3
"""Verify real QEMU RFB pixels and USB keyboard delivery through its VNC socket."""

from __future__ import annotations

import socket
import struct
import sys
import time
from pathlib import Path

KEYSYM_RETURN = 0xFF0D
KEYSYM_CTRL = 0xFFE3
KEYSYM_SHIFT_L = 0xFFE1
KEYSYM_MINUS = ord("-")
KEYSYM_D = ord("d")
KEY_MARKER = "AKATSUBAKI-VNC-KEY-OK"
SHELL_READY_TOKEN = "akatsubaki-vnc-shell-ready"
SHELL_READY_MARKER = "AKATSUBAKI_VNC_SHELL_READY"
MAX_FRAMEBUFFER_BYTES = 64 * 1024 * 1024


def receive_exact(connection: socket.socket, length: int) -> bytes:
    if length < 0 or length > MAX_FRAMEBUFFER_BYTES:
        raise RuntimeError(f"Invalid RFB payload length: {length}")
    chunks = bytearray()
    while len(chunks) < length:
        part = connection.recv(length - len(chunks))
        if not part:
            raise RuntimeError("QEMU closed the VNC connection during an RFB message")
        chunks.extend(part)
    return bytes(chunks)


def key_event(keysym: int, down: bool) -> bytes:
    return bytes((4, 1 if down else 0, 0, 0)) + struct.pack(">I", keysym)


def text_key_events(text: str) -> bytes:
    packets = bytearray()
    for character in text:
        if character == "_":
            # QEMU's guest keymap produces underscore as Shift+Minus, not
            # from an unmodified underscore keysym.
            packets.extend(key_event(KEYSYM_SHIFT_L, True))
            packets.extend(key_event(KEYSYM_MINUS, True))
            packets.extend(key_event(KEYSYM_MINUS, False))
            packets.extend(key_event(KEYSYM_SHIFT_L, False))
            continue
        keysym = KEYSYM_RETURN if character == "\n" else ord(character)
        packets.extend(key_event(keysym, True))
        packets.extend(key_event(keysym, False))
    return bytes(packets)


def control_d_events() -> bytes:
    return (
        key_event(KEYSYM_CTRL, True)
        + key_event(KEYSYM_D, True)
        + key_event(KEYSYM_D, False)
        + key_event(KEYSYM_CTRL, False)
    )


def framebuffer_has_visible_pixels(framebuffer: bytes) -> bool:
    if len(framebuffer) % 4:
        return False
    return any(framebuffer[offset] or framebuffer[offset + 1] or framebuffer[offset + 2]
               for offset in range(0, len(framebuffer), 4))


def changed_pixel_count(before: bytes, after: bytes) -> int:
    if len(before) != len(after) or len(before) % 4:
        return max(len(before), len(after))
    return sum(1 for offset in range(0, len(before), 4)
               if before[offset:offset + 3] != after[offset:offset + 3])


def framebuffer_to_ppm(framebuffer: bytes, width: int, height: int) -> bytes:
    if width <= 0 or height <= 0 or width > 8192 or height > 8192:
        raise ValueError("Invalid framebuffer dimensions")
    if width > MAX_FRAMEBUFFER_BYTES // height // 4 or len(framebuffer) != width * height * 4:
        raise ValueError("Invalid framebuffer byte count")
    rgb = bytearray(width * height * 3)
    for source in range(0, len(framebuffer), 4):
        destination = (source // 4) * 3
        rgb[destination] = framebuffer[source + 2]
        rgb[destination + 1] = framebuffer[source + 1]
        rgb[destination + 2] = framebuffer[source]
    return f"P6\n{width} {height}\n255\n".encode("ascii") + rgb


def send_update_request(connection: socket.socket, width: int, height: int) -> None:
    # RFB FramebufferUpdateRequest is exactly 10 bytes: type, incremental,
    # x, y, width and height, all rectangle coordinates in network byte order.
    connection.sendall(bytes((3, 0)) + struct.pack(">HHHH", 0, 0, width, height))


def perform_handshake(connection: socket.socket) -> tuple[int, int]:
    version = receive_exact(connection, 12)
    if not version.startswith(b"RFB 003."):
        raise RuntimeError(f"Unsupported RFB server version: {version!r}")
    connection.sendall(b"RFB 003.008\n")
    method_count = receive_exact(connection, 1)[0]
    methods = receive_exact(connection, method_count)
    if 1 not in methods:
        raise RuntimeError("QEMU VNC socket must offer no-authentication mode")
    connection.sendall(b"\x01")
    result = struct.unpack(">I", receive_exact(connection, 4))[0]
    if result != 0:
        raise RuntimeError(f"QEMU VNC security negotiation failed: {result}")
    connection.sendall(b"\x01")  # shared ClientInit
    server_init = receive_exact(connection, 24)
    width, height = struct.unpack(">HH", server_init[:4])
    name_length = struct.unpack(">I", server_init[20:24])[0]
    if width <= 0 or height <= 0 or width > 8192 or height > 8192:
        raise RuntimeError(f"Invalid QEMU VNC framebuffer size: {width}x{height}")
    if width > MAX_FRAMEBUFFER_BYTES // height // 4 or name_length > 1_048_576:
        raise RuntimeError("QEMU VNC framebuffer or desktop name exceeds limits")
    receive_exact(connection, name_length)

    # 32bpp/24-bit little-endian true colour, memory order B,G,R,X.
    connection.sendall(bytes((
        0, 0, 0, 0, 32, 24, 0, 1,
        0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0
    )))
    # Raw rectangles plus DesktopSize pseudo-encoding (-223).
    connection.sendall(bytes((2, 0)) + struct.pack(">Hii", 2, 0, -223))
    return width, height


def receive_visible_frame(
    connection: socket.socket,
    width: int,
    height: int,
    initial_framebuffer: bytes | bytearray | None = None,
) -> tuple[bytes, int, int]:
    expected_size = width * height * 4
    if initial_framebuffer is None:
        framebuffer = bytearray(expected_size)
    else:
        if len(initial_framebuffer) != expected_size:
            raise ValueError("Initial framebuffer size does not match the negotiated dimensions")
        framebuffer = bytearray(initial_framebuffer)
    deadline = time.monotonic() + 25
    send_update_request(connection, width, height)

    while time.monotonic() < deadline:
        message_type = receive_exact(connection, 1)[0]
        if message_type == 2:  # Bell
            continue
        if message_type == 1:  # SetColourMapEntries
            header = receive_exact(connection, 5)
            colour_count = struct.unpack(">H", header[3:5])[0]
            receive_exact(connection, colour_count * 6)
            continue
        if message_type == 3:  # ServerCutText
            header = receive_exact(connection, 7)
            text_length = struct.unpack(">I", header[3:7])[0]
            if text_length > 1_048_576:
                raise RuntimeError("Oversized VNC clipboard payload")
            receive_exact(connection, text_length)
            continue
        if message_type != 0:
            raise RuntimeError(f"Unexpected QEMU VNC server message: {message_type}")

        update_header = receive_exact(connection, 3)
        rectangle_count = struct.unpack(">H", update_header[1:3])[0]
        if rectangle_count > 4096:
            raise RuntimeError("QEMU VNC update contains too many rectangles")
        changed = False
        for _ in range(rectangle_count):
            header = receive_exact(connection, 12)
            x, y, rect_width, rect_height, encoding = struct.unpack(">HHHHi", header)
            if encoding == -223:  # DesktopSize
                if rect_width <= 0 or rect_height <= 0 or rect_width > 8192 or rect_height > 8192:
                    raise RuntimeError("QEMU announced an invalid DesktopSize rectangle")
                if rect_width > MAX_FRAMEBUFFER_BYTES // rect_height // 4:
                    raise RuntimeError("QEMU DesktopSize exceeds framebuffer limits")
                width, height = rect_width, rect_height
                framebuffer = bytearray(width * height * 4)
                changed = True
                continue
            if encoding != 0:
                raise RuntimeError(f"Unsupported VNC rectangle encoding: {encoding}")
            if (rect_width <= 0 or rect_height <= 0 or x + rect_width > width
                    or y + rect_height > height or rect_width > MAX_FRAMEBUFFER_BYTES // rect_height // 4):
                raise RuntimeError("QEMU sent a framebuffer rectangle outside the display")
            pixels = receive_exact(connection, rect_width * rect_height * 4)
            row_bytes = rect_width * 4
            for row in range(rect_height):
                source_start = row * row_bytes
                target_start = ((y + row) * width + x) * 4
                framebuffer[target_start:target_start + row_bytes] = pixels[source_start:source_start + row_bytes]
            changed = True

        if changed and framebuffer_has_visible_pixels(framebuffer):
            return bytes(framebuffer), width, height
        send_update_request(connection, width, height)

    raise TimeoutError("QEMU VNC did not publish a visible framebuffer within 25 seconds")


def wait_for_serial_marker(serial_log: Path, marker: str, timeout: float = 20.0) -> bool:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if serial_log.exists() and marker in serial_log.read_text(errors="replace"):
            return True
        time.sleep(0.25)
    return serial_log.exists() and marker in serial_log.read_text(errors="replace")


def wait_for_serial_marker_count(
    serial_log: Path, marker: str, minimum_count: int, timeout: float = 20.0
) -> bool:
    if minimum_count < 1:
        raise ValueError("minimum_count must be positive")
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if serial_log.exists():
            observed = serial_log.read_text(errors="replace").count(marker)
            if observed >= minimum_count:
                return True
        time.sleep(0.25)
    return (
        serial_log.exists()
        and serial_log.read_text(errors="replace").count(marker) >= minimum_count
    )


def release_login_shell(connection: socket.socket, serial_log: Path, expected_count: str) -> None:
    """Release the cloud-init login-shell gate and wait until the prompt can accept commands."""
    connection.sendall(text_key_events(f"{SHELL_READY_TOKEN}\n"))
    marker = f"{SHELL_READY_MARKER} count={expected_count}"
    if not wait_for_serial_marker(serial_log, marker, timeout=20):
        tail = serial_log.read_text(errors="replace")[-4000:] if serial_log.exists() else "<serial log missing>"
        raise RuntimeError(f"Guest login shell did not acknowledge readiness marker {marker!r}.\n{tail}")


def main() -> int:
    if len(sys.argv) != 5:
        print("Usage: verify_qemu_vnc_roundtrip.py VNC_SOCKET SERIAL_LOG OUTPUT_PPM EXPECTED_BOOT_COUNT", file=sys.stderr)
        return 2
    vnc_socket = Path(sys.argv[1])
    serial_log = Path(sys.argv[2])
    output_ppm = Path(sys.argv[3])
    expected_count = sys.argv[4]
    if not expected_count.isdigit():
        raise ValueError("EXPECTED_BOOT_COUNT must be a positive integer")
    ready_marker = f"AKATSUBAKI_VNC_READY count={expected_count}"

    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(10)
        connection.connect(str(vnc_socket))
        width, height = perform_handshake(connection)
        if not wait_for_serial_marker_count(serial_log, ready_marker, 2, timeout=120):
            tail = serial_log.read_text(errors="replace")[-4000:] if serial_log.exists() else "<serial log missing>"
            raise RuntimeError(f"Guest did not publish its post-getty-restart VNC-ready marker twice {ready_marker!r}.\n{tail}")
        try:
            release_login_shell(connection, serial_log, expected_count)
        except RuntimeError:
            # Preserve the console state on handshake failures so diagnostics
            # reveal exactly what the guest displayed after receiving VNC input.
            try:
                connection.settimeout(2)
                time.sleep(0.5)
                failed_frame, failed_width, failed_height = receive_visible_frame(
                    connection, width, height
                )
                failed_path = output_ppm.with_name(
                    output_ppm.stem + "-shell-handshake-failure.ppm"
                )
                failed_path.write_bytes(
                    framebuffer_to_ppm(failed_frame, failed_width, failed_height)
                )
                print(f"Shell-handshake diagnostic screenshot={failed_path}")
            except Exception:
                pass
            finally:
                connection.settimeout(10)
            raise
        time.sleep(1)
        framebuffer, width, height = receive_visible_frame(connection, width, height)
        output_ppm.parent.mkdir(parents=True, exist_ok=True)
        output_ppm.write_bytes(framebuffer_to_ppm(framebuffer, width, height))
        print(f"VNC framebuffer verified: {width}x{height}, screenshot={output_ppm}")

        connection.sendall(text_key_events("sudo -n tee /dev/ttyS0\n"))
        time.sleep(2)
        connection.sendall(text_key_events(f"{KEY_MARKER.lower()}\n"))
        if not wait_for_serial_marker(serial_log, KEY_MARKER.lower(), timeout=20):
            diagnostic_path = output_ppm.with_name(output_ppm.stem + "-keyboard-failure.ppm")
            try:
                diagnostic_frame, diagnostic_width, diagnostic_height = receive_visible_frame(
                    connection, width, height, initial_framebuffer=framebuffer
                )
                diagnostic_path.write_bytes(
                    framebuffer_to_ppm(diagnostic_frame, diagnostic_width, diagnostic_height)
                )
            except Exception:
                diagnostic_path = None
            tail = serial_log.read_text(errors="replace")[-4000:] if serial_log.exists() else "<serial log missing>"
            raise RuntimeError(
                "VNC keyboard marker did not reach serial output; "
                f"diagnostic screenshot={diagnostic_path!s}.\n{tail}"
            )
        connection.sendall(control_d_events())
        time.sleep(0.5)
        after_frame, after_width, after_height = receive_visible_frame(
            connection, width, height, initial_framebuffer=framebuffer
        )
        after_path = output_ppm.with_name(output_ppm.stem + "-after-input.ppm")
        after_path.write_bytes(framebuffer_to_ppm(after_frame, after_width, after_height))
        changed = changed_pixel_count(framebuffer, after_frame)
        print(f"VNC keyboard screen delta: {changed} changed pixels, screenshot={after_path}")
        print("VNC keyboard round-trip verified through sudo tee /dev/ttyS0.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"QEMU VNC round-trip failed: {error}", file=sys.stderr)
        raise
