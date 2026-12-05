// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_texlin.vhd (bilinear blend) from the float rule of the CPU GS
//  File       : texlin_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-08
// ----------------------------------------------------------------------------------
//  Description: texlin_vectors OUT [COUNT] [SEED] [LEAVES]
//               LEAVES adds finite arithmetic traces and subnormal fraction cases.
//               The blend step of the bilinear filter of the CPU GS of ps2-native-recomp
//               (runtime/src/gs/raster.cpp, function sample). The function sample is not public,
//               thus this tool has the same float expressions (a test with the CPU GS itself is
//               the chain test of gs_texture). The tool must be compiled with
//               -ffp-contract=off -fno-fast-math. The CPU GS has no FMA instruction. The recipe
//               of the Makefile checks the machine code for mulss, addss and subss.
//               Text format of OUT (comments start with #). One line for each sample:
//                 B c00 c10 c01 c11 fx fy exp
//                 c00 c10 c01 c11: the 4 texels (8 hex digits, R in bits 7..0, A in bits 31..24)
//                 fx fy: the fractions, IEEE single bits (8 hex digits)
//                 exp: the mixed texel (8 hex digits)
//               The fractions come from several classes: any float in 0 to 1, a multiple of 2^-24
//               (this is what gs_texlin_addr gives), a multiple of 1/16 (UV register), 0, 1, values
//               near 0, 1 and 1/2, and values with a few bits only. The texels have edge values
//               (0, 1, 127, 128, 254, 255) and equal values in the pairs. About 12 % of the samples are
//               directed: a = c = 0 and b = d = K (or b = d = 0 and a = c = K) with fx near (j + 0.5) / K,
//               where the last step floor(f + 0.5) is at a rounding edge (for K = 1 the one float below 0.5).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;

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

// the blend of raster.cpp (sample), after the 4 fetches
u32 blend(u32 c00, u32 c10, u32 c01, u32 c11, float fx, float fy, std::FILE *leaves) {
    u32 out = 0;
    for (int ch = 0; ch < 32; ch += 8) {
        const float a = static_cast<float>((c00 >> ch) & 0xFFu), b = static_cast<float>((c10 >> ch) & 0xFFu);
        const float c = static_cast<float>((c01 >> ch) & 0xFFu), d = static_cast<float>((c11 >> ch) & 0xFFu);
        const float top = a + (b - a) * fx, bottom = c + (d - c) * fx;
        if (leaves) {
            const auto emit = [leaves](char op, u32 x, u32 y, float result) {
                std::fprintf(leaves, "%c %08x %08x %08x\n", op, x, y, float_to_bits(result));
            };
            const float pt = (b - a) * fx, pb = (d - c) * fx;
            const float diff = bottom - top, vertical = diff * fy;
            emit('H', static_cast<u32>(static_cast<int>(b - a)), float_to_bits(fx), pt);
            emit('H', static_cast<u32>(static_cast<int>(d - c)), float_to_bits(fx), pb);
            emit('A', float_to_bits(a), float_to_bits(pt), top);
            emit('A', float_to_bits(c), float_to_bits(pb), bottom);
            emit('S', float_to_bits(bottom), float_to_bits(top), diff);
            emit('M', float_to_bits(diff), float_to_bits(fy), vertical);
            emit('A', float_to_bits(top), float_to_bits(vertical), top + vertical);
        }
        out |= static_cast<u32>(std::clamp(top + (bottom - top) * fy + 0.5f, 0.0f, 255.0f)) << ch;
    }
    return out;
}

