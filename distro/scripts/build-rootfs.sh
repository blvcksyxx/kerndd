#!/bin/sh
set -eu
umask 022

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
build=$root/distro/build
rootfs=$build/rootfs
busybox=$build/sysroot/bin/busybox
sysroot=$build/sysroot
sources=$build/src
release=$(cat "$root/distro/VERSION")
stamp=$build/.rootfs-build-key
temporary_root=$build/.rootfs.tmp.$$
backup_root=$build/.rootfs.previous.$$
temporary_stamp=$stamp.tmp.$$

[ -x "$busybox" ] || { printf 'BusyBox has not been built: %s\n' "$busybox" >&2; exit 1; }
license_files="$root/COPYING
$root/distro/docs/THIRD_PARTY_NOTICES.md
$sources/musl-1.2.6/COPYRIGHT
$sources/busybox-1.36.1/LICENSE
$sources/e2fsprogs-1.47.4/NOTICE
$sources/e2fsprogs-1.47.4/lib/uuid/COPYING
$sources/dosfstools-4.2/COPYING
$sources/util-linux-2.42.4/COPYING
$sources/util-linux-2.42.4/libblkid/COPYING
$sources/util-linux-2.42.4/libmount/COPYING
$sources/util-linux-2.42.4/libuuid/COPYING
$sources/util-linux-2.42.4/libfdisk/COPYING
$sources/util-linux-2.42.4/libsmartcols/COPYING
$sources/grub-2.14/COPYING
$sources/openssl-3.5.10/LICENSE.txt
$sources/curl-8.24.0/COPYING
$sources/bash-5.3/COPYING
$sources/ncurses-6.6/COPYING
$sources/nano-9.3/COPYING
$sources/sudo-1.9.17p2/LICENSE.md
$sources/zlib-1.3.2/LICENSE
$sources/openssh-10.6p2/LICENCE
$sources/fastfetch-2.72.0/LICENSE
$root/distro/docs/licenses/MPL-2.0.txt"
for license in $license_files; do
	[ -f "$license" ] || { printf 'required license notice is missing: %s\n' "$license" >&2; exit 1; }
