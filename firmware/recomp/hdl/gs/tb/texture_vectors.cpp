// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_texture.vhd from the CPU GS of ps2-native-recomp
//  File       : texture_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: texture_vectors OUT [SAMPLES] [SEED] [LINEAR]
//               Drives the CPU GS with register writes and textured 1x1 sprites (TME 1, nearest
//               filter, PSMCT32 frame, no blend, no fog, alpha test off, Z mask on). The sample is
//               the texel for the sprite. The expected value is the frame pixel.
//               LINEAR (optional, default 0): the percent of the TEX1 writes that select the bilinear
//               filter (MMAG = 1). With LINEAR = 0 the tool writes no TEX1 and makes the same vectors as
//               before (the nearest filter). With LINEAR > 0 the tool also writes TEX1_1 and TEX1_2
//               (each field random, MMAG as selected, MMIN random: the CPU GS uses only bit 5, MMAG) and the
//               samples of a context with MMAG = 1 are bilinear. The vector file has the lines
//               "W 14 value 0" and "W 15 value 0" for these writes. A sample of the bilinear filter with
//               FST = 1 can also use the floats s and t of a sprite that is wider than 1 pixel (the
//               tool draws the sprite with a scissor of one pixel and has the same float steps as
//               raster.cpp: a.s + (b.s - a.s) * tx). The sample line then has fst = 2.
//               The texture memory is a pseudo random image: word(wa, seed) = hash32, see
//               mem_word() below. gs_texture_tb.vhd has the same function. The top 2 bits of the
//               seed select the image type: 0 and 3 raw hash, 1 sparse (many zero bits),
//               2 dense (many one bits). Thus RGB zero and alpha 0xFF occur in the texels.
//               A scenario is one memory image and 3 to 8 steps. A step is:
//                 - maybe a TEXCLUT write (random CBW, COU, COV),
//                 - a TEX0 or TEX2 write of a random context (random format, size, CLUT fields,
//                   CLD 0..7, a small pool of CBP values so that CLD 4 and 5 meet equal values),
//                 - maybe a second TEX0 write with CLD 0 and another CPSM (draw CPSM differs from
//                   the load CPSM),
//                 - 2 to 10 samples. Each sample can come after a CLAMP write (random wrap modes,
//                   random MINU, MAXU, MINV, MAXV) and a TEXA write (random TA0, AEM, TA1).
//               The sample uses FST (U, V of the UV register) or STQ (S, T, Q). The CPU GS takes
//               S and T of vertex 0 and Q of vertex 1 for a sprite, so the tool puts random values
//               into the other fields. The tool divides S by Q and T by Q in float32 (Q = 0 gives
//               Q = 1) and writes the quotients, because gs_tex has no divider.
//               The CPU GS has no defined result for REGION_CLAMP with MIN above MAX (std::clamp).
//               The tool does not make such a case.
//               The frame word is the first word of the last page of the memory. The tool puts
//               the hash word back after each draw, so the texture read sees the image. A draw that
//               leaves the frame word equal to the image word is not proof of a draw (the result can
//               be equal to the word). The tool draws again with the inverted word in the frame. If
//               the frame word stays inverted, the tool removes the sample. The tool stops with
//               exit code 1 if it removes more than 5 samples.
//               Text format of OUT (hexadecimal values have all their digits), first the lines
//               that start with # are comments:
//                 M seed                       new memory image (8 hex digits)
//                 W reg value load             register write. reg: GS register address in hex
//                                              (06 07 TEX0, 16 17 TEX2, 08 09 CLAMP, 1C TEXCLUT,
//                                              3B TEXA), value: 16 hex digits. load: 1 if the CPU
//                                              GS changed the CLUT with this write (TEX0 and TEX2),
//                                              else 0.
//                 S ctx fst A B r g b a exp    sample. ctx: 0 or 1. fst = 1: A and B are the U and V
//                                              field of the UV register (8 hex digits). fst = 0: A
//                                              and B are the float32 bits of S/Q and T/Q. fst = 2 (only
//                                              with LINEAR): FST with the floats s and t (bits of
//                                              the float32, before the division by 16). r g b a:
//                                              vertex colour (decimal). exp: frame pixel A B G R as
//                                              one word (alpha in bits 31..24).
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

