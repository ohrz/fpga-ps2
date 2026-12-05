#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Board test suite of the FPGA GS: replay of GS dumps and pixel compare
#  File       : gs-board-suite.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: Run it as root on the ZCU106 with the design zcu106_hdmi_gs.
#               firmware/recomp/scripts/gs-board-stage.sh on the PC copies the files
#               into the suite directory (NFS root /var/tmp/hb/gs/suite).
#
#               usage: gs-board-suite.sh [options] [NAME ...]
#                 NAME                only these dumps (default: all dumps of the list)
#                 --dir DIR           suite directory (default: the directory of this script)
#                 --list FILE         lines "NAME FRAME [TIMEOUT_S]" (default DIR/suite.list).
#                                     Without the file: each DIR/*.gsd with --frame.
#                 --frame N           frame of the dumps without a list (default 15)
#                 --timeout S         time limit of gsfpga_play for one dump (default 120)
#                 --out DIR           result directory (default DIR/results/YYYYmmdd-HHMMSS)
#                 --uio PATH          UIO device (default: the UIO device with the name "gs")
#                 --regs ADDR         physical address of the GS registers (default 0xB0000000)
#                 --ring ADDR         GIF ring (default 0x70400000), --ring-size BYTES (default 1M)
#                 --fb ADDR           frame buffer 0 (default 0x70800000)
#                 --fb-width W        default 1280, --fb-height H (default 720)
#                 --no-clear-gs-mem   no --clear-gs-mem for gsfpga_play (K67 used no clear)
#                 --play-arg ARG      one more option for gsfpga_play (more than one is allowed)
#                 --verify            check DIR/SHA256SUMS before the run
#                 --stop-on-fail      stop after the first FAIL
#                 --dry-run           gsfpga_play --dry-run. No access to the hardware.
#                                     Register reads and the front buffer read need the
#                                     commands of GS_SUITE_RD32 and GS_SUITE_FBSHOW, else NOT RUN.
#
#               Steps for each dump (one line PASS, FAIL or NOT RUN, then a summary):
#                 1. Read FB_COUNT, MEM_STATUS and CORE_STATUS (rd32.py, 32-bit reads).
#                 2. gsfpga_play --strict --verbose [--clear-gs-mem] --frames FRAME NAME.gsd.
#                    gsfpga_play writes zero into both frame buffers at the start. The RESET
#                    records of the dump reset the GS (CSR RESET). "timeout" stops a run
#                    that takes more than TIMEOUT_S (SIGTERM, after 10 s SIGKILL).
#                 3. Read the registers again.
#                 4. gs_fbshow.py --ppm writes the front buffer to RESULT/ID.board.ppm.
#                 5. gs_fbcmp.py compares it with NAME.fNNNNN.ppm (CPU GS) and writes
#                    RESULT/ID.diff.ppm. ID is NAME.fNNNNN.
#               PASS: gsfpga_play exit 0, last VSYNC record = FRAME, MEM_STATUS ERROR = 0,
#               CORE_STATUS bits 15..0 = 0, and the picture is IDENTICAL.
#               NOT RUN: the dump or the reference picture is missing, or a dry run.
#
#               Exit code 0: no FAIL and at least one PASS. 1: one FAIL or more.
#               2: usage error. 3: BLOCKED (no root, no UIO device "gs", wrong ID, a file
#               is missing, a checksum is wrong). 4: no FAIL and no PASS.
#
#               Environment (for a test without the board):
#                 GS_SUITE_PLAY    command of gsfpga_play (default DIR/gsfpga_play)
#                 GS_SUITE_RD32    command of rd32.py (default python3 DIR/rd32.py)
#                 GS_SUITE_FBSHOW  command of gs_fbshow.py (default python3 DIR/gs_fbshow.py)
#                 GS_SUITE_FBCMP   command of gs_fbcmp.py (default python3 DIR/gs_fbcmp.py)
#               The commands are split at spaces. Do not use paths with spaces.
#               The script exports GS_SUITE_NAME and GS_SUITE_FRAME for these commands.
#
#               CAUTION: A register read of the PL without the GS design can stop the CPU.
#               "timeout" cannot stop such a read. Do steps 6 to 9 of gs-bringup.md first.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -uo pipefail

usage() { sed -n '/^#  Description:/,/^#  Copyright/p' "$0" | sed 's/^#  \{0,1\}//' | sed '$d'; }

DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
LIST='' FRAME=15 TIMEOUT=120 OUT='' UIO='' REGS=0xB0000000
RING=0x70400000 RING_SIZE=1M FB=0x70800000 FB_W=1280 FB_H=720
CLEAR=1 VERIFY=0 STOP=0 DRY=0
PLAY_ARGS=() NAMES=()

