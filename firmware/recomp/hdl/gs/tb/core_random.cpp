// ----------------------------------------------------------------------------------
//  Title      : Random GS dump with alpha blend and its reference picture (PLAN M5f)
//  File       : core_random.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: core_random OUT.dump OUT.ppm SEED PSM NPRIM [FEATURES [OUT.mem [OUT.ovl]]]
//               The homebrew dumps use ALPHA with an alpha of 0x80. Then the result does not depend on
//               the destination pixel, and a wrong destination read is not seen. This tool makes a
//               dump that depends on the destination. It draws noise sprites without blend first.
//               Then it draws NPRIM random SPRITE and TRIANGLE primitives with random ALPHA (A, B, C, D, FIX),
//               PABE, COLCLAMP, FBA, FBMSK, alpha test (all AFAIL modes) and different colours at the
//               vertices. FRAME has the format PSM (0x00, 0x01, 0x02 or 0x0A), 640 x 448 pixels.
//               The tool sends the same GIF data to the CPU GS of the runtime, makes the live picture
//               (OUT.ppm, as ps2gsreplay does) and writes the dump (OUT.dump, one VSYNC record at frame 1).
//               Then core_stimulus and gs_core_tb give the picture of gs_core. The two pictures must be equal.
//               XYOFFSET_1 is random (0 to 2000 pixels), the vertices add it.
//               The tool keeps all triangles at a box of 100 pixels or less (the integer rule of gs_tri is exact).
//               FEATURES is a bit mask (default 0, then the dump is the same as before the bits existed):
//                 bit 0 (1)  Z test and Z write: ZBUF_1 with a random Z format (PSMZ32, PSMZ24, PSMZ16, PSMZ16S) and
//                            ZMSK, TEST with ZTE and a random ZTST, vertex Z values from a palette with edge values
//                            (0, 1, 0xFFFF, 0xFFFFFF, 0xFFFFFFFF), noise sprites that fill the Z buffer
//                 bit 1 (2)  Gouraud triangles (IIP = 1, different colours, different Z values if bit 0 is set)
//                 bit 2 (4)  points, lines and line strips (IIP random). With PS2_GS_TRI_FIXED in the environment 2 lines
//                            in 3 have different Z values at the vertices, without it the Z values of a line are equal
//                 bit 3 (8)  DATE and DATM in TEST
//                 bit 4 (16) IMAGE uploads and textured sprites and triangles (the TEX0 formats PSMCT32, CT24,
//                            CT16, CT16S, PSMT8 and PSMT4 with a CLUT load, TFX 0 to 3, TCC, TEXA, CLAMP with
//                            all four wrap modes, FST and STQ with random Q). The tool uploads each texture
//                            with TRXDIR 0 (random rectangles, also a second upload into the same texture) and
//                            the CLUT as an image of the CLUT format (CSM1 and CSM2 with TEXCLUT, random CLD).
//                            Some textures are the frame buffer itself (TBP 0): the texture reads the pixels that
//                            earlier primitives wrote. The tool keeps sprites and triangle boxes at 60 pixels or less.
//                            TEX1_1 is written with each new texture and again before about one textured
//                            primitive in three. About half of the values have MMAG = 1 (bilinear filter, also
//                            for the FST and STQ primitives). The other TEX1 bits (LCM, MXL, MMIN, MTBA, L, K) are
//                            random: the CPU GS does not read them. The TEX1 values come from a second random
//                            sequence, thus the other values of the dump are the same as without TEX1.
//                 bit 5 (32) with bit 4: the textured primitives use the context 1 or the context 2 (PRIM bit 9, random).
//                            The registers FRAME, SCISSOR, XYOFFSET, TEST, ALPHA, ZBUF and FBA go to both contexts with
//                            the same value. TEX0, CLAMP and TEX1 of each context are own values (own texture, own filter).
//                 bit 8 (256) directed cases of the tile stage of gs_core (gs_tile, PLAN_PERFORMANCE S4 part 2), after
//                            the random primitives: 160 sprites without texture. Each one has random values of FRAME
//                            (format of the run, FBMSK, seldom FBW 5), ZBUF, TEST, ALPHA, COLCLAMP,
//                            PABE, FBA and SCANMSK.
//                 bit 9 (512) cases for the attribute path of a triangle (gs_tri_dda, PLAN_PERFORMANCE S5), after the
//                            random primitives: 110 triangles with small, medium and large boxes (also the full
//                            screen and vertices outside of the scissor area), narrow triangles, Gouraud colours,
//                            random Z values of 32 bits, and with bit 4 a texture (FST and STQ, a Q with a large
//                            ratio, a negative Q, a Q of 0 and a denormal Q, coordinates of many texture sizes).
//                 bit 10 (1024) clock measurement: 300 triangles with a bilinear texture of 64 x 64 texels (PSMCT32,
//                            outside of the frame and of the Z buffer, STQ), Gouraud colour, blend and a Z test.
//                            Each triangle has about 720 pixels. Use it with NPRIM = 0.
//                 bit 11 (2048) the same as bit 10, but each triangle has about 90 pixels. The two clock counts give
//                            the clocks for each triangle and for each pixel.
//                 bit 12 (4096) cases for the tile stage of the textured triangle (gs_ttile, PLAN_PERFORMANCE S5), after
//                            the random primitives: 100 triangles with a texture (the formats of bit 4), 7 of 8 with the
//                            bilinear filter. Each one has random values of ZBUF (most with 32-bit words), TEST, ALPHA,
//                            FRAME (FBMSK), COLCLAMP, PABE, FBA, SCANMSK and sometimes a small scissor area. One
//                            triangle in 8 is large. The vertex values are the values of bit 9. Then 24 textured
//                            triangles with an empty box (outside of a small scissor area, or between two pixel
//                            centres), each one followed by a triangle with pixels (PLAN_PERFORMANCE K, KNOWLEDGE K146).
//                 bit 14 (16384) with bit 12: one triangle in 2 of the cases of bit 12 has no texture (the tile path
//                            of a TRIANGLE without texture, generic TT_NOTEX of gs_core).
//                 bit 13 (8192) cases for the SPRITE with integer planes (PLAN_PERFORMANCE S6), after the random
//                            primitives: 36 sprites with the bilinear filter that read the frame as the texture (most
//                            with UV = XY, the diagonal order of gs_tri_cov) and 30 triangles and sprites (one in 3)
//                            with the nearest filter that read their own frame word (own word rule, also PSMCT16 and
//                            PSMCT16S). Some cases break one condition of a rule.
//                 bit 15 (32768) clock measurement with the primitive groups of the game dump (10.8.10). SEED selects
//                            the group: 0 uploads only, 1 group A, 2 group B, 3 group C1, 4 group D, 5 sprite
//                            without a rule, 6 group C2. Use it with NPRIM = 0.
//                 bit 16 (65536) cases for the copy mode of gs_tile (generic TCOPY of gs_core, KNOWLEDGE K256), after the
//                            random primitives: 70 sprites that copy texels one to one, from the frame or from a
//                            second buffer (each format without CLUT, also the Z formats). Each one has random values
//                            of the texel shift, the filter, TFX, FBMSK, TEST, ALPHA, TEXA, TCC and FBA. Some cases
//                            break one condition of the copy mode (shift, scale, filter, colour, Z write).
//                 bit 17 (131072) cases for the early Z test of gs_ttile (generic TT_ZPRE of gs_core, KNOWLEDGE
//                            K263), after the random primitives: a Z field of large triangles (ZTST ALWAYS), then
//                            triangle strips of one context (tile chains) with ZTST GEQUAL or GREATER, ZMSK 0 or 1,
//                            PSMZ32 or PSMZ24. The vertex Z of a strip is below, above or across the Z field.
//                 bit 6 (64) directed cases of the overlap rule of gs_core (PLAN M9a), after the random primitives:
//                            textured sprites (and one triangle) that read the Z buffer or the frame buffer near their
//                            own pixels. The cases are: texture in the Z buffer with ZMSK 0, ZMSK 1 and ZTE 0, V range
//                            next to the Z rectangle and next to the frame rectangle (above and below, nearest and
//                            bilinear filter), U range next to the frame rectangle, FBMSK that blocks all used bits
//                            and all but one bit (16-bit formats: also all but the alpha bit), V and U from the larger
//                            to the smaller value, REPEAT with a wrap,
//                            REGION_CLAMP and REGION_REPEAT with rows above 2^TH, a texture range across the end of
//                            the 4 MiB, a scissor rectangle wider than FBW, a texture wider than TBW, a STQ sprite and
//                            a FST triangle. IMAGE uploads put noise under the cases. If the core does not wait for the
//                            writes where it must, the picture or the memory is different from the CPU GS.
//                 bit 7 (128) directed cases of the word scoreboard of gs_core (PLAN M9d), after the cases of bit 6:
//                            textured sprites and triangles that read texels which earlier pixels of the same primitive
//                            write (a chain of dependencies). The cases are: a shift of dx pixels (0, 1, 2, 5, 17, 31,
//                            32, 33, 40) in the frame format, narrow sprites that read the row above (distance = width),
//                            the bilinear filter at half texels, ALPHA with the destination (read-modify-write of the
//                            frame word), a random FBMSK, the Z buffer as texture with Z write (flat Z, Gouraud Z with
//                            ZTST GEQUAL), FST triangles, a CT32 frame with FBMSK 0x00FFFFFF and a PSMT8H texture of the
//                            same words (the alpha byte, with a CLUT), PSMT4HL and PSMT4HH textures with a FBMSK that
//                            writes one nibble of the alpha byte, and a long sprite with many pixels in the pipeline.
//               OUT.mem (optional) is the GS memory of the CPU GS after the last primitive: all words that are not zero,
//               one line "<word address, 5 hex digits> <data, 8 hex digits>" (the format of gs_core_tb MEMOUT).
//               Then the Z buffer is compared too: cmp OUT.mem MEMOUT.
//               OUT.ovl (optional) gets one number: the textured primitives of the dump for which the overlap rule of
//               gs_core must be true (a model of the rule, see ovl_model). gs_core_tb compares it with the counter of the
//               core (generic OVL_PRIMS). Then a rule that is too wide (slow) or too narrow is found.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/dump.hpp"
#include "gs/gif.hpp"
#include "gs/gs.hpp"
#include "hw.hpp"
#include "ps2/os.hpp"
#include "ps2/system.hpp"

#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <algorithm>
#include <cstring>
#include <vector>

