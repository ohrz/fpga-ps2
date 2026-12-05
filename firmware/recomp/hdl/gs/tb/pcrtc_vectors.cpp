// ----------------------------------------------------------------------------------
//  Title      : Vectors for gs_pcrtc from the display function of the CPU GS (PLAN M5)
//  File       : pcrtc_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: pcrtc_vectors OUT.txt [RANDOM_FRAMES [SEED [DUMP:FRAME ...]]]
//               Makes frames with random display registers and random memory content.
//               It calls ps2::gs::display of the CPU GS for each frame. Then, for each
//               DUMP:FRAME argument, it replays the GS dump with the CPU GS up to the
//               first VSYNC record of frame FRAME or later that has a picture. It makes
//               one frame from the display registers of this record and the memory then.
//
//  Format of OUT.txt (all numbers in hex, one item in each line):
//    F pmode smode2 dispfb1 dispfb2 display1 display2 tv pal active width height nwords
//    W waddr data           nwords lines: word address (32-bit words) and value.
//                           All other words of the memory are 0.
//    P rrggbb               width * height lines, in raster order (only if active = 1).
//  The tv value is 1 if the video mode of SetGsCrt is 0, 2 or 3. The pal value is 1
//  for PAL. A frame with active = 0 has no W and no P lines (the CPU GS gives no picture).
//  The memory has the pages that the picture reads. Words with value 0 are not listed.
//
//  After the random frames and the dump frames, the program writes the directed frames
//  (function directed_frames). They cover the limits of the unit: the size limit of 2048,
//  the halving limit of the interlace rule, the line limits of the video modes and the
//  conditions of the merge. The number of random frames does not change them.
//
//  Limit: DBX + x and DBY + line stay below 2048 (limit of gs_addr). The program
//  only writes frames that follow this rule.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/dump.hpp"
#include "gs/gif.hpp"
#include "gs/gs.hpp"
#include "gs/tap.hpp"
#include "hw.hpp"
#include "ps2/os.hpp"
#include "ps2/system.hpp"

#include <algorithm>
#include <cinttypes>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <random>
#include <set>
#include <string>
#include <vector>

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;

std::FILE *g_out = nullptr;
std::mt19937_64 g_rng;
u64 g_frames = 0, g_active = 0, g_pixels = 0, g_words = 0;

u64 rnd(u64 lo, u64 hi) { return lo + g_rng() % (hi - lo + 1); }
bool chance(unsigned percent) { return rnd(0, 99) < percent; }

struct Frame {
    ps2::gs::DisplayRegs regs;
    u32 crt = 2;
    bool pal = false;
};

u64 mk_fb(u32 fbp, u32 fbw, u32 psm, u32 dbx, u32 dby) {
    return u64(fbp) | u64(fbw) << 9 | u64(psm) << 15 | u64(dbx) << 32 | u64(dby) << 43;
}
u64 mk_disp(u32 dx, u32 dy, u32 magh, u32 magv, u32 dw, u32 dh) {
    return u64(dx) | u64(dy) << 12 | u64(magh - 1) << 23 | u64(magv - 1) << 27 | u64(dw) << 32 | u64(dh) << 44;
}

void page_size(u32 psm, u32 &pw, u32 &ph) {
    switch (psm) {
    case 2: case 10: pw = 64; ph = 64; break;
    case 0x13: pw = 128; ph = 64; break;
    case 0x14: pw = 128; ph = 128; break;
    default: pw = 64; ph = 32; break;
    }
}

// The pages (8 KiB) that a rectangle of the frame buffer reads
void add_pages(std::set<u32> &pages, u64 fb, u32 w, u32 rows) {
    const u32 fbp = fb & 0x1FF, fbw = (fb >> 9) & 0x3F, psm = (fb >> 15) & 0x1F, dbx = (fb >> 32) & 0x7FF, dby = (fb >> 43) & 0x7FF;
    u32 pw, ph;
    page_size(psm, pw, ph);
    const u32 per_row = std::max<u32>(1, fbw * 64 / pw);
    for (u32 xp = dbx / pw; xp <= (dbx + std::max<u32>(w, 1) - 1) / pw; ++xp)
        for (u32 yp = dby / ph; yp <= (dby + std::max<u32>(rows, 1) - 1) / ph; ++yp)
            pages.insert(((fbp * 32 * 256 + (xp + yp * per_row) * 8192) & (ps2::gs::kMemorySize - 1)) / 8192);
}

