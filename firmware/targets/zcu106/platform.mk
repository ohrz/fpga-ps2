#-----------------------------------------------------------------------------
# File       : platform.mk
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-07
# Platform   : ZCU106 (ZynqMP ZU7EV)
#-----------------------------------------------------------------------------
# Description:
# Board profile of zcu106 in fpga-ps2. Makefiles/common.mk includes this file
# for each flow. The values come from the base profile (platform-base.mk). This file
# changes only the values that are different in fpga-ps2.
# Makefiles/common.mk reads PLATFORM_FLOWS from the text of this file (sed),
# thus PLATFORM_FLOWS must be in this file.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

include firmware/targets/zcu106/platform-base.mk

# the flows of the base system, and the flows netboot and recomp of fpga-ps2
PLATFORM_FLOWS			:= vivado kernel boot rootfs netboot recomp

# kernel fragments of fpga-ps2 after the fragments of the base system (firmware/recomp/mk/kernel.mk)
RECOMP_KERNEL_FRAGMENTS	:= firmware/targets/zcu106/kernel-recomp.config

# HDMI output (firmware/targets/zcu106/sw/hdmi/README.md): FLOW=boot make copy puts this
# bitstream into BOOT.bin. The card keeps its own BOOT.bin.
BOOT_DEFAULT_TOPLEVEL	:= zcu106_hdmi

# directory below /srv/tftp
TFTP_DIR				:= recomp-zcu106
# host name of the board in the NFS root file system and in the ip= kernel argument
RECOMP_HOSTNAME			:= recomp-zcu106
# files that FLOW=netboot make tftpboot copies to /srv/tftp/TFTP_DIR, relative to
# firmware/build/zcu106/<version>. The base files are necessary: kernel and board DTB (FLOW=kernel make build).
# The HDMI files are optional: bitstream (FLOW=vivado build) and HDMI device tree (sw/hdmi/build-hdmi-dtb.sh).
# The boot menu entry (netboot/uEnv-recomp.txt) needs the HDMI files. Without them, boot the base
# system with the U-Boot commands that tftpboot shows.
RECOMP_TFTP_FILES		:= kernel/Image kernel/$(KERNEL_DTB)
# PL design of boot menu entry 3: zcu106_hdmi (HDMI design of the base system, default) or zcu106_hdmi_gs
# (HDMI design plus the FPGA GS, PLAN M5ak). Each design has a bitstream and a DTB (KNOWLEDGE K66).
# Example: PLATFORM=zcu106 FLOW=netboot RECOMP_DESIGN=zcu106_hdmi_gs make tftpboot
RECOMP_DESIGN			?= zcu106_hdmi
RECOMP_DESIGN_FILES_zcu106_hdmi		:= hw/bins/zcu106_hdmi.bit.bin hdmi/dts/system-zcu106-hdmi.dtb
RECOMP_DESIGN_FILES_zcu106_hdmi_gs	:= hw/bins/zcu106_hdmi_gs.bit.bin hdmi_gs/system-zcu106-hdmi-gs.dtb
RECOMP_TFTP_FILES_HDMI	:= $(RECOMP_DESIGN_FILES_$(RECOMP_DESIGN))
# number of the boot menu entry in the uEnv.txt of the card (0-2: entries of files/uEnv.txt)
RECOMP_BOOTMENU			:= 3
# XSA without the bitstream (write_hw_platform -fixed). The default export (-hw, extensible platform)
# stops with "platform.name needs to be set" for zcu106_hdmi (KNOWLEDGE K24). The device tree needs only the fixed XSA.
VIVADO_XSA_EXPORT_ARGS	:= --fixed
# processor of the PS for the aarch64 build of ps2-native-recomp (FLOW=recomp, clang -mcpu)
RECOMP_CPU				:= cortex-a53
