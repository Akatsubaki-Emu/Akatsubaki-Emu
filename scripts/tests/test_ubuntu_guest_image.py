import re
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]


class UbuntuGuestImageContractTests(unittest.TestCase):
    def test_source_image_is_pinned_to_the_official_amd64_release(self):
        script = (ROOT / "scripts" / "build_ubuntu_guest_image.sh").read_text(encoding="utf-8")
        self.assertIn("ubuntu-24.04-server-cloudimg-amd64.img", script)
        self.assertIn("04e8f2461a16a44e78a370284471f29616cdd9baf1893df25807b71f985b6c94", script)
        self.assertIn("sha256sum --check", script)

    def test_cloud_init_user_data_is_valid_yaml_and_configures_a_safe_demo_guest(self):
        script = (ROOT / "scripts" / "build_ubuntu_guest_image.sh").read_text(encoding="utf-8")
        match = re.search(r"cat > \"\$work_dir/user-data\" <<'USERDATA'\n(.*?)\nUSERDATA", script, re.DOTALL)
        self.assertIsNotNone(match)
        config = yaml.safe_load(match.group(1))
        self.assertEqual(config["hostname"], "akatsubaki-linux")
        self.assertFalse(config["ssh_pwauth"])
        self.assertTrue(config["disable_root"])
        emu = next(user for user in config["users"] if isinstance(user, dict) and user.get("name") == "emu")
        self.assertFalse(emu["lock_passwd"])
        self.assertIn("NOPASSWD", emu["sudo"])

    def test_seed_is_a_cidata_vfat_disk_with_demo_user_and_normal_login_prompt(self):
        script = (ROOT / "scripts" / "build_ubuntu_guest_image.sh").read_text(encoding="utf-8")
        self.assertIn("mkfs.vfat -n CIDATA", script)
        self.assertIn("mcopy -i \"$seed_image\"", script)
        self.assertIn("name: emu", script)
        self.assertNotIn("agetty --autologin emu", script)
        self.assertNotIn("getty@tty1.service.d/override.conf", script)
        self.assertIn("KENRAN_BUTO_UBUNTU_BOOT_OK", script)
        self.assertIn("ssh_pwauth: false", script)

    def test_repeat_boot_seed_parses_and_scopes_autologin_to_repeat_verification(self):
        script = (ROOT / "scripts" / "verify_ubuntu_guest_repeat_boot.sh").read_text(encoding="utf-8")
        match = re.search(
            r"cat > \"\$user_data\" <<'USERDATA'\n(.*?)\nUSERDATA",
            script,
            re.DOTALL,
        )
        self.assertIsNotNone(match)
        config = yaml.safe_load(match.group(1))
        paths = [entry["path"] for entry in config["write_files"]]
        self.assertEqual(
            paths,
            [
                "/home/emu/.bash_profile",
                "/etc/systemd/system/getty@tty1.service.d/override.conf",
            ],
        )
        self.assertEqual(
            config["runcmd"],
            [
                ["systemctl", "daemon-reload"],
                ["systemctl", "restart", "getty@tty1.service"],
            ],
        )

    def test_boot_smoke_uses_the_app_q35_ahci_two_disk_topology(self):
        script = (ROOT / "scripts" / "build_ubuntu_guest_image.sh").read_text(encoding="utf-8")
        for token in (
            "-machine q35,usb=on",
            "-device ich9-ahci,id=sata0",
            "bus=sata0.0,bootindex=1",
            "bus=sata0.1",
            "-device virtio-net-pci,netdev=isteam-net0",
            "KENRAN_BUTO_UBUNTU_BOOT_OK",
            "host-qemu-serial.log",
            "qemu-img check",
            "process_state=",
            "stop_qemu",
            "unix:$work_dir/qmp.sock,server=on,wait=off",
            "unix:$work_dir/vnc.sock",
            "qmp_capabilities",
            "query-status",
            "system_powerdown",
            "shutdown_verified",
            "RFB 003.",
            "virtio-gpu-pci",
            "qemu-xhci",
        ):
            self.assertIn(token, script)

    def test_qmp_and_vnc_probe_python_block_is_syntactically_valid(self):
        script = (ROOT / "scripts" / "build_ubuntu_guest_image.sh").read_text(encoding="utf-8")
        match = re.search(
            r"python3 - \"\$work_dir/qmp.sock\" \"\$work_dir/vnc.sock\" <<'PY'\n(.*?)\nPY",
            script,
            re.DOTALL,
        )
        self.assertIsNotNone(match)
        compile(match.group(1), "qmp_vnc_probe.py", "exec")

    def test_workflow_runs_on_ubuntu_and_publishes_the_guest_pair(self):
        workflow = (ROOT / ".github" / "workflows" / "build-ubuntu-guest-image.yml").read_text(encoding="utf-8")
        self.assertIn("runs-on: ubuntu-24.04", workflow)
        self.assertIn("scripts/build_ubuntu_guest_image.sh", workflow)
        self.assertIn("actions/upload-artifact@v7", workflow)
        self.assertIn("Akatsubaki-Ubuntu-x86_64-Guest", workflow)

    def test_document_does_not_claim_physical_ipad_execution(self):
        docs = (ROOT / "docs" / "UBUNTU_GUEST_IMAGE.md").read_text(encoding="utf-8")
        self.assertIn("host QEMU", docs)
        self.assertIn("physical iPad", docs)
        self.assertIn("licence-review gate", docs)


if __name__ == "__main__":
    unittest.main()
