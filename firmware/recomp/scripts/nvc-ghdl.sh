#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : GHDL command line on the nvc simulator
#  File       : nvc-ghdl.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
# ----------------------------------------------------------------------------------
#  Description: nvc-ghdl.sh -a|-e|-r [GHDL options] ...
#               The script takes the GHDL calls of the Makefile and of hdl-mutate.sh
#               and runs nvc (LLVM back end). nvc is about 19 times faster than the
#               mcode back end of GHDL 5.0 (KNOWLEDGE K64).
#               -a [opts] FILE...       analysis into ./work (nvc -a)
#               -e [opts] [-gN=V] TOP   writes the generics into .nvc-gen-TOP. nvc
#                                       sets generics at elaboration, thus the
#                                       elaboration occurs in -r.
#               -r [opts] TOP [-gN=V]   elaboration with the generics of -e and of
#                                       -r (the generics of -r win), then the run
#               Options: --std=08 (nvc --std=2008), --stop-time=T (run option),
#               --ieee-asserts=disable (global option --ieee-warnings=off).
#               Other options give an error, so that a difference is not hidden.
#               Environment: NVC=nvc, NVC_HEAP=1g (heap of the simulation, -H).
#               The exit code is the exit code of nvc.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -u
NVC=${NVC:-nvc}
NVC_HEAP=${NVC_HEAP:-1g}
mode=${1:-}
shift || true
std=2008
gens=()
runopts=()
glob=()
rest=()
for a in "$@"; do
    case "$a" in
        --std=08)      std=2008 ;;
        --std=93*)     std=1993 ;;
        --stop-time=*) runopts+=("$a") ;;
        --ieee-asserts=disable) glob+=("--ieee-warnings=off") ;;
        -g*)           gens+=("$a") ;;
        -*)            echo "nvc-ghdl.sh: option $a is not known" >&2; exit 2 ;;
        *)             rest+=("$a") ;;
    esac
done

case "$mode" in
    -a)
        exec "$NVC" --std="$std" -a "${rest[@]}" ;;
    -e)
        [ "${#rest[@]}" = 1 ] || { echo "nvc-ghdl.sh: -e needs one top unit" >&2; exit 2; }
        printf '%s\n' "${gens[@]}" > ".nvc-gen-${rest[0]}" ;;
    -r)
        [ "${#rest[@]}" = 1 ] || { echo "nvc-ghdl.sh: -r needs one top unit" >&2; exit 2; }
        top=${rest[0]}
        # generics of -e first, then the generics of -r: the last value of a name wins
        declare -A val=()
        order=()
        if [ -f ".nvc-gen-$top" ]; then
            while IFS= read -r g; do
                [ -n "$g" ] || continue
                n=${g%%=*}; [ -n "${val[$n]+x}" ] || order+=("$n"); val[$n]=$g
            done < ".nvc-gen-$top"
        fi
        for g in "${gens[@]}"; do
            n=${g%%=*}; [ -n "${val[$n]+x}" ] || order+=("$n"); val[$n]=$g
        done
        all=()
        for n in "${order[@]}"; do all+=("${val[$n]}"); done
        exec "$NVC" --std="$std" "${glob[@]}" -H "$NVC_HEAP" -e "$top" "${all[@]}" -r "${runopts[@]}" ;;
    *)
        echo "usage: nvc-ghdl.sh -a|-e|-r [options] ..." >&2; exit 2 ;;
esac
