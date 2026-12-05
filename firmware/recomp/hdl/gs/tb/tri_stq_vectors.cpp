// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_tri_stq.vhd (float model of raster.cpp, triangle)
//  File       : tri_stq_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: tri_stq_vectors OUT [COUNT] [SEED] [BIG]
//               Makes random triangles with a box of 170 pixels or less and random pixels in
//               the box. BIG = 1 makes triangles with a box of 180 to 4095 pixels (all 16-bit
//               positions and offsets, also outside of the pixel range 0 to 2047, about 1 in 4 with
//               vertices on whole pixels, thus pixels on an edge) and up to 60 pixels: most in the
//               part of the box in the range 0 to 2047, about 1 in 6 at the other end of the range
//               0 to 2047 (with a vertex near -4096, a difference vertex minus pixel then has 4096
//               pixels or more). For each pixel, the program repeats the float steps of
//               ps2::gs::raster::triangle (area, inv, e0, e1, w0, w1, w2, lerp3 of S, T, Q)
//               and of shade (u = s / 16 for FST, s / q for STQ). Compile with
//               -ffp-contract=off: the CPU GS library has no FMA instruction.
//               The program skips a pixel if one value is denormal, infinite or NaN
//               (gs_tri_stq flushes denormal numbers and does not handle infinity).
//               Text format (lines that start with # are comments):
//                 T fst ofx ofy xy0 xy1 xy2 s0 t0 s1 t1 s2 t2 q0 q1 q2 uv0 uv1 uv2 npix
//                   fst, npix: decimal. All others hex, 8 digits. ofx, ofy: XYOFFSET fields.
//                   xyN = Y << 16 | X (12.4 fixed point). sN, tN, qN: float bits.
//                   uvN = V << 16 | U (14 bits each).
//                 P x y a b c d
//                   x, y decimal. a, b, c, d hex, 8 digits. FST = 1: a = floor(s) and b = floor(t),
//                   low 16 bits, c and d = the float bits of s and t (before the division by 16, the
//                   input of the bilinear filter). FST = 0: a = s / q' and b = t / q' as float bits,
//                   c = d = 0.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

namespace {

using u32 = std::uint32_t;

float bits_f(u32 b) { float f; std::memcpy(&f, &b, 4); return f; }
u32 f_bits(float f) { u32 b; std::memcpy(&b, &f, 4); return b; }

std::mt19937_64 rng;
u32 rnd(u32 n) { return static_cast<u32>(rng() % n); }

bool ok(float f) {
    const int c = std::fpclassify(f);
    return c == FP_NORMAL || c == FP_ZERO;
}

float rand_attr() {
    switch (rnd(6)) {
    case 0: return static_cast<float>(rnd(2));
    case 1: return static_cast<float>(rnd(1025));
    case 2: return 0.0f;
    case 3: return static_cast<float>(rnd(2048)) / 256.0f;
    case 4: {  // random float with a magnitude between 2^-12 and 2^14
        const int e = static_cast<int>(rnd(27)) - 12;
        const float m = 1.0f + static_cast<float>(rnd(1u << 23)) / static_cast<float>(1u << 23);
        const float v = std::ldexp(m, e);
        return rnd(4) == 0 ? -v : v;
    }
    default: return static_cast<float>(rnd(4096)) / 16.0f - 100.0f;
    }
}

float rand_q() {
    switch (rnd(7)) {
    case 0: return 1.0f;
    case 1: return 0.0f;
    case 2: return -0.0f;
    case 3: return -(0.5f + static_cast<float>(rnd(100)) / 10.0f);
    default: {
        const int e = static_cast<int>(rnd(14)) - 7;
        return std::ldexp(1.0f + static_cast<float>(rnd(1u << 23)) / static_cast<float>(1u << 23), e);
    }
    }
}

}

