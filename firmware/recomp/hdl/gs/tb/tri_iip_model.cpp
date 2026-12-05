// ----------------------------------------------------------------------------------
//  Title      : Integer model of the Gouraud and Z interpolation of the CPU GS triangle
//  File       : tri_iip_model.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: The model repeats the float operations of triangle() and lerp3() in
//               runtime/src/gs/raster.cpp of ps2-native-recomp with integers only (no
//               float type in the model). Each float operation is the exact result of
//               the operation, rounded to nearest even at 24 bits (binary32) or at
//               53 bits (binary64, used for Z). A value is an integer on the grid 2^-49.
//               Float sequence of one pixel (names as in raster.cpp):
//                 area = (x1-x0)*(y2-y0) - (x2-x0)*(y1-y0)         float, exact in the domain
//                 inv  = 1.0f / area                               float, RN24 of 256 / A
//                 e0   = (x1-px)*(y2-py) - (x2-px)*(y1-py)         float, exact in the domain
//                 e1   = (x2-px)*(y0-py) - (x0-px)*(y2-py)
//                 w0   = e0 * inv                                  float, RN24
//                 w1   = e1 * inv                                  float, RN24
//                 w2   = 1.0f - w0 - w1                            float, RN24 after each minus
//                 colour: ((a + (b-a)*w1) + (c-a)*w2)              float, RN24 after each operation
//                 Z:      ((a + (b-a)*w1) + (c-a)*w2)              double, RN53 after each operation
//                 pixel:  (int)colour (cut toward zero), then & 0xFF
//                         (uint32_t)clamp(Z, 0, 0xFFFFFFFF) (cut toward zero)
//               Domain: the box of the vertices is not larger than 180 pixels. Then the
//               products of e and area have 24 bits or less and are exact in float.
//               Self test (compile with -DTRI_IIP_SELFTEST): compares the model with the
//               float code of the CPU GS on random pixels and counts the mismatches.
//               The mutation flags (g_mut) are for the sensitivity test of the testbench.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#ifndef TRI_IIP_MODEL_INCLUDED
#define TRI_IIP_MODEL_INCLUDED
#include <cstdint>
#include <cstdio>
#include <cstdlib>

