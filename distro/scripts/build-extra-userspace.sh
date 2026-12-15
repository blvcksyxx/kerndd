#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
build=$root/distro/build
srcroot=$build/src
sysroot=$build/sysroot
stamps=$build/extra-userspace
log=$root/distro/output/extra-userspace-build.log
lock=$root/distro/sources/components.lock
compiler=$sysroot/usr/bin/musl-gcc
work=$build/.extra-userspace.$$
stage=$work/stage

mkdir -p "$srcroot" "$stamps" "$root/distro/output" "$work"
cleanup() {
	rm -rf "$work"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

[ -x "$compiler" ] || { printf 'musl-gcc is missing; run make -C distro musl.\n' >&2; exit 1; }

component_value() {
	awk -v name="$1" -v field="$2" '$1 == name { print $field; found=1 } END { if (!found) exit 1 }' "$lock"
}

archive_for() {
	name=$1
	url=$(component_value "$name" 3)
	archive=$root/distro/downloads/${url##*/}
	expected=$(component_value "$name" 4)
	[ -s "$archive" ] || { printf 'source archive is missing: %s; run make -C distro fetch.\n' "$archive" >&2; exit 1; }
	actual=$(sha256sum "$archive" | awk '{print $1}')
	[ "$actual" = "$expected" ] || { printf 'source checksum mismatch: %s\n' "$archive" >&2; exit 1; }
	printf '%s\n' "$archive"
}

source_for() {
	name=$1
	version=$(component_value "$name" 2)
	archive=$(archive_for "$name")
	case $name in cacert) printf '%s\n' "$archive"; return ;; esac
	source=$srcroot/$name-$version
	case $name in
		openssl) marker=$source/Configure ;;
		curl) marker=$source/configure ;;
		bash) marker=$source/configure ;;
		ncurses) marker=$source/configure ;;
		nano) marker=$source/configure ;;
		sudo) marker=$source/configure ;;
	esac
	if [ ! -f "$marker" ]; then
		temporary=$srcroot/.$name-$version.extract.$$
		mkdir -p "$temporary"
		case $archive in
			*.tar.gz) tar -xzf "$archive" -C "$temporary" ;;
			*.tar.xz) tar -xJf "$archive" -C "$temporary" ;;
			*) printf 'unsupported archive format: %s\n' "$archive" >&2; exit 1 ;;
		esac
		[ -f "$temporary/$name-$version/$(basename "$marker")" ] || {
			printf 'unexpected source layout in %s\n' "$archive" >&2; exit 1;
		}
		mv "$temporary/$name-$version" "$source"
		rmdir "$temporary"
	fi
	printf '%s\n' "$source"
}

key_for() {
	name=$1
	archive=$(archive_for "$name")
	version=$(component_value "$name" 2)
	{
		sha256sum "$archive" "$sysroot/usr/lib/libc.a"
		printf '%s\n' "$name" "$version" "$($compiler --version | sed -n '1p')" \
			'CFLAGS=-Os' 'JOBS=2' "$sysroot"
		case $name in
			openssl) printf '%s\n' openssl-static-no-engine-no-legacy-v1 ;;
			ncurses) printf '%s\n' ncursesw-static-integrated-termlib-v2 ;;
			curl) printf '%s\n' curl-musl-dynamic-openssl-static-v2; cat "$stamps/openssl.key" ;;
			bash) printf '%s\n' bash-static-v1 ;;
			nano) printf '%s\n' nano-static-ncurses-v2; cat "$stamps/ncurses.key" ;;
			sudo) printf '%s\n' sudo-musl-dynamic-no-pam-no-openssl-v2 ;;
		esac
	} | sha256sum | awk '{print $1}'
}

run_logged() {
	if "$@" >> "$log" 2>&1; then return 0; fi
	tail -80 "$log" >&2
	printf 'command failed; full log: %s\n' "$log" >&2
	exit 1
}

install_binary() {
	name=$1 source=$2 destination=$3
	[ -s "$source" ] || { printf 'missing %s output: %s\n' "$name" "$source" >&2; exit 1; }
	readelf -h "$source" | grep -q 'Class:.*ELF64' || exit 1
	readelf -h "$source" | grep -q 'Machine:.*X86-64' || exit 1
	if readelf -l "$source" | grep -q 'INTERP'; then
		printf '%s unexpectedly depends on a dynamic loader\n' "$name" >&2
		exit 1
	fi
	temporary=$destination.tmp.$$
	mkdir -p "$(dirname "$destination")"
	cp "$source" "$temporary"
	chmod 755 "$temporary"
	mv "$temporary" "$destination"
}

