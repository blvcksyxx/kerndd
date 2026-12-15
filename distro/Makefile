.DEFAULT_GOAL := help
.NOTPARALLEL:

SCRIPTS := scripts

.PHONY: help check fetch kernel uapi musl busybox extra-userspace optional-userspace krn userspace installer-tools installer-ui grub-tools rootfs live installer iso \
	qemu-test test-bios test-uefi test-rescue test-install-bios test-install-uefi test-vga-installer \
	test-dual-console-bios test-dual-console-uefi test-dual-live-bios test-dual-rescue-bios \
	test-network test-dhcp test-storage test-ram test-repository test-all run clean

help:
	@printf '%s\n' \
	  'kerndd x86_64 release targets:' \
	  '  help              Show this help' \
	  '  check             Check host tools and pinned source metadata' \
	  '  fetch             Download and verify pinned sources' \
	  '  kernel            Build Linux 6.18.64 out of tree' \
	  '  uapi              Install Linux UAPI headers into the target sysroot' \
	  '  userspace         Build musl and static BusyBox' \
	  '  extra-userspace   Build curl, Bash, nano and sudo' \
	  '  optional-userspace Build pinned OpenSSH and Fastfetch' \
	  '  rootfs            Assemble installer-capable installed rootfs' \
	  '  live              Build Live initramfs and offline install archive' \
	  '  installer-ui      Build the static musl/ncurses installer interface' \
	  '  installer         Validate and assemble offline installer runtime' \
	  '  iso               Build BIOS/UEFI hybrid ISO and release manifests' \
	  '  test-bios         Boot Live ISO in legacy BIOS QEMU' \
	  '  test-uefi         Boot Live ISO in UEFI QEMU' \
	  '  test-rescue       Boot the rescue menu entry in BIOS QEMU' \
	  '  test-install-bios Install and boot disposable BIOS virtual disk' \
	  '  test-install-uefi Install and boot disposable UEFI virtual disk' \
	  '  test-vga-installer Exercise the installer through the VGA keyboard' \
	  '  test-dual-console-bios  Test krn install and installed sessions on VGA plus serial' \
	  '  test-dual-console-uefi  Test dual-console installer under UEFI' \
	  '  test-dual-live-bios  Test simultaneous Live VGA and serial sessions' \
	  '  test-dual-rescue-bios  Test simultaneous Rescue VGA and serial sessions' \
	  '  test-network      Verify QEMU Ethernet DHCP' \
	  '  test-dhcp         Run isolated DHCP hook regression tests' \
	  '  test-storage      Verify QEMU AHCI storage and ext4' \
	  '  test-ram          Test Live and installed boots at 512/128/64 MiB' \
	  '  test-all          Run ISO, install, auth, network and storage checks' \
	  '  run               Run the Live ISO interactively' \
	  '  clean             Remove only distro/build and distro/output'

