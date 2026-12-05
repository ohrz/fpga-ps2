// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_sprite_uv.vhd from the CPU GS of ps2-native-recomp
//  File       : sprite_uv_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: sprite_uv_vectors OUT [COUNT] [SEED]
//               Draws textured sprites through ps2::gs::write (decal, nearest filter) and
//               records the texel coordinate that the CPU GS fetches for each pixel.
//               The method is a black box, as in tex_vectors:
//                 1. The texture is a PSMCT32 pattern of 512 x 512 texels. Each texel
//                    holds its own coordinates (x, y) and a check value.
//                 2. The frame buffer (PSMCT32) is cleared in the area of the sprite.
//                    A pixel that the sprite does not draw keeps the value 0.
//                 3. The sprite is drawn with TME = 1, TFX = 1 (decal). Each frame pixel
//                    that the sprite wrote gives the texel coordinate (x, y) of the texel.
//               The generator also finds the pixel set from the rules of gs_sprite
//               (ceil, scissor) and stops with exit code 1 if the two sets differ.
//               Each sprite has random values in the registers that the mode does not
//               use (UV for FST = 0, ST for FST = 1, and the Q of vertex 0).
//               Sprites: FST = 1 and FST = 0 (random Q, also 0, negative and large), all
//               four vertex orders, sub-pixel positions, XYOFFSET with a fraction, SCISSOR
//               that clips the sprite (the origin of the interpolation is the vertex 0),
//               texture sizes 2^0 to 2^9, REPEAT and CLAMP. Many sprites map the texture
//               so that the coordinate is an exact integer at the pixel centres. A float
//               error then changes the texel.
//               Text format of OUT (lines that start with # are comments):
//                 S fst tw th wms wmt ofx ofy scax0 scax1 scay0 scay1 xyz0 xyz1 a0 b0 a1 b1 q1 npix
//                   decimal: fst tw th wms wmt ofx ofy scax0 scax1 scay0 scay1 npix.
//                   hex, 8 digits: xyz0, xyz1 (Y << 16 | X, 1/16 pixel), a0 b0 a1 b1 q1.
//                   fst = 1: a, b are U and V (bits 13..0 of the UV register) of vertex 0 and 1.
//                   fst = 0: a, b are the bits of S and T of vertex 0 and 1, q1 is the Q of vertex 1.
//                   npix: number of P lines that follow.
//                   Optional last field of the S line: SCANMSK (2 or 3). It is only in the directed
//                   sprites at the end of the file. Without it, SCANMSK is 0. The directed sprites
//                   at the end also have SCAX1 or SCAY1 of 1024 or more (bit 10 of the field).
//                 P x y tx ty sf tf
//                   The pixel (x, y) in the order of gs_sprite (line by line, left to right),
//                   and the texel coordinate (tx, ty), 0..511, after the wrap.
//                   sf, tf (hex, 8 digits): FST = 1: the float bits of s and t (before the division by 16)
//                   that raster.cpp computes: s = a.s + (b.s - a.s) * tx with a.s = float(U). The tool
//                   repeats these float steps (no FMA) and stops with exit code 1 if floor(s / 16) after
//                   the wrap is not the texel that the CPU GS fetched. FST = 0: sf = tf = 0.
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

using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr u32 kFrameBp = 256 * 32;    // frame buffer: 2 MB into the memory (block address)
constexpr u32 kFrameBw = 16;          // 1024 pixels
constexpr u32 kTexBw = 8;             // texture: 512 pixels wide, at block 0
constexpr int kTexMax = 512;
constexpr long kMaxPixels = 3000;    // limit for one sprite (size of the vector file)

u32 bits_of(float f) { u32 b; std::memcpy(&b, &f, 4); return b; }

u32 check_of(u32 key) { return ((key * 0x9E3779B1u) >> 28) ^ 5u; }
u32 word_of(u32 x, u32 y) {
    const u32 key = x | (y << 10);
    return key | (check_of(key) << 20) | 0xA5000000u;
}

struct Sprite {
    bool fst;
    u32 tw, th, wms, wmt;
    u32 ofx, ofy;
    int sx0, sx1, sy0, sy1;
    u32 x0, y0, x1, y1;       // XYZ2 values (1/16 pixel, with the offset)
    u32 a0, b0, a1, b1, q1;
    u32 garbage[6];           // values for the registers that the mode does not use
    u32 scanmsk;              // SCANMSK, 0 in the random part
};

