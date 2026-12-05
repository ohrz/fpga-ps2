#-----------------------------------------------------------------------------
# File       : platform-base.mk
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-10-18
# Platform   : ZCU106 (ZynqMP ZU7EV)
#-----------------------------------------------------------------------------
# Description:
# Base profile of zcu106 (the base system: kernel, boot, root file system, HDMI
# design). platform.mk includes this file and then changes some values.
# The variables are what the flow Makefiles need to know about the board
# (nothing else is board-specific in Makefiles/).
#-----------------------------------------------------------------------------

# PLATFORM_FLOWS: see platform.mk
# zynq | zynqmp: bootgen architecture (.bit.bin, BOOT.bin); pcie: no bootgen;
# Makefiles/arch-<arch>.mk supplies the defaults of the architecture (cross compiler, defconfig, ...)
PLATFORM_ARCH			:= zynqmp

# kernel (FLOW=kernel): defconfig + common/linux/kernel.config (+ optional files/kernel.config), bindeb-pkg; KERNEL_DTB is the board
# DTB collected next to the Image, KERNEL_DTS_FILES are copied from dts/ into the kernel tree
# (arch/<arch>/boot/dts/xilinx) before every build, KERNEL_PATCHES applied once by make patch
KERNEL_XILINX_DEVICE_TREE := zynqmp-zcu106-revA
KERNEL_DTB				:= zynqmp-zcu106-revA.dtb
# the board DTS of dts/ replaces the in-tree file
KERNEL_DTS_FILES		:= dts/zynqmp-zcu106-revA.dts
KERNEL_PATCHES			:=

# boot (FLOW=boot): FSBL, PMUFW, ATF and U-Boot from soc-prebuilt-firmware
BOOT_FIRMWARE			:= soc-prebuilt
BOOT_SOC_PREBUILT_PATH	:= zcu106-zynqmp
BOOT_SOC_DTB_LEGACY		:= system.dtb
BOOT_SOC_DTB_SDT		:= cortexa53-linux.dtb
# no system DTB of its own: BOOT.bin carries the soc-prebuilt DTB, Linux boots the kernel DTB
BOOT_SYSTEM_DTB			:=
BOOT_SYSTEM_DTB_SRC		:=
BOOT_SOC_DTB			:= soc-prebuild_system-zcu106.dtb
BOOT_KERNEL_DTB_PLAIN	:=
BOOT_DEFAULT_TOPLEVEL		:= zcu106_hdmi
BOOT_BIN_NOTE			:=
BOOT_NET				:= 1
BOARD_IP				?= $(LAB_BOARD_IP_zcu106)
TFTP_KERNEL				:= Image_kernel
TFTP_DTB				:= kernel-zynqmp-zcu106-revA.dtb
TFTP_CONSOLE			:= ttyPS0

# rootfs (FLOW=rootfs)
ROOTFS_BOOT_DEV			:= /dev/mmcblk0p1

