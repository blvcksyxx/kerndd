#!/bin/sh
set -eu

missing=0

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
check_tool sh 'POSIX shell'
check_tool make 'Makefile targets'
check_tool git 'source and patch management'

if [ "$missing" -ne 0 ]; then
	printf '%s\n' 'Install missing tools with your host package manager, then rerun make check.' >&2
	exit 1
fi

printf '%s\n' 'Bootstrap host-tool check passed.'
