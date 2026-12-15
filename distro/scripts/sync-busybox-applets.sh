#!/bin/sh
set -eu

busybox=${1:?usage: sync-busybox-applets.sh BUSYBOX ROOT}
target_root=${2:?usage: sync-busybox-applets.sh BUSYBOX ROOT}
[ -x "$busybox" ] || { printf 'missing BusyBox binary: %s\n' "$busybox" >&2; exit 1; }
applet_list=$target_root/.busybox-applets.$$
cleanup() { rm -f "$applet_list"; }
trap cleanup 0
trap 'exit 1' HUP INT TERM
"$busybox" --list-full > "$applet_list"

for directory in bin sbin usr/bin usr/sbin; do
	path=$target_root/$directory
	[ -d "$path" ] || continue
	for link in "$path"/*; do
		[ -L "$link" ] || continue
		link_target=$(readlink "$link")
		case "$link_target" in
			busybox|../bin/busybox|../../bin/busybox) rm -f "$link" ;;
		esac
	done
done

while IFS= read -r applet; do
	case "$applet" in
		bin/*) link_target=busybox ;;
		sbin/*) link_target=../bin/busybox ;;
		usr/bin/*|usr/sbin/*) link_target=../../bin/busybox ;;
		linuxrc) link_target=/bin/busybox ;;
		*) printf 'unexpected BusyBox applet path: %s\n' "$applet" >&2; exit 1 ;;
	esac
	ln -sf "$link_target" "$target_root/$applet"
done < "$applet_list"