while [ $# -gt 0 ]; do
  case "$1" in
    --dir) DIR=${2:?}; shift 2 ;;
    --list) LIST=${2:?}; shift 2 ;;
    --frame) FRAME=${2:?}; shift 2 ;;
    --timeout) TIMEOUT=${2:?}; shift 2 ;;
    --out) OUT=${2:?}; shift 2 ;;
    --uio) UIO=${2:?}; shift 2 ;;
    --regs) REGS=${2:?}; shift 2 ;;
    --ring) RING=${2:?}; shift 2 ;;
    --ring-size) RING_SIZE=${2:?}; shift 2 ;;
    --fb) FB=${2:?}; shift 2 ;;
    --fb-width) FB_W=${2:?}; shift 2 ;;
    --fb-height) FB_H=${2:?}; shift 2 ;;
    --no-clear-gs-mem) CLEAR=0; shift ;;
    --play-arg) PLAY_ARGS+=("${2:?}"); shift 2 ;;
    --verify) VERIFY=1; shift ;;
    --stop-on-fail) STOP=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "gs-board-suite: unknown option $1" >&2; exit 2 ;;
    *) NAMES+=("$1"); shift ;;
  esac
done
case "$FRAME$TIMEOUT" in *[!0-9]*) echo "gs-board-suite: --frame and --timeout need numbers" >&2; exit 2 ;; esac

PLAY=${GS_SUITE_PLAY:-$DIR/gsfpga_play}
RD32=${GS_SUITE_RD32:-python3 $DIR/rd32.py}
FBSHOW=${GS_SUITE_FBSHOW:-python3 $DIR/gs_fbshow.py}
FBCMP=${GS_SUITE_FBCMP:-python3 $DIR/gs_fbcmp.py}
[ "$DRY" = 1 ] && [ -z "${GS_SUITE_RD32:-}" ] && RD32=
[ "$DRY" = 1 ] && [ -z "${GS_SUITE_FBSHOW:-}" ] && FBSHOW=
[ -n "$LIST" ] || LIST=$DIR/suite.list
[ -n "$OUT" ] || OUT=$DIR/results/$(date +%Y%m%d-%H%M%S)

blocked() { echo "BLOCKED: $*" | tee -a "$OUT/summary.txt" >&2; exit 3; }

mkdir -p "$OUT" || { echo "gs-board-suite: cannot make $OUT" >&2; exit 3; }
: > "$OUT/summary.txt"
say() { echo "$*" | tee -a "$OUT/summary.txt"; }

# register address = base + offset, as 0x%08X
reg() { printf '0x%08X' $(( REGS + $1 )); }
ADDR_ID=$(reg 0x000) ADDR_FBST=$(reg 0x038) ADDR_FBCNT=$(reg 0x03C) ADDR_MEMST=$(reg 0x044) ADDR_CORE=$(reg 0x070)

# read_regs PREFIX: sets PREFIX_FBST, PREFIX_FBCNT, PREFIX_MEMST, PREFIX_CORE (empty if not read)
read_regs() {
  local p=$1 out a v
  eval "${p}_FBST= ${p}_FBCNT= ${p}_MEMST= ${p}_CORE="
  [ -n "$RD32" ] || return 1
  # shellcheck disable=SC2086
  out=$(timeout -k 2 10 $RD32 "$ADDR_FBST" "$ADDR_FBCNT" "$ADDR_MEMST" "$ADDR_CORE" 2>&1) || { echo "rd32: $out" >&2; return 1; }
  while read -r a v; do
    [[ "$v" =~ ^0x[0-9A-Fa-f]{1,8}$ ]] || continue
    case "$a" in
      "$ADDR_FBST") eval "${p}_FBST=$v" ;;
      "$ADDR_FBCNT") eval "${p}_FBCNT=$v" ;;
      "$ADDR_MEMST") eval "${p}_MEMST=$v" ;;
      "$ADDR_CORE") eval "${p}_CORE=$v" ;;
    esac
  done <<< "$out"
  return 0
}

say "gs-board-suite: $(date '+%Y-%m-%d %H:%M:%S'), host $(hostname), dir $DIR, out $OUT"
[ -f "$DIR/VERSION" ] && say "staged: $(tr '\n' ' ' < "$DIR/VERSION")"

