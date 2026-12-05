#-----------------------------------------------------------------------------
# File       : Makefile
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-07
#-----------------------------------------------------------------------------
# Description:
# FLOW=netboot: the network boot of fpga-ps2 (boot menu entry RECOMP_BOOTMENU).
#   uenv      the uEnv.txt block for the lab card in firmware/build/<platform>/<version>/netboot
#   install   kernel modules of FLOW=kernel, host name, the uinput rule for the remote keyboard, the
#             groups input and audio of fpga, the SSH keys of RECOMP_SSH_KEYS and (if built) the HDMI
#             bundle into the NFS root file system (sudo)
#   tftpboot  NFS export of the root file system, kernel, DTBs and (if built) the bitstream to
#             /srv/tftp/TFTP_DIR (sudo)
#   clean     remove firmware/build/<platform>/<version>/netboot
# The other flows (vivado, kernel, boot, rootfs) are the flows of the base system.
# This flow has its own NFS export file (fpga-ps2-<platform>.exports), because the
# tftpboot of the base system writes base-<platform>.exports and replaces the export of the base system.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

include $(dir $(lastword $(MAKEFILE_LIST)))../common.mk

BOOT_DIR		:= firmware/build/$(PLATFORM)/$(VIVADO_VER)/boot
NETBOOT_DIR		?= firmware/build/$(PLATFORM)/$(VIVADO_VER)/netboot
NFS_ROOT		?= $(CURDIR)/firmware/build/$(PLATFORM)/ubuntu24.04-console-rootfs
# install: a file with SSH public keys for /home/fpga/.ssh/authorized_keys (for a remote keyboard over SSH), empty: no change
RECOMP_SSH_KEYS	?=
NFS_CLIENTS		?= $(LAB_NFS_CLIENTS)
TFTP_SERVER_IP	?= $(LAB_TFTP_SERVER_IP)
NET_GATEWAY		?= $(LAB_NET_GATEWAY)
NET_MASK		?= $(LAB_NET_MASK)
UENV_SRC		:= firmware/targets/$(PLATFORM)/netboot/uEnv-recomp.txt
UENV_OUT		:= $(NETBOOT_DIR)/uEnv-recomp.txt
EXPORTS_FILE	:= /etc/exports.d/fpga-ps2-$(PLATFORM).exports

KERNEL_OUT		:= firmware/build/$(PLATFORM)/$(VIVADO_VER)/kernel

# the TFTP files of the board profile: RECOMP_TFTP_FILES are necessary, RECOMP_TFTP_FILES_HDMI optional
BUILD_DIR		:= firmware/build/$(PLATFORM)/$(VIVADO_VER)
TFTP_FILES		:= $(addprefix $(BUILD_DIR)/,$(RECOMP_TFTP_FILES))
TFTP_FILES_HDMI	:= $(addprefix $(BUILD_DIR)/,$(RECOMP_TFTP_FILES_HDMI))
HDMI_READY		:= $(if $(TFTP_FILES_HDMI),$(if $(filter-out $(wildcard $(TFTP_FILES_HDMI)),$(TFTP_FILES_HDMI)),,1))
# PL design of the boot menu entry (RECOMP_DESIGN of the board profile): names of its bitstream and its DTB
HDMI_BIT		:= $(notdir $(filter %.bit.bin,$(RECOMP_TFTP_FILES_HDMI)))
HDMI_DTB		:= $(notdir $(filter %.dtb,$(RECOMP_TFTP_FILES_HDMI)))
ifneq ($(RECOMP_DESIGN),)
ifneq ($(words $(HDMI_BIT) $(HDMI_DTB)),2)
$(error "RECOMP_DESIGN=$(RECOMP_DESIGN) has no bitstream and DTB in the board profile (RECOMP_DESIGN_FILES_<design>)")
endif
endif

.PHONY: help uenv install tftpboot tftp-copy clean

