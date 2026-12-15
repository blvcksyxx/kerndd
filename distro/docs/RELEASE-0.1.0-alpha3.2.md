# kerndd 0.1.0-alpha3.2

Alpha3.2 fixes the installer confirmation stall and adds synchronized installer
interaction on VGA and serial, plus independent BusyBox login sessions on both
consoles for installed, Live, and Rescue environments.

## Changes

- Removed the synchronous `ping -c 1 -W 2 example.com` performed directly after
  user password confirmation. DHCP is now the immediate default; the installer
  no longer waits for DNS/network probing before showing its next screen.
- Kept BusyBox `chpasswd` and its configured crypt method. The installer shows
  an explicit password-hash progress message and displays an animated activity
  indicator while backend work has no output.
- Added a single PTY-backed console multiplexer. It mirrors the one ncurses UI
  and one backend between active `/dev/tty1` and `/dev/ttyS0`, accepting input
  from either terminal. An atomic `/run` directory lock prevents a second
  autologin process from launching another installer.
- Configured independent BusyBox getty sessions on `tty1` (Linux console) and
  `ttyS0` (VT100) for installed, Live, and Rescue environments. The installed
  sessions use normal BusyBox authentication; Live/Rescue retain their local
  root-shell behavior.
- Added BIOS/UEFI QEMU regression paths that start `-display gtk -serial stdio`
  and exercise cross-console installer input, installation, independent logins,
  multiline serial input, and history persistence.

## Verification

The complete `make -C distro test-all` regression suite passed against the final
alpha3.2 ISO. It covered BIOS and UEFI boot/install, VGA-only installation,
simultaneous VGA/serial Live and Rescue consoles, simultaneous installer and
installed-system sessions, authenticated independent sessions, multiline
serial input, persistent shell history after reboot, signed updates, SSH,
Fastfetch, networking, storage, and Live/installed boot at 512, 128, and 64 MiB.

In the dual-console install runs, the measured time from password-confirmation
submission to the next installer screen was 1.504 seconds under BIOS and 1.490
seconds under UEFI. The previous alpha3.1 BIOS serial run measured 5.037 seconds;
its blocking post-confirmation DNS/network probe was removed. The password hash
method was not changed.

These are QEMU results and do not establish physical hardware compatibility.
Secure Boot remains outside this release.
