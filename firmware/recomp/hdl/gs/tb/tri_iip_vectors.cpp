// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_tri_iip.vhd from the CPU GS of ps2-native-recomp
//  File       : tri_iip_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: tri_iip_vectors OUT [COUNT] [SEED]
//               Draws Gouraud triangles (PRIM TRIANGLE, IIP = 1 for 85 percent, else 0)
//               through ps2::gs::write and records the pixels with colour and Z that each
//               triangle writes. The geometry is the geometry of tri_vectors.cpp (grid,
//               random, thin, zero area, shared edge). Each vertex has its own random
//               colour and Z (with many extreme values: 0, 255, 0 and 0xFFFFFFFF).
//               The frame is PSMCT32 (FBP 0, FBW 4). The Z buffer is PSMZ32 (ZBP 64, same
//               FBW). TEST has ZTE = 1 and ZTST = ALWAYS, thus each pixel writes its Z.
//               Method as in tri_vectors.cpp: pattern A (0, Z 0) and pattern B (0xFFFFFFFF,
//               Z 0xFFFFFFFF) before the draw. The two runs must agree.
//               Model check: each pixel is also computed with the integer model of
//               tri_iip_model.cpp. The program counts the mismatches (colour and Z).
//               Text format of OUT (hexadecimal values have all their digits):
//                 T xyoffset scissor scanmsk iip xyz0 xyz1 xyz2 rgbaq0 rgbaq1 rgbaq2 pixels
//                 P x y rgba z
//               Exit code 1 if the two runs do not agree or if the model does not agree.
//               Limit: the box of each triangle is at most 180 pixels (float domain).
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "tri_iip_model.cpp"
#include "gs/gs.hpp"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <set>
#include <vector>

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr int kFbw = 4;            // frame width in units of 64 pixels
constexpr int kSpan = 180 * 16;
constexpr u32 kZbp = 64;          // Z buffer base in units of 2048 words    // largest box of a triangle in 1/16 pixel

u64 scissor_of(u32 x0, u32 x1, u32 y0, u32 y1) {
    return (x0 & 0x7FFu) | (static_cast<u64>(x1 & 0x7FFu) << 16) | (static_cast<u64>(y0 & 0x7FFu) << 32) | (static_cast<u64>(y1 & 0x7FFu) << 48);
}

struct Pt { int x, y; };   // 1/16 pixel relative to the offset

struct Tri {
    u32 ctx = 0;
    u64 xyoffset = 0, scissor = 0, xyz[3] = {}, rgbaq[3] = {};
    u32 scanmsk = 0, iip = 1;
};