// Pages of both circuits. The sizes are an upper bound.
void frame_pages(std::set<u32> &pages, const ps2::gs::DisplayRegs &r) {
    for (int c = 0; c < 2; ++c) {
        const u64 d = r.display[c];
        const u32 magh = ((d >> 23) & 0xF) + 1, magv = ((d >> 27) & 3) + 1;
        const u32 w = std::min<u32>(2048, (((d >> 32) & 0xFFF) + 1) / magh), rows = std::min<u32>(2048, (((d >> 44) & 0x7FF) + 1) / magv + 1);
        add_pages(pages, r.dispfb[c], w, rows);
    }
}

bool in_range(const ps2::gs::DisplayRegs &r) {
    for (int c = 0; c < 2; ++c) {
        const u64 d = r.display[c], fb = r.dispfb[c];
        const u32 magh = ((d >> 23) & 0xF) + 1, magv = ((d >> 27) & 3) + 1;
        const u32 w = (((d >> 32) & 0xFFF) + 1) / magh, rows = (((d >> 44) & 0x7FF) + 1) / magv + 1;
        if (w <= 2048 && (((fb >> 32) & 0x7FF) + w > 2048 || ((fb >> 43) & 0x7FF) + rows > 2048)) return false;
    }
    return true;
}

// Writes one frame. The memory of the CPU GS has the content now.
void emit(const Frame &f) {
    ps2::hw::gs_set_crt(f.regs.smode2 & 1u, f.crt, (f.regs.smode2 >> 1) & 1u);
    ps2::g_options.pal = f.pal;
    std::vector<u32> rgba;
    u32 w = 0, h = 0;
    const bool active = ps2::gs::display(f.regs, rgba, w, h);
    const bool tv = f.crt == 0 || f.crt == 2 || f.crt == 3;
    std::fprintf(g_out, "F %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %" PRIx64 " %x %x %x %x %x ", f.regs.pmode, f.regs.smode2, f.regs.dispfb[0],
                 f.regs.dispfb[1], f.regs.display[0], f.regs.display[1], tv, f.pal, active, active ? w : 0, active ? h : 0);
    ++g_frames;
    if (!active) {
        std::fprintf(g_out, "0\n");
        return;
    }
    std::set<u32> pages;
    frame_pages(pages, f.regs);
    std::vector<std::pair<u32, u32>> words;
    const u32 *mem = reinterpret_cast<const u32 *>(ps2::gs::memory());
    for (u32 p : pages)
        for (u32 i = 0; i < 2048; ++i)
            if (mem[p * 2048 + i]) words.push_back({p * 2048 + i, mem[p * 2048 + i]});
    std::fprintf(g_out, "%zx\n", words.size());
    for (auto &wd : words) std::fprintf(g_out, "W %x %x\n", wd.first, wd.second);
    for (u32 p : rgba) std::fprintf(g_out, "P %02x%02x%02x\n", p & 0xFF, (p >> 8) & 0xFF, (p >> 16) & 0xFF);
    ++g_active;
    g_pixels += rgba.size();
    g_words += words.size();
}

u32 random_psm() {
    static const u32 list[] = {0, 0, 0, 1, 1, 2, 2, 10, 0x13, 0x14, 0x1B};
    if (chance(8)) return u32(rnd(0, 31));  // other values: the CPU GS reads a 32-bit word
    return list[rnd(0, sizeof list / sizeof *list - 1)];
}

u64 random_pmode() {
    u64 p = rnd(0, 3);
    p |= rnd(0, 7) << 2 | rnd(0, 1) << 5 | rnd(0, 1) << 6 | rnd(0, 1) << 7 | rnd(0, 255) << 8;
    return p;
}

u32 random_mag(unsigned &magh, unsigned &magv) {
    magh = chance(70) ? rnd(1, 4) : rnd(1, 16);
    magv = rnd(1, 4);
    return 0;
}

// Display rectangle with a size of w x rows pixels after the division by the magnification
u64 random_display(u32 w, u32 rows, u32 magh, u32 magv, u32 dx, u32 dy) {
    return mk_disp(dx, dy, magh, magv, w * magh - 1 + rnd(0, magh - 1), rows * magv - 1 + rnd(0, magv - 1));
}

