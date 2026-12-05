#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Copy the board test suite of the FPGA GS into the NFS root
#  File       : gs-board-stage.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: Runs on the PC. No access to the board. The script copies these
#               files into the suite directory of the NFS root (default
#               firmware/build/zcu106/ubuntu24.04-console-rootfs/var/tmp/hb/gs/suite,
#               on the board /var/tmp/hb/gs/suite):
#                 - gsfpga_play and gs_drmshow (aarch64, PLATFORM=zcu106 FLOW=recomp make gsplay)
#                 - gs-board-suite.sh, gs_fbcmp.py, gs_fbshow.py and rd32.py
#                 - each GS dump homebrew/x86/NAME/gs.dump as NAME.gsd
#                 - each reference picture frames/frame_NNNNN.ppm as NAME.fNNNNN.ppm
#               It writes suite.list (lines "NAME FRAME TIMEOUT_S"), VERSION and SHA256SUMS.
#
#               usage: gs-board-stage.sh [options]
#                 --dest DIR      suite directory (default: see above)
#                 --frames "N.."  frame numbers for each dump (default "15")
#                 --names "A.."   only these dumps (default: each homebrew/x86/*/gs.dump)
#                 --timeout S     time limit of one replay in suite.list (default 120 + FRAME)
#                 --build         build the aarch64 binaries first (make gsplay, Vitis environment)
#                 --check         count the VSYNC records of each dump (gsfpga_play --dry-run
#                                 with qemu-aarch64). A frame after the last record is an error.
#                 --no-sums       do not write SHA256SUMS
#               A frame without a reference picture gives a warning. suite.list keeps the
#               line, thus the suite reports NOT RUN for it.
#               Exit code 0: done. 1: an error (a file is missing, a check failed).
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
ROOTFS=$root/firmware/build/zcu106/ubuntu24.04-console-rootfs
DEST=$ROOTFS/var/tmp/hb/gs/suite
BIN=$root/firmware/build/zcu106/recomp/gsfpga
HB=$root/firmware/build/zcu106/recomp/homebrew/x86
SYSROOT=$root/firmware/build/zcu106/recomp/sysroot
TOOLS=$root/firmware/recomp/tools/gsfpga
FRAMES="15" NAMES="" TIMEOUT="" BUILD=0 CHECK=0 SUMS=1

die() { echo "gs-board-stage: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --dest) DEST=${2:?}; shift 2 ;;
    --frames) FRAMES=${2:?}; shift 2 ;;
    --names) NAMES=${2:?}; shift 2 ;;
    --timeout) TIMEOUT=${2:?}; shift 2 ;;
    --build) BUILD=1; shift ;;
    --check) CHECK=1; shift ;;
    --no-sums) SUMS=0; shift ;;
    -h|--help) sed -n '/^#  Description:/,/^#  Copyright/p' "$0" | sed 's/^#  \{0,1\}//' | sed '$d'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
done
for f in $FRAMES $TIMEOUT; do case "$f" in *[!0-9]*|'') die "--frames and --timeout need numbers" ;; esac; done

# the default destination is in the NFS root: the root file system must exist (it is not the SD card)
case "$DEST" in
  "$ROOTFS"/*) [ -d "$ROOTFS/etc" ] || die "no NFS root at $ROOTFS (FLOW=netboot make rootfs)" ;;
esac

if [ "$BUILD" = 1 ]; then
  (set +u; source /opt/Xilinx/2025.2/Vivado/settings64.sh; cd "$root" && PLATFORM=zcu106 FLOW=recomp make gsplay)
fi
for b in gsfpga_play gs_drmshow; do
  [ -x "$BIN/$b" ] || die "$BIN/$b is missing: run with --build, or
  set +u; source /opt/Xilinx/2025.2/Vivado/settings64.sh; PLATFORM=zcu106 FLOW=recomp make gsplay"
  if command -v file > /dev/null; then
    file -b "$BIN/$b" | grep -q aarch64 || die "$BIN/$b is not an aarch64 binary"
  fi
done
for s in gsfpga_play.c gsfpga_play.h gsfpga_play_main.c gsfpga.c gsfpga.h; do
  [ "$TOOLS/$s" -nt "$BIN/gsfpga_play" ] && echo "WARNING: $TOOLS/$s is newer than $BIN/gsfpga_play (make gsplay)" >&2
done
[ "$TOOLS/gs_drmshow.c" -nt "$BIN/gs_drmshow" ] && echo "WARNING: gs_drmshow.c is newer than $BIN/gs_drmshow (make gsplay)" >&2

if [ -z "$NAMES" ]; then
  for d in "$HB"/*/gs.dump; do [ -f "$d" ] && NAMES="$NAMES $(basename "$(dirname "$d")")"; done
