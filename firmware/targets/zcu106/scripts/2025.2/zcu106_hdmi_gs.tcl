#-----------------------------------------------------------------------------
# File       : zcu106_hdmi_gs.tcl
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-08
# Platform   : ZCU106 (ZynqMP ZU7EV), Vivado 2025.2
#-----------------------------------------------------------------------------
# Description:
# Vivado project zcu106_hdmi_gs: the HDMI design of the base system with the FPGA GS
# (PLAN M5, KNOWLEDGE K55 and K65).
#   PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make create
#   PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make build
# Run Vivado only in a systemd-run scope with a memory limit (the device has a large design).
#
# The script does not copy the design of the base system. It runs the project
# script zcu106_hdmi.tcl of the base system (link in this directory) with a
# different project name. Then it adds these items to the block design:
#   gs        module reference gs_top_axi (firmware/recomp/hdl/gs)
#   gs_rst    proc_sys_reset for the GS clock
#   gs_lite   smartconnect: M_AXI_HPM1_FPD to the registers (AXI4-Lite)
#   gs_axi    smartconnect: the 3 masters of the GS to S_AXI_HP2_FPD.
#             With GS_AXI_DIRECT 1 the design has no gs_axi. Each master goes
#             to its own PS port (KNOWLEDGE K229, PLAN_PERFORMANCE A2c):
#             m_mem_axi S_AXI_HP2_FPD, m_gif_axi S_AXI_HP0_FPD (free with
#             GS_NO_RX 1), m_fb_axi S_AXI_HPC0_FPD, m_p1_axi S_AXI_HPC1_FPD.
#   gs_clk    clk_wiz (MMCM): GS clock GS_MHZ (default 200 MHz) from pl_clk0
#   irq_cat   input 6 is the interrupt of the GS (pl_ps_irq0 bit 6)
# With AUDIO_EN 1 (default), section 5 adds the HDMI audio path of the AMD
# HDMI example design (PLAN M7, KNOWLEDGE K82 and K83):
#   aud_clk   clk_wiz (MMCM): audio master clock 24.576 MHz (512 x 48 kHz)
#             from pl_clk0
#   aud_rst   proc_sys_reset for aud_clk (aud_mreset of the formatter)
#   aud_fmt   audio_formatter 1.0, MM2S only, 2 channels, PCM to AES3.
#             m_axis_mm2s goes to hdmi_tx/AUDIO_IN.
#   aud_acr   hdmi_acr_ctrl 1.0 (HDMI 2.0, Tx only): N from the driver, CTS
#             from the TMDS clock and aud_clk, to hdmi_tx/acr_*
#   aud_axi   smartconnect: m_axi_mm2s of the formatter to S_AXI_HP3_FPD
#   axi_lite_sc  two more masters (M07 formatter, M08 ACR)
#   irq_cat   input 7 is irq_mm2s of the formatter (pl_ps_irq0 bit 7)
# The constraint file zcu106_hdmi_gs_audio.xdc (in this directory) makes
# aud_clk asynchronous to the other clocks. The device tree overlay
# firmware/recomp/dts/zcu106-hdmi-gs-audio.dtso belongs to this part.
#
# Clock: the BOOT.bin on the card belongs to another design. Its FSBL does not
# set the PL clocks of this design (firmware/targets/zcu106/sw/hdmi/README.md).
# Thus the GS clock comes from an MMCM on pl_clk0 (100 MHz, used by the HDMI
# design), not from pl_clk2. M_AXI_HPM1_FPD and S_AXI_HP2_FPD are 128 bits
# wide, the reset width of the PS (FPD_SLCR AFI_FS and AFIFM RDCTRL/WRCTRL).
#
# Addresses:
#   0xB0000000 (64 KB)  registers of the GS (gs_regs.h)
#   the masters see the low DDR (0x00000000, 2 GB)
#   GS_MEM_MB           AXI address of the GS memory in MiB (default 1792 =
#                       0x70000000). The kernel must not use this memory.
#   0xA0080000 (64 KB)  aud_fmt s_axi_lite (AUDIO_EN 1)
#   0xA0090000 (64 KB)  aud_acr axi (AUDIO_EN 1)
#   the formatter master sees the low DDR and the high DDR (the ALSA driver
#   sets a 64-bit DMA mask)
#
# Environment (optional): GS_MHZ, GS_MEM_MB, GS_CORE_EN (1 or 0), GS_HDL_DIR
# (directory with the VHDL files of the GS, default firmware/recomp/hdl/gs),
# GS_MEM_ONCHIP (1 or 0, default 0): 1 puts the GS memory on chip (gs_pcache,
# 96 URAM and 128 BRAM36). The DDR region at GS_MEM_MB stays the backing store.
# AUDIO_EN (1 or 0, default 1). AUDIO_EN 0 gives the design without audio.
# GS_NO_RX (1 or 0, default 0): 1 removes the HDMI input (hdmi_rx, frmbuf_wr,
#   about 17000 LUTs, section 6). The GS does not use it. Build the DTB with
#   the same GS_NO_RX value (build-gs-dtb.sh, overlay zcu106-hdmi-gs-norx.dtso).
# GS_TEX_COMPACT (1 or 0, default 0): 1 selects the compact bilinear filter of gs_core (16 clocks).
# GS_LIN_FIXED (1 or 0, default 0): 1 selects the fixed point bilinear filter of gs_core (4 clocks, PLAN D17, class R).
# GS_LIN_DIRECT (1 or 0, default 0): 1 gives the fractions of a bilinear item from the core to the texture unit (16 clocks less).
# GS_LIN_FASTSUB (1 or 0, default 0): 1 selects the integer path of the bilinear address unit (6 clocks, exact). Needs GS_LIN_DIRECT=1.
# GS_LIN_SHORT (1 or 0, default 0): 1 selects the short decode and TFX stages of the bilinear path (4 clocks less, exact).
# GS_PIX_SHORT (1 or 0, default 0): 1 selects gs_pixel with 5 clocks (gs_blend with 3 clocks, exact).
# GS_SB_FAST (1 or 0, default 0): 1 selects the short release of the word scoreboard (1 clock less, exact).
# GS_URAM_CAS (default 0): URAM blocks in one cascade chain of a bank of gs_pstore. 0 puts all 24 blocks in one chain.
# GS_FAST_FP (1 or 0, default 0): 1 selects the FAST fp32 units of gs_tri_stq and gs_sprite_uv.
# GS_TEX_HUM (1 or 0, default 0): 1 selects the texture cache with hit under miss (gs_texc_hum) in gs_core.
# GS_MEM_QUAD (1 or 0, default 0): 1 selects gs_quad_path (4 pixel lanes, 8 banks) as the GS memory on chip.
#   The triangles go as quads to the 4 lanes. GS_MEM_ONCHIP has then no effect.
# GS_QTEX (1 or 0, default 1): with GS_MEM_QUAD, 1 also draws the bilinear textured triangles as quads
#   (gs_tri_qtex, about 146000 LUTs). 0 draws them with the old path.
# GS_TRI_COV (1 or 0, default 0): 1 selects gs_tri_cov (8 scan positions of a triangle in each clock) in gs_core.
# GS_TEX_LINE (1 or 0, default 0): 1 fills a line of the texture cache with one read of 16 words (line lane of
#   gs_pcache). Needs GS_MEM_ONCHIP=1, GS_MEM_QUAD=0 and GS_TEX_HUM=0.
# GS_PERF_CLASS (1 or 0, default 0): 1 changes 8 performance counters of gs_core to the class counters (header of
#   gs_core). Only for a measurement build.
# GS_DUAL_WR (1 or 0, default 0): 1 writes the frame word and the Z word of a pixel in one clock (second write port
#   of gs_core, second write lane of gs_pcache). Needs GS_MEM_ONCHIP=1, GS_MEM_QUAD=0 and GS_TEX_HUM=0.
# GS_TILE (1 or 0, default 0): 1 draws a SPRITE without texture in tiles of 8 pixels (gs_tile of gs_core, tile lane
#   of gs_pcache). Needs GS_MEM_ONCHIP=1, GS_MEM_QUAD=0 and GS_TEX_HUM=0.
# GS_TRI_FIXED (1 or 0, default 0): 1 selects gs_tri_dda for the attributes of a triangle (integer planes, no float
#   unit). The pictures follow the CPU GS with PS2_GS_TRI_FIXED=1, not the float model. Needs GS_MEM_QUAD=0.
# GS_TTILE (1 or 0, default 0): 1 draws a TRIANGLE with the bilinear filter in tiles of 8 pixels (gs_ttile with 2
#   texture lanes, gs_tile). Needs GS_TILE=1, GS_TRI_FIXED=1, GS_TEX_LINE=1, GS_LIN_FIXED=1, GS_LIN_DIRECT=1,
#   GS_LIN_SHORT=1 and GS_LIN_FASTSUB=1.
# GS_SPR_FIXED (1 or 0, default 0): 1 sends a SPRITE with texture through gs_tri_dda (integer planes). The pictures
#   follow the CPU GS with PS2_GS_SPR_FIXED=1. Needs GS_TTILE=1.
# GS_TT_NOTEX (1 or 0, default 0): 1 draws a TRIANGLE without texture in tiles (gs_ttile). Needs GS_TTILE=1.
# GS_TT_NEAR (1 or 0, default 0): 1 draws a primitive with texture and the nearest filter in tiles (gs_ttile, the
#   texture lanes). Needs GS_TTILE=1.
# GS_TT_LANES (2 or 4, default 2): number of texture lanes of gs_ttile. The tile path issues a maximum of this
#   number of pixels with texture in one clock.
# GS_TT_CHAIN (1 or 0, default 0): 1 lets the next tile triangle with the same context start while the triangle
#   before is in gs_ttile and gs_tile (PLAN_PERFORMANCE S9a). Needs GS_TTILE=1.
# GS_TT_PIPE (1 or 0, default 0): 1 lets gs_tri_dda do the setup of the next tile triangle of a chain while it
#   rasters the triangle before (PLAN_PERFORMANCE S9b). Needs GS_TT_CHAIN=1.
# GS_VU1 (1 or 0, default 0): 1 puts VU1 into the GIF stream (vu1_port and vu1_core of GS_VU_DIR, default
#   firmware/recomp/hdl/vu). The VU clock is the second output of gs_clk. The runtime needs PS2_VU1_FPGA=1.
# GS_VU_MHZ (default GS_MHZ / 2): frequency of the VU clock (GS_VU1 1). vu1_port has synchronizers between the two
#   clocks, and zcu106_hdmi_gs_vu1.xdc limits the delay of these paths (PLAN_PERFORMANCE D6).
# GS_PHYS_OPT (1 or 0, default 1): 1 runs phys_opt_design with AggressiveExplore after the placement and after the
#   route (run impl_1). This closes small timing violations of the 200 MHz clock.
# The device tree must agree with AUDIO_EN (build-gs-dtb.sh reads the same
# value).
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