int main(int argc, char **argv) {
    if (argc < 2) { std::fprintf(stderr, "usage: tri_stq_vectors OUT [COUNT] [SEED] [BIG]\n"); return 2; }
    const int count = argc > 2 ? std::atoi(argv[2]) : 300;
    rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 10) : 1);
    const bool big = argc > 4 && std::atoi(argv[4]) != 0;
    std::FILE *f = std::fopen(argv[1], "w");
    if (!f) return 1;
    std::fprintf(f, "# gs_tri_stq vectors, %d triangles%s\n", count, big ? ", big boxes" : "");
    long pixels = 0;
    for (int n = 0; n < count; ++n) {
        const int fst = static_cast<int>(rnd(2));
        u32 ofx = rnd(3) == 0 ? 0 : rnd(0x8000), ofy = rnd(3) == 0 ? 0 : rnd(0x8000);
        const int span = rnd(4) == 0 ? 3 : static_cast<int>(rnd(168)) + 3;
        const int bx = static_cast<int>(rnd(1800)), by = static_cast<int>(rnd(1800));
        u32 xy[3];
        int X[3], Y[3];
        if (big) {
            // box of 180 to 4095 pixels: X and Y anywhere in the 16-bit range, the box must touch 0 to 2047
            const int bspan = rnd(4) == 0 ? 180 + static_cast<int>(rnd(3916)) : 180 + static_cast<int>(rnd(1868));
            const bool whole = rnd(4) == 0;
            // the low corner of the box: all vertices stay in the 16-bit range
            int lo_x = static_cast<int>(rnd(static_cast<u32>(65536 - bspan * 16))), lo_y = static_cast<int>(rnd(static_cast<u32>(65536 - bspan * 16)));
            if (rnd(2) == 0) { ofx = rnd(0x10000); ofy = rnd(0x10000); }   // the full range of the offset
            // about 1 in 5: a vertex near x = -4096 or y = -4096 pixels (a large offset, a small position)
            if (rnd(5) == 0) { ofx = 0xF000 + rnd(0x1000); lo_x = static_cast<int>(rnd(0x800)); }
            if (rnd(5) == 0) { ofy = 0xF000 + rnd(0x1000); lo_y = static_cast<int>(rnd(0x800)); }
            for (int i = 0; i < 3; ++i) {
                int dx = static_cast<int>(rnd(static_cast<u32>(bspan * 16))), dy = static_cast<int>(rnd(static_cast<u32>(bspan * 16)));
                if (i == 0) dx = 0;                      // the box has the full size in x or in y
                if (i == 1) { if (rnd(2)) dx = bspan * 16; else dy = bspan * 16; }
                X[i] = lo_x + dx; Y[i] = lo_y + dy;
                if (whole) { X[i] &= ~15; Y[i] &= ~15; }
            }
        }
        for (int i = 0; i < 3 && !big; ++i) {
            X[i] = (bx * 16 + static_cast<int>(rnd(static_cast<u32>(span * 16))) + static_cast<int>(ofx)) & 0xFFFF;
            Y[i] = (by * 16 + static_cast<int>(rnd(static_cast<u32>(span * 16))) + static_cast<int>(ofy)) & 0xFFFF;
            // keep the difference to the offset: recompute without the wrap
            xy[i] = (static_cast<u32>(Y[i]) << 16) | static_cast<u32>(X[i]);
        }
        for (int i = 0; i < 3 && big; ++i) {
            if (X[i] > 0xFFFF || Y[i] > 0xFFFF) { X[i] = Y[i] = -1; break; }
            xy[i] = (static_cast<u32>(Y[i]) << 16) | static_cast<u32>(X[i]);
        }
        if (big && (X[0] < 0 || X[1] < 0 || X[2] < 0 || Y[0] < 0 || Y[1] < 0 || Y[2] < 0)) { --n; continue; }
        float x[3], y[3];
        for (int i = 0; i < 3; ++i) {
            x[i] = (static_cast<float>(X[i]) - static_cast<float>(ofx)) / 16.0f;
            y[i] = (static_cast<float>(Y[i]) - static_cast<float>(ofy)) / 16.0f;
        }
        const float area = (x[1] - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (y[1] - y[0]);
        if (area == 0.0f) { --n; continue; }
        float lox = x[0], hix = x[0], loy = y[0], hiy = y[0];
        for (int i = 1; i < 3; ++i) {
            lox = std::fmin(lox, x[i]); hix = std::fmax(hix, x[i]);
            loy = std::fmin(loy, y[i]); hiy = std::fmax(hiy, y[i]);
        }
        if (!big && (lox < 0 || loy < 0 || hix > 2000 || hiy > 2000)) { --n; continue; }
        if (big && (hix < 0 || hiy < 0 || lox > 2047 || loy > 2047)) { --n; continue; }
        // attributes
        float s[3], t[3], q[3];
        u32 uv[3];
        for (int i = 0; i < 3; ++i) {
            s[i] = rand_attr(); t[i] = rand_attr(); q[i] = rand_q();
            uv[i] = (rnd(16384) << 16) | rnd(16384);
        }
        float as[3], at[3], aq[3];
        for (int i = 0; i < 3; ++i) {
            if (fst) {
                as[i] = static_cast<float>(uv[i] & 0x3FFF);
                at[i] = static_cast<float>(uv[i] >> 16);
                aq[i] = 1.0f;
            } else {
                as[i] = s[i]; at[i] = t[i]; aq[i] = q[i];
            }
        }
        const float inv = 1.0f / area;
        int minx = static_cast<int>(std::floor(lox)) - 1 < 0 ? 0 : static_cast<int>(std::floor(lox)) - 1;
        int maxx = static_cast<int>(std::ceil(hix)) + 1;
        int miny = static_cast<int>(std::floor(loy)) - 1 < 0 ? 0 : static_cast<int>(std::floor(loy)) - 1;
        int maxy = static_cast<int>(std::ceil(hiy)) + 1;
        if (big) { maxx = maxx > 2047 ? 2047 : maxx; maxy = maxy > 2047 ? 2047 : maxy; }
        struct P { int x, y; u32 a, b, c, d; };
        std::vector<P> ps;
        const int want = big ? 60 : 40;
        for (int k = 0; k < want * 3 && static_cast<int>(ps.size()) < want; ++k) {
            // the first pixels are vertices and corners of the box, the others are random
            int px, py;
            if (k < 3) { px = static_cast<int>(std::lround(x[k])); py = static_cast<int>(std::lround(y[k])); }
            else if (k == 3) { px = minx; py = miny; }
            else if (k == 4) { px = maxx; py = maxy; }
            else if (big && rnd(6) == 0) {   // far from the vertices: at the other end of the range 0 to 2047
                px = lox < 1024.0f ? 2047 - static_cast<int>(rnd(256)) : static_cast<int>(rnd(256));
                py = loy < 1024.0f ? 2047 - static_cast<int>(rnd(256)) : static_cast<int>(rnd(256));
            }
            else { px = minx + static_cast<int>(rnd(static_cast<u32>(maxx - minx + 1))); py = miny + static_cast<int>(rnd(static_cast<u32>(maxy - miny + 1))); }
            if (px < 0 || py < 0 || px > 2047 || py > 2047) continue;
            const float fpx = static_cast<float>(px), fpy = static_cast<float>(py);
            const float e0 = (x[1] - fpx) * (y[2] - fpy) - (x[2] - fpx) * (y[1] - fpy);
            const float e1 = (x[2] - fpx) * (y[0] - fpy) - (x[0] - fpx) * (y[2] - fpy);
            const float w0 = e0 * inv, w1 = e1 * inv, w2 = 1.0f - w0 - w1;
            volatile float p0, p1, p2, sum;
            float res[3];
            const float *av[3] = {as, at, aq};
            bool good = ok(w0) && ok(w1) && ok(w2);
            for (int c = 0; c < 3 && good; ++c) {
                p0 = av[c][0] * w0; p1 = av[c][1] * w1; sum = p0 + p1;
                p2 = av[c][2] * w2;
                const float v = sum + p2;
                res[c] = v;
                good = ok(p0) && ok(p1) && ok(p2) && ok(sum) && ok(v);
            }
            if (!good) continue;
            u32 a, b, c = 0, d = 0;
            if (fst) {
                a = static_cast<u32>(static_cast<std::int32_t>(std::floor(res[0]))) & 0xFFFF;
                b = static_cast<u32>(static_cast<std::int32_t>(std::floor(res[1]))) & 0xFFFF;
                if (std::fabs(res[0]) > 30000.0f || std::fabs(res[1]) > 30000.0f) continue;
                c = f_bits(res[0]); d = f_bits(res[1]);
            } else {
                const float qq = res[2] != 0.0f ? res[2] : 1.0f;
                const float ds = res[0] / qq, dt = res[1] / qq;
                if (!ok(ds) || !ok(dt)) continue;
                a = f_bits(ds); b = f_bits(dt);
            }
            ps.push_back({px, py, a, b, c, d});
        }
        if (ps.empty()) { --n; continue; }
        std::fprintf(f, "T %d %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %08X %zu\n",
                     fst, ofx, ofy, xy[0], xy[1], xy[2],
                     f_bits(s[0]), f_bits(t[0]), f_bits(s[1]), f_bits(t[1]), f_bits(s[2]), f_bits(t[2]),
                     f_bits(q[0]), f_bits(q[1]), f_bits(q[2]), uv[0], uv[1], uv[2], ps.size());
        for (const P &p : ps) {
            std::fprintf(f, "P %d %d %08X %08X %08X %08X\n", p.x, p.y, p.a, p.b, p.c, p.d);
            ++pixels;
        }
    }
    std::fclose(f);
    std::printf("tri_stq_vectors: %d triangles, %ld pixels\n", count, pixels);
    return 0;
}
