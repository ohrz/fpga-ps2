// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_line.vhd from the CPU GS of ps2-native-recomp
//  File       : line_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: line_vectors OUT [COUNT] [SEED]
//               Draws points (PRIM 0) and lines (PRIM 1, IIP 0 and IIP 1) through
//               ps2::gs::write (the register writes that the GIF unpack gives) and
//               records the pixels that each primitive writes into GS memory.
//               First, directed primitives (all points on a 1/16 pixel grid, all lines
//               between the points of a 5 x 5 grid with half pixel step, in all
//               directions), then COUNT random primitives (about 50 percent are edge
//               cases: horizontal, vertical, 45 degrees, steep, shallow, length 0,
//               sub-pixel, integer and half pixel ends, long, off scissor, negative
//               position after the offset, SCANMSK, empty scissor).
//               Method for each primitive: fill the part of the frame buffer in the
//               scissor box with pattern A (0x00000000), draw, keep the result.
//               Fill with pattern B (0xFFFFFFFF), draw again. A pixel is written if it
//               changed in one of the two runs. The two runs must give the same value.
//               The frame is PSMCT32, FBP 0, FBW 4 (256 pixels). The compared region
//               is the scissor box clipped to the box of the vertices plus 2 pixels on
//               each side (outside, the CPU GS writes nothing).
//               Each vertex has its own random colour. With IIP = 0, the colour of
//               the last vertex must win. With IIP = 1, the colour changes along the
//               line (the CPU GS uses float steps, the unit repeats them with integers).
//               The scissor is inside 0 to 255. Lines are up to 330 pixels long.
//               Text format of OUT (hexadecimal values have all their digits):
//                 L prim iip xyoffset scissor scanmsk xyz0 xyz1 rgbaq0 rgbaq1 pixels writes
//                   prim, iip, scanmsk, pixels and writes: decimal. pixels: number of P
//                   lines that follow. writes: number of pixel writes of the CPU GS
//                   (from a copy of its plot sequence, it can be larger than pixels
//                   if the CPU GS plots a pixel twice). The generator checks that the
//                   copy gives the same positions as the memory of the CPU GS. xyoffset, scissor, xyz0, xyz1, rgbaq0, rgbaq1: 16 hex
//                   digits (64-bit register values). For a point (prim 0), xyz0 repeats
//                   xyz1. The rgbaq0 repeats rgbaq1, except in the directed cases at the
//                   end of the file: there rgbaq0 of a point with IIP 1 differs from rgbaq1.
//                   The unit must ignore rgbaq0 for a point. Directed cases at the end also
//                   use a scissor of 1024 or more (SCAX1, SCAY1 bit 10).
//                 P x y rgba
//                   x, y: decimal pixel position. rgba: 8 hex digits, the 32-bit
//                   value of the pixel in memory (R in bits 7..0). Order: line by line,
//                   left to right.
//               Exit code 1 if the two runs do not agree.
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <cstring>
#include <random>
#include <set>
#include <utility>
#include <vector>

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr int kFbw = 4;   // frame width in units of 64 pixels
constexpr int kLong = 330 * 16;

u64 scissor_of(u32 x0, u32 x1, u32 y0, u32 y1) {
    return (x0 & 0x7FFu) | (static_cast<u64>(x1 & 0x7FFu) << 16) | (static_cast<u64>(y0 & 0x7FFu) << 32) | (static_cast<u64>(y1 & 0x7FFu) << 48);
}

struct Pt { int x, y; };   // 1/16 pixel relative to the offset

struct Prim {
    u32 ctx = 0, prim = 1, iip = 0, scanmsk = 0;
    u64 xyoffset = 0, scissor = 0, xyz[2] = {}, rgbaq[2] = {};
    bool point_c0 = false;   // a point: write rgbaq[0] to the file, not the last colour. The CPU GS ignores it for a point.
};

