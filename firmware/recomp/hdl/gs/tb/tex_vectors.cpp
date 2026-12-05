// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_tex.vhd from the CPU GS of ps2-native-recomp
//  File       : tex_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: tex_vectors OUT [COUNT] [SEED]
//               Finds out which texel the CPU GS fetches (nearest filter) for a
//               texture coordinate and the registers TEX0, CLAMP and PRIM. The method
//               is a black box, because the fetch function of raster.cpp is not public:
//                 1. Fill the texture with a pattern. Each texel holds its own coordinates
//                    (x, y) and a check value. Formats with less than 24 bits per texel
//                    (PSMCT16, PSMT8, PSMT4 and others) need more than one pass. In each
//                    pass the texture has other bits of the pattern. The CLUT of the
//                    8-bit and 4-bit formats is the identity (entry i is i in R, G and B).
//                 2. Draw one sprite of 1 x 1 pixel with TME = 1, TFX = 1 (decal, the
//                    texel colour is written unchanged) and TEX1 = nearest. The sprite uses
//                    FST = 1 (UV register, 10.4 fixed point) or FST = 0 (S, T and Q).
//                 3. Read the frame pixel and decode the texel coordinates from it.
//               The address and the nibble of the texel come from the swizzle tables of
//               the runtime (as in gs_addr_vectors). A second check reads the texel with
//               gs::read_pixel and compares it with the memory at that address.
//               A small model of the wrap rules is a third check. The tool stops with
//               exit code 1 if one of the checks fails.
//               The frame buffer is in the last page of the GS memory. The sprite
//               overwrites one word there. The tool puts the old word back after each draw.
//               The sprite reads the texture before it writes the pixel.
//               Output (text), one line for each vector, all numbers decimal except A and B:
//                 psm tbp tbw tw th wms wmt minu maxu minv maxv fst A B x y addr nibble
//                 fst = 1: A and B are U and V (bits 13..0 of the UV register, 8 hex digits).
//                 fst = 0: A and B are the IEEE single bits (8 hex digits) of S/Q and T/Q.
//                          Q = 0 gives Q = 1, as the CPU GS does. The division is done here.
//                 x, y: texel coordinates (0..1023), addr: byte address, nibble: 0 or 1.
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"

#include <algorithm>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

namespace ps2::gs {
void swizzle_tables(std::vector<std::uint32_t> &out);  // gs.cpp, not in gs.hpp
}

