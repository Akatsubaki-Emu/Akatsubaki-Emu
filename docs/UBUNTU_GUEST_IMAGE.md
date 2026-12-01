# Ubuntu 24.04 x86-64 guest image

This package is a **guest operating-system disk**, not an Akatsubaki Emu IPA and not a QEMU runtime. It provides a known-good Linux x86-64 boot target for the QEMU full-system path.

## Package contents

- `ubuntu-24.04-akatsubaki-x86_64.qcow2` — Ubuntu 24.04 Server amd64 system disk, resized to an 8 GiB virtual capacity.
- `cloud-init-seed-cidata.img` — small VFAT `CIDATA` seed disk containing the first-boot cloud-init configuration.
- `host-qemu-serial.log` — serial output captured during the host boot test.
- `disk-image-info.json` and `SHA256SUMS` — image metadata and integrity checks.

The base image is the official Ubuntu 24.04 Server amd64 cloud image, pinned by SHA-256 in `scripts/build_ubuntu_guest_image.sh`. The build does not install an emulator into Ubuntu; it prepares the guest disk and its first-boot configuration.

## Import and launch in Akatsubaki Emu

1. Open **Launch** and choose the **Linux x86-64** guest profile.
2. Choose `ubuntu-24.04-akatsubaki-x86_64.qcow2` as the primary boot disk.
3. Choose `cloud-init-seed-cidata.img` as the additional writable VM disk. Keep it attached for the first boot so cloud-init can find the `CIDATA` volume.
4. Use the Q35 machine profile with the app's AHCI/IDE disk topology. Start with 1 GiB guest RAM and 2 vCPUs if the device's available-memory check permits it.
5. Select **standard QEMU TCI (no-JIT)** when that runtime is available. The guest image itself does not require JIT.

The Launch Setup screen has separate controls for boot media and an additional writable VM disk. Do not select the seed image as the primary boot disk.

## First-boot account

The seed config creates the local account:

- Username: `emu`
- Initial password: `Akatsubaki-Emu-Guest`
- Console: standard `tty1` login prompt in the downloadable base image; autologin is enabled only by the separate automated repeat-boot test seed.
- SSH password authentication: disabled
- Root SSH login: disabled

The base-image seed deliberately leaves the normal `tty1` login prompt in place. The repeat-boot verifier uses a separate temporary cloud-init seed to install a tty1 autologin drop-in and one shell profile for automated VNC keyboard testing; this test-only configuration is not included in the downloadable base-image seed.

The demo account is configured with passwordless sudo to make first-boot bring-up easier. Change the password immediately and remove the `NOPASSWD:ALL` rule before exposing the guest to an untrusted network. The guest uses QEMU user-mode networking when that device is enabled; it is not bridged directly onto the host network.

## What has been validated

The **host QEMU** image-build workflow boots the exact primary/seed disk pair with the Q35/AHCI/IDE topology, waits for the cloud-init marker `KENRAN_BUTO_UBUNTU_BOOT_OK`, checks the QMP running state, completes a private Unix-socket VNC RFB handshake, requests ACPI power-down, waits for QEMU to exit, and runs `qemu-img check` on the disk.

A successful workflow run verifies the guest image and the host-QEMU boot topology. It does **not** prove that QEMU is packaged in Akatsubaki Emu, that the TCI backend boots this image, or that the guest has run on a **physical iPad**. The QEMU-free Core-Only IPA is a static-ELF diagnostic build and cannot boot this full operating system.

## Runtime and licensing boundary

The QEMU standard TCI no-JIT route is the selected first full-system iOS target. The QEMU runtime is not included in the guest-image package. Its app-distribution path remains behind the **licence-review gate** pending a qualified file-level and combined-work licensing review. Do not treat a successful guest-image build, a host-QEMU boot, or a compiled QEMU archive as permission to distribute the combined app/runtime.

Until an approved QEMU runtime is bundled, this image can be used with a separately available compatible QEMU installation, but it cannot make the current QEMU-free iOS IPA boot a full Linux OS.

## Integrity and source

Run `sha256sum --check SHA256SUMS` in the artifact directory before importing the files. Keep the two disk images together and preserve the seed disk for first boot.

Official source image and release checksums: [Ubuntu 24.04 cloud image releases](https://cloud-images.ubuntu.com/releases/releases/24.04/release/).

The image is a bring-up target, not a hardened production server. Review the account, sudo, storage, and network settings before using it for anything beyond emulator testing.