set gs_script_dir [file dirname [file normalize [info script]]]
set gs_repo       [file normalize "$gs_script_dir/../../../../.."]
proc gs_env {name default} {
  if {[info exists ::env($name)] && $::env($name) ne ""} { return $::env($name) }
  return $default
}
set gs_hdl_dir [file normalize [gs_env GS_HDL_DIR "$gs_repo/firmware/recomp/hdl/gs"]]
set gs_mhz     [gs_env GS_MHZ 200]
set gs_mem_mb  [gs_env GS_MEM_MB 1792]
set gs_core_en [expr {[gs_env GS_CORE_EN 1] ? "true" : "false"}]
set gs_mem_onchip [expr {[gs_env GS_MEM_ONCHIP 0] ? "true" : "false"}]
set audio_en   [expr {[gs_env AUDIO_EN 1] ? 1 : 0}]
set gs_tex_compact [expr {[gs_env GS_TEX_COMPACT 0] ? "true" : "false"}]
set gs_lin_fixed [expr {[gs_env GS_LIN_FIXED 0] ? "true" : "false"}]
set gs_lin_direct [expr {[gs_env GS_LIN_DIRECT 0] ? "true" : "false"}]
set gs_lin_fastsub [expr {[gs_env GS_LIN_FASTSUB 0] ? "true" : "false"}]
set gs_lin_short [expr {[gs_env GS_LIN_SHORT 0] ? "true" : "false"}]
set gs_pix_short [expr {[gs_env GS_PIX_SHORT 0] ? "true" : "false"}]
set gs_sb_fast [expr {[gs_env GS_SB_FAST 0] ? "true" : "false"}]
set gs_uram_cas [gs_env GS_URAM_CAS 0]
set gs_fast_fp [expr {[gs_env GS_FAST_FP 0] ? "true" : "false"}]
set gs_tex_hum [expr {[gs_env GS_TEX_HUM 0] ? "true" : "false"}]
set gs_mem_quad [expr {[gs_env GS_MEM_QUAD 0] ? "true" : "false"}]
set gs_qtex [expr {[gs_env GS_QTEX 1] ? "true" : "false"}]
set gs_tri_cov [expr {[gs_env GS_TRI_COV 0] ? "true" : "false"}]
set gs_tex_line [expr {[gs_env GS_TEX_LINE 0] ? "true" : "false"}]
set gs_perf_class [expr {[gs_env GS_PERF_CLASS 0] ? "true" : "false"}]
set gs_dual_wr [expr {[gs_env GS_DUAL_WR 0] ? "true" : "false"}]
set gs_tile [expr {[gs_env GS_TILE 0] ? "true" : "false"}]
set gs_tri_fixed [expr {[gs_env GS_TRI_FIXED 0] ? "true" : "false"}]
set gs_ttile [expr {[gs_env GS_TTILE 0] ? "true" : "false"}]
set gs_spr_fixed [expr {[gs_env GS_SPR_FIXED 0] ? "true" : "false"}]
set gs_tt_notex [expr {[gs_env GS_TT_NOTEX 0] ? "true" : "false"}]
set gs_tt_near [expr {[gs_env GS_TT_NEAR 0] ? "true" : "false"}]
set gs_tt_lanes [gs_env GS_TT_LANES 2]
set gs_tt_chain [expr {[gs_env GS_TT_CHAIN 0] ? "true" : "false"}]
set gs_tt_pipe [expr {[gs_env GS_TT_PIPE 0] ? "true" : "false"}]
# GS_OVL_RECT (1 or 0, default 0): 1 gives the overlap rule of a SPRITE the pages of the sprite rectangle and a 2D
#   test of the page rows and columns, and the shifted rectangle rule of a SPRITE (KNOWLEDGE K161).
set gs_ovl_rect [expr {[gs_env GS_OVL_RECT 0] ? "true" : "false"}]
# GS_TEX_PREF (1 or 0, default 0): 1 gives the texture cache of the pixel path a prefetch of the next line for
#   nearest quads (KNOWLEDGE K172).
set gs_tex_pref [expr {[gs_env GS_TEX_PREF 0] ? "true" : "false"}]
# GS_TEX_LOOK (0 to 31, default 0): look ahead of the texture cache of the pixel path in quads, with a write update
#   that can wait for the write port (PLAN_PERFORMANCE G8, KNOWLEDGE K193).
set gs_tex_look [gs_env GS_TEX_LOOK 0]
# GS_TT_SET_BITS (2 to 7, default 5): 2 ** GS_TT_SET_BITS sets of 4 lines in the cache of each texture lane of
#   gs_ttile (KNOWLEDGE K175). Each step up doubles the block RAM of the lane caches.
set gs_tt_set_bits [gs_env GS_TT_SET_BITS 5]
# GS_TT_CT16 (1 or 0, default 0): 1 sends a frame in PSMCT16 or PSMCT16S through the tile path (KNOWLEDGE K182).
set gs_tt_ct16 [expr {[gs_env GS_TT_CT16 0] ? "true" : "false"}]
# GS_TT_PREF (1 or 0, default 0): 1 gives the cache of each texture lane a prefetch of the next line (KNOWLEDGE K182).
set gs_tt_pref [expr {[gs_env GS_TT_PREF 0] ? "true" : "false"}]
# GS_TT_LOOK (0 to 16, default 0): each texture lane looks up to GS_TT_LOOK quads ahead of its cache, 0 is off
#   (KNOWLEDGE K183).
set gs_tt_look [gs_env GS_TT_LOOK 0]
# GS_TT_SBUF (1 or 0, default 0): 1 gives each texture lane a line buffer of 2 lines. Needs GS_TT_LOOK > 0 (KNOWLEDGE K184).
set gs_tt_sbuf [expr {[gs_env GS_TT_SBUF 0] ? "true" : "false"}]
# GS_XF_GROUP (1 or 0, default 0): 1 lets gs_xfer write 4 pixels in each clock for PSMT4 IMAGE transfers with
#   DSAX and RRW multiples of 32 (KNOWLEDGE K188).
set gs_xf_group [expr {[gs_env GS_XF_GROUP 0] ? "true" : "false"}]
# GS_TT_SBOX (1 or 0, default 0): 1 lets gs_tile check a textured SPRITE of the tile path with the sprite rectangle,
#   not with the full SCISSOR area (KNOWLEDGE K196).
set gs_tt_sbox [expr {[gs_env GS_TT_SBOX 0] ? "true" : "false"}]
# GS_TT_SUFAST (1 or 0, default 0): 1 gives gs_tri_dda the faster setup of about 24 clocks (KNOWLEDGE K200).
set gs_tt_sufast [expr {[gs_env GS_TT_SUFAST 0] ? "true" : "false"}]
# GS_TT_COV2 (1 or 0, default 0): 1 gives gs_tri_dda a second gs_tri_cov for the queued triangle (KNOWLEDGE K200).
set gs_tt_cov2 [expr {[gs_env GS_TT_COV2 0] ? "true" : "false"}]
# GS_TCOPY (1 or 0, default 0, needs GS_TILE 1 and GS_TTILE 1): 1 lets gs_tile copy the texels of a SPRITE that has
#   a texture without CLUT and exactly one texel for each pixel (KNOWLEDGE K256).
set gs_tcopy [expr {[gs_env GS_TCOPY 0] ? "true" : "false"}]
# GS_TT_ZPRE (1 or 0, default 0, needs GS_TT_CHAIN 1 and GS_TT_PIPE 1): 1 gives gs_ttile an early Z test of each
#   tile record (KNOWLEDGE K263).
set gs_tt_zpre [expr {[gs_env GS_TT_ZPRE 0] ? "true" : "false"}]
# GS_TT_ZPART removes hidden pixels from mixed records after the early Z test.
set gs_tt_zpart [expr {[gs_env GS_TT_ZPART 0] ? "true" : "false"}]
if {$gs_tt_zpart && !$gs_tt_zpre} { error "GS_TT_ZPART needs GS_TT_ZPRE=1" }
# GS_TILE_RQ (0, 1 or 2, default 0): structure of the read request of gs_tile, the same decisions in the same clocks
#   (M14-T1). 1: a launch without a read does not use the address check. 2: also a table for the address check.
set gs_tile_rq [gs_env GS_TILE_RQ 0]
# GS_TT_SPAN (1 or 0, default 0): 1 lets gs_tri_cov scan in each tile line only the columns of the triangle, not the
#   full box (KNOWLEDGE K266).
set gs_tt_span [expr {[gs_env GS_TT_SPAN 0] ? "true" : "false"}]
# GS_TT_CHPRIM (1 or 0, default 0, needs GS_TT_CHAIN 1): a PRIM write with the same value does not end a tile chain
#   (KNOWLEDGE K232).
set gs_tt_chprim [expr {[gs_env GS_TT_CHPRIM 0] ? "true" : "false"}]
# GS_XF_TILE (1 or 0, default 0, needs GS_TILE 1 and GS_MEM_ONCHIP 1): aligned PSMCT32 IMAGE transfers write 4 pixels
#   in each clock through the tile lane of gs_pcache (KNOWLEDGE K233).
set gs_xf_tile [expr {[gs_env GS_XF_TILE 0] ? "true" : "false"}]
# GS_CH_FAST (0 to 7, default 0, needs GS_TT_CHAIN 1 and GS_TT_PIPE 1): faster tile chain (KNOWLEDGE K239). The value
#   is a sum: 1 early copy of the planes in gs_ttile, 2 short decision of a triangle of a chain, 4 vertex pops while
#   a triangle waits in the setup pipe.
set gs_ch_fast [gs_env GS_CH_FAST 0]
set gs_pc_nb [expr {[gs_env GS_MEM_QUAD 0] ? 8 : 4}]
set gs_vu1 [expr {[gs_env GS_VU1 0] ? 1 : 0}]
# GS_VU_PF_LOG2 (default 11): depth of the PATH1 FIFO of vu1_port, 2 ** GS_VU_PF_LOG2 quadwords (GS_VU1 1)
set gs_vu_pf_log2 [gs_env GS_VU_PF_LOG2 11]
# GS_VU_PF_REG (1 or 0, default 0): output register of the PATH1 FIFO of vu1_port (M14-T1d)
set gs_vu_pf_reg [expr {[gs_env GS_VU_PF_REG 0] ? "true" : "false"}]
# GS_VU_P1DDR (1 or 0, default 0, only with GS_VU1 1): overflow ring of the PATH1 FIFO in DDR (vu_p1ddr, 16 MiB at
#   0x71000000, KNOWLEDGE K171). The master m_p1_axi goes to the fourth port of gs_axi.
set gs_vu_p1ddr [expr {$gs_vu1 && [gs_env GS_VU_P1DDR 0] ? 1 : 0}]
# GS_VU_DOVL (1 or 0, default 0, only with GS_VU1 1): DATA commands write while a VU1 program runs (KNOWLEDGE K194).
#   Needs a runtime that sets the sync bit of DATA after FLUSH, FLUSHE and FLUSHA.
set gs_vu_dovl [expr {$gs_vu1 && [gs_env GS_VU_DOVL 0] ? 1 : 0}]
# GS_VU_DUAL (1 or 0, default 0, needs GS_VU_DOVL 1): two VU1 cores with speculation (vu1_dual, KNOWLEDGE K202).
set gs_vu_dual [expr {$gs_vu_dovl && [gs_env GS_VU_DUAL 0] ? 1 : 0}]
# GS_VU_FAST (0 to 255, default 0, only with GS_VU1 1): faster VU1 core (KNOWLEDGE K243, K244, K249, K251 to K253, K281).
# The value is a sum of: 1 vu_fmac with 4 clocks, 2 divide unit with radix 4, 4 shorter wait of the flag words,
#   8 faster EFU, 16 shorter wait after ILW and ILWR, 32 VF hazards for each lane, 64 early MAC and the lookup of
#   the flags for the next pair (needs 4), 128 short path of the VF hazard of a lower word (needs 33, M14-T2a).
set gs_vu_fast [expr {$gs_vu1 ? [gs_env GS_VU_FAST 0] : 0}]
# GS_VU_PB_LOG2 (0 to 13, default 0, needs GS_VU_DOVL 1 and not GS_VU_DUAL): pass buffer of vu1_port with
#   2 ** GS_VU_PB_LOG2 - 1 quadwords (KNOWLEDGE K292). A PASS packet of the ring then starts while a program runs.
set gs_vu_pb_log2 [expr {$gs_vu_dovl && !$gs_vu_dual ? [gs_env GS_VU_PB_LOG2 0] : 0}]
# GS_GIF_FIFO (32 to 1024, default 32): quadwords in the FIFO of the GIF ring reader gs_gifdma. The reader keeps
#   GS_GIF_FIFO / 16 bursts open (KNOWLEDGE K278).
set gs_gif_fifo [gs_env GS_GIF_FIFO 32]
set gs_vu_mhz [gs_env GS_VU_MHZ [expr {$gs_mhz / 2.0}]]
# GS_AXI_DIRECT (1 or 0, default 0, needs GS_NO_RX 1): the masters of the GS go directly to 4 PS ports, without the
#   SmartConnect gs_axi (KNOWLEDGE K229). The ports keep the reset width of 128 bits.
set gs_axi_direct [gs_env GS_AXI_DIRECT 0]
if {$gs_axi_direct && ![gs_env GS_NO_RX 0]} { error "zcu106_hdmi_gs: GS_AXI_DIRECT 1 needs GS_NO_RX 1 (port S_AXI_HP0_FPD)" }
set gs_vu_dir [file normalize [gs_env GS_VU_DIR "$gs_repo/firmware/recomp/hdl/vu"]]

