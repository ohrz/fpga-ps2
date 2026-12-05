#!/usr/bin/env python3
# ----------------------------------------------------------------------------------
#  Title      : Copy the front frame buffer of the FPGA GS to the HDMI console and to a PPM file
#  File       : gs_fbshow.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: gs_fbshow.py [--mem PATH] [--regs ADDR] [--width W] [--height H]
#                            [--fbdev PATH] [--fb-stride N] [--fb-size WxH] [--ppm FILE]
#               Run it as root on the board after gsfpga_play. The FPGA GS writes XRGB8888
#               frames into two buffers in the reserved memory (KNOWLEDGE K66). Linux shows
#               only its own DRM plane on HDMI. This script reads FB_STATUS FRONT and
#               FB_BASE0 or FB_BASE1 (gs_regs.h), maps the front buffer with /dev/mem and
#               writes it as a PPM file (--ppm). With --fbdev PATH it also copies it row by
#               row into an fbdev. The fbdev of the ZCU106 HDMI output (xlnxdrmfb) accepts
#               no write and no mmap (KNOWLEDGE K67). For HDMI, use gs_drmshow.
#               The script reads registers with 32-bit accesses only. It writes no register.
#               /dev/mem read() does not work for a no-map region on arm64, thus the
#               script uses mmap. The kernel maps a no-map region as device memory. An
#               unaligned or a block access to device memory can fault. Thus the script
#               reads the buffer only with byte loads (slices with a step) into normal memory.
#               --fbdev none (default): no copy to an fbdev.
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
import argparse
import mmap
import os
import struct
import sys

OFF_FB_BASE0 = 0x030
OFF_FB_BASE1 = 0x034
OFF_FB_STATUS = 0x038
FB_STATUS_FRONT = 1 << 1
PAGE = mmap.PAGESIZE


def map_phys(fd, phys, size, write=False):
    """Map size bytes at the physical address phys. Returns (map, offset in the map)."""
    base = phys & ~(PAGE - 1)
    delta = phys - base
    prot = mmap.PROT_READ | (mmap.PROT_WRITE if write else 0)
    m = mmap.mmap(fd, delta + size, mmap.MAP_SHARED, prot, offset=base)
    return m, delta


def read32(m, off):
    # one aligned 32-bit load through a memoryview cast (no byte-wise access to the registers)
    return memoryview(m).cast("I")[off // 4]


def sysfs(name, default):
    try:
        with open("/sys/class/graphics/fb0/" + name) as f:
            return f.read().strip()
    except OSError:
        return default


def main():
    ap = argparse.ArgumentParser(description="Show the front frame buffer of the FPGA GS")
    ap.add_argument("--mem", default="/dev/mem")
    ap.add_argument("--regs", type=lambda s: int(s, 0), default=0xB0000000)
    ap.add_argument("--width", type=int, default=1280, help="gsfpga_play --fb-width")
    ap.add_argument("--height", type=int, default=720, help="gsfpga_play --fb-height")
    ap.add_argument("--fbdev", default="none")
    ap.add_argument("--fb-stride", type=int, default=None, help="default: /sys/class/graphics/fb0/stride")
    ap.add_argument("--fb-size", default=None, help="WxH, default: /sys/class/graphics/fb0/virtual_size")
    ap.add_argument("--ppm", default=None)
    a = ap.parse_args()

    fd = os.open(a.mem, os.O_RDWR | os.O_SYNC)
    regs, ro = map_phys(fd, a.regs, 0x1000)
    status = read32(regs, ro + OFF_FB_STATUS)
    front = 1 if status & FB_STATUS_FRONT else 0
    phys = read32(regs, ro + (OFF_FB_BASE1 if front else OFF_FB_BASE0))
    print("FB_STATUS 0x%08x, front buffer %d at 0x%08x" % (status, front, phys))
    stride = a.width * 4
    buf, bo = map_phys(fd, phys, stride * a.height)
    src = memoryview(buf)[bo:bo + stride * a.height]

    if a.fbdev != "none":
        fstride = a.fb_stride if a.fb_stride is not None else int(sysfs("stride", "0"))
        fw, fh = (a.fb_size or sysfs("virtual_size", "0,0").replace(",", "x")).split("x")
        fw, fh = int(fw), int(fh)
        if fstride < fw * 4 or fw == 0 or fh == 0:
            sys.exit("gs_fbshow: no usable fbdev values (stride %d, size %dx%d)" % (fstride, fw, fh))
        rows = min(fh, a.height)
        cols = min(fw, a.width) * 4
        row = bytearray(cols)
        with open(a.fbdev, "r+b") as fb:
            for y in range(rows):
                line = src[y * stride:y * stride + cols]
                for k in range(4):
                    row[k::4] = line[k::4]
                fb.seek(y * fstride)
                fb.write(row)
        print("copied %d rows of %d bytes to %s (stride %d)" % (rows, cols, a.fbdev, fstride))

    if a.ppm:
        with open(a.ppm, "wb") as f:
            f.write(b"P6\n%d %d\n255\n" % (a.width, a.height))
            row = bytearray(a.width * 3)
            for y in range(a.height):
                line = src[y * stride:(y + 1) * stride]
                # XRGB8888 in little endian: bytes B, G, R, X
                row[0::3] = line[2::4]
                row[1::3] = line[1::4]
                row[2::3] = line[0::4]
                f.write(row)
        print("wrote %s (%dx%d)" % (a.ppm, a.width, a.height))
    # the maps and the file close at the exit of the process (slices of src keep the map open)
    os.close(fd)


if __name__ == "__main__":
    main()
