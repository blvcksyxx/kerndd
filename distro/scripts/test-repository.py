#!/usr/bin/env python3
"""Exercise signed repository generation without using a target-system mock."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
GENERATOR = ROOT / "distro/scripts/repository.py"


def run(args, *, check=True):
    return subprocess.run(args, check=check, capture_output=True, text=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--private-key", type=Path, default=os.environ.get("KERNDD_SIGNING_KEY"))
    args = parser.parse_args()
    if not args.private_key:
        parser.error("provide --private-key or KERNDD_SIGNING_KEY; private keys are never generated or stored here")
    key = Path(args.private_key)
    if not key.is_file() or key.stat().st_mode & 0o077:
        parser.error("private key must exist and deny group/other access")
    with tempfile.TemporaryDirectory(prefix="kerndd-repository-test-", dir=ROOT / "distro/build") as temp:
        base = Path(temp)
        payload = base / "payload"
        payload.mkdir()
        (payload / "etc").mkdir()
        (payload / "usr/bin").mkdir(parents=True)
        (payload / "etc/os-release").write_text('NAME="kerndd"\nVERSION_ID="0.1.0-test2"\n', encoding="ascii")
        (payload / "usr/bin/kerndd-test").write_text("test payload\n", encoding="ascii")
        (payload / "usr/bin/kerndd-test").chmod(0o755)
        output = base / "repo"
        run([sys.executable, str(GENERATOR), "--root", str(payload), "--release", "0.1.0-test2",
             "--kernel", "6.18.64", "--private-key", str(key), "--output", str(output)])
        meta = (output / "metadata").read_bytes()
        signature = output / "metadata.sig"
        artifact = output / "kerndd-system-x86_64.tar.gz"
        public_pem = base / "pub.pem"
        public_pem.write_bytes(run(["openssl", "pkey", "-in", str(key), "-pubout"]).stdout.encode())
        valid = run(["openssl", "pkeyutl", "-verify", "-rawin", "-pubin", "-inkey", str(public_pem),
                     "-in", str(output / "metadata"), "-sigfile", str(signature)], check=False)
        if valid.returncode:
            raise RuntimeError(f"generated Ed25519 signature did not verify: {valid.stderr}")
        metadata = {}
        for line in meta.decode("ascii").splitlines()[1:]:
            name, value = line.split("=", 1)
            metadata[name] = value
        digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
        if digest != metadata["sha256"] or artifact.stat().st_size != int(metadata["size"]):
            raise RuntimeError("generated artifact does not match signed metadata")
        bad_signature = bytearray(signature.read_bytes())
        bad_signature[0] ^= 0x80
        bad_sig_path = base / "bad.sig"
        bad_sig_path.write_bytes(bad_signature)
        rejected = run(["openssl", "pkeyutl", "-verify", "-rawin", "-pubin", "-inkey", str(public_pem),
                        "-in", str(output / "metadata"), "-sigfile", str(bad_sig_path)], check=False)
        if rejected.returncode == 0:
            raise RuntimeError("corrupted metadata signature was accepted")
        corrupt = bytearray(artifact.read_bytes())
        corrupt[-1] ^= 1
        artifact.write_bytes(corrupt)
        if hashlib.sha256(artifact.read_bytes()).hexdigest() == metadata["sha256"]:
            raise RuntimeError("corrupted artifact matched the signed SHA-256")
        print("PASS: signed repository generation, Ed25519 verification, invalid signature rejection, and artifact corruption detection")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
