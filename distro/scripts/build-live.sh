#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
build=$root/distro/build
out=$root/distro/output
rootfs=$build/rootfs
sysroot=$build/sysroot
kernel=$build/kernel/arch/x86/boot/bzImage
initramfs=$out/kerndd-live-x86_64.cpio.gz
installer_initramfs=$out/kerndd-installer-x86_64.cpio.gz
root_archive=$out/kerndd-rootfs.tar.gz
stamp=$build/.live-build-key
tmp_live_root=$build/.minimal-live-root.$$
tmp_installer_root=$build/.installer-root.$$
tmp_archive=$out/.kerndd-rootfs.$$.tar
tmp_compressed_archive=$out/.kerndd-rootfs.$$.tar.gz
tmp_live=$out/.kerndd-live.$$.cpio.gz
tmp_installer=$out/.kerndd-installer.$$.cpio.gz
tmp_live_list=$out/.kerndd-live.$$.list
tmp_live_sorted=$out/.kerndd-live.$$.sorted
tmp_installer_list=$out/.kerndd-installer.$$.list
tmp_installer_sorted=$out/.kerndd-installer.$$.sorted
tmp_stamp=$stamp.tmp.$$

[ -d "$rootfs" ] && [ -s "$kernel" ] || { printf 'kernel/rootfs missing; build them first.\n' >&2; exit 1; }
[ -f "$build/.rootfs-build-key" ] && [ -f "$build/kernel/.kerndd-build-key" ] || {
	printf 'kernel or rootfs has no successful build marker.\n' >&2; exit 1;
}
mkdir -p "$out"
cleanup() {
	rm -rf "$tmp_live_root" "$tmp_installer_root"
	rm -f "$tmp_archive" "$tmp_compressed_archive" "$tmp_live" \
		"$tmp_installer" "$tmp_live_list" "$tmp_live_sorted" \
		"$tmp_installer_list" "$tmp_installer_sorted" "$tmp_stamp"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

key=$(sha256sum "$script_dir/build-live.sh" "$script_dir/copy-grub-modules.sh" \
	"$root/distro/live/inittab" "$root/distro/live/issue" \
	"$root/distro/live/live-shell" "$root/distro/iso/grub.cfg" \
	"$script_dir/console-getty" \
	"$root/distro/live/krn" "$root/distro/live/kerndd-live-release" \
	"$root/distro/configs/grub-modules-bios" "$root/distro/configs/grub-modules-efi" \
	"$root/distro/installer/install.sh" "$build/installer/installer-ui" \
	"$build/installer/console-mux" "$root/distro/installer/console-mux.c" \
	"$root/distro/live/installer-login" \
	"$rootfs/bin/busybox" "$rootfs/etc/init.d/rcS" "$build/.rootfs-build-key" \
	"$build/grub/.kerndd-build-key" "$build/installer-tools/.kerndd-build-key" \
	"$build/kernel/.kerndd-build-key" "$kernel" \
	"$sysroot/usr/bin/sfdisk" "$sysroot/usr/sbin/mke2fs" "$sysroot/usr/sbin/e2fsck" \
	"$sysroot/usr/sbin/mkfs.fat" "$sysroot/usr/sbin/fsck.fat" \
	"$sysroot/usr/sbin/grub-install" "$sysroot/usr/sbin/grub-probe" \
	"$sysroot/usr/sbin/grub-bios-setup" "$sysroot/usr/bin/grub-mkimage" \
	"$sysroot/usr/bin/grub-editenv" "$sysroot/usr/bin/grub-mkrelpath" \
	"$sysroot/usr/lib/grub/i386-pc/moddep.lst" "$sysroot/usr/lib/grub/i386-pc/modinfo.sh" \
	"$sysroot/usr/lib/grub/x86_64-efi/moddep.lst" "$sysroot/usr/lib/grub/x86_64-efi/modinfo.sh" \
	| sha256sum | awk '{print $1}')
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -s "$initramfs" ] \
	&& [ -s "$installer_initramfs" ] && [ -s "$root_archive" ]; then
	gzip -t "$initramfs"
	gzip -t "$installer_initramfs"
	printf 'Live, installer initramfs and installed root archive: cached outputs reused\n'
	exit 0
fi
rm -f "$stamp"

LC_ALL=C tar --sort=name --mtime='@0' --owner=0 --group=0 --numeric-owner \
	-cf "$tmp_archive" -C "$rootfs" .
gzip -n -c "$tmp_archive" > "$tmp_compressed_archive"
gzip -t "$tmp_compressed_archive"
rm -f "$tmp_archive"

