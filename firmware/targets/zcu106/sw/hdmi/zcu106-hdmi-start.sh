#!/bin/bash
# Loads the HDMI drivers when the kernel was booted with the zcu106_hdmi device tree (boot menu "HDMI in/out").
# The DP159 retimer and the Si5324 clock (I2C behind the AXI IIC) are clock providers of the TX driver, so they come first.
set -u
if [ ! -e /proc/device-tree/pl-bus/vid_phy_controller@a0000000 ]; then
  echo "zcu106_hdmi device tree not active, nothing to do"
  exit 0
fi
for m in dp159 xilinx-vphy xilinx-hdmi-rx xilinx-hdmi-tx; do
  modprobe "$m" || echo "modprobe $m failed" >&2
done
