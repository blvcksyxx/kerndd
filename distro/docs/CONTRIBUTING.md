# Build and test kerndd

## Source layout

The repository root contains the upstream Linux source tree and build system.
Distribution-owned source, build scripts, root filesystem, installer, and
release tooling belong under `distro/`. Keep upstream source, history, and
license files intact.

## Build host

Use a supported Linux host with the tools checked by `make -C distro check`.
That target reports missing packages and checks shell and Python syntax. Source
archives are version-pinned and checksum-verified by the fetch target.

## Build and test

Run commands from the repository root:

```sh
make -C distro check
make -C distro iso
```

The ISO path is `distro/output/kerndd v1.iso`. QEMU regression tests use
disposable virtual disks under the ignored `distro/build/` directory. To run
the complete suite, including signed update integration, provide the
owner-controlled release key outside the repository:

```sh
KERNDD_SIGNING_KEY=/secure/path/release.key make -C distro test-all
```

The test suite covers BIOS and UEFI, installation, VGA and serial consoles,
Live and Rescue, networking, storage, and memory configurations. QEMU does not
prove physical hardware compatibility. Do not test destructive installation
against a host disk.

## Code and documentation

Use POSIX `sh` unless Bash is required. Quote shell expansions, validate
external input, and propagate failures. Pin third-party source versions and
verify checksums. Keep docs concise and distinguish measured results from
targets. Preserve third-party license notices and credit upstream authors
accurately; blvcksyxx is the kerndd developer and maintainer.
