// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_sprite.vhd from the CPU GS of ps2-native-recomp
//  File       : sprite_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: sprite_vectors OUT [COUNT] [SEED]
//               Draws sprites with one colour through ps2::gs::write (the register
//               writes that the GIF unpack gives) and records the bytes that each sprite
//               writes into GS memory. First, edge cases, then COUNT random sprites.
//               Method for each sprite: fill the memory with pattern A, draw, keep a copy.
//               Fill the memory with pattern B (A xor FF), draw again. A byte is written
//               if it changed in one of the two runs. The two runs must give the same value.
//               Text format of OUT (hexadecimal values have all their digits):
//                 S frame scissor xyoffset fba scanmsk xyz0 xyz1 rgbaq words
//                   frame .. xyoffset, xyz0, xyz1, rgbaq: 16 hex digits (64-bit register values
//                   of the drawing context, rgbaq: value at the second XYZ2).
//                   fba, scanmsk, words: decimal. words: number of W lines that follow.
//                 W word be data
//                   word: decimal 32-bit word address (byte address / 4), ascending.
//                   be: decimal byte enable (bit 0 = byte 0). data: 8 hex digits, the bytes
//                   that are not enabled are 0.
//               The two runs also get different random values in ALPHA, ZBUF, DTHE and
//               COLCLAMP. These registers must have no effect.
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
#include <cstring>
#include <random>
#include <vector>

