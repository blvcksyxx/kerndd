#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
out=$root/distro/build/kernel
stamp=$out/.kerndd-build-key
temporary_stamp=$stamp.tmp.$$
expected=$(awk '$1 == "version:" {print $2}' "$root/distro/sources/kernel.lock")
actual=$(make -s -C "$root" kernelversion)
[ "$actual" = "$expected" ] || { printf 'kernel source version mismatch: expected %s, got %s\n' "$expected" "$actual" >&2; exit 1; }
mkdir -p "$out"
cleanup() { rm -f "$temporary_stamp"; }
trap cleanup 0
trap 'exit 1' HUP INT TERM
rm -f "$stamp"
if ! cmp -s "$root/distro/configs/x86_64.config" "$out/.config"; then
	cp "$root/distro/configs/x86_64.config" "$out/.config"
fi
make -C "$root" O="$out" LOCALVERSION= olddefconfig
make -C "$root" O="$out" LOCALVERSION= -j2 bzImage
image=$out/arch/x86/boot/bzImage
[ -s "$image" ] || { printf 'kernel image missing: %s\n' "$image" >&2; exit 1; }
release=$(make -s -C "$root" O="$out" LOCALVERSION= kernelrelease)
[ "$release" = "$expected" ] || {
	printf 'kernel release mismatch: expected %s, got %s\n' "$expected" "$release" >&2
	exit 1
}
key=$(sha256sum "$root/distro/configs/x86_64.config" "$image" \
	"$script_dir/build-kernel.sh" | sha256sum | awk '{print $1}')
printf '%s\n' "$key" > "$temporary_stamp"
mv "$temporary_stamp" "$stamp"
printf 'built kernel %s\n' "$release"
printf 'kernel image: %s\n' "$image"
