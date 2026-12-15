# kerndd v1

kerndd is an independent x86_64 Linux distribution maintained by **blvcksyxx**.
It is developed in the `blvcksyxx/kerndd` fork of Linux. The upstream kernel
source and build system remain at the repository root; distribution code and
build orchestration live in `distro/`.

- Website: <https://blvcksyxx.xyz>
- Source repository: <https://github.com/blvcksyxx/kerndd>
- Release: kerndd v1 (`VERSION_ID=1`)
- Kernel: Linux 6.18.64
- Base: musl, BusyBox init, BusyBox ash; installed user accounts use Bash.

## Features

- BIOS and UEFI boot through GRUB, with Live, Rescue, and offline installation.
- ext4 installed systems, with independent VGA and serial consoles.
- Fastfetch login display using the supplied kerndd text logo.
- curl with HTTPS certificate verification, nano, sudo, OpenSSH, and `krn`
  signed system updates.
- Monochrome text interface; no desktop environment or systemd.

## Requirements

The release targets x86_64 PCs. A 64 MiB QEMU boot is a tested low-memory
target for Live and installed environments; the installer and optional tools
may need more memory on physical systems. BIOS or x86_64 UEFI is required.
Wi-Fi, Secure Boot, and broad physical hardware compatibility are not
qualified. QEMU tests do not establish physical hardware support.

## Installation

Download `kerndd v1.iso` and its `SHA256SUMS` entry from the release page.
Boot the ISO and run `krn install` from the Live shell, or select **Install
kerndd v1** in GRUB. The offline installer erases the selected disk after
requiring the exact device confirmation. Back up all data first. It creates a
GPT layout, an EFI system partition, and an ext4 root filesystem, and installs
BIOS and UEFI GRUB loaders. VGA and serial consoles remain independently
available after installation.

Live and installed systems display separate welcome messages. The installed
system configures Ethernet with DHCP in the background, including DNS, lease
renewal, and link recovery; boot remains usable when no network is present.

See [Installation](docs/INSTALLATION.md) for details. Use disposable virtual
disks when testing the installer.

## Build and test

On a supported Linux build host, install the dependencies listed by
`make -C distro check`, then run from the repository root:

```sh
make -C distro check
make -C distro iso
```

The ISO is written to `distro/output/kerndd v1.iso`. Run the QEMU regression
suite with:

```sh
KERNDD_SIGNING_KEY=/secure/path/release.key make -C distro test-all
```

The key is needed to exercise signed updates; it is never copied into the
image. See the [build and test instructions](docs/CONTRIBUTING.md).

## System updates

Use `sudo krn upgrade` to check for a signed full-system update. The client
verifies Ed25519 metadata and the artifact digest before applying an update.
The v1 image is configured for the GitHub Releases download path, but the
public endpoint must be published and tested before updates can be considered
available. Details are in [Signed updates](docs/UPDATES.md).

## SSH

OpenSSH is installed but disabled by default. Enable it only after installing
an administrator-controlled public key. Root SSH login and password-based SSH
authentication are disabled. See [OpenSSH](docs/OPENSSH.md).

## Licensing

The Linux kernel and third-party components retain their original licenses and
notices. Kernel licensing is documented in the repository root `COPYING` and
`LICENSES/`; userspace notices are listed in
[`docs/THIRD_PARTY_NOTICES.md`](docs/THIRD_PARTY_NOTICES.md) and shipped with
the image. kerndd-authored distribution code is credited to blvcksyxx.

## Known limitations

- x86_64 is the only supported architecture; i686 is not included.
- Secure Boot, Wi-Fi, and physical hardware compatibility have not been
  qualified.
- The updater endpoint is not available until the release repository is
  published and verified over HTTPS.
- 64 MiB is a measured QEMU target, not a universal requirement for all
  machines or workloads.
