#!/bin/bash
# ----------------------------------------------------------------------------------
#  Title      : Offset check of the GS register map
#  File       : gs-regs-check.sh
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
# ----------------------------------------------------------------------------------
#  Description: gs-regs-check.sh OUT_DIR
#               The script compares the constants C_OFF_<name> of gs_regs.vhd and of
#               gs_regs_tb.vhd with the defines GS_REGS_OFF_<name> of gs_regs.h.
#               Each constant C_OFF_<name> of gs_top_tb.vhd and of gs_top_core_tb.vhd must
#               be in the header with the same value (both use only a part of the map).
#               It also compares the ID value and the reset values of CSR and IMR.
#               Each constant C_BIT_<name> (a bit number n) of gs_regs.vhd must be in the
#               header as GS_REGS_<name> with the value (1u << n).
#               It writes the sorted lists into OUT_DIR. Exit code 0 is PASS.
#               Run it from the root of the repository.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
set -u
G=firmware/recomp/hdl/gs
D=${1:?usage: gs-regs-check.sh OUT_DIR}
mkdir -p "$D"
conv() { python3 -c 'import sys; [print(l.split()[0], int(l.split()[1],16)) for l in sys.stdin]' | sort; }
vhd() { grep -E '^\s*constant C_OFF_' "$1" | sed -E 's/.*C_OFF_([A-Z0-9_]+)\s*:\s*natural\s*:=\s*16#([0-9A-Fa-f]+)#.*/\1 \2/' | conv; }
hdr() { grep -E '^#define GS_REGS_OFF_' $G/gs_regs.h | sed -E 's/#define GS_REGS_OFF_([A-Z0-9_]+)\s+0x([0-9A-Fa-f]+)u.*/\1 \2/' | conv; }
vhd $G/gs_regs.vhd > "$D/off_dut.txt"
vhd $G/tb/gs_regs_tb.vhd > "$D/off_tb.txt"
hdr > "$D/off_hdr.txt"
rc=0
[ -s "$D/off_hdr.txt" ] || { echo "no offsets in gs_regs.h"; rc=1; }
diff "$D/off_dut.txt" "$D/off_hdr.txt" && echo "VHDL = header ($(wc -l < "$D/off_hdr.txt") offsets)" || rc=1
diff "$D/off_tb.txt" "$D/off_hdr.txt" && echo "testbench = header" || rc=1
vhd $G/tb/gs_top_tb.vhd > "$D/off_top.txt"
bad=$(comm -23 "$D/off_top.txt" "$D/off_hdr.txt")
[ -s "$D/off_top.txt" ] && [ -z "$bad" ] && echo "gs_top_tb in header ($(wc -l < "$D/off_top.txt") offsets)" \
    || { echo "gs_top_tb offsets not in the header: ${bad:-none found}"; rc=1; }
vhd $G/tb/gs_top_core_tb.vhd > "$D/off_topcore.txt"
bad=$(comm -23 "$D/off_topcore.txt" "$D/off_hdr.txt")
[ -s "$D/off_topcore.txt" ] && [ -z "$bad" ] && echo "gs_top_core_tb in header ($(wc -l < "$D/off_topcore.txt") offsets)" \
    || { echo "gs_top_core_tb offsets not in the header: ${bad:-none found}"; rc=1; }
grep -E '^\s*constant C_BIT_' $G/gs_regs.vhd | sed -E 's/.*C_BIT_([A-Z0-9_]+)\s*:\s*natural\s*:=\s*([0-9]+).*/\1 \2/' | sort > "$D/bit_dut.txt"
grep -E '^#define GS_REGS_[A-Z0-9_]+\s+\(1u << [0-9]+\)' $G/gs_regs.h \
    | sed -E 's/#define GS_REGS_([A-Z0-9_]+)\s+\(1u << ([0-9]+)\).*/\1 \2/' | sort > "$D/bit_hdr.txt"
bad=$(comm -23 "$D/bit_dut.txt" "$D/bit_hdr.txt")
[ -s "$D/bit_dut.txt" ] && [ -z "$bad" ] && echo "bits of gs_regs.vhd in header ($(wc -l < "$D/bit_dut.txt") bits)" \
    || { echo "bits of gs_regs.vhd not in the header: ${bad:-none found}"; rc=1; }
grep -q 'GS_REGS_ID_VALUE 0x47530001u' $G/gs_regs.h && grep -q 'C_ID : std_logic_vector(31 downto 0) := x"47530001"' $G/gs_regs.vhd \
    && echo "ID equal" || { echo "ID differs"; rc=1; }
grep -q 'CSR_RESET_VALUE      0x551B4000u' $G/gs_regs.h && grep -q 'x"551B" & "01"' $G/gs_regs.vhd \
    && echo "CSR reset equal" || { echo "CSR reset differs"; rc=1; }
grep -q 'IMR_RESET_VALUE      0x00007F00u' $G/gs_regs.h && grep -q 'x"0000000000007F00"' $G/gs_regs.vhd \
    && echo "IMR reset equal" || { echo "IMR reset differs"; rc=1; }
exit $rc
