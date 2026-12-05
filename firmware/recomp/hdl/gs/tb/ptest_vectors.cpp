// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_ptest.vhd from the CPU GS of ps2-native-recomp
//  File       : ptest_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: ptest_vectors OUT [COUNT] [SEED]
//               Draws sprites of 1 x 1 pixel through ps2::gs::write with TEST_1 (ATE, ATST, AREF,
//               AFAIL, DATE, DATM, ZTE), FBA_1, FRAME_1 (PSM, FBMSK), PRIM (FGE), FOGCOL and the
//               F value of the second vertex (XYZF2). The sprite uses the colour and the F value
//               of its second vertex. Alpha blend, texture and dither are off. COLCLAMP is 1.
//               The frame word of the pixel is found with a calibration write_pixel. Before the
//               draw, the frame page has random data. The word of the pixel has a random value,
//               and the destination alpha bit is forced if the case needs it. The testbench
//               reads the frame word before and after the draw from GS memory.
//               Z check: if ZCHK = 1, the Z test is on with ZTST ALWAYS and the Z buffer is
//               PSMZ32 with ZMSK = 0. The Z word before has a value that is not equal to the
//               new Z. ZW = 1 if the CPU GS changed the Z word. Then ZW = 1 shows that the
//               alpha test and the destination alpha test allow the Z write.
//               Cases: all combinations of PSM, ATST, AFAIL with edge values of AREF and alpha,
//               DATE with both DATM values and both destination bits, fog with F 0, 0x80, 0xFF
//               and random values, then COUNT random cases.
//               Text format of OUT (hexadecimal values have all their digits):
//                 P psm ate atst aref afail date datm fba fbmsk fge fogcol f rgba addr1 zchk zw before after
//                   psm: 2 hex digits (FRAME PSM: 00 CT32, 01 CT24, 02 CT16, 0A CT16S)
//                   ate, atst (0 to 7), afail (0 to 3), date, datm, fba, fge, addr1, zchk, zw:
//                     decimal numbers
//                   aref, f: 2 hex digits. fbmsk, rgba, before, after: 8 hex digits.
//                   fogcol: 6 hex digits (B G R). rgba: A B G R, the source colour.
//                   before, after: the frame word in memory. addr1: bit 1 of the byte address
//                     (only for 16-bit formats).
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>

