// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_pixel.vhd from the CPU GS of ps2-native-recomp
//  File       : pixel_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: pixel_vectors OUT [COUNT] [SEED]
//               Draws sprites of 1 x 1 pixel through ps2::gs::write. All features work at the
//               same time: TEST_1 (ATE, ATST, AREF, AFAIL, DATE, DATM, ZTE, ZTST), ZBUF_1 (PSM,
//               ZMSK), FRAME_1 (PSM, FBMSK), ALPHA_1, PABE, FBA, COLCLAMP, FOGCOL, PRIM (FGE, ABE).
//               The frame and the Z buffer are in different pages. The sprite uses the colour, the
//               F value and the Z of its second vertex. A case with FGE = 1 uses XYZF2 (Z has 24 bits).
//               Texture and dither are off. The testbench reads the frame word and the Z word
//               before and after the draw from GS memory (calibration with write_pixel).
//               Directed cases (each with random values for all other fields):
//                 1. alpha test fail (ATST NEVER) with each AFAIL, with Z test pass and fail
//                 2. DATE fail with alpha blend
//                 3. AFAIL RGB_ONLY with alpha blend, FBMSK and FBA
//                 4. fog, then alpha test
//                 5. Z test with all Z formats and ZMSK
//               Then COUNT random cases.
//               Text format of OUT, one line for each pixel (hexadecimal values have all digits):
//                 X fpsm fbmsk ate atst aref afail date datm zpsm zmsk zte ztst abe asel bsel csel dsel
//                   fix pabe fba clamp fge fogcol fbaddr1 zaddr1 rgba f z fbbefore fbafter zbefore zafter
//                 fpsm: 2 hex digits (FRAME PSM 00, 01, 02, 0A). zpsm: 2 hex digits (30, 31, 32, 3A).
//                 fbmsk, rgba, z, fbbefore, fbafter, zbefore, zafter: 8 hex digits.
//                 aref, fix, f: 2 hex digits. fogcol: 6 hex digits (B G R). rgba: A B G R.
//                 All other fields are decimal numbers. fbaddr1 and zaddr1 are bit 1 of the byte
//                 address of the pixel (only for 16-bit formats, else 0).
//                 fbbefore, fbafter, zbefore, zafter: the words in GS memory.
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
const u32 kFpsm[] = {0x00, 0x01, 0x02, 0x0A};
const u32 kZpsm[] = {0x30, 0x31, 0x32, 0x3A};

u32 zmax_of(u32 psm) { return psm == 0x31 ? 0xFFFFFFu : (psm == 0x32 || psm == 0x3A) ? 0xFFFFu : 0xFFFFFFFFu; }

struct Case {
    u32 fpsm = 0, fbmsk = 0, ate = 0, atst = 1, aref = 0, afail = 0, date = 0, datm = 0, zpsm = 0x30, zmsk = 0, zte = 0, ztst = 1;
    u32 abe = 0, sa = 0, sb = 0, sc = 0, sd = 0, fix = 0, pabe = 0, fba = 0, clamp = 1, fge = 0, fogcol = 0, rgba = 0, f = 0;
    u32 z = 0, zold = 0;
    int dbit = -1;   // destination alpha bit: -1 random
    bool xyzf = false;
};