#-----------------------------------------------------------------------------
# 1. The HDMI project of the base system with the name zcu106_hdmi_gs
#-----------------------------------------------------------------------------
set ::user_project_name zcu106_hdmi_gs
source "$gs_script_dir/zcu106_hdmi.tcl"

#-----------------------------------------------------------------------------
# 2. HDL of the GS. gs_top_axi is VHDL-93 (top of the module reference).
#-----------------------------------------------------------------------------
set gs_files [lsort [glob -nocomplain -directory $gs_hdl_dir *.vhd]]
if {[llength $gs_files] == 0} { error "no VHDL files in $gs_hdl_dir" }
if {$gs_vu1} {
  set vu_files [lsort [glob -nocomplain -directory $gs_vu_dir *.vhd]]
  if {[llength $vu_files] == 0} { error "no VHDL files in $gs_vu_dir" }
  set gs_files [concat $gs_files $vu_files]
}
add_files -norecurse -fileset sources_1 $gs_files
foreach f $gs_files {
  if {[file tail $f] eq "gs_top_axi.vhd"} {
    set_property file_type VHDL [get_files $f]
  } else {
    set_property file_type {VHDL 2008} [get_files $f]
  }
}
update_compile_order -fileset sources_1

#-----------------------------------------------------------------------------
# 3. Block design: PS ports, clock, reset, GS, interconnects, interrupt
#-----------------------------------------------------------------------------
open_bd_design [get_files design_1.bd]
set ps [get_bd_cells zynq_ps]
set_property -dict [list \
  CONFIG.PSU__USE__M_AXI_GP1 {1} \
  CONFIG.PSU__MAXIGP1__DATA_WIDTH {128} \
  CONFIG.PSU__USE__S_AXI_GP4 {1} \
  CONFIG.PSU__SAXIGP4__DATA_WIDTH {128} \
] $ps
set pl0_mhz [get_property CONFIG.PSU__CRL_APB__PL0_REF_CTRL__ACT_FREQMHZ $ps]

