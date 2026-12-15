#!/usr/bin/env python3
"""Boot, install, and runtime checks for the kerndd x86_64 ISO."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import queue
import os
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DISTRO = ROOT / "distro"
OUT = DISTRO / "output"
BUILD = DISTRO / "build"
RELEASE = (DISTRO / "VERSION").read_text().strip()
ISO = OUT / f"kerndd v{RELEASE}.iso"
KERNEL_VERSION = "6.18.64"
TEST_UPDATE_RELEASE = "2"
MARKER_PREFIX = "KERNDDAUTO"
TIMEOUT = 180
TEST_TMP_ROOT = Path(os.environ.get("KERNDD_TEST_TMPDIR", BUILD / "qemu-tests"))
_ANSI_ESCAPE = r"\x1b(?:\[[0-?]*[ -/]*[@-~]|[ -~])"
BASH_PROMPT = rf"(?m)^(?:{_ANSI_ESCAPE})*kernddtest@kerndd:.*\$ $"
BASH_ETC_PROMPT = rf"(?m)^(?:{_ANSI_ESCAPE})*kernddtest@kerndd:/etc\$ $"
BASH_HOME_PROMPT = rf"(?m)^(?:{_ANSI_ESCAPE})*kernddtest@kerndd:~\$ $"
VGA_USER_PROMPT = rf"(?m)^(?:{_ANSI_ESCAPE})*kerndduser@kerndd:.*\$ $"
ROOT_PROMPT = rf"(?m)^(?:{_ANSI_ESCAPE})*root@kerndd:.*# $"
SUDO_PASSWORD_PROMPT = r"(?:Password for kernddtest:|Password:)"


class Qemu:
    def __init__(self, args: list[str], log_path: Path, work: Path, qmp: bool = False,
                 no_reboot: bool = True, gtk_stdio: bool = False):
        self.work = work
        self.socket_path = work / "serial.sock"
        self.qmp_path = work / "qmp.sock"
        self.serial: socket.socket | None = None
        self.qmp_socket: socket.socket | None = None
        self.qmp_file = None
        self.text = ""
        self.pending_carriage_return = False
        self.redactions: list[str] = []
        self.log_pending = ""
        self.gtk_stdio = gtk_stdio
        self.serial_queue: queue.Queue[bytes | None] | None = None
        self.log = log_path.open("wb")
        if gtk_stdio:
            extra_args = ["-serial", "stdio", "-monitor", "none", "-display", "gtk"]
        else:
            extra_args = [
                "-chardev", f"socket,id=kernddserial,path={self.socket_path},server=on,wait=off",
                "-serial", "chardev:kernddserial", "-monitor", "none",
                "-display", "none",
            ]
        if no_reboot:
            extra_args.append("-no-reboot")
        if qmp:
            extra_args += ["-qmp", f"unix:{self.qmp_path},server=on,wait=off"]
        self.proc = subprocess.Popen(
            args + extra_args,
            stdin=subprocess.PIPE if gtk_stdio else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if gtk_stdio:
            self.serial_queue = queue.Queue()
            self.reader = threading.Thread(target=self._read_stdio, daemon=True)
            self.reader.start()
        else:
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                if self.proc.poll() is not None:
                    raise RuntimeError(f"QEMU exited during startup with status {self.proc.returncode}")
                try:
                    self.serial = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                    self.serial.settimeout(0.2)
                    self.serial.connect(str(self.socket_path))
                    break
                except (FileNotFoundError, ConnectionRefusedError, socket.timeout):
                    if self.serial:
                        self.serial.close()
                    self.serial = None
                    time.sleep(0.1)
            if self.serial is None:
                raise RuntimeError("QEMU serial socket did not become available")
        if qmp:
            self._connect_qmp()

    def _read_stdio(self):
        assert self.proc.stdout is not None and self.serial_queue is not None
        while True:
            try:
                data = os.read(self.proc.stdout.fileno(), 65536)
            except OSError:
                data = b""
            if not data:
                self.serial_queue.put(None)
                return
            self.serial_queue.put(data)

    def _connect_qmp(self):
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            try:
                self.qmp_socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.qmp_socket.settimeout(2)
                self.qmp_socket.connect(str(self.qmp_path))
                break
            except (FileNotFoundError, ConnectionRefusedError, socket.timeout):
                if self.qmp_socket:
                    self.qmp_socket.close()
                self.qmp_socket = None
                time.sleep(0.1)
        if self.qmp_socket is None:
            raise RuntimeError("QEMU QMP socket did not become available")
        self.qmp_file = self.qmp_socket.makefile("rwb", buffering=0)
        greeting = json.loads(self.qmp_file.readline())
        if "QMP" not in greeting:
            raise RuntimeError("QEMU did not send a QMP greeting")
        self._qmp_command("qmp_capabilities")

    def _qmp_command(self, execute: str, arguments: dict | None = None):
        if self.qmp_file is None:
            raise RuntimeError("QMP is not enabled for this QEMU instance")
        request = {"execute": execute, "id": "kerndd"}
        if arguments is not None:
            request["arguments"] = arguments
        self.qmp_file.write((json.dumps(request) + "\r\n").encode())
        while True:
            response = json.loads(self.qmp_file.readline())
            if response.get("id") == "kerndd":
                if "error" in response:
                    raise RuntimeError(f"QMP {execute} failed: {response['error']}")
                return response.get("return")

    def send_vga_text(self, value: str):
        for character in value:
            if character.isalpha():
                keys = [{"type": "qcode", "data": "shift"}, {"type": "qcode", "data": character.lower()}] if character.isupper() else [{"type": "qcode", "data": character}]
            elif character.isdigit():
                keys = [{"type": "qcode", "data": character}]
            else:
                key_names = {" ": "spc", "/": "slash", "-": "minus", ".": "dot"}
                if character == "_":
                    keys = [{"type": "qcode", "data": "shift"}, {"type": "qcode", "data": "minus"}]
                elif character == ">":
                    keys = [{"type": "qcode", "data": "shift"}, {"type": "qcode", "data": "dot"}]
                elif character in key_names:
                    keys = [{"type": "qcode", "data": key_names[character]}]
                else:
                    raise ValueError(f"VGA test cannot synthesize character {character!r}")
            self._qmp_command("send-key", {"keys": keys, "hold-time": 40})
            time.sleep(0.15)

    def send_vga_line(self, value: str):
        self.send_vga_text(value)
        time.sleep(0.2)
        self._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "ret"}], "hold-time": 40})

    def screenshot(self, path: Path):
        self._qmp_command("screendump", {"filename": str(path)})
        if not path.is_file() or path.stat().st_size < 1024 or path.read_bytes()[:2] != b"P6":
            raise RuntimeError("QEMU did not capture a visible VGA console")

    def close(self):
        if self.serial:
            self.serial.close()
        if self.qmp_file:
            self.qmp_file.close()
        if self.qmp_socket:
            self.qmp_socket.close()
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait()
        self._flush_log(self.log_pending)
        self.log_pending = ""
        self.log.close()

    def _flush_log(self, output: str):
        for secret in self.redactions:
            output = output.replace(secret, "<redacted>")
        if output:
            self.log.write(output.encode("utf-8", errors="replace"))
            self.log.flush()

    def read_once(self, timeout: float = 0.2) -> str:
        if self.proc.poll() is not None:
            raise RuntimeError(f"QEMU terminated prematurely with status {self.proc.returncode}")
        if self.gtk_stdio:
            assert self.serial_queue is not None
            try:
                data = self.serial_queue.get(timeout=timeout)
            except queue.Empty:
                return ""
            if data is None:
                raise RuntimeError("QEMU stdio serial stream closed")
        else:
            assert self.serial is not None
            self.serial.settimeout(timeout)
            try:
                data = self.serial.recv(65536)
            except socket.timeout:
                return ""
            if not data:
                raise RuntimeError("QEMU serial connection closed")
        decoded = data.decode("utf-8", errors="replace")
        self.log_pending += decoded
        delimiter = max(self.log_pending.rfind("\n"), self.log_pending.rfind("\r"))
        if delimiter >= 0:
            self._flush_log(self.log_pending[: delimiter + 1])
            self.log_pending = self.log_pending[delimiter + 1 :]
        if self.pending_carriage_return:
            decoded = "\r" + decoded
            self.pending_carriage_return = False
        if decoded.endswith("\r"):
            decoded = decoded[:-1]
            self.pending_carriage_return = True
        self.text += decoded.replace("\r\n", "\n").replace("\r", "\n")
        return decoded

    def wait_for(self, pattern: str, timeout: int = TIMEOUT, start: int = 0) -> str:
        expression = re.compile(pattern, re.MULTILINE)
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if re.search(r"grub_relocator_alloc_chunk_align:.*out of memory", self.text, re.I):
                raise RuntimeError("GRUB ran out of memory while loading the kernel")
            match = expression.search(self.text, start)
            if match:
                return match.group(0)
            self.read_once(0.25)
        raise TimeoutError(f"timed out waiting for serial output matching {pattern!r}")

    def send_line(self, line: str, sensitive: bool = False):
        if sensitive and line:
            self.redactions.append(line)
        data = (line + "\n").encode()
        if self.gtk_stdio:
            assert self.proc.stdin is not None
            self.proc.stdin.write(data.replace(b"\n", b"\r"))
            self.proc.stdin.flush()
        else:
            assert self.serial is not None
            self.serial.sendall(data)

    def send_serial_bytes(self, value: bytes):
        if self.gtk_stdio:
            assert self.proc.stdin is not None
            self.proc.stdin.write(value.replace(b"\n", b"\r"))
            self.proc.stdin.flush()
        else:
            assert self.serial is not None
            self.serial.sendall(value)

    def reboot_guest(self, timeout: int = 60):
        self.send_line(" sync; reboot")
        self._wait_for_guest_exit("reboot", timeout)

    def poweroff_guest(self, password: str, timeout: int = 60):
        self.send_line("sync; sudo -k /sbin/poweroff")
        prompt_start = len(self.text)
        self.wait_for(SUDO_PASSWORD_PROMPT, 30, start=prompt_start)
        self.send_line(password, sensitive=True)
        self._wait_for_guest_exit("poweroff", timeout)

    def _wait_for_guest_exit(self, action: str, timeout: int):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                if self.proc.returncode != 0:
                    raise RuntimeError(f"QEMU exited during guest {action} with status {self.proc.returncode}")
                return
            try:
                self.read_once(0.25)
            except RuntimeError as error:
                if self.proc.poll() is None:
                    try:
                        self.proc.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        raise error
                if self.proc.returncode == 0:
                    return
                if self.proc.returncode is not None:
                    raise RuntimeError(
                        f"QEMU exited during guest {action} with status {self.proc.returncode}"
                    ) from error
                raise error
        raise TimeoutError(f"guest {action} did not shut down QEMU within the timeout")

    def command(self, command: str, marker: str, timeout: int = 30):
        self.send_line(f"{command} && printf '\\n{marker}\\n'")
        self.wait_for(rf"^{re.escape(marker)}$", timeout)


def ovmf_files() -> tuple[Path, Path]:
    candidates = [Path("/usr/share/edk2/x64"), Path("/usr/share/OVMF"), Path("/usr/share/edk2-ovmf/x64")]
    code_names = ("OVMF_CODE.4m.fd", "OVMF_CODE.fd", "OVMF_CODE.secboot.fd")
    vars_names = ("OVMF_VARS.4m.fd", "OVMF_VARS.fd")
    for directory in candidates:
        for code_name in code_names:
            for vars_name in vars_names:
                code, variables = directory / code_name, directory / vars_name
                if code.is_file() and variables.is_file():
                    return code, variables
    raise FileNotFoundError("could not locate OVMF_CODE and OVMF_VARS firmware files")


def base_qemu(firmware: str, work: Path, memory: int = 512, vga: bool = False) -> list[str]:
    args = ["qemu-system-x86_64", "-machine", "q35", "-m", str(memory), "-boot", "order=d"]
    args += ["-vga", "std" if vga else "none"]
    if firmware == "uefi":
        code, variables = ovmf_files()
        vars_copy = work / "OVMF_VARS.fd"
        shutil.copyfile(variables, vars_copy)
        args += ["-drive", f"if=pflash,format=raw,readonly=on,file={code}",
                 "-drive", f"if=pflash,format=raw,file={vars_copy}"]
    return args


class GuestOnlyRepositoryHandler(SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.client_address[0] != "127.0.0.1":
            self.send_error(403, f"loopback test clients only: {self.client_address[0]}")
            return
        super().do_GET()

    def log_message(self, _format, *_args):
        return


def make_update_server(work: Path, signing_key: Path):
    repo_root = work / "https-repository"
    source_root = work / "update-payload"
    (source_root / "etc").mkdir(parents=True)
    (source_root / "usr/bin").mkdir(parents=True)
    (source_root / "boot").mkdir(parents=True)
    os_release = (DISTRO / "rootfs/etc/os-release").read_text(encoding="ascii")
    os_release = os_release.replace("@RELEASE@", TEST_UPDATE_RELEASE)
    (source_root / "etc/os-release").write_text(os_release, encoding="ascii")
    probe = source_root / "usr/bin/krn-update-probe"
    probe.write_text("v2-update-payload-ok\n", encoding="ascii")
    probe.chmod(0o4755)
    shutil.copyfile(ROOT / "distro/build/kernel/arch/x86/boot/bzImage", source_root / "boot/vmlinuz-6.18.64")
    valid = repo_root / "valid"
    subprocess.run([
        sys.executable, str(DISTRO / "scripts/repository.py"), "--root", str(source_root),
        "--release", TEST_UPDATE_RELEASE, "--kernel", KERNEL_VERSION,
        "--private-key", str(signing_key), "--output", str(valid),
    ], check=True, capture_output=True, text=True)

    for name in ("bad-signature", "bad-artifact", "wrong-architecture", "insufficient-space", "downgrade"):
        shutil.copytree(valid, repo_root / name)
    bad_signature = repo_root / "bad-signature/metadata.sig"
    signature = bytearray(bad_signature.read_bytes())
    signature[0] ^= 0x01
    bad_signature.write_bytes(signature)
    artifact = repo_root / "bad-artifact/kerndd-system-x86_64.tar.gz"
    damaged = bytearray(artifact.read_bytes())
    damaged[-1] ^= 0x01
    artifact.write_bytes(damaged)

    def resign(repository: Path, edits):
        metadata = (repository / "metadata").read_text(encoding="ascii")
        for old, new in edits:
            if old not in metadata:
                raise RuntimeError(f"repository fixture is missing expected metadata line: {old}")
            metadata = metadata.replace(old, new, 1)
        (repository / "metadata").write_text(metadata, encoding="ascii")
        subprocess.run(["openssl", "pkeyutl", "-sign", "-rawin", "-inkey", str(signing_key),
                        "-in", str(repository / "metadata"), "-out", str(repository / "metadata.sig")], check=True)

    valid_metadata = (valid / "metadata").read_text(encoding="ascii")
    artifact_sha = re.search(r"(?m)^sha256=(\w+)$", valid_metadata).group(1)
    resign(repo_root / "wrong-architecture", [("architecture=x86_64", "architecture=i686"),
        (f"package=system,{TEST_UPDATE_RELEASE},x86_64,", f"package=system,{TEST_UPDATE_RELEASE},i686,")])
    huge = "9000000000000000000"
    size = re.search(r"(?m)^size=(\d+)$", valid_metadata).group(1)
    resign(repo_root / "insufficient-space", [(f"size={size}", f"size={huge}"),
        (f"package=system,{TEST_UPDATE_RELEASE},x86_64,{size},{artifact_sha}",
         f"package=system,{TEST_UPDATE_RELEASE},x86_64,{huge},{artifact_sha}")])
    resign(repo_root / "downgrade", [(f"release={TEST_UPDATE_RELEASE}", "release=1"),
        (f"package=system,{TEST_UPDATE_RELEASE},", "package=system,1,")])

    certificate = work / "qemu-update-ca.pem"
    private_cert = work / "qemu-update-tls.key"
    subprocess.run([
        "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
        "-subj", "/CN=kerndd-qemu-update", "-addext", "subjectAltName=IP:10.0.2.2",
        "-addext", "basicConstraints=critical,CA:TRUE", "-keyout", str(private_cert),
        "-out", str(certificate),
    ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    handler = partial(GuestOnlyRepositoryHandler, directory=str(repo_root))
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.daemon_threads = True
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(certificate), str(private_cert))
    server.socket = context.wrap_socket(server.socket, server_side=True)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, thread, server.server_address[1], certificate


def qemu_signed_update_test(qemu: Qemu, work: Path, signing_key: Path, password: str):
    server, thread, port, certificate = make_update_server(work, signing_key)
    ca_file = "/etc/ssl/certs/ca-certificates.crt"
    ca_backup = "/tmp/kerndd-test-ca-certificates.crt"
    try:
        # Set the disposable guest clock from the host before validating this
        # short-lived test certificate; QEMU RTC values can start out stale.
        guest_time = time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime())
        qemu.command(f"date -u -s '{guest_time}'", f"{MARKER_PREFIX}_UPDATE_TEST_TIME_OK")
        certificate_lines = certificate.read_text(encoding="ascii").splitlines()
        qemu.command(
            f"cp {ca_file} {ca_backup} && test -s {ca_backup}",
            f"{MARKER_PREFIX}_UPDATE_TEST_CA_BACKUP",
        )
        for index, line in enumerate(certificate_lines):
            marker = f"{MARKER_PREFIX}_UPDATE_TEST_CA_LINE_{index}"
            qemu.command(
                f"printf '%s\\n' '{line}' >> {ca_file}", marker
            )
        qemu.command("test -s " + ca_file, f"{MARKER_PREFIX}_UPDATE_TEST_CA_OK")

        def repo_url(name):
            return f"https://10.0.2.2:{port}/{name}"

        def configure(name):
            qemu.command(f"printf '%s\\n' 'repository={repo_url(name)}' > /etc/kerndd/repository.conf",
                         f"{MARKER_PREFIX}_UPDATE_REPO_{name.upper().replace('-', '_')}")

        for name, expected in (
            ("bad-signature", "repository metadata signature is invalid"),
            ("wrong-architecture", "update architecture does not match x86_64"),
            ("insufficient-space", "insufficient free space for staging and recovery data"),
        ):
            configure(name)
            qemu.command(
                f"if krn upgrade > /tmp/krn-error.log 2>&1; then exit 1; "
                f"else cat /tmp/krn-error.log; grep -Fq '{expected}' /tmp/krn-error.log; fi",
                f"{MARKER_PREFIX}_UPDATE_REJECT_{name.upper().replace('-', '_')}",
                60,
            )

        configure("bad-artifact")
        qemu.send_line("krn upgrade")
        qemu.wait_for(r"Apply update\? Type 'upgrade' to continue: ", 60)
        qemu.send_line("upgrade")
        qemu.wait_for(r"update artifact size or SHA-256 does not match signed metadata", 60)
        qemu.wait_for(ROOT_PROMPT, 60)
        qemu.command("true", f"{MARKER_PREFIX}_UPDATE_REJECT_BAD_ARTIFACT")

        configure("valid")
        qemu.command(
            "sha256sum /etc/shadow /home/kernddtest/.ssh/authorized_keys /etc/ssh/ssh_host_ed25519_key > /tmp/krn-preserve.before && "
            "sha256sum /boot/vmlinuz-6.18.64 > /tmp/krn-kernel.before",
                     f"{MARKER_PREFIX}_UPDATE_PRESERVE_BASELINE")
        qemu.send_line("krn upgrade")
        qemu.wait_for(r"Apply update\? Type 'upgrade' to continue:", 60)
        qemu.send_line("upgrade")
        outcome = qemu.wait_for(
            r"(?:Update files were applied\. Reboot to use the updated kernel and userspace\.|krn: could not commit update: )",
            180,
        )
        if outcome.startswith("krn:"):
            qemu.wait_for(ROOT_PROMPT, 60)
            qemu.command(
                "ls -la /var/lib/krn; find /var/lib/krn -maxdepth 3 -type f -print; "
                "find /usr/share/kerndd /usr/bin /boot -maxdepth 2 -type f -name '*probe*' -o -name 'vmlinuz*'",
                f"{MARKER_PREFIX}_UPDATE_COMMIT_DIAGNOSTICS",
            )
            raise RuntimeError("signed update failed during journal commit; inspect the guest log")
        qemu.wait_for(ROOT_PROMPT, 60)
        qemu.command(
            f"krn version | grep 'kerndd v{TEST_UPDATE_RELEASE}' && "
            "test \"$(cat /usr/bin/krn-update-probe)\" = v2-update-payload-ok && "
            "ls -ld /usr/bin/krn-update-probe | grep -q '^-rwsr-xr-x' && "
            f"grep -q 'VERSION_ID={TEST_UPDATE_RELEASE}' /etc/os-release && "
            "test -s /home/kernddtest/.v1-persistence && "
            "test -s /etc/ssh/ssh_host_ed25519_key && "
            "test -e /etc/kerndd/repository.conf && "
            "test \"$(sha256sum /etc/shadow /home/kernddtest/.ssh/authorized_keys /etc/ssh/ssh_host_ed25519_key)\" = \"$(cat /tmp/krn-preserve.before)\" && "
            "test -s /boot/vmlinuz-6.18.64 && "
            "test \"$(sha256sum /boot/vmlinuz-6.18.64)\" = \"$(cat /tmp/krn-kernel.before)\" && "
            "grep -Fq 'linux /boot/vmlinuz-6.18.64' /boot/grub/grub.cfg && "
            "grep -Fq \"menuentry 'kerndd recovery mode'\" /boot/grub/grub.cfg",
            f"{MARKER_PREFIX}_UPDATE_APPLIED_PRESERVED",
            60,
        )
        configure("downgrade")
        qemu.command(f"krn upgrade | grep -F 'Installed release {TEST_UPDATE_RELEASE} is current'",
                     f"{MARKER_PREFIX}_UPDATE_DOWNGRADE_REJECTED", 60)

        # Emulate a power loss after replacing a file but before the transaction commit.
        qemu.command(
            "mkdir -p /var/lib/krn/rollback/usr/bin && "
            "printf 'v2-update-payload-ok\\n' > /var/lib/krn/rollback/usr/bin/krn-update-probe && "
            "chmod 4751 /var/lib/krn/rollback/usr/bin/krn-update-probe && "
            "printf 'partial\\n' > /usr/bin/krn-update-probe && "
            "printf 'B\\tusr/bin/krn-update-probe\\n' > /var/lib/krn/transaction && "
            "printf '%s\\n' 'repository=" + repo_url("valid") + "' > /etc/kerndd/repository.conf && "
            "krn upgrade | grep -F 'Recovered and rolled back an interrupted update' && "
            "test \"$(cat /usr/bin/krn-update-probe)\" = v2-update-payload-ok && "
            "ls -ld /usr/bin/krn-update-probe | grep -q '^-rwsr-x--x'",
            f"{MARKER_PREFIX}_UPDATE_RECOVERY_OK",
            60,
        )
    finally:
        try:
            qemu.command(
                f"cp {ca_backup} {ca_file} && rm -f {ca_backup}",
                f"{MARKER_PREFIX}_UPDATE_TEST_CA_RESTORED",
            )
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)


def exercise_live(qemu: Qemu, mode: str):
    welcome_start = len(qemu.text)
    if mode == "rescue":
        qemu.wait_for(r"Rescue root console; networking is disabled\.")
        if re.search(r"udhcpc: lease of ", qemu.text):
            raise RuntimeError("rescue environment unexpectedly acquired a DHCP lease")
    else:
        qemu.wait_for(r"Welcome to kerndd live!")
        qemu.wait_for(r"Website: https://blvcksyxx\.xyz")
    qemu.wait_for(ROOT_PROMPT, start=welcome_start)
    if mode == "live":
        welcome = (DISTRO / "live/kerndd-live-release").read_text(encoding="utf-8")
        visible_text = re.sub(_ANSI_ESCAPE, "", qemu.text).replace("\r\n", "\n").replace("\r", "\n")
        if welcome not in visible_text or visible_text.count("Welcome to kerndd live!") != 1:
            raise RuntimeError(
                "Live login welcome mismatch: "
                f"exact={welcome in visible_text}, "
                f"count={visible_text.count('Welcome to kerndd live!')}, "
                f"tail={visible_text[-500:]!r}"
            )
        if "Welcome to kerndd v1" in visible_text:
            raise RuntimeError("installed-system welcome was shown in Live mode")
        qemu.command(
            "krn version | grep -F 'kerndd v1 (Linux 6.18.64)'",
            f"{MARKER_PREFIX}_LIVE_KRN_VERSION_OK",
        )
        qemu.command(
            "krn help | grep -F 'install  Launch the synchronized offline installer' && "
            "krn help | grep -F 'version  Show Live distribution and kernel versions'",
            f"{MARKER_PREFIX}_LIVE_KRN_HELP_OK",
        )
        qemu.command(
            "stty -a | grep -q -- '-ixon' && stty -a | grep -q -- '-ixoff'",
            f"{MARKER_PREFIX}_LIVE_SERIAL_FLOW_CONTROL_OK",
        )
        qemu.command(
            "mount | grep -q 'devpts on /dev/pts' && test -c /dev/ptmx && "
            "test -c /dev/pts/ptmx",
            f"{MARKER_PREFIX}_LIVE_PTY_READY",
        )
    expected_mode = "rescue" if mode == "rescue" else "live"
    qemu.command(
        f"grep -qw 'kerndd.mode={expected_mode}' /proc/cmdline && "
        "test -t 0 && test -t 1 && "
        f"printf 'BOOT_MODE_{expected_mode.upper()}_OK\\n'",
        f"{MARKER_PREFIX}_MODE_OK",
    )
    qemu.command(
        f"uname -r; test \"$(uname -r)\" = {KERNEL_VERSION}",
        f"{MARKER_PREFIX}_KERNEL_OK",
    )
    if not re.search(rf"(?m)^{re.escape(KERNEL_VERSION)}$", qemu.text):
        raise RuntimeError("expected kernel release was not printed by uname")
    qemu.command(
        "cat /proc/1/comm; test \"$(cat /proc/1/comm)\" = init; "
        "test \"$(readlink /proc/1/exe)\" = /bin/busybox",
        f"{MARKER_PREFIX}_PID1_OK",
    )
    qemu.command("printf 'shell-runtime-ok\\n'", f"{MARKER_PREFIX}_SHELL_OK")
    if "shell-runtime-ok" not in qemu.text:
        raise RuntimeError("running shell did not produce its response")
    start = len(qemu.text)
    qemu.send_line("printf 'ASH_HISTORY_RUNTIME_OK\\n'")
    qemu.wait_for(r"(?m)^ASH_HISTORY_RUNTIME_OK$", start=start)
    first_output = len(qemu.text)
    qemu.send_serial_bytes(b"\x1b[A\r")
    qemu.wait_for(r"(?m)^ASH_HISTORY_RUNTIME_OK$", start=first_output)
    if len(re.findall(r"(?m)^ASH_HISTORY_RUNTIME_OK$", qemu.text)) < 2:
        raise RuntimeError("ash arrow-key history did not execute the previous command")
    qemu.command(
        "printf 'TAB_COMPLETION_RUNTIME_OK\\n' > /tmp/kerndd-tab-completion-file",
        f"{MARKER_PREFIX}_TAB_FILE_OK",
    )
    qemu.send_serial_bytes(b"cat /tmp/kerndd-tab-completion-\t\r")
    qemu.wait_for(r"(?m)^TAB_COMPLETION_RUNTIME_OK$", 30, start=len(qemu.text))
    paste_start = len(qemu.text)
    qemu.send_serial_bytes(
        b"printf '%s\\n' PASTE_FIRST_RUNTIME_OK > /tmp/kerndd-serial-paste\n"
        b"printf '%s\\n' PASTE_SECOND_RUNTIME_OK >> /tmp/kerndd-serial-paste\n"
        b"printf '%s\\n' PASTE_THIRD_RUNTIME_OK >> /tmp/kerndd-serial-paste\n"
        b"test \"$(cat /tmp/kerndd-serial-paste)\" = \"$(printf '%s\\n' PASTE_FIRST_RUNTIME_OK PASTE_SECOND_RUNTIME_OK PASTE_THIRD_RUNTIME_OK)\" && "
        b"cat /tmp/kerndd-serial-paste && printf '\\nKERNDDAUTO_LIVE_SERIAL_MULTILINE_PASTE_OK\\n'\n"
    )
    qemu.wait_for(r"(?m)^PASTE_FIRST_RUNTIME_OK$", 30, start=paste_start)
    qemu.wait_for(r"(?m)^PASTE_SECOND_RUNTIME_OK$", 30, start=paste_start)
    qemu.wait_for(r"(?m)^PASTE_THIRD_RUNTIME_OK$", 30, start=paste_start)
    qemu.wait_for(r"(?m)^KERNDDAUTO_LIVE_SERIAL_MULTILINE_PASTE_OK$", 30, start=paste_start)


def select_grub_entry(qemu: Qemu, title: str, down: int, vga: bool = False, wait_title: bool = True):
    if wait_title:
        qemu.wait_for(re.escape(title), 30)
    else:
        time.sleep(3)
    if vga:
        for _ in range(down):
            qemu._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "down"}], "hold-time": 70})
        qemu._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "ret"}], "hold-time": 70})
    else:
        assert qemu.serial is not None
        qemu.serial.sendall((b"\x1b[B" * down) + b"\r")


def history_navigation_test(qemu: Qemu, expected_line: str, up_steps: int = 2):
    assert qemu.serial is not None
    start = len(qemu.text)
    for key in ([b"\x1b[A"] * up_steps) + [b"\x1b[B"]:
        qemu.serial.sendall(key)
        time.sleep(0.25)
    qemu.serial.sendall(b"\r")
    qemu.wait_for(rf"(?m)^{re.escape(expected_line)}$", 30, start=start)


def run_live(firmware: str, mode: str, memory: int):
    OUT.mkdir(parents=True, exist_ok=True)
    TEST_TMP_ROOT.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=f"{mode}-{firmware}-", dir=TEST_TMP_ROOT))
    log_path = OUT / f"qemu-{mode}-{firmware}-{memory}m.log"
    try:
        args = base_qemu(firmware, work, memory)
        args += ["-cdrom", str(ISO)]
        if mode == "rescue":
            qemu = Qemu(args + ["-nic", "none"], log_path, work)
            try:
                select_grub_entry(qemu, f"kerndd v{RELEASE} Rescue", 2)
                exercise_live(qemu, mode)
            finally:
                qemu.close()
            print(f"PASS: {mode} {firmware}; log: {log_path}")
            return
        if mode == "network":
            args += ["-nic", "user,model=e1000"]
        else:
            args += ["-nic", "none"]
        if mode == "storage":
            disk = work / "sata.raw"
            with disk.open("wb") as stream:
                stream.truncate(128 * 1024 * 1024)
            args += ["-device", "ich9-ahci,id=ahci", "-drive", f"file={disk},format=raw,if=none,id=satadisk",
                     "-device", "ide-hd,drive=satadisk,bus=ahci.0"]
        qemu = Qemu(args, log_path, work)
        try:
            select_grub_entry(qemu, f"kerndd v{RELEASE} Live", 0)
            exercise_live(qemu, mode)
            if mode == "network":
                dhcp_start = len(qemu.text)
                qemu.send_line(
                    "attempt=0; interface=; while [ \"$attempt\" -lt 45 ]; do "
                    "for netdev in /sys/class/net/*; do "
                    "[ -r \"$netdev/type\" ] && [ \"$(cat \"$netdev/type\")\" = 1 ] || continue; "
                    "name=${netdev##*/}; [ \"$name\" = lo ] && continue; "
                    "if ip -o -4 addr show dev \"$name\" | grep -q ' inet ' && "
                    "ip route show default dev \"$name\" | grep -q '^default' && "
                    "grep -Eq '^nameserver [0-9.]+' /etc/resolv.conf; then interface=$name; break; fi; "
                    "done; [ -n \"$interface\" ] && break; "
                    "sleep 1; attempt=$((attempt + 1)); done; "
                    "if [ -n \"$interface\" ]; then ip -o -4 addr show dev \"$interface\"; "
                    "ip -o link show dev \"$interface\"; ip route show default dev \"$interface\"; "
                    "cat /etc/resolv.conf; printf '\\nKERNDDAUTO_DHCP_OK\\n'; "
                    "else ip -o link show; ip -o -4 addr show; ip route show; cat /etc/resolv.conf; "
                    "printf '\\nKERNDDAUTO_DHCP_FAILED\\n'; fi"
                )
                qemu.wait_for(
                    rf"(?m)^KERNDDAUTO_DHCP_(?:OK|FAILED)$",
                    60,
                    start=dhcp_start,
                )
                if re.search(r"(?m)^KERNDDAUTO_DHCP_FAILED$", qemu.text[dhcp_start:]):
                    raise RuntimeError("automatic QEMU DHCP setup did not reach address, route, and DNS state")
                if not re.search(r"(?m)^\s*\d+: .*inet [0-9.]+/", qemu.text):
                    raise RuntimeError("QEMU DHCP address was not visible in ip addr output")
                if not re.search(r"(?m)^default via [0-9.]+ dev \S+", qemu.text):
                    raise RuntimeError("QEMU DHCP default route was not visible in ip route output")
            if mode == "storage":
                qemu.command("test -b /dev/sda && test -e /sys/block/sda", f"{MARKER_PREFIX}_AHCI_OK")
                qemu.command("mke2fs -F -t ext4 /dev/sda && e2fsck -fn /dev/sda", f"{MARKER_PREFIX}_EXT4_OK", 60)
                qemu.command("mount -t ext4 /dev/sda /mnt && echo storage-ok > /mnt/result && umount /mnt", f"{MARKER_PREFIX}_MOUNT_OK", 60)
        finally:
            qemu.close()
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"PASS: {mode} {firmware}; log: {log_path}")


def install_and_boot(firmware: str, memory: int):
    OUT.mkdir(parents=True, exist_ok=True)
    TEST_TMP_ROOT.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=f"install-{firmware}-", dir=TEST_TMP_ROOT))
    disk = work / "install.raw"
    with disk.open("wb") as stream:
        stream.truncate(2 * 1024 * 1024 * 1024)
    root_password = secrets.token_urlsafe(18)
    user_password = secrets.token_urlsafe(18)
    ssh_host_port = None
    ssh_host_fingerprint = None
    ssh_key = work / "ssh-test-key"
    ssh_public_key = work / "ssh-test-key.pub"
    if firmware == "bios" and memory == 512:
        subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(ssh_key)], check=True)
        with socket.socket() as port_socket:
            port_socket.bind(("127.0.0.1", 0))
            ssh_host_port = port_socket.getsockname()[1]
    install_log = OUT / f"qemu-install-{firmware}-{memory}m.log"
    boot_log = OUT / f"qemu-installed-{firmware}-{memory}m.log"
    try:
        args = base_qemu(firmware, work, 512)
        args += ["-cdrom", str(ISO), "-drive", f"file={disk},format=raw,if=virtio", "-nic", "user,model=e1000"]
        qemu = Qemu(args, install_log, work)
        try:
            select_grub_entry(qemu, f"Install kerndd v{RELEASE}", 1)
            qemu.wait_for(rf"kerndd {re.escape(RELEASE)} installer")
            qemu.send_line("")
            qemu.wait_for(r"Select installation disk")
            qemu.send_line("")
            for label, answer in (
                ("Hostname", "kerndd-test"),
                ("Primary username", "kernddtest"),
                ("Timezone", "UTC"),
                ("Keyboard layout", "us"),
                ("Root password", root_password),
                ("Confirm root password", root_password),
                ("User password", user_password),
                ("Confirm user password", user_password),
            ):
                qemu.wait_for(re.escape(label))
                qemu.send_line(answer, sensitive="password" in label.lower())
            qemu.wait_for(r"Network configuration", 20)
            qemu.send_line("")
            qemu.wait_for(r"Erase disk and install")
            # The bundled vt100 terminfo enters application cursor mode; its
            # down-arrow sequence is ESC O B.
            qemu.serial.sendall(b"\x1bOB\n")
            qemu.wait_for(r"Type ERASE /dev/vda")
            qemu.send_line("ERASE /dev/vda")
            qemu.wait_for(r"Installation complete", 300)
            qemu.send_line("")
            qemu.wait_for(ROOT_PROMPT, 30)
        finally:
            qemu.close()

        nic = "user,model=e1000"
        if ssh_host_port is not None:
            nic += f",hostfwd=tcp:127.0.0.1:{ssh_host_port}-:22"
        args = ["qemu-system-x86_64", "-machine", "q35", "-m", str(memory), "-boot", "order=c",
                "-vga", "none",
                "-drive", f"file={disk},format=raw,if=virtio", "-nic", nic]
        if firmware == "uefi":
            code, _ = ovmf_files()
            vars_path = work / "OVMF_VARS.fd"
            # Preserve firmware variables written during the ISO boot/install phase.
            if not vars_path.exists():
                _, variables = ovmf_files()
                shutil.copyfile(variables, vars_path)
            args += ["-drive", f"if=pflash,format=raw,readonly=on,file={code}",
                     "-drive", f"if=pflash,format=raw,file={vars_path}"]
        qemu = Qemu(args, boot_log, work)
        try:
            select_grub_entry(qemu, f"kerndd v{RELEASE}", 0)
            qemu.wait_for(r"kerndd(?:-test)? login:", 180)
            login_prompt_end = len(qemu.text)
            qemu.send_line("kernddtest")
            qemu.wait_for(r"Password:", start=login_prompt_end)
            response_start = len(qemu.text)
            qemu.send_line("not-the-test-password")
            qemu.wait_for(r"Login incorrect", 30, start=response_start)
            qemu.wait_for(r"kerndd(?:-test)? login:", 30, start=response_start)
            response_start = len(qemu.text)
            qemu.send_line("kernddtest")
            qemu.wait_for(r"Password:", start=response_start)
            response_start = len(qemu.text)
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(BASH_PROMPT, 60, start=response_start)
            login_output = re.sub(_ANSI_ESCAPE, "", qemu.text[response_start:])
            if login_output.count("Welcome to kerndd v1") != 1:
                raise RuntimeError("interactive Bash login did not show exactly one v1 welcome")
            if login_output.count("Developer: blvcksyxx") != 1:
                raise RuntimeError("interactive Bash login omitted the developer information or duplicated the welcome")
            if "https://blvcksyxx.xyz" not in login_output or "https://github.com/blvcksyxx/kerndd" not in login_output:
                raise RuntimeError("interactive Bash login omitted the project links")
            if login_output.count("-ooooooo:                   .ooooooo-") != 1:
                raise RuntimeError("interactive login did not render the existing kerndd ASCII logo exactly once")
            qemu.command(
                "grep -Fx 'PRETTY_NAME=\"kerndd v1\"' /etc/os-release && "
                "grep -Fx 'VERSION_ID=1' /etc/os-release && "
                "test -s /etc/kerndd-release && test \"$(tty)\" = /dev/ttyS0",
                f"{MARKER_PREFIX}_V1_IDENTITY_AND_TTY_OK",
            )
            child_start = len(qemu.text)
            qemu.send_line(
                "KERNDD_NO_FASTFETCH=1 bash -l -i -c "
                "'echo FASTFETCH_OPTOUT_CHILD_READY; exec bash -i'"
            )
            qemu.wait_for(r"(?m)^FASTFETCH_OPTOUT_CHILD_READY$", 30, start=child_start)
            qemu.wait_for(BASH_PROMPT, 30, start=child_start)
            child_output = qemu.text[child_start:]
            if "Welcome to kerndd v1" in child_output:
                raise RuntimeError("KERNDD_NO_FASTFETCH=1 did not suppress the interactive login display")
            qemu.send_line("exit")
            qemu.wait_for(BASH_PROMPT, 30, start=child_start)
            qemu.command("id -u; test \"$(id -u)\" = 1000", f"{MARKER_PREFIX}_USER_AUTH_OK", 60)
            qemu.command(
                f"krn version | grep 'kerndd v{RELEASE}' && krn help | grep 'signed system update'",
                f"{MARKER_PREFIX}_KRN_CLI_OK",
            )
            qemu.command(
                "if krn install; then exit 1; else printf 'installed systems cannot run krn install\\n'; fi",
                f"{MARKER_PREFIX}_KRN_INSTALL_REJECTED",
            )
            if "installation is available only from the Live environment" not in qemu.text:
                raise RuntimeError("installed krn install did not explain that installation is Live-only")
            qemu.command(
                "fastfetch --pipe false > /tmp/fastfetch-v1.txt && "
                "grep -q 'kerndd' /tmp/fastfetch-v1.txt && grep -q 'Kernel' /tmp/fastfetch-v1.txt && "
                "grep -q 'CPU' /tmp/fastfetch-v1.txt && grep -q 'Memory' /tmp/fastfetch-v1.txt && "
                "grep -q 'Architecture' /tmp/fastfetch-v1.txt",
                f"{MARKER_PREFIX}_FASTFETCH_OK",
            )
            qemu.command(
                "test \"$(bash -c 'printf noninteractive-shell-ok')\" = noninteractive-shell-ok",
                f"{MARKER_PREFIX}_NONINTERACTIVE_BASH_QUIET_OK",
            )
            qemu.command("cd /etc && pwd", f"{MARKER_PREFIX}_DYNAMIC_PROMPT_DIRECTORY")
            qemu.wait_for(BASH_ETC_PROMPT, 30)
            qemu.command("cd /home/kernddtest && pwd", f"{MARKER_PREFIX}_DYNAMIC_PROMPT_HOME")
            qemu.wait_for(BASH_HOME_PROMPT, 30)
            qemu.command("mount | grep ' on / type ext4 (rw'", f"{MARKER_PREFIX}_ROOT_RW_OK")
            qemu.command(
                "touch /home/kernddtest/.v1-write && "
                "printf 'changed\\n' > /home/kernddtest/.v1-write && "
                "test \"$(cat /home/kernddtest/.v1-write)\" = changed && "
                "rm /home/kernddtest/.v1-write",
                f"{MARKER_PREFIX}_HOME_WRITE_OK",
            )
            qemu.command(
                "printf 'persisted\\n' > /home/kernddtest/.v1-persistence && sync",
                f"{MARKER_PREFIX}_PERSISTENCE_SEEDED",
            )
            qemu.command(
                "net_interface=$(for netdev in /sys/class/net/*; do "
                "[ -r \"$netdev/type\" ] && [ \"$(cat \"$netdev/type\")\" = 1 ] || continue; "
                "name=${netdev##*/}; [ \"$name\" = lo ] && continue; "
                "if ip -o -4 addr show dev \"$name\" | grep -q ' inet '; then printf '%s' \"$name\"; break; fi; "
                "done) && test -n \"$net_interface\" && "
                "ip -o link show dev \"$net_interface\" | grep -q '<[^>]*UP' && "
                "ip -o -4 addr show dev \"$net_interface\" | grep -q ' inet ' && "
                "ip route show default dev \"$net_interface\" | grep '^default' && "
                "test -s /etc/resolv.conf && grep -Eq '^nameserver [0-9.]+' /etc/resolv.conf && "
                "cat /etc/resolv.conf",
                f"{MARKER_PREFIX}_DHCP_CONFIG_OK",
                60,
            )
            if not re.search(r"(?m)^nameserver [0-9.]+$", qemu.text):
                raise RuntimeError("installed DHCP did not provide a DNS server")
            renew_start = len(qemu.text)
            qemu.send_line(
                "dhcp_pidfile=/run/udhcpc-$net_interface.pid; dhcp_pid=$(cat \"$dhcp_pidfile\") && "
                "sudo -k /bin/sh -c 'kill -USR1 \"$1\"' sh \"$dhcp_pid\" && sleep 3 && "
                "test -s /etc/resolv.conf && ip route show default dev \"$net_interface\" | grep '^default' && "
                f"printf '\\n{MARKER_PREFIX}_DHCP_RENEW_OK\\n'"
            )
            qemu.wait_for(SUDO_PASSWORD_PROMPT, 30, start=renew_start)
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(rf"(?m)^{MARKER_PREFIX}_DHCP_RENEW_OK$", 30, start=renew_start)
            reconnect_start = len(qemu.text)
            qemu.send_line(
                "old_dhcp_pid=$(cat \"$dhcp_pidfile\") && "
                "sudo -k /bin/sh -c 'kill -TERM \"$1\"' sh \"$old_dhcp_pid\""
            )
            qemu.wait_for(SUDO_PASSWORD_PROMPT, 30, start=reconnect_start)
            qemu.send_line(user_password, sensitive=True)
            reconnect_prompt_start = len(qemu.text)
            qemu.wait_for(BASH_PROMPT, 30, start=reconnect_prompt_start)
            qemu.send_line(
                "attempt=0; while [ \"$attempt\" -lt 45 ]; do "
                "new_dhcp_pid=$(cat \"$dhcp_pidfile\" 2>/dev/null || :); "
                "if [ -n \"$new_dhcp_pid\" ] && [ \"$new_dhcp_pid\" != \"$old_dhcp_pid\" ] && "
                "[ -r \"/proc/$new_dhcp_pid/cmdline\" ] && "
                "tr '\\000' ' ' < \"/proc/$new_dhcp_pid/cmdline\" | grep -q \"udhcpc -i $net_interface\" && "
                "ip -o -4 addr show dev \"$net_interface\" | grep -q ' inet ' && "
                "ip route show default dev \"$net_interface\" | grep -q '^default' && "
                "grep -Eq '^nameserver [0-9.]+' /etc/resolv.conf; then "
                f"printf '\\n{MARKER_PREFIX}_DHCP_CLIENT_RECOVERED\\n'; break; fi; "
                "sleep 1; attempt=$((attempt + 1)); done; "
                f"if [ \"$attempt\" -ge 45 ]; then "
                "printf 'old_pid=%s current_pid=%s service_pid=%s\\n' \"$old_dhcp_pid\" "
                "\"$(cat \"$dhcp_pidfile\" 2>/dev/null || : )\" \"$(cat /run/kerndd-network.pid 2>/dev/null || : )\"; "
                "cat /run/kerndd-network.pid 2>/dev/null || :; ps; ip -o link show dev \"$net_interface\"; "
                "ip -o -4 addr show dev \"$net_interface\"; ip route show; cat /etc/resolv.conf; "
                f"printf '\\n{MARKER_PREFIX}_DHCP_CLIENT_RECOVERY_FAILED\\n'; fi"
            )
            qemu.wait_for(
                rf"(?m)^{MARKER_PREFIX}_DHCP_CLIENT_(?:RECOVERED|RECOVERY_FAILED)$",
                55,
                start=reconnect_start,
            )
            if re.search(rf"(?m)^{MARKER_PREFIX}_DHCP_CLIENT_RECOVERY_FAILED$", qemu.text[reconnect_start:]):
                raise AssertionError("DHCP client did not recover after termination")
            qemu.command(
                "df -h / && df -k / && du -skx /home/kernddtest && du -h /home/kernddtest && free -m && ls -lah /home/kernddtest && "
                "ip addr show && ip link show && ip route show && ifconfig -a && "
                "wget -q -O /tmp/busybox-wget.html http://example.com/ && test -s /tmp/busybox-wget.html && "
                "gateway=$(ip route show default dev \"$net_interface\" | awk 'NR == 1 {print $3}') && "
                "ping -c 1 -W 5 \"$gateway\" && hostname && ps && top -b -n 1 | head -n 8 && "
                "uptime && find /etc -maxdepth 1 -type f | head -n 3 && "
                "grep kerndd /etc/passwd && sed -n '1p' /etc/passwd && awk 'NR == 1' /etc/passwd && "
                "printf 'b\\na\\n' | sort | head -n 1 && tail -n 1 /etc/passwd && "
                "less --help >/dev/null && vi --help >/dev/null && nano --version >/dev/null && tar --help >/dev/null && "
                "gzip --help >/dev/null && gunzip --help >/dev/null && wget --help >/dev/null && "
                "sha256sum /etc/hostname && du -sk /boot/grub && find /boot/grub -type f | wc -l",
                f"{MARKER_PREFIX}_UTILITIES_OK",
                60,
            )
            qemu.command("free -m", f"{MARKER_PREFIX}_FREE_MIB_OK")
            memory_rows = re.findall(r"(?m)^Mem:\s+(\d+)\s+(\d+)\s+(\d+)", qemu.text)
            if not memory_rows or int(memory_rows[-1][0]) > memory:
                raise RuntimeError("free -m did not report RAM quantities in MiB")
            nano_start = len(qemu.text)
            qemu.send_line("TERM=vt100 nano /tmp/kerndd-nano-test")
            time.sleep(1)
            assert qemu.serial is not None
            qemu.serial.sendall(b"nano-v1-runtime-ok")
            qemu.serial.sendall(b"\x18")
            qemu.wait_for(r"Save modified buffer\?", 15, start=nano_start)
            qemu.serial.sendall(b"y")
            qemu.wait_for(r"Write to File", 15, start=nano_start)
            qemu.serial.sendall(b"\r")
            qemu.wait_for(BASH_PROMPT, 30, start=nano_start)
            qemu.command(
                "test \"$(cat /tmp/kerndd-nano-test)\" = nano-v1-runtime-ok",
                f"{MARKER_PREFIX}_NANO_RUNTIME_OK",
            )
            sudo_start = len(qemu.text)
            qemu.send_line("sudo -k; sudo id -u")
            qemu.wait_for(SUDO_PASSWORD_PROMPT, 30, start=sudo_start)
            qemu.send_line("incorrect-sudo-password", sensitive=True)
            sudo_retry_start = len(qemu.text)
            qemu.wait_for(r"Sorry, try again\.", 30, start=sudo_start)
            qemu.wait_for(SUDO_PASSWORD_PROMPT, 30, start=sudo_retry_start)
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(rf"(?m)^0$", 30)
            qemu.wait_for(BASH_PROMPT)
            qemu.command(
                "sudo -k; if sudo -n true; then exit 1; else printf 'sudo-password-required\\n'; fi",
                f"{MARKER_PREFIX}_SUDO_POLICY_OK",
            )
            qemu.command("grep ' / ext4 ' /proc/mounts", f"{MARKER_PREFIX}_ROOT_EXT4_OK")
            if ssh_host_port is not None:
                qemu.command("printf 'KERNDD_USER_BASH_HISTORY_ONE\\n'", f"{MARKER_PREFIX}_USER_BASH_HISTORY_ONE")
                qemu.command("printf 'KERNDD_USER_BASH_HISTORY_TWO\\n'", f"{MARKER_PREFIX}_USER_BASH_HISTORY_TWO")
                child_start = len(qemu.text)
                qemu.send_line("ash -l -i")
                qemu.wait_for(BASH_PROMPT, 30, start=child_start)
                qemu.command(
                    "test -z \"${BASH_VERSION:-}\" && printf 'KERNDD_USER_ASH_LOGIN_OK\\n'",
                    f"{MARKER_PREFIX}_USER_ASH_LOGIN_OK",
                )
                qemu.command("printf 'KERNDD_USER_ASH_HISTORY_ONE\\n'", f"{MARKER_PREFIX}_USER_ASH_HISTORY_ONE")
                qemu.command("printf 'KERNDD_USER_ASH_HISTORY_TWO\\n'", f"{MARKER_PREFIX}_USER_ASH_HISTORY_TWO")
                parent_prompt_start = len(qemu.text)
                qemu.send_line("exit")
                qemu.wait_for(BASH_PROMPT, 30, start=parent_prompt_start)
                qemu.command("sync", f"{MARKER_PREFIX}_USER_HISTORY_SYNC")
                qemu.command(
                    "printf 'KERNDD_USER_BASH_HISTORY_FINAL\\n'",
                    f"{MARKER_PREFIX}_USER_BASH_HISTORY_FINAL",
                )
            login_prompt_end = len(qemu.text)
            qemu.send_line(" exit")
            qemu.wait_for(r"kerndd(?:-test)? login:", 30, start=login_prompt_end)
            login_prompt_end = len(qemu.text)
            qemu.send_line("root")
            qemu.wait_for(r"Password:", start=login_prompt_end)
            response_start = len(qemu.text)
            qemu.send_line(root_password, sensitive=True)
            qemu.wait_for(ROOT_PROMPT, 60, start=response_start)
            qemu.command("id -u; test \"$(id -u)\" = 0", f"{MARKER_PREFIX}_ROOT_AUTH_OK", 60)
            if ssh_host_port is not None:
                child_start = len(qemu.text)
                qemu.send_line("bash -l -i")
                qemu.wait_for(ROOT_PROMPT, 30, start=child_start)
                qemu.command("printf 'KERNDD_ROOT_BASH_HISTORY_ONE\\n'", f"{MARKER_PREFIX}_ROOT_BASH_HISTORY_ONE")
                qemu.command("printf 'KERNDD_ROOT_BASH_HISTORY_TWO\\n'", f"{MARKER_PREFIX}_ROOT_BASH_HISTORY_TWO")
                parent_prompt_start = len(qemu.text)
                qemu.send_line("exit")
                qemu.wait_for(ROOT_PROMPT, 30, start=parent_prompt_start)
            qemu.command(
                "dmesg | head -n 3 && lsmod && modprobe --help >/dev/null && "
                "ping -c 1 -W 5 10.0.2.2 && "
                "blkid /dev/vda3 && fdisk -l /dev/vda && "
                "touch /tmp/kerndd-permission-test && chmod 600 /tmp/kerndd-permission-test && "
                "chown 1000:1000 /tmp/kerndd-permission-test && rm /tmp/kerndd-permission-test && "
                "mount -t tmpfs -o size=1m tmpfs /mnt && umount /mnt && "
                "passwd --help >/dev/null && su -s /bin/bash -c 'id -u' kernddtest && "
                "adduser -D -H kerndd-temporary && deluser kerndd-temporary",
                f"{MARKER_PREFIX}_ROOT_UTILITIES_OK",
                60,
            )
            qemu.command(f"uname -r; test \"$(uname -r)\" = {KERNEL_VERSION}", f"{MARKER_PREFIX}_INSTALLED_KERNEL_OK")
            if not re.search(rf"(?m)^{re.escape(KERNEL_VERSION)}$", qemu.text):
                raise RuntimeError("installed uname did not report Linux 6.18.64")
            if ssh_host_port is not None:
                qemu.command(
                    "if /etc/init.d/sshd status >/dev/null 2>&1; then exit 1; else printf 'sshd-disabled-by-default\\n'; fi && "
                    "test ! -e /etc/sshd.enabled",
                    f"{MARKER_PREFIX}_SSHD_DISABLED_OK",
                )
                qemu.command(
                    "mkdir -p /home/kernddtest/.ssh && chmod 700 /home/kernddtest/.ssh && "
                    f"printf '%s\\n' '{ssh_public_key.read_text().strip()}' > /home/kernddtest/.ssh/authorized_keys && "
                    "chown -R 1000:1000 /home/kernddtest/.ssh && chmod 600 /home/kernddtest/.ssh/authorized_keys",
                    f"{MARKER_PREFIX}_SSHD_KEY_INSTALLED",
                )
                qemu.command("/etc/init.d/sshd enable && test -e /etc/sshd.enabled && /etc/init.d/sshd disable && test ! -e /etc/sshd.enabled",
                             f"{MARKER_PREFIX}_SSHD_ENABLE_DISABLE_OK")
                qemu.command("/etc/init.d/sshd start", f"{MARKER_PREFIX}_SSHD_START_COMMAND_OK", 60)
                qemu.command("/etc/init.d/sshd status", f"{MARKER_PREFIX}_SSHD_STARTED")
                qemu.command("sha256sum /etc/ssh/ssh_host_ed25519_key.pub",
                             f"{MARKER_PREFIX}_SSHD_HOSTKEY_OK")
                hostkey_match = re.search(r"(?m)^([0-9a-f]{64})  /etc/ssh/ssh_host_ed25519_key\.pub$", qemu.text)
                if not hostkey_match:
                    raise RuntimeError("installed OpenSSH did not create a persistent Ed25519 host key")
                ssh_host_fingerprint = hostkey_match.group(1)

                ssh_options = ["-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
                               "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "IdentitiesOnly=yes"]
                ssh_args = ["ssh", *ssh_options, "-i", str(ssh_key), "-p", str(ssh_host_port),
                            "kernddtest@127.0.0.1"]
                deadline = time.monotonic() + 30
                while True:
                    ssh_result = subprocess.run(ssh_args + ["printf SSH_PUBLICKEY_OK"], capture_output=True, text=True, timeout=10)
                    if ssh_result.returncode == 0 and "SSH_PUBLICKEY_OK" in ssh_result.stdout:
                        break
                    if time.monotonic() >= deadline:
                        raise RuntimeError(f"SSH public-key login failed: {ssh_result.stderr.strip()}")
                    time.sleep(1)
                if ssh_result.stdout != "SSH_PUBLICKEY_OK" or "Welcome to kerndd v1" in ssh_result.stdout:
                    raise RuntimeError("non-interactive SSH command printed login Fastfetch content")
                upload = work / "ssh-upload.txt"
                download = work / "ssh-download.txt"
                upload.write_text("openssh-transfer-ok\n", encoding="ascii")
                scp_common = ["-P", str(ssh_host_port), "-i", str(ssh_key), *ssh_options]
                subprocess.run(["scp", *scp_common, str(upload), "kernddtest@127.0.0.1:/home/kernddtest/ssh-upload.txt"],
                               check=True, capture_output=True, text=True, timeout=30)
                batch = f"get /home/kernddtest/ssh-upload.txt {download}\nput {upload} /home/kernddtest/ssh-sftp.txt\n"
                subprocess.run(["sftp", "-b", "-", *scp_common, "kernddtest@127.0.0.1"],
                               input=batch, check=True, capture_output=True, text=True, timeout=30)
                if download.read_text(encoding="ascii") != "openssh-transfer-ok\n":
                    raise RuntimeError("SFTP download content did not match")
                qemu.command("test \"$(cat /home/kernddtest/ssh-sftp.txt)\" = openssh-transfer-ok",
                             f"{MARKER_PREFIX}_SSHD_SFTP_UPLOAD_OK")
                rejected = subprocess.run(
                    ["ssh", *ssh_options, "-i", str(ssh_key), "-p", str(ssh_host_port),
                     "root@127.0.0.1", "true"], capture_output=True, text=True, timeout=15,
                )
                if rejected.returncode == 0:
                    raise RuntimeError("OpenSSH accepted remote root authentication")
                qemu.command("/etc/init.d/sshd stop && /etc/init.d/sshd status >/dev/null 2>&1; test $? -ne 0",
                             f"{MARKER_PREFIX}_SSHD_STOPPED")
                key_value = os.environ.get("KERNDD_SIGNING_KEY")
                if not key_value:
                    raise RuntimeError("KERNDD_SIGNING_KEY is required for signed updater integration tests")
                qemu_signed_update_test(qemu, work, Path(key_value), user_password)
            if ssh_host_port is not None:
                qemu.command("printf 'KERNDD_ROOT_ASH_HISTORY_ONE\\n'", f"{MARKER_PREFIX}_ROOT_ASH_HISTORY_ONE")
                qemu.command("printf 'KERNDD_ROOT_ASH_HISTORY_TWO\\n'", f"{MARKER_PREFIX}_ROOT_ASH_HISTORY_TWO")
                qemu.command(
                    "grep -Fx \"printf 'KERNDD_ROOT_ASH_HISTORY_ONE\\n' && printf '\\nKERNDDAUTO_ROOT_ASH_HISTORY_ONE\\n'\" /root/.ash_history && "
                    "grep -Fx \"printf 'KERNDD_ROOT_ASH_HISTORY_TWO\\n' && printf '\\nKERNDDAUTO_ROOT_ASH_HISTORY_TWO\\n'\" /root/.ash_history && "
                    "ls -ln /root/.ash_history | awk '$1 == \"-rw-------\" && $3 == 0 && $4 == 0 {ok=1} END {exit !ok}'",
                    f"{MARKER_PREFIX}_ROOT_ASH_HISTORY_SAVED",
                )
            qemu.reboot_guest()
        finally:
            qemu.close()

        reboot_log = OUT / f"qemu-persistence-{firmware}-{memory}m.log"
        qemu = Qemu(args, reboot_log, work)
        try:
            select_grub_entry(qemu, f"kerndd v{RELEASE}", 0)
            qemu.wait_for(r"kerndd(?:-test)? login:", 180)
            prompt_start = len(qemu.text)
            qemu.send_line("kernddtest")
            qemu.wait_for(r"Password:", start=prompt_start)
            password_start = len(qemu.text)
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(BASH_PROMPT, 60, start=password_start)
            if ssh_host_fingerprint is not None:
                history_navigation_test(qemu, "KERNDD_USER_BASH_HISTORY_FINAL")
                qemu.command(
                    "test \"$(uname -r)\" = 6.18.64 && "
                    "test -s /boot/vmlinuz-6.18.64 && "
                    "grep -Fq 'linux /boot/vmlinuz-6.18.64' /boot/grub/grub.cfg && "
                    "grep -Fq \"menuentry 'kerndd recovery mode'\" /boot/grub/grub.cfg",
                    f"{MARKER_PREFIX}_KERNEL_UPDATE_BOOTED_WITH_GRUB",
                )
                qemu.command(
                    "ls -ln /home/kernddtest/.bash_history | awk '$1 == \"-rw-------\" && $3 == 1000 && $4 == 1000 {ok=1} END {exit !ok}' && "
                    "test -s /home/kernddtest/.ash_history",
                    f"{MARKER_PREFIX}_USER_HISTORY_PERMISSIONS_OK",
                )
            if ssh_host_fingerprint is not None:
                marker = f"{MARKER_PREFIX}_SSHD_HOSTKEY_AFTER_REBOOT"
                login_start = len(qemu.text)
                qemu.send_line(" exit")
                qemu.wait_for(r"kerndd(?:-test)? login:", 30, start=login_start)
                qemu.send_line("root")
                qemu.wait_for(r"Password:", 30, start=login_start)
                root_password_start = len(qemu.text)
                qemu.send_line(root_password, sensitive=True)
                qemu.wait_for(ROOT_PROMPT, 60, start=root_password_start)
                history_navigation_test(qemu, "KERNDD_ROOT_ASH_HISTORY_TWO", up_steps=4)
                qemu.command(
                    "grep -Fx \"printf 'KERNDD_ROOT_ASH_HISTORY_TWO\\n' && printf '\\nKERNDDAUTO_ROOT_ASH_HISTORY_TWO\\n'\" /root/.ash_history && "
                    "ls -ln /root/.ash_history | awk '$1 == \"-rw-------\" && $3 == 0 && $4 == 0 {ok=1} END {exit !ok}'",
                    f"{MARKER_PREFIX}_ROOT_HISTORY_PERMISSIONS_OK",
                )
                child_start = len(qemu.text)
                qemu.send_line("bash -l -i")
                qemu.wait_for(ROOT_PROMPT, 30, start=child_start)
                qemu.command(
                    "grep -F KERNDD_ROOT_BASH_HISTORY_ONE /root/.bash_history && "
                    "grep -F KERNDD_ROOT_BASH_HISTORY_TWO /root/.bash_history && "
                    "ls -ln /root/.bash_history | awk '$1 == \"-rw-------\" && $3 == 0 && $4 == 0 {ok=1} END {exit !ok}'",
                    f"{MARKER_PREFIX}_ROOT_BASH_HISTORY_LOADED",
                )
                parent_prompt_start = len(qemu.text)
                qemu.send_line("exit")
                qemu.wait_for(ROOT_PROMPT, 30, start=parent_prompt_start)
                qemu.command("grep -F KERNDD_ROOT_ASH_HISTORY_ONE /root/.ash_history",
                             f"{MARKER_PREFIX}_ROOT_ASH_HISTORY_LOADED")
                qemu.command(
                    "sha256sum /etc/ssh/ssh_host_ed25519_key.pub",
                    marker,
                )
                hostkey_match = re.search(r"(?m)^([0-9a-f]{64})  /etc/ssh/ssh_host_ed25519_key\.pub$", qemu.text)
                if not hostkey_match or hostkey_match.group(1) != ssh_host_fingerprint:
                    raise RuntimeError("SSH host key did not persist across reboot")
                login_start = len(qemu.text)
                qemu.send_line(" exit")
                qemu.wait_for(r"kerndd(?:-test)? login:", 30, start=login_start)
                qemu.send_line("kernddtest")
                qemu.wait_for(r"Password:", 30, start=login_start)
                password_start = len(qemu.text)
                qemu.send_line(user_password, sensitive=True)
                qemu.wait_for(BASH_PROMPT, 60, start=password_start)
            if ssh_host_fingerprint is not None:
                qemu.command(
                    "grep -F KERNDD_USER_BASH_HISTORY_FINAL /home/kernddtest/.bash_history && "
                    "grep -F KERNDD_USER_ASH_HISTORY_TWO /home/kernddtest/.ash_history && "
                    "! grep -q KERNDD_ROOT_BASH_HISTORY /home/kernddtest/.bash_history && "
                    "ls -ln /home/kernddtest/.ash_history | awk '$1 == \"-rw-------\" && $3 == 1000 && $4 == 1000 {ok=1} END {exit !ok}'",
                    f"{MARKER_PREFIX}_USER_ASHT_HISTORY_LOADED",
                )
                child_start = len(qemu.text)
                qemu.send_line("ash -l -i")
                qemu.wait_for(BASH_PROMPT, 30, start=child_start)
                qemu.command(
                    "test -z \"${BASH_VERSION:-}\" && "
                    "grep -F KERNDD_USER_ASH_HISTORY_ONE /home/kernddtest/.ash_history && "
                    "grep -F KERNDD_USER_ASH_HISTORY_TWO /home/kernddtest/.ash_history",
                    f"{MARKER_PREFIX}_USER_ASH_HISTORY_LOADED",
                )
                parent_prompt_start = len(qemu.text)
                qemu.send_line("exit")
                qemu.wait_for(BASH_PROMPT, 30, start=parent_prompt_start)
            qemu.command(
                "cat /home/kernddtest/.v1-persistence && "
                "test \"$(cat /home/kernddtest/.v1-persistence)\" = persisted && "
                "rm /home/kernddtest/.v1-persistence",
                f"{MARKER_PREFIX}_PERSISTENCE_OK",
            )
            if not re.search(r"(?m)^persisted$", qemu.text):
                raise RuntimeError("home file content did not survive installed boot")
            qemu.command("cd /etc", f"{MARKER_PREFIX}_CD_OK")
            qemu.wait_for(BASH_ETC_PROMPT)
            qemu.command("cd ~", f"{MARKER_PREFIX}_CD_HOME_OK")
            qemu.wait_for(BASH_HOME_PROMPT)
            qemu.command("printf 'bash-history-check\\n'; history | grep bash-history-check", f"{MARKER_PREFIX}_HISTORY_OK")
            arrow_start = len(qemu.text)
            qemu.send_line("printf 'BASH_ARROW_RUNTIME_OK\\n'")
            qemu.wait_for(r"(?m)^BASH_ARROW_RUNTIME_OK$", start=arrow_start)
            arrow_repeat_start = len(qemu.text)
            assert qemu.serial is not None
            qemu.serial.sendall(b"\x1b[A\r")
            qemu.wait_for(r"(?m)^BASH_ARROW_RUNTIME_OK$", start=arrow_repeat_start)
            if len(re.findall(r"(?m)^BASH_ARROW_RUNTIME_OK$", qemu.text)) < 2:
                raise RuntimeError("Bash arrow-key history did not execute the previous command")
            dns_start = len(qemu.text)
            qemu.send_line(
                "attempt=0; net_interface=; while [ \"$attempt\" -lt 45 ]; do "
                "for netdev in /sys/class/net/*; do "
                "[ -r \"$netdev/type\" ] && [ \"$(cat \"$netdev/type\")\" = 1 ] || continue; "
                "name=${netdev##*/}; [ \"$name\" = lo ] && continue; "
                "if ip -o -4 addr show dev \"$name\" | grep -q ' inet ' && "
                "ip route show default dev \"$name\" | grep -q '^default' && "
                "grep -Eq '^nameserver [0-9.]+' /etc/resolv.conf; then net_interface=$name; break; fi; "
                "done; [ -n \"$net_interface\" ] && break; "
                "sleep 1; attempt=$((attempt + 1)); done; "
                "if [ -z \"$net_interface\" ]; then ip -o link show; ip -o -4 addr show; "
                "ip route show; cat /etc/resolv.conf; printf '\\nKERNDDAUTO_DNS_BOOT_FAILED\\n'; "
                "elif nslookup example.com; then printf '\\nKERNDDAUTO_DNS_OK\\n'; "
                "else printf '\\nKERNDDAUTO_DNS_BOOT_FAILED\\n'; fi"
            )
            qemu.wait_for(
                rf"(?m)^KERNDDAUTO_DNS_(?:OK|BOOT_FAILED)$",
                90,
                start=dns_start,
            )
            if re.search(r"(?m)^KERNDDAUTO_DNS_BOOT_FAILED$", qemu.text[dns_start:]):
                raise RuntimeError("automatic DHCP, route, DNS, or name resolution failed after boot")
            guest_time = time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime())
            clock_marker = f"{MARKER_PREFIX}_HTTPS_TEST_TIME_OK"
            clock_start = len(qemu.text)
            qemu.send_line(
                f"sudo -k date -u -s '{guest_time}' && printf '\\n{clock_marker}\\n'"
            )
            qemu.wait_for(SUDO_PASSWORD_PROMPT, 30, start=clock_start)
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(rf"^{re.escape(clock_marker)}$", 30, start=clock_start)
            qemu.command(
                "sha256sum /etc/ssl/certs/ca-certificates.crt && "
                "test -s /etc/ssl/certs/ca-certificates.crt",
                f"{MARKER_PREFIX}_TARGET_CA_BUNDLE_OK",
            )
            qemu.command(
                "curl --verbose --cacert /etc/ssl/certs/ca-certificates.crt --fail --show-error "
                "--location https://example.com/ -o /tmp/https.html && test -s /tmp/https.html",
                f"{MARKER_PREFIX}_HTTPS_OK",
                120,
            )
            qemu.poweroff_guest(user_password)
        finally:
            qemu.close()
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"PASS: install and installed boot {firmware}; logs: {install_log}, {boot_log}")


def install_vga_and_boot():
    OUT.mkdir(parents=True, exist_ok=True)
    TEST_TMP_ROOT.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="install-vga-bios-", dir=TEST_TMP_ROOT))
    disk = work / "install-vga.raw"
    with disk.open("wb") as stream:
        stream.truncate(2 * 1024 * 1024 * 1024)
    user_password = secrets.token_hex(8)
    root_password = secrets.token_hex(8)
    install_log = OUT / "qemu-install-vga-bios.log"
    boot_log = OUT / "qemu-installed-vga-bios.log"
    try:
        args = base_qemu("bios", work, 512, vga=True)
        args += ["-cdrom", str(ISO),
                 "-drive", f"file={disk},format=raw,if=virtio", "-nic", "none"]
        qemu = Qemu(args, install_log, work, qmp=True)
        try:
            select_grub_entry(qemu, f"Install kerndd v{RELEASE}", 1, vga=True)
            time.sleep(25)
            answers = [
                "", "", "kerndd-vga", "kerndduser", "UTC", "us",
                root_password, root_password, user_password, user_password,
            ]
            for answer in answers:
                if answer:
                    qemu.send_vga_line(answer)
                else:
                    qemu._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "ret"}], "hold-time": 70})
                time.sleep(2)
            # Connectivity will normally be unavailable in this isolated test;
            # accept the default offline selection, then confirm installation.
            qemu._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "ret"}], "hold-time": 70})
            time.sleep(1)
            qemu._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "down"}], "hold-time": 70})
            qemu._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "ret"}], "hold-time": 70})
            time.sleep(1)
            qemu.send_vga_line("ERASE /dev/vda")
            time.sleep(75)
            qemu._qmp_command("send-key", {"keys": [{"type": "qcode", "data": "ret"}], "hold-time": 70})
            time.sleep(3)
        finally:
            qemu.close()

        args = ["qemu-system-x86_64", "-machine", "q35", "-m", "512", "-boot", "order=c",
                "-vga", "std", "-drive", f"file={disk},format=raw,if=virtio", "-nic", "none"]
        qemu = Qemu(args, boot_log, work, qmp=True, no_reboot=False)
        try:
            select_grub_entry(qemu, f"kerndd v{RELEASE}", 0, vga=True, wait_title=False)
            qemu.wait_for(r"Linux version 6\.18\.64", 60)
            time.sleep(10)
            qemu.send_vga_line("kerndduser")
            time.sleep(2)
            qemu.send_vga_line(user_password)
            time.sleep(3)
            qemu.send_vga_line("touch /home/kerndduser/vga-console-install-ok")
            qemu.send_vga_line("sync")
            time.sleep(2)
            qemu._qmp_command("send-key", {"keys": [
                {"type": "qcode", "data": "ctrl"},
                {"type": "qcode", "data": "alt"},
                {"type": "qcode", "data": "delete"},
            ], "hold-time": 100})
            qemu.wait_for(r"The system is going down NOW!", 30)
            deadline = time.monotonic() + 60
            while time.monotonic() < deadline and len(re.findall(r"Linux version 6\.18\.64", qemu.text)) < 2:
                qemu.read_once(0.25)
            if len(re.findall(r"Linux version 6\.18\.64", qemu.text)) < 2:
                raise TimeoutError("VGA-installed system did not reboot")
        finally:
            qemu.close()

        serial_log = OUT / "qemu-installed-vga-serial-fallback.log"
        args = ["qemu-system-x86_64", "-machine", "q35", "-m", "512", "-boot", "order=c",
                "-vga", "none", "-drive", f"file={disk},format=raw,if=virtio", "-nic", "none"]
        qemu = Qemu(args, serial_log, work)
        try:
            select_grub_entry(qemu, f"kerndd v{RELEASE}", 0)
            qemu.wait_for(r"kerndd-vga login:", 180)
            qemu.send_line("kerndduser")
            qemu.wait_for(r"Password:")
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(VGA_USER_PROMPT, 60)
            qemu.command("test -f /home/kerndduser/vga-console-install-ok", f"{MARKER_PREFIX}_VGA_PERSISTENCE_OK")
            qemu.command("printf 'VGA_INSTALL_SERIAL_FALLBACK_OK\\n'", f"{MARKER_PREFIX}_VGA_SERIAL_FALLBACK_OK")
            qemu.poweroff_guest(user_password)
        finally:
            qemu.close()
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"PASS: VGA keyboard installer and VGA/serial installed boots; logs: {install_log}, {boot_log}, {serial_log}")


def run_dual_live(firmware: str, mode: str):
    TEST_TMP_ROOT.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=f"{mode}-{firmware}-", dir=TEST_TMP_ROOT))
    log_path = OUT / f"qemu-{mode}-{firmware}-dual.log"
    try:
        args = base_qemu(firmware, work, 512, vga=True)
        args += ["-cdrom", str(ISO), "-nic", "none"]
        qemu = Qemu(args, log_path, work, qmp=True, gtk_stdio=True)
        try:
            select_grub_entry(qemu, f"kerndd v{RELEASE} {mode.title()}", 0 if mode == "live" else 2, vga=True)
            qemu.wait_for(ROOT_PROMPT, 180)
            qemu.screenshot(OUT / f"qemu-{mode}-{firmware}-dual.ppm")
            qemu.send_vga_line("touch /tmp/vok")
            time.sleep(1)
            qemu.screenshot(OUT / f"qemu-{mode}-{firmware}-dual-after-vga.ppm")
            qemu.command("test -f /tmp/vok && echo VGAFILEOK", "VGAFILEOK")
            qemu.send_serial_bytes(b"printf 'SERIAL_LIVE_FIRST\\n'\nprintf 'SERIAL_LIVE_SECOND\\n'\n")
            qemu.wait_for(r"(?m)^SERIAL_LIVE_FIRST$", 30)
            qemu.wait_for(r"(?m)^SERIAL_LIVE_SECOND$", 30)
        finally:
            qemu.close()
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"PASS: {mode} with simultaneous VGA and serial consoles ({firmware}); log: {log_path}")


def install_dual_and_boot(firmware: str):
    OUT.mkdir(parents=True, exist_ok=True)
    TEST_TMP_ROOT.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix=f"install-dual-{firmware}-", dir=TEST_TMP_ROOT))
    disk = work / "install-dual.raw"
    with disk.open("wb") as stream:
        stream.truncate(2 * 1024 * 1024 * 1024)
    root_password = secrets.token_hex(10)
    user_password = secrets.token_hex(10)
    install_log = OUT / f"qemu-install-dual-{firmware}.log"
    installed_log = OUT / f"qemu-installed-dual-{firmware}.log"
    try:
        args = base_qemu(firmware, work, 512, vga=True)
        args += ["-cdrom", str(ISO), "-drive", f"file={disk},format=raw,if=virtio", "-nic", "none"]
        qemu = Qemu(args, install_log, work, qmp=True, gtk_stdio=True)
        try:
            # Boot Live through GRUB, then start the existing installer from
            # the Live shell. This verifies the public `krn install` path and
            # that GRUB really selected the Live image before installer input.
            select_grub_entry(qemu, f"kerndd v{RELEASE} Live", 0, vga=True)
            exercise_live(qemu, "live")
            install_command_start = len(qemu.text)
            qemu.send_line("krn install")
            qemu.wait_for(rf"kerndd {re.escape(RELEASE)} installer", 120,
                          start=install_command_start)
            qemu.wait_for(r"Arrow keys navigate, Enter selects", 30,
                          start=install_command_start)
            qemu.screenshot(OUT / f"qemu-installer-dual-{firmware}-welcome.ppm")
            qemu.send_vga_line("")
            qemu.wait_for(r"Select installation disk", 30,
                          start=install_command_start)
            qemu.send_line("")
            for index, (label, answer) in enumerate((
                ("Hostname", "kerndd-dual"),
                ("Primary username", "kernddtest"),
                ("Timezone", "UTC"),
                ("Keyboard layout", "us"),
                ("Root password", root_password),
                ("Confirm root password", root_password),
                ("User password", user_password),
            )):
                qemu.wait_for(re.escape(label))
                if index == 0:
                    qemu.send_vga_line(answer)
                else:
                    qemu.send_line(answer, sensitive="password" in label.lower())
            qemu.wait_for(r"Confirm user password")
            qemu.send_line(user_password, sensitive=True)
            confirmation_time = time.monotonic()
            qemu.wait_for(r"Network configuration", 3)
            password_delay = time.monotonic() - confirmation_time
            print(f"{firmware} dual-console password-confirm response: {password_delay:.3f}s")
            if password_delay >= 2.0:
                raise RuntimeError(f"installer delayed {password_delay:.3f}s after password confirmation")
            qemu.screenshot(OUT / f"qemu-installer-dual-{firmware}-network.ppm")
            qemu.send_vga_line("")  # choose the default DHCP installation profile
            qemu.wait_for(r"Erase disk and install")
            qemu.send_serial_bytes(b"\x1bOB\n")
            qemu.wait_for(r"Type ERASE /dev/vda")
            qemu.send_vga_line("ERASE /dev/vda")
            qemu.wait_for(r"Installation complete", 300)
            backend_runs = len(re.findall(r"\[1/6\] Partitioning /dev/vda", qemu.text))
            if backend_runs != 1:
                raise RuntimeError(f"installer backend ran {backend_runs} partition operations instead of one")
            qemu.screenshot(OUT / f"qemu-installer-dual-{firmware}-complete.ppm")
            live_return_start = len(qemu.text)
            qemu.send_vga_line("")
            qemu.wait_for(ROOT_PROMPT, 30, start=live_return_start)
            qemu.command("krn version | grep -F 'kerndd v1 (Linux 6.18.64)'",
                         f"{MARKER_PREFIX}_LIVE_INSTALL_RETURN_OK")
            if "Welcome to kerndd live!" in qemu.text[live_return_start:]:
                raise RuntimeError("krn install launched a duplicate Live shell welcome")
        finally:
            qemu.close()

        args = base_qemu(firmware, work, 512, vga=True)
        args += ["-boot", "order=c", "-drive", f"file={disk},format=raw,if=virtio", "-nic", "none"]
        qemu = Qemu(args, installed_log, work, qmp=True, gtk_stdio=True)
        try:
            # Confirm the installed disk exposes its default GRUB entry, then
            # select it through GRUB's configured serial input. This avoids
            # relying on a timeout that can pause in dual-console QEMU.
            qemu.wait_for(re.escape(f"kerndd v{RELEASE}"), 30)
            qemu.send_serial_bytes(b"\r")
            qemu.wait_for(r"Linux version 6\.18\.64", 60)
            qemu.wait_for(r"kerndd-dual login:", 180)
            qemu.screenshot(OUT / f"qemu-installed-dual-{firmware}-login.ppm")

            # Authenticate and run a command on VGA while serial remains at its
            # independent login prompt.
            qemu.send_vga_line("kernddtest")
            qemu.send_vga_line(user_password)
            time.sleep(3)
            qemu.send_vga_line("touch vgaok")
            qemu.send_vga_line("tty > /home/kernddtest/vga-tty")
            time.sleep(2)

            serial_prompt = len(qemu.text)
            login_prompts = len(re.findall(r"(?m)^kerndd-dual login:", qemu.text))
            if login_prompts != 1:
                raise RuntimeError("serial login prompt was not visible while VGA had its independent session")
            qemu.send_line("kernddtest")
            qemu.wait_for(r"Password:", 30, start=serial_prompt)
            password_start = len(qemu.text)
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(BASH_PROMPT, 60, start=password_start)
            serial_login = re.sub(_ANSI_ESCAPE, "", qemu.text[password_start:])
            if serial_login.count("Welcome to kerndd v1") != 1 or serial_login.count("-ooooooo:                   .ooooooo-") != 1:
                raise RuntimeError("serial login did not display one welcome and the kerndd logo")
            qemu.command(
                "test -f /home/kernddtest/vgaok && "
                "test \"$(cat /home/kernddtest/vga-tty)\" = /dev/tty1 && "
                "test \"$(tty)\" = /dev/ttyS0",
                f"{MARKER_PREFIX}_VGA_AND_SERIAL_TTY_OK",
            )
            qemu.command(
                "printf 'DUAL_SERIAL_PASTE_ONE\\n' > /tmp/dual-serial-paste\nprintf 'DUAL_SERIAL_PASTE_TWO\\n' >> /tmp/dual-serial-paste\ncat /tmp/dual-serial-paste",
                f"{MARKER_PREFIX}_DUAL_SERIAL_PASTE_OK",
            )
            qemu.wait_for(r"(?m)^DUAL_SERIAL_PASTE_ONE$", 30)
            qemu.wait_for(r"(?m)^DUAL_SERIAL_PASTE_TWO$", 30)
            qemu.send_vga_line("echo VGAHIST")
            time.sleep(0.5)
            qemu.send_vga_line("echo VGAFLUSH")
            qemu.send_line("echo SERIALHIST")
            qemu.wait_for(r"(?m)^SERIALHIST$", 30)
            qemu.send_line("echo SERIALFLUSH")
            qemu.wait_for(r"(?m)^SERIALFLUSH$", 30)
            qemu.poweroff_guest(user_password, 90)
        finally:
            qemu.close()

        args = base_qemu(firmware, work, 512, vga=True)
        args += ["-boot", "order=c", "-drive", f"file={disk},format=raw,if=virtio", "-nic", "none"]
        qemu = Qemu(args, OUT / f"qemu-installed-dual-{firmware}-reboot.log", work, qmp=True, gtk_stdio=True)
        try:
            qemu.wait_for(re.escape(f"kerndd v{RELEASE}"), 30)
            qemu.wait_for(r"kerndd-dual login:", 180)
            qemu.send_line("kernddtest")
            qemu.wait_for(r"Password:")
            qemu.send_line(user_password, sensitive=True)
            qemu.wait_for(BASH_PROMPT, 60)
            serial_history_start = len(qemu.text)
            qemu.send_line("grep -Fx 'echo SERIALHIST' /home/kernddtest/.bash_history")
            qemu.wait_for(r"(?m)^echo SERIALHIST$", 30, start=serial_history_start)
            vga_history_start = len(qemu.text)
            qemu.send_line("grep -Fx 'echo VGAHIST' /home/kernddtest/.bash_history")
            qemu.wait_for(r"(?m)^echo VGAHIST$", 30, start=vga_history_start)
        finally:
            qemu.close()
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print(f"PASS: synchronized VGA/serial installer and independent installed sessions ({firmware}); logs: {install_log}, {installed_log}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("live", "rescue", "install", "install-vga", "install-dual", "live-dual", "rescue-dual", "network", "storage"))
    parser.add_argument("--firmware", choices=("bios", "uefi"), default="bios")
    parser.add_argument("--memory", type=int, choices=(64, 128, 512), default=512)
    args = parser.parse_args()
    if not ISO.is_file():
        raise SystemExit(f"missing ISO: {ISO}")
    if args.mode == "install":
        install_and_boot(args.firmware, args.memory)
    elif args.mode == "install-vga":
        install_vga_and_boot()
    elif args.mode == "install-dual":
        install_dual_and_boot(args.firmware)
    elif args.mode.endswith("-dual"):
        run_dual_live(args.firmware, args.mode.removesuffix("-dual"))
    else:
        run_live(args.firmware, args.mode, args.memory)


if __name__ == "__main__":
    main()