done
mkdir -p "$build"
key=$(sha256sum "$busybox" "$script_dir/build-rootfs.sh" \
	"$root/distro/VERSION" \
	"$script_dir/sync-busybox-applets.sh" \
	"$root/distro/assets/branding/kerndd.txt" \
	"$root/distro/rootfs/etc/inittab" "$root/distro/rootfs/etc/profile" \
	"$root/distro/rootfs/etc/init.d/rcS" "$root/distro/rootfs/etc/passwd" \
	"$root/distro/rootfs/etc/group" "$root/distro/rootfs/etc/hostname" \
	"$root/distro/rootfs/etc/os-release" "$root/distro/rootfs/etc/shadow" \
	"$root/distro/rootfs/etc/securetty" "$root/distro/rootfs/etc/TZ" \
	"$root/distro/rootfs/etc/fstab" "$root/distro/rootfs/etc/busybox.conf" \
	"$root/distro/rootfs/etc/resolv.conf" "$root/distro/rootfs/etc/sudoers" \
	"$root/distro/rootfs/etc/kerndd-network-mode" \
	"$root/distro/rootfs/etc/init.d/rcS" \
	"$root/distro/rootfs/etc/init.d/network" \
	"$root/distro/rootfs/etc/ssh/sshd_config" "$root/distro/rootfs/etc/init.d/sshd" \
	"$root/distro/rootfs/etc/fastfetch/config.jsonc" \
	"$root/distro/rootfs/etc/kerndd/update.pub" "$root/distro/rootfs/etc/kerndd/repository.conf" \
	"$root/distro/rootfs/etc/kerndd-release" "$root/distro/rootfs/etc/bash/bashrc" \
	"$root/distro/rootfs/etc/skel/.bashrc" "$root/distro/rootfs/etc/skel/.bash_profile" \
	"$root/distro/updater/krn.c" "$root/distro/scripts/build-krn.sh" \
	"$root/distro/rootfs/usr/libexec/udhcpc.script" \
	$(for license in $license_files; do printf '%s ' "$license"; done) \
	"$sysroot/usr/bin/bash" \
	"$sysroot/usr/bin/curl" "$sysroot/usr/bin/nano" "$sysroot/usr/bin/sudo" \
	"$sysroot/usr/libexec/sudo/sudoers.so" \
	"$sysroot/usr/bin/ssh" "$sysroot/usr/bin/ssh-keygen" "$sysroot/usr/bin/scp" \
	"$sysroot/usr/bin/sftp" "$sysroot/usr/sbin/sshd" \
	"$sysroot/usr/libexec/sftp-server" "$sysroot/usr/libexec/sshd-session" \
	"$sysroot/usr/libexec/sshd-auth" "$sysroot/usr/bin/fastfetch" \
	"$build/krn" \
	"$sysroot/usr/share/terminfo/l/linux" "$sysroot/usr/share/terminfo/v/vt100" \
	"$sysroot/usr/share/terminfo/x/xterm" "$sysroot/usr/share/terminfo/x/xterm-256color" \
	"$sysroot/usr/lib/libz.a" \
	"$sysroot/etc/ssl/certs/ca-certificates.crt" \
	"$root/distro/docs/licenses/MPL-2.0.txt" | sha256sum | awk '{print $1}')
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] \
	&& [ -x "$rootfs/bin/busybox" ] && [ -L "$rootfs/init" ] \
	&& [ -x "$rootfs/usr/bin/bash" ] && [ -x "$rootfs/usr/bin/curl" ] \
	&& [ -x "$rootfs/usr/bin/nano" ] && [ -x "$rootfs/usr/bin/sudo" ] \
	&& [ -x "$rootfs/usr/bin/ssh" ] && [ -x "$rootfs/usr/sbin/sshd" ] \
	&& [ -x "$rootfs/usr/bin/fastfetch" ] \
	&& [ -x "$rootfs/usr/bin/krn" ] \
	&& [ -s "$rootfs/etc/ssl/certs/ca-certificates.crt" ] \
	&& [ -f "$rootfs/etc/inittab" ] && [ -x "$rootfs/etc/init.d/rcS" ] \
	&& [ -x "$rootfs/etc/init.d/network" ] \
	&& [ -f "$rootfs/etc/kerndd-release" ] && [ -f "$rootfs/etc/bash/bashrc" ] \
	&& [ -f "$rootfs/etc/skel/.bashrc" ] && [ -f "$rootfs/etc/skel/.bash_profile" ]; then
	printf 'rootfs: cached output reused\n'
	exit 0
fi

