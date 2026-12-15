#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
build=$root/distro/build
rootfs=$build/rootfs
kernel=$build/kernel/arch/x86/boot/bzImage
out=$root/distro/output
image=$out/kerndd-x86_64.cpio.gz
stamp=$build/.image-build-key
temporary_cpio=$out/.kerndd-initramfs.$$.cpio
file_list=$out/.kerndd-initramfs.$$.list
sorted_list=$out/.kerndd-initramfs.$$.sorted
temporary_image=$out/.kerndd-x86_64.cpio.gz.tmp.$$
temporary_stamp=$stamp.tmp.$$

[ -d "$rootfs" ] || { printf 'rootfs is missing; run make -C distro rootfs.\n' >&2; exit 1; }
[ -s "$kernel" ] || { printf 'kernel image is missing; run make -C distro kernel.\n' >&2; exit 1; }
[ -f "$build/kernel/.kerndd-build-key" ] || { printf 'kernel has no successful build marker.\n' >&2; exit 1; }
[ -f "$build/.rootfs-build-key" ] || { printf 'rootfs has no successful build marker.\n' >&2; exit 1; }
mkdir -p "$out"
key=$(sha256sum "$kernel" "$build/kernel/.kerndd-build-key" "$build/.rootfs-build-key" \
	"$script_dir/build-image.sh" | sha256sum | awk '{print $1}')
if [ -f "$image" ] && ! gzip -t "$image"; then
	printf 'removing invalid initramfs: %s\n' "$image" >&2
	rm -f "$image"
fi
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -s "$image" ]; then
	if gzip -t "$image"; then
		printf 'initramfs: cached output reused\n'
		exit 0
	fi
fi

cleanup() {
	rm -f "$temporary_cpio" "$file_list" "$sorted_list" \
		"$temporary_image" "$temporary_stamp"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
rm -f "$stamp"
(cd "$rootfs" && find . -print0 > "$file_list")
LC_ALL=C sort -z "$file_list" > "$sorted_list"
(cd "$rootfs" && cpio --null --create --format=newc --owner=0:0 --reproducible < "$sorted_list" > "$temporary_cpio")
gzip -n -c "$temporary_cpio" > "$temporary_image"
gzip -t "$temporary_image"
mv "$temporary_image" "$image"
printf '%s\n' "$key" > "$temporary_stamp"
mv "$temporary_stamp" "$stamp"
printf 'kernel: '; du -h "$kernel" | awk '{print $1}'
printf 'initramfs: '; du -h "$image" | awk '{print $1}'
