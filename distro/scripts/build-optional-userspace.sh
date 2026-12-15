#!/bin/sh
set -eu
umask 022

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
build=$root/distro/build
sysroot=$build/sysroot
sources=$build/src
lock=$root/distro/sources/components.lock
compiler=$sysroot/usr/bin/musl-gcc
stamps=$build/optional-userspace
log=$root/distro/output/optional-userspace-build.log

[ -x "$compiler" ] || { printf 'musl compiler is missing; run make -C distro musl.\n' >&2; exit 1; }
mkdir -p "$stamps" "$root/distro/output"

component_value() {
	awk -v name="$1" -v field="$2" '$1 == name { print $field; found=1 } END { if (!found) exit 1 }' "$lock"
}

source_for() {
	name=$1
	version=$(component_value "$name" 2)
	url=$(component_value "$name" 3)
	archive=$root/distro/downloads/${url##*/}
	expected=$(component_value "$name" 4)
	[ -s "$archive" ] || { printf 'missing source archive: %s; run make -C distro fetch.\n' "$archive" >&2; exit 1; }
	actual=$(sha256sum "$archive" | awk '{print $1}')
	[ "$actual" = "$expected" ] || { printf 'source checksum mismatch: %s\n' "$archive" >&2; exit 1; }
	source=$sources/$name-$version
	case $name in zlib) marker=$source/configure ;; openssh) marker=$source/configure ;; fastfetch) marker=$source/CMakeLists.txt ;; esac
	if [ ! -f "$marker" ]; then
		temporary=$sources/.$name-$version.extract.$$
		mkdir -p "$temporary"
		case $archive in
			*.tar.gz) tar -xzf "$archive" -C "$temporary" ;;
			*.tar.xz) tar -xJf "$archive" -C "$temporary" ;;
			*) printf 'unsupported source archive: %s\n' "$archive" >&2; exit 1 ;;
		esac
		found=$(find "$temporary" -mindepth 2 -maxdepth 3 -type f -name "$(basename "$marker")" -print -quit)
		[ -n "$found" ] || { printf 'source layout not found in %s\n' "$archive" >&2; exit 1; }
		extracted=${found%/$(basename "$marker")}
		[ ! -e "$source" ] || { printf 'refusing to replace existing source directory: %s\n' "$source" >&2; exit 1; }
		mv "$extracted" "$source"
		rm -rf "$temporary"
	fi
	printf '%s\n' "$source"
}

key_for() {
	name=$1
	source=$(source_for "$name")
	url=$(component_value "$name" 3)
	archive=$root/distro/downloads/${url##*/}
	{
		sha256sum "$archive" "$sysroot/usr/lib/libc.a" "$compiler" "$script_dir/build-optional-userspace.sh"
		if [ "$name" = openssh ]; then sha256sum "$sysroot/usr/lib/libcrypto.a" "$sysroot/usr/lib/libssl.a" "$sysroot/usr/lib/libz.a"; fi
	} | sha256sum | awk '{print $1}'
}

run_logged() {
	if "$@" >> "$log" 2>&1; then return 0; fi
	tail -80 "$log" >&2
	printf 'command failed; full log: %s\n' "$log" >&2
	exit 1
}

install_static() {
	name=$1 source=$2 destination=$3
	[ -s "$source" ] || { printf 'missing %s binary: %s\n' "$name" "$source" >&2; exit 1; }
	readelf -h "$source" | grep -q 'Class:.*ELF64'
	readelf -h "$source" | grep -q 'Machine:.*X86-64'
	if readelf -l "$source" | grep -q INTERP; then
		printf '%s unexpectedly depends on a dynamic loader.\n' "$name" >&2
		exit 1
	fi
	temporary=$destination.tmp.$$
	mkdir -p "$(dirname "$destination")"
	cp "$source" "$temporary"
	chmod 755 "$temporary"
	mv "$temporary" "$destination"
}

build_zlib() {
	name=zlib; source=$(source_for "$name"); key=$(key_for "$name"); stamp=$stamps/zlib.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -s "$sysroot/usr/lib/libz.a" ]; then
		printf 'zlib: cached output reused\n'; return
	fi
	component_build=$build/alpha3-zlib
	rm -f "$component_build/.kerndd-build-key"
	mkdir -p "$component_build"
	(cd "$component_build" && CC="$compiler" CFLAGS='-Os' "$source/configure" --static --prefix=/usr) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2
	run_logged make -C "$component_build" install DESTDIR="$sysroot"
	printf '%s\n' "$key" > "$stamp.tmp.$$"; mv "$stamp.tmp.$$" "$stamp"
}