namespace {

using u8 = std::uint8_t;
using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr u32 kFbBp = 511 * 32;          // frame buffer: last page of the memory (block address)
constexpr u32 kFbWord = kFbBp * 64;      // word address of the frame pixel (0, 0)

const u32 kPsms[] = {0x00, 0x01, 0x02, 0x0A, 0x13, 0x1B, 0x14, 0x24, 0x2C, 0x30, 0x31, 0x32, 0x3A};
const u32 kClutFormats[] = {0, 1, 2, 0xA};

u32 rotl(u32 v, unsigned n) { return (v << n) | (v >> (32 - n)); }

// Memory word of the 4 MiB image. The same function is in gs_texture_tb.vhd (function mem_word).
u32 mem_word(u32 wa, u32 seed) {
    u32 h = wa * 0x9E3779B1u + seed * 0x85EBCA77u;
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    h ^= h >> 13;
    h *= 0x297A2D39u;
    h ^= h >> 16;
    switch (seed >> 30) {
    case 1: return h & rotl(h, 5) & rotl(h, 11);
    case 2: return h | rotl(h, 3) | rotl(h, 9);
    default: return h;
    }
}

void fill_memory(u32 seed) {
    u8 *mem = ps2::gs::memory();
    for (u32 wa = 0; wa < ps2::gs::kMemorySize / 4; ++wa) {
        const u32 w = mem_word(wa, seed);
        mem[wa * 4 + 0] = static_cast<u8>(w);
        mem[wa * 4 + 1] = static_cast<u8>(w >> 8);
        mem[wa * 4 + 2] = static_cast<u8>(w >> 16);
        mem[wa * 4 + 3] = static_cast<u8>(w >> 24);
    }
}

float bits_to_float(u32 b) {
    float f;
    std::memcpy(&f, &b, 4);
    return f;
}
u32 float_to_bits(float f) {
    u32 b;
    std::memcpy(&b, &f, 4);
    return b;
}

struct Gen {
    std::mt19937 rng;
    std::FILE *out = nullptr;
    u64 count = 0, ambiguous = 0, retried = 0, loads = 0, writes_tex = 0;
    u64 per_psm[64] = {}, per_tfx[4] = {}, per_tcc[2] = {}, per_cpsm[16] = {}, per_cld[8] = {}, per_cld_load[8] = {};
    u64 fst_n[2] = {}, wms_n[4] = {}, wmt_n[4] = {}, ctx_n[2] = {}, tex2_n = 0, texclut_n = 0, mode_n[4] = {};
    u64 clut_psm = 0, aem_n = 0, q_zero = 0, tw_big = 0, neg_coord = 0;
    u32 clut_before[512];
    u32 cur_seed = 0;
    u64 tex0[2] = {0, 0};   // the TEX0 value of each context as the CPU GS keeps it (for the statistics)
    u32 lin_pct = 0;        // percent of the TEX1 writes with MMAG = 1 (0: the tool writes no TEX1)
    u64 tex1[2] = {0, 0};
    u64 lin_n = 0, fstf_n = 0, tex1_n = 0, lin_psm[64] = {};

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }
    u64 rnd64() { return (static_cast<u64>(rng()) << 32) | rng(); }
    u32 edge8() {
        static const u32 e[] = {0, 1, 0x7F, 0x80, 0x81, 0xFE, 0xFF};
        return chance(45) ? e[rnd(0, 6)] : rnd(0, 255);
    }