namespace {

std::uint64_t rng_state = 1;
std::uint32_t rnd() {
    rng_state ^= rng_state << 13;
    rng_state ^= rng_state >> 7;
    rng_state ^= rng_state << 17;
    return static_cast<std::uint32_t>(rng_state >> 16);
}
std::uint32_t rnd(std::uint32_t n) { return rnd() % n; }

// Second random sequence for TEX1 (the choice of the filter does not change the values of the main sequence)
std::uint64_t rng2_state = 1;
std::uint32_t rnd2() {
    rng2_state ^= rng2_state << 13;
    rng2_state ^= rng2_state >> 7;
    rng2_state ^= rng2_state << 17;
    return static_cast<std::uint32_t>(rng2_state >> 16);
}

std::FILE *out = nullptr;
std::vector<std::uint64_t> pending;  // pairs: value, register

void record(std::uint8_t type, std::uint8_t arg, const void *p, std::uint32_t len) {
    const std::uint8_t h[8] = {type, arg, 0, 0, static_cast<std::uint8_t>(len), static_cast<std::uint8_t>(len >> 8),
                               static_cast<std::uint8_t>(len >> 16), static_cast<std::uint8_t>(len >> 24)};
    std::fwrite(h, 1, 8, out);
    if (len) std::fwrite(p, 1, len, out);
}

// One GIF packet in PACKED mode with A+D
void flush() {
    if (pending.empty()) return;
    const std::uint64_t n = pending.size() / 2;
    std::vector<std::uint64_t> q;
    q.push_back(n | (1ull << 15) | (0ull << 58) | (1ull << 60));
    q.push_back(0xE);
    for (std::size_t i = 0; i < pending.size(); i += 2) {
        q.push_back(pending[i]);
        q.push_back(pending[i + 1]);
    }
    record(1, 3, q.data(), static_cast<std::uint32_t>(q.size() * 8));
    ps2::gif::render(3, reinterpret_cast<const std::uint8_t *>(q.data()), static_cast<std::uint32_t>(q.size() / 2));
    pending.clear();
}

bool g_mirror = false;   // FEATURES bit 5: the registers of the drawing environment go to both contexts
std::uint64_t g_reg[256] = {};   // the last value of each register (model of the overlap rule)
void wr(std::uint8_t reg, std::uint64_t v) {
    pending.push_back(v);
    pending.push_back(reg);
    g_reg[reg] = v;
    if (g_mirror) {
        switch (reg) {   // FRAME, SCISSOR, XYOFFSET, TEST, ALPHA, ZBUF, FBA: the register of context 2 is the next address
        case 0x4C: case 0x40: case 0x18: case 0x47: case 0x42: case 0x4E: case 0x4A:
            pending.push_back(v);
            pending.push_back(static_cast<std::uint64_t>(reg + 1));
            g_reg[reg + 1] = v;
            break;
        default: break;
        }
    }
    if (pending.size() >= 2 * 100) flush();
}

std::uint32_t g_ofx = 0, g_ofy = 0;
std::uint64_t g_uvh[2] = {0, 0};   // UV of the last two vertices (model of the overlap rule)
// the last three vertices (model of the own word rule): XYZ2 value and UV value
std::uint64_t g_xy3[3] = {0, 0, 0}, g_uv3[3] = {0, 0, 0};
bool g_own_rule = false;   // PS2_GS_SPR_FIXED is set: the model has the own word rule (gs_core with SPR_FIXED)
void vert_hist() {
    g_xy3[0] = g_xy3[1]; g_xy3[1] = g_xy3[2]; g_xy3[2] = g_reg[0x05];
    g_uv3[0] = g_uv3[1]; g_uv3[1] = g_uv3[2]; g_uv3[2] = g_reg[0x03];
}
// XYZ2 write: position in 1/16 pixel plus the offset of the context
void xyz(std::uint32_t x16, std::uint32_t y16) {
    wr(0x05, static_cast<std::uint64_t>(x16 + g_ofx) | (static_cast<std::uint64_t>(y16 + g_ofy) << 16));
    g_uvh[0] = g_uvh[1];
    g_uvh[1] = g_reg[0x03];
    vert_hist();
}

// XYZ2 write with Z
void xyzz(std::uint32_t x16, std::uint32_t y16, std::uint32_t z) {
    wr(0x05, static_cast<std::uint64_t>(x16 + g_ofx) | (static_cast<std::uint64_t>(y16 + g_ofy) << 16) | (static_cast<std::uint64_t>(z) << 32));
    g_uvh[0] = g_uvh[1];
    g_uvh[1] = g_reg[0x03];
    vert_hist();
}

// ---- Model of the overlap rule of gs_core (PLAN M9a, the header of gs_core.vhd) -------------------------------
// The rule compares the pages (8 KiB, modulo 4 MiB) that the texel reads can use with the pages of the scissor
// rectangle in the frame buffer (if the primitive can change a frame bit) and in the Z buffer (if ZTE = 1 and ZMSK = 0).
struct OvlGeo { int pwl, phl; bool half; };
OvlGeo ovl_geo(unsigned psm) {
    switch (psm) {
    case 0x02: case 0x0A: case 0x32: case 0x3A: return {6, 6, false};
    case 0x13: return {7, 6, true};
    case 0x14: return {7, 7, true};
    default: return {6, 5, false};
    }
}
int ovl_per_row(unsigned bw, bool half) {
    const int r = static_cast<int>(half ? bw >> 1 : bw);
    return r ? r : 1;
}
// range of the texel coordinate after the wrap (rule of gs_tex), known: the coordinate is in lo to hi
void ovl_wrap(bool known, int lo, int hi, int mode, int lg, int mn, int mx, int &rlo, int &rhi) {
    const int sm = (1 << lg) - 1;
    const auto cl = [](int v, int a, int b) { return v < a ? a : v > b ? b : v; };
    switch (mode) {
    case 0: if (known && lo >= 0 && hi <= sm) { rlo = lo; rhi = hi; } else { rlo = 0; rhi = sm; } break;
    case 1: if (known) { rlo = cl(lo, 0, sm); rhi = cl(hi, 0, sm); } else { rlo = 0; rhi = sm; } break;
    case 2:
        if (mn > mx) { rlo = mx; rhi = mn; }
        else if (known) { rlo = cl(lo, mn, mx); rhi = cl(hi, mn, mx); }
        else { rlo = mn; rhi = mx; }
        break;
    default: rlo = mx; rhi = mn | mx; break;
    }
}
int ovl_np(int lo, int hi, int extra) {
    const int n = hi - lo + 1 + extra;
    return n <= 0 ? 0 : n >= 512 ? 512 : n;
}
bool ovl_hit(int a, int na, int b, int nb) {
    if (na == 0 || nb == 0) return false;
    if (na == 512 || nb == 512) return true;
    return ((b - a) & 511) < na || ((a - b) & 511) < nb;
}
bool ovl_fb_wr(std::uint64_t frame) {
    const std::uint32_t m = static_cast<std::uint32_t>(frame >> 32);
    switch ((frame >> 24) & 0x3F) {
    case 0x00: case 0x30: return m != 0xFFFFFFFFu;
    case 0x01: case 0x31: return (m & 0xFFFFFFu) != 0xFFFFFFu;
    case 0x02: case 0x0A: return (m & 0x80F8F8F8u) != 0x80F8F8F8u;
    case 0x32: case 0x3A: return (m & 0xFFFFu) != 0xFFFFu;
    default: return true;
    }
}
// prim: the PRIM value of the textured primitive, after the last vertex (the UV values are in g_uvh)
bool ovl_model(unsigned prim) {
    const unsigned ctx = (prim >> 9) & 1u;
    const bool sprite = (prim & 7u) == 6, fst = ((prim >> 8) & 1u) != 0;
    const std::uint64_t tex0 = g_reg[0x06 + ctx], clamp = g_reg[0x08 + ctx], tex1 = g_reg[0x14 + ctx];
    const std::uint64_t frame = g_reg[0x4C + ctx], zbuf = g_reg[0x4E + ctx], test = g_reg[0x47 + ctx], scis = g_reg[0x40 + ctx];
    const int b = ((tex1 >> 5) & 1u) ? 1 : 0;
    const bool known = sprite && fst;
    const int u0 = static_cast<int>(g_uvh[0] & 0x3FFF), v0 = static_cast<int>((g_uvh[0] >> 16) & 0x3FFF);
    const int u1 = static_cast<int>(g_uvh[1] & 0x3FFF), v1 = static_cast<int>((g_uvh[1] >> 16) & 0x3FFF);
    const int tw = std::min(static_cast<int>((tex0 >> 26) & 15u), 10), th = std::min(static_cast<int>((tex0 >> 30) & 15u), 10);
    int xlo, xhi, ylo, yhi;
    ovl_wrap(known, (std::min(u0, u1) >> 4) - b, (std::max(u0, u1) >> 4) + b, static_cast<int>(clamp & 3u), tw,
             static_cast<int>((clamp >> 4) & 0x3FF), static_cast<int>((clamp >> 14) & 0x3FF), xlo, xhi);
    ovl_wrap(known, (std::min(v0, v1) >> 4) - b, (std::max(v0, v1) >> 4) + b, static_cast<int>((clamp >> 2) & 3u), th,
             static_cast<int>((clamp >> 24) & 0x3FF), static_cast<int>((clamp >> 34) & 0x3FF), ylo, yhi);
    const OvlGeo tg = ovl_geo(static_cast<unsigned>((tex0 >> 20) & 0x3F));
    const int tpr = ovl_per_row(static_cast<unsigned>((tex0 >> 14) & 0x3F), tg.half);
    const int tlo = (ylo >> tg.phl) * tpr + (xlo >> tg.pwl), thi = (yhi >> tg.phl) * tpr + (xhi >> tg.pwl);
    const int ta = static_cast<int>(((tex0 & 0x3FFF) >> 5) + tlo) & 511, tn = ovl_np(tlo, thi, (tex0 & 31u) ? 1 : 0);
    const int sx0 = static_cast<int>(scis & 0x7FF), sx1 = static_cast<int>((scis >> 16) & 0x7FF);
    const int sy0 = static_cast<int>((scis >> 32) & 0x7FF), sy1 = static_cast<int>((scis >> 48) & 0x7FF);
    const unsigned fbw = static_cast<unsigned>((frame >> 16) & 0x3F);
    const auto rect = [&](unsigned psm, int base, int &a, int &n) {
        const OvlGeo g = ovl_geo(psm);
        const int pr = ovl_per_row(fbw, g.half);
        const int lo = (sy0 >> g.phl) * pr + (sx0 >> g.pwl), hi = (sy1 >> g.phl) * pr + (sx1 >> g.pwl);
        a = (base + lo) & 511;
        n = ovl_np(lo, hi, 0);
    };
    int fa, fn, za, zn;
    rect(static_cast<unsigned>((frame >> 24) & 0x3F), static_cast<int>(frame & 0x1FF), fa, fn);
    rect(0x30u | static_cast<unsigned>((zbuf >> 24) & 0xF), static_cast<int>(zbuf & 0x1FF), za, zn);
    const bool fwr = ovl_fb_wr(frame), zwr = ((test >> 16) & 1u) && !((zbuf >> 32) & 1u);
    // Own word rule of gs_core (SPR_FIXED): the texel of each pixel of a TRIANGLE or a SPRITE is the frame word of the pixel
    if (g_own_rule && (prim & 7u) >= 3 && (prim & 7u) <= 6 && fst && b == 0 && !zwr) {
        const std::uint64_t xyo = g_reg[0x18 + ctx];
        const int ofx = static_cast<int>(xyo & 0xFFFF), ofy = static_cast<int>((xyo >> 32) & 0xFFFF);
        const unsigned tpsm = static_cast<unsigned>((tex0 >> 20) & 0x3F), fpsm = static_cast<unsigned>((frame >> 24) & 0x3F);
        bool own = (clamp & 2u) == 0 && (clamp & 8u) == 0 && ((tex0 >> 26) & 15u) <= 10 && ((tex0 >> 30) & 15u) <= 10;
        own = own && (tex0 & 0x3FFF) == ((frame & 0x1FF) << 5) && ((tex0 >> 14) & 0x3F) == fbw;
        own = own && (((tpsm == 0x00 || tpsm == 0x01 || tpsm == 0x1B || tpsm == 0x24 || tpsm == 0x2C) && (fpsm == 0x00 || fpsm == 0x01)) ||
                      ((tpsm == 0x02 || tpsm == 0x0A) && fpsm == tpsm));
        int cu = 0, cv = 0;
        for (int i = sprite ? 1 : 0, i0 = i; i < 3 && own; ++i) {
            const int X = static_cast<int>(g_xy3[i] & 0xFFFF) - ofx, Y = static_cast<int>((g_xy3[i] >> 16) & 0xFFFF) - ofy;
            const int U = static_cast<int>(g_uv3[i] & 0x3FFF), V = static_cast<int>((g_uv3[i] >> 16) & 0x3FFF);
            if (i == i0) { cu = U - X; cv = V - Y; }
            own = own && U - X == cu && V - Y == cv && cu >= 0 && cu < 16 && cv >= 0 && cv < 16;
            own = own && X >= 0 && X <= (16 << tw) && Y >= 0 && Y <= (16 << th);
        }
        if (own) return false;
    }
    return (fwr && ovl_hit(ta, tn, fa, fn)) || (zwr && ovl_hit(ta, tn, za, zn));
}
int g_ovl_prims = 0;
void ovl_count(unsigned prim) {
    if (ovl_model(prim)) ++g_ovl_prims;
}

// Z values: edge values of the formats and random values
std::uint32_t zval() {
    static const std::uint32_t pal[12] = {0, 1, 0x100, 0x8000, 0xFFFF, 0x10000, 0x7FFFFF, 0xFFFFFF, 0x1000000, 0x7FFFFFFF, 0xFFFFFFFF, 0x20000};
    switch (rnd(4)) {
    case 0: return pal[rnd(12)];
    case 1: return rnd(256) << 8;   // few distinct values, many equal Z
    case 2: return (rnd() & 0xFFFFu) | (rnd(2) ? 0u : (rnd() << 16));
    default: return rnd() ^ (rnd() << 16);
    }
}

std::uint32_t colour() { return (rnd() & 0xFFFFFFu) | (rnd(256) << 24); }

// IMAGE data: a GIF packet with FLG 2 (IMAGE) and random data of BYTES bytes (rounded up to quadwords)
void image_data(std::uint32_t bytes) {
    flush();
    const std::uint32_t qw = (bytes + 15) / 16;
    std::vector<std::uint64_t> q;
    q.push_back(static_cast<std::uint64_t>(qw) | (1ull << 15) | (2ull << 58));
    q.push_back(0);
    for (std::uint32_t i = 0; i < qw; ++i) {
        // a mix: noise, and values with the alpha or high bits set often
        std::uint64_t a = (static_cast<std::uint64_t>(rnd()) << 32) | rnd();
        std::uint64_t b = (static_cast<std::uint64_t>(rnd()) << 32) | rnd();
        if (rnd(4) == 0) { a |= 0x8000800080008000ull; b |= 0x8000800080008000ull; }
        q.push_back(a);
        q.push_back(b);
    }
    record(1, 3, q.data(), static_cast<std::uint32_t>(q.size() * 8));
    ps2::gif::render(3, reinterpret_cast<const std::uint8_t *>(q.data()), static_cast<std::uint32_t>(q.size() / 2));
}

std::uint32_t psm_bits(unsigned psm) {
    switch (psm) {
    case 0x01: return 24;
    case 0x02: case 0x0A: return 16;
    case 0x13: return 8;
    case 0x14: return 4;
    default: return 32;
    }
}

// Host to local transfer: BITBLTBUF, TRXPOS, TRXREG, TRXDIR and the data
void upload(unsigned dbp, unsigned dbw, unsigned dpsm, unsigned dsax, unsigned dsay, unsigned w, unsigned h) {
    wr(0x50, (static_cast<std::uint64_t>(dbp) << 32) | (static_cast<std::uint64_t>(dbw) << 48) | (static_cast<std::uint64_t>(dpsm) << 56));
    wr(0x51, (static_cast<std::uint64_t>(dsax) << 32) | (static_cast<std::uint64_t>(dsay) << 48));
    wr(0x52, static_cast<std::uint64_t>(w) | (static_cast<std::uint64_t>(h) << 32));
    wr(0x53, 0);
    image_data((w * h * psm_bits(dpsm) + 7) / 8);
}

int g_self = 0, g_tex_prims = 0, g_tex_events = 0;

float bits_f(std::uint32_t b) { float f; std::memcpy(&f, &b, 4); return f; }
std::uint32_t f_bits(float f) { std::uint32_t b; std::memcpy(&b, &f, 4); return b; }

// State of the current texture (feature bit 4)
struct Tex {
    bool valid = false;
    unsigned psm = 0, tw = 5, th = 5;
    bool frame = false;       // the texture is the frame buffer
    float su = 32, sv = 32;   // size in texels
} g_texc[2];   // the texture of each context (the second only with FEATURES bit 5)
unsigned g_cur = 0;      // the context of the next textured primitive (0: TEX0_1, 1: TEX0_2)
Tex &curtex() { return g_texc[g_cur]; }

// Choose a new texture, upload it and its CLUT, write TEX0, CLAMP, TEXA and TEXCLUT.
void new_texture(unsigned frame_psm) {
    static const unsigned fmts[6] = {0x00, 0x01, 0x02, 0x0A, 0x13, 0x14};
    Tex t;
    t.valid = true;
    unsigned tbp, tbw;
    if (rnd(5) == 0) {
        // the frame buffer as texture: the texture reads pixels that earlier primitives wrote
        t.psm = frame_psm;
        t.frame = true;
        t.tw = 9; t.th = 8;
        tbp = 0; tbw = 10;
    } else {
        t.psm = fmts[rnd(6)];
        t.tw = 3 + rnd(5); t.th = 3 + rnd(5);
        const unsigned w = 1u << t.tw, h = 1u << t.th;
        tbp = 11520 + 256 * rnd(16);
        tbw = w > 64 ? 2 : 1;
        upload(tbp, tbw, t.psm, 0, 0, w, h);
        if (rnd(3) == 0) {
            // a second upload into the texture: a rectangle with a start position
            const unsigned dx = rnd(w / 2), dy = rnd(h / 2);
            upload(tbp, tbw, t.psm, dx, dy, 1 + rnd(w - dx), 1 + rnd(h - dy));
        }
    }
    t.su = static_cast<float>(1u << t.tw);
    t.sv = static_cast<float>(1u << t.th);
    const bool clut_fmt = t.psm == 0x13 || t.psm == 0x14;
    std::uint64_t cbp = 0, cpsm = 0, csm = 0, csa = 0, cld = 0;
    if (clut_fmt || rnd(4) == 0) {
        static const unsigned cps[4] = {0x00, 0x02, 0x0A, 0x01};
        cpsm = cps[rnd(4)];
        csm  = rnd(4) == 0 ? 1 : 0;
        csa  = rnd(32);
        cbp  = 16000 + 4 * rnd(90);
        if (csm == 0) {
            upload(static_cast<unsigned>(cbp), 1, static_cast<unsigned>(cpsm), 0, 0, 16, 16);
        } else {
            const unsigned cov = rnd(4);
            upload(static_cast<unsigned>(cbp), 4, static_cast<unsigned>(cpsm), 0, 0, 256, cov + 1);
            wr(0x1C, 4ull | (0ull << 6) | (static_cast<std::uint64_t>(cov) << 12));   // TEXCLUT: CBW 4, COU 0, COV
        }
        cld = rnd(5) == 0 ? rnd(8) : 1;
        if (!clut_fmt && rnd(2)) cld = 0;
    }
    const std::uint64_t tfx = rnd(4), tcc = rnd(2);
    wr(0x3B, rnd(256) | (static_cast<std::uint64_t>(rnd(2)) << 15) | (static_cast<std::uint64_t>(rnd(256)) << 32));   // TEXA
    // CLAMP: mostly REPEAT (0) and CLAMP (1), sometimes the region modes
    std::uint64_t wms = rnd(5) == 0 ? 2 + rnd(2) : rnd(2), wmt = rnd(5) == 0 ? 2 + rnd(2) : rnd(2);
    const unsigned su = 1u << t.tw, sv = 1u << t.th;
    unsigned minu = rnd(su), maxu = rnd(su), minv = rnd(sv), maxv = rnd(sv);
    if (wms == 2 && minu > maxu) std::swap(minu, maxu);       // MIN above MAX is not defined in the CPU GS
    if (wmt == 2 && minv > maxv) std::swap(minv, maxv);
    wr(0x08 + g_cur, wms | (wmt << 2) | (static_cast<std::uint64_t>(minu) << 4) | (static_cast<std::uint64_t>(maxu) << 14) |
                 (static_cast<std::uint64_t>(minv) << 24) | (static_cast<std::uint64_t>(maxv) << 34));
    wr(0x06 + g_cur, tbp | (static_cast<std::uint64_t>(tbw) << 14) | (static_cast<std::uint64_t>(t.psm) << 20) |
                 (static_cast<std::uint64_t>(t.tw) << 26) | (static_cast<std::uint64_t>(t.th) << 30) | (tcc << 34) | (tfx << 35) |
                 (cbp << 37) | (cpsm << 51) | (csm << 55) | (csa << 56) | (cld << 61));
    curtex() = t;
    ++g_tex_events;
}

// TEX1_1: MMAG (bit 5) with the probability 1/2, the other bits that the CPU GS does not read are random
int g_lin_events = 0, g_lin_prims = 0;
bool g_linc[2] = {false, false};
void write_tex1() {
    const std::uint64_t other = (static_cast<std::uint64_t>(rnd2()) << 32 | rnd2()) & (0x1ull | 0x1Cull | 0x1C0ull | 0x200ull | 0x180000ull | 0xFFF00000000ull);
    g_linc[g_cur] = (rnd2() & 1) != 0;
    wr(0x14 + g_cur, other | (g_linc[g_cur] ? 0x20ull : 0ull));
    ++g_lin_events;
}

// A texture coordinate value in texels, near the texture and sometimes far outside
float tex_coord(float size) {
    switch (rnd(5)) {
    case 0: return -static_cast<float>(rnd(static_cast<std::uint32_t>(size))) * 0.5f;
    case 1: return size * (1.0f + static_cast<float>(rnd(100)) / 50.0f);
    default: return size * static_cast<float>(rnd(1000)) / 1000.0f;
    }
}

// One vertex: RGBAQ (with Q), ST and UV, then XYZ2
void tex_vertex(bool fst, float u, float v, float q, std::uint32_t col, std::uint32_t x16, std::uint32_t y16, std::uint32_t z) {
    const float su = curtex().su, sv = curtex().sv;
    wr(0x01, static_cast<std::uint64_t>(col) | (static_cast<std::uint64_t>(f_bits(q)) << 32));
    // ST: S = u / size * Q. UV: the texel coordinate in 12.4 form (14 bits, not negative)
    const float s = (u / su) * q, t = (v / sv) * q;
    wr(0x02, static_cast<std::uint64_t>(f_bits(s)) | (static_cast<std::uint64_t>(f_bits(t)) << 32));
    const float uc = u < 0 ? 0 : u, vc = v < 0 ? 0 : v;
    const std::uint32_t ui = static_cast<std::uint32_t>(uc * 16.0f) & 0x3FFF, vi = static_cast<std::uint32_t>(vc * 16.0f) & 0x3FFF;
    wr(0x03, static_cast<std::uint64_t>(ui) | (static_cast<std::uint64_t>(vi) << 16));
    (void)fst;
    xyzz(x16, y16, z);
}

// Textured sprite or triangle with random attributes
void textured_prim(unsigned feat) {
    // The frame as texture: a sprite that reads texels at a small shift to its own pixels. A pixel then reads a texel
    // that an earlier pixel of the same sprite wrote (the texel read must wait for the write).
    const bool self = curtex().frame && rnd(2) != 0;
    ++g_tex_prims;
    if (g_linc[g_cur]) ++g_lin_prims;
    if (self) ++g_self;
    const bool fst = self ? true : rnd(2) != 0;
    const bool tri = self ? false : rnd(2) != 0;
    const unsigned abe = rnd(10) < 7 ? 1 : 0;
    const unsigned iip = tri && rnd(2) ? 1 : 0;
    auto zv = [&]() { return (feat & 1) ? zval() : 0u; };
    auto qv = [&]() -> float {
        if (fst) return 1.0f;
        switch (rnd(5)) {
        case 0: return 1.0f;
        case 1: return 0.0f;                       // Q = 0: the CPU GS uses 1.0
        case 2: return 0.25f + static_cast<float>(rnd(32)) / 4.0f;
        default: return 0.5f + static_cast<float>(rnd(100)) / 25.0f;
        }
    };
    const unsigned prim = (tri ? 3u : 6u) | (iip << 3) | (1u << 4) | (abe << 6) | ((fst ? 1u : 0u) << 8) | (g_cur << 9);
    wr(0x00, prim);
    if (tri) {
        const int bx = rnd(560), by = rnd(370);
        const bool cflat = rnd(4) == 0;
        const std::uint32_t c0 = colour();
        for (int v = 0; v < 3; ++v) {
            const std::uint32_t x16 = (bx + rnd(60)) * 16 + rnd(16), y16 = (by + rnd(60)) * 16 + rnd(16);
            tex_vertex(fst, tex_coord(curtex().su), tex_coord(curtex().sv), qv(), cflat ? c0 : colour(), x16, y16, zv());
        }
    } else if (self) {
        const int x0 = 4 + rnd(400), y0 = 4 + rnd(200), w = 4 + rnd(40), h = 2 + rnd(20);
        const float dx = static_cast<float>(1 + rnd(3)), dy = static_cast<float>(rnd(3));
        tex_vertex(true, static_cast<float>(x0) - dx, static_cast<float>(y0) - dy, 1.0f, colour(), x0 * 16, y0 * 16, zv());
        tex_vertex(true, static_cast<float>(x0 + w) - dx, static_cast<float>(y0 + h) - dy, 1.0f, colour(), (x0 + w) * 16, (y0 + h) * 16, zv());
    } else {
        const int x0 = rnd(580), y0 = rnd(400), w = 1 + rnd(60), h = 1 + rnd(40);
        tex_vertex(fst, tex_coord(curtex().su), tex_coord(curtex().sv), qv(), colour(), x0 * 16 + rnd(16), y0 * 16 + rnd(16), zv());
        tex_vertex(fst, tex_coord(curtex().su), tex_coord(curtex().sv), qv(), colour(), (x0 + w) * 16 + rnd(16), (y0 + h) * 16 + rnd(16), zv());
    }
    ovl_count(prim);
}

// ---- FEATURES bit 6: directed cases of the overlap rule (PLAN M9a) ---------------------------------------------
// Each case is a textured primitive that reads texels near its own pixels (a shift of dx pixels). If gs_core does not
// wait for the writes of the earlier pixels where the rule must be true, it reads old texels and the result differs.
// The cases with the rule false must give the same result too (they have no such texel).
unsigned g_ovl_psm = 0;
int ovl_ph(unsigned psm) { return ovl_geo(psm).phl == 6 ? 64 : 32; }
std::uint64_t ovl_frame(unsigned fbp, unsigned fbw, std::uint32_t fbmsk) {
    return fbp | (static_cast<std::uint64_t>(fbw) << 16) | (static_cast<std::uint64_t>(g_ovl_psm) << 24) |
           (static_cast<std::uint64_t>(fbmsk) << 32);
}
void ovl_env(std::uint64_t frame, std::uint64_t zbuf, std::uint64_t test, int sx0, int sx1, int sy0, int sy1) {
    wr(0x4C, frame);
    wr(0x4E, zbuf);
    wr(0x47, test);
    wr(0x40, static_cast<std::uint64_t>(sx0) | (static_cast<std::uint64_t>(sx1) << 16) | (static_cast<std::uint64_t>(sy0) << 32) |
                 (static_cast<std::uint64_t>(sy1) << 48));
}
// TEX0_1 (TCC 1, TFX 1 DECAL, no CLUT load), CLAMP_1 and TEX1_1 (MMAG)
void ovl_tex(unsigned tbp, unsigned tbw, unsigned psm, unsigned tw, unsigned th, std::uint64_t clamp, bool lin) {
    wr(0x08, clamp);
    wr(0x06, tbp | (static_cast<std::uint64_t>(tbw) << 14) | (static_cast<std::uint64_t>(psm) << 20) |
                 (static_cast<std::uint64_t>(tw) << 26) | (static_cast<std::uint64_t>(th) << 30) | (1ull << 34) | (1ull << 35));
    wr(0x14, lin ? 0x20u : 0u);
}
std::uint64_t ovl_clamp(unsigned wms, unsigned wmt, unsigned minu, unsigned maxu, unsigned minv, unsigned maxv) {
    return wms | (wmt << 2) | (static_cast<std::uint64_t>(minu) << 4) | (static_cast<std::uint64_t>(maxu) << 14) |
           (static_cast<std::uint64_t>(minv) << 24) | (static_cast<std::uint64_t>(maxv) << 34);
}
// FST sprite of the pixels x0 to x1 - 1 and y0 to y1 - 1, UV of the two vertices in 1/16 texel
void ovl_sprite(const char *name, int x0, int y0, int x1, int y1, unsigned u0, unsigned v0, unsigned u1, unsigned v1, std::uint32_t z) {
    const unsigned prim = 6u | (1u << 4) | (1u << 8);
    wr(0x00, prim);
    wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
    wr(0x03, u0 | (static_cast<std::uint64_t>(v0) << 16));
    xyzz(static_cast<std::uint32_t>(x0 * 16), static_cast<std::uint32_t>(y0 * 16), z);
    wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
    wr(0x03, u1 | (static_cast<std::uint64_t>(v1) << 16));
    xyzz(static_cast<std::uint32_t>(x1 * 16), static_cast<std::uint32_t>(y1 * 16), z);
    const bool r = ovl_model(prim);
    if (r) ++g_ovl_prims;
    std::fprintf(stderr, "core_random: overlap case %-10s rule %d\n", name, r ? 1 : 0);
}
unsigned c16(int texel) { return static_cast<unsigned>(texel * 16 + 8); }   // UV of the centre of a texel

// ---- FEATURES bit 16 (value 65536): sprites that copy texels one to one (copy mode of gs_tile, KNOWLEDGE K256) ----
// The pattern is the channel shuffle of GoW2: a SPRITE of 8 columns in a PSMCT16 frame reads the 8 columns at its
// side (the other half of the same words) with the nearest filter, TFX = DECAL and FBMSK 0x00003FFF. The other cases
// are near this pattern: other formats, the bilinear filter with each pixel at the centre of a texel, and MODULATE
// with the colour 0x80. A case that breaks a condition of the copy mode must give the same result through the
// texture path.
void copy_cases() {
    const unsigned psm = g_ovl_psm;
    const std::uint64_t ZT = (1ull << 16) | (1ull << 17);   // ZTE 1, ZTST ALWAYS
    const unsigned obp = 12800;                             // the second buffer: page 400
    g_cur = 0;
    wr(0x46, 1);                         // COLCLAMP
    wr(0x49, 0);                         // PABE
    wr(0x22, 0);                         // SCANMSK
    static const int ws[8] = {8, 8, 8, 4, 16, 12, 24, 40};
    static const int sxs[10] = {-8, -8, 8, 8, 0, -16, 16, 4, -4, 12};
    static const int sys[8] = {0, 0, 0, 0, 2, -2, 64, 6};
    static const unsigned tps[8] = {0x02, 0x0A, 0x32, 0x3A, 0x00, 0x01, 0x30, 0x31};
    upload(obp, 10, 0x00, 0, 0, 256, 128);   // random words in complete pages of the second buffer (for the Z formats)
    for (int k = 0; k < 70; ++k) {
        const unsigned kind = rnd(20);
        int w = ws[rnd(8)], h = 1 + static_cast<int>(rnd(k % 7 == 0 ? 180 : 30));
        if (rnd(5) == 0) w = 1 + static_cast<int>(rnd(40));
        int x = 8 * (3 + static_cast<int>(rnd(60))), y = 8 + static_cast<int>(rnd(200));
        if (rnd(4) == 0) x += static_cast<int>(rnd(8));
        int sx = sxs[rnd(10)], sy = sys[rnd(8)];
        if (kind == 0) sx = 1 + static_cast<int>(rnd(3));          // not a multiple of 4
        if (kind == 1) sy = 1;                                     // not a multiple of 2
        const bool other = rnd(3) == 0;                            // the texture is the second buffer
        const bool lin = kind == 2 || kind >= 16, scale = kind == 3, zwrite = kind == 4, modulate = kind == 5 || kind >= 14, zread = kind == 6;
        const bool exact = kind != 2;        // bilinear filter: each pixel is at the centre of a texel
        const bool c80 = kind != 5;          // MODULATE: the colour is 0x80
        const int fx = rnd(3) == 0 ? static_cast<int>(rnd(16)) : 0, fy = rnd(3) == 0 ? static_cast<int>(rnd(16)) : 0;
        const int cu = sx * 16 + ((lin ? exact : rnd(2) != 0) ? 8 : static_cast<int>(rnd(16)));
        const int cv = sy * 16 + ((lin ? exact : rnd(2) != 0) ? 8 : static_cast<int>(rnd(16)));
        const unsigned tpsm = other ? tps[rnd(8)] : psm;
        // random words in the frame around the rectangle and in the texels
        upload(0, 10, psm, static_cast<unsigned>(x - 2), static_cast<unsigned>(y - 2), static_cast<unsigned>(w + 4), static_cast<unsigned>(h + 4));
        const int tx = x + sx - 2 < 0 ? 0 : x + sx - 2, ty = y + sy - 2 < 0 ? 0 : y + sy - 2;
        if (other) upload(obp, 10, tpsm & 0x0Fu, static_cast<unsigned>(tx), static_cast<unsigned>(ty), static_cast<unsigned>(w + 6), static_cast<unsigned>(h + 6));
        else if (sx != 0 || sy != 0) upload(0, 10, psm, static_cast<unsigned>(tx), static_cast<unsigned>(ty), static_cast<unsigned>(w + 6), static_cast<unsigned>(h + 6));
        wr(0x3B, (rnd(2) ? 0u : rnd(256)) | (rnd(2) << 15) | (static_cast<std::uint64_t>(rnd(2) ? 0x80u : rnd(256)) << 32));   // TEXA
        wr(0x4A, rnd(4) == 0 ? 1 : 0);   // FBA_1
        wr(0x42, rnd(2) ? 0x44ull : (0x64ull | (128ull << 32)));
        std::uint32_t msk = rnd(2) ? 0x00003FFFu : 0u;
        if (rnd(4) == 0) msk = rnd() ^ (rnd() << 16);
        std::uint64_t test = (zwrite || zread || rnd(2)) ? ZT : 0;
        if (zread) test = (1ull << 16) | (2ull << 17);   // ZTST GEQUAL
        if (rnd(5) == 0) test |= 1ull | (static_cast<std::uint64_t>(rnd(8)) << 1) | (static_cast<std::uint64_t>(rnd(256)) << 4) | (static_cast<std::uint64_t>(rnd(4)) << 12);
        if (rnd(8) == 0) test |= (1ull << 14) | (static_cast<std::uint64_t>(rnd(2)) << 15);   // DATE, DATM
        ovl_env(ovl_frame(0, 10, msk), 200ull | (static_cast<std::uint64_t>(zwrite ? 0 : 1) << 32), test, 0, rnd(6) == 0 ? x + w / 2 : 639, rnd(8) == 0 ? y + 1 : 0, 447);
        wr(0x08, ovl_clamp(1, 1, 0, 0, 0, 0));
        wr(0x14, lin ? 0x20u : 0u);
        int X0 = x * 16 + fx, Y0 = y * 16 + fy, X1 = (x + w) * 16 + fx, Y1 = (y + h) * 16 + fy;
        int U0 = X0 + cu, V0 = Y0 + cv, U1 = X1 + cu + (scale ? 16 : 0), V1 = Y1 + cv;
        if (U0 < 0 || V0 < 0) continue;
        if (rnd(6) == 0) { std::swap(X0, X1); std::swap(Y0, Y1); std::swap(U0, U1); std::swap(V0, V1); }
        const unsigned prim = 6u | (1u << 4) | ((rnd(4) == 0 ? 1u : 0u) << 6) | (1u << 8);
        wr(0x00, prim);
        // MODULATE with the colour 0x80 gives the texel (the alpha of the vertex is free if TCC is 0)
        const bool tcc = rnd(4) != 0;
        const std::uint32_t vc = (modulate && c80) ? (0x808080u | ((tcc ? 0x80u : rnd(256)) << 24)) : colour();
        wr(0x06, (other ? obp : 0u) | (10ull << 14) | (static_cast<std::uint64_t>(tpsm) << 20) | (10ull << 26) | (9ull << 30) |
                     (static_cast<std::uint64_t>(tcc ? 1 : 0) << 34) | (static_cast<std::uint64_t>(modulate ? 0 : 1) << 35));
        wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x03, static_cast<unsigned>(U0) | (static_cast<std::uint64_t>(static_cast<unsigned>(V0)) << 16));
        xyzz(static_cast<std::uint32_t>(X0), static_cast<std::uint32_t>(Y0), zval());
        wr(0x01, vc | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x03, static_cast<unsigned>(U1) | (static_cast<std::uint64_t>(static_cast<unsigned>(V1)) << 16));
        xyzz(static_cast<std::uint32_t>(X1), static_cast<std::uint32_t>(Y1), zval());
        ovl_count(prim);
    }
}

