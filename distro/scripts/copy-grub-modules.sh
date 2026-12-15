#!/bin/sh
set -eu

source_dir=${1:?usage: copy-grub-modules.sh SOURCE DEST MODULE_LIST}
destination=${2:?usage: copy-grub-modules.sh SOURCE DEST MODULE_LIST}
module_list=${3:?usage: copy-grub-modules.sh SOURCE DEST MODULE_LIST}

[ -f "$source_dir/moddep.lst" ] || { printf 'GRUB dependency list is missing: %s\n' "$source_dir/moddep.lst" >&2; exit 1; }
[ -f "$module_list" ] || { printf 'GRUB module list is missing: %s\n' "$module_list" >&2; exit 1; }
roots=$(awk 'NF && $1 !~ /^#/ { printf "%s%s", sep, $1; sep="," }' "$module_list")
[ -n "$roots" ] || { printf 'GRUB module list is empty.\n' >&2; exit 1; }

closure=$(awk -v roots="$roots" '
{
	module=$1
	sub(/:$/, "", module)
	if (module == "") next
	for (i=2; i<=NF; i++) dependency[module, ++count[module]]=$i
}
END {
	n=split(roots, root, ",")
	for (i=1; i<=n; i++) needed[root[i]]=1
	changed=1
	while (changed) {
		changed=0
		for (module in needed) {
			for (i=1; i<=count[module]; i++) {
				dep=dependency[module, i]
				if (!needed[dep]) { needed[dep]=1; changed=1 }
			}
		}
	}
	for (module in needed) print module
}' "$source_dir/moddep.lst" | LC_ALL=C sort)

mkdir -p "$destination"
while IFS= read -r module; do
	[ -s "$source_dir/$module.mod" ] || {
		printf 'required GRUB module is missing: %s/%s.mod\n' "$source_dir" "$module" >&2
		exit 1
	}
	cp "$source_dir/$module.mod" "$destination/$module.mod"
done <<EOF
$closure
EOF
for metadata in "$source_dir"/*.lst "$source_dir"/*.img "$source_dir/modinfo.sh"; do
	[ -f "$metadata" ] || continue
	cp "$metadata" "$destination/"
done
printf '%s\n' "$closure" > "$destination/kerndd-modules.lst"
