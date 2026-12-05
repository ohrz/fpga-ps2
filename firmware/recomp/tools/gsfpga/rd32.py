#!/usr/bin/env python3
# ----------------------------------------------------------------------------------
#  Title      : 32-bit reads of physical addresses through /dev/mem
#  File       : rd32.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: rd32.py ADDR [ADDR ...]
#               Run it as root on the board. The script prints "0xADDR 0xVALUE" for each
#               address. It reads with one aligned 32-bit load. devmem2 "w" reads 64 bits
#               on aarch64, and an address 4 modulo 8 then gives "Bus error" on device
#               memory (KNOWLEDGE K67). The script writes no register.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
import mmap
import os
import sys

if len(sys.argv) < 2:
    sys.exit("usage: rd32.py ADDR [ADDR ...]")
fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
for a in sys.argv[1:]:
    p = int(a, 0)
    if p & 3:
        sys.exit("rd32.py: address 0x%X is not a multiple of 4" % p)
    base = p & ~(mmap.PAGESIZE - 1)
    m = mmap.mmap(fd, mmap.PAGESIZE, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
    v = memoryview(m).cast("I")[(p - base) // 4]
    print("0x%08X 0x%08X" % (p, v))
    m.close()
