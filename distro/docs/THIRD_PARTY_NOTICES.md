# Third-party notices

Third-party components retain their original copyright notices, licenses, and
required attributions. Exact source versions and checksums for the v1 build are
listed in [`../sources/components.lock`](../sources/components.lock).

Linux kernel licensing and copyright notices are documented by the repository
root [`COPYING`](../../COPYING) and `LICENSES/` directory. This distribution
does not claim authorship of Linux or other upstream components.

Userspace components and their required license notices must be recorded here
when they are integrated. The v1 image includes the components listed below;
the corresponding license texts are installed under
`/usr/share/licenses/kerndd/` and included on the ISO under `docs/licenses/`.

| Component | License / notice | Runtime use |
| --- | --- | --- |
| musl | MIT; `musl-COPYRIGHT` | Target libc and dynamic loader. |
| BusyBox | GPL-2.0; `BusyBox-LICENSE` | Static base utilities, ash, and init. |
| e2fsprogs | Mixed; upstream notices | Filesystem utilities. |
| dosfstools | GPL-3.0-or-later; `dosfstools-COPYING` | FAT filesystem tools. |
| util-linux | Mixed; upstream notices | `sfdisk` and installer utilities. |
| GNU GRUB | GPL-3.0-or-later; `GRUB-COPYING` | BIOS and UEFI bootloader. |
| OpenSSL | Apache-2.0; `OpenSSL-LICENSE.txt` | TLS and Ed25519 support. |
| curl | curl license; `curl-COPYING` | HTTPS transfers, linked with target musl. |
| GNU Bash | GPL-3.0-or-later; `Bash-COPYING` | Installed user login shell. |
| ncurses | ncurses license; `ncurses-COPYING` | Installer UI and nano terminal support. |
| GNU nano | GPL-3.0-or-later; `nano-COPYING` | Text editor. |
| sudo | sudo license; `sudo-LICENSE.md` | Privilege escalation with password policy. |
| Mozilla CA bundle | MPL-2.0; `MPL-2.0.txt` | HTTPS certificate validation. |
| zlib | zlib license; `zlib-LICENSE` | OpenSSH compression support. |
| OpenSSH | BSD-style; `OpenSSH-LICENCE` | Optional SSH client and disabled-by-default server. |
| Fastfetch | MIT; `Fastfetch-LICENSE` | Installed login system information. |
| kerndd `krn` updater | kerndd project code | Ed25519-verified full-system updates. |

BusyBox, Bash, nano, OpenSSH, Fastfetch, and installer utilities are statically
linked to musl where applicable. Curl and sudo use the target musl runtime;
curl links OpenSSL statically. Host-only build and ISO mastering tools are not
target runtime components and retain their host package licenses.