// Number of pixel writes that the CPU GS makes for a primitive (after the scissor and the scan mask). This is a copy
// of the plot sequence of raster.cpp (point, line with float steps). The generator uses it for two checks: the set of the
// positions must be the set that the CPU GS wrote into memory, and the unit must give exactly this number of writes
// (the CPU GS can plot one pixel twice, for float rounding at a half).
std::vector<std::pair<int, int>> model_plots(const Prim &t) {
    std::vector<std::pair<int, int>> r;
    const int ofx = static_cast<int>(t.xyoffset & 0xFFFFu), ofy = static_cast<int>((t.xyoffset >> 32) & 0xFFFFu);
    const int sx0 = static_cast<int>(t.scissor & 0x7FFu), sx1 = static_cast<int>((t.scissor >> 16) & 0x7FFu);
    const int sy0 = static_cast<int>((t.scissor >> 32) & 0x7FFu), sy1 = static_cast<int>((t.scissor >> 48) & 0x7FFu);
    const auto plot = [&](int x, int y) {
        if (x < sx0 || x > sx1 || y < sy0 || y > sy1) return;
        if (t.scanmsk == 2 && !(y & 1)) return;
        if (t.scanmsk == 3 && (y & 1)) return;
        r.push_back({x, y});
    };
    const auto fx = [&](u64 v) { return (static_cast<float>(static_cast<int>(v & 0xFFFFu)) - static_cast<float>(ofx)) / 16.0f; };
    const auto fy = [&](u64 v) { return (static_cast<float>(static_cast<int>((v >> 16) & 0xFFFFu)) - static_cast<float>(ofy)) / 16.0f; };
    if (t.prim == 0) {
        plot(static_cast<int>(fx(t.xyz[1])), static_cast<int>(fy(t.xyz[1])));
        return r;
    }
    const float x0 = fx(t.xyz[0]), y0 = fy(t.xyz[0]), x1 = fx(t.xyz[1]), y1 = fy(t.xyz[1]);
    const int steps = static_cast<int>(std::max(std::fabs(x1 - x0), std::fabs(y1 - y0)));
    for (int i = 0; i < std::max(steps, 1); ++i) {
        const float k = steps ? static_cast<float>(i) / static_cast<float>(steps) : 0.0f;
        plot(static_cast<int>(std::lround(x0 + (x1 - x0) * k)), static_cast<int>(std::lround(y0 + (y1 - y0) * k)));
    }
    return r;
}

