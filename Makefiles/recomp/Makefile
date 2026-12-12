#-----------------------------------------------------------------------------
# File       : Makefile
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-07
#-----------------------------------------------------------------------------
# Description:
# FLOW=recomp: the PS2 runtime of ps2-native-recomp (_Checkouts/ps2-native-recomp) for the
# ZynqMP, cross-built on the PC (PLAN M2).
#   tools      eerecomp and vurecomp for the PC (scripts/setup.sh --native-only of the fork)
#   build      sysroot from the root file system, then libps2runtime.a and the test programs
#              for aarch64 in firmware/build/<platform>/recomp/aarch64
#   check      the tests of the fork that need no disc and no GPU, with qemu-aarch64
#   autotests  the ps2autotests with the aarch64 build and qemu-aarch64 (needs the Internet)
#   homebrew   ps2sdk samples built in Docker, recompiled for x86-64 and aarch64, frames compared.
#              The x86-64 run writes a GS dump of each sample. Then the gsreplay steps.
#   gsreplay   ps2gsreplay for x86-64 and aarch64. Each replays the GS dumps of homebrew,
#              the pictures must be the same as the pictures of the x86-64 run (PLAN M5)
#   sim        GHDL simulation of the GS HDL (firmware/recomp/hdl/gs) with vectors of the CPU GS
#   gs-stats   workload numbers of the GS dumps of homebrew (firmware/recomp/tools/gs_dump_stats.cpp)
#   synth-ooc  Vivado out-of-context synthesis and implementation of the GS HDL units (timing estimate)
#   synth-perf synth-ooc of the performance variants of PLAN_PERFORMANCE (area and timing, default and opt-in)
#   mutate     mutation tests of the GS HDL units (lists in firmware/recomp/hdl/gs/mut), needs make sim first
#   board-stage    the aarch64 samples of homebrew into /var/tmp/hb of the NFS root (for a run on the board)
#   board-collect  the hashes of the board run into the homebrew directory, compared with x86-64
#   gsplay     gsfpga_play, gs_drmshow and the gsfpga host tests for aarch64 (firmware/recomp/tools/gsfpga),
#              the host tests and a dry run of gsfpga_play with qemu-aarch64 (PLAN M5ak)
#   gs-board-stage the FPGA GS board suite into /var/tmp/hb/gs/suite of the NFS root: gsfpga_play,
#              gs_drmshow, the scripts, the GS dumps of homebrew and the reference frames (PLAN M5ak)
#   relink     the runtime with the FPGA GS backend (PS2_GS=fpga) for x86-64 and aarch64, then the
#              homebrew programs linked again with it (no new game build), optional offline tests
#              with the register model (RELINK_CASES, firmware/recomp/docs/gs-fpga-backend.md, PLAN M6)
#   clean      remove firmware/build/<platform>/recomp
# The compiler is clang of the PC (RECOMP_CLANG), the linker is aarch64-linux-gnu-ld of the
# Vitis toolchain. The PC runs the aarch64 programs with qemu-aarch64 through binfmt_misc.
# tools and autotests write into the build/ and games/ folders of the fork (Git ignores them),
# because the scripts of the fork use these paths.
#-----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
#-----------------------------------------------------------------------------

include $(dir $(lastword $(MAKEFILE_LIST)))../common.mk

RECOMP_SRC		:= _Checkouts/ps2-native-recomp
RECOMP_OUT		:= $(CURDIR)/firmware/build/$(PLATFORM)/recomp
RECOMP_ROOTFS	?= $(CURDIR)/firmware/build/$(PLATFORM)/ubuntu24.04-console-rootfs
RECOMP_CLANG	?= clang++-18
# C compiler of the PC for the C tools (gsfpga), the same options as RECOMP_CLANG
RECOMP_CC		?= clang-18
RECOMP_LD		?= $(VIVADO_PATH_TRIMMED)/gnu/aarch64/lin/aarch64-linux/bin/aarch64-linux-gnu-ld
RECOMP_JOBS		?= 8
RECOMP_AUTOTEST_TIMEOUT ?= 1800
# Docker image of the PS2 toolchain (Alpine, ps2sdk with samples), pinned with its digest
HOMEBREW_IMAGE	?= ps2dev/ps2dev:v2.0.0@sha256:8e6dc4564598ecce94d078d3111b8c4803f88faa94a6f183ac60240a0ae010a1
# ps2sdk samples and gsKit examples (_Checkouts/gsKit). Not in the list: gskit/vsync (a GS speed test, the
# runtime has no GS timing, the run does not stop), gskit/modetest (HIRES mode, the runtime gives no picture),
# gskit/cube and gskit/pixelperfect (do not compile against the gsKit of the image)
HOMEBREW_SAMPLES ?= debug/helloworld graph draw/cube draw/teapot draw/texture draw/vu1 libgs/draw libgs/doublebuffer	\
					gskit/alpha gskit/basic gskit/clut gskit/clutcsm gskit/fb
HOMEBREW_FRAMES	?= 600

SYSROOT			:= $(RECOMP_OUT)/sysroot
AARCH64_BUILD	:= $(RECOMP_OUT)/aarch64
TOOLCHAIN		:= $(CURDIR)/firmware/recomp/cmake/aarch64-linux-gnu.cmake
CXX_AARCH64		:= $(CURDIR)/firmware/recomp/scripts/cxx-aarch64.sh
HOMEBREW_OUT	:= $(RECOMP_OUT)/homebrew
TEST_TARGETS	:= ps2runtime vujit_dump ps2thbasetest ps2sifcmdtest ps2savetest ps2discinputtest ps2iopboundstest ps2gsreplay ps2spu2test
X86_BUILD		:= $(RECOMP_OUT)/x86
HDL_DIR			:= firmware/recomp/hdl/gs
# Simulation level (make sim and make mutate): quick (default) or full. quick uses SIM_PCT percent of the random
# vectors and short lists of dumps and random runs (KNOWLEDGE K98). Each level has its own output directory.
# Run SIM_LEVEL=full before a bitstream.
SIM_LEVEL		?= quick
SIM_PCT			?= $(if $(filter quick,$(SIM_LEVEL)),10,100)
# sim_n: SIM_PCT percent of a vector count, at least 1
sim_n			= $(shell echo $$(( ($(1) * $(SIM_PCT) + 99) / 100 )))
HDL_OUT			:= $(RECOMP_OUT)/hdl$(if $(filter quick,$(SIM_LEVEL)),-quick)
# nvc (LLVM) is about 19 times faster than GHDL mcode (KNOWLEDGE K64). GHDL=ghdl selects GHDL.
GHDL			?= $(if $(shell command -v nvc),$(CURDIR)/firmware/recomp/scripts/nvc-ghdl.sh,ghdl)
GHDL_FLAGS		:= --std=08
GS_ADDR_VECTORS	?= $(call sim_n,20000)
GIF_RANDOM		?= $(call sim_n,5000)
GIF_DUMP_QWORDS	?= $(call sim_n,200000)
VERTEX_WRITES	?= $(call sim_n,300000)
SPRITE_VECTORS	?= $(call sim_n,3000)
TRI_VECTORS		?= $(call sim_n,3000)
LINE_VECTORS	?= $(call sim_n,4000)
TRI_IIP_VECTORS	?= $(call sim_n,1000)
TRI_BIG_VECTORS	?= $(call sim_n,600)
TRI_IIP_BIG_VECTORS	?= $(call sim_n,600)
VU_FMAC_VECTORS	?= $(call sim_n,200000)
TEXQ_QUADS		?= $(call sim_n,20000)
VU_UPPER_WORDS	?= $(call sim_n,20000)
VU_EFU_WORDS	?= $(call sim_n,20000)
VU1_PROGRAMS	?= $(call sim_n,200)
VU1_DUAL_RUNS	?= $(call sim_n,600)
# gs_tri_stq: triangles with a box of 180 to 4095 pixels (KNOWLEDGE K48c)
TRI_STQ_BIG_VECTORS	?= $(call sim_n,600)
ZTEST_VECTORS	?= $(call sim_n,20000)
PTEST_VECTORS	?= $(call sim_n,30000)
BLEND_VECTORS	?= $(call sim_n,40000)
PIXEL_VECTORS	?= $(call sim_n,40000)
CLUT_WRITES		?= $(call sim_n,1500)
CLUT_LATENCIES	?= 1 2 5
TEX_VECTORS		?= $(call sim_n,3000)
TEXFN_VECTORS	?= $(call sim_n,40000)
TEXTURE_VECTORS	?= $(call sim_n,32000)
TEXLIN_VECTORS	?= $(call sim_n,30000)
TEXLIN_ADDR_VECTORS	?= $(call sim_n,20000)
TEXTURE_LIN_VECTORS	?= $(call sim_n,12000)
# gs_texture: percent of the TEX1 writes with MMAG = 1 in the bilinear vectors
TEXTURE_LIN_PCT	?= 60
SPRITE_UV_VECTORS	?= $(call sim_n,250)
# fp32: vectors for each operation (the full check used 2000000, 12 minutes and 1.8 GB for each operation)
FP32_VECTORS	?= $(call sim_n,20000)
XCOPY_GROUPS	?= $(call sim_n,1000)
# gs_pcrtc: random frames, then frame 15 of these dumps (only the dumps that exist). Same value in each level:
# the runs of gs_disp_chain select the frames 150 to 211.
PCRTC_FRAMES	?= 200
# gs_pcrtc: percent of the clocks with i_ready = '0' in the stall testbench
PCRTC_STALL_PCT	?= 0 30 70
PCRTC_DUMPS		:= $(addsuffix :15,$(wildcard $(foreach d,gskit-basic libgs-doublebuffer debug-helloworld draw-texture,$(HOMEBREW_OUT)/x86/$(d)/gs.dump)))
# gsplay: sources, output directory and the GS dump of the dry run with qemu-aarch64 (no hardware)
GSPLAY_SRC		:= firmware/recomp/tools/gsfpga
GSPLAY_OUT		?= $(RECOMP_OUT)/gsfpga
GSPLAY_DUMP		?= $(HOMEBREW_OUT)/x86/gskit-basic/gs.dump
# gs-board-stage: frame numbers of each dump (the frames of homebrew are 15, 60, 120, ..., 600)
GS_SUITE_FRAMES	?= 15
# FPGA GS backend of the runtime (PLAN M6): each runtime build gets gsfpga.c and gs_drm.c of GSPLAY_SRC and
# gs_regs.h of HDL_DIR (CMake options of the fork). RECOMP_GS_FPGA=0 builds the runtime without the backend.
RECOMP_GS_FPGA	?= 1
GS_FPGA_CMAKE	= $(if $(filter 1,$(RECOMP_GS_FPGA)),-DPS2_GS_FPGA_DIR=$(CURDIR)/$(GSPLAY_SRC) -DPS2_GS_REGS_DIR=$(CURDIR)/$(HDL_DIR),-DPS2_GS_FPGA_DIR=)
# aarch64: the toolchain file gives no C compiler, the C files of the backend need clang (RECOMP_CC)
GS_FPGA_CMAKE_A64	= $(GS_FPGA_CMAKE) -DCMAKE_C_COMPILER=$(RECOMP_CC)
# relink: output folder, the samples of homebrew, and the offline tests (ARCH/SAMPLE ..., empty: none)
RELINK_OUT		?= $(RECOMP_OUT)/relink
RELINK_SAMPLES	?= $(subst /,-,$(HOMEBREW_SAMPLES))
RELINK_CASES	?=
# synth-ooc: units, clock periods in ns, memory limit of each Vivado process
# A unit can have generics: <entity>:<name>=<value>,<name>=<value> (environment OOC_GENERICS of ooc_synth.tcl)
SYN_UNITS		?= gs_addr gif_unpack gs_vertex
# synth-perf: the default and the opt-in variants (FAST fp32, COMPACT filter, hit under miss) at 200 MHz
SYN_PERF_UNITS	?= fp32_add fp32_add:FAST=true fp32_mul fp32_mul:FAST=true fp32_div fp32_div:FAST=true		\
			   fp32_from_int fp32_from_int:FAST=true fp32_to_int fp32_to_int:FAST=true					\
			   gs_texlin_q:SIDE_W=35 gs_texlin_q:SIDE_W=35,FAST=true gs_texlin_q:SIDE_W=35,COMPACT=true		\
			   gs_memarb gs_memarb:RECYCLE_TAGS=true gs_texc gs_texc_hum:DEPTH=8
SYN_PERF_PERIODS	?= 5.000
SYN_PERIODS		?= 4.000 3.000
SYN_MEM			?= 16G
# Generics for all gs_core_tb runs, for example CORE_GEN="-gTEX_COMPACT=true -gFAST_FP=true" (the build variant)
CORE_GEN		?=
# Generics for all gs_top_core_tb runs, for example TOPCORE_GEN="-gMEM_QUAD=true -gPC_NB=8" (the quad memory)
TOPCORE_GEN		?=
# quick level: short lists. A list on the command line or in the environment has priority.
ifeq ($(SIM_LEVEL),quick)
GIFDMA_CHAIN		?= random graph
CORE_RUNS		?= graph:00015: draw-texture:00015:
CORE_RND_SEEDS		?= 1
CORE_TEX_FEAT		?= 31
CORE_OVL_FEAT		?= 64 113
TOPCORE_RUNS		?= graph:00015: debug-helloworld:00015:-gRING_QW=64,-gCHUNK_MAX=7,-gMAX_LAT=24,-gGAP_PCT=50,-gGIF_LAT=24,-gGIF_GAP_PCT=50,-gSEED=3
TOPCORE_RND		?= 1:00:31
TOPCORE_ONCHIP_RUNS	?= graph:00015:
TOPCORE_ONCHIP_RND	?= 3:01:15
endif
# mutate: the units with a list in firmware/recomp/hdl/gs/mut
# gs_gifdma: GIF streams of the gif_unpack step that go through the ring buffer reader into gif_unpack
GIFDMA_CHAIN	?= random graph libgs-doublebuffer gskit-alpha
MUTATE_UNITS	?= gs_addr gif_unpack gs_vertex gs_sprite gs_ztest gs_xfer gs_ptest gs_blend gs_tri gs_clut gs_texfn	\
			   gs_pixel gs_line gs_pcrtc gs_xcopy gs_texture gs_sprite_uv gs_tri_iip gs_gifdma gs_fbout	\
			   gs_memarb gs_regs gs_mem gs_pcache fp32_add fp32_mul fp32_div gs_vtimer gs_top gs_texlin gs_texlin_addr gs_tri_stq	\
			   gs_events gs_top_core gs_texc
XFER_GROUPS		?= $(call sim_n,1500)
# gs_core: dump:frame:generics (generic ALLOW_FLAGS accepts flags, KNOWLEDGE K36)
CORE_RUNS		?= graph:00015: libgs-draw:00015: libgs-doublebuffer:00015: gskit-basic:00015: gskit-alpha:00015:	\
			   debug-helloworld:00015: draw-texture:00015: gskit-clut:00015: gskit-clutcsm:00015:
# gs_core: seeds of core_random, each seed draws PSMCT32, CT24, CT16 and CT16S with blend and destination read
CORE_RND_SEEDS	?= 1 2
# gs_core: FEATURES of core_random for the second loop: 1 Z, 2 Gouraud, 4 lines and points, 8 DATE
CORE_RND_FEAT	?= 15
# gs_core: FEATURES of core_random for the texture loop: 16 IMAGE and texture (TEX1 with MMAG 0 and 1),
# 31 all features, 48 texture in both contexts
CORE_TEX_FEAT	?= 16 31 48
CORE_TEX_PRIMS	?= 40
# gs_core: FEATURES of core_random for the overlap loop (PLAN M9a): 64 directed cases of the overlap rule, 81 with
# texture and Z, 113 also with both contexts. Each run also compares the counter of the rule with the model.
CORE_OVL_FEAT	?= 64 81 113
CORE_OVL_SEEDS	?= 1 2
# gs_core: FEATURES of core_random for the tile loop (PLAN_PERFORMANCE S4 part 2): 257 directed cases of the tile stage
# with Z, 265 also with DATE. Each run has the generic TILE and draws PSMCT32 and PSMCT24.
CORE_TILE_FEAT	?= 257 265
CORE_TILE_SEEDS	?= 1 2
# gs_core: FEATURES of core_random for the loop of the integer attribute path (PLAN_PERFORMANCE S5): 512 triangle cases,
# 527 with Z, Gouraud, lines and DATE, 543 also with texture. The generic is TRI_FIXED.
CORE_DDA_FEAT	?= 527 543
CORE_DDA_SEEDS	?= $(if $(filter quick,$(SIM_LEVEL)),1,1 2 3)
# gs_core: FEATURES of core_random for the loop of the tile triangle (PLAN_PERFORMANCE S5): 4096 directed cases of the
# tile triangle, 4127 also with random primitives, 1024 large bilinear triangles. The generic is TTILE with the
# generics that it needs (CORE_TTL_GEN).
CORE_TTL_FEAT	?= 4096 4127 1024
CORE_TTL_SEEDS	?= $(if $(filter quick,$(SIM_LEVEL)),1,1 2 3)
# gs_core: FEATURES of core_random for the loop of the SPRITE with integer planes (PLAN_PERFORMANCE S6): 8192 directed
# cases of the diagonal order and of the own word rule, 8273 also with random primitives. 20480 and 20511 are the cases
# of the tile triangle with triangles that have no texture (PLAN_PERFORMANCE S7). The generics are those of
# CORE_TTL_GEN and CORE_SPR_GEN (SPR_FIXED, TT_NOTEX, TT_NEAR, CHAIN of PLAN_PERFORMANCE S9a, TT_PIPE of S9b, OVL_RECT of K161, CH_PRIM of K232, XF_TILE of K233, CH_FAST of K239). Each case runs with each number of texture lanes of
# CORE_SPR_LANES (generic TT_LANES, PLAN_PERFORMANCE S8).
CORE_SPR_FEAT	?= 8192 8273 20480 20511
CORE_SPR_GEN	?= -gSPR_FIXED=true -gTT_NOTEX=true -gTT_NEAR=true -gCHAIN=true -gTT_PIPE=true -gOVL_RECT=true -gCH_PRIM=true -gXF_TILE=true -gCH_FAST=7
CORE_SPR_SEEDS	?= $(if $(filter quick,$(SIM_LEVEL)),1,1 2 3)
# CORE_CPY_FEAT: the copy cases alone and after the random textured primitives (FEATURES bit 16, K256)
CORE_CPY_FEAT	?= 65536 65567
CORE_CPY_SEEDS	?= $(if $(filter quick,$(SIM_LEVEL)),1 2,1 2 3 4)
# CORE_ZP_FEAT: the early Z cases (FEATURES bit 17, K263) alone and after random primitives, and random textured
# triangles with Z (4127, 20511). Seed 1 of bit 17 removes no record, thus the quick level uses the seeds 2 and 3.
CORE_ZP_FEAT	?= 131089 131103 4127 20511
CORE_ZP_SEEDS	?= $(if $(filter quick,$(SIM_LEVEL)),2 3,1 2 3 4)
# The early Z cases also use the tile requests with the conflict table (TILE_RQ). The other loops keep the old form.
CORE_ZP_GEN	?= -gTILE_RQ=2
CORE_SPR_LANES	?= 2 4
CORE_TTL_GEN	?= -gTRI_FIXED=true -gTRI_COV=true -gTEX_LINE=true -gDUAL_WR=true -gTEX_COMPACT=true -gFAST_FP=true -gLIN_FIXED=true	\
			   -gLIN_DIRECT=true -gLIN_FASTSUB=true -gLIN_SHORT=true -gPIX_SHORT=true -gSB_FAST=true -gTILE=true -gTTILE=true
# gs_core: runs of the word scoreboard loop (PLAN M9d): features:seed:read latency (RD_LAT of gs_core_tb)[:TEX_LOOK], each run for
# PSMCT32, CT24, CT16 and CT16S. 192: directed cases of the overlap rule and of the scoreboard, 209 and 241 also with
# random texture, Z and (241) both contexts. A long read latency gives many pixels between S0 and the write port.
CORE_SB_RUNS	?= 192:1:2 192:2:24 209:1:24 241:2:2 192:3:24:16 241:3:2:16
PIXEL_HDL		:= gs_ptest.vhd gs_ztest.vhd gs_blend.vhd gs_pixel.vhd tb/gs_pixel_tb.vhd
TEXTURE_HDL		:= gs_addr.vhd fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd gs_tex.vhd gs_clut.vhd gs_texfn.vhd gs_texlin_addr.vhd	\
			   gs_texlin.vhd gs_texlin_math.vhd gs_texlin_compact.vhd gs_texlin_q.vhd gs_texture.vhd tb/gs_texture_tb.vhd
TEXLIN_HDL		:= fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd gs_texlin.vhd tb/gs_texlin_tb.vhd
TEXLIN_ADDR_HDL	:= fp32_pkg.vhd fp32_add.vhd gs_addr.vhd gs_texlin_addr.vhd tb/gs_texlin_addr_tb.vhd
MEM_HDL			:= gs_addr.vhd gs_mem.vhd tb/axi_mem_model.vhd tb/gs_mem_tb.vhd
PCACHE_HDL		:= tb/axi_mem_model.vhd gs_pstore.vhd gs_pcache.vhd tb/gs_pcache_tb.vhd
TEXC_HDL		:= gs_texc.vhd tb/gs_texc_tb.vhd
VU_DIR			:= firmware/recomp/hdl/vu
VU_FMAC_HDL		:= $(addprefix $(HDL_DIR)/,fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd) $(VU_DIR)/vu_fmac.vhd $(VU_DIR)/tb/vu_fmac_tb.vhd
TEXQ_HDL		:= gs_texc.vhd gs_texl2.vhd gs_texq.vhd tb/gs_texq_tb.vhd
VU_EFU_HDL		:= $(addprefix $(HDL_DIR)/,fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd) $(VU_DIR)/vu_fmac.vhd $(VU_DIR)/vu_efu.vhd $(VU_DIR)/tb/vu_efu_tb.vhd
VU_UPPER_HDL	:= $(addprefix $(HDL_DIR)/,fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd) $(VU_DIR)/vu_fmac.vhd $(VU_DIR)/vu_upper.vhd $(VU_DIR)/tb/vu_upper_tb.vhd
VU1_HDL		:= $(addprefix $(HDL_DIR)/,fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd) $(VU_DIR)/vu_fmac.vhd $(VU_DIR)/vu_upper.vhd	\
			   $(VU_DIR)/vu_flags.vhd $(VU_DIR)/vu_efu.vhd $(VU_DIR)/vu_lower.vhd $(VU_DIR)/vu_xgkick.vhd $(VU_DIR)/vu1_core.vhd $(VU_DIR)/tb/vu1_core_tb.vhd
