# kerndd v1

kerndd v1 is the first public x86_64 release of the independent kerndd Linux
distribution. It is developed and maintained by blvcksyxx.

## System

- Distribution release: kerndd v1 (`VERSION_ID=1`)
- Kernel: Linux 6.18.64
- Architecture: x86_64
- Userspace: musl, BusyBox init and ash, GNU Bash for installed users
- Boot: GRUB for legacy BIOS and x86_64 UEFI
- Filesystem: ext4 for installed systems

The image provides Live and Rescue environments, an offline installer,
independent VGA and serial consoles, curl, nano, sudo, OpenSSH, Fastfetch, and
the signed `krn` update client. The Live shell provides `krn install`;
installed-system Ethernet starts DHCP asynchronously and retries after link
or client interruption. OpenSSH is disabled by default.

## Installation

Boot the ISO and select **Install kerndd v1**, or run `krn install` from the
Live shell. The installer erases the selected disk after an exact device-path
confirmation. It creates a GPT partition layout, an EFI System Partition, and
an ext4 root filesystem. Back up data before installation. See
`INSTALLATION.md` on the ISO or the full installation guide in the source
repository.

## Downloads and checksums

Download the ISO and verify it against the `kerndd v1.iso` entry in
`SHA256SUMS` from the release page. The source repository is
<https://github.com/blvcksyxx/kerndd>; the project website is
<https://blvcksyxx.xyz>.

## Updates

The image contains an Ed25519 trust anchor and is configured for the GitHub
Releases URL. Signed update metadata and artifacts must be available at that
endpoint before `krn upgrade` can retrieve production updates. Refer to
`UPDATES.md` for the format and verification model.

## Licensing

Linux and third-party components retain their original licenses and notices.
The kernel's notices are in the source repository root `COPYING` and
`LICENSES/`. Userspace notices are included in `/usr/share/licenses/kerndd/`
and listed in `THIRD_PARTY_NOTICES.md`. blvcksyxx is credited as kerndd's
developer and maintainer, not as the author of upstream software.

## Known limitations

- Only x86_64 is included. Secure Boot is not supported.
- Wi-Fi, unusual devices, and physical hardware compatibility are not
  universally qualified; QEMU results do not prove hardware compatibility.
- 64 MiB is a QEMU test target, not a universal minimum for every operation.
- The update repository is not operational until its public endpoint is
  published and verified.
