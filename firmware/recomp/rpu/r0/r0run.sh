#!/bin/sh
# ----------------------------------------------------------------------------------
#  Title      : Board run of step RP0: overlay, start of R5F core 0, measurements
#  File       : r0run.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-24
# ----------------------------------------------------------------------------------
#  Description: r0run.sh [DIR]  (root on the board, DIR default /var/tmp/hb/rpu)
#               DIR has r0.elf, r0host and zcu106-rpu.dtbo (firmware/recomp/rpu/build.sh).
#               1. Applies the overlay with configfs (once, no new boot).
#               2. Sets the firmware path of the kernel to DIR and starts r0.elf on the
#                  remoteproc of r5f@0.
#               3. Runs the measurements of r0host. The output goes to DIR/r0.log.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -u
DIR=${1:-/var/tmp/hb/rpu}
LOG=$DIR/r0.log
exec >"$LOG" 2>&1
echo "== r0run $(date)"
uname -r
grep -l gs /sys/class/uio/uio*/name 2>/dev/null || echo "no GS UIO node: the PL test reads 0xB0000000 anyway"

CFG=/sys/kernel/config
mountpoint -q $CFG || mount -t configfs none $CFG
OV=$CFG/device-tree/overlays/rpu
if [ ! -d "$OV" ]; then
    mkdir "$OV" && cat "$DIR/zcu106-rpu.dtbo" >"$OV/dtbo"
fi
echo "overlay status: $(cat "$OV/status" 2>/dev/null)"
sleep 1
echo "== remoteproc"
RP=
for r in /sys/class/remoteproc/remoteproc*; do
    [ -d "$r" ] || continue
    echo "$r: $(cat "$r/name") $(cat "$r/state")"
    case $(cat "$r/name") in ffe00000.r5f) RP=$r ;; esac
done
[ -n "$RP" ] || { echo "no remoteproc of r5f@0"; dmesg | grep -iE "r5|remoteproc|rproc" | tail -20; exit 1; }
printf '%s' "$DIR" >/sys/module/firmware_class/parameters/path
[ "$(cat "$RP/state")" = running ] && echo stop >"$RP/state"
echo r0.elf >"$RP/firmware"
echo start >"$RP/state"
sleep 1
echo "state: $(cat "$RP/state")"
dmesg | grep -iE "r5|remoteproc|rproc" | tail -10

H=$DIR/r0host
echo "== status"; $H status
echo "== clock"; $H clock 50000000
echo "== ping"; $H ping 100000
echo "== chase with cache"
for b in 16384 65536 262144; do $H chase 0 $b 200000; done
echo "== chase without cache"; $H chase 1 131072 200000
echo "== PL reads"; $H pl 10000
echo "== copy DDR to BTCM"; $H copy 32768 0; $H copy 32768 1
echo "== A53 cache operations at EL0"; $H civac 1048576
echo "== sampler 50000 clocks (100 us), 2 s"; $H sample 50000 2 "$DIR/r0.samp"
echo "== status after"; $H status
echo "== OCM and bl31"
grep -iE "ocm|bl31|atf" /proc/iomem
dmesg | grep -iE "bl31|psci|optee" | head -5
echo "== done"
