#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Sysroot for the aarch64 cross-build, made from the root file system
#  File       : sysroot.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: sysroot.sh ROOTFS SYSROOT
#               Makes SYSROOT, a view of the Ubuntu 24.04 root file system ROOTFS:
#                 SYSROOT/usr  link to ROOTFS/usr
#                 SYSROOT/lib  link to usr/lib (the merged /usr of Ubuntu)
#                 SYSROOT/ldscripts/libc.so, libm.so   copies of the linker scripts
#               The linker scripts of glibc name absolute paths (/lib/aarch64-linux-gnu/libm.so.6).
#               GNU ld adds the sysroot to these paths only if the script is physically in the
#               sysroot. The script of ROOTFS is not (SYSROOT/usr is a link). The copies use the
#               prefix "=" (sysroot) and /usr/lib. The link options put SYSROOT/ldscripts first
#               (-L). The script needs no root and does not change ROOTFS.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
[ $# -eq 2 ] || { sed -n 's/^#  Description: /  /p; s/^#               /  /p' "$0" | sed '/^  -/q' >&2; exit 2; }
rootfs=$(cd "$1" && pwd)
sysroot=$2
multiarch=usr/lib/aarch64-linux-gnu

[ -f "$rootfs/$multiarch/crt1.o" ] || { echo "sysroot.sh: $rootfs has no $multiarch/crt1.o (libc6-dev)" >&2; exit 1; }
[ -d "$rootfs/usr/include/c++" ] || { echo "sysroot.sh: $rootfs has no usr/include/c++ (libstdc++-dev)" >&2; exit 1; }

mkdir -p "$sysroot/ldscripts"
ln -sfn "$rootfs/usr" "$sysroot/usr"
ln -sfn usr/lib "$sysroot/lib"
for s in libc.so libm.so; do
    grep -q 'GNU ld script' "$rootfs/$multiarch/$s" || { echo "sysroot.sh: $rootfs/$multiarch/$s is not a linker script" >&2; exit 1; }
    sed -E 's#([ (])/(usr/)?lib/#\1=/usr/lib/#g' "$rootfs/$multiarch/$s" > "$sysroot/ldscripts/$s"
    ! grep -qE '[ (]/(usr/)?lib/' "$sysroot/ldscripts/$s" || { echo "sysroot.sh: absolute path left in $sysroot/ldscripts/$s" >&2; exit 1; }
done
echo "sysroot $sysroot (view of $rootfs)"
