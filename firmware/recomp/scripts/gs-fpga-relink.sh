#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Link the homebrew programs again with the runtime of the FPGA GS backend
#  File       : gs-fpga-relink.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: gs-fpga-relink.sh ARCH OUT SRC RUNTIME CXX SAMPLE...
#               FLOW=recomp make relink (PLAN M6c). For each SAMPLE (a name of make homebrew,
#               for example gskit-basic): link host/main.cpp of the fork SRC, the libps2game.a of
#               the homebrew build (SRC/build/native-hb-ARCH-SAMPLE) and the runtime library
#               RUNTIME (built with PS2_GS_FPGA_DIR) into OUT/ARCH/ps2run-SAMPLE.
#               The game is not recompiled. The program has no window (no SDL, no WebGPU).
#               If the fork has host/alsa_out.cpp (PLAN M7), the script also compiles the ALSA
#               sound of the run without a window (alsa_out.cpp, alsa_pcm.cpp, stretch.cpp)
#               with PS2_ALSA, as the CMake target ps2run on Linux.
#               CXX is the compiler command (clang++ for x86, cxx-aarch64.sh for aarch64).
#               One line for each sample: PASS, FAIL or NOT RUN (no homebrew build).
#               Exit code 1 if a link fails.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -uo pipefail
[ $# -ge 6 ] || { echo "usage: gs-fpga-relink.sh ARCH OUT SRC RUNTIME CXX SAMPLE..." >&2; exit 2; }
arch=$1
out=$2/$1
src=$3
runtime=$4
cxx=$5
shift 5
[ -f "$runtime" ] || { echo "FAIL relink $arch: no runtime library $runtime"; exit 1; }
mkdir -p "$out"
host_units=()
defs=()
[ -f "$src/host/alsa_out.cpp" ] && host_units=(alsa_out alsa_pcm stretch) && defs=(-DPS2_ALSA)
# shellcheck disable=SC2086  # CXX can be a command with options
$cxx -O3 -DNDEBUG -std=gnu++20 "${defs[@]}" -isystem "$src/runtime/include" -c "$src/host/main.cpp" -o "$out/main.o" \
    > "$out/main.log" 2>&1 || { echo "FAIL relink $arch: main.cpp (log $out/main.log)"; exit 1; }
objs=("$out/main.o")
for u in "${host_units[@]}"; do
    # shellcheck disable=SC2086
    $cxx -O3 -DNDEBUG -std=gnu++20 -c "$src/host/$u.cpp" -o "$out/$u.o" > "$out/$u.log" 2>&1 ||
        { echo "FAIL relink $arch: $u.cpp (log $out/$u.log)"; exit 1; }
    objs+=("$out/$u.o")
done
rc=0
for s in "$@"; do
    game=$src/build/native-hb-$arch-$s/libps2game.a
    if [ ! -f "$game" ]; then
        echo "NOT RUN relink $arch $s: no $game (make homebrew)"
        continue
    fi
    # shellcheck disable=SC2086
    if $cxx -O3 "${objs[@]}" "$game" "$runtime" -ldl -lpthread -lm -o "$out/ps2run-$s" > "$out/$s.log" 2>&1; then
        echo "PASS relink $arch $s: $out/ps2run-$s"
    else
        echo "FAIL relink $arch $s (log $out/$s.log)"
        rc=1
    fi
done
exit $rc
