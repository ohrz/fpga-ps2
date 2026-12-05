// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_texlin_addr.vhd (bilinear coordinates) from the float rule of the CPU GS
//  File       : texlin_addr_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-08
// ----------------------------------------------------------------------------------
//  Description: texlin_addr_vectors OUT [COUNT] [SEED]
//               The coordinate steps of the bilinear filter of the CPU GS of ps2-native-recomp
//               (runtime/src/gs/raster.cpp: shade, sample, fetch):
//                 u = U / 16 (FST) or s / 16 (FST with float) or (S/Q) * 2^TW (STQ)
//                 u = u - 0.5f, x0 = (int) floor(u), fx = u - (float) x0
//                 the 4 texels (x0, y0), (x0 + 1, y0), (x0, y0 + 1), (x0 + 1, y0 + 1)
//                 each coordinate goes through the wrap modes of CLAMP
//               The functions sample and fetch are not public, thus this tool has the same expressions.
//               The chain test of gs_texture compares the whole filter with the CPU GS. The tool must be
//               compiled with -ffp-contract=off -fno-fast-math (the CPU GS has no FMA instruction).
//               Text format of OUT (comments start with #). One line for each sample:
//                 A tex0 clamp fst fstf A B xa xb ya yb fx fy
//                 tex0 clamp: 16 hex digits. fst fstf: 0 or 1.
//                 A B: fst = 1, fstf = 0: the U and V of the 12.4 fixed point (16 bits, 8 hex digits, two's
//                      complement). Else: the IEEE single bits of s and t (FST float) or S/Q and T/Q (STQ).
//                 xa xb ya yb: the wrapped coordinates (decimal): the texels are (xa, ya), (xb, ya), (xa, yb), (xb, yb)
//                 fx fy: the fractions, IEEE single bits (8 hex digits)
//               The values of u come from several classes: near the texture, near the half
//               texel (u = 0.5 and the neighbours), between 0 and 0.5 (the one float rounding of the
//               fraction), tiny and denormal values, negative values, medium values (2^10 to 2^15), large values (2^20 to 2^31).
//               The tool does not make a coordinate of 2.0e9 or more (2^31 is 2.147e9, the C++ cast is not defined) and
//               REGION_CLAMP with MIN above MAX (std::clamp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <algorithm>
#include <cmath>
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

const u32 kPsms[] = {0x00, 0x01, 0x02, 0x0A, 0x13, 0x1B, 0x14, 0x24, 0x2C, 0x30, 0x31, 0x32, 0x3A, 0x03, 0x25};

// the wrap of raster.cpp (fetch)
int wrap(int v, int size, int mode, u32 min, u32 max) {
    switch (mode) {
    case 0: return v & (size - 1);
    case 1: return std::clamp(v, 0, size - 1);
    case 2: return std::clamp(v, static_cast<int>(min), static_cast<int>(max));
    default: return static_cast<int>((static_cast<u32>(v) & min) | max);
    }
}

