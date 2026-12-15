# Install kerndd v1

Boot `kerndd v1.iso` in legacy BIOS or x86_64 UEFI mode and choose **Install
kerndd v1**. The installer runs offline from the ISO. It lists available
disks, asks for the complete device path, and requires the matching
`ERASE /dev/<device>` confirmation before changing the selected disk. The
selected disk is repartitioned and all existing data on it is destroyed.

From the Live root shell, the same installer can be started with `krn install`.
This uses the same synchronized VGA/serial interface and installation
backend as the GRUB entry.

The installer creates a GPT BIOS boot partition, a 512 MiB FAT32 EFI System
Partition, and an ext4 root partition. It installs BIOS and removable-media
UEFI GRUB loaders. It asks for a hostname, timezone, keyboard layout, root
password, and primary user credentials. Password input is hidden. The user is
added to `wheel`; sudo requires that user's password. The installed system
provides separate VGA (`/dev/tty1`) and serial (`/dev/ttyS0`) login sessions.

The installed root filesystem is mounted read-write. Ethernet interfaces are
discovered from the system and configured with DHCP in the background. Leases
set the address, default route, and DNS resolver; the DHCP client renews leases
and the service retries after a client exit or link recovery. Boot and local
login do not wait for a lease. The initial keyboard layout is US; timezone
input uses the POSIX `TZ` format, with `UTC` as the default.

Live and Rescue provide local root shells for diagnostics. OpenSSH is not
started in either environment. Use disposable virtual disks to test
installation, and remove the ISO before rebooting into the installed system.
Back up any data on the selected disk before installation.