namespace {

using u8 = std::uint8_t;
using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr u32 kSize = ps2::gs::kMemorySize;
constexpr u32 kFbBp = 511 * 32;     // frame buffer: last page of the memory (block address)
constexpr int kProbes = 40;         // sprites for each configuration

// kind: 0 = 32 bits (PSMCT32, PSMZ32, unknown codes), 1 = 24 bits, 2 = 16 bits, 3 = 8 bits, 4 = 4 bits
struct Format {
    u32 psm;
    u32 table;   // index into the table list of swizzle_tables
    u32 pw, ph;  // page size in pixels
    u32 tw;      // table width (the table height is ph)
    int bits;    // pixel size, with 4 the table entry is a nibble index
    bool byte3;  // PSMT8H, PSMT4HL, PSMT4HH: byte 3 of the 32-bit word
    bool high;   // PSMT4HH: bits 7..4
    int kind;
};

// The order of the tables in swizzle_tables: off32, offz32, off16, off16s, offz16, offz16s, off8, off4
const u32 kTableSize[8] = {32 * 64, 32 * 64, 64 * 64, 64 * 64, 64 * 64, 64 * 64, 64 * 128, 128 * 128};

const Format kFormats[] = {
    {0x00, 0, 64, 32, 64, 32, false, false, 0},  {0x01, 0, 64, 32, 64, 32, false, false, 1},  {0x30, 1, 64, 32, 64, 32, false, false, 0},
    {0x31, 1, 64, 32, 64, 32, false, false, 1},  {0x02, 2, 64, 64, 64, 16, false, false, 2},  {0x0A, 3, 64, 64, 64, 16, false, false, 2},
    {0x32, 4, 64, 64, 64, 16, false, false, 2},  {0x3A, 5, 64, 64, 64, 16, false, false, 2},  {0x13, 6, 128, 64, 128, 8, false, false, 3},
    {0x14, 7, 128, 128, 128, 4, false, false, 4}, {0x1B, 0, 64, 32, 64, 8, true, false, 3},   {0x24, 0, 64, 32, 64, 4, true, false, 4},
    {0x2C, 0, 64, 32, 64, 4, true, true, 4},
    // unknown codes: the CPU GS uses the PSMCT32 layout and returns the raw word
    {0x03, 0, 64, 32, 64, 32, false, false, 0},  {0x0F, 0, 64, 32, 64, 32, false, false, 0},  {0x25, 0, 64, 32, 64, 32, false, false, 0},
    {0x3F, 0, 64, 32, 64, 32, false, false, 0},
};
constexpr int kKnown = 13;  // the first 13 entries are the formats of the GS

const Format &format_of(u32 psm) {
    for (const Format &f : kFormats)
        if (f.psm == psm) return f;
    std::fprintf(stderr, "tex_vectors: unknown psm %u\n", psm);
    std::exit(2);
}

// ---- The pattern of one texel --------------------------------------------------
// word: 20 bits of coordinates (x | y << 10) and 4 check bits. Not 0 for the key 0.
u32 check_of(u32 key) { return ((key * 0x9E3779B1u) >> 28) ^ 5u; }
u32 word_of(u32 x, u32 y) {
    const u32 key = x | (y << 10);
    return key | (check_of(key) << 20);
}
const u32 kPasses[5] = {1, 1, 2, 3, 6};
const u32 kShift[5] = {0, 0, 15, 8, 4};  // bit position of one pass in the word

// The part of the word that a texel holds in one pass
u32 part_of(int kind, u32 pass, u32 w) {
    switch (kind) {
    case 0: return w | 0xA5000000u;
    case 1: return w;
    case 2: return (w >> (15 * pass)) & 0x7FFFu;
    case 3: return (w >> (8 * pass)) & 0xFFu;
    default: return (w >> (4 * pass)) & 0xFu;
    }
}

// The part of the word in the frame pixel. False if the pixel has no valid pattern.
bool decode(int kind, u32 pix, u32 &part) {
    const u32 r = pix & 0xFFu, g = (pix >> 8) & 0xFFu, b = (pix >> 16) & 0xFFu, a = pix >> 24;
    switch (kind) {
    case 0: part = pix & 0xFFFFFFu; return a == 0xA5u;
    case 1: part = pix & 0xFFFFFFu; return a == 0;
    case 2: part = (r >> 3) | ((g >> 3) << 5) | ((b >> 3) << 10); return a == 0 && !((r | g | b) & 7u);
    case 3: part = r; return a == 0 && g == r && b == r;
    default: part = r; return a == 0 && g == r && b == r && r < 16;
    }
}

// ---- Registers -------------------------------------------------------------------
struct Cfg {
    u32 psm, tbp, tbw, tw, th;                  // tw and th: the 4-bit fields of TEX0
    u32 wms, wmt, minu, maxu, minv, maxv;       // CLAMP_1
};

u64 tex0_of(const Cfg &c) {
    // TCC = 1, TFX = 1 (decal), CPSM = CT32, CSM = 2, CSA = 0, CLD = 0
    return static_cast<u64>(c.tbp) | static_cast<u64>(c.tbw) << 14 | static_cast<u64>(c.psm) << 20 | static_cast<u64>(c.tw) << 26 | static_cast<u64>(c.th) << 30 |
           1ull << 34 | 1ull << 35 | 1ull << 55;
}
u64 clamp_of(const Cfg &c) {
    return static_cast<u64>(c.wms) | static_cast<u64>(c.wmt) << 2 | static_cast<u64>(c.minu) << 4 | static_cast<u64>(c.maxu) << 14 | static_cast<u64>(c.minv) << 24 |
           static_cast<u64>(c.maxv) << 34;
}
u32 eff(u32 field) { return std::min<u32>(field, 10u); }  // the CPU GS limits TW and TH to 10

struct Probe {
    bool fst;
    u32 u, v;         // FST: U and V (14 bits, 10.4 fixed point)
    u32 sb, tb, qb;   // STQ: the bits of the three floats
};

u32 bits_of(float f) { u32 b; std::memcpy(&b, &f, 4); return b; }
float float_of(u32 b) { float f; std::memcpy(&f, &b, 4); return f; }

// ---- The texture coordinate as the CPU GS calculates it ---------------------------
// STQ: u = s / q * 2^TW as single precision floats. False if the cast to int is not defined.
bool coords(const Cfg &c, const Probe &p, int &iu, int &iv, u32 &au, u32 &av) {
    if (p.fst) {
        iu = static_cast<int>(p.u >> 4);
        iv = static_cast<int>(p.v >> 4);
        au = p.u;
        av = p.v;
        return true;
    }
    const float q = float_of(p.qb) != 0.0f ? float_of(p.qb) : 1.0f;
    const float fu = float_of(p.sb) / q;
    const float fv = float_of(p.tb) / q;
    const float u = fu * static_cast<float>(1u << eff(c.tw));
    const float v = fv * static_cast<float>(1u << eff(c.th));
    // the cast to int is defined for -2^31 <= floor(u) <= 2^31 - 1, not for NaN and Inf
    if (!(u < 2147483648.0f && u >= -2147483648.0f) || !(v < 2147483648.0f && v >= -2147483648.0f)) return false;
    iu = static_cast<int>(std::floor(u));
    iv = static_cast<int>(std::floor(v));
    au = bits_of(fu);
    av = bits_of(fv);
    return true;
}

// The wrap rules (own model, the same as in raster.cpp, fetch)
u32 wrap_model(int v, u32 size, u32 mode, u32 mn, u32 mx) {
    switch (mode) {
    case 0: return static_cast<u32>(v) & (size - 1);
    case 1: return static_cast<u32>(std::clamp(v, 0, static_cast<int>(size) - 1));
    case 2: return static_cast<u32>(v < static_cast<int>(mn) ? static_cast<int>(mn) : static_cast<int>(mx) < v ? static_cast<int>(mx) : v);
    default: return (static_cast<u32>(v) & mn) | mx;
    }
}

// ---- The generator -----------------------------------------------------------------
struct Generator {
    std::mt19937 rng;
    std::FILE *out = nullptr;
    std::vector<u32> all;
    std::vector<const u32 *> tables;
    u32 fb_word = 0;
    u32 failed = 0;
    u64 vectors = 0, configs = 0, draws = 0, skipped = 0;
    u64 per_psm[64] = {};
    u64 per_mode[2][4] = {};       // [axis][mode]: vectors
    u64 changed[2][4] = {};        // [axis][mode]: the wrap changed the coordinate
    u64 negative = 0, outside = 0, stq = 0, fstv = 0, big = 0;

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    int srnd(int lo, int hi) { return std::uniform_int_distribution<int>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    void report(const char *what, const Cfg &c, const Probe &p, u32 a, u32 b) {
        if (++failed <= 10)
            std::fprintf(stderr, "MISMATCH %s: psm %02X tbp %u tbw %u tw %u th %u wms %u wmt %u u %u..%u v %u..%u fst %d A %08X B %08X\n", what, c.psm, c.tbp, c.tbw, c.tw, c.th, c.wms, c.wmt,
                         c.minu, c.maxu, c.minv, c.maxv, p.fst, a, b);
    }

    // ---- registers of the drawing context ------------------------------------------
    void setup(const Cfg &c) {
        using ps2::gs::write;
        write(0x1A, 1);                                   // PRMODECONT: the attributes come from PRIM
        write(0x4C, 511u | 1ull << 16);                   // FRAME_1: FBP 511, FBW 1, PSMCT32
        write(0x40, 63ull << 16 | 31ull << 48);           // SCISSOR_1: 64 x 32 pixels
        write(0x18, 0);                                   // XYOFFSET_1
        write(0x47, 0);                                   // TEST_1: no test
        write(0x4A, 0);                                   // FBA_1
        write(0x22, 0);                                   // SCANMSK
        write(0x3B, 0);                                   // TEXA
        write(0x14, 0);                                   // TEX1_1: nearest
        write(0x06, tex0_of(c));                          // TEX0_1 (CLD = 0: no CLUT load)
        write(0x08, clamp_of(c));                         // CLAMP_1
    }

    // ---- one sprite of one pixel, the frame pixel after the draw -------------------
    u32 draw(const Probe &p) {
        using ps2::gs::write;
        const u64 rgbaq = 0x80808080ull | static_cast<u64>(p.qb) << 32;
        const u64 st = static_cast<u64>(p.sb) | static_cast<u64>(p.tb) << 32;
        const u64 uv = static_cast<u64>(p.u & 0x3FFFu) | static_cast<u64>(p.v & 0x3FFFu) << 16;
        write(0x00, 6 | 1u << 4 | (p.fst ? 1u << 8 : 0u));  // PRIM: sprite, TME, FST
        write(0x01, rgbaq);
        write(0x02, st);
        write(0x03, uv);
        write(0x05, 0);                                     // XYZ2 vertex 0: (0, 0)
        write(0x01, rgbaq);
        write(0x02, st);
        write(0x03, uv);
        write(0x05, 16ull | 16ull << 16);                   // XYZ2 vertex 1: (1, 1), draw
        ++draws;
        if (ps2::gs::primitives_drawn() != draws) {
            std::fprintf(stderr, "tex_vectors: the CPU GS did not draw a primitive\n");
            std::exit(1);
        }
        return ps2::gs::read_pixel(0, kFbBp, 1, 0, 0);
    }

    // ---- the memory address of a texel from the swizzle tables ---------------------
    u32 table_addr(const Format &f, const Cfg &c, u32 x, u32 y, u32 &nibble) {
        const u32 per_row = std::max<u32>(1, c.tbw * 64 / f.pw);
        const u32 page = (x / f.pw) + (y / f.ph) * per_row;
        const u32 entry = tables[f.table][(y % f.ph) * f.tw + (x % f.tw)];
        u32 addr;
        nibble = 0;
        if (f.table == 7) {  // off4 holds nibble indexes
            addr = entry / 2;
            nibble = entry & 1u;
        } else {
            addr = entry;
        }
        addr = (c.tbp * 256 + page * 8192 + addr) & (kSize - 1);
        if (f.byte3) {
            addr |= 3u;
            nibble = f.high ? 1u : 0u;
        }
        return addr;
    }

    u32 mem_value(const Format &f, u32 addr, u32 nibble) {
        const u8 *mem = ps2::gs::memory();
        const u32 base = addr & ~3u;
        switch (f.bits) {
        case 32: {
            u32 v = mem[base] | mem[base + 1] << 8 | mem[base + 2] << 16 | static_cast<u32>(mem[base + 3]) << 24;
            if (f.psm == 0x01 || f.psm == 0x31) v &= 0xFFFFFFu;
            return v;
        }
        case 16: return mem[addr] | mem[addr + 1] << 8;
        case 8: return mem[addr];
        default: return nibble ? mem[addr] >> 4 : mem[addr] & 15u;
        }
    }

    // ---- placement of the texture in the memory --------------------------------------
    // eu, ev: the highest coordinates that the wrap can give. The texture must not wrap in the memory.
    void place(const Format &f, Cfg &c, u32 eu, u32 ev) {
        const u32 need = eu / f.pw + 1;                    // pages in a row
        const u32 min_bw = (need * f.pw + 63) / 64;
        u32 bw = min_bw;
        if (chance(40)) bw = std::min<u32>(63, min_bw + rnd(0, 3));
        const auto pages = [&](u32 b) { return (ev / f.ph) * std::max<u32>(1, b * 64 / f.pw) + eu / f.pw + 1; };
        if (pages(bw) * 8192u > kSize) bw = min_bw;
        c.tbw = bw;
        const u32 bytes = pages(bw) * 8192u;
        if (bytes > kSize) {
            std::fprintf(stderr, "tex_vectors: texture of %u x %u does not fit\n", eu + 1, ev + 1);
            std::exit(2);
        }
        const u32 max_block = (kSize - bytes) / 256;
        c.tbp = chance(50) ? rnd(0, max_block / 32) * 32 : rnd(0, max_block);
    }

    static u32 reach(u32 mode, u32 size, u32 mn, u32 mx) {
        switch (mode) {
        case 0: case 1: return size - 1;
        case 2: return std::max(mn, mx);
        default: return mn | mx;
        }
    }

    // ---- sprites (probes) of one configuration ------------------------------------------
    std::vector<int> candidates(u32 size, u32 mn, u32 mx, bool negative) {
        const int s = static_cast<int>(size);
        std::vector<int> v = {0, 1, 2, s - 1, s, s + 1, 2 * s, 1023, 1022, 1000};
        for (int d : {-1, 0, 1}) {
            v.push_back(static_cast<int>(mn) + d);
            v.push_back(static_cast<int>(mx) + d);
        }
        if (negative) {
            for (int e : {-1, -2, -s, -s - 1, -static_cast<int>(mn) - 1, -static_cast<int>(mx) - 1, -1024, -1025, -2047, -2048, 2047, 2048, 4095, -4096, 1 << 30, -(1 << 30), INT_MIN}) v.push_back(e);
        } else {
            v.erase(std::remove_if(v.begin(), v.end(), [](int e) { return e < 0 || e > 1023; }), v.end());
        }
        return v;
    }

    int pick_coord(const std::vector<int> &cand, bool negative) {
        const u32 r = rnd(0, 99);
        if (r < 55) return cand[rnd(0, static_cast<u32>(cand.size()) - 1)];
        if (r < 65 && negative) return srnd(-(1 << 28), 1 << 28);
        if (r < 72 && negative) return srnd(INT_MIN + 4096, INT_MAX - 4096);
        if (r < 80 && negative) return srnd(-2100, 2100);
        return srnd(0, 1023);
    }

    float pick_q() {
        const u32 r = rnd(0, 99);
        if (r < 35) return 1.0f;
        if (r < 42) return 0.0f;
        if (r < 45) return -0.0f;
        if (r < 52) return -std::ldexp(1.0f + static_cast<float>(rnd(0, 255)) / 256.0f, srnd(-3, 3));
        if (r < 75) return std::ldexp(1.0f, srnd(-4, 4));
        return std::ldexp(1.0f + static_cast<float>(rnd(0, 255)) / 256.0f, srnd(-4, 4));
    }

    Probe make_probe(const Cfg &c, bool fst) {
        Probe p{};
        p.fst = fst;
        const u32 su = 1u << eff(c.tw), sv = 1u << eff(c.th);
        const auto cu = candidates(su, c.minu, c.maxu, !fst), cv = candidates(sv, c.minv, c.maxv, !fst);
        if (fst) {
            if (chance(10)) {
                p.u = rnd(0, 0x3FFF);
                p.v = rnd(0, 0x3FFF);
            } else {
                const auto frac = [&]() { return chance(20) ? 0u : chance(25) ? 15u : rnd(0, 15); };
                p.u = static_cast<u32>(pick_coord(cu, false)) << 4 | frac();
                p.v = static_cast<u32>(pick_coord(cv, false)) << 4 | frac();
            }
            return p;
        }
        // STQ: choose the integer texel and a fraction, then build S and T so that S/Q * 2^TW is near it
        if (chance(5)) {
            const float specials[] = {-0.0f, 0.0f, 1e-20f, -1e-20f, 1e-40f, -1e-40f, 0.99999994f, -0.99999994f, 1.0f, -1.0f};
            p.sb = bits_of(specials[rnd(0, 9)]);
            p.tb = bits_of(specials[rnd(0, 9)]);
            p.qb = bits_of(chance(50) ? 1.0f : pick_q());
            return p;
        }
        const auto frac = [&]() { return chance(25) ? 0.0 : chance(15) ? 0.99999 : static_cast<double>(rnd(0, 9999)) / 10000.0; };
        const int iu = pick_coord(cu, true), iv = pick_coord(cv, true);
        const float q = pick_q();
        const double qe = q != 0.0f ? q : 1.0;
        const double nu = (iu + frac()) / su, nv = (iv + frac()) / sv;
        p.sb = bits_of(static_cast<float>(nu * qe));
        p.tb = bits_of(static_cast<float>(nv * qe));
        p.qb = bits_of(q);
        return p;
    }

    // ---- one configuration: fill, draw, decode, check, write -------------------------------
    void run(Cfg c) {
        const Format &f = format_of(c.psm);
        const u32 su = 1u << eff(c.tw), sv = 1u << eff(c.th);
        const u32 eu = reach(c.wms, su, c.minu, c.maxu), ev = reach(c.wmt, sv, c.minv, c.maxv);
        place(f, c, eu, ev);
        ++configs;

        std::vector<Probe> probes;
        std::vector<int> iu, iv;
        std::vector<u32> au, av;
        while (static_cast<int>(probes.size()) < kProbes) {
            const Probe p = make_probe(c, chance(45));
            int a, b;
            u32 x, y;
            if (!coords(c, p, a, b, x, y)) {
                ++skipped;
                continue;
            }
            probes.push_back(p);
            iu.push_back(a);
            iv.push_back(b);
            au.push_back(x);
            av.push_back(y);
        }

        u8 *mem = ps2::gs::memory();
        std::vector<u32> w(probes.size(), 0);
        std::vector<char> bad(probes.size(), 0);
        for (u32 pass = 0; pass < kPasses[f.kind]; ++pass) {
            std::memset(mem, 0, kSize);
            for (u32 y = 0; y <= ev; ++y)
                for (u32 x = 0; x <= eu; ++x) ps2::gs::write_pixel(f.psm, c.tbp, c.tbw, x, y, part_of(f.kind, pass, word_of(x, y)));
            fb_word = ps2::gs::address32(kFbBp, 1, 0, 0);
            u32 saved;
            std::memcpy(&saved, mem + fb_word, 4);
            setup(c);
            for (std::size_t i = 0; i < probes.size(); ++i) {
                const u32 pix = draw(probes[i]);
                std::memcpy(mem + fb_word, &saved, 4);
                u32 part;
                if (!decode(f.kind, pix, part)) bad[i] = 1;
                w[i] |= part << (kShift[f.kind] * pass);
            }
        }

        for (std::size_t i = 0; i < probes.size(); ++i) {
            const Probe &p = probes[i];
            const u32 key = w[i] & 0xFFFFFu;
            if (bad[i] || ((w[i] >> 20) & 15u) != check_of(key) || (w[i] >> 24) != 0) {
                report("the frame pixel has no pattern", c, p, au[i], av[i]);
                continue;
            }
            const u32 x = key & 1023u, y = key >> 10;
            const u32 mx = wrap_model(iu[i], su, c.wms, c.minu, c.maxu), my = wrap_model(iv[i], sv, c.wmt, c.minv, c.maxv);
            if (x != mx || y != my) {
                if (failed < 10) std::fprintf(stderr, "  CPU GS texel %u,%u, model %u,%u, integer coordinate %d,%d\n", x, y, mx, my, iu[i], iv[i]);
                report("wrap model", c, p, au[i], av[i]);
                continue;
            }
            u32 nibble;
            const u32 addr = table_addr(f, c, x, y, nibble);
            const u32 got = ps2::gs::read_pixel(f.psm, c.tbp, c.tbw, x, y);
            if (got != mem_value(f, addr, nibble)) {
                report("address", c, p, au[i], av[i]);
                continue;
            }
            std::fprintf(out, "%u %u %u %u %u %u %u %u %u %u %u %d %08X %08X %u %u %u %u\n", c.psm, c.tbp, c.tbw, c.tw, c.th, c.wms, c.wmt, c.minu, c.maxu, c.minv, c.maxv, p.fst ? 1 : 0, au[i],
                         av[i], x, y, addr, nibble);
            ++vectors;
            ++per_psm[c.psm];
            ++per_mode[0][c.wms];
            ++per_mode[1][c.wmt];
            const int raw_u = iu[i], raw_v = iv[i];
            if (static_cast<int>(x) != raw_u) ++changed[0][c.wms];
            if (static_cast<int>(y) != raw_v) ++changed[1][c.wmt];
            if (raw_u < 0 || raw_v < 0) ++negative;
            if (raw_u >= static_cast<int>(su) || raw_v >= static_cast<int>(sv)) ++outside;
            if (std::llabs(static_cast<long long>(raw_u)) > 2047 || std::llabs(static_cast<long long>(raw_v)) > 2047) ++big;
            if (p.fst) ++fstv; else ++stq;
        }
    }

    // ---- configurations ---------------------------------------------------------------------
    // Region values for one axis
    // In the case MIN > MAX the CPU GS calls std::clamp (REGION_CLAMP) with MIN > MAX. That call is not defined
    // (the compiler gives MAX for all coordinates), so REGION_CLAMP has MIN <= MAX in the vectors.
    void region(u32 &mn, u32 &mx, u32 mode) {
        const u32 bounds[] = {7, 31, 127, 255, 1023, 1023};
        const u32 b = bounds[rnd(0, 5)];
        if (chance(30)) {
            const u32 bits = rnd(0, 10);
            mn = (1u << bits) - 1;                    // a mask
            mx = rnd(0, 1023) & ~mn & 1023u;          // an offset
            if (mode == 2 && mn > mx) std::swap(mn, mx);
            return;
        }
        mn = rnd(0, b);
        mx = rnd(0, b);
        if (mn > mx && (mode == 2 || chance(90))) std::swap(mn, mx);
    }

    Cfg random_cfg(u32 psm, int wms, int wmt, int tw, int th) {
        Cfg c{};
        c.psm = psm;
        c.tw = tw < 0 ? rnd(0, 10) : tw;
        c.th = th < 0 ? rnd(0, 10) : th;
        c.wms = wms < 0 ? rnd(0, 3) : wms;
        c.wmt = wmt < 0 ? rnd(0, 3) : wmt;
        region(c.minu, c.maxu, c.wms);
        region(c.minv, c.maxv, c.wmt);
        return c;
    }

    u32 any_psm() {
        // the known formats most of the time, the unknown codes sometimes
        return chance(92) ? kFormats[rnd(0, kKnown - 1)].psm : kFormats[rnd(kKnown, sizeof kFormats / sizeof *kFormats - 1)].psm;
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: tex_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 3000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::render_reset();   // calls init()
    Generator g;
    g.rng.seed(seed);
    ps2::gs::swizzle_tables(g.all);
    u32 at = 0;
    for (u32 size : kTableSize) {
        g.tables.push_back(g.all.data() + at);
        at += size;
    }
    if (at != g.all.size()) {
        std::fprintf(stderr, "tex_vectors: swizzle_tables has %zu entries, expected %u\n", g.all.size(), at);
        return 1;
    }
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "tex_vectors: cannot write %s\n", argv[1]);
        return 1;
    }

