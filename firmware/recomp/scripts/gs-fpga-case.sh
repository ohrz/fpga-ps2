#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Offline test of the FPGA GS backend with the register model
#  File       : gs-fpga-case.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: gs-fpga-case.sh ARCH SAMPLE   (PLAN M6d, firmware/recomp/docs/gs-fpga-backend.md)
#               ARCH is x86 or aarch64 (aarch64 runs with qemu-aarch64, QEMU_LD_PREFIX).
#               The program is RELINK/ARCH/ps2run-SAMPLE of FLOW=recomp make relink.
#               Steps (each prints PASS or FAIL):
#                 1. CPU GS with the patched runtime (PS2_GS=cpu, PS2_GS_DUMP): the dump and
#                    the frame hashes must be equal to the reference of make homebrew (x86).
#                 2. PS2_GS=fpga with the model, PS2_GS_FPGA_CLEAR=0: the ring content and the
#                    vsync records must be equal to the reference dump (gsdump_cmp.py).
#                 3. PS2_GS=fpga-mirror with the model: the same compare.
#                 4. PS2_GS=fpga with the model and the zero clear: ps2gsreplay (x86) replays the
#                    model dump, the frame hashes must be equal to the reference.
#                 5. PS2_GS=fpga with the model and --frames-dir: the run must end with exit 0
#                    and write the same frame files (the model has no drawing: the pictures are
#                    black, the step tests only the sync path).
#               Environment:
#                 SRC     the fork (default _Checkouts/ps2-native-recomp): games/hb-ARCH-SAMPLE
#                 REF     homebrew folder of make homebrew (x86/SAMPLE/gs.dump, x86/hashes.txt)
#                 RELINK  output folder of make relink
#                 REPLAY  ps2gsreplay for x86-64 (built with the patched runtime)
#                 OUT     output folder (default RELINK/case), the script writes OUT/ARCH/SAMPLE
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -uo pipefail
[ $# -eq 2 ] || { echo "usage: gs-fpga-case.sh ARCH SAMPLE" >&2; exit 2; }
arch=$1
g=$2
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC=${SRC:-$root/_Checkouts/ps2-native-recomp}
REF=${REF:?REF: homebrew folder of make homebrew}
RELINK=${RELINK:?RELINK: output folder of make relink}
REPLAY=${REPLAY:?REPLAY: ps2gsreplay for x86-64}
O=${OUT:-$RELINK/case}/$arch/$g
run=$RELINK/$arch/ps2run-$g
cmp_py=$root/firmware/recomp/tools/gsfpga/gsdump_cmp.py
for f in "$run" "$REPLAY" "$REF/x86/$g/gs.dump" "$REF/x86/hashes.txt" "$SRC/games/hb-$arch-$g/disc.iso"; do
    [ -e "$f" ] || { echo "NOT RUN $arch $g: no $f"; exit 0; }
done
rm -rf "$O"
mkdir -p "$O"/{cpu,fpga,mirror,clear,frames}
# a copy of the game folder: the runtime can write into it
cp -a "$SRC/games/hb-$arch-$g" "$O/game"
rm -rf "$O/game/explore_ram.bin" "$O/game/shots"
args=(--disc "$O/game/disc.iso" --game-dir "$O/game" --frames 600)
pics=(--frame-at 15 --frame-every 60)
result=0

frames_equal() {  # folder: frame hashes against the reference (frame lines only)
    diff <(cd "$1" && sha256sum frame_*.ppm | sed "s|^|$g |") <(grep "^$g [0-9a-f]\{64\} " "$REF/x86/hashes.txt") > /dev/null
}
step() {  # name, status
    if [ "$2" = 0 ]; then echo "PASS $arch $g $1"; else echo "FAIL $arch $g $1"; result=1; fi
}

(cd "$O/cpu" && PS2_GS=cpu PS2_GS_DUMP="$O/cpu/gs.dump" timeout 900 "$run" "${args[@]}" --frames-dir "$O/cpu" "${pics[@]}" > run.log 2>&1)
cmp -s "$O/cpu/gs.dump" "$REF/x86/$g/gs.dump"; step "1a CPU GS dump equal to the reference" $?
frames_equal "$O/cpu"; step "1b CPU GS frames equal to the reference" $?

(cd "$O/fpga" && PS2_GS=fpga PS2_GS_FPGA_MODEL="$O/fpga/model.dump" PS2_GS_FPGA_CLEAR=0 timeout 900 "$run" "${args[@]}" > run.log 2>&1)
step "2a fpga run exit" $?
python3 -I "$cmp_py" "$REF/x86/$g/gs.dump" "$O/fpga/model.dump" > "$O/fpga/cmp.log"; step "2b fpga ring stream equal to the reference dump" $?

(cd "$O/mirror" && PS2_GS=fpga-mirror PS2_GS_FPGA_MODEL="$O/mirror/model.dump" PS2_GS_FPGA_CLEAR=0 timeout 900 "$run" "${args[@]}" > run.log 2>&1)
step "3a fpga-mirror run exit" $?
python3 -I "$cmp_py" "$REF/x86/$g/gs.dump" "$O/mirror/model.dump" > "$O/mirror/cmp.log"; step "3b fpga-mirror ring stream equal to the reference dump" $?

(cd "$O/clear" && PS2_GS=fpga PS2_GS_FPGA_MODEL="$O/clear/model.dump" timeout 900 "$run" "${args[@]}" > run.log 2>&1)
step "4a fpga run with clear exit" $?
(cd "$O/clear" && timeout 900 "$REPLAY" "$O/clear/model.dump" --frames-dir "$O/clear" "${pics[@]}" > replay.log 2>&1)
frames_equal "$O/clear"; step "4b replay of the model dump: frames equal to the reference" $?

(cd "$O/frames" && PS2_GS=fpga PS2_GS_FPGA_MODEL="$O/frames/model.dump" timeout 900 "$run" "${args[@]}" --frames-dir "$O/frames" "${pics[@]}" > run.log 2>&1)
st=$?
[ "$st" = 0 ] && diff <(cd "$O/frames" && ls frame_*.ppm) <(cd "$O/cpu" && ls frame_*.ppm) > /dev/null; step "5 fpga run with --frames-dir (sync path, model pictures are black)" $?
exit $result
