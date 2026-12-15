# kerndd 0.1.0-alpha3.1

This maintenance release preserves the Linux 6.18.64 x86_64 prototype and
alpha3 userspace while reducing duplicate boot payloads and simplifying
console selection.

## Changes

- Set root `HOME` to `/root` before choosing the ash or Bash history file. Root
  and regular users retain separate history files with mode 0600. Bash appends
  and flushes history at each prompt; BusyBox ash saves accepted commands as
  they are entered.
- Verify Bash and ash history after an actual installed-system reboot, including
  command recall with the Up and Down keys.
- Keep one Live, Install, and Rescue GRUB entry and select a single VGA or
  serial login reader according to available display hardware.
- Build a minimal installer initramfs and avoid embedding a duplicate copy of
  the installed root archive.
- Install the GRUB module closure needed by BIOS, UEFI, ext4, GPT, ISO9660,
  Linux boot, console output, and recovery. Keep the monochrome menu and
  required license notices.
- Improve VGA installer test timing, graphical GRUB keyboard selection, and
  intentional guest reboot handling.

## Artifacts

- ISO: `distro/output/kerndd-0.1.0-alpha3.1-x86_64.iso`
- Exact size: 55,771,136 bytes
- SHA-256: `953253d3c5126adf86c7e2d83f37f68a0c53fe066607efb7c8eeb2439aae7f39`
- Linux image: 11,998,208 bytes
- Live initramfs: 927,780 bytes
- Installer initramfs: 5,008,492 bytes
- Compressed installed root archive: 19,518,638 bytes

Compared with the preserved alpha3 ISO (113,836,032 bytes), alpha3.1 is
58,064,896 bytes smaller, a 51.0% reduction. The alpha1, alpha2, and alpha3
ISO files remain present.

## Footprint measurements

- The `/boot/grub` ISO payload went from 340 files / 24,474,866 bytes in alpha3
  to 49 files / 17,358,039 bytes in alpha3.1. The payload is 7,116,827 bytes
  smaller (29.1%); the 16 MiB UEFI El Torito image remains required.
- Alpha3's copied GRUB module tree occupied 42,818,928 bytes. The installed
  alpha3.1 `/boot/grub` occupied 2,720 KiB (2,785,280 bytes), across 91 files,
  in both BIOS and UEFI QEMU installations.
- Installed root usage measured 62.1 MiB on a 1.4 GiB ext4 root filesystem,
  compared with approximately 118.8 MiB reported for alpha3.
- With 512 MiB assigned to QEMU, `free -m` reported 476 MiB total and 12 MiB
  used at the measured login. BusyBox `top` reported 24,464 KiB used, including
  kernel and cached memory.

## Verification

`KERNDD_SIGNING_KEY` was set to the owner-provided private key path in the
calling shell; the key itself is not included in the repository or ISO.

- `make -C distro test-all` completed with exit status 0 against the exact ISO.
  It passed signed repository generation and rejection cases; BIOS and UEFI
  Live boots; BIOS Rescue; BIOS and UEFI installation and installed boot; VGA
  keyboard installation with VGA and serial boots; DHCP/network; virtual
  storage; and Live plus installed boots at 512, 128, and 64 MiB.
- The installed-system integration checks exercised Bash and ash history
  persistence and arrow-key recall across reboot, multiline serial paste,
  writable root and home filesystems, DHCP DNS renewal, HTTPS curl, OpenSSH
  public-key authentication and SCP/SFTP, Fastfetch, nano, sudo, `free -m`,
  signed update verification, kernel payload preservation, optimized GRUB
  boot/recovery paths, downgrade rejection, and interrupted-update rollback.
- After adding explicit kernel/GRUB assertions to the test harness, a targeted
  BIOS install/update/reboot test passed and verified Linux 6.18.64 booted via
  the installed GRUB configuration. A targeted UEFI installation also passed
  with GRUB footprint reporting enabled.
- `make -C distro check`, shell/Python syntax checks, `git diff --check`, and
  `sha256sum -c` in `distro/output/` passed.

All boot and installation results are from QEMU. No physical hardware
compatibility or Secure Boot test is claimed. One extra BIOS rerun encountered
a transient login-prompt timeout after root-shell logout; a subsequent BIOS
rerun passed, and the aggregate suite completed successfully.
