#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Compile a PL device-tree overlay (C preprocessor + dtc)
#  File       : dtc-overlay.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-10-24
# ----------------------------------------------------------------------------------
#  Description: dtc-overlay.sh [-@] IN.dtsi OUT.dtbo
#               Runs IN through the C preprocessor (kernel style: -nostdinc -undef -D__DTS__
#               -x assembler-with-cpp; include path firmware/common/dts/overlay for pl-overlay.h
#               and the directory of IN) and dtc. -@ adds __symbols__/__fixups__: only for a base
#               device tree with __symbols__ (KR260), otherwise the kernel rejects labelled overlays.
#               Used by make overlay, install-eth-ref-bundle.sh and the co-simulation.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
sym=()
[ "${1:-}" = -@ ] && { sym=(-@); shift; }
[ $# -eq 2 ] || { echo "usage: $0 [-@] IN.dtsi OUT.dtbo" >&2; exit 2; }
inc=$(cd "$(dirname "$0")/../dts/overlay" && pwd)
gcc -E -P -nostdinc -undef -D__DTS__ -x assembler-with-cpp -I "$inc" -I "$(dirname "$1")" "$1" |
  dtc -q -I dts -O dtb "${sym[@]}" -o "$2" -
