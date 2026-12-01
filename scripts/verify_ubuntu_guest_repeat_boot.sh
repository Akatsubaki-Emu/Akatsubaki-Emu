#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "Usage: $0 BASE_GUEST_QCOW2 OUTPUT_DIR" >&2
  exit 2
fi

base_disk="$(realpath "$1")"
output_dir="$2"
mkdir -p "$output_dir"
output_dir="$(realpath "$output_dir")"

for tool in cloud-localds qemu-img qemu-system-x86_64 python3 sha256sum; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "Required tool is missing: $tool" >&2
    exit 1
  }
done

[[ -s "$base_disk" ]] || { echo "Base guest disk is missing or empty: $base_disk" >&2; exit 1; }
qemu-img check "$base_disk"

work_dir="$(mktemp -d)"
qemu_pid=""

stop_qemu() {
  if [[ -n "$qemu_pid" ]] && kill -0 "$qemu_pid" 2>/dev/null; then
    kill "$qemu_pid" 2>/dev/null || true
    wait "$qemu_pid" 2>/dev/null || true
  elif [[ -n "$qemu_pid" ]]; then
    wait "$qemu_pid" 2>/dev/null || true
  fi
  qemu_pid=""
}

cleanup() {
  stop_qemu
  rm -rf "$work_dir"
}
trap cleanup EXIT

repeat_seed="$work_dir/repeat-seed-cidata.img"
user_data="$work_dir/user-data"
meta_data="$work_dir/meta-data"
instance_id="akatsubaki-repeat-boot-$(date -u +%Y%m%dT%H%M%SZ)"

cat > "$user_data" <<'USERDATA'
#cloud-config
users: []
write_files:
  - path: /home/emu/.bash_profile
    owner: emu:emu
    permissions: '0644'
    content: |
      if [ -r "$HOME/.profile" ]; then
        . "$HOME/.profile"
      fi
      count="$(cat /var/lib/akatsubaki/boot-count 2>/dev/null || echo 0)"
      printf 'AKATSUBAKI_VNC_READY count=%s\n' "$count" | sudo -n tee /dev/ttyS0 >/dev/null
      IFS= read -r marker
      printf 'AKATSUBAKI_VNC_INPUT=%s\n' "$marker" | sudo -n tee /dev/ttyS0 >/dev/null
      if [ "$marker" = "akatsubaki-vnc-shell-ready" ]; then
        printf 'AKATSUBAKI_VNC_SHELL_READY count=%s\n' "$count" | sudo -n tee /dev/ttyS0 >/dev/null
        IFS= read -r keyboard_marker
        printf 'AKATSUBAKI_VNC_KEYBOARD_INPUT=%s\n' "$keyboard_marker" | sudo -n tee /dev/ttyS0 >/dev/null
        if [ "$keyboard_marker" = "akatsubaki-vnc-key-ok" ]; then
          printf 'AKATSUBAKI_VNC_KEYBOARD_OK count=%s\n' "$count" | sudo -n tee /dev/ttyS0 >/dev/null
        fi
      fi
  - path: /etc/systemd/system/getty@tty1.service.d/override.conf
    owner: root:root
    permissions: '0644'
    content: |
      [Service]
      ExecStart=
      ExecStart=-/sbin/agetty --autologin emu --noclear %I $TERM
bootcmd:
  - |
    set -eu
    state_dir=/var/lib/akatsubaki
    state_file="$state_dir/boot-count"
    mkdir -p "$state_dir"
    count=0
    if [ -r "$state_file" ]; then
      IFS= read -r count < "$state_file" || true
    fi
    case "$count" in
      ''|*[!0-9]*) count=0 ;;
    esac
    count=$((count + 1))
    printf '%s\n' "$count" > "$state_file"
    printf 'AKATSUBAKI_GUEST_BOOT_OK count=%s\n' "$count" > /dev/ttyS0 || true
runcmd:
  # Install the repeat-only autologin override after the login profile is ready.
  - [systemctl, daemon-reload]
  - [systemctl, restart, getty@tty1.service]
USERDATA
python3 - "$user_data" <<'PY'
from pathlib import Path
import sys

