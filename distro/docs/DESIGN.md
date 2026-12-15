# kerndd design

## Identity and visual style

kerndd v1 is an independent x86_64 Linux distribution developed and maintained
by blvcksyxx. The project website is <https://blvcksyxx.xyz> and the source
repository is <https://github.com/blvcksyxx/kerndd>. The interface uses a
restrained monochrome palette and the supplied kerndd branding assets.

The repository is also the Linux kernel fork. Upstream Linux source and its
build system remain at the repository root; distribution infrastructure stays
under `distro/`.

## System interface

- BusyBox init starts services and independent VGA and serial login sessions.
- BusyBox ash is the base shell; installed user accounts use Bash.
- Interactive installed logins show the welcome text and Fastfetch once.
  Non-interactive shells stay quiet. `KERNDD_NO_FASTFETCH=1` disables the
  automatic display.
- Live and Rescue provide local BusyBox shells without Fastfetch or SSH.
- Output is monochrome by default, with concise errors and an actionable hint.
- The installer is keyboard-driven and supports offline installation.

## Updates and services

`krn` checks signed update metadata and applies a verified system archive. It
is not a general package manager. Production signatures use the configured
Ed25519 trust anchor. The public repository URL is not operational until the
release assets are published and tested over HTTPS.

Optional services use explicit init scripts and BusyBox init. There is no
systemd dependency or `kd` service manager.

## Resource reporting

Measure and report the ISO, kernel, initramfs, installed filesystem, GRUB
payload, boot time, and memory separately. State the test environment and do
not infer physical hardware support from QEMU results.