void overlap_cases(unsigned feat) {
    const unsigned psm = g_ovl_psm;
    const int ph = ovl_ph(psm);
    static const unsigned zfmt[4] = {0x0, 0x1, 0x2, 0xA};
    const auto zb = [](unsigned fmt, unsigned msk) { return 200ull | (static_cast<std::uint64_t>(fmt) << 24) | (static_cast<std::uint64_t>(msk) << 32); };
    const std::uint64_t ZT = (1ull << 16) | (1ull << 17);   // ZTE 1, ZTST ALWAYS
    const std::uint64_t CL = ovl_clamp(1, 1, 0, 0, 0, 0);   // CLAMP on both axes
    (void)feat;
    g_cur = 0;
    wr(0x3B, 0x80u | (0x80ull << 32));   // TEXA: TA0 0x80, AEM 0, TA1 0x80
    wr(0x46, 1);                         // COLCLAMP
    wr(0x49, 0);                         // PABE
    wr(0x4A, 0);                         // FBA_1
    wr(0x22, 0);                         // SCANMSK
    const auto dx = []() { return 1 + static_cast<int>(rnd(3)); };
    const auto noise = [&](unsigned fbp, unsigned fbw, unsigned p, int x, int y, int w, int h) { upload(fbp * 32, fbw, p, x, y, w, h); };

    // Z buffer as texture (PSMZ formats): ZMSK 0 (rule), ZMSK 1 and ZTE 0 (no rule)
    for (int k = 0; k < 3; ++k) {
        const unsigned zf = zfmt[rnd(4)];
        const int zph = (zf == 0x2 || zf == 0xA) ? 64 : 32;
        const int y = 8 + 6 * k, x = 40 + static_cast<int>(rnd(200)), d = dx();
        noise(200, 10, 0x30 | zf, x - 8, y - 2, 64, 8);
        ovl_env(ovl_frame(0, 10, 0), zb(zf, k == 1 ? 1 : 0), k == 2 ? 0 : ZT, 0, 639, 0, 447);
        ovl_tex(200 * 32, 10, 0x30 | zf, 10, 9, CL, rnd(2) != 0);
        static const char *nm[3] = {"z_zmsk0", "z_zmsk1", "z_zte0"};
        ovl_sprite(nm[k], x, y, x + 40, y + 3, c16(x - d), c16(y), c16(x + 40 - d), c16(y + 3), zval());
        // V range next to the Z rectangle: bilinear, the lower row is the last row of the rectangle
        if (k == 0) {
            const int r1 = zph * 2 - 1, xx = 300 + static_cast<int>(rnd(200));
            noise(200, 10, 0x30 | zf, xx - 8, r1 - 3, 64, 6);
            ovl_env(ovl_frame(0, 10, 0), zb(zf, 0), ZT, 0, 639, 0, r1);
            ovl_tex(200 * 32, 10, 0x30 | zf, 10, 9, CL, true);
            ovl_sprite("z_vlo_lin", xx, r1, xx + 30, r1 + 1, c16(xx - d), static_cast<unsigned>((r1 + 1) * 16 + 4),
                       c16(xx + 30 - d), static_cast<unsigned>((r1 + 1) * 16 + 4), zval());
            // the first row of the rectangle, bilinear: only the second row of the sample is in the rectangle
            const int r0 = zph * 3;
            noise(200, 10, 0x30 | zf, xx - 8, r0 - 2, 64, 6);
            ovl_env(ovl_frame(0, 10, 0), zb(zf, 0), ZT, 0, 639, r0, 447);
            ovl_sprite("z_vhi_lin", xx, r0, xx + 30, r0 + 1, c16(xx - d), static_cast<unsigned>(r0 * 16 - 4),
                       c16(xx + 30 - d), static_cast<unsigned>(r0 * 16 - 4), zval());
        }
    }

    // frame buffer as texture
    const std::uint64_t fb0 = ovl_frame(0, 10, 0);
    const std::uint32_t all = psm == 0x00 ? 0xFFFFFFFFu : psm == 0x01 ? 0x00FFFFFFu : 0x80F8F8F8u;
    const std::uint32_t junk = psm == 0x00 ? 0u : psm == 0x01 ? 0xFF000000u : 0x7F070707u;   // bits that the format does not use
    {
        // FBMSK 0 (rule), all used bits blocked (no rule), all but one used bit blocked (rule)
        static const int used16[16] = {31, 23, 22, 21, 20, 19, 15, 14, 13, 12, 11, 7, 6, 5, 4, 3};
        const int bit = psm == 0x00 ? static_cast<int>(rnd(32)) : psm == 0x01 ? static_cast<int>(rnd(24)) : used16[rnd(16)];
        const std::uint32_t m[3] = {0u, all | (rnd() & junk), (all & ~(1u << bit)) | (rnd() & junk)};
        static const char *nm[3] = {"f_msk0", "f_mskall", "f_mskbit"};
        for (int k = 0; k < 3; ++k) {
            const int y = 10 + 6 * k, x = 40 + static_cast<int>(rnd(200)), d = dx();
            noise(0, 10, psm, x - 8, y - 2, 64, 8);
            ovl_env(ovl_frame(0, 10, m[k]), zb(0, 1), 0, 0, 639, 0, 447);
            ovl_tex(0, 10, psm, 10, 9, CL, rnd(2) != 0);
            ovl_sprite(nm[k], x, y, x + 40, y + 3, c16(x - d), c16(y), c16(x + 40 - d), c16(y + 3), 0);
        }
        if (psm == 0x02 || psm == 0x0A) {
            // 16-bit frame: only the alpha bit is not blocked (rule)
            const int y = 30, x = 300 + static_cast<int>(rnd(200)), d = dx();
            noise(0, 10, psm, x - 8, y - 2, 64, 8);
            ovl_env(ovl_frame(0, 10, 0x00F8F8F8u | (rnd() & junk)), zb(0, 1), 0, 0, 639, 0, 447);
            ovl_tex(0, 10, psm, 10, 9, CL, rnd(2) != 0);
            ovl_sprite("f_mska", x, y, x + 40, y + 3, c16(x - d), c16(y), c16(x + 40 - d), c16(y + 3), 0);
        }
    }
    {
        const int d = dx(), x = 40 + static_cast<int>(rnd(200));
        // V range next to the frame rectangle. The rectangle starts at the page row r0.
        const int r0 = ph * 2;
        noise(0, 10, psm, x - 8, r0 - 4, 64, 8);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, r0, 447);
        ovl_tex(0, 10, psm, 10, 9, CL, true);
        ovl_sprite("f_vhi_lin", x, r0, x + 30, r0 + 1, c16(x - d), static_cast<unsigned>(r0 * 16 - 4), c16(x + 30 - d),
                   static_cast<unsigned>(r0 * 16 - 4), 0);
        ovl_tex(0, 10, psm, 10, 9, CL, false);
        ovl_sprite("f_vhi", x + 100, r0, x + 130, r0 + 2, c16(x + 100 - d), c16(r0), c16(x + 130 - d), c16(r0 + 2), 0);
        ovl_sprite("f_vout", x + 200, r0 + 2, x + 230, r0 + 4, c16(x + 200 - d), c16(r0 - 1), c16(x + 230 - d), c16(r0 - 1), 0);
        // V from the larger to the smaller value: the first row reads its own row
        ovl_sprite("f_vdown", x + 300, r0 + 6, x + 330, r0 + 7, c16(x + 300 - d), c16(r0 + 6), c16(x + 330 - d), c16(r0 + 3), 0);
        // U from the larger to the smaller value: the right part reads the left part (mirror)
        ovl_sprite("f_udown", x + 300, r0 + 9, x + 340, r0 + 10, c16(x + 340), c16(r0 + 9), c16(x + 300), c16(r0 + 9), 0);
        // the rectangle ends at the page row r1: bilinear, the upper row of the sample is in the rectangle
        const int r1 = ph * 3 - 1;
        noise(0, 10, psm, x - 8, r1 - 4, 64, 8);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, r1);
        ovl_tex(0, 10, psm, 10, 9, CL, true);
        ovl_sprite("f_vlo_lin", x, r1, x + 30, r1 + 1, c16(x - d), static_cast<unsigned>((r1 + 1) * 16 + 4), c16(x + 30 - d),
                   static_cast<unsigned>((r1 + 1) * 16 + 4), 0);
    }
    {
        // U range next to the frame rectangle (columns 64 to 639 of one page row): bilinear, the right texel is in the rectangle
        const int y = ph * 4 + 3, d = dx();
        noise(0, 10, psm, 56, y - 3, 64, 8);
        ovl_env(fb0, zb(0, 1), 0, 64, 639, ph * 4, ph * 5 - 1);
        ovl_tex(0, 10, psm, 10, 9, CL, true);
        ovl_sprite("f_uhi_lin", 64, y, 72, y + 1, 64 * 16 - 4, c16(y), 64 * 16 - 4, c16(y), 0);
        ovl_tex(0, 10, psm, 10, 9, CL, false);
        ovl_sprite("f_uhi", 64, y + 2, 100, y + 3, c16(64 - d), c16(y + 2), c16(100 - d), c16(y + 2), 0);
        ovl_sprite("f_uout", 80, y + 4, 100, y + 5, c16(10), c16(y + 4), c16(30), c16(y + 4), 0);
        // the rectangle ends at column 63 (one page row): bilinear, the left texel is in the rectangle, the row above
        noise(0, 10, psm, 40, y + 6, 40, 8);
        ovl_env(fb0, zb(0, 1), 0, 0, 63, ph * 4, ph * 5 - 1);
        ovl_tex(0, 10, psm, 10, 9, CL, true);
        ovl_sprite("f_ulo_lin", 50, y + 8, 64, y + 12, 64 * 16 + 4, static_cast<unsigned>((y + 7) * 16 + 8), 64 * 16 + 4,
                   static_cast<unsigned>((y + 11) * 16 + 8), 0);
    }
    {
        // REPEAT with a wrap: V from 512 + y gives the row y (TH 9). The frame rectangle is the first page row.
        const int d = dx(), x = 400 + static_cast<int>(rnd(150));
        noise(0, 10, psm, x - 8, 0, 64, 6);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, ph - 1);
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(0, 0, 0, 0, 0, 0), rnd(2) != 0);
        ovl_sprite("f_repeat", x, 1, x + 40, 4, c16(x - d), c16(512 + 1), c16(x + 40 - d), c16(512 + 4), 0);
        // REGION_CLAMP with a row above 2^TH (TH 5): all pixels read the row yr
        const int yr = ph + 8;
        noise(0, 10, psm, x - 8, yr - 2, 64, 6);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, ph, 2 * ph - 1);
        ovl_tex(0, 10, psm, 10, 5, ovl_clamp(1, 2, 0, 0, static_cast<unsigned>(yr), static_cast<unsigned>(yr)), false);
        ovl_sprite("f_rclamp", x, yr, x + 40, yr + 1, c16(x - d), c16(3), c16(x + 40 - d), c16(3), 0);
        // REGION_REPEAT: (v and ph) or 5 gives ph + 5 for v in ph to 2 ph - 1
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(1, 3, 0, 0, static_cast<unsigned>(ph), 5), false);
        ovl_sprite("f_rrepeat", x, ph + 5, x + 40, ph + 6, c16(x - d), c16(ph + 5), c16(x + 40 - d), c16(ph + 5), 0);
    }
    {
        // a texture range across the end of the 4 MiB: TBP0 is one page row (10 pages) below the end. The row ph + y
        // of the texture is the row y of the frame.
        const int d = dx(), x = 100 + static_cast<int>(rnd(200)), y = 5;
        noise(0, 10, psm, x - 8, y - 2, 64, 6);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, 447);
        ovl_tex((512 - 10) * 32, 10, psm, 10, 9, CL, rnd(2) != 0);
        ovl_sprite("f_wrap4m", x, y, x + 40, y + 2, c16(x - d), c16(ph + y), c16(x + 40 - d), c16(ph + y + 2), 0);
    }
    {
        // a scissor rectangle wider than FBW (FBP 400, FBW 1, columns 0 to 127): the columns 64 to 127 are in page 401
        const int d = dx();
        noise(400, 1, psm, 64, 0, 64, 8);
        ovl_env(ovl_frame(400, 1, 0), zb(0, 1), 0, 0, 127, 0, 31);
        ovl_tex(401 * 32, 1, psm, 6, 5, CL, rnd(2) != 0);
        ovl_sprite("f_wide", 70, 2, 110, 4, c16(70 - 64 - d), c16(2), c16(110 - 64 - d), c16(4), 0);
        // a texture wider than TBW (TBP0 page 419, TBW 1, TW 7): the texels 64 to 127 are in page 420, the frame
        noise(420, 1, psm, 0, 0, 64, 8);
        ovl_env(ovl_frame(420, 1, 0), zb(0, 1), 0, 0, 63, 0, 31);
        ovl_tex(419 * 32, 1, psm, 7, 5, CL, rnd(2) != 0);
        ovl_sprite("f_texwide", 4, 2, 44, 4, c16(64 + 4 - d), c16(2), c16(64 + 44 - d), c16(4), 0);
    }
    {
        // STQ sprite: the UV register has values far away, the rule must not use them
        const int d = dx(), x = 300 + static_cast<int>(rnd(200)), y = ph * 3 + 4;
        noise(0, 10, psm, x - 8, y - 2, 64, 6);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, ph * 3, ph * 4 - 1);
        ovl_tex(0, 10, psm, 10, 9, CL, rnd(2) != 0);
        const unsigned prim = 6u | (1u << 4);
        wr(0x00, prim);
        const float s0 = (static_cast<float>(x - d) + 0.5f) / 1024.0f, s1 = (static_cast<float>(x + 40 - d) + 0.5f) / 1024.0f;
        const float t0 = (static_cast<float>(y) + 0.5f) / 512.0f, t1 = (static_cast<float>(y + 2) + 0.5f) / 512.0f;
        wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x02, f_bits(s0) | (static_cast<std::uint64_t>(f_bits(t0)) << 32));
        wr(0x03, c16(1000) | (static_cast<std::uint64_t>(c16(1000)) << 16));
        xyzz(static_cast<std::uint32_t>(x * 16), static_cast<std::uint32_t>(y * 16), 0);
        wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x02, f_bits(s1) | (static_cast<std::uint64_t>(f_bits(t1)) << 32));
        xyzz(static_cast<std::uint32_t>((x + 40) * 16), static_cast<std::uint32_t>((y + 2) * 16), 0);
        const bool r = ovl_model(prim);
        if (r) ++g_ovl_prims;
        std::fprintf(stderr, "core_random: overlap case %-10s rule %d\n", "f_stq", r ? 1 : 0);
    }
    {
        // FST triangle: the vertices 0 and 1 are above the frame rectangle, vertex 2 is in it
        const int d = dx(), x = 300 + static_cast<int>(rnd(200)), ytop = ph * 5 - 20, ybot = ph * 5 + 12;
        noise(0, 10, psm, x - 8, ph * 5 - 2, 64, 16);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, ph * 5, 447);
        ovl_tex(0, 10, psm, 10, 9, CL, rnd(2) != 0);
        const unsigned prim = 3u | (1u << 4) | (1u << 8);
        wr(0x00, prim);
        const int vx[3] = {x, x + 40, x + 20}, vy[3] = {ytop, ytop, ybot};
        for (int i = 0; i < 3; ++i) {
            wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
            wr(0x03, c16(vx[i] - d) | (static_cast<std::uint64_t>(c16(vy[i])) << 16));
            xyzz(static_cast<std::uint32_t>(vx[i] * 16), static_cast<std::uint32_t>(vy[i] * 16), 0);
        }
        const bool r = ovl_model(prim);
        if (r) ++g_ovl_prims;
        std::fprintf(stderr, "core_random: overlap case %-10s rule %d\n", "f_tri", r ? 1 : 0);
    }
    // back to the frame of the picture
    ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, 447);
}