struct Gen {
    std::mt19937 rng;
    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }
    u64 rnd64() { return (static_cast<u64>(rng()) << 32) | rng(); }

    // random float with the exponent in [elo, ehi] and a random mantissa
    float rfloat(int elo, int ehi) {
        const u32 e = static_cast<u32>(127 + static_cast<int>(rnd(0, static_cast<u32>(ehi - elo))) + elo);
        return bits_to_float(e << 23 | (static_cast<u32>(rng()) & 0x7FFFFFu));
    }
    // the float that is n steps above f (n < 0: below), f is not 0
    float next_up(float f, int n) {
        const u32 b = float_to_bits(f);
        return bits_to_float(f >= 0 ? b + static_cast<u32>(n) : b - static_cast<u32>(n));
    }
    // a value of u (the texture coordinate in texels, before the subtraction of 0.5f)
    float rand_u(u32 tex_size) {
        float u;
        switch (rnd(0, 13)) {
        case 0: case 1:  // in the texture, with a fraction
            u = (static_cast<float>(rnd(0, tex_size * 2 + 4)) - 2.0f) + rfloat(-24, -1);
            break;
        case 2:  // a multiple of 1/16
            u = static_cast<float>(static_cast<int>(rnd(0, tex_size * 32)) - 32) / 16.0f;
            break;
        case 3: {  // near k + 0.5
            const float k = static_cast<float>(static_cast<int>(rnd(0, tex_size + 3)) - 2) + 0.5f;
            u = next_up(k, static_cast<int>(rnd(0, 6)) - 3);
            break;
        }
        case 4: case 5:  // 0 to 0.5: the rounding of 1 - |fraction|
            u = rnd(0, 3) == 0 ? rfloat(-30, -2) : rfloat(-3, -2) + (rnd(0, 1) ? 0.0f : 0.25f);
            if (u >= 0.5f) u = 0.4999999f;
            break;
        case 6: {  // tiny and denormal values, both signs
            const u32 e = rnd(0, 30);
            u = bits_to_float((rnd(0, 1) ? 0x80000000u : 0u) | e << 23 | (static_cast<u32>(rng()) & 0x7FFFFFu));
            if (chance(30)) u = rnd(0, 1) ? 0.0f : -0.0f;
            break;
        }
        case 7: case 8:  // negative
            u = -rfloat(-10, 5);
            break;
        case 9: {  // large: 2^20 to 2^31 (the C++ cast is defined below 2^31)
            u = rfloat(20, 30);
            if (chance(30)) u = std::floor(u);
            if (chance(50)) u = -u;
            break;
        }
        case 10: {  // around 2^23 and 2^24, where u - 0.5f rounds
            const int ex = rnd(0, 1) ? 23 : 24;
            u = std::ldexp(1.0f, ex) + static_cast<float>(static_cast<int>(rnd(0, 8)) - 4) + (chance(50) ? 0.5f : 0.0f);
            if (chance(30)) u = -u;
            break;
        }
        case 11:  // medium: 2^10 to 2^15 (beyond the texture, the saturation of the integer part at 2048)
            u = rfloat(10, 14);
            if (chance(20)) u = -u;
            break;
        case 13:  // all exponents from 2^-40 to 2^23, both signs (each case of the integer path for u - 0.5f)
            u = rfloat(-40, 23);
            if (chance(10)) u = std::ldexp(1.0f, static_cast<int>(rnd(0, 27)) - 3) - (chance(50) ? 0.5f : 0.0f);
            if (chance(50)) u = -u;
            break;
        default:  // near 0.5, 1.5 and so on, exactly
            u = static_cast<float>(rnd(0, 20)) + 0.5f;
            if (chance(30)) u = -u;
            break;
        }
        return u;
    }
};

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: texlin_addr_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 20000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261108;
    std::FILE *out = std::fopen(argv[1], "w");
    if (!out) {
        std::fprintf(stderr, "texlin_addr_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    Gen g;
    g.rng.seed(seed);
    std::fprintf(out, "# texlin_addr_vectors seed %u: coordinates of the bilinear filter (raster.cpp, sample and fetch)\n", seed);
    std::fprintf(out, "# A tex0 clamp fst fstf A B xa xb ya yb fx fy : see texlin_addr_vectors.cpp\n");
    u32 per_kind[3] = {}, neg_n = 0, fx_one = 0, fx_zero = 0, big_n = 0, tiny_n = 0;
    u32 wms_n[4] = {}, wmt_n[4] = {};
    for (u32 i = 0; i < count; ++i) {
        const u32 psm = kPsms[g.rnd(0, sizeof kPsms / sizeof *kPsms - 1)];
        u32 tw = g.rnd(0, 10), th = g.rnd(0, 10);
        if (g.chance(6)) tw = g.rnd(11, 15);
        if (g.chance(6)) th = g.rnd(11, 15);
        const u64 tex0 = static_cast<u64>(g.rnd(0, 16383)) | static_cast<u64>(g.rnd(0, 63)) << 14 | static_cast<u64>(psm) << 20 | static_cast<u64>(tw) << 26 |
                         static_cast<u64>(th) << 30 | (g.rnd64() & 0xFFFFFFFC00000000ull);
        const u32 lgu = std::min<u32>(tw, 10u), lgv = std::min<u32>(th, 10u);
        u32 wms = g.rnd(0, 3), wmt = g.rnd(0, 3);
        u32 minu = g.rnd(0, 1023), maxu = g.rnd(0, 1023), minv = g.rnd(0, 1023), maxv = g.rnd(0, 1023);
        if (g.chance(50)) {
            minu &= (1u << g.rnd(0, 10)) - 1;
            minv &= (1u << g.rnd(0, 10)) - 1;
        }
        if (wms == 2 && minu > maxu) std::swap(minu, maxu);
        if (wmt == 2 && minv > maxv) std::swap(minv, maxv);
        const u64 clamp = static_cast<u64>(wms) | static_cast<u64>(wmt) << 2 | static_cast<u64>(minu) << 4 | static_cast<u64>(maxu) << 14 | static_cast<u64>(minv) << 24 |
                          static_cast<u64>(maxv) << 34 | (g.rnd64() & 0xFFFFF00000000000ull);
        const u32 kind = g.rnd(0, 2);   // 0: FST fixed, 1: FST float, 2: STQ
        float u, v;
        u32 ua, ub;
        if (kind == 0) {
            const int iu = g.chance(10) ? static_cast<int>(g.rnd(0, 65535)) - 32768 : static_cast<int>(g.rnd(0, g.chance(50) ? 16383 : (16u << std::min(tw, 10u)) * 2));
            const int iv = g.chance(10) ? static_cast<int>(g.rnd(0, 65535)) - 32768 : static_cast<int>(g.rnd(0, g.chance(50) ? 16383 : (16u << std::min(th, 10u)) * 2));
            u = static_cast<float>(iu) / 16.0f;
            v = static_cast<float>(iv) / 16.0f;
            ua = static_cast<u32>(iu) & 0xFFFFu;
            ub = static_cast<u32>(iv) & 0xFFFFu;
        } else {
            u = g.rand_u(1u << lgu);
            v = g.rand_u(1u << lgv);
            if (kind == 1) {
                const float s = u * 16.0f, t = v * 16.0f;     // exact
                u = s / 16.0f;
                v = t / 16.0f;
                ua = float_to_bits(s);
                ub = float_to_bits(t);
            } else {
                const float sq = u / static_cast<float>(1 << lgu), tq = v / static_cast<float>(1 << lgv);   // exact
                u = sq * static_cast<float>(1 << lgu);
                v = tq * static_cast<float>(1 << lgv);
                ua = float_to_bits(sq);
                ub = float_to_bits(tq);
            }
        }
        if (!(std::fabs(u) < 2.0e9f) || !(std::fabs(v) < 2.0e9f)) {
            --i;
            continue;
        }
        // the steps of raster.cpp (sample, fetch)
        u -= 0.5f;
        v -= 0.5f;
        const int x0 = static_cast<int>(std::floor(u)), y0 = static_cast<int>(std::floor(v));
        const float fx = u - static_cast<float>(x0), fy = v - static_cast<float>(y0);
        const int xa = wrap(x0, 1 << lgu, static_cast<int>(wms), minu, maxu), xb = wrap(x0 + 1, 1 << lgu, static_cast<int>(wms), minu, maxu);
        const int ya = wrap(y0, 1 << lgv, static_cast<int>(wmt), minv, maxv), yb = wrap(y0 + 1, 1 << lgv, static_cast<int>(wmt), minv, maxv);
        std::fprintf(out, "A %016llX %016llX %u %u %08X %08X %d %d %d %d %08X %08X\n", static_cast<unsigned long long>(tex0), static_cast<unsigned long long>(clamp),
                     kind == 2 ? 0u : 1u, kind == 1 ? 1u : 0u, ua, ub, xa, xb, ya, yb, float_to_bits(fx), float_to_bits(fy));
        ++per_kind[kind];
        neg_n += (u < 0.0f) + (v < 0.0f);
        fx_one += (fx == 1.0f) + (fy == 1.0f);
        fx_zero += (fx == 0.0f) + (fy == 0.0f);
        big_n += (std::fabs(u) >= 1048576.0f);
        tiny_n += (std::fabs(u) < 0.5f && std::fabs(u) > 0.0f);
        ++wms_n[wms];
        ++wmt_n[wmt];
    }
    std::fclose(out);
    std::printf("texlin_addr_vectors: %u samples (FST fixed, FST float, STQ) %u %u %u, u' < 0: %u, fraction 0: %u, fraction 1: %u, |u'| < 0.5: %u, |u'| >= 2^20: %u\n", count,
                per_kind[0], per_kind[1], per_kind[2], neg_n, fx_zero, fx_one, tiny_n, big_n);
    std::printf("  wms: %u %u %u %u, wmt: %u %u %u %u\n", wms_n[0], wms_n[1], wms_n[2], wms_n[3], wmt_n[0], wmt_n[1], wmt_n[2], wmt_n[3]);
    return 0;
}