VU1_PORT_HDL	:= $(filter-out $(VU_DIR)/tb/vu1_core_tb.vhd,$(VU1_HDL)) $(VU_DIR)/vu_sfifo.vhd $(VU_DIR)/vu1_dual.vhd $(VU_DIR)/vu_xfifo.vhd $(VU_DIR)/vu_p1ddr.vhd $(VU_DIR)/vu1_port.vhd $(VU_DIR)/tb/vu1_port_tb.vhd
VU1_DUAL_HDL	:= $(filter-out $(VU_DIR)/tb/vu1_core_tb.vhd,$(VU1_HDL)) $(VU_DIR)/vu_sfifo.vhd $(VU_DIR)/vu1_dual.vhd $(VU_DIR)/tb/vu1_dual_tb.vhd
VU_P1DDR_HDL	:= $(VU_DIR)/vu_p1ddr.vhd $(VU_DIR)/tb/vu_p1ddr_tb.vhd
QUAD_HDL		:= tb/axi_mem_model.vhd gs_addr.vhd gs_pstore.vhd gs_ptest.vhd gs_ztest.vhd gs_blend.vhd gs_pixel.vhd gs_quad_path.vhd	\
			   fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd gs_texlin.vhd gs_texlin_math.vhd gs_texlin_compact.vhd gs_texlin_q.vhd	\
			   gs_texfn.vhd gs_texc.vhd gs_texl2.vhd gs_texq.vhd gs_quad_tex.vhd tb/gs_quad_path_tb.vhd
DISPCHAIN_HDL	:= gs_addr.vhd gs_pcrtc.vhd gs_mem.vhd gs_memarb.vhd gs_fbout.vhd tb/axi_mem_model.vhd tb/gs_disp_chain_tb.vhd
MEMARB_HDL		:= gs_addr.vhd gs_mem.vhd tb/axi_mem_model.vhd gs_memarb.vhd tb/gs_memarb_tb.vhd
FP32_HDL		:= fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd fp32_div.vhd fp32_from_int.vhd fp32_to_int.vhd tb/fp32_tb.vhd
SPRITE_UV_HDL	:= gs_addr.vhd gs_tex.vhd fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd fp32_div.vhd fp32_from_int.vhd	\
			   fp32_to_int.vhd gs_sprite_uv.vhd tb/gs_sprite_uv_tb.vhd
CORE_HDL		:= gif_unpack.vhd gs_addr.vhd gs_vertex.vhd gs_sprite.vhd gs_tri.vhd gs_tri_cov.vhd gs_tri_iip.vhd gs_tri_dda.vhd gs_dda_eval.vhd gs_line.vhd	\
			   gs_ptest.vhd gs_ztest.vhd gs_blend.vhd gs_pixel.vhd gs_tile.vhd gs_xfer.vhd fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd	\
			   fp32_div.vhd fp32_from_int.vhd fp32_to_int.vhd gs_tex.vhd gs_clut.vhd gs_texfn.vhd gs_texlin_addr.vhd gs_texlin.vhd gs_texlin_math.vhd gs_texlin_compact.vhd gs_texlin_q.vhd gs_texture.vhd gs_sprite_uv.vhd	\
			   gs_tri_stq.vhd gs_texc.vhd gs_texc_queue.vhd gs_texc_hum.vhd gs_texlane.vhd gs_ttile.vhd gs_tri_quad.vhd gs_texl2.vhd gs_texq.vhd gs_quad_tex.vhd gs_tri_qtex.vhd	\
			   gs_core.vhd tb/gs_core_tb.vhd
# gs_top contains the entity gs_core (also with CORE_EN = false), thus gs_top_tb needs the files of the core
CORE_UNITS		:= $(filter-out tb/%,$(CORE_HDL))
GSTOP_HDL		:= $(CORE_UNITS) gs_regs.vhd gs_gifdma.vhd gs_memarb.vhd gs_mem.vhd gs_pstore.vhd gs_pcache.vhd gs_quad_path.vhd gs_rslice.vhd gs_pcrtc.vhd	\
			   gs_fbout.vhd gs_vtimer.vhd gs_events.vhd gs_top.vhd tb/axi_mem_model.vhd tb/gs_top_tb.vhd
GSTOPCORE_HDL	:= $(filter-out tb/gs_top_tb.vhd,$(GSTOP_HDL)) tb/gs_top_core_tb.vhd
# gs_top with CORE_EN: dump:frame:generics. The generics change the timing of the three slave models and the ring.
# A comma separates the generics of one run (a space separates the runs).
TOPCORE_RUNS	?= graph:00015:							\
		debug-helloworld:00015:-gRING_QW=64,-gCHUNK_MAX=7,-gMAX_LAT=24,-gGAP_PCT=50,-gGIF_LAT=24,-gGIF_GAP_PCT=50,-gSEED=3	\
		libgs-doublebuffer:00015:-gSET_BITS=4,-gMAX_LAT=24,-gGAP_PCT=50,-gSEED=5,-gGIF_BURST=4,-gGIF_FIFO=8		\
		draw-texture:00015:							\
		gskit-alpha:00015:-gMAX_LAT=0,-gGAP_PCT=0,-gFB_LAT=0,-gFB_GAP_PCT=0,-gGIF_LAT=0,-gGIF_GAP_PCT=0,-gSEED=2		\
		gskit-basic:00015:-gSEED=4,-gRING_QW=256						\
		libgs-draw:00015:-gSEED=6,-gRING_QW=4096,-gCHUNK_MAX=100
# gs_top with CORE_EN: random dumps (core_random, reference picture and memory of the CPU GS): seed:psm:features
TOPCORE_RND		?= 1:00:31 2:02:63 3:01:15
# gs_top with CORE_EN and MEM_ONCHIP (GS memory on chip, gs_pcache): the same entries as TOPCORE_RUNS and
# TOPCORE_RND. The outputs go to gstopcore/onchip/<name>. Empty: no run.
TOPCORE_ONCHIP_RUNS	?= $(TOPCORE_RUNS)
TOPCORE_ONCHIP_RND	?= $(TOPCORE_RND)
STQ_HDL			:= fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd fp32_div.vhd fp32_from_int.vhd fp32_to_int.vhd	\
			   gs_tri_stq.vhd tb/gs_tri_stq_tb.vhd
# the symbol of ps2::gs::raster::draw: vertex_vectors wraps it to see each primitive of the CPU GS
RASTER_DRAW		:= _ZN3ps22gs6raster4drawERKNS0_5StateEPKNS0_6VertexEi

# the environment of the cross tools: the toolchain file and cxx-aarch64.sh read it, qemu reads QEMU_LD_PREFIX
CROSS_ENV		:= RECOMP_SYSROOT=$(SYSROOT) RECOMP_LD=$(RECOMP_LD) RECOMP_CPU=$(RECOMP_CPU)	\
				   RECOMP_CLANG=$(RECOMP_CLANG) QEMU_LD_PREFIX=$(SYSROOT) PS2_AVX2=0
# C compiler command for aarch64: the options of firmware/recomp/scripts/cxx-aarch64.sh, and the
# options of the gsfpga host tests of make test (selfcheck.sh steps 6 and 7)
CC_AARCH64		:= $(RECOMP_CC) --target=aarch64-linux-gnu --sysroot=$(SYSROOT) -mcpu=$(RECOMP_CPU) -ffp-contract=off	\
				   --ld-path=$(RECOMP_LD) -L$(SYSROOT)/ldscripts -std=c11 -Wall -Wextra -Werror -O2 -I$(HDL_DIR)

.PHONY: help tools build check autotests homebrew gsreplay sim gs-stats synth-ooc synth-perf mutate x86-runtime board-stage board-collect	\
	gsplay gs-board-stage relink clean

help::
	@echo 'FLOW=recomp: PS2 runtime of ps2-native-recomp for aarch64 (cross-build, tests with qemu-aarch64)'
	@echo ''
	@echo '  PLATFORM=<platform> FLOW=recomp make <action>'
	@echo '    tools      eerecomp and vurecomp for the PC ($(RECOMP_SRC)/build/tools)'
	@echo '    build      sysroot and aarch64 build in $(AARCH64_BUILD)'
	@echo '    check      tests without a disc, with qemu-aarch64'
	@echo '    autotests  ps2autotests with qemu-aarch64 (Internet, about 3 minutes)'
	@echo '    homebrew   ps2sdk samples (Docker): frames of x86-64 and aarch64 compared ($(HOMEBREW_OUT)),'
	@echo '               GS dumps of the x86-64 run, then gsreplay'
	@echo '    gsreplay   replay of the GS dumps with ps2gsreplay (x86-64, aarch64 with qemu), frames compared'
	@echo '    sim        GHDL simulation of the GS HDL with vectors of the CPU GS ($(HDL_OUT))'
	@echo '    gs-stats   workload numbers of the GS dumps ($(HDL_OUT)/stats/stats.md)'
	@echo '    synth-ooc  Vivado OOC synthesis of SYN_UNITS at SYN_PERIODS ($(HDL_OUT)/syn)'
	@echo '    synth-perf synth-ooc of SYN_PERF_UNITS at SYN_PERF_PERIODS ($(HDL_OUT)/syn/results.txt)'
	@echo '    mutate     mutation tests of MUTATE_UNITS with the vectors of make sim ($(HDL_OUT)/mutate)'
	@echo '    board-stage    aarch64 samples to /var/tmp/hb of the NFS root, then on the board (root):'
	@echo '                   /var/tmp/hb/homebrew-board-run.sh 600 <sample>...'
	@echo '    board-collect  hashes of the board run, compared with x86-64'
	@echo '    gsplay     gsfpga_play and gs_drmshow for aarch64 ($(GSPLAY_OUT)), host tests and a dry run with qemu-aarch64'
	@echo '    relink     runtime with the FPGA GS backend (x86-64, aarch64), homebrew programs linked again ($(RELINK_OUT)),'
	@echo '               offline tests with the register model for RELINK_CASES'
	@echo '    clean      remove $(RECOMP_OUT)'
	@echo ''
	@echo '  RECOMP_ROOTFS=<dir>  root file system for the sysroot (default $(RECOMP_ROOTFS))'
	@echo '  RECOMP_CLANG=<cxx>   clang++ of the PC (default $(RECOMP_CLANG))'
	@echo '  RECOMP_JOBS=<n>      parallel ps2autotests (default $(RECOMP_JOBS))'
	@echo '  HOMEBREW_FRAMES=<n>  frames of each sample run (default $(HOMEBREW_FRAMES))'
	@echo '  SIM_LEVEL=quick|full sim and mutate: quick (default, SIM_PCT=10 percent of the vectors, short lists) or full'
	@echo '                       (all vectors and dumps, run it before a bitstream). Output: hdl-quick or hdl'
	@echo '    gs-board-stage FPGA GS suite to /var/tmp/hb/gs/suite of the NFS root, then on the board (root):'
	@echo '                   /var/tmp/hb/gs/suite/gs-board-suite.sh'
	@echo '  GS_SUITE_FRAMES="<n> ..."  frames of gs-board-stage (default $(GS_SUITE_FRAMES))'
	@echo '  GSPLAY_DUMP=<file>   GS dump of the gsplay dry run (default $(GSPLAY_DUMP))'
	@echo '  RECOMP_GS_FPGA=0     runtime builds without the FPGA GS backend (default $(RECOMP_GS_FPGA))'
	@echo '  RELINK_CASES="<arch>/<sample> ..."  offline tests of relink, for example "x86/gskit-basic aarch64/draw-vu1"'
	@echo '  platforms: $(SUPPORTED_PLATFORMS)'

tools:
	@test -f $(RECOMP_SRC)/CMakeLists.txt || { echo "ERROR: $(RECOMP_SRC) missing, run make checkouts"; exit 1; }
	cd $(RECOMP_SRC) && CXX=$(RECOMP_CLANG) bash scripts/setup.sh --native-only

build:
	@test -f $(RECOMP_SRC)/CMakeLists.txt || { echo "ERROR: $(RECOMP_SRC) missing, run make checkouts"; exit 1; }
	@test -x $(RECOMP_LD) || { echo "ERROR: linker $(RECOMP_LD) missing (Vitis toolchain)"; exit 1; }
	firmware/recomp/scripts/sysroot.sh $(RECOMP_ROOTFS) $(SYSROOT)
	$(CROSS_ENV) cmake -S $(RECOMP_SRC) -B $(AARCH64_BUILD) -G Ninja -DCMAKE_BUILD_TYPE=Release			\
		-DCMAKE_CXX_COMPILER=$(RECOMP_CLANG) -DCMAKE_TOOLCHAIN_FILE=$(TOOLCHAIN) $(GS_FPGA_CMAKE_A64)
	ninja -C $(AARCH64_BUILD) $(TEST_TARGETS)

check:
	@test -f $(AARCH64_BUILD)/ps2thbasetest || { echo "ERROR: no aarch64 build, run PLATFORM=$(PLATFORM) FLOW=recomp make build"; exit 1; }
	@test -x $(RECOMP_SRC)/build/tools/eerecomp || { echo "ERROR: no eerecomp, run PLATFORM=$(PLATFORM) FLOW=recomp make tools"; exit 1; }
	$(CROSS_ENV) firmware/recomp/scripts/recomp-check.sh $(RECOMP_SRC) $(AARCH64_BUILD) $(TOOLCHAIN)

autotests:
	@test -x $(RECOMP_SRC)/build/tools/eerecomp || { echo "ERROR: no eerecomp, run PLATFORM=$(PLATFORM) FLOW=recomp make tools"; exit 1; }
	@test -d $(SYSROOT)/ldscripts || { echo "ERROR: no sysroot, run PLATFORM=$(PLATFORM) FLOW=recomp make build"; exit 1; }
    # the test builds of an x86-64 run (scripts/autotests.py without this flow) have other compilers
	rm -rf $(RECOMP_SRC)/build/native-at-*
	cd $(RECOMP_SRC) && $(CROSS_ENV) CXX=$(CXX_AARCH64) PS2_VU_CXX=$(CXX_AARCH64) CMAKE_TOOLCHAIN_FILE=$(TOOLCHAIN)	\
		python3 scripts/autotests.py --jobs $(RECOMP_JOBS) --timeout $(RECOMP_AUTOTEST_TIMEOUT)

# gsfpga_play for the board (PLAN M5ak, KNOWLEDGE K62). The binary uses the glibc of the root file system.
# qemu-aarch64 runs the host tests of the library and of gsfpga_play (register model, no hardware) and a
# dry run of gsfpga_play. The dry run reads a GS dump of make homebrew and uses no device.
gsplay:
	@test -d $(SYSROOT)/ldscripts || { echo "ERROR: no sysroot, run PLATFORM=$(PLATFORM) FLOW=recomp make build"; exit 1; }
	@test -x $(RECOMP_LD) || { echo "ERROR: linker $(RECOMP_LD) missing (Vitis toolchain)"; exit 1; }
	mkdir -p $(GSPLAY_OUT)
	$(CC_AARCH64) -I$(SYSROOT)/usr/include/drm $(GSPLAY_SRC)/gsfpga_play_main.c $(GSPLAY_SRC)/gsfpga_play.c $(GSPLAY_SRC)/gsfpga.c \
		$(GSPLAY_SRC)/gs_drm.c -o $(GSPLAY_OUT)/gsfpga_play
	$(CC_AARCH64) -I$(SYSROOT)/usr/include/drm $(GSPLAY_SRC)/gs_drmshow.c $(GSPLAY_SRC)/gs_drm.c -o $(GSPLAY_OUT)/gs_drmshow
	$(CC_AARCH64) $(GSPLAY_SRC)/test_gsfpga.c $(GSPLAY_SRC)/gsfpga.c -o $(GSPLAY_OUT)/test_gsfpga
	$(CC_AARCH64) $(GSPLAY_SRC)/test_gsfpga_play.c $(GSPLAY_SRC)/gsfpga_play.c $(GSPLAY_SRC)/gsfpga.c -o $(GSPLAY_OUT)/test_gsfpga_play
	$(CROSS_ENV) $(GSPLAY_OUT)/test_gsfpga > $(GSPLAY_OUT)/test_gsfpga.log 2>&1; rc=$$?; tail -1 $(GSPLAY_OUT)/test_gsfpga.log; exit $$rc
	$(CROSS_ENV) $(GSPLAY_OUT)/test_gsfpga_play > $(GSPLAY_OUT)/test_gsfpga_play.log 2>&1; rc=$$?; tail -1 $(GSPLAY_OUT)/test_gsfpga_play.log; exit $$rc
	$(CROSS_ENV) $(GSPLAY_OUT)/gsfpga_play --help > /dev/null
	@if [ -f $(GSPLAY_DUMP) ]; then $(CROSS_ENV) $(GSPLAY_OUT)/gsfpga_play --dry-run $(GSPLAY_DUMP);			\
	else echo "NOT RUN dry run: no $(GSPLAY_DUMP) (make homebrew)"; fi
	$(CROSS_ENV) $(GSPLAY_OUT)/gs_drmshow --help > /dev/null 2>&1; [ $$? = 1 ]
	@echo "aarch64 binaries: $(GSPLAY_OUT)/gsfpga_play $(GSPLAY_OUT)/gs_drmshow"

# the suite needs the binaries of gsplay, thus they agree with the sources
gs-board-stage: gsplay
	python3 -I firmware/recomp/tools/gsfpga/gs_fbcmp.py --self-test > /dev/null
	firmware/recomp/scripts/gs-board-stage.sh --check --frames "$(GS_SUITE_FRAMES)"

# x86-64 first (the reference), then aarch64 with qemu, then the comparison of the frame hashes
homebrew:
	@test -x $(RECOMP_SRC)/build/tools/eerecomp || { echo "ERROR: no eerecomp, run PLATFORM=$(PLATFORM) FLOW=recomp make tools"; exit 1; }
	@test -d $(SYSROOT)/ldscripts || { echo "ERROR: no sysroot, run PLATFORM=$(PLATFORM) FLOW=recomp make build"; exit 1; }
	@test -f _Checkouts/gsKit/examples/basic/basic.c || { echo "ERROR: _Checkouts/gsKit missing, run make checkouts"; exit 1; }
	GSKIT_SRC=_Checkouts/gsKit firmware/recomp/scripts/homebrew.sh elfs $(HOMEBREW_OUT) $(HOMEBREW_IMAGE) $(HOMEBREW_SAMPLES)
	HOMEBREW_GS_DUMP=1 CXX=$(RECOMP_CLANG) PS2_AVX2=0														\
		firmware/recomp/scripts/homebrew.sh run $(HOMEBREW_OUT) x86 $(HOMEBREW_FRAMES) $(RECOMP_SRC)
	$(CROSS_ENV) CXX=$(CXX_AARCH64) PS2_VU_CXX=$(CXX_AARCH64) CMAKE_TOOLCHAIN_FILE=$(TOOLCHAIN)			\
		firmware/recomp/scripts/homebrew.sh run $(HOMEBREW_OUT) aarch64 $(HOMEBREW_FRAMES) $(RECOMP_SRC)
	firmware/recomp/scripts/homebrew.sh compare $(HOMEBREW_OUT) x86 aarch64
	$(MAKE) -f $(firstword $(MAKEFILE_LIST)) gsreplay

# The GS dumps of the x86-64 run (homebrew) through ps2gsreplay: CPU GS only, no game, no EE.
# x86-64 without WebGPU (PS2_WGPU_DIR points to nothing), aarch64 with qemu-aarch64.
# runtime of the fork for x86-64 without WebGPU (PS2_WGPU_DIR points to nothing)
x86-runtime:
	PS2_AVX2=0 cmake -S $(RECOMP_SRC) -B $(X86_BUILD) -G Ninja -DCMAKE_BUILD_TYPE=Release					\
		-DCMAKE_CXX_COMPILER=$(RECOMP_CLANG) -DPS2_WGPU_DIR=$(X86_BUILD)/no-wgpu $(GS_FPGA_CMAKE) > /dev/null
	ninja -C $(X86_BUILD) ps2runtime

gsreplay: x86-runtime
	@test -d $(SYSROOT)/ldscripts || { echo "ERROR: no sysroot, run PLATFORM=$(PLATFORM) FLOW=recomp make build"; exit 1; }
	ninja -C $(X86_BUILD) ps2gsreplay
	$(CROSS_ENV) cmake -S $(RECOMP_SRC) -B $(AARCH64_BUILD) -G Ninja -DCMAKE_BUILD_TYPE=Release			\
		-DCMAKE_CXX_COMPILER=$(RECOMP_CLANG) -DCMAKE_TOOLCHAIN_FILE=$(TOOLCHAIN) $(GS_FPGA_CMAKE_A64) > /dev/null
	$(CROSS_ENV) ninja -C $(AARCH64_BUILD) ps2gsreplay
	firmware/recomp/scripts/homebrew.sh replay $(HOMEBREW_OUT) replay-x86 x86 $(X86_BUILD)/ps2gsreplay
	firmware/recomp/scripts/homebrew.sh compare $(HOMEBREW_OUT) x86 replay-x86
	$(CROSS_ENV) firmware/recomp/scripts/homebrew.sh replay $(HOMEBREW_OUT) replay-aarch64 x86 $(AARCH64_BUILD)/ps2gsreplay
	firmware/recomp/scripts/homebrew.sh compare $(HOMEBREW_OUT) x86 replay-aarch64

