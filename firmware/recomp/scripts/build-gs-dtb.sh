#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Device tree of the design zcu106_hdmi_gs
#  File       : build-gs-dtb.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
# ----------------------------------------------------------------------------------
#  Description: Applies the overlay firmware/recomp/dts/zcu106-hdmi-gs.dtso to the
#               HDMI DTB of the base system (build-hdmi-dtb.sh, design zcu106_hdmi). The
#               HDMI nodes of zcu106_hdmi_gs are the same as in zcu106_hdmi. The
#               overlay adds the GS (generic-uio) and the reserved memory of the GS.
#               With AUDIO_EN 1 (default), the script also applies the overlay
#               firmware/recomp/dts/zcu106-hdmi-gs-audio.dtso (HDMI audio, PLAN M7).
#               AUDIO_EN must have the same value as for the bitstream
#               (zcu106_hdmi_gs.tcl): a node of a missing AXI slave stops the kernel.
#
#               usage: build-gs-dtb.sh [BASE_DTB]
#                 BASE_DTB  default firmware/build/zcu106/$VER/hdmi/dts/system-zcu106-hdmi.dtb
#               result: firmware/build/zcu106/$VER/hdmi_gs/system-zcu106-hdmi-gs.dtb
#                       (+ zcu106-hdmi-gs.dtbo, zcu106-hdmi-gs-audio.dtbo and
#                       system-zcu106-hdmi-gs.dts for a check)
#               Environment: VIVADO_VER (default 2025.2), DTC, FDTOVERLAY,
#               AUDIO_EN (1 or 0, default 1), GS_NO_RX (1 or 0, default 0).
#               With GS_NO_RX 1, the script also applies the overlay
#               firmware/recomp/dts/zcu106-hdmi-gs-norx.dtso (no HDMI input).
#               GS_NO_RX must have the same value as for the bitstream.
#               Needs dtc and fdtoverlay (Ubuntu package device-tree-compiler).
#               Exit code 1 and a message on stderr for each problem.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
VER=${VIVADO_VER:-2025.2}
DTC=${DTC:-dtc}
FDTOVERLAY=${FDTOVERLAY:-fdtoverlay}
BASE=${1:-$root/firmware/build/zcu106/$VER/hdmi/dts/system-zcu106-hdmi.dtb}
DTSO=$root/firmware/recomp/dts/zcu106-hdmi-gs.dtso
AUDIO_DTSO=$root/firmware/recomp/dts/zcu106-hdmi-gs-audio.dtso
AUDIO_EN=${AUDIO_EN:-1}
NORX_DTSO=$root/firmware/recomp/dts/zcu106-hdmi-gs-norx.dtso
GS_NO_RX=${GS_NO_RX:-0}
OUT=$root/firmware/build/zcu106/$VER/hdmi_gs
name=system-zcu106-hdmi-gs

die() { echo "build-gs-dtb.sh: $*" >&2; exit 1; }

# 1. inputs and tools
command -v "$DTC" >/dev/null || die "$DTC not found (apt install device-tree-compiler)"
command -v "$FDTOVERLAY" >/dev/null || die "$FDTOVERLAY not found (apt install device-tree-compiler)"
[ -f "$DTSO" ] || die "$DTSO missing"
case $AUDIO_EN in
  0|1) ;;
  *) die "AUDIO_EN must be 0 or 1, not '$AUDIO_EN'" ;;
esac
[ "$AUDIO_EN" = 0 ] || [ -f "$AUDIO_DTSO" ] || die "$AUDIO_DTSO missing"
case $GS_NO_RX in
  0|1) ;;
  *) die "GS_NO_RX must be 0 or 1, not '$GS_NO_RX'" ;;
esac
[ "$GS_NO_RX" = 0 ] || [ -f "$NORX_DTSO" ] || die "$NORX_DTSO missing"
[ -f "$BASE" ] || die "$BASE missing. Make it with: DESIGN=zcu106_hdmi firmware/targets/zcu106/sw/hdmi/build-hdmi-dtb.sh"
# the overlay uses labels of the base DTB: the base needs __symbols__ (dtc -@)
base_dts=$("$DTC" -q -I dtb -O dts "$BASE") || die "$BASE is not a valid DTB"
labels="amba_pl gic"
[ "$AUDIO_EN" = 0 ] || labels="$labels zynqmp_clk hdmi_tx"
[ "$GS_NO_RX" = 0 ] || labels="$labels hdmi_rx frmbuf_wr"
for label in $labels; do
  grep -Eq "^[[:space:]]*$label = \"" <<<"$base_dts" ||
    die "$BASE has no symbol $label (__symbols__ missing: build the base DTB with dtc -@)"
done
grep -q "reserved-memory {" <<<"$base_dts" || die "$BASE has no /reserved-memory node"
# the GS must not overlap a node of the base
if grep -Eq "@b0000000 \{|gs-memory@" <<<"$base_dts"; then
  die "$BASE has a node at 0xb0000000 or a gs-memory node already"
