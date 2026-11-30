from __future__ import annotations

import os
import plistlib
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VALIDATOR = ROOT / "scripts" / "validate-core-only-ipa.sh"


class CoreOnlyIPAValidatorTests(unittest.TestCase):
    def _write_tool(self, path: Path, contents: str) -> None:
        path.write_text(contents)
        path.chmod(0o755)

    def _run_validator(
        self,
        platform: str,
        supported_platform: str = "iPhoneOS",
        marketing_version: str | None = "0.1.001",
        build_version: str | None = "1",
        primary_icon_name: str | None = "AkatsubakiDefault",
        expected_marketing_version: str | None = None,
        expected_build_version: str | None = None,
    ) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            app = root / "Payload" / "iSteam.app"
            app.mkdir(parents=True)
            (app / "iSteam").write_bytes(b"fake Mach-O; lipo and otool are stubbed")
            plist = {
                "CFBundleExecutable": "iSteam",
                "CFBundleIdentifier": "com.xthrx.isteam",
                "MinimumOSVersion": "16.0",
                "CFBundleSupportedPlatforms": [supported_platform],
            }
            if primary_icon_name is not None:
                plist["AkatsubakiPrimaryIconName"] = primary_icon_name
            if marketing_version is not None:
                plist["CFBundleShortVersionString"] = marketing_version
            if build_version is not None:
                plist["CFBundleVersion"] = build_version
            with (app / "Info.plist").open("wb") as handle:
                plistlib.dump(plist, handle)
            ipa = root / "test.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                for item in app.rglob("*"):
                    archive.write(item, item.relative_to(root))

            tools = root / "bin"
            tools.mkdir()
            self._write_tool(tools / "lipo", "#!/bin/sh\nexit 0\n")
            self._write_tool(tools / "plutil", "#!/bin/sh\nexit 0\n")
            self._write_tool(tools / "PlistBuddy", """#!/bin/sh
case "$2" in
  *CFBundleExecutable*) echo iSteam ;;
  *CFBundleIdentifier*) echo com.xthrx.isteam ;;
  *AkatsubakiPrimaryIconName*) [ -n "$PRIMARY_ICON_NAME" ] && echo "$PRIMARY_ICON_NAME" || exit 2 ;;
  *MinimumOSVersion*) echo 16.0 ;;
  *CFBundleShortVersionString*) [ -n "$MARKETING_VERSION" ] && echo "$MARKETING_VERSION" || exit 2 ;;
  *CFBundleVersion*) [ -n "$BUILD_VERSION" ] && echo "$BUILD_VERSION" || exit 2 ;;
  *CFBundleSupportedPlatforms*) echo "$SUPPORTED_PLATFORM" ;;
  *) exit 2 ;;
esac
""")
            self._write_tool(tools / "otool", f"""#!/bin/sh
if [ "$1" = "-l" ]; then
cat <<'EOF'
Load command 1
 cmd LC_BUILD_VERSION
 cmdsize 32
 platform {platform}
 minos 16.0
 sdk 27.1
 ntools 1
EOF
else
  printf '%s:\\n\\t/usr/lib/libSystem.B.dylib\\n' "$2"
fi
""")

            env = os.environ.copy()
            env["PATH"] = f"{tools}:{env.get('PATH', '')}"
            env["PLIST_BUDDY"] = str(tools / "PlistBuddy")
            env["SUPPORTED_PLATFORM"] = supported_platform
            env["PRIMARY_ICON_NAME"] = primary_icon_name or ""
            env["MARKETING_VERSION"] = marketing_version or ""
            env["BUILD_VERSION"] = build_version or ""
            command = ["bash", str(VALIDATOR), str(ipa)]
            if expected_marketing_version is not None or expected_build_version is not None:
                command.extend([expected_marketing_version or "", expected_build_version or ""])
            return subprocess.run(
                command, env=env, capture_output=True, text=True, check=False,
            )

    def test_accepts_numeric_and_symbolic_ios_device_platforms(self) -> None:
        for platform in ("2", "IOS"):
            with self.subTest(platform=platform):
                result = self._run_validator(platform)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Core-only IPA validation: PASS", result.stdout)

    def test_rejects_ios_simulator_macho_platform(self) -> None:
        result = self._run_validator("7")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("platform (IOS/2)", result.stderr)

    def test_rejects_unknown_macho_platform(self) -> None:
        result = self._run_validator("UNKNOWN")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("platform (IOS/2)", result.stderr)

    def test_rejects_missing_version_metadata(self) -> None:
        for kwargs, expected in (
            ({"marketing_version": None}, "CFBundleShortVersionString"),
            ({"build_version": None}, "CFBundleVersion"),
        ):
            with self.subTest(expected=expected):
                result = self._run_validator("2", **kwargs)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)

    def test_rejects_invalid_version_metadata(self) -> None:
        result = self._run_validator("2", marketing_version="nightly")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CFBundleShortVersionString", result.stderr)
        result = self._run_validator("2", build_version="build-1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CFBundleVersion", result.stderr)

    def test_rejects_expected_version_mismatch(self) -> None:
        result = self._run_validator(
            "2",
            expected_marketing_version="0.1.999",
            expected_build_version="2",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not match expected", result.stderr)

    def test_rejects_simulator_bundle_platform(self) -> None:
        result = self._run_validator("2", supported_platform="iPhoneSimulator")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Expected iPhoneOS", result.stderr)


if __name__ == "__main__":
    unittest.main()
