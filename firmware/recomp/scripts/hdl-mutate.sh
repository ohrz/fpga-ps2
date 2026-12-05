#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Mutation tests of the GS HDL units
#  File       : hdl-mutate.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: hdl-mutate.sh UNIT [MUTATION]
#               Each mutation changes the VHDL source of one unit in a copy. The script
#               analyses the copy with GHDL and runs the testbench with the vector file
#               of the unit. A failed run means KILLED: the test finds the error.
#               A passed run means SURVIVED: the test has a gap, or the mutation does
#               not change the behavior.
#               UNIT is one of: gs_addr gif_unpack gs_vertex gs_sprite gs_ztest gs_xfer
#                               gs_ptest gs_blend gs_tri gs_clut gs_texfn gs_pixel gs_line
#                               gs_pcrtc gs_xcopy gs_texture gs_sprite_uv gs_tri_iip
#                               gs_gifdma gs_fbout gs_memarb gs_regs gs_mem
#                               fp32_add fp32_mul fp32_div gs_vtimer gs_top
#                               gs_texlin gs_texlin_addr gs_tri_stq gs_events gs_top_core
#                               gs_pcache gs_core_ovl gs_core_sb gs_texc
#               MUTATION is the name of one mutation. Without it, the script runs all.
#
#               Mutation file: firmware/recomp/hdl/gs/mut/<unit>.mut (plain text)
#                 # comment           a line outside of a block that starts with #
#                 mutation <name>     start of a mutation (name: letters, digits, _ and -)
#                 <<<<                start of the original text
#                 ...                 the original text, one or more lines, exact
#                 ====                separator
#                 ...                 the replacement text, zero or more lines
#                 >>>>                end of the mutation
#               The marker lines are exact. The lines between the markers are literal:
#               the white space counts, a # at the start of a line is text. The original
#               text must occur exactly one time in the unit. Else the mutation is an
#               ERROR. The text of a mutation does not include the last line break, thus
#               a part of a line is possible.
#
#               Result lines: KILLED <name> (<reason>), SURVIVED <name>, ERROR <name> (...).
#               Last line: <unit>: <k> of <n> killed. Exit code 1 if one mutation survives
#               or has an error. The baseline run (unchanged unit) must pass first. Else the
#               script stops with BLOCKED and exit code 2.
#               The script does not change the files of the repository. It checks the
#               sha256 of the unit, of the other VHDL files and of the testbench before
#               and after.
#
#               Environment (defaults follow the layout of make sim):
#                 PLATFORM=zcu106        HDL_OUT=firmware/build/$PLATFORM/recomp/hdl
#                 OUT=$HDL_OUT/mutate    all outputs (one directory for each mutation)
#                 GHDL=<simulator>       default nvc-ghdl.sh if nvc is installed, else ghdl
#                 GHDL_FLAGS=--std=08
#                 MUT_JOBS=4             mutations in parallel
#                 MUT_TIMEOUT=1800       seconds for one analysis and run
#                 MUT_BASELINE=1         0 does not run the baseline
#                 CLUT_LATENCIES="1 2 5" memory latencies of the runs of gs_clut
#                 TEXTURE_LATENCIES="1 2 5" memory latencies of the runs of gs_texture
#                 LIN_VECTORS=<file>     bilinear vector file of gs_texture (LINEAR = true)
#                 VECTORS=<file>         vector file (all units except gif_unpack, gs_gifdma, gs_fbout,
#                                        gs_memarb, gs_regs, gs_mem, gs_pcache, gs_texc and gs_vtimer, which have self-checking
#                                        testbenches)
#                 CORE_OVL="<dir> ..."   runs of gs_core_ovl (mutations of the overlap rule of gs_core,
#                                        list mut/gs_core_ovl.mut): directories of the overlap loop of make sim
#                                        with core_stimulus.txt, ref.mem and ref.ovl (default: 5 of them)
#                 CORE_SB="<dir> ..."    runs of gs_core_sb (mutations of the word scoreboard of gs_core, list
#                                        mut/gs_core_sb.mut): directories of the scoreboard loop of make sim
#                                        (core/sb/f<features>_s<seed>_l<read latency>_p<psm>, default: 5 of them).
#                                        The read latency (RD_LAT) comes from the name. MAX_CLOCKS is
#                                        SB_MAX_CLOCKS (default 2500000): a mutation that stops the pipeline ends
#                                        there.
#                 CORE_RND=<dir>         random dump of gs_events and gs_top_core: core_stimulus.txt,
#                                        ref.ppm and ref.mem (default HDL_OUT/gstopcore/rnd_s1_p00_f31)
#                 GIFDMA_CHAIN="random graph libgs-doublebuffer gskit-alpha"   chain tests of gs_gifdma
#                                        (files gif-<name>.stim and .exp in HDL_OUT, as in make sim)
#                 FP32_MUT_N=50000       vectors of each operation for fp32_add, fp32_mul and fp32_div.
#                                        50000 covers all pairs of the 61 edge values (3721 pairs x 12).
#                                        Without VECTORS, the script makes the vectors with the generator
#                                        $HDL_OUT/fp32/fp32_vectors of make sim (same seed). With VECTORS, it
#                                        takes the first FP32_MUT_N lines of each operation from that file.
#                 STIMULUS=<file> EXPECTED=<file>   gif_unpack (default: gif-random.stim and .exp
#                                        in HDL_OUT, made by make sim from random packets)
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
export LC_ALL=C

