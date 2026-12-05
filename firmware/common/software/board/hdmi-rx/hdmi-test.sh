#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Bring-up helper for the HDMI output and input of a PL design (on the board, root)
#  File       : hdmi-test.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-10-18
# ----------------------------------------------------------------------------------
#  Description: hdmi-test.sh status            drivers, kernel messages, I2C devices, clocks, DRM connector, V4L2/media
#               hdmi-test.sh modes             modes of the connected monitor (modetest)
#               hdmi-test.sh show [WxH[@Hz]] [SEC]  test pattern on the HDMI output (default 1920x1080@60); SEC seconds,
#                                              0 = until Enter; CEA modes are added to the monitor EDID when SHOW_CEA=1
#               hdmi-test.sh capture [FRAMES]  grab FRAMES (default 5) frames from the HDMI input into /tmp/hdmi-capture.raw
#               hdmi-test.sh gpio              PL GPIOs of the design (GPIO_CHIPS)
#               hdmi-test.sh loopback [SEC]    HDMI input live on the HDMI output (zero copy, input timing), SEC seconds
#                                              or until Ctrl-C
#               plus the commands of the board (board_cmd of the conf, e.g. encode/stream on the ZCU106).
#               Board-neutral; the board comes from hdmi-test.conf next to this script (or HDMI_TEST_CONF):
#                 DESIGN, DT_NODE, NOT_ACTIVE_NOTE   the design, its device tree node, hint when it is not booted
#                 RX_SUBDEV_MATCH, RX_VIDEO_MATCH    name patterns of the receiver subdevice and the capture node
#                 RUN_DIR                            scratch directory (/run/<board>-hdmi)
#                 MODULES_PATTERN, DMESG_PATTERN, I2C_NOTE, CLK_PATTERN   status: lsmod/dmesg/clk_summary filters
#                 SHOW_FORMAT, SHOW_CEA, SHOW_SECS   DRM format of the test pattern, add CEA timings, default seconds
#                 GPIO_CHIPS                         array of "<address>|<description>" (AXI GPIO platform devices)
#                 LOOPBACK_PIXFMT, LOOPBACK_GST, INPUT_NOTE   capture fourcc / GStreamer format, hint for "no signal"
#                 status_extra, loopback_prepare, board_cmd   optional functions (default loopback_prepare runs
#                                                    /opt/hdmi-rx/hdmi_rx_setup.sh when its conf exists)
#               Packages: i2c-tools v4l-utils libdrm-tests gpiod gstreamer1.0-tools gstreamer1.0-plugins-good
#               gstreamer1.0-plugins-bad.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -u
# awk and the tools print and parse numbers with a decimal point (59.94, not 59,94)
export LC_ALL=C
cmd=${1:-status}
here=$(cd "$(dirname "$0")" && pwd)
conf=${HDMI_TEST_CONF:-$here/hdmi-test.conf}
[ -f "$conf" ] || { echo "$conf missing (the board's hdmi-test.conf next to this script)" >&2; exit 2; }
rx_conf=/opt/hdmi-rx/hdmi-rx.conf

# defaults, then the board
DESIGN=hdmi DT_NODE="" NOT_ACTIVE_NOTE="" RX_SUBDEV_MATCH=hdmi-rx RX_VIDEO_MATCH=hdmi-rx-video RUN_DIR=/run/hdmi-test
MODULES_PATTERN="" DMESG_PATTERN="hdmi|frmbuf|pl-disp|xlnx" I2C_NOTE="" CLK_PATTERN=""
SHOW_FORMAT=RG24 SHOW_CEA=1 SHOW_SECS=15 LOOPBACK_PIXFMT=BGR3 LOOPBACK_GST=BGR INPUT_NOTE=""
GPIO_CHIPS=()
status_extra() { :; }
loopback_prepare() { [ -f "$rx_conf" ] || return 0; /opt/hdmi-rx/hdmi_rx_setup.sh "$rx_conf"; }
board_cmd() { return 2; }
# shellcheck source=/dev/null
. "$conf"
run=$RUN_DIR
not_active="($DESIGN device tree not active${NOT_ACTIVE_NOTE:+: $NOT_ACTIVE_NOTE})"

