# kerndd 0.1.0-alpha3

This x86_64 prototype is built on Linux 6.18.64, musl, and BusyBox. It keeps
the upstream Linux source tree and build system at the repository root, with
distribution infrastructure under `distro/`.

## Included

- BIOS and UEFI GRUB boot, a minimal Live system, Rescue mode, and an offline
  keyboard-driven installer with both VGA and serial interfaces.
- ext4 installed root, user authentication, writable home directories, DHCP
  address/route/DNS configuration, and persistent files across reboot.
- Improved ash and Bash interactive use, including history, completion,
  multiline console input, and dynamic prompts. BusyBox `free -m` reports MiB.
- `krn` signed full-system updater and repository generator using Ed25519.
  The HTTPS repository URL is configured locally; no production endpoint is
  deployed by this release. The public trust key is embedded in `krn`; the
  private signing key is not included in source, build outputs, or the ISO.
- Pinned OpenSSH with public-key authentication, persistent generated host
  keys, remote root login disabled, and the daemon disabled by default.
- Pinned Fastfetch with the existing monochrome kerndd logo, available as an
  explicit command and not started automatically.

## Verification

`KERNDD_SIGNING_KEY=<private-key-path> make -C distro test-all` passed against
the alpha3 ISO. It exercised signed repository generation, BIOS and UEFI Live
boot, Rescue, BIOS and UEFI installation, VGA installer input, SSH public-key
login and file transfer, signed update success/rejections/recovery, DHCP,
virtual storage, and Live plus installed BIOS boots at 512, 128, and 64 MiB.

The 64 MiB result applies to the minimal Live and installed system boots. It
does not establish that the installer or every optional profile fits in that
memory budget. QEMU results do not prove compatibility with physical hardware.

Alpha1 and alpha2 ISO artifacts remain preserved in `distro/output/`.