check:
	@./$(SCRIPTS)/check-deps.sh
	@for script in ./$(SCRIPTS)/*.sh ./installer/*.sh; do sh -n "$$script"; done
	@sh -n ./rootfs/usr/libexec/udhcpc.script
	@sh -n ./rootfs/etc/init.d/network
	@python3 -m py_compile ./$(SCRIPTS)/test-qemu.py ./$(SCRIPTS)/test-iso.py ./$(SCRIPTS)/repository.py ./$(SCRIPTS)/test-repository.py ./$(SCRIPTS)/test-dhcp.py

fetch:
	@./$(SCRIPTS)/fetch-sources.sh

kernel: check
	@./$(SCRIPTS)/build-kernel.sh

uapi: kernel
	@./$(SCRIPTS)/install-uapi.sh

musl: check fetch
	@./$(SCRIPTS)/build-musl.sh

busybox: musl uapi
	@./$(SCRIPTS)/build-busybox.sh

extra-userspace: busybox fetch
	@./$(SCRIPTS)/build-extra-userspace.sh

optional-userspace: extra-userspace fetch
	@./$(SCRIPTS)/build-optional-userspace.sh
	@./$(SCRIPTS)/build-krn.sh

krn: extra-userspace
	@./$(SCRIPTS)/build-krn.sh

userspace: extra-userspace

installer-tools: musl uapi fetch
	@./$(SCRIPTS)/build-installer-tools.sh

installer-ui: extra-userspace
	@./$(SCRIPTS)/build-installer-ui.sh

grub-tools: musl fetch
	@./$(SCRIPTS)/build-grub-tools.sh

rootfs: optional-userspace
	@./$(SCRIPTS)/build-rootfs.sh

live: kernel rootfs installer
	@./$(SCRIPTS)/build-live.sh

installer: installer-tools installer-ui grub-tools
	@sh -n ./installer/install.sh
	@test -x ./build/installer/installer-ui

iso: live
	@./$(SCRIPTS)/build-iso.sh

qemu-test: image
	@./$(SCRIPTS)/test-qemu.py

test-bios: iso
	@python3 ./$(SCRIPTS)/test-iso.py live --firmware bios

test-uefi: iso
	@python3 ./$(SCRIPTS)/test-iso.py live --firmware uefi

test-rescue: iso
	@python3 ./$(SCRIPTS)/test-iso.py rescue --firmware bios

test-install-bios: iso
	@python3 ./$(SCRIPTS)/test-iso.py install --firmware bios

test-install-uefi: iso
	@python3 ./$(SCRIPTS)/test-iso.py install --firmware uefi

test-vga-installer: iso
	@python3 ./$(SCRIPTS)/test-iso.py install-vga --firmware bios

test-dual-console-bios: iso
	@python3 ./$(SCRIPTS)/test-iso.py install-dual --firmware bios

test-dual-console-uefi: iso
	@python3 ./$(SCRIPTS)/test-iso.py install-dual --firmware uefi

test-dual-live-bios: iso
	@python3 ./$(SCRIPTS)/test-iso.py live-dual --firmware bios

test-dual-rescue-bios: iso
	@python3 ./$(SCRIPTS)/test-iso.py rescue-dual --firmware bios

test-network: iso
	@python3 ./$(SCRIPTS)/test-iso.py network --firmware bios

test-dhcp:
	@python3 ./$(SCRIPTS)/test-dhcp.py
	@if [ -x ./build/sysroot/bin/busybox ]; then \
	  KERNDD_TEST_BUSYBOX="$$(pwd)/build/sysroot/bin/busybox" python3 ./$(SCRIPTS)/test-dhcp.py; \
	fi

test-storage: iso
	@python3 ./$(SCRIPTS)/test-iso.py storage --firmware bios

test-ram: iso
	@set -e; for memory in 512 128 64; do \
	  python3 ./$(SCRIPTS)/test-iso.py live --firmware bios --memory "$$memory"; \
	  python3 ./$(SCRIPTS)/test-iso.py install --firmware bios --memory "$$memory"; \
	done

test-repository:
	@python3 ./$(SCRIPTS)/test-repository.py

test-all: iso test-repository test-dhcp
	@set -e; \
	  python3 ./$(SCRIPTS)/test-iso.py live --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py live --firmware uefi; \
	  python3 ./$(SCRIPTS)/test-iso.py rescue --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py install --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py install --firmware uefi; \
	  python3 ./$(SCRIPTS)/test-iso.py install-vga --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py live-dual --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py rescue-dual --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py install-dual --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py install-dual --firmware uefi; \
	  python3 ./$(SCRIPTS)/test-iso.py network --firmware bios; \
	  python3 ./$(SCRIPTS)/test-iso.py storage --firmware bios; \
	  for memory in 512 128 64; do \
	    python3 ./$(SCRIPTS)/test-iso.py live --firmware bios --memory "$$memory"; \
	    python3 ./$(SCRIPTS)/test-iso.py install --firmware bios --memory "$$memory"; \
	  done

run: iso
	@exec qemu-system-x86_64 -m 512 -cdrom "output/kerndd v$$(cat VERSION).iso" \
	  -boot d -serial mon:stdio -display none -no-reboot -nic none

clean:
	@./$(SCRIPTS)/clean.sh