cloud_init = Path(sys.argv[1]).read_text(encoding="utf-8")
if any("printf" in line and "\\\\n" in line for line in cloud_init.splitlines()):
    raise SystemExit("cloud-init contains a double-escaped newline; persistent state would be corrupted")
if "printf '%s\\n' \"$count\" > \"$state_file\"" not in cloud_init:
    raise SystemExit("cloud-init boot counter must be written as a newline-terminated integer")
if "IFS= read -r keyboard_marker" not in cloud_init or "AKATSUBAKI_VNC_KEYBOARD_OK" not in cloud_init:
    raise SystemExit("cloud-init login profile must verify a second VNC keyboard marker")
PY
cat > "$meta_data" <<METADATA
instance-id: $instance_id
local-hostname: akatsubaki-guest
METADATA

cloud-localds --disk-format raw --filesystem vfat "$repeat_seed" "$user_data" "$meta_data"
qemu-img info "$repeat_seed" >/dev/null

repeat_overlay="$work_dir/repeat-overlay.qcow2"
qemu-img create -f qcow2 -F qcow2 -b "$base_disk" "$repeat_overlay"

boot_repeat_guest() {
  local expected_count="$1"
  local serial_log="$output_dir/repeat-boot-$expected_count-serial.log"
  local qmp_sock="$work_dir/repeat-$expected_count-qmp.sock"
  local vnc_sock="$work_dir/repeat-$expected_count-vnc.sock"
  local boot_verified=false
  local shutdown_verified=false

  rm -f "$serial_log" "$qmp_sock" "$vnc_sock"
  qemu-system-x86_64 \
    -machine q35,usb=on -nodefaults -display none \
    -m 1024 -smp 2 -cpu max -accel tcg \
    -monitor none -serial "file:$serial_log" -parallel none \
    -qmp "unix:$qmp_sock,server=on,wait=off" \
    -vnc "unix:$vnc_sock" \
    -rtc base=utc,clock=host -boot order=c,menu=on,strict=off \
    -device virtio-gpu-pci \
    -device ich9-ahci,id=sata0 \
    -device qemu-xhci -device usb-kbd -device usb-tablet \
    -drive "if=none,id=akatsubaki-disk,format=qcow2,file=$repeat_overlay" \
    -device ide-hd,drive=akatsubaki-disk,bus=sata0.0,bootindex=1 \
    -drive "if=none,id=akatsubaki-seed,format=raw,file=$repeat_seed" \
    -device ide-hd,drive=akatsubaki-seed,bus=sata0.1 \
    -netdev user,id=akatsubaki-net0 \
    -device virtio-net-pci,netdev=akatsubaki-net0 \
    -device virtio-rng-pci \
    -no-reboot &
  qemu_pid=$!

  for _ in $(seq 1 180); do
    if grep -Fq "AKATSUBAKI_GUEST_BOOT_OK count=$expected_count" "$serial_log" 2>/dev/null; then
      boot_verified=true
      break
    fi
    process_state="$(ps -p "$qemu_pid" -o stat= 2>/dev/null || true)"
    if [[ -z "$process_state" || "$process_state" == Z* ]]; then
      break
    fi
    sleep 1
  done

  if [[ "$boot_verified" != true ]]; then
    echo "Guest did not report persistent boot counter $expected_count." >&2
    [[ ! -f "$serial_log" ]] || cat "$serial_log" >&2
    return 1
  fi

  [[ -S "$qmp_sock" && -S "$vnc_sock" ]] || {
    echo "Guest boot $expected_count did not create QMP and VNC sockets." >&2
    return 1
  }

  python3 scripts/verify_qemu_vnc_roundtrip.py \
    "$vnc_sock" "$serial_log" "$output_dir/repeat-boot-$expected_count-vnc.ppm" "$expected_count"

  python3 - "$qmp_sock" <<'PY'
import json
import socket
import sys

qmp_path = sys.argv[1]
with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as qmp:
    qmp.settimeout(10)
    qmp.connect(qmp_path)
    reader = qmp.makefile("rb")
    greeting = json.loads(reader.readline())
    if "QMP" not in greeting:
        raise SystemExit("QMP greeting was missing")

    def execute(command, identifier):
        request = {"execute": command, "id": identifier}
        qmp.sendall(json.dumps(request).encode("utf-8") + b"\r\n")
        while True:
            response = json.loads(reader.readline())
            if response.get("id") == identifier:
                return response

    if "return" not in execute("qmp_capabilities", 1):
        raise SystemExit("QMP capability negotiation failed")
    status = execute("query-status", 2).get("return", {}).get("status")
    if status != "running":
        raise SystemExit(f"Guest did not report running state: {status!r}")
    if "return" not in execute("system_powerdown", 3):
        raise SystemExit("QMP rejected ACPI powerdown")
PY

  for _ in $(seq 1 120); do
    process_state="$(ps -p "$qemu_pid" -o stat= 2>/dev/null || true)"
    if [[ -z "$process_state" || "$process_state" == Z* ]]; then
      shutdown_verified=true
      break
    fi
    sleep 1
  done

  if [[ "$shutdown_verified" != true ]]; then
    echo "Guest boot $expected_count did not shut down after ACPI powerdown." >&2
    return 1
  fi

  stop_qemu
  qemu-img check "$repeat_overlay"
  printf 'Persistent guest boot %s passed.\n' "$expected_count"
}

