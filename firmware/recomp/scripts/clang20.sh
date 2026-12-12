#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : clang 20 for the board build without an installation
#  File       : clang20.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-12-06
# ----------------------------------------------------------------------------------
#  Description: clang20.sh [DIR]
#               Downloads the clang 20 packages of Ubuntu 24.04 (apt-get download, no sudo), unpacks them into
#               DIR/root and writes wrappers into DIR/bin (clang-20, clang++-20, llvm-profdata-20, llvm-size-20,
#               llvm-objdump-20). Then it makes DIR/rd, the resource dir with the aarch64 profile runtime
#               (pgo-rt.sh). Default DIR: firmware/build/zcu106/recomp/clang20. gow2-board-build.sh uses this
#               clang by default (KNOWLEDGE K315, K318).
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
dir="$(realpath -m "${1:-$repo/firmware/build/zcu106/recomp/clang20}")"
packages=(clang-20 libclang-common-20-dev libclang-cpp20 libllvm20 llvm-20 libclang-rt-20-dev libclang1-20)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd "$tmp" && apt-get download "${packages[@]}" > /dev/null)
rm -rf "${dir:?}/root" "${dir:?}/bin"
mkdir -p "$dir/root" "$dir/bin"
for deb in "$tmp"/*.deb; do dpkg-deb -x "$deb" "$dir/root"; done
version=$(dpkg-deb -f "$(ls "$tmp"/clang-20_*.deb)" Version)
for tool in clang clang++ llvm-profdata llvm-size llvm-objdump; do
    cat > "$dir/bin/$tool-20" <<WRAP
#!/bin/sh
# Wrapper for the clang 20 tools from the Ubuntu packages, unpacked without an installation (clang20.sh, KNOWLEDGE K315).
R=$dir/root
LD_LIBRARY_PATH=\$R/usr/lib/x86_64-linux-gnu:\$R/usr/lib/llvm-20/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH} exec \$R/usr/lib/llvm-20/bin/$tool "\$@"
WRAP
    chmod +x "$dir/bin/$tool-20"
done
"$dir/bin/clang++-20" --version | head -1
RECOMP_CLANG="$dir/bin/clang-20" RECOMP_RT_VERSION="${version#*:}" "$here/pgo-rt.sh" "$dir/rd"
echo "PASS clang20: $dir (packages $version)"