u64 random_fb(u32 w, u32 rows) {
    const u32 fbw = chance(80) ? rnd(1, 20) : rnd(0, 63);
    const u32 dbx = rnd(0, std::min<u32>(2047 - w, chance(70) ? 100 : 1000));
    const u32 dby = rnd(0, std::min<u32>(2047 - rows, chance(70) ? 100 : 700));
    return mk_fb(rnd(0, 511), fbw, random_psm(), dbx, dby);
}

Frame random_frame(int kind) {
    Frame f;
    static const u32 modes[] = {0, 1, 2, 3, 2, 3, 0x50, 0x1A, 0x52};
    f.crt = modes[rnd(0, sizeof modes / sizeof *modes - 1)];
    f.pal = chance(50);
    f.regs.smode2 = rnd(0, 3) | rnd(0, 3) << 2;
    unsigned magh, magv;
    random_mag(magh, magv);
    const u32 dy = chance(40) ? rnd(0, 60) : chance(80) ? rnd(20, 330) : rnd(0, 2047);
    const u32 dx = rnd(0, 700);
    f.regs.pmode = 0;
    if (kind == 0 || kind == 1 || kind == 2) {  // one circuit, small or tall picture
        const u32 w = kind == 1 ? rnd(1, 20) : rnd(1, 70);
        u32 rows = kind == 1 ? rnd(100, 1300) / magv + 1 : rnd(1, 50);
        if (kind == 1 && chance(50)) {  // more than 576 lines: the halving rule of INT = 1, FFMD = 0
            magv = rnd(1, 2);
            rows = rnd(577, 1100);
            if (chance(60)) f.regs.smode2 = (f.regs.smode2 & ~3ull) | 1;
        }
        const u32 c = rnd(0, 1);
        f.regs.pmode = c ? 2 : 1;
        if (chance(15)) f.regs.pmode |= 3;                       // both circuits, no merge
        if (chance(30)) f.regs.pmode = random_pmode();
        f.regs.display[c] = random_display(w, rows, magh, magv, dx, dy);
        f.regs.dispfb[c] = random_fb(w, rows);
        f.regs.display[!c] = random_display(rnd(1, 30), rnd(1, 20), magh, magv, dx, dy);
        f.regs.dispfb[!c] = random_fb(30, 20);
    } else if (kind == 3) {  // merge of the circuits
        const u32 w2 = rnd(8, 60), r2 = rnd(8, 40);
        const u32 w1 = rnd(1, 40), r1 = rnd(1, 30);
        unsigned magh1 = magh, magv1 = magv;
        if (chance(10)) magh1 = rnd(1, 4);
        if (chance(10)) magv1 = rnd(1, 4);
        const long dx2 = rnd(0, 400), dy2 = rnd(0, 300);
        const long dx1 = std::max<long>(0, dx2 + (long(rnd(0, 160)) - 60) * long(magh));
        const long dy1 = std::max<long>(0, dy2 + (long(rnd(0, 80)) - 40) * long(magv));
        f.regs.display[1] = random_display(w2, r2, magh, magv, dx2, dy2);
        f.regs.display[0] = random_display(w1, r1, magh1, magv1, dx1, dy);
        f.regs.display[0] = (f.regs.display[0] & ~0x7FFFFFull) | u64(dx1) | u64(dy1) << 12;
        f.regs.dispfb[1] = random_fb(w2, r2);
        f.regs.dispfb[0] = random_fb(w1, r1);
        f.regs.pmode = 3 | 0x20 | 0xFF00;
        if (chance(10)) f.regs.pmode &= ~0x20ull;
        if (chance(10)) f.regs.pmode |= 0x80;
        if (chance(25)) f.regs.pmode = (f.regs.pmode & ~0xFF00ull) | (chance(70) ? 0xFEull : rnd(0, 255)) << 8;
        if (chance(10)) f.regs.pmode |= 0x40;
    } else {  // sizes out of range
        const u32 c = rnd(0, 1);
        f.regs.pmode = chance(20) ? 0 : (c ? 2 : 1);
        if (chance(50)) f.regs.display[c] = mk_disp(dx, dy, 1, magv, 2048 + rnd(0, 2047), rnd(0, 40));
        else f.regs.display[c] = mk_disp(dx, dy, 16, magv, rnd(0, 14), rnd(0, 40));
        f.regs.dispfb[c] = random_fb(30, 20);
    }
    return f;
}

