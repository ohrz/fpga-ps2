#-----------------------------------------------------------------------------
# File       : lab.mk
#-----------------------------------------------------------------------------
# Description:
# The lab: the addresses that the flows use (network boot, NFS, DNS of the
# root file system, board address). Makefiles/common.mk includes this file
# before the board profile.
# The values below are placeholders for a typical home network. Put your own
# values into lab.local.mk in the repository root (not tracked, see .gitignore),
# for example:
#   LAB_TFTP_SERVER_IP  := 10.0.0.5
#   LAB_BOARD_IP_zcu106 := 10.0.0.21
# make lab prints the values.
#-----------------------------------------------------------------------------

-include $(dir $(lastword $(MAKEFILE_LIST)))../../lab.local.mk

# the lab network: board, TFTP/NFS server (this PC), router
LAB_NET				?= 192.168.1.0/24
LAB_NET_GATEWAY		?= 192.168.1.1
LAB_NET_MASK		?= 255.255.255.0
LAB_TFTP_SERVER_IP	?= 192.168.1.10
# DNS of the root file system when NetworkManager is off (NFS root): the router
LAB_FALLBACK_DNS	?= $(LAB_NET_GATEWAY)
# clients that can mount the NFS root
LAB_NFS_CLIENTS		?= $(LAB_NET)

# static address of the board (network boot, uEnv.txt)
LAB_BOARD_IP_zcu106	?= 192.168.1.21
