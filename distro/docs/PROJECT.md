# kerndd project

## Identity

- Distribution: kerndd
- Public release: kerndd v1 (`VERSION_ID=1`)
- Architecture: x86_64
- Developer and maintainer: blvcksyxx
- Website: <https://blvcksyxx.xyz>
- Repository: <https://github.com/blvcksyxx/kerndd>

kerndd is an independent Linux distribution maintained in the `blvcksyxx/kerndd`
GitHub fork of `torvalds/linux`. The upstream Linux source tree, build system,
history, and licenses remain at the repository root. Distribution-specific
build orchestration, root filesystem, tools, installer, release scripts, and
documentation live under `distro/`. The `upstream` Git remote preserves Linux
upstream synchronization.

## System design

The v1 x86_64 system uses Linux 6.18.64, musl, BusyBox init, BusyBox ash, GRUB,
an initramfs for Live, Rescue, and installer environments, and ext4 for
installed systems. Installed user accounts use GNU Bash. The interface is
CLI-only, with independent VGA and serial login sessions. No systemd or
desktop environment is used.

The installed image also includes curl with HTTPS verification, nano, sudo,
OpenSSH disabled by default, Fastfetch, and `krn`, a signed full-system update
client. `krn` is not a general package manager. The release ISO supports BIOS
and x86_64 UEFI boot and offline installation.

## Requirements and limits

The supported release architecture is x86_64. BIOS and x86_64 UEFI are
supported; Secure Boot is not. A 64 MiB QEMU boot target is tested separately
for Live and installed systems. It is not a guarantee for all hardware,
installer operations, or optional services. QEMU does not establish physical
hardware compatibility. Wi-Fi, vendor firmware, and unusual devices remain
hardware-dependent and unqualified.

## Build and verification

Build from the repository root with `make -C distro check` followed by
`make -C distro iso`. The ISO is `distro/output/kerndd v1.iso`. Run
`KERNDD_SIGNING_KEY=/secure/path/release.key make -C distro test-all` to
exercise the QEMU suite, including signed update fixtures. Keep the private
key outside the repository and image. Build dependencies and test cases are
documented in [CONTRIBUTING.md](CONTRIBUTING.md).

## Release and updates

Release checksums are recorded in `distro/output/SHA256SUMS`. The production
update trust anchor is an Ed25519 public key in the installed system. The v1
image is configured to use the GitHub Releases download path, but the public
endpoint must be published and tested before updates can be described as
available. See [UPDATES.md](UPDATES.md).

## Licensing and attribution

blvcksyxx is the kerndd developer and maintainer. Linux and other upstream
components retain their original authorship, copyright, licenses, and notices.
See the root `COPYING` and `LICENSES/` for Linux licensing and
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for integrated userspace
components. No claim is made that third-party components are kerndd-authored.