    // The CLUT: entry i is i in R, G and B (CSM2, 256 entries in a row of PSMCT32 at block 0), loaded once
    for (u32 i = 0; i < 256; ++i) ps2::gs::write_pixel(0, 0, 4, i, 0, i | i << 8 | i << 16);
    ps2::gs::write(0x1C, 4);  // TEXCLUT: CBW 4, COU 0, COV 0
    ps2::gs::write(0x06, 0x13ull << 20 | 1ull << 55 | 1ull << 61);  // TEX0_1: PSMT8, CSM2, CPSM CT32, CSA 0, CLD 1, CBP 0

    // 1. every format with every combination of WMS and WMT
    for (const Format &f : kFormats)
        for (int s = 0; s < 4; ++s)
            for (int t = 0; t < 4; ++t) g.run(g.random_cfg(f.psm, s, t, -1, -1));
    // 2. all sizes from 1 to 1024 texels in both directions, three formats of different size
    for (u32 psm : {0x00u, 0x13u, 0x02u})
        for (int tw = 0; tw <= 10; ++tw)
            for (int th = 0; th <= 10; ++th) g.run(g.random_cfg(psm, -1, -1, tw, th));
    // 3. the 4-bit fields TW and TH above 10 (the CPU GS uses 10)
    for (int tw : {11, 12, 15})
        for (int th : {0, 4, 10, 13}) {
            Cfg c = g.random_cfg(g.any_psm(), -1, -1, tw, th);
            g.run(c);
            c = g.random_cfg(g.any_psm(), -1, -1, th, tw);
            g.run(c);
        }
    // 4. random configurations
    for (u32 i = 0; i < count; ++i) g.run(g.random_cfg(g.any_psm(), -1, -1, -1, -1));
    std::fclose(g.out);