set gs_clk [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz:6.0 gs_clk]
set_property -dict [list \
  CONFIG.PRIM_SOURCE {No_buffer} \
  CONFIG.CLKOUT1_REQUESTED_OUT_FREQ $gs_mhz \
  CONFIG.USE_LOCKED {true} \
  CONFIG.USE_RESET {true} \
  CONFIG.RESET_TYPE {ACTIVE_LOW} \
] $gs_clk
if {$gs_vu1} {
  # VU clock from the same MMCM (GS_VU_MHZ). The paths between the clocks have synchronizers (vu1_port, vu_xfifo).
  set_property -dict [list CONFIG.CLKOUT2_USED {true} CONFIG.CLKOUT2_REQUESTED_OUT_FREQ $gs_vu_mhz] $gs_clk
  puts "zcu106_hdmi_gs: VU clock $gs_vu_mhz MHz"
  set xdc [file normalize "$gs_script_dir/zcu106_hdmi_gs_vu1.xdc"]
  if {![file exists $xdc]} { error "$xdc missing" }
  add_files -fileset constrs_1 -norecurse $xdc
  set_property USED_IN_SYNTHESIS false [get_files $xdc]
  set_property USED_IN_IMPLEMENTATION true [get_files $xdc]
}
# The input frequency of gs_clk comes from pl_clk0 through the block design (propagation).
# GS_MHZ must be a frequency that the MMCM makes exactly from 100 MHz (for example 150, 200, 250).
# VT_CLK_HZ is exactly GS_MHZ * 1000000. Do not scale it with the estimate of Vivado for pl_clk0 (99.990005 MHz):
# on the board pl_clk0 is 99999999 Hz, and a value such as 199980010 gives a wrong NTSC rate in gs_vtimer (K67).
set gs_out_mhz $gs_mhz
set gs_clk_hz  [expr {int($gs_mhz) * 1000000}]
puts "zcu106_hdmi_gs: GS clock $gs_out_mhz MHz from pl_clk0 $pl0_mhz MHz (VT_CLK_HZ $gs_clk_hz), GS memory at $gs_mem_mb MiB, CORE_EN $gs_core_en, MEM_ONCHIP $gs_mem_onchip, TEX_COMPACT $gs_tex_compact, FAST_FP $gs_fast_fp, TEX_HUM $gs_tex_hum, MEM_QUAD $gs_mem_quad, QTEX $gs_qtex, AUDIO_EN $audio_en, HDL $gs_hdl_dir"