# ---- preparation: tools, root, UIO, ID --------------------------------------------
for t in timeout awk; do command -v $t > /dev/null || blocked "command $t is missing"; done
[ -n "${GS_SUITE_PLAY:-}" ] || [ -x "$PLAY" ] || blocked "$PLAY is missing (gs-board-stage.sh)"
[ -n "${GS_SUITE_FBCMP:-}" ] || [ -f "$DIR/gs_fbcmp.py" ] || blocked "$DIR/gs_fbcmp.py is missing"
if [ "$VERIFY" = 1 ]; then
  [ -f "$DIR/SHA256SUMS" ] || blocked "$DIR/SHA256SUMS is missing"
  (cd "$DIR" && sha256sum --quiet -c SHA256SUMS) > "$OUT/verify.log" 2>&1 || blocked "checksums: see $OUT/verify.log"
  say "verify: SHA256SUMS OK"
fi
HW=()
if [ "$DRY" = 0 ]; then
  [ "$(id -u)" = 0 ] || blocked "run as root (/dev/mem and the UIO device)"
  [ -f "$DIR/rd32.py" ] && [ -f "$DIR/gs_fbshow.py" ] || [ -n "${GS_SUITE_RD32:-}" ] || blocked "rd32.py or gs_fbshow.py is missing"
  if [ -z "$UIO" ]; then
    for d in /sys/class/uio/uio*; do
      [ -r "$d/name" ] && [ "$(cat "$d/name")" = gs ] && UIO=/dev/${d##*/} && break
    done
  fi
  [ -n "$UIO" ] && [ -e "$UIO" ] || blocked "no UIO device with the name gs (device tree of zcu106_hdmi_gs, uio_pdrv_genirq)"
  # shellcheck disable=SC2086
  id=$(timeout -k 2 10 $RD32 "$ADDR_ID" 2>&1 | awk '{print $2}')
  say "uio: $UIO, ID $id"
  [ "$id" = 0x47530001 ] || blocked "ID register is $id, expected 0x47530001"
  HW=(--uio "$UIO" --ring "$RING" --ring-size "$RING_SIZE" --fb "$FB" --fb-width "$FB_W" --fb-height "$FB_H")
else
  say "dry run: gsfpga_play --dry-run, rd32 '${RD32:-none}', fbshow '${FBSHOW:-none}'"
fi
[ "$CLEAR" = 1 ] && CLEAR_ARG=(--clear-gs-mem) || CLEAR_ARG=()
say "gsfpga_play options: ${HW[*]:-} --strict --verbose ${CLEAR_ARG[*]:-} ${PLAY_ARGS[*]:-}"

# ---- list of the tests ------------------------------------------------------------
ENTRIES=()
if [ -f "$LIST" ]; then
  while read -r n f t _; do
    case "$n" in ''|'#'*) continue ;; esac
    ENTRIES+=("$n ${f:-$FRAME} ${t:-$TIMEOUT}")
  done < "$LIST"
  say "list: $LIST (${#ENTRIES[@]} entries)"
else
  for g in "$DIR"/*.gsd; do
    [ -f "$g" ] || continue
    n=${g##*/}; ENTRIES+=("${n%.gsd} $FRAME $TIMEOUT")
  done
  say "list: no $LIST, ${#ENTRIES[@]} dumps in $DIR with frame $FRAME"