# Keep the shell boot small enough for low-memory machines. The Installer menu
# entries load their own larger initramfs only when the disk tools are needed.
mkdir -p "$tmp_live_root"
cp -a "$rootfs/." "$tmp_live_root/"
cp "$root/distro/live/inittab" "$tmp_live_root/etc/inittab"
sed "s/@RELEASE@/$(cat "$root/distro/VERSION")/g" "$root/distro/live/issue" > "$tmp_live_root/etc/issue"
: > "$tmp_live_root/etc/fstab"
# The Live login prints its own welcome; do not carry the installed-system
# welcome file into this image where /etc/profile would display it as well.
rm -f "$tmp_live_root/etc/kerndd-release"
chmod 644 "$tmp_live_root/etc/inittab" "$tmp_live_root/etc/issue" "$tmp_live_root/etc/fstab"
rm -rf "$tmp_live_root/usr/lib" "$tmp_live_root/usr/libexec" \
	"$tmp_live_root/usr/share" "$tmp_live_root/lib" "$tmp_live_root/etc/ssl"
find "$tmp_live_root/usr/bin" -type f -delete
find "$tmp_live_root/usr/bin" -type l ! -lname '../../bin/busybox' -delete
find "$tmp_live_root/usr/sbin" -type f ! -name installer ! -name console-getty -delete
find "$tmp_live_root/usr/sbin" -type l ! -lname '../../bin/busybox' -delete
rm -f "$tmp_live_root/bin/bash"
mkdir -p "$tmp_live_root/usr/sbin"
cp "$root/distro/live/live-shell" "$tmp_live_root/usr/sbin/live-shell"
cp "$root/distro/live/krn" "$tmp_live_root/usr/bin/krn"
cp "$root/distro/live/kerndd-live-release" "$tmp_live_root/etc/kerndd-live-release"
cp "$script_dir/console-getty" "$tmp_live_root/usr/sbin/console-getty"
chmod 755 "$tmp_live_root/usr/sbin/live-shell" "$tmp_live_root/usr/bin/krn"
chmod 755 "$tmp_live_root/usr/sbin/console-getty"
for tool in mke2fs e2fsck; do
	cp "$sysroot/usr/sbin/$tool" "$tmp_live_root/usr/sbin/$tool"
done
mkdir -p "$tmp_live_root/usr/libexec"
cp "$rootfs/usr/libexec/udhcpc.script" "$tmp_live_root/usr/libexec/udhcpc.script"
chmod 755 "$tmp_live_root/usr/libexec/udhcpc.script"
find "$tmp_live_root" -exec env TZ=UTC0 touch -h -t 197001010000.00 {} +
(cd "$tmp_live_root" && find . -print0 > "$tmp_live_list")
LC_ALL=C sort -z "$tmp_live_list" > "$tmp_live_sorted"
if ! (cd "$tmp_live_root" && cpio --null --create --format=newc --owner=0:0 \
	--reproducible < "$tmp_live_sorted" | gzip -n -c > "$tmp_live"); then
	printf 'Could not build the minimal Live initramfs.\n' >&2
	exit 1
fi
gzip -t "$tmp_live"

# The installer initramfs contains only the shell, UI, disk/GRUB tools and
# their data. The installed root archive is a separate ISO payload, avoiding
# a second compressed copy of the complete installed userspace.
mkdir -p "$tmp_installer_root/bin" "$tmp_installer_root/sbin" \
	"$tmp_installer_root/etc/init.d" "$tmp_installer_root/etc/kerndd" \
	"$tmp_installer_root/dev" "$tmp_installer_root/proc" "$tmp_installer_root/sys" \
	"$tmp_installer_root/tmp" "$tmp_installer_root/run" "$tmp_installer_root/root" \
	"$tmp_installer_root/usr/bin" "$tmp_installer_root/usr/sbin" \
	"$tmp_installer_root/usr/lib/grub" "$tmp_installer_root/usr/share/kerndd" \
	"$tmp_installer_root/usr/share/terminfo/v" "$tmp_installer_root/usr/share/licenses/kerndd" \
	"$tmp_installer_root/media/cdrom" "$tmp_installer_root/mnt"
