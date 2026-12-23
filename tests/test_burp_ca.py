import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest


SOURCE = Path(__file__).resolve().parents[1] / "runtime/load_my_resources.sh"


class BurpCATests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "burp").mkdir()
        (self.root / "profile").mkdir()
        (self.root / "burp/BurpSuiteCommunity.jar").touch()
        launcher = self.root / "burpsuite"
        launcher.write_text('''#!/usr/bin/env python3
import os, pathlib, signal, sys
root = pathlib.Path(os.environ["BURP_TEST_ROOT"])
mode = os.environ["BURP_TEST_MODE"]
reply = sys.stdin.read()
with (root / "launches").open("a") as out:
    out.write(repr(reply) + " " + os.environ.get("JAVA_TOOL_OPTIONS", "") + "\\n")
if mode == "failure":
    print("fixture Java error", flush=True)
    sys.exit(23)
if mode == "eula" and not (root / "eula").exists():
    (root / "eula").touch()
    sys.exit(11)
assert reply == ("y\\n\\n" if mode == "eula" else "\\n"), repr(reply)
(root / "ready").touch()
signal.pause()
''')
        launcher.chmod(0o755)
        self.source = SOURCE.read_text().replace(
            "/opt/tools/BurpSuiteCommunity", str(self.root / "burp")
        ).replace("/opt/tools/bin/burpsuite", str(launcher)).replace(
            "/root/.mozilla/firefox/nihil.Nihil", str(self.root / "profile")
        ).replace("/root/.pki/nssdb", str(self.root / "nss")).replace(
            "/var/log/nihil", str(self.root / "logs")
        )
        self.definitions, self.execution = self.source.rsplit("\ninit_my_resources\n", 1)
        self.mocks = r'''
ss() { [[ "$BURP_TEST_MODE" != busy ]] || echo LISTEN; }
curl() {
    [[ -f "$BURP_TEST_ROOT/ready" ]] || return 7
    printf 'fixture certificate' > "${@: -1}"
}
openssl() { [[ "$BURP_TEST_MODE" != invalid ]]; }
certutil() {
    printf '%s\n' "$*" >> "$BURP_TEST_ROOT/imports"
    if [[ "$BURP_TEST_MODE" == import-failure ]]; then
        echo 'fixture NSS error' >&2
        return 1
    fi
}
sleep() { command sleep 0.05; }
'''

    def run_ca(self, mode):
        # Only the timeout scenario shortens the wait: bash SECONDS ticks on wall-clock seconds,
        # so "+ 1" can expire within milliseconds and beat the fixture's startup.
        definitions = self.definitions
        if mode == "invalid":
            definitions = definitions.replace("SECONDS + 60", "SECONDS + 1")
        return subprocess.run(
            ["bash", "-c", self.mocks + definitions + "\ndeploy_burp_ca"],
            env={**os.environ, "BURP_TEST_ROOT": str(self.root), "BURP_TEST_MODE": mode},
            capture_output=True, text=True, timeout=8,
        )

    def test_selects_community_uses_launcher_and_imports_both_profiles(self):
        result = self.run_ca("success")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("-Djava.awt.headless=true", (self.root / "launches").read_text())
        self.assertIn("trusted in Firefox", result.stdout)
        self.assertIn("trusted in Chromium", result.stdout)
        self.assertEqual((self.root / "burp/cacert.der").read_text(), "fixture certificate")

    def test_fresh_eula_gets_one_retry_then_community(self):
        result = self.run_ca("eula")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len((self.root / "launches").read_text().splitlines()), 2)

    def test_dead_process_fails_without_readiness_timeout_and_keeps_errors(self):
        result = self.run_ca("failure")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("status 23", result.stdout)
        self.assertNotIn("timeout", result.stdout)
        self.assertIn("fixture Java error", result.stdout)
        self.assertFalse((self.root / "imports").exists())

    def test_occupied_port_is_not_used_to_import_an_unrelated_certificate(self):
        result = self.run_ca("busy")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("already in use", result.stdout)
        self.assertFalse((self.root / "launches").exists())

    def test_invalid_certificate_times_out_without_overwriting_existing_certificate(self):
        certificate = self.root / "burp/cacert.der"
        certificate.write_text("existing certificate")
        result = self.run_ca("invalid")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("timeout", result.stdout)
        self.assertEqual(certificate.read_text(), "existing certificate")
        self.assertFalse((self.root / "imports").exists())
        self.assertEqual(list((self.root / "burp").glob("cacert.der.*")), [])

    def test_import_failure_is_not_reported_as_success(self):
        result = self.run_ca("import-failure")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("fixture NSS error", result.stderr)
        self.assertNotIn("trusted in Firefox", result.stdout)

    def test_resource_setup_does_not_wait_for_background_ca_or_keep_output_open(self):
        overrides = r'''
init_my_resources() { :; }
deploy_zsh() { :; }
deploy_nvim() { :; }
deploy_tmux() { :; }
deploy_zellij() { echo setup-done; }
deploy_burp_ca() { command sleep 2; echo certificate-done; }
'''
        started = time.monotonic()
        result = subprocess.run(
            ["bash", "-c", self.definitions + overrides + "\ninit_my_resources\n" + self.execution],
            capture_output=True, text=True, timeout=5,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertLess(time.monotonic() - started, 1)
        self.assertIn("setup-done", result.stdout)
        self.assertNotIn("certificate-done", result.stdout)
        deadline = time.monotonic() + 4
        log = self.root / "logs/burp-ca.log"
        while time.monotonic() < deadline:
            if log.exists() and "certificate-done" in log.read_text():
                break
            time.sleep(0.05)
        self.assertIn("certificate-done", log.read_text())
        self.assertEqual(log.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