help::
	@echo 'FLOW=netboot: network boot of fpga-ps2 (boot menu entry $(or $(RECOMP_BOOTMENU),<profile>))'
	@echo ''
	@echo '  PLATFORM=<platform> FLOW=netboot make <action>'
	@echo '    uenv       the block for the uEnv.txt of the lab card: $(NETBOOT_DIR)/uEnv-recomp.txt'
	@echo '    install    kernel modules, host name and (if built) the HDMI bundle into the NFS root (sudo)'
	@echo '    tftpboot   NFS export $(EXPORTS_FILE), files to /srv/tftp/$(or $(TFTP_DIR),<profile>) (sudo)'
	@echo '    tftp-copy  only the files to /srv/tftp/$(or $(TFTP_DIR),<profile>), sudo only if the directory is not writable'
	@echo '    clean      remove $(NETBOOT_DIR)'
	@echo ''
	@echo '  NFS_ROOT=<dir>      root file system over NFS (default $(NFS_ROOT))'
	@echo '  NFS_CLIENTS=<net>   clients of the export (default $(NFS_CLIENTS))'
	@echo '  RECOMP_DESIGN=<d>   PL design of the boot menu entry (now $(RECOMP_DESIGN): $(HDMI_BIT) $(HDMI_DTB))'
	@echo '  platforms: $(SUPPORTED_PLATFORMS)'

uenv:
	mkdir -p $(NETBOOT_DIR)
	sed -e 's|@TFTP_DIR@|$(TFTP_DIR)|g' -e 's|@NFS_ROOT@|$(NFS_ROOT)|g' -e 's|@TFTP_SERVER_IP@|$(TFTP_SERVER_IP)|g'	\
		-e 's|@NET_GATEWAY@|$(NET_GATEWAY)|g' -e 's|@NET_MASK@|$(NET_MASK)|g' -e 's|@HOSTNAME@|$(RECOMP_HOSTNAME)|g'	\
		-e 's|@BOOTMENU@|$(RECOMP_BOOTMENU)|g' -e 's|@BASE_DTB@|$(KERNEL_DTB)|g' -e 's|@DESIGN@|$(RECOMP_DESIGN)|g'	\
		-e 's|@HDMI_BIT@|$(HDMI_BIT)|g' -e 's|@HDMI_DTB@|$(HDMI_DTB)|g' $(UENV_SRC) > $(UENV_OUT)
	@! grep -n '@[A-Z_]*@' $(UENV_OUT) || { echo "ERROR: placeholders left in $(UENV_OUT)"; exit 1; }
	@echo "block for the lab card: $(UENV_OUT) (append it one time, see README.md)"

# The NFS root gets the files of the linux-image package of the last kernel build (FLOW=kernel make build).
# The kernel release stays the same after a new build with changed options, thus FLOW=rootfs does not
# install the package again. Then the host name, and the HDMI bundle only when the HDMI files exist. The HDMI
# installer of the base system needs a boot directory with BOOT.bin (FLOW=boot make copy).
# Ubuntu 24.04 has the merged /usr: /lib, /bin and /sbin are links into /usr. "dpkg-deb -x" replaces the
# link /lib with a directory (KNOWLEDGE K17), then the root file system has no /lib/ld-linux-aarch64.so.1.
# Thus tar extracts the package with --keep-directory-symlink. usrmerge_repair moves a /lib directory into
# /usr/lib and makes the link again. install runs it before and after the HDMI installer of the base system,
# because that installer also uses "dpkg-deb -x".
define usrmerge_repair
	for d in lib bin sbin; do													\
		if [ -d $(NFS_ROOT)/$$d ] && [ ! -L $(NFS_ROOT)/$$d ]; then						\
			echo "repair: $(NFS_ROOT)/$$d is a directory, move it into usr/$$d";				\
			sudo cp -a $(NFS_ROOT)/$$d/. $(NFS_ROOT)/usr/$$d/ && sudo rm -rf $(NFS_ROOT)/$$d &&		\
			sudo ln -s usr/$$d $(NFS_ROOT)/$$d || exit 1;									\
		fi;																			\
	done
	test -e $(NFS_ROOT)/lib/ld-linux-aarch64.so.1 || { echo "ERROR: $(NFS_ROOT)/lib/ld-linux-aarch64.so.1 missing"; exit 1; }