namespace {

using u8 = std::uint8_t;
using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr u32 kPage = 8192;
const u32 kPsm[] = {0x00, 0x01, 0x02, 0x0A};

struct Case {
    u32 psm = 0, ate = 0, atst = 1, aref = 0, afail = 0, date = 0, datm = 0, fba = 0, fbmsk = 0, fge = 0, fogcol = 0, f = 0, rgba = 0;
    int dbit = -1;   // destination alpha bit: -1 random
    u32 zchk = 0;
};

struct Generator {
    std::mt19937 rng;
    std::FILE *out;
    u64 vectors = 0, changed = 0, zw1 = 0, zchk = 0, fogged = 0, dfail = 0, afailed = 0;
    u64 per_psm[4] = {}, per_atst[8] = {}, per_afail[4] = {};

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    void run(const Case &c) {
        using ps2::gs::write;
        u8 *mem = ps2::gs::memory();
        u32 fpage = rnd(0, 250), zpage = rnd(260, 500);
        const u32 x = rnd(0, 63), y = rnd(0, 31);
        u8 *fp = mem + static_cast<size_t>(fpage) * kPage;
        u8 *zp = mem + static_cast<size_t>(zpage) * kPage;
        const u32 fbp = fpage * 32u, zbp = zpage * 32u;
        // calibration: byte address of the frame pixel
        std::memset(fp, 0, kPage);
        ps2::gs::write_pixel(c.psm, fbp, 1, x, y, 0xFFFFFFFFu);
        u32 off = 0;
        while (off < kPage && fp[off] == 0) ++off;
        if (off == kPage) { std::fprintf(stderr, "ptest_vectors: calibration failed\n"); std::exit(1); }
        const u32 word = off / 4, addr1 = (c.psm == 0x02 || c.psm == 0x0A) ? (off >> 1) & 1u : 0u;
        // start state
        for (u32 i = 0; i < kPage; ++i) fp[i] = static_cast<u8>(rng());
        u32 old = static_cast<u32>(rng());
        if (c.dbit >= 0) {
            const u32 bit = (c.psm == 0x02 || c.psm == 0x0A) ? 15u + 16u * addr1 : 31u;
            old = (old & ~(1u << bit)) | (static_cast<u32>(c.dbit) << bit);
        }
        std::memcpy(fp + word * 4, &old, 4);
        for (u32 i = 0; i < kPage; ++i) zp[i] = static_cast<u8>(rng());
        const u32 zold = static_cast<u32>(rng()) | 0x01000000u;   // is never equal to a Z of 24 bits
        ps2::gs::write_pixel(0x30, zbp, 1, x, y, zold);
        const u32 zbefore = ps2::gs::read_pixel(0x30, zbp, 1, x, y);
        u32 before;
        std::memcpy(&before, fp + word * 4, 4);
        // draw
        write(0x1A, 1);                                                    // PRMODECONT
        write(0x4C, (fbp / 32) | (1ull << 16) | (static_cast<u64>(c.psm) << 24) | (static_cast<u64>(c.fbmsk) << 32));  // FRAME_1
        write(0x40, (0x7FFull << 16) | (0x7FFull << 48));                  // SCISSOR
        write(0x18, 0);                                                    // XYOFFSET
        write(0x4A, c.fba);                                                // FBA_1
        write(0x47, static_cast<u64>(c.ate) | (static_cast<u64>(c.atst) << 1) | (static_cast<u64>(c.aref) << 4) | (static_cast<u64>(c.afail) << 12) |
                        (static_cast<u64>(c.date) << 14) | (static_cast<u64>(c.datm) << 15) | (static_cast<u64>(c.zchk) << 16) | (c.zchk ? 1ull << 17 : 0));  // TEST_1
        write(0x4E, (zbp / 32));                                           // ZBUF_1: PSMZ32, ZMSK 0
        write(0x22, 0);                                                    // SCANMSK
        write(0x45, 0);                                                    // DTHE
        write(0x46, 1);                                                    // COLCLAMP
        write(0x3D, c.fogcol);                                             // FOGCOL
        write(0x00, 6 | (c.fge ? 0x20u : 0u));                             // PRIM sprite, FGE
        write(0x01, 0x80000000ull | 0x7F);                                 // RGBAQ vertex 0
        write(0x05, (x * 16u) | (static_cast<u64>(y * 16u) << 16));
        write(0x01, c.rgba);                                               // RGBAQ vertex 1
        const u32 z = rnd(0, 0xFFFFFF);
        write(0x04, ((x + 1) * 16u) | (static_cast<u64>((y + 1) * 16u) << 16) | (static_cast<u64>(z) << 32) | (static_cast<u64>(c.f) << 56));  // kick with F
        u32 after;
        std::memcpy(&after, fp + word * 4, 4);
        const u32 zafter = ps2::gs::read_pixel(0x30, zbp, 1, x, y);
        const u32 zw = zafter != zbefore ? 1u : 0u;
        std::fprintf(out, "P %02X %u %u %02X %u %u %u %u %08X %u %06X %02X %08X %u %u %u %08X %08X\n", c.psm, c.ate, c.atst, c.aref, c.afail, c.date, c.datm,
                     c.fba, c.fbmsk, c.fge, c.fogcol, c.f, c.rgba, addr1, c.zchk, zw, before, after);
        ++vectors;
        changed += before != after;
        zchk += c.zchk;
        zw1 += c.zchk && zw;
        fogged += c.fge;
        ++per_psm[c.psm == 0 ? 0 : c.psm == 1 ? 1 : c.psm == 2 ? 2 : 3];
        ++per_atst[c.atst];
        ++per_afail[c.afail];
    }

    u32 rgba_with_alpha(u32 a) { return (static_cast<u32>(rng()) & 0x00FFFFFFu) | (a << 24); }
    u32 edge_alpha(u32 aref, u32 k) {
        switch (k) {
        case 0: return aref;
        case 1: return (aref - 1) & 0xFF;
        case 2: return (aref + 1) & 0xFF;
        case 3: return 0;
        case 4: return 0x80;
        case 5: return 0xFF;
        default: return rnd(0, 255);
        }
    }
    u32 fbmsk() { return chance(50) ? 0 : chance(25) ? 0xFFFFFFFFu : chance(50) ? 0xFF000000u : static_cast<u32>(rng()); }

