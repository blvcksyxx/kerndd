#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
downloads=$root/distro/downloads
mkdir -p "$downloads"
temporary=
cleanup() {
	if [ -n "$temporary" ]; then rm -f "$temporary"; fi
}
trap cleanup 0
trap 'exit 1' HUP INT TERM

while read -r name version url expected; do
	case "$name" in ''|\#*) continue ;; esac
	file=${url##*/}
	dest=$downloads/$file
	case "$expected" in *[!0-9a-f]*|'') printf 'invalid SHA-256 for %s\n' "$name" >&2; exit 1 ;; esac
	[ "${#expected}" -eq 64 ] || { printf 'invalid SHA-256 length for %s\n' "$name" >&2; exit 1; }
	if [ -f "$dest" ]; then
		actual=$(sha256sum "$dest" | awk '{print $1}')
		if [ "$actual" = "$expected" ]; then
			printf 'verified %s %s (%s)\n' "$name" "$version" "$file"
			continue
		fi
		printf 'removing checksum-invalid archive: %s\n' "$dest" >&2
		rm -f "$dest"
	fi
	temporary=$dest.part.$$
	if ! curl --fail --location --retry 2 --output "$temporary" "$url"; then
		printf 'download failed for %s %s\n' "$name" "$version" >&2
		exit 1
	fi
	actual=$(sha256sum "$temporary" | awk '{print $1}')
	if [ "$actual" != "$expected" ]; then
		printf 'checksum mismatch for %s %s: expected %s, got %s\n' "$name" "$version" "$expected" "$actual" >&2
		exit 1
	fi
	mv "$temporary" "$dest"
	temporary=
	printf 'verified %s %s (%s)\n' "$name" "$version" "$file"
done < "$root/distro/sources/components.lock"