set gs_rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 gs_rst]

set gs [create_bd_cell -type module -reference gs_top_axi gs]
set_property -dict [list \
  CONFIG.CORE_EN $gs_core_en \
  CONFIG.VT_ENABLE true \
  CONFIG.VT_CLK_HZ $gs_clk_hz \
  CONFIG.MEM_BASE_MB $gs_mem_mb \
  CONFIG.MEM_ONCHIP $gs_mem_onchip \
  CONFIG.TEX_COMPACT $gs_tex_compact \
  CONFIG.LIN_FIXED $gs_lin_fixed \
  CONFIG.LIN_DIRECT $gs_lin_direct \
  CONFIG.LIN_FASTSUB $gs_lin_fastsub \
  CONFIG.LIN_SHORT $gs_lin_short \
  CONFIG.PIX_SHORT $gs_pix_short \
  CONFIG.SB_FAST $gs_sb_fast \
  CONFIG.PC_UCAS $gs_uram_cas \
  CONFIG.FAST_FP $gs_fast_fp \
  CONFIG.TEX_HUM $gs_tex_hum \
  CONFIG.MEM_QUAD $gs_mem_quad \
  CONFIG.QTEX $gs_qtex \
  CONFIG.TRI_COV $gs_tri_cov \
  CONFIG.TEX_LINE $gs_tex_line \
  CONFIG.PERF_CLASS $gs_perf_class \
  CONFIG.DUAL_WR $gs_dual_wr \
  CONFIG.TILE $gs_tile \
  CONFIG.TRI_FIXED $gs_tri_fixed \
  CONFIG.TTILE $gs_ttile \
  CONFIG.SPR_FIXED $gs_spr_fixed \
  CONFIG.TT_NOTEX $gs_tt_notex \
  CONFIG.TT_NEAR $gs_tt_near \
  CONFIG.TT_LANES $gs_tt_lanes \
  CONFIG.TT_CHAIN $gs_tt_chain \
  CONFIG.TT_PIPE $gs_tt_pipe \
  CONFIG.OVL_RECT $gs_ovl_rect \
  CONFIG.TEX_PREF $gs_tex_pref \
  CONFIG.TEX_LOOK $gs_tex_look \
  CONFIG.TT_SET_BITS $gs_tt_set_bits \
  CONFIG.TT_CT16 $gs_tt_ct16 \
  CONFIG.TT_PREF $gs_tt_pref \
  CONFIG.TT_LOOK $gs_tt_look \
  CONFIG.TT_SBUF $gs_tt_sbuf \
  CONFIG.XF_GROUP $gs_xf_group \
  CONFIG.TT_SBOX $gs_tt_sbox \
  CONFIG.TT_SUFAST $gs_tt_sufast \
  CONFIG.TT_COV2 $gs_tt_cov2 \
  CONFIG.CH_PRIM $gs_tt_chprim \
  CONFIG.TCOPY $gs_tcopy \
  CONFIG.TT_ZPRE $gs_tt_zpre \
  CONFIG.TT_ZPART $gs_tt_zpart \
  CONFIG.TILE_RQ $gs_tile_rq \
  CONFIG.TT_SPAN $gs_tt_span \
  CONFIG.XF_TILE $gs_xf_tile \
  CONFIG.CH_FAST $gs_ch_fast \
  CONFIG.VU1_EN [expr {$gs_vu1 ? "true" : "false"}] \
  CONFIG.VU_PF_LOG2 $gs_vu_pf_log2 \
  CONFIG.VU_PF_REG $gs_vu_pf_reg \
  CONFIG.VU_P1_DDR [expr {$gs_vu_p1ddr ? "true" : "false"}] \
  CONFIG.VU_DOVL [expr {$gs_vu_dovl ? "true" : "false"}] \
  CONFIG.VU_DUAL [expr {$gs_vu_dual ? "true" : "false"}] \
  CONFIG.VU_FAST $gs_vu_fast \
  CONFIG.VU_PB_LOG2 $gs_vu_pb_log2 \
  CONFIG.GIF_FIFO $gs_gif_fifo \
  CONFIG.PC_NB $gs_pc_nb \
] $gs

set gs_lite [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 gs_lite]
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] $gs_lite
if {!$gs_axi_direct} {
  set gs_axi [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 gs_axi]
  set_property -dict [list CONFIG.NUM_SI [expr {$gs_vu_p1ddr ? 4 : 3}] CONFIG.NUM_MI {1}] $gs_axi
}

connect_bd_net [get_bd_pins zynq_ps/pl_clk0] [get_bd_pins gs_clk/clk_in1]
connect_bd_net [get_bd_pins gs_clk/clk_out1] \
  [get_bd_pins zynq_ps/maxihpm1_fpd_aclk] \
  [get_bd_pins zynq_ps/saxihp2_fpd_aclk] \
  [get_bd_pins gs_rst/slowest_sync_clk] \
  [get_bd_pins gs/aclk] \
  [get_bd_pins gs_lite/aclk]
