#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Self-check of fpga-ps2 without hardware
#  File       : selfcheck.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: make test (without FLOW). Needs no board, no Vivado and no root:
#                 1. each clone is at its pin in firmware/recomp/checkouts.txt
#                 2. each symbolic link of the repository points to a file or directory
#                 3. bash -n and shellcheck (if installed) of each shell script of fpga-ps2
#                 4. make -n of each flow x board x action: a board must dry-run each action of
#                    the flows in its PLATFORM_FLOWS, and each other flow must refuse the board.
#                    The kernel build must merge the fragments of RECOMP_KERNEL_FRAGMENTS
#                 5. the uEnv.txt block of each board: no placeholder left, the boot menu number
#                    and the variable names are not in the uEnv.txt of the base system
#                 6. to 8. host tests of gsfpga, gsfpga_play and gs_fbcmp
#                 9. unit test of the FPGA GS backend against the x86-64 runtime of the fork
#                10. unit test of the ALSA sound of the fork (host/alsa_out.cpp, PLAN M7) with the
#                    ALSA plugins null and file (x86-64, needs libasound.so.2, no sound card)
#                11. ASD-STE100 check of the Markdown files (ste-check.mjs, PLAN D5 and O2, needs
#                    node and the clone _Checkouts/ASD-STE100)
#                12. synthetic tests of the fight report (M14-R1a)
#               Exit code 1 and one FAIL line for each problem.
#               Environment: XILINX_VIVADO (default /opt/Xilinx/2025.2/Vivado, the script uses only
#               the version), SHELLCHECK=0 does not run shellcheck.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root" || exit 2
export XILINX_VIVADO=${XILINX_VIVADO:-/opt/Xilinx/2025.2/Vivado}
export LC_ALL=C
fail=0
failed() { echo "FAIL: $*"; fail=1; }

echo "== 1. clones at their pins"
firmware/recomp/scripts/checkout.sh --check --all 2>&1 | sed 's/^/   /'; [ "${PIPESTATUS[0]}" = 0 ] || failed "pins of firmware/recomp/checkouts.txt (make checkouts)"

echo "== 2. symbolic links"
n=0
while IFS= read -r l; do
    n=$((n + 1))
    [ -e "$l" ] || failed "link $l -> $(readlink "$l") points to nothing"
done < <(find . \( -path ./_Checkouts -o -path ./firmware/build -o -path ./.git \) -prune -o -type l -print)
echo "   $n links"

echo "== 3. shell scripts (bash -n, shellcheck)"
mapfile -t scripts < <(git ls-files -co --exclude-standard '*.sh' | while read -r f; do [ -L "$f" ] || echo "$f"; done)
for s in "${scripts[@]}"; do bash -n "$s" || failed "syntax $s"; done
echo "   ${#scripts[@]} scripts parsed"
if [ "${SHELLCHECK:-1}" = 1 ] && command -v shellcheck >/dev/null; then
    shellcheck -S warning "${scripts[@]}" && echo "   shellcheck clean" || failed "shellcheck"
else
    echo "   shellcheck not run (not installed or SHELLCHECK=0)"
fi

echo "== 4. make -n of each flow x board x action"
flows=$(ls Makefiles/*/Makefile | sed 's|Makefiles/\(.*\)/Makefile|\1|')
boards=$(ls firmware/targets/*/platform.mk | sed 's|firmware/targets/\(.*\)/platform.mk|\1|')
actions="create build xsa-export launch setup checkout patch collect copy clean system-dts package write uenv install tftpboot tftp-copy tools check autotests homebrew gsreplay sim gs-stats synth-ooc mutate board-stage board-collect gsplay gs-board-stage relink"
runs=0
for flow in $flows; do
    for b in $boards; do
        supported=$(sed -n 's/^PLATFORM_FLOWS[[:space:]]*:=//p' "firmware/targets/$b/platform.mk")
        if [[ " $supported " == *" $flow "* ]]; then
            for a in $actions help; do
                out=$(env PLATFORM=$b FLOW=$flow TOPLEVEL=t_$b SDCARD=/dev/sdz make -n "$a" 2>&1)
                rc=$?
                runs=$((runs + 1))
                # accepted: an action that the flow does not have, and a recursive make into a
                # build directory that does not exist (make -n also runs $(MAKE) -C ...)
                if [ $rc -ne 0 ] && ! grep -qE "No rule to make target|firmware/build/.*: No such file or directory" <<<"$out"; then
                    failed "make -n: PLATFORM=$b FLOW=$flow $a (rc=$rc)"; echo "$out" | tail -3 | sed 's/^/      /'
                fi
            done
        else
            out=$(PLATFORM=$b FLOW=$flow TOPLEVEL=t_$b make -n build 2>&1)
            runs=$((runs + 1))
            grep -q "not supported by this flow" <<<"$out" || failed "make -n: PLATFORM=$b FLOW=$flow must refuse $b"
        fi
    done
