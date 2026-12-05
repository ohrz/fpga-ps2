#!/bin/sh
# ----------------------------------------------------------------------------------
#  Title      : Run the recompiled homebrew programs on the board (PLAN M4)
#  File       : homebrew-board-run.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: homebrew-board-run.sh FRAMES SAMPLE...   (on the board, in /var/tmp/hb)
#               Runs each sample with the options of homebrew.sh run (CPU GS, a picture at
#               frame 15 and each 60 frames). Writes <sample>/hashes.txt (SHA-256 of each
#               picture) and <sample>/time.txt (wall time of the run). With --frames-dir, the
#               runtime uses one thread, thus the time is not the speed of a normal run.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
[ $# -ge 2 ] || { echo "usage: $0 FRAMES SAMPLE..." >&2; exit 2; }
frames=$1
shift
cd "$(dirname "$0")" || exit 1
for s in "$@"; do
    rm -rf "$s/frames"
    mkdir -p "$s/frames"
    t0=$(date +%s.%N)
    (cd "$s/frames" && PS2_GS=cpu ../ps2run --disc ../game/disc.iso --game-dir ../game --frames "$frames" \
        --frames-dir "$PWD" --frame-at 15 --frame-every 60) > "$s/run.log" 2>&1
    t1=$(date +%s.%N)
    stop=$(grep -m1 '^\[ee\] stopped' "$s/run.log")
    secs=$(awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", b - a }')
    echo "$s $frames frames $secs s ($(uname -m), $(nproc) cores), $stop" | tee "$s/time.txt"
    (cd "$s/frames" && sha256sum frame_*.ppm 2>/dev/null | sed "s|^|$s |") > "$s/hashes.txt"
    echo "$s stop ${stop#\[ee\] }" >> "$s/hashes.txt"
done
echo RUN-DONE