if {!$gs_axi_direct} { connect_bd_net [get_bd_pins gs_clk/clk_out1] [get_bd_pins gs_axi/aclk] }
# Without VU1 the port vclk has no logic. It gets the GS clock, because the block design refuses an open clock pin.
if {$gs_vu1} {
  connect_bd_net [get_bd_pins gs_clk/clk_out2] [get_bd_pins gs/vclk]
} else {
  connect_bd_net [get_bd_pins gs_clk/clk_out1] [get_bd_pins gs/vclk]
}
connect_bd_net [get_bd_pins zynq_ps/pl_resetn0] [get_bd_pins gs_rst/ext_reset_in] [get_bd_pins gs_clk/resetn]
connect_bd_net [get_bd_pins gs_clk/locked] [get_bd_pins gs_rst/dcm_locked]
connect_bd_net [get_bd_pins gs_rst/peripheral_aresetn] \
  [get_bd_pins gs/aresetn] \
  [get_bd_pins gs_lite/aresetn]
if {!$gs_axi_direct} { connect_bd_net [get_bd_pins gs_rst/peripheral_aresetn] [get_bd_pins gs_axi/aresetn] }

connect_bd_intf_net [get_bd_intf_pins zynq_ps/M_AXI_HPM1_FPD] [get_bd_intf_pins gs_lite/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins gs_lite/M00_AXI]        [get_bd_intf_pins gs/s_axi]
set gs_masters {m_gif_axi m_mem_axi m_fb_axi}
if {$gs_vu_p1ddr} { lappend gs_masters m_p1_axi }
if {$gs_axi_direct} {
  # m_mem_axi goes to S_AXI_HP2_FPD now. The other masters get their ports in gs_axi_ports (after gs_remove_rx).
  connect_bd_intf_net [get_bd_intf_pins gs/m_mem_axi]         [get_bd_intf_pins zynq_ps/S_AXI_HP2_FPD]
} else {
  connect_bd_intf_net [get_bd_intf_pins gs/m_gif_axi]         [get_bd_intf_pins gs_axi/S00_AXI]
  connect_bd_intf_net [get_bd_intf_pins gs/m_mem_axi]         [get_bd_intf_pins gs_axi/S01_AXI]
  connect_bd_intf_net [get_bd_intf_pins gs/m_fb_axi]          [get_bd_intf_pins gs_axi/S02_AXI]
  if {$gs_vu_p1ddr} {
    connect_bd_intf_net [get_bd_intf_pins gs/m_p1_axi]        [get_bd_intf_pins gs_axi/S03_AXI]
  }
  connect_bd_intf_net [get_bd_intf_pins gs_axi/M00_AXI]       [get_bd_intf_pins zynq_ps/S_AXI_HP2_FPD]
}

set irq_cat [get_bd_cells irq_cat]
set_property CONFIG.NUM_PORTS {7} $irq_cat
connect_bd_net [get_bd_pins gs/irq] [get_bd_pins irq_cat/In6]

#-----------------------------------------------------------------------------
# 4. Addresses. The masters see only the low DDR.
#-----------------------------------------------------------------------------
assign_bd_address -offset 0xB0000000 -range 0x00010000 \
  -target_address_space [get_bd_addr_spaces zynq_ps/Data] \
  [get_bd_addr_segs -of_objects [get_bd_intf_pins gs/s_axi]] -force
