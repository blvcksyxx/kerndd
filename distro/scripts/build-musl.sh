#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
downloads=$root/distro/downloads
srcroot=$root/distro/build/src
build=$root/distro/build/musl
sysroot=$root/distro/build/sysroot
version=$(awk '$1 == "musl" {print $2}' "$root/distro/sources/components.lock")
expected_hash=$(awk '$1 == "musl" {print $4}' "$root/distro/sources/components.lock")
archive=$downloads/musl-$version.tar.gz
src=$srcroot/musl-$version
stamp=$build/.kerndd-build-key
temporary_source=$srcroot/.musl-$version.extract.$$
temporary_stamp=$stamp.tmp.$$

mkdir -p "$srcroot" "$build" "$sysroot"
cleanup() {
	rm -rf "$temporary_source"
	rm -f "$temporary_stamp"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

archive_hash=$(sha256sum "$archive" | awk '{print $1}')
[ "$archive_hash" = "$expected_hash" ] || {
	printf 'musl archive checksum mismatch; run make -C distro fetch\n' >&2
	exit 1
}
compiler_version=$(gcc --version | sed -n '1p')
key=$(printf '%s\n' "$archive_hash" "$compiler_version" \
    '--prefix=sysroot/usr --syslibdir=sysroot/lib -j2' | sha256sum | awk '{print $1}')
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] \
    && [ -x "$sysroot/usr/bin/musl-gcc" ] \
    && [ -s "$sysroot/usr/lib/libc.a" ] \
    && [ -f "$sysroot/lib/ld-musl-x86_64.so.1" ]; then
    printf 'musl %s: cached outputs reused\n' "$version"
    exit 0
fi
if [ ! -f "$stamp" ] && [ -f "$build/config.mak" ] \
    && grep -Fq "prefix = $sysroot/usr" "$build/config.mak" \
    && grep -Fq "syslibdir = $sysroot/lib" "$build/config.mak" \
    && grep -Fq 'CC = gcc' "$build/config.mak" \
    && [ -x "$sysroot/usr/bin/musl-gcc" ] \
    && [ -s "$sysroot/usr/lib/libc.a" ] \
    && [ -f "$sysroot/lib/ld-musl-x86_64.so.1" ] \
    && make -q -C "$build"; then
    printf '%s\n' "$key" > "$temporary_stamp"
    mv "$temporary_stamp" "$stamp"
    printf 'musl %s: verified existing outputs adopted\n' "$version"
    exit 0
fi

rm -f "$stamp"
if [ ! -x "$src/configure" ] || [ ! -f "$src/Makefile.in" ]; then
    rm -rf "$src"
    mkdir -p "$temporary_source"
    tar -xzf "$archive" -C "$temporary_source"
    [ -x "$temporary_source/musl-$version/configure" ] || {
        printf 'archive did not contain musl-%s source tree\n' "$version" >&2
        exit 1
    }
    mv "$temporary_source/musl-$version" "$src"
fi

cd "$build"
"$src/configure" --prefix="$sysroot/usr" --syslibdir="$sysroot/lib"
make -j2
make install
[ -x "$sysroot/usr/bin/musl-gcc" ]
[ -s "$sysroot/usr/lib/libc.a" ]
[ -f "$sysroot/lib/ld-musl-x86_64.so.1" ]
printf '%s\n' "$key" > "$temporary_stamp"
mv "$temporary_stamp" "$stamp"
printf 'musl %s installed under %s\n' "$version" "$sysroot"