done
echo "   $runs dry runs"
# the extensions of firmware/recomp/mk/<flow>.mk: the kernel build merges RECOMP_KERNEL_FRAGMENTS
for b in $boards; do
    frags=$(PLATFORM=$b make -s --no-print-directory -f Makefiles/kernel/Makefile -f - pv <<< 'pv: ; @echo $(RECOMP_KERNEL_FRAGMENTS)' 2>/dev/null)
    for f in $frags; do
        [ -f "$f" ] || failed "$b: kernel fragment $f does not exist"
        # the output first, then grep: with pipefail, grep -q can stop make with SIGPIPE
        out=$(PLATFORM=$b FLOW=kernel make -n build 2>&1)
        grep -q "merge_config.sh .*$f" <<<"$out" \
            && echo "   $b: kernel build merges $f" || failed "$b: kernel build does not merge $f"
    done
done

echo "== 5. uEnv.txt blocks"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for b in $boards; do
    [ -f "firmware/targets/$b/netboot/uEnv-recomp.txt" ] || continue
    if ! PLATFORM=$b FLOW=netboot NETBOOT_DIR="$tmp/$b" make -s uenv >"$tmp/out" 2>&1; then
        failed "uenv $b"; sed 's/^/      /' "$tmp/out"; continue
    fi
    block=$tmp/$b/uEnv-recomp.txt
    base=firmware/targets/$b/files/uEnv.txt
    n=$(grep -c '^bootmenu_[0-9]*=' "$block")
    [ "$n" = 1 ] || failed "$b: $n boot menu entries in the block (must be 1)"
    names=$(sed -n 's/^\([A-Za-z0-9_]*\)=.*/\1/p' "$block")
    for v in $names; do
        grep -q "^$v=" "$base" && failed "$b: $v is also in $base"
    done
    echo "   $b: $(sed -n 's/^\(bootmenu_[0-9]*\)=\([^=]*\)=.*/\1 "\2"/p' "$block"), $(wc -w <<<"$names") variables"
done

echo "== 6. gsfpga host test (C library of the FPGA GS against a register model)"
if command -v clang-18 >/dev/null; then
    mkdir -p firmware/build/gsfpga
    if clang-18 -std=c11 -Wall -Wextra -Werror -O2 -Ifirmware/recomp/hdl/gs firmware/recomp/tools/gsfpga/test_gsfpga.c \
            firmware/recomp/tools/gsfpga/gsfpga.c -o firmware/build/gsfpga/test_gsfpga >"$tmp/gsfpga" 2>&1 \
       && firmware/build/gsfpga/test_gsfpga >>"$tmp/gsfpga" 2>&1; then
        echo "   $(tail -1 "$tmp/gsfpga")"
    else
        failed "gsfpga host test"; tail -20 "$tmp/gsfpga" | sed 's/^/      /'
    fi
else
    echo "   NOT RUN: clang-18 is not installed"
fi

echo "== 7. gsfpga_play host test (replay of a GS dump against a register model)"
if command -v clang-18 >/dev/null; then
    mkdir -p firmware/build/gsfpga
    g=firmware/recomp/tools/gsfpga
    if clang-18 -std=c11 -Wall -Wextra -Werror -O2 -Ifirmware/recomp/hdl/gs $g/test_gsfpga_play.c $g/gsfpga_play.c \
            $g/gsfpga.c -o firmware/build/gsfpga/test_gsfpga_play >"$tmp/gsplay" 2>&1 \
       && clang-18 -std=c11 -Wall -Wextra -Werror -O2 -Ifirmware/recomp/hdl/gs -I/usr/include/drm $g/gsfpga_play_main.c \
            $g/gsfpga_play.c $g/gsfpga.c $g/gs_drm.c -o firmware/build/gsfpga/gsfpga_play >>"$tmp/gsplay" 2>&1 \
       && firmware/build/gsfpga/test_gsfpga_play >>"$tmp/gsplay" 2>&1; then
        echo "   $(tail -1 "$tmp/gsplay")"
    else
        failed "gsfpga_play host test"; tail -20 "$tmp/gsplay" | sed 's/^/      /'
    fi
else
    echo "   NOT RUN: clang-18 is not installed"
fi

echo "== 8. gs_fbcmp self-test (compare of the FPGA GS front buffer with a CPU GS picture)"
if command -v python3 >/dev/null; then
    if python3 -I firmware/recomp/tools/gsfpga/gs_fbcmp.py --self-test >"$tmp/fbcmp" 2>&1; then
        echo "   $(tail -1 "$tmp/fbcmp")"
    else
        failed "gs_fbcmp self-test"; grep -v '^PASS' "$tmp/fbcmp" | tail -20 | sed 's/^/      /'
    fi
else
    echo "   NOT RUN: python3 is not installed"
fi

