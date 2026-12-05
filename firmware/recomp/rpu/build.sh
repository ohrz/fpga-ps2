#!/usr/bin/env bash
# ----------------------------------------------------------------------------------
#  Title      : Build of the RPU files of steps RP0 and RP2 (firmware, A53 programs, overlay)
#  File       : build.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-24
# ----------------------------------------------------------------------------------
#  Description: build.sh [OUT]
#               Makes in OUT (default firmware/build/zcu106/rpu):
#                 r0.elf           firmware of R5F core 0 (armr5-none-eabi-gcc of Vitis)
#                 r0host           A53 program (clang-18, sysroot of the board)
#                 zcu106-rpu.dtbo  overlay of the R5F cluster
#               With RP2_GAME=<game> also (the game must have generated/<game>/iop_blocks.cpp
#               in the fork, the files contain code of the game and stay in OUT):
#                 rp2/rp2.bin      replay program of the R5F (raw binary at 0x70000000)
#                 rp2/iop_replay   replay program of the A53 (aarch64 Linux)
#               Environment: XILINX_GNU (default /opt/Xilinx/2025.2/gnu),
#               RECOMP_SYSROOT (default firmware/build/zcu106/recomp/sysroot),
#               RECOMP_LD (default $XILINX_GNU/aarch64/lin/aarch64-linux/bin/aarch64-linux-gnu-ld),
#               FORK (default _Checkouts/ps2-native-recomp).
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
src=$root/firmware/recomp/rpu
OUT=${1:-$root/firmware/build/zcu106/rpu}
XILINX_GNU=${XILINX_GNU:-/opt/Xilinx/2025.2/gnu}
R5_CC=$XILINX_GNU/armr5/lin/gcc-arm-none-eabi/bin/armr5-none-eabi-gcc
RECOMP_SYSROOT=${RECOMP_SYSROOT:-$root/firmware/build/zcu106/recomp/sysroot}
RECOMP_LD=${RECOMP_LD:-$XILINX_GNU/aarch64/lin/aarch64-linux/bin/aarch64-linux-gnu-ld}

die() { echo "build.sh: $*" >&2; exit 1; }
[ -x "$R5_CC" ] || die "$R5_CC not found (set XILINX_GNU)"
[ -d "$RECOMP_SYSROOT" ] || die "$RECOMP_SYSROOT missing (FLOW=recomp make sysroot)"
mkdir -p "$OUT"

"$R5_CC" -mcpu=cortex-r5 -mfpu=vfpv3-d16 -mfloat-abi=hard -marm -O2 -ffreestanding -nostdlib \
    -fno-builtin -Wall -Wextra -Wl,--build-id=none -T "$src/r0/link.ld" -o "$OUT/r0.elf" \
    "$src/r0/start.S" "$src/r0/main.c" -lgcc
clang-18 --target=aarch64-linux-gnu --sysroot="$RECOMP_SYSROOT" -mcpu=cortex-a53 -O2 -Wall \
    --ld-path="$RECOMP_LD" -L"$RECOMP_SYSROOT/ldscripts" -o "$OUT/r0host" "$src/r0/r0host.c"
dtc -@ -q -I dts -O dtb -o "$OUT/zcu106-rpu.dtbo" "$root/firmware/recomp/dts/zcu106-rpu.dtso"
echo "build.sh: $OUT/r0.elf, $OUT/r0host, $OUT/zcu106-rpu.dtbo"

[ -n "${RP2_GAME:-}" ] || exit 0
FORK=${FORK:-$root/_Checkouts/ps2-native-recomp}
blocks=$FORK/generated/$RP2_GAME/iop_blocks.cpp
[ -f "$blocks" ] || die "$blocks missing (scripts/iop_aot.py of the fork)"
[ -f "$FORK/host/iop_replay/replay_core.cpp" ] || die "the fork has no host/iop_replay (branch exp/rp2-iop-replay)"
R5_CXX=${R5_CC%gcc}g++
R5_OBJCOPY=${R5_CC%gcc}objcopy
o=$OUT/rp2
mkdir -p "$o"
python3 "$FORK/host/iop_replay/gen_interp.py" "$FORK/runtime/src/iop/cpu.cpp" "$o/interp.inc"
python3 "$FORK/host/iop_replay/gen_spu2.py" "$FORK/runtime/src/iop/spu2.cpp" "$o/spu2_render.inc"
inc=(-I "$FORK/runtime/include" -I "$FORK/host/iop_replay" -I "$o")
# -fno-short-enums: the SPU2 state of the log has the layout of the host (an enum has 4 bytes there).
# No -ffreestanding, and -munaligned-access (SCTLR.A is 0): else each std::memcpy of a load, a store or a code check
# is a call.
r5=(-mcpu=cortex-r5 -mfpu=vfpv3-d16 -mfloat-abi=hard -marm -munaligned-access -O2 -std=c++20 -fno-exceptions -fno-rtti -fno-short-enums
    -fno-threadsafe-statics -fno-use-cxa-atexit "${inc[@]}")
"$R5_CXX" "${r5[@]}" -Wall -Wextra -c -o "$o/core.o" "$FORK/host/iop_replay/replay_core.cpp"
"$R5_CXX" "${r5[@]}" -Wall -Wextra -c -o "$o/spu2core.o" "$FORK/host/iop_replay/spu2_replay_core.cpp"
"$R5_CXX" "${r5[@]}" -Wall -Wextra -c -o "$o/main.o" "$src/rp2/main_r5f.cpp"
"$R5_CXX" "${r5[@]}" -c -o "$o/blocks.o" "$blocks"
"$R5_CXX" "${r5[@]}" -nostdlib -Wl,--build-id=none -Wl,--no-enum-size-warning -T "$src/rp2/link.ld" -o "$o/rp2.elf" \
    "$o/main.o" "$o/core.o" "$o/spu2core.o" "$o/blocks.o" -lgcc
"$R5_OBJCOPY" -O binary "$o/rp2.elf" "$o/rp2.bin"
clang++-18 --target=aarch64-linux-gnu --sysroot="$RECOMP_SYSROOT" -mcpu=cortex-a53 -O2 -std=c++20 "${inc[@]}" \
    --ld-path="$RECOMP_LD" -L"$RECOMP_SYSROOT/ldscripts" -o "$o/iop_replay" \
    "$FORK/host/iop_replay/replay_core.cpp" "$FORK/host/iop_replay/spu2_replay_core.cpp" "$FORK/host/iop_replay/main_linux.cpp" "$blocks"
echo "build.sh: $o/rp2.bin, $o/iop_replay"
