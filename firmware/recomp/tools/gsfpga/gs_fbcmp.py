#!/usr/bin/env python3
# ----------------------------------------------------------------------------------
#  Title      : Compare the front buffer of the FPGA GS with a picture of the CPU GS
#  File       : gs_fbcmp.py
#  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
#  Company    : OHRZ
#  Created    : 2026-11-08
#  License    : MIT
# ----------------------------------------------------------------------------------
#  Description: gs_fbcmp.py [options] BOARD_PPM REF_PPM
#               gs_fbcmp.py --self-test
#               BOARD_PPM is the front buffer of the FPGA GS (gs_fbshow.py --ppm, for
#               example 1280 x 720). REF_PPM is a live picture of the CPU GS
#               (frames/frame_NNNNN.ppm of a homebrew run). The script finds the
#               rectangle of the GS picture in the front buffer and compares each pixel.
#
#               Placement (gs_fbout.vhd, KNOWLEDGE K59 and K60). W and H are the size of
#               REF_PPM, FB_W and FB_H are the size of BOARD_PPM:
#                 WF = W * H_REP, HF = H * V_REP
#                 x0 = ((FB_W - WF) / 2 / 4) * 4 if WF < FB_W, else 0 (cut at the right)
#                 y0 = (FB_H - HF) / 2           if HF < FB_H, else 0 (cut at the bottom)
#               The divisions round down. gs_top_axi uses H_REP = V_REP = 1.
#               The border outside the rectangle keeps old data. gsfpga_play writes zero
#               into the buffers at the start. The script counts the border pixels that
#               are not black. These pixels are a note, or a difference with --border.
#
#               --offset X,Y replaces the placement of gs_fbout. If the picture is not
#               identical at the placement, the script searches the offset with the
#               fewest differences (not with --no-search). The result of the search is
#               only a note. The verdict uses the placement, except with --accept-search.
#
#               Output: a short report on stdout. The last line is "RESULT IDENTICAL",
#               "RESULT DIFFERENT" or "RESULT ERROR".
#               --diff FILE writes a PPM with the size of the rectangle: a dark grey
#               copy of REF_PPM, and magenta for each pixel that differs.
#               Exit code 0: identical. 1: different. 2: error (file, format, option).
#               --self-test makes pictures in memory and tests the script itself.
#               Python 3 standard library only (the board and the PC).
# ----------------------------------------------------------------------------------
#  Copyright (c) 2026 by OHRZ
# ----------------------------------------------------------------------------------
import argparse
import os
import sys
import tempfile

EXIT_IDENTICAL = 0
EXIT_DIFFERENT = 1
EXIT_ERROR = 2


class CmpError(Exception):
    """A problem with a file, a format or an option (exit code 2)."""


class Image:
    """An RGB picture: width, height and the rows as one bytes object (3 bytes for each pixel)."""

    def __init__(self, width, height, data):
        if len(data) != width * height * 3:
            raise CmpError("picture data has %d bytes, %dx%d needs %d" % (len(data), width, height, width * height * 3))
        self.width = width
        self.height = height
        self.data = bytes(data)

    def row(self, y, x=0, n=None):
        n = self.width - x if n is None else n
        start = (y * self.width + x) * 3
        return self.data[start:start + n * 3]


