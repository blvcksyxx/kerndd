# kerndd 0.1.0-alpha1

This is an experimental x86_64 alpha release. It provides a BIOS/UEFI Live and
Rescue ISO and an offline installer for GPT, FAT32 EFI, and ext4 systems.

The release is not stable or production-ready. Hardware support is limited to
the drivers and virtual devices listed in
[Hardware compatibility](HARDWARE-COMPATIBILITY.md). Authentication, BIOS and
UEFI boot, network DHCP, storage, and installation claims must be based on the
actual logs under `distro/output/` for this build.