v4l_node() { for n in /sys/class/video4linux/$1*; do grep -q "$2" "$n/name" 2>/dev/null && echo "/dev/${n##*/}"; done | head -1; }
rx_subdev() { v4l_node v4l-subdev "$RX_SUBDEV_MATCH"; }
rx_video() { v4l_node video "$RX_VIDEO_MATCH"; }
tx_debugfs() { ls -d /sys/kernel/debug/dri/*/HDMI-A-1 2>/dev/null | head -1; }
# GPIO chip of an AXI GPIO through its platform device (no GPIO sysfs needed), gpiodetect as fallback
gpiochip() {
  local c; c=$(basename "$(ls -d /sys/bus/platform/devices/"$1".gpio/gpiochip* 2>/dev/null | head -1)" 2>/dev/null)
  [ -n "$c" ] && [ "$c" != "." ] || c=$(gpiodetect 2>/dev/null | awk -v l="$1" '$0 ~ l {print $1; exit}')
  echo "$c"
}
# DRM EDID override: the monitor's EDID with one more detailed timing descriptor (in place of a
# serial number, text or dummy descriptor).  The override is reset first, so the EDID read is the
# monitor's own.  Args: pixel clock (Hz), h active/front porch/sync/total, v active/front porch/
# sync/total, "+hsync"/"-hsync" "+vsync"/"-vsync".  A reboot (or "echo -n reset > .../edid_override")
# restores the monitor's EDID.
edid_add_timing() {
  local dbg; dbg=$(tx_debugfs)
  [ -n "$dbg" ] || { echo "/sys/kernel/debug/dri/*/HDMI-A-1 not found (debugfs mounted? monitor connected?)"; return 1; }
  echo -n reset > "$dbg/edid_override"
  modetest -M xlnx -c >/dev/null 2>&1        # re-probe: the EDID in sysfs is the monitor's again
  mkdir -p "$run"
  python3 - "$(ls /sys/class/drm/card*-HDMI-A-1/edid | head -1)" "$run/tx-edid.bin" "$@" <<'PYEOF' || return 1
import sys
src, dst = sys.argv[1], sys.argv[2]
pclk, ha, hfp, hs, ht, va, vfp, vs, vt = (int(v) for v in sys.argv[3:12])
hpol, vpol = sys.argv[12], sys.argv[13]
e = bytearray(open(src, "rb").read()[:128])
if len(e) != 128:
    sys.exit("monitor EDID not readable")
pc, hb, vb = pclk // 10000, ht - ha, vt - va
flags = 0x18 | (0x04 if vpol == "+vsync" else 0) | (0x02 if hpol == "+hsync" else 0)
dtd = bytes([pc & 0xff, pc >> 8, ha & 0xff, hb & 0xff, (ha >> 8) << 4 | hb >> 8, va & 0xff, vb & 0xff,
             (va >> 8) << 4 | vb >> 8, hfp & 0xff, hs & 0xff, (vfp & 0xf) << 4 | (vs & 0xf),
             (hfp >> 8) << 6 | (hs >> 8) << 4 | (vfp >> 4) << 2 | vs >> 4, 0, 0, 0, 0, 0, flags])
for off in (0x48, 0x5a, 0x6c):
    if e[off:off + 3] == b"\0\0\0" and e[off + 3] in (0xff, 0xfe, 0x10):
        e[off:off + 18] = dtd
        break
else:
    sys.exit("no free descriptor in the monitor EDID")
e[126] = 0                           # base block only, as read from the monitor
e[127] = (-sum(e[:127])) & 0xff
open(dst, "wb").write(e)
PYEOF
  cat "$run/tx-edid.bin" > "$dbg/edid_override"
  modetest -M xlnx -c >/dev/null 2>&1
}
# CEA-861 timings show adds when the monitor lacks them: pixel clock, h active/fp/sync/total, v active/fp/sync/total
cea_timing() {
  case $1 in
  1920x1080@60) echo "148500000 1920 88 44 2200 1080 4 5 1125 +hsync +vsync" ;;
  1920x1080@50) echo "148500000 1920 528 44 2640 1080 4 5 1125 +hsync +vsync" ;;
  1280x720@60)  echo "74250000 1280 110 40 1650 720 5 5 750 +hsync +vsync" ;;
  1280x720@50)  echo "74250000 1280 440 40 1980 720 5 5 750 +hsync +vsync" ;;
  esac
}
mode_index() {
  modetest -M xlnx -c 2>/dev/null | awk -v m="$1" -v r="$2" '$1~/^#[0-9]+$/ && $2==m && int($3+0.5)==r {sub("#","",$1); print $1; exit}'
}
# the input timing of the receiver into $run/timings.txt; sets w, h, fps
read_timings() {
  v4l2-ctl -d "$1" --query-dv-timings > "$run/timings.txt" 2>&1 || return 1
  w=$(awk -F': ' '/Active width/{print $2}' "$run/timings.txt"); h=$(awk -F': ' '/Active height/{print $2}' "$run/timings.txt")
  fps=$(sed -n 's/.*(\([0-9.]*\) frames per second).*/\1/p' "$run/timings.txt")
}