namespace {

using u8 = std::uint8_t;
using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr u32 kSize = ps2::gs::kMemorySize;
constexpr long kMaxPixels = 20000;   // limit for one random sprite (size of the vector file)

// The frame formats that gs_sprite supports (4-bit formats are not in the list)
const u32 kFormats[] = {0x00, 0x01, 0x02, 0x0A, 0x30, 0x31, 0x32, 0x3A, 0x13, 0x1B, 0x07};

struct Sprite {
    u32 ctx = 0;
    u64 prim = 6, frame = 0, scissor = 0, xyoffset = 0, xyz0 = 0, xyz1 = 0, rgbaq0 = 0, rgbaq1 = 0;
    u32 fba = 0, scanmsk = 0;
};

u64 scissor_of(u32 x0, u32 x1, u32 y0, u32 y1) {
    return (x0 & 0x7FFu) | (static_cast<u64>(x1 & 0x7FFu) << 16) | (static_cast<u64>(y0 & 0x7FFu) << 32) | (static_cast<u64>(y1 & 0x7FFu) << 48);
}

u64 frame_of(u32 fbp, u32 fbw, u32 psm) { return (fbp & 0x1FFu) | (static_cast<u64>(fbw & 0x3Fu) << 16) | (static_cast<u64>(psm & 0x3Fu) << 24); }

// Only for the selection of random sprites: number of pixels in the box (not the expected result)
long box_pixels(const Sprite &s) {
    const auto rel = [](u64 v, u64 o) { return static_cast<long>(v & 0xFFFFu) - static_cast<long>(o & 0xFFFFu); };
    const auto ceil16 = [](long v) { return (v + 15) >> 4; };
    const long x0 = rel(s.xyz0, s.xyoffset), x1 = rel(s.xyz1, s.xyoffset);
    const long y0 = rel(s.xyz0 >> 16, s.xyoffset >> 32), y1 = rel(s.xyz1 >> 16, s.xyoffset >> 32);
    const long w = std::min<long>(s.scissor >> 16 & 0x7FF, ceil16(std::max(x0, x1)) - 1) - std::max<long>(s.scissor & 0x7FF, ceil16(std::min(x0, x1))) + 1;
    const long h = std::min<long>(s.scissor >> 48 & 0x7FF, ceil16(std::max(y0, y1)) - 1) - std::max<long>(s.scissor >> 32 & 0x7FF, ceil16(std::min(y0, y1))) + 1;
    return w > 0 && h > 0 ? w * h : 0;
}

// The register writes of one sprite, as the GIF unpack gives them
void draw(const Sprite &s, std::mt19937 &rng) {
    using ps2::gs::write;
    const u32 c = s.ctx;
    write(0x1A, 1);                                  // PRMODECONT: the attributes come from PRIM
    write(0x4C + c, s.frame);                        // FRAME
    write(0x40 + c, s.scissor);                      // SCISSOR
    write(0x18 + c, s.xyoffset);                     // XYOFFSET
    write(0x4A + c, s.fba);                          // FBA
    write(0x47 + c, 0);                              // TEST: no alpha, destination alpha or Z test
    write(0x42 + c, rng());                          // ALPHA: not used without ABE
    write(0x4E + c, rng() | static_cast<u64>(rng() & 1u) << 32);  // ZBUF: not used without ZTE
    write(0x22, s.scanmsk);                          // SCANMSK
    write(0x45, rng() & 1u);                         // DTHE: the CPU GS does not dither
    write(0x46, rng() & 1u);                         // COLCLAMP: no effect on 8-bit colours
    write(0x00, s.prim);                             // PRIM (clears the vertex queue)
    write(0x01, s.rgbaq0);                           // RGBAQ of vertex 0
    write(0x05, s.xyz0);                             // XYZ2 vertex 0
    write(0x01, s.rgbaq1);                           // RGBAQ of vertex 1
    write(0x05, s.xyz1);                             // XYZ2 vertex 1: kick, draw
}

struct Generator {
    std::mt19937 rng;
    std::vector<u8> pat_a, pat_b, after_a;
    std::FILE *out;
    u32 failed = 0;
    u64 vectors = 0, empty = 0, words = 0, bytes = 0;
    u64 per_format[64] = {};

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    int srnd(int lo, int hi) { return std::uniform_int_distribution<int>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    void run(const Sprite &s) {
        std::uint8_t *mem = ps2::gs::memory();
        std::memcpy(mem, pat_a.data(), kSize);
        draw(s, rng);
        std::memcpy(after_a.data(), mem, kSize);
        std::memcpy(mem, pat_b.data(), kSize);
        draw(s, rng);
        // a written byte changed in run A or in run B
        std::vector<std::pair<u32, std::pair<u32, u32>>> list;  // word, (be, data)
        for (u32 w = 0; w < kSize / 4; ++w) {
            u32 a, b, pa, pb;
            std::memcpy(&a, after_a.data() + w * 4, 4);
            std::memcpy(&b, mem + w * 4, 4);
            std::memcpy(&pa, pat_a.data() + w * 4, 4);
            std::memcpy(&pb, pat_b.data() + w * 4, 4);
            if (a == pa && b == pb) continue;
            u32 be = 0, data = 0;
            for (u32 i = 0; i < 4; ++i) {
                const u32 sh = i * 8;
                const u32 ba = (a >> sh) & 0xFFu, bb = (b >> sh) & 0xFFu;
                if (ba == ((pa >> sh) & 0xFFu) && bb == ((pb >> sh) & 0xFFu)) continue;
                if (ba != bb) {
                    if (++failed <= 10) std::fprintf(stderr, "MISMATCH vector %llu: byte %u is %02X in run A, %02X in run B\n", static_cast<unsigned long long>(vectors), w * 4 + i, ba, bb);
                    continue;
                }
                be |= 1u << i;
                data |= ba << sh;
            }
            if (be) list.push_back({w, {be, data}});
        }
        std::fprintf(out, "S %016llX %016llX %016llX %u %u %016llX %016llX %016llX %zu\n", static_cast<unsigned long long>(s.frame),
                     static_cast<unsigned long long>(s.scissor), static_cast<unsigned long long>(s.xyoffset), s.fba, s.scanmsk,
                     static_cast<unsigned long long>(s.xyz0), static_cast<unsigned long long>(s.xyz1), static_cast<unsigned long long>(s.rgbaq1), list.size());
        for (const auto &e : list) {
            std::fprintf(out, "W %u %u %08X\n", e.first, e.second.first, e.second.second);
            bytes += static_cast<u64>(__builtin_popcount(e.second.first));
        }
        ++vectors;
        ++per_format[(s.frame >> 24) & 0x3Fu];
        words += list.size();
        if (list.empty()) ++empty;
    }

    // A random sprite. p: position relative to the offset in 1/16 pixel.
    Sprite random_sprite() {
        Sprite s;
        s.ctx = rnd(0, 1);
        s.prim = 6u | (s.ctx << 9) | (chance(50) ? 0x8u : 0u) | (chance(20) ? 0x80u : 0u) | (chance(20) ? 0x100u : 0u);
        const u32 psm = kFormats[rnd(0, sizeof kFormats / sizeof *kFormats - 1)];
        const u32 small_bw[] = {0, 1, 2, 10};
        const u32 fbw = chance(30) ? small_bw[rnd(0, 3)] : rnd(0, 63);
        const u32 fbp = chance(10) ? rnd(500, 511) : rnd(0, 511);
        s.frame = frame_of(fbp, fbw, psm);
        // offset: the usual value (2048 - half the screen) or any value
        const u32 ofx = chance(60) ? ((2048 - rnd(0, 512)) << 4) | rnd(0, 15) : rnd(0, 0xFFFF);
        const u32 ofy = chance(60) ? ((2048 - rnd(0, 512)) << 4) | rnd(0, 15) : rnd(0, 0xFFFF);
        s.xyoffset = ofx | static_cast<u64>(ofy) << 32 | static_cast<u64>(rnd(0, 0xFFFF)) << 16 | static_cast<u64>(rnd(0, 0xFFFF)) << 48;
        // size in 1/16 pixel
        const auto size = [&]() -> int {
            const u32 k = rnd(0, 99);
            if (k < 8) return 0;                          // no area
            if (k < 25) return srnd(1, 40);               // smaller than 3 pixels, with fraction
            if (k < 75) return srnd(16, 64 * 16);         // up to 64 pixels
            if (k < 95) return srnd(64 * 16, 300 * 16);   // up to 300 pixels
            return srnd(300 * 16, 4095 * 16);             // up to 4095 pixels (the scissor clips)
        };
        const int px = srnd(-200 * 16, 2200 * 16), py = srnd(-200 * 16, 2200 * 16);
        const int w = size(), h = size();
        int x0 = px, x1 = px + w, y0 = py, y1 = py + h;
        if (chance(50)) std::swap(x0, x1);
        if (chance(50)) std::swap(y0, y1);
        const u32 X0 = static_cast<u32>(static_cast<int>(ofx) + x0) & 0xFFFFu, X1 = static_cast<u32>(static_cast<int>(ofx) + x1) & 0xFFFFu;
        const u32 Y0 = static_cast<u32>(static_cast<int>(ofy) + y0) & 0xFFFFu, Y1 = static_cast<u32>(static_cast<int>(ofy) + y1) & 0xFFFFu;
        s.xyz0 = X0 | Y0 << 16 | static_cast<u64>(rng()) << 32;
        s.xyz1 = X1 | Y1 << 16 | static_cast<u64>(rng()) << 32;
        // scissor: full, random, inverted, or at the edges of the sprite
        const u32 k = rnd(0, 99);
        if (k < 30) {
            s.scissor = scissor_of(0, 2047, 0, 2047);
        } else if (k < 70) {
            u32 a = rnd(0, 2047), b = rnd(0, 2047), c = rnd(0, 2047), d = rnd(0, 2047);
            if (chance(50)) { a = rnd(0, 700); b = a + rnd(0, 200); }
            if (chance(50)) { c = rnd(0, 700); d = c + rnd(0, 200); }
            // most random scissors cut the sprite: two pixels near the sprite (16 pixels around it)
            const auto near = [&](int lo, int hi) { return static_cast<u32>(std::clamp(srnd((lo >> 4) - 16, (hi >> 4) + 16), 0, 2047)); };
            if (chance(70)) { a = near(std::min(x0, x1), std::max(x0, x1)); b = near(std::min(x0, x1), std::max(x0, x1)); }
            if (chance(70)) { c = near(std::min(y0, y1), std::max(y0, y1)); d = near(std::min(y0, y1), std::max(y0, y1)); }
            s.scissor = scissor_of(std::min(a, b), std::max(a, b), std::min(c, d), std::max(c, d));
        } else if (k < 80) {
            s.scissor = scissor_of(rnd(1, 2047), 0, rnd(0, 2047), rnd(0, 2047));
            if (chance(50)) s.scissor = scissor_of(rnd(0, 2047), rnd(0, 2047), rnd(1, 2047), 0);
        } else {
            // edges near the pixel borders of the sprite (x / 16 rounded, +/- 1)
            const auto edge = [&](int v) { return static_cast<u32>(std::clamp((v >> 4) + srnd(-1, 1), 0, 2047)); };
            const u32 a = edge(std::min(x0, x1)), b = edge(std::max(x0, x1)), c = edge(std::min(y0, y1)), d = edge(std::max(y0, y1));
            s.scissor = scissor_of(chance(50) ? a : 0, chance(50) ? b : 2047, chance(50) ? c : 0, chance(50) ? d : 2047);
        }
        s.rgbaq0 = static_cast<u64>(rng()) | static_cast<u64>(rng()) << 32;
        s.rgbaq1 = static_cast<u64>(rng()) | static_cast<u64>(rng()) << 32;
        s.fba = chance(25) ? 1u : 0u;
        s.scanmsk = chance(70) ? 0u : rnd(1, 3);
        return s;
    }

    // Edge cases: sub-pixel edges around one pixel border, for each format
    void edge_cases() {
        const int fracs[] = {-17, -16, -15, -9, -8, -7, -1, 0, 1, 7, 8, 9, 15, 16, 17};
        u32 n = 0;
        for (u32 psm : kFormats)
            for (int fl : fracs)
                for (int fr : fracs) {
                    Sprite s;
                    s.ctx = n++ & 1u;
                    s.prim = 6u | (s.ctx << 9);
                    s.frame = frame_of(n % 512, 1 + n % 10, psm);
                    const u32 ofx = 1728u << 4, ofy = 1808u << 4;
                    s.xyoffset = ofx | static_cast<u64>(ofy) << 32;
                    // a box of 3 x 2 pixels at (64, 32); fl, fr move the left and right (top and bottom) edges
                    const int x0 = 64 * 16 + fl, x1 = 67 * 16 + fr, y0 = 32 * 16 + fr, y1 = 34 * 16 + fl;
                    const bool swap = n & 2u;
                    s.xyz0 = static_cast<u32>(ofx + (swap ? x1 : x0)) | static_cast<u64>(ofy + (swap ? y1 : y0)) << 16;
                    s.xyz1 = static_cast<u32>(ofx + (swap ? x0 : x1)) | static_cast<u64>(ofy + (swap ? y0 : y1)) << 16;
                    s.scissor = (n % 3 == 0) ? scissor_of(65, 66, 33, 33) : scissor_of(0, 2047, 0, 2047);
                    s.rgbaq0 = 0x3F80000011223344ull;
                    s.rgbaq1 = 0x3F80000080C0E0F8ull ^ (static_cast<u64>(n) * 0x01010101ull);
                    s.fba = n % 5 == 0;
                    s.scanmsk = n % 7 == 0 ? 2u : n % 7 == 1 ? 3u : 0u;
                    run(s);
                }
        // negative positions after the offset, zero size, and the memory end (FBP 511)
        for (u32 psm : kFormats) {
            Sprite s;
            s.frame = frame_of(511, 4, psm);
            s.xyoffset = (2048u << 4) | static_cast<u64>(2048u << 4) << 32;
            s.xyz0 = ((2048u - 5) << 4) + 3 | static_cast<u64>(((2048u - 7) << 4) + 9) << 16;
            s.xyz1 = ((2048u + 300) << 4) | static_cast<u64>((2048u + 40) << 4) << 16;
            s.scissor = scissor_of(0, 2047, 0, 2047);
            s.rgbaq1 = 0x00000000FFFFFFFFull;
            run(s);
            s.xyz1 = (s.xyz1 & ~0xFFFFull) | (s.xyz0 & 0xFFFFu);  // zero width
            run(s);
        }
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: sprite_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 3000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.pat_a.resize(kSize);
    g.pat_b.resize(kSize);
    g.after_a.resize(kSize);
    for (u32 a = 0; a < kSize; ++a) {
        u32 h = a * 0x9E3779B1u;
        h ^= h >> 15;
        h *= 0x2C1B3C6Du;
        h ^= h >> 13;
        g.pat_a[a] = static_cast<u8>(h);
        g.pat_b[a] = static_cast<u8>(h ^ 0xFFu);
    }
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "sprite_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    g.edge_cases();
    for (u32 i = 0; i < count; ++i) {
        Sprite s = g.random_sprite();
        // keep 1 of 4 sprites with an empty box, and no sprite with more than kMaxPixels
        for (;;) {
            const long px = box_pixels(s);
            if (px <= kMaxPixels && (px > 0 || g.chance(25))) break;
            s = g.random_sprite();
        }
        g.run(s);
    }
    std::fclose(g.out);
    std::printf("sprite_vectors: %llu sprites (%llu without pixels), %llu words, %llu bytes, %u mismatches between the two runs\n",
                static_cast<unsigned long long>(g.vectors), static_cast<unsigned long long>(g.empty), static_cast<unsigned long long>(g.words),
                static_cast<unsigned long long>(g.bytes), g.failed);
    std::printf("sprite_vectors: sprites for each PSM:");
    for (u32 p = 0; p < 64; ++p)
        if (g.per_format[p]) std::printf(" %02X:%llu", p, static_cast<unsigned long long>(g.per_format[p]));
    std::printf("\n");
    return g.failed ? 1 : 0;
}