fi
[ ${#ENTRIES[@]} -gt 0 ] || blocked "no dumps"

hex_or_na() { [ -n "$1" ] && echo "$1" || echo n/a; }

N_PASS=0 N_FAIL=0 N_NOTRUN=0
for e in "${ENTRIES[@]}"; do
  read -r name frame tmo <<< "$e"
  if [ ${#NAMES[@]} -gt 0 ]; then
    hit=0; for x in "${NAMES[@]}"; do [ "$x" = "$name" ] && hit=1; done
    [ $hit = 1 ] || continue
  fi
  case "$frame$tmo" in *[!0-9]*) say "NOT RUN $name: bad list line '$e'"; N_NOTRUN=$((N_NOTRUN + 1)); continue ;; esac
  fid=$(printf '%s.f%05d' "$name" "$frame")
  gsd=$DIR/$name.gsd ref=$DIR/$fid.ppm
  if [ ! -f "$gsd" ]; then say "NOT RUN $name frame $frame: no $gsd"; N_NOTRUN=$((N_NOTRUN + 1)); continue; fi
  if [ ! -f "$ref" ]; then say "NOT RUN $name frame $frame: no reference $ref"; N_NOTRUN=$((N_NOTRUN + 1)); continue; fi
  export GS_SUITE_NAME=$name GS_SUITE_FRAME=$frame
  t0=$(date +%s)
  why=()

  read_regs B 2> "$OUT/$fid.rd32.log"

  # 2. replay up to the frame
  if [ "$DRY" = 1 ]; then RUNARGS=(--dry-run); else RUNARGS=("${HW[@]}"); fi
  # shellcheck disable=SC2086
  timeout -k 10 "$tmo" $PLAY "${RUNARGS[@]}" --strict --verbose "${CLEAR_ARG[@]}" "${PLAY_ARGS[@]}" \
    --frames "$frame" "$gsd" > "$OUT/$fid.play.log" 2>&1
  prc=$?
  case $prc in
    0) ;;
    124|137) why+=("timeout ${tmo} s") ;;
    *) why+=("play exit $prc") ;;
  esac
  st=$(grep -m1 '^frames: started' "$OUT/$fid.play.log" | sed 's/^frames: //')
  last=$(grep -m1 '^vsync records:' "$OUT/$fid.play.log" | sed -n 's/.*frames [0-9]* to \([0-9]*\).*/\1/p')
  res=$(grep '^vsync [0-9]*:' "$OUT/$fid.play.log" | tail -1 | sed -n 's/.*frame result //p')
  [ -n "$st" ] || st=$(grep -m1 '^vsync records:' "$OUT/$fid.play.log" | sed 's/ (.*)//')
  [ -n "$last" ] && [ "$last" != "$frame" ] && why+=("last vsync frame $last")
  [ -z "$last" ] && [ $prc = 0 ] && why+=("no vsync statistics")

  # 3. registers after the run
  read_regs A 2>> "$OUT/$fid.rd32.log"
  regs="FB_STATUS $(hex_or_na "$A_FBST"), FB_COUNT $(hex_or_na "$A_FBCNT"), MEM_STATUS $(hex_or_na "$A_MEMST"), CORE_STATUS $(hex_or_na "$A_CORE")"
  if [ -n "$A_FBCNT" ] && [ -n "$B_FBCNT" ]; then
    df=$(( ((A_FBCNT & 0xFFFF) - (B_FBCNT & 0xFFFF)) & 0xFFFF ))
    dd=$(( ((A_FBCNT >> 16) - (B_FBCNT >> 16)) & 0xFFFF ))
    regs="$regs, frames +$df, drops +$dd"
  fi
  [ -n "$A_MEMST" ] && [ $(( A_MEMST & 2 )) != 0 ] && why+=("MEM_STATUS ERROR")
  [ -n "$A_CORE" ] && [ $(( A_CORE & 0xFFFF )) != 0 ] && why+=("CORE_STATUS flags $(printf '0x%04X' $(( A_CORE & 0xFFFF )))")

  # 4. front buffer to PPM, 5. compare
  cmpres="no compare"
  if [ -z "$FBSHOW" ]; then
    cmpres="compare NOT RUN"
  elif [ $prc = 124 ] || [ $prc = 137 ]; then
    cmpres="compare NOT RUN (timeout)"
  else
    rm -f "$OUT/$fid.board.ppm"
    # shellcheck disable=SC2086
    if timeout -k 5 60 $FBSHOW --regs "$REGS" --width "$FB_W" --height "$FB_H" --ppm "$OUT/$fid.board.ppm" \
         > "$OUT/$fid.fbshow.log" 2>&1 && [ -f "$OUT/$fid.board.ppm" ]; then
      # shellcheck disable=SC2086
      timeout -k 5 600 $FBCMP --diff "$OUT/$fid.diff.ppm" "$OUT/$fid.board.ppm" "$ref" > "$OUT/$fid.cmp.log" 2>&1
      crc=$?
      px=$(grep -m1 '^pixels:' "$OUT/$fid.cmp.log" | sed 's/^pixels: //')
      case $crc in
        0) cmpres="IDENTICAL ($px)" ;;
        1) cmpres="DIFFERENT ($px)"; why+=("picture differs") ;;
        *) cmpres="compare error $crc"; why+=("compare error $crc") ;;
      esac
    else
      cmpres="fbshow failed"; why+=("gs_fbshow failed")
    fi
  fi
  dt=$(( $(date +%s) - t0 ))
  info="$name frame $frame: play $prc (${st:-no statistics}, last ${res:-?}), $cmpres, $regs, ${dt} s"
  if [ ${#why[@]} -gt 0 ]; then
    say "FAIL $info [$(IFS=';'; echo "${why[*]}")]"; N_FAIL=$((N_FAIL + 1))
    [ "$STOP" = 1 ] && { say "stop after the first FAIL (--stop-on-fail)"; break; }
  elif [ -z "$FBSHOW" ]; then
    say "NOT RUN $info [no front buffer read]"; N_NOTRUN=$((N_NOTRUN + 1))
  else
    say "PASS $info"; N_PASS=$((N_PASS + 1))
  fi
done

say "summary: $N_PASS PASS, $N_FAIL FAIL, $N_NOTRUN NOT RUN (logs and pictures in $OUT)"
[ $N_FAIL -gt 0 ] && exit 1
[ $N_PASS -gt 0 ] && exit 0
exit 4
