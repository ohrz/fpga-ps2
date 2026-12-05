// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_ztest.vhd from the CPU GS of ps2-native-recomp
//  File       : ztest_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: ztest_vectors OUT [COUNT] [SEED]
//               Draws sprites of 1 x 1 pixel through ps2::gs::write with TEST_1 (ZTE, ZTST)
//               and ZBUF_1 (ZBP, PSM, ZMSK). Before the draw, the frame pixel (PSMCT32) is 0
//               and the Z word has a random value in the bytes that the format does not use.
//               The sprite colour has a red value that is not 0. If the frame pixel is not 0
//               after the draw, the colour was written (pass flag). The Z of the first vertex
//               is random, the Z of the second vertex is the Z that the sprite uses.
//               With ALLOW = 0, the alpha test is on (ATST never, AFAIL FB_ONLY). Then the CPU GS
//               writes the colour but not Z. With ALLOW = 1, the alpha test is off.
//               The Z buffer word is found with a test write in the calibration step.
//               First, all combinations of PSM, ZTE, ZTST, ZMSK and ALLOW with 12 x 12
//               values of Z and old Z. Then COUNT random cases.
//               Text format of OUT (hexadecimal values have all their digits):
//                 Z psm ztst zte zmsk allow addr1 z before after pass
//                   psm: 2 hex digits (ZBUF PSM field with prefix 3: 30, 31, 32, 3A)
//                   ztst, zte, zmsk, allow, addr1, pass: decimal 0 or 1 (ztst 0 to 3)
//                   z: 8 hex digits, the vertex Z. before, after: 8 hex digits, the Z word in memory.
//                   addr1: bit 1 of the byte address of the pixel (only for 16-bit formats).
//               Z writes with the same value are not visible in the vectors.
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

constexpr u32 kPage = 8192;
const u32 kPsm[] = {0x30, 0x31, 0x32, 0x3A};

u32 zmax_of(u32 psm) { return psm == 0x31 ? 0xFFFFFFu : (psm == 0x32 || psm == 0x3A) ? 0xFFFFu : 0xFFFFFFFFu; }

struct Case {
    u32 psm, ztst, zte, zmsk, allow, z, old, zpage, fpage, x, y;
};

struct Generator {
    std::mt19937 rng;
    std::FILE *out;
    u64 vectors = 0, passed = 0, zwritten = 0, byte_diff = 0;
    u64 per_psm[4] = {}, per_ztst[4] = {};

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    void run(const Case &c) {
        using ps2::gs::write;
        u8 *mem = ps2::gs::memory();
        u8 *zp = mem + static_cast<size_t>(c.zpage) * kPage;
        u8 *fp = mem + static_cast<size_t>(c.fpage) * kPage;
        const u32 zbp = c.zpage * 32u, fbp = c.fpage * 32u;
        // calibration: byte address of the Z pixel
        std::memset(zp, 0, kPage);
        ps2::gs::write_pixel(c.psm, zbp, 1, c.x, c.y, 0xFFFFFFFFu);
        u32 off = 0;
        while (off < kPage && zp[off] == 0) ++off;
        if (off == kPage) { std::fprintf(stderr, "ztest_vectors: calibration failed\n"); std::exit(1); }
        const u32 word = off / 4, addr1 = (c.psm == 0x32 || c.psm == 0x3A) ? (off >> 1) & 1u : 0u;
        // start state
        for (u32 i = 0; i < kPage; ++i) zp[i] = static_cast<u8>(rng());
        ps2::gs::write_pixel(c.psm, zbp, 1, c.x, c.y, c.old);
        std::memset(fp, 0, kPage);
        u32 before;
        std::memcpy(&before, zp + word * 4, 4);
        // draw
        write(0x1A, 1);                                       // PRMODECONT
        write(0x4C, (fbp / 32) | (1ull << 16));               // FRAME_1: PSMCT32, FBW 1, FBMSK 0
        write(0x40, (0x7FFull << 16) | (0x7FFull << 48));  // SCISSOR
        write(0x18, 0);                                       // XYOFFSET
        write(0x4A, 0);                                       // FBA
        write(0x47, (c.allow ? 0ull : (1ull | (1ull << 12))) | (static_cast<u64>(c.zte) << 16) | (static_cast<u64>(c.ztst) << 17));  // TEST_1
        write(0x4E, (zbp / 32) | (static_cast<u64>(c.psm & 0xF) << 24) | (static_cast<u64>(c.zmsk) << 32));  // ZBUF_1
        write(0x22, 0);                                       // SCANMSK
        write(0x45, 0);                                       // DTHE
        write(0x46, 1);                                       // COLCLAMP
        write(0x00, 6);                                       // PRIM sprite
        write(0x01, 0x80000000ull | (rnd(1, 255)));           // RGBAQ vertex 0
        write(0x05, (c.x * 16u) | (static_cast<u64>(c.y * 16u) << 16) | (static_cast<u64>(rng()) << 32));
        write(0x01, 0x80000000ull | (rnd(1, 255)) | (rnd(0, 255) << 8) | (rnd(0, 255) << 16));  // RGBAQ vertex 1
        write(0x05, ((c.x + 1) * 16u) | (static_cast<u64>((c.y + 1) * 16u) << 16) | (static_cast<u64>(c.z) << 32));  // kick
        u32 after;
        std::memcpy(&after, zp + word * 4, 4);
        u32 fb;
        std::memcpy(&fb, fp, 4);
        const u32 fbread = ps2::gs::read_pixel(0, fbp, 1, c.x, c.y);
        const u32 pass = fbread != 0 ? 1u : 0u;
        (void)fb;
        std::fprintf(out, "Z %02X %u %u %u %u %u %08X %08X %08X %u\n", c.psm, c.ztst, c.zte, c.zmsk, c.allow, addr1, c.z, before, after, pass);
        ++vectors;
        passed += pass;
        zwritten += before != after;
        ++per_psm[c.psm == 0x30 ? 0 : c.psm == 0x31 ? 1 : c.psm == 0x32 ? 2 : 3];
        ++per_ztst[c.ztst];
    }