cp "$rootfs/bin/busybox" "$tmp_installer_root/bin/busybox"
"$script_dir/sync-busybox-applets.sh" "$tmp_installer_root/bin/busybox" "$tmp_installer_root"
ln -sf /bin/busybox "$tmp_installer_root/sbin/init"
ln -sf /sbin/init "$tmp_installer_root/init"
cp "$rootfs/etc/init.d/rcS" "$tmp_installer_root/etc/init.d/rcS"
cp "$root/distro/live/inittab" "$tmp_installer_root/etc/inittab"
sed "s/@RELEASE@/$(cat "$root/distro/VERSION")/g" "$root/distro/live/issue" > "$tmp_installer_root/etc/issue"
cp "$rootfs/etc/hostname" "$tmp_installer_root/etc/hostname"
cp "$rootfs/etc/profile" "$tmp_installer_root/etc/profile"
cp "$rootfs/etc/passwd" "$tmp_installer_root/etc/passwd"
cp "$rootfs/etc/group" "$tmp_installer_root/etc/group"
cp "$rootfs/etc/TZ" "$tmp_installer_root/etc/TZ"
cp "$rootfs/etc/kerndd.txt" "$tmp_installer_root/etc/kerndd.txt"
: > "$tmp_installer_root/etc/fstab"
cp "$root/distro/installer/install.sh" "$tmp_installer_root/usr/sbin/installer"
cp "$build/installer/installer-ui" "$tmp_installer_root/usr/sbin/installer-ui"
cp "$script_dir/console-getty" "$tmp_installer_root/usr/sbin/console-getty"
cp "$root/distro/live/installer-login" "$tmp_installer_root/usr/sbin/installer-login"
cp "$build/installer/console-mux" "$tmp_installer_root/usr/sbin/console-mux"
cp "$root/distro/live/live-shell" "$tmp_installer_root/usr/sbin/live-shell"
cp "$root/distro/live/kerndd-live-release" "$tmp_installer_root/etc/kerndd-live-release"
chmod 755 "$tmp_installer_root/etc/init.d/rcS" "$tmp_installer_root/usr/sbin/installer" \
	"$tmp_installer_root/usr/sbin/installer-ui" "$tmp_installer_root/usr/sbin/console-getty" \
	"$tmp_installer_root/usr/sbin/installer-login" "$tmp_installer_root/usr/sbin/console-mux" \
	"$tmp_installer_root/usr/sbin/live-shell" \
	"$tmp_installer_root/etc/kerndd-live-release"
chmod 644 "$tmp_installer_root/etc/inittab" "$tmp_installer_root/etc/issue" \
	"$tmp_installer_root/etc/fstab" "$tmp_installer_root/etc/profile"
cp "$root/distro/configs/grub-modules-bios" "$tmp_installer_root/etc/kerndd/grub-modules-bios"
cp "$root/distro/configs/grub-modules-efi" "$tmp_installer_root/etc/kerndd/grub-modules-efi"
cp "$rootfs/usr/share/kerndd/version" "$tmp_installer_root/usr/share/kerndd/version"
cp "$sysroot/usr/share/terminfo/v/vt100" "$tmp_installer_root/usr/share/terminfo/v/vt100"
cp -R "$rootfs/usr/share/licenses/kerndd/." "$tmp_installer_root/usr/share/licenses/kerndd/"
cp "$sysroot/usr/bin/sfdisk" "$tmp_installer_root/usr/bin/sfdisk"
for tool in mke2fs e2fsck mkfs.fat fsck.fat grub-install grub-probe grub-bios-setup; do
	cp "$sysroot/usr/sbin/$tool" "$tmp_installer_root/usr/sbin/$tool"
done
for tool in grub-mkimage grub-editenv grub-mkrelpath; do
	cp "$sysroot/usr/bin/$tool" "$tmp_installer_root/usr/bin/$tool"
done
for platform in i386-pc x86_64-efi; do
	case $platform in
		i386-pc) module_config=$root/distro/configs/grub-modules-bios ;;
		x86_64-efi) module_config=$root/distro/configs/grub-modules-efi ;;
	esac
	"$script_dir/copy-grub-modules.sh" "$sysroot/usr/lib/grub/$platform" \
		"$tmp_installer_root/usr/lib/grub/$platform" "$module_config"
done
find "$tmp_installer_root" -exec env TZ=UTC0 touch -h -t 197001010000.00 {} +
(cd "$tmp_installer_root" && find . -print0 > "$tmp_installer_list")
LC_ALL=C sort -z "$tmp_installer_list" > "$tmp_installer_sorted"
if ! (cd "$tmp_installer_root" && cpio --null --create --format=newc --owner=0:0 \
	--reproducible < "$tmp_installer_sorted" | gzip -n -c > "$tmp_installer"); then
	printf 'Could not build the minimal installer initramfs.\n' >&2
	exit 1
fi
gzip -t "$tmp_installer"

mv "$tmp_compressed_archive" "$root_archive"
mv "$tmp_live" "$initramfs"
mv "$tmp_installer" "$installer_initramfs"
printf '%s\n' "$key" > "$tmp_stamp"
mv "$tmp_stamp" "$stamp"
printf 'Live initramfs: %s\nInstaller initramfs: %s\nInstalled root archive: %s\n' \
	"$initramfs" "$installer_initramfs" "$root_archive"
