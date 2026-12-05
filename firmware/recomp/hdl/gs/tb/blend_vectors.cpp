// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_blend.vhd from the CPU GS of ps2-native-recomp
//  File       : blend_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: blend_vectors OUT [COUNT] [SEED]
//               Draws a 1x1 untextured SPRITE through ps2::gs::write (PRIM, RGBAQ, two XYZ2)
//               into a pixel with a known old value. Then it reads the new value with
//               ps2::gs::read_pixel. This is the per-pixel path of raster.cpp (shade, write_frame):
//               alpha blend, PABE, FBA, COLCLAMP, FBMSK and the frame formats.
//               A case has two old values of the destination (two vectors). Each case has
//               three runs of the CPU GS:
//                 run 0: old value 0, registers that have no effect are 0.
//                 run 1: old value 1, same registers. The two results show if the result depends on the
//                        destination (flag dep, for the output o_need_dst of the unit).
//                 run 2: old value 0 again, but the registers that must have no effect get other values:
//                        DTHE, DIMX, PRIM.AA1, IIP and FST, ZBUF, TEXA, FOGCOL, FOG, ST, UV, Q of
//                        RGBAQ, TEX1, CLAMP, and all registers of the other drawing context
//                        (the other context also has other values in the runs 0 and 1).
//                        The result must be the same as in run 0. If not, the exit code is 1.
//               A model of the rules of raster.cpp (written from the source, not from the VHDL) gives the
//               coverage numbers. It must agree with the CPU GS in all cases, if not, the exit code is 1.
//               The neighbour pixels (x+1, y) and (x, y+1) must keep their old value.
//               Text format of OUT, one line for each vector:
//                 psm abe pabe fba clamp keep asel bsel csel dsel fix r g b a dep   (decimal)
//                 fbmsk dst exp_data                                                (8 hex digits)
//                 exp_be                                                            (decimal)
//                 psm: frame format. keep: alpha test RGB_ONLY (TEST: ATE 1, ATST NEVER, AFAIL 3).
//                 dst: old value (32-bit formats: the word, 16-bit formats: the halfword).
//                 exp_data: value that read_pixel gives after the draw (the word for the
//                 formats 32 and 24 bits, the halfword for the 16-bit formats).
//                 exp_be: bytes that the format writes (1111, 0111 or 0011, as a number).
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;

struct Case {
    u32 ctx = 0, psm = 0, fbp9 = 0, fbw = 1, x = 0, y = 0, ofx = 0, ofy = 0;
    u32 abe = 0, pabe = 0, fba = 0, clamp = 0, keep = 0;
    u32 sa = 0, sb = 0, sc = 0, sd = 0, fix = 0;
    u32 fbmsk = 0;
    u32 r = 0, g = 0, b = 0, a = 0;
    u32 dst[2] = {0, 0};
};

std::mt19937 rng;

u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
bool chance(u32 percent) { return rnd(0, 99) < percent; }

// Frame formats that FRAME allows, with weights (the four colour formats first)
const u32 kFormats[] = {0x00, 0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x01, 0x02, 0x02, 0x02, 0x02, 0x0A, 0x0A, 0x0A, 0x30, 0x31, 0x31, 0x32, 0x32, 0x3A};
const u32 kMainFormats[] = {0x00, 0x01, 0x02, 0x0A};
const u32 kAllFormats[] = {0x00, 0x01, 0x02, 0x0A, 0x30, 0x31, 0x32, 0x3A};

bool is16(u32 psm) { return psm == 0x02 || psm == 0x0A; }
bool isz16(u32 psm) { return psm == 0x32 || psm == 0x3A; }
bool is24(u32 psm) { return psm == 0x01; }
bool isz24(u32 psm) { return psm == 0x31; }
bool narrow(u32 psm) { return is16(psm) || isz16(psm); }

// Format for the access to the whole word or halfword at the address of the pixel
u32 mem_psm(u32 psm) { return psm == 0x01 ? 0x00 : psm == 0x31 ? 0x30 : psm; }