    void directed() {
        const u32 arefs[] = {0, 0x80, 0xFF, 0x7F, 0x01, 0xFE};
        for (u32 psm : kPsm)
            for (u32 atst = 0; atst < 8; ++atst)
                for (u32 afail = 0; afail < 4; ++afail)
                    for (u32 aref : arefs)
                        for (u32 k = 0; k < 7; ++k) {
                            Case c;
                            c.psm = psm; c.ate = 1; c.atst = atst; c.afail = afail; c.aref = aref;
                            c.rgba = rgba_with_alpha(edge_alpha(aref, k));
                            c.fba = rnd(0, 1); c.fbmsk = fbmsk(); c.zchk = rnd(0, 1);
                            run(c);
                        }
        // ATE = 0 with all ATST and AFAIL: the test is off
        for (u32 psm : kPsm)
            for (u32 atst = 0; atst < 8; ++atst)
                for (u32 afail = 0; afail < 4; ++afail) {
                    Case c;
                    c.psm = psm; c.ate = 0; c.atst = atst; c.afail = afail; c.aref = rnd(0, 255);
                    c.rgba = rgba_with_alpha(rnd(0, 255)); c.fbmsk = fbmsk(); c.zchk = 1;
                    run(c);
                }
        // DATE: both DATM, both destination bits, with and without alpha test failure
        for (u32 psm : kPsm)
            for (u32 datm = 0; datm < 2; ++datm)
                for (int dbit = 0; dbit < 2; ++dbit)
                    for (u32 ate = 0; ate < 2; ++ate)
                        for (u32 afail = 0; afail < 4; ++afail)
                            for (u32 pass = 0; pass < 2; ++pass)
                                for (u32 rep = 0; rep < 3; ++rep) {
                                    Case c;
                                    c.psm = psm; c.date = 1; c.datm = datm; c.dbit = dbit;
                                    c.ate = ate; c.atst = 6; c.aref = 0x40; c.afail = afail;
                                    c.rgba = rgba_with_alpha(pass ? 0x41 + rnd(0, 100) : rnd(0, 0x40));
                                    c.fba = rnd(0, 1); c.fbmsk = fbmsk(); c.zchk = 1;
                                    run(c);
                                }
        // fog: F 0, 0x80, 0xFF and random, colours with edge values
        const u32 fvals[] = {0, 1, 0x7F, 0x80, 0xFE, 0xFF};
        const u32 cvals[] = {0, 0x01, 0x80, 0xFE, 0xFF};
        for (u32 psm : kPsm)
            for (u32 f : fvals)
                for (u32 cs : cvals)
                    for (u32 fc : cvals) {
                        Case c;
                        c.psm = psm; c.fge = 1; c.f = f;
                        c.fogcol = (fc << 16) | (fc << 8) | fc;
                        c.rgba = (rnd(0, 255) << 24) | (cs << 16) | (cs << 8) | cs;
                        c.fbmsk = fbmsk();
                        run(c);
                    }
        for (u32 psm : kPsm)
            for (u32 rep = 0; rep < 400; ++rep) {
                Case c;
                c.psm = psm; c.fge = 1; c.f = rnd(0, 255);
                c.fogcol = static_cast<u32>(rng()) & 0xFFFFFFu;
                c.rgba = static_cast<u32>(rng());
                c.fbmsk = chance(70) ? 0 : fbmsk();
                run(c);
            }
        // fog with alpha test: the test uses the alpha after fog (fog does not change alpha)
        for (u32 rep = 0; rep < 200; ++rep) {
            Case c;
            c.psm = kPsm[rnd(0, 3)]; c.fge = 1; c.f = rnd(0, 255); c.fogcol = static_cast<u32>(rng()) & 0xFFFFFFu;
            c.ate = 1; c.atst = rnd(0, 7); c.afail = rnd(0, 3); c.aref = rnd(0, 255);
            c.rgba = rgba_with_alpha(edge_alpha(c.aref, rnd(0, 6)));
            c.fbmsk = fbmsk(); c.zchk = 1;
            run(c);
        }
    }

    void random_case() {
        Case c;
        c.psm = kPsm[rnd(0, 3)];
        c.ate = chance(70); c.atst = rnd(0, 7); c.aref = chance(30) ? edge_alpha(0x80, rnd(0, 6)) : rnd(0, 255); c.afail = rnd(0, 3);
        c.date = chance(40); c.datm = rnd(0, 1); c.dbit = chance(60) ? static_cast<int>(rnd(0, 1)) : -1;
        c.fba = chance(30); c.fbmsk = chance(50) ? 0 : fbmsk();
        c.fge = chance(50); c.fogcol = static_cast<u32>(rng()) & 0xFFFFFFu; c.f = chance(30) ? fvalue() : rnd(0, 255);
        c.rgba = rgba_with_alpha(chance(40) ? edge_alpha(c.aref, rnd(0, 6)) : rnd(0, 255));
        c.zchk = chance(50);
        run(c);
    }
    u32 fvalue() { const u32 v[] = {0, 0x80, 0xFF}; return v[rnd(0, 2)]; }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: ptest_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 30000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "ptest_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    std::fprintf(g.out, "# gs_ptest vectors, made by ptest_vectors.cpp. One line for each pixel.\n");
    std::fprintf(g.out, "# format: P psm ate atst aref afail date datm fba fbmsk fge fogcol f rgba addr1 zchk zw before after\n");
    g.directed();
    for (u32 i = 0; i < count; ++i) g.random_case();
    std::fclose(g.out);
    auto n = [](u64 v) { return static_cast<unsigned long long>(v); };
    std::printf("ptest_vectors: %llu cases, %llu with a changed frame word, %llu with fog, %llu with Z check (%llu with Z written)\n", n(g.vectors), n(g.changed),
                n(g.fogged), n(g.zchk), n(g.zw1));
    std::printf("ptest_vectors: cases for CT32 CT24 CT16 CT16S: %llu %llu %llu %llu\n", n(g.per_psm[0]), n(g.per_psm[1]), n(g.per_psm[2]), n(g.per_psm[3]));
    return 0;
}