namespace triiip {

using i128 = __int128;
using u128 = unsigned __int128;

// mutation flags: 1 no rounding after the multiply, 2 w2 as exact integer, 4 reciprocal cut instead of rounded
inline int g_mut = 0;

struct Vtx {
    int x, y;          // position in 1/16 pixel after the offset
    std::uint8_t c[4]; // R, G, B, A
    std::uint32_t z;
};

struct Setup {
    bool ok = false;   // area is not 0 and the vertices are inside the domain
    std::int64_t area = 0;   // in 1/256 pixel squared
    i128 inv = 0;      // 1.0f / area, integer on the grid 2^-41, with sign
};

struct Pixel {
    std::uint32_t rgba, z;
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

inline i128 rnm(i128 v, int bits) {   // rounding after a multiply
    return (g_mut & 1) ? v : rn(v, bits);
}

inline Setup make_setup(const Vtx *v) {
    Setup s;
    const std::int64_t a = static_cast<std::int64_t>(v[1].x - v[0].x) * (v[2].y - v[0].y) - static_cast<std::int64_t>(v[2].x - v[0].x) * (v[1].y - v[0].y);
    s.area = a;
    if (a == 0) return s;
    const std::int64_t m = a < 0 ? -a : a;
    // domain: the box of the vertices is at most 180 pixels (2880 in 1/16 pixel) in x and in y
    int mnx = v[0].x, mxx = v[0].x, mny = v[0].y, mxy = v[0].y;
    for (int i = 1; i < 3; ++i) {
        mnx = v[i].x < mnx ? v[i].x : mnx; mxx = v[i].x > mxx ? v[i].x : mxx;
        mny = v[i].y < mny ? v[i].y : mny; mxy = v[i].y > mxy ? v[i].y : mxy;
    }
    if (mxx - mnx > 2880 || mxy - mny > 2880) return s;
    const u128 num = static_cast<u128>(1) << 49;
    const u128 q = num / static_cast<u128>(m);
    const u128 r = num % static_cast<u128>(m);
    u128 res;
    if (g_mut & 4) res = q;
    else res = rn_mag((q << 1) | (r != 0 ? 1u : 0u), 24) >> 1;
    s.inv = a < 0 ? -static_cast<i128>(res) : static_cast<i128>(res);
    s.ok = true;
    return s;
}

// pixel at the sample point (x, y) in whole pixels
inline Pixel pixel(const Vtx *v, const Setup &s, int x, int y) {
    const std::int64_t px = static_cast<std::int64_t>(x) * 16, py = static_cast<std::int64_t>(y) * 16;
    const std::int64_t e0 = (v[1].x - px) * (v[2].y - py) - (v[2].x - px) * (v[1].y - py);
    const std::int64_t e1 = (v[2].x - px) * (v[0].y - py) - (v[0].x - px) * (v[2].y - py);
    const i128 one = static_cast<i128>(1) << 49;
    const i128 w0 = rn(static_cast<i128>(e0) * s.inv, 24);
    const i128 w1 = rn(static_cast<i128>(e1) * s.inv, 24);
    i128 w2;
    if (g_mut & 2) w2 = one - w0 - w1;
    else w2 = rn(rn(one - w0, 24) - w1, 24);
    std::uint32_t out = 0;
    for (int ch = 0; ch < 4; ++ch) {
        const i128 d1 = static_cast<int>(v[1].c[ch]) - static_cast<int>(v[0].c[ch]);
        const i128 d2 = static_cast<int>(v[2].c[ch]) - static_cast<int>(v[0].c[ch]);
        const i128 p1 = rnm(d1 * w1, 24);
        const i128 s1 = rn((static_cast<i128>(v[0].c[ch]) << 49) + p1, 24);
        const i128 p2 = rnm(d2 * w2, 24);
        const i128 r = rn(s1 + p2, 24);
        const int iv = static_cast<int>(r / one);   // cut toward zero
        out |= static_cast<std::uint32_t>(iv & 0xFF) << (8 * ch);
    }
    const i128 dz1 = static_cast<i128>(v[1].z) - static_cast<i128>(v[0].z);
    const i128 dz2 = static_cast<i128>(v[2].z) - static_cast<i128>(v[0].z);
    const i128 q1 = rnm(dz1 * w1, 53);
    const i128 t1 = rn((static_cast<i128>(v[0].z) << 49) + q1, 53);
    const i128 q2 = rnm(dz2 * w2, 53);
    i128 zz = rn(t1 + q2, 53);
    const i128 zmax = static_cast<i128>(0xFFFFFFFFu) << 49;
    if (zz < 0) zz = 0;
    if (zz > zmax) zz = zmax;
    return {out, static_cast<std::uint32_t>(zz >> 49)};
}

}   // namespace triiip
#endif

#ifdef TRI_IIP_SELFTEST
#include <algorithm>
#include <cmath>
#include <random>

// Float reference: the expressions of raster.cpp (triangle, lerp3), same order of operations.
namespace ref {
struct A { float r, g, b, a; double z; };
static A lerp3(const A &a, const A &b, const A &c, float wb, float wc) {
    A r;
    r.r = a.r + (b.r - a.r) * wb + (c.r - a.r) * wc;
    r.g = a.g + (b.g - a.g) * wb + (c.g - a.g) * wc;
    r.b = a.b + (b.b - a.b) * wb + (c.b - a.b) * wc;
    r.a = a.a + (b.a - a.a) * wb + (c.a - a.a) * wc;
    r.z = a.z + (b.z - a.z) * wb + (c.z - a.z) * wc;
    return r;
}
}   // namespace ref

int main(int argc, char **argv) {
    using namespace triiip;
    const std::uint64_t want = argc > 1 ? std::strtoull(argv[1], nullptr, 10) : 1000000;
    const unsigned seed = argc > 2 ? static_cast<unsigned>(std::strtoul(argv[2], nullptr, 10)) : 1;
    std::mt19937 rng(seed);
    const auto rnd = [&](int lo, int hi) { return std::uniform_int_distribution<int>(lo, hi)(rng); };
    std::uint64_t pixels = 0, mism = 0, tris = 0, skipped = 0, mm[8] = {};
    std::uint64_t sens[8] = {};
    while (pixels < want) {
        // vertices: box of at most 180 pixels, any position, offset from 8000 to 40000
        const int span = rnd(0, 9) == 0 ? rnd(1, 24) : rnd(16, 180 * 16);
        const int ofx = rnd(8000, 40000), ofy = rnd(8000, 40000);
        const int bx = rnd(-200 * 16, 300 * 16), by = rnd(-200 * 16, 300 * 16);
        Vtx v[3];
        const int kind = rnd(0, 5);
        for (int i = 0; i < 3; ++i) {
            v[i].x = bx + rnd(0, span);
            v[i].y = by + rnd(0, span);
            if (kind == 1) { v[i].x = (v[i].x + 8) / 16 * 16; v[i].y = (v[i].y + 8) / 16 * 16; }
            for (int c = 0; c < 4; ++c) {
                const int m = rnd(0, 3);
                v[i].c[c] = static_cast<std::uint8_t>(m == 0 ? 0 : m == 1 ? 255 : rnd(0, 255));
            }
            const int zm = rnd(0, 4);
            v[i].z = zm == 0 ? 0u : zm == 1 ? 0xFFFFFFFFu : zm == 2 ? static_cast<std::uint32_t>(rnd(0, 255)) : static_cast<std::uint32_t>(rng());
        }
        // float setup, as in triangle(): the positions come from X, Y and the offset
        float xf[3], yf[3];
        for (int i = 0; i < 3; ++i) {
            xf[i] = (static_cast<float>(static_cast<std::uint32_t>(ofx + v[i].x)) - static_cast<float>(ofx)) / 16.0f;
            yf[i] = (static_cast<float>(static_cast<std::uint32_t>(ofy + v[i].y)) - static_cast<float>(ofy)) / 16.0f;
        }
        const float area = (xf[1] - xf[0]) * (yf[2] - yf[0]) - (xf[2] - xf[0]) * (yf[1] - yf[0]);
        if (area == 0.0f) continue;
        const Setup s = make_setup(v);
        if (!s.ok) { ++skipped; continue; }
        ++tris;
        const float inv = 1.0f / area;
        const float sg = area > 0.0f ? 1.0f : -1.0f;
        const int minx = static_cast<int>(std::ceil(std::min({xf[0], xf[1], xf[2]}))), maxx = static_cast<int>(std::ceil(std::max({xf[0], xf[1], xf[2]}))) - 1;
        const int miny = static_cast<int>(std::ceil(std::min({yf[0], yf[1], yf[2]}))), maxy = static_cast<int>(std::ceil(std::max({yf[0], yf[1], yf[2]}))) - 1;
        if (minx > maxx || miny > maxy) continue;
        ref::A a0{float(v[0].c[0]), float(v[0].c[1]), float(v[0].c[2]), float(v[0].c[3]), double(v[0].z)};
        ref::A a1{float(v[1].c[0]), float(v[1].c[1]), float(v[1].c[2]), float(v[1].c[3]), double(v[1].z)};
        ref::A a2{float(v[2].c[0]), float(v[2].c[1]), float(v[2].c[2]), float(v[2].c[3]), double(v[2].z)};
        const auto edge_in = [](float e, float gx, float gy) { return e > 0.0f || (e == 0.0f && (gx > 0.0f || (gx == 0.0f && gy > 0.0f))); };
        const int step = std::max(1, (maxx - minx + 1) * (maxy - miny + 1) / 64);   // about 64 pixels per triangle
        int n = 0;
        for (int y = miny; y <= maxy; ++y)
            for (int x = minx; x <= maxx; ++x) {
                if ((n++ % step) != 0 && step > 1) continue;
                const float px = static_cast<float>(x), py = static_cast<float>(y);
                const float e0 = (xf[1] - px) * (yf[2] - py) - (xf[2] - px) * (yf[1] - py);
                const float e1 = (xf[2] - px) * (yf[0] - py) - (xf[0] - px) * (yf[2] - py);
                const float e2 = (xf[0] - px) * (yf[1] - py) - (xf[1] - px) * (yf[0] - py);
                if (!edge_in(e0 * sg, (yf[1] - yf[2]) * sg, (xf[2] - xf[1]) * sg) || !edge_in(e1 * sg, (yf[2] - yf[0]) * sg, (xf[0] - xf[2]) * sg) ||
                    !edge_in(e2 * sg, (yf[0] - yf[1]) * sg, (xf[1] - xf[0]) * sg))
                    continue;
                const float w0 = e0 * inv;
                const float w1 = e1 * inv;
                const float w2 = 1.0f - w0 - w1;
                (void)w0;
                const ref::A r = ref::lerp3(a0, a1, a2, w1, w2);
                std::uint32_t rgba = 0;
                const int ri[4] = {static_cast<int>(r.r), static_cast<int>(r.g), static_cast<int>(r.b), static_cast<int>(r.a)};
                for (int c = 0; c < 4; ++c) rgba |= static_cast<std::uint32_t>(ri[c] & 0xFF) << (8 * c);
                const double zf = std::clamp(r.z, 0.0, 4294967295.0);
                const std::uint32_t z = static_cast<std::uint32_t>(zf);
                const Pixel m = pixel(v, s, x, y);
                ++pixels;
                if (m.rgba != rgba || m.z != z) {
                    if (++mism <= 10) std::printf("MISMATCH pixel %d,%d: float %08X z %08X, model %08X z %08X\n", x, y, rgba, z, m.rgba, m.z);
                }
                // sensitivity of the mutations
                for (int k = 1; k <= 4; k <<= 1) {
                    g_mut = k;
                    Setup sm = make_setup(v);
                    const Pixel p = pixel(v, sm, x, y);
                    g_mut = 0;
                    if (p.rgba != rgba) ++sens[k];
                    if (p.z != z) ++mm[k];
                }
            }
    }
    std::printf("tri_iip_model: %llu triangles (%llu outside the domain), %llu pixels, %llu mismatches (seed %u)\n", static_cast<unsigned long long>(tris),
                static_cast<unsigned long long>(skipped), static_cast<unsigned long long>(pixels), static_cast<unsigned long long>(mism), seed);
    const char *name[5] = {"", "no rounding after multiply", "w2 exact", "", "reciprocal cut"};
    for (int k = 1; k <= 4; k <<= 1)
        std::printf("tri_iip_model: mutation %d (%s): %llu pixels with another colour, %llu with another Z\n", k, name[k], static_cast<unsigned long long>(sens[k]),
                    static_cast<unsigned long long>(mm[k]));
    return mism ? 1 : 0;
}
#endif