struct Generator {
    std::mt19937 rng;
    std::FILE *out;
    u32 failed = 0;
    u64 vectors = 0, empty = 0, pixels = 0, pair_overlap = 0, pairs = 0, model_bad = 0, iip_tri = 0;
    u64 types[16] = {};
    std::set<u64> last;

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    int srnd(int lo, int hi) { return std::uniform_int_distribution<int>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    void draw(const Tri &t) {
        using ps2::gs::write;
        const u32 c = t.ctx;
        write(0x1A, 1);                       // PRMODECONT: the attributes come from PRIM
        write(0x4C + c, 0 | (static_cast<u64>(kFbw) << 16));   // FRAME: FBP 0, FBW 4, PSMCT32
        write(0x40 + c, t.scissor);
        write(0x18 + c, t.xyoffset);
        write(0x4E + c, kZbp);                // ZBUF: ZBP 64, PSMZ32, Z write enabled
        write(0x47 + c, (1u << 16) | (1u << 17));   // TEST: ZTE = 1, ZTST = ALWAYS, no alpha or destination alpha test
        write(0x4A + c, 0);                   // FBA
        write(0x22, t.scanmsk);
        write(0x00, 3u | (t.iip << 3) | (c << 9));   // PRIM: TRIANGLE, IIP, no TME, FGE, ABE (clears the queue)
        for (int i = 0; i < 3; ++i) {
            write(0x01, t.rgbaq[i]);
            write(0x05, t.xyz[i]);            // the third XYZ2 kicks the draw
        }
    }

    void run(const Tri &t, bool pair_second = false, bool pair_first = false) {
        // compared region: scissor box clipped to the box of the vertices + 2 pixels
        const auto rel = [&](u64 v, u64 o) { return static_cast<int>(v & 0xFFFFu) - static_cast<int>(o & 0xFFFFu); };
        int bx0 = 1 << 30, bx1 = -(1 << 30), by0 = 1 << 30, by1 = -(1 << 30);
        for (int i = 0; i < 3; ++i) {
            const int x = rel(t.xyz[i], t.xyoffset), y = rel(t.xyz[i] >> 16, t.xyoffset >> 32);
            bx0 = std::min(bx0, x); bx1 = std::max(bx1, x); by0 = std::min(by0, y); by1 = std::max(by1, y);
        }
        const int x0 = std::max<int>(t.scissor & 0x7FF, (bx0 >> 4) - 2), x1 = std::min<int>(t.scissor >> 16 & 0x7FF, ((bx1 + 15) >> 4) + 2);
        const int y0 = std::max<int>(t.scissor >> 32 & 0x7FF, (by0 >> 4) - 2), y1 = std::min<int>(t.scissor >> 48 & 0x7FF, ((by1 + 15) >> 4) + 2);
        std::vector<std::uint32_t> a;
        const auto fill = [&](u32 v) {
            for (int y = y0; y <= y1; ++y)
                for (int x = x0; x <= x1; ++x) {
                    ps2::gs::write_pixel(0, 0, kFbw, static_cast<u32>(x), static_cast<u32>(y), v);
                    ps2::gs::write_pixel(0x30, kZbp * 32, kFbw, static_cast<u32>(x), static_cast<u32>(y), v);
                }
        };
        const auto grab = [&](std::vector<std::uint32_t> &v) {
            v.clear();
            for (int y = y0; y <= y1; ++y)
                for (int x = x0; x <= x1; ++x) {
                    v.push_back(ps2::gs::read_pixel(0, 0, kFbw, static_cast<u32>(x), static_cast<u32>(y)));
                    v.push_back(ps2::gs::read_pixel(0x30, kZbp * 32, kFbw, static_cast<u32>(x), static_cast<u32>(y)));
                }
        };
        std::vector<std::uint32_t> ra, rb;
        fill(0x00000000u); draw(t); grab(ra);
        fill(0xFFFFFFFFu); draw(t); grab(rb);
        struct P { int x, y; u32 v, z; };
        std::vector<P> list;
        std::size_t k = 0;
        for (int y = y0; y <= y1; ++y)
            for (int x = x0; x <= x1; ++x, k += 2) {
                if (ra[k] == 0u && rb[k] == 0xFFFFFFFFu) continue;
                if (ra[k] != rb[k] || ra[k + 1] != rb[k + 1]) {
                    if (++failed <= 10) std::fprintf(stderr, "MISMATCH vector %llu: pixel %d,%d is %08X/%08X in run A, %08X/%08X in run B\n", static_cast<unsigned long long>(vectors), x, y, ra[k], ra[k + 1], rb[k], rb[k + 1]);
                    continue;
                }
                list.push_back({x, y, ra[k], ra[k + 1]});
            }
        // integer model of the same triangle
        triiip::Vtx mv[3];
        for (int i = 0; i < 3; ++i) {
            mv[i].x = rel(t.xyz[i], t.xyoffset);
            mv[i].y = rel(t.xyz[i] >> 16, t.xyoffset >> 32);
            for (int c = 0; c < 4; ++c) mv[i].c[c] = static_cast<std::uint8_t>(t.rgbaq[i] >> (8 * c));
            mv[i].z = static_cast<u32>(t.xyz[i] >> 32);
        }
        if (!t.iip)
            for (int i = 0; i < 3; ++i)
                for (int c = 0; c < 4; ++c) mv[i].c[c] = static_cast<std::uint8_t>(t.rgbaq[2] >> (8 * c));
        const triiip::Setup ms = triiip::make_setup(mv);
        if (!list.empty() && !ms.ok) { ++model_bad; if (model_bad <= 10) std::fprintf(stderr, "MODEL vector %llu: pixels but no setup\n", static_cast<unsigned long long>(vectors)); }
        else
            for (const auto &p : list) {
                const triiip::Pixel q = triiip::pixel(mv, ms, p.x, p.y);
                if (q.rgba != p.v || q.z != p.z) {
                    ++model_bad;
                    if (model_bad <= 10) std::fprintf(stderr, "MODEL vector %llu: pixel %d,%d CPU GS %08X z %08X, model %08X z %08X\n", static_cast<unsigned long long>(vectors), p.x, p.y, p.v, p.z, q.rgba, q.z);
                }
            }
        if (t.iip) ++iip_tri;
        std::fprintf(out, "T %016llX %016llX %u %u %016llX %016llX %016llX %016llX %016llX %016llX %zu\n", static_cast<unsigned long long>(t.xyoffset), static_cast<unsigned long long>(t.scissor),
                     t.scanmsk, t.iip, static_cast<unsigned long long>(t.xyz[0]), static_cast<unsigned long long>(t.xyz[1]), static_cast<unsigned long long>(t.xyz[2]),
                     static_cast<unsigned long long>(t.rgbaq[0]), static_cast<unsigned long long>(t.rgbaq[1]), static_cast<unsigned long long>(t.rgbaq[2]), list.size());
        for (const auto &p : list) std::fprintf(out, "P %d %d %08X %08X\n", p.x, p.y, p.v, p.z);
        ++vectors;
        pixels += list.size();
        if (list.empty()) ++empty;
        if (pair_second) {
            ++pairs;
            for (const auto &p : list) if (last.count(static_cast<u64>(p.y) << 32 | static_cast<u32>(p.x))) ++pair_overlap;
        }
        if (pair_first) {
            last.clear();
            for (const auto &p : list) last.insert(static_cast<u64>(p.y) << 32 | static_cast<u32>(p.x));
        }
    }

    // colour and Z of a vertex: random, or an extreme value
    u32 pick_rgba() {
        u32 c = 0;
        for (int i = 0; i < 4; ++i) {
            const u32 m = rnd(0, 3);
            c |= (m == 0 ? 0u : m == 1 ? 255u : rnd(0, 255)) << (8 * i);
        }
        return c;
    }
    u32 pick_z() {
        const u32 m = rnd(0, 5);
        return m == 0 ? 0u : m == 1 ? 0xFFFFFFFFu : m == 2 ? rnd(0, 255) : m == 3 ? 0xFFFFFF00u + rnd(0, 255) : static_cast<u32>(rng());
    }

    // Build a triangle from three points (1/16 pixel after the offset)
    Tri make(const Pt p[3], u64 scissor, u32 scanmsk, u32 ofx, u32 ofy) {
        Tri t;
        t.ctx = rnd(0, 1);
        t.xyoffset = ofx | static_cast<u64>(ofy) << 32 | static_cast<u64>(rnd(0, 0xFFFF)) << 16 | static_cast<u64>(rnd(0, 0xFFFF)) << 48;
        t.scissor = scissor;
        t.scanmsk = scanmsk;
        t.iip = chance(85) ? 1 : 0;
        for (int i = 0; i < 3; ++i) {
            const int X = static_cast<int>(ofx) + p[i].x, Y = static_cast<int>(ofy) + p[i].y;
            if (X < 0 || X > 0xFFFF || Y < 0 || Y > 0xFFFF) { std::fprintf(stderr, "tri_iip_vectors: vertex outside 16 bits\n"); std::exit(2); }
            t.xyz[i] = static_cast<u32>(X) | static_cast<u64>(Y) << 16 | static_cast<u64>(pick_z()) << 32;
            t.rgbaq[i] = static_cast<u64>(pick_rgba()) | static_cast<u64>(rng()) << 32;
        }
        return t;
    }

    u32 rand_offset() { return rnd(9000, 45000); }

    // Grid triangles: all ordered triples of the 4 x 4 points with the given step
    void grid(int step, u32 every) {
        u32 n = 0;
        Pt g[16];
        for (int i = 0; i < 16; ++i) g[i] = {5 * 16 + (i % 4) * step, 5 * 16 + (i / 4) * step};
        for (int a = 0; a < 16; ++a)
            for (int b = 0; b < 16; ++b)
                for (int c = 0; c < 16; ++c) {
                    if (a == b || b == c || a == c) continue;
                    if (n++ % every) continue;
                    const Pt p[3] = {g[a], g[b], g[c]};
                    run(make(p, scissor_of(0, 255, 0, 255), (n % 11 == 0) ? 2 : (n % 11 == 1) ? 3 : 0, 20000 + n % 16, 24000 + n % 7));
                    ++types[0];
                }
    }

    Tri random_tri(u32 &type) {
        // scissor
        u32 sx0 = 0, sx1 = 255, sy0 = 0, sy1 = 255;
        const u32 k = rnd(0, 99);
        if (k < 35) {
        } else if (k < 85) {
            sx0 = rnd(0, 255); sx1 = std::min<u32>(255, sx0 + rnd(0, 200));
            sy0 = rnd(0, 255); sy1 = std::min<u32>(255, sy0 + rnd(0, 200));
        } else if (k < 92) {
            sx0 = rnd(1, 255); sx1 = rnd(0, sx0 - 1);   // inverted: empty
        } else {
            sy0 = rnd(1, 255); sy1 = rnd(0, sy0 - 1);
        }
        // type and size of the box in 1/16 pixel
        type = rnd(0, 11);
        int span;
        const u32 sz = rnd(0, 99);
        if (sz < 20) span = srnd(1, 30);
        else if (sz < 60) span = srnd(16, 16 * 20);
        else if (sz < 90) span = srnd(16 * 20, 16 * 90);
        else span = srnd(16 * 90, kSpan);
        if (type == 9) span = srnd(kSpan - 400, kSpan);   // large
        const int lo = std::min(200 * 16, std::max(-60 * 16, static_cast<int>(sx0) * 16 - span)), hi = std::max(lo, static_cast<int>(std::max(sx0, sx1)) * 16);
        const int ox = chance(10) ? srnd(-60 * 16, 200 * 16) : srnd(lo, std::min(hi, 200 * 16));
        const int loy = std::min(200 * 16, std::max(-60 * 16, static_cast<int>(sy0) * 16 - span)), hiy = std::max(loy, static_cast<int>(std::max(sy0, sy1)) * 16);
        const int oy = chance(10) ? srnd(-60 * 16, 200 * 16) : srnd(loy, std::min(hiy, 200 * 16));
        Pt p[3];
        const auto in_box = [&]() { return Pt{ox + srnd(0, span), oy + srnd(0, span)}; };
        const auto snap = [&](Pt q, int s) { return Pt{(q.x + s / 2) / s * s, (q.y + s / 2) / s * s}; };
        switch (type) {
        case 0: case 9: p[0] = in_box(); p[1] = in_box(); p[2] = in_box(); break;                       // random with fraction, 9: large
        case 1: for (auto &q : p) q = snap(in_box(), 16); break;                                        // integer vertices, many ties
        case 2: for (auto &q : p) q = snap(in_box(), 8); break;                                         // half pixel vertices
        case 3: {                                                                                       // thin sliver
            p[0] = in_box(); p[1] = in_box();
            const int m = srnd(1, 7), n = srnd(m + 1, 9);
            p[2] = {p[0].x + (p[1].x - p[0].x) * m / n + srnd(-2, 2), p[0].y + (p[1].y - p[0].y) * m / n + srnd(-2, 2)};
            break;
        }
        case 4: {                                                                                       // zero area: points on a lattice line
            p[0] = snap(in_box(), 16);
            const Pt d{srnd(-3, 3) * 16, srnd(-3, 3) * 16};
            p[1] = {p[0].x + d.x, p[0].y + d.y};
            p[2] = {p[0].x + 2 * d.x, p[0].y + 2 * d.y};
            if (chance(50)) std::swap(p[0], p[1]);
            break;
        }
        case 5: p[0] = in_box(); p[1] = p[0]; p[2] = chance(50) ? p[0] : in_box(); if (chance(50)) std::swap(p[1], p[2]); break;  // equal vertices
        case 6: { p[0] = in_box(); for (int i = 1; i < 3; ++i) p[i] = {p[0].x + srnd(-24, 24), p[0].y + srnd(-24, 24)}; break; }  // sub-pixel
        case 7: {                                                                                       // axis-aligned right triangle on the pixel grid
            const Pt a = snap(in_box(), 16);
            const int w = srnd(1, 6) * 16 * (chance(50) ? 1 : -1), h = srnd(1, 6) * 16 * (chance(50) ? 1 : -1);
            p[0] = a; p[1] = {a.x + w, a.y}; p[2] = {a.x, a.y + h};
            break;
        }
        case 8: {                                                                                       // a pixel border exactly at the right or bottom edge
            const Pt a = snap(in_box(), 16);
            p[0] = a; p[1] = {a.x + srnd(1, 8) * 16, a.y + srnd(-2, 8) * 16}; p[2] = {a.x + srnd(-8, 8) * 16, a.y + srnd(1, 8) * 16};
            break;
        }
        case 10: {                                                                                      // quarter pixel vertices
            for (auto &q : p) q = snap(in_box(), 4);
            break;
        }
        default: p[0] = in_box(); p[1] = in_box(); p[2] = in_box(); break;
        }
        // any vertex order (both windings) comes from the random points
        const u32 ofx = chance(50) ? 2048u * 16 - rnd(0, 255) * 16 + rnd(0, 15) : rand_offset();
        const u32 ofy = chance(50) ? 2048u * 16 - rnd(0, 255) * 16 + rnd(0, 15) : rand_offset();
        return make(p, scissor_of(sx0, sx1, sy0, sy1), chance(80) ? 0 : rnd(1, 3), ofx, ofy);
    }

    // Two triangles with one shared edge, on both sides of the edge
    void shared_pair() {
        u32 type;
        Tri t = random_tri(type);
        // rebuild from the vertices of t: A, B, C and a point D on the other side of AB
        const auto rel = [&](u64 v, u64 o) { return static_cast<int>(v & 0xFFFFu) - static_cast<int>(o & 0xFFFFu); };
        Pt p[3];
        for (int i = 0; i < 3; ++i) p[i] = {rel(t.xyz[i], t.xyoffset), rel(t.xyz[i] >> 16, t.xyoffset >> 32)};
        const Pt d{p[0].x + p[1].x - p[2].x, p[0].y + p[1].y - p[2].y};   // parallelogram
        const Pt q[3] = {p[1], p[0], d};
        const u32 ofx = static_cast<u32>(t.xyoffset & 0xFFFF), ofy = static_cast<u32>((t.xyoffset >> 32) & 0xFFFF);
        if (std::abs(d.x) > 1000000) return;
        const int mnx = std::min({p[0].x, p[1].x, p[2].x, d.x}), mxx = std::max({p[0].x, p[1].x, p[2].x, d.x});
        const int mny = std::min({p[0].y, p[1].y, p[2].y, d.y}), mxy = std::max({p[0].y, p[1].y, p[2].y, d.y});
        if (mxx - mnx > kSpan || mxy - mny > kSpan || static_cast<int>(ofx) + mnx < 0 || static_cast<int>(ofx) + mxx > 0xFFFF ||
            static_cast<int>(ofy) + mny < 0 || static_cast<int>(ofy) + mxy > 0xFFFF)
            return;
        Tri a = make(p, t.scissor, 0, ofx, ofy), b = make(q, t.scissor, 0, ofx, ofy);
        a.ctx = b.ctx = 0;
        run(a, false, true);
        run(b, true, false);
        ++types[12];
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: tri_iip_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 3000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "tri_iip_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    g.grid(16, 1);
    g.grid(8, 5);
    for (u32 i = 0; i < count; ++i) {
        if (i % 10 == 9) { g.shared_pair(); continue; }
        u32 type;
        const Tri t = g.random_tri(type);
        g.run(t);
        ++g.types[type];
    }
    std::fclose(g.out);
    std::printf("tri_iip_vectors: %llu triangles (%llu IIP 1, %llu without pixels), %llu pixels, %u mismatches between the two runs, %llu mismatches of the integer model\n",
                static_cast<unsigned long long>(g.vectors), static_cast<unsigned long long>(g.iip_tri), static_cast<unsigned long long>(g.empty), static_cast<unsigned long long>(g.pixels), g.failed, static_cast<unsigned long long>(g.model_bad));
    std::printf("tri_iip_vectors: shared-edge pairs %llu, pixels written by both triangles of a pair %llu\n", static_cast<unsigned long long>(g.pairs),
                static_cast<unsigned long long>(g.pair_overlap));
    std::printf("tri_iip_vectors: triangles for each type (0 grid, 1 integer, 2 half, 3 thin, 4 zero area, 5 equal, 6 sub-pixel, 7 right, 8 border, 9 large, 10 quarter, 11 random, 12 pair):");
    for (u32 p = 0; p < 13; ++p) std::printf(" %llu", static_cast<unsigned long long>(g.types[p]));
    std::printf("\n");
    return (g.failed || g.model_bad) ? 1 : 0;
}
