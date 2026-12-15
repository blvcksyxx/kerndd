# kerndd v1

kerndd is an independent, minimal x86_64 Linux distribution developed by
**blvcksyxx**. Visit [blvcksyxx.xyz](https://blvcksyxx.xyz).

The distribution uses Linux 6.18.64. The upstream Linux source and build
system remain at the repository root, with kerndd sources and documentation
under [distro/](distro/README.md). Linux kernel authorship and licensing remain
with the upstream contributors.

## Release

- [Download kerndd v1](https://github.com/blvcksyxx/kerndd/releases/tag/v1)
- x86_64, BIOS and UEFI, with a 53.19 MiB ISO
- 64 MiB minimum tested RAM for Live and installed QEMU boots
- Bash, BusyBox, musl, OpenSSH and Fastfetch
- Automatic Ethernet DHCP and signed system updates through `krn`

## Install

Download `kerndd v1.iso` and verify it against the release checksum. Boot the
ISO and select **Install kerndd v1**, or run `krn install` from the Live shell.
Installation erases the selected disk. Back up its contents first.

## Build and test

On a Linux build host, install the dependencies reported by the check and run

```sh
make -C distro check
make -C distro iso
make -C distro test-all
```

The QEMU suite exercises boot, installation, consoles, networking, storage and
low-memory configurations. Signed-update tests require
`KERNDD_SIGNING_KEY` to point to the maintainer's private key outside the
repository. See [build instructions](distro/docs/CONTRIBUTING.md) and
[signed updates](distro/docs/UPDATES.md).

## Limitations

Physical hardware compatibility, Wi-Fi and Secure Boot remain unverified.
The 64 MiB result applies to tested QEMU configurations.

## Licensing

The Linux kernel retains its upstream licensing in [COPYING](COPYING) and
[LICENSES](LICENSES/). Third-party userspace licenses and notices are listed in
[distro/docs/THIRD_PARTY_NOTICES.md](distro/docs/THIRD_PARTY_NOTICES.md).