endef

install:
	@test -d $(NFS_ROOT)/etc || { echo "ERROR: $(NFS_ROOT) missing, run PLATFORM=$(PLATFORM) FLOW=rootfs make build"; exit 1; }
	@test -f $(KERNEL_OUT)/kernel.release || { echo "ERROR: $(KERNEL_OUT) missing, run PLATFORM=$(PLATFORM) FLOW=kernel make build"; exit 1; }
	$(usrmerge_repair)
	rel=$$(cat $(KERNEL_OUT)/kernel.release);											\
	deb=$$(ls $(KERNEL_OUT)/linux-image-$${rel}_*.deb 2>/dev/null || ls $(KERNEL_OUT)/linux-image-*.deb);	\
	dpkg-deb --fsys-tarfile $$deb | sudo tar -x --keep-directory-symlink -C $(NFS_ROOT) &&			\
	sudo depmod -b $(NFS_ROOT) $$rel &&														\
	echo "kernel $$rel: modules of $$(basename $$deb) in $(NFS_ROOT)"
	echo $(RECOMP_HOSTNAME) | sudo tee $(NFS_ROOT)/etc/hostname
	grep -q '[[:space:]]$(RECOMP_HOSTNAME)$$' $(NFS_ROOT)/etc/hosts ||							\
		echo "127.0.1.1	$(RECOMP_HOSTNAME)" | sudo tee -a $(NFS_ROOT)/etc/hosts
	# remote keyboard and controller over SSH (uinput as fpga, KNOWLEDGE K81)
	echo 'KERNEL=="uinput", GROUP="input", MODE="0660"' | sudo tee $(NFS_ROOT)/etc/udev/rules.d/60-uinput-input.rules
	# uinput is a module: load it at boot, else /dev/uinput is a static node of root with mode 0600 (K81)
	echo uinput | sudo tee $(NFS_ROOT)/etc/modules-load.d/uinput.conf
	sudo usermod -R $(NFS_ROOT) -aG input fpga
	# HDMI sound of zcu106_hdmi_gs for programs of fpga (/dev/snd, PLAN M7)
	sudo usermod -R $(NFS_ROOT) -aG audio fpga
	if [ -n "$(RECOMP_SSH_KEYS)" ]; then											\
		sudo install -d -m 700 -o 1000 -g 1000 $(NFS_ROOT)/home/fpga/.ssh &&						\
		sudo install -m 600 -o 1000 -g 1000 $(RECOMP_SSH_KEYS) $(NFS_ROOT)/home/fpga/.ssh/authorized_keys;		\
	fi
ifeq ($(HDMI_READY),1)
	@test -f $(BOOT_DIR)/BOOT.bin || { echo "ERROR: $(BOOT_DIR)/BOOT.bin missing, run PLATFORM=$(PLATFORM) FLOW=boot make copy"; exit 1; }
	sudo VIVADO_VER=$(VIVADO_VER) firmware/common/scripts/install-hdmi-bundle.sh $(PLATFORM) $(BOOT_DIR) $(NFS_ROOT)
	$(usrmerge_repair)
else
	@echo "no HDMI files ($(RECOMP_TFTP_FILES_HDMI)): base system without the HDMI bundle"
endif

tftpboot:
	@for f in $(TFTP_FILES); do test -f $$f || { echo "ERROR: $$f missing, run PLATFORM=$(PLATFORM) FLOW=kernel make build"; exit 1; }; done
	@test -d $(NFS_ROOT)/etc || { echo "ERROR: $(NFS_ROOT) missing, run PLATFORM=$(PLATFORM) FLOW=rootfs make build"; exit 1; }
	sudo mkdir -p /etc/exports.d
	echo "$(NFS_ROOT) $(NFS_CLIENTS)(rw,sync,no_root_squash,no_subtree_check)" | sudo tee $(EXPORTS_FILE)
	sudo exportfs -arv
	sudo mkdir -p /srv/tftp/$(TFTP_DIR)
	sudo cp $(TFTP_FILES) /srv/tftp/$(TFTP_DIR)/
