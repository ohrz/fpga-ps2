#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Homebrew programs on the board: stage, collect (PLAN M4)
#  File       : homebrew-board.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: homebrew-board.sh stage OUT SRC NFS_ROOT
#                   copy the aarch64 build of each sample in OUT/elf (homebrew.sh run with the
#                   tag aarch64) into NFS_ROOT/var/tmp/hb/<sample>: ps2run and the game directory
#                   without links. Also copy homebrew-board-run.sh. /var/tmp of the root file
#                   system is writable for all users, thus the step needs no root.
#               homebrew-board.sh collect OUT NFS_ROOT
#                   copy the hashes of the board run into OUT/board/hashes.txt. Then
#                   homebrew.sh compare OUT x86 board compares them.
#               On the board (console, as root): /var/tmp/hb/homebrew-board-run.sh FRAMES SAMPLE...
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
usage() { sed -n 's/^#  Description: /  /p; s/^#               /  /p' "$0" | sed '/^  -/q' >&2; exit 2; }
[ $# -ge 3 ] || usage
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cmd=$1
out=$2

case $cmd in
stage)
    [ $# -eq 4 ] || usage
    src=$(cd "$3" && pwd)
    hb=$4/var/tmp/hb
    [ -d "$4/var/tmp" ] || { echo "homebrew-board.sh: $4 is not a root file system" >&2; exit 2; }
    mkdir -p "$hb"
    install -m 755 "$here/homebrew-board-run.sh" "$hb/homebrew-board-run.sh"
    staged=()
    for elf in "$out"/elf/*.elf; do
        sample=$(basename "$elf" .elf)
        name=hb-aarch64-$sample
        if [ ! -x "$src/build/native-$name/ps2run" ]; then
            echo "skip $sample: no aarch64 build (homebrew.sh run OUT aarch64 ...)"
            continue
        fi
        mkdir -p "$hb/$sample/game"
        install -m 755 "$src/build/native-$name/ps2run" "$hb/$sample/ps2run"
        # -L: disc.iso is a link to a path of the PC
        rsync -aL --delete --exclude shots --exclude explore_ram.bin --exclude explore.log \
            "$src/games/$name/" "$hb/$sample/game/"
        staged+=("$sample")
    done
    echo "staged in $hb: ${staged[*]}"
    echo "on the board: /var/tmp/hb/homebrew-board-run.sh 600 ${staged[*]}"
    ;;
collect)
    [ $# -eq 3 ] || usage
    hb=$3/var/tmp/hb
    mkdir -p "$out/board"
    cat "$hb"/*/hashes.txt > "$out/board/hashes.txt"
    cat "$hb"/*/time.txt > "$out/board/times.txt"
    echo "$(grep -c ' stop ' "$out/board/hashes.txt") samples in $out/board/hashes.txt"
    cat "$out/board/times.txt"
    ;;
*)
    usage
    ;;
esac
