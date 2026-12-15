#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
release=$(cat "$root/distro/VERSION")
sysroot=$root/distro/build/sysroot
compiler=$sysroot/usr/bin/musl-gcc
source=$root/distro/installer/installer-ui.c
output=$root/distro/build/installer/installer-ui
console_mux=$root/distro/build/installer/console-mux
temporary=$output.tmp.$$
temporary_mux=$console_mux.tmp.$$
trap 'rm -f "$temporary" "$temporary_mux"' 0
trap 'exit 1' HUP INT TERM

[ -x "$compiler" ] || { printf 'musl compiler is missing; run make -C distro musl.\n' >&2; exit 1; }
[ -s "$sysroot/usr/lib/libncursesw.a" ] || { printf 'target ncurses is missing; run make -C distro extra-userspace.\n' >&2; exit 1; }
mkdir -p "$(dirname "$output")"
$compiler -Os -static -D_BSD_SOURCE -DNCURSES_WIDECHAR -DKERNDD_RELEASE=\"$release\" \
	-I"$sysroot/usr/include" "$source" -L"$sysroot/usr/lib" \
	-lncursesw -o "$temporary"
$compiler -Os -static "$root/distro/installer/console-mux.c" -o "$temporary_mux"
readelf -h "$temporary" | grep -q 'Class:.*ELF64'
readelf -h "$temporary" | grep -q 'Machine:.*X86-64'
if readelf -l "$temporary" | grep -q 'INTERP'; then
	printf 'installer UI unexpectedly has a dynamic interpreter.\n' >&2
	exit 1
fi
chmod 755 "$temporary"
mv "$temporary" "$output"
chmod 755 "$temporary_mux"
mv "$temporary_mux" "$console_mux"
trap - 0
printf 'built static musl/ncurses installer UI: %s\n' "$output"
