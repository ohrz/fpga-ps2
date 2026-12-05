// ----------------------------------------------------------------------------------
//  Title      : Test vectors of big triangles for gs_tri.vhd from the CPU GS
//  File       : tri_big_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: tri_big_vectors OUT [COUNT] [SEED]
//               The same as tri_vectors.cpp (flat triangles, IIP = 0, expected pixels from
//               the CPU GS through ps2::gs::write), but the box of each triangle is big:
//               180 to 2048 pixels in x or y, a few up to 4095 pixels (the largest box
//               that 16-bit vertices allow). Above 180 pixels, the products of the edge
//               function have more than 24 bits. The CPU GS rounds them (float), thus an
//               exact integer rule gives other pixels near the edges.
//               The testbench has a map of 1024 x 1024 pixels and a time limit of 360000
//               clocks for each triangle. Thus the scissor box is a window of the big
//               triangle in 0 .. 1023, and the window has at most 120000 pixels.
//               Most windows are small and in any place of the big box (near an edge, at
//               a vertex, far from all vertices). The vertices and the offset are chosen
//               such that the vertices stay in 16 bits: with the offset, positions are
//               negative or near 4095 pixels.
//               Types: 0 random, 1 integer vertices (ties), 2 half pixel, 3 long thin
//               sliver, 4 zero area (long lattice line), 5 equal vertices, 7 right
//               triangle on the pixel grid, 8 border at pixel positions, 10 quarter
//               pixel, 11 random with the window on an edge, 12 shared edge pair,
//               13 a lattice point P very near an edge (cross product of 1 to 3 units),
//               14 three points near one line through P (float area 0, exact area not 0),
//               15 a sliver of 3 to 7 units of area with P inside (edge values 1 to 3 units).
//               Types 13 to 15 are made for the rounding: half of the triangles. The
//               program prints the number of pixels where an exact integer rule (no
//               rounding) is not the CPU GS: this shows the strength of the vectors.
//               The frame is PSMCT32, FBP 0, FBW 16 (1024 pixels). Method as in
//               tri_vectors.cpp (two runs with pattern A and B, they must agree).
//               Text format of OUT: as tri_vectors.cpp. Exit code 1 if the runs differ.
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
#include <set>
#include <vector>

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr int kFbw = 16;           // frame width in units of 64 pixels (1024 pixels)
constexpr int kMaxLine = 1023;     // last line and column of the testbench map

u64 scissor_of(u32 x0, u32 x1, u32 y0, u32 y1) {
    return (x0 & 0x7FFu) | (static_cast<u64>(x1 & 0x7FFu) << 16) | (static_cast<u64>(y0 & 0x7FFu) << 32) | (static_cast<u64>(y1 & 0x7FFu) << 48);
}

struct Pt { int x, y; };   // 1/16 pixel relative to the offset

struct Tri {
    u32 ctx = 0;
    u64 xyoffset = 0, scissor = 0, xyz[3] = {}, rgbaq[3] = {};
    u32 scanmsk = 0;
};