case "$cmd" in
status)
  [ -z "$DT_NODE" ] || [ -e "$DT_NODE" ] || echo "$not_active"
  if [ -n "$MODULES_PATTERN" ]; then echo "== modules"; lsmod | grep -E "$MODULES_PATTERN" || echo "(none loaded)"; fi
  echo "== kernel messages"; dmesg | grep -iE "$DMESG_PATTERN" | tail -30
  echo "== I2C${I2C_NOTE:+ ($I2C_NOTE)}"
  for d in /sys/class/i2c-dev/i2c-*; do n=${d##*i2c-}; echo "-- bus $n: $(cat "$d/name")"; i2cdetect -y "$n" 2>/dev/null | tail -n +2 | grep -v "^$" | head -10; done
  if [ -n "$CLK_PATTERN" ]; then echo "== pixel clock (clocking wizard)"; grep -E "$CLK_PATTERN" /sys/kernel/debug/clk/clk_summary 2>/dev/null; fi
  status_extra
  echo "== DRM"; ls /dev/dri 2>/dev/null; modetest -M xlnx -c 2>/dev/null | head -20
  echo "== V4L2 / media"; v4l2-ctl --list-devices 2>/dev/null; media-ctl -p 2>/dev/null | head -40
  ;;
modes) modetest -M xlnx -c ;;
show)
  mode=${2:-1920x1080@60}; secs=${3:-$SHOW_SECS}
  w=${mode%%@*}; hz=${mode##*@}; [ "$hz" = "$mode" ] && hz=60
  conn=$(modetest -M xlnx -c 2>/dev/null | awk '$3=="connected"{print $1; exit}')
  # the CRTC list is only in the -p output
  crtc=$(modetest -M xlnx -p 2>/dev/null | awk '/^CRTCs/{f=1;next} f&&NF&&$1~/^[0-9]+$/{print $1; exit}')
  [ -n "$conn" ] || { echo "no connected DRM connector (monitor connected? HPD/DDC)"; exit 1; }
  # by index: modetest matches "WxH-Hz" only on the exact refresh rate (60.02 Hz is not 60)
  idx=$(mode_index "$w" "$hz")
  if [ -z "$idx" ] && [ "$SHOW_CEA" = 1 ] && [ -n "$(cea_timing "$w@$hz")" ]; then
    # shellcheck disable=SC2046
    edid_add_timing $(cea_timing "$w@$hz") && echo "monitor EDID: $w@$hz added as override"
    idx=$(mode_index "$w" "$hz")
  fi
  [ -n "$idx" ] || { echo "the monitor has no mode $w@$hz:"; modetest -M xlnx -c 2>/dev/null | awk '$1~/^#[0-9]+$/{print "  " $2 "@" $3}'; exit 1; }
  # a still test pattern: modetest -v (vsync page flipping) alternates two frame buffers every frame and
  # flickers, the Xilinx PL display even turns the output off again; modetest holds the mode until stdin ends
  if [ "$secs" -gt 0 ]; then
    echo "connector $conn, crtc $crtc, mode #$idx $w@$hz for $secs s"
    sleep "$secs" | modetest -M xlnx -s "$conn@$crtc:#$idx@$SHOW_FORMAT"
  else
    echo "connector $conn, crtc $crtc, mode #$idx $w@$hz (Enter ends it)"
    modetest -M xlnx -s "$conn@$crtc:#$idx@$SHOW_FORMAT"
  fi
  ;;
capture)
  frames=${2:-5}
  v=$(rx_video); [ -n "$v" ] || { echo "HDMI capture node not found $not_active"; exit 1; }
  v4l2-ctl -d "$v" --all | head -30
  v4l2-ctl -d "$v" --stream-mmap --stream-count="$frames" --stream-to=/tmp/hdmi-capture.raw
  ls -l /tmp/hdmi-capture.raw
  ;;