    // Write to the CPU GS and to the vector file. Returns true if the CLUT changed.
    bool reg(u32 r, u64 value) {
        const bool tex = r == 0x06 || r == 0x07 || r == 0x16 || r == 0x17;
        // The CPU GS does not show the load decision. Thus the tool puts random values into all
        // 512 CLUT slots before a TEX write. A slot that differs after the write was loaded.
        // Then the tool restores the CLUT and applies only the loaded slots.
        u32 poison[512];
        if (tex) {
            std::memcpy(clut_before, ps2::gs::g_state.clut, sizeof clut_before);
            for (u32 &p : poison) p = static_cast<u32>(rng());
            std::memcpy(ps2::gs::g_state.clut, poison, sizeof poison);
        }
        if (r == 0x14 || r == 0x15) tex1[r - 0x14] = value;
        ps2::gs::write(r, value);
        bool changed = false;
        if (tex) {
            u32 after[512];
            std::memcpy(after, ps2::gs::g_state.clut, sizeof after);
            std::memcpy(ps2::gs::g_state.clut, clut_before, sizeof clut_before);
            for (u32 i = 0; i < 512; ++i)
                if (after[i] != poison[i]) {
                    ps2::gs::g_state.clut[i] = after[i];
                    changed = true;
                }
        }
        std::fprintf(out, "W %02X %016llX %d\n", r, static_cast<unsigned long long>(value), changed ? 1 : 0);
        return changed;
    }

    void setup_cpu() {
        using ps2::gs::write;
        // Not in the vector file: the draw state that the DUT does not need.
        write(0x1A, 1);                                // PRMODECONT: the attributes come from PRIM
        for (u32 c = 0; c < 2; ++c) {
            write(0x4C + c, 511u | 1ull << 16);        // FRAME: FBP 511, FBW 1, PSMCT32
            write(0x40 + c, 63ull << 16 | 31ull << 48);  // SCISSOR
            write(0x18 + c, 0);                        // XYOFFSET
            write(0x47 + c, 0);                        // TEST: no test
            write(0x4E + c, 1ull << 32);               // ZBUF: Z mask on
            write(0x42 + c, 0);                        // ALPHA
            write(0x4A + c, 0);                        // FBA
            write(0x14 + c, 0);                        // TEX1: nearest
        }
        write(0x22, 0);                                // SCANMSK
        write(0x45, 0);                                // DTHE
        write(0x3D, 0);                                // COLCLAMP
    }

    u64 make_tex0(u32 cld, u32 cbp) {
        const u32 psm = kPsms[rnd(0, sizeof kPsms / sizeof *kPsms - 1)];
        const u32 tbp = chance(50) ? rnd(0, 16383) : rnd(0, 511) * 32;
        const u32 tbw = chance(85) ? rnd(1, 20) : rnd(0, 63);
        u32 tw = rnd(0, 10), th = rnd(0, 10);
        if (chance(8)) tw = rnd(11, 15);
        if (chance(8)) th = rnd(11, 15);
        const u32 tcc = rnd(0, 1), tfx = rnd(0, 3);
        const u32 cpsm = chance(75) ? kClutFormats[rnd(0, 3)] : rnd(0, 15);
        const u32 csm = rnd(0, 1), csa = rnd(0, 31);
        return static_cast<u64>(tbp) | static_cast<u64>(tbw) << 14 | static_cast<u64>(psm) << 20 | static_cast<u64>(tw) << 26 | static_cast<u64>(th) << 30 |
               static_cast<u64>(tcc) << 34 | static_cast<u64>(tfx) << 35 | static_cast<u64>(cbp) << 37 | static_cast<u64>(cpsm) << 51 | static_cast<u64>(csm) << 55 |
               static_cast<u64>(csa) << 56 | static_cast<u64>(cld) << 61;
    }

