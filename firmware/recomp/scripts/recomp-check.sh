#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Tests of ps2-native-recomp for aarch64 with qemu-aarch64
#  File       : recomp-check.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-07
# ----------------------------------------------------------------------------------
#  Description: recomp-check.sh SRC BUILD TOOLCHAIN   (PLATFORM=... FLOW=recomp make check)
#               Runs the tests of the CI of the fork (.github/workflows/ci.yml, "Tests without
#               a disc") with the aarch64 build in BUILD. The PC runs the aarch64 programs with
#               qemu-aarch64 through binfmt_misc (QEMU_LD_PREFIX). The tests that compile C++ get
#               cxx-aarch64.sh. tests/disc_boot.py gets TOOLCHAIN through CMAKE_TOOLCHAIN_FILE.
#               Node.js older than 20 gets the option --experimental-wasm-return_call (KNOWLEDGE K15).
#               One PASS or FAIL line for each test. Exit code 1 if a test fails.
#               Environment: RECOMP_SYSROOT, RECOMP_LD, RECOMP_CPU, RECOMP_CLANG, QEMU_LD_PREFIX.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -uo pipefail
[ $# -eq 3 ] || { sed -n 's/^#  Description: /  /p; s/^#               /  /p' "$0" | sed '/^  -/q' >&2; exit 2; }
src=$(cd "$1" && pwd)
build=$(cd "$2" && pwd)
toolchain=$3
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
cxx=$here/cxx-aarch64.sh
: "${QEMU_LD_PREFIX:?QEMU_LD_PREFIX is not set}"
[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || { echo "FAIL binfmt_misc has no qemu-aarch64 (package qemu-user-static)"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
node_major=$(node --version 2>/dev/null | sed 's/^v\([0-9]*\).*/\1/')
if [ -n "$node_major" ] && [ "$node_major" -lt 20 ]; then
    mkdir -p "$work/bin"
    printf '#!/bin/sh\nexec %s --experimental-wasm-return_call "$@"\n' "$(command -v node)" > "$work/bin/node"
    chmod +x "$work/bin/node"
    export PATH=$work/bin:$PATH
fi

# The tests of the fork that call clang++ by name get RECOMP_CLANG. The Xilinx environment has an older clang++ in PATH.
mkdir -p "$work/bin"
ln -s "$(command -v "${RECOMP_CLANG:-clang++-18}")" "$work/bin/clang++"
export PATH=$work/bin:$PATH

pass=0
fail=0
run() {
    local name=$1 t0=$SECONDS
    shift
    if "$@" > "$work/$name.log" 2>&1; then
        echo "PASS $name ($((SECONDS - t0)) s)"
        pass=$((pass + 1))
    else
        echo "FAIL $name ($((SECONDS - t0)) s)"
        tail -5 "$work/$name.log" | sed 's/^/      /'
        fail=$((fail + 1))
    fi
}

cd "$src" || exit 1
run ps2thbasetest "$build/ps2thbasetest"
run ps2sifcmdtest "$build/ps2sifcmdtest"
run ps2savetest "$build/ps2savetest" "$work/savetest"
run ps2discinputtest "$build/ps2discinputtest"
run ps2iopboundstest "$build/ps2iopboundstest"
# the render of the sound chip against a copy of the render before the change (fork tests/spu2_render.cpp, K255)
run ps2spu2test "$build/ps2spu2test" 5000 4
# the page protection of the IOP code check (fork tests/iop_protect.cpp, KNOWLEDGE K317), only in the fork branches after the pin
if [ -f tests/iop_protect.cpp ]; then
    run iopprotect-build "$cxx" -std=gnu++20 -O1 -Iruntime/src -Iruntime/include tests/iop_protect.cpp "$build/libps2runtime.a" \
        -lpthread -ldl -o "$build/ps2iopprotecttest"
    run iopprotect "$build/ps2iopprotecttest"
fi
# the MMI operations and hld128/hst128 against the lane formulas (fork tests/mmi_neon.cpp, KNOWLEDGE K302, K319)
run mmitest-build "$cxx" -std=gnu++20 -O2 -Iruntime/include tests/mmi_neon.cpp -o "$build/ps2mmitest"
run mmitest "$build/ps2mmitest"
# the four-lane VU0 macro arithmetic and the deferred segments against the scalar functions (fork tests/vu_macro_simd.cpp, K320)
run vumacrotest-build "$cxx" -std=gnu++20 -O2 -Wno-ignored-attributes -Iruntime/include -Iruntime/src tests/vu_macro_simd.cpp -o "$build/ps2vumacrotest"
run vumacrotest "$build/ps2vumacrotest" 200000
run stretchtest-build "$cxx" -std=c++20 -O2 tests/stretch_test.cpp host/stretch.cpp -o "$build/stretchtest"
run stretchtest "$build/stretchtest"
# the ALSA sound of the run without a window (fork host/alsa_out.cpp, PLAN M7 of fpga-ps2): plugins null and file
if [ -f host/alsa_out.cpp ]; then
    mkdir -p "$work/alsatest"
    run alsatest-build "$cxx" -std=gnu++20 -O2 -Ihost tests/alsa_out_test.cpp host/alsa_out.cpp host/alsa_pcm.cpp host/stretch.cpp \
        -ldl -lpthread -o "$build/ps2alsatest"
    run alsatest "$build/ps2alsatest" "$work/alsatest"
fi
# codegen_unit_cc also compiles with preserve_none when the clang 20 of firmware/build/zcu106/recomp/clang20 is there (KNOWLEDGE K315),
# else the test writes NOT RUN for that part
cc19=$here/../../build/zcu106/recomp/clang20/bin/clang++-20
[ -x "$cc19" ] && export PS2_CLANG19=$cc19
for t in analysis_tailcall elf_bss codegen_fallthrough codegen_labels codegen_delay_loop codegen_hot_split codegen_preempt_exit codegen_long_groups codegen_leaf_functions codegen_unit_cc codegen_vec_copies; do
    # the tests of the newer generator options are only in the fork branches after the pin (KNOWLEDGE K307, K309)
    [ -f "tests/$t.py" ] || continue
    run "$t" python3 "tests/$t.py" --recompiler build/tools/eerecomp
done
# the guard pointers of --group-base at the ends of the RAM and of the scratchpad window (fork tests/hot_group_base.py)
[ -f tests/hot_group_base.py ] && run hot_group_base python3 tests/hot_group_base.py --recompiler build/tools/eerecomp --cxx "${RECOMP_CLANG:-clang++-18}"
run disc_boot env PS2_VU_CXX="$cxx" CMAKE_TOOLCHAIN_FILE="$toolchain" python3 tests/disc_boot.py \
    --recompiler build/tools/eerecomp --runtime "$build/libps2runtime.a" --cxx "${RECOMP_CLANG:-clang++-18}"
run fpu_half_damage python3 tests/fpu_half_damage.py "$cxx"
run test_vu_codegen python3 scripts/test_vu_codegen.py "$cxx"
run test_vu0_codegen env CXX="$cxx" python3 scripts/test_vu0_codegen.py
echo "recomp-check: $pass PASS, $fail FAIL"
[ "$fail" = 0 ]
