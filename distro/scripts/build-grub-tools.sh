#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
lock=$root/distro/sources/components.lock
srcroot=$root/distro/build/src
buildroot=$root/distro/build/grub
sysroot=$root/distro/build/sysroot
compiler=$sysroot/usr/bin/musl-gcc
log=$root/distro/output/grub-build.log
stamp=$buildroot/.kerndd-build-key
temporary_stamp=$stamp.tmp.$$
temporary_extract=

mkdir -p "$buildroot" "$root/distro/output"
cleanup() {
	rm -rf "$temporary_extract"
	rm -f "$temporary_stamp"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
[ -x "$compiler" ] || { printf 'musl compiler is missing; run make -C distro userspace.\n' >&2; exit 1; }

version=$(awk '$1 == "grub" {print $2}' "$lock")
url=$(awk '$1 == "grub" {print $3}' "$lock")
expected=$(awk '$1 == "grub" {print $4}' "$lock")
archive_name=${url##*/}
archive=$root/distro/downloads/$archive_name
[ -f "$archive" ] || { printf 'missing %s; run make -C distro fetch.\n' "$archive_name" >&2; exit 1; }
actual=$(sha256sum "$archive" | awk '{print $1}')
[ "$actual" = "$expected" ] || { printf 'GRUB archive checksum mismatch.\n' >&2; exit 1; }
src=$srcroot/grub-$version
if [ ! -f "$src/configure" ]; then
	temporary_extract=$srcroot/.grub-$version.extract.$$
	mkdir -p "$temporary_extract"
	tar -xJf "$archive" -C "$temporary_extract"
	[ -f "$temporary_extract/grub-$version/configure" ] || { printf 'unexpected GRUB source archive layout.\n' >&2; exit 1; }
	mv "$temporary_extract/grub-$version" "$src"
	rmdir "$temporary_extract"
	temporary_extract=
fi

# GRUB 2.14 ships a generated gnulib header with the sys/cdefs.h check
# substituted as true, even when configure detects that musl lacks it.
patch_file=$root/distro/patches/grub-$version-musl.patch
header=$src/grub-core/lib/gnulib/getopt-cdefs.h
[ -f "$patch_file" ] && [ -f "$header" ] || { printf 'missing GRUB musl compatibility patch or target header.\n' >&2; exit 1; }
if grep -q '^#if 1$' "$header"; then
	patch --directory="$src" --strip=1 --forward < "$patch_file" >> "$log" 2>&1 || {
		tail -80 "$log" >&2
		exit 1
	}
fi
grep -q '^#if 0$' "$header" || { printf 'GRUB musl compatibility patch was not applied.\n' >&2; exit 1; }

key=$(sha256sum "$script_dir/build-grub-tools.sh" "$patch_file" "$archive" "$compiler" | sha256sum | awk '{print $1}')
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] \
	&& [ -x "$sysroot/usr/sbin/grub-install" ] \
	&& [ -f "$sysroot/usr/lib/grub/i386-pc/normal.mod" ] \
	&& [ -f "$sysroot/usr/lib/grub/x86_64-efi/normal.mod" ]; then
	printf 'GRUB %s target tools: cached outputs reused\n' "$version"
	exit 0
fi

run_logged() {
	if "$@" >> "$log" 2>&1; then return 0; fi
	tail -80 "$log" >&2
	printf 'GRUB build command failed; full log: %s\n' "$log" >&2
	exit 1
}

for platform in pc efi; do
	case $platform in
		pc) target=i386; grub_platform=pc ;;
		efi) target=x86_64; grub_platform=efi ;;
	esac
	build=$buildroot/$platform
	config_key=$(printf '%s\n' "$key" "$platform" "$target" \
		'--prefix=/usr --disable-nls --disable-device-mapper --disable-grub-mkfont --disable-werror; CFLAGS=-Os; LDFLAGS=-static' | sha256sum | awk '{print $1}')
	mkdir -p "$build"
	if [ ! -f "$build/Makefile" ] || [ "$(cat "$build/.kerndd-config-key" 2>/dev/null || true)" != "$config_key" ]; then
		(
			cd "$build"
			PKG_CONFIG_LIBDIR="$sysroot/usr/lib/pkgconfig:$sysroot/usr/share/pkgconfig" \
			CC="$compiler" CFLAGS='-Os' LDFLAGS='-static' \
				"$src/configure" --prefix=/usr --target="$target" \
				--with-platform="$grub_platform" --disable-nls \
				--disable-device-mapper --disable-grub-mkfont --disable-werror
		) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
		printf '%s\n' "$config_key" > "$build/.kerndd-config-key"
	fi
	# GRUB's --image-base probe accepts the host BFD linker, but the
	# generated i386 ELF starts .text after the ELF headers (0x9074).
	# GRUB mkimage requires the image base to be the .text address itself.
	run_logged make -C "$build" -j2 TARGET_IMG_BASE_LDOPT=-Wl,-Ttext
	run_logged make -C "$build" DESTDIR="$sysroot" install
	dir=$sysroot/usr/lib/grub/$target-$grub_platform
	if [ "$platform" = pc ]; then
		[ -f "$dir/boot.img" ]
		[ -f "$dir/normal.mod" ]
	else
		[ -f "$dir/normal.mod" ]
	fi
done

for tool in grub-install grub-probe grub-bios-setup; do
	binary=$sysroot/usr/sbin/$tool
	[ -x "$binary" ] || { printf 'GRUB utility missing after install: %s\n' "$binary" >&2; exit 1; }
	if readelf -l "$binary" | grep -q INTERP; then
		printf 'GRUB target utility has a dynamic interpreter: %s\n' "$binary" >&2
		exit 1
	fi
done
for tool in grub-mkimage; do
	binary=$sysroot/usr/bin/$tool
	[ -x "$binary" ] || { printf 'GRUB utility missing after install: %s\n' "$tool" >&2; exit 1; }
	if readelf -l "$binary" | grep -q INTERP; then
		printf 'GRUB utility has a dynamic interpreter: %s\n' "$binary" >&2
		exit 1
	fi
done
"$sysroot/usr/sbin/grub-install" --version
printf '%s\n' "$key" > "$temporary_stamp"
mv "$temporary_stamp" "$stamp"
printf 'built GRUB %s static musl install tools and BIOS/UEFI modules\n' "$version"
