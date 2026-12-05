// ----------------------------------------------------------------------------------
//  Title      : Test vectors of big Gouraud triangles for gs_tri_iip.vhd from the CPU GS
//  File       : tri_iip_big_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: tri_iip_big_vectors OUT [COUNT] [SEED]
//               The same as tri_iip_vectors.cpp (IIP = 1 for 85 percent, colour and Z from
//               the CPU GS through ps2::gs::write), with the big boxes of
//               tri_big_vectors.cpp: 180 to 2048 pixels, a few up to 4095 pixels. See
//               tri_big_vectors.cpp for the types, the window (scissor box) and the vertex
//               rules. The frame is PSMCT32 (FBP 0, FBW 16), the Z buffer is PSMZ32 (ZBP 256),
//               thus the map has the lines 0 to 511 (the window is in 0 .. 511 in y).
//               Model check: each pixel is also computed with an integer model that repeats
//               the float steps for any box size: the products and the differences of the
//               edge values are rounded to 24 bits, as float does. The model is in this file.
//               The program counts the mismatches (colour and Z) of the model.
//               Text format of OUT: as tri_iip_vectors.cpp.
//               Exit code 1 if the runs differ or if the model does not agree.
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

namespace triiipbig {

using i128 = __int128;
using u128 = unsigned __int128;

struct Vtx {
    int x, y;          // position in 1/16 pixel after the offset
    std::uint8_t c[4]; // R, G, B, A
    std::uint32_t z;
};

struct Pixel {
    std::uint32_t rgba, z;
    bool inside;
};

// round to nearest even at "bits" significant bits
inline u128 rn_mag(u128 v, int bits) {
    int p = -1;
    for (int k = 127; k >= 0; --k)
        if ((v >> k) & 1u) { p = k; break; }
    if (p < bits) return v;
    const int sh = p - (bits - 1);
    u128 q = v >> sh;
    const bool guard = (v >> (sh - 1)) & 1u;
    const bool below = (v & ((static_cast<u128>(1) << (sh - 1)) - 1)) != 0;
    if (guard && (below || (q & 1u))) ++q;
    return q << sh;
}

inline i128 rn(i128 v, int bits) {
    if (v < 0) return -static_cast<i128>(rn_mag(static_cast<u128>(-v), bits));
    return static_cast<i128>(rn_mag(static_cast<u128>(v), bits));
}

constexpr int kG = 57;   // grid of the weights, colours and Z: 2^-57

struct Setup {
    bool ok = false;     // the float area is not 0
    i128 area = 0;       // float area in 1/256 pixel squared (an integer with 24 significant bits)
    i128 inv = 0;        // 1.0f / area on the grid 2^-49, with sign
    i128 ra[3], rb[3];   // not used
};

// The float products and differences of the CPU GS, each rounded to 24 bits (the values are integers in 1/256)
inline i128 prod(i128 a, i128 b) { return rn(a * b, 24); }

inline Setup make_setup(const Vtx *v) {
    Setup s;
    const i128 ma = prod(v[1].x - v[0].x, v[2].y - v[0].y), mb = prod(v[2].x - v[0].x, v[1].y - v[0].y);
    s.area = rn(ma - mb, 24);
    if (s.area == 0) return s;
    const u128 m = static_cast<u128>(s.area < 0 ? -s.area : s.area);
    const u128 num = static_cast<u128>(1) << 57;   // inv = 256 / area, on the grid 2^-49: 2^57 / area
    const u128 q = num / m, r = num % m;
    // round to 24 bits with the remainder as a sticky bit: scale by 2 and add a sticky bit
    const u128 res = rn_mag((q << 1) | (r != 0 ? 1u : 0u), 24) >> 1;
    s.inv = s.area < 0 ? -static_cast<i128>(res) : static_cast<i128>(res);
    s.ok = true;
    return s;
}

// the three edge values of the float code at the sample point (x, y) in whole pixels (integers in 1/256)
inline void edges(const Vtx *v, int x, int y, i128 *e) {
    const i128 px = static_cast<i128>(x) * 16, py = static_cast<i128>(y) * 16;
    e[0] = rn(prod(v[1].x - px, v[2].y - py) - prod(v[2].x - px, v[1].y - py), 24);
    e[1] = rn(prod(v[2].x - px, v[0].y - py) - prod(v[0].x - px, v[2].y - py), 24);
    e[2] = rn(prod(v[0].x - px, v[1].y - py) - prod(v[1].x - px, v[0].y - py), 24);
}

// pixel at the sample point (x, y): colour and Z from the float steps of triangle() and lerp3()
inline Pixel pixel(const Vtx *v, const Setup &s, int x, int y) {
    i128 e[3];
    edges(v, x, y, e);
    const i128 one = static_cast<i128>(1) << kG;
    const i128 w0 = rn(e[0] * s.inv, 24);
    const i128 w1 = rn(e[1] * s.inv, 24);
    const i128 w2 = rn(rn(one - w0, 24) - w1, 24);
    std::uint32_t out = 0;
    for (int ch = 0; ch < 4; ++ch) {
        const i128 d1 = static_cast<int>(v[1].c[ch]) - static_cast<int>(v[0].c[ch]);
        const i128 d2 = static_cast<int>(v[2].c[ch]) - static_cast<int>(v[0].c[ch]);
        const i128 p1 = rn(d1 * w1, 24);
        const i128 s1 = rn((static_cast<i128>(v[0].c[ch]) << kG) + p1, 24);
        const i128 p2 = rn(d2 * w2, 24);
        const i128 r = rn(s1 + p2, 24);
        const int iv = static_cast<int>(r / one);   // cut toward zero
        out |= static_cast<std::uint32_t>(iv & 0xFF) << (8 * ch);
    }
    const i128 dz1 = static_cast<i128>(v[1].z) - static_cast<i128>(v[0].z);
    const i128 dz2 = static_cast<i128>(v[2].z) - static_cast<i128>(v[0].z);
    const i128 q1 = rn(dz1 * w1, 53);
    const i128 t1 = rn((static_cast<i128>(v[0].z) << kG) + q1, 53);
    const i128 q2 = rn(dz2 * w2, 53);
    i128 zz = rn(t1 + q2, 53);
    const i128 zmax = static_cast<i128>(0xFFFFFFFFu) << kG;
    if (zz < 0) zz = 0;
    if (zz > zmax) zz = zmax;
    return {out, static_cast<std::uint32_t>(zz >> kG), true};
}

}   // namespace triiipbig

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr int kFbw = 16;           // frame width in units of 64 pixels (1024 pixels)
constexpr int kMaxCol = 1023;      // last column of the testbench map
constexpr int kMaxLine = 511;      // last line (the Z buffer starts at word 524288)
constexpr u32 kZbp = 256;          // Z buffer base in units of 2048 words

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
        write(0x4E + c, kZbp);                // ZBUF: ZBP 256, PSMZ32, Z write enabled
        write(0x47 + c, (1u << 16) | (1u << 17));   // TEST: ZTE = 1, ZTST = ALWAYS, no alpha or destination alpha test
        write(0x4A + c, 0);                   // FBA
        write(0x22, t.scanmsk);
        write(0x00, 3u | (t.iip << 3) | (c << 9));   // PRIM: TRIANGLE, IIP, no TME, FGE, ABE (clears the queue)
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
        triiipbig::Vtx mv[3];
        for (int i = 0; i < 3; ++i) {
            mv[i].x = rel(t.xyz[i], t.xyoffset);
            mv[i].y = rel(t.xyz[i] >> 16, t.xyoffset >> 32);
            for (int c = 0; c < 4; ++c) mv[i].c[c] = static_cast<std::uint8_t>(t.rgbaq[i] >> (8 * c));
            mv[i].z = static_cast<u32>(t.xyz[i] >> 32);
        }
        if (!t.iip)
            for (int i = 0; i < 3; ++i)
                for (int c = 0; c < 4; ++c) mv[i].c[c] = static_cast<std::uint8_t>(t.rgbaq[2] >> (8 * c));
        const triiipbig::Setup ms = triiipbig::make_setup(mv);
        if (!list.empty() && !ms.ok) { ++model_bad; if (model_bad <= 10) std::fprintf(stderr, "MODEL vector %llu: pixels but no setup\n", static_cast<unsigned long long>(vectors)); }
        else
            for (const auto &p : list) {
                const triiipbig::Pixel q = triiipbig::pixel(mv, ms, p.x, p.y);
                if (q.rgba != p.v || q.z != p.z) {
                    ++model_bad;
                    if (model_bad <= 10) std::fprintf(stderr, "MODEL vector %llu: pixel %d,%d CPU GS %08X z %08X, model %08X z %08X\n", static_cast<unsigned long long>(vectors), p.x, p.y, p.v, p.z, q.rgba, q.z);
                }
            }
        if (t.iip) ++iip_tri;
        exact_diff += exact_rule_diff(t, list.data(), list.size(), x0, x1, y0, y1);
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
        t.iip = chance(85) ? 1 : 0;
        for (int i = 0; i < 3; ++i) {
            const int X = static_cast<int>(ofx) + p[i].x, Y = static_cast<int>(ofy) + p[i].y;
            t.xyz[i] = static_cast<u32>(X) | static_cast<u64>(Y) << 16 | static_cast<u64>(pick_z()) << 32;
            t.rgbaq[i] = static_cast<u64>(pick_rgba()) | static_cast<u64>(rng()) << 32;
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
        const int cx = srnd(0, kMaxCol), cy = srnd(0, kMaxLine);
        const int tx = (cx - (ax >> 4)) * 16, ty = (cy - (ay >> 4)) * 16;
        for (auto &q : p) { q.x += tx; q.y += ty; }
        u32 w, h;
        window_size(w, h);
        int sx0 = std::max(0, cx - srnd(0, static_cast<int>(w) - 1)), sy0 = std::max(0, cy - srnd(0, static_cast<int>(h) - 1));
        int sx1 = std::min<int>(kMaxCol, sx0 + static_cast<int>(w) - 1), sy1 = std::min<int>(kMaxLine, sy0 + static_cast<int>(h) - 1);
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
        std::fprintf(stderr, "usage: tri_iip_big_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 600;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261108;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "tri_iip_big_vectors: cannot write %s\n", argv[1]);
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
    std::printf("tri_iip_big_vectors: %llu triangles (%llu IIP 1, %llu without pixels), %llu pixels, %u mismatches between the two runs, %llu mismatches of the integer model\n",
                static_cast<unsigned long long>(g.vectors), static_cast<unsigned long long>(g.iip_tri), static_cast<unsigned long long>(g.empty), static_cast<unsigned long long>(g.pixels), g.failed, static_cast<unsigned long long>(g.model_bad));
    std::printf("tri_iip_big_vectors: shared-edge pairs %llu, pixels written by both triangles of a pair %llu\n", static_cast<unsigned long long>(g.pairs),
                static_cast<unsigned long long>(g.pair_overlap));
    std::printf("tri_iip_big_vectors: pixels where the exact integer rule differs from the CPU GS: %llu\n", static_cast<unsigned long long>(g.exact_diff));
    std::printf("tri_iip_big_vectors: pixels with another result of the exact integer rule for each type:");
    for (u32 p = 0; p < 16; ++p) std::printf(" %llu", static_cast<unsigned long long>(g.diff_types[p]));
    std::printf("\n");
    std::printf("tri_iip_big_vectors: triangles for each type (0 random, 1 integer, 2 half, 3 thin, 4 zero area, 5 equal, 6 corner, 7 right, 8 border, 10 quarter, 11 edge window, 12 pair, 13 lattice point near an edge, 14 three points near a line, 15 sliver on a lattice point):");
    for (u32 p = 0; p < 16; ++p) std::printf(" %llu", static_cast<unsigned long long>(g.types[p]));
    std::printf("\n");
    return (g.failed || g.model_bad) ? 1 : 0;
}