// ---- FEATURES bit 7: directed cases of the word scoreboard (PLAN M9d) --------------------------------------------
// A pixel reads texels that earlier pixels of the same primitive wrote (distance 1 to about 60 pixels). The CPU GS
// draws the pixels in order: the texel read of pixel N sees the writes of the pixels before N. If gs_core lets a
// texel read go before such a write, the picture or the memory differs.
// TEX0_1 with a CLUT load (CLD 1, CT32 CLUT at CBP, CSM1, CSA), TCC 1, TFX 1 (DECAL)
void sb_tex(unsigned tbp, unsigned tbw, unsigned psm, unsigned tw, unsigned th, bool lin, unsigned cbp, unsigned csa) {
    wr(0x08, ovl_clamp(1, 1, 0, 0, 0, 0));
    wr(0x06, tbp | (static_cast<std::uint64_t>(tbw) << 14) | (static_cast<std::uint64_t>(psm) << 20) |
                 (static_cast<std::uint64_t>(tw) << 26) | (static_cast<std::uint64_t>(th) << 30) | (1ull << 34) | (1ull << 35) |
                 (static_cast<std::uint64_t>(cbp) << 37) | (static_cast<std::uint64_t>(csa) << 56) | (1ull << 61));
    wr(0x14, lin ? 0x20u : 0u);
}
// FST sprite with ABE (PRIM bit 6), UV in 1/16 texel
void sb_sprite(const char *name, bool abe, int x0, int y0, int x1, int y1, unsigned u0, unsigned v0, unsigned u1, unsigned v1,
               std::uint32_t z0, std::uint32_t z1) {
    const unsigned prim = 6u | (1u << 4) | ((abe ? 1u : 0u) << 6) | (1u << 8);
    wr(0x00, prim);
    wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
    wr(0x03, u0 | (static_cast<std::uint64_t>(v0) << 16));
    xyzz(static_cast<std::uint32_t>(x0 * 16), static_cast<std::uint32_t>(y0 * 16), z0);
    wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
    wr(0x03, u1 | (static_cast<std::uint64_t>(v1) << 16));
    xyzz(static_cast<std::uint32_t>(x1 * 16), static_cast<std::uint32_t>(y1 * 16), z1);
    const bool r = ovl_model(prim);
    if (r) ++g_ovl_prims;
    std::fprintf(stderr, "core_random: scoreboard case %-10s rule %d\n", name, r ? 1 : 0);
}
// FST triangle (IIP 1, ABE), texel = pixel - (dx, dy), vertex Z values z[3]
void sb_tri(const char *name, bool abe, const int *vx, const int *vy, int dx, int dy, const std::uint32_t *z) {
    const unsigned prim = 3u | (1u << 3) | (1u << 4) | ((abe ? 1u : 0u) << 6) | (1u << 8);
    wr(0x00, prim);
    for (int i = 0; i < 3; ++i) {
        wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x03, static_cast<unsigned>((vx[i] - dx) * 16) | (static_cast<std::uint64_t>(static_cast<unsigned>((vy[i] - dy) * 16)) << 16));
        xyzz(static_cast<std::uint32_t>(vx[i] * 16), static_cast<std::uint32_t>(vy[i] * 16), z[i]);
    }
    const bool r = ovl_model(prim);
    if (r) ++g_ovl_prims;
    std::fprintf(stderr, "core_random: scoreboard case %-10s rule %d\n", name, r ? 1 : 0);
}

