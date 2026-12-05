#-----------------------------------------------------------------------------
# File       : zcu106_hdmi_gs_audio.xdc
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-08
# License    : MIT
# Platform   : ZCU106 (ZynqMP ZU7EV), Vivado 2025.2
#-----------------------------------------------------------------------------
# Description:
# Constraint of the HDMI audio path of zcu106_hdmi_gs (AUDIO_EN 1, PLAN M7).
# zcu106_hdmi_gs.tcl adds this file for the implementation only.
#
# The MMCM aud_clk makes the audio clock (24.576 MHz) from pl_clk0. Thus
# Vivado times the paths between the two clocks as paths between related
# clocks. The audio formatter (C_MM2S_ASYNC_CLOCK 1) and hdmi_acr_ctrl use
# aud_clk as an asynchronous clock and have their own synchronizers. Without
# this constraint, 93 reset paths from rst100 into aud_fmt fail (WNS -2.936 ns,
# KNOWLEDGE K83).
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------
set_clock_groups -asynchronous -group [get_clocks -of_objects [get_pins -hier -filter {NAME =~ */aud_clk/inst/*mmcme4_adv_inst/CLKOUT0}]]