    void place(Case &c) {
        c.zpage = rnd(0, 250);
        do c.fpage = rnd(0, 500); while (c.fpage == c.zpage);
        c.x = rnd(0, 63);
        c.y = rnd(0, 31);
    }

    u32 special(u32 psm, u32 other, u32 k) {
        const u32 zm = zmax_of(psm);
        switch (k % 12) {
        case 0: return 0;
        case 1: return 1;
        case 2: return zm;
        case 3: return zm - 1;
        case 4: return zm + 1;                 // above the format
        case 5: return 0xFFFFFFFFu;
        case 6: return 0x80000000u;
        case 7: return other;                  // equal
        case 8: return other + 1;
        case 9: return other - 1;
        case 10: return rng() & zm;
        default: return rng();
        }
    }

    void directed() {
        for (u32 psm : kPsm)
            for (u32 ztst = 0; ztst < 4; ++ztst)
                for (u32 zte = 0; zte < 2; ++zte)
                    for (u32 zmsk = 0; zmsk < 2; ++zmsk)
                        for (u32 allow = 0; allow < 2; ++allow)
                            for (u32 a = 0; a < 12; ++a)
                                for (u32 b = 0; b < 12; ++b) {
                                    Case c{psm, ztst, zte, zmsk, allow, 0, 0, 0, 0, 0, 0};
                                    place(c);
                                    c.old = special(psm, 0x1234567u, a) & zmax_of(psm);
                                    c.z = special(psm, c.old, b);
                                    run(c);
                                }
    }

    void random_case() {
        Case c{kPsm[rnd(0, 3)], rnd(0, 3), chance(75) ? 1u : 0u, chance(30) ? 1u : 0u, chance(80) ? 1u : 0u, 0, 0, 0, 0, 0, 0};
        place(c);
        const u32 zm = zmax_of(c.psm);
        c.old = chance(20) ? special(c.psm, 0, rnd(0, 11)) & zm : rng() & zm;
        const u32 k = rnd(0, 99);
        if (k < 25) c.z = c.old;
        else if (k < 50) c.z = c.old + rnd(0, 2) - 1;
        else if (k < 70) c.z = rng();
        else if (k < 85) c.z = rng() & zm;
        else c.z = special(c.psm, c.old, rnd(0, 11));
        run(c);
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: ztest_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 20000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "ztest_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    g.directed();
    for (u32 i = 0; i < count; ++i) g.random_case();
    std::fclose(g.out);
    std::printf("ztest_vectors: %llu cases, %llu with colour written, %llu with a changed Z word\n", static_cast<unsigned long long>(g.vectors),
                static_cast<unsigned long long>(g.passed), static_cast<unsigned long long>(g.zwritten));
    std::printf("ztest_vectors: cases for Z32 Z24 Z16 Z16S: %llu %llu %llu %llu; for ZTST 0..3: %llu %llu %llu %llu\n",
                static_cast<unsigned long long>(g.per_psm[0]), static_cast<unsigned long long>(g.per_psm[1]), static_cast<unsigned long long>(g.per_psm[2]),
                static_cast<unsigned long long>(g.per_psm[3]), static_cast<unsigned long long>(g.per_ztst[0]), static_cast<unsigned long long>(g.per_ztst[1]),
                static_cast<unsigned long long>(g.per_ztst[2]), static_cast<unsigned long long>(g.per_ztst[3]));
    return 0;
}