u32 edge8() {
    static const u32 e[] = {0, 1, 0x7F, 0x80, 0x81, 0xFE, 0xFF};
    return chance(40) ? e[rnd(0, 6)] : rnd(0, 255);
}

u32 rnd_dst(u32 psm) {
    static const u32 e32[] = {0, 0xFFFFFFFFu, 0x80000000u, 0x7F7F7F7Fu, 0x00FFFFFFu, 0xFF000000u, 0x80808080u, 0x01010101u};
    static const u32 e16[] = {0, 0xFFFF, 0x8000, 0x7FFF, 0x0421, 0x7BDE};
    if (narrow(psm)) return chance(25) ? e16[rnd(0, 5)] : rnd(0, 0xFFFF);
    return chance(25) ? e32[rnd(0, 7)] : rng();
}

u32 rnd_mask() {
    static const u32 e[] = {0xFFFFFFFFu, 0xFF000000u, 0x00FFFFFFu, 0x000000FFu, 0x0000FF00u, 0x00FF0000u, 0xF8F8F8F8u, 0x07070707u, 0x80000000u, 0x00F8F8F8u, 0x0000FFFFu};
    const u32 k = rnd(0, 99);
    if (k < 40) return 0;
    if (k < 70) return e[rnd(0, 10)];
    return rng();
}

Case random_case() {
    Case c;
    c.ctx = rnd(0, 1);
    c.psm = kFormats[rnd(0, sizeof kFormats / sizeof *kFormats - 1)];
    c.fbp9 = rnd(0, 511);
    c.fbw = rnd(1, 16);
    c.x = rnd(0, 127);
    c.y = rnd(0, 127);
    c.ofx = rnd(0, 0xF000);
    c.ofy = rnd(0, 0xF000);
    c.abe = chance(85);
    c.pabe = chance(50);
    c.fba = chance(40);
    c.clamp = chance(50);
    c.keep = chance(12);
    c.sa = rnd(0, 3);
    c.sb = rnd(0, 3);
    c.sc = rnd(0, 3);
    c.sd = rnd(0, 3);
    c.fix = edge8();
    c.fbmsk = rnd_mask();
    c.r = edge8();
    c.g = edge8();
    c.b = edge8();
    c.a = edge8();
    c.dst[0] = rnd_dst(c.psm);
    c.dst[1] = rnd_dst(c.psm);
    return c;
}

// ---- model of the rules of raster.cpp (shade, read_frame, write_frame) ----

struct Model {
    u32 data = 0, be = 0;
    bool blend = false, skipped = false;
    int low = 0, high = 0;   // channels of the blend result below 0 and above 255 (before clamp or wrap)
};