    void tex_write(u32 ctx, bool use_tex2, u64 value) {
        const u32 cld = static_cast<u32>(value >> 61) & 7u;
        const u32 r = (use_tex2 ? 0x16u : 0x06u) + ctx;
        const bool changed = reg(r, value);
        if (use_tex2) {
            const u64 mask = 0xFFFFFFE0'03F00000ull;
            tex0[ctx] = (tex0[ctx] & ~mask) | (value & mask);
            ++tex2_n;
        } else {
            tex0[ctx] = value;
        }
        ++writes_tex;
        ++per_cld[cld];
        if (changed) {
            ++loads;
            ++per_cld_load[cld];
            const u32 psm = static_cast<u32>(tex0[ctx] >> 20) & 0x3Fu;
            if (psm == 0x13 || psm == 0x1B || psm == 0x14 || psm == 0x24 || psm == 0x2C) ++clut_psm;
        }
    }

    // Random float: sign, exponent in [elo, ehi], random mantissa.
    float rfloat(int elo, int ehi, u32 neg_percent) {
        const u32 e = static_cast<u32>(127 + static_cast<int>(rnd(0, static_cast<u32>(ehi - elo))) + elo);
        const u32 m = rng() & 0x7FFFFFu;
        const u32 s = chance(neg_percent) ? 1u : 0u;
        return bits_to_float(s << 31 | e << 23 | m);
    }

    // A bilinear sample with FST = 1 and the floats s and t of a sprite of W x 1 pixels. The CPU GS draws
    // only the pixel px (scissor), thus the texture read cannot see the frame pixels that the same sprite wrote.
    // The floats are the float steps of raster.cpp (sprite): s = a.s + (b.s - a.s) * tx, tx = (x - x0) / dx.
    void sample_fstf(u32 ctx, u32 r, u32 g, u32 b, u32 a) {
        using ps2::gs::write;
        const u64 t0 = tex0[ctx];
        const u32 tw = std::min<u32>(static_cast<u32>(t0 >> 26) & 15u, 10u), th = std::min<u32>(static_cast<u32>(t0 >> 30) & 15u, 10u);
        const u32 width = rnd(2, 6), px = rnd(0, width - 1);
        const auto uv14 = [&](u32 size) {
            u32 v = chance(50) ? rnd(0, 16383) : rnd(0, std::min<u32>(16383, size * 2));
            if (chance(5)) v = rnd(0, 1) ? 0 : 16383;
            return v;
        };
        const u32 u0 = uv14(16u << tw), v0 = uv14(16u << th), u1 = uv14(16u << tw), v1 = uv14(16u << th);
        const float as = static_cast<float>(u0), bs = static_cast<float>(u1), at = static_cast<float>(v0), bt = static_cast<float>(v1);
        const float x0 = 0.0f, dx = static_cast<float>(width) - x0, y0 = 0.0f, dy = 1.0f;
        const float tx = (static_cast<float>(px) - x0) / dx;
        const float ty = (static_cast<float>(0) - y0) / dy;
        const float sf = as + (bs - as) * tx, tf = at + (bt - at) * ty;
        const u64 rgba = static_cast<u64>(r) | static_cast<u64>(g) << 8 | static_cast<u64>(b) << 16 | static_cast<u64>(a) << 24;
        const u64 junk_st = static_cast<u64>(float_to_bits(rfloat(-4, 6, 50))) | static_cast<u64>(float_to_bits(rfloat(-4, 6, 50))) << 32;
        const u32 h = ps2::gs::read_pixel(0, kFbBp, 1, px, 0);   // the image word of the frame pixel
        write(0x40 + ctx, static_cast<u64>(px) | static_cast<u64>(px) << 16);   // SCISSOR: only the pixel (px, 0)
        const auto draw = [&]() {
            write(0x00, 6 | 1u << 4 | 1u << 8 | ctx << 9);   // PRIM: sprite, TME, FST, context
            write(0x01, rgba | 0x3F800000ull << 32);
            write(0x02, junk_st);
            write(0x03, static_cast<u64>(u0) | static_cast<u64>(v0) << 16);
            write(0x05, 0);                                    // XYZ2 vertex 0: (0, 0)
            write(0x01, rgba | 0x3F800000ull << 32);
            write(0x02, junk_st);
            write(0x03, static_cast<u64>(u1) | static_cast<u64>(v1) << 16);
            write(0x05, static_cast<u64>(width) * 16ull | 16ull << 16);   // XYZ2 vertex 1: (width, 1), draw
            return ps2::gs::read_pixel(0, kFbBp, 1, px, 0);
        };
        u32 got = draw();
        ps2::gs::write_pixel(0, kFbBp, 1, px, 0, h);
        bool removed = false;
        if (got == h) {
            ps2::gs::write_pixel(0, kFbBp, 1, px, 0, ~h);
            got = draw();
            ps2::gs::write_pixel(0, kFbBp, 1, px, 0, h);
            ++retried;
            if (got == ~h) {
                ++ambiguous;
                removed = true;
            }
        }
        write(0x40 + ctx, 63ull << 16 | 31ull << 48);          // SCISSOR as in setup_cpu
        if (removed) return;
        std::fprintf(out, "S %u 2 %08X %08X %u %u %u %u %08X\n", ctx, float_to_bits(sf), float_to_bits(tf), r, g, b, a, got);
        ++lin_n;
        ++fstf_n;
        ++lin_psm[(t0 >> 20) & 63];
        ++count;
        ++ctx_n[ctx];
        ++fst_n[1];
        ++per_psm[(t0 >> 20) & 63];
        ++per_tfx[(t0 >> 35) & 3];
        ++per_tcc[(t0 >> 34) & 1];
        ++per_cpsm[(t0 >> 51) & 15];
        ++wms_n[ps2::gs::g_state.ctx[ctx].clamp & 3];
        ++wmt_n[(ps2::gs::g_state.ctx[ctx].clamp >> 2) & 3];
        if ((ps2::gs::g_state.texa >> 15) & 1) ++aem_n;
    }