def read_ppm(path):
    """Read a binary PPM (P6) with maxval 255. Comments in the header are allowed."""
    try:
        with open(path, "rb") as f:
            raw = f.read()
    except OSError as e:
        raise CmpError("cannot read %s: %s" % (path, e.strerror))
    fields = []
    pos = 0
    while len(fields) < 4:
        while pos < len(raw) and raw[pos:pos + 1].isspace():
            pos += 1
        if pos < len(raw) and raw[pos:pos + 1] == b"#":
            while pos < len(raw) and raw[pos:pos + 1] not in (b"\n", b"\r"):
                pos += 1
            continue
        start = pos
        while pos < len(raw) and not raw[pos:pos + 1].isspace() and raw[pos:pos + 1] != b"#":
            pos += 1
        if start == pos:
            raise CmpError("%s: the PPM header is not complete" % path)
        fields.append(raw[start:pos])
    if fields[0] != b"P6":
        raise CmpError("%s: not a binary PPM (P6), magic %r" % (path, fields[0][:8]))
    try:
        width, height, maxval = int(fields[1]), int(fields[2]), int(fields[3])
    except ValueError:
        raise CmpError("%s: bad numbers in the PPM header" % path)
    if width <= 0 or height <= 0 or maxval != 255:
        raise CmpError("%s: unsupported PPM (%dx%d, maxval %d)" % (path, width, height, maxval))
    pos += 1  # exactly one white space character after maxval
    need = width * height * 3
    data = raw[pos:pos + need]
    if len(data) != need:
        raise CmpError("%s: %d bytes of pixel data, %dx%d needs %d" % (path, len(data), width, height, need))
    return Image(width, height, data)


def write_ppm(path, img):
    try:
        with open(path, "wb") as f:
            f.write(b"P6\n%d %d\n255\n" % (img.width, img.height))
            f.write(img.data)
    except OSError as e:
        raise CmpError("cannot write %s: %s" % (path, e.strerror))


def repeat(img, h_rep, v_rep):
    """Repeat each pixel h_rep times and each row v_rep times (the repeat of gs_fbout)."""
    if h_rep == 1 and v_rep == 1:
        return img
    out = bytearray()
    for y in range(img.height):
        src = img.row(y)
        if h_rep == 1:
            line = src
        else:
            line = bytearray(len(src) * h_rep)
            for k in range(h_rep):
                for c in range(3):
                    line[k * 3 + c::3 * h_rep] = src[c::3]
            line = bytes(line)
        for _ in range(v_rep):
            out += line
    return Image(img.width * h_rep, img.height * v_rep, out)


