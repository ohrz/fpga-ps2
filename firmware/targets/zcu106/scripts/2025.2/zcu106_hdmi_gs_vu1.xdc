#-----------------------------------------------------------------------------
# File       : zcu106_hdmi_gs_vu1.xdc
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-13
# License    : MIT
# Platform   : ZCU106 (ZynqMP ZU7EV), Vivado 2025.2
#-----------------------------------------------------------------------------
# Description:
# Constraint of the paths between the GS clock and the VU clock of zcu106_hdmi_gs
# (GS_VU1 1, PLAN_PERFORMANCE D6). zcu106_hdmi_gs.tcl adds this file for the
# implementation only.
#
# The two clocks are outputs of the MMCM gs_clk. The VU clock (GS_VU_MHZ) is not
# always a divisor of the GS clock. Then the nearest edges of the two clocks can be
# very close, and Vivado times the paths with that small interval. vu1_port has
# synchronizers on all paths between the clocks (vu_xfifo with Gray pointers, two
# registers for the reset, the idle state and the counter handshake). Thus the
# paths only need a delay below one period of the GS clock: the Gray code then
# changes one bit at the synchronizer.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

set gs_c [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ */gs_clk/inst/*mmcme4_adv_inst/CLKOUT0}]]
set vu_c [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ */gs_clk/inst/*mmcme4_adv_inst/CLKOUT1}]]
set gs_p [get_property PERIOD $gs_c]
set_max_delay -datapath_only -from $gs_c -to $vu_c $gs_p
set_max_delay -datapath_only -from $vu_c -to $gs_c $gs_p