    void sample(u32 ctx) {
        using ps2::gs::write;
        const u64 t0 = tex0[ctx];
        const u32 tw = std::min<u32>(static_cast<u32>(t0 >> 26) & 15u, 10u), th = std::min<u32>(static_cast<u32>(t0 >> 30) & 15u, 10u);
        // CLAMP and TEXA writes
        if (chance(60)) {
            u32 wms = rnd(0, 3), wmt = rnd(0, 3);
            u32 minu = rnd(0, 1023), maxu = rnd(0, 1023), minv = rnd(0, 1023), maxv = rnd(0, 1023);
            if (chance(50)) {
                minu &= (1u << rnd(0, 10)) - 1;
                minv &= (1u << rnd(0, 10)) - 1;
            }
            if (wms == 2 && minu > maxu) std::swap(minu, maxu);
            if (wmt == 2 && minv > maxv) std::swap(minv, maxv);
            reg(0x08 + ctx, static_cast<u64>(wms) | static_cast<u64>(wmt) << 2 | static_cast<u64>(minu) << 4 | static_cast<u64>(maxu) << 14 | static_cast<u64>(minv) << 24 |
                                static_cast<u64>(maxv) << 34 | rnd64() << 44);
        }
        if (chance(35)) reg(0x3B, static_cast<u64>(edge8()) | static_cast<u64>(rnd(0, 1)) << 15 | static_cast<u64>(edge8()) << 32 | (rnd64() & 0xFFFFFF0000007F00ull));
        const u64 clamp = ps2::gs::g_state.ctx[ctx].clamp;
        const u64 texa = ps2::gs::g_state.texa;

        const u32 r = edge8(), g = edge8(), b = edge8(), a = edge8();
        const bool fst = chance(50);
        if (lin_pct > 0 && fst && ((tex1[ctx] >> 5) & 1) != 0 && chance(40)) {
            sample_fstf(ctx, r, g, b, a);
            return;
        }
        u32 ua, ub;   // the UV register or float bits
        u64 uv = 0, st = 0, q_bits = 0x3F800000ull;
        if (fst) {
            const u32 sz_u = 16u << tw, sz_v = 16u << th;
            u32 u = chance(50) ? rnd(0, 16383) : rnd(0, std::min<u32>(16383, sz_u * 2));
            u32 v = chance(50) ? rnd(0, 16383) : rnd(0, std::min<u32>(16383, sz_v * 2));
            if (chance(5)) u = rnd(0, 1) ? 0 : 16383;
            if (chance(5)) v = rnd(0, 1) ? 0 : 16383;
            uv = u | static_cast<u64>(v) << 16;
            ua = u;
            ub = v;
        } else {
            float sv, tv, qv;
            if (chance(50)) {
                qv = chance(30) ? 1.0f : rfloat(-2, 2, 10);
                sv = rfloat(-8, 4, 25);
                tv = rfloat(-8, 4, 25);
                if (chance(5)) sv = 0.0f;
                if (chance(5)) tv = 0.0f;
            } else {
                // a coordinate in [-0.5, 1.5] times Q: the texture range
                qv = chance(20) ? 1.0f : 0.5f + static_cast<float>(rnd(0, 7000)) / 2000.0f;
                sv = (static_cast<float>(rnd(0, 20000)) / 10000.0f - 0.5f) * qv;
                tv = (static_cast<float>(rnd(0, 20000)) / 10000.0f - 0.5f) * qv;
            }
            if (chance(4)) {
                qv = chance(50) ? 0.0f : -0.0f;
                ++q_zero;
            }
            const float qd = qv != 0.0f ? qv : 1.0f;
            const float sq = sv / qd, tq = tv / qd;
            ua = float_to_bits(sq);
            ub = float_to_bits(tq);
            st = static_cast<u64>(float_to_bits(sv)) | static_cast<u64>(float_to_bits(tv)) << 32;
            q_bits = float_to_bits(qv);
            if (sq < 0.0f || tq < 0.0f) ++neg_coord;
        }
        // the CPU GS uses S and T of vertex 0 and Q of vertex 1. The other values are junk.
        const u64 junk_st = static_cast<u64>(float_to_bits(rfloat(-4, 6, 50))) | static_cast<u64>(float_to_bits(rfloat(-4, 6, 50))) << 32;
        const u64 junk_q = float_to_bits(rfloat(-3, 3, 50));
        const u64 junk_uv = rnd(0, 16383) | static_cast<u64>(rnd(0, 16383)) << 16;
        const u64 rgba = static_cast<u64>(r) | static_cast<u64>(g) << 8 | static_cast<u64>(b) << 16 | static_cast<u64>(a) << 24;

        const u32 h = mem_word(kFbWord, cur_seed);
        const auto draw = [&]() {
            write(0x00, 6 | 1u << 4 | (fst ? 1u << 8 : 0u) | ctx << 9);   // PRIM: sprite, TME, FST, context
            write(0x01, rgba | junk_q << 32);
            write(0x02, fst ? junk_st : st);
            write(0x03, fst ? uv : junk_uv);
            write(0x05, 0);                                                  // XYZ2 vertex 0: (0, 0)
            write(0x01, rgba | (fst ? 0x3F800000ull : q_bits) << 32);
            write(0x02, junk_st);
            write(0x03, junk_uv);
            write(0x05, 16ull | 16ull << 16);                                // XYZ2 vertex 1: (1, 1), draw
            return ps2::gs::read_pixel(0, kFbBp, 1, 0, 0);
        };
        u32 got = draw();
        ps2::gs::write_pixel(0, kFbBp, 1, 0, 0, h);
        if (got == h) {
            // The result can be equal to the image word. Draw again with another word in the frame.
            ps2::gs::write_pixel(0, kFbBp, 1, 0, 0, ~h);
            got = draw();
            ps2::gs::write_pixel(0, kFbBp, 1, 0, 0, h);
            ++retried;
            if (got == ~h) {
                ++ambiguous;
                return;
            }
        }
        std::fprintf(out, "S %u %d %08X %08X %u %u %u %u %08X\n", ctx, fst ? 1 : 0, ua, ub, r, g, b, a, got);
        if ((tex1[ctx] >> 5) & 1) {
            ++lin_n;
            ++lin_psm[(t0 >> 20) & 63];
        }
        ++count;
        ++ctx_n[ctx];
        ++fst_n[fst ? 1 : 0];
        ++per_psm[(t0 >> 20) & 63];
        ++per_tfx[(t0 >> 35) & 3];
        ++per_tcc[(t0 >> 34) & 1];
        ++per_cpsm[(t0 >> 51) & 15];
        ++wms_n[clamp & 3];
        ++wmt_n[(clamp >> 2) & 3];
        if ((texa >> 15) & 1) ++aem_n;
        if (((t0 >> 26) & 15) > 10 || ((t0 >> 30) & 15) > 10) ++tw_big;
        (void)th;
        (void)tw;
    }