void scoreboard_cases() {
    const unsigned psm = g_ovl_psm;
    const std::uint64_t fb0 = ovl_frame(0, 10, 0);
    const std::uint64_t ZT = (1ull << 16) | (1ull << 17);   // ZTE 1, ZTST ALWAYS
    static const unsigned zfmt[4] = {0x0, 0x1, 0x2, 0xA};
    const auto zb = [](unsigned fmt, unsigned msk) { return 200ull | (static_cast<std::uint64_t>(fmt) << 24) | (static_cast<std::uint64_t>(msk) << 32); };
    const auto noise = [&](unsigned fbp, unsigned fbw, unsigned p, int x, int y, int w, int h) { upload(fbp * 32, fbw, p, x, y, w, h); };
    const unsigned cbp = 16200;
    g_cur = 0;
    wr(0x3B, 0x80u | (0x80ull << 32));   // TEXA
    wr(0x46, 1);                         // COLCLAMP
    wr(0x49, 0);                         // PABE
    wr(0x4A, 0);                         // FBA_1
    wr(0x22, 0);                         // SCANMSK
    wr(0x42, 0x44);                      // ALPHA: (Cs - Cd) * As + Cd, uses the destination
    upload(cbp, 1, 0x00, 0, 0, 16, 16);  // CT32 CLUT of 256 entries
    // a shift of dx pixels to the left, nearest filter (dx 0: each pixel reads its own word)
    static const int dxs[9] = {0, 1, 2, 5, 17, 31, 32, 33, 40};
    for (int k = 0; k < 9; ++k) {
        const int dx = dxs[k], x = 50 + static_cast<int>(rnd(100)), y = 100 + 3 * k, w = 64 + static_cast<int>(rnd(40));
        noise(0, 10, psm, x - 48, y - 1, 64 + w, 4);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, 447);
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(1, 1, 0, 0, 0, 0), false);
        char nm[16];
        std::snprintf(nm, sizeof nm, "sb_dx%d", dx);
        sb_sprite(nm, rnd(2) != 0, x, y, x + w, y + 2, c16(x - dx), c16(y), c16(x + w - dx), c16(y + 2), 0, 0);
    }
    // narrow sprites that read the row above: the distance of the dependency is the width
    static const int ws[6] = {1, 2, 3, 5, 8, 16};
    for (int k = 0; k < 6; ++k) {
        const int w = ws[k], x = 400 + 20 * k, y = 130;
        noise(0, 10, psm, x - 2, y - 2, w + 4, 10);
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(1, 1, 0, 0, 0, 0), rnd(3) == 0);
        char nm[16];
        std::snprintf(nm, sizeof nm, "sb_dy_w%d", w);
        sb_sprite(nm, rnd(2) != 0, x, y, x + w, y + 6, c16(x), c16(y - 1), c16(x + w), c16(y + 5), 0, 0);
    }
    // bilinear filter at half texels: the sample of pixel (x, y) uses the texels x - 1, x and y - 1, y
    {
        const int x = 60 + static_cast<int>(rnd(100)), y = 150;
        noise(0, 10, psm, x - 4, y - 4, 40, 10);
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(1, 1, 0, 0, 0, 0), true);
        sb_sprite("sb_lin_half", false, x, y, x + 24, y + 4, static_cast<unsigned>(x * 16), static_cast<unsigned>(y * 16),
                  static_cast<unsigned>((x + 24) * 16), static_cast<unsigned>((y + 4) * 16), 0, 0);
        sb_sprite("sb_lin_blend", true, x + 40, y, x + 70, y + 3, static_cast<unsigned>((x + 40) * 16 - 4),
                  static_cast<unsigned>(y * 16 - 4), static_cast<unsigned>((x + 70) * 16 - 4), static_cast<unsigned>((y + 3) * 16 - 4), 0, 0);
        // a quarter texel to the right and down: each sample uses its own word and words of later pixels
        sb_sprite("sb_lin_own", true, x + 80, y, x + 110, y + 3, static_cast<unsigned>((x + 80) * 16 + 12),
                  static_cast<unsigned>(y * 16 + 12), static_cast<unsigned>((x + 110) * 16 + 12), static_cast<unsigned>((y + 3) * 16 + 12), 0, 0);
    }
    // blend with the destination and a random FBMSK
    {
        const int x = 200 + static_cast<int>(rnd(100)), y = 160, dx = 1 + static_cast<int>(rnd(3));
        noise(0, 10, psm, x - 8, y - 2, 64, 8);
        ovl_env(ovl_frame(0, 10, rnd() ^ (rnd() << 16)), zb(0, 1), 0, 0, 639, 0, 447);
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(1, 1, 0, 0, 0, 0), rnd(2) != 0);
        sb_sprite("sb_fbmsk", true, x, y, x + 40, y + 3, c16(x - dx), c16(y), c16(x + 40 - dx), c16(y + 3), 0, 0);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, 447);
    }
    // the Z buffer as texture with Z write: flat Z (ZTST ALWAYS) and a Gouraud triangle with ZTST GEQUAL
    for (int k = 0; k < 2; ++k) {
        const unsigned zf = zfmt[rnd(4)];
        const int x = 100 + 200 * k + static_cast<int>(rnd(100)), y = 170, dx = 1 + static_cast<int>(rnd(2));
        noise(200, 10, 0x30 | zf, x - 8, y - 2, 64, 30);
        ovl_tex(200 * 32, 10, 0x30 | zf, 10, 9, ovl_clamp(1, 1, 0, 0, 0, 0), rnd(2) != 0);
        if (k == 0) {
            ovl_env(fb0, zb(zf, 0), ZT, 0, 639, 0, 447);
            sb_sprite("sb_z_flat", rnd(2) != 0, x, y, x + 40, y + 3, c16(x - dx), c16(y), c16(x + 40 - dx), c16(y + 3), zval(), zval());
        } else {
            ovl_env(fb0, zb(zf, 0), (1ull << 16) | (2ull << 17), 0, 639, 0, 447);
            const int vx[3] = {x, x + 40, x + 10}, vy[3] = {y, y + 4, y + 24};
            const std::uint32_t z[3] = {zval(), zval(), zval()};
            sb_tri("sb_z_tri", rnd(2) != 0, vx, vy, dx, 0, z);
        }
    }
    ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, 447);
    // FST triangles that read the frame at a shift (nearest and bilinear)
    for (int k = 0; k < 2; ++k) {
        const int x = 400 + 100 * k, y = 160, dx = 1 + static_cast<int>(rnd(2));
        noise(0, 10, psm, x - 8, y - 2, 64, 30);
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(1, 1, 0, 0, 0, 0), k == 1);
        const int vx[3] = {x, x + 36, x + 6}, vy[3] = {y, y + 3, y + 22};
        const std::uint32_t z[3] = {0, 0, 0};
        sb_tri(k ? "sb_tri_lin" : "sb_tri", rnd(2) != 0, vx, vy, dx, static_cast<int>(rnd(2)), z);
    }
    // CT32 frame, only the alpha byte written (FBMSK 0x00FFFFFF), PSMT8H texture of the same words (CLUT CT32).
    // dx 0 is the case of GoW2 window w5: each pixel reads the alpha of its own word.
    const std::uint64_t f32 = 0x00ull | (10ull << 16) | (0x00ull << 24);
    for (int k = 0; k < 3; ++k) {
        const int dx = k == 0 ? 0 : static_cast<int>(rnd(3)) + 1, x = 50 + static_cast<int>(rnd(100)), y = 200 + 4 * k;
        noise(0, 10, 0x00, x - 8, y - 2, 64, 6);
        ovl_env(f32 | (0x00FFFFFFull << 32), zb(0, 1), 0, 0, 639, 0, 447);
        sb_tex(0, 10, 0x1B, 10, 9, k == 2, cbp, 0);
        char nm[16];
        std::snprintf(nm, sizeof nm, "sb_t8h_dx%d", dx);
        sb_sprite(nm, k == 1, x, y, x + 48, y + 3, c16(x - dx), c16(y), c16(x + 48 - dx), c16(y + 3), 0, 0);
    }
    // PSMT4HL (bits 27 to 24) and PSMT4HH (bits 31 to 28), FBMSK that writes one nibble of the alpha byte
    for (int k = 0; k < 4; ++k) {
        const unsigned tpsm = (k & 1) ? 0x2C : 0x24;
        const std::uint64_t msk = (k & 2) ? 0xF0FFFFFFull : 0x0FFFFFFFull;
        const int dx = 1 + static_cast<int>(rnd(2)), x = 300 + static_cast<int>(rnd(100)), y = 200 + 4 * k;
        noise(0, 10, 0x00, x - 8, y - 2, 64, 6);
        ovl_env(f32 | (msk << 32), zb(0, 1), 0, 0, 639, 0, 447);
        sb_tex(0, 10, tpsm, 10, 9, rnd(2) != 0, cbp, rnd(16));
        char nm[16];
        std::snprintf(nm, sizeof nm, "sb_t4h%c_m%c", (k & 1) ? 'h' : 'l', (k & 2) ? 'l' : 'h');
        sb_sprite(nm, rnd(2) != 0, x, y, x + 40, y + 3, c16(x - dx), c16(y), c16(x + 40 - dx), c16(y + 3), 0, 0);
    }
    // a long sprite: many pixels in the pipeline, a dependency at distance 1 and 2 rows
    {
        const int x = 20, y = 230, dx = 1;
        noise(0, 10, psm, x - 8, y - 2, 340, 6);
        ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, 447);
        ovl_tex(0, 10, psm, 10, 9, ovl_clamp(1, 1, 0, 0, 0, 0), rnd(2) != 0);
        sb_sprite("sb_long", true, x, y, x + 300, y + 3, c16(x - dx), c16(y - 1), c16(x + 300 - dx), c16(y + 2), 0, 0);
    }
    ovl_env(fb0, zb(0, 1), 0, 0, 639, 0, 447);
}

}

// ---- Tile cases (FEATURES bit 8, value 256): SPRITE primitives without texture for gs_tile (PLAN_PERFORMANCE S4 part 2) ----
// Each case sets FRAME, ZBUF, TEST, ALPHA and the other registers of the pixel path at random. The frame format is the
// format of the run. A frame in PSMZ32 or PSMZ24 is not a case: the pixel path of gs_core is not equal to the CPU GS
// for these formats (PLAN open item). The Z format is PSMZ32 or PSMZ24 (seldom a 16-bit format: the pixel path draws
// it). FBW 5 with a rectangle wider than the buffer and SCANMSK 2 or 3 are the reject cases of the tile stage.
void tile_cases(unsigned psm) {
    static const std::uint32_t msk[5] = {0u, 0x00FFFFFFu, 0xFF000000u, 0xFFFFFFFFu, 0x0F33C0F1u};
    for (int i = 0; i < 160; ++i) {
        const unsigned fpsm = psm;
        const unsigned fbw = rnd(12) == 0 ? 5u : 10u;
        std::uint32_t m = msk[rnd(5)];
        if (rnd(6) == 0) m = rnd() ^ (rnd() << 16);
        wr(0x4C, 0ull | (static_cast<std::uint64_t>(fbw) << 16) | (static_cast<std::uint64_t>(fpsm) << 24) | (static_cast<std::uint64_t>(m) << 32));
        const unsigned zf = rnd(10) == 0 ? (rnd(2) ? 0x2u : 0xAu) : rnd(2);
        wr(0x4E, 200ull | (static_cast<std::uint64_t>(zf) << 24) | (static_cast<std::uint64_t>(rnd(4) == 0 ? 1 : 0) << 32));
        std::uint64_t t = 0;
        if (rnd(3) == 0) t |= 1 | (rnd(8) << 1) | (static_cast<std::uint64_t>(rnd(256)) << 4) | (static_cast<std::uint64_t>(rnd(4)) << 12);
        if (rnd(3) == 0) t |= (1ull << 14) | (static_cast<std::uint64_t>(rnd(2)) << 15);
        if (rnd(4) != 0) t |= (1ull << 16) | (static_cast<std::uint64_t>(rnd(4)) << 17);
        wr(0x47, t);
        wr(0x42, rnd(4) | (rnd(4) << 2) | (rnd(4) << 4) | (rnd(4) << 6) | (static_cast<std::uint64_t>(rnd(256)) << 32));
        wr(0x46, rnd(2));
        wr(0x49, rnd(2));
        wr(0x4A, rnd(2));
        wr(0x22, rnd(12) == 0 ? 2 + rnd(2) : rnd(2));
        const unsigned abe = rnd(10) < 7 ? 1 : 0;
        wr(0x00, 6u | (abe << 6));
        const bool small = rnd(5) == 0;
        const int x0 = rnd(600), y0 = rnd(400), w = small ? rnd(6) : rnd(130), h = small ? rnd(5) : rnd(70);
        wr(0x01, colour());
        { const std::uint32_t tx = x0 * 16 + rnd(16); xyzz(tx, y0 * 16 + rnd(16), zval()); }
        wr(0x01, colour());
        { const std::uint32_t tx = (x0 + w) * 16 + rnd(16); xyzz(tx, (y0 + h) * 16 + rnd(16), zval()); }
    }
    wr(0x22, 0);
}

