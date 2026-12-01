# Ubuntu 24.04 x86-64 guest image

## What this package is

This package is a reproducible Ubuntu 24.04 Server guest disk prepared for Akatsubaki Emu's x86-64 QEMU profile. The build script downloads the official Ubuntu amd64 cloud image, verifies its pinned SHA-256, expands it to an 8 GiB QCOW2 disk, creates a cloud-init seed disk, and boots the pair under host QEMU.

The host smoke test uses the same Q35 machine, AHCI controller, two-disk arrangement, VirtIO GPU, USB keyboard/tablet, user-mode networking, QMP and private Unix-socket VNC arrangement intended for the application.

**Important:** passing the host-QEMU image test does not prove that QEMU is packaged in Akatsubaki, that the QEMU runtime is distributable, or that Ubuntu has booted on a physical iPad. The QEMU runtime remains behind the explicit file-level and combined-work licence-review gate. Do not bypass that gate.

## Package contents

| File | Purpose |
|---|---|
| `ubuntu-24.04-akatsubaki-x86_64.qcow2` | Primary boot disk; QCOW2 with 8 GiB virtual capacity |
| `cloud-init-seed-cidata.img` | Small CIDATA VFAT disk containing first-boot cloud-init configuration |
| `host-qemu-serial.log` | Serial output captured during the host-QEMU boot and shutdown test |
| `disk-image-info.json` | QEMU image metadata |
| `SHA256SUMS` | SHA-256 checksums for the package files |
| `README.txt` | Short import notes included with the artifact |

## Import into Akatsubaki Emu

1. Download and extract the guest-image artifact from the successful **Build Ubuntu x86-64 guest image** GitHub Actions run.
2. Import `ubuntu-24.04-akatsubaki-x86_64.qcow2` as the primary guest disk.
3. Import `cloud-init-seed-cidata.img` as a second disk and attach it as the secondary disk for the first boot. Keep the seed disk attached for first-boot cloud-init.
4. Select the Ubuntu/Linux x86-64 profile and the Q35/AHCI disk topology.
5. When the approved QEMU runtime is available in the app, use the standard TCG interpreter (TCI) no-JIT profile for the first physical-device boot. This profile does not require executable-memory JIT.

The image builder's host smoke test is not an iPad boot test. Until a QEMU-enabled IPA is produced, signed/installed and booted on the target iPad, treat the guest image as a prepared importable disk pair only.

## Demo account and security

- Username: `emu`
- Initial password: `Akatsubaki-Emu-Guest`
- The demo account has passwordless sudo for first-run bring-up.
- Root SSH login and SSH password authentication are disabled.
- Change the demo password and remove passwordless sudo before exposing the guest to an untrusted network.
- The cloud-init seed disk is intended for the initial configuration. Preserve the guest disk and seed disk together when reproducing the first-boot setup.

## Rebuild

Run on a Linux host with QEMU, qemu-img, dosfstools, mtools, curl, Python 3 and standard core utilities installed:

```sh
bash scripts/build_ubuntu_guest_image.sh ./ubuntu-guest-image
cd ./ubuntu-guest-image
sha256sum --check SHA256SUMS
qemu-img check ubuntu-24.04-akatsubaki-x86_64.qcow2
```

The script pins the official Ubuntu 24.04 Server amd64 cloud-image filename and SHA-256. It then verifies the cloud image, builds the seed disk, starts QEMU with the app's Q35/AHCI topology, waits for the cloud-init marker `KENRAN_BUTO_UBUNTU_BOOT_OK`, checks QMP and the private VNC RFB handshake, requests ACPI shutdown, and verifies the QCOW2 image again.

The GitHub Actions workflow `build-ubuntu-guest-image.yml` performs this build on `ubuntu-24.04` and publishes the verified disk pair and logs as a 14-day artifact. The artifact is a guest disk package, not an IPA or an application release.

## Verification boundary

- **Host image validation:** official source checksum, cloud-init seed construction, QEMU guest boot marker, QMP running-state response, private VNC handshake, ACPI shutdown and post-shutdown disk check.
- **Not established by this workflow:** QEMU runtime licensing approval, iOS framework packaging, IPA signing/installation, physical iPad guest boot, VNC-to-Metal rendering, touch/keyboard/controller delivery, persistent-disk behavior across app relaunches, or physical-device shutdown/repeat-boot behavior.

Record those target-device results separately; do not promote the image or runtime to operational status based solely on the host-QEMU smoke test.