def hdl_placement(fb_w, fb_h, wf, hf):
    """Offset and visible size of the rectangle as gs_fbout computes them."""
    if wf >= fb_w:
        x0, nx = 0, fb_w
    else:
        x0, nx = ((fb_w - wf) // 2 // 4) * 4, wf
    if hf >= fb_h:
        y0, ny = 0, fb_h
    else:
        y0, ny = (fb_h - hf) // 2, hf
    return x0, y0, nx, ny


def compare_at(board, ref, x0, y0, nx, ny, want_list=0, want_diff=False):
    """Compare ref[0:ny, 0:nx] with board at (x0, y0). Returns a dict with the counts."""
    res = {"pixels": nx * ny, "differ": 0, "max_diff": 0, "bbox": None, "list": [], "diff_mask": None}
    mask = bytearray(nx * ny) if want_diff else None
    bx0 = by0 = None
    bx1 = by1 = -1
    for y in range(ny):
        b = board.row(y0 + y, x0, nx)
        r = ref.row(y, 0, nx)
        if b == r:
            continue
        for x in range(nx):
            i = x * 3
            if b[i:i + 3] == r[i:i + 3]:
                continue
            d = max(abs(b[i] - r[i]), abs(b[i + 1] - r[i + 1]), abs(b[i + 2] - r[i + 2]))
            res["differ"] += 1
            if d > res["max_diff"]:
                res["max_diff"] = d
            if bx0 is None or x < bx0:
                bx0 = x
            if by0 is None:
                by0 = y
            bx1 = max(bx1, x)
            by1 = y
            if len(res["list"]) < want_list:
                res["list"].append((x, y, tuple(b[i:i + 3]), tuple(r[i:i + 3])))
            if mask is not None:
                mask[y * nx + x] = 1
    if bx0 is not None:
        res["bbox"] = (bx0, by0, bx1, by1)
    res["diff_mask"] = mask
    return res


def count_border(board, x0, y0, nx, ny):
    """Count the pixels outside the rectangle and the pixels of them that are not black."""
    total = board.width * board.height - nx * ny
    black_row = bytes(board.width * 3)
    not_black = 0
    for y in range(board.height):
        line = board.row(y)
        if y0 <= y < y0 + ny:
            parts = (line[:x0 * 3], line[(x0 + nx) * 3:])
        else:
            if line == black_row:
                continue
            parts = (line,)
        for p in parts:
            if p.count(0) == len(p):
                continue
            for i in range(0, len(p), 3):
                if p[i] or p[i + 1] or p[i + 2]:
                    not_black += 1
    return total, not_black


def search_offset(board, ref, step_x=4, samples=64):
    """Find the offset of ref in board with the fewest differences. Returns (x, y, differ) or None.
    First an exact row search with bytes.find, then a sampled search of all offsets."""
    if ref.width > board.width or ref.height > board.height:
        return None
    max_x = board.width - ref.width
    max_y = board.height - ref.height
    cands = set()
    # exact search: the reference row with the most different bytes is a good key
    best_row, best_n = 0, -1
    for y in range(0, ref.height, max(1, ref.height // 32)):
        n = len(set(ref.row(y)))
        if n > best_n:
            best_row, best_n = y, n
    key = ref.row(best_row)
    for by in range(best_row, best_row + max_y + 1):
        line = board.row(by)
        pos = line.find(key)
        while pos >= 0:
            if pos % 3 == 0 and pos // 3 <= max_x:
                cands.add((pos // 3, by - best_row))
            pos = line.find(key, pos + 1)
    best = None
    for (x, y) in sorted(cands):
        r = compare_at(board, ref, x, y, ref.width, ref.height)
        if best is None or r["differ"] < best[2]:
            best = (x, y, r["differ"])
        if best[2] == 0:
            return best
    # sampled search: a fixed grid of points of the reference
    pts = []
    n = max(2, int(samples ** 0.5))
    for j in range(n):
        for i in range(n):
            px = (i * (ref.width - 1)) // (n - 1)
            py = (j * (ref.height - 1)) // (n - 1)
            pts.append((px, py, ref.row(py, px, 1)))
    scores = []
    for y in range(max_y + 1):
        for x in range(0, max_x + 1, step_x):
            miss = 0
            for (px, py, val) in pts:
                if board.row(y + py, x + px, 1) != val:
                    miss += 1
            scores.append((miss, x, y))
    scores.sort()
    for (_, x, y) in scores[:8]:
        r = compare_at(board, ref, x, y, ref.width, ref.height)
        if best is None or r["differ"] < best[2]:
            best = (x, y, r["differ"])
    return best


def diff_image(ref, nx, ny, mask):
    out = bytearray(nx * ny * 3)
    for y in range(ny):
        r = ref.row(y, 0, nx)
        for x in range(nx):
            o = (y * nx + x) * 3
            if mask is not None and mask[y * nx + x]:
                out[o:o + 3] = b"\xff\x00\xff"
            else:
                g = (r[x * 3] * 77 + r[x * 3 + 1] * 150 + r[x * 3 + 2] * 29) >> 10  # luma / 4
                out[o] = out[o + 1] = out[o + 2] = g
    return Image(nx, ny, out)


def parse_xy(s):
    try:
        x, y = s.split(",")
        return int(x, 0), int(y, 0)
    except ValueError:
        raise argparse.ArgumentTypeError("expected X,Y")


def run(argv, out):
    ap = argparse.ArgumentParser(prog="gs_fbcmp.py", description="Compare the FPGA GS front buffer with a CPU GS picture")
    ap.add_argument("board", nargs="?", help="front buffer PPM (gs_fbshow.py --ppm)")
    ap.add_argument("ref", nargs="?", help="CPU GS picture PPM (frames/frame_NNNNN.ppm)")
    ap.add_argument("--h-rep", type=int, choices=(1, 2), default=1, help="H_REP of gs_fbout (default 1)")
    ap.add_argument("--v-rep", type=int, choices=(1, 2), default=1, help="V_REP of gs_fbout (default 1)")
    ap.add_argument("--offset", type=parse_xy, default=None, help="X,Y in place of the gs_fbout placement")
    ap.add_argument("--no-search", action="store_true", help="no offset search after a difference")
    ap.add_argument("--accept-search", action="store_true", help="the verdict uses the offset of the search")
    ap.add_argument("--border", action="store_true", help="a border pixel that is not black is a difference")
    ap.add_argument("--diff", default=None, help="write the diff PPM to this file")
    ap.add_argument("--list", type=int, default=10, help="print this number of differing pixels (default 10)")
    ap.add_argument("--self-test", action="store_true", help="test the script with pictures in memory")
    a = ap.parse_args(argv)
    if a.self_test:
        return self_test(out)
    if not a.board or not a.ref:
        ap.print_usage(sys.stderr)
        raise CmpError("BOARD_PPM and REF_PPM are necessary")

    board = read_ppm(a.board)
    ref0 = read_ppm(a.ref)
    ref = repeat(ref0, a.h_rep, a.v_rep)
    print("board: %s %dx%d" % (a.board, board.width, board.height), file=out)
    print("reference: %s %dx%d (h_rep %d, v_rep %d: %dx%d)" % (a.ref, ref0.width, ref0.height, a.h_rep, a.v_rep,
                                                               ref.width, ref.height), file=out)
    if a.offset is not None:
        x0, y0 = a.offset
        if x0 < 0 or y0 < 0 or x0 >= board.width or y0 >= board.height:
            raise CmpError("offset %d,%d is outside of the board picture" % (x0, y0))
        nx, ny = min(ref.width, board.width - x0), min(ref.height, board.height - y0)
        how = "option"
    else:
        x0, y0, nx, ny = hdl_placement(board.width, board.height, ref.width, ref.height)
        how = "gs_fbout"
    cut = " (cut from %dx%d)" % (ref.width, ref.height) if (nx, ny) != (ref.width, ref.height) else ""
    print("placement: %s x %d y %d, rectangle %dx%d%s" % (how, x0, y0, nx, ny, cut), file=out)

    res = compare_at(board, ref, x0, y0, nx, ny, want_list=a.list, want_diff=a.diff is not None)
    verdict_differ = res["differ"]
    if res["differ"] and not a.no_search and a.offset is None:
        s = search_offset(board, ref)
        if s is None:
            print("search: not possible (the reference is larger than the board picture)", file=out)
        else:
            sx, sy, sd = s
            print("search: best offset x %d y %d with %d differing pixels" % (sx, sy, sd), file=out)
            if a.accept_search and sd < res["differ"]:
                x0, y0, nx, ny = sx, sy, ref.width, ref.height
                res = compare_at(board, ref, x0, y0, nx, ny, want_list=a.list, want_diff=a.diff is not None)
                verdict_differ = res["differ"]
                print("placement: search x %d y %d (--accept-search)" % (x0, y0), file=out)

    print("pixels: %d compared, %d differ, max channel difference %d" % (res["pixels"], res["differ"],
                                                                         res["max_diff"]), file=out)
    if res["bbox"] is not None:
        print("differences in the rectangle from x %d y %d to x %d y %d (picture coordinates)" % res["bbox"], file=out)
    for (x, y, bv, rv) in res["list"]:
        print("  pixel x %d y %d: board %02x%02x%02x, reference %02x%02x%02x" % ((x, y) + bv + rv), file=out)
    total, not_black = count_border(board, x0, y0, nx, ny)
    print("border: %d pixels outside of the rectangle, %d not black%s" % (
        total, not_black, "" if not not_black or a.border else " (note only)"), file=out)
    if a.diff:
        write_ppm(a.diff, diff_image(ref, nx, ny, res["diff_mask"]))
        print("diff: %s (%dx%d, magenta = differs)" % (a.diff, nx, ny), file=out)
    if verdict_differ or (a.border and not_black):
        print("RESULT DIFFERENT", file=out)
        return EXIT_DIFFERENT
    print("RESULT IDENTICAL", file=out)
    return EXIT_IDENTICAL


def self_test(out):
    """Tests with pictures in memory. Returns 0 if all checks pass, else 1."""
    errors = []

    def check(name, cond):
        print("%s %s" % ("PASS" if cond else "FAIL", name), file=out)
        if not cond:
            errors.append(name)

    def pattern(w, h, seed):
        d = bytearray(w * h * 3)
        v = seed
        for i in range(len(d)):
            v = (v * 1103515245 + 12345) & 0x7FFFFFFF
            d[i] = (v >> 16) & 0xFF
        return Image(w, h, d)

    def place(fb_w, fb_h, img, x0, y0):
        d = bytearray(fb_w * fb_h * 3)
        for y in range(img.height):
            if 0 <= y0 + y < fb_h:
                n = min(img.width, fb_w - x0)
                s = ((y0 + y) * fb_w + x0) * 3
                d[s:s + n * 3] = img.row(y, 0, n)
        return Image(fb_w, fb_h, d)

    class Null:
        def write(self, s):
            pass

    check("placement 640x512 in 1280x720 is x 320 y 104", hdl_placement(1280, 720, 640, 512) == (320, 104, 640, 512))
    check("placement 512x511 is x 384 y 104", hdl_placement(1280, 720, 512, 511) == (384, 104, 512, 511))
    check("placement 640x224 is x 320 y 248", hdl_placement(1280, 720, 640, 224) == (320, 248, 640, 224))
    check("placement 1278x10: x is a multiple of 4 (0)", hdl_placement(1280, 720, 1278, 10)[0] == 0)
    check("placement 1270x10: x rounds down to 4", hdl_placement(1280, 720, 1270, 10)[0] == 4)
    check("placement 2000x800 is cut", hdl_placement(1280, 720, 2000, 800) == (0, 0, 1280, 720))

    with tempfile.TemporaryDirectory() as tmp:
        ref = pattern(64, 40, 7)
        refp = os.path.join(tmp, "ref.ppm")
        write_ppm(refp, ref)
        x0, y0, _, _ = hdl_placement(160, 90, 64, 40)

        def cmp(board, extra=()):
            bp = os.path.join(tmp, "board.ppm")
            write_ppm(bp, board)
            return run(list(extra) + [bp, refp], Null())

        good = place(160, 90, ref, x0, y0)
        check("identical picture gives exit 0", cmp(good) == EXIT_IDENTICAL)
        dp = os.path.join(tmp, "diff.ppm")
        check("identical picture with --diff gives exit 0", cmp(good, ["--diff", dp]) == EXIT_IDENTICAL)
        d = read_ppm(dp)
        check("diff PPM has the size of the reference", (d.width, d.height) == (64, 40))
        check("diff PPM has only grey pixels",
              all(d.data[i] == d.data[i + 1] == d.data[i + 2] for i in range(0, len(d.data), 3)))

        bad = bytearray(good.data)
        p = ((y0 + 5) * 160 + x0 + 9) * 3
        bad[p + 1] ^= 0x10
        badimg = Image(160, 90, bad)
        check("one changed pixel gives exit 1", cmp(badimg, ["--diff", dp]) == EXIT_DIFFERENT)
        d = read_ppm(dp)
        check("diff PPM marks the changed pixel", d.row(5, 9, 1) == b"\xff\x00\xff")
        res = compare_at(badimg, ref, x0, y0, 64, 40, want_list=5)
        check("one pixel differs, max channel difference 16", res["differ"] == 1 and res["max_diff"] == 16)
        check("bbox is the changed pixel", res["bbox"] == (9, 5, 9, 5))

        shifted = place(160, 90, ref, x0 + 4, y0 + 1)
        check("shifted picture gives exit 1", cmp(shifted) == EXIT_DIFFERENT)
        s = search_offset(shifted, ref)
        check("search finds the shift (exact row search)", s == (x0 + 4, y0 + 1, 0))
        check("shifted picture with --accept-search gives exit 0", cmp(shifted, ["--accept-search"]) == EXIT_IDENTICAL)
        check("shifted picture with --offset gives exit 0",
              cmp(shifted, ["--offset", "%d,%d" % (x0 + 4, y0 + 1)]) == EXIT_IDENTICAL)

        noisy = bytearray(shifted.data)
        for k in range(40):  # one changed pixel in each row: the exact row search finds nothing
            q = ((y0 + 1 + k) * 160 + x0 + 4 + (k * 7) % 64) * 3
            noisy[q] ^= 0xFF
        s = search_offset(Image(160, 90, noisy), ref)
        check("search finds the shift with noise (sampled search)", s is not None and s[:2] == (x0 + 4, y0 + 1))

        border = bytearray(good.data)
        border[0:3] = b"\x01\x02\x03"
        check("border pixel is a note without --border", cmp(Image(160, 90, border)) == EXIT_IDENTICAL)
        check("border pixel is a difference with --border", cmp(Image(160, 90, border), ["--border"]) == EXIT_DIFFERENT)
        check("border count", count_border(Image(160, 90, border), x0, y0, 64, 40) == (160 * 90 - 64 * 40, 1))

        rep = repeat(ref, 2, 2)
        check("repeat 2x2 doubles the size", (rep.width, rep.height) == (128, 80))
        check("repeat 2x2 copies the pixel", rep.row(3, 5, 1) == ref.row(1, 2, 1))
        rx, ry, _, _ = hdl_placement(160, 90, 128, 80)
        check("2x2 repeat placement gives exit 0",
              cmp(place(160, 90, rep, rx, ry), ["--h-rep", "2", "--v-rep", "2"]) == EXIT_IDENTICAL)

        big = pattern(200, 100, 3)
        bigp = os.path.join(tmp, "big.ppm")
        write_ppm(bigp, big)
        cutb = place(160, 90, big, 0, 0)
        bp = os.path.join(tmp, "cut.ppm")
        write_ppm(bp, cutb)
        check("a reference larger than the buffer is cut", run([bp, bigp], Null()) == EXIT_IDENTICAL)

        with open(os.path.join(tmp, "p3.ppm"), "wb") as f:
            f.write(b"P3\n1 1\n255\n0 0 0\n")
        check("a P3 file gives exit 2", main_rc([os.path.join(tmp, "p3.ppm"), refp], Null()) == EXIT_ERROR)
        with open(os.path.join(tmp, "short.ppm"), "wb") as f:
            f.write(b"P6\n# comment\n4 4\n255\n" + bytes(10))
        check("a short file gives exit 2", main_rc([os.path.join(tmp, "short.ppm"), refp], Null()) == EXIT_ERROR)
        check("a missing file gives exit 2", main_rc([os.path.join(tmp, "none.ppm"), refp], Null()) == EXIT_ERROR)
        with open(os.path.join(tmp, "cmt.ppm"), "wb") as f:
            f.write(b"P6 # c\n64 # w\n40\n255\n" + ref.data)
        check("a header with comments is read", read_ppm(os.path.join(tmp, "cmt.ppm")).data == ref.data)

    print("self-test: %d errors" % len(errors), file=out)
    return 0 if not errors else 1


def main_rc(argv, out):
    try:
        return run(argv, out)
    except CmpError as e:
        print("gs_fbcmp: %s" % e, file=sys.stderr)
        print("RESULT ERROR", file=out)
        return EXIT_ERROR


if __name__ == "__main__":
    sys.exit(main_rc(sys.argv[1:], sys.stdout))
