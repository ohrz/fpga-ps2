#!/bin/bash
# usage: hdmi_rx_setup.sh [CONF]   (root; default CONF: hdmi-rx.conf beside this script)
#
# HDMI input of an FPGA design with the Xilinx video capture framework (xlnx,video):
# loads the EDID into the receiver (it forgets it at power-up), waits for a stable input
# signal, sets the receiver's DV timings and the formats along the media pipeline to the
# source's resolution, and the capture node to the pixel format.  Board-neutral; the board
# specifics come from CONF (firmware/targets/<board>/sw/hdmi/hdmi-rx.conf):
#
#   DT_NODE        device tree node of the design; missing -> exit 0 (another design booted)
#   MEDIA_DEV      media device, e.g. /dev/media0
#   RX_ENTITY      receiver subdev (DV timings, EDID), e.g. "adv7611 3-004c";
#                  empty: no receiver subdev, FIXED_SIZE is used
#   RX_PAD         receiver source pad
#   RX_BUS_FMT     media bus format on that pad, e.g. RGB888_1X24
#   EDID_FILE      EDID hex file (relative to CONF); empty: the receiver keeps its own
#   FIXED_SIZE     WxH without a receiver subdev
#   FORMATS        further pads: ("entity|pad|bus format" ...), e.g. PL bridges
#   VIDEO_ENTITY   capture video node entity, e.g. "hdmi-rx-video output 0"
#   PIXFMT         V4L2 fourcc of the capture node, e.g. BGR3
#   WAIT_S         seconds to wait for a signal (default 20)
#
# Without a signal it only loads the EDID and exits 0; run it again after connecting a
# source or changing its mode.  hdmi-rx.service runs it at boot from /opt/hdmi-rx.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
conf=${1:-$here/hdmi-rx.conf}
confdir=$(cd "$(dirname "$conf")" && pwd)
FORMATS=()
WAIT_S=20
EDID_FILE=""
FIXED_SIZE=""
# shellcheck source=/dev/null
. "$conf"

if [ ! -e "$DT_NODE" ]; then
  echo "$DT_NODE missing: not booted with this HDMI design, nothing to do"
  exit 0
fi

entity_dev() { media-ctl -d "$MEDIA_DEV" -e "$1"; }
set_pad() { media-ctl -d "$MEDIA_DEV" -V "\"$1\":$2 [fmt:$3/${w}x${h} field:none]"; }
query() { v4l2-ctl -d "$sd" --query-dv-timings 2>/dev/null | grep -v "^$" || true; }
video=$(entity_dev "$VIDEO_ENTITY")

if [ -n "$RX_ENTITY" ]; then
  sd=$(entity_dev "$RX_ENTITY")
  # a new EDID makes the source re-read it and drop the link: only load it when it differs
  if [ -n "$EDID_FILE" ]; then
    want=$(tr -d ' \n' < "$confdir/$EDID_FILE")
    have=$(v4l2-ctl -d "$sd" --get-edid pad=0,format=hex 2>/dev/null | tr -d ' \n' || true)
    if [ "$want" != "$have" ]; then
      v4l2-ctl -d "$sd" --set-edid "pad=0,file=$confdir/$EDID_FILE"
      echo "EDID loaded ($EDID_FILE)"
      sleep 2
    fi
  fi
  # stable signal: the same timings twice in a row
  timings="" prev=""
  for ((t = 0; t < WAIT_S; t += 2)); do
    cur=$(query)
    if grep -q "Active width: [1-9]" <<<"$cur" && [ "$cur" = "$prev" ]; then
      timings=$cur
      break
    fi
    prev=$cur
    sleep 2
  done
  if [ -z "$timings" ]; then
    echo "no stable HDMI input signal (run $0 again after connecting a source)"
    exit 0
  fi
  w=$(sed -n 's/.*Active width: //p' <<<"$timings")
  h=$(sed -n 's/.*Active height: //p' <<<"$timings")
  if grep -q "Frame format: interlaced" <<<"$timings"; then
    echo "interlaced input (${w}x${h}) is not supported by the capture path" >&2
    exit 1
  fi
  for ((i = 0; ; i++)); do
    v4l2-ctl -d "$sd" --set-dv-bt-timings query >/dev/null 2>&1 && break
    [ "$i" -lt 5 ] || { echo "cannot set the DV timings" >&2; exit 1; }
    sleep 1
  done
  set_pad "$RX_ENTITY" "$RX_PAD" "$RX_BUS_FMT"
  rate=$(sed -n 's/.*Pixelclock: .*(\([0-9.]*\) frames.*/\1/p' <<<"$timings")
else
  w=${FIXED_SIZE%x*} h=${FIXED_SIZE#*x} rate=""
fi

for f in "${FORMATS[@]}"; do
  IFS='|' read -r ent pad code <<<"$f"
  set_pad "$ent" "$pad" "$code"
done
v4l2-ctl -d "$video" --set-fmt-video="width=$w,height=$h,pixelformat=$PIXFMT"
echo "HDMI input ${w}x${h}p${rate:-?} on $video ($PIXFMT)"
