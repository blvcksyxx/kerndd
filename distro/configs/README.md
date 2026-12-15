# Prototype configuration notes

## Linux x86_64

`x86_64.config` is based on the upstream Linux 6.18.64 `x86_64_defconfig`.
The kerndd prototype intentionally disables `CONFIG_DEBUG_KERNEL`,
`CONFIG_ACPI_DEBUG`, `CONFIG_PM_DEBUG`, and `CONFIG_CGROUP_DEBUG`; those
diagnostic features are not needed for the minimal boot target. It also
disables `CONFIG_LOCALVERSION_AUTO` and passes an explicitly empty
`LOCALVERSION` to the kernel build, so Git state in the distribution repository
cannot change the reported kernel release. Required x86_64,
initramfs, gzip decompression, serial console, devtmpfs, and storage/network
support remain enabled.

## BusyBox

`busybox.config` is an allnoconfig-derived static musl build for the prototype.
It keeps BusyBox `ash` and init, init-table support, mount/umount, hostname,
readlink, core filesystem and shell tools, uname, dmesg, and reboot. The QEMU
test also depends on `cat` to inspect PID 1. Optional applets remain disabled
unless a later profile documents a concrete need.
