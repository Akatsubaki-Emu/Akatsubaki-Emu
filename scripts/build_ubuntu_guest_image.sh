#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 OUTPUT_DIRECTORY" >&2
  exit 2
fi

output_dir="$1"
mkdir -p "$output_dir"
work_dir="$(mktemp -d)"
qemu_pid=""
stop_qemu() {
  if [[ -n "$qemu_pid" ]]; then
    process_state="$(ps -p "$qemu_pid" -o stat= 2>/dev/null || true)"
    if [[ -n "$process_state" && "$process_state" != Z* ]]; then
      kill -TERM "$qemu_pid" 2>/dev/null || true
      for _ in $(seq 1 20); do
        process_state="$(ps -p "$qemu_pid" -o stat= 2>/dev/null || true)"
        [[ -z "$process_state" || "$process_state" == Z* ]] && break
        sleep 1
      done
      process_state="$(ps -p "$qemu_pid" -o stat= 2>/dev/null || true)"
      if [[ -n "$process_state" && "$process_state" != Z* ]]; then
        kill -KILL "$qemu_pid" 2>/dev/null || true
      fi
    fi
    wait "$qemu_pid" 2>/dev/null || true
  fi
  qemu_pid=""
}
cleanup() {
  stop_qemu
  rm -rf "$work_dir"
}
trap cleanup EXIT

readonly image_name="ubuntu-24.04-server-cloudimg-amd64.img"
readonly image_url="https://cloud-images.ubuntu.com/releases/releases/24.04/release/${image_name}"
readonly image_sha256="04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94"
readonly disk_image="$output_dir/ubuntu-24.04-akatsubaki-x86_64.qcow2"
readonly seed_image="$output_dir/cloud-init-seed-cidata.img"
readonly serial_log="$work_dir/serial.log"

for tool in curl sha256sum qemu-img qemu-system-x86_64 mkfs.vfat mcopy python3 ps; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "Required build tool is missing: $tool" >&2
    exit 1
  }
done

printf 'Downloading the pinned official Ubuntu 24.04 amd64 cloud image...\n'
curl --fail --location --retry 5 --retry-all-errors --connect-timeout 30 \
  "$image_url" -o "$work_dir/$image_name"
printf '%s  %s\n' "$image_sha256" "$work_dir/$image_name" | sha256sum --check --status || {
  echo "The Ubuntu cloud image SHA-256 does not match the pinned official release." >&2
  exit 1
}

python3 - "$work_dir/$image_name" <<'PY'
import json
import subprocess
import sys

info = json.loads(subprocess.check_output(["qemu-img", "info", "--output=json", sys.argv[1]], text=True))
if info.get("format") != "qcow2":
    raise SystemExit(f"Expected qcow2 input, got {info.get('format')!r}")
PY

cp "$work_dir/$image_name" "$disk_image"
qemu-img resize "$disk_image" 8G
qemu-img check "$disk_image"

cat > "$work_dir/meta-data" <<'META'
instance-id: akatsubaki-ubuntu-2404-x86_64
local-hostname: akatsubaki-linux
META

cat > "$work_dir/user-data" <<'USERDATA'
#cloud-config
hostname: akatsubaki-linux
manage_etc_hosts: true
ssh_pwauth: false
disable_root: true
package_update: false
package_upgrade: false
growpart:
  mode: auto
  devices: ['/']
resize_rootfs: true
users:
  - default
  - name: emu
    gecos: Akatsubaki Emu Guest
    groups: [adm, sudo]
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    plain_text_passwd: "Akatsubaki-Emu-Guest"
    lock_passwd: false
write_files:
  - path: /etc/systemd/system/getty@tty1.service.d/override.conf
    owner: root:root
    permissions: '0644'
    content: |
      [Service]
      ExecStart=
      ExecStart=-/sbin/agetty --autologin emu --noclear %I $TERM
runcmd:
  - [systemctl, daemon-reload]
  - [systemctl, restart, getty@tty1.service]
  - [sh, -c, "echo KENRAN_BUTO_UBUNTU_BOOT_OK > /dev/ttyS0"]
USERDATA

truncate -s 8M "$seed_image"
mkfs.vfat -n CIDATA "$seed_image" >/dev/null
mcopy -i "$seed_image" "$work_dir/meta-data" ::meta-data
mcopy -i "$seed_image" "$work_dir/user-data" ::user-data

printf 'Boot-testing the image with the same Q35/AHCI/IDE, VNC and QMP topology used by Akatsubaki...\n'
qemu-system-x86_64 \
  -machine q35,usb=on -nodefaults -display none \
  -m 1024 -smp 2 -cpu max -accel tcg \
  -monitor none -serial "file:$serial_log" -parallel none \
  -qmp "unix:$work_dir/qmp.sock,server=on,wait=off" \
  -vnc "unix:$work_dir/vnc.sock" \
  -rtc base=utc,clock=host -boot order=c,menu=on,strict=off \
  -device virtio-gpu-pci \
  -device ich9-ahci,id=sata0 \
  -device qemu-xhci -device usb-kbd -device usb-tablet \
  -drive "if=none,id=isteam-disk,format=qcow2,file=$disk_image" \
  -device ide-hd,drive=isteam-disk,bus=sata0.0,bootindex=1 \
  -drive "if=none,id=isteam-secondary-disk,format=raw,file=$seed_image" \
  -device ide-hd,drive=isteam-secondary-disk,bus=sata0.1 \
  -netdev user,id=isteam-net0 \
  -device virtio-net-pci,netdev=isteam-net0 \
  -device virtio-rng-pci \
  -no-reboot &
