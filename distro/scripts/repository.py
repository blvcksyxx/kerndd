#!/usr/bin/env python3
"""Create a signed kerndd full-system update repository."""

import argparse
import gzip
import hashlib
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PUBLIC_KEY = ROOT / "distro/rootfs/etc/kerndd/update.pub"


def run(args: list[str]) -> None:
    subprocess.run(args, check=True, stdout=subprocess.DEVNULL)


def safe_release(value: str) -> bool:
    return bool(value) and all(c.isalnum() or c in ".+-" for c in value)


def write_archive(source: Path, output: Path, release: str) -> None:
    if any(item.is_symlink() for item in source.rglob("*")):
        raise ValueError("update payload cannot contain symbolic links")
    with tempfile.TemporaryDirectory(prefix="kerndd-repo-") as temporary:
        staging = Path(temporary) / "root"
        staging.mkdir()
        for item in source.iterdir():
            target = staging / item.name
            if item.is_symlink():
                raise ValueError(f"update payload cannot contain symlinks: {item}")
            if item.is_dir():
                shutil.copytree(item, target, symlinks=False)
            elif item.is_file():
                shutil.copy2(item, target)
            else:
                raise ValueError(f"unsupported update payload entry: {item}")
        (staging / "etc").mkdir(exist_ok=True)
        os_release = staging / "etc/os-release"
        if not os_release.exists():
            raise ValueError("payload root must include etc/os-release")
        share = staging / "usr/share/kerndd"
        share.mkdir(parents=True, exist_ok=True)
        (share / "version").write_text(release + "\n", encoding="ascii")
        with output.open("wb") as raw:
            with gzip.GzipFile(filename="", mode="wb", fileobj=raw, mtime=0) as compressed:
                with tarfile.open(fileobj=compressed, mode="w|", format=tarfile.USTAR_FORMAT) as archive:
                    for path in sorted(staging.rglob("*"), key=lambda p: p.relative_to(staging).as_posix()):
                        relative = path.relative_to(staging).as_posix()
                        if not all(part not in ("", ".", "..") for part in PurePosixPath(relative).parts):
                            raise ValueError(f"unsafe path: {relative}")
                        info = archive.gettarinfo(str(path), arcname=relative)
                        if not (info.isdir() or info.isfile()):
                            raise ValueError(f"update payload contains a non-regular file: {relative}")
                        info.uid = 0
                        info.gid = 0
                        info.uname = ""
                        info.gname = ""
                        info.mtime = 0
                        if info.isfile():
                            with path.open("rb") as stream:
                                archive.addfile(info, stream)
                        else:
                            archive.addfile(info)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True, help="prepared x86_64 update payload root")
    parser.add_argument("--release", required=True, help="new kerndd release identifier")
    parser.add_argument("--kernel", required=True, help="kernel release included in this update")
    parser.add_argument("--private-key", type=Path, required=True,
                        help="explicit Ed25519 private key path; never copied to output")
    parser.add_argument("--output", type=Path, required=True, help="repository output directory")
    args = parser.parse_args()
    if not safe_release(args.release) or not safe_release(args.kernel):
        parser.error("release and kernel values may contain only letters, digits, dot, plus, and hyphen")
    if not args.root.is_dir() or not args.private_key.is_file():
        parser.error("payload root and private key must exist")
    if stat.S_IMODE(args.private_key.stat().st_mode) & 0o077:
        parser.error("private key permissions must deny group and other access")
    if args.output.exists():
        parser.error("output path already exists; choose a new repository directory")
    try:
        key_result = subprocess.run(["openssl", "pkey", "-in", str(args.private_key), "-pubout", "-outform", "DER"],
                                    check=True, capture_output=True)
        public_bytes = key_result.stdout[-32:]
        if len(public_bytes) != 32 or public_bytes.hex() != PUBLIC_KEY.read_text(encoding="ascii").strip():
            raise ValueError("private key does not match the configured release public key")
        args.output.parent.mkdir(parents=True, exist_ok=True)
        temporary_repo = Path(tempfile.mkdtemp(prefix=f".{args.output.name}.", dir=args.output.parent))
        artifact_name = "kerndd-system-x86_64.tar.gz"
        artifact = temporary_repo / artifact_name
        write_archive(args.root.resolve(), artifact, args.release)
        digest_hash = hashlib.sha256()
        with artifact.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest_hash.update(block)
        digest = digest_hash.hexdigest()
        size = artifact.stat().st_size
        metadata = ("KERNDD-REPOSITORY 1\n"
                    f"release={args.release}\n"
                    "architecture=x86_64\n"
                    f"kernel={args.kernel}\n"
                    f"artifact={artifact_name}\n"
                    f"size={size}\n"
                    f"sha256={digest}\n"
                    f"package=system,{args.release},x86_64,{size},{digest}\n").encode("ascii")
        meta_path = temporary_repo / "metadata"
        temporary = meta_path.with_suffix(".tmp")
        temporary.write_bytes(metadata)
        os.replace(temporary, meta_path)
        signature = temporary_repo / "metadata.sig"
        sig_tmp = signature.with_suffix(".sig.tmp")
        run(["openssl", "pkeyutl", "-sign", "-rawin", "-inkey", str(args.private_key),
             "-in", str(meta_path), "-out", str(sig_tmp)])
        os.replace(sig_tmp, signature)
        os.replace(temporary_repo, args.output)
    except (OSError, subprocess.CalledProcessError, ValueError, tarfile.TarError) as error:
        if "temporary_repo" in locals():
            shutil.rmtree(temporary_repo, ignore_errors=True)
        print(f"repository generation failed: {error}", file=sys.stderr)
        return 1
    print(f"Created signed x86_64 kerndd repository in {args.output}")
    print(f"Artifact: {artifact_name} ({size} bytes, SHA-256 {digest})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