ifeq ($(HDMI_READY),1)
	sudo cp $(TFTP_FILES_HDMI) /srv/tftp/$(TFTP_DIR)/
else
    # an old HDMI bitstream must not stay: the boot menu entry boots HDMI when the bitstream is there
	sudo rm -f $(addprefix /srv/tftp/$(TFTP_DIR)/,$(notdir $(TFTP_FILES_HDMI)))
endif
	sudo chmod -R a+rX /srv/tftp/$(TFTP_DIR)
	@echo "TFTP: /srv/tftp/$(TFTP_DIR) ($(notdir $(TFTP_FILES) $(if $(HDMI_READY),$(TFTP_FILES_HDMI)))), NFS: $(NFS_ROOT)"
	@echo ""
	@echo "Boot menu entry $(RECOMP_BOOTMENU) on the lab card: PLATFORM=$(PLATFORM) FLOW=netboot make uenv (README.md)."
	@echo "Boot one time without a change on the card: stop U-Boot ('Hit any key'), then type:"
	@echo "  setenv serverip $(TFTP_SERVER_IP); setenv ipaddr $(BOARD_IP); setenv netmask $(NET_MASK); setenv gatewayip $(NET_GATEWAY)"
	@echo "  tftpboot 0x00200000 $(TFTP_DIR)/Image && tftpboot 0x00100000 $(TFTP_DIR)/$(KERNEL_DTB)"
	@echo '  setenv bootargs "console=$(TFTP_CONSOLE),115200 root=/dev/nfs rw nfsroot=$(TFTP_SERVER_IP):$(NFS_ROOT),v3,tcp ip=$(BOARD_IP):$(TFTP_SERVER_IP):$(NET_GATEWAY):$(NET_MASK):$(RECOMP_HOSTNAME):eth0:off cpuidle.off=1 cma=256M uio_pdrv_genirq.of_id=generic-uio net.ifnames=0"'
	@echo "  booti 0x00200000 - 0x00100000"
	@echo "For the PL design $(RECOMP_DESIGN), type these commands in place of the DTB tftpboot:"
	@echo '  tftpboot 0x04000000 $(TFTP_DIR)/$(HDMI_BIT) && fpga load 0 0x04000000 $${filesize}'
	@echo '  tftpboot 0x00100000 $(TFTP_DIR)/$(HDMI_DTB)'

# Only the TFTP files (a new bitstream or DTB), no NFS export. If the user owns the TFTP directory
# (sudo chown -R <user>: /srv/tftp/<dir>, one time), no sudo is necessary (KNOWLEDGE K74).
tftp-copy:
	@for f in $(TFTP_FILES) $(if $(HDMI_READY),$(TFTP_FILES_HDMI)); do test -f $$f || { echo "ERROR: $$f missing"; exit 1; }; done
	@d=/srv/tftp/$(TFTP_DIR); if [ -d $$d ] && [ -w $$d ]; then s=; else s=sudo; $$s mkdir -p $$d; fi;	\
	$$s cp $(TFTP_FILES) $(if $(HDMI_READY),$(TFTP_FILES_HDMI)) $$d/ && $$s chmod -R a+rX $$d/ &&			\
	echo "TFTP: $$d ($(notdir $(TFTP_FILES) $(if $(HDMI_READY),$(TFTP_FILES_HDMI))))$${s:+ with sudo}" &&	\
	(cd $$d && md5sum $(notdir $(TFTP_FILES) $(if $(HDMI_READY),$(TFTP_FILES_HDMI))))

clean:
	rm -rf $(NETBOOT_DIR)

# Makefile ends here