struct Generator {
    std::mt19937 rng;
    std::FILE *out;
    u64 vectors = 0, fb_changed = 0, z_changed = 0, fb_same_blend = 0, date_fail = 0, ate_on = 0, fogged = 0, blended = 0, ztest_on = 0;
    u64 per_fpsm[4] = {}, per_zpsm[4] = {}, per_afail[4] = {};

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }

    // Find the byte offset of a pixel in a page with a test write.
    u32 calibrate(u8 *page, u32 psm, u32 bp, u32 x, u32 y) {
        std::memset(page, 0, kPage);
        ps2::gs::write_pixel(psm, bp, 1, x, y, 0xFFFFFFFFu);
        u32 off = 0;
        while (off < kPage && page[off] == 0) ++off;
        if (off == kPage) { std::fprintf(stderr, "pixel_vectors: calibration failed\n"); std::exit(1); }
        return off;
    }

    void run(Case c) {
        using ps2::gs::write;
        u8 *mem = ps2::gs::memory();
        const u32 fpage = rnd(0, 250), zpage = rnd(260, 500);
        const u32 x = rnd(0, 63), y = rnd(0, 31);
        u8 *fp = mem + static_cast<size_t>(fpage) * kPage;
        u8 *zp = mem + static_cast<size_t>(zpage) * kPage;
        const u32 fbp = fpage * 32u, zbp = zpage * 32u;
        const bool f16 = c.fpsm == 0x02 || c.fpsm == 0x0A, z16 = c.zpsm == 0x32 || c.zpsm == 0x3A;
        const u32 foff = calibrate(fp, c.fpsm, fbp, x, y), zoff = calibrate(zp, c.zpsm, zbp, x, y);
        const u32 fword = foff / 4, fadr1 = f16 ? (foff >> 1) & 1u : 0u;
        const u32 zword = zoff / 4, zadr1 = z16 ? (zoff >> 1) & 1u : 0u;
        // start state of the frame page and the Z page
        for (u32 i = 0; i < kPage; ++i) fp[i] = static_cast<u8>(rng());
        u32 old = static_cast<u32>(rng());
        if (c.dbit >= 0 && c.fpsm != 0x01) {
            const u32 bit = f16 ? 15u + 16u * fadr1 : 31u;
            old = (old & ~(1u << bit)) | (static_cast<u32>(c.dbit) << bit);
        }
        std::memcpy(fp + fword * 4, &old, 4);
        for (u32 i = 0; i < kPage; ++i) zp[i] = static_cast<u8>(rng());
        ps2::gs::write_pixel(c.zpsm, zbp, 1, x, y, c.zold);
        u32 fbefore, zbefore;
        std::memcpy(&fbefore, fp + fword * 4, 4);
        std::memcpy(&zbefore, zp + zword * 4, 4);
        // draw
        write(0x1A, 1);                                                    // PRMODECONT
        write(0x4C, (fbp / 32) | (1ull << 16) | (static_cast<u64>(c.fpsm) << 24) | (static_cast<u64>(c.fbmsk) << 32));  // FRAME_1
        write(0x40, (0x7FFull << 16) | (0x7FFull << 48));                  // SCISSOR
        write(0x18, 0);                                                    // XYOFFSET
        write(0x4A, c.fba);                                                // FBA_1
        write(0x47, static_cast<u64>(c.ate) | (static_cast<u64>(c.atst) << 1) | (static_cast<u64>(c.aref) << 4) | (static_cast<u64>(c.afail) << 12) |
                        (static_cast<u64>(c.date) << 14) | (static_cast<u64>(c.datm) << 15) | (static_cast<u64>(c.zte) << 16) | (static_cast<u64>(c.ztst) << 17));  // TEST_1
        write(0x4E, (zbp / 32) | (static_cast<u64>(c.zpsm & 0xF) << 24) | (static_cast<u64>(c.zmsk) << 32));  // ZBUF_1
        write(0x42, c.sa | (c.sb << 2) | (c.sc << 4) | (c.sd << 6) | (static_cast<u64>(c.fix) << 32));       // ALPHA_1
        write(0x49, c.pabe);                                               // PABE
        write(0x22, 0);                                                    // SCANMSK
        write(0x45, 0);                                                    // DTHE
        write(0x46, c.clamp);                                              // COLCLAMP
        write(0x3D, c.fogcol);                                             // FOGCOL
        write(0x00, 6 | (c.fge ? 0x20u : 0u) | (c.abe ? 0x40u : 0u));      // PRIM sprite, FGE, ABE
        write(0x01, static_cast<u64>(rng()));                              // RGBAQ vertex 0
        write(0x05, (x * 16u) | (static_cast<u64>(y * 16u) << 16) | (static_cast<u64>(rng()) << 32));
        write(0x01, c.rgba);                                               // RGBAQ vertex 1
        if (c.xyzf)
            write(0x04, ((x + 1) * 16u) | (static_cast<u64>((y + 1) * 16u) << 16) | (static_cast<u64>(c.z & 0xFFFFFFu) << 32) | (static_cast<u64>(c.f) << 56));
        else
            write(0x05, ((x + 1) * 16u) | (static_cast<u64>((y + 1) * 16u) << 16) | (static_cast<u64>(c.z) << 32));
        u32 fafter, zafter;
        std::memcpy(&fafter, fp + fword * 4, 4);
        std::memcpy(&zafter, zp + zword * 4, 4);
        const u32 zout = c.xyzf ? (c.z & 0xFFFFFFu) : c.z;
        const u32 fout = c.xyzf ? c.f : 0;
        std::fprintf(out, "X %02X %08X %u %u %02X %u %u %u %02X %u %u %u %u %u %u %u %u %02X %u %u %u %u %06X %u %u %08X %02X %08X %08X %08X %08X %08X\n", c.fpsm,
                     c.fbmsk, c.ate, c.atst, c.aref, c.afail, c.date, c.datm, c.zpsm, c.zmsk, c.zte, c.ztst, c.abe, c.sa, c.sb, c.sc, c.sd, c.fix, c.pabe, c.fba,
                     c.clamp, c.fge, c.fogcol, fadr1, zadr1, c.rgba, fout, zout, fbefore, fafter, zbefore, zafter);
        ++vectors;
        fb_changed += fbefore != fafter;
        z_changed += zbefore != zafter;
        date_fail += c.date && fbefore == fafter && zbefore == zafter;
        ate_on += c.ate;
        fogged += c.fge;
        blended += c.abe;
        ztest_on += c.zte;
        ++per_fpsm[c.fpsm == 0 ? 0 : c.fpsm == 1 ? 1 : c.fpsm == 2 ? 2 : 3];
        ++per_zpsm[c.zpsm == 0x30 ? 0 : c.zpsm == 0x31 ? 1 : c.zpsm == 0x32 ? 2 : 3];
        ++per_afail[c.afail];
    }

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
    u32 fbmsk() { return chance(45) ? 0 : chance(25) ? 0xFFFFFFFFu : chance(40) ? 0xFF000000u : chance(30) ? 0x00FFFFFFu : static_cast<u32>(rng()); }

    // Fill all fields with random values. Directed cases override fields afterwards.
    void randomize(Case &c) {
        c.fpsm = kFpsm[rnd(0, 3)];
        c.fbmsk = fbmsk();
        c.ate = chance(60); c.atst = rnd(0, 7); c.aref = chance(30) ? rnd(0, 1) * 0xFF : rnd(0, 255); c.afail = rnd(0, 3);
        c.date = chance(35); c.datm = rnd(0, 1); c.dbit = chance(70) ? static_cast<int>(rnd(0, 1)) : -1;
        c.zpsm = kZpsm[rnd(0, 3)]; c.zmsk = chance(30); c.zte = chance(75); c.ztst = rnd(0, 3);
        c.abe = chance(65); c.sa = rnd(0, 3); c.sb = rnd(0, 3); c.sc = rnd(0, 3); c.sd = rnd(0, 3); c.fix = rnd(0, 255);
        c.pabe = chance(30); c.fba = chance(30); c.clamp = chance(60);
        c.fge = chance(40); c.fogcol = static_cast<u32>(rng()) & 0xFFFFFFu;
        const u32 fv[] = {0, 0x80, 0xFF};
        c.f = chance(30) ? fv[rnd(0, 2)] : rnd(0, 255);
        c.rgba = static_cast<u32>(rng());
        if (chance(40)) c.rgba = (c.rgba & 0x00FFFFFFu) | (edge_alpha(c.aref, rnd(0, 6)) << 24);
        c.xyzf = c.fge || chance(30);
        zvalues(c);
    }

    void zvalues(Case &c) {
        const u32 zm = zmax_of(c.zpsm);
        c.zold = chance(20) ? (chance(50) ? 0 : zm) : (rng() & zm);
        const u32 k = rnd(0, 99);
        if (k < 25) c.z = c.zold;
        else if (k < 50) c.z = c.zold + rnd(0, 2) - 1;
        else if (k < 70) c.z = rng();
        else c.z = rng() & zm;
        if (c.xyzf) c.z &= 0xFFFFFFu;
    }

    void directed() {
        // 1. alpha test fails (NEVER) with each AFAIL and each Z test result
        for (u32 afail = 0; afail < 4; ++afail)
            for (u32 ztst = 0; ztst < 4; ++ztst)
                for (u32 zte = 0; zte < 2; ++zte)
                    for (u32 zmsk = 0; zmsk < 2; ++zmsk)
                        for (u32 rep = 0; rep < 40; ++rep) {
                            Case c;
                            randomize(c);
                            c.ate = 1; c.atst = 0; c.afail = afail; c.ztst = ztst; c.zte = zte; c.zmsk = zmsk;
                            zvalues(c);
                            run(c);
                        }
        // alpha test with all ATST, edge values of AREF and alpha, all AFAIL
        for (u32 atst = 0; atst < 8; ++atst)
            for (u32 afail = 0; afail < 4; ++afail)
                for (u32 k = 0; k < 7; ++k)
                    for (u32 rep = 0; rep < 12; ++rep) {
                        Case c;
                        randomize(c);
                        c.ate = 1; c.atst = atst; c.afail = afail;
                        c.rgba = (c.rgba & 0x00FFFFFFu) | (edge_alpha(c.aref, k) << 24);
                        run(c);
                    }
        // 2. DATE fail with alpha blend
        for (u32 fpsm : kFpsm)
            for (u32 datm = 0; datm < 2; ++datm)
                for (u32 pabe = 0; pabe < 2; ++pabe)
                    for (u32 rep = 0; rep < 40; ++rep) {
                        Case c;
                        randomize(c);
                        c.fpsm = fpsm; c.date = 1; c.datm = datm; c.dbit = static_cast<int>(1 - datm); c.abe = 1; c.pabe = pabe;
                        if (c.sa == 3 && c.sb == 3) c.sa = 0;
                        run(c);
                    }
        // DATE pass with blend and alpha test
        for (u32 rep = 0; rep < 400; ++rep) {
            Case c;
            randomize(c);
            c.date = 1; c.dbit = static_cast<int>(c.datm); c.abe = 1;
            run(c);
        }
        // 3. RGB_ONLY with alpha blend, FBMSK and FBA
        for (u32 fpsm : kFpsm)
            for (u32 fba = 0; fba < 2; ++fba)
                for (u32 pabe = 0; pabe < 2; ++pabe)
                    for (u32 rep = 0; rep < 50; ++rep) {
                        Case c;
                        randomize(c);
                        c.fpsm = fpsm; c.fba = fba; c.pabe = pabe; c.abe = 1; c.ate = 1; c.afail = 3;
                        c.atst = chance(50) ? 0 : 6;
                        c.rgba = (c.rgba & 0x00FFFFFFu) | (edge_alpha(c.aref, rnd(0, 6)) << 24);
                        c.fbmsk = chance(50) ? static_cast<u32>(rng()) : fbmsk();
                        run(c);
                    }
        // 4. fog, then alpha test
        for (u32 rep = 0; rep < 1500; ++rep) {
            Case c;
            randomize(c);
            c.fge = 1; c.xyzf = true; c.ate = 1; c.atst = rnd(0, 7);
            c.rgba = (c.rgba & 0x00FFFFFFu) | (edge_alpha(c.aref, rnd(0, 6)) << 24);
            zvalues(c);
            run(c);
        }
        // 5. Z test with all Z formats, ZTST and ZMSK, all frame formats
        for (u32 zpsm : kZpsm)
            for (u32 fpsm : kFpsm)
                for (u32 ztst = 0; ztst < 4; ++ztst)
                    for (u32 zmsk = 0; zmsk < 2; ++zmsk)
                        for (u32 rep = 0; rep < 12; ++rep) {
                            Case c;
                            randomize(c);
                            c.zpsm = zpsm; c.fpsm = fpsm; c.ztst = ztst; c.zmsk = zmsk; c.zte = 1;
                            zvalues(c);
                            run(c);
                        }
    }

    void random_case() {
        Case c;
        randomize(c);
        run(c);
    }
};

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: pixel_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 40000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::init();
    Generator g;
    g.rng.seed(seed);
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "pixel_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    std::fprintf(g.out, "# gs_pixel vectors, made by pixel_vectors.cpp. One line for each pixel.\n");
    std::fprintf(g.out, "# format: X fpsm fbmsk ate atst aref afail date datm zpsm zmsk zte ztst abe asel bsel csel dsel fix pabe fba clamp fge fogcol "
                        "fbaddr1 zaddr1 rgba f z fbbefore fbafter zbefore zafter\n");
    g.directed();
    for (u32 i = 0; i < count; ++i) g.random_case();
    std::fclose(g.out);
    auto n = [](u64 v) { return static_cast<unsigned long long>(v); };
    std::printf("pixel_vectors: %llu cases, %llu with a changed frame word, %llu with a changed Z word, %llu with nothing changed and DATE\n", n(g.vectors),
                n(g.fb_changed), n(g.z_changed), n(g.date_fail));
    std::printf("pixel_vectors: ATE %llu, fog %llu, blend %llu, Z test %llu\n", n(g.ate_on), n(g.fogged), n(g.blended), n(g.ztest_on));
    std::printf("pixel_vectors: cases for CT32 CT24 CT16 CT16S: %llu %llu %llu %llu; for Z32 Z24 Z16 Z16S: %llu %llu %llu %llu; AFAIL 0..3: %llu %llu %llu %llu\n",
                n(g.per_fpsm[0]), n(g.per_fpsm[1]), n(g.per_fpsm[2]), n(g.per_fpsm[3]), n(g.per_zpsm[0]), n(g.per_zpsm[1]), n(g.per_zpsm[2]), n(g.per_zpsm[3]),
                n(g.per_afail[0]), n(g.per_afail[1]), n(g.per_afail[2]), n(g.per_afail[3]));
    return 0;
}