struct Generator {
    std::mt19937 rng;
    std::FILE *out;
    u32 failed = 0;
    u64 vectors = 0, empty = 0, pixels = 0;
    u64 types[24] = {};
    u64 npoints = 0, nlines = 0, ngouraud = 0, repeated = 0;

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    int srnd(int lo, int hi) { if (hi < lo) hi = lo; return std::uniform_int_distribution<int>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    void draw(const Prim &t) {
        using ps2::gs::write;
        const u32 c = t.ctx;
        write(0x1A, 1);                                         // PRMODECONT: the attributes come from PRIM
        write(0x4C + c, 0 | (static_cast<u64>(kFbw) << 16));    // FRAME: FBP 0, FBW 4, PSMCT32
        write(0x40 + c, t.scissor);
        write(0x18 + c, t.xyoffset);
        write(0x47 + c, 0);                                     // TEST: no alpha, destination alpha or Z test
        write(0x4A + c, 0);                                     // FBA
        write(0x22, t.scanmsk);
        write(0x00, t.prim | (t.iip << 3) | (c << 9));          // PRIM: no TME, FGE, ABE (clears the queue)
        if (t.prim != 0) {
            write(0x01, t.rgbaq[0]);
            write(0x05, t.xyz[0]);
        }
        write(0x01, t.rgbaq[1]);
        write(0x05, t.xyz[1]);                                  // the last XYZ2 kicks the draw
    }

    void run(const Prim &t) {
        // compared region: scissor box clipped to the box of the vertices + 2 pixels
        const auto rel = [&](u64 v, u64 o) { return static_cast<int>(v & 0xFFFFu) - static_cast<int>(o & 0xFFFFu); };
        int bx0 = 1 << 30, bx1 = -(1 << 30), by0 = 1 << 30, by1 = -(1 << 30);
        for (int i = (t.prim == 0 ? 1 : 0); i < 2; ++i) {
            const int x = rel(t.xyz[i], t.xyoffset), y = rel(t.xyz[i] >> 16, t.xyoffset >> 32);
            bx0 = std::min(bx0, x); bx1 = std::max(bx1, x); by0 = std::min(by0, y); by1 = std::max(by1, y);
        }
        const int x0 = std::max<int>(t.scissor & 0x7FF, (bx0 >> 4) - 2), x1 = std::min<int>(t.scissor >> 16 & 0x7FF, ((bx1 + 15) >> 4) + 2);
        const int y0 = std::max<int>(t.scissor >> 32 & 0x7FF, (by0 >> 4) - 2), y1 = std::min<int>(t.scissor >> 48 & 0x7FF, ((by1 + 15) >> 4) + 2);
        std::vector<u32> ra, rb;
        const auto fill = [&](u32 v) {
            for (int y = y0; y <= y1; ++y)
                for (int x = x0; x <= x1; ++x) ps2::gs::write_pixel(0, 0, kFbw, static_cast<u32>(x), static_cast<u32>(y), v);
        };
        const auto grab = [&](std::vector<u32> &v) {
            v.clear();
            for (int y = y0; y <= y1; ++y)
                for (int x = x0; x <= x1; ++x) v.push_back(ps2::gs::read_pixel(0, 0, kFbw, static_cast<u32>(x), static_cast<u32>(y)));
        };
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
        // check against the model of the plot sequence: same set of positions, and the number of writes
        const auto plots = model_plots(t);
        std::set<std::pair<int, int>> model_set(plots.begin(), plots.end()), cpu_set;
        for (const auto &p : list) cpu_set.insert({p.x, p.y});
        bool in_region = true;
        for (const auto &q : model_set) in_region = in_region && q.first >= x0 && q.first <= x1 && q.second >= y0 && q.second <= y1;
        if (model_set != cpu_set || !in_region) {
            if (++failed <= 10) std::fprintf(stderr, "MISMATCH vector %llu: the model of the plot sequence gives %zu positions, the CPU GS wrote %zu\n", static_cast<unsigned long long>(vectors), model_set.size(), cpu_set.size());
        }
        if (plots.size() != model_set.size()) ++repeated;
        const u64 x_last = t.xyz[1], c_last = t.rgbaq[1];
        std::fprintf(out, "L %u %u %016llX %016llX %u %016llX %016llX %016llX %016llX %zu %zu\n", t.prim, t.iip, static_cast<unsigned long long>(t.xyoffset),
                     static_cast<unsigned long long>(t.scissor), t.scanmsk, static_cast<unsigned long long>(t.prim ? t.xyz[0] : x_last), static_cast<unsigned long long>(x_last),
                     static_cast<unsigned long long>((t.prim || t.point_c0) ? t.rgbaq[0] : c_last), static_cast<unsigned long long>(c_last), list.size(), plots.size());
        for (const auto &p : list) std::fprintf(out, "P %d %d %08X\n", p.x, p.y, p.v);
        ++vectors;
        pixels += list.size();
        if (list.empty()) ++empty;
        if (t.prim == 0) ++npoints; else { ++nlines; if (t.iip) ++ngouraud; }
    }

    // Build a primitive from points (1/16 pixel after the offset)
    Prim make(u32 prim, u32 iip, const Pt p[2], u64 scissor, u32 scanmsk, u32 ofx, u32 ofy) {
        Prim t;
        t.ctx = rnd(0, 1);
        t.prim = prim;
        t.iip = iip;
        t.xyoffset = ofx | static_cast<u64>(ofy) << 32 | static_cast<u64>(rnd(0, 0xFFFF)) << 16 | static_cast<u64>(rnd(0, 0xFFFF)) << 48;
        t.scissor = scissor;
        t.scanmsk = scanmsk;
        for (int i = 0; i < 2; ++i) {
            const int X = static_cast<int>(ofx) + p[i].x, Y = static_cast<int>(ofy) + p[i].y;
            if (X < 0 || X > 0xFFFF || Y < 0 || Y > 0xFFFF) { std::fprintf(stderr, "line_vectors: vertex outside 16 bits\n"); std::exit(2); }
            t.xyz[i] = static_cast<u32>(X) | static_cast<u64>(Y) << 16 | static_cast<u64>(rng()) << 32;
            t.rgbaq[i] = static_cast<u64>(rng()) | static_cast<u64>(rng()) << 32;
            if (chance(15)) t.rgbaq[i] = (t.rgbaq[i] & ~0xFFFFFFFFull) | (chance(50) ? 0x00FF00FFull : 0xFF00FF00ull);   // extreme colour values
        }
        return t;
    }

    u32 rand_offset() { return rnd(9000, 45000); }

    // Directed points: every 1/16 pixel position in a range around zero, for several offsets
    void point_grid() {
        u32 n = 0;
        for (int x = -35; x <= 35; ++x)
            for (int y = -35; y <= 35; y += 5) {
                const Pt p[2] = {{x, y}, {x, y}};
                run(make(0, 0, p, scissor_of(0, 255, 0, 255), (n % 7 == 0) ? 2 : (n % 7 == 1) ? 3 : 0, 20000 + n % 16, 24000 + n % 5));
                ++types[0];
                ++n;
            }
    }

    // Directed lines: all ordered pairs of the 5 x 5 points with the given step
    void line_grid(int step, u32 every) {
        u32 n = 0;
        Pt g[25];
        for (int i = 0; i < 25; ++i) g[i] = {5 * 16 + (i % 5) * step, 5 * 16 + (i / 5) * step};
        for (int a = 0; a < 25; ++a)
            for (int b = 0; b < 25; ++b) {
                if (a == b) continue;
                if (n++ % every) continue;
                const Pt p[2] = {g[a], g[b]};
                run(make(1, n & 1, p, scissor_of(0, 255, 0, 255), (n % 11 == 0) ? 2 : (n % 11 == 1) ? 3 : 0, 20000 + n % 16, 24000 + n % 7));
                ++types[1];
            }
    }

    // Directed gap cases. They come after the random cases, thus the old part of the file does not change.
    // 1. A point with IIP 1 and a first colour that differs from the last colour.
    //    A point has a flat colour: the unit must use the last colour.
    // 2. Lines and points with a scissor of 1024 or more (SCAX1 and SCAY1 use bit 10). The pixels stay below 256,
    //    thus they are inside the pixel map of the testbench.
    void gap_cases() {
        for (u32 n = 0; n < 24; ++n) {
            const int px = static_cast<int>(40 * 16 + n * 21), py = static_cast<int>(30 * 16 + n * 37);
            const Pt p[2] = {{px, py}, {px, py}};
            Prim t = make(0, 1, p, scissor_of(0, 255, 0, 255), 0, 20000 + n, 24000 + n);
            t.point_c0 = true;
            t.rgbaq[0] ^= (n % 2) ? 0xFFFFFFFFull : (0x01010101ull << (8 * (n % 4)));
            if ((t.rgbaq[0] & 0xFFFFFFFFull) == (t.rgbaq[1] & 0xFFFFFFFFull)) t.rgbaq[0] ^= 0xA5A5A5A5ull;
            run(t);
            ++types[0];
        }
        const u32 sc[][4] = {{0, 255, 0, 1024}, {0, 255, 0, 1025}, {0, 1024, 0, 255}, {0, 2047, 0, 2047}, {10, 1100, 5, 1500}, {0, 255, 0, 1536}, {0, 1536, 0, 2047}};
        for (u32 n = 0; n < 7 * 6; ++n) {
            const u32 *s = sc[n % 7];
            const int dx = static_cast<int>((n * 29) % 200) * 4 * (n & 1 ? 1 : -1), dy = static_cast<int>(4 + (n * 53) % 200) * 4;
            const int x0 = 16 * 60 + static_cast<int>(n), y0 = 16 * 15;
            const Pt p[2] = {{x0, y0}, {x0 + dx, y0 + dy}};
            const Pt q[2] = {{16 * 100 + static_cast<int>(n), 16 * 90}, {16 * 100 + static_cast<int>(n), 16 * 90}};
            run(make(1, (n / 7) & 1, p, scissor_of(s[0], s[1], s[2], s[3]), 0, 20000 + n, 24000 + n));
            ++types[1];
            if (n % 3 == 0) { run(make(0, 0, q, scissor_of(s[0], s[1], s[2], s[3]), 0, 20000 + n, 24000 + n)); ++types[0]; }
        }
    }

    Prim random_prim(u32 &type) {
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
        type = rnd(0, 17);
        int span;
        const u32 sz = rnd(0, 99);
        if (sz < 20) span = srnd(1, 30);
        else if (sz < 55) span = srnd(16, 16 * 40);
        else if (sz < 85) span = srnd(16 * 40, 16 * 150);
        else span = srnd(16 * 150, kLong);
        if (type == 13) span = srnd(kLong - 400, kLong);   // long
        const int ox = chance(10) ? srnd(-60 * 16, 200 * 16) : chance(65) ? srnd(static_cast<int>(sx0) * 16 - span / 4, std::max(static_cast<int>(sx0), static_cast<int>(sx1)) * 16 - span / 2)
                                                         : srnd(std::max(-60 * 16, static_cast<int>(sx0) * 16 - span), std::max(static_cast<int>(sx0) * 16, static_cast<int>(sx1) * 16));
        const int oy = chance(10) ? srnd(-60 * 16, 200 * 16) : chance(65) ? srnd(static_cast<int>(sy0) * 16 - span / 4, std::max(static_cast<int>(sy0), static_cast<int>(sy1)) * 16 - span / 2)
                                                         : srnd(std::max(-60 * 16, static_cast<int>(sy0) * 16 - span), std::max(static_cast<int>(sy0) * 16, static_cast<int>(sy1) * 16));
        Pt p[2];
        const auto in_box = [&]() { return Pt{ox + srnd(0, span), oy + srnd(0, span)}; };
        const auto snap = [&](Pt q, int s) { return Pt{(q.x + s / 2) / s * s, (q.y + s / 2) / s * s}; };
        u32 prim = 1;
        switch (type) {
        case 0: case 13: p[0] = in_box(); p[1] = in_box(); break;                                       // random with fraction, 13: long
        case 1: p[0] = in_box(); p[1] = {p[0].x + srnd(-span, span), p[0].y}; break;                    // horizontal
        case 2: p[0] = in_box(); p[1] = {p[0].x, p[0].y + srnd(-span, span)}; break;                    // vertical
        case 3: {                                                                                       // 45 degrees
            p[0] = in_box();
            const int d = srnd(-span, span);
            p[1] = {p[0].x + d, p[0].y + (chance(50) ? d : -d)};
            break;
        }
        case 4: {                                                                                       // steep
            p[0] = in_box();
            const int dy = srnd(1, span) * (chance(50) ? 1 : -1);
            p[1] = {p[0].x + dy * srnd(-9, 9) / 10, p[0].y + dy};
            break;
        }
        case 5: {                                                                                       // shallow
            p[0] = in_box();
            const int dx = srnd(1, span) * (chance(50) ? 1 : -1);
            p[1] = {p[0].x + dx, p[0].y + dx * srnd(-9, 9) / 10};
            break;
        }
        case 6: p[0] = in_box(); p[1] = p[0]; break;                                                    // length 0
        case 7: p[0] = in_box(); p[1] = {p[0].x + srnd(-20, 20), p[0].y + srnd(-20, 20)}; break;        // sub-pixel and short
        case 8: p[0] = snap(in_box(), 16); p[1] = snap(in_box(), 16); break;                            // integer ends
        case 9: p[0] = snap(in_box(), 8); p[1] = snap(in_box(), 8); break;                              // half pixel ends: many exact halves
        case 10: p[0] = snap(in_box(), 4); p[1] = snap(in_box(), 4); break;                             // quarter pixel ends
        case 11: {                                                                                      // half pixel start, 45 degrees or similar slopes: ties for each pixel
            p[0] = snap(in_box(), 8);
            const int d = srnd(1, span / 16 + 1) * 16 * (chance(50) ? 1 : -1);
            p[1] = {p[0].x + d, p[0].y + d * (chance(50) ? 1 : -1) / (chance(70) ? 1 : 2)};
            if (chance(50)) p[0].x |= 8;
            break;
        }
        case 12: p[0] = snap(in_box(), 8); p[1] = {p[0].x + srnd(-span, span) / 16 * 16, p[0].y + srnd(-span, span) / 16 * 16}; break;   // integer step, half start
        case 14: case 15: {                                                                             // points
            prim = 0;
            p[0] = {ox + srnd(-40, span > 160 ? 160 : span), oy + srnd(-40, span > 160 ? 160 : span)};
            if (type == 15) p[0] = snap(p[0], 8);
            p[1] = p[0];
            break;
        }
        default: p[0] = in_box(); p[1] = in_box(); break;
        }
        const u32 ofx = chance(50) ? 2048u * 16 - rnd(0, 255) * 16 + rnd(0, 15) : rand_offset();
        const u32 ofy = chance(50) ? 2048u * 16 - rnd(0, 255) * 16 + rnd(0, 15) : rand_offset();
        if (prim == 1 && chance(8)) prim = 2;   // line strip (the first segment is the same as a line)
        return make(prim, chance(45) ? 1 : 0, p, scissor_of(sx0, sx1, sy0, sy1), chance(80) ? 0 : rnd(1, 3), ofx, ofy);
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: line_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 3000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "line_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    g.point_grid();
    g.line_grid(8, 1);
    g.line_grid(24, 1);
    for (u32 i = 0; i < count; ++i) {
        u32 type;
        const Prim t = g.random_prim(type);
        g.run(t);
        ++g.types[type + 2];
    }
    g.gap_cases();
    std::fclose(g.out);
    std::printf("line_vectors: %llu primitives (%llu points, %llu lines, %llu with IIP 1; %llu without pixels), %llu pixels, %u mismatches between the two runs\n",
                static_cast<unsigned long long>(g.vectors), static_cast<unsigned long long>(g.npoints), static_cast<unsigned long long>(g.nlines),
                static_cast<unsigned long long>(g.ngouraud), static_cast<unsigned long long>(g.empty), static_cast<unsigned long long>(g.pixels), g.failed);
    std::printf("line_vectors: %llu primitives plot a pixel twice\n", static_cast<unsigned long long>(g.repeated));
    std::printf("line_vectors: primitives for each type (0 point grid, 1 line grid, 2 random, 3 horizontal, 4 vertical, 5 45 degrees, 6 steep, 7 shallow, 8 length 0, 9 short, 10 integer, 11 half, 12 quarter, 13 half tie, 14 half start, 15 long, 16 point, 17 half point, 18 random):");
    for (u32 p = 0; p < 20; ++p) std::printf(" %llu", static_cast<unsigned long long>(g.types[p]));
    std::printf("\n");
    return g.failed ? 1 : 0;
}
