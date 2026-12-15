#!/bin/sh
set -eu

missing=0
root=$(CDPATH= cd "$(dirname "$0")/../.." && pwd)

check_tool() {
	name=$1
	description=$2
	if command -v "$name" >/dev/null 2>&1; then
		printf 'found: %s (%s)\n' "$name" "$description"
	else
		printf 'missing: %s (%s)\n' "$name" "$description" >&2
		missing=1
	fi
}

printf '%s\n' 'Checking tools needed for the repository bootstrap:'
for tool in sh make git gcc ld as readelf bison flex perl python3 bc rsync cpio gzip tar curl patch cmake ninja \
	sha256sum awk sed grep find sort cmp readlink cp mv rm mkdir ln chmod touch dirname wc du cat yes \
	grub-mkrescue grub-mkstandalone grub-mkimage grub-install xorriso mformat mcopy mkfs.fat \
	parted sfdisk mkfs.ext4 mount umount chroot truncate qemu-system-x86_64; do
	check_tool "$tool" 'bootstrap build or verification'
done

if command -v qemu-system-x86_64 >/dev/null 2>&1; then
	printf '%s\n' 'found: qemu-system-x86_64 (QEMU boot tests)'
else
	printf '%s\n' 'missing optional test tool: qemu-system-x86_64 (QEMU boot tests)' >&2
fi

if [ -f "$root/distro/sources/components.lock" ]; then
	awk 'NF && $1 !~ /^#/ { if (NF != 4 || length($4) != 64 || $4 ~ /[^0-9a-f]/) exit 1; count++ } END { if (count != 16) exit 1 }' "$root/distro/sources/components.lock" || {
		printf '%s\n' 'invalid distro/sources/components.lock format' >&2
		exit 1
	}
else
	printf '%s\n' 'missing distro/sources/components.lock' >&2
	exit 1
fi

if [ "$missing" -ne 0 ]; then
	printf '%s\n' 'Install missing host tools with your package manager, then rerun make -C distro check.' >&2
	exit 1
fi

printf '%s\n' 'Bootstrap build-tool check passed.'
