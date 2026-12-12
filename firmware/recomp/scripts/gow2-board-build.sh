#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Reproducible build of the GoW2 board program (ps2run for aarch64)
#  File       : gow2-board-build.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-12-05
# ----------------------------------------------------------------------------------
# Usage: gow2-board-build.sh <units dir> <build dir> gen|use [profile] [cmake option ...]
#   gen      instrumented build (IR level profile, RECOMP_PGO_IR=1)
#   use      optimized build with the profile
# The compiler is clang 20 of recomp/clang20 (make it with clang20.sh) with the calling convention preserve_none
# (-DPS2_PRESERVE_NONE=ON, the units need eerecomp --unit-cc, KNOWLEDGE K315, K318). Make the profile with
# recomp/clang20/bin/llvm-profdata-20.
# Environment for a different clang: RECOMP_CC and RECOMP_CXX, RECOMP_PGO_RD (resource dir with the aarch64 profile
# runtime of this clang, see pgo-rt.sh) and RECOMP_PRESERVE_NONE (ON or OFF). For clang 18: RECOMP_CC=clang-18
# RECOMP_CXX=clang++-18 RECOMP_PGO_RD=<recomp>/pgo/rd RECOMP_PRESERVE_NONE=OFF.
# The units come from eerecomp (README, section "Hot and slow functions of the units").
# Keep the units, the profile and the build dir in firmware/build, not in a scratch folder.
# The script writes <build dir>/build.cmd with the full command, and the cmake and ninja logs.
# The configuration is always fresh (cmake --fresh): the PGO flags go into CMAKE_CXX_FLAGS of the cache (toolchain file),
# thus a second configuration of the same build dir keeps the old profile (KNOWLEDGE K300).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
units="$(realpath "$1")"; out="$(realpath -m "$2")"; mode="$3"; profile="${4:-}"
extra=("${@:5}")
fork="$repo/_Checkouts/ps2-native-recomp"
recomp="$repo/firmware/build/zcu106/recomp"
export RECOMP_SYSROOT="$recomp/sysroot"
export RECOMP_LD="${RECOMP_LD:-/opt/Xilinx/2025.2/Vivado/gnu/aarch64/lin/aarch64-linux/bin/aarch64-linux-gnu-ld}"
export RECOMP_CPU=cortex-a53
[ -f "$units/table.cpp" ] || { echo "no units in $units" >&2; exit 1; }
clang20="$recomp/clang20"
cc="${RECOMP_CC:-$clang20/bin/clang-20}"; cxx="${RECOMP_CXX:-$clang20/bin/clang++-20}"
command -v "$cxx" > /dev/null || { echo "no compiler $cxx: run firmware/recomp/scripts/clang20.sh" >&2; exit 1; }
case "$mode" in
    gen) pgo=(-DRECOMP_PGO_GEN="${RECOMP_PGO_RD:-$clang20/rd}" -DRECOMP_PGO_IR=1) ;;
    use) [ -f "$profile" ] || { echo "no profile $profile" >&2; exit 1; }
         pgo=(-DRECOMP_PGO_USE="$(realpath "$profile")") ;;
    *) echo "mode gen or use" >&2; exit 2 ;;
esac
mkdir -p "$out"
cmd=(cmake --fresh -G Ninja -S "$fork" -B "$out" -DCMAKE_BUILD_TYPE=Release
     -DCMAKE_TOOLCHAIN_FILE="$repo/firmware/recomp/cmake/aarch64-linux-gnu.cmake"
     -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$cxx" -DPS2_PRESERVE_NONE="${RECOMP_PRESERVE_NONE:-ON}"
     -DPS2_GENERATED="$units" -DRECOMP_RAM_HOST=0
     -DPS2_GS_FPGA_DIR="$repo/firmware/recomp/tools/gsfpga" -DPS2_GS_REGS_DIR="$repo/firmware/recomp/hdl/gs"
     -DPS2_WGPU_DIR="$recomp/sysroot/no-wgpu" "${pgo[@]}" "${extra[@]}")
{ echo "fork $(git -C "$fork" rev-parse --short HEAD)$(git -C "$fork" diff --quiet || echo ' (changed)')"; printf '%q ' "${cmd[@]}"; echo; } > "$out/build.cmd"
"${cmd[@]}" > "$out/cmake.log" 2>&1
ninja -C "$out" ps2run > "$out/ninja.log" 2>&1
ls -l "$out/ps2run"
