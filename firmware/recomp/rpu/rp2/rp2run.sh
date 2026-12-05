#!/bin/sh
# ----------------------------------------------------------------------------------
#  Title      : Board script of step RP2: IOP replay on the A53 and on R5F core 0
#  File       : rp2run.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-24
# ----------------------------------------------------------------------------------
#  Description: rp2run.sh <log>...   (root, on the board)
#               DIR (default /var/tmp/hb/rpu) has r0.elf, r0host, zcu106-rpu.dtbo and
#               rp2/rp2.bin, rp2/iop_replay. The logs come from PS2_IOP_REC (fork branch
#               exp/rp2-iop-replay). The output goes to DIR/rp2.log.
#               The replay program of the R5F uses the memory of the GS (0x70000000):
#               the script stops if a ps2run process runs. At the end it stops core 0.
#               An IOP log (.iopr) also runs with only the interpreter (noaot).
#               An SPU2 log (.spur) runs the replay of render_tick.
#               If rp2/rp2_thumb.bin exists (the replay in Thumb-2 code, entry in ARM
#               code), each log also runs with it.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
DIR=${DIR:-/var/tmp/hb/rpu}
exec >"$DIR/rp2.log" 2>&1
echo "== rp2run $(date)"
if pgrep -x ps2run >/dev/null; then echo "a ps2run process runs: stop"; exit 1; fi
OV=/sys/kernel/config/device-tree/overlays/rpu
if [ ! -d "$OV" ]; then
    mountpoint -q /sys/kernel/config || mount -t configfs none /sys/kernel/config
    mkdir "$OV" && cat "$DIR/zcu106-rpu.dtbo" >"$OV/dtbo"
    sleep 1
fi
RP=
for r in /sys/class/remoteproc/remoteproc*; do
    case $(cat "$r/name") in ffe00000.r5f) RP=$r ;; esac
done
[ -n "$RP" ] || { echo "no remoteproc of R5F core 0"; exit 1; }
printf '%s' "$DIR" >/sys/module/firmware_class/parameters/path
[ "$(cat "$RP/state")" = running ] && echo stop >"$RP/state"
echo r0.elf >"$RP/firmware"
echo start >"$RP/state"
sleep 1
"$DIR/r0host" status
for log in "$@"; do
    echo "== A53 replay (core 2) $log"
    taskset -c 2 "$DIR/rp2/iop_replay" "$log" check | head -3
    taskset -c 2 "$DIR/rp2/iop_replay" "$log" | head -2
    taskset -c 2 "$DIR/rp2/iop_replay" "$log"
    echo "== R5F replay $log"
    "$DIR/r0host" rp2 "$DIR/rp2/rp2.bin" "$log" check | head -3
    "$DIR/r0host" rp2 "$DIR/rp2/rp2.bin" "$log"
    if [ -f "$DIR/rp2/rp2_thumb.bin" ]; then
        echo "== R5F replay, Thumb-2 code (rp2_thumb.bin) $log"
        "$DIR/r0host" rp2 "$DIR/rp2/rp2_thumb.bin" "$log"
    fi
    case $log in
    *.iopr)
        echo "== only the interpreter (noaot) $log"
        taskset -c 2 "$DIR/rp2/iop_replay" "$log" noaot | head -2
        "$DIR/r0host" rp2 "$DIR/rp2/rp2.bin" "$log" noaot
        ;;
    esac
done
"$DIR/r0host" status
echo stop >"$RP/state"
echo "state: $(cat "$RP/state")"
echo "== done"