    void scenario() {
        cur_seed = static_cast<u32>(rnd64());
        fill_memory(cur_seed);
        ++mode_n[cur_seed >> 30];
        std::fprintf(out, "M %08X\n", cur_seed);
        u32 pool[4];
        for (u32 &p : pool) p = chance(25) ? rnd(0, 7) * 0x7FF : rnd(0, 0x3FFF);
        const u32 steps = rnd(3, 8);
        for (u32 s = 0; s < steps; ++s) {
            if (lin_pct > 0) {
                for (u32 c = 0; c < 2; ++c) {
                    if (chance(35)) {
                        const u32 mmag = chance(lin_pct) ? 1u : 0u;
                        reg(0x14 + c, (rnd64() & ~(1ull << 5)) | static_cast<u64>(mmag) << 5);   // MMIN and the other fields are random
                        ++tex1_n;
                    }
                }
            }
            if (chance(40)) {
                const u32 cbw = rnd(0, 63), cou = rnd(0, 63), cov = rnd(0, 1023);
                reg(0x1C, static_cast<u64>(cbw) | static_cast<u64>(cou) << 6 | static_cast<u64>(cov) << 12 | (rnd64() & ~0x3FFFFFull));
                ++texclut_n;
            }
            const u32 ctx = rnd(0, 1);
            u32 cld = rnd(0, 99);
            cld = cld < 8 ? 0 : cld < 35 ? 1 : cld < 45 ? 2 : cld < 55 ? 3 : cld < 75 ? 4 : cld < 95 ? 5 : 6 + (cld & 1u);
            const u32 cbp = chance(85) ? pool[rnd(0, 3)] : rnd(0, 0x3FFF);
            const u64 t = make_tex0(cld, cbp);
            tex_write(ctx, chance(30), t);
            if (chance(30)) {
                // draw with another CPSM and no new load
                u64 t2 = (t & ~(0xFull << 51) & ~(7ull << 61)) | static_cast<u64>(chance(75) ? kClutFormats[rnd(0, 3)] : rnd(0, 15)) << 51;
                tex_write(ctx, false, t2);
            }
            const u32 n = rnd(2, 10);
            for (u32 k = 0; k < n; ++k) sample(chance(70) ? ctx : 1 - ctx);
        }
    }
};

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: texture_vectors OUT [SAMPLES] [SEED]\n");
        return 2;
    }
    const u32 want = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 32000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    const u32 lin_pct = argc > 4 ? static_cast<u32>(std::strtoul(argv[4], nullptr, 10)) : 0;
    setenv("PS2_GS", "cpu", 1);
    ps2::gs::init();
    ps2::gs::render_reset();
    Gen g;
    g.rng.seed(seed);
    g.lin_pct = lin_pct;
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "texture_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    std::fprintf(g.out, "# texture_vectors seed %u: textured 1x1 sprites of the CPU GS of ps2-native-recomp (nearest, no blend, no fog, no alpha test)\n", seed);
    std::fprintf(g.out, "# M seed | W reg value load | S ctx fst A B r g b a exp : see texture_vectors.cpp\n");
    g.setup_cpu();
    u32 scenarios = 0;
    while (g.count < want) {
        g.scenario();
        ++scenarios;
    }
    std::fclose(g.out);
    const auto ull = [](u64 v) { return static_cast<unsigned long long>(v); };
    std::printf("texture_vectors: %llu samples, %u scenarios, %llu TEX0/TEX2 writes (%llu TEX2, %llu CLUT loads), %llu TEXCLUT writes, %llu draws without a result (removed), %llu draws again\n", ull(g.count), scenarios,
                ull(g.writes_tex), ull(g.tex2_n), ull(g.loads), ull(g.texclut_n), ull(g.ambiguous), ull(g.retried));
    std::printf("  memory image types (raw, sparse, dense, raw): %llu %llu %llu %llu\n", ull(g.mode_n[0]), ull(g.mode_n[1]), ull(g.mode_n[2]), ull(g.mode_n[3]));
    std::printf("  psm:");
    for (u32 p = 0; p < 64; ++p)
        if (g.per_psm[p]) std::printf(" %02X=%llu", p, ull(g.per_psm[p]));
    std::printf("\n  fst/stq: %llu/%llu, ctx 0/1: %llu/%llu, tfx: %llu %llu %llu %llu, tcc: %llu %llu\n", ull(g.fst_n[1]), ull(g.fst_n[0]), ull(g.ctx_n[0]), ull(g.ctx_n[1]),
                ull(g.per_tfx[0]), ull(g.per_tfx[1]), ull(g.per_tfx[2]), ull(g.per_tfx[3]), ull(g.per_tcc[0]), ull(g.per_tcc[1]));
    std::printf("  wms: %llu %llu %llu %llu, wmt: %llu %llu %llu %llu\n", ull(g.wms_n[0]), ull(g.wms_n[1]), ull(g.wms_n[2]), ull(g.wms_n[3]), ull(g.wmt_n[0]), ull(g.wmt_n[1]),
                ull(g.wmt_n[2]), ull(g.wmt_n[3]));
    std::printf("  cpsm:");
    for (u32 p = 0; p < 16; ++p) std::printf(" %X=%llu", p, ull(g.per_cpsm[p]));
    std::printf("\n  writes (all/with load) by CLD:");
    for (u32 p = 0; p < 8; ++p) std::printf(" %u:%llu/%llu", p, ull(g.per_cld[p]), ull(g.per_cld_load[p]));
    std::printf("\n  loads with an 8-bit or 4-bit format: %llu, AEM 1: %llu, Q = 0: %llu, TW or TH above 10: %llu, negative STQ quotient: %llu\n", ull(g.clut_psm), ull(g.aem_n),
                ull(g.q_zero), ull(g.tw_big), ull(g.neg_coord));
    if (lin_pct > 0) {
        std::printf("  bilinear filter (LINEAR %u): %llu samples (%llu with the floats s and t), %llu TEX1 writes, bilinear samples by psm:", lin_pct, ull(g.lin_n), ull(g.fstf_n), ull(g.tex1_n));
        for (u32 p = 0; p < 64; ++p)
            if (g.lin_psm[p]) std::printf(" %02X=%llu", p, ull(g.lin_psm[p]));
        std::printf("\n");
    }
    if (g.ambiguous > 5) {
        std::fprintf(stderr, "texture_vectors: too many ambiguous draws\n");
        return 1;
    }
    return 0;
}