bool fill_and_emit(const Frame &f) {
    if (!in_range(f.regs)) return false;
    std::uint8_t *mem = ps2::gs::memory();
    std::memset(mem, 0, ps2::gs::kMemorySize);
    std::set<u32> pages;
    frame_pages(pages, f.regs);
    u32 *w = reinterpret_cast<u32 *>(mem);
    for (u32 p : pages)
        for (u32 i = 0; i < 2048; ++i) w[p * 2048 + i] = u32(g_rng());
    emit(f);
    return true;
}

// Replays the dump. At the first VSYNC with a picture from FRAME on, writes the frame.
bool from_dump(const std::string &path, u64 frame) {
    ps2::gs::dump::Reader reader(path);
    if (!reader.ok()) { std::printf("pcrtc_vectors: %s: %s\n", path.c_str(), reader.error().c_str()); return false; }
    std::memset(ps2::gs::memory(), 0, ps2::gs::kMemorySize);
    ps2::gs::render_reset();
    ps2::gif::render_reset();
    ps2::gs::dump::Reader::Record r;
    u32 crt_mode = ~0u;
    while (reader.next(r)) {
        switch (r.type) {
        case ps2::gs::dump::kGif: ps2::gif::render(r.arg, r.payload.data(), static_cast<u32>(r.payload.size() / 16)); break;
        case ps2::gs::dump::kRead: {
            u32 q = 0;
            std::memcpy(&q, r.payload.data(), 4);
            std::vector<std::uint8_t> scratch(std::size_t(q) * 16);
            ps2::gs::render_read_image(scratch.data(), q);
            break;
        }
        case ps2::gs::dump::kReset:
            switch (static_cast<ps2::gs::tap::Reset>(r.arg)) {
            case ps2::gs::tap::Reset::gs: ps2::gs::render_reset(); break;
            case ps2::gs::tap::Reset::soft: ps2::gs::soft_reset(); break;
            case ps2::gs::tap::Reset::gif: ps2::gif::render_reset(); break;
            }
            break;
        case ps2::gs::dump::kVsync: {
            const ps2::gs::tap::Vsync v = ps2::gs::dump::Reader::vsync(r);
            if (v.frame < frame) break;
            Frame f;
            f.regs = v.regs;
            f.crt = v.crt_mode;
            f.pal = v.pal != 0;
            if (!(f.regs.pmode & 3) || !in_range(f.regs)) break;
            std::vector<u32> rgba;
            u32 w = 0, h = 0;
            ps2::hw::gs_set_crt(f.regs.smode2 & 1u, f.crt, (f.regs.smode2 >> 1) & 1u);
            ps2::g_options.pal = f.pal;
            if (!ps2::gs::display(f.regs, rgba, w, h)) break;
            emit(f);
            std::printf("pcrtc_vectors: %s frame %" PRIu64 ": %ux%u, pmode %" PRIx64 " psm %u\n", path.c_str(), v.frame, w, h, f.regs.pmode,
                        unsigned((f.regs.dispfb[(f.regs.pmode & 2) ? 1 : 0] >> 15) & 0x1F));
            return true;
        }
        default: break;
        }
    }
    std::printf("pcrtc_vectors: %s: no picture from frame %" PRIu64 "\n", path.c_str(), frame);
    return false;
}

// Directed frames. They cover the limits that random frames hit with a low probability.
// The height of a picture is never more than 2048: DH has 11 bits, and the rules only reduce the
// lines. Thus there is no directed frame for a height of 2049.
Frame directed(u32 crt, bool pal, u64 smode2, u64 pmode) {
    Frame f;
    f.crt = crt;
    f.pal = pal;
    f.regs.smode2 = smode2;
    f.regs.pmode = pmode;
    return f;
}

void directed_one(const Frame &f) {
    if (!fill_and_emit(f)) {
        std::fprintf(stderr, "pcrtc_vectors: directed frame out of range\n");
        std::exit(1);
    }
}

// One circuit (circuit 1). dh and dw are the register values DH and DW.
void directed_single(u32 crt, bool pal, u64 smode2, u32 dw, u32 dh, u32 magh, u32 magv, u32 dy, u32 fbw, u32 dby = 3) {
    Frame f = directed(crt, pal, smode2, 1);
    f.regs.display[0] = mk_disp(100, dy, magh, magv, dw, dh);
    f.regs.dispfb[0] = mk_fb(7, fbw, 0, 0, dby);
    directed_one(f);
}