    std::printf("tex_vectors: %llu vectors in %llu configurations, %llu sprites drawn, %u mismatches (seed %u)\n", static_cast<unsigned long long>(g.vectors),
                static_cast<unsigned long long>(g.configs), static_cast<unsigned long long>(g.draws), g.failed, seed);
    std::printf("  FST %llu, STQ %llu, negative coordinate %llu, outside the texture %llu, |integer| > 2047 %llu, skipped STQ %llu\n", static_cast<unsigned long long>(g.fstv),
                static_cast<unsigned long long>(g.stq), static_cast<unsigned long long>(g.negative), static_cast<unsigned long long>(g.outside), static_cast<unsigned long long>(g.big),
                static_cast<unsigned long long>(g.skipped));
    static const char *const names[4] = {"REPEAT", "CLAMP", "REGION_CLAMP", "REGION_REPEAT"};
    for (int a = 0; a < 2; ++a)
        for (int m = 0; m < 4; ++m)
            std::printf("  axis %c %-13s %7llu vectors, %7llu with a changed coordinate\n", a ? 'V' : 'U', names[m], static_cast<unsigned long long>(g.per_mode[a][m]),
                        static_cast<unsigned long long>(g.changed[a][m]));
    std::printf("  vectors for each format:");
    for (const Format &f : kFormats) std::printf(" %02X:%llu", f.psm, static_cast<unsigned long long>(g.per_psm[f.psm]));
    std::printf("\n");
    return g.failed ? 1 : 0;
}