install_dynamic_musl_binary() {
	name=$1 source=$2 destination=$3
	[ -s "$source" ] || { printf 'missing %s output: %s\n' "$name" "$source" >&2; exit 1; }
	readelf -h "$source" | grep -q 'Class:.*ELF64' || exit 1
	readelf -h "$source" | grep -q 'Machine:.*X86-64' || exit 1
	readelf -l "$source" | grep -Fq 'Requesting program interpreter: /lib/ld-musl-x86_64.so.1' || {
		printf '%s does not use the target musl loader path\n' "$name" >&2; exit 1;
	}
	readelf -d "$source" | grep -q 'Shared library: \[libc.so\]' || {
		printf '%s does not link against target musl libc\n' "$name" >&2; exit 1;
	}
	temporary=$destination.tmp.$$
	mkdir -p "$(dirname "$destination")"
	cp "$source" "$temporary"
	chmod 755 "$temporary"
	mv "$temporary" "$destination"
}

build_openssl() {
	name=openssl
	source=$(source_for "$name")
	key=$(key_for "$name")
	stamp=$stamps/$name.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -s "$sysroot/usr/lib/libcrypto.a" ] && [ -s "$sysroot/usr/lib/libssl.a" ]; then
		printf 'OpenSSL: cached output reused\n'
		return
	fi
	component_build=$build/extra-openssl
	mkdir -p "$component_build"
	(
		cd "$component_build"
		CC="$compiler" CFLAGS='-Os' LDFLAGS='-static' \
			"$source/Configure" linux-x86_64 no-shared no-tests no-dso no-async no-engine no-module no-legacy \
			--prefix=/usr --openssldir=/etc/ssl --libdir=lib
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2 build_sw
	run_logged make -C "$component_build" install_sw DESTDIR="$sysroot"
	printf '%s\n' "$key" > "$stamp.tmp.$$"
	mv "$stamp.tmp.$$" "$stamp"
}

build_curl() {
	name=curl
	source=$(source_for "$name")
	key=$(key_for "$name")
	stamp=$stamps/$name.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -x "$sysroot/usr/bin/curl" ]; then
		printf 'curl: cached output reused\n'
		return
	fi
	component_build=$build/extra-curl
	mkdir -p "$component_build"
	(
		cd "$component_build"
		PKG_CONFIG_LIBDIR="$sysroot/usr/lib/pkgconfig" \
		CC="$compiler" CFLAGS='-Os' CPPFLAGS="-I$sysroot/usr/include" \
		LDFLAGS="-L$sysroot/usr/lib -Wl,--dynamic-linker=/lib/ld-musl-x86_64.so.1" \
			"$source/configure" --host=x86_64-linux-musl --prefix=/usr --disable-shared --enable-static \
			--with-openssl="$sysroot/usr" --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt \
			--disable-ldap --disable-ldaps --disable-rtsp --disable-dict --disable-telnet \
			--disable-tftp --disable-pop3 --disable-imap --disable-smtp \
			--disable-gopher --disable-mqtt --without-zlib --without-brotli --without-zstd \
			--without-libpsl --without-libssh2 --without-nghttp2 --without-ngtcp2 \
			--without-quiche --without-libidn2 --disable-manual
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2
	install_dynamic_musl_binary curl "$component_build/src/curl" "$sysroot/usr/bin/curl"
	printf '%s\n' "$key" > "$stamp.tmp.$$"
	mv "$stamp.tmp.$$" "$stamp"
}

build_bash() {
	name=bash
	source=$(source_for "$name")
	key=$(key_for "$name")
	stamp=$stamps/$name.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -x "$sysroot/usr/bin/bash" ]; then
		printf 'Bash: cached output reused\n'
		return
	fi
	component_build=$build/extra-bash
	mkdir -p "$component_build"
	(
		cd "$component_build"
		CC="$compiler" CFLAGS='-Os' CPPFLAGS="-I$sysroot/usr/include" \
		LDFLAGS="-static -L$sysroot/usr/lib" \
			"$source/configure" --prefix=/usr --disable-nls --without-bash-malloc
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2
	install_binary bash "$component_build/bash" "$sysroot/usr/bin/bash"
	printf '%s\n' "$key" > "$stamp.tmp.$$"
	mv "$stamp.tmp.$$" "$stamp"
}