fi
if [ "$AUDIO_EN" = 1 ] && grep -Eq "@a0080000 \{|@a0090000 \{|xlnx,audio-enabled" <<<"$base_dts"; then
  die "$BASE has a node at 0xa0080000 or 0xa0090000 or HDMI audio already"
fi

# 2. compile the overlay and apply it
mkdir -p "$OUT"
# dtc does not know #address-cells and #size-cells of the target nodes in an overlay. Thus it
# gives false reg_format warnings. Step 3 checks the merged DTB with all warnings.
"$DTC" -@ -Wno-reg_format -Wno-avoid_default_addr_size -I dts -O dtb \
  -o "$OUT/zcu106-hdmi-gs.dtbo" "$DTSO" 2> "$OUT/dtc-overlay.log" ||
  { cat "$OUT/dtc-overlay.log" >&2; die "dtc failed on $DTSO"; }
overlays=("$OUT/zcu106-hdmi-gs.dtbo")
rm -f "$OUT/zcu106-hdmi-gs-audio.dtbo" "$OUT/dtc-overlay-audio.log"
if [ "$AUDIO_EN" = 1 ]; then
  "$DTC" -@ -Wno-reg_format -Wno-avoid_default_addr_size -I dts -O dtb \
    -o "$OUT/zcu106-hdmi-gs-audio.dtbo" "$AUDIO_DTSO" 2> "$OUT/dtc-overlay-audio.log" ||
    { cat "$OUT/dtc-overlay-audio.log" >&2; die "dtc failed on $AUDIO_DTSO"; }
  overlays+=("$OUT/zcu106-hdmi-gs-audio.dtbo")
fi
rm -f "$OUT/zcu106-hdmi-gs-norx.dtbo" "$OUT/dtc-overlay-norx.log"
if [ "$GS_NO_RX" = 1 ]; then
  "$DTC" -@ -Wno-reg_format -Wno-avoid_default_addr_size -I dts -O dtb \
    -o "$OUT/zcu106-hdmi-gs-norx.dtbo" "$NORX_DTSO" 2> "$OUT/dtc-overlay-norx.log" ||
    { cat "$OUT/dtc-overlay-norx.log" >&2; die "dtc failed on $NORX_DTSO"; }
  overlays+=("$OUT/zcu106-hdmi-gs-norx.dtbo")
fi
"$FDTOVERLAY" -i "$BASE" -o "$OUT/$name.dtb" "${overlays[@]}" ||
  die "fdtoverlay failed (labels of the overlay not in the base DTB?)"

# 3. check the result
"$DTC" -I dtb -O dts -o "$OUT/$name.dts" "$OUT/$name.dtb" 2> "$OUT/dtc-check.log" ||
  die "$OUT/$name.dtb is not a valid DTB"
# the base DTB has its own warnings. A warning about a node of the overlay stops the script.
if grep -E "gs@b0000000|gs-memory@70000000|audio-formatter@a0080000|hdmi-acr-ctrl@a0090000|aud-mclk" "$OUT/dtc-check.log" >&2; then
  die "dtc warnings for the GS nodes or the audio nodes (see above)"
fi
for pattern in 'gs@b0000000 \{' 'compatible = "generic-uio"' 'interrupts = <0x00 0x5f 0x04>' \
               'gs-memory@70000000 \{' 'reg = <0x00 0x70000000 0x00 0x2000000>'; do
  grep -Eq "$pattern" "$OUT/$name.dts" || die "$OUT/$name.dts: '$pattern' not found"
done
if [ "$AUDIO_EN" = 1 ]; then
  for pattern in 'audio-formatter@a0080000 \{' 'compatible = "xlnx,audio-formatter-1.0"' 'interrupts = <0x00 0x60 0x04>' \
                 'hdmi-acr-ctrl@a0090000 \{' 'clock-frequency = <0x1770000>' 'xlnx,audio-enabled;' \
                 'xlnx,xlnx-hdmi-acr-ctrl = <0x' 'xlnx,snd-pcm = <0x' 'xlnx,tx = <0x'; do
    grep -Eq "$pattern" "$OUT/$name.dts" || die "$OUT/$name.dts: '$pattern' not found (AUDIO_EN 1)"
  done
elif grep -Eq "audio-formatter@|xlnx,audio-enabled" "$OUT/$name.dts"; then
  die "$OUT/$name.dts has audio nodes, but AUDIO_EN is 0"
fi
# GS_NO_RX 1: the nodes of the missing AXI slaves and the capture pipeline are disabled
for node in /pl-bus/v_hdmi_rx_ss@a0010000 /pl-bus/v_frmbuf_wr@a0040000 /vcap_hdmi_rx; do
  st=$(fdtget "$OUT/$name.dtb" "$node" status 2>/dev/null || echo okay)
  if [ "$GS_NO_RX" = 1 ] && [ "$st" != disabled ]; then die "$node is not disabled (GS_NO_RX 1)"; fi
  if [ "$GS_NO_RX" = 0 ] && [ "$st" = disabled ]; then die "$node is disabled, but GS_NO_RX is 0"; fi
done
echo "$OUT/$name.dtb"
