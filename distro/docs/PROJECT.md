# kerndd Project Specification

Status: initial specification, not an implementation guarantee.

The distribution build pipeline and bootable image are planned work. The
current bootstrap only provides a host dependency check; no kernel or target
userspace build is implemented yet.

## 1. Project identity

- Name: `kerndd` (working name until repository, domain, and trademark checks are completed).
- Type: independent, minimal Linux distribution.
- Primary users: system administrators, developers, and embedded-system users.
- Primary goal: provide a small, controllable Linux system for low-resource x86 machines and embedded x86 devices.
- Interface: CLI only. No desktop environment, X11, or Wayland in the base system.
- Visual language: monochrome black/white, restrained, technical, minimal.
- Documentation language: English.

kerndd is a standalone Linux distribution developed directly in its own fork of the upstream Linux kernel. The GitHub repository [`blvcksyxx/kerndd`](https://github.com/blvcksyxx/kerndd) is both the actual fork of [`torvalds/linux`](https://github.com/torvalds/linux) and the primary distribution repository; no separate Linux repository is used.

Keep the full upstream Linux source tree and its build infrastructure at the repository root, including the upstream root `Makefile`. All distribution-specific infrastructure belongs under `distro/`: build orchestration, root filesystem, musl and BusyBox integration, kernel configurations, package manager, service manager, installer, profiles, release scripts, and distribution documentation. Do not replace the kernel build system or copy the kernel source under `distro/`.

Keep the GitHub fork relationship and synchronize with a separate Git remote named `upstream` that points to `torvalds/linux`. Preserve upstream history and files while developing kerndd kernel changes in this same repository.

## 2. Supported targets

Initial targets:

- `x86_64`: primary development and first bootable prototype.
- `i686` / 32-bit x86: secondary target after the x86_64 prototype works.

The exact 32-bit CPU baseline must be checked against the selected upstream kernel's current Kconfig and the chosen compiler/toolchain. Do not claim 386/486 support. Current upstream x86 kernel configuration no longer targets 386/486-class CPUs; the i686 profile should be treated as a 686-class baseline unless verified otherwise.

Boot modes:

- Legacy BIOS through GRUB.
- UEFI through GRUB on supported x86_64 systems.
- Secure Boot is out of scope for the initial releases.

Important scope boundary: the first architecture targets are x86 and x86_64 only. Typical consumer routers frequently use ARM or MIPS, so the `router` profile in this project initially targets x86 router appliances and x86 embedded boards. ARM/MIPS support is not implied.

## 3. Resource goals

These are engineering targets to measure, not guaranteed requirements:

- Stretch goal: boot a minimal installed x86_64 system with 64 MB RAM in QEMU.
- Low-end target profile: systems with up to approximately 2 GB RAM; no artificial upper RAM limit is imposed.
- Desired compressed base rootfs size: investigate a 20-40 MB target. This is not the size target for the complete ISO.
- Measure kernel, initramfs, rootfs, installed size, ISO size, boot time, and idle memory separately.
- Do not claim that an image meets a target until it has been built and measured.

A minimal shell boot may fit a much smaller memory budget than the full installer, SSH server, Fastfetch, Bash, or router profile. Record each profile's own requirements.

## 4. Core technology choices

Initial direction:

- Kernel: upstream Linux source at the root of the `blvcksyxx/kerndd` GitHub fork, synchronized through a separate `upstream` remote. The first x86_64 prototype baseline is Linux 6.18.64, pinned to commit `fd7cfd39c88596fec816639ad83cbf3e9d316372` on the stable `linux-6.18.y` line; see [`distro/sources/kernel.lock`](../sources/kernel.lock).
- Distribution infrastructure: all kerndd build orchestration and distribution-specific files live under `distro/`; the kernel source remains at the repository root.
- Kernel modifications: configuration and small, documented patches in this same fork. Avoid maintaining large invasive changes and preserve upstream build infrastructure.
- C library: musl.
- Base userspace: BusyBox.
- Base shell: BusyBox `ash` for minimum footprint.
- Bash: optional package, not the default login shell in the minimal profile.
- Init: BusyBox init with simple `/etc/inittab` and init scripts.
- Bootloader: GRUB.
- Root filesystem: ext4 for installed systems.
- Initramfs: used for Live ISO, rescue environment, and installer startup.
- OverlayFS: optional for Live/rescue writable overlays, not required for normal installed boot.
- Device management: kernel devtmpfs and BusyBox `mdev` where suitable; avoid a full udev stack initially.
- Networking: BusyBox networking applets for the base system; additional tools as optional packages.
- SSH server: Dropbear as an optional package/profile component.
- Kernel logging: `dmesg` ring buffer and volatile diagnostics. No persistent log service enabled by default.
- Build system: project-owned Makefiles and scripts. Do not use Buildroot, OpenWrt, Yocto, or another distribution as the target-system base.
- Compiler: GCC and GNU binutils for the first implementation, unless measured tests justify another choice.
- Build host: Linux. Arch Linux is an acceptable development host, but kerndd must not inherit Arch packages, package databases, init configuration, or runtime dependencies.
- Cross compilation: separate host tools and target toolchains. Build the target toolchain from upstream sources using documented scripts as the project matures.
- Reproducible builds: a later milestone. First make builds deterministic in inputs and record versions; do not claim full bit-for-bit reproducibility before verifying it.

## 5. Boot and system behaviour

- GRUB starts the selected kernel and initramfs.
- Initramfs mounts required virtual filesystems and finds the real root filesystem for installed boot, or starts the Live/rescue environment.
- BusyBox init starts a small set of system scripts.
- Normal boot should be quiet by default. Do not show a custom splash or verbose progress screen in the initial design.
- On interactive login, print the existing kerndd ASCII branding before the shell prompt. The prompt should follow the conventional `root@kerndd:~#` format.
- Use conventional Linux paths and configuration locations such as `/etc`, `/usr`, `/var`, `/run`, `/proc`, `/sys`, and `/dev`.
- Do not implement a custom kernel API or custom shell.

## 6. System profiles

Profiles are package/feature selections built from one shared source tree:

- `minimal`: smallest practical bootable CLI system.
- `router`: x86 routing/network appliance profile; optional DHCP, firewall, SSH, and network utilities.
- `rescue`: Live/rescue tools for diagnostics and recovery.
- `server`: CLI server profile with optional SSH and administration tools.

Profiles must not duplicate the entire system. Each profile should declare its package set and produce a measured image.

## 7. Distribution-owned tools

### `kpk`

A small binary package manager with an intentionally small command surface. Proposed commands:

```sh
kpk install openssh
kpk remove bash
kpk update
kpk search python
kpk update-system
```

- Package file suffix: `.pkg`.
- Packages are binary; source builds happen in the project build pipeline.
- Repository metadata must declare package names, versions, architecture, dependencies, file lists, checksums, and signatures.
- Verify signed repository metadata and package integrity before installation.
- Use an established, reviewed signing mechanism; do not invent cryptography.
- Resolve dependencies only to the extent required by the initial repository. Keep the implementation small and testable.
- Full-system update is the intended user-facing update model. Rollback is not a first-release requirement.
- Do not implement `kpk` before a bootable base system exists. First document the package format and threat model.

### `kd service`

Proposed interface:

```sh
kd service start ssh
kd service stop ssh
kd service status ssh
```

Initially this should be a small command wrapper around BusyBox init scripts and pid/status handling. Do not create a long-running custom service manager daemon unless a measured requirement proves it necessary.

### `kd monitor`

A lightweight system monitor reading `/proc` and `/sys`, showing CPU, memory, processes, uptime, and network counters. It should not require a background daemon or a heavy framework.

### `kd network`

A small text interface for selecting an interface and configuring DHCP or a static address, gateway, and DNS. Keep it optional if its dependencies add too much to the minimal profile.

### Fastfetch

Use Fastfetch as an existing third-party tool/package, not as a kerndd-specific replacement. The repository already contains user-provided SVG/TXT branding assets according to the project owner. Inspect those files before changing anything. Preserve them, identify their intended use, and integrate them into the Fastfetch configuration and project branding where appropriate. Do not overwrite, regenerate, or rename them without a clear reason.

## 8. Installer and images

- Installer style: keyboard-driven TUI inspired by Archinstall, not a graphical installer.
- Offline installation: include the required base packages in the installation media.
- Online installation: allow downloading signed packages and metadata from the official GitHub release repository.
- The installer must be an optional environment and must not inflate the installed minimal profile unnecessarily.
- First deliverable image: bootable x86_64 ISO.
- Later: i686 ISO and, if useful, separate profile images.
- The website should link to GitHub Releases for ISO downloads rather than duplicating large release binaries in a static website repository.

## 9. Networking and hardware priorities

Prioritize kernel support and tests for:

- SATA storage.
- USB host controllers and USB storage.
- Common PCI/PCIe Ethernet adapters.
- Basic framebuffer/DRM console support, without adding a graphical stack.
- Serial console support for embedded diagnostics.
- NVMe where the hardware class supports it.

Wi-Fi support should be treated as hardware/firmware dependent. Do not claim universal compatibility. GPU support means usable text console/framebuffer support in the initial scope, not a complete desktop graphics stack.

## 10. CI and testing

- Use QEMU for both x86_64 and i686 boot tests.
- Use GitHub Actions for automated build and test jobs after local builds are working.
- Keep the first CI workflow small: dependency check, shell lint/static checks, build, ISO creation, QEMU boot smoke test, artifact upload.
- Record exact kernel, GCC, binutils, musl, BusyBox, GRUB, and package source versions.
- Test BIOS and UEFI separately when supported by the chosen QEMU firmware setup.
- Test minimal boot first. Test installer, network, package manager, and profiles in later stages.
- No claim of hardware compatibility based on QEMU alone.

## 11. Branding and documentation

- Visual style: minimal technological, monochrome black and white.
- Terminal output: monochrome by default.
- Boot: quiet, without a custom progress UI.
- Login: display the existing ASCII logo at each interactive login, then show the standard shell prompt.
- Website/docs: clear, reference-oriented structure inspired by Arch Wiki. Do not copy Arch Wiki text or branding.
- Documentation must be English-first.
- The user has supplied SVG and TXT assets in the repository for the logo/Fastfetch/related branding. Inspect and preserve these assets before creating alternatives.

## 12. Licensing

- Original kerndd-authored tools and scripts may use MIT.
- Third-party components keep their original licenses and notices. Linux kernel source remains under its own GPL-2.0-only licensing terms; BusyBox and other components retain their respective licenses.
- Maintain [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) as userspace components are integrated, and include required license texts/notices in distribution images.
- Never describe the entire distribution or bundled third-party source as MIT-only.

## 13. Development milestones

1. Repository audit and documentation: inspect existing assets, record architecture decisions, create build skeleton. (Complete.)
2. Fork integration: place distribution infrastructure under `distro/` in the `blvcksyxx/kerndd` Linux fork while preserving kernel files and history; configure upstream synchronization. (Complete.)
3. Kernel baseline selection: select and pin the Linux 6.18.64 stable release for the first x86_64 prototype. (Complete; see [`distro/sources/kernel.lock`](../sources/kernel.lock).)
4. x86_64 bootstrap: build the kernel using its preserved root build system and integrate musl, BusyBox, rootfs, and the distribution pipeline under `distro/` to produce a QEMU-bootable minimal image.
5. Stable first boot: initramfs, ext4 root, login, console, basic storage and networking.
6. ISO/Live/rescue: GRUB BIOS/UEFI paths and a minimal Live environment.
7. Installer: offline installation first, then signed online package retrieval.
8. Package infrastructure: `.pkg` metadata, repository index, signatures, `kpk` MVP.
9. Profiles and diagnostics: `kd service`, `kd monitor`, `kd network`, profile image budgets.
10. i686: separate toolchain/configuration/build and QEMU test.
11. CI and releases: build artifacts, QEMU smoke tests, checksums, signed metadata, GitHub Releases.

## 14. Non-goals for the first prototype

- ARM or MIPS support.
- Desktop environment, X11, Wayland, browser, or graphical application stack.
- Secure Boot.
- Custom kernel APIs or extensive kernel rewrites.
- Custom shell.
- Own package manager before the first bootable image.
- Custom service-manager daemon.
- Universal Wi-Fi/GPU driver guarantee.
- Guaranteed 64 MB support for every profile.

## 15. Definition of first success

The first boot success criterion is met only when a clean x86_64 image built from the kerndd repository boots in QEMU, reaches a login prompt, starts BusyBox init successfully, and provides a working shell. Include the exact build command, QEMU command, logs, and measured artifact sizes. Do not claim boot success based only on generated source files.