// Merge of both circuits. Circuit 2 is 40 x 30 pixels, circuit 1 is 10 x 8 pixels inside it.
void directed_merge(u64 pmode, u32 magh1, u32 magv1, u32 magh, u32 magv, u32 crt = 0x50) {
    Frame f = directed(crt, false, 0, pmode);
    f.regs.display[1] = mk_disp(100, 50, magh, magv, 40 * magh - 1, 30 * magv - 1);
    f.regs.display[0] = mk_disp(100 + 5 * magh, 50 + 3 * magv, magh1, magv1, 10 * magh1 - 1, 8 * magv1 - 1);
    f.regs.dispfb[1] = mk_fb(0, 2, 0, 2, 5);
    f.regs.dispfb[0] = mk_fb(100, 2, 0, 9, 1);
    directed_one(f);
}

void directed_frames() {
    // Width limit 2048: 2048 pixels give a picture. 2049 and 2050 pixels give none.
    directed_single(0x50, false, 0, 2047, 2, 1, 1, 0, 32);                 // 2048 x 3
    directed_single(0x50, false, 0, 2048, 2, 1, 1, 0, 32);                 // 2049 x 3: no picture
    directed_single(0x50, false, 0, 2049, 2, 1, 1, 0, 32);                 // 2050 x 3: no picture
    directed_single(0x50, false, 0, 4095, 2, 2, 1, 0, 32);                 // 2048 x 3 with MAGH 2
    directed_single(0x50, false, 0, 4095, 2, 1, 1, 0, 32);                 // 4096 pixels: no picture
    directed_single(0x50, false, 0, 4094, 2, 2, 1, 0, 32);                 // 2047 x 3 with MAGH 2
    // Large height: in_range keeps one line of reserve, thus 2047 lines is the largest height here
    directed_single(0x50, false, 0, 0, 2046, 1, 1, 0, 1, 0);               // 1 x 2047 with DBY 0
    // Interlace (INT = 1, FFMD = 0): halving at more than 576 lines of the division by MAGV
    directed_single(0x50, false, 1, 3, 575, 1, 1, 0, 1);                   // 576 lines: no halving
    directed_single(0x50, false, 1, 3, 576, 1, 1, 0, 1);                   // 577 lines: halving, 288
    directed_single(0x50, false, 1, 3, 577, 1, 1, 0, 1);                   // 578 lines: halving, 289
    directed_single(0x50, false, 1, 3, 1152, 1, 2, 0, 1);                  // 1153 lines, MAGV 2: no halving
    directed_single(0x50, false, 1, 3, 1153, 1, 2, 0, 1);                  // 1154 lines, MAGV 2: halving
    directed_single(0x50, false, 1, 3, 1729, 1, 3, 0, 1);                  // 1730 lines, MAGV 3: no halving
    directed_single(0x50, false, 1, 3, 1730, 1, 3, 0, 1);                  // 1731 lines, MAGV 3: halving
    directed_single(0x50, false, 0, 3, 576, 1, 1, 0, 1);                   // INT = 0: no halving, 577 lines
    directed_single(0x50, false, 3, 3, 576, 1, 1, 0, 1);                   // FFMD = 1: no halving, 577 lines
    directed_single(0x50, false, 3, 3, 575, 1, 1, 0, 1);                   // FFMD = 1: 576 lines
    // NTSC line limit: 240 lines, 480 with INT = 1 (SMODE2 bit 0). The first line of the mode is 25 (50).
    for (u32 dy : {0u, 25u}) {
        directed_single(2, false, 0, 3, 238, 1, 1, dy, 1);                 // 239 lines
        directed_single(2, false, 0, 3, 239, 1, 1, dy, 1);                 // 240 lines
        directed_single(2, false, 0, 3, 240, 1, 1, dy, 1);                 // 241 lines: 240
        directed_single(2, false, 0, 3, 241, 1, 1, dy, 1);                 // 242 lines: 240
        directed_single(2, false, 1, 3, 478, 1, 1, dy, 1);                 // 479 lines
        directed_single(2, false, 1, 3, 479, 1, 1, dy, 1);                 // 480 lines
        directed_single(2, false, 1, 3, 480, 1, 1, dy, 1);                 // 481 lines: 480
        directed_single(2, false, 1, 3, 481, 1, 1, dy, 1);                 // 482 lines: 480
        directed_single(2, false, 3, 3, 480, 1, 1, dy, 1);                 // FFMD = 1, 481 lines: 480
        directed_single(0, false, 0, 3, 240, 1, 1, dy, 1);                 // mode 0 is a TV mode too
        directed_single(2, false, 0, 3, 480, 1, 2, dy, 1);                 // 481 lines, MAGV 2: 240 / 2
    }
    // PAL line limit: 288 lines, 576 with INT = 1. The first line of the mode is 36 (72).
    directed_single(3, true, 0, 3, 286, 1, 1, 0, 1);                       // 287 lines
    directed_single(3, true, 0, 3, 287, 1, 1, 0, 1);                       // 288 lines
    directed_single(3, true, 0, 3, 288, 1, 1, 0, 1);                       // 289 lines: 288
    directed_single(3, true, 2, 3, 288, 1, 1, 0, 1);                       // INT = 0 FFMD = 1: 289 lines, 288
    directed_single(3, true, 1, 3, 574, 1, 1, 0, 1);                       // 575 lines
    directed_single(3, true, 1, 3, 575, 1, 1, 0, 1);                       // 576 lines
    // Merge: all conditions true, then one condition false for each frame
    const u64 full = 3 | 0x20 | 0xFF00;
    directed_merge(full, 1, 1, 1, 1);                                      // merge
    directed_merge(full, 2, 2, 2, 2);                                      // merge with MAGH 2 and MAGV 2
    directed_merge(full, 1, 1, 1, 1, 2);                                   // merge in the NTSC mode
    directed_merge(full & ~0x20ull, 1, 1, 1, 1);                           // MMOD = 0: no merge
    directed_merge(full & ~0x20ull, 2, 2, 2, 2);                           // MMOD = 0 with MAGH 2 and MAGV 2
    directed_merge(full & ~0x20ull, 1, 1, 1, 1, 2);                        // MMOD = 0, NTSC mode
    directed_merge(full | 0x80, 1, 1, 1, 1);                               // SLBG = 1: no merge
    directed_merge((full & ~0xFF00ull) | 0xFE00, 1, 1, 1, 1);              // ALP 254: no merge
    directed_merge(full, 2, 1, 1, 1);                                      // MAGH differs: no merge
    directed_merge(full, 1, 2, 1, 1);                                      // MAGV differs: no merge
    directed_merge(full & ~1ull, 1, 1, 1, 1);                              // EN1 = 0: no merge
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: pcrtc_vectors OUT.txt [RANDOM_FRAMES [SEED [DUMP:FRAME ...]]]\n");
        return 2;
    }
    const u64 count = argc > 2 ? std::strtoull(argv[2], nullptr, 0) : 300;
    g_rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 0) : 1);
    g_out = std::fopen(argv[1], "w");
    if (!g_out) { std::perror(argv[1]); return 1; }
    ::setenv("PS2_GS", "cpu", 0);
    ::unsetenv("PS2_GS_DUMP");
    // gs_set_crt writes a line to stderr: send them away
    if (!std::freopen("/dev/null", "w", stderr)) return 1;
    ps2::gs::init();
    for (u64 i = 0; i < count;) {
        static const int kinds[] = {0, 0, 0, 0, 1, 2, 2, 3, 3, 3, 4};
        if (fill_and_emit(random_frame(kinds[rnd(0, sizeof kinds / sizeof *kinds - 1)]))) ++i;
    }
    int bad = 0;
    for (int i = 4; i < argc; ++i) {
        std::string a = argv[i];
        const auto c = a.rfind(':');
        if (c == std::string::npos) { ++bad; continue; }
        if (!from_dump(a.substr(0, c), std::strtoull(a.c_str() + c + 1, nullptr, 0))) ++bad;
    }
    directed_frames();
    std::fclose(g_out);
    std::printf("pcrtc_vectors: %" PRIu64 " frames, %" PRIu64 " with a picture, %" PRIu64 " pixels, %" PRIu64 " memory words, %d dump errors\n", g_frames, g_active,
                g_pixels, g_words, bad);
    return bad ? 1 : 0;
}
