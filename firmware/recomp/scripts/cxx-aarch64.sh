#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : clang++ for aarch64 with the sysroot of the board
#  File       : cxx-aarch64.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: cxx-aarch64.sh <clang++ arguments>
#               A C++ compiler command for the test scripts of ps2-native-recomp that compile
#               and run a program (CXX=..., --cxx ...). It adds the same options as
#               firmware/recomp/cmake/aarch64-linux-gnu.cmake. The PC runs the aarch64 programs
#               with qemu-aarch64 through binfmt_misc. Set QEMU_LD_PREFIX to the sysroot.
#               Environment: RECOMP_SYSROOT (necessary), RECOMP_LD (default aarch64-linux-gnu-ld),
#               RECOMP_CPU (default cortex-a53), RECOMP_CLANG (default clang++-18).
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
: "${RECOMP_SYSROOT:?RECOMP_SYSROOT is not set (firmware/recomp/scripts/sysroot.sh)}"
exec "${RECOMP_CLANG:-clang++-18}" --target=aarch64-linux-gnu --sysroot="$RECOMP_SYSROOT" \
    -mcpu="${RECOMP_CPU:-cortex-a53}" -ffp-contract=off \
    --ld-path="${RECOMP_LD:-aarch64-linux-gnu-ld}" -L"$RECOMP_SYSROOT/ldscripts" "$@"