build_openssh() {
	name=openssh; source=$(source_for "$name"); key=$(key_for "$name"); stamp=$stamps/openssh.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -x "$sysroot/usr/bin/ssh" ] && [ -x "$sysroot/usr/sbin/sshd" ] && [ -x "$sysroot/usr/lib/openssh/sftp-server" ]; then
		printf 'OpenSSH: cached output reused\n'; return
	fi
	component_build=$build/alpha3-openssh
	mkdir -p "$component_build"
	(cd "$component_build" && CC="$compiler" CFLAGS='-Os' CPPFLAGS="-I$sysroot/usr/include" \
		LDFLAGS="-static -L$sysroot/usr/lib" \
		"$source/configure" --host=x86_64-linux-musl --prefix=/usr --sysconfdir=/etc/ssh \
		--with-ssl-dir="$sysroot/usr" --with-zlib="$sysroot/usr" \
		--with-privsep-user=sshd --with-privsep-path=/var/empty \
		--without-pam --without-kerberos5 --without-libedit --without-selinux \
		--without-xauth --without-ssh1 --disable-strip) >> "$log" 2>&1 || { tail -80 "$log" >&2; exit 1; }
	run_logged make -C "$component_build" -j2
	run_logged make -C "$component_build" install-nokeys DESTDIR="$sysroot"
	for program in ssh ssh-keygen scp sftp; do
		install_static "$program" "$sysroot/usr/bin/$program" "$sysroot/usr/bin/$program"
	done
	install_static sshd "$sysroot/usr/sbin/sshd" "$sysroot/usr/sbin/sshd"
	install_static sftp-server "$sysroot/usr/libexec/sftp-server" "$sysroot/usr/libexec/sftp-server"
	printf '%s\n' "$key" > "$stamp.tmp.$$"; mv "$stamp.tmp.$$" "$stamp"
}

build_fastfetch() {
	name=fastfetch; source=$(source_for "$name"); key=$(key_for "$name"); stamp=$stamps/fastfetch.key
	if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -x "$sysroot/usr/bin/fastfetch" ]; then
		printf 'Fastfetch: cached output reused\n'; return
	fi
	component_build=$build/alpha3-fastfetch
	mkdir -p "$component_build"
	run_logged cmake -S "$source" -B "$component_build" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER="$compiler" \
		-DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_INSTALL_LIBDIR=lib \
		-DCMAKE_EXE_LINKER_FLAGS=-static -DIS_MUSL=ON -DBUILD_FLASHFETCH=OFF \
		-DBUILD_TESTS=OFF -DENABLE_VULKAN=OFF -DENABLE_WAYLAND=OFF \
		-DENABLE_XCB_RANDR=OFF -DENABLE_XRANDR=OFF -DENABLE_DRM=OFF \
		-DENABLE_VADRM=OFF -DENABLE_VAX11=OFF -DENABLE_VDPAU=OFF \
		-DENABLE_GIO=OFF -DENABLE_DCONF=OFF -DENABLE_EET=OFF -DENABLE_DBUS=OFF \
		-DENABLE_SQLITE3=OFF -DENABLE_RPM=OFF -DENABLE_EGL=OFF -DENABLE_GLX=OFF \
		-DENABLE_OPENCL=OFF -DENABLE_FREETYPE=OFF -DENABLE_ELF=OFF \
		-DENABLE_IMAGE_LOGO=OFF -DENABLE_ZLIB=OFF -DENABLE_LUA=OFF \
		-DENABLE_LIBZFS=OFF -DENABLE_WORDEXP=OFF
	run_logged ninja -C "$component_build" -j2 fastfetch
	install_static fastfetch "$component_build/fastfetch" "$sysroot/usr/bin/fastfetch"
	printf '%s\n' "$key" > "$stamp.tmp.$$"; mv "$stamp.tmp.$$" "$stamp"
}

: > "$log"
build_zlib
build_openssh
build_fastfetch
printf 'Built pinned OpenSSH and Fastfetch for the x86_64 musl target.\n'
