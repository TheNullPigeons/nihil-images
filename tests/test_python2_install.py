from pathlib import Path
import os
import subprocess
import tempfile
import unittest


CORE_TOOLS = Path(__file__).resolve().parents[1] / "build/modules/core_tools.sh"


class Python2InstallTests(unittest.TestCase):
    def test_prebuilt_install(self):
        for mode in ("success", "installed", "unsupported", "download_failure", "bad_checksum", "extract_failure", "smoke_failure"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                source = CORE_TOOLS.read_text().replace("/opt/python2", str(root / "runtime"))
                source = source.replace("/usr/local", str(root / "local"))
                # The extracted fixture keeps the upstream directory layout.
                source = source.replace("squashfs-root" + str(root / "runtime"), "squashfs-root/opt/python2")
                script = r'''
nihil::import() { :; }
colorecho() { :; }
add-aliases() { printf 'aliases:%s\n' "$1"; }
add-history() { printf 'history:%s\n' "$1"; }
command() { [[ "$*" == '-v python2' ]] && [[ "$TEST_MODE" == installed ]]; }
uname() { [[ "$TEST_MODE" == unsupported ]] && echo aarch64 || echo x86_64; }
mktemp() { mkdir "$TEST_ROOT/work"; echo "$TEST_ROOT/work"; }
sha256sum() { cat >/dev/null; [[ "$TEST_MODE" != bad_checksum ]]; }
download-retry() {
    [[ "$TEST_MODE" == download_failure ]] && return 1
    cat > "$2" <<'FIXTURE'
#!/bin/bash
[[ "$1" == --appimage-extract ]] || exit 1
[[ "$TEST_MODE" == extract_failure ]] && exit 1
mkdir -p squashfs-root/opt/python2.7/bin
printf '#!/bin/sh\n[ "$TEST_MODE" != smoke_failure ]\n' > squashfs-root/opt/python2.7/bin/python2.7
chmod +x squashfs-root/opt/python2.7/bin/python2.7
FIXTURE
}
'''
                result = subprocess.run(
                    ["bash", "-c", script + source + "\ninstall_python2"],
                    env={**os.environ, "TEST_ROOT": directory, "TEST_MODE": mode},
                    capture_output=True, text=True, timeout=5,
                )
                if mode in ("success", "installed"):
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn("aliases:python2", result.stdout)
                    self.assertIn("history:python2", result.stdout)
                else:
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                for command in ("python2", "python2.7"):
                    self.assertEqual((root / "local/bin" / command).exists(), mode == "success")
                self.assertFalse((root / "work").exists())


if __name__ == "__main__":
    unittest.main()
