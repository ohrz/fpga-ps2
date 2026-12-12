#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Clang resource directory with the aarch64 profile runtime (PGO)
#  File       : pgo-rt.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-14
# ----------------------------------------------------------------------------------
#  Description: pgo-rt.sh DIR
#               Makes DIR, a copy of the resource directory of the clang of the PC, and adds
#               lib/linux/libclang_rt.profile-aarch64.a from the arm64 package libclang-rt-<N>-dev
#               of Ubuntu Ports (the same version as the clang of the PC). The clang of the PC has
#               only the profile runtime for x86. Give DIR to the toolchain file as RECOMP_PGO_GEN
#               (KNOWLEDGE K186).
#               Environment: RECOMP_CLANG (default clang-18) is the clang of the build. RECOMP_RT_VERSION is the
#               version of the package when the clang is not an installed package of the PC (KNOWLEDGE K315).
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
dir=${1:?usage: pgo-rt.sh DIR}
clang=${RECOMP_CLANG:-clang-18}
major=$($clang -dumpversion | cut -d. -f1)
pkg=libclang-rt-${major}-dev
ver=${RECOMP_RT_VERSION:-$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || true)}
if [ -z "$ver" ]; then
	echo "ERROR: $pkg is not installed on the PC, thus its version is not known (set RECOMP_RT_VERSION)" >&2
	exit 1
fi
deb=${pkg}_${ver#*:}_arm64.deb
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
url=http://ports.ubuntu.com/pool/universe/l/llvm-toolchain-${major}/$deb
curl -sfL -o "$tmp/$deb" "$url" || { echo "ERROR: cannot download $url" >&2; exit 1; }
dpkg-deb -x "$tmp/$deb" "$tmp/x"
lib=$(find "$tmp/x" -name libclang_rt.profile-aarch64.a | head -1)
test -n "$lib" || { echo "ERROR: $deb has no libclang_rt.profile-aarch64.a" >&2; exit 1; }
rm -rf "$dir"
mkdir -p "$(dirname "$dir")"
cp -a "$($clang -print-resource-dir)" "$dir"
mkdir -p "$dir/lib/linux"
cp "$lib" "$dir/lib/linux/"
echo "PASS pgo-rt: $dir/lib/linux/libclang_rt.profile-aarch64.a ($deb)"
