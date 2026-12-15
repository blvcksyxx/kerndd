# kerndd 0.1.0-alpha2

This experimental x86_64 release is built on Linux 6.18.64, musl, BusyBox,
GRUB, and an ext4 installed root. It adds Bash for installed user accounts,
OpenSSL-backed curl with CA validation, nano, password-authorized sudo, and
expanded BusyBox applets. The ISO provides separate small Live/Rescue and
installer initramfs images. The Live environment includes the offline disk
tools; the installed root filesystem is carried as a compressed tar archive.

## Alpha1 defects addressed

- The installed root was left read-only because startup did not establish and
  verify read-write state before services. `rcS` now remounts `/` read-write
  and checks `/proc/mounts`; on failure it disables networking and normal
  login and enters `sulogin`.
- DHCP leases did not populate DNS configuration. The BusyBox `udhcpc` hook
  now applies the leased address and default route and atomically writes the
  lease-provided DNS servers on both `bound` and `renew`. Startup waits for
  route and resolver state but continues offline if DHCP is unavailable.
- Installer startup could lack a usable VGA console. Installer init now has
  local tty1 and serial gettys, with separate VGA and serial GRUB entries.
- The old BusyBox profile omitted common utility options and ash editing
  support. The profile enables the tested filesystem, network, process,
  storage, shell-history, line-editing, and completion features. Installed
  users receive Bash; root and recovery retain ash.
- The prompt previously exposed a literal `\\w`. Interactive prompts now use
  the configured shell's prompt expansion for the current working directory,
  and the existing monochrome kerndd logo is printed at login.
- The original 64 MiB boot failure came from GRUB's contiguous allocation of
  the kernel's 41.6 MiB initialization region at 16 MiB. The x86_64 config
  disables `KALLSYMS_ALL`, debugfs, and ftrace, and selects frame-pointer
  unwinding while keeping `KALLSYMS`. The kernel-reported initialization
  region is now 31.6 MiB. Required AHCI/virtio storage, Ethernet, ext4,
  ISO9660, EFI, and serial console support remain enabled.

## Artifacts

- ISO: `distro/output/kerndd-0.1.0-alpha2-x86_64.iso`
- SHA-256: `fb01621c891bef342c1e78ae34760a7c04c356faf6bb723fd7bda45cfcd1e5aa`
- ISO size: 85,852,160 bytes
- Kernel image: 11,998,208 bytes
- Live initramfs: 925,414 bytes
- Installer initramfs: 23,573,716 bytes
- Compressed installed root archive: 23,630,791 bytes
- Uncompressed installed root archive: 65,648,640 bytes

The exact pinned source versions and checksums are in
[`../sources/components.lock`](../sources/components.lock) and the generated
`distro/output/BUILD-MANIFEST.txt`. Third-party notices and license texts are
kept with the distribution.

## Test record

The following checks were run against the ISO whose checksum is listed above:

- `make -C distro check`: passed.
- `make -C distro fetch`: all pinned archives verified.
- Shell syntax checks, Python bytecode compilation, `git diff --check`, and
  `sha256sum -c distro/output/SHA256SUMS`: passed.
- `make -C distro test-all`: passed against this exact ISO. BIOS Live, UEFI
  Live, Rescue, BIOS installation/installed boot, UEFI installation/installed
  boot, interactive VGA installation, DHCP, storage, and the 512/128/64 MiB
  Live and installed-system matrix all passed.
- At all three memory sizes, installed-system checks verified automatic
  read-write ext4 root, writable user home, file persistence after reboot,
  DHCP address/default route/DNS and renewal, root/user authentication,
  BusyBox utilities, shell prompt and history, terminal input/tab completion,
  Bash history and dynamic prompt, nano editing, password-protected sudo,
  HTTPS with certificate validation, and graceful shutdown.
- At 64 MiB, guest `free -m` reported 35,220 KiB total; a `top` sample reported
  17,204 KiB used and 18,016 KiB free. At 128 MiB the corresponding total was
  100,612 KiB, and at 512 MiB it was 487,104 KiB. These are guest snapshots,
  not peak-memory measurements.

## Limitations

- The installer initramfs itself was validated at 512 MiB; the 64 MiB tests
  cover the small Live image and installed system, not running the full
  installer within 64 MiB.
- QEMU tests cover virtual BIOS/UEFI, e1000 networking, and virtual storage;
  they do not establish physical hardware compatibility.
- The password-protected root shell and installer are for isolated QEMU
  development testing. This alpha image is not suitable for deployment or
  public distribution. Secure Boot and non-US console layouts are unsupported.
