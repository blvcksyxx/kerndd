#!/bin/ash
set -eu

media=/media/cdrom
target=/mnt
release=$(cat /usr/share/kerndd/version)
saved_tty=
mounted_root=no
mounted_efi=no
mounted_dev=no
mounted_proc=no
mounted_sys=no
root_archive_tmp=
cleanup() {
	[ -z "$saved_tty" ] || stty "$saved_tty" 2>/dev/null || true
	[ -z "$root_archive_tmp" ] || rm -f "$root_archive_tmp"
	if [ "$mounted_sys" = yes ]; then umount "$target/sys"; fi
	if [ "$mounted_proc" = yes ]; then umount "$target/proc"; fi
	if [ "$mounted_dev" = yes ]; then umount "$target/dev"; fi
	if [ "$mounted_efi" = yes ]; then umount "$target/boot/efi"; fi
	if [ "$mounted_root" = yes ]; then umount "$target"; fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
fail() { printf 'Installer: %s\n' "$*" >&2; exit 1; }
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ] \
	&& [ "${KERNDD_INSTALLER_PLAIN:-}" != 1 ] \
	&& [ -x /usr/sbin/installer-ui ]; then
	exec /usr/sbin/installer-ui "$0"
fi
prompt() {
	label=$1 default=$2 answer=
	printf '%s [%s]: ' "$label" "$default"
	IFS= read -r answer || fail 'input ended unexpectedly'
	[ -n "$answer" ] || answer=$default
	REPLY=$answer
}
read_secret() {
	label=$1 secret=
	printf '%s: ' "$label"
	saved_tty=$(stty -g)
	stty -echo
	IFS= read -r secret || fail 'password input ended unexpectedly'
	stty "$saved_tty"
	saved_tty=
	printf '\n'
	REPLY=$secret
}

[ -f "$media/kerndd-rootfs.tar.gz" ] || fail "installation system not found at $media; boot the kerndd ISO"
if [ "${KERNDD_INSTALLER_BACKEND:-}" = 1 ]; then
	config=${KERNDD_INSTALL_CONFIG:-}
	[ -f "$config" ] || fail 'temporary installer configuration is missing'
	exec 3< "$config"
	IFS= read -r disk <&3 && IFS= read -r hostname <&3 \
		&& IFS= read -r username <&3 && IFS= read -r timezone <&3 \
		&& IFS= read -r keyboard <&3 && IFS= read -r root_password <&3 \
		&& IFS= read -r user_password <&3 && IFS= read -r network_mode <&3 \
		|| fail 'temporary installer configuration is incomplete'
	if IFS= read -r extra <&3; then fail 'temporary installer configuration has extra fields'; fi
	exec 3<&-
	case $network_mode in dhcp|offline) ;; *) fail 'invalid network selection' ;; esac
	rm -f "$config"
else
	network_mode=dhcp
fi
printf 'kerndd v%s offline installer\n' "$release"
printf '%s\n' \
	'All data on the selected disk will be erased.' '' 'Available disks:'
found_disk=no
for block in /sys/block/*; do
	[ -d "$block/device" ] || continue
	name=${block##*/}
	case $name in loop*|ram*|sr*|zram*|dm-*) continue ;; esac
	[ -b "/dev/$name" ] || continue
	sectors=$(cat "$block/size")
	model=$(cat "$block/device/model" 2>/dev/null || printf 'unknown')
	printf '  /dev/%s  %s  %s MiB\n' "$name" "$model" "$((sectors / 2048))"
	found_disk=yes
done
[ "$found_disk" = yes ] || fail 'no installable disk detected'
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	prompt 'Installation disk (full /dev path)' /dev/vda
	disk=$REPLY
