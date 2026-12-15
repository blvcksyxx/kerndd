#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
sysroot=$root/distro/build/sysroot
compiler=$sysroot/usr/bin/musl-gcc
public_file=$root/distro/rootfs/etc/kerndd/update.pub
source=$root/distro/updater/krn.c
output=$root/distro/build/krn
temporary=$output.tmp.$$
trap 'rm -f "$temporary" "$root/distro/build/trust_key.h.tmp.$$"' 0
trap 'exit 1' HUP INT TERM

[ -x "$compiler" ] || { printf 'musl compiler is missing.\n' >&2; exit 1; }
[ -s "$sysroot/usr/lib/libcrypto.a" ] || { printf 'OpenSSL target libraries are missing.\n' >&2; exit 1; }
key=$(cat "$public_file")
case $key in *[!0123456789abcdef]*|'') printf 'update public key must be 64 lowercase hex digits.\n' >&2; exit 1 ;; esac
[ "${#key}" -eq 64 ] || { printf 'update public key must be 32 bytes.\n' >&2; exit 1; }
key_header=$root/distro/build/trust_key.h
key_tmp=$key_header.tmp.$$
{
	printf 'static const unsigned char KERNDD_UPDATE_PUBLIC_KEY[32] = {'
	i=0
	while [ "$i" -lt 64 ]; do
		[ "$i" -eq 0 ] || printf ','
		printf '0x%s' "$(printf '%s' "$key" | cut -c $((i + 1))-$((i + 2)))"
		i=$((i + 2))
	done
	printf '};\n'
} > "$key_tmp"
mv "$key_tmp" "$key_header"
"$compiler" -Os -Wall -Wextra -Werror -static -I"$sysroot/usr/include" \
	-I"$root/distro/build" "$source" -L"$sysroot/usr/lib" -lcrypto -o "$temporary"
readelf -h "$temporary" | grep -q 'Class:.*ELF64'
readelf -h "$temporary" | grep -q 'Machine:.*X86-64'
if readelf -l "$temporary" | grep -q INTERP; then
	printf 'krn must be statically linked.\n' >&2; exit 1
fi
chmod 755 "$temporary"
mv "$temporary" "$output"
trap - 0
printf 'built static musl krn with the configured Ed25519 repository trust anchor.\n'