qemu_pid=$!

boot_verified=false
for _ in $(seq 1 180); do
  if grep -q 'KENRAN_BUTO_UBUNTU_BOOT_OK' "$serial_log" 2>/dev/null; then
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
  echo "Ubuntu guest did not reach the cloud-init boot marker within 180 seconds." >&2
  if [[ -f "$serial_log" ]]; then cat "$serial_log" >&2; fi
  exit 1
fi

[[ -S "$work_dir/qmp.sock" && -S "$work_dir/vnc.sock" ]] || {
  echo "QEMU did not create both private QMP and VNC Unix sockets." >&2
  exit 1
}

python3 - "$work_dir/qmp.sock" "$work_dir/vnc.sock" <<'PY'
import json
import socket
import struct
import sys

qmp_path, vnc_path = sys.argv[1:]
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
        raise SystemExit(f"QEMU guest did not report running state: {status!r}")
    if "return" not in execute("system_powerdown", 3):
        raise SystemExit("QMP rejected the guest ACPI power-button request")


def recv_exact(sock, length):
    data = bytearray()
    while len(data) < length:
        chunk = sock.recv(length - len(data))
        if not chunk:
            raise SystemExit("VNC server closed during handshake")
        data.extend(chunk)
    return bytes(data)

with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as vnc:
    vnc.settimeout(10)
    vnc.connect(vnc_path)
    server_version = recv_exact(vnc, 12)
    if not server_version.startswith(b"RFB 003."):
        raise SystemExit(f"Unexpected VNC protocol banner: {server_version!r}")
    vnc.sendall(server_version)
    security_count = recv_exact(vnc, 1)[0]
    security_types = recv_exact(vnc, security_count)
    if 1 not in security_types:
        raise SystemExit(f"Private VNC endpoint did not offer the expected no-auth mode: {security_types!r}")
    vnc.sendall(b"\x01")
    if recv_exact(vnc, 4) != b"\x00\x00\x00\x00":
        raise SystemExit("VNC security negotiation failed")
    vnc.sendall(b"\x01")
    server_init = recv_exact(vnc, 24)
    width, height = struct.unpack(">HH", server_init[:4])
    name_length = struct.unpack(">I", server_init[20:24])[0]
    server_name = recv_exact(vnc, name_length)
    if width == 0 or height == 0:
        raise SystemExit("VNC server reported an empty framebuffer")
    print(f"QMP running-state and VNC RFB handshake passed ({width}x{height}, {server_name.decode('utf-8', 'replace')}).")
PY

shutdown_verified=false
for _ in $(seq 1 120); do
  process_state="$(ps -p "$qemu_pid" -o stat= 2>/dev/null || true)"
  if [[ -z "$process_state" || "$process_state" == Z* ]]; then
    shutdown_verified=true
    break
  fi
  sleep 1
done
if [[ "$shutdown_verified" != true ]]; then
  echo "Guest did not shut down after the QMP ACPI power-button request." >&2
  exit 1
fi
stop_qemu
qemu-img check "$disk_image"
cp "$serial_log" "$output_dir/host-qemu-serial.log"

cat > "$output_dir/README.txt" <<'README'
Akatsubaki Emu — Ubuntu 24.04 x86-64 guest

Files
- ubuntu-24.04-akatsubaki-x86_64.qcow2: bootable Ubuntu 24.04 amd64 system disk (8 GiB virtual capacity).
- cloud-init-seed-cidata.img: small CIDATA VFAT seed disk; attach as the secondary/writable disk on first boot.

Akatsubaki import
1. Import the QCOW2 file as the primary boot disk.
2. Import cloud-init-seed-cidata.img and select it as the secondary/writable disk.
3. Use the Ubuntu/Linux x86-64 profile. The image is prepared for the Q35/AHCI disk layout used by Akatsubaki.
4. Use the standard QEMU TCI (no-JIT) profile when that runtime is available.

Guest account
- Username: emu
- Initial password: Akatsubaki-Emu-Guest
- The demo account has passwordless sudo for bring-up. Change the password and remove passwordless sudo before exposing the guest to untrusted networks.
- Root SSH login and SSH password authentication are disabled.
- The seed disk is read by cloud-init on first boot. Keep it attached for the first boot; it can remain attached on later boots.

Verification
The build workflow boots this exact disk pair under host QEMU using the app's Q35/AHCI/IDE topology, requires the cloud-init marker KENRAN_BUTO_UBUNTU_BOOT_OK, verifies the QMP running-state query and private VNC RFB handshake, and confirms ACPI shutdown. The captured host-QEMU serial log is included. This validates the guest image and boot topology on hosted Linux. It does not prove that the QEMU runtime is packaged in Akatsubaki or that the guest has been booted on a physical iPad.

Source image
Official Ubuntu 24.04 server amd64 cloud image, pinned by SHA-256 in the build script. Ubuntu's image and checksum listings are published at https://cloud-images.ubuntu.com/releases/releases/24.04/release/.
README

(
  cd "$output_dir"
  qemu-img info --output=json ubuntu-24.04-akatsubaki-x86_64.qcow2 > disk-image-info.json
  sha256sum ubuntu-24.04-akatsubaki-x86_64.qcow2 cloud-init-seed-cidata.img README.txt host-qemu-serial.log disk-image-info.json > SHA256SUMS
)

printf 'Guest image build and boot verification passed.\n'
