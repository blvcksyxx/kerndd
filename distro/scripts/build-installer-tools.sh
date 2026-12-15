#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
lock=$root/distro/sources/components.lock
srcroot=$root/distro/build/src
buildroot=$root/distro/build/installer-tools
sysroot=$root/distro/build/sysroot
compiler=$sysroot/usr/bin/musl-gcc
log=$root/distro/output/installer-tools-build.log
stamp=$buildroot/.kerndd-build-key
temporary_stamp=$stamp.tmp.$$
temporary_stage=$sysroot/.installer-tools.$$
temporary_binary=$sysroot/.installer-tools-bin.$$
temporary_extract=

mkdir -p "$buildroot" "$sysroot" "$root/distro/output"
cleanup() {
	rm -rf "$temporary_stage" "$temporary_extract"
	rm -f "$temporary_stamp" "$temporary_binary"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

[ -x "$compiler" ] || { printf 'musl compiler is missing; run make -C distro busybox.\n' >&2; exit 1; }

component_value() {
	awk -v name="$1" -v field="$2" '$1 == name { print $field; found=1 } END { if (!found) exit 1 }' "$lock"
}

verify_archive() {
	name=$1
	version=$(component_value "$name" 2)
	expected=$(component_value "$name" 4)
	archive_name=$(component_value "$name" 3)
	archive_name=${archive_name##*/}
	archive=$root/distro/downloads/$archive_name
	[ -f "$archive" ] || { printf 'missing source archive: %s; run make -C distro fetch.\n' "$archive_name" >&2; exit 1; }
	actual=$(sha256sum "$archive" | awk '{print $1}')
	[ "$actual" = "$expected" ] || { printf 'checksum mismatch for %s %s.\n' "$name" "$version" >&2; exit 1; }
	printf '%s\n' "$archive"
}

e2_archive=$(verify_archive e2fsprogs)
fat_archive=$(verify_archive dosfstools)
ul_archive=$(verify_archive util-linux)
e2_version=$(component_value e2fsprogs 2)
fat_version=$(component_value dosfstools 2)
ul_version=$(component_value util-linux 2)
e2_src=$srcroot/e2fsprogs-$e2_version
fat_src=$srcroot/dosfstools-$fat_version
ul_src=$srcroot/util-linux-$ul_version
e2_build=$buildroot/e2fsprogs
fat_build=$buildroot/dosfstools
ul_build=$buildroot/util-linux

extract_source() {
	archive=$1
	destination=$2
	temporary=$srcroot/.extract-$(basename "$destination").$$
	temporary_extract=$temporary
	[ -d "$srcroot" ] || mkdir -p "$srcroot"
	if [ ! -f "$destination/configure" ]; then
		mkdir -p "$temporary"
		case "$archive" in
			*.tar.gz) tar -xzf "$archive" -C "$temporary" ;;
			*.tar.xz) tar -xJf "$archive" -C "$temporary" ;;
			*) printf 'unsupported source archive: %s\n' "$archive" >&2; exit 1 ;;
		esac
		found=$temporary/$(basename "$destination")
		[ -f "$found/configure" ] || { printf 'unexpected source tree in %s\n' "$archive" >&2; exit 1; }
		mv "$found" "$destination"
		rmdir "$temporary"
		temporary_extract=
	fi
}

extract_source "$e2_archive" "$e2_src"
extract_source "$fat_archive" "$fat_src"
extract_source "$ul_archive" "$ul_src"

compiler_version=$($compiler --version | sed -n '1p')
key=$(sha256sum "$script_dir/build-installer-tools.sh" "$lock" | \
	awk '{print $1}' | sha256sum | awk '{print $1}')
key=$(printf '%s\n' "$key" "$compiler_version" \
	"$(sha256sum "$e2_archive" "$fat_archive" "$ul_archive" | sha256sum | awk '{print $1}')" \
	'jobs=2 CFLAGS=-Os LDFLAGS=-static' | sha256sum | awk '{print $1}')

verify_static_x86_64() {
	binary=$1
	readelf -h "$binary" | grep -q 'Class:.*ELF64'
	readelf -h "$binary" | grep -q 'Machine:.*X86-64'
	if readelf -l "$binary" | grep -q 'INTERP'; then
		printf 'target tool has a dynamic interpreter: %s\n' "$binary" >&2
		return 1
	fi
}