fi
case $disk in /dev/*) ;; *) fail 'disk path must begin with /dev/' ;; esac
name=${disk##*/}
case $name in ''|*[!A-Za-z0-9_-]*) fail 'invalid disk device name' ;; esac
[ "$disk" = "/dev/$name" ] || fail 'disk path must name a device directly under /dev'
case $name in loop*|ram*|sr*|zram*|dm-*) fail 'that device cannot be used as an install target' ;; esac
[ -b "$disk" ] || fail "not a block device: $disk"
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	printf '\nSelected disk: %s\nType ERASE %s to confirm: ' "$disk" "$disk"
	IFS= read -r confirmation || fail 'input ended unexpectedly'
	[ "$confirmation" = "ERASE $disk" ] || fail 'disk erase was not confirmed'
fi

if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	prompt 'System hostname' kerndd
	hostname=$REPLY
fi
case $hostname in ''|*[!A-Za-z0-9-]*|-*|*-) fail 'hostname may contain only letters, digits and internal hyphens' ;; esac
[ "${#hostname}" -le 63 ] || fail 'hostname is longer than 63 characters'
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	prompt 'Primary username' user
	username=$REPLY
fi
printf '%s\n' "$username" | grep -Eq '^[a-z_][a-z0-9_-]{0,30}$' || fail 'invalid username'
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	prompt 'POSIX timezone (UTC or POSIX TZ string)' UTC
	timezone=$REPLY
fi
case $timezone in ''|*[!A-Za-z0-9_+,:./-]*) fail 'invalid timezone string' ;; esac
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	prompt 'Console keyboard layout (us supported)' us
	keyboard=$REPLY
fi
[ "$keyboard" = us ] || fail 'only the built-in US console layout is supported in this release'
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	read_secret 'Root password'
	root_password=$REPLY
	read_secret "Password for $username"
	user_password=$REPLY
	read_secret 'Confirm root password'
	root_confirm=$REPLY
	read_secret "Confirm $username password"
	user_confirm=$REPLY
	[ "$root_password" = "$root_confirm" ] && [ "$user_password" = "$user_confirm" ] || fail 'passwords did not match'
	unset root_confirm user_confirm
fi
[ -n "$root_password" ] && [ -n "$user_password" ] || fail 'passwords may not be empty'

printf '\n[1/6] Partitioning %s as GPT (BIOS boot, EFI system, ext4 root)...\n' "$disk"
sfdisk --wipe always --wipe-partitions always "$disk" <<'PARTITIONS'
label: gpt
unit: sectors
start=2048, size=4096, type=21686148-6449-6E6F-744E-656564454649
start=6144, size=1048576, type=U
start=1054720, type=L
PARTITIONS
sleep 2
p1=${disk}1
p2=${disk}2
p3=${disk}3
case $name in *[0-9]) p1=${disk}p1; p2=${disk}p2; p3=${disk}p3 ;; esac
for partition in "$p1" "$p2" "$p3"; do [ -b "$partition" ] || fail "partition did not appear: $partition"; done
printf '[2/6] Formatting EFI and root partitions...\n'
mkfs.fat -F 32 -n KERNDDEFI "$p2"
mke2fs -F -t ext4 -L kerndd-root "$p3"
mkdir -p "$target"
mount "$p3" "$target"
mounted_root=yes
printf '[3/6] Verifying and extracting the offline system image...\n'
gzip -t "$media/kerndd-rootfs.tar.gz"
root_archive_tmp=$target/.kerndd-rootfs.tar
gzip -dc "$media/kerndd-rootfs.tar.gz" > "$root_archive_tmp"
tar -xf "$root_archive_tmp" -C "$target"
rm -f "$root_archive_tmp"
root_archive_tmp=
mount --bind /dev "$target/dev"
mounted_dev=yes
mount --bind /proc "$target/proc"
mounted_proc=yes
mount --bind /sys "$target/sys"
mounted_sys=yes
mkdir -p "$target/boot/efi"
mount "$p2" "$target/boot/efi"
mounted_efi=yes
cp "$media/boot/vmlinuz-6.18.64" "$target/boot/vmlinuz-6.18.64"
printf '[4/6] Configuring accounts, network mode (%s), and system settings...\n' "$network_mode"
cat > "$target/etc/hostname" <<EON
$hostname
EON
printf '%s\n' "$timezone" > "$target/etc/TZ"
printf '%s\n' "$network_mode" > "$target/etc/kerndd-network-mode"
printf 'LABEL=kerndd-root / ext4 defaults,rw 0 1\nLABEL=KERNDDEFI /boot/efi vfat defaults 0 2\n' > "$target/etc/fstab"
printf '%s:x:1000:1000:%s:/home/%s:/bin/bash\n' "$username" "$username" "$username" >> "$target/etc/passwd"
printf '%s:x:1000:\n' "$username" >> "$target/etc/group"
sed "s/^wheel:x:10:.*/wheel:x:10:$username/" "$target/etc/group" > "$target/etc/group.tmp"
mv "$target/etc/group.tmp" "$target/etc/group"
printf '%s:!:19000:0:99999:7:::\n' "$username" >> "$target/etc/shadow"
mkdir -p "$target/home/$username"
cp -a "$target/etc/skel/." "$target/home/$username/"
chmod 700 "$target/home/$username"
chmod 644 "$target/home/$username/.bashrc" "$target/home/$username/.bash_profile"
chown 1000:1000 "$target/home/$username" \
	"$target/home/$username/.bashrc" "$target/home/$username/.bash_profile"
