#!/usr/bin/env python3
"""Verify the kerndd initramfs through an interactive QEMU serial console."""

import os
import re
import selectors
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
QEMU = shutil.which("qemu-system-x86_64")
KERNEL = ROOT / "distro/build/kernel/arch/x86/boot/bzImage"
INITRD = ROOT / "distro/output/kerndd-x86_64.cpio.gz"
LOG_DIR = ROOT / "distro/output"
PROMPT = "root@kerndd:~# "
PROMPT_BYTES = PROMPT.encode()
ANSI_ESCAPE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
KERNEL_LOG = re.compile(r"^\[\s*\d+(?:\.\d+)?\]")


def expected_kernel_version() -> str:
    lock = ROOT / "distro/sources/kernel.lock"
    for line in lock.read_text(encoding="utf-8").splitlines():
        match = re.match(r"\s*version:\s*(\S+)\s*$", line)
        if match:
            return match.group(1)
    raise RuntimeError(f"kernel version is missing from {lock}")


def normalize(data: bytes) -> str:
    text = data.decode(errors="replace")
    return ANSI_ESCAPE.sub("", text).replace("\r\n", "\n").replace("\r", "\n")


def save_log(path: Path, contents: bytes) -> None:
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, prefix=path.name + ".",
                                         suffix=".tmp", delete=False) as output:
            temporary = Path(output.name)
            output.write(contents)
            output.flush()
            os.fsync(output.fileno())
        os.replace(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def run_test(memory: int, expected_version: str) -> None:
    if not QEMU:
        raise RuntimeError("qemu-system-x86_64 is required for qemu-test")
    log_path = LOG_DIR / f"qemu-{memory}m.log"
    command = [QEMU, "-m", str(memory), "-kernel", str(KERNEL), "-initrd", str(INITRD),
               "-append", "console=ttyS0 quiet panic=-1", "-nographic", "-no-reboot",
               "-net", "none", "-monitor", "none", "-serial", "stdio"]
    proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, bufsize=0)
    selector = selectors.DefaultSelector()
    selector.register(proc.stdout, selectors.EVENT_READ)
    transcript = bytearray()
    deadline = time.monotonic() + 60

    def read_until_prompt(start: int) -> tuple[str, int]:
        while time.monotonic() < deadline:
            text = normalize(transcript)
            position = text.find(PROMPT, start)
            if position >= 0:
                return text, position
            if proc.poll() is not None:
                raise RuntimeError(f"QEMU exited prematurely with status {proc.returncode}")
            remaining = max(0.0, deadline - time.monotonic())
            for key, _ in selector.select(timeout=min(0.25, remaining)):
                data = os.read(key.fd, 4096)
                if data:
                    transcript.extend(data)
        raise RuntimeError(f"QEMU shell timed out at {memory} MiB")

    def run_command(command_text: str, expected_output: list[str], cursor: int) -> int:
        if proc.poll() is not None:
            raise RuntimeError(f"QEMU exited prematurely with status {proc.returncode}")
        proc.stdin.write(command_text.encode() + b"\n")
        proc.stdin.flush()
        text, prompt_at = read_until_prompt(cursor)
        response = text[cursor:prompt_at]
        lines = [line for line in response.splitlines() if not KERNEL_LOG.match(line)]
        if not lines or lines[0] != command_text:
            raise RuntimeError(f"serial input was not echoed as expected: {lines!r}")
        actual_output = lines[1:]
        if actual_output != expected_output:
            raise RuntimeError(
                f"command {command_text!r} returned {actual_output!r}; "
                f"expected {expected_output!r}"
            )
        return prompt_at + len(PROMPT)

    try:
        text, prompt_at = read_until_prompt(0)
        if "KERndd_BOOT_OK=1" not in text:
            raise RuntimeError("init script did not report its boot marker")
        cursor = prompt_at + len(PROMPT)
        cursor = run_command("uname -r", [expected_version], cursor)
        cursor = run_command("cat /proc/1/comm", ["init"], cursor)
        cursor = run_command("readlink /proc/1/exe", ["/bin/busybox"], cursor)
        run_command("printf '%s\\n' KERndd_SHELL_OK", ["KERndd_SHELL_OK"], cursor)
        if proc.poll() is not None:
            raise RuntimeError(f"QEMU exited prematurely with status {proc.returncode}")
        print(f"QEMU {memory} MiB: passed; kernel {expected_version}; PID 1 is BusyBox init")
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        selector.close()
        save_log(log_path, bytes(transcript))


def main() -> int:
    if not KERNEL.is_file() or not INITRD.is_file():
        print("Build the image first with make -C distro image.", file=sys.stderr)
        return 2
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    try:
        version = expected_kernel_version()
        run_test(128, version)
        run_test(64, version)
    except (OSError, RuntimeError) as error:
        print(f"QEMU test failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
