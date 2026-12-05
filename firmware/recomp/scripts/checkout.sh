#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Clone the external sources of fpga-ps2 and check out their pins
#  File       : checkout.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: checkout.sh NAME...          clone each source (one time) into _Checkouts/NAME
#                                            and check out the commit of firmware/recomp/checkouts.txt
#               checkout.sh --check NAME...  only compare: exit 1 if a clone is not at its pin
#               checkout.sh --all | --check --all   all sources of the table
#               The options column can name the original repository of a fork
#               (upstream=<url>). The script adds it as the remote "upstream".
#               The script does not change a clone that has local changes.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
table=$root/firmware/recomp/checkouts.txt

check=0
if [ "${1:-}" = --check ]; then check=1; shift; fi
[ $# -gt 0 ] || { sed -n 's/^#  Description: /  /p; s/^#               /  /p' "$0" | sed '/^  -/q' >&2; exit 2; }
if [ "$1" = --all ]; then
    mapfile -t names < <(awk '$1 !~ /^#/ && NF >= 4 {print $1}' "$table")
else
    names=("$@")
fi

rc=0
for name in "${names[@]}"; do
    read -r url rev options < <(awk -v n="$name" '$1 == n && $1 !~ /^#/ {print $2, $4, $5; exit}' "$table") || true
    [ -n "${rev:-}" ] || { echo "checkout.sh: no line for '$name' in $table" >&2; exit 2; }
    dir=$root/_Checkouts/$name
    head=$(git -C "$dir" rev-parse HEAD 2>/dev/null || echo none)

    if [ $check = 1 ]; then
        if [ "$head" = "$rev" ]; then
            echo "$name at the pin ${rev:0:7}"
        else
            echo "$name: clone $dir is at ${head:0:7}, pin is ${rev:0:7} (checkout.sh $name, or move the pin)" >&2
            rc=1
        fi
        continue
    fi

    if [ ! -d "$dir/.git" ]; then
        mkdir -p "$(dirname "$dir")"
        git clone -q "$url" "$dir"
    fi
    up=$(sed -n 's/.*upstream=\([^,[:space:]]*\).*/\1/p' <<<"${options:-}")
    if [ -n "$up" ] && ! git -C "$dir" remote get-url upstream >/dev/null 2>&1; then
        git -C "$dir" remote add upstream "$up"
    fi
    if [ "$head" != "$rev" ]; then
        if ! git -C "$dir" diff --quiet || ! git -C "$dir" diff --cached --quiet; then
            echo "checkout.sh: $dir has local changes, the script does not change it" >&2
            exit 1
        fi
        git -C "$dir" cat-file -e "$rev^{commit}" 2>/dev/null || git -C "$dir" fetch -q origin
        git -C "$dir" checkout -q --detach "$rev"
    fi
    echo "$name at the pin ${rev:0:7} ($dir)"
done
exit $rc