struct Gen {
    std::mt19937 rng;
    std::FILE *out = nullptr;
    u64 sprites = 0, pixels = 0, fstn = 0, stqn = 0, empty = 0, clipped = 0, mismatches = 0, big_q = 0;
    u64 order[4] = {};
    u64 draws = 0;

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    int srnd(int lo, int hi) { return std::uniform_int_distribution<int>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    float pick_q() {
        const u32 r = rnd(0, 99);
        if (r < 20) return 1.0f;
        if (r < 24) return 0.0f;
        if (r < 26) return -0.0f;
        if (r < 34) return -std::ldexp(1.0f + static_cast<float>(rnd(0, 255)) / 256.0f, srnd(-3, 3));
        if (r < 60) return std::ldexp(1.0f, srnd(-6, 6));
        if (r < 65) return std::ldexp(1.0f + static_cast<float>(rnd(0, 8388607)) / 8388608.0f, srnd(-20, 20));
        return std::ldexp(1.0f + static_cast<float>(rnd(0, 255)) / 256.0f, srnd(-4, 4));
    }

    // Two texel coordinates (in texels) for the two ends of an axis. dpix: the extent of the sprite in pixels.
    void pair(double size, double dpix, bool fst, double &ua, double &ub) {
        const u32 mode = rnd(0, 99);
        if (mode < 45) {                       // exact integer coordinates at the pixel centres
            static const double ratios[] = {1, 1, 1, 2, 0.5, 0.25, 4, 3, 1.0 / 3, 0.75, 1.5, 5, 0.125, 7, 0.1};
            double r = ratios[rnd(0, sizeof ratios / sizeof *ratios - 1)];
            if (chance(30)) r = -r;
            double span = r * dpix;
            if (std::fabs(span) > size) span = std::copysign(size, span);
            if (!fst && chance(50)) span = std::round(span);   // exact in float for a power of two Q
            const double room = size - std::fabs(span);
            const double base = std::floor(rnd(0, 1000) / 1000.0 * room);
            ua = span >= 0 ? base : base + std::fabs(span);
            ub = ua + span;
        } else if (mode < 70) {                // random, 1/16 texel
            ua = rnd(0, static_cast<u32>(size * 16)) / 16.0;
            ub = rnd(0, static_cast<u32>(size * 16)) / 16.0;
        } else if (mode < 80) {                // small span
            ua = rnd(0, static_cast<u32>(size * 16)) / 16.0;
            ub = ua + srnd(-3, 3) * rnd(1, 16) / 16.0;
        } else if (mode < 90) {                // ends of the texture
            const double e[] = {0.0, size, size - 1.0 / 16, 1.0 / 16, size / 2};
            ua = e[rnd(0, 4)];
            ub = e[rnd(0, 4)];
        } else {                               // outside the texture (wrap or clamp)
            ua = srnd(-static_cast<int>(size) * 16, static_cast<int>(size) * 32) / 16.0;
            ub = srnd(-static_cast<int>(size) * 16, static_cast<int>(size) * 32) / 16.0;
        }
        if (fst) {
            ua = std::clamp(ua, 0.0, 1023.9375);
            ub = std::clamp(ub, 0.0, 1023.9375);
        }
    }

    u32 uv_of(double u) { return static_cast<u32>(std::clamp<long>(std::lround(u * 16.0), 0, 16383)); }

    // One random sprite
    Sprite make() {
        Sprite s{};
        s.fst = chance(45);
        s.tw = chance(50) ? rnd(5, 9) : rnd(0, 9);
        s.th = chance(50) ? rnd(5, 9) : rnd(0, 9);
        s.wms = rnd(0, 1);
        s.wmt = rnd(0, 1);
        s.ofx = chance(50) ? 16u * 1024 + rnd(0, 15) * (chance(60) ? 1 : 0) : rnd(1000, 50000);
        s.ofy = chance(50) ? 16u * 1024 + rnd(0, 15) * (chance(60) ? 1 : 0) : rnd(1000, 50000);
        // size in 1/16 pixel
        const auto extent = [&]() -> int {
            const u32 r = rnd(0, 99);
            int px;
            if (r < 25) px = static_cast<int>(rnd(1, 8)) * 16;
            else if (r < 60) px = static_cast<int>(rnd(1, 64)) * 16;
            else px = static_cast<int>(rnd(1, 200)) * 16;
            if (chance(55)) px += srnd(-15, 15);
            return std::max(px, 1);
        };
        int w = extent(), h = extent();
        while (static_cast<long>(w / 16 + 1) * (h / 16 + 1) > kMaxPixels) h = std::max(1, h / 2);
        if (chance(2)) w = 0;   // no pixel
        int px0 = chance(50) ? srnd(-20, 40) * 16 : srnd(-320, 4000);
        int py0 = chance(50) ? srnd(-20, 40) * 16 : srnd(-320, 3000);
        if (chance(60)) { px0 = px0 / 16 * 16; py0 = py0 / 16 * 16; }
        const int ox = static_cast<int>(s.ofx), oy = static_cast<int>(s.ofy);
        int xa = px0, xb = px0 + w, ya = py0, yb = py0 + h;
        const int ord = static_cast<int>(rnd(0, 3));
        if (ord & 1) std::swap(xa, xb);
        if (ord & 2) std::swap(ya, yb);
        ++order[ord];
        s.x0 = static_cast<u32>(ox + xa) & 0xFFFFu;
        s.x1 = static_cast<u32>(ox + xb) & 0xFFFFu;
        s.y0 = static_cast<u32>(oy + ya) & 0xFFFFu;
        s.y1 = static_cast<u32>(oy + yb) & 0xFFFFu;
        // scissor: the whole area, or a part of it that cuts the sprite
        s.sx0 = 0; s.sx1 = 300; s.sy0 = 0; s.sy1 = 200;
        if (chance(35)) {
            const int cx = std::min(xa, xb) / 16, cy = std::min(ya, yb) / 16;
            s.sx0 = std::max(0, cx + srnd(-2, std::max(1, w / 32)));
            s.sx1 = std::min(1000, s.sx0 + srnd(0, std::max(1, w / 16)));
            s.sy0 = std::max(0, cy + srnd(-2, std::max(1, h / 32)));
            s.sy1 = std::min(500, s.sy0 + srnd(0, std::max(1, h / 16)));
            ++clipped;
        }
        // texture coordinates
        const double su = 1 << s.tw, sv = 1 << s.th;
        double ua, ub, va, vb;
        pair(su, std::fabs(w) / 16.0, s.fst, ua, ub);
        pair(sv, std::fabs(h) / 16.0, s.fst, va, vb);
        if (chance(10)) { ua = ub; }
        for (u32 &g : s.garbage) g = static_cast<u32>(rng());
        if (s.fst) {
            s.a0 = uv_of(ua);
            s.b0 = uv_of(va);
            s.a1 = uv_of(ub);
            s.b1 = uv_of(vb);
            s.q1 = 0;
        } else {
            const float q = pick_q();
            const double qe = q != 0.0f ? q : 1.0;
            if (std::fabs(qe) > 100.0 || std::fabs(qe) < 0.01) ++big_q;
            s.a0 = bits_of(static_cast<float>(ua / su * qe));
            s.b0 = bits_of(static_cast<float>(va / sv * qe));
            s.a1 = bits_of(static_cast<float>(ub / su * qe));
            s.b1 = bits_of(static_cast<float>(vb / sv * qe));
            s.q1 = bits_of(q);
        }
        return s;
    }

    void setup() {
        using ps2::gs::write;
        write(0x1A, 1);                                                  // PRMODECONT: attributes from PRIM
        write(0x47, 0);                                                  // TEST_1
        write(0x4A, 0);                                                  // FBA_1
        write(0x22, 0);                                                  // SCANMSK
        write(0x3B, 0);                                                  // TEXA
        write(0x14, 0);                                                  // TEX1_1: nearest
        write(0x4C, static_cast<u64>(kFrameBp / 32) | static_cast<u64>(kFrameBw) << 16);   // FRAME_1, PSMCT32
    }

    void draw(const Sprite &s, std::vector<int> &px) {
        using ps2::gs::write;
        const u64 tex0 = 0ull | static_cast<u64>(kTexBw) << 14 | static_cast<u64>(s.tw) << 26 | static_cast<u64>(s.th) << 30 | 1ull << 34 | 1ull << 35;
        write(0x06, tex0);
        write(0x08, static_cast<u64>(s.wms) | static_cast<u64>(s.wmt) << 2);   // CLAMP_1
        write(0x18, static_cast<u64>(s.ofx) | static_cast<u64>(s.ofy) << 32);
        write(0x22, s.scanmsk);                                          // SCANMSK (0 for all random sprites)
        write(0x40, static_cast<u64>(s.sx0) | static_cast<u64>(s.sx1) << 16 | static_cast<u64>(s.sy0) << 32 | static_cast<u64>(s.sy1) << 48);
        // the clear area: the scissor, limited to the sprite and one pixel more
        const int bx0 = std::max(s.sx0, (static_cast<int>(std::min(s.x0, s.x1)) - static_cast<int>(s.ofx)) / 16 - 2);
        const int bx1 = std::min(s.sx1, (static_cast<int>(std::max(s.x0, s.x1)) - static_cast<int>(s.ofx)) / 16 + 2);
        const int by0 = std::max(s.sy0, (static_cast<int>(std::min(s.y0, s.y1)) - static_cast<int>(s.ofy)) / 16 - 2);
        const int by1 = std::min(s.sy1, (static_cast<int>(std::max(s.y0, s.y1)) - static_cast<int>(s.ofy)) / 16 + 2);
        for (int y = by0; y <= by1; ++y)
            for (int x = bx0; x <= bx1; ++x) ps2::gs::write_pixel(0, kFrameBp, kFrameBw, static_cast<u32>(x), static_cast<u32>(y), 0);
        write(0x00, 6 | 1u << 4 | (s.fst ? 1u << 8 : 0u));   // PRIM: sprite, TME, FST
        const auto vertex = [&](u32 x, u32 y, u32 a, u32 b, u32 q, const u32 *g, u32 qgarbage) {
            if (s.fst) {
                write(0x01, 0x80808080ull | static_cast<u64>(qgarbage) << 32);
                write(0x02, static_cast<u64>(g[0]) | static_cast<u64>(g[1]) << 32);
                write(0x03, static_cast<u64>(a & 0x3FFFu) | static_cast<u64>(b & 0x3FFFu) << 16);
            } else {
                write(0x01, 0x80808080ull | static_cast<u64>(q) << 32);
                write(0x02, static_cast<u64>(a) | static_cast<u64>(b) << 32);
                write(0x03, static_cast<u64>(g[0] & 0x3FFFu) | static_cast<u64>(g[1] & 0x3FFFu) << 16);
            }
            write(0x05, static_cast<u64>(x) | static_cast<u64>(y) << 16);
        };
        vertex(s.x0, s.y0, s.a0, s.b0, static_cast<u32>(rng()), s.garbage, s.garbage[2]);
        vertex(s.x1, s.y1, s.a1, s.b1, s.q1, s.garbage + 3, s.garbage[5]);
        ++draws;
        if (ps2::gs::primitives_drawn() != draws) {
            std::fprintf(stderr, "sprite_uv_vectors: the CPU GS did not draw a primitive\n");
            std::exit(1);
        }
        // read the pixels: x y tx ty for each frame pixel that was written (line by line, left to right)
        px.clear();
        for (int y = by0; y <= by1; ++y)
            for (int x = bx0; x <= bx1; ++x) {
                const u32 w = ps2::gs::read_pixel(0, kFrameBp, kFrameBw, static_cast<u32>(x), static_cast<u32>(y));
                if ((w >> 24) != 0xA5u) continue;
                const u32 key = w & 0xFFFFFu;
                if (((w >> 20) & 15u) != check_of(key)) {
                    std::fprintf(stderr, "sprite_uv_vectors: frame pixel %d,%d has no pattern: %08X\n", x, y, w);
                    std::exit(1);
                }
                px.push_back(x);
                px.push_back(y);
                px.push_back(static_cast<int>(key & 1023u));
                px.push_back(static_cast<int>(key >> 10));
            }
    }

    // The pixel set from the rules of gs_sprite (own model, no float: 1/16 pixel integers)
    void model(const Sprite &s, std::vector<int> &xy) {
        const auto rel = [](u32 v, u32 o) { return static_cast<int>(v) - static_cast<int>(o); };
        const auto ceil16 = [](int v) { return (v + 15) >> 4; };
        const int ax = rel(s.x0, s.ofx), bx = rel(s.x1, s.ofx), ay = rel(s.y0, s.ofy), by = rel(s.y1, s.ofy);
        const int lx = std::max(s.sx0, ceil16(std::min(ax, bx))), hx = std::min(s.sx1, ceil16(std::max(ax, bx)) - 1);
        const int ly = std::max(s.sy0, ceil16(std::min(ay, by))), hy = std::min(s.sy1, ceil16(std::max(ay, by)) - 1);
        xy.clear();
        for (int y = ly; y <= hy; ++y)
            for (int x = lx; x <= hx; ++x) {
                if (s.scanmsk == 2 && !(y & 1)) continue;   // SCANMSK 2 removes the even lines
                if (s.scanmsk == 3 && (y & 1)) continue;    // SCANMSK 3 removes the odd lines
                xy.push_back(x);
                xy.push_back(y);
            }
    }

    // A random sprite with at least min_rows lines with pixels (without the scan mask), after the scissor change of the caller
    // The caller sets scissor values that are larger than the sprite, thus the sprite is the same as without the change.
    Sprite make_visible(u32 sx1, u32 sy1, u32 scanmsk) {
        for (;;) {
            Sprite s = make();
            s.sx1 = static_cast<int>(sx1 ? sx1 : static_cast<u32>(s.sx1));
            s.sy1 = static_cast<int>(sy1 ? sy1 : static_cast<u32>(s.sy1));
            s.scanmsk = scanmsk;
            std::vector<int> xy;
            model(s, xy);
            std::vector<int> rows;
            for (std::size_t i = 1; i < xy.size(); i += 2)
                if (std::find(rows.begin(), rows.end(), xy[i]) == rows.end()) rows.push_back(xy[i]);
            if (rows.size() >= 3 && xy.size() / 2 >= 6) return s;
        }
    }

    // The float s and t of the pixel (x, y) of an FST sprite, the steps of raster.cpp (sprite, attr_of)
    void float_st(const Sprite &s, int x, int y, float &sf, float &tf) {
        volatile float vx0, vy0, vx1, vy1, dx, dy, tx, ty, d, m;
        vx0 = (static_cast<float>(s.x0) - static_cast<float>(s.ofx)) / 16.0f;
        vy0 = (static_cast<float>(s.y0) - static_cast<float>(s.ofy)) / 16.0f;
        vx1 = (static_cast<float>(s.x1) - static_cast<float>(s.ofx)) / 16.0f;
        vy1 = (static_cast<float>(s.y1) - static_cast<float>(s.ofy)) / 16.0f;
        dx = vx1 - vx0;
        dy = vy1 - vy0;
        const float as = static_cast<float>(s.a0 & 0x3FFFu), bs = static_cast<float>(s.a1 & 0x3FFFu);
        const float at = static_cast<float>(s.b0 & 0x3FFFu), bt = static_cast<float>(s.b1 & 0x3FFFu);
        ty = dy != 0.0f ? (static_cast<float>(y) - vy0) / dy : 0.0f;
        d = bt - at;
        m = d * ty;
        tf = at + m;
        tx = dx != 0.0f ? (static_cast<float>(x) - vx0) / dx : 0.0f;
        d = bs - as;
        m = d * tx;
        sf = as + m;
    }

    void one(const Sprite &s) {
        std::vector<int> px, xy;
        draw(s, px);
        model(s, xy);
        const std::size_t n = px.size() / 4;
        bool same = xy.size() / 2 == n;
        for (std::size_t i = 0; same && i < n; ++i) same = px[4 * i] == xy[2 * i] && px[4 * i + 1] == xy[2 * i + 1];
        if (!same) {
            if (++mismatches <= 10)
                std::fprintf(stderr, "MISMATCH pixel set: drawn %zu, model %zu (xyz0 %04X,%04X xyz1 %04X,%04X)\n", n, xy.size() / 2, s.x0, s.y0, s.x1, s.y1);
            return;
        }
        std::fprintf(out, "S %d %u %u %u %u %u %u %d %d %d %d %08X %08X %08X %08X %08X %08X %08X %zu", s.fst ? 1 : 0, s.tw, s.th, s.wms, s.wmt, s.ofx, s.ofy, s.sx0, s.sx1, s.sy0,
                     s.sy1, s.y0 << 16 | s.x0, s.y1 << 16 | s.x1, s.a0, s.b0, s.a1, s.b1, s.q1, n);
        if (s.scanmsk) std::fprintf(out, " %u", s.scanmsk);   // optional last field: SCANMSK (only the directed sprites at the end)
        std::fprintf(out, "\n");
        for (std::size_t i = 0; i < n; ++i) {
            float sf = 0.0f, tf = 0.0f;
            if (s.fst) {
                float_st(s, px[4 * i], px[4 * i + 1], sf, tf);
                // the model must give the texel that the CPU GS fetched (REPEAT and CLAMP of the random sprites)
                const int su = 1 << s.tw, sv = 1 << s.th;
                const int fu = static_cast<int>(std::floor(sf / 16.0f)), fv = static_cast<int>(std::floor(tf / 16.0f));
                const int eu = s.wms == 0 ? (fu & (su - 1)) : std::clamp(fu, 0, su - 1);
                const int ev = s.wmt == 0 ? (fv & (sv - 1)) : std::clamp(fv, 0, sv - 1);
                if (eu != px[4 * i + 2] || ev != px[4 * i + 3]) {
                    std::fprintf(stderr, "sprite_uv_vectors: float model s %g t %g gives texel %d,%d, the CPU GS fetched %d,%d\n", sf, tf, eu, ev,
                                 px[4 * i + 2], px[4 * i + 3]);
                    std::exit(1);
                }
            }
            std::fprintf(out, "P %d %d %d %d %08X %08X\n", px[4 * i], px[4 * i + 1], px[4 * i + 2], px[4 * i + 3], bits_of(sf), bits_of(tf));
        }
        ++sprites;
        pixels += n;
        if (n == 0) ++empty;
        if (s.fst) ++fstn; else ++stqn;
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: sprite_uv_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 250;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::render_reset();   // calls init()
    Gen g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "sprite_uv_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    std::fprintf(g.out, "# sprite_uv_vectors: textured sprites of the CPU GS, texel coordinate of each pixel (seed %u, %u sprites)\n", seed, count);
    std::fprintf(g.out, "# S fst tw th wms wmt ofx ofy scax0 scax1 scay0 scay1 xyz0 xyz1 a0 b0 a1 b1 q1 npix, then npix lines: P x y tx ty sf tf\n");
    // the texture pattern, once
    for (u32 y = 0; y < kTexMax; ++y)
        for (u32 x = 0; x < kTexMax; ++x) ps2::gs::write_pixel(0, 0, kTexBw, x, y, word_of(x, y));
    g.setup();
    for (u32 i = 0; i < count; ++i) g.one(g.make());
    // Directed gap sprites after the random sprites (the old part of the file does not change):
    // SCANMSK 2 and 3 (with FST and STQ), SCAX1 and SCAY1 of 1024 or more (the sprite stays at x < 1024).
    for (u32 i = 0; i < 64; ++i) {
        const u32 big = 1024u + g.rnd(0, 1023);
        switch (i % 4) {
        case 0: g.one(g.make_visible(i < 32 ? 1024u : big, 0, 0)); break;                         // SCAX1 >= 1024
        case 1: g.one(g.make_visible(0, i < 32 ? 1024u : big, 0)); break;                         // SCAY1 >= 1024
        case 2: g.one(g.make_visible(big, big, 2u + (i / 4) % 2)); break;                         // both, SCANMSK 2 or 3
        default: g.one(g.make_visible(0, 0, 2u + (i / 4) % 2)); break;                            // SCANMSK 2 or 3 only
        }
    }
    std::fclose(g.out);
    std::printf("sprite_uv_vectors: %llu sprites, %llu pixels, %llu without a pixel, %u requested, %llu pixel set mismatches (seed %u)\n", static_cast<unsigned long long>(g.sprites),
                static_cast<unsigned long long>(g.pixels), static_cast<unsigned long long>(g.empty), count, static_cast<unsigned long long>(g.mismatches), seed);
    std::printf("  FST %llu, STQ %llu, with a scissor clip %llu, STQ with |Q| above 100 or below 0.01 %llu, vertex orders %llu %llu %llu %llu\n", static_cast<unsigned long long>(g.fstn),
                static_cast<unsigned long long>(g.stqn), static_cast<unsigned long long>(g.clipped), static_cast<unsigned long long>(g.big_q), static_cast<unsigned long long>(g.order[0]),
                static_cast<unsigned long long>(g.order[1]), static_cast<unsigned long long>(g.order[2]), static_cast<unsigned long long>(g.order[3]));
    return g.mismatches ? 1 : 0;
}
