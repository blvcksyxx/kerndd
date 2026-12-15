#!/usr/bin/env python3
"""Regression tests for the DHCP hook using isolated runtime directories."""

from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest


HOOK = Path(__file__).resolve().parents[1] / "rootfs/usr/libexec/udhcpc.script"
SERVICE = Path(__file__).resolve().parents[1] / "rootfs/etc/init.d/network"


class DhcpHookTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="kerndd-dhcp-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.run = self.root / "run"
        self.etc = self.root / "etc"
        self.bin = self.root / "bin"
        for directory in (self.run, self.etc, self.bin):
            directory.mkdir()
        self.resolv = self.etc / "resolv.conf"
        self.resolv.write_text("", encoding="ascii")

        # Keep production paths fixed and exercise a copy in an isolated tree.
        self.hook = self.root / "udhcpc.script"
        self.hook.write_text(
            HOOK.read_text(encoding="ascii")
            .replace("/run/", f"{self.run}/")
            .replace("/etc/", f"{self.etc}/"),
            encoding="ascii",
        )
        for name in ("ip", "ifconfig"):
            self.stub(name, "#!/bin/sh\nexit 0\n")
        busybox = os.environ.get("KERNDD_TEST_BUSYBOX")
        if busybox:
            for name in ("flock", "mktemp", "cat", "rm"):
                (self.bin / name).symlink_to(Path(busybox).resolve())
        chmod = f"{shlex.quote(busybox)} chmod" if busybox else shutil.which("chmod")
        mv = f"{shlex.quote(busybox)} mv" if busybox else shutil.which("mv")
        if not chmod or not mv:
            self.fail("chmod and mv are required")
        self.stub(
            "chmod",
            f"""#!/bin/sh
case ${{KERNDD_TEST_REMOVE_TEMP:-}}:${{2##*/}} in
    resolver:.resolv.conf.*|dns:.kerndd-dns.*) rm -f "$2" ;;
esac
if [ "${{KERNDD_TEST_SLOW:-}}" = 1 ]; then sleep 0.02; fi
exec {chmod} "$@"
""",
        )
        self.stub(
            "mv",
            f"""#!/bin/sh
case ${{KERNDD_TEST_FAIL_RENAME:-}}:$3 in
    1:*/resolv.conf) exit 1 ;;
esac
exec {mv} "$@"
""",
        )
        self.env = {"PATH": f"{self.bin}:{os.defpath}"}
        self.shell = [busybox, "ash"] if busybox else ["/bin/sh"]

    def stub(self, name, contents):
        path = self.bin / name
        path.write_text(contents, encoding="ascii")
        path.chmod(0o755)

    def event(self, event, interface="eth0", dns="", extra=None, check=True):
        env = dict(self.env, interface=interface, ip="10.0.0.2", dns=dns)
        if extra:
            env.update(extra)
        result = subprocess.run(
            [*self.shell, str(self.hook), event],
            env=env, capture_output=True, text=True, timeout=30,
        )
        if check:
            self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def assert_no_temps(self):
        self.assertEqual(list(self.run.glob(".kerndd-dns.*")), [])
        self.assertEqual(list(self.etc.glob(".resolv.conf.*")), [])

    def parallel(self, events):
        barrier = threading.Barrier(len(events))

        def execute(args):
            barrier.wait(timeout=15)
            return self.event(*args, extra={"KERNDD_TEST_SLOW": "1"})

        with ThreadPoolExecutor(max_workers=len(events)) as pool:
            return list(pool.map(execute, events))

    def test_empty_deconfig_and_repeated_events(self):
        self.event("deconfig")
        self.event("deconfig")
        self.assertEqual(self.resolv.read_text(), "")
        self.assertEqual(stat.S_IMODE(self.resolv.stat().st_mode), 0o644)
        self.event("bound", dns="1.1.1.1 8.8.8.8")
        self.event("renew", dns="9.9.9.9")
        self.event("renew", dns="9.9.9.9")
        self.assertEqual(self.resolv.read_text(), "nameserver 9.9.9.9\n")
        self.assertTrue((self.run / "udhcpc-eth0.lease").exists())
        self.event("renew")
        self.assertEqual(self.resolv.read_text(), "")
        self.event("deconfig")
        self.assertFalse((self.run / "udhcpc-eth0.lease").exists())
        self.assert_no_temps()

    def test_concurrent_interfaces_preserve_all_dns(self):
        events = [("bound", f"eth{i}", f"10.0.0.{i + 1}") for i in range(12)]
        self.parallel(events)
        self.assertEqual(
            set(self.resolv.read_text().splitlines()),
            {f"nameserver 10.0.0.{i + 1}" for i in range(12)},
        )
        self.parallel([
            ("deconfig", f"eth{i}", "") if i % 2 == 0
            else ("renew", f"eth{i}", f"192.0.2.{i + 1}")
            for i in range(12)
        ])
        self.assertEqual(
            set(self.resolv.read_text().splitlines()),
            {f"nameserver 192.0.2.{i + 1}" for i in range(12) if i % 2},
        )
        self.assert_no_temps()

    def test_concurrent_repeated_events_leave_consistent_state(self):
        self.parallel([
            ("deconfig", "eth0", "") if i % 3 == 0
            else ("renew", "eth0", "203.0.113.1")
            for i in range(12)
        ])
        fragment = self.run / "kerndd-dns-eth0"
        lease = self.run / "udhcpc-eth0.lease"
        self.assertEqual(lease.exists(), fragment.exists())
        self.assertEqual(self.resolv.read_text(), fragment.read_text() if fragment.exists() else "")
        self.assert_no_temps()

    def test_missing_temporary_files_fail_and_recover(self):
        self.event("bound", dns="1.1.1.1")
        for kind in ("dns", "resolver"):
            with self.subTest(kind=kind):
                result = self.event(
                    "renew", dns="8.8.8.8",
                    extra={"KERNDD_TEST_REMOVE_TEMP": kind}, check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("failed", result.stderr)
                self.assertTrue((self.run / "udhcpc-eth0.hook-failed").exists())
                self.assertFalse((self.run / "udhcpc-eth0.lease").exists())
                self.assertEqual(self.resolv.read_text(), "nameserver 1.1.1.1\n")
                self.assert_no_temps()
                self.event("renew", dns="1.1.1.1")
                self.assertFalse((self.run / "udhcpc-eth0.hook-failed").exists())

    def test_failed_replace_preserves_previous_resolver(self):
        self.event("bound", dns="1.1.1.1")
        result = self.event(
            "renew", dns="8.8.8.8", extra={"KERNDD_TEST_FAIL_RENAME": "1"}, check=False,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.resolv.read_text(), "nameserver 1.1.1.1\n")
        self.assert_no_temps()
        self.event("renew", dns="8.8.8.8")
        self.assertEqual(self.resolv.read_text(), "nameserver 8.8.8.8\n")

    def test_unknown_events_and_invalid_interface(self):
        self.event("leasefail")
        result = self.event("bound", interface="../escape", check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.resolv.read_text(), "")
        self.assert_no_temps()


class NetworkServiceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="kerndd-network-test-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.run = self.root / "run"
        self.bin = self.root / "bin"
        self.net = self.root / "net"
        for directory in (self.run, self.bin, self.net / "eth0"):
            directory.mkdir(parents=True)
        (self.net / "eth0/type").write_text("1\n")
        self.carrier = self.net / "eth0/carrier"
        self.carrier.write_text("1\n")
        self.events = self.root / "events"
        self.events.touch()
        self.hook = self.root / "hook"
        self.hook.write_text(
            f"#!/bin/sh\nprintf 'deconfig\\n' >> {self.events}\nexit 1\n"
        )
        self.hook.chmod(0o755)
        self.stub("ip", "#!/bin/sh\nexit 0\n")
        self.stub("sleep", "#!/bin/sh\nexec /bin/sleep 0.05\n")
        self.stub("udhcpc", f"""#!{sys.executable}
import os, signal, sys, time
from pathlib import Path
root = Path({str(self.root)!r})
pidfile = Path(sys.argv[sys.argv.index("-p") + 1])
pidfile.write_text(str(os.getpid()))
with (root / "events").open("a") as log:
    log.write("start\\n")
if not (root / "failed-once").exists():
    (root / "failed-once").touch()
    (root / "run/udhcpc-eth0.hook-failed").touch()
else:
    (root / "run/udhcpc-eth0.hook-failed").unlink(missing_ok=True)
def stop(signum, frame):
    pidfile.unlink(missing_ok=True)
    raise SystemExit(0)
signal.signal(signal.SIGTERM, stop)
while True:
    time.sleep(1)
""")
        self.service = self.root / "network"
        self.service.write_text(
            SERVICE.read_text()
            .replace("PATH=/bin:/sbin:/usr/bin:/usr/sbin",
                     f"PATH={self.bin}:/bin:/sbin:/usr/bin:/usr/sbin")
            .replace("/run/", f"{self.run}/")
            .replace("/sys/class/net/", f"{self.net}/")
            .replace("/usr/libexec/udhcpc.script", str(self.hook))
        )
        self.addCleanup(self.stop)

    def stub(self, name, contents):
        path = self.bin / name
        path.write_text(contents)
        path.chmod(0o755)

    def call(self, action):
        with (self.root / "service.log").open("a") as log:
            subprocess.run(["/bin/sh", str(self.service), action], stdout=log,
                           stderr=log, check=True, timeout=5)

    def stop(self):
        self.call("stop")
        self.until(lambda: not (self.run / "kerndd-network.pid").exists())

    def until(self, condition):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if condition():
                return
            time.sleep(0.05)
        self.fail("network service did not reach the expected state")

    def starts(self):
        return self.events.read_text().splitlines().count("start")

    def test_restart_after_hook_failure_and_link_changes(self):
        self.call("start")
        self.until(lambda: self.starts() >= 2)
        self.call("start")
        self.assertEqual(self.starts(), 2)
        self.carrier.write_text("0\n")
        self.until(lambda: (self.run / "kerndd-network/eth0.down").exists())
        self.until(lambda: not (self.run / "udhcpc-eth0.pid").exists())
        self.carrier.write_text("1\n")
        self.until(lambda: self.starts() >= 3)
        self.stop()
        self.assertFalse((self.run / "udhcpc-eth0.pid").exists())
        self.assertIn("cleanup failed", (self.root / "service.log").read_text())


if __name__ == "__main__":
    unittest.main(verbosity=2)