# FPGA GS backend (PLAN M6): the runtime with PS2_GS_FPGA_DIR for x86-64 and aarch64, then each homebrew program
# linked again with it (the libps2game.a of make homebrew, no new game build). The offline tests of RELINK_CASES run
# the program with the register model of the backend (PS2_GS_FPGA_MODEL) and compare with the dumps of homebrew.
relink: x86-runtime
	@test -d $(SYSROOT)/ldscripts || { echo "ERROR: no sysroot, run PLATFORM=$(PLATFORM) FLOW=recomp make build"; exit 1; }
	@test "$(RECOMP_GS_FPGA)" = 1 || { echo "ERROR: relink needs RECOMP_GS_FPGA=1"; exit 1; }
	ninja -C $(X86_BUILD) ps2gsreplay
	$(CROSS_ENV) cmake -S $(RECOMP_SRC) -B $(AARCH64_BUILD) -G Ninja -DCMAKE_BUILD_TYPE=Release			\
		-DCMAKE_CXX_COMPILER=$(RECOMP_CLANG) -DCMAKE_TOOLCHAIN_FILE=$(TOOLCHAIN) $(GS_FPGA_CMAKE_A64) > /dev/null
	$(CROSS_ENV) ninja -C $(AARCH64_BUILD) ps2runtime
	firmware/recomp/scripts/gs-fpga-relink.sh x86 $(RELINK_OUT) $(RECOMP_SRC) $(X86_BUILD)/libps2runtime.a	\
		$(RECOMP_CLANG) $(RELINK_SAMPLES)
	$(CROSS_ENV) firmware/recomp/scripts/gs-fpga-relink.sh aarch64 $(RELINK_OUT) $(RECOMP_SRC)			\
		$(AARCH64_BUILD)/libps2runtime.a $(CXX_AARCH64) $(RELINK_SAMPLES)
	@rc=0; for c in $(RELINK_CASES); do											\
		$(CROSS_ENV) SRC=$(RECOMP_SRC) REF=$(HOMEBREW_OUT) RELINK=$(RELINK_OUT) REPLAY=$(X86_BUILD)/ps2gsreplay	\
			firmware/recomp/scripts/gs-fpga-case.sh $${c%%/*} $${c#*/} || rc=1;						\
	done; exit $$rc