PLATFORM=${PLATFORM:-zcu106}
HDL_DIR=firmware/recomp/hdl/gs
HDL_OUT=${HDL_OUT:-firmware/build/$PLATFORM/recomp/hdl}
OUT=${OUT:-$HDL_OUT/mutate}
if command -v nvc > /dev/null; then GHDL=${GHDL:-$root/firmware/recomp/scripts/nvc-ghdl.sh}; else GHDL=${GHDL:-ghdl}; fi
GHDL_FLAGS=${GHDL_FLAGS:---std=08}
MUT_JOBS=${MUT_JOBS:-4}
MUT_TIMEOUT=${MUT_TIMEOUT:-1800}
MUT_BASELINE=${MUT_BASELINE:-1}

usage() { echo "usage: hdl-mutate.sh UNIT [MUTATION] (see the header of the script)" >&2; exit 2; }
[ $# -ge 1 ] && [ $# -le 2 ] || usage
unit=$1
only=${2:-}
mutfile=$HDL_DIR/mut/$unit.mut
[ -f "$mutfile" ] || { echo "ERROR: no mutation file $mutfile"; exit 2; }
command -v "$GHDL" > /dev/null || { echo "ERROR: $GHDL not found"; exit 2; }

# Make an absolute path of a path under the repository
abs() { case $1 in /*) echo "$1" ;; *) echo "$root/$1" ;; esac; }

# For each unit: the VHDL files in the order of analysis (the unit is the file with the
# name of the unit), the testbench and its entity, the generics of the run
others=""           # VHDL files that the unit needs (analysed before the unit)
runs=()             # each element: the generics of one run (the text after "ghdl -r tb")
src=$unit           # name of the mutated file (without .vhd)
all=""              # if set: the whole list of files in the order of analysis
# the files of gs_core without its testbench (the same as CORE_HDL of the Makefile): gs_top contains gs_core
core_units="gif_unpack.vhd gs_addr.vhd gs_vertex.vhd gs_sprite.vhd gs_tri.vhd gs_tri_cov.vhd gs_tri_iip.vhd gs_tri_dda.vhd gs_dda_eval.vhd gs_line.vhd gs_ptest.vhd
            gs_ztest.vhd gs_blend.vhd gs_pixel.vhd gs_tile.vhd gs_xfer.vhd fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd fp32_div.vhd fp32_from_int.vhd
            fp32_to_int.vhd gs_tex.vhd gs_clut.vhd gs_texfn.vhd gs_texlin_addr.vhd gs_texlin.vhd gs_texture.vhd gs_sprite_uv.vhd
            gs_tri_stq.vhd gs_texc.vhd gs_texlane.vhd gs_ttile.vhd gs_core.vhd"
case $unit in
  gs_addr)    tb=gs_addr_tb;    : "${VECTORS:=$HDL_OUT/gs_addr_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gif_unpack) tb=gif_unpack_tb
              : "${STIMULUS:=$HDL_OUT/gif-random.stim}"; : "${EXPECTED:=$HDL_OUT/gif-random.exp}"
              runs=("-gSTIMULUS=$(abs "$STIMULUS") -gEXPECTED=$(abs "$EXPECTED")") ;;
  gs_vertex)  tb=gs_vertex_tb;  : "${VECTORS:=$HDL_OUT/vertex/vertex_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_sprite)  tb=gs_sprite_tb;  : "${VECTORS:=$HDL_OUT/sprite/sprite_vectors.txt}"; others="gs_addr.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_ztest)   tb=gs_ztest_tb;   : "${VECTORS:=$HDL_OUT/ztest/ztest_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_xfer)    tb=gs_xfer_tb;    : "${VECTORS:=$HDL_OUT/xfer/xfer_vectors.txt}"; others="gs_addr.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS") -gGAP=20" "-gVECTORS=$(abs "$VECTORS") -gGAP=0") ;;
  gs_ptest)   tb=gs_ptest_tb;   : "${VECTORS:=$HDL_OUT/ptest/ptest_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_blend)   tb=gs_blend_tb;   : "${VECTORS:=$HDL_OUT/blend/blend_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_tri)     tb=gs_tri_tb;     : "${VECTORS:=$HDL_OUT/tri_big/tri_mut_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_clut)    tb=gs_clut_tb;    : "${VECTORS:=$HDL_OUT/clut/clut_vectors.txt}"; others="gs_addr.vhd"
              runs=(); for lat in ${CLUT_LATENCIES:-1 2 5}; do runs+=("-gVECTORS=$(abs "$VECTORS") -gMEM_LATENCY=$lat"); done ;;
  gs_texfn)   tb=gs_texfn_tb;   : "${VECTORS:=$HDL_OUT/texfn/texfn_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_pixel)   tb=gs_pixel_tb;   : "${VECTORS:=$HDL_OUT/pixel/pixel_vectors.txt}"; others="gs_ptest.vhd gs_ztest.vhd gs_blend.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_line)    tb=gs_line_tb;    : "${VECTORS:=$HDL_OUT/line/line_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_pcrtc)   tb=gs_pcrtc_tb;   : "${VECTORS:=$HDL_OUT/pcrtc/pcrtc_vectors.txt}"; others="gs_addr.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_xcopy)   tb=gs_xcopy_tb;   : "${VECTORS:=$HDL_OUT/xcopy/xcopy_vectors.txt}"; others="gs_addr.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS") -gGAP=0" "-gVECTORS=$(abs "$VECTORS") -gGAP=20") ;;
  gs_texture) tb=gs_texture_tb; : "${VECTORS:=$HDL_OUT/texture/texture_vectors.txt}"; : "${LIN_VECTORS:=$HDL_OUT/texture/texture_lin_vectors.txt}"
              others="gs_addr.vhd gs_tex.vhd gs_clut.vhd gs_texfn.vhd fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd gs_texlin.vhd gs_texlin_addr.vhd"
              runs=(); for lat in ${TEXTURE_LATENCIES:-1 2 5}; do
                runs+=("-gVECTORS=$(abs "$LIN_VECTORS") -gMEM_LATENCY=$lat -gLINEAR=true" "-gVECTORS=$(abs "$VECTORS") -gMEM_LATENCY=$lat")
              done ;;
  gs_texlin)  tb=gs_texlin_tb;  : "${VECTORS:=$HDL_OUT/texlin/texlin_vectors.txt}"; others="fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS") -gGAP_MIN=0" "-gVECTORS=$(abs "$VECTORS") -gGAP_MIN=3") ;;
  gs_texlin_addr) tb=gs_texlin_addr_tb; : "${VECTORS:=$HDL_OUT/texlin/texlin_addr_vectors.txt}"; others="fp32_pkg.vhd fp32_add.vhd gs_addr.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS") -gSPACING=4" "-gVECTORS=$(abs "$VECTORS") -gSPACING=7") ;;
  gs_sprite_uv) tb=gs_sprite_uv_tb; : "${VECTORS:=$HDL_OUT/sprite_uv/sprite_uv_vectors.txt}"; others="gs_addr.vhd gs_tex.vhd fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd fp32_div.vhd fp32_from_int.vhd fp32_to_int.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_tri_stq) tb=gs_tri_stq_tb; : "${VECTORS:=$HDL_OUT/tri_stq/tri_stq_mut_vectors.txt}"; others="fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd fp32_div.vhd fp32_from_int.vhd fp32_to_int.vhd"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  gs_tri_iip) tb=gs_tri_iip_tb; : "${VECTORS:=$HDL_OUT/tri_iip_big/tri_iip_mut_vectors.txt}"
              runs=("-gVECTORS=$(abs "$VECTORS")") ;;
  # the units below have self-checking testbenches: the runs are the configurations of make sim
  gs_gifdma)  tb=gs_gifdma_tb;  others="tb/axi_mem_model.vhd gif_unpack.vhd"
              runs=("" "-gMAX_LAT=0 -gGAP_PCT=0" "-gMAX_LAT=40 -gGAP_PCT=60 -gSEED=5"
                    "-gFIFO_DEPTH=16 -gBURST_LEN=4 -gSEED=7" "-gFIFO_DEPTH=2 -gBURST_LEN=1 -gADDR_W=24 -gSEED=9")
              for name in ${GIFDMA_CHAIN:-random graph libgs-doublebuffer gskit-alpha}; do
                runs+=("-gCHAIN_STIM=$(abs "$HDL_OUT/gif-$name.stim") -gCHAIN_EXP=$(abs "$HDL_OUT/gif-$name.exp")")
              done ;;
  gs_fbout)   tb=gs_fbout_tb;   others="tb/axi_mem_model.vhd"
              runs=("" "-gSEED=2 -gH_REP=2 -gV_REP=2 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMAX_LAT=4 -gGAP_PCT=10 -gIN_GAP_PCT=50"
                    "-gSEED=3 -gMAX_LAT=0 -gGAP_PCT=0 -gIN_GAP_PCT=20 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120"
                    "-gSEED=4 -gMAX_LAT=40 -gGAP_PCT=85 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gALLOW_DROP=2 -gNFRAMES=16 -gSTALL_EN=false"
                    "-gSEED=5 -gMAX_LAT=30 -gGAP_PCT=50 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gLINES=4 -gNFRAMES=30 -gALLOW_DROP=1 -gSTALL_EN=false"
                    "-gSEED=6 -gMAX_LAT=40 -gGAP_PCT=85 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gNFRAMES=16 -gSTALL_MIN=100"
                    "-gSEED=7 -gMAX_LAT=30 -gGAP_PCT=50 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gLINES=4 -gNFRAMES=30 -gMIN_ROW=0 -gSTALL_MIN=100"
                    "-gSEED=8 -gH_REP=2 -gV_REP=2 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMAX_LAT=0 -gGAP_PCT=0 -gMIN_ROW=0 -gLINES=2 -gSTALL_MIN=100"
                    "-gSEED=9 -gLINES=1 -gMAX_LAT=8 -gGAP_PCT=30 -gMIN_ROW=0 -gNFRAMES=24 -gSTALL_MIN=100"
                    "-gSEED=10 -gAW_Q=8 -gMAX_LAT=0 -gGAP_PCT=0 -gMIN_ROW=0 -gH_REP=2 -gV_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gNFRAMES=24 -gRATE_CHECK=true"
                    "-gSEED=11 -gAW_Q=4 -gMAX_LAT=20 -gGAP_PCT=30 -gMIN_ROW=0 -gIN_GAP_PCT=10 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gNFRAMES=30 -gSTALL_MIN=100"
                    "-gSEED=12 -gAW_Q=8 -gMAX_LAT=0 -gGAP_PCT=0 -gMAX_BEATS=1 -gAW_AHEAD=3 -gMIN_ROW=0 -gNFRAMES=20 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gRATE_CHECK=true"
                    "-gSEED=13 -gAW_Q=2 -gMAX_LAT=6 -gGAP_PCT=20 -gMAX_BEATS=3 -gAW_AHEAD=1 -gH_REP=2 -gV_REP=2 -gLINES=3 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMIN_ROW=0 -gNFRAMES=24 -gSTALL_MIN=100"
                    "-gSEED=14 -gAW_Q=8 -gMAX_LAT=40 -gGAP_PCT=60 -gMAX_BEATS=7 -gAW_AHEAD=16 -gLINES=4 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gMIN_ROW=0 -gNFRAMES=30 -gSTALL_MIN=100"
                    "-gSEED=15 -gAW_Q=4 -gMAX_LAT=30 -gGAP_PCT=50 -gFB_W=640 -gFB_H=448 -gSTRIDE_BYTES=2560 -gLINES=4 -gNFRAMES=30 -gMIN_ROW=0 -gALLOW_DROP=1 -gSTALL_EN=false"
                    "-gSEED=16 -gAW_Q=8 -gMAX_LAT=0 -gGAP_PCT=0 -gH_REP=2 -gFB_W=1280 -gFB_H=384 -gSTRIDE_BYTES=5120 -gMAX_BEATS=256 -gAW_AHEAD=2 -gMIN_ROW=0 -gNFRAMES=24 -gALLOW_DROP=1 -gSTALL_EN=false"
                    "-gSEED=17 -gW_BEFORE_AW=true"
                    "-gSEED=18 -gW_BEFORE_AW=true -gMAX_LAT=4 -gGAP_PCT=50 -gMAX_BEATS=1 -gAW_AHEAD=1 -gLINES=3 -gMIN_ROW=0 -gNFRAMES=20"
                    "-gSEED=19 -gW_BEFORE_AW=true -gMAX_LAT=0 -gGAP_PCT=0 -gH_REP=2 -gV_REP=2 -gFB_W=1024 -gFB_H=300 -gSTRIDE_BYTES=4096 -gMAX_BEATS=256 -gAW_AHEAD=2 -gMIN_ROW=0") ;;
  gs_memarb)  tb=gs_memarb_tb;  others="gs_addr.vhd gs_mem.vhd tb/axi_mem_model.vhd"
              runs=(); for c in "1 true 12 30 16 16 2000" "2 true 40 60 4 4 1500" "3 true 3 10 2 1 1500" "1 false 12 30 16 16 300" "3 false 40 60 8 8 300"; do
                set -- $c
                runs+=("-gSEED=$1 -gUSE_MODEL=$2 -gMAX_LAT=$3 -gGAP_PCT=$4 -gTAG_DEPTH=$5 -gSTARVE_LIMIT=$6 -gN_REQ=$7")
              done ;;
  gs_regs)    tb=gs_regs_tb
              runs=("") ;;
  gs_vtimer)  tb=gs_vtimer_tb
              runs=("" "-gEXT_INVERT=true -gSEED=3 -gNTSC_PROG_LINES=262 -gPAL_PROG_LINES=312 -gCNT_W=16 -gN_FIELDS=100") ;;
  # gs_top: 7 configurations of make sim, the fast ones first. The testbench reads the vector file of gs_pcrtc.
  gs_top)     tb=gs_top_tb;     : "${VECTORS:=$HDL_OUT/pcrtc/pcrtc_vectors.txt}"
              others="$core_units gs_regs.vhd gs_gifdma.vhd gs_memarb.vhd gs_mem.vhd gs_pstore.vhd gs_pcache.vhd gs_pcrtc.vhd
                      gs_fbout.vhd gs_vtimer.vhd gs_events.vhd tb/axi_mem_model.vhd"
              g="-gVECTORS=$(abs "$VECTORS")"
              runs=("$g -gSEED=3 -gMAX_LAT=0 -gGAP_PCT=0 -gFB_LAT=0 -gFB_GAP_PCT=0 -gGIF_LAT=0 -gGIF_GAP_PCT=0 -gSINK_GAP_PCT=0 -gCORE_BUSY=0 -gHOST_EVERY=0 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0"
                    "$g -gSEED=3 -gMAX_LAT=0 -gGAP_PCT=0 -gFB_LAT=0 -gFB_GAP_PCT=0 -gGIF_LAT=0 -gGIF_GAP_PCT=0 -gSINK_GAP_PCT=0 -gCORE_BUSY=0 -gHOST_EVERY=0 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0 -gSTALL_EN=false"
                    "$g -gSEED=4 -gH_REP=2 -gFB_W=1280 -gSTRIDE_BYTES=5120 -gMAX_LAT=4 -gGAP_PCT=10 -gFB_LAT=4 -gFB_GAP_PCT=10 -gFRAME_STEP=17 -gFIRST_FRAME=3 -gMAX_FRAMES=8 -gALWAYS_FROM=0"
                    "$g -gSEED=6 -gH_REP=2 -gV_REP=2 -gFB_W=1280 -gSTRIDE_BYTES=5120 -gMAX_LAT=0 -gGAP_PCT=0 -gFB_LAT=0 -gFB_GAP_PCT=40 -gFRAME_STEP=14 -gMAX_FRAMES=20 -gALWAYS_FROM=0 -gSTALL_MIN=1000"
                    "$g -gSEED=2 -gMAX_LAT=24 -gGAP_PCT=50 -gFB_LAT=24 -gFB_GAP_PCT=50 -gGIF_LAT=24 -gGIF_GAP_PCT=50 -gSINK_GAP_PCT=60 -gGIF_BURST=4 -gGIF_FIFO=8 -gHOST_EVERY=1 -gSET_BITS=4 -gFRAME_STEP=11 -gFIRST_FRAME=4 -gMAX_FRAMES=10 -gALWAYS_FROM=0"
                    "$g -gSEED=5 -gVT_ENABLE=true -gVT_CLK_HZ=1000000 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0"
                    "$g -gSEED=1"
                    "$g -gSEED=7 -gMEM_ONCHIP=true -gPC_NU=6 -gPC_NBR=2 -gMAX_LAT=12 -gGAP_PCT=30 -gFRAME_STEP=9 -gFIRST_FRAME=2 -gMAX_FRAMES=12 -gALWAYS_FROM=0") ;;
  # gs_pcache: the 6 configurations of make sim. Configuration 5 has the full size (384 + 64 frames).
  gs_pcache)  tb=gs_pcache_tb;  others="tb/axi_mem_model.vhd gs_pstore.vhd"
              runs=("" "-gSEED=2 -gMAX_LAT=0 -gGAP_PCT=0 -gNB=4 -gRD_PIPE=0"
                    "-gSEED=3 -gMAX_LAT=40 -gGAP_PCT=60 -gNB=8 -gRD_PIPE=2 -gNU=6 -gNBR=0 -gNP_HOT=20"
                    "-gSEED=4 -gW_BEFORE_AW=true -gW_DELAY=0 -gNB=16 -gRD_PIPE=3 -gNU=0 -gNBR=3"
                    "-gSEED=6 -gNU=2 -gNBR=0 -gNB=2 -gRD_PIPE=4 -gNP_HOT=5 -gMAX_LAT=24 -gGAP_PCT=50"
                    "-gSEED=5 -gNU=384 -gNBR=64 -gNB=4 -gRD_PIPE=1 -gNP_HOT=512 -gSCALE=200") ;;
  # gs_texc: the 4 configurations of make sim (latency, ready, i_go, writes and the number of sets change)
  gs_texc)    tb=gs_texc_tb
              runs=("" "-gSET_BITS=2 -gSEED=2 -gMAX_LAT=0" "-gSEED=3 -gMIN_LAT=3 -gMAX_LAT=20 -gRDY_PCT=40 -gGO_PCT=50"
                    "-gSEED=4 -gSET_BITS=7 -gRDY_PCT=100 -gIN_PCT=100 -gGO_PCT=100 -gWR_PCT=30") ;;
  gs_mem)     tb=gs_mem_tb;     others="gs_addr.vhd tb/axi_mem_model.vhd"
              runs=(); for c in "1 12 30 6 100 false 32" "2 0 0 6 30 false 32" "3 40 60 4 30 false 32" "4 12 30 6 30 true 32" "5 0 0 4 30 true 0"; do
                set -- $c
                runs+=("-gSEED=$1 -gMAX_LAT=$2 -gGAP_PCT=$3 -gSET_BITS=$4 -gSCALE=$5 -gW_BEFORE_AW=$6 -gW_DELAY=$7")
              done ;;
  # fp32: the testbench has one instance of each unit. The run uses FP32_MUT_N lines of the operations of the
  # unit (the file is made in the run directory). The other operations have no vector (ALL_OPS=false).
  fp32_add|fp32_mul|fp32_div)
              tb=fp32_tb;       : "${FP32_MUT_N:=50000}"
              if [ -n "${VECTORS:-}" ]; then
                [ -f "$VECTORS" ] || { echo "BLOCKED: input file $VECTORS missing"; exit 2; }
              else
                [ -x "$HDL_OUT/fp32/fp32_vectors" ] || { echo "BLOCKED: generator $HDL_OUT/fp32/fp32_vectors missing (run make sim)"; exit 2; }
              fi
              others="fp32_pkg.vhd fp32_add.vhd fp32_mul.vhd fp32_div.vhd fp32_from_int.vhd fp32_to_int.vhd"
              others=" $others "; others=${others/ $unit.vhd / }
              case $unit in fp32_add) fp32_ops="AS" ;; fp32_mul) fp32_ops="M" ;; *) fp32_ops="D" ;; esac
              fp32_file=$(abs "$OUT")/$unit/fp32_ops.txt
              runs=("-gVECTORS=$fp32_file -gALL_OPS=false") ;;
  gs_core_ovl)
              # gs_core alone (gs_core_tb). Each run is a dump of core_random with FEATURES bit 6. The testbench
              # compares the whole memory with the CPU GS (REFMEM) and the counter of the rule with the model (OVL_PRIMS).
              tb=gs_core_tb; src=gs_core
              all="$core_units tb/gs_core_tb.vhd"
              : "${CORE_OVL:=$HDL_OUT/core/ovl/f64_s1_p00 $HDL_OUT/core/ovl/f64_s1_p02 $HDL_OUT/core/ovl/f64_s2_p01 $HDL_OUT/core/ovl/f64_s2_p0A $HDL_OUT/core/ovl/f113_s1_p00}"
              runs=()
              for c in $CORE_OVL; do
                [ -f "$c/ref.ovl" ] || { echo "BLOCKED: input file $c/ref.ovl missing (run make sim)"; exit 2; }
                runs+=("-gSTIM=$(abs "$c/core_stimulus.txt") -gREFMEM=$(abs "$c/ref.mem") -gOVL_PRIMS=$(cat "$c/ref.ovl") -gMEM_READY=1")
              done ;;
  gs_core_sb)
              # gs_core alone (gs_core_tb). Each run is a dump of core_random with FEATURES bit 7 (directed cases of
              # the word scoreboard). The testbench compares the whole memory with the CPU GS (REFMEM).
              tb=gs_core_tb; src=gs_core
              all="$core_units tb/gs_core_tb.vhd"
              : "${CORE_SB:=$HDL_OUT/core/sb/f192_s1_l2_p00 $HDL_OUT/core/sb/f192_s2_l24_p02 $HDL_OUT/core/sb/f192_s2_l24_p00 $HDL_OUT/core/sb/f209_s1_l24_p01 $HDL_OUT/core/sb/f241_s2_l2_p0A}"
              runs=()
              for c in $CORE_SB; do
                [ -f "$c/ref.ovl" ] || { echo "BLOCKED: input file $c/ref.ovl missing (run make sim)"; exit 2; }
                lat=${c##*_l}; lat=${lat%%_*}
                runs+=("-gSTIM=$(abs "$c/core_stimulus.txt") -gREFMEM=$(abs "$c/ref.mem") -gOVL_PRIMS=$(cat "$c/ref.ovl") -gMEM_READY=1 -gRD_LAT=$lat -gMAX_CLOCKS=${SB_MAX_CLOCKS:-2500000}")
              done ;;
  gs_events|gs_top_core)
              # gs_top with CORE_EN = true. The stimulus is a random dump with the features 31. The testbench
              # compares the display picture, the whole DDR memory, the events, the flags and the port protocol.
              tb=gs_top_core_tb
              [ $unit = gs_top_core ] && src=gs_top
              : "${CORE_RND:=$HDL_OUT/gstopcore/rnd_s1_p00_f31}"
              all="$core_units gs_regs.vhd gs_gifdma.vhd gs_memarb.vhd gs_mem.vhd gs_pstore.vhd gs_pcache.vhd gs_pcrtc.vhd
                   gs_fbout.vhd gs_vtimer.vhd gs_events.vhd gs_top.vhd tb/axi_mem_model.vhd tb/gs_top_core_tb.vhd"
              # the second run has the GS memory on chip (gs_pcache with the default size: about 4 million clocks.
              # With 6 + 2 frames the run needs more than 6 million clocks, the miss path has tests in gs_top and gs_pcache)
              cr="-gSTIM=$(abs "$CORE_RND/core_stimulus.txt") -gREFPPM=$(abs "$CORE_RND/ref.ppm") -gREFMEM=$(abs "$CORE_RND/ref.mem") -gMAX_CLOCKS=6000000"
              runs=("$cr -gSEED=1" "$cr -gSEED=2 -gMEM_ONCHIP=true") ;;
  *) echo "ERROR: unknown unit $unit"; exit 2 ;;
esac
tbfile=$HDL_DIR/tb/$tb.vhd
[ -f "$tbfile" ] || { echo "ERROR: $tbfile missing"; exit 2; }
needed=()
if [ -n "$all" ]; then
  for f in $all; do needed+=("$HDL_DIR/$f"); done
else
  for f in $others; do needed+=("$HDL_DIR/$f"); done
  needed+=("$HDL_DIR/$src.vhd" "$tbfile")
fi
for run in "${runs[@]}"; do
  for w in $run; do
    [ "${w#*=}" = "${fp32_file:-}" ] && continue   # made later in the run directory
    case $w in -gVECTORS=*|-gSTIMULUS=*|-gEXPECTED=*|-gSTIM=*|-gCHAIN_STIM=*|-gCHAIN_EXP=*)
      [ -f "${w#*=}" ] || { echo "BLOCKED: input file ${w#*=} missing (run make sim)"; exit 2; } ;;
    esac
  done
done
# ---- the mutation file: names and apply ----------------------------------------------
# mutpy list FILE            prints the names
# mutpy apply FILE NAME SRC DST   writes DST, exit 1 with a message if the text is not found one time
mutpy() {
python3 -I -c '
import sys
cmd, path = sys.argv[1], sys.argv[2]
muts, cur, state = [], None, 0
for n, line in enumerate(open(path, encoding="utf-8").read().split("\n"), 1):
    if state == 0:
        if line.startswith("mutation "):
            cur = {"name": line[9:].strip(), "o": [], "r": []}; state = 1
        elif line.strip() == "" or line.startswith("#"):
            pass
        else:
            sys.exit("%s:%d: text outside of a mutation" % (path, n))
    elif state == 1:
        if line != "<<<<": sys.exit("%s:%d: <<<< expected" % (path, n))
        state = 2
    elif state == 2:
        if line == "====": state = 3
        else: cur["o"].append(line)
    elif state == 3:
        if line == ">>>>": muts.append(cur); state = 0
        else: cur["r"].append(line)
if state != 0: sys.exit("%s: incomplete mutation at the end" % path)
names = [m["name"] for m in muts]
if len(set(names)) != len(names): sys.exit("%s: duplicate name" % path)
if cmd == "list":
    print("\n".join(names))
else:
    m = [m for m in muts if m["name"] == sys.argv[3]][0]
    src = open(sys.argv[4], encoding="utf-8").read()
    o, r = "\n".join(m["o"]), "\n".join(m["r"])
    k = src.count(o)
    if o == "" or k != 1: sys.exit("original text found %d times (must be 1)" % k)
    if o == r: sys.exit("original and replacement are equal")
    open(sys.argv[5], "w", encoding="utf-8").write(src.replace(o, r))
' "$@"
}

mapfile -t names < <(mutpy list "$mutfile")
if [ -n "$only" ]; then
  found=0; for n in "${names[@]}"; do [ "$n" = "$only" ] && found=1; done
  [ $found = 1 ] || { echo "ERROR: no mutation $only in $mutfile"; exit 2; }
  names=("$only")
fi
[ ${#names[@]} -gt 0 ] || { echo "ERROR: no mutation in $mutfile"; exit 2; }

# ---- checksums of the files that the script must not change ----------------------------
sums() { sha256sum "${needed[@]}" "$mutfile"; }
sums_before=$(sums)

outdir=$(abs "$OUT")/$unit
rm -rf "$outdir"
mkdir -p "$outdir"
if [ -n "${fp32_ops:-}" ]; then
  fp32_src=${VECTORS:-$outdir/fp32_all.txt}
  if [ -z "${VECTORS:-}" ]; then
    "$(abs "$HDL_OUT/fp32/fp32_vectors")" "$fp32_src" "$FP32_MUT_N" > "$outdir/fp32_vectors.log" 2>&1 \
      || { echo "BLOCKED: the vector generator failed (log $OUT/$unit/fp32_vectors.log)"; exit 2; }
  fi
  : > "$fp32_file"
  for ((i = 0; i < ${#fp32_ops}; i++)); do
    grep -m "$FP32_MUT_N" "^${fp32_ops:$i:1} " "$fp32_src" >> "$fp32_file" || true
  done
  [ -z "${VECTORS:-}" ] && rm -f "$fp32_src"
  [ -s "$fp32_file" ] || { echo "BLOCKED: no vector of the operations $fp32_ops"; exit 2; }
fi

# run_case DIR UNIT_FILE: analysis, elaboration and all runs in DIR. Result: DIR/status
# (PASS, FAIL or ERROR) and DIR/reason. The log is DIR/run.log.
run_case() {
  local d=$1 ufile=$2 f run rc=0 files=() w
  mkdir -p "$d"
  for f in "${needed[@]}"; do
    case $f in */$src.vhd) files+=("$ufile") ;; *) files+=("$(abs "$f")") ;; esac
  done
  : > "$d/run.log"
  if ! (cd "$d" && timeout "$MUT_TIMEOUT" "$GHDL" -a $GHDL_FLAGS "${files[@]}") >> "$d/run.log" 2>&1; then
    echo ERROR > "$d/status"; echo "analysis failed: $(grep -m1 -E 'error' "$d/run.log" | cut -c1-110)" > "$d/reason"; return
  fi
  # gs_pcrtc_tb opens the vector file at elaboration with the default name: link it into the run directory
  if [ "$unit" = gs_pcrtc ] || [ "$unit" = gs_top ]; then ln -sf "$(abs "$VECTORS")" "$d/pcrtc_vectors.txt"; fi
  if ! (cd "$d" && timeout "$MUT_TIMEOUT" "$GHDL" -e $GHDL_FLAGS "$tb") >> "$d/run.log" 2>&1; then
    echo ERROR > "$d/status"; echo "elaboration failed" > "$d/reason"; return
  fi
  local ri=0
  for run in "${runs[@]}"; do
    ri=$((ri + 1))
    echo "== ghdl -r $tb $run" >> "$d/run.log"
    rc=0
    (cd "$d" && timeout "$MUT_TIMEOUT" "$GHDL" -r $GHDL_FLAGS "$tb" $run) >> "$d/run.log" 2>&1 || rc=$?
    if [ $rc -ne 0 ]; then
      echo FAIL > "$d/status"
      if [ $rc -eq 124 ]; then echo "timeout" > "$d/reason"
      else
        local why
        why=$(grep -m1 -E 'FAIL|mismatch|error|Assertion|assertion|\*\* (Failure|Error|Fatal)' "$d/run.log" | sed 's/^.*(report [a-z]*): //; s/^\*\* [A-Za-z]*: //' | cut -c1-100 || true)
        case $run in *-gGAP=*) why="$why [GAP=${run##*GAP=}]" ;; *-gMEM_LATENCY=*) why="$why [MEM_LATENCY=${run##*MEM_LATENCY=}]" ;; esac
        case $unit in
          gs_gifdma|gs_fbout|gs_memarb|gs_regs|gs_mem|gs_pcache|gs_texc|gs_vtimer|gs_top|fp32_*)
            # these testbenches report a failure with a message: prefer it to a warning of the library
            w2=$(grep -m1 -E '\((report|assertion) (failure|error)\): |^\*\* (Failure|Error): ' "$d/run.log" | sed 's/^.*(\(report\|assertion\) [a-z]*): //; s/^\*\* [A-Za-z]*: [0-9a-z+]*: //' | cut -c1-100 || true)
            [ -z "$w2" ] || why=$w2
            case $unit in gs_regs|fp32_*) ;; *) why="$why [run $ri]" ;; esac ;;
        esac
        echo "${why:-exit code $rc}" > "$d/reason"
      fi
      return
    fi
  done
  echo PASS > "$d/status"; echo "" > "$d/reason"
}