build_ncurses() {
	name=ncurses
	source=$(source_for "$name")
	key=$(key_for "$name")
	stamp=$stamps/$name.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -s "$sysroot/usr/lib/libncursesw.a" ]; then
		printf 'ncurses: cached output reused\n'
		return
	fi
	component_build=$build/extra-ncurses
	mkdir -p "$component_build"
	(
		cd "$component_build"
		CC="$compiler" CFLAGS='-Os' LDFLAGS='-static' \
			"$source/configure" --prefix=/usr --with-shared=no --with-normal \
			--enable-widec --disable-pc-files --without-cxx \
			--without-cxx-binding --without-ada --without-progs --without-tests \
			--without-manpages --with-default-terminfo-dir=/usr/share/terminfo
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2
	run_logged make -C "$component_build" install DESTDIR="$sysroot"
	printf '%s\n' "$key" > "$stamp.tmp.$$"
	mv "$stamp.tmp.$$" "$stamp"
}

build_nano() {
	name=nano
	source=$(source_for "$name")
	key=$(key_for "$name")
	stamp=$stamps/$name.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -x "$sysroot/usr/bin/nano" ]; then
		printf 'nano: cached output reused\n'
		return
	fi
	component_build=$build/extra-nano
	mkdir -p "$component_build"
	(
		cd "$component_build"
		CC="$compiler" CFLAGS='-Os' CPPFLAGS="-I$sysroot/usr/include" \
		LDFLAGS="-static -L$sysroot/usr/lib" \
		"$source/configure" --prefix=/usr --disable-nls --enable-utf8
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2
	install_binary nano "$component_build/src/nano" "$sysroot/usr/bin/nano"
	printf '%s\n' "$key" > "$stamp.tmp.$$"
	mv "$stamp.tmp.$$" "$stamp"
}

build_sudo() {
	name=sudo
	source=$(source_for "$name")
	key=$(key_for "$name")
	stamp=$stamps/$name.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -x "$sysroot/usr/bin/sudo" ] && [ -s "$sysroot/usr/libexec/sudo/sudoers.so" ]; then
		printf 'sudo: cached output reused\n'
		return
	fi
	component_build=$build/extra-sudo
	mkdir -p "$component_build"
	(
		cd "$component_build"
		CC="$compiler" CFLAGS='-Os -fPIC' CPPFLAGS="-I$sysroot/usr/include" \
		LDFLAGS="-L$sysroot/usr/lib -Wl,--dynamic-linker=/lib/ld-musl-x86_64.so.1" \
			"$source/configure" --host=x86_64-linux-musl --prefix=/usr \
			--libexecdir=/usr/libexec --with-plugindir=/usr/libexec/sudo \
			--with-rundir=/run/sudo --disable-pam --disable-nls --without-ldap \
			--without-sssd --disable-gcrypt --disable-zlib --disable-openssl
	) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2
	run_logged make -C "$component_build" install DESTDIR="$sysroot" INSTALL_OWNER=
	readelf -l "$sysroot/usr/bin/sudo" | grep -Fq 'Requesting program interpreter: /lib/ld-musl-x86_64.so.1' || {
		printf 'sudo is not linked against the target musl loader.\n' >&2; exit 1;
	}
	printf '%s\n' "$key" > "$stamp.tmp.$$"
	mv "$stamp.tmp.$$" "$stamp"
}

: > "$log"
printf 'Building pinned userspace tools with at most two jobs.\n' >> "$log"
build_openssl
build_ncurses
build_curl
build_bash
build_nano
build_sudo

ca_archive=$(archive_for cacert)
ca_dir=$sysroot/etc/ssl/certs
mkdir -p "$ca_dir"
temporary_ca=$ca_dir/ca-certificates.crt.tmp.$$
cp "$ca_archive" "$temporary_ca"
chmod 644 "$temporary_ca"
mv "$temporary_ca" "$ca_dir/ca-certificates.crt"
printf 'Built OpenSSL-backed curl, Bash, ncurses, nano and sudo for the musl target.\n'