struct Gen {
    std::mt19937 rng;
    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    u32 edge8() {
        static const u32 e[] = {0, 1, 2, 126, 127, 128, 129, 253, 254, 255};
        return chance(40) ? e[rnd(0, 9)] : rnd(0, 255);
    }
    u32 texel(u32 style) {
        switch (style) {
        case 0: return edge8() | edge8() << 8 | edge8() << 16 | edge8() << 24;
        case 1: return static_cast<u32>(rng());
        default: {
            const u32 v = edge8();
            return v | v << 8 | v << 16 | v << 24;
        }
        }
    }
    // a fraction: an IEEE single in 0 to 1
    u32 fraction() {
        switch (rnd(0, 9)) {
        case 0: return float_to_bits(0.0f);
        case 1: return float_to_bits(1.0f);
        case 2: return float_to_bits(0.5f);
        case 3: {  // multiple of 1/16
            return float_to_bits(static_cast<float>(rnd(0, 16)) / 16.0f);
        }
        case 4: {  // multiple of 2^-24 (F / 2^24)
            const u32 f = chance(50) ? rnd(0, 1u << 24) : chance(50) ? rnd(0, 64) : (1u << 24) - rnd(0, 64);
            return float_to_bits(static_cast<float>(f) / 16777216.0f);
        }
        case 5: {  // few bits
            const u32 m = rnd(0, 7) << rnd(0, 20);
            return float_to_bits(static_cast<float>(m) / 16777216.0f);
        }
        case 6: {  // tiny: exponent from -60 to -1
            const u32 e = static_cast<u32>(127 - static_cast<int>(rnd(1, 60)));
            return e << 23 | (static_cast<u32>(rng()) & 0x7FFFFFu);
        }
        default: {  // any float in [0, 1): random exponent -24 to -1 and random mantissa
            const u32 e = static_cast<u32>(127 - static_cast<int>(rnd(1, 24)));
            return e << 23 | (static_cast<u32>(rng()) & 0x7FFFFFu);
        }
        }
    }
};

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: texlin_vectors OUT [COUNT] [SEED] [LEAVES]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 20000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261108;
    std::FILE *out = std::fopen(argv[1], "w");
    if (!out) {
        std::fprintf(stderr, "texlin_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    Gen g;
    std::FILE *leaves = argc > 4 ? std::fopen(argv[4], "w") : nullptr;
    if (argc > 4 && !leaves) { std::fclose(out); return 1; }
    if (leaves) {
        // Check every signed channel difference at selected fraction boundaries.
        static const u32 fractions[] = {0, 0x80000000, 1, 2, 3, 0x007fffff, 0x00800000, 0x00800001,
            0x3effffff, 0x3f000000, 0x3f000001, 0x3f7fffff, 0x3f800000};
        for (int delta = -255; delta <= 255; ++delta) {
            for (u32 fraction : fractions) {
                const float expected = static_cast<float>(delta) * bits_to_float(fraction);
                std::fprintf(leaves, "H %08x %08x %08x\n", static_cast<u32>(delta), fraction, float_to_bits(expected));
            }
        }
    }
    g.rng.seed(seed);
    std::fprintf(out, "# texlin_vectors seed %u: blend of the bilinear filter (raster.cpp, sample)\n", seed);
    std::fprintf(out, "# B c00 c10 c01 c11 fx fy exp : see texlin_vectors.cpp\n");
    u32 per_style[3] = {}, fx_zero = 0, fy_one = 0;
    u32 directed = 0;
    for (u32 i = 0; i < count; ++i) {
        const u32 style = g.rnd(0, 9) < 6 ? 0 : g.rnd(0, 9) < 6 ? 1 : 2;
        u32 t[4];
        for (u32 &w : t) w = g.texel(style);
        if (g.chance(15)) t[1] = t[0];
        if (g.chance(15)) t[3] = t[2];
        if (g.chance(10)) t[2] = t[0];
        u32 fxb = g.fraction(), fyb = g.fraction();
        if (g.chance(12)) {
            // directed: the result is K * fx (or K - K * fx), near a half integer
            ++directed;
            const u32 k = g.chance(25) ? 1 : g.rnd(1, 255);
            const u32 j = k == 1 ? 0 : g.rnd(0, k - 1);
            const float target = (static_cast<float>(j) + 0.5f) / static_cast<float>(k);
            const u32 tb = float_to_bits(target);
            const u32 fb = g.chance(30) && k == 1 ? 0x3EFFFFFFu : tb + static_cast<u32>(static_cast<int>(g.rnd(0, 6)) - 3);
            const u32 kk = k | k << 8 | k << 16 | k << 24;
            if (g.chance(50)) {
                t[0] = t[2] = 0;
                t[1] = t[3] = kk;
            } else {
                t[0] = t[2] = kk;
                t[1] = t[3] = 0;
            }
            fxb = fb;
            fyb = g.chance(50) ? float_to_bits(0.0f) : g.fraction();
        }
        if (leaves && i % 19 == 0) {
            static const u32 edges[] = {0, 0x80000000, 1, 2, 3, 0x007fffff, 0x00800000, 0x00800001,
                0x3effffff, 0x3f000000, 0x3f000001, 0x3f7fffff, 0x3f800000};
            constexpr u32 size = sizeof(edges) / sizeof(edges[0]);
            fxb = edges[(i / 19) % size]; fyb = edges[(i / 19 / size) % size];
        }
        if (leaves && i == 1) {
            // A horizontal reassociation changes the final byte from 86 to 85.
            t[0] = 0x2c2c2c2c; t[1] = 0x12121212; t[2] = t[3] = 0x7f7f7f7f;
            fxb = 0x35000000; fyb = 0x3f000000;
        }
        if (leaves && i == 2) {
            // Float addition of 0.5 rounds this value up to 1.0.
            t[0] = t[2] = 0; t[1] = t[3] = 0x01010101;
            fxb = 0x3effffff; fyb = 0x3f000000;
        }
        const u32 exp = blend(t[0], t[1], t[2], t[3], bits_to_float(fxb), bits_to_float(fyb), leaves);
        std::fprintf(out, "B %08X %08X %08X %08X %08X %08X %08X\n", t[0], t[1], t[2], t[3], fxb, fyb, exp);
        ++per_style[style];
        fx_zero += (fxb == 0);
        fy_one += (fyb == float_to_bits(1.0f));
    }
    std::fclose(out);
    if (leaves) std::fclose(leaves);
    std::printf("texlin_vectors: %u samples, texel styles (edge, random, equal bytes) %u %u %u, fx = 0: %u, fy = 1: %u, directed: %u\n", count,
                per_style[0], per_style[1], per_style[2], fx_zero, fy_one, directed);
    return 0;
}
