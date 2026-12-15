#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
downloads=$root/distro/downloads
srcroot=$root/distro/build/src
build=$root/distro/build/busybox
sysroot=$root/distro/build/sysroot
kernel_out=$root/distro/build/kernel
version=$(awk '$1 == "busybox" {print $2}' "$root/distro/sources/components.lock")
expected_hash=$(awk '$1 == "busybox" {print $4}' "$root/distro/sources/components.lock")
archive=$downloads/busybox-$version.tar.bz2
src=$srcroot/busybox-$version
config=$root/distro/configs/busybox.config
stamp=$build/.kerndd-build-key
temporary_source=$srcroot/.busybox-$version.extract.$$
temporary_binary=$sysroot/bin/.busybox.$$
temporary_stamp=$stamp.tmp.$$
key_inputs=$build/.kerndd-inputs.$$
header_list=$build/.kerndd-headers.$$.list
header_sorted=$build/.kerndd-headers.$$.sorted
header_checksums=$build/.kerndd-headers.$$.checksums

mkdir -p "$srcroot" "$build" "$sysroot/bin"
cleanup() {
	rm -rf "$temporary_source"
	rm -f "$temporary_binary" "$temporary_stamp" "$key_inputs" \
		"$header_list" "$header_sorted" "$header_checksums"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

archive_hash=$(sha256sum "$archive" | awk '{print $1}')
[ "$archive_hash" = "$expected_hash" ] || {
	printf 'BusyBox archive checksum mismatch; run make -C distro fetch\n' >&2
	exit 1
}
compiler_version=$(gcc --version | sed -n '1p')
[ -d "$sysroot/usr/include" ] || { printf 'target headers are missing; run make -C distro uapi.\n' >&2; exit 1; }
find "$sysroot/usr/include" -type f -print > "$header_list"
LC_ALL=C sort "$header_list" > "$header_sorted"
while IFS= read -r header; do sha256sum "$header"; done < "$header_sorted" > "$header_checksums"
header_hash=$(sha256sum "$header_checksums" | awk '{print $1}')
{
	sha256sum "$config" "$script_dir/build-busybox.sh" \
		"$script_dir/sync-busybox-applets.sh" \
		"$sysroot/usr/bin/musl-gcc" "$sysroot/usr/lib/musl-gcc.specs" \
		"$sysroot/usr/lib/libc.a"
	printf '%s\n' "$archive_hash" "$compiler_version" "$header_hash" \
		'CC=musl-gcc STATIC=y JOBS=2'
} > "$key_inputs"
key=$(sha256sum "$key_inputs" | awk '{print $1}')
rm -f "$key_inputs"

verify_binary() {
	binary=$1
	readelf -h "$binary" | grep -q 'Class:.*ELF64' || return 1
	readelf -h "$binary" | grep -q 'Machine:.*X86-64' || return 1
	if readelf -l "$binary" | grep -q 'INTERP'; then
		return 1
	fi
}

sync_sysroot_binary() {
	if [ ! -f "$sysroot/bin/busybox" ] || ! cmp -s "$src/busybox" "$sysroot/bin/busybox"; then
		cp "$src/busybox" "$temporary_binary"
		mv "$temporary_binary" "$sysroot/bin/busybox"
		"$script_dir/sync-busybox-applets.sh" "$sysroot/bin/busybox" "$sysroot"
	fi
}

if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] \
	&& [ -s "$src/busybox" ] && verify_binary "$src/busybox"; then
	sync_sysroot_binary
	printf 'BusyBox %s: cached outputs reused (%s applets)\n' "$version" \
		"$("$src/busybox" --list-full | wc -l | awk '{print $1}')"
	exit 0
fi

rm -f "$stamp"
if [ ! -f "$src/Makefile" ] || [ ! -f "$src/Config.in" ]; then
	rm -rf "$src"
	mkdir -p "$temporary_source"
	tar -xjf "$archive" -C "$temporary_source"
	[ -f "$temporary_source/busybox-$version/Makefile" ] || {
		printf 'archive did not contain BusyBox %s source tree\n' "$version" >&2
		exit 1
	}
	mv "$temporary_source/busybox-$version" "$src"
fi
if ! cmp -s "$config" "$src/.config"; then cp "$config" "$src/.config"; fi
yes '' | make -C "$src" oldconfig
make -C "$src" -j2 CC="$sysroot/usr/bin/musl-gcc" busybox
verify_binary "$src/busybox" || {
	printf 'BusyBox output is not a static x86-64 ELF binary\n' >&2
	exit 1
}
sync_sysroot_binary
printf '%s\n' "$key" > "$temporary_stamp"
mv "$temporary_stamp" "$stamp"
printf 'BusyBox %s built statically against musl (%s applets).\n' "$version" \
	"$("$src/busybox" --list-full | wc -l | awk '{print $1}')"
