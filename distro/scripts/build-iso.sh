#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
build=$root/distro/build
out=$root/distro/output
sysroot=$build/sysroot
release=$(cat "$root/distro/VERSION")
iso_name="kerndd v$release.iso"
kernel=$build/kernel/arch/x86/boot/bzImage
initramfs=$out/kerndd-live-x86_64.cpio.gz
installer_initramfs=$out/kerndd-installer-x86_64.cpio.gz
root_archive=$out/kerndd-rootfs.tar.gz
iso=$out/$iso_name
stamp=$build/.iso-build-key
tmp_tree=$build/.iso-tree.$$
tmp_iso=$out/.kerndd-$release.$$.iso
tmp_hybrid=$out/.kerndd-hybrid.$$.iso
tmp_efi=$build/.efi-boot.$$.img
tmp_efi_tree=$build/.efi-boot-tree.$$
tmp_manifest=$out/.BUILD-MANIFEST.$$
tmp_components=$out/.COMPONENTS.$$
tmp_sums=$out/.SHA256SUMS.$$
tmp_sizes=$out/.ARTIFACT-SIZES.$$
tmp_config=$out/.kernel.config.$$
tmp_stamp=$stamp.tmp.$$

[ -s "$kernel" ] && [ -s "$initramfs" ] && [ -s "$installer_initramfs" ] \
	&& [ -s "$root_archive" ] || {
	printf 'kernel, Live/installer initramfs or installed root archive is missing.\n' >&2; exit 1;
}
[ -x "$sysroot/usr/bin/grub-mkrescue" ] || { printf 'pinned GRUB build is missing.\n' >&2; exit 1; }
mkdir -p "$out"
cleanup() {
	rm -rf "$tmp_tree"
	rm -rf "$tmp_efi_tree"
	rm -f "$tmp_iso" "$tmp_hybrid" "$tmp_efi" "$tmp_manifest" "$tmp_components" "$tmp_sums" "$tmp_sizes" "$tmp_config" "$tmp_stamp"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
key=$(sha256sum "$script_dir/build-iso.sh" "$root/distro/iso/grub.cfg" \
	"$root/distro/VERSION" \
	"$root/distro/configs/grub-modules-bios" "$root/distro/configs/grub-modules-efi" "$kernel" \
	"$initramfs" "$root_archive" "$build/.live-build-key" "$sysroot/usr/bin/grub-mkrescue" \
	"$sysroot/usr/bin/grub-mkimage" "$sysroot/usr/lib/grub/i386-pc/normal.mod" \
	"$sysroot/usr/lib/grub/x86_64-efi/normal.mod" \
	"$root/distro/assets/branding/kerndd.svg" \
	"$root/distro/assets/branding/kerndd.txt" \
	"$root/distro/docs/THIRD_PARTY_NOTICES.md" \
	"$root/distro/docs/INSTALLATION.md" \
	"$root/distro/docs/HARDWARE-COMPATIBILITY.md" \
	"$root/distro/docs/RELEASE-$release.md" \
	"$root/distro/docs/OPENSSH.md" "$root/distro/docs/FASTFETCH.md" \
	"$root/distro/docs/UPDATES.md" | sha256sum | awk '{print $1}')
if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$key" ] && [ -s "$iso" ]; then
	(cd "$out" && sha256sum -c SHA256SUMS) >/dev/null 2>&1 || { printf 'cached ISO checksum invalid.\n' >&2; exit 1; }
	printf 'ISO: cached output reused\n'
	exit 0
fi
rm -f "$stamp"
mkdir -p "$tmp_tree/boot/grub" "$tmp_tree/docs"
mkdir -p "$tmp_tree/docs/licenses"
cp "$kernel" "$tmp_tree/boot/vmlinuz-6.18.64"
cp "$initramfs" "$tmp_tree/boot/initramfs-live.cpio.gz"
cp "$installer_initramfs" "$tmp_tree/boot/initramfs-installer.cpio.gz"
# The ISO tree is on the same filesystem as the archive. A hard link avoids a
# full duplicate of the largest ISO payload while mastering the image.
ln "$root_archive" "$tmp_tree/kerndd-rootfs.tar.gz"
sed "s/@RELEASE@/$release/g" "$root/distro/iso/grub.cfg" > "$tmp_tree/boot/grub/grub.cfg"
cp "$root/distro/assets/branding/kerndd.svg" "$tmp_tree/docs/kerndd.svg"
cp "$root/distro/assets/branding/kerndd.txt" "$tmp_tree/docs/kerndd.txt"
cp "$root/distro/docs/THIRD_PARTY_NOTICES.md" "$tmp_tree/docs/THIRD_PARTY_NOTICES.md"
cp "$root/distro/docs/INSTALLATION.md" "$tmp_tree/docs/INSTALLATION.md"
cp "$root/distro/docs/HARDWARE-COMPATIBILITY.md" "$tmp_tree/docs/HARDWARE-COMPATIBILITY.md"
cp "$root/distro/docs/RELEASE-$release.md" "$tmp_tree/docs/RELEASE-$release.md"
for guide in OPENSSH FASTFETCH UPDATES; do
	cp "$root/distro/docs/$guide.md" "$tmp_tree/docs/$guide.md"
done
cp -R "$build/rootfs/usr/share/licenses/kerndd/." "$tmp_tree/docs/licenses/"
PATH="$sysroot/usr/bin:$sysroot/usr/sbin:$PATH" \
	"$sysroot/usr/bin/grub-mkrescue" --directory="$sysroot/usr/lib/grub/i386-pc" \
	--install-modules="$(awk 'NF && $1 !~ /^#/ { printf "%s%s", sep, $1; sep=" " }' "$root/distro/configs/grub-modules-bios")" \
	--modules="$(awk 'NF && $1 !~ /^#/ { printf "%s%s", sep, $1; sep=" " }' "$root/distro/configs/grub-modules-bios")" \
	--fonts= --locales= --themes= --product-name=kerndd --product-version="$release" \
	--output="$tmp_iso" "$tmp_tree" > "$out/iso-build.log" 2>&1 || {
	tail -80 "$out/iso-build.log" >&2
	printf 'ISO mastering failed; see %s\n' "$out/iso-build.log" >&2
	exit 1
}
[ -s "$tmp_iso" ] || { printf 'GRUB did not produce an ISO.\n' >&2; exit 1; }
# The staged ISO now contains the complete tree. Release its large duplicate
# root archive before xorriso builds the hybrid image alongside that ISO.
rm -rf "$tmp_tree"

# Build a separate FAT EFI System image because this GRUB build's explicit
# --directory option limits grub-mkrescue to one platform at a time.
mkdir -p "$tmp_efi_tree/EFI/BOOT"
cat > "$tmp_efi_tree/BOOT.CFG" <<'EOF'
search --no-floppy --file --set=root /boot/vmlinuz-6.18.64
set prefix=($root)/boot/grub
configfile $prefix/grub.cfg
EOF
efi_module_words=$(awk 'NF && $1 !~ /^#/ { printf "%s%s", sep, $1; sep=" " }' \
	"$root/distro/configs/grub-modules-efi")
# The split is intentional: grub-mkimage expects one argument per module.
# shellcheck disable=SC2086
"$sysroot/usr/bin/grub-mkimage" -O x86_64-efi \
	-d "$sysroot/usr/lib/grub/x86_64-efi" -p /boot/grub \
	-c "$tmp_efi_tree/BOOT.CFG" \
	-o "$tmp_efi_tree/EFI/BOOT/BOOTX64.EFI" \
	$efi_module_words
mkdir -p "$tmp_tree/EFI/BOOT"
cp "$tmp_efi_tree/EFI/BOOT/BOOTX64.EFI" "$tmp_tree/EFI/BOOT/BOOTX64.EFI"
# Keep the El Torito FAT image below the 32 MiB / 65535-sector limit.
truncate -s 16M "$tmp_efi"
mformat -i "$tmp_efi" ::
mmd -i "$tmp_efi" ::/EFI ::/EFI/BOOT
mcopy -i "$tmp_efi" "$tmp_efi_tree/EFI/BOOT/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
# Add the EFI boot image in a separate temporary image. The existing release ISO
# remains untouched until both firmware entries and the GPT layout verify.
xorriso -indev "$tmp_iso" -outdev "$tmp_hybrid" \
	-map "$tmp_efi" /boot/grub/efi.img \
	-boot_image any replay \
	-boot_image any efi_boot_part=--efi-boot-image \
	-boot_image any next \
	-boot_image any efi_path=/boot/grub/efi.img \
	-commit -end > "$out/iso-uefi-build.log" 2>&1 || {
	tail -80 "$out/iso-uefi-build.log" >&2
	printf 'UEFI El Torito integration failed; see %s\n' "$out/iso-uefi-build.log" >&2
	exit 1
}
[ -s "$tmp_iso" ] || { printf 'xorriso did not produce a hybrid ISO.\n' >&2; exit 1; }
[ -s "$tmp_hybrid" ] || { printf 'xorriso did not produce a hybrid ISO.\n' >&2; exit 1; }
mv "$tmp_hybrid" "$tmp_iso"
"$(command -v xorriso)" -indev "$tmp_iso" -report_el_torito plain > "$out/iso-el-torito.log" 2>&1 || {
	cat "$out/iso-el-torito.log" >&2; exit 1;
}
grep -q 'BIOS' "$out/iso-el-torito.log" || { printf 'ISO lacks a BIOS El Torito boot entry.\n' >&2; exit 1; }
grep -Eq 'EFI|UEFI' "$out/iso-el-torito.log" || { printf 'ISO lacks a UEFI El Torito boot entry.\n' >&2; exit 1; }
mv "$tmp_iso" "$iso"
cp "$root/distro/sources/components.lock" "$tmp_components"
printf 'Release: kerndd v%s\nArchitecture: x86_64\nKernel: Linux 6.18.64\nKernel commit: %s\n' \
	"$release" \
	"$(awk '$1 == "commit:" {print $2}' "$root/distro/sources/kernel.lock")" > "$tmp_manifest"
printf '\nPinned source components:\n' >> "$tmp_manifest"
cat "$tmp_components" >> "$tmp_manifest"
mv "$tmp_manifest" "$out/BUILD-MANIFEST.txt"
mv "$tmp_components" "$out/COMPONENT-VERSIONS.txt"
cp "$build/kernel/.config" "$tmp_config"
mv "$tmp_config" "$out/kernel.config"
{
	for artifact in "$out"/kerndd-0.1.0-alpha*-x86_64.iso "$iso"; do
		[ -f "$artifact" ] || continue
		(cd "$out" && sha256sum "${artifact##*/}")
	done
} > "$tmp_sums"
mv "$tmp_sums" "$out/SHA256SUMS"
{
	printf 'ISO: '; du -h "$iso" | awk '{print $1}'
	printf 'Kernel: '; du -h "$kernel" | awk '{print $1}'
	printf 'Live initramfs: '; du -h "$initramfs" | awk '{print $1}'
	printf 'Installer initramfs: '; du -h "$installer_initramfs" | awk '{print $1}'
	printf 'Compressed installed root archive: '; du -h "$root_archive" | awk '{print $1}'
} > "$tmp_sizes"
mv "$tmp_sizes" "$out/ARTIFACT-SIZES.txt"
printf '%s\n' "$key" > "$tmp_stamp"
mv "$tmp_stamp" "$stamp"
printf 'Created %s\n' "$iso"
sha256sum "$iso"