Model model(const Case &c, u32 dst) {
    Model m;
    int cd[3];
    int ad;
    if (is16(c.psm)) {
        cd[0] = (dst & 0x1F) << 3;
        cd[1] = ((dst >> 5) & 0x1F) << 3;
        cd[2] = ((dst >> 10) & 0x1F) << 3;
        ad = (dst & 0x8000) ? 0x80 : 0;
    } else if (isz16(c.psm)) {
        cd[0] = dst & 0xFF;
        cd[1] = (dst >> 8) & 0xFF;
        cd[2] = 0;
        ad = 0;
    } else {
        cd[0] = dst & 0xFF;
        cd[1] = (dst >> 8) & 0xFF;
        cd[2] = (dst >> 16) & 0xFF;
        ad = is24(c.psm) ? 0x80 : isz24(c.psm) ? 0 : static_cast<int>(dst >> 24);
    }
    const int cs[3] = {static_cast<int>(c.r), static_cast<int>(c.g), static_cast<int>(c.b)};
    int out[3] = {cs[0], cs[1], cs[2]};
    m.blend = c.abe && (!c.pabe || (c.a & 0x80));
    m.skipped = c.abe && !m.blend;
    if (m.blend) {
        const int cc = c.sc == 0 ? static_cast<int>(c.a) : c.sc == 1 ? ad : static_cast<int>(c.fix);
        for (int i = 0; i < 3; ++i) {
            const int av = c.sa == 0 ? cs[i] : c.sa == 1 ? cd[i] : 0;
            const int bv = c.sb == 0 ? cs[i] : c.sb == 1 ? cd[i] : 0;
            const int dv = c.sd == 0 ? cs[i] : c.sd == 1 ? cd[i] : 0;
            const int v = (((av - bv) * cc) >> 7) + dv;
            if (v < 0) ++m.low;
            if (v > 255) ++m.high;
            out[i] = c.clamp ? std::clamp(v, 0, 255) : (v & 0xFF);
        }
    }
    u32 out_a = c.a & 0xFF;
    if (c.fba) out_a |= 0x80;
    const u32 col = static_cast<u32>(out[0]) | static_cast<u32>(out[1]) << 8 | static_cast<u32>(out[2]) << 16 | out_a << 24;
    u32 mask = c.fbmsk;
    if (c.keep) mask |= 0xFF000000u;
    if (is16(c.psm)) {
        const auto pack = [](u32 v) { return ((v >> 3) & 0x1Fu) | (((v >> 11) & 0x1Fu) << 5) | (((v >> 19) & 0x1Fu) << 10) | ((v & 0x80000000u) ? 0x8000u : 0u); };
        const u32 m16 = pack(mask);
        m.data = (pack(col) & ~m16) | (dst & 0xFFFFu & m16);
        m.be = 3;
    } else if (isz16(c.psm)) {
        m.data = ((col & ~mask) | (dst & 0xFFFFu & mask)) & 0xFFFFu;
        m.be = 3;
    } else if (is24(c.psm) || isz24(c.psm)) {
        const u32 mm = mask | 0xFF000000u;
        m.data = (col & ~mm) | (dst & mm);
        m.be = 7;
    } else {
        m.data = (col & ~mask) | (dst & mask);
        m.be = 15;
    }
    return m;
}

// ---- reference: the CPU GS ----

constexpr u32 kSentinel32 = 0x5A3C96E1u;
constexpr u32 kSentinel16 = 0x5AE1u;

struct Result {
    u32 value = 0;
    bool neighbour_changed = false;
};