echo "== 9. FPGA GS backend of the runtime (unit test with the register model, x86-64)"
# needs the x86-64 runtime of the fork with the backend (FLOW=recomp make relink, PLAN M6)
fork=_Checkouts/ps2-native-recomp
lib=$(ls firmware/build/*/recomp/x86/libps2runtime.a 2>/dev/null | head -1)
if ! command -v clang++-18 >/dev/null; then
    echo "   NOT RUN: clang++-18 is not installed"
# grep -c reads all of the output (grep -q with pipefail can stop nm with SIGPIPE)
elif [ -z "$lib" ] || [ "$(nm -C "$lib" 2>/dev/null | grep -c ' T ps2::gs::tap::make_fpga')" = 0 ]; then
    echo "   NOT RUN: no x86-64 runtime with the FPGA GS backend (PLATFORM=<board> FLOW=recomp make relink)"
elif [ -n "$(find $fork/runtime/src $fork/CMakeLists.txt firmware/recomp/tools/gsfpga/gsfpga.c firmware/recomp/tools/gsfpga/gs_drm.c \
        -newer "$lib" \( -name '*.cpp' -o -name '*.hpp' -o -name '*.c' -o -name '*.h' -o -name CMakeLists.txt \) 2>/dev/null | head -1)" ]; then
    echo "   NOT RUN: $lib is older than the sources (FLOW=recomp make relink)"
else
    mkdir -p firmware/build/gsfpga "$tmp/backend"
    if clang++-18 -std=gnu++20 -O1 -Wall -Wextra -DPS2_GS_FPGA -I$fork/runtime/src/gs -I$fork/runtime/src -isystem $fork/runtime/include \
            firmware/recomp/tools/gsfpga/test_fpga_backend.cpp "$lib" -ldl -lpthread -lm -o firmware/build/gsfpga/test_fpga_backend \
            >"$tmp/backend.log" 2>&1 \
       && firmware/build/gsfpga/test_fpga_backend "$tmp/backend" >>"$tmp/backend.log" 2>&1; then
        echo "   $(grep -c '^PASS' "$tmp/backend.log") checks, $(tail -1 "$tmp/backend.log")"
    else
        failed "FPGA GS backend unit test"; grep -v '^PASS' "$tmp/backend.log" | tail -20 | sed 's/^/      /'
    fi
fi

echo "== 10. ALSA sound of the run without a window (unit test, plugins null and file, x86-64)"
fork=_Checkouts/ps2-native-recomp
if [ ! -f $fork/host/alsa_out.cpp ]; then
    echo "   NOT RUN: the fork has no host/alsa_out.cpp"
elif ! command -v clang++-18 >/dev/null; then
    echo "   NOT RUN: clang++-18 is not installed"
# grep without -q reads all of the output (grep -q with pipefail can stop ldconfig with SIGPIPE)
elif ! ldconfig -p 2>/dev/null | grep 'libasound\.so\.2 ' > /dev/null; then
    echo "   NOT RUN: libasound.so.2 is not installed (package libasound2t64)"
else
    mkdir -p firmware/build/alsa "$tmp/alsa"
    if clang++-18 -std=gnu++20 -O2 -Wall -Wextra -Werror -I$fork/host $fork/tests/alsa_out_test.cpp $fork/host/alsa_out.cpp \
            $fork/host/alsa_pcm.cpp $fork/host/stretch.cpp -ldl -lpthread -o firmware/build/alsa/ps2alsatest >"$tmp/alsa.log" 2>&1 \
       && firmware/build/alsa/ps2alsatest "$tmp/alsa" >>"$tmp/alsa.log" 2>/dev/null; then
        echo "   $(grep -c '^PASS' "$tmp/alsa.log") checks, $(tail -1 "$tmp/alsa.log")"
    else
        failed "ALSA unit test"; grep -v '^PASS' "$tmp/alsa.log" | tail -20 | sed 's/^/      /'
    fi
fi

echo "== 11. ASD-STE100 check of the Markdown files"
if ! command -v node >/dev/null; then
    echo "   NOT RUN: node is not installed"
elif [ ! -f _Checkouts/ASD-STE100/lib/ste-engine.js ]; then
    echo "   NOT RUN: no clone _Checkouts/ASD-STE100 (make checkouts)"
else
    mapfile -t docs < <(git ls-files -co --exclude-standard '*.md' | grep -v '^_Checkouts/')
    if node firmware/recomp/scripts/ste-check.mjs "${docs[@]}" >"$tmp/ste.log" 2>&1; then
        echo "   ${#docs[@]} files, 0 errors"
    else
        failed "ASD-STE100 check (node firmware/recomp/scripts/ste-check.mjs FILE.md)"; grep -v '^PASS' "$tmp/ste.log" | head -40 | sed 's/^/      /'
    fi
fi

echo "== 12. fight report (synthetic logs and counters)"
python3 firmware/recomp/scripts/test_p60_report.py || failed "fight report"

if [ $fail = 0 ]; then echo "SELFCHECK PASS"; else echo "SELFCHECK FAIL"; exit 1; fi
