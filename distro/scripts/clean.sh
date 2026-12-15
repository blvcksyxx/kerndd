#!/bin/sh
set -eu

script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
build=$root/distro/build
output=$root/distro/output
[ "$(dirname "$build")" = "$root/distro" ] && [ "$(basename "$build")" = build ] || exit 1
[ "$(dirname "$output")" = "$root/distro" ] && [ "$(basename "$output")" = output ] || exit 1
rm -rf -- "$build" "$output"
printf '%s\n' 'Removed distro/build and distro/output.'