// ---- FEATURES bit 9: cases for the attribute path of a triangle (gs_tri_dda, PLAN_PERFORMANCE S5) ---------------
// The positions can be outside of the screen. The position plus XYOFFSET is cut to 16 bits, as the register does.
void tri_vertex_pos(int x16, int y16, std::uint32_t z) {
    const std::uint32_t px = static_cast<std::uint32_t>(x16 + static_cast<int>(g_ofx)) & 0xFFFFu;
    const std::uint32_t py = static_cast<std::uint32_t>(y16 + static_cast<int>(g_ofy)) & 0xFFFFu;
    wr(0x05, static_cast<std::uint64_t>(px) | (static_cast<std::uint64_t>(py) << 16) | (static_cast<std::uint64_t>(z) << 32));
    g_uvh[0] = g_uvh[1];
    g_uvh[1] = g_reg[0x03];
    vert_hist();
}

void tri_case(unsigned feat, int i, bool force_tex) {
    {
        const bool tex = (feat & 16) && curtex().valid && (force_tex || rnd(3) != 0);
        const bool fst = rnd(2) != 0;
        const unsigned iip = rnd(4) != 0 ? 1 : 0;
        const unsigned abe = rnd(10) < 4 ? 1 : 0;
        if ((feat & 1) && !force_tex) {
            std::uint64_t t = 0;
            if (rnd(4) != 0) t |= (1ull << 16) | (static_cast<std::uint64_t>(rnd(4)) << 17);
            wr(0x47, t);
        }
        const unsigned prim = 3u | (iip << 3) | ((tex ? 1u : 0u) << 4) | (abe << 6) | ((fst ? 1u : 0u) << 8) | (tex ? (g_cur << 9) : 0u);
        wr(0x00, prim);
        // box class: 0 small, 1 medium, 2 large, 3 narrow, 4 with vertices outside of the screen
        const unsigned cls = i < 6 ? 2u : rnd(10) < 4 ? 0u : rnd(10) < 5 ? 1u : rnd(4);
        int vx[3], vy[3];
        const int bx = static_cast<int>(rnd(600)) * 16, by = static_cast<int>(rnd(420)) * 16;
        for (int v = 0; v < 3; ++v) {
            switch (cls) {
            case 0: vx[v] = bx + static_cast<int>(rnd(8 * 16)); vy[v] = by + static_cast<int>(rnd(8 * 16)); break;
            case 1: vx[v] = bx + static_cast<int>(rnd(90 * 16)); vy[v] = by + static_cast<int>(rnd(90 * 16)); break;
            case 2: vx[v] = static_cast<int>(rnd(640 * 16)); vy[v] = static_cast<int>(rnd(448 * 16)); break;
            case 3: vx[v] = bx + (v == 2 ? static_cast<int>(rnd(300 * 16)) - 150 * 16 : static_cast<int>(rnd(40)));
                    vy[v] = by + (v == 2 ? static_cast<int>(rnd(300 * 16)) - 150 * 16 : static_cast<int>(rnd(40))); break;
            default: vx[v] = static_cast<int>(rnd(1400 * 16)) - 380 * 16; vy[v] = static_cast<int>(rnd(1000 * 16)) - 270 * 16; break;
            }
        }
        const bool cflat = rnd(5) == 0;
        const std::uint32_t c0 = colour();
        const unsigned qcls = rnd(8);
        for (int v = 0; v < 3; ++v) {
            const std::uint32_t z = (feat & 1) ? (rnd(3) == 0 ? zval() : (rnd() ^ (rnd() << 16))) : 0u;
            const std::uint32_t col = cflat ? c0 : colour();
            if (tex) {
                float q = 1.0f;
                if (!fst) switch (qcls) {
                    case 0: q = 1.0f; break;
                    case 1: q = 0.01f + static_cast<float>(rnd(10000)) / 100.0f; break;       // a ratio of up to 10000
                    case 2: q = -(0.5f + static_cast<float>(rnd(100)) / 25.0f); break;         // negative Q
                    case 3: q = rnd(3) == 0 ? 0.0f : rnd(2) ? bits_f(1u + rnd(1000)) : 1.0f;   // 0, denormal
                    case 4: q = static_cast<float>(1u << rnd(20)) * (1.0f + static_cast<float>(rnd(1000)) / 1000.0f); break;
                    default: q = 0.5f + static_cast<float>(rnd(100)) / 25.0f; break;
                }
                const float su = curtex().su, sv = curtex().sv;
                const float rep = rnd(6) == 0 ? 12.0f : 1.0f;                                   // many texture sizes
                const float u = tex_coord(su) * rep, w = tex_coord(sv) * rep;
                wr(0x01, static_cast<std::uint64_t>(col) | (static_cast<std::uint64_t>(f_bits(q)) << 32));
                wr(0x02, static_cast<std::uint64_t>(f_bits((u / su) * q)) | (static_cast<std::uint64_t>(f_bits((w / sv) * q)) << 32));
                const std::uint32_t ui = static_cast<std::uint32_t>((u < 0 ? 0 : u) * 16.0f) & 0x3FFF, vi = static_cast<std::uint32_t>((w < 0 ? 0 : w) * 16.0f) & 0x3FFF;
                wr(0x03, static_cast<std::uint64_t>(ui) | (static_cast<std::uint64_t>(vi) << 16));
            } else {
                wr(0x01, col);
            }
            tri_vertex_pos(vx[v], vy[v], z);
        }
        if (tex) ovl_count(prim);
    }
}

void tri_cases(unsigned feat) {
    for (int i = 0; i < 110; ++i) tri_case(feat, i, false);
}

// ---- FEATURES bit 12: cases for the tile stage of the textured triangle (gs_ttile, PLAN_PERFORMANCE S5) ----------
// One textured triangle with FST (pixel positions in 1/16 pixel), UV of the texture near the vertices.
void fst_triangle(const int (&px)[3], const int (&py)[3]) {
    const unsigned prim = 3u | (1u << 3) | (1u << 4) | (1u << 8) | (g_cur << 9);
    wr(0x00, prim);
    for (int v = 0; v < 3; ++v) {
        wr(0x01, static_cast<std::uint64_t>(colour()) | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x03, static_cast<std::uint64_t>(rnd(64 * 16)) | (static_cast<std::uint64_t>(rnd(64 * 16)) << 16));
        tri_vertex_pos(px[v], py[v], rnd(1000));
    }
    ovl_count(prim);
}

// Triangles with an empty box (KNOWLEDGE K146): gs_core must not start them, the picture stays the same.
// Even cases: SCISSOR 100 to 199 in X and Y, the triangle is left, right, above or below of it.
// Odd cases: full SCISSOR, all vertices between two pixel centres in X or in Y (ceil(min) > ceil(max) - 1).
// After each empty triangle a triangle with pixels follows.
void empty_box_cases() {
    g_linc[g_cur] = true;
    wr(0x14 + g_cur, 0x20ull);                                     // TEX1: MMAG 1 (bilinear filter, the tile path)
    for (int i = 0; i < 24; ++i) {
        const int bx = (120 + static_cast<int>(rnd(40))) * 16, by = (120 + static_cast<int>(rnd(40))) * 16;
        int px[3], py[3];
        if (i % 2 == 0) {
            wr(0x40, 100ull | (199ull << 16) | (100ull << 32) | (199ull << 48));
            const int side = (i / 2) % 4;
            for (int v = 0; v < 3; ++v) {
                px[v] = bx + static_cast<int>(rnd(30 * 16));
                py[v] = by + static_cast<int>(rnd(30 * 16));
                if (side == 0) px[v] = 60 * 16 + static_cast<int>(rnd(39 * 16)) + 15;        // X max 99.9
                if (side == 1) px[v] = 200 * 16 + static_cast<int>(rnd(40 * 16)) + 1;         // X min 200 + 1/16
                if (side == 2) py[v] = 60 * 16 + static_cast<int>(rnd(39 * 16)) + 15;
                if (side == 3) py[v] = 200 * 16 + static_cast<int>(rnd(40 * 16)) + 1;
            }
        } else {
            wr(0x40, (639ull << 16) | (447ull << 48));
            const int c = (100 + static_cast<int>(rnd(300))) * 16;
            for (int v = 0; v < 3; ++v) {
                px[v] = bx + static_cast<int>(rnd(30 * 16));
                py[v] = by + static_cast<int>(rnd(30 * 16));
                if ((i / 2) % 2 == 0) px[v] = c + 1 + static_cast<int>(rnd(15)); else py[v] = c + 1 + static_cast<int>(rnd(15));
            }
        }
        fst_triangle(px, py);
        wr(0x40, (639ull << 16) | (447ull << 48));
        const int qx[3] = {bx, bx + 20 * 16, bx}, qy[3] = {by, by, by + 20 * 16};
        fst_triangle(qx, qy);
    }
}