printf 'Generating secure password hashes with the configured system crypt method...\n'
printf 'root:%s\n%s:%s\n' "$root_password" "$username" "$user_password" \
	| chroot "$target" /bin/busybox chpasswd
unset root_password user_password
chmod 600 "$target/etc/shadow"

printf '[5/6] Writing BIOS and UEFI boot configuration...\n'
partuuid=$(sfdisk --part-uuid "$disk" 3)
[ -n "$partuuid" ] || fail 'could not read root partition UUID'
mkdir -p "$target/boot/grub"
cat > "$target/boot/grub/grub.cfg" <<EOG
set timeout=10
set default=0
serial --unit=0 --speed=115200 --word=8 --parity=no --stop=1
terminal_input console serial
terminal_output console serial
menuentry 'kerndd v$release' {
    search --no-floppy --label --set=root kerndd-root
    linux /boot/vmlinuz-6.18.64 root=PARTUUID=$partuuid rootfstype=ext4 rw console=tty0 console=ttyS0,115200n8
}
menuentry 'kerndd recovery mode' {
    search --no-floppy --label --set=root kerndd-root
    linux /boot/vmlinuz-6.18.64 root=PARTUUID=$partuuid rootfstype=ext4 rw single console=tty0 console=ttyS0,115200n8
}
EOG
grub_modules_bios=$(awk 'NF && $1 !~ /^#/ { printf "%s%s", sep, $1; sep=" " }' /etc/kerndd/grub-modules-bios)
grub_modules_efi=$(awk 'NF && $1 !~ /^#/ { printf "%s%s", sep, $1; sep=" " }' /etc/kerndd/grub-modules-efi)
[ -n "$grub_modules_bios" ] && [ -n "$grub_modules_efi" ] || fail 'minimal GRUB module configuration is missing'
/usr/sbin/grub-install --target=i386-pc --boot-directory="$target/boot" \
	--modules="$grub_modules_bios" --install-modules="$grub_modules_bios" --recheck "$disk"
/usr/sbin/grub-install --target=x86_64-efi --efi-directory="$target/boot/efi" \
	--boot-directory="$target/boot" --modules="$grub_modules_efi" \
	--install-modules="$grub_modules_efi" --removable --no-nvram --recheck
printf '[6/6] Syncing installed filesystems...\n'
sync
umount "$target/sys"
mounted_sys=no
umount "$target/proc"
mounted_proc=no
umount "$target/dev"
mounted_dev=no
umount "$target/boot/efi"
mounted_efi=no
umount "$target"
mounted_root=no
printf '\nInstallation complete. Remove the ISO and reboot into kerndd.\n'
if [ "${KERNDD_INSTALLER_BACKEND:-}" != 1 ]; then
	printf 'Reboot now? [y/N] '
	IFS= read -r reboot_answer || reboot_answer=n
	case $reboot_answer in y|Y|yes|YES) reboot -f ;; esac
fi