gpio)
  [ ${#GPIO_CHIPS[@]} -gt 0 ] || { echo "no PL GPIOs configured for $DESIGN"; exit 1; }
  for g in "${GPIO_CHIPS[@]}"; do
    l=${g%%|*}; desc=${g#*|}
    c=$(gpiochip "$l"); [ -n "$c" ] || { echo "AXI GPIO $l.gpio not found $not_active"; exit 1; }
    echo "== $c ($l): $desc"
    gpioinfo "$c" 2>/dev/null | tail -n +2
  done
  ;;
loopback)
  # The frame buffers only copy, they do not convert: the input must arrive as RGB (loopback_prepare of the
  # board: EDID without YCbCr, or hdmi_rx_setup.sh with an RGB-only EDID) and is captured as LOOPBACK_PIXFMT;
  # the output mode must equal the input timing.  If the monitor does not list it, a DRM EDID override adds
  # it as detailed timing descriptor (lost at reboot, or "echo -n reset > .../edid_override").
  secs=${2:-0}
  sd=$(rx_subdev); vd=$(rx_video)
  [ -n "$sd" ] && [ -n "$vd" ] || { echo "HDMI RX subdevice/video node not found $not_active"; exit 1; }
  mkdir -p "$run"
  loopback_prepare || exit 1
  read_timings "$sd" || { echo "no signal at the HDMI input${INPUT_NOTE:+ ($INPUT_NOTE)}"; exit 1; }
  echo "input ${w}x${h} @ ${fps} Hz RGB"
  if [ -z "$(mode_index "${w}x${h}" "$(awk -v f="$fps" 'BEGIN { printf "%d", f + 0.5 }')")" ]; then
    grep -q "progressive" "$run/timings.txt" || { echo "interlaced input is not supported"; exit 1; }
    t() { awk -F': ' -v k="$1" '$1 ~ k {print $2 + 0; exit}' "$run/timings.txt"; }
    pol=$(awk -F': ' '/Polarities/{print $2}' "$run/timings.txt")
    hpol=-hsync; vpol=-vsync
    case $pol in *+hsync*) hpol=+hsync ;; esac
    case $pol in *+vsync*) vpol=+vsync ;; esac
    edid_add_timing "$(t Pixelclock)" "$w" "$(t "Horizontal frontporch")" "$(t "Horizontal sync")" "$(t "Total width")" \
      "$h" "$(t "Vertical frontporch")" "$(t "Vertical sync")" "$(t "Total height")" "$hpol" "$vpol" || exit 1
    echo "monitor EDID: ${w}x${h}@${fps} added as override"
  fi
  v4l2-ctl -d "$vd" --set-fmt-video=width="$w",height="$h",pixelformat="$LOOPBACK_PIXFMT"
  to=""; [ "$secs" -gt 0 ] && to="timeout -s INT $secs"
  $to gst-launch-1.0 -e v4l2src device="$vd" io-mode=dmabuf ! "video/x-raw,format=$LOOPBACK_GST,width=$w,height=$h" ! \
    fpsdisplaysink video-sink="kmssink driver-name=xlnx force-modesetting=true" text-overlay=false sync=false -v 2>&1 | \
    grep --line-buffered -E "last-message|ERROR|WARN"
  ;;
*)
  board_cmd "$@"; rc=$?
  if [ $rc = 2 ]; then sed -n '/^#  Description/,/^#               Board-neutral/p' "$0" | sed '$d' | sed 's/^#  Description: /  /; s/^#               /  /'; exit 1; fi
  exit $rc
  ;;
esac