# gs_map_ddr: the master sees only the low DDR of its PS port. The other segments (QSPI, OCM, PCIe) are excluded.
# The high DDR has no path from a 32-bit master.
proc gs_map_ddr {m gp port} {
  assign_bd_address -offset 0x00000000 -range 0x80000000 \
    -target_address_space [get_bd_addr_spaces gs/$m] \
    [get_bd_addr_segs zynq_ps/$gp/${port}_DDR_LOW] -force
  foreach seg [get_bd_addr_segs -quiet zynq_ps/$gp/*] {
    set n [get_property NAME $seg]
    if {$n eq "${port}_DDR_LOW" || [string match "*_DDR_HIGH" $n]} { continue }
    catch {exclude_bd_addr_seg -target_address_space [get_bd_addr_spaces gs/$m] $seg}
  }
}
if {$gs_axi_direct} {
  gs_map_ddr m_mem_axi SAXIGP4 HP2
} else {
  foreach m $gs_masters { gs_map_ddr $m SAXIGP4 HP2 }
}

#-----------------------------------------------------------------------------
# 5. HDMI audio (AUDIO_EN 1): formatter, ACR, audio clock, DMA, interrupt
#-----------------------------------------------------------------------------
proc gs_add_audio {script_dir} {
  set ps [get_bd_cells zynq_ps]
  set_property -dict [list \
    CONFIG.PSU__USE__S_AXI_GP5 {1} \
    CONFIG.PSU__SAXIGP5__DATA_WIDTH {128} \
  ] $ps

  # Audio master clock: 512 x 48000 Hz. The ALSA card driver (xlnx_pl_snd_card)
  # writes FS multiplier 512 into the formatter, thus aud_clk must be 512 x fs.
  set aud_clk [create_bd_cell -type ip -vlnv xilinx.com:ip:clk_wiz:6.0 aud_clk]
  set_property -dict [list \
    CONFIG.PRIM_SOURCE {No_buffer} \
    CONFIG.CLKOUT1_REQUESTED_OUT_FREQ {24.576} \
    CONFIG.USE_LOCKED {true} \
    CONFIG.USE_RESET {true} \
    CONFIG.RESET_TYPE {ACTIVE_LOW} \
  ] $aud_clk

  set aud_rst [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 aud_rst]

  set aud_fmt [create_bd_cell -type ip -vlnv xilinx.com:ip:audio_formatter:1.0 aud_fmt]
  set_property -dict [list \
    CONFIG.C_INCLUDE_S2MM {0} \
    CONFIG.C_INCLUDE_MM2S {1} \
    CONFIG.C_MAX_NUM_CHANNELS_MM2S {2} \
    CONFIG.C_MM2S_DATAFORMAT {3} \
    CONFIG.C_PACKING_MODE_MM2S {0} \
    CONFIG.C_MM2S_ADDR_WIDTH {64} \
  ] $aud_fmt

  # hdmi_acr_ctrl has no entry in the IP catalog (taxonomy "~"), but create_bd_cell works
  set aud_acr [create_bd_cell -type ip -vlnv xilinx.com:ip:hdmi_acr_ctrl:1.0 aud_acr]
  set_property -dict [list \
    CONFIG.C_HDMI_VERSION {0} \
    CONFIG.C_EXDES_TOPOLOGY {1} \
  ] $aud_acr

  set aud_axi [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 aud_axi]
  set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] $aud_axi

  set_property CONFIG.NUM_MI {9} [get_bd_cells axi_lite_sc]
  set_property CONFIG.NUM_PORTS {8} [get_bd_cells irq_cat]

  # Clocks and resets. pl_clk0 (100 MHz) is the AXI-Lite clock. It also drives
  # hdmi_tx/s_axis_audio_aclk in the design of the base system.
  connect_bd_net [get_bd_pins zynq_ps/pl_clk0] \
    [get_bd_pins aud_clk/clk_in1] \
    [get_bd_pins aud_fmt/s_axi_lite_aclk] \
    [get_bd_pins aud_fmt/m_axis_mm2s_aclk] \
    [get_bd_pins aud_acr/axi_aclk] \
    [get_bd_pins aud_axi/aclk] \
    [get_bd_pins zynq_ps/saxihp3_fpd_aclk]
  connect_bd_net [get_bd_pins rst100/peripheral_aresetn] \
    [get_bd_pins aud_fmt/s_axi_lite_aresetn] \
    [get_bd_pins aud_fmt/m_axis_mm2s_aresetn] \
    [get_bd_pins aud_acr/axi_aresetn] \
    [get_bd_pins aud_axi/aresetn]
  connect_bd_net [get_bd_pins zynq_ps/pl_resetn0] [get_bd_pins aud_clk/resetn] [get_bd_pins aud_rst/ext_reset_in]
  connect_bd_net [get_bd_pins aud_clk/clk_out1] \
    [get_bd_pins aud_rst/slowest_sync_clk] \
    [get_bd_pins aud_fmt/aud_mclk] \
    [get_bd_pins aud_acr/aud_clk]
  connect_bd_net [get_bd_pins aud_clk/locked] [get_bd_pins aud_rst/dcm_locked] [get_bd_pins aud_acr/pll_lock_in]
  connect_bd_net [get_bd_pins aud_rst/peripheral_reset] [get_bd_pins aud_fmt/aud_mreset]

  # TMDS clock of the transmitter for the CTS count of the ACR block
  connect_bd_net [get_bd_pins hdmi_phy/tx_tmds_clk] [get_bd_pins aud_acr/hdmi_clk]

  # the RX inputs of the ACR block are not used (Tx only)
  foreach p {aud_acr_valid_in aud_acr_cts_in aud_acr_n_in} {
    set pin [get_bd_pins aud_acr/$p]
    set w [expr {[get_property LEFT $pin] eq "" ? 1 : [get_property LEFT $pin] + 1}]
    set c [create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 gnd_$p]
    set_property -dict [list CONFIG.CONST_VAL {0} CONFIG.CONST_WIDTH $w] $c
    connect_bd_net [get_bd_pins $c/dout] $pin
  }

  # audio data and clock regeneration into the HDMI TX subsystem
  connect_bd_intf_net [get_bd_intf_pins aud_fmt/m_axis_mm2s] [get_bd_intf_pins hdmi_tx/AUDIO_IN]
  connect_bd_net [get_bd_pins aud_acr/aud_acr_cts_out]   [get_bd_pins hdmi_tx/acr_cts]
  connect_bd_net [get_bd_pins aud_acr/aud_acr_n_out]     [get_bd_pins hdmi_tx/acr_n]
  connect_bd_net [get_bd_pins aud_acr/aud_acr_valid_out] [get_bd_pins hdmi_tx/acr_valid]

  # register access, DMA and interrupt
  connect_bd_intf_net [get_bd_intf_pins axi_lite_sc/M07_AXI] [get_bd_intf_pins aud_fmt/s_axi_lite]
  connect_bd_intf_net [get_bd_intf_pins axi_lite_sc/M08_AXI] [get_bd_intf_pins aud_acr/axi]
  connect_bd_intf_net [get_bd_intf_pins aud_fmt/m_axi_mm2s]  [get_bd_intf_pins aud_axi/S00_AXI]
  connect_bd_intf_net [get_bd_intf_pins aud_axi/M00_AXI]     [get_bd_intf_pins zynq_ps/S_AXI_HP3_FPD]
  connect_bd_net [get_bd_pins aud_fmt/irq_mm2s] [get_bd_pins irq_cat/In7]

  assign_bd_address -offset 0xA0080000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ps/Data] \
    [get_bd_addr_segs -of_objects [get_bd_intf_pins aud_fmt/s_axi_lite]] -force
  assign_bd_address -offset 0xA0090000 -range 0x00010000 \
    -target_address_space [get_bd_addr_spaces zynq_ps/Data] \
    [get_bd_addr_segs -of_objects [get_bd_intf_pins aud_acr/axi]] -force
  set fmt_space [get_bd_addr_spaces -of_objects [get_bd_intf_pins aud_fmt/m_axi_mm2s]]
  assign_bd_address -offset 0x00000000 -range 0x80000000 \
    -target_address_space $fmt_space [get_bd_addr_segs zynq_ps/SAXIGP5/HP3_DDR_LOW] -force
  assign_bd_address -offset 0x000800000000 -range 0x000800000000 \
    -target_address_space $fmt_space [get_bd_addr_segs zynq_ps/SAXIGP5/HP3_DDR_HIGH] -force
  foreach s {HP3_QSPI HP3_LPS_OCM} {
    set seg [get_bd_addr_segs -quiet zynq_ps/SAXIGP5/$s]
    if {$seg ne ""} { exclude_bd_addr_seg -target_address_space $fmt_space $seg }
  }

  # MMCM values of aud_clk. The validation gives clk_in1 the estimate of Vivado
  # for pl_clk0 (99.990005 MHz), and clk_wiz then selects M 65.75, D 5, O 53.5.
  # On the board pl_clk0 is 99999999 Hz (K67), thus that gives 24.5794 MHz
  # (+140 ppm). M 88.75, D 9, O 40.125 gives 24.575975 MHz (-1.0 ppm), VCO
  # 986.1 MHz, PFD 11.1 MHz. OVERRIDE_MMCM keeps these values only after the
  # propagation of the input clock, thus the validation comes first.
  validate_bd_design
  set_property -dict [list \
    CONFIG.OVERRIDE_MMCM {true} \
    CONFIG.MMCM_DIVCLK_DIVIDE {9} \
    CONFIG.MMCM_CLKFBOUT_MULT_F {88.750} \
    CONFIG.MMCM_CLKOUT0_DIVIDE_F {40.125} \
  ] $aud_clk
  puts "zcu106_hdmi_gs: aud_clk MMCM M [get_property CONFIG.MMCM_CLKFBOUT_MULT_F $aud_clk] D [get_property CONFIG.MMCM_DIVCLK_DIVIDE $aud_clk] O [get_property CONFIG.MMCM_CLKOUT0_DIVIDE_F $aud_clk]"

  # aud_clk is asynchronous to pl_clk0 and to the TMDS clock (the IPs have
  # their own synchronizers). The constraint is for the implementation only.
  set xdc [file normalize "$script_dir/zcu106_hdmi_gs_audio.xdc"]
  if {![file exists $xdc]} { error "$xdc missing" }
  add_files -fileset constrs_1 -norecurse $xdc
  set_property USED_IN_SYNTHESIS false [get_files $xdc]
  set_property USED_IN_IMPLEMENTATION true [get_files $xdc]
}
if {$audio_en} { gs_add_audio $gs_script_dir }

#-----------------------------------------------------------------------------
# 6. No HDMI input (GS_NO_RX 1): remove hdmi_rx and frmbuf_wr
#-----------------------------------------------------------------------------
# The external ports stay (the constraints of the base system use them), except the
# DDC interface of hdmi_rx. hdmi_rx_hpd and the fid input of hdmi_tx get a
# constant 0. The masters of axi_lite_sc are connected again without gaps.
# S_AXI_HP0_FPD (only frmbuf_wr) is disabled. The PHY keeps its receive lanes.
proc gs_remove_rx {} {
  set sc [get_bd_cells axi_lite_sc]
  # the addresses of the PS, to assign them again after the new connections
  set addr {}
  foreach seg [get_bd_addr_segs -quiet zynq_ps/Data/*] {
    set slave [get_bd_addr_segs -quiet -of_objects $seg]
    if {$slave eq "" || [string match "/hdmi_rx/*" $slave] || [string match "/frmbuf_wr/*" $slave]} { continue }
    lappend addr [list $slave [get_property OFFSET $seg] [get_property RANGE $seg]]
  }
  set targets {}
  set n [get_property CONFIG.NUM_MI $sc]
  for {set i 0} {$i < $n} {incr i} {
    set pin [get_bd_intf_pins [format "axi_lite_sc/M%02d_AXI" $i]]
    set net [get_bd_intf_nets -quiet -of_objects $pin]
    if {$net eq ""} { continue }
    set other [get_bd_intf_pins -quiet -of_objects $net -filter "PATH != [get_property PATH $pin]"]
    if {[string match "/hdmi_rx/*" $other] || [string match "/frmbuf_wr/*" $other]} { continue }
    lappend targets $other
  }
  foreach net [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins -of_objects $sc -filter {MODE == Master}]] {
    delete_bd_objs $net
  }
  foreach net {hdmi_rx_fid hdmi_rx_hpd1 hdmi_rx_irq frmbuf_wr_interrupt} {
    set obj [get_bd_nets -quiet $net]
    if {$obj ne ""} { delete_bd_objs $obj }
  }
  delete_bd_objs [get_bd_intf_nets -quiet hdmi_rx_DDC_OUT] [get_bd_intf_ports hdmi_rx_ddc]
  disconnect_bd_net [get_bd_nets -of_objects [get_bd_pins zynq_ps/saxihp0_fpd_aclk]] [get_bd_pins zynq_ps/saxihp0_fpd_aclk]
  delete_bd_objs [get_bd_intf_nets -quiet frmbuf_wr_m_axi_mm_video]
  delete_bd_objs [get_bd_cells hdmi_rx] [get_bd_cells frmbuf_wr]
  set_property CONFIG.PSU__USE__S_AXI_GP2 {0} [get_bd_cells zynq_ps]

  set_property CONFIG.NUM_MI [llength $targets] $sc
  set i 0
  foreach t $targets {
    connect_bd_intf_net [get_bd_intf_pins [format "axi_lite_sc/M%02d_AXI" $i]] $t
    incr i
  }
  foreach a $addr {
    lassign $a slave offset range
    assign_bd_address -offset $offset -range $range -target_address_space [get_bd_addr_spaces zynq_ps/Data] $slave -force
  }
  set zero [create_bd_cell -type inline_hdl -vlnv xilinx.com:inline_hdl:ilconstant:1.0 rx_zero]
  set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {0}] $zero
  connect_bd_net [get_bd_pins rx_zero/dout] [get_bd_ports hdmi_rx_hpd] [get_bd_pins hdmi_tx/fid]
  puts "zcu106_hdmi_gs: GS_NO_RX 1, axi_lite_sc has [llength $targets] masters: $targets"
}
if {[gs_env GS_NO_RX 0]} { gs_remove_rx }

# A2c (GS_AXI_DIRECT 1, KNOWLEDGE K229): m_gif_axi, m_fb_axi and m_p1_axi get their own PS ports. All ports use
# the GS clock and 128 bits. S_AXI_HP0_FPD is free after gs_remove_rx. S_AXI_HP1_FPD (frmbuf_rd) and
# S_AXI_HP3_FPD (audio) keep their masters.
proc gs_axi_ports {p1ddr} {
  set ps [get_bd_cells zynq_ps]
  set_property -dict [list \
    CONFIG.PSU__USE__S_AXI_GP2 {1} CONFIG.PSU__SAXIGP2__DATA_WIDTH {128} \
    CONFIG.PSU__USE__S_AXI_GP0 {1} CONFIG.PSU__SAXIGP0__DATA_WIDTH {128} \
  ] $ps
  set ports [list {m_gif_axi S_AXI_HP0_FPD saxihp0_fpd_aclk SAXIGP2 HP0} \
                  {m_fb_axi S_AXI_HPC0_FPD saxihpc0_fpd_aclk SAXIGP0 HPC0}]
  if {$p1ddr} {
    set_property -dict [list CONFIG.PSU__USE__S_AXI_GP1 {1} CONFIG.PSU__SAXIGP1__DATA_WIDTH {128}] $ps
    lappend ports {m_p1_axi S_AXI_HPC1_FPD saxihpc1_fpd_aclk SAXIGP1 HPC1}
  }
  foreach p $ports {
    lassign $p m intf clk gp port
    connect_bd_net [get_bd_pins gs_clk/clk_out1] [get_bd_pins zynq_ps/$clk]
    connect_bd_intf_net [get_bd_intf_pins gs/$m] [get_bd_intf_pins zynq_ps/$intf]
    gs_map_ddr $m $gp $port
  }
  puts "zcu106_hdmi_gs: GS_AXI_DIRECT 1, ports: $ports"
}
if {$gs_axi_direct} { gs_axi_ports $gs_vu_p1ddr }

validate_bd_design
save_bd_design
close_bd_design [get_bd_designs design_1]

# the external ports of design_1 did not change, but the wrapper is made again
make_wrapper -fileset sources_1 -files [get_files -norecurse design_1.bd] -top -force
update_compile_order -fileset sources_1
if {[gs_env GS_PHYS_OPT 1]} {
  set_property STEPS.PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
  set_property STEPS.PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
  set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.IS_ENABLED true [get_runs impl_1]
  set_property STEPS.POST_ROUTE_PHYS_OPT_DESIGN.ARGS.DIRECTIVE AggressiveExplore [get_runs impl_1]
}
puts "zcu106_hdmi_gs: project ready"