start=$(date +%s)
if [ "$MUT_BASELINE" = 1 ]; then
  run_case "$outdir/baseline" "$(abs "$HDL_DIR/$src.vhd")"
  if [ "$(cat "$outdir/baseline/status")" != PASS ]; then
    echo "BLOCKED: baseline of $unit does not pass: $(cat "$outdir/baseline/reason") (log $OUT/$unit/baseline/run.log)"
    exit 2
  fi
  echo "baseline $unit: PASS ($(( $(date +%s) - start )) s)"
fi

# ---- the mutations ----------------------------------------------------------------------
for name in "${names[@]}"; do
  (
    d=$outdir/$name
    mkdir -p "$d"
    if ! msg=$(mutpy apply "$mutfile" "$name" "$(abs "$HDL_DIR/$src.vhd")" "$d/$src.vhd" 2>&1); then
      echo ERROR > "$d/status"; echo "cannot apply: $msg" > "$d/reason"
    else
      run_case "$d" "$d/$src.vhd"
    fi
  ) &
  while [ "$(jobs -rp | wc -l)" -ge "$MUT_JOBS" ]; do wait -n || true; done
done
wait

killed=0; bad=0
for name in "${names[@]}"; do
  d=$outdir/$name
  case $(cat "$d/status") in
    FAIL)  echo "KILLED $name ($(cat "$d/reason"))"; killed=$((killed + 1)) ;;
    PASS)  echo "SURVIVED $name"; bad=1 ;;
    *)     echo "ERROR $name ($(cat "$d/reason"))"; bad=1 ;;
  esac
done
echo "$unit: $killed of ${#names[@]} killed ($(( $(date +%s) - start )) s)"

sums_after=$(sums)
if [ "$sums_before" != "$sums_after" ]; then
  echo "ERROR: a source file changed during the run"; exit 2
fi
[ $bad = 0 ] || exit 1
exit 0
