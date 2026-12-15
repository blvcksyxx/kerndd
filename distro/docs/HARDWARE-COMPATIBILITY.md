# x86_64 hardware compatibility

kerndd v1 targets x86_64 PCs. Its kernel configuration includes support for
PCI, AHCI/SATA, virtio block devices, USB mass storage, GPT, ext4, FAT,
ISO9660, Intel e1000/e1000e Ethernet, virtio networking, and common Realtek
PCI Ethernet controllers. DHCP uses BusyBox networking tools.

This describes configured drivers, not a guarantee for every device. Wi-Fi,
vendor firmware, unusual storage controllers, Secure Boot, and physical
hardware compatibility have not been qualified by QEMU tests. The initial
console keyboard layout is US. QEMU results do not establish physical device
support.
