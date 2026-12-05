#-----------------------------------------------------------------------------
# File       : Makefile
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2023-12-20
# Last update: 2024-08-23
# Platform   : 
#-----------------------------------------------------------------------------
# Description:
#
# 
#-----------------------------------------------------------------------------
# Copyright (c) 2021-2024 by OHRZ
#-----------------------------------------------------------------------------
# Revisions  :
# Date        Version  Author          Description
# 2023-12-20  1.0      Konstantin      Created
#-----------------------------------------------------------------------------

#-----------------------------------------------------------------------------
# Board profile, supported platforms, Vivado version (Makefiles/common.mk)
#-----------------------------------------------------------------------------
include $(dir $(lastword $(MAKEFILE_LIST)))../common.mk



.PHONY: help

help::
	@echo 'FLOW=rootfs: Ubuntu 24.04 console rootfs (debootstrap, sudo)'
	@echo ''
	@echo '  PLATFORM=<platform> FLOW=rootfs make <action>'
	@echo '    build      debootstrap + chroot without questions, installs the kernel packages of FLOW=kernel make build'
	@echo '    package    firmware/build/<platform>/ubuntu24.04-console-rootfs.tgz'
	@echo '    write      SDCARD=/dev/sdX: erase partition 2, unpack the rootfs, fstab entry for /mnt/boot'
	@echo '    clean      remove the rootfs directory (sudo)'
	@echo ''
	@echo '  ROOTFS_PASSWORD=<pw>   root and fpga (default $(ROOTFS_PASSWORD), the same on all lab boards)'
	@echo '  ROOTFS_LOCALE, ROOTFS_TIMEZONE   (defaults $(ROOTFS_LOCALE), $(ROOTFS_TIMEZONE))'
	@echo '  ROOTFS_FALLBACK_DNS   DNS without NetworkManager, e.g. NFS root (default $(ROOTFS_FALLBACK_DNS))'
	@echo '  platforms: $(SUPPORTED_PLATFORMS)'


#-----------------------------------------------------------------------------
# rootFS create & build
#-----------------------------------------------------------------------------
# Image and packages of the last kernel build (FLOW=kernel make build)
KERNEL_OUT := firmware/build/$(PLATFORM)/$(VIVADO_VER)/kernel

# build directory and rootfs (debootstrap architecture ROOTFS_ARCH and boot partition
# ROOTFS_BOOT_DEV from the profile); the build asks no questions: locale and time zone
# below, ROOTFS_PASSWORD for root and fpga
STAGE			:= firmware/build/$(PLATFORM)
ROOTFS_DIR		:= $(STAGE)/ubuntu24.04-console-rootfs
# password of root and fpga: the same on all lab boards (user, 2026-11-07); empty: one prompt at the start
ROOTFS_PASSWORD	?= fpga
export ROOTFS_PASSWORD
ROOTFS_LOCALE	?= de_DE.UTF-8
ROOTFS_TIMEZONE	?= Europe/Berlin
# DNS server when no other one is configured (NFS root: NetworkManager stays off), the router
ROOTFS_FALLBACK_DNS ?= $(LAB_FALLBACK_DNS)
# board software copied to /home/fpga/software (firmware/common/software/board; the host side
# lives in software/host); the build clones upstream u-dma-buf into /home/fpga/git; hdmi-rx is
# staged separately below
ROOTFS_SOFTWARE	:= uio-dma uio-dma-loop uio-gpio uio-test

