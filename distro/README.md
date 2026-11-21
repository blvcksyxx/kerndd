# kerndd distribution

kerndd is a minimal, CLI-only Linux distribution developed in this Linux
kernel fork. The upstream kernel source and build system remain at the
repository root. Distribution build orchestration, documentation, assets,
userspace integration, profiles, and release infrastructure live under this
`distro/` directory.

This repository contains the upstream Linux kernel and distribution
specifications. The distribution bootstrap currently provides host dependency
checks; the kernel, userspace build pipeline, and bootable image are not yet
implemented.

Start with [the project specification](docs/PROJECT.md),
[the roadmap](docs/ROADMAP.md), and [contributor guide](docs/CONTRIBUTING.md).