Result reference(const Case &c, u32 dst, bool dont_care) {
    using ps2::gs::read_pixel;
    using ps2::gs::write;
    using ps2::gs::write_pixel;
    const u32 ctx = c.ctx, other = 1 - c.ctx;
    const u32 bp = c.fbp9 * 32, bw = c.fbw, mpsm = mem_psm(c.psm);
    const auto dc = [&](u64 value) { return dont_care ? value : 0ull; };
    const auto garbage = [&]() { return static_cast<u64>(rng()) | static_cast<u64>(rng()) << 32; };

    write(0x1A, 1);                                          // PRMODECONT: the attributes come from PRIM
    // the other drawing context: other values in all runs
    write(0x4C + other, garbage());
    write(0x42 + other, garbage());
    write(0x4A + other, garbage());
    write(0x47 + other, garbage());
    write(0x40 + other, garbage());
    write(0x18 + other, garbage());
    write(0x4E + other, garbage());
    // the drawing context
    write(0x4C + ctx, (c.fbp9 & 0x1FFu) | static_cast<u64>(c.fbw & 0x3Fu) << 16 | static_cast<u64>(c.psm & 0x3Fu) << 24 | static_cast<u64>(c.fbmsk) << 32);
    write(0x40 + ctx, 0ull | 2047ull << 16 | 0ull << 32 | 2047ull << 48);   // SCISSOR: the whole area
    write(0x18 + ctx, static_cast<u64>(c.ofx) | static_cast<u64>(c.ofy) << 32);
    write(0x42 + ctx, c.sa | c.sb << 2 | c.sc << 4 | c.sd << 6 | static_cast<u64>(rng() & 0xFFFFFFu) << 8 | static_cast<u64>(c.fix) << 32 |
                          static_cast<u64>(rng() & 0xFFFFFFu) << 40);                // reserved bits: random
    write(0x4A + ctx, c.fba | static_cast<u64>(rng()) << 1);                      // FBA: only bit 0
    // TEST: no tests (the other bits have no effect while ATE, DATE and ZTE are 0), or the alpha test with NEVER and RGB_ONLY
    if (c.keep) write(0x47 + ctx, 0x3001ull | static_cast<u64>(rng() & 0xFFu) << 4);
    else write(0x47 + ctx, static_cast<u64>(rng() & 0x7FFFFu) & ~((1u << 0) | (1u << 14) | (1u << 16)));
    write(0x46, c.clamp | static_cast<u64>(rng()) << 1);                          // COLCLAMP
    write(0x49, c.pabe | static_cast<u64>(rng()) << 1);                           // PABE
    // registers that must have no effect
    write(0x45, dc(1));                                                           // DTHE
    write(0x44, dc(garbage()));                                                   // DIMX
    write(0x4E + ctx, dc(garbage()));                                             // ZBUF
    write(0x3B, dc(garbage()));                                                   // TEXA
    write(0x3D, dc(garbage()));                                                   // FOGCOL
    write(0x0A, dc(garbage()));                                                   // FOG
    write(0x14 + ctx, dc(garbage()));                                             // TEX1
    write(0x08 + ctx, dc(garbage()));                                             // CLAMP
    write(0x02, dc(garbage()));                                                   // ST
    write(0x03, dc(garbage()));                                                   // UV

    // old values: the neighbours and then the pixel
    const u32 sentinel = narrow(c.psm) ? kSentinel16 : kSentinel32;
    write_pixel(mpsm, bp, bw, c.x + 1, c.y, sentinel);
    write_pixel(mpsm, bp, bw, c.x, c.y + 1, sentinel);
    write_pixel(mpsm, bp, bw, c.x, c.y, dst);

    u64 prim = 6 | static_cast<u64>(c.abe) << 6 | static_cast<u64>(ctx) << 9;      // SPRITE
    if (dont_care) prim |= (rng() & 1u ? 1ull << 7 : 0) | (rng() & 1u ? 1ull << 3 : 0) | (rng() & 1u ? 1ull << 8 : 0) | (rng() & 1u ? 1ull << 10 : 0);
    if (dont_care) prim |= 1ull << 7;                                             // AA1 on in each dont-care run
    const u64 rgbaq = c.r | static_cast<u64>(c.g) << 8 | static_cast<u64>(c.b) << 16 | static_cast<u64>(c.a) << 24 | dc(static_cast<u64>(rng()) << 32);
    const auto xyz = [&](u32 x, u32 y) {
        return static_cast<u64>((x * 16 + c.ofx) & 0xFFFFu) | static_cast<u64>((y * 16 + c.ofy) & 0xFFFFu) << 16 | dc(static_cast<u64>(rng()) << 32);
    };
    write(0x00, prim);
    write(0x01, rgbaq);
    write(0x05, xyz(c.x, c.y));
    write(0x01, rgbaq);
    write(0x05, xyz(c.x + 1, c.y + 1));    // the second XYZ2 draws

    Result res;
    res.value = read_pixel(mpsm, bp, bw, c.x, c.y);
    res.neighbour_changed = read_pixel(mpsm, bp, bw, c.x + 1, c.y) != sentinel || read_pixel(mpsm, bp, bw, c.x, c.y + 1) != sentinel;
    return res;
}

struct Stats {
    u64 cases = 0, vectors = 0, per_psm[64] = {}, abe = 0, blend = 0, skipped = 0, sel3 = 0, clamp_low = 0, clamp_high = 0, wrap_low = 0, wrap_high = 0;
    u64 fba = 0, fbmsk = 0, keep = 0, dep = 0, changed = 0, sel_dst = 0;
    u64 model_bad = 0, dc_bad = 0, neighbour_bad = 0, combos[256] = {};
};

struct Gen {
    std::FILE *out;
    Stats st;

