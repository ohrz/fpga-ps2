#!/bin/bash
# Build the Xilinx out-of-tree HDMI 2.0 kernel modules (xilinx-vphy, xilinx-hdmi-rx, xilinx-hdmi-tx, dp159)
# for the ZCU106 kernel of this repo.  The modules are not in the linux-xlnx tree (it only has the HDMI 2.1
# drivers); source: https://github.com/Xilinx/hdmi-modules (pinned in firmware/common/checkouts.txt).
#
# usage: build-hdmi-modules.sh            (from anywhere; needs the Vitis settings for the aarch64 compiler)
#   KERNEL_DIR   kernel build tree (default firmware/build/zcu106/2025.2/linux-xlnx, built by FLOW=kernel make build)
#   OUT_DIR      result (default firmware/build/zcu106/2025.2/hdmi/modules)
set -euo pipefail
root=$(cd "$(dirname "$0")/../../../../.." && pwd)
VER=${VIVADO_VER:-2025.2}
KERNEL_DIR=${KERNEL_DIR:-$root/firmware/build/zcu106/$VER/linux-xlnx}
OUT_DIR=${OUT_DIR:-$root/firmware/build/zcu106/$VER/hdmi/modules}
# pin "hdmiphy1: Line Rate Config" of branch xlnx_rel_v2025.2: firmware/common/checkouts.txt
CHECKOUT=$root/firmware/common/scripts/checkout.sh
SRC=$($CHECKOUT --dir hdmi-modules)
REV=$($CHECKOUT --rev hdmi-modules)

command -v aarch64-linux-gnu-gcc >/dev/null || { echo "aarch64-linux-gnu-gcc not found: source /opt/Xilinx/$VER/Vitis/settings64.sh" >&2; exit 1; }
[ -f "$KERNEL_DIR/Module.symvers" ] || { echo "$KERNEL_DIR is not a built kernel tree (FLOW=kernel make build)" >&2; exit 1; }

"$CHECKOUT" hdmi-modules

# build out of the checkout (it stays unmodified): copy the sources into the build directory
work=$OUT_DIR/../modules-src
rm -rf "$work"; mkdir -p "$work" "$OUT_DIR"
git -C "$SRC" archive HEAD | tar -x -C "$work"
# fixes on top of the release (patches/*.patch, each explains itself in its header)
for p in "$(dirname "$0")"/patches/*.patch; do
  patch -s -p1 -d "$work" < "$p"
  echo "applied $(basename "$p")"
done
make -C "$work" -j"$(nproc)" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- KERNEL_SRC="$KERNEL_DIR" O="$KERNEL_DIR" all

release=$(make -s -C "$KERNEL_DIR" ARCH=arm64 kernelrelease)
rm -rf "$OUT_DIR"; mkdir -p "$OUT_DIR/$release"
cp "$work"/hdmi/xilinx-vphy.ko "$work"/hdmi/xilinx-hdmi-rx.ko "$work"/hdmi/xilinx-hdmi-tx.ko "$work"/misc/dp159.ko "$OUT_DIR/$release/"
for m in "$OUT_DIR/$release"/*.ko; do
  echo "$(basename "$m"): $(modinfo -F vermagic "$m")"
done
echo "modules for $release in $OUT_DIR/$release (hdmi-modules $REV)"