cached=1
for binary in "$sysroot/usr/sbin/mke2fs" "$sysroot/usr/sbin/e2fsck" \
	"$sysroot/usr/sbin/mkfs.fat" "$sysroot/usr/sbin/fsck.fat" \
	"$sysroot/usr/bin/sfdisk"; do
	[ -s "$binary" ] && verify_static_x86_64 "$binary" || cached=0
done
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ "$cached" -eq 1 ]; then
	printf '%s\n' 'installer tools: cached outputs reused'
	exit 0
fi

run_logged() {
	if "$@" >> "$log" 2>&1; then
		return 0
	fi
	tail -80 "$log" >&2
	printf 'command failed; full log: %s\n' "$log" >&2
	exit 1
}

printf 'building installer tools for musl; see %s\n' "$log"
mkdir -p "$e2_build" "$fat_build" "$ul_build"

if [ ! -f "$e2_build/Makefile" ] || [ "$(cat "$e2_build/.kerndd-config-key" 2>/dev/null || true)" != "$key" ]; then
	(
		cd "$e2_build"
		PKG_CONFIG_LIBDIR="$sysroot/usr/lib/pkgconfig:$sysroot/usr/share/pkgconfig" \
		CC="$compiler" CFLAGS='-Os' LDFLAGS='-static' \
			"$e2_src/configure" --prefix=/usr --sysconfdir=/etc \
			--disable-nls --disable-elf-shlibs --disable-uuidd \
			--disable-fuse2fs --without-libarchive
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	printf '%s\n' "$key" > "$e2_build/.kerndd-config-key"
fi
run_logged make -C "$e2_build" -j2 all-libs-recursive
run_logged make -C "$e2_build/misc" -j2 mke2fs
run_logged make -C "$e2_build/e2fsck" -j2 e2fsck

if [ ! -f "$fat_build/Makefile" ] || [ "$(cat "$fat_build/.kerndd-config-key" 2>/dev/null || true)" != "$key" ]; then
	(
		cd "$fat_build"
		PKG_CONFIG_LIBDIR="$sysroot/usr/lib/pkgconfig:$sysroot/usr/share/pkgconfig" \
		CC="$compiler" CFLAGS='-Os' LDFLAGS='-static' \
			"$fat_src/configure" --prefix=/usr --disable-compat-symlinks
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	printf '%s\n' "$key" > "$fat_build/.kerndd-config-key"
fi
run_logged make -C "$fat_build" -j2

if [ ! -f "$ul_build/Makefile" ] || [ "$(cat "$ul_build/.kerndd-config-key" 2>/dev/null || true)" != "$key" ]; then
	(
		cd "$ul_build"
		PKG_CONFIG_LIBDIR="$sysroot/usr/lib/pkgconfig:$sysroot/usr/share/pkgconfig" \
		CC="$compiler" CFLAGS='-Os' LDFLAGS='-static' \
			"$ul_src/configure" --prefix=/usr \
			--enable-static-programs=sfdisk --disable-shared \
			--enable-libfdisk --enable-libsmartcols --enable-libblkid --enable-libuuid \
			--disable-nls --without-systemd --without-udev --without-python \
			--disable-bash-completion
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	printf '%s\n' "$key" > "$ul_build/.kerndd-config-key"
fi
run_logged make -C "$ul_build" -j2 sfdisk.static

for entry in \
	"$e2_build/misc/mke2fs:$sysroot/usr/sbin/mke2fs" \
	"$e2_build/e2fsck/e2fsck:$sysroot/usr/sbin/e2fsck" \
	"$fat_build/src/mkfs.fat:$sysroot/usr/sbin/mkfs.fat" \
	"$fat_build/src/fsck.fat:$sysroot/usr/sbin/fsck.fat" \
	"$ul_build/sfdisk.static:$sysroot/usr/bin/sfdisk"; do
	source=${entry%%:*}
	destination=${entry#*:}
	[ -s "$source" ] || { printf 'expected build output is missing: %s\n' "$source" >&2; exit 1; }
	verify_static_x86_64 "$source"
	mkdir -p "$(dirname "$destination")"
	cp "$source" "$temporary_binary"
	chmod 755 "$temporary_binary"
	mv "$temporary_binary" "$destination"
done

mkdir -p "$sysroot/etc"
cp "$e2_build/misc/mke2fs.conf" "$temporary_stage"
mv "$temporary_stage" "$sysroot/etc/mke2fs.conf"
printf '%s\n' "$key" > "$temporary_stamp"
mv "$temporary_stamp" "$stamp"
printf 'built e2fsprogs %s, dosfstools %s and util-linux %s for musl\n' \
	"$e2_version" "$fat_version" "$ul_version"