boot_repeat_guest 1
boot_repeat_guest 2
boot_repeat_guest 3

final_disk="$output_dir/ubuntu-24.04-akatsubaki-x86_64.qcow2"
qemu-img convert -f qcow2 -O qcow2 "$repeat_overlay" "$final_disk"
qemu-img check "$final_disk"
cp "$repeat_seed" "$output_dir/cloud-init-seed-cidata.img"
qemu-img info --output=json "$final_disk" > "$output_dir/disk-image-info.json"

cat > "$output_dir/README.txt" <<'README'
Akatsubaki Emu — Ubuntu 24.04 x86-64 repeat-boot guest

Files
- ubuntu-24.04-akatsubaki-x86_64.qcow2: bootable Ubuntu 24.04 amd64 system disk, verified across three boots with persistent guest state.
- cloud-init-seed-cidata.img: CIDATA VFAT seed disk containing an every-boot counter. Attach it as the secondary disk.
- repeat-boot-1-vnc.ppm, repeat-boot-2-vnc.ppm, repeat-boot-3-vnc.ppm: captured guest-console frames after the VNC-ready marker.
- repeat-boot-1-vnc-after-input.ppm, repeat-boot-2-vnc-after-input.ppm, repeat-boot-3-vnc-after-input.ppm: captured frames after keyboard input.

Guest account
- Username: emu
- Initial password: Akatsubaki-Emu-Guest
- The base image's demo account has passwordless sudo for bring-up. Change the password and remove passwordless sudo before exposing the guest to untrusted networks.
- Root SSH login and SSH password authentication are disabled.

Verification
The same writable QCOW2 overlay was booted three times. The cloud-init bootcmd module emitted persistent counter values 1, 2 and 3; each boot verified QMP running state, VNC framebuffer pixels, a VNC keyboard token consumed by the guest login shell and forwarded to serial through passwordless sudo, and ACPI shutdown. Each captured PPM is a host-QEMU screenshot from that boot. The overlay was flattened into the delivered QCOW2 image. This verifies guest repeat boot and persistent state on hosted Linux; it does not prove that QEMU is packaged in Akatsubaki or that the guest has run on a physical iPad.
README

(
  cd "$output_dir"
  sha256sum ubuntu-24.04-akatsubaki-x86_64.qcow2 cloud-init-seed-cidata.img README.txt repeat-boot-1-serial.log repeat-boot-2-serial.log repeat-boot-3-serial.log repeat-boot-1-vnc.ppm repeat-boot-1-vnc-after-input.ppm repeat-boot-2-vnc.ppm repeat-boot-2-vnc-after-input.ppm repeat-boot-3-vnc.ppm repeat-boot-3-vnc-after-input.ppm disk-image-info.json > SHA256SUMS
)

printf 'Repeat-boot and persistent-state verification passed.\n'