cleanup() {
	if [ ! -d "$rootfs" ] && [ -d "$backup_root" ]; then mv "$backup_root" "$rootfs"; fi
	rm -rf "$temporary_root" "$backup_root"
	rm -f "$temporary_stamp"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
rm -f "$stamp"
mkdir -p "$temporary_root/bin" "$temporary_root/sbin" "$temporary_root/etc/init.d" \
	"$temporary_root/dev" "$temporary_root/proc" "$temporary_root/sys" \
	"$temporary_root/tmp" "$temporary_root/root" "$temporary_root/usr/bin" \
	"$temporary_root/usr/sbin" \
	"$temporary_root/usr/libexec" "$temporary_root/lib" "$temporary_root/usr/lib" \
	"$temporary_root/etc/ssl/certs" \
	"$temporary_root/var" "$temporary_root/run" "$temporary_root/home" \
	"$temporary_root/boot/efi" "$temporary_root/media/cdrom" "$temporary_root/mnt" \
	"$temporary_root/usr/share/licenses/kerndd" \
	"$temporary_root/usr/share/terminfo/l" "$temporary_root/usr/share/terminfo/v" \
	"$temporary_root/usr/share/terminfo/x" \
	"$temporary_root/etc/ssh" "$temporary_root/etc/fastfetch" \
	"$temporary_root/etc/bash" "$temporary_root/etc/skel" \
	"$temporary_root/etc/kerndd" "$temporary_root/usr/share/kerndd" "$temporary_root/var/empty"
cp "$busybox" "$temporary_root/bin/busybox"
"$script_dir/sync-busybox-applets.sh" "$temporary_root/bin/busybox" "$temporary_root"
chmod 4755 "$temporary_root/bin/busybox"
ln -sf /bin/busybox "$temporary_root/sbin/init"
ln -sf /sbin/init "$temporary_root/init"
for tool in bash curl nano; do cp "$sysroot/usr/bin/$tool" "$temporary_root/usr/bin/$tool"; done
ln -sf /usr/bin/bash "$temporary_root/bin/bash"
cp "$sysroot/usr/bin/sudo" "$temporary_root/usr/bin/sudo"
cp "$sysroot/usr/sbin/visudo" "$temporary_root/usr/sbin/visudo"
for tool in ssh ssh-keygen scp sftp fastfetch; do cp "$sysroot/usr/bin/$tool" "$temporary_root/usr/bin/$tool"; done
cp "$build/krn" "$temporary_root/usr/bin/krn"
cp "$sysroot/usr/sbin/sshd" "$temporary_root/usr/sbin/sshd"
for tool in sftp-server sshd-session sshd-auth; do cp "$sysroot/usr/libexec/$tool" "$temporary_root/usr/libexec/$tool"; done
cp "$sysroot/usr/share/terminfo/l/linux" "$temporary_root/usr/share/terminfo/l/linux"
cp "$sysroot/usr/share/terminfo/v/vt100" "$temporary_root/usr/share/terminfo/v/vt100"
cp "$sysroot/usr/share/terminfo/x/xterm" "$temporary_root/usr/share/terminfo/x/xterm"
cp "$sysroot/usr/share/terminfo/x/xterm-256color" "$temporary_root/usr/share/terminfo/x/xterm-256color"
cp -R "$sysroot/usr/libexec/sudo" "$temporary_root/usr/libexec/sudo"
cp -L "$sysroot/lib/ld-musl-x86_64.so.1" "$temporary_root/lib/ld-musl-x86_64.so.1"
cp -L "$sysroot/usr/lib/libc.so" "$temporary_root/usr/lib/libc.so"
cp "$sysroot/etc/ssl/certs/ca-certificates.crt" \
	"$temporary_root/etc/ssl/certs/ca-certificates.crt"
cp "$root/COPYING" "$temporary_root/usr/share/licenses/kerndd/Linux-COPYING"
cp "$root/distro/docs/THIRD_PARTY_NOTICES.md" "$temporary_root/usr/share/licenses/kerndd/THIRD_PARTY_NOTICES.md"
cp "$sources/musl-1.2.6/COPYRIGHT" "$temporary_root/usr/share/licenses/kerndd/musl-COPYRIGHT"
cp "$sources/busybox-1.36.1/LICENSE" "$temporary_root/usr/share/licenses/kerndd/BusyBox-LICENSE"
cp "$sources/e2fsprogs-1.47.4/NOTICE" "$temporary_root/usr/share/licenses/kerndd/e2fsprogs-NOTICE"
cp "$sources/e2fsprogs-1.47.4/lib/uuid/COPYING" "$temporary_root/usr/share/licenses/kerndd/e2fsprogs-libuuid-COPYING"
cp "$sources/dosfstools-4.2/COPYING" "$temporary_root/usr/share/licenses/kerndd/dosfstools-COPYING"
for library in libblkid libmount libuuid libfdisk libsmartcols; do
	cp "$sources/util-linux-2.42.4/$library/COPYING" "$temporary_root/usr/share/licenses/kerndd/util-linux-$library-COPYING"
done
cp "$sources/util-linux-2.42.4/COPYING" "$temporary_root/usr/share/licenses/kerndd/util-linux-COPYING"
cp "$sources/grub-2.14/COPYING" "$temporary_root/usr/share/licenses/kerndd/GRUB-COPYING"
cp "$sources/openssl-3.5.10/LICENSE.txt" "$temporary_root/usr/share/licenses/kerndd/OpenSSL-LICENSE.txt"
cp "$sources/curl-8.24.0/COPYING" "$temporary_root/usr/share/licenses/kerndd/curl-COPYING"
cp "$sources/bash-5.3/COPYING" "$temporary_root/usr/share/licenses/kerndd/Bash-COPYING"
cp "$sources/ncurses-6.6/COPYING" "$temporary_root/usr/share/licenses/kerndd/ncurses-COPYING"
cp "$sources/nano-9.3/COPYING" "$temporary_root/usr/share/licenses/kerndd/nano-COPYING"
cp "$sources/sudo-1.9.17p2/LICENSE.md" "$temporary_root/usr/share/licenses/kerndd/sudo-LICENSE.md"
cp "$sources/zlib-1.3.2/LICENSE" "$temporary_root/usr/share/licenses/kerndd/zlib-LICENSE"
cp "$sources/openssh-10.6p2/LICENCE" "$temporary_root/usr/share/licenses/kerndd/OpenSSH-LICENCE"
cp "$sources/fastfetch-2.72.0/LICENSE" "$temporary_root/usr/share/licenses/kerndd/Fastfetch-LICENSE"
cp "$root/distro/docs/licenses/MPL-2.0.txt" "$temporary_root/usr/share/licenses/kerndd/MPL-2.0.txt"
cp "$root/distro/assets/branding/kerndd.txt" "$temporary_root/etc/kerndd.txt"
cp "$root/distro/rootfs/etc/fastfetch/config.jsonc" "$temporary_root/etc/fastfetch/config.jsonc"
cp "$root/distro/rootfs/etc/kerndd/update.pub" "$temporary_root/etc/kerndd/update.pub"
cp "$root/distro/rootfs/etc/kerndd/repository.conf" "$temporary_root/etc/kerndd/repository.conf"
cp "$root/distro/rootfs/etc/kerndd-release" "$temporary_root/etc/kerndd-release"
cp "$root/distro/rootfs/etc/bash/bashrc" "$temporary_root/etc/bash/bashrc"
cp "$root/distro/rootfs/etc/skel/.bashrc" "$temporary_root/etc/skel/.bashrc"
cp "$root/distro/rootfs/etc/skel/.bash_profile" "$temporary_root/etc/skel/.bash_profile"
printf '%s\n' "$(cat "$root/distro/VERSION")" > "$temporary_root/usr/share/kerndd/version"
cp "$root/distro/rootfs/etc/ssh/sshd_config" "$temporary_root/etc/ssh/sshd_config"
cp "$root/distro/rootfs/etc/init.d/sshd" "$temporary_root/etc/init.d/sshd"
for file in inittab profile passwd group hostname shadow securetty TZ fstab busybox.conf resolv.conf sudoers kerndd-network-mode; do
	cp "$root/distro/rootfs/etc/$file" "$temporary_root/etc/$file"
done
sed "s/@RELEASE@/$release/g" "$root/distro/rootfs/etc/os-release" > "$temporary_root/etc/os-release"
cp "$root/distro/rootfs/etc/init.d/rcS" "$temporary_root/etc/init.d/rcS"
cp "$root/distro/rootfs/etc/init.d/network" "$temporary_root/etc/init.d/network"
cp "$root/distro/rootfs/usr/libexec/udhcpc.script" "$temporary_root/usr/libexec/udhcpc.script"
chmod 755 "$temporary_root/etc/init.d/rcS" "$temporary_root/etc/init.d/network" \
	"$temporary_root/usr/libexec/udhcpc.script" \
	"$temporary_root/etc/init.d/sshd"
chmod 644 "$temporary_root/etc/kerndd-release" "$temporary_root/etc/bash/bashrc" \
	"$temporary_root/etc/skel/.bashrc" "$temporary_root/etc/skel/.bash_profile"
chmod 600 "$temporary_root/etc/shadow" "$temporary_root/etc/busybox.conf"
chmod 440 "$temporary_root/etc/sudoers"
chmod 4755 "$temporary_root/usr/bin/sudo"
chmod 1777 "$temporary_root/tmp"
chmod 700 "$temporary_root/root"
chmod 755 "$temporary_root/home"
chmod 700 "$temporary_root/etc/ssh" "$temporary_root/var/empty"
find "$temporary_root" -exec env TZ=UTC0 touch -h -t 197001010000.00 {} +

if [ -d "$rootfs" ]; then mv "$rootfs" "$backup_root"; fi
if ! mv "$temporary_root" "$rootfs"; then
	if [ -d "$backup_root" ]; then mv "$backup_root" "$rootfs"; fi
	exit 1
fi
rm -rf "$backup_root"
printf '%s\n' "$key" > "$temporary_stamp"
mv "$temporary_stamp" "$stamp"
printf 'installer-capable rootfs assembled at %s\n' "$rootfs"
