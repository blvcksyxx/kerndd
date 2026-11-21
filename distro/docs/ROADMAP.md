# kerndd roadmap

The project architecture and requirements live in [PROJECT.md](PROJECT.md).
Contributor guidance is in [CONTRIBUTING.md](CONTRIBUTING.md).

`blvcksyxx/kerndd` is the actual GitHub fork of `torvalds/linux` and the
distribution repository. Keep upstream kernel source and build infrastructure
at the repository root. Put distribution-owned infrastructure under
`distro/`. Preserve the kernel root Makefile, all existing kernel files, Git
history, and the fork relationship. Use a separate `upstream` remote for
synchronization with `torvalds/linux`.

1. **Safe fork integration (complete):** preserve the kernel fork and its
   history, place distribution infrastructure under `distro/`, and establish
   upstream synchronization.
2. **x86_64 bootstrap:** use the upstream kernel build system and place
   distribution orchestration, kernel configuration, musl, BusyBox, rootfs,
   and image build steps under `distro/`.
3. **Stable first boot:** add initramfs, ext4 root support, login, console,
   storage, and basic networking.
4. **ISO, live, and rescue:** add GRUB BIOS/UEFI boot paths and a minimal live
   environment.
5. **Installer:** deliver offline installation, followed by signed online
   package retrieval.
6. **Package infrastructure:** specify package metadata and signatures, then
   build the `kpk` MVP.
7. **Profiles and diagnostics:** add profiles and the `kd` tools, with measured
   resource budgets.
8. **i686:** add a separate 686-class build after x86_64 is stable.
9. **CI and releases:** automate builds, QEMU smoke tests, artifacts,
   checksums, and signed metadata.

Do not replace the Linux kernel build infrastructure with distribution-owned
orchestration. Do not mark milestones complete without running and recording
their required checks.
