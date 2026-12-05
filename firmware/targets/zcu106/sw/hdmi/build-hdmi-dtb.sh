#!/bin/bash
# Device tree of the zcu106_hdmi design: kernel zynqmp-zcu106-revA.dts + the PL nodes that device-tree-xlnx
# generates from the XSA (pl.dtsi) + zcu106-hdmi-user.dtsi (Si5324/DP159, clocks, formats); for zcu106_hdmi_vcu
# also zcu106-hdmi-vcu-user.dtsi (VCU reset, AFI port widths, VPSS format; the encoder keeps the AMD binding
# device-tree-xlnx writes).
#
# usage: [DESIGN=zcu106_hdmi_vcu] build-hdmi-dtb.sh [XSA]
#   DESIGN  zcu106_hdmi (default) or zcu106_hdmi_vcu
#   XSA     default firmware/build/zcu106/2025.2/hw/$DESIGN.xsa  (PLATFORM=zcu106 TOPLEVEL=$DESIGN FLOW=vivado make xsa-export)
# result: firmware/build/zcu106/2025.2/hdmi/dts/system-zcu106-hdmi.dtb, for zcu106_hdmi_vcu
#         firmware/build/zcu106/2025.2/hdmi_vcu/dts/system-zcu106-hdmi-vcu.dtb (+ the generated pl.dtsi)
# needs the Vitis settings (xsct) and the kernel tree of FLOW=kernel make build.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../../.." && pwd)
VER=${VIVADO_VER:-2025.2}
DESIGN=${DESIGN:-zcu106_hdmi}
XSA=${1:-$root/firmware/build/zcu106/$VER/hw/$DESIGN.xsa}
KERNEL_DIR=${KERNEL_DIR:-$root/firmware/build/zcu106/$VER/linux-xlnx}
DTX=$("$root/firmware/common/scripts/checkout.sh" --dir device-tree-xlnx)
OUT=$root/firmware/build/zcu106/$VER/${DESIGN#zcu106_}/dts
USER_DTSI=$root/firmware/targets/zcu106/dts/zcu106-hdmi-user.dtsi
VCU_DTSI=$root/firmware/targets/zcu106/dts/zcu106-hdmi-vcu-user.dtsi
name=system-${DESIGN//_/-}

case $DESIGN in zcu106_hdmi|zcu106_hdmi_vcu) ;; *) echo "DESIGN must be zcu106_hdmi or zcu106_hdmi_vcu" >&2; exit 1 ;; esac
[ -f "$XSA" ] || { echo "$XSA missing (xsa-export of $DESIGN)" >&2; exit 1; }
[ -d "$DTX/hdmi_tx_ss" ] || { echo "$DTX missing: VIVADO_VER=$VER firmware/common/scripts/checkout.sh device-tree-xlnx" >&2; exit 1; }
command -v xsct >/dev/null || { echo "xsct not found: source /opt/Xilinx/$VER/Vitis/settings64.sh" >&2; exit 1; }

rm -rf "$OUT"; mkdir -p "$OUT/gen"
cat > "$OUT/dtgen.tcl" <<TCL
hsi::open_hw_design $XSA
hsi::set_repo_path $DTX
hsi::create_sw_design device-tree -os device_tree -proc psu_cortexa53_0
hsi::set_property CONFIG.periph_type_overrides "{BOARD zcu106-reva}" [hsi::get_os]
hsi::generate_target -dir $OUT/gen
TCL
xsct "$OUT/dtgen.tcl" > "$OUT/dtgen.log" 2>&1 || { tail -20 "$OUT/dtgen.log" >&2; exit 1; }
cp "$OUT/gen/pl.dtsi" "$OUT/pl.dtsi"
cp "$USER_DTSI" "$OUT/zcu106-hdmi-user.dtsi"
vcu_include=""
if [ "$DESIGN" = zcu106_hdmi_vcu ]; then
  cp "$VCU_DTSI" "$OUT/zcu106-hdmi-vcu-user.dtsi"
  vcu_include='#include "zcu106-hdmi-vcu-user.dtsi"'
fi

# board DTS of the kernel (the one the SD boot uses) + PL
cat > "$OUT/$name.dts" <<DTS
#include "zynqmp-zcu106-revA.dts"
#include "pl.dtsi"
#include "zcu106-hdmi-user.dtsi"
$vcu_include
DTS
cd "$OUT"
gcc -E -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
  -I "$KERNEL_DIR/arch/arm64/boot/dts/xilinx" -I "$KERNEL_DIR/arch/arm64/boot/dts" -I "$KERNEL_DIR/include" -I "$OUT" \
  $name.dts -o $name.dts.pp
dtc -@ -I dts -O dtb -o $name.dtb $name.dts.pp 2> dtc.log || { cat dtc.log >&2; exit 1; }
grep -v "unit_address_vs_reg\|avoid_unnecessary_addr_size\|simple_bus_reg\|unique_unit_address\|interrupts_property\|gpios_property\|clocks_property" dtc.log | head -20 || true
echo "$OUT/$name.dtb"
