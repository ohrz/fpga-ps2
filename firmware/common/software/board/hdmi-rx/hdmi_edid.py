#!/usr/bin/env python3
"""EDID for an FPGA HDMI input, as hex for "v4l2-ctl --set-edid pad=0,file=...".

    hdmi_edid.py --name "RK7100 1080p" --product 0x7100 1080p60 1080p50 > board.edid.hex

Lists only the given CEA-861 modes (the first one is the preferred/native mode and the
detailed timing of the base block), RGB 8 bit, no deep color, no YCbCr, no interlaced
modes: a source then sends exactly what the capture path takes.  (With a generic HDMI EDID
sources picked 1080i with 10-bit deep color.)  Basic audio (LPCM 2ch) keeps sources in
HDMI mode; 640x480p60 is the mandatory fallback.  Board-neutral: the rk7100 (ADV7611) uses
it, the per-board file sits in firmware/targets/<board>/sw/hdmi/.

--dvi leaves out audio and the HDMI vendor block: the source then sends DVI, without data
islands (audio, InfoFrames in the blanking), for a decoder that only knows DVI (Digilent
dvi2rgb on the Zybo Z7-20 took the data islands for video).
"""
import argparse
import sys

# CEA-861 timings: VIC, pixel clock kHz, (active, front porch, sync, back porch) per axis
MODES = {
    "1080p60": (16, 148500, (1920, 88, 44, 148), (1080, 4, 5, 36)),
    "1080p50": (31, 148500, (1920, 528, 44, 148), (1080, 4, 5, 36)),
    "720p60": (4, 74250, (1280, 110, 40, 220), (720, 5, 5, 20)),
    "720p50": (19, 74250, (1280, 440, 40, 220), (720, 5, 5, 20)),
}
IMAGE_MM = (527, 296)   # 16:9 picture size in the detailed timing


def checksum(block):
    return block + bytes([(-sum(block)) & 0xff])


def descriptor(tag, payload):
    return bytes([0, 0, 0, tag, 0]) + payload


def detailed_timing(mode):
    _, khz, (ha, hfp, hs, hbp), (va, vfp, vs, vbp) = MODES[mode]
    hb, vb = hfp + hs + hbp, vfp + vs + vbp
    hmm, vmm = IMAGE_MM
    return bytes([
        (khz // 10) & 0xff, (khz // 10) >> 8,
        ha & 0xff, hb & 0xff, ((ha >> 8) << 4) | (hb >> 8),
        va & 0xff, vb & 0xff, ((va >> 8) << 4) | (vb >> 8),
        hfp & 0xff, hs & 0xff, ((vfp & 0xf) << 4) | (vs & 0xf),
        ((hfp >> 8) << 6) | ((hs >> 8) << 4) | ((vfp >> 4) << 2) | (vs >> 4),
        hmm & 0xff, vmm & 0xff, ((hmm >> 8) << 4) | (vmm >> 8),
        0, 0,
        0x1e,   # digital separate sync, +vsync, +hsync
    ])


def refresh(mode):
    _, khz, h, v = MODES[mode]
    return khz * 1000 / (sum(h) * sum(v))


def edid(modes, name, product, dvi=False):
    max_khz = max(MODES[m][1] for m in modes)
    vmin = int(min(refresh(m) for m in modes)) - 1
    vmax = int(max(refresh(m) for m in modes) + 0.5) + 2
    range_limits = bytes([vmin, vmax, 30, 83, -(-max_khz // 10000), 0x00, 0x0a]) + b" " * 6
    base = (bytes.fromhex("00ffffffffffff00")
            + bytes.fromhex("2e74")                    # manufacturer "KST"
            + product.to_bytes(2, "little") + bytes(4)  # product code, serial 0
            + bytes([40, 2026 - 1990])                 # week 40/2026
            + bytes.fromhex("0103")                    # EDID 1.3
            + bytes.fromhex("80351e780a")              # digital, 53x30 cm, gamma 2.2, RGB, preferred timing
            + bytes.fromhex("ee91a3544c99260f5054")    # sRGB chromaticity
            + bytes.fromhex("200000")                  # established timings: 640x480@60 only
            + bytes.fromhex("01" * 16)                 # no standard timings
            + detailed_timing(modes[0])
            + descriptor(0xfd, range_limits)           # vertical/horizontal rates, max pixel clock
            + descriptor(0xfc, (name[:12] + "\n").encode().ljust(13, b" "))
            + descriptor(0x10, bytes(13))
            + bytes([1]))                              # one extension block
    assert len(base) == 127

    vics = bytes([MODES[m][0] | (0x80 if i == 0 else 0) for i, m in enumerate(modes)])
    video = bytes([0x40 | len(vics)]) + vics          # video: the modes, first one native
    if dvi:
        blocks, flags = video, 0x01                   # no basic audio, 1 native DTD
    else:
        blocks = (bytes.fromhex("23090707")           # audio: LPCM 2ch, 32/44.1/48 kHz, 16/20/24 bit
                  + bytes.fromhex("83010000")         # speaker allocation: FL/FR
                  + video
                  + bytes.fromhex("67030c00100000")   # HDMI VSDB: PA 1.0.0.0, no deep color,
                  + bytes([-(-max_khz // 5000)]))     # max TMDS clock
        flags = 0x41                                  # basic audio, 1 native DTD
    cta = bytes([0x02, 0x03, 4 + len(blocks), flags]) + blocks   # CTA-861 rev 3
    cta += bytes(127 - len(cta))
    return checksum(base) + checksum(cta)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("modes", nargs="+", choices=sorted(MODES), help="first = preferred")
    ap.add_argument("--name", default="FPGA HDMI in", help="monitor name (12 characters)")
    ap.add_argument("--product", type=lambda s: int(s, 0), default=0x0001, help="product code")
    ap.add_argument("--dvi", action="store_true", help="no audio, no HDMI vendor block: the source sends DVI")
    args = ap.parse_args()
    data = edid(args.modes, args.name, args.product, args.dvi)
    for i in range(0, len(data), 16):
        sys.stdout.write(data[i:i + 16].hex() + "\n")


if __name__ == "__main__":
    main()