# Vectors from the CPU GS of the fork (x86-64), then GHDL: analysis, elaboration, run
sim: x86-runtime
	@command -v $(GHDL) > /dev/null || { echo "ERROR: $(GHDL) not found"; exit 1; }
	mkdir -p $(HDL_OUT)
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/gs_addr_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/gs_addr_vectors
	$(HDL_OUT)/gs_addr_vectors $(HDL_OUT)/gs_addr_vectors.txt $(GS_ADDR_VECTORS)
	cd $(HDL_OUT) && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_addr.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_addr_tb.vhd
	cd $(HDL_OUT) && $(GHDL) -e $(GHDL_FLAGS) gs_addr_tb
	cd $(HDL_OUT) && $(GHDL) -r $(GHDL_FLAGS) gs_addr_tb -gVECTORS=$(HDL_OUT)/gs_addr_vectors.txt
    # gif_unpack: random packets (all PACKED formats), then the first quadwords of each GS dump of make homebrew
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/gif_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/gif_vectors
	cd $(HDL_OUT) && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gif_unpack.vhd $(CURDIR)/$(HDL_DIR)/tb/gif_unpack_tb.vhd
	cd $(HDL_OUT) && $(GHDL) -e $(GHDL_FLAGS) gif_unpack_tb
	cd $(HDL_OUT) && for src in random:$(GIF_RANDOM) $(wildcard $(HOMEBREW_OUT)/x86/*/gs.dump); do			\
		name=$$(basename $$(dirname $$src)); [ "$${src#random:}" != "$$src" ] && name=random;					\
		./gif_vectors $$src gif-$$name.stim gif-$$name.exp $(GIF_DUMP_QWORDS) || exit 1;						\
		$(GHDL) -r $(GHDL_FLAGS) gif_unpack_tb -gSTIMULUS=gif-$$name.stim -gEXPECTED=gif-$$name.exp			\
			> gif-$$name.log 2>&1 && echo "PASS gif_unpack $$name: $$(grep -o '[0-9]* quadwords.*errors' gif-$$name.log)"	\
			|| { echo "FAIL gif_unpack $$name (log $(HDL_OUT)/gif-$$name.log)"; exit 1; };						\
	done
    # gs_gifdma: ring buffer reader over AXI4. Unit test with 6 configurations, then the GIF streams into gif_unpack
	mkdir -p $(HDL_OUT)/gifdma
	cd $(HDL_OUT)/gifdma && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,tb/axi_mem_model.vhd gif_unpack.vhd gs_gifdma.vhd tb/gs_gifdma_tb.vhd)
	cd $(HDL_OUT)/gifdma && $(GHDL) -e $(GHDL_FLAGS) gs_gifdma_tb
	@cd $(HDL_OUT)/gifdma && for cfg in "" "-gMAX_LAT=0 -gGAP_PCT=0" "-gMAX_LAT=40 -gGAP_PCT=60 -gSEED=5"			\
			"-gFIFO_DEPTH=128 -gMAX_LAT=40 -gGAP_PCT=20 -gSEED=11" "-gFIFO_DEPTH=16 -gBURST_LEN=4 -gSEED=7" "-gFIFO_DEPTH=2 -gBURST_LEN=1 -gADDR_W=24 -gSEED=9"; do		\
		$(GHDL) -r $(GHDL_FLAGS) gs_gifdma_tb $$cfg > unit.log 2>&1							\
			&& echo "PASS gs_gifdma unit $$cfg: $$(grep -o '[0-9]* trials.*errors' unit.log)"				\
			|| { echo "FAIL gs_gifdma unit $$cfg (log $(HDL_OUT)/gifdma/unit.log)"; exit 1; };			\
	done
	@cd $(HDL_OUT)/gifdma && for name in $(GIFDMA_CHAIN); do							\
		stim=$(HDL_OUT)/gif-$$name.stim;									\
		test -f $$stim || { echo "NOT RUN gs_gifdma chain $$name: no $$stim"; continue; };			\
		$(GHDL) -r $(GHDL_FLAGS) gs_gifdma_tb -gCHAIN_STIM=$$stim -gCHAIN_EXP=$${stim%.stim}.exp > $$name.log 2>&1	\
			&& echo "PASS gs_gifdma chain $$name: $$(grep -o '[0-9]* quadwords through.*errors' $$name.log)"		\
			|| { echo "FAIL gs_gifdma chain $$name (log $(HDL_OUT)/gifdma/$$name.log)"; exit 1; };		\
	done
    # gs_vertex: register writes into gs::write, the primitives that kick() gives to raster::draw
	mkdir -p $(HDL_OUT)/vertex
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/vertex_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread						\
		-Wl,--wrap=$(RASTER_DRAW) -o $(HDL_OUT)/vertex/vertex_vectors
	cd $(HDL_OUT)/vertex && ./vertex_vectors vertex_vectors.txt $(VERTEX_WRITES)
	cd $(HDL_OUT)/vertex && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_vertex.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_vertex_tb.vhd
	cd $(HDL_OUT)/vertex && $(GHDL) -e $(GHDL_FLAGS) gs_vertex_tb
	cd $(HDL_OUT)/vertex && $(GHDL) -r $(GHDL_FLAGS) gs_vertex_tb -gVECTORS=vertex_vectors.txt > gs_vertex.log 2>&1	\
		&& echo "PASS gs_vertex: $$(grep -o '[0-9]* writes.*errors' gs_vertex.log)"						\
		|| { echo "FAIL gs_vertex (log $(HDL_OUT)/vertex/gs_vertex.log)"; exit 1; }
    # gs_sprite: sprites with one colour, the expected bytes come from the CPU GS (vectors of about 58 MB)
	mkdir -p $(HDL_OUT)/sprite
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/sprite_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/sprite/sprite_vectors
	$(HDL_OUT)/sprite/sprite_vectors $(HDL_OUT)/sprite/sprite_vectors.txt $(SPRITE_VECTORS)
	cd $(HDL_OUT)/sprite && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_addr.vhd $(CURDIR)/$(HDL_DIR)/gs_sprite.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_sprite_tb.vhd
	cd $(HDL_OUT)/sprite && $(GHDL) -e $(GHDL_FLAGS) gs_sprite_tb
	cd $(HDL_OUT)/sprite && $(GHDL) -r $(GHDL_FLAGS) gs_sprite_tb -gVECTORS=$(HDL_OUT)/sprite/sprite_vectors.txt > gs_sprite.log 2>&1	\
		&& echo "PASS gs_sprite: $$(grep -o '[0-9]* sprites.*errors' gs_sprite.log | tail -1)"				\
		|| { echo "FAIL gs_sprite (log $(HDL_OUT)/sprite/gs_sprite.log)"; exit 1; }
    # gs_tri: triangles with one colour (IIP 0), the expected pixels come from the CPU GS
	mkdir -p $(HDL_OUT)/tri
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/tri_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/tri/tri_vectors
	cd $(HDL_OUT)/tri && ./tri_vectors tri_vectors.txt $(TRI_VECTORS)
	cd $(HDL_OUT)/tri && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_tri.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_tri_tb.vhd
	cd $(HDL_OUT)/tri && $(GHDL) -e $(GHDL_FLAGS) gs_tri_tb
	cd $(HDL_OUT)/tri && $(GHDL) -r $(GHDL_FLAGS) gs_tri_tb -gVECTORS=tri_vectors.txt > gs_tri.log 2>&1			\
		&& echo "PASS gs_tri: $$(grep -o '[0-9]* triangles.*errors' gs_tri.log | tail -1)"					\
		|| { echo "FAIL gs_tri (log $(HDL_OUT)/tri/gs_tri.log)"; exit 1; }
    # gs_tri_iip: triangles with Gouraud colour and Z, float steps in integer logic, expected pixels from the CPU GS
	mkdir -p $(HDL_OUT)/tri_iip
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/tri_iip_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/tri_iip/tri_iip_vectors
	cd $(HDL_OUT)/tri_iip && ./tri_iip_vectors tri_iip_vectors.txt $(TRI_IIP_VECTORS)
	cd $(HDL_OUT)/tri_iip && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_tri_cov.vhd $(CURDIR)/$(HDL_DIR)/gs_tri_iip.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_tri_iip_tb.vhd
	cd $(HDL_OUT)/tri_iip && $(GHDL) -e $(GHDL_FLAGS) gs_tri_iip_tb
	cd $(HDL_OUT)/tri_iip && $(GHDL) -r $(GHDL_FLAGS) gs_tri_iip_tb -gVECTORS=tri_iip_vectors.txt > gs_tri_iip.log 2>&1	\
		&& echo "PASS gs_tri_iip: $$(grep -o '[0-9]* triangles.*errors' gs_tri_iip.log | tail -1)"			\
		|| { echo "FAIL gs_tri_iip (log $(HDL_OUT)/tri_iip/gs_tri_iip.log)"; exit 1; }
    # gs_tri with big boxes (180 to 4095 pixels): the CPU GS rounds each product of the edge function (float)
	mkdir -p $(HDL_OUT)/tri_big
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/tri_big_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/tri_big/tri_big_vectors
	cd $(HDL_OUT)/tri_big && ./tri_big_vectors tri_big_vectors.txt $(TRI_BIG_VECTORS)
	cd $(HDL_OUT)/tri_big && cat $(HDL_OUT)/tri/tri_vectors.txt tri_big_vectors.txt > tri_mut_vectors.txt
	cd $(HDL_OUT)/tri_big && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_tri.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_tri_tb.vhd
	cd $(HDL_OUT)/tri_big && $(GHDL) -e $(GHDL_FLAGS) gs_tri_tb
	cd $(HDL_OUT)/tri_big && $(GHDL) -r $(GHDL_FLAGS) gs_tri_tb -gVECTORS=tri_big_vectors.txt > gs_tri_big.log 2>&1		\
		&& echo "PASS gs_tri big boxes: $$(grep -o '[0-9]* triangles.*errors' gs_tri_big.log | tail -1)"			\
		|| { echo "FAIL gs_tri big boxes (log $(HDL_OUT)/tri_big/gs_tri_big.log)"; exit 1; }
    # gs_tri_iip with big boxes: Gouraud colour and Z, the integer model is in tri_iip_big_vectors.cpp
	mkdir -p $(HDL_OUT)/tri_iip_big
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/tri_iip_big_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/tri_iip_big/tri_iip_big_vectors
	cd $(HDL_OUT)/tri_iip_big && ./tri_iip_big_vectors tri_iip_big_vectors.txt $(TRI_IIP_BIG_VECTORS)
	cd $(HDL_OUT)/tri_iip_big && cat $(HDL_OUT)/tri_iip/tri_iip_vectors.txt tri_iip_big_vectors.txt > tri_iip_mut_vectors.txt
	cd $(HDL_OUT)/tri_iip_big && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_tri_cov.vhd $(CURDIR)/$(HDL_DIR)/gs_tri_iip.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_tri_iip_tb.vhd
	cd $(HDL_OUT)/tri_iip_big && $(GHDL) -e $(GHDL_FLAGS) gs_tri_iip_tb
	cd $(HDL_OUT)/tri_iip_big && $(GHDL) -r $(GHDL_FLAGS) gs_tri_iip_tb -gVECTORS=tri_iip_big_vectors.txt > gs_tri_iip_big.log 2>&1	\
		&& echo "PASS gs_tri_iip big boxes: $$(grep -o '[0-9]* triangles.*errors' gs_tri_iip_big.log | tail -1)"		\
		|| { echo "FAIL gs_tri_iip big boxes (log $(HDL_OUT)/tri_iip_big/gs_tri_iip_big.log)"; exit 1; }
    # gs_tri_dda: the faster setup (SU_FAST) gives the same planes as the setup of 32 clocks (random triangles, K200)
	mkdir -p $(HDL_OUT)/tri_dda_su
	cd $(HDL_OUT)/tri_dda_su && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_tri_cov.vhd $(CURDIR)/$(HDL_DIR)/gs_tri_dda.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_tri_dda_su_tb.vhd
	cd $(HDL_OUT)/tri_dda_su && $(GHDL) -e $(GHDL_FLAGS) gs_tri_dda_su_tb
	cd $(HDL_OUT)/tri_dda_su && $(GHDL) -r $(GHDL_FLAGS) gs_tri_dda_su_tb -gN=5000 > gs_tri_dda_su.log 2>&1		\
		&& echo "PASS gs_tri_dda_su: $$(grep -o '[0-9]* triangles, [0-9]* errors.*' gs_tri_dda_su.log | tail -1)"	\
		|| { echo "FAIL gs_tri_dda_su (log $(HDL_OUT)/tri_dda_su/gs_tri_dda_su.log)"; exit 1; }
    # gs_tri_dda setup pipe: the records and the front planes with SU_FAST, COV2 and SPAN are equal to the reference (K200, K266)
	cd $(HDL_OUT)/tri_dda_su && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/tb/gs_tri_dda_pipe_tb.vhd
	cd $(HDL_OUT)/tri_dda_su && $(GHDL) -e $(GHDL_FLAGS) gs_tri_dda_pipe_tb
	@cd $(HDL_OUT)/tri_dda_su && n=0; for c in "-gCOV2_B=true -gSU_FAST_B=false" "-gCOV2_B=true -gSU_FAST_B=true -gRDY_PCT=50 -gHOLD_PCT=30"	\
		"-gCOV2_B=true -gSU_FAST_B=true -gSPAN_B=true -gRDY_PCT=50 -gHOLD_PCT=30" "-gSPAN_B=true -gRDY_PCT=90 -gHOLD_PCT=0 -gGAP=0"; do	\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_tri_dda_pipe_tb -gN=2000 $$c > gs_tri_dda_pipe$$n.log 2>&1			\
			&& echo "PASS gs_tri_dda_pipe cfg $$n ($$c): $$(grep -o '[0-9]* triangles, [0-9]* records, [0-9]* errors' gs_tri_dda_pipe$$n.log)"	\
			|| { echo "FAIL gs_tri_dda_pipe cfg $$n (log $(HDL_OUT)/tri_dda_su/gs_tri_dda_pipe$$n.log)"; exit 1; };	\
	done
    # gs_tri_quad: 4 lattice rasterizers give 2 x 2 quads, the same CPU GS vectors (small and big boxes)
	mkdir -p $(HDL_OUT)/tri_quad
	cd $(HDL_OUT)/tri_quad && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_tri_cov.vhd $(CURDIR)/$(HDL_DIR)/gs_tri_iip.vhd $(CURDIR)/$(HDL_DIR)/gs_tri_quad.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_tri_quad_tb.vhd
	cd $(HDL_OUT)/tri_quad && $(GHDL) -e $(GHDL_FLAGS) gs_tri_quad_tb
	@cd $(HDL_OUT)/tri_quad && for v in $(HDL_OUT)/tri_iip/tri_iip_vectors.txt $(HDL_OUT)/tri_iip_big/tri_iip_big_vectors.txt; do	\
		$(GHDL) -r $(GHDL_FLAGS) gs_tri_quad_tb -gVECTORS=$$v > gs_tri_quad_$$(basename $$v .txt).log 2>&1		\
			&& echo "PASS gs_tri_quad $$(basename $$v): $$(grep -o '[0-9]* triangles.*errors' gs_tri_quad_$$(basename $$v .txt).log | tail -1)"	\
			|| { echo "FAIL gs_tri_quad (log $(HDL_OUT)/tri_quad/gs_tri_quad_$$(basename $$v .txt).log)"; exit 1; };	\
	done
	@cd $(HDL_OUT)/tri_quad && if $(GHDL) -r $(GHDL_FLAGS) gs_tri_quad_tb -gVECTORS=$(HDL_OUT)/tri_iip/tri_iip_vectors.txt -gNEG=true	\
		> gs_tri_quad_neg.log 2>&1; then echo "FAIL gs_tri_quad negative control passed"; exit 1;			\
		else echo "PASS gs_tri_quad negative control fails as required"; fi
    # gs_line: points and lines (IIP 0 and 1), the expected pixels come from the CPU GS
	mkdir -p $(HDL_OUT)/line
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/line_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/line/line_vectors
	cd $(HDL_OUT)/line && ./line_vectors line_vectors.txt $(LINE_VECTORS)
	cd $(HDL_OUT)/line && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_line.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_line_tb.vhd
	cd $(HDL_OUT)/line && $(GHDL) -e $(GHDL_FLAGS) gs_line_tb
	cd $(HDL_OUT)/line && $(GHDL) -r $(GHDL_FLAGS) gs_line_tb -gVECTORS=line_vectors.txt > gs_line.log 2>&1			\
		&& echo "PASS gs_line: $$(grep -o '[0-9]* primitives.*errors' gs_line.log | tail -1)"				\
		|| { echo "FAIL gs_line (log $(HDL_OUT)/line/gs_line.log)"; exit 1; }
    # gs_ztest: Z test and Z write, the expected values come from the CPU GS (1x1 sprites)
	mkdir -p $(HDL_OUT)/ztest
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/ztest_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/ztest/ztest_vectors
	$(HDL_OUT)/ztest/ztest_vectors $(HDL_OUT)/ztest/ztest_vectors.txt $(ZTEST_VECTORS)
	cd $(HDL_OUT)/ztest && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_ztest.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_ztest_tb.vhd
	cd $(HDL_OUT)/ztest && $(GHDL) -e $(GHDL_FLAGS) gs_ztest_tb
	cd $(HDL_OUT)/ztest && $(GHDL) -r $(GHDL_FLAGS) gs_ztest_tb -gVECTORS=$(HDL_OUT)/ztest/ztest_vectors.txt > gs_ztest.log 2>&1	\
		&& echo "PASS gs_ztest: $$(grep -o '[0-9]* pixels.*errors' gs_ztest.log | tail -1)"					\
		|| { echo "FAIL gs_ztest (log $(HDL_OUT)/ztest/gs_ztest.log)"; exit 1; }
    # gs_ptest: fog, alpha test and destination alpha test, the expected values come from the CPU GS (1x1 sprites)
	mkdir -p $(HDL_OUT)/ptest
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/ptest_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/ptest/ptest_vectors
	$(HDL_OUT)/ptest/ptest_vectors $(HDL_OUT)/ptest/ptest_vectors.txt $(PTEST_VECTORS)
	cd $(HDL_OUT)/ptest && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_ptest.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_ptest_tb.vhd
	cd $(HDL_OUT)/ptest && $(GHDL) -e $(GHDL_FLAGS) gs_ptest_tb
	cd $(HDL_OUT)/ptest && $(GHDL) -r $(GHDL_FLAGS) gs_ptest_tb -gVECTORS=$(HDL_OUT)/ptest/ptest_vectors.txt > gs_ptest.log 2>&1	\
		&& echo "PASS gs_ptest: $$(grep -o '[0-9]* pixels.*errors' gs_ptest.log | tail -1)"					\
		|| { echo "FAIL gs_ptest (log $(HDL_OUT)/ptest/gs_ptest.log)"; exit 1; }
    # gs_blend: alpha blend, COLCLAMP, FBA and FBMSK, the expected pixels come from the CPU GS (1x1 sprites)
	mkdir -p $(HDL_OUT)/blend
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/blend_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/blend/blend_vectors
	$(HDL_OUT)/blend/blend_vectors $(HDL_OUT)/blend/blend_vectors.txt $(BLEND_VECTORS) > $(HDL_OUT)/blend/blend_vectors.log
	cd $(HDL_OUT)/blend && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_blend.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_blend_tb.vhd
	cd $(HDL_OUT)/blend && $(GHDL) -e $(GHDL_FLAGS) gs_blend_tb
	cd $(HDL_OUT)/blend && $(GHDL) -r $(GHDL_FLAGS) gs_blend_tb -gVECTORS=$(HDL_OUT)/blend/blend_vectors.txt > gs_blend.log 2>&1	\
		&& echo "PASS gs_blend: $$(grep -o '[0-9]* vectors, [0-9]* errors' gs_blend.log | tail -1)"				\
		|| { echo "FAIL gs_blend (log $(HDL_OUT)/blend/gs_blend.log)"; exit 1; }
    # gs_pixel: gs_ptest, gs_ztest and gs_blend as one pipeline, the expected words come from the CPU GS (1x1 sprites)
	mkdir -p $(HDL_OUT)/pixel
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/pixel_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/pixel/pixel_vectors
	$(HDL_OUT)/pixel/pixel_vectors $(HDL_OUT)/pixel/pixel_vectors.txt $(PIXEL_VECTORS) > $(HDL_OUT)/pixel/pixel_vectors.log
	cd $(HDL_OUT)/pixel && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(PIXEL_HDL))
	cd $(HDL_OUT)/pixel && $(GHDL) -e $(GHDL_FLAGS) gs_pixel_tb
	cd $(HDL_OUT)/pixel && $(GHDL) -r $(GHDL_FLAGS) gs_pixel_tb -gVECTORS=$(HDL_OUT)/pixel/pixel_vectors.txt > gs_pixel.log 2>&1	\
		&& echo "PASS gs_pixel: $$(grep -o '[0-9]* pixels.*errors' gs_pixel.log | tail -1)"					\
		|| { echo "FAIL gs_pixel (log $(HDL_OUT)/pixel/gs_pixel.log)"; exit 1; }
    # gs_clut: CLUT load after TEX0, TEX2 and TEXCLUT writes, with some memory latencies
	mkdir -p $(HDL_OUT)/clut
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/clut_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/clut/clut_vectors
	$(HDL_OUT)/clut/clut_vectors $(HDL_OUT)/clut/clut_vectors.txt $(CLUT_WRITES) > $(HDL_OUT)/clut/clut_vectors.log
	cd $(HDL_OUT)/clut && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_addr.vhd $(CURDIR)/$(HDL_DIR)/gs_clut.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_clut_tb.vhd
	cd $(HDL_OUT)/clut && $(GHDL) -e $(GHDL_FLAGS) gs_clut_tb
	cd $(HDL_OUT)/clut && for lat in $(CLUT_LATENCIES); do										\
		$(GHDL) -r $(GHDL_FLAGS) gs_clut_tb -gVECTORS=clut_vectors.txt -gMEM_LATENCY=$$lat > gs_clut_lat$$lat.log 2>&1	\
			&& echo "PASS gs_clut memory latency $$lat"									\
			|| { echo "FAIL gs_clut memory latency $$lat (log $(HDL_OUT)/clut/gs_clut_lat$$lat.log)"; exit 1; };	\
	done
    # gs_tex: texture coordinate, wrap modes and texel address, the texels come from the CPU GS (vectors of about 10 MB)
	mkdir -p $(HDL_OUT)/tex
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/tex_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/tex/tex_vectors
	cd $(HDL_OUT)/tex && ./tex_vectors tex_vectors.txt $(TEX_VECTORS) > tex_vectors.log
	cd $(HDL_OUT)/tex && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_addr.vhd $(CURDIR)/$(HDL_DIR)/gs_tex.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_tex_tb.vhd
	cd $(HDL_OUT)/tex && $(GHDL) -e $(GHDL_FLAGS) gs_tex_tb
	cd $(HDL_OUT)/tex && $(GHDL) -r $(GHDL_FLAGS) gs_tex_tb -gVECTORS=tex_vectors.txt > gs_tex.log 2>&1			\
		&& echo "PASS gs_tex: $$(grep -o '[0-9]* vectors, [0-9]* checked.*errors' gs_tex.log | tail -1)"		\
		|| { echo "FAIL gs_tex (log $(HDL_OUT)/tex/gs_tex.log)"; exit 1; }
    # gs_texfn: texel decode, CLUT entry, TEXA and TFX, the expected colours come from the CPU GS (textured 1x1 sprites)
	mkdir -p $(HDL_OUT)/texfn
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/texfn_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/texfn/texfn_vectors
	$(HDL_OUT)/texfn/texfn_vectors $(HDL_OUT)/texfn/texfn_vectors.txt $(TEXFN_VECTORS) > $(HDL_OUT)/texfn/texfn_vectors.log
	cd $(HDL_OUT)/texfn && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_texfn.vhd $(CURDIR)/$(HDL_DIR)/tb/gs_texfn_tb.vhd
	cd $(HDL_OUT)/texfn && $(GHDL) -e $(GHDL_FLAGS) gs_texfn_tb
	cd $(HDL_OUT)/texfn && $(GHDL) -r $(GHDL_FLAGS) gs_texfn_tb -gVECTORS=$(HDL_OUT)/texfn/texfn_vectors.txt > gs_texfn.log 2>&1	\
		&& echo "PASS gs_texfn: $$(grep -o '[0-9]* texels.*errors' gs_texfn.log | tail -1)"					\
		|| { echo "FAIL gs_texfn (log $(HDL_OUT)/texfn/gs_texfn.log)"; exit 1; }
    # gs_texture: gs_tex, gs_clut and gs_texfn in one chain, the expected colours come from the CPU GS
	mkdir -p $(HDL_OUT)/texture
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/texture_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/texture/texture_vectors
	$(HDL_OUT)/texture/texture_vectors $(HDL_OUT)/texture/texture_vectors.txt $(TEXTURE_VECTORS) > $(HDL_OUT)/texture/texture_vectors.log
	cd $(HDL_OUT)/texture && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(TEXTURE_HDL))
	cd $(HDL_OUT)/texture && $(GHDL) -e $(GHDL_FLAGS) gs_texture_tb
	cd $(HDL_OUT)/texture && $(GHDL) -r $(GHDL_FLAGS) gs_texture_tb -gVECTORS=$(HDL_OUT)/texture/texture_vectors.txt > gs_texture.log 2>&1	\
		&& echo "PASS gs_texture: $$(grep -o '[0-9]* samples.*errors' gs_texture.log | tail -1)"				\
		|| { echo "FAIL gs_texture (log $(HDL_OUT)/texture/gs_texture.log)"; exit 1; }
    # gs_texture, bilinear filter (generic LINEAR = true): TEX1 MMAG = 1 in the contexts, the expected colours come from the CPU GS.
    # The nearest vectors must pass with LINEAR = true too (the nearest way does not change).
	$(HDL_OUT)/texture/texture_vectors $(HDL_OUT)/texture/texture_lin_vectors.txt $(TEXTURE_LIN_VECTORS) 20261108 $(TEXTURE_LIN_PCT) > $(HDL_OUT)/texture/texture_lin_vectors.log
	cd $(HDL_OUT)/texture && $(GHDL) -r $(GHDL_FLAGS) gs_texture_tb -gVECTORS=$(HDL_OUT)/texture/texture_lin_vectors.txt -gLINEAR=true > gs_texture_lin.log 2>&1	\
		&& echo "PASS gs_texture bilinear: $$(grep -o '[0-9]* samples.*errors' gs_texture_lin.log | tail -1)"			\
		|| { echo "FAIL gs_texture bilinear (log $(HDL_OUT)/texture/gs_texture_lin.log)"; exit 1; }
	cd $(HDL_OUT)/texture && $(GHDL) -r $(GHDL_FLAGS) gs_texture_tb -gVECTORS=$(HDL_OUT)/texture/texture_vectors.txt -gLINEAR=true > gs_texture_nl.log 2>&1	\
		&& echo "PASS gs_texture nearest vectors with LINEAR = true: $$(grep -o '[0-9]* samples.*errors' gs_texture_nl.log | tail -1)"	\
		|| { echo "FAIL gs_texture nearest vectors with LINEAR = true (log $(HDL_OUT)/texture/gs_texture_nl.log)"; exit 1; }
    # gs_texlin: blend of the 4 texels of the bilinear filter, float steps of the CPU GS (no FMA instruction in the generator)
	mkdir -p $(HDL_OUT)/texlin
	$(RECOMP_CLANG) -std=c++20 -O2 -ffp-contract=off -fno-fast-math $(HDL_DIR)/tb/texlin_vectors.cpp -o $(HDL_OUT)/texlin/texlin_vectors
	objdump -d --no-show-raw-insn $(HDL_OUT)/texlin/texlin_vectors | grep -qE '\b(mulss|mulps)\b'						\
		&& ! objdump -d --no-show-raw-insn $(HDL_OUT)/texlin/texlin_vectors | grep -qE '\bvf(n)?m(add|sub)'				\
		|| { echo "FAIL texlin_vectors: no plain x86 float instructions"; exit 1; }
	$(HDL_OUT)/texlin/texlin_vectors $(HDL_OUT)/texlin/texlin_vectors.txt $(TEXLIN_VECTORS) > $(HDL_OUT)/texlin/texlin_vectors.log
	cd $(HDL_OUT)/texlin && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(TEXLIN_HDL))
	cd $(HDL_OUT)/texlin && $(GHDL) -e $(GHDL_FLAGS) gs_texlin_tb
	cd $(HDL_OUT)/texlin && $(GHDL) -r $(GHDL_FLAGS) gs_texlin_tb -gVECTORS=$(HDL_OUT)/texlin/texlin_vectors.txt > gs_texlin.log 2>&1	\
		&& echo "PASS gs_texlin: $$(grep -o '[0-9]* samples.*errors' gs_texlin.log | tail -1)"						\
		|| { echo "FAIL gs_texlin (log $(HDL_OUT)/texlin/gs_texlin.log)"; exit 1; }
    # gs_texlin_addr: the 4 texel coordinates and the fractions of the bilinear filter, float steps of the CPU GS
	$(RECOMP_CLANG) -std=c++20 -O2 -ffp-contract=off -fno-fast-math $(HDL_DIR)/tb/texlin_addr_vectors.cpp -o $(HDL_OUT)/texlin/texlin_addr_vectors
	$(HDL_OUT)/texlin/texlin_addr_vectors $(HDL_OUT)/texlin/texlin_addr_vectors.txt $(TEXLIN_ADDR_VECTORS) > $(HDL_OUT)/texlin/texlin_addr_vectors.log
	cd $(HDL_OUT)/texlin && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(TEXLIN_ADDR_HDL))
	cd $(HDL_OUT)/texlin && $(GHDL) -e $(GHDL_FLAGS) gs_texlin_addr_tb
	cd $(HDL_OUT)/texlin && $(GHDL) -r $(GHDL_FLAGS) gs_texlin_addr_tb -gVECTORS=$(HDL_OUT)/texlin/texlin_addr_vectors.txt > gs_texlin_addr.log 2>&1	\
		&& echo "PASS gs_texlin_addr: $$(grep -o '[0-9]* samples.*errors' gs_texlin_addr.log | tail -1)"					\
		|| { echo "FAIL gs_texlin_addr (log $(HDL_OUT)/texlin/gs_texlin_addr.log)"; exit 1; }
    # gs_sprite_uv: texture coordinate of each sprite pixel, float steps of the CPU GS in integer logic, through gs_tex
	mkdir -p $(HDL_OUT)/sprite_uv
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/sprite_uv_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/sprite_uv/sprite_uv_vectors
	cd $(HDL_OUT)/sprite_uv && ./sprite_uv_vectors sprite_uv_vectors.txt $(SPRITE_UV_VECTORS) > sprite_uv_vectors.log
	cd $(HDL_OUT)/sprite_uv && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(SPRITE_UV_HDL))
	cd $(HDL_OUT)/sprite_uv && $(GHDL) -e $(GHDL_FLAGS) gs_sprite_uv_tb
	cd $(HDL_OUT)/sprite_uv && $(GHDL) -r $(GHDL_FLAGS) gs_sprite_uv_tb -gVECTORS=$(HDL_OUT)/sprite_uv/sprite_uv_vectors.txt > gs_sprite_uv.log 2>&1	\
		&& echo "PASS gs_sprite_uv: $$(grep -o '[0-9]* sprites, [0-9]* pixels, [0-9]* errors' gs_sprite_uv.log | tail -1)"	\
		|| { echo "FAIL gs_sprite_uv (log $(HDL_OUT)/sprite_uv/gs_sprite_uv.log)"; exit 1; }
	cd $(HDL_OUT)/sprite_uv && $(GHDL) -r $(GHDL_FLAGS) gs_sprite_uv_tb -gVECTORS=$(HDL_OUT)/sprite_uv/sprite_uv_vectors.txt -gFAST=true	\
		> gs_sprite_uv_fast.log 2>&1										\
		&& echo "PASS gs_sprite_uv FAST: $$(grep -o '[0-9]* sprites, [0-9]* pixels, [0-9]* errors' gs_sprite_uv_fast.log | tail -1)"	\
		|| { echo "FAIL gs_sprite_uv FAST (log $(HDL_OUT)/sprite_uv/gs_sprite_uv_fast.log)"; exit 1; }
    # gs_tri_stq: texture coordinate S, T, Q or U, V of a triangle pixel, float steps of the CPU GS (model with -ffp-contract=off)
	mkdir -p $(HDL_OUT)/tri_stq
	$(RECOMP_CLANG) -std=c++20 -O2 -ffp-contract=off $(HDL_DIR)/tb/tri_stq_vectors.cpp -o $(HDL_OUT)/tri_stq/tri_stq_vectors
	cd $(HDL_OUT)/tri_stq && ./tri_stq_vectors tri_stq_vectors.txt 600 1 > tri_stq_vectors.log
	cd $(HDL_OUT)/tri_stq && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(STQ_HDL))
	cd $(HDL_OUT)/tri_stq && $(GHDL) -e $(GHDL_FLAGS) gs_tri_stq_tb
	cd $(HDL_OUT)/tri_stq && $(GHDL) -r $(GHDL_FLAGS) gs_tri_stq_tb -gVECTORS=$(HDL_OUT)/tri_stq/tri_stq_vectors.txt > gs_tri_stq.log 2>&1	\
		&& echo "PASS gs_tri_stq: $$(grep -o '[0-9]* triangles, [0-9]* pixels, [0-9]* errors' gs_tri_stq.log | tail -1)"	\
		|| { echo "FAIL gs_tri_stq (log $(HDL_OUT)/tri_stq/gs_tri_stq.log)"; exit 1; }
	cd $(HDL_OUT)/tri_stq && $(GHDL) -r $(GHDL_FLAGS) gs_tri_stq_tb -gVECTORS=$(HDL_OUT)/tri_stq/tri_stq_vectors.txt -gFAST=true -gLAT=79	\
		> gs_tri_stq_fast.log 2>&1										\
		&& echo "PASS gs_tri_stq FAST (latency 79): $$(grep -o '[0-9]* triangles, [0-9]* pixels, [0-9]* errors' gs_tri_stq_fast.log | tail -1)"	\
		|| { echo "FAIL gs_tri_stq FAST (log $(HDL_OUT)/tri_stq/gs_tri_stq_fast.log)"; exit 1; }
	cd $(HDL_OUT)/tri_stq && ./tri_stq_vectors tri_stq_big_vectors.txt $(TRI_STQ_BIG_VECTORS) 1 1 > tri_stq_big_vectors.log
	cd $(HDL_OUT)/tri_stq && cat tri_stq_vectors.txt tri_stq_big_vectors.txt > tri_stq_mut_vectors.txt
	cd $(HDL_OUT)/tri_stq && $(GHDL) -r $(GHDL_FLAGS) gs_tri_stq_tb -gVECTORS=$(HDL_OUT)/tri_stq/tri_stq_big_vectors.txt > gs_tri_stq_big.log 2>&1	\
		&& echo "PASS gs_tri_stq big boxes: $$(grep -o '[0-9]* triangles, [0-9]* pixels, [0-9]* errors' gs_tri_stq_big.log | tail -1)"	\
		|| { echo "FAIL gs_tri_stq big boxes (log $(HDL_OUT)/tri_stq/gs_tri_stq_big.log)"; exit 1; }
    # fp32: float units (add, sub, mul, div, from int, to int) bit for bit against the x86 SSE instructions
	mkdir -p $(HDL_OUT)/fp32
	$(RECOMP_CLANG) -std=c++20 -O2 -ffp-contract=off -fno-fast-math $(HDL_DIR)/tb/fp32_vectors.cpp -o $(HDL_OUT)/fp32/fp32_vectors
	objdump -d --no-show-raw-insn $(HDL_OUT)/fp32/fp32_vectors | grep -qE '\b(addss|mulss|divss|cvttss2si)\b'			\
		|| { echo "FAIL fp32_vectors: no plain x86 float instructions"; exit 1; }
	$(HDL_OUT)/fp32/fp32_vectors $(HDL_OUT)/fp32/fp32_vectors.txt $(FP32_VECTORS) > $(HDL_OUT)/fp32/fp32_vectors.log
	cd $(HDL_OUT)/fp32 && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(FP32_HDL))
	cd $(HDL_OUT)/fp32 && $(GHDL) -e $(GHDL_FLAGS) fp32_tb
	cd $(HDL_OUT)/fp32 && $(GHDL) -r $(GHDL_FLAGS) fp32_tb -gVECTORS=$(HDL_OUT)/fp32/fp32_vectors.txt > fp32_tb.log 2>&1	\
		&& grep -q "PASS fp32_tb" fp32_tb.log && echo "PASS fp32: $$(grep -c . fp32_vectors.txt) vectors, 0 differences"	\
		|| { echo "FAIL fp32 (log $(HDL_OUT)/fp32/fp32_tb.log)"; exit 1; }
    # gs_xfer: random transfers host to local (all formats) through the CPU GS, without and with gaps in the data
	mkdir -p $(HDL_OUT)/xfer
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/xfer_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/xfer/xfer_vectors
	$(HDL_OUT)/xfer/xfer_vectors $(HDL_OUT)/xfer/xfer_vectors.txt $(XFER_GROUPS)
	cd $(HDL_OUT)/xfer && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_addr.vhd $(CURDIR)/$(HDL_DIR)/gs_xfer.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_xfer_tb.vhd
	cd $(HDL_OUT)/xfer && $(GHDL) -e $(GHDL_FLAGS) gs_xfer_tb
	cd $(HDL_OUT)/xfer && for g in false true; do for gap in 0 20; do								\
		$(GHDL) -r $(GHDL_FLAGS) gs_xfer_tb -gVECTORS=xfer_vectors.txt -gGAP=$$gap -gGROUP4=$$g > gs_xfer_$$g$$gap.log 2>&1	\
			&& echo "PASS gs_xfer GROUP4 $$g GAP $$gap: $$(grep -o '[0-9]* groups.*errors' gs_xfer_$$g$$gap.log | tail -1)"	\
			|| { echo "FAIL gs_xfer GROUP4 $$g GAP $$gap (log $(HDL_OUT)/xfer/gs_xfer_$$g$$gap.log)"; exit 1; };	\
	done; done
    # gs_xcopy: copy local to local and readback local to host through the CPU GS, without and with gaps on the ports
	mkdir -p $(HDL_OUT)/xcopy
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/xcopy_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/xcopy/xcopy_vectors
	$(HDL_OUT)/xcopy/xcopy_vectors $(HDL_OUT)/xcopy/xcopy_vectors.txt $(XCOPY_GROUPS) > $(HDL_OUT)/xcopy/xcopy_vectors.log
	cd $(HDL_OUT)/xcopy && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_addr.vhd $(CURDIR)/$(HDL_DIR)/gs_xcopy.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_xcopy_tb.vhd
	cd $(HDL_OUT)/xcopy && $(GHDL) -e $(GHDL_FLAGS) gs_xcopy_tb
	cd $(HDL_OUT)/xcopy && for gap in 0 20; do											\
		$(GHDL) -r $(GHDL_FLAGS) gs_xcopy_tb -gVECTORS=xcopy_vectors.txt -gGAP=$$gap > gs_xcopy_gap$$gap.log 2>&1	\
			&& echo "PASS gs_xcopy GAP $$gap: $$(grep -o '[0-9]* transfers.*errors' gs_xcopy_gap$$gap.log | tail -1)"	\
			|| { echo "FAIL gs_xcopy GAP $$gap (log $(HDL_OUT)/xcopy/gs_xcopy_gap$$gap.log)"; exit 1; };	\
	done
    # gs_mem: GS memory in DDR over AXI4 with a cache, random and GS access patterns against a reference array
	mkdir -p $(HDL_OUT)/mem
	cd $(HDL_OUT)/mem && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(MEM_HDL))
	cd $(HDL_OUT)/mem && $(GHDL) -e $(GHDL_FLAGS) gs_mem_tb
	cd $(HDL_OUT)/mem && for c in "1 12 30 6 100 false 32" "2 0 0 6 30 false 32" "3 40 60 4 30 false 32"		\
			"4 12 30 6 30 true 32" "5 0 0 4 30 true 0"; do set -- $$c;							\
		$(GHDL) -r $(GHDL_FLAGS) gs_mem_tb -gSEED=$$1 -gMAX_LAT=$$2 -gGAP_PCT=$$3 -gSET_BITS=$$4 -gSCALE=$$5	\
			-gW_BEFORE_AW=$$6 -gW_DELAY=$$7								\
			> gs_mem_seed$$1.log 2>&1 && echo "PASS gs_mem seed $$1 (latency up to $$2, gaps $$3 %, $$4 set bits, W before AW $$6)"	\
			|| { echo "FAIL gs_mem seed $$1 (log $(HDL_OUT)/mem/gs_mem_seed$$1.log)"; exit 1; };			\
	done
    # gs_pcache: GS memory on chip (page cache of URAM and BRAM, DDR behind it), 8 configurations against a
    # reference array: sizes, banks, read registers, slave timing. Configuration 6 has the full size (384 + 64 frames).
    # Configurations 7 and 8 have the line lane (LINE, test T12).
	mkdir -p $(HDL_OUT)/pcache
	cd $(HDL_OUT)/pcache && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(PCACHE_HDL))
	cd $(HDL_OUT)/pcache && $(GHDL) -e $(GHDL_FLAGS) gs_pcache_tb
	@cd $(HDL_OUT)/pcache && n=0; for c in ""									\
		"-gSEED=2 -gMAX_LAT=0 -gGAP_PCT=0 -gNB=4 -gRD_PIPE=0"							\
		"-gSEED=3 -gMAX_LAT=40 -gGAP_PCT=60 -gNB=8 -gRD_PIPE=2 -gNU=6 -gNBR=0 -gNP_HOT=20"			\
		"-gSEED=4 -gW_BEFORE_AW=true -gW_DELAY=0 -gNB=16 -gRD_PIPE=3 -gNU=0 -gNBR=3"				\
		"-gSEED=6 -gNU=2 -gNBR=0 -gNB=2 -gRD_PIPE=4 -gNP_HOT=5 -gMAX_LAT=24 -gGAP_PCT=50"			\
		"-gSEED=5 -gNU=384 -gNBR=64 -gNB=4 -gRD_PIPE=1 -gNP_HOT=512 -gSCALE=200"				\
		"-gSEED=7 -gNB=4 -gLINE=true" "-gSEED=9 -gNB=4 -gLINE=true -gRD_PIPE=2 -gNU=6 -gNBR=0"; do		\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_pcache_tb $$c > gs_pcache_cfg$$n.log 2>&1			\
			&& echo "PASS gs_pcache cfg $$n: $$(grep -o 'T9: .*clocks' gs_pcache_cfg$$n.log | tail -1)"	\
			|| { echo "FAIL gs_pcache cfg $$n (log $(HDL_OUT)/pcache/gs_pcache_cfg$$n.log)"; exit 1; };	\
	done
    # gs_texc: texture cache with a quad port, 23 configurations against a memory model (latency, ready, i_go, writes,
    # sets, WUPD: write update with random nibble masks, FW = 4 or 16: a fill response of 4 or 16 words, PREF: prefetch, PUPD: a write update waits for the write port, WR_RUN: runs of writes into one line)
	mkdir -p $(HDL_OUT)/texc
	cd $(HDL_OUT)/texc && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(TEXC_HDL))
	cd $(HDL_OUT)/texc && $(GHDL) -e $(GHDL_FLAGS) gs_texc_tb
	@cd $(HDL_OUT)/texc && n=0; for c in "" "-gSET_BITS=2 -gSEED=2 -gMAX_LAT=0"					\
		"-gSEED=3 -gMIN_LAT=3 -gMAX_LAT=20 -gRDY_PCT=40 -gGO_PCT=50"						\
		"-gSEED=4 -gSET_BITS=7 -gRDY_PCT=100 -gIN_PCT=100 -gGO_PCT=100 -gWR_PCT=30"					\
		"-gWUPD=true -gNM_PCT=50 -gSEED=5" "-gWUPD=true -gNM_PCT=50 -gSET_BITS=2 -gSEED=6 -gMAX_LAT=0 -gWR_PCT=40"	\
		"-gWUPD=true -gNM_PCT=30 -gSEED=7 -gMIN_LAT=3 -gMAX_LAT=20 -gRDY_PCT=40 -gGO_PCT=50"			\
		"-gWUPD=true -gNM_PCT=50 -gSEED=8 -gSET_BITS=7 -gRDY_PCT=100 -gIN_PCT=100 -gGO_PCT=100 -gWR_PCT=30"	\
		"-gFW=16 -gWUPD=true -gNM_PCT=50 -gSEED=5" "-gFW=16 -gSEED=3 -gMIN_LAT=3 -gMAX_LAT=20 -gRDY_PCT=40 -gGO_PCT=50"	\
		"-gWR2=true -gFW=16 -gWUPD=true -gNM_PCT=50 -gSEED=11"								\
		"-gWR2=true -gSEED=12 -gMIN_LAT=3 -gMAX_LAT=20 -gRDY_PCT=40 -gGO_PCT=50"					\
		"-gWR2=true -gWUPD=true -gNM_PCT=50 -gSET_BITS=2 -gSEED=13 -gMAX_LAT=0 -gWR_PCT=40"				\
		"-gPREF=true -gFW=16 -gWR2=true -gWUPD=true -gNM_PCT=50 -gSEED=22 -gWR_PCT=40 -gIN_PCT=100"			\
		"-gPREF=true -gSET_BITS=2 -gSEED=21 -gMIN_LAT=3 -gMAX_LAT=20 -gIN_PCT=100 -gGO_PCT=100 -gRDY_PCT=100"	\
		"-gFW=4 -gSEED=31 -gMAX_LAT=0 -gWR_PCT=40" "-gFW=4 -gWR2=true -gSEED=33 -gMIN_LAT=3 -gMAX_LAT=20 -gRDY_PCT=40 -gGO_PCT=50"	\
		"-gFW=4 -gPREF=true -gSEED=34 -gMIN_LAT=8 -gMAX_LAT=12 -gIN_PCT=100 -gGO_PCT=100 -gRDY_PCT=100"			\
		"-gPUPD=true -gFW=16 -gWUPD=true -gNM_PCT=50 -gSEED=41 -gWR_PCT=40 -gIN_PCT=100"					\
		"-gPUPD=true -gWUPD=true -gNM_PCT=30 -gSEED=42 -gMIN_LAT=3 -gMAX_LAT=20 -gRDY_PCT=40 -gGO_PCT=50 -gWR_PCT=40"	\
		"-gPUPD=true -gWR2=true -gWUPD=true -gSET_BITS=2 -gSEED=43 -gMAX_LAT=0 -gWR_PCT=40"				\
		"-gPUPD=true -gPREF=true -gFW=16 -gWR2=true -gWUPD=true -gNM_PCT=50 -gSEED=44 -gWR_PCT=40 -gIN_PCT=100"	\
		"-gPUPD=true -gWUPD=true -gFW=16 -gSET_BITS=2 -gSEED=45 -gWR_PCT=30 -gWR_RUN=16 -gIN_PCT=100 -gGO_PCT=100 -gRDY_PCT=100"; do	\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_texc_tb $$c > gs_texc_cfg$$n.log 2>&1				\
			&& echo "PASS gs_texc cfg $$n: $$(grep -o 'quads.*fills' gs_texc_cfg$$n.log | tail -1)"	\
			|| { echo "FAIL gs_texc cfg $$n (log $(HDL_OUT)/texc/gs_texc_cfg$$n.log)"; exit 1; };		\
	done
    # gs_quad_path: 4 pixel lanes on a banked store, 22 configurations against an own memory model
    # (banks, rotation, formats, FBMSK, mixed widths, quad scoreboard, PAGED: page table and DDR model
    # with few frames, prefetch hints, TEX: gs_quad_tex in front, CPORT: client port). Five negative controls follow.
	mkdir -p $(HDL_OUT)/quad
	cd $(HDL_OUT)/quad && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(QUAD_HDL))
	cd $(HDL_OUT)/quad && $(GHDL) -e $(GHDL_FLAGS) gs_quad_path_tb
	@cd $(HDL_OUT)/quad && n=0; for c in ""									\
		"-gNB=8 -gFPSM=2 -gZPSM=2 -gFBMSK=16254983 -gSEED=2"							\
		"-gNB=8 -gFPSM=10 -gZPSM=10 -gZTE=false -gSEED=3"							\
		"-gNB=8 -gFPSM=1 -gZPSM=1 -gFBMSK=2130771727 -gABE=false -gRD_PIPE=2 -gSEED=4"				\
		"-gNB=8 -gFPSM=0 -gZPSM=2 -gZBPAGE=6 -gSEED=5"								\
		"-gNB=4 -gFPSM=2 -gZPSM=0 -gZBPAGE=5 -gSEED=6"								\
		"-gNB=4 -gZBPAGE=6 -gRD_PIPE=0 -gSEED=7"								\
		"-gNB=8 -gROTATE=false -gFPSM=10 -gZPSM=1 -gSEED=8"							\
		"-gNOWAIT=true -gW=8 -gH=2 -gNPRIM=200 -gFPSM=2 -gZPSM=2 -gSEED=9"					\
		"-gNOWAIT=true -gW=8 -gH=4 -gNPRIM=100 -gZBPAGE=4 -gRD_PIPE=2 -gSEED=10"					\
		"-gPAGED=true -gLFRAMES=4 -gSEED=11"									\
		"-gPAGED=true -gLFRAMES=3 -gFPSM=0 -gZPSM=10 -gZBPAGE=6 -gNPRIM=2 -gSEED=12"				\
		"-gPAGED=true -gLFRAMES=4 -gNOWAIT=true -gRD_PIPE=2 -gAXI_LAT=40 -gAXI_GAP=60 -gSEED=13"			\
		"-gPAGED=true -gLFRAMES=8 -gH=96 -gZBPAGE=9 -gPF_DY=30 -gSEED=14"						\
		"-gPAGED=true -gLFRAMES=6 -gFPSM=2 -gZPSM=2 -gH=128 -gZBPAGE=9 -gPF_DY=32 -gNOWAIT=true -gRD_PIPE=2	\
		  -gAXI_LAT=40 -gAXI_GAP=60 -gSEED=15"										\
		"-gTEX=true -gSEED=16"												\
		"-gTEX=true -gTPSM=2 -gFPSM=2 -gZPSM=2 -gBILIN=false -gTFX=1 -gTCC=false -gTFW=16 -gSEED=17"			\
		"-gTEX=true -gPAGED=true -gLFRAMES=6 -gNB=4 -gRD_PIPE=2 -gTFX=2 -gTFW=1 -gSEED=18"				\
		"-gTEX=true -gTWIDE=false -gNOWAIT=true -gW=8 -gH=4 -gNPRIM=100 -gTFX=3 -gTFW=8 -gSEED=19"			\
		"-gCPORT=true -gNB=8 -gRD_PIPE=2 -gFPSM=2 -gZPSM=2 -gSEED=22"							\
		"-gCPORT=true -gPAGED=true -gLFRAMES=6 -gLFRAMES_B=2 -gRD_PIPE=2 -gAXI_LAT=40 -gAXI_GAP=60 -gSEED=25"		\
		"-gCPORT=true -gNOWAIT=true -gW=8 -gH=2 -gNPRIM=200 -gSEED=27"; do						\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_quad_path_tb $$c > gs_quad_cfg$$n.log 2>&1			\
			&& echo "PASS gs_quad_path cfg $$n: $$(grep -o 'total quads.*' gs_quad_cfg$$n.log | tail -1)"	\
			|| { echo "FAIL gs_quad_path cfg $$n (log $(HDL_OUT)/quad/gs_quad_cfg$$n.log)"; exit 1; };	\
	done
	@cd $(HDL_OUT)/quad && if $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_quad_path_tb -gNEG=true -gFPSM=2 -gZPSM=2 > gs_quad_neg.log 2>&1;	\
		then echo "FAIL gs_quad_path negative control passed (log $(HDL_OUT)/quad/gs_quad_neg.log)"; exit 1;	\
		else echo "PASS gs_quad_path negative control fails as required"; fi
	@cd $(HDL_OUT)/quad && if $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_quad_path_tb -gNOWAIT=true -gW=8 -gH=2 -gNPRIM=200 -gSB=false	\
		> gs_quad_nosb.log 2>&1; then echo "FAIL gs_quad_path without scoreboard passed (test too weak)"; exit 1;	\
		else echo "PASS gs_quad_path without scoreboard fails as required"; fi
	@cd $(HDL_OUT)/quad && if $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_quad_path_tb -gPAGED=true -gLFRAMES=4 -gNEG=true	\
		> gs_quad_pgneg.log 2>&1; then echo "FAIL gs_quad_path PAGED negative control passed"; exit 1;	\
		else echo "PASS gs_quad_path PAGED negative control fails as required"; fi
	@cd $(HDL_OUT)/quad && if $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_quad_path_tb -gTEX=true -gTNEG=true	\
		> gs_quad_texneg.log 2>&1; then echo "FAIL gs_quad_path texture negative control passed"; exit 1;	\
		else echo "PASS gs_quad_path texture negative control fails as required"; fi
	@cd $(HDL_OUT)/quad && if $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_quad_path_tb -gCPORT=true -gCNEG=true -gNPRIM=10	\
		> gs_quad_cneg.log 2>&1; then echo "FAIL gs_quad_path client port negative control passed"; exit 1;	\
		else echo "PASS gs_quad_path client port negative control fails as required"; fi
    # vu_fmac: upper float unit of the VUs (4 lanes), vectors from the rules of the runtime (vuops and ps2::fp)
	mkdir -p $(HDL_OUT)/vu_fmac
	$(RECOMP_CLANG) -std=c++20 -O2 -msse4.1 -I$(RECOMP_SRC)/runtime/include -I$(RECOMP_SRC)/runtime/src		\
		$(VU_DIR)/tb/vu_fmac_vectors.cpp -o $(HDL_OUT)/vu_fmac/vu_fmac_vectors
	cd $(HDL_OUT)/vu_fmac && ./vu_fmac_vectors vu_fmac_vectors.txt $(VU_FMAC_VECTORS)
	cd $(HDL_OUT)/vu_fmac && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(VU_FMAC_HDL))
	cd $(HDL_OUT)/vu_fmac && $(GHDL) -e $(GHDL_FLAGS) vu_fmac_tb
	@cd $(HDL_OUT)/vu_fmac && n=0; for c in "" "-gEXACT=true" "-gFAST=true -gGAP_PCT=0" "-gLEAN=true" "-gLEAN=true -gLAT4=true" "-gLEAN=true -gLAT4=true -gGAP_PCT=0"	\
		"-gLEAN=true -gEMAC=true" "-gLEAN=true -gLAT4=true -gEMAC=true -gGAP_PCT=0"; do						\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) vu_fmac_tb -gVECTORS=vu_fmac_vectors.txt $$c > vu_fmac_cfg$$n.log 2>&1	\
			&& echo "PASS vu_fmac cfg $$n ($$c): $$(grep -o '[0-9]* operations, .*[0-9]* errors' vu_fmac_cfg$$n.log)"	\
			|| { echo "FAIL vu_fmac cfg $$n (log $(HDL_OUT)/vu_fmac/vu_fmac_cfg$$n.log)"; exit 1; };		\
	done
	@cd $(HDL_OUT)/vu_fmac && if $(GHDL) -r $(GHDL_FLAGS) vu_fmac_tb -gVECTORS=vu_fmac_vectors.txt -gEXACT=true -gNEG=true	\
		> vu_fmac_neg.log 2>&1; then echo "FAIL vu_fmac negative control passed"; exit 1;				\
		else echo "PASS vu_fmac negative control fails as required"; fi
	@cd $(HDL_OUT)/vu_fmac && if $(GHDL) -r $(GHDL_FLAGS) vu_fmac_tb -gVECTORS=vu_fmac_vectors.txt -gLEAN=true -gLAT4=true	\
		-gEMAC=true -gENEG=true > vu_fmac_eneg.log 2>&1; then echo "FAIL vu_fmac early MAC negative control passed"; exit 1;	\
		else echo "PASS vu_fmac early MAC negative control fails as required"; fi
    # gs_texq: texel words of 4 pixel lanes (4 gs_texc, shared line buffer gs_texl2) against a memory model with writes.
    # Configurations 7 to 9: lane input FIFOs (LANE_Q), the line-wide memory port (WIDE), L1 fills of FW words
	mkdir -p $(HDL_OUT)/texq
	cd $(HDL_OUT)/texq && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(TEXQ_HDL))
	cd $(HDL_OUT)/texq && $(GHDL) -e $(GHDL_FLAGS) gs_texq_tb
	@cd $(HDL_OUT)/texq && n=0; for c in "" "-gRDY_PCT=30 -gMIN_LAT=10 -gMAX_LAT=40 -gSEED=2"				\
		"-gJUMP_PCT=30 -gSTEP_Q=40 -gSEED=4" "-gSET_BITS=2 -gNSLOT=5 -gSEED=5" "-gGRP=200 -gNWR=500 -gSEED=6"	\
		"-gTW=32 -gTH=32 -gOUT_PCT=100 -gRDY_PCT=100 -gMIN_LAT=4 -gMAX_LAT=4 -gJUMP_PCT=0 -gGRP=100000"		\
		"-gLANE_Q=4 -gFW=4 -gSEED=7" "-gLANE_Q=8 -gWIDE=true -gFW=16 -gRDY_PCT=30 -gMIN_LAT=10 -gMAX_LAT=40 -gSEED=8"	\
		"-gLANE_Q=2 -gWIDE=true -gFW=2 -gGRP=200 -gNWR=500 -gJUMP_PCT=30 -gSTEP_Q=40 -gSEED=9"; do			\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_texq_tb -gNQ=$(TEXQ_QUADS) $$c > gs_texq_cfg$$n.log 2>&1	\
			&& echo "PASS gs_texq cfg $$n: $$(grep -o '[0-9]* quads, [0-9]* clocks' gs_texq_cfg$$n.log)"	\
			|| { echo "FAIL gs_texq cfg $$n (log $(HDL_OUT)/texq/gs_texq_cfg$$n.log)"; exit 1; };		\
	done
	@cd $(HDL_OUT)/texq && if $(GHDL) -r $(GHDL_FLAGS) gs_texq_tb -gNQ=$(TEXQ_QUADS) -gNEG=true > gs_texq_neg.log 2>&1;	\
		then echo "FAIL gs_texq negative control passed"; exit 1;						\
		else echo "PASS gs_texq negative control fails as required"; fi
    # vu_upper: decode, register file and issue of the upper instructions, programs from the runtime rules
	mkdir -p $(HDL_OUT)/vu_upper
	$(RECOMP_CLANG) -std=c++20 -O2 -msse4.1 -I$(RECOMP_SRC)/runtime/include -I$(RECOMP_SRC)/runtime/src		\
		$(VU_DIR)/tb/vu_upper_vectors.cpp -o $(HDL_OUT)/vu_upper/vu_upper_vectors
	cd $(HDL_OUT)/vu_upper && ./vu_upper_vectors host.txt host $(VU_UPPER_WORDS) 1 && ./vu_upper_vectors exact.txt exact $(VU_UPPER_WORDS) 2
	cd $(HDL_OUT)/vu_upper && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(VU_UPPER_HDL))
	cd $(HDL_OUT)/vu_upper && $(GHDL) -e $(GHDL_FLAGS) vu_upper_tb
	@cd $(HDL_OUT)/vu_upper && n=0; for c in "-gVECTORS=host.txt" "-gVECTORS=exact.txt -gEXACT=true"			\
		"-gVECTORS=host.txt -gFAST=true -gGAP_PCT=0" "-gVECTORS=host.txt -gLEAN=true" "-gVECTORS=host.txt -gLEAN=true -gLAT4=true"	\
		"-gVECTORS=host.txt -gLEAN=true -gLAT4=true -gGAP_PCT=0"; do				\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) vu_upper_tb $$c > vu_upper_cfg$$n.log 2>&1				\
			&& echo "PASS vu_upper cfg $$n ($$c): $$(grep -o '[0-9]* results in [0-9]* clocks' vu_upper_cfg$$n.log)"	\
			|| { echo "FAIL vu_upper cfg $$n (log $(HDL_OUT)/vu_upper/vu_upper_cfg$$n.log)"; exit 1; };		\
	done
	@cd $(HDL_OUT)/vu_upper && if $(GHDL) -r $(GHDL_FLAGS) vu_upper_tb -gVECTORS=host.txt -gNEG=true > vu_upper_neg.log 2>&1;	\
		then echo "FAIL vu_upper negative control passed"; exit 1;						\
		else echo "PASS vu_upper negative control fails as required"; fi
    # vu_efu: elementary function unit of VU1 (P), vectors from vuops::efu_value
	mkdir -p $(HDL_OUT)/vu_efu
	$(RECOMP_CLANG) -std=c++20 -O2 -msse4.1 -I$(RECOMP_SRC)/runtime/include -I$(RECOMP_SRC)/runtime/src		\
		$(VU_DIR)/tb/vu_efu_vectors.cpp -o $(HDL_OUT)/vu_efu/vu_efu_vectors
	cd $(HDL_OUT)/vu_efu && ./vu_efu_vectors efu1.txt $(VU_EFU_WORDS) 1 && ./vu_efu_vectors efu2.txt $(VU_EFU_WORDS) 2
	cd $(HDL_OUT)/vu_efu && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(VU_EFU_HDL))
	cd $(HDL_OUT)/vu_efu && $(GHDL) -e $(GHDL_FLAGS) vu_efu_tb
	@cd $(HDL_OUT)/vu_efu && n=0; for c in "-gVECTORS=efu1.txt" "-gVECTORS=efu2.txt -gGAP=0" "-gVECTORS=efu1.txt -gITER=3"		\
		"-gVECTORS=efu2.txt -gGAP=0 -gITER=3"; do			\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) vu_efu_tb $$c > vu_efu_cfg$$n.log 2>&1					\
			&& echo "PASS vu_efu cfg $$n ($$c): $$(grep -o '[0-9]* words, [0-9]* errors' vu_efu_cfg$$n.log)"	\
			|| { echo "FAIL vu_efu cfg $$n (log $(HDL_OUT)/vu_efu/vu_efu_cfg$$n.log)"; exit 1; };			\
	done
	@cd $(HDL_OUT)/vu_efu && if $(GHDL) -r $(GHDL_FLAGS) vu_efu_tb -gVECTORS=efu1.txt -gNEG=true > vu_efu_neg.log 2>&1;	\
		then echo "FAIL vu_efu negative control passed"; exit 1;						\
		else echo "PASS vu_efu negative control fails as required"; fi
    # vu1_core: upper, lower, flag and XGKICK unit with the micro and data memory, random programs through run_reference
	mkdir -p $(HDL_OUT)/vu1
	$(RECOMP_CLANG) -std=c++20 -O2 -msse4.1 -I$(RECOMP_SRC)/runtime/include -I$(RECOMP_SRC)/runtime/src		\
		$(VU_DIR)/tb/vu1_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread	\
		-Wl,--wrap=_ZN3ps23gif8transferEiPKhj -o $(HDL_OUT)/vu1/vu1_vectors
	cd $(HDL_OUT)/vu1 && ./vu1_vectors seed1.txt $(VU1_PROGRAMS) 1 && ./vu1_vectors seed2.txt $(VU1_PROGRAMS) 2
	cd $(HDL_OUT)/vu1 && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(VU1_HDL))
	cd $(HDL_OUT)/vu1 && $(GHDL) -e $(GHDL_FLAGS) vu1_core_tb
	@cd $(HDL_OUT)/vu1 && n=0; for c in "-gVECTORS=seed1.txt" "-gVECTORS=seed2.txt" "-gVECTORS=seed1.txt -gRDY_PCT=100" "-gVECTORS=seed2.txt -gQFAST=true"	\
		"-gVECTORS=seed1.txt -gFLFAST=true" "-gVECTORS=seed2.txt -gFLFAST=true -gQFAST=true -gRDY_PCT=100"	\
		"-gVECTORS=seed1.txt -gFLFAST=true -gEITER=3 -gLDFAST=true -gLHAZ=true"						\
		"-gVECTORS=seed2.txt -gEITER=3 -gLDFAST=true -gLHAZ=true -gRDY_PCT=100"						\
		"-gVECTORS=seed1.txt -gFLFAST=true -gFLNEXT=true -gEITER=3 -gLDFAST=true -gLHAZ=true"				\
		"-gVECTORS=seed2.txt -gFLFAST=true -gFLNEXT=true -gQFAST=true -gRDY_PCT=100"						\
		"-gVECTORS=seed1.txt -gFLFAST=true -gFLNEXT=true -gEITER=3 -gLDFAST=true -gLHAZ=true -gHZLOC=true"		\
		"-gVECTORS=seed2.txt -gFLFAST=true -gFLNEXT=true -gQFAST=true -gEITER=3 -gLDFAST=true -gLHAZ=true -gHZLOC=true -gRDY_PCT=100"; do					\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) vu1_core_tb $$c > vu1_cfg$$n.log 2>&1					\
			&& echo "PASS vu1_core cfg $$n ($$c): $$(grep -o '[0-9]* programs, [0-9]* pairs in [0-9]* clocks ([0-9]* to the ends of the programs), [0-9]* XGKICK packets' vu1_cfg$$n.log)"	\
			|| { echo "FAIL vu1_core cfg $$n (log $(HDL_OUT)/vu1/vu1_cfg$$n.log)"; exit 1; };			\
	done
	@cd $(HDL_OUT)/vu1 && head -n $$(grep -n '^E' seed1.txt | sed -n 5p | cut -d: -f1) seed1.txt > neg.txt &&		\
		if $(GHDL) -r $(GHDL_FLAGS) vu1_core_tb -gVECTORS=neg.txt -gNEG=true > vu1_neg.log 2>&1;			\
		then echo "FAIL vu1_core negative control passed"; exit 1;						\
		else echo "PASS vu1_core negative control fails as required"; fi
    # vu1_dual: two vu1_core units, the next program starts while the program before runs (K201). Chains of random
    # programs (vu1_vectors CHAIN): one after the other, parallel, with stops of the output and a lane table of 2 entries
	mkdir -p $(HDL_OUT)/vu1_dual
	cd $(HDL_OUT)/vu1_dual && ../vu1/vu1_vectors chain1.txt $(VU1_DUAL_RUNS) 1 12 && ../vu1/vu1_vectors chain2.txt $(VU1_DUAL_RUNS) 2 7
	cd $(HDL_OUT)/vu1_dual && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(VU1_DUAL_HDL))
	cd $(HDL_OUT)/vu1_dual && $(GHDL) -e $(GHDL_FLAGS) vu1_dual_tb
	@cd $(HDL_OUT)/vu1_dual && n=0; for c in "-gVECTORS=chain1.txt -gSERIAL=true" "-gVECTORS=chain1.txt" "-gVECTORS=chain2.txt"	\
		"-gVECTORS=chain2.txt -gRDY_PCT=40 -gPRED=2" "-gVECTORS=../vu1/seed1.txt"; do					\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) vu1_dual_tb $$c > vu1_dual_cfg$$n.log 2>&1				\
			&& echo "PASS vu1_dual cfg $$n ($$c): $$(grep -o '[0-9]* programs in [0-9]* clocks.*rollbacks [0-9]*' vu1_dual_cfg$$n.log)"	\
			|| { echo "FAIL vu1_dual cfg $$n (log $(HDL_OUT)/vu1_dual/vu1_dual_cfg$$n.log)"; exit 1; };		\
	done
	@cd $(HDL_OUT)/vu1_dual && if $(GHDL) -r $(GHDL_FLAGS) vu1_dual_tb -gVECTORS=chain1.txt -gNEG=true > vu1_dual_neg.log 2>&1;	\
		then echo "FAIL vu1_dual negative control passed"; exit 1;						\
		else echo "PASS vu1_dual negative control fails as required"; fi
    # vu1_port: VU1 commands of the GIF ring (CODE, DATA, RUN) through vu1_core, PATH1 packets back, related clocks
    # (vclk = clk / 2) and clocks that are not related (vclk 150 MHz and 250 MHz, clk 200 MHz), DATA while a program runs (DOVL, K194),
    # pass buffer (PB_LOG2, K292)
	mkdir -p $(HDL_OUT)/vu1_port
	cd $(HDL_OUT)/vu1_port && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(VU1_PORT_HDL))
	cd $(HDL_OUT)/vu1_port && $(GHDL) -e $(GHDL_FLAGS) vu1_port_tb
	@cd $(HDL_OUT)/vu1_port && n=0; for c in "" "-gVLD_PCT=100 -gRDY_PCT=100" "-gVLD_PCT=30 -gRDY_PCT=100 -gSEED=2"		\
		"-gVLD_PCT=100 -gRDY_PCT=20 -gSEED=3" "-gVPER_PS=6667" "-gVPER_PS=6667 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=4"	\
		"-gVPER_PS=4000 -gVLD_PCT=30 -gSEED=5" "-gDOVL=true" "-gDOVL=true -gVLD_PCT=100 -gRDY_PCT=100 -gSEED=6"		\
		"-gDOVL=true -gVPER_PS=6667 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=7" "-gDOVL=true -gVFAST=3"	\
		"-gDOVL=true -gVFAST=3 -gVPER_PS=6667 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=8" "-gDOVL=true -gVFAST=7"	\
		"-gDOVL=true -gVFAST=63 -gVPER_PS=6250 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=9" "-gDOVL=true -gVFAST=63 -gSEED=10"							\
		"-gDOVL=true -gVFAST=127 -gVPER_PS=6250 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=11" "-gDOVL=true -gVFAST=127 -gSEED=12"	\
		"-gDOVL=true -gPB_LOG2=4" "-gDOVL=true -gPB_LOG2=3 -gVFAST=127 -gVPER_PS=6250 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=13"	\
		"-gDOVL=true -gPB_LOG2=12 -gVFAST=127 -gSEED=14" "-gDOVL=true -gPB_LOG2=5 -gVPER_PS=4000 -gVLD_PCT=30 -gSEED=15"	\
		"-gDOVL=true -gPF_REG=true" "-gDOVL=true -gPB_LOG2=12 -gPF_REG=true -gVFAST=255 -gVPER_PS=6250 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=16"	\
		"-gDOVL=true -gDUAL=true"												\
		"-gDOVL=true -gDUAL=true -gVPER_PS=6667 -gVLD_PCT=100 -gRDY_PCT=20 -gSEED=7" "-gDOVL=true -gDUAL=true -gVPER_PS=4000 -gVLD_PCT=30 -gSEED=5"; do										\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) vu1_port_tb $$c > vu1_port_cfg$$n.log 2>&1				\
			&& echo "PASS vu1_port cfg $$n ($$c): $$(grep -o '[0-9]* ring quadwords, [0-9]* output quadwords, [0-9]* programs, [0-9]* pairs' vu1_port_cfg$$n.log)"	\
			|| { echo "FAIL vu1_port cfg $$n (log $(HDL_OUT)/vu1_port/vu1_port_cfg$$n.log)"; exit 1; };		\
	done
	@cd $(HDL_OUT)/vu1_port && if $(GHDL) -r $(GHDL_FLAGS) vu1_port_tb -gNEG=true > vu1_port_neg.log 2>&1;		\
		then echo "FAIL vu1_port negative control passed"; exit 1;						\
		else echo "PASS vu1_port negative control fails as required"; fi
    # vu_p1ddr: overflow ring of the PATH1 FIFO in DDR (K171), random input, output stops, AXI slave model, small rings
	mkdir -p $(HDL_OUT)/vu_p1ddr
	cd $(HDL_OUT)/vu_p1ddr && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(VU_P1DDR_HDL))
	cd $(HDL_OUT)/vu_p1ddr && $(GHDL) -e $(GHDL_FLAGS) vu_p1ddr_tb
	@cd $(HDL_OUT)/vu_p1ddr && n=0; for c in "" "-gSEED=2 -gRDY_PCT=30" "-gSEED=3 -gRDY_PCT=95 -gLOG2_BLK=1"			\
		"-gSEED=4 -gLOG2_BLK=8" "-gSEED=5 -gRDY_PCT=10 -gLOG2_BLK=2"; do						\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) vu_p1ddr_tb -gN=$(call sim_n,200000) $$c > vu_p1ddr_cfg$$n.log 2>&1	\
			&& echo "PASS vu_p1ddr cfg $$n ($$c): $$(grep -o '[0-9]* quadwords, [0-9]* spill phases' vu_p1ddr_cfg$$n.log)"	\
			|| { echo "FAIL vu_p1ddr cfg $$n (log $(HDL_OUT)/vu_p1ddr/vu_p1ddr_cfg$$n.log)"; exit 1; };		\
	done
	@cd $(HDL_OUT)/vu_p1ddr && if $(GHDL) -r $(GHDL_FLAGS) vu_p1ddr_tb -gN=20000 -gNEG=true > vu_p1ddr_neg.log 2>&1;	\
		then echo "FAIL vu_p1ddr negative control passed"; exit 1;						\
		else echo "PASS vu_p1ddr negative control fails as required"; fi
    # gs_memarb: arbiter of the GS clients for gs_mem, random clients against a reference array (fast model and gs_mem)
	mkdir -p $(HDL_OUT)/memarb
	cd $(HDL_OUT)/memarb && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(MEMARB_HDL))
	cd $(HDL_OUT)/memarb && $(GHDL) -e $(GHDL_FLAGS) gs_memarb_tb
	@cd $(HDL_OUT)/memarb && for c in "1 true 12 30 16 16 2000" "2 true 40 60 4 4 1500" "3 true 3 10 2 1 1500"	\
			"1 false 12 30 16 16 300" "3 false 40 60 8 8 300"; do set -- $$c;				\
		$(GHDL) -r $(GHDL_FLAGS) gs_memarb_tb -gSEED=$$1 -gUSE_MODEL=$$2 -gMAX_LAT=$$3 -gGAP_PCT=$$4		\
			-gTAG_DEPTH=$$5 -gSTARVE_LIMIT=$$6 -gN_REQ=$$7 > gs_memarb_seed$$1_$$2.log 2>&1			\
			&& echo "PASS gs_memarb seed $$1 (model $$2, latency up to $$3, gaps $$4 %, tags $$5, starve $$6)"	\
			|| { echo "FAIL gs_memarb seed $$1 (log $(HDL_OUT)/memarb/gs_memarb_seed$$1_$$2.log)"; exit 1; };	\
	done
    # gs_regs: AXI4-Lite register block, unit test, then the offset check against gs_regs.h
	mkdir -p $(HDL_OUT)/regs
	cd $(HDL_OUT)/regs && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,gs_regs.vhd tb/gs_regs_tb.vhd)
	cd $(HDL_OUT)/regs && $(GHDL) -e $(GHDL_FLAGS) gs_regs_tb
	@cd $(HDL_OUT)/regs && $(GHDL) -r $(GHDL_FLAGS) gs_regs_tb > gs_regs.log 2>&1				\
		&& echo "PASS gs_regs: $$(grep -o '[0-9]* checks, [0-9]* errors' gs_regs.log)"			\
		|| { echo "FAIL gs_regs (log $(HDL_OUT)/regs/gs_regs.log)"; exit 1; }
	@firmware/recomp/scripts/gs-regs-check.sh $(HDL_OUT)/regs/offsets > $(HDL_OUT)/regs/offsets.log 2>&1		\
		&& echo "PASS gs_regs.h: $$(head -1 $(HDL_OUT)/regs/offsets.log)"				\
		|| { echo "FAIL gs_regs.h offsets (log $(HDL_OUT)/regs/offsets.log)"; exit 1; }
    # gs_vtimer: vsync, hsync and field source (internal timer and external vsync), 3 configurations
	mkdir -p $(HDL_OUT)/vtimer
	cd $(HDL_OUT)/vtimer && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,gs_vtimer.vhd tb/gs_vtimer_tb.vhd)
	cd $(HDL_OUT)/vtimer && $(GHDL) -e $(GHDL_FLAGS) gs_vtimer_tb
	@cd $(HDL_OUT)/vtimer && for c in "base:" "inverted:-gEXT_INVERT=true -gSEED=3 -gNTSC_PROG_LINES=262 -gPAL_PROG_LINES=312 -gCNT_W=16 -gN_FIELDS=100"	\
			"250mhz:-gCLK_HZ=250000000 -gQUICK=true -gN_FIELDS=0"; do						\
		n=$${c%%:*}; g=$${c#*:};										\
		$(GHDL) -r $(GHDL_FLAGS) gs_vtimer_tb $$g > gs_vtimer_$$n.log 2>&1					\
			&& echo "PASS gs_vtimer $$n: $$(grep -o '[0-9]* checks, [0-9]* errors' gs_vtimer_$$n.log)"	\
			|| { echo "FAIL gs_vtimer $$n (log $(HDL_OUT)/vtimer/gs_vtimer_$$n.log)"; exit 1; };		\
	done
    # gs_pcrtc: display read-out, the expected pixels come from ps2::gs::display of the CPU GS (random frames and dumps)
	mkdir -p $(HDL_OUT)/pcrtc
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/pcrtc_vectors.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/pcrtc/pcrtc_vectors
	$(HDL_OUT)/pcrtc/pcrtc_vectors $(HDL_OUT)/pcrtc/pcrtc_vectors.txt $(PCRTC_FRAMES) 1 $(PCRTC_DUMPS) 2> $(HDL_OUT)/pcrtc/pcrtc_vectors.err
	cd $(HDL_OUT)/pcrtc && $(GHDL) -a $(GHDL_FLAGS) $(CURDIR)/$(HDL_DIR)/gs_addr.vhd $(CURDIR)/$(HDL_DIR)/gs_pcrtc.vhd	\
		$(CURDIR)/$(HDL_DIR)/tb/gs_pcrtc_tb.vhd
	cd $(HDL_OUT)/pcrtc && $(GHDL) -e $(GHDL_FLAGS) gs_pcrtc_tb
	cd $(HDL_OUT)/pcrtc && $(GHDL) -r $(GHDL_FLAGS) gs_pcrtc_tb -gVECTORS=pcrtc_vectors.txt > gs_pcrtc.log 2>&1		\
		&& echo "PASS gs_pcrtc: $$(grep -o '[0-9]* frames.*errors' gs_pcrtc.log | tail -1)"				\
		|| { echo "FAIL gs_pcrtc (log $(HDL_OUT)/pcrtc/gs_pcrtc.log)"; exit 1; }
    # gs_pcrtc with a stall input: i_ready at random (PCRTC_STALL_PCT percent low), same vectors and pixels as above
	mkdir -p $(HDL_OUT)/pcrtc_stall
	cd $(HDL_OUT)/pcrtc_stall && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,gs_addr.vhd gs_pcrtc.vhd tb/gs_pcrtc_stall_tb.vhd)
	cd $(HDL_OUT)/pcrtc_stall && $(GHDL) -e $(GHDL_FLAGS) gs_pcrtc_stall_tb
	@cd $(HDL_OUT)/pcrtc_stall && for p in $(PCRTC_STALL_PCT); do						\
		$(GHDL) -r $(GHDL_FLAGS) gs_pcrtc_stall_tb -gVECTORS=$(HDL_OUT)/pcrtc/pcrtc_vectors.txt -gLOW_PCT=$$p -gSEED=$$((p+3))	\
			> gs_pcrtc_stall_$$p.log 2>&1								\
			&& echo "PASS gs_pcrtc stall $$p %: $$(grep -o '[0-9]* frames.*stall clocks' gs_pcrtc_stall_$$p.log | tail -1)"	\
			|| { echo "FAIL gs_pcrtc stall $$p % (log $(HDL_OUT)/pcrtc_stall/gs_pcrtc_stall_$$p.log)"; exit 1; };	\
	done
    # gs_pcrtc with a variable memory port (MEM_VAR): request back pressure and response latency at random, same vectors
	mkdir -p $(HDL_OUT)/pcrtc_mem
	cd $(HDL_OUT)/pcrtc_mem && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,gs_addr.vhd gs_pcrtc.vhd tb/gs_pcrtc_mem_tb.vhd)
	cd $(HDL_OUT)/pcrtc_mem && $(GHDL) -e $(GHDL_FLAGS) -gVECTORS=$(HDL_OUT)/pcrtc/pcrtc_vectors.txt gs_pcrtc_mem_tb
	@cd $(HDL_OUT)/pcrtc_mem && n=0; for c in "-gSEED=1" "-gREQ_PCT=0 -gLOW_PCT=0 -gMIN_LAT=4 -gMAX_LAT=4 -gFIFO_DEPTH=8"	\
			"-gREQ_PCT=70 -gLOW_PCT=70 -gSEED=5"; do							\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_pcrtc_mem_tb -gVECTORS=$(HDL_OUT)/pcrtc/pcrtc_vectors.txt $$c	\
			> gs_pcrtc_mem_cfg$$n.log 2>&1								\
			&& echo "PASS gs_pcrtc mem cfg $$n: $$(grep -o '[0-9]* frames.*in flight at most' gs_pcrtc_mem_cfg$$n.log | tail -1)"	\
			|| { echo "FAIL gs_pcrtc mem cfg $$n (log $(HDL_OUT)/pcrtc_mem/gs_pcrtc_mem_cfg$$n.log)"; exit 1; };	\
	done
    # gs_disp_chain: gs_mem, gs_memarb, gs_pcrtc (MEM_VAR), gs_fbout and a frame buffer slave, vectors of the CPU GS
	mkdir -p $(HDL_OUT)/dispchain
	cd $(HDL_OUT)/dispchain && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(DISPCHAIN_HDL))
	cd $(HDL_OUT)/dispchain && $(GHDL) -e $(GHDL_FLAGS) -gVECTORS=$(HDL_OUT)/pcrtc/pcrtc_vectors.txt gs_disp_chain_tb
	@cd $(HDL_OUT)/dispchain && n=0; for c in "-gSEED=1"							\
			"-gSEED=2 -gMAX_LAT=24 -gGAP_PCT=50 -gFB_LAT=24 -gFB_GAP_PCT=50 -gTRAFFIC_PCT=30 -gIN_GAP_PCT=20 -gHOST_EVERY=1 -gFRAME_STEP=5 -gFIRST_FRAME=3"	\
			"-gSEED=3 -gMAX_LAT=0 -gGAP_PCT=0 -gFB_LAT=0 -gFB_GAP_PCT=0 -gTRAFFIC_PCT=60 -gHOST_EVERY=0 -gSET_BITS=4 -gFRAME_STEP=3 -gFIRST_FRAME=2"	\
			"-gSEED=4 -gLINES=3 -gMAX_LAT=4 -gGAP_PCT=10 -gFB_LAT=8 -gFB_GAP_PCT=30 -gTRAFFIC_PCT=20 -gHOST_EVERY=0 -gSET_BITS=5 -gFIRST_FRAME=150 -gLAST_FRAME=200 -gALWAYS_FROM=0"	\
			"-gSEED=4 -gLINES=3 -gMAX_LAT=4 -gGAP_PCT=10 -gFB_LAT=8 -gFB_GAP_PCT=30 -gTRAFFIC_PCT=20 -gHOST_EVERY=0 -gSET_BITS=5 -gFIRST_FRAME=150 -gLAST_FRAME=200 -gALWAYS_FROM=0 -gSTALL_EN=false -gDROP_MAX_W=4"	\
			"-gSEED=1 -gFIRST_FRAME=211 -gLAST_FRAME=211 -gALWAYS_FROM=0 -gHOST_EVERY=0 -gFB_LAT=40 -gFB_GAP_PCT=85 -gLINES=4"; do	\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_disp_chain_tb -gVECTORS=$(HDL_OUT)/pcrtc/pcrtc_vectors.txt $$c		\
			> gs_disp_chain_cfg$$n.log 2>&1								\
			&& echo "PASS gs_disp_chain cfg $$n: $$(grep -o '[0-9]* frames (.*fill [0-9]*' gs_disp_chain_cfg$$n.log | tail -1)"	\
			|| { echo "FAIL gs_disp_chain cfg $$n (log $(HDL_OUT)/dispchain/gs_disp_chain_cfg$$n.log)"; exit 1; };	\
	done
    # gs_top: gs_regs, gs_gifdma, gs_memarb, gs_mem, gs_pcrtc and gs_fbout joined, driven through AXI4-Lite, 10 configurations.
    # Configurations 8 to 10 have MEM_ONCHIP = true (gs_pcache in place of gs_mem).
	mkdir -p $(HDL_OUT)/gstop
	cd $(HDL_OUT)/gstop && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(GSTOP_HDL))
	cd $(HDL_OUT)/gstop && $(GHDL) -e $(GHDL_FLAGS) -gVECTORS=$(HDL_OUT)/pcrtc/pcrtc_vectors.txt gs_top_tb
	@cd $(HDL_OUT)/gstop && n=0; for c in "-gSEED=1"								\
		"-gSEED=2 -gMAX_LAT=24 -gGAP_PCT=50 -gFB_LAT=24 -gFB_GAP_PCT=50 -gGIF_LAT=24 -gGIF_GAP_PCT=50 -gSINK_GAP_PCT=60 -gGIF_BURST=4 -gGIF_FIFO=8 -gHOST_EVERY=1 -gSET_BITS=4 -gFRAME_STEP=11 -gFIRST_FRAME=4 -gMAX_FRAMES=10 -gALWAYS_FROM=0"	\
		"-gSEED=3 -gMAX_LAT=0 -gGAP_PCT=0 -gFB_LAT=0 -gFB_GAP_PCT=0 -gGIF_LAT=0 -gGIF_GAP_PCT=0 -gSINK_GAP_PCT=0 -gCORE_BUSY=0 -gHOST_EVERY=0 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0"	\
		"-gSEED=4 -gH_REP=2 -gFB_W=1280 -gSTRIDE_BYTES=5120 -gMAX_LAT=4 -gGAP_PCT=10 -gFB_LAT=4 -gFB_GAP_PCT=10 -gFRAME_STEP=17 -gFIRST_FRAME=3 -gMAX_FRAMES=8 -gALWAYS_FROM=0"	\
		"-gSEED=5 -gVT_ENABLE=true -gVT_CLK_HZ=1000000 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0"	\
		"-gSEED=6 -gH_REP=2 -gV_REP=2 -gFB_W=1280 -gSTRIDE_BYTES=5120 -gMAX_LAT=0 -gGAP_PCT=0 -gFB_LAT=0 -gFB_GAP_PCT=40 -gFRAME_STEP=14 -gMAX_FRAMES=20 -gALWAYS_FROM=0 -gSTALL_MIN=1000"	\
		"-gSEED=3 -gMAX_LAT=0 -gGAP_PCT=0 -gFB_LAT=0 -gFB_GAP_PCT=0 -gGIF_LAT=0 -gGIF_GAP_PCT=0 -gSINK_GAP_PCT=0 -gCORE_BUSY=0 -gHOST_EVERY=0 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0 -gSTALL_EN=false"	\
		"-gSEED=7 -gMEM_ONCHIP=true -gPC_NU=6 -gPC_NBR=2 -gMAX_LAT=12 -gGAP_PCT=30 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0"	\
		"-gSEED=8 -gMEM_ONCHIP=true -gMAX_LAT=24 -gGAP_PCT=50 -gHOST_EVERY=1 -gFRAME_STEP=11 -gFIRST_FRAME=4 -gMAX_FRAMES=10 -gALWAYS_FROM=0"	\
		"-gSEED=9 -gMEM_ONCHIP=true -gPC_NU=0 -gPC_NBR=3 -gPC_NB=8 -gPC_RD_PIPE=2 -gMAX_LAT=0 -gGAP_PCT=0 -gCORE_BUSY=0 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0"; do	\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_top_tb -gVECTORS=$(HDL_OUT)/pcrtc/pcrtc_vectors.txt $$c			\
			> gs_top_cfg$$n.log 2>&1										\
			&& echo "PASS gs_top cfg $$n: $$(grep -o '[0-9]* checks, [0-9]* errors' gs_top_cfg$$n.log | tail -1)"		\
			|| { echo "FAIL gs_top cfg $$n (log $(HDL_OUT)/gstop/gs_top_cfg$$n.log)"; exit 1; };				\
	done
    # gs_fbout: pixel stream of gs_pcrtc to a DDR frame buffer (XRGB8888), 19 configurations against a reference array
	mkdir -p $(HDL_OUT)/fbout
	cd $(HDL_OUT)/fbout && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,tb/axi_mem_model.vhd gs_fbout.vhd tb/gs_fbout_tb.vhd)
	cd $(HDL_OUT)/fbout && $(GHDL) -e $(GHDL_FLAGS) gs_fbout_tb
	@cd $(HDL_OUT)/fbout && n=0; for c in ""									\
		"-gSEED=2 -gH_REP=2 -gV_REP=2 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMAX_LAT=4 -gGAP_PCT=10 -gIN_GAP_PCT=50"	\
		"-gSEED=3 -gMAX_LAT=0 -gGAP_PCT=0 -gIN_GAP_PCT=20 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120"		\
		"-gSEED=4 -gMAX_LAT=40 -gGAP_PCT=85 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gALLOW_DROP=2 -gNFRAMES=16 -gSTALL_EN=false"	\
		"-gSEED=5 -gMAX_LAT=30 -gGAP_PCT=50 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gLINES=4 -gNFRAMES=30 -gALLOW_DROP=1 -gSTALL_EN=false"	\
		"-gSEED=6 -gMAX_LAT=40 -gGAP_PCT=85 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gNFRAMES=16 -gSTALL_MIN=100"	\
		"-gSEED=7 -gMAX_LAT=30 -gGAP_PCT=50 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gLINES=4 -gNFRAMES=30 -gMIN_ROW=0 -gSTALL_MIN=100"	\
		"-gSEED=8 -gH_REP=2 -gV_REP=2 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMAX_LAT=0 -gGAP_PCT=0 -gMIN_ROW=0 -gLINES=2 -gSTALL_MIN=100"	\
		"-gSEED=9 -gLINES=1 -gMAX_LAT=8 -gGAP_PCT=30 -gMIN_ROW=0 -gNFRAMES=24 -gSTALL_MIN=100"	\
		"-gSEED=10 -gAW_Q=8 -gMAX_LAT=0 -gGAP_PCT=0 -gMIN_ROW=0 -gH_REP=2 -gV_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gNFRAMES=24 -gRATE_CHECK=true"	\
		"-gSEED=11 -gAW_Q=4 -gMAX_LAT=20 -gGAP_PCT=30 -gMIN_ROW=0 -gIN_GAP_PCT=10 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gNFRAMES=30 -gSTALL_MIN=100"	\
		"-gSEED=12 -gAW_Q=8 -gMAX_LAT=0 -gGAP_PCT=0 -gMAX_BEATS=1 -gAW_AHEAD=3 -gMIN_ROW=0 -gNFRAMES=20 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gRATE_CHECK=true"	\
		"-gSEED=13 -gAW_Q=2 -gMAX_LAT=6 -gGAP_PCT=20 -gMAX_BEATS=3 -gAW_AHEAD=1 -gH_REP=2 -gV_REP=2 -gLINES=3 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMIN_ROW=0 -gNFRAMES=24 -gSTALL_MIN=100"	\
		"-gSEED=14 -gAW_Q=8 -gMAX_LAT=40 -gGAP_PCT=60 -gMAX_BEATS=7 -gAW_AHEAD=16 -gLINES=4 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gMIN_ROW=0 -gNFRAMES=30 -gSTALL_MIN=100"	\
		"-gSEED=15 -gAW_Q=4 -gMAX_LAT=30 -gGAP_PCT=50 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gLINES=4 -gNFRAMES=30 -gMIN_ROW=0 -gALLOW_DROP=1 -gSTALL_EN=false"	\
		"-gSEED=16 -gAW_Q=8 -gMAX_LAT=0 -gGAP_PCT=0 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gMAX_BEATS=256 -gAW_AHEAD=2 -gMIN_ROW=0 -gNFRAMES=24 -gALLOW_DROP=1 -gSTALL_EN=false"	\
		"-gSEED=17 -gW_BEFORE_AW=true"										\
		"-gSEED=18 -gW_BEFORE_AW=true -gMAX_LAT=4 -gGAP_PCT=50 -gMAX_BEATS=1 -gAW_AHEAD=1 -gLINES=3 -gMIN_ROW=0 -gNFRAMES=20"	\
		"-gSEED=19 -gW_BEFORE_AW=true -gMAX_LAT=0 -gGAP_PCT=0 -gH_REP=2 -gV_REP=2 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMAX_BEATS=256 -gAW_AHEAD=2 -gMIN_ROW=0"; do	\
		n=$$((n+1)); $(GHDL) -r $(GHDL_FLAGS) gs_fbout_tb $$c > gs_fbout_cfg$$n.log 2>&1				\
			&& echo "PASS gs_fbout cfg $$n: $$(tail -1 gs_fbout_cfg$$n.log)"					\
			|| { echo "FAIL gs_fbout cfg $$n (log $(HDL_OUT)/fbout/gs_fbout_cfg$$n.log)"; exit 1; };			\
	done
    # gs_core: the chain makes the picture of each dump in CORE_RUNS, compare with the live picture.
    # The dumps run in parallel, each with its own copy of the work library (the run elaborates into it).
	mkdir -p $(HDL_OUT)/core
	$(RECOMP_CLANG) -std=c++20 -O2 $(HDL_DIR)/tb/core_stimulus.cpp -o $(HDL_OUT)/core/core_stimulus
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/core_picture.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/core/core_picture
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		$(HDL_DIR)/tb/core_random.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/core/core_random
	cd $(HDL_OUT)/core && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(CORE_HDL))
	cd $(HDL_OUT)/core && $(GHDL) -e $(GHDL_FLAGS) gs_core_tb
	@for r in $(CORE_RUNS); do											\
		n=$${r%%:*}; rest=$${r#*:}; fr=$${rest%%:*}; gen=$${rest#*:};						\
		d=$(HDL_OUT)/core/$$n; mkdir -p $$d; dump=$(HOMEBREW_OUT)/x86/$$n; rm -f $$d/result;			\
		test -f $$dump/gs.dump || { echo "NOT RUN gs_core $$n: no gs.dump (run make homebrew)"; exit 1; };		\
		$(HDL_OUT)/core/core_stimulus $$dump/gs.dump $$d/core_stimulus.txt $$fr > /dev/null || exit 1;		\
		rm -rf $$d/lib; mkdir -p $$d/lib;									\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( ( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gSTIM=$$d/core_stimulus.txt			\
			-gMEMOUT=$$d/core_memory.txt -gMEM_READY=1 $$gen > $$d/gs_core.log 2>&1 )				\
			|| { echo "FAIL gs_core $$n (log $$d/gs_core.log)" > $$d/result; exit 0; };			\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core_frame_$$fr.ppm > /dev/null;	\
		if cmp -s $$d/core_frame_$$fr.ppm $$dump/frames/frame_$$fr.ppm; then					\
			echo "PASS gs_core $$n: picture of frame $$fr = live picture of the CPU GS" > $$d/result;		\
		else echo "FAIL gs_core $$n: picture differs from $$dump/frames/frame_$$fr.ppm" > $$d/result; fi ) &	\
	done; wait; rc=0;											\
	for r in $(CORE_RUNS); do d=$(HDL_OUT)/core/$${r%%:*};							\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core $${r%%:*}: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; exit $$rc
	@for s in $(CORE_RND_SEEDS); do for p in 00 01 02 0A; do							\
		d=$(HDL_OUT)/core/rnd/s$${s}_p$$p; mkdir -p $$d;							\
		$(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p 150 > /dev/null || exit 1;			\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 1;			\
		( cd $(HDL_OUT)/core && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gSTIM=$$d/core_stimulus.txt			\
			-gMEMOUT=$$d/core_memory.txt -gMEM_READY=1 > $$d/gs_core.log 2>&1 )					\
			|| { echo "FAIL gs_core random seed $$s psm $$p (log $$d/gs_core.log)"; exit 1; };			\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		cmp $$d/core.ppm $$d/ref.ppm									\
			&& echo "PASS gs_core random seed $$s psm $$p: blend with destination read = CPU GS"		\
			|| { echo "FAIL gs_core random seed $$s psm $$p: picture differs"; exit 1; };			\
	done; done
	@for s in $(CORE_RND_SEEDS); do for p in 00 01 02 0A; do							\
		d=$(HDL_OUT)/core/rndz/s$${s}_p$$p; mkdir -p $$d;							\
		$(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p 150 $(CORE_RND_FEAT) $$d/ref.mem $$d/ref.ovl > /dev/null || exit 1;	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 1;			\
		( cd $(HDL_OUT)/core && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gSTIM=$$d/core_stimulus.txt			\
			-gMEMOUT=$$d/core_memory.txt -gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl)	\
			> $$d/gs_core.log 2>&1 )										\
			|| { echo "FAIL gs_core random Z seed $$s psm $$p (log $$d/gs_core.log)"; exit 1; };			\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		cmp $$d/core.ppm $$d/ref.ppm && cmp $$d/core_memory.txt $$d/ref.mem					\
			&& echo "PASS gs_core random seed $$s psm $$p: Z, Gouraud, lines, DATE = CPU GS (picture and memory)"	\
			|| { echo "FAIL gs_core random Z seed $$s psm $$p: picture or memory differs"; exit 1; };		\
	done; done
	@for ft in $(CORE_TEX_FEAT); do for s in $(CORE_RND_SEEDS); do for p in 00 01 02 0A; do				\
		d=$(HDL_OUT)/core/rndt/f$${ft}_s$${s}_p$$p; mkdir -p $$d;							\
		$(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl > /dev/null || exit 1;	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 1;			\
		( cd $(HDL_OUT)/core && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gSTIM=$$d/core_stimulus.txt			\
			-gMEMOUT=$$d/core_memory.txt -gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl)	\
			> $$d/gs_core.log 2>&1 )										\
			|| { echo "FAIL gs_core random texture feat $$ft seed $$s psm $$p (log $$d/gs_core.log)"; exit 1; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		cmp $$d/core.ppm $$d/ref.ppm && cmp $$d/core_memory.txt $$d/ref.mem						\
			&& echo "PASS gs_core random texture feat $$ft seed $$s psm $$p: IMAGE, texture = CPU GS (picture and memory)"	\
			|| { echo "FAIL gs_core random texture feat $$ft seed $$s psm $$p: picture or memory differs"; exit 1; };	\
	done; done; done
    # gs_core, overlap rule (PLAN M9a): directed cases of core_random FEATURES bit 6, the runs are in parallel.
    # gs_core_tb compares the memory with the CPU GS and the counter of the rule with the model of core_random.
	@for ft in $(CORE_OVL_FEAT); do for s in $(CORE_OVL_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/ovl/f$${ft}_s$${s}_p$$p; mkdir -p $$d/lib; rm -f $$d/result;				\
		( $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core overlap feat $$ft seed $$s psm $$p: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )		\
			|| { echo "FAIL gs_core overlap feat $$ft seed $$s psm $$p (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core overlap feat $$ft seed $$s psm $$p: picture, memory and rule counter = CPU GS and model" > $$d/result;	\
		else echo "FAIL gs_core overlap feat $$ft seed $$s psm $$p: picture or memory differs" > $$d/result; fi ) &	\
	done; done; done; wait; rc=0;										\
	for ft in $(CORE_OVL_FEAT); do for s in $(CORE_OVL_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/ovl/f$${ft}_s$${s}_p$$p;								\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core overlap $$d: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; done; exit $$rc
    # gs_core, tile stage (PLAN_PERFORMANCE S4 part 2): directed cases of core_random FEATURES bit 8 with the generic
    # TILE, the runs are in parallel. gs_core_tb compares the memory with the CPU GS.
	@for ft in $(CORE_TILE_FEAT); do for s in $(CORE_TILE_SEEDS); do for p in 00 01; do			\
		d=$(HDL_OUT)/core/til/f$${ft}_s$${s}_p$$p; mkdir -p $$d/lib; rm -f $$d/result;				\
		( $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core tile feat $$ft seed $$s psm $$p: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gTILE=true -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )		\
			|| { echo "FAIL gs_core tile feat $$ft seed $$s psm $$p (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core tile feat $$ft seed $$s psm $$p: picture and memory = CPU GS" > $$d/result;	\
		else echo "FAIL gs_core tile feat $$ft seed $$s psm $$p: picture or memory differs" > $$d/result; fi ) &	\
	done; done; done; wait; rc=0;										\
	for ft in $(CORE_TILE_FEAT); do for s in $(CORE_TILE_SEEDS); do for p in 00 01; do			\
		d=$(HDL_OUT)/core/til/f$${ft}_s$${s}_p$$p;								\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core tile $$d: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; done; exit $$rc
    # gs_core, integer attribute path of a triangle (PLAN_PERFORMANCE S5): cases of core_random FEATURES bit 9 with the
    # generic TRI_FIXED, the runs are in parallel. The reference is the CPU GS with PS2_GS_TRI_FIXED=1.
	@for ft in $(CORE_DDA_FEAT); do for s in $(CORE_DDA_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/dda/f$${ft}_s$${s}_p$$p; mkdir -p $$d/lib; rm -f $$d/result;				\
		( PS2_GS_TRI_FIXED=1 $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core dda feat $$ft seed $$s psm $$p: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gTRI_FIXED=true -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )		\
			|| { echo "FAIL gs_core dda feat $$ft seed $$s psm $$p (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core dda feat $$ft seed $$s psm $$p: picture and memory = CPU GS with PS2_GS_TRI_FIXED" > $$d/result;	\
		else echo "FAIL gs_core dda feat $$ft seed $$s psm $$p: picture or memory differs" > $$d/result; fi ) &	\
	done; done; done; wait; rc=0;										\
	for ft in $(CORE_DDA_FEAT); do for s in $(CORE_DDA_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/dda/f$${ft}_s$${s}_p$$p;								\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core dda $$d: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; done; exit $$rc
    # gs_core, tile triangle (PLAN_PERFORMANCE S5): cases of core_random with the generic TTILE, the runs are in
    # parallel. The reference is the CPU GS with PS2_GS_TRI_FIXED=1 and PS2_GS_LIN_FIXED=8.
	@for ft in $(CORE_TTL_FEAT); do for s in $(CORE_TTL_SEEDS); do for p in 00 01; do			\
		d=$(HDL_OUT)/core/ttl/f$${ft}_s$${s}_p$$p; mkdir -p $$d/lib; rm -f $$d/result;				\
		( PS2_GS_TRI_FIXED=1 PS2_GS_LIN_FIXED=8 $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core ttile feat $$ft seed $$s psm $$p: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) $(CORE_TTL_GEN) -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )		\
			|| { echo "FAIL gs_core ttile feat $$ft seed $$s psm $$p (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core ttile feat $$ft seed $$s psm $$p: picture and memory = CPU GS with PS2_GS_TRI_FIXED and PS2_GS_LIN_FIXED" > $$d/result;	\
		else echo "FAIL gs_core ttile feat $$ft seed $$s psm $$p: picture or memory differs" > $$d/result; fi ) &	\
	done; done; done; wait; rc=0;										\
	for ft in $(CORE_TTL_FEAT); do for s in $(CORE_TTL_SEEDS); do for p in 00 01; do			\
		d=$(HDL_OUT)/core/ttl/f$${ft}_s$${s}_p$$p;								\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core ttile $$d: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; done; exit $$rc
    # gs_core, SPRITE with integer planes (PLAN_PERFORMANCE S6, S7): cases of core_random with the generics TTILE,
    # SPR_FIXED, TT_NOTEX, TT_NEAR and TT_LANES (TT_SET_BITS = TT_LANES + 3: 5 or 7), the runs are in parallel. The reference is the CPU GS with PS2_GS_SPR_FIXED=1, PS2_GS_TRI_FIXED=1 and
    # PS2_GS_LIN_FIXED=8. gs_core_tb compares the counter of the overlap rule with the model of core_random.
	@for ln in $(CORE_SPR_LANES); do for ft in $(CORE_SPR_FEAT); do for s in $(CORE_SPR_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/spr/f$${ft}_s$${s}_p$${p}_l$$ln; mkdir -p $$d/lib; rm -f $$d/result;				\
		( PS2_GS_SPR_FIXED=1 PS2_GS_TRI_FIXED=1 PS2_GS_LIN_FIXED=8 $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core spr feat $$ft seed $$s psm $$p lanes $$ln: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) $(CORE_TTL_GEN) $(CORE_SPR_GEN) -gTT_LANES=$$ln -gTT_SET_BITS=$$((ln + 3)) -gTT_CT16=true -gTT_PREF=true -gTT_LOOK=16 -gTT_SBUF=true -gXF_GROUP=true -gTT_SBOX=true -gTEX_LOOK=16 -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )		\
			|| { echo "FAIL gs_core spr feat $$ft seed $$s psm $$p lanes $$ln (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core spr feat $$ft seed $$s psm $$p lanes $$ln: picture and memory = CPU GS with PS2_GS_SPR_FIXED, PS2_GS_TRI_FIXED and PS2_GS_LIN_FIXED" > $$d/result;	\
		else echo "FAIL gs_core spr feat $$ft seed $$s psm $$p lanes $$ln: picture or memory differs" > $$d/result; fi ) &	\
	done; done; done; done; wait; rc=0;										\
	for ln in $(CORE_SPR_LANES); do for ft in $(CORE_SPR_FEAT); do for s in $(CORE_SPR_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/spr/f$${ft}_s$${s}_p$${p}_l$$ln;								\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core spr $$d: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; done; done; exit $$rc
    # gs_core, copy mode of gs_tile (generic TCOPY, KNOWLEDGE K256): the cases of core_random FEATURES bit 16 with the
    # generics of the sprite cases and 2 texture lanes, the runs are in parallel. The reference is the CPU GS.
	@for ln in 2; do for ft in $(CORE_CPY_FEAT); do for s in $(CORE_CPY_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/cpy/f$${ft}_s$${s}_p$${p}_l$$ln; mkdir -p $$d/lib; rm -f $$d/result;				\
		( PS2_GS_SPR_FIXED=1 PS2_GS_TRI_FIXED=1 PS2_GS_LIN_FIXED=8 $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core copy feat $$ft seed $$s psm $$p lanes $$ln: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) $(CORE_TTL_GEN) $(CORE_SPR_GEN) -gTCOPY=true -gTT_LANES=$$ln -gTT_SET_BITS=$$((ln + 3)) -gTT_CT16=true -gTT_PREF=true -gTT_LOOK=16 -gTT_SBUF=true -gXF_GROUP=true -gTT_SBOX=true -gTEX_LOOK=16 -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )		\
			|| { echo "FAIL gs_core copy feat $$ft seed $$s psm $$p lanes $$ln (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core copy feat $$ft seed $$s psm $$p lanes $$ln: picture and memory = CPU GS with PS2_GS_SPR_FIXED, PS2_GS_TRI_FIXED and PS2_GS_LIN_FIXED" > $$d/result;	\
		else echo "FAIL gs_core copy feat $$ft seed $$s psm $$p lanes $$ln: picture or memory differs" > $$d/result; fi ) &	\
	done; done; done; done; wait; rc=0;										\
	for ln in 2; do for ft in $(CORE_CPY_FEAT); do for s in $(CORE_CPY_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/cpy/f$${ft}_s$${s}_p$${p}_l$$ln;								\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core copy $$d: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; done; done; exit $$rc
    # gs_core, early Z test of gs_ttile (generic TT_ZPRE, KNOWLEDGE K263) with the span scan of gs_tri_cov (TT_SPAN, K266) and
    # COV2: the cases of core_random FEATURES bit 17 and random textured primitives with the generics of the copy cases,
    # the runs are in parallel. The reference is the CPU GS.
	@for ln in 2; do for ft in $(CORE_ZP_FEAT); do for s in $(CORE_ZP_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/zp/f$${ft}_s$${s}_p$${p}_l$$ln; mkdir -p $$d/lib; rm -f $$d/result;				\
		( PS2_GS_SPR_FIXED=1 PS2_GS_TRI_FIXED=1 PS2_GS_LIN_FIXED=8 $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core zpre feat $$ft seed $$s psm $$p lanes $$ln: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) $(CORE_TTL_GEN) $(CORE_SPR_GEN) $(CORE_ZP_GEN) -gTCOPY=true -gTT_ZPRE=true -gTT_SPAN=true -gTT_COV2=true -gTT_LANES=$$ln -gTT_SET_BITS=$$((ln + 3)) -gTT_CT16=true -gTT_PREF=true -gTT_LOOK=16 -gTT_SBUF=true -gXF_GROUP=true -gTT_SBOX=true -gTEX_LOOK=16 -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )		\
			|| { echo "FAIL gs_core zpre feat $$ft seed $$s psm $$p lanes $$ln (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core zpre feat $$ft seed $$s psm $$p lanes $$ln: picture and memory = CPU GS with PS2_GS_SPR_FIXED, PS2_GS_TRI_FIXED and PS2_GS_LIN_FIXED" > $$d/result;	\
		else echo "FAIL gs_core zpre feat $$ft seed $$s psm $$p lanes $$ln: picture or memory differs" > $$d/result; fi ) &	\
	done; done; done; done; wait; rc=0;										\
	for ln in 2; do for ft in $(CORE_ZP_FEAT); do for s in $(CORE_ZP_SEEDS); do for p in 00 01 02 0A; do			\
		d=$(HDL_OUT)/core/zp/f$${ft}_s$${s}_p$${p}_l$$ln;								\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core zpre $$d: no result"; fi;		\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; done; done; exit $$rc
    # gs_core, word scoreboard (PLAN M9d): directed cases of core_random FEATURES bit 7 (and bit 6), the runs are in
    # parallel. gs_core_tb compares the memory with the CPU GS and the counter of the rule with the model of core_random.
	@for r in $(CORE_SB_RUNS); do for p in 00 01 02 0A; do								\
		ft=$${r%%:*}; rest=$${r#*:}; s=$${rest%%:*}; lat=$${rest#*:}; lk=0;					\
		case $$lat in *:*) lk=$${lat#*:}; lat=$${lat%%:*};; esac;						\
		d=$(HDL_OUT)/core/sb/f$${ft}_s$${s}_l$${lat}_k$${lk}_p$$p; mkdir -p $$d/lib; rm -f $$d/result;			\
		( $(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p $(CORE_TEX_PRIMS) $$ft $$d/ref.mem $$d/ref.ovl	\
			> /dev/null 2> $$d/core_random.log || { echo "FAIL gs_core scoreboard $$d: core_random" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 0;			\
		for f in work work-obj08.cf .nvc-gen-gs_core_tb; do							\
			if [ -e $(HDL_OUT)/core/$$f ]; then cp -a $(HDL_OUT)/core/$$f $$d/lib/; fi;				\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_core_tb $(CORE_GEN) -gSTIM=$$d/core_stimulus.txt -gMEMOUT=$$d/core_memory.txt	\
			-gMEM_READY=1 -gRD_LAT=$$lat -gTEX_LOOK=$$lk -gREFMEM=$$d/ref.mem -gOVL_PRIMS=$$(cat $$d/ref.ovl) > $$d/gs_core.log 2>&1 )	\
			|| { echo "FAIL gs_core scoreboard feat $$ft seed $$s latency $$lat look $$lk psm $$p (log $$d/gs_core.log)" > $$d/result; exit 0; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/core.ppm > /dev/null;		\
		if cmp -s $$d/core.ppm $$d/ref.ppm && cmp -s $$d/core_memory.txt $$d/ref.mem; then				\
			echo "PASS gs_core scoreboard feat $$ft seed $$s latency $$lat look $$lk psm $$p: picture, memory and rule counter = CPU GS and model" > $$d/result;	\
		else echo "FAIL gs_core scoreboard feat $$ft seed $$s latency $$lat look $$lk psm $$p: picture or memory differs" > $$d/result; fi ) &	\
	done; done; wait; rc=0;											\
	for r in $(CORE_SB_RUNS); do for p in 00 01 02 0A; do								\
		ft=$${r%%:*}; rest=$${r#*:}; s=$${rest%%:*}; lat=$${rest#*:}; lk=0;					\
		case $$lat in *:*) lk=$${lat#*:}; lat=$${lat%%:*};; esac;						\
		d=$(HDL_OUT)/core/sb/f$${ft}_s$${s}_l$${lat}_k$${lk}_p$$p;							\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_core scoreboard $$d: no result"; fi;	\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; done; exit $$rc
    # gs_top with CORE_EN = true: GIF ring -> gs_core -> gs_memarb -> gs_mem -> DDR model. The picture of the DDR
    # (core_picture) and the picture of the display path (gs_pcrtc, gs_fbout, written by the testbench) must be the
    # live picture of the CPU GS. The memory of the random dumps must be the memory of the CPU GS.
    # The runs of TOPCORE_ONCHIP_RUNS and TOPCORE_ONCHIP_RND have MEM_ONCHIP = true (gs_pcache in place of gs_mem).
	mkdir -p $(HDL_OUT)/gstopcore
	cd $(HDL_OUT)/gstopcore && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(GSTOPCORE_HDL))
	cd $(HDL_OUT)/gstopcore && $(GHDL) -e $(GHDL_FLAGS) gs_top_core_tb
	@for r in $(TOPCORE_RUNS) $(addprefix onchip/,$(TOPCORE_ONCHIP_RUNS)); do					\
		n=$${r%%:*}; rest=$${r#*:}; fr=$${rest%%:*}; gen=$$(echo $${rest#*:} | tr , ' ');				\
		case $$n in onchip/*) gen="$$gen -gMEM_ONCHIP=true" ;; esac;						\
		d=$(HDL_OUT)/gstopcore/$$n; mkdir -p $$d; dump=$(HOMEBREW_OUT)/x86/$${n#onchip/}; rm -f $$d/result;	\
		test -f $$dump/gs.dump || { echo "NOT RUN gs_top core $$n: no gs.dump (run make homebrew)"; exit 1; };	\
		$(HDL_OUT)/core/core_stimulus $$dump/gs.dump $$d/core_stimulus.txt $$fr > /dev/null || exit 1;		\
		rm -rf $$d/lib; mkdir -p $$d/lib;									\
		for f in work work-obj08.cf .nvc-gen-gs_top_core_tb; do							\
			if [ -e $(HDL_OUT)/gstopcore/$$f ]; then cp -a $(HDL_OUT)/gstopcore/$$f $$d/lib/; fi;		\
		done;												\
		( ( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_top_core_tb -gSTIM=$$d/core_stimulus.txt	\
			-gMEMOUT=$$d/core_memory.txt -gREFPPM=$$dump/frames/frame_$$fr.ppm -gPPMOUT=$$d/display.ppm $$gen $(TOPCORE_GEN)	\
			> $$d/gs_top_core.log 2>&1 )									\
			|| { echo "FAIL gs_top core $$n (log $$d/gs_top_core.log)" > $$d/result; exit 0; };		\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/ddr.ppm > /dev/null;		\
		if cmp -s $$d/ddr.ppm $$dump/frames/frame_$$fr.ppm && cmp -s $$d/display.ppm $$dump/frames/frame_$$fr.ppm; then	\
			echo "PASS gs_top core $$n: picture of the DDR and of the display = live picture of the CPU GS" > $$d/result;	\
		else echo "FAIL gs_top core $$n: picture differs from $$dump/frames/frame_$$fr.ppm" > $$d/result; fi ) &	\
	done; wait; rc=0;											\
	for r in $(TOPCORE_RUNS) $(addprefix onchip/,$(TOPCORE_ONCHIP_RUNS)); do d=$(HDL_OUT)/gstopcore/$${r%%:*};	\
		if [ -f $$d/result ]; then cat $$d/result; else echo "FAIL gs_top core $${r%%:*}: no result"; fi;	\
		grep -q '^PASS' $$d/result 2>/dev/null || rc=1;							\
	done; exit $$rc
	@for r in $(TOPCORE_RND) $(addprefix onchip/,$(TOPCORE_ONCHIP_RND)); do					\
		o=; case $$r in onchip/*) o=onchip/; r=$${r#onchip/} ;; esac;						\
		s=$${r%%:*}; rest=$${r#*:}; p=$${rest%%:*}; ft=$${rest#*:};						\
		d=$(HDL_OUT)/gstopcore/$${o}rnd_s$${s}_p$${p}_f$$ft; mkdir -p $$d/lib;					\
		$(HDL_OUT)/core/core_random $$d/ref.dump $$d/ref.ppm $$s $$p 60 $$ft $$d/ref.mem > /dev/null || exit 1;	\
		$(HDL_OUT)/core/core_stimulus $$d/ref.dump $$d/core_stimulus.txt 1 > /dev/null || exit 1;		\
		for f in work work-obj08.cf .nvc-gen-gs_top_core_tb; do							\
			if [ -e $(HDL_OUT)/gstopcore/$$f ]; then cp -a $(HDL_OUT)/gstopcore/$$f $$d/lib/; fi;		\
		done;												\
		( cd $$d/lib && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_top_core_tb -gSTIM=$$d/core_stimulus.txt -gSEED=$$s	\
			-gMEMOUT=$$d/core_memory.txt -gREFPPM=$$d/ref.ppm -gPPMOUT=$$d/display.ppm			\
			$${o:+-gMEM_ONCHIP=true} $(TOPCORE_GEN) > $$d/gs_top_core.log 2>&1 )				\
			|| { echo "FAIL gs_top core $${o}random seed $$s psm $$p features $$ft (log $$d/gs_top_core.log)"; exit 1; };	\
		$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/ddr.ppm > /dev/null;		\
		cmp $$d/ddr.ppm $$d/ref.ppm && cmp $$d/display.ppm $$d/ref.ppm && cmp $$d/core_memory.txt $$d/ref.mem	\
			&& echo "PASS gs_top core $${o}random seed $$s psm $$p features $$ft: DDR, display and memory = CPU GS"	\
			|| { echo "FAIL gs_top core $${o}random seed $$s psm $$p features $$ft: picture or memory differs"; exit 1; };	\
	done
    # gs_top with VU1_EN = true (vu1_port and vu1_core in the GIF stream): the homebrew sample draw-vu1 runs with
    # PS2_VU1_FPGA=1 and writes the VU1 commands into the dump. The picture after 3 frames must be the picture of the
    # CPU GS of a run with VU1 on the CPU.
	mkdir -p $(HDL_OUT)/gstopvu1
	cd $(HDL_OUT)/gstopvu1 && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/$(HDL_DIR)/,$(GSTOPCORE_HDL))
	cd $(HDL_OUT)/gstopvu1 && $(GHDL) -a $(GHDL_FLAGS) $(addprefix $(CURDIR)/,$(filter $(VU_DIR)/%,$(filter-out %_tb.vhd,$(VU1_PORT_HDL))))
	cd $(HDL_OUT)/gstopvu1 && $(GHDL) -e $(GHDL_FLAGS) gs_top_core_tb
	@d=$(HDL_OUT)/gstopvu1; g=$(CURDIR)/$(RECOMP_SRC)/games/hb-x86-draw-vu1;	\
	hb=$(CURDIR)/$(RECOMP_SRC)/build/native-hb-x86-draw-vu1/ps2run;	\
	test -x $$hb || { echo "NOT RUN gs_top core vu1: no draw-vu1 program (run make homebrew)"; exit 1; };	\
	( cd $$d && PS2_GS=cpu $$hb --disc $$g/disc.iso --game-dir $$g --frames 5 --frames-dir $$d --frame-at 3 > ref.log 2>&1	\
		&& PS2_GS=cpu PS2_VU1_FPGA=1 PS2_GS_DUMP=$$d/cmd.dump $$hb --disc $$g/disc.iso --game-dir $$g --frames 5 > cmd.log 2>&1 )	\
		|| { echo "FAIL gs_top core vu1: the run of draw-vu1 (logs in $$d)"; exit 1; };	\
	$(HDL_OUT)/core/core_stimulus $$d/cmd.dump $$d/core_stimulus.txt 3 > /dev/null || exit 1;	\
	( cd $$d && $(GHDL) -r $(GHDL_FLAGS) --ieee-asserts=disable gs_top_core_tb -gSTIM=$$d/core_stimulus.txt	\
		-gMEMOUT=$$d/core_memory.txt -gREFPPM=$$d/frame_00003.ppm -gPPMOUT=$$d/display.ppm -gMEM_ONCHIP=true -gVU1_EN=true	\
		> $$d/gs_top_core.log 2>&1 ) || { echo "FAIL gs_top core vu1 (log $$d/gs_top_core.log)"; exit 1; };	\
	$(HDL_OUT)/core/core_picture $$d/core_stimulus.txt $$d/core_memory.txt $$d/ddr.ppm > /dev/null;	\
	cmp $$d/ddr.ppm $$d/frame_00003.ppm && cmp $$d/display.ppm $$d/frame_00003.ppm	\
		&& echo "PASS gs_top core vu1 (draw-vu1, $$(grep -c 56553143 $$d/core_stimulus.txt) VU1 commands): DDR and display = CPU GS with VU1 on the CPU"	\
		|| { echo "FAIL gs_top core vu1: the picture differs"; exit 1; }

# Workload numbers of the GS dumps: commands, primitives, formats, pixel estimate, budget of the clocks (PLAN M5)
gs-stats: x86-runtime
	@ls $(HOMEBREW_OUT)/x86/*/gs.dump > /dev/null 2>&1 || { echo "ERROR: no GS dump, run make homebrew first"; exit 1; }
	mkdir -p $(HDL_OUT)/stats
	$(RECOMP_CLANG) -std=c++20 -O2 -I$(RECOMP_SRC)/runtime/src -I$(RECOMP_SRC)/runtime/include				\
		firmware/recomp/tools/gs_dump_stats.cpp $(X86_BUILD)/libps2runtime.a -ldl -pthread -o $(HDL_OUT)/stats/gs_dump_stats
	$(HDL_OUT)/stats/gs_dump_stats $(wildcard $(HOMEBREW_OUT)/x86/*/gs.dump) > $(HDL_OUT)/stats/stats.md		\
		&& echo "PASS gs-stats: $(HDL_OUT)/stats/stats.md" || { echo "FAIL gs-stats"; exit 1; }

# Out-of-context synthesis and implementation of the GS HDL units: a register at each port, timing estimate only
synth-ooc:
	@test -x $(XILINX_VIVADO)/bin/vivado || { echo "ERROR: $(XILINX_VIVADO)/bin/vivado missing"; exit 1; }
	@bad=0; for u in $(SYN_UNITS); do for p in $(SYN_PERIODS); do							\
		e=$${u%%:*}; g=$$(echo "$$u" | sed -n 's/^[^:]*://p');							\
		d=$(HDL_OUT)/syn/$$(echo "$$u" | tr ':,=' '__-')/p$$p; mkdir -p $$d;						\
		echo "== $$u $$p ns";														\
		( cd $$d && OOC_GENERICS="$$g" systemd-run --user --scope -p MemoryMax=$(SYN_MEM) -p MemorySwapMax=0	\
			$(XILINX_VIVADO)/bin/vivado -mode batch -nojournal -log $$d/vivado.log				\
			-source $(CURDIR)/$(HDL_DIR)/syn/ooc_synth.tcl -tclargs $$e $$d $$p > $$d/stdout.txt 2>&1 )	\
			|| { echo "FAIL synth-ooc $$u $$p (log $$d/vivado.log)"; exit 1; };				\
		wns=$$(awk '$$1=="wns_ns"{print $$2}' $$d/summary.txt);							\
		fmax=$$(awk '$$1=="fmax_mhz"{print $$2}' $$d/summary.txt);						\
		area=$$(awk '$$1~/^util_(clb_lut|clb_reg|dsp|bram_tile)$$/{printf "%s %s ", $$1, $$2}' $$d/summary.txt);	\
		if awk -v w=$$wns 'BEGIN{exit !(w>=0)}'; then r=PASS; else r=FAIL; bad=1; fi;			\
		echo "$$r timing $$u $$p ns: WNS $$wns ns, Fmax estimate $$fmax MHz, $$area"				\
			| tee -a $(HDL_OUT)/syn/results.txt;										\
	done; done; exit $$bad

# Area and timing of the performance variants. Long Vivado runs.
synth-perf: SYN_UNITS = $(SYN_PERF_UNITS)
synth-perf: SYN_PERIODS = $(SYN_PERF_PERIODS)
synth-perf: synth-ooc

# Mutation tests: each mutation of a list changes a copy of the unit, the testbench of make sim must give FAIL
# mutate: a mutation that survives the quick level runs again with the vectors of the full level (MUT_FULL_OUT,
# made by make sim SIM_LEVEL=full). It counts as KILLED if the full level kills it.
MUT_FULL_OUT	?= $(RECOMP_OUT)/hdl
mutate:
	@command -v $(GHDL) > /dev/null || { echo "ERROR: $(GHDL) not found"; exit 1; }
	@test -f $(HDL_OUT)/gs_addr_vectors.txt || { echo "ERROR: no vectors, run make sim first"; exit 1; }
	@rc=0; for u in $(MUTATE_UNITS); do											\
		PLATFORM=$(PLATFORM) GHDL=$(GHDL) HDL_OUT=$(HDL_OUT) GIFDMA_CHAIN="$(GIFDMA_CHAIN)"				\
			firmware/recomp/scripts/hdl-mutate.sh $$u > $(HDL_OUT)/mutate-$$u.log 2>&1; r=$$?;			\
		cat $(HDL_OUT)/mutate-$$u.log;											\
		if [ $$r = 0 ]; then continue; fi;										\
		if [ $$r = 2 ] || grep -q '^ERROR' $(HDL_OUT)/mutate-$$u.log; then rc=1; continue; fi;			\
		if [ "$(SIM_LEVEL)" != quick ]; then rc=1; continue; fi;							\
		if [ ! -f $(MUT_FULL_OUT)/gs_addr_vectors.txt ]; then								\
			echo "FAIL $$u: a mutation survived the quick level, no vectors of the full level in $(MUT_FULL_OUT)"; rc=1; continue;	\
		fi;														\
		for m in $$(sed -n 's/^SURVIVED \([^ ]*\).*/\1/p' $(HDL_OUT)/mutate-$$u.log); do				\
			echo "full level: $$u $$m";										\
			PLATFORM=$(PLATFORM) GHDL=$(GHDL) HDL_OUT=$(MUT_FULL_OUT) OUT=$(HDL_OUT)/mutate-full MUT_BASELINE=0	\
				firmware/recomp/scripts/hdl-mutate.sh $$u $$m || rc=1;						\
		done;														\
	done; exit $$rc

board-stage:
	firmware/recomp/scripts/homebrew-board.sh stage $(HOMEBREW_OUT) $(RECOMP_SRC) $(RECOMP_ROOTFS)

board-collect:
	firmware/recomp/scripts/homebrew-board.sh collect $(HOMEBREW_OUT) $(RECOMP_ROOTFS)
	firmware/recomp/scripts/homebrew.sh compare $(HOMEBREW_OUT) x86 board

clean:
	rm -rf $(RECOMP_OUT)

# Makefile ends here