fi
[ -n "$NAMES" ] || die "no GS dumps in $HB (PLATFORM=zcu106 FLOW=recomp make homebrew)"

mkdir -p "$DEST"

# copy a file if the target is missing, has a different size or is older
put() {
  local src=$1 dst=$2
  if [ -f "$dst" ] && [ "$(stat -c %s "$src")" = "$(stat -c %s "$dst")" ] && [ ! "$src" -nt "$dst" ]; then
    return 0
  fi
  cp -p "$src" "$dst"
  echo "copied $(basename "$dst") ($(stat -c %s "$dst") bytes)"
}

put "$BIN/gsfpga_play" "$DEST/gsfpga_play"
put "$BIN/gs_drmshow" "$DEST/gs_drmshow"
for s in gs-board-suite.sh gs_fbcmp.py gs_fbshow.py rd32.py; do put "$TOOLS/$s" "$DEST/$s"; done
chmod a+rx "$DEST/gsfpga_play" "$DEST/gs_drmshow" "$DEST/gs-board-suite.sh" "$DEST/gs_fbcmp.py" "$DEST/gs_fbshow.py" "$DEST/rd32.py"

errors=0 warnings=0
list=$DEST/suite.list.new
{
  echo "# NAME FRAME TIMEOUT_S, made by gs-board-stage.sh $(date '+%Y-%m-%d %H:%M:%S')"
} > "$list"
for n in $NAMES; do
  dump=$HB/$n/gs.dump
  [ -f "$dump" ] || { echo "ERROR: $dump is missing" >&2; errors=$((errors + 1)); continue; }
  put "$dump" "$DEST/$n.gsd"
  last=
  if [ "$CHECK" = 1 ]; then
    command -v qemu-aarch64-static > /dev/null || die "--check needs qemu-aarch64-static"
    last=$(QEMU_LD_PREFIX=$SYSROOT timeout 600 qemu-aarch64-static "$BIN/gsfpga_play" --dry-run "$dump" \
             | sed -n 's/^vsync records: .*frames [0-9]* to \([0-9]*\).*/\1/p')
    [ -n "$last" ] || { echo "ERROR: $n: the dry run gave no VSYNC statistics" >&2; errors=$((errors + 1)); }
  fi
  for f in $FRAMES; do
    f=$((10#$f))
    ref=$(printf '%s/frames/frame_%05d.ppm' "$HB/$n" "$f")
    if [ -n "$last" ] && [ "$f" -gt "$last" ]; then
      echo "ERROR: $n has VSYNC records up to frame $last, frame $f does not exist" >&2
      errors=$((errors + 1))
      continue
    fi
    if [ -f "$ref" ]; then
      put "$ref" "$(printf '%s/%s.f%05d.ppm' "$DEST" "$n" "$f")"
    else
      echo "WARNING: $n frame $f: no reference picture $ref (the suite reports NOT RUN)" >&2
      warnings=$((warnings + 1))
    fi
    echo "$n $f ${TIMEOUT:-$((120 + f))}" >> "$list"
  done
done
mv "$list" "$DEST/suite.list"

{
  echo "repository $(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo unknown)$(git -C "$root" diff --quiet 2>/dev/null || echo ' (with changes)')"
  echo "staged $(date '+%Y-%m-%d %H:%M:%S')"
  echo "gsfpga_play $(sha256sum "$BIN/gsfpga_play" | cut -c1-16)"
} > "$DEST/VERSION"

if [ "$SUMS" = 1 ]; then
  (cd "$DEST" && sha256sum gsfpga_play gs_drmshow gs-board-suite.sh gs_fbcmp.py gs_fbshow.py rd32.py \
      ./*.gsd ./*.ppm suite.list 2>/dev/null | sed 's# \./# #' > SHA256SUMS.new) || true
  mv "$DEST/SHA256SUMS.new" "$DEST/SHA256SUMS"
fi
# results/ has files of the board (owner root): do not change them
find "$DEST" -path "$DEST/results" -prune -o -user "$(id -u)" -exec chmod a+rX {} +

echo "suite: $DEST ($(grep -vc '^#' "$DEST/suite.list") tests, $errors errors, $warnings warnings)"
case "$DEST" in
  "$ROOTFS"/*) echo "on the board as root: ${DEST#"$ROOTFS"}/gs-board-suite.sh" ;;
esac
[ $errors = 0 ] || exit 1