struct Generator {
    std::mt19937 rng;
    std::FILE *out;
    u32 failed = 0;
    u64 vectors = 0, empty = 0, pixels = 0, pair_overlap = 0, pairs = 0, big = 0;
    u64 types[16] = {};
    u64 diff_types[16] = {};   // the same for each type
    u64 exact_diff = 0;   // pixels where the exact integer rule is not the CPU GS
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
        write(0x47 + c, 0);                   // TEST: no alpha, destination alpha or Z test
        write(0x4A + c, 0);                   // FBA
        write(0x22, t.scanmsk);
        write(0x00, 3u | (c << 9));           // PRIM: TRIANGLE, IIP = 0, no TME, FGE, ABE (clears the queue)
        for (int i = 0; i < 3; ++i) {
            write(0x01, t.rgbaq[i]);
            write(0x05, t.xyz[i]);            // the third XYZ2 kicks the draw
        }
    }

    // number of pixels of the window where the exact integer rule (area and edge values without rounding) is not the CPU GS
    template <class P>
    u64 exact_rule_diff(const Tri &t, const P *list, std::size_t n, int x0, int x1, int y0, int y1) {
        using i128 = __int128;
        const auto rel = [&](u64 v, u64 o) { return static_cast<int>(v & 0xFFFFu) - static_cast<int>(o & 0xFFFFu); };
        i128 vx[3], vy[3];
        for (int i = 0; i < 3; ++i) { vx[i] = rel(t.xyz[i], t.xyoffset); vy[i] = rel(t.xyz[i] >> 16, t.xyoffset >> 32); }
        const i128 area = (vx[1] - vx[0]) * (vy[2] - vy[0]) - (vx[2] - vx[0]) * (vy[1] - vy[0]);
        std::set<u64> in;
        for (std::size_t k = 0; k < n; ++k) in.insert(static_cast<u64>(list[k].y) << 32 | static_cast<u32>(list[k].x));
        u64 diff = 0;
        const int sg = area < 0 ? -1 : 1;
        const auto tie = [](i128 gx, i128 gy) { return gx > 0 || (gx == 0 && gy > 0); };
        for (int y = y0; y <= y1; ++y)
            for (int x = x0; x <= x1; ++x) {
                bool ok = area != 0;
                // box and scissor
                const i128 px = static_cast<i128>(x) * 16, py = static_cast<i128>(y) * 16;
                const i128 mnx = std::min({vx[0], vx[1], vx[2]}), mxx = std::max({vx[0], vx[1], vx[2]}), mny = std::min({vy[0], vy[1], vy[2]}), mxy = std::max({vy[0], vy[1], vy[2]});
                if (px < ((mnx + 15) >> 4) * 16 || px > ((mxx + 15) >> 4) * 16 - 16 || py < ((mny + 15) >> 4) * 16 || py > ((mxy + 15) >> 4) * 16 - 16) ok = false;
                if (x < static_cast<int>(t.scissor & 0x7FF) || x > static_cast<int>(t.scissor >> 16 & 0x7FF) || y < static_cast<int>(t.scissor >> 32 & 0x7FF) || y > static_cast<int>(t.scissor >> 48 & 0x7FF)) ok = false;
                if (ok && ((t.scanmsk == 2 && (y & 1) == 0) || (t.scanmsk == 3 && (y & 1) == 1))) ok = false;
                if (ok) {
                    const i128 e0 = (vx[1] - px) * (vy[2] - py) - (vx[2] - px) * (vy[1] - py);
                    const i128 e1 = (vx[2] - px) * (vy[0] - py) - (vx[0] - px) * (vy[2] - py);
                    const i128 e2 = (vx[0] - px) * (vy[1] - py) - (vx[1] - px) * (vy[0] - py);
                    const auto edge_in = [&](i128 e, i128 gx, i128 gy) { return e * sg > 0 || (e == 0 && tie(gx * sg, gy * sg)); };
                    ok = edge_in(e0, vy[1] - vy[2], vx[2] - vx[1]) && edge_in(e1, vy[2] - vy[0], vx[0] - vx[2]) && edge_in(e2, vy[0] - vy[1], vx[1] - vx[0]);
                }
                if (ok != (in.count(static_cast<u64>(y) << 32 | static_cast<u32>(x)) != 0)) ++diff;
            }
        return diff;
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
                for (int x = x0; x <= x1; ++x) ps2::gs::write_pixel(0, 0, kFbw, static_cast<u32>(x), static_cast<u32>(y), v);
        };
        const auto grab = [&](std::vector<std::uint32_t> &v) {
            v.clear();
            for (int y = y0; y <= y1; ++y)
                for (int x = x0; x <= x1; ++x) v.push_back(ps2::gs::read_pixel(0, 0, kFbw, static_cast<u32>(x), static_cast<u32>(y)));
        };
        std::vector<std::uint32_t> ra, rb;
        fill(0x00000000u); draw(t); grab(ra);
        fill(0xFFFFFFFFu); draw(t); grab(rb);
        struct P { int x, y; u32 v; };
        std::vector<P> list;
        std::size_t k = 0;
        for (int y = y0; y <= y1; ++y)
            for (int x = x0; x <= x1; ++x, ++k) {
                if (ra[k] == 0u && rb[k] == 0xFFFFFFFFu) continue;
                if (ra[k] != rb[k]) {
                    if (++failed <= 10) std::fprintf(stderr, "MISMATCH vector %llu: pixel %d,%d is %08X in run A, %08X in run B\n", static_cast<unsigned long long>(vectors), x, y, ra[k], rb[k]);
                    continue;
                }
                list.push_back({x, y, ra[k]});
            }
        exact_diff += exact_rule_diff(t, list.data(), list.size(), x0, x1, y0, y1);
        std::fprintf(out, "T %016llX %016llX %u %016llX %016llX %016llX %016llX %zu\n", static_cast<unsigned long long>(t.xyoffset), static_cast<unsigned long long>(t.scissor),
                     t.scanmsk, static_cast<unsigned long long>(t.xyz[0]), static_cast<unsigned long long>(t.xyz[1]), static_cast<unsigned long long>(t.xyz[2]),
                     static_cast<unsigned long long>(t.rgbaq[2]), list.size());
        for (const auto &p : list) std::fprintf(out, "P %d %d %08X\n", p.x, p.y, p.v);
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

    // Build a triangle from three points (1/16 pixel after the offset). The offset is chosen such that
    // the 16-bit vertices stay valid. The kinds of offset: random, lowest vertex at 0, highest at 65535.
    Tri make(const Pt p[3], u64 scissor, u32 scanmsk) {
        Tri t;
        t.ctx = rnd(0, 1);
        int mnx = p[0].x, mxx = p[0].x, mny = p[0].y, mxy = p[0].y;
        for (int i = 1; i < 3; ++i) { mnx = std::min(mnx, p[i].x); mxx = std::max(mxx, p[i].x); mny = std::min(mny, p[i].y); mxy = std::max(mxy, p[i].y); }
        const auto pick = [&](int mn, int mx) {
            const int lo = std::max(0, -mn), hi = std::min(0xFFFF, 0xFFFF - mx);
            if (hi < lo) throw 1;   // the box does not fit in 16 bits: the caller draws a new triangle
            const u32 k = rnd(0, 9);
            if (k == 0) return static_cast<u32>(lo);
            if (k == 1) return static_cast<u32>(hi);
            return static_cast<u32>(srnd(lo, hi));
        };
        const u32 ofx = pick(mnx, mxx), ofy = pick(mny, mxy);
        t.xyoffset = ofx | static_cast<u64>(ofy) << 32 | static_cast<u64>(rnd(0, 0xFFFF)) << 16 | static_cast<u64>(rnd(0, 0xFFFF)) << 48;
        t.scissor = scissor;
        t.scanmsk = scanmsk;
        for (int i = 0; i < 3; ++i) {
            const int X = static_cast<int>(ofx) + p[i].x, Y = static_cast<int>(ofy) + p[i].y;
            t.xyz[i] = static_cast<u32>(X) | static_cast<u64>(Y) << 16 | static_cast<u64>(rng()) << 32;
            t.rgbaq[i] = static_cast<u64>(rng()) | static_cast<u64>(rng()) << 32;
        }
        return t;
    }

    // Size of the window (scissor box): 65 percent tiny, 31 percent small, 4 percent large
    void window_size(u32 &w, u32 &h) {
        const u32 k = rnd(0, 99);
        if (k < 65) { w = rnd(1, 40); h = rnd(1, 40); }
        else if (k < 96) { w = rnd(20, 200); h = rnd(20, 100); }
        else if (k < 98) { w = 150; h = 350; }
        else { w = rnd(100, 400); h = rnd(100, 300); }
    }

    // Offset e (1/16 pixel) such that the cross product of e and d = P - A is a small multiple of gcd(dx, dy), not 0
    // (zero_ok: it may be 0). Then B = A + m d + e is nearly on the line through A and P: the distance of P from
    // the line AB is about 1 / |AB|. The solution of ex dy - ey dx = k gcd is from the extended Euclid algorithm.
    Pt tiny_offset(Pt a, Pt pp, bool zero_ok) {
        const long long dx = pp.x - a.x, dy = pp.y - a.y;
        if (zero_ok || (dx == 0 && dy == 0)) return {0, 0};
        // ext gcd of (dy, -dx): u dy + v (-dx) = g
        long long r0 = dy, r1 = -dx, u0 = 1, u1 = 0, v0 = 0, v1 = 1;
        while (r1 != 0) {
            const long long q = r0 / r1;
            long long t = r0 - q * r1; r0 = r1; r1 = t;
            t = u0 - q * u1; u0 = u1; u1 = t;
            t = v0 - q * v1; v0 = v1; v1 = t;
        }
        if (r0 < 0) { r0 = -r0; u0 = -u0; v0 = -v0; }   // r0 = gcd, u0 dy - v0 dx = r0
        long long k = srnd(1, 3) * (chance(50) ? 1 : -1);
        return {static_cast<int>(u0 * k), static_cast<int>(v0 * k)};
    }

    // Big triangle. First the shape (vertices relative to 0), then an anchor point of the shape: near an edge
    // (60 percent), inside (20 percent), at a vertex (10 percent) or anywhere (10 percent). The shape is moved
    // such that the anchor is at a random pixel of the map, and the window (scissor box) is around that pixel.
    Tri random_tri(u32 &type) {
        for (;;) {
            try { return random_tri_once(type); } catch (int) {}
        }
    }

    Tri random_tri_once(u32 &type) {
        type = rnd(0, 23);   // 12 to 23 (50 percent): the types 13, 14 and 15
        if (type >= 12) type = 13 + (type % 3);
        // size of the box in 1/16 pixel: 180 to 2048 pixels, 12 percent up to 4095 pixels
        const u32 sz = rnd(0, 99);
        const auto big = [&]() { return sz < 12 ? srnd(16 * 1024, 16 * 4095) : srnd(16 * 180, 16 * 2048); };
        int spanx = big();
        int spany = chance(70) ? big() : srnd(16 * 180, 16 * 600);
        if (chance(20)) std::swap(spanx, spany);
        const int ox = 0, oy = 0;
        Pt p[3], near{0, 0};
        bool near_set = false;
        const auto in_box = [&]() { return Pt{ox + srnd(0, spanx), oy + srnd(0, spany)}; };
        const auto snap = [&](Pt q, int s) { return Pt{(q.x + s / 2) / s * s, (q.y + s / 2) / s * s}; };
        const auto corner = [&](int i) { return Pt{ox + ((i & 1) ? spanx : 0), oy + ((i & 2) ? spany : 0)}; };
        switch (type) {
        case 0: p[0] = corner(rnd(0, 3)); p[1] = in_box(); p[2] = corner(rnd(0, 3)); if (chance(50)) p[1] = corner(rnd(0, 3)); break;
        case 1: for (auto &q : p) q = snap(in_box(), 16); p[0] = snap(corner(0), 16); p[1] = snap(corner(3), 16); break;
        case 2: for (auto &q : p) q = snap(in_box(), 8); p[0] = snap(corner(0), 8); p[1] = snap(corner(3), 8); break;
        case 3: {
            p[0] = corner(0); p[1] = corner(3);
            const int m = srnd(1, 7), n = srnd(m + 1, 9);
            p[2] = {p[0].x + (p[1].x - p[0].x) * m / n, p[0].y + (p[1].y - p[0].y) * m / n};
            if (chance(70)) { p[2].x += srnd(-2, 2); p[2].y += srnd(-2, 2); }
            break;
        }
        case 4: {
            p[0] = snap(corner(0), 16);
            const int k = srnd(1, 3);
            Pt d{srnd(-k, k) * (spanx / 3 / 16) * 16 / k, srnd(-k, k) * (spany / 3 / 16) * 16 / k};
            if (d.x == 0 && d.y == 0) d.x = 16 * 100;
            p[1] = {p[0].x + d.x, p[0].y + d.y};
            p[2] = {p[0].x + 2 * d.x, p[0].y + 2 * d.y};
            if (chance(50)) std::swap(p[0], p[1]);
            break;
        }
        case 5: p[0] = corner(rnd(0, 3)); p[1] = p[0]; p[2] = chance(50) ? p[0] : corner(rnd(0, 3)); if (chance(50)) std::swap(p[1], p[2]); break;
        case 6: p[0] = corner(rnd(0, 3)); p[1] = in_box(); p[2] = in_box(); break;
        case 7: {
            const Pt a = snap(corner(rnd(0, 3)), 16);
            const int w = srnd(180, 2048) * 16 * (chance(50) ? 1 : -1), h = srnd(180, 2048) * 16 * (chance(50) ? 1 : -1);
            p[0] = a; p[1] = {a.x + w, a.y}; p[2] = {a.x, a.y + h};
            break;
        }
        case 8: {
            const Pt a = snap(corner(rnd(0, 3)), 16);
            p[0] = a; p[1] = {a.x + srnd(180, 1500) * 16, a.y + srnd(-200, 1500) * 16}; p[2] = {a.x + srnd(-500, 800) * 16, a.y + srnd(180, 1500) * 16};
            break;
        }
        case 10: for (auto &q : p) q = snap(in_box(), 4); p[0] = snap(corner(1), 4); p[1] = snap(corner(2), 4); break;
        case 13: {   // a lattice point P near the edge AB: B = A + m (P - A) + e, with the smallest cross product that is not 0
            const Pt pp{(srnd(0, spanx) / 16) * 16, (srnd(0, spany) / 16) * 16};
            const Pt a = chance(80) ? corner(rnd(0, 3)) : in_box();
            const int m = srnd(2, 3);
            const Pt e = tiny_offset(a, pp, chance(25));
            p[0] = a; p[1] = {a.x + m * (pp.x - a.x) + e.x, a.y + m * (pp.y - a.y) + e.y}; p[2] = in_box();
            if (chance(50)) std::swap(p[1], p[2]);
            if (chance(50)) std::swap(p[0], p[1]);
            near = pp;
            near_set = true;
            break;
        }
        case 14: {   // three points near one line through a lattice point P: the float area is 0 or tiny
            const Pt pp{(srnd(0, spanx) / 16) * 16, (srnd(0, spany) / 16) * 16};
            const Pt a = chance(80) ? corner(rnd(0, 3)) : in_box();
            const int m = srnd(2, 3), n = -srnd(1, 2);
            const Pt e1 = tiny_offset(a, pp, false), e2 = tiny_offset(a, pp, chance(20));
            p[0] = a; p[1] = {a.x + m * (pp.x - a.x) + e1.x, a.y + m * (pp.y - a.y) + e1.y};
            p[2] = {a.x + n * (pp.x - a.x) + e2.x, a.y + n * (pp.y - a.y) + e2.y};
            if (chance(50)) std::swap(p[1], p[2]);
            near = pp;
            near_set = true;
            break;
        }
        case 15: {   // a lattice point P inside a sliver of 3 to 7 units of area: the edge values are small integers
            // The vertices are P + a, P + b and P - (i a + j b), with a and b the columns of a unimodular matrix (a x b = 1),
            // so that the edge values are j, i and 1 (1/256 pixel squared). The columns have 12 to 14 bits, thus the
            // products have 24 to 29 bits and the float values round to the same number.
            long long m00 = 1, m01 = 0, m10 = 0, m11 = 1;
            const long long bound = srnd(3000, 9000);
            while (std::max(std::max(m00, m01), std::max(m10, m11)) < bound) {
                if (chance(50)) { if (chance(50)) { m00 += m01; m10 += m11; } else { m01 += m00; m11 += m10; } }
                else { if (chance(50)) { m00 += m10; m01 += m11; } else { m10 += m00; m11 += m01; } }
            }
            const int i = srnd(1, 3), j = srnd(1, 3), sx = chance(50) ? 1 : -1, sy = chance(50) ? 1 : -1;
            const Pt a{static_cast<int>(m00) * sx, static_cast<int>(m10) * sy}, b{static_cast<int>(m01) * sx, static_cast<int>(m11) * sy};
            const Pt c{-(i * a.x + j * b.x), -(i * a.y + j * b.y)};
            near = Pt{0, 0};
            near_set = true;
            p[0] = {a.x, a.y}; p[1] = {b.x, b.y}; p[2] = c;
            if (chance(50)) std::swap(p[0], p[1]);
            if (chance(50)) std::swap(p[1], p[2]);
            if (chance(30)) for (auto &q : p) std::swap(q.x, q.y);   // reflection: the area gets the other sign
            break;
        }
        default: p[0] = {ox, oy}; p[1] = {ox + spanx, oy + spany}; p[2] = in_box(); break;
        }
        // anchor point (1/16 pixel)
        int ax, ay;
        const u32 ak = rnd(0, 99);
        if (ak < 60) {
            const int i = srnd(0, 2), j = (i + srnd(1, 2)) % 3, t = srnd(0, 1000);
            ax = p[i].x + (p[j].x - p[i].x) / 1000 * t + srnd(-32, 32); ay = p[i].y + (p[j].y - p[i].y) / 1000 * t + srnd(-32, 32);
        } else if (ak < 80) {
            const int a = srnd(0, 1000), b = srnd(0, 1000 - a);
            ax = (p[0].x * a + p[1].x * b + p[2].x * (1000 - a - b)) / 1000; ay = (p[0].y * a + p[1].y * b + p[2].y * (1000 - a - b)) / 1000;
        } else if (ak < 90) {
            const int i = srnd(0, 2);
            ax = p[i].x + srnd(-16, 16); ay = p[i].y + srnd(-16, 16);
        } else {
            ax = srnd(0, spanx); ay = srnd(0, spany);
        }
        if (near_set) { ax = near.x; ay = near.y; }
        // the anchor goes to the pixel (cx, cy) of the map
        const int cx = srnd(0, kMaxLine), cy = srnd(0, kMaxLine);
        const int tx = (cx - (ax >> 4)) * 16, ty = (cy - (ay >> 4)) * 16;
        for (auto &q : p) { q.x += tx; q.y += ty; }
        u32 w, h;
        window_size(w, h);
        int sx0 = std::max(0, cx - srnd(0, static_cast<int>(w) - 1)), sy0 = std::max(0, cy - srnd(0, static_cast<int>(h) - 1));
        int sx1 = std::min<int>(kMaxLine, sx0 + static_cast<int>(w) - 1), sy1 = std::min<int>(kMaxLine, sy0 + static_cast<int>(h) - 1);
        u64 sc = scissor_of(sx0, sx1, sy0, sy1);
        if (chance(3)) sc = scissor_of(sx1, sx0 - 1 < 0 ? 0 : sx0 - 1, sy0, sy1);   // inverted: empty
        return make(p, sc, chance(85) ? 0 : rnd(1, 3));
    }

    // Two triangles with one shared edge: the parallelogram of a random big triangle
    void shared_pair() {
        u32 type;
        Tri t = random_tri(type);
        const auto rel = [&](u64 v, u64 o) { return static_cast<int>(v & 0xFFFFu) - static_cast<int>(o & 0xFFFFu); };
        Pt p[3];
        for (int i = 0; i < 3; ++i) p[i] = {rel(t.xyz[i], t.xyoffset), rel(t.xyz[i] >> 16, t.xyoffset >> 32)};
        const Pt d{p[0].x + p[1].x - p[2].x, p[0].y + p[1].y - p[2].y};   // parallelogram
        const Pt q[3] = {p[1], p[0], d};
        const u32 ofx = static_cast<u32>(t.xyoffset & 0xFFFF), ofy = static_cast<u32>((t.xyoffset >> 32) & 0xFFFF);
        const int mnx = std::min({p[0].x, p[1].x, p[2].x, d.x}), mxx = std::max({p[0].x, p[1].x, p[2].x, d.x});
        const int mny = std::min({p[0].y, p[1].y, p[2].y, d.y}), mxy = std::max({p[0].y, p[1].y, p[2].y, d.y});
        if (static_cast<int>(ofx) + mnx < 0 || static_cast<int>(ofx) + mxx > 0xFFFF || static_cast<int>(ofy) + mny < 0 || static_cast<int>(ofy) + mxy > 0xFFFF) return;
        Tri a = t, b = t;
        for (int i = 0; i < 3; ++i) {
            a.xyz[i] = (a.xyz[i] & ~0xFFFFFFFFull) | static_cast<u32>(ofx + p[i].x) | static_cast<u64>(ofy + p[i].y) << 16;
            b.xyz[i] = (b.xyz[i] & ~0xFFFFFFFFull) | static_cast<u32>(ofx + q[i].x) | static_cast<u64>(ofy + q[i].y) << 16;
        }
        a.ctx = b.ctx = 0;
        a.scanmsk = b.scanmsk = 0;
        run(a, false, true);
        run(b, true, false);
        ++types[12];
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: tri_big_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 600;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261108;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "tri_big_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    for (u32 i = 0; i < count; ++i) {
        if (i % 10 == 9) { g.shared_pair(); continue; }
        u32 type;
        const Tri t = g.random_tri(type);
        const u64 before = g.exact_diff;
        g.run(t);
        ++g.types[type];
        g.diff_types[type] += g.exact_diff - before;
    }
    std::fclose(g.out);
    std::printf("tri_big_vectors: %llu triangles (%llu without pixels), %llu pixels, %u mismatches between the two runs\n",
                static_cast<unsigned long long>(g.vectors), static_cast<unsigned long long>(g.empty), static_cast<unsigned long long>(g.pixels), g.failed);
    std::printf("tri_big_vectors: shared-edge pairs %llu, pixels written by both triangles of a pair %llu\n", static_cast<unsigned long long>(g.pairs),
                static_cast<unsigned long long>(g.pair_overlap));
    std::printf("tri_big_vectors: pixels where the exact integer rule differs from the CPU GS: %llu\n", static_cast<unsigned long long>(g.exact_diff));
    std::printf("tri_big_vectors: pixels with another result of the exact integer rule for each type:");
    for (u32 p = 0; p < 16; ++p) std::printf(" %llu", static_cast<unsigned long long>(g.diff_types[p]));
    std::printf("\n");
    std::printf("tri_big_vectors: triangles for each type (0 random, 1 integer, 2 half, 3 thin, 4 zero area, 5 equal, 6 corner, 7 right, 8 border, 10 quarter, 11 edge window, 12 pair, 13 lattice point near an edge, 14 three points near a line, 15 sliver on a lattice point):");
    for (u32 p = 0; p < 16; ++p) std::printf(" %llu", static_cast<unsigned long long>(g.types[p]));
    std::printf("\n");
    return g.failed ? 1 : 0;
}