build:
	@$(ECHO) "Build RootFS"
	@test -f $(KERNEL_OUT)/kernel.release || { echo "ERROR: $(KERNEL_OUT) missing, run FLOW=kernel make build first"; exit 1; }
	@test ! -e $(ROOTFS_DIR) || { echo "ERROR: $(ROOTFS_DIR) exists, remove it first: PLATFORM=$(PLATFORM) FLOW=rootfs make clean"; exit 1; }

    # copy scripts to the build directory
	mkdir -p $(STAGE)
	cp firmware/common/scripts/create-ubuntu-rootfs.sh firmware/common/scripts/build-ubuntu24.04-console-rootfs.sh	$(STAGE)/

    # staging copies of an earlier run
	rm -rf $(STAGE)/debian $(STAGE)/software $(STAGE)/pl $(STAGE)/hdmi-rx

    # kernel packages of the last kernel build, the same build as boot/Image (installed in the chroot)
	mkdir -p $(STAGE)/debian/$(VIVADO_VER)/Kernel
	cp $(KERNEL_OUT)/*.deb										$(STAGE)/debian/$(VIVADO_VER)/Kernel/

    # copy the board software
	mkdir -p $(STAGE)/software
	cp -r $(addprefix firmware/common/software/board/,$(ROOTFS_SOFTWARE))	$(STAGE)/software/

    # PL files
	mkdir -p $(STAGE)/pl

    # HDMI input setup (/opt/hdmi-rx, hdmi-rx.service) for boards with sw/hdmi/hdmi-rx.conf:
    # common script and service, the board's configuration and EDID
	if [ -f firmware/targets/$(PLATFORM)/sw/hdmi/hdmi-rx.conf ]; then							\
		mkdir -p $(STAGE)/hdmi-rx;															\
		cp firmware/common/software/board/hdmi-rx/hdmi_rx_setup.sh firmware/common/software/board/hdmi-rx/hdmi-rx.service	\
		   firmware/targets/$(PLATFORM)/sw/hdmi/*	$(STAGE)/hdmi-rx/;							\
	fi

    # host name and settings for the build script
	echo "ubuntu-$(PLATFORM)" > $(STAGE)/hostname
	printf 'export PLATFORM=%s\nexport ROOTFS_ARCH=%s\nexport ROOTFS_LOCALE=%s\nexport ROOTFS_TIMEZONE=%s\nexport ROOTFS_FALLBACK_DNS=%s\n' "$(PLATFORM)" "$(ROOTFS_ARCH)" "$(ROOTFS_LOCALE)" "$(ROOTFS_TIMEZONE)" "$(ROOTFS_FALLBACK_DNS)" > $(STAGE)/platform.sh

    # run script
	cd $(STAGE) && ./create-ubuntu-rootfs.sh

#-----------------------------------------------------------------------------
# remove the rootfs directory (root-owned), refused while something is mounted in it
#-----------------------------------------------------------------------------
clean:
	@if findmnt -rno TARGET | grep -q "^$(CURDIR)/$(ROOTFS_DIR)/"; then echo "ERROR: something is mounted below $(ROOTFS_DIR), unmount it first"; exit 1; fi
	sudo rm -rf $(ROOTFS_DIR)

#-----------------------------------------------------------------------------
# rootFS package
#-----------------------------------------------------------------------------
package:
	@$(ECHO) "Package RootFS"

        # copy scripts to build/tmp directory
	cp firmware/common/scripts/package-ubuntu-rootfs.sh 		firmware/build/$(PLATFORM)/

        # run script
	cd firmware/build/$(PLATFORM);									\
	./package-ubuntu-rootfs.sh

#-----------------------------------------------------------------------------
# rootFS write to SD-Card
#
#   PLATFORM=<p> FLOW=rootfs SDCARD=/dev/sdX make write
#
#   SDCARD is the whole card (/dev/sdX or /dev/mmcblkN), partition 1 = boot
#   (FAT), partition 2 = rootfs. The card must be removable (or USB/MMC) and
#   must not be mounted. Partition 2 is erased after a confirmation.
#-----------------------------------------------------------------------------
# fstab entry for the boot partition, as seen on the board (ROOTFS_BOOT_DEV of the profile)
ROOTFS_FSTAB_BOOT := $(ROOTFS_BOOT_DEV)   /mnt/boot   auto   defaults   0  0

ROOTFS_TGZ := firmware/build/$(PLATFORM)/ubuntu24.04-console-rootfs.tgz

write:
	@$(ECHO) "Write RootFS to SD-Card"

	@set -e;																\
	dev="$(SDCARD)";														\
	if [ -z "$$dev" ]; then echo "ERROR: SDCARD is not set, e.g. SDCARD=/dev/sdX (see lsblk)"; exit 1; fi;	\
	if [ ! -f "$(ROOTFS_TGZ)" ]; then echo "ERROR: $(ROOTFS_TGZ) not found, run FLOW=rootfs make package first"; exit 1; fi;	\
	if [ ! -b "$$dev" ]; then echo "ERROR: $$dev is not a block device"; exit 1; fi;	\
	case "$$dev" in *[0-9]) part="$${dev}p" ;; *) part="$$dev" ;; esac;	\
	rm=$$(lsblk -dno RM "$$dev" | tr -d ' '); tran=$$(lsblk -dno TRAN "$$dev" | tr -d ' ');	\
	case "$$rm/$$tran/$$dev" in 1/*|*/usb/*|*/mmc/*|*/mmcblk*) ;;			\
		*) echo "ERROR: $$dev is neither removable nor USB/MMC (RM=$$rm TRAN=$$tran)"; exit 1 ;; esac;	\
	if [ ! -b "$${part}1" ] || [ ! -b "$${part}2" ]; then echo "ERROR: $${part}1 or $${part}2 missing (no card or not partitioned)"; exit 1; fi;	\
	if lsblk -no MOUNTPOINT "$$dev" | grep -q .; then echo "ERROR: $$dev is mounted, unmount it first"; exit 1; fi;	\
	lsblk -o NAME,SIZE,TRAN,MODEL,FSTYPE,LABEL "$$dev";						\
	printf "Erase %s and write the rootfs of $(PLATFORM)? [y/N] " "$${part}2"; read answer;	\
	[ "$$answer" = "y" ] || { echo "aborted"; exit 1; };					\
	trap 'sudo umount /mnt/usb1 /mnt/usb2 2>/dev/null || true' EXIT;		\
	sudo mkdir -p /mnt/usb1 /mnt/usb2;										\
	sudo mount "$${part}1" /mnt/usb1;										\
	sudo mount "$${part}2" /mnt/usb2;										\
	[ "$$(findmnt -no SOURCE /mnt/usb2)" = "$${part}2" ] || { echo "ERROR: /mnt/usb2 is not $${part}2"; exit 1; };	\
	sudo rm -rf --one-file-system /mnt/usb2/*;								\
	sudo tar xfz "$(ROOTFS_TGZ)" -C /mnt/usb2/;								\
	sudo mkdir -p /mnt/usb2/mnt/boot;										\
	grep -q "[[:space:]]/mnt/boot[[:space:]]" /mnt/usb2/etc/fstab 2>/dev/null ||		\
		echo "$(ROOTFS_FSTAB_BOOT)" | sudo tee -a /mnt/usb2/etc/fstab > /dev/null;	\
	echo "SD-card mounted: /mnt/usb1 (boot), /mnt/usb2 (rootfs)";			\
	printf "Copy additional files now if needed, press Enter to unmount "; read dummy;	\
	sync

# Makefile ends here
