#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
kernel_out=$root/distro/build/kernel
install_path=$root/distro/build/sysroot/usr

[ -f "$kernel_out/.config" ] || { printf 'kernel configuration is missing; run make -C distro kernel.\n' >&2; exit 1; }
mkdir -p "$install_path"
make -C "$root" O="$kernel_out" INSTALL_HDR_PATH="$install_path" headers_install
[ -s "$install_path/include/linux/version.h" ]
[ -s "$install_path/include/asm/unistd.h" ]
printf 'installed Linux %s UAPI headers under %s/include\n' \
	"$(make -s -C "$root" kernelversion)" "$install_path"