    void one(const Case &c) {
        const Result r0 = reference(c, c.dst[0], false);
        const Result r1 = reference(c, c.dst[1], false);
        const Result r2 = reference(c, c.dst[0], true);
        ++st.cases;
        const Model m0 = model(c, c.dst[0]), m1 = model(c, c.dst[1]);
        const u32 be_mask = (m0.be & 1 ? 0xFFu : 0) | (m0.be & 2 ? 0xFF00u : 0) | (m0.be & 4 ? 0xFF0000u : 0) | (m0.be & 8 ? 0xFF000000u : 0);
        const bool dep = ((r0.value ^ r1.value) & be_mask) != 0;
        if (m0.data != r0.value || m1.data != r1.value) {
            if (++st.model_bad <= 10)
                std::fprintf(stderr, "MODEL MISMATCH psm %02X abe %u pabe %u fba %u clamp %u keep %u abcd %u%u%u%u fix %u rgba %u %u %u %u mask %08X dst %08X/%08X: CPU GS %X/%X model %X/%X\n", c.psm,
                             c.abe, c.pabe, c.fba, c.clamp, c.keep, c.sa, c.sb, c.sc, c.sd, c.fix, c.r, c.g, c.b, c.a, c.fbmsk, c.dst[0], c.dst[1], r0.value, r1.value, m0.data, m1.data);
        }
        if (r2.value != r0.value) {
            if (++st.dc_bad <= 10)
                std::fprintf(stderr, "DONT-CARE REGISTERS CHANGED THE RESULT psm %02X abe %u: %X, with other values %X (dst %08X)\n", c.psm, c.abe, r0.value, r2.value, c.dst[0]);
        }
        if (r0.neighbour_changed || r1.neighbour_changed || r2.neighbour_changed) {
            if (++st.neighbour_bad <= 10) std::fprintf(stderr, "NEIGHBOUR PIXEL CHANGED psm %02X x %u y %u\n", c.psm, c.x, c.y);
        }
        // coverage (the first old value only)
        ++st.per_psm[c.psm & 63];
        st.abe += c.abe;
        st.blend += m0.blend;
        st.skipped += m0.skipped;
        if (c.abe && (c.sa == 3 || c.sb == 3 || c.sc == 3 || c.sd == 3)) ++st.sel3;
        if (m0.blend && (c.sa == 1 || c.sb == 1 || c.sc == 1 || c.sd == 1)) ++st.sel_dst;
        if (m0.blend) {
            if (c.clamp) {
                st.clamp_low += m0.low > 0;
                st.clamp_high += m0.high > 0;
            } else {
                st.wrap_low += m0.low > 0;
                st.wrap_high += m0.high > 0;
            }
            ++st.combos[c.sa | c.sb << 2 | c.sc << 4 | c.sd << 6];
        }
        st.fba += c.fba;
        st.fbmsk += c.fbmsk != 0;
        st.keep += c.keep;
        st.dep += dep;
        st.changed += r0.value != c.dst[0];
        for (u32 k = 0; k < 2; ++k) {
            const u32 value = k == 0 ? r0.value : r1.value;
            std::fprintf(out, "%u %u %u %u %u %u %u %u %u %u %u %u %u %u %u %u %08X %08X %08X %u\n", c.psm, c.abe, c.pabe, c.fba, c.clamp, c.keep, c.sa, c.sb, c.sc, c.sd, c.fix,
                         c.r, c.g, c.b, c.a, dep ? 1u : 0u, c.fbmsk, c.dst[k], value, m0.be);
            ++st.vectors;
        }
    }
};

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: blend_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 40000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    rng.seed(seed);
    ps2::gs::render_reset();
    Gen gen;
    gen.out = std::fopen(argv[1], "w");
    if (!gen.out) {
        std::fprintf(stderr, "blend_vectors: cannot write %s\n", argv[1]);
        return 1;
    }

    // 1. all 256 selections of A, B, C and D, COLCLAMP 0 and 1, the four colour formats, ABE on
    for (u32 abcd = 0; abcd < 256; ++abcd)
        for (u32 clamp = 0; clamp < 2; ++clamp)
            for (u32 psm : kMainFormats) {
                Case c = random_case();
                c.psm = psm;
                c.abe = 1;
                c.pabe = 0;
                c.clamp = clamp;
                c.sa = abcd & 3;
                c.sb = (abcd >> 2) & 3;
                c.sc = (abcd >> 4) & 3;
                c.sd = (abcd >> 6) & 3;
                c.keep = 0;
                c.dst[0] = rnd_dst(psm);
                c.dst[1] = rnd_dst(psm);
                gen.one(c);
            }
    // 2. PABE, ABE, FBA and the bit 7 of the source alpha, the usual blend (Cs - Cd) * As + Cd
    for (u32 psm : kMainFormats)
        for (u32 a : {0x00u, 0x7Fu, 0x80u, 0x81u, 0xFFu})
            for (u32 flags = 0; flags < 8; ++flags)
                for (u32 sc : {0u, 1u, 2u}) {
                    Case c = random_case();
                    c.psm = psm;
                    c.a = a;
                    c.abe = flags & 1;
                    c.pabe = (flags >> 1) & 1;
                    c.fba = (flags >> 2) & 1;
                    c.sa = 0;
                    c.sb = 1;
                    c.sc = sc;
                    c.sd = 1;
                    c.keep = 0;
                    gen.one(c);
                }
    // 3. FBMSK (structured values), KEEP_ALPHA, all eight frame formats, with and without ABE
    for (u32 psm : kAllFormats)
        for (u32 k = 0; k < 12; ++k)
            for (u32 keep = 0; keep < 2; ++keep)
                for (u32 abe = 0; abe < 2; ++abe) {
                    static const u32 masks[] = {0xFFFFFFFFu, 0xFF000000u, 0x00FFFFFFu, 0x000000FFu, 0x0000FF00u, 0x00FF0000u, 0xF8F8F8F8u, 0x07070707u, 0x80000000u, 0x00F8F8F8u, 0x0000FFFFu, 0};
                    Case c = random_case();
                    c.psm = psm;
                    c.fbmsk = masks[k];
                    c.keep = keep;
                    c.abe = abe;
                    gen.one(c);
                }
    // 4. random cases
    for (u32 i = 0; i < count; ++i) gen.one(random_case());
    std::fclose(gen.out);

    const Stats &s = gen.st;
    u64 combos_seen = 0;
    for (u64 n : s.combos) combos_seen += n > 0;
    std::printf("blend_vectors: seed %u, %llu cases, %llu vectors\n", seed, static_cast<unsigned long long>(s.cases), static_cast<unsigned long long>(s.vectors));
    std::printf("  formats:");
    for (u32 psm : kAllFormats) std::printf(" %02X:%llu", psm, static_cast<unsigned long long>(s.per_psm[psm]));
    std::printf("\n");
    std::printf("  ABE %llu, blend active %llu, skipped by PABE %llu, a selection with the reserved value 3 %llu, blend that reads the destination %llu\n",
                static_cast<unsigned long long>(s.abe), static_cast<unsigned long long>(s.blend), static_cast<unsigned long long>(s.skipped), static_cast<unsigned long long>(s.sel3),
                static_cast<unsigned long long>(s.sel_dst));
    std::printf("  A/B/C/D combinations in blends: %llu of 256\n", static_cast<unsigned long long>(combos_seen));
    std::printf("  COLCLAMP 1: result below 0 in %llu cases, above 255 in %llu cases. COLCLAMP 0 (wrap): below 0 in %llu cases, above 255 in %llu cases\n",
                static_cast<unsigned long long>(s.clamp_low), static_cast<unsigned long long>(s.clamp_high), static_cast<unsigned long long>(s.wrap_low),
                static_cast<unsigned long long>(s.wrap_high));
    std::printf("  FBA %llu, FBMSK /= 0 %llu, KEEP_ALPHA %llu, result depends on the destination %llu, pixel changed %llu\n", static_cast<unsigned long long>(s.fba),
                static_cast<unsigned long long>(s.fbmsk), static_cast<unsigned long long>(s.keep), static_cast<unsigned long long>(s.dep), static_cast<unsigned long long>(s.changed));
    std::printf("  model/CPU GS mismatches %llu, results changed by the registers without effect %llu, changed neighbour pixels %llu\n", static_cast<unsigned long long>(s.model_bad),
                static_cast<unsigned long long>(s.dc_bad), static_cast<unsigned long long>(s.neighbour_bad));
    return s.model_bad || s.dc_bad || s.neighbour_bad ? 1 : 0;
}