// ---- FEATURES bit 17: cases for the early Z test of gs_ttile (generic TT_ZPRE of gs_core, KNOWLEDGE K263) ---------
// One textured FST vertex with the Z value z (UV of the texture near the vertex).
void fst_vertex_z(int x16, int y16, std::uint32_t z) {
    wr(0x01, static_cast<std::uint64_t>(colour()) | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
    wr(0x03, static_cast<std::uint64_t>(rnd(64 * 16)) | (static_cast<std::uint64_t>(rnd(64 * 16)) << 16));
    tri_vertex_pos(x16, y16, z);
}

// A GS reset in the stream (as the CSR RESET of a game), then the registers of the start of main() again.
void zpre_reset(unsigned psm) {
    ps2::gs::render_reset();
    ps2::gif::render_reset();
    { std::uint8_t r = 0; record(3, 0, &r, 0); }
    wr(0x1A, 1);                                                   // PRMODECONT
    wr(0x4C, (10ull << 16) | (static_cast<std::uint64_t>(psm) << 24));   // FRAME_1
    wr(0x18, g_ofx | (static_cast<std::uint64_t>(g_ofy) << 32));   // XYOFFSET_1
    wr(0x46, 1);                                                   // COLCLAMP
    curtex().valid = false;
}

void zpre_cases(unsigned psm) {
    const unsigned tri = 3u | (1u << 3) | (1u << 4) | (1u << 8), strip = 4u | (1u << 3) | (1u << 4) | (1u << 8);
    g_cur = 0;
    for (int c = 0; c < 6; ++c) {
        // cases 2 and 4 start with a GS reset: the records before the reset must not change the early Z test (K263)
        if (c == 2 || c == 4) zpre_reset(psm);
        if (!curtex().valid) new_texture(psm);
        g_linc[0] = true;
        wr(0x14, 0x20ull);                                         // TEX1_1: MMAG 1 (bilinear filter, the tile path)
        wr(0x42, 0x44ull);                                         // ALPHA_1: (Cs - Cd) * As + Cd
        wr(0x40, (639ull << 16) | (447ull << 48));                 // SCISSOR_1
        const std::uint64_t zf = rnd(2);                           // PSMZ32 or PSMZ24
        const std::uint32_t zb = zf ? 0x100000u + rnd(0xC00000u) : 0x100000u + (rnd() & 0x3FFFFFFFu);
        wr(0x4E, 200ull | (zf << 24));
        wr(0x47, (1ull << 16) | (1ull << 17));                     // TEST_1: ZTE, ALWAYS
        for (int t = 0; t < 4; ++t) {
            const int bx = static_cast<int>(rnd(400)) * 16, by = static_cast<int>(rnd(250)) * 16;
            const int w = static_cast<int>(100 + rnd(200)) * 16, h = static_cast<int>(80 + rnd(150)) * 16;
            wr(0x00, tri);
            fst_vertex_z(bx, by, zb + rnd(0x40000));
            fst_vertex_z(bx + w, by, zb + rnd(0x40000));
            fst_vertex_z(bx, by + h, zb + rnd(0x40000));
            ovl_count(tri);
        }
        wr(0x4E, 200ull | (zf << 24) | (static_cast<std::uint64_t>(rnd(2)) << 32));
        wr(0x47, (1ull << 16) | (static_cast<std::uint64_t>(2 + rnd(2)) << 17));   // TEST_1: ZTE, GEQUAL or GREATER
        for (int k = 0; k < 4; ++k) {
            const unsigned mode = rnd(3);                          // 0 below, 1 above, 2 across the field
            const int sx = static_cast<int>(rnd(300)) * 16, sy = static_cast<int>(rnd(300)) * 16;
            const int dx = static_cast<int>(12 + rnd(40)) * 16, h = static_cast<int>(20 + rnd(100)) * 16;
            const int n = 6 + static_cast<int>(rnd(12));
            wr(0x00, strip);
            for (int v = 0; v < n; ++v) {
                std::uint32_t z;
                if (mode == 0) z = zb - 0x80000u + rnd(0x40000);
                else if (mode == 1) z = zb + 0x80000u + rnd(0x40000);
                else z = zb - 0x60000u + rnd(0x100000);
                fst_vertex_z(sx + (v / 2) * dx + static_cast<int>(rnd(16)), sy + (v % 2) * h, z);
                if (v >= 2) ovl_count(strip);
            }
        }
    }
    wr(0x47, 0ull);
    wr(0x4E, 200ull);
}

void ttile_cases(unsigned feat, unsigned psm, std::uint64_t frame_base) {
    static const unsigned zf[4] = {0x0, 0x1, 0x1, 0x2};
    std::uint64_t zt = 0, at = 0;
    for (int i = 0; i < 100; ++i) {
        if (rnd(3) == 0) wr(0x4E, 200ull | (static_cast<std::uint64_t>(zf[rnd(4)]) << 24) | (static_cast<std::uint64_t>(rnd(3) == 0 ? 1 : 0) << 32));
        if (rnd(2) == 0) {
            zt = rnd(4) != 0 ? (1ull << 16) | (static_cast<std::uint64_t>(rnd(4)) << 17) : 0;
            if (rnd(4) == 0) zt |= (1ull << 14) | (static_cast<std::uint64_t>(rnd(2)) << 15);
        }
        if (rnd(2) == 0) {
            at = 0;
            if (rnd(3) != 0) at = 1 | (rnd(8) << 1) | (static_cast<std::uint64_t>(rnd(256)) << 4) | (static_cast<std::uint64_t>(rnd(4)) << 12);
        }
        wr(0x47, at | zt);
        if (rnd(4) == 0) wr(0x46, rnd(2));
        if (rnd(4) == 0) wr(0x49, rnd(2));
        if (rnd(3) == 0) wr(0x4A, rnd(2));
        if (rnd(6) == 0) wr(0x22, rnd(4) == 0 ? 2 + rnd(2) : rnd(2));
        if (rnd(2) == 0) {
            const std::uint64_t alpha = rnd(4) | (rnd(4) << 2) | (rnd(4) << 4) | (rnd(4) << 6) | (static_cast<std::uint64_t>(rnd(256)) << 32);
            wr(0x42, alpha);
        }
        if (rnd(4) == 0) {
            std::uint32_t m = 0;
            if (rnd(2)) m = rnd() ^ (rnd() << 16);
            wr(0x4C, frame_base | (static_cast<std::uint64_t>(m) << 32));
        }
        if (rnd(6) == 0) {
            std::uint64_t x0 = 0, x1 = 639, y0 = 0, y1 = 447;
            if (rnd(2)) { x0 = rnd(300); x1 = x0 + rnd(339); y0 = rnd(200); y1 = y0 + rnd(247); }
            wr(0x40, x0 | (x1 << 16) | (y0 << 32) | (y1 << 48));
        }
        g_cur = (feat & 32) ? (rnd2() & 1u) : 0u;
        if (!curtex().valid || rnd(6) == 0) new_texture(psm);
        g_linc[g_cur] = rnd(8) != 0;
        wr(0x14 + g_cur, g_linc[g_cur] ? 0x20ull : 0ull);
        // bit 14: one triangle in 2 has no texture (the tile path without the texture lanes)
        const bool notex = (feat & 16384u) && rnd(2) == 0;
        tri_case(notex ? ((feat | 1u) & ~16u) : (feat | 1u | 16u), (i % 8 == 0) ? 0 : 50, true);
    }
    empty_box_cases();
    wr(0x40, (639ull << 16) | (447ull << 48));
    wr(0x4C, frame_base);
    wr(0x22, 0);
}

// ---- FEATURES bits 10 and 11: clock measurement of textured triangles (PLAN_PERFORMANCE S5) ----------------------
void bench_cases(int leg) {
    wr(0x4E, 200ull);                                              // ZBUF_1: page 200, PSMZ32, ZMSK 0
    wr(0x47, (1ull << 16) | (2ull << 17));                         // TEST_1: ZTE, GEQUAL
    wr(0x42, 0x44);                                                // ALPHA_1: (Cs - Cd) * As + Cd
    wr(0x40, (639ull << 16) | (447ull << 48));                     // SCISSOR_1
    wr(0x08, 0);                                                   // CLAMP_1: REPEAT
    wr(0x14, 0x20);                                                // TEX1_1: MMAG 1
    wr(0x06, 0x3400ull | (1ull << 14) | (6ull << 26) | (6ull << 30) | (1ull << 34));   // TEX0_1: 64 x 64, PSMCT32, MODULATE
    const unsigned prim = 3u | (1u << 3) | (1u << 4) | (1u << 6);
    for (int i = 0; i < 300; ++i) {
        wr(0x00, prim);
        const int bx = (8 + (i % 14) * 44) * 16 + static_cast<int>(rnd(16)), by = (8 + ((i / 14) % 9) * 44) * 16 + static_cast<int>(rnd(16));
        const int px[3] = {bx, bx + leg * 16, bx}, py[3] = {by, by, by + leg * 16};
        for (int v = 0; v < 3; ++v) {
            const float q = 0.5f + static_cast<float>(rnd(96)) / 64.0f;
            const float u = static_cast<float>(rnd(64 * 16)) / 16.0f, w = static_cast<float>(rnd(64 * 16)) / 16.0f;
            wr(0x01, static_cast<std::uint64_t>(colour()) | (static_cast<std::uint64_t>(f_bits(q)) << 32));
            wr(0x02, static_cast<std::uint64_t>(f_bits((u / 64.0f) * q)) | (static_cast<std::uint64_t>(f_bits((w / 64.0f) * q)) << 32));
            tri_vertex_pos(px[v], py[v], 1000u + static_cast<std::uint32_t>(i) * 16u + rnd(8));
        }
        ovl_count(prim);
    }
}


// ---- FEATURES bit 15 (value 32768): the overlap groups of GoW2 (PLAN_PERFORMANCE). SEED selects the group. ----
void game_sprite(int x0, int y0, int x1, int y1, unsigned u0, unsigned v0, unsigned u1, unsigned v1) {
    const unsigned prim = 6u | (1u << 4) | (1u << 6) | (1u << 8);
    wr(0x00, prim);
    wr(0x01, 0x80808080ull | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
    wr(0x03, u0 | (static_cast<std::uint64_t>(v0) << 16));
    xyzz(static_cast<std::uint32_t>(x0 * 16), static_cast<std::uint32_t>(y0 * 16), 0);
    wr(0x01, 0x80808080ull | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
    wr(0x03, u1 | (static_cast<std::uint64_t>(v1) << 16));
    xyzz(static_cast<std::uint32_t>(x1 * 16), static_cast<std::uint32_t>(y1 * 16), 0);
    ovl_count(prim);
}
void game_cases(int grp) {
    const std::uint64_t ZT = (1ull << 16) | (1ull << 17);
    wr(0x3B, 0x80u | (0x80ull << 32));
    wr(0x46, 1); wr(0x49, 0); wr(0x4A, 0); wr(0x22, 0);
    wr(0x4E, 3840ull / 32 | (1ull << 24) | (1ull << 32));   // ZBUF: page 120, PSMZ24, ZMSK 1
    wr(0x08, ovl_clamp(1, 1, 0, 0, 0, 0));
    wr(0x40, (511ull << 16) | (447ull << 48));
    // noise in the areas
    for (int y = 0; y < 448; y += 112) upload(256, 8, 0, 0, y, 512, 112);
    for (int y = 0; y < 256; y += 128) upload(3840, 4, 0, 0, y, 256, 128);
    for (int y = 0; y < 256; y += 128) upload(4864, 4, 0, 0, y, 256, 128);
    upload(0x3000, 1, 0, 0, 0, 16, 16);    // CLUT
    if (grp == 4) {
        // group D: triangle, nearest, PSMT8H, texture = frame, FBMSK 00FFFFFF, texel = own pixel
        wr(0x4C, (256ull / 32) | (8ull << 16) | (0ull << 24) | (0x00FFFFFFull << 32));
        wr(0x47, ZT);
        wr(0x42, 0x88);
        wr(0x06, 256ull | (8ull << 14) | (0x1Bull << 20) | (10ull << 26) | (10ull << 30) | (1ull << 34) | (0x3000ull << 37) | (1ull << 61));
        wr(0x14, 0);
        const unsigned prim = 4u | (1u << 3) | (1u << 4) | (1u << 6) | (1u << 8);
        for (int k = 0; k < 8; ++k) {
            wr(0x00, prim);
            const int xs[4] = {k * 32 * 16, (k * 32 + 32) * 16, k * 32 * 16, (k * 32 + 32) * 16};
            const int ys[4] = {0, 0, 128 * 16 + 2, 128 * 16 + 2};
            for (int i = 0; i < 4; ++i) {
                wr(0x01, 0x21FFFFFFull + (static_cast<std::uint64_t>(i) << 26) + (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
                wr(0x03, static_cast<unsigned>(xs[i] + 8) | (static_cast<std::uint64_t>(static_cast<unsigned>(ys[i] + 8)) << 16));
                xyzz(static_cast<std::uint32_t>(xs[i]), static_cast<std::uint32_t>(ys[i]), 0);
                if (i >= 2) ovl_count(prim);
            }
        }
    } else if (grp == 1 || grp == 2) {
        // groups A and B: sprite, bilinear, PSMCT24, texture = frame, UV = XY (A) or XY + 1 (B)
        wr(0x4C, (3840ull / 32) | (4ull << 16) | (1ull << 24) | (0xFF000000ull << 32));
        wr(0x47, ZT | 1ull | (0ull << 1) | (1ull << 12));
        wr(0x42, 0x64ull | (128ull << 32));
        wr(0x06, 3840ull | (4ull << 14) | (1ull << 20) | (8ull << 26) | (8ull << 30) | (1ull << 34));
        wr(0x14, 0x20);
        const int d = grp == 2 ? 16 : 0;
        for (int k = 0; k < 4; ++k) game_sprite(k * 32, 0, k * 32 + 32, 128, k * 32 * 16 + d, d, (k * 32 + 32) * 16 + d, 128 * 16 + d);
    } else if (grp == 3 || grp == 5) {
        // group C1: sprite, bilinear, PSMCT24, texture at page 152. Group 5: the same with a small scissor (no rule)
        if (grp == 5) wr(0x40, (127ull << 16) | (127ull << 48));
        else wr(0x40, (639ull << 16) | (447ull << 48));
        wr(0x4C, (3840ull / 32) | (2ull << 16) | (1ull << 24) | (0xFF000000ull << 32));
        wr(0x47, ZT | 1ull | (0ull << 1) | (1ull << 12));
        wr(0x42, 0x64ull | (128ull << 32));
        wr(0x06, 4864ull | (4ull << 14) | (1ull << 20) | (8ull << 26) | (8ull << 30) | (1ull << 34));
        wr(0x14, 0x20);
        for (int k = 0; k < 8; ++k) game_sprite(k * 16, 0, k * 16 + 16, 128, k * 32 * 16, 0, (k * 32 + 32) * 16, 256 * 16);
    } else if (grp == 6) {
        // group C2: sprite, bilinear, PSMCT32 texture at page 8, 1.75 texels for each pixel
        wr(0x4C, (3840ull / 32) | (4ull << 16) | (1ull << 24) | (0xFF000000ull << 32));
        wr(0x47, ZT | 1ull | (0ull << 1) | (1ull << 12));
        wr(0x42, 0x64ull | (128ull << 32));
        wr(0x06, 256ull | (8ull << 14) | (0ull << 20) | (10ull << 26) | (10ull << 30) | (1ull << 34));
        wr(0x14, 0x20);
        for (int k = 0; k < 4; ++k) game_sprite(k * 16, 0, k * 16 + 16, 256, (k * 32 + 1) * 16, 16, (k * 32 + 33) * 16, 449 * 16);
    }
    wr(0x40, (639ull << 16) | (447ull << 48));
}


// ---- FEATURES bit 13 (value 8192): sprites that copy the frame on itself with the bilinear filter (PLAN_PERFORMANCE S6) ----
// The sample of the pixel (x, y) uses the texels x - 1, x and y - 1, y: each pixel reads the result of the pixels
// before it. gs_core draws such a sprite in the diagonal order (gs_tri_cov). The other cases are near this pattern:
// another offset, another scale, REPEAT, a small texture, a Z write. They must give the same result too.
void diag_cases() {
    const unsigned psm = g_ovl_psm;
    const std::uint64_t ZT = (1ull << 16) | (1ull << 17);   // ZTE 1, ZTST ALWAYS
    const auto zb = [](unsigned msk) { return 200ull | (static_cast<std::uint64_t>(msk) << 32); };
    g_cur = 0;
    wr(0x3B, 0x80u | (0x80ull << 32));   // TEXA
    wr(0x46, 1);                         // COLCLAMP
    wr(0x49, 0);                         // PABE
    wr(0x4A, 0);                         // FBA_1
    wr(0x22, 0);                         // SCANMSK
    static const int ws[10] = {1, 2, 3, 5, 8, 16, 24, 33, 40, 64};
    for (int k = 0; k < 36; ++k) {
        const int w = ws[rnd(10)], h = 1 + static_cast<int>(rnd(k % 6 == 0 ? 40 : 12));
        const int x = 4 + static_cast<int>(rnd(520)), y = 4 + static_cast<int>(rnd(380));
        const int fx = rnd(3) == 0 ? static_cast<int>(rnd(16)) : 0, fy = rnd(3) == 0 ? static_cast<int>(rnd(16)) : 0;
        int ou = static_cast<int>(rnd(16)) - 8, ov = static_cast<int>(rnd(16)) - 8;   // the pattern: -8 to 7
        int du = 0, dv = 0;
        const unsigned kind = rnd(12);
        if (kind == 0) ou = 8 + static_cast<int>(rnd(16));        // own word and later words
        if (kind == 1) ov = -9 - static_cast<int>(rnd(16));       // one line more
        if (kind == 2) du = 16;                                    // not one texel for each pixel
        if (kind == 3) dv = -8;
        const bool repeat = kind == 4, small = kind == 5, zwrite = kind == 6;
        upload(0, 10, psm, static_cast<unsigned>(x - 3), static_cast<unsigned>(y - 3), static_cast<unsigned>(w + 6), static_cast<unsigned>(h + 6));
        wr(0x42, rnd(2) ? 0x44ull : (0x64ull | (128ull << 32)));
        std::uint32_t msk = 0;
        if (rnd(4) == 0) msk = rnd() ^ (rnd() << 16);
        std::uint64_t test = zwrite ? ZT : 0;
        if (rnd(4) == 0) test |= 1ull | (static_cast<std::uint64_t>(rnd(8)) << 1) | (static_cast<std::uint64_t>(rnd(256)) << 4) | (static_cast<std::uint64_t>(rnd(4)) << 12);
        ovl_env(ovl_frame(0, 10, msk), zb(zwrite ? 0 : 1), test, 0, rnd(6) == 0 ? x + w / 2 : 639, 0, 447);
        ovl_tex(0, 10, psm, small ? 5 : 10, 9, repeat ? ovl_clamp(0, 0, 0, 0, 0, 0) : ovl_clamp(1, 1, 0, 0, 0, 0), kind != 7);
        const int X0 = x * 16 + fx, Y0 = y * 16 + fy, X1 = (x + w) * 16 + fx, Y1 = (y + h) * 16 + fy;
        const unsigned prim = 6u | (1u << 4) | ((rnd(2) ? 1u : 0u) << 6) | (1u << 8);
        wr(0x00, prim);
        wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x03, static_cast<unsigned>(X0 + ou) | (static_cast<std::uint64_t>(static_cast<unsigned>(Y0 + ov)) << 16));
        xyzz(static_cast<std::uint32_t>(X0), static_cast<std::uint32_t>(Y0), zval());
        wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
        wr(0x03, static_cast<unsigned>(X1 + ou + du) | (static_cast<std::uint64_t>(static_cast<unsigned>(Y1 + ov + dv)) << 16));
        xyzz(static_cast<std::uint32_t>(X1), static_cast<std::uint32_t>(Y1), zval());
        ovl_count(prim);
    }
    // Triangles with the nearest filter that read the frame word of their own pixel (own word rule of gs_core), and
    // cases near this pattern: another offset at one vertex, an offset of one texel, the bilinear filter, a Z write.
    // The CLUT formats use the alpha byte of a PSMCT32 frame (CT32 CLUT at CBP).
    const unsigned cbp = 16200;
    upload(cbp, 1, 0x00, 0, 0, 16, 16);
    for (int k = 0; k < 30; ++k) {
        static const unsigned tps[4] = {0x1B, 0x24, 0x2C, 0xFF};
        unsigned tpsm = tps[rnd(4)];
        if (tpsm == 0xFF || (psm != 0x00 && psm != 0x01)) tpsm = psm;
        const int x = 8 + static_cast<int>(rnd(500)), y = 8 + static_cast<int>(rnd(380));
        int vx[3], vy[3];
        for (int i = 0; i < 3; ++i) { vx[i] = (x + static_cast<int>(rnd(60))) * 16 + static_cast<int>(rnd(16)); vy[i] = (y + static_cast<int>(rnd(40))) * 16 + static_cast<int>(rnd(16)); }
        if (rnd(3) == 0) { vx[1] = vx[0] + 32 * 16; vy[1] = vy[0]; vx[2] = vx[0]; vy[2] = vy[0] + (20 + static_cast<int>(rnd(20))) * 16 + 2; }
        const unsigned kind = rnd(10);
        int cu = static_cast<int>(rnd(16)), cv = static_cast<int>(rnd(16));
        if (kind == 0) cu += 16;                    // the texel of the next pixel
        if (kind == 1) cv -= 16;                    // the texel of the line before
        const bool lin = kind == 2, zwrite = kind == 3, skew = kind == 4;
        upload(0, 10, psm, static_cast<unsigned>(x - 4), static_cast<unsigned>(y - 4), 72, 52);
        wr(0x42, rnd(2) ? 0x44ull : 0x88ull);
        std::uint32_t msk = rnd(2) ? 0x00FFFFFFu : 0u;
        if (rnd(4) == 0) msk = rnd() ^ (rnd() << 16);
        ovl_env(ovl_frame(0, 10, msk), zb(zwrite ? 0 : 1), zwrite ? ZT : (rnd(2) ? ZT : 0), 0, 639, 0, 447);
        if (tpsm == psm) ovl_tex(0, 10, psm, 10, 9, ovl_clamp(rnd(2), rnd(2), 0, 0, 0, 0), lin);
        else { sb_tex(0, 10, tpsm, 10, 9, lin, cbp, tpsm == 0x1B ? 0 : rnd(16)); wr(0x08, ovl_clamp(rnd(2), rnd(2), 0, 0, 0, 0)); }
        // one case in 3 is a SPRITE (two vertices, the box of vertex 0 and vertex 1)
        const bool spr = rnd(3) == 0;
        if (spr) { vx[1] = vx[0] + (8 + static_cast<int>(rnd(50))) * 16 + static_cast<int>(rnd(16)); vy[1] = vy[0] + (4 + static_cast<int>(rnd(30))) * 16 + static_cast<int>(rnd(16)); }
        const unsigned prim = (spr ? 6u : 3u | (rnd(2) << 3)) | (1u << 4) | ((rnd(2) ? 1u : 0u) << 6) | (1u << 8);
        wr(0x00, prim);
        for (int i = 0; i < (spr ? 2 : 3); ++i) {
            wr(0x01, colour() | (static_cast<std::uint64_t>(f_bits(1.0f)) << 32));
            const int su = (skew && i == 1) ? 3 : 0;
            wr(0x03, static_cast<unsigned>(vx[i] + cu + su) | (static_cast<std::uint64_t>(static_cast<unsigned>(vy[i] + cv)) << 16));
            xyzz(static_cast<std::uint32_t>(vx[i]), static_cast<std::uint32_t>(vy[i]), zval());
        }
        ovl_count(prim);
    }
    ovl_env(ovl_frame(0, 10, 0), zb(1), 0, 0, 639, 0, 447);
}

int main(int argc, char **argv) {
    if (argc < 6) {
        std::fprintf(stderr, "usage: core_random OUT.dump OUT.ppm SEED PSM(hex) NPRIM\n");
        return 2;
    }
    rng_state = std::strtoull(argv[3], nullptr, 10) * 2654435761ull + 12345;
    for (int i = 0; i < 8; ++i) rnd();
    rng2_state = std::strtoull(argv[3], nullptr, 10) * 40503ull * 2654435761ull + 987654321ull;
    for (int i = 0; i < 8; ++i) rnd2();
    const unsigned psm = static_cast<unsigned>(std::strtoul(argv[4], nullptr, 16));
    const int nprim = std::atoi(argv[5]);
    const unsigned feat = argc > 6 ? static_cast<unsigned>(std::strtoul(argv[6], nullptr, 0)) : 0;
    const char *memref = argc > 7 ? argv[7] : nullptr;
    const char *ovlref = argc > 8 ? argv[8] : nullptr;
    g_ovl_psm = static_cast<unsigned>(std::strtoul(argv[4], nullptr, 16));
    g_mirror = (feat & 32) != 0;
    { const char *e = std::getenv("PS2_GS_SPR_FIXED"); g_own_rule = e && e[0] != '0' && e[0] != 0; }
    out = std::fopen(argv[1], "wb");
    if (!out) return 1;
    const std::uint8_t head[16] = {'F', 'R', 'G', 'S', 'D', 'U', 'M', 'P', 1, 0, 0, 0, 0, 0, 0, 0};
    std::fwrite(head, 1, 16, out);

    ::setenv("PS2_GS", "cpu", 0);
    ::unsetenv("PS2_GS_DUMP");
    ps2::gs::init();
    std::memset(ps2::gs::memory(), 0, ps2::gs::kMemorySize);
    ps2::gs::render_reset();
    ps2::gif::render_reset();
    {
        std::uint8_t r = 0;
        record(3, 0, &r, 0);
    }

    const std::uint64_t frame_base = (0ull) | (10ull << 16) | (static_cast<std::uint64_t>(psm) << 24);
    wr(0x1A, 1);                                          // PRMODECONT: attributes from PRIM
    wr(0x4C, frame_base);                                 // FRAME_1
    wr(0x40, (639ull << 16) | (447ull << 48));                    // SCISSOR_1
    const std::uint32_t ofx = rnd(2000) * 16 + rnd(16), ofy = rnd(2000) * 16 + rnd(16);
    g_ofx = ofx;
    g_ofy = ofy;
    wr(0x18, ofx | (static_cast<std::uint64_t>(ofy) << 32));  // XYOFFSET_1
    wr(0x47, 0);                                          // TEST_1: no test
    wr(0x46, 1);                                          // COLCLAMP
    wr(0x49, 0);                                          // PABE
    wr(0x4A, 0);                                          // FBA_1
    wr(0x22, 0);                                          // SCANMSK
    // noise: opaque sprites without blend, random alpha bytes (the destination alpha matters later)
    for (int i = 0; i < 60; ++i) {
        const int x0 = rnd(600), y0 = rnd(400), w = 8 + rnd(120), h = 8 + rnd(80);
        wr(0x00, 6);  // SPRITE, no ABE
        wr(0x01, colour());
        xyz(x0 * 16, y0 * 16);
        wr(0x01, colour());
        xyz((x0 + w) * 16, (y0 + h) * 16);
    }
    // Z buffer at ZBP 200 (page 8192 bytes, the frame buffer ends at page 140). The Z format changes later.
    static const unsigned zfmt[4] = {0x0, 0x1, 0x2, 0xA};
    auto zbuf = [](unsigned fmt, unsigned msk) { return 200ull | (static_cast<std::uint64_t>(fmt) << 24) | (static_cast<std::uint64_t>(msk) << 32); };
    std::uint64_t cur_zt = 0, cur_t = 0;  // Z part and alpha test part of TEST_1
    if (feat & 1) {
        // fill the Z buffer in each format with sprites that write colour and Z (ZTE = 1, ZTST ALWAYS)
        for (int f = 0; f < 4; ++f) {
            wr(0x4E, zbuf(zfmt[f], 0));
            wr(0x47, (1ull << 16) | (1ull << 17));
            for (int i = 0; i < 12; ++i) {
                const int x0 = rnd(600), y0 = rnd(400), w = 8 + rnd(100), h = 8 + rnd(60);
                wr(0x00, 6);
                wr(0x01, colour());
                xyzz(x0 * 16, y0 * 16, zval());
                wr(0x01, colour());
                xyzz((x0 + w) * 16, (y0 + h) * 16, zval());
            }
        }
        wr(0x4E, zbuf(zfmt[rnd(4)], 0));
        wr(0x47, 0);
    }
    for (int i = 0; i < nprim; ++i) {
        if (feat & 1) {
            if (rnd(3) == 0) wr(0x4E, zbuf(zfmt[rnd(4)], rnd(3) == 0 ? 1 : 0));
            if (rnd(2) == 0) {
                cur_zt = rnd(4) != 0 ? (1ull << 16) | (static_cast<std::uint64_t>(rnd(4)) << 17) : 0;
                if ((feat & 8) && rnd(3) == 0) cur_zt |= (1ull << 14) | (static_cast<std::uint64_t>(rnd(2)) << 15);
                wr(0x47, cur_t | cur_zt);
            }
        } else if ((feat & 8) && rnd(3) == 0) {
            cur_zt = (1ull << 14) | (static_cast<std::uint64_t>(rnd(2)) << 15);
            wr(0x47, cur_t | cur_zt);
        }
        if (rnd(4) == 0) wr(0x46, rnd(2));
        if (rnd(4) == 0) wr(0x49, rnd(2));
        if (rnd(3) == 0) wr(0x4A, rnd(2));
        if (rnd(3) == 0) wr(0x22, rnd(4));
        if (rnd(2) == 0) {
            const std::uint64_t alpha = rnd(4) | (rnd(4) << 2) | (rnd(4) << 4) | (rnd(4) << 6) | (static_cast<std::uint64_t>(rnd(256)) << 32);
            wr(0x42, alpha);
        }
        if (rnd(3) == 0) {
            std::uint64_t t = 0;
            if (rnd(2)) t = 1 | (rnd(8) << 1) | (static_cast<std::uint64_t>(rnd(256)) << 4) | (static_cast<std::uint64_t>(rnd(4)) << 12);
            cur_t = t;
            wr(0x47, t | cur_zt);
        }
        if (rnd(4) == 0) {
            std::uint32_t m = 0;
            if (rnd(2)) m = rnd() ^ (rnd() << 16);
            wr(0x4C, frame_base | (static_cast<std::uint64_t>(m) << 32));
        }
        if ((feat & 16) && rnd(5) < 2) {
            // FEATURES bit 5: the textured primitive uses the second context (own TEX0, CLAMP and TEX1, chosen from the second sequence)
            g_cur = (feat & 32) ? (rnd2() & 1u) : 0u;
            const bool newtex = !curtex().valid || rnd(6) == 0;
            if (newtex) new_texture(psm);
            if (newtex || rnd2() % 3 == 0) write_tex1();
            textured_prim(feat);
            continue;
        }
        if (feat & 7) {
            // 0 sprite, 1 triangle, 2 point, 3 line, 4 line strip
            const int kind = static_cast<int>(rnd((feat & 4) ? 5 : 2));
            const unsigned abe = rnd(10) < 8 ? 1 : 0;
            const unsigned iip = ((feat & 2) && kind != 0 && rnd(2)) || ((feat & 4) && kind >= 3 && rnd(2)) ? 1 : 0;
            static const unsigned type[5] = {6, 3, 0, 1, 2};
            auto zv = [&]() { return (feat & 1) ? zval() : 0u; };
            wr(0x00, type[kind] | (iip << 3) | (abe << 6));
            if (kind == 0) {
                const int x0 = rnd(600), y0 = rnd(400), w = rnd(70), h = rnd(70);
                wr(0x01, colour());
                { const std::uint32_t tx = x0 * 16 + rnd(16); xyzz(tx, y0 * 16 + rnd(16), zv()); }
                wr(0x01, colour());
                { const std::uint32_t tx = (x0 + w) * 16 + rnd(16); xyzz(tx, (y0 + h) * 16 + rnd(16), zv()); }
            } else if (kind == 1) {
                const int bx = rnd(540), by = rnd(350);
                const bool zflat = rnd(3) == 0;
                const std::uint32_t z0 = zv();
                const bool cflat = rnd(5) == 0;
                const std::uint32_t c0 = colour();
                for (int v = 0; v < 3; ++v) {
                    wr(0x01, cflat ? c0 : colour());
                    const std::uint32_t tx = (bx + rnd(100)) * 16 + rnd(16);
                    xyzz(tx, (by + rnd(100)) * 16 + rnd(16), zflat ? z0 : zv());
                }
            } else if (kind == 2) {
                const int n = 1 + rnd(4);
                for (int v = 0; v < n; ++v) {
                    wr(0x01, colour());
                    xyzz(rnd(620) * 16 + rnd(16), rnd(430) * 16 + rnd(16), zv());
                }
            } else {
                // With PS2_GS_TRI_FIXED (integer Z rule of gs_line): 2 lines in 3 have different Z values at the vertices.
                // Without it: one Z for all vertices (the float Z of the CPU GS is not the rule of gs_line).
                static const bool line_z = std::getenv("PS2_GS_TRI_FIXED") != nullptr;
                const std::uint32_t z0 = zv();
                const bool zdiff = line_z && rnd(3) != 0;
                const int n = kind == 3 ? 2 : 2 + rnd(3);
                int x = rnd(600), y = rnd(400);
                const int span = rnd(4) == 0 ? 8 : 150;
                for (int v = 0; v < n; ++v) {
                    wr(0x01, colour());
                    { const std::uint32_t tx = x * 16 + rnd(16), ty = y * 16 + rnd(16); xyzz(tx, ty, zdiff ? zv() : z0); }
                    x += static_cast<int>(rnd(2 * span + 1)) - span;
                    y += static_cast<int>(rnd(2 * span + 1)) - span;
                    if (x < 0) x = 0;
                    if (y < 0) y = 0;
                    if (x > 630) x = 630;
                    if (y > 440) y = 440;
                }
            }
            continue;
        }
        const bool tri = rnd(2) != 0;
        const unsigned abe = rnd(10) < 8 ? 1 : 0;
        wr(0x00, (tri ? 3u : 6u) | (abe << 6));
        if (tri) {
            const int bx = rnd(540), by = rnd(350);
            for (int v = 0; v < 3; ++v) {
                wr(0x01, colour());
                { const std::uint32_t tx = (bx + rnd(100)) * 16 + rnd(16); xyz(tx, (by + rnd(100)) * 16 + rnd(16)); }
            }
        } else {
            const int x0 = rnd(600), y0 = rnd(400), w = rnd(70), h = rnd(70);
            wr(0x01, colour());
            { const std::uint32_t tx = x0 * 16 + rnd(16); xyz(tx, y0 * 16 + rnd(16)); }
            wr(0x01, colour());
            { const std::uint32_t tx = (x0 + w) * 16 + rnd(16); xyz(tx, (y0 + h) * 16 + rnd(16)); }
        }
    }
    if (feat & 512) tri_cases(feat);
    if (feat & 1024) bench_cases(38);
    if (feat & 2048) bench_cases(13);
    if (feat & 4096) ttile_cases(feat, psm, frame_base);
    if (feat & 32768) game_cases(static_cast<int>(std::strtol(argv[3], nullptr, 10)));
    if (feat & 8192) diag_cases();
    if (feat & 65536) copy_cases();
    if (feat & 131072) zpre_cases(psm);
    if (feat & 256) tile_cases(psm);
    if (feat & 64) overlap_cases(feat);
    if (feat & 128) scoreboard_cases();
    flush();
    if (ovlref) {
        std::FILE *of = std::fopen(ovlref, "w");
        if (!of) return 1;
        std::fprintf(of, "%d\n", g_ovl_prims);
        std::fclose(of);
    }
    if (memref) {
        std::FILE *mf = std::fopen(memref, "w");
        if (!mf) return 1;
        const std::uint8_t *mem = ps2::gs::memory();
        for (std::uint32_t a = 0; a < ps2::gs::kMemorySize / 4; ++a) {
            std::uint32_t d;
            std::memcpy(&d, mem + 4ull * a, 4);
            if (d) std::fprintf(mf, "%05X %08X\n", a, d);
        }
        std::fclose(mf);
    }

    // display registers as in the homebrew dumps, with the format of FRAME
    const ps2::gs::DisplayRegs regs{0x8025, 1, {0x1400ull | (static_cast<std::uint64_t>(psm) << 15), 0}, {0x1BF9FF0183227Cull, 0}};
    std::uint64_t v[7] = {1, regs.pmode, regs.smode2, regs.dispfb[0], regs.dispfb[1], regs.display[0], regs.display[1]};
    std::uint32_t m[2] = {2, 0};
    std::uint8_t pl[64];
    std::memcpy(pl, v, 56);
    std::memcpy(pl + 56, m, 8);
    record(4, 0, pl, 64);
    std::fclose(out);

    ps2::hw::gs_set_crt(regs.smode2 & 1u, m[0], (regs.smode2 >> 1) & 1u);
    ps2::g_options.pal = false;
    std::vector<std::uint32_t> rgba;
    std::uint32_t w = 0, h = 0;
    if (!ps2::gs::display(regs, rgba, w, h)) { std::fprintf(stderr, "core_random: no picture\n"); return 1; }
    std::FILE *o = std::fopen(argv[2], "wb");
    if (!o) return 1;
    std::fprintf(o, "P6\n%u %u\n255\n", w, h);
    for (std::uint32_t p : rgba) {
        const std::uint8_t px[3] = {static_cast<std::uint8_t>(p), static_cast<std::uint8_t>(p >> 8), static_cast<std::uint8_t>(p >> 16)};
        std::fwrite(px, 1, 3, o);
    }
    std::fclose(o);
    std::printf("core_random: psm %02X, %d primitives, picture %ux%u", psm, nprim, w, h);
    if (feat & 16) std::printf(", %d textures, %d textured primitives, %d of them read the frame near their own pixels, %d TEX1 writes, %d primitives with the bilinear filter", g_tex_events, g_tex_prims, g_self, g_lin_events, g_lin_prims);
    std::printf(", %d textured primitives with the overlap rule (model)", g_ovl_prims);
    std::printf("\n");
    return 0;
}
