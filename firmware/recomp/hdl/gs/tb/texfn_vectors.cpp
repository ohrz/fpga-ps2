// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_texfn.vhd from the CPU GS of ps2-native-recomp
//  File       : texfn_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: texfn_vectors OUT [COUNT] [SEED]
//               Draws a textured 1x1 SPRITE (TME, FST, nearest filter) through ps2::gs::write
//               (PRIM, RGBAQ, UV, two XYZ2) and reads the frame pixel (PSMCT32, no blend, no fog,
//               alpha test off, Z mask on). The expected colour is that pixel.
//               The texture is 64 x 64 texels at TBP 0 (TBW 1). Before each draw:
//                 - the texture memory (32 KiB) gets random bytes. In 30 percent of the cases
//                   the texel itself gets an edge value through write_pixel (zero, all ones,
//                   alpha 0x80 and 0xFF, 16-bit values with bit 15 and RGB zero).
//                 - the CLUT comes from one of three sources (as the CPU GS): 70 percent a
//                   real load (TEX0 CLD = 1) of random memory with a random CPSM (CT32, CT24,
//                   CT16, CT16S), CSM1 or CSM2, 15 percent a CLUT buffer that the tool fills
//                   with random words, 15 percent no new load (CLD = 0, CPSM can differ from
//                   the CPSM of the load). In 30 percent of the cases the slot of the texel
//                   gets an edge value.
//                 - TEXA, the vertex colour and the TEX0 fields (TCC, TFX, CPSM, CSA) are random
//                   with edge values (0, 1, 0x7F, 0x80, 0x81, 0xFF).
//               The tool does not call the function fetch of raster.cpp (it is not public).
//               It finds the memory word of the texel with a probe: it writes the inverted texel with
//               write_pixel and sees which bytes of the memory change. The CLUT slot comes from
//               the index that read_pixel gives (T8: index, T4: CSA mod 16 x 16 + index, as raster.cpp).
//               A directed part runs first: each PSM, each TFX, TCC 0 and 1, TEXA edge cases
//               (AEM 1 with RGB 0), vertex colour 0x80 and 0xFF, texel alpha 0x80 and 0xFF.
//               The tool stops with exit code 1 if the frame pixel stays at its old value or if the
//               probe finds no texel.
//               Text format of OUT, one line for each vector, then the first lines are comments (#):
//                 psm tcc tfx cpsm csa ta0 aem ta1 r g b a lo nib slot    (decimal)
//                 word clut exp                                           (8 hex digits each)
//                 psm: PSM of TEX0 (decimal). cpsm: TEX0 CPSM. csa: TEX0 CSA (5 bits).
//                 r g b a: vertex colour. lo: bits 1..0 of the byte address of the texel
//                 (the nibble in a 4-bit format: nib). slot: the CLUT slot that the CPU GS
//                 reads, or -1 if the format has no CLUT. word: the 32-bit memory word of the
//                 texel. clut: the CLUT entry of the slot (0 if slot is -1). exp: frame pixel
//                 A B G R as one word (alpha in bits 31..24).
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

constexpr u32 kFbBp = 511 * 32;       // frame buffer: last page of the memory (block address)
constexpr u32 kTexBytes = 32 * 1024;  // random bytes of the texture area at TBP 0
constexpr u32 kClutBp = 2048;         // CLUT area: byte 512 KiB
constexpr u32 kClutBytes = 48 * 1024;

const u32 kPsms[] = {0x00, 0x01, 0x02, 0x0A, 0x13, 0x1B, 0x14, 0x24, 0x2C, 0x30, 0x31, 0x32, 0x3A, 0x05, 0x15, 0x3B};
const u32 kClutFormats[] = {0, 1, 2, 0xA};

struct Case {
    u32 psm = 0, tcc = 0, tfx = 0, cpsm = 0, csa = 0, ta0 = 0, aem = 0, ta1 = 0;
    u32 r = 0, g = 0, b = 0, a = 0;
    u32 x = 0, y = 0;
    int clut_src = 0;          // 0 load (CLD 1), 1 buffer random, 2 keep
    u32 csm = 0, cbw = 1, cou = 0, cov = 0, ccpsm = 0;  // load parameters
    bool force_texel = false;
    u32 texel = 0;
    bool force_clut = false;
    u32 clut_edge = 0;
};

struct Gen {
    std::mt19937 rng;
    std::FILE *out = nullptr;
    u64 xs = 0x9E3779B97F4A7C15ull;
    u64 count = 0, bad = 0;
    u64 per_psm[64] = {}, per_tfx[4] = {}, per_tcc[2] = {}, per_cpsm[16] = {}, per_src[3] = {};
    u64 aem_zero = 0, v80 = 0, vff = 0, ta80 = 0, taff = 0, clamp_hi = 0, clut_used = 0, texel_forced = 0, clut_forced = 0;

    u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(rng); }
    bool chance(u32 percent) { return rnd(0, 99) < percent; }
    u32 edge8() {
        static const u32 e[] = {0, 1, 0x7F, 0x80, 0x81, 0xFE, 0xFF};
        return chance(45) ? e[rnd(0, 6)] : rnd(0, 255);
    }
    u64 next() {
        xs ^= xs >> 12;
        xs ^= xs << 25;
        xs ^= xs >> 27;
        return xs * 0x2545F4914F6CDD1Dull;
    }
    void fill(u32 byte_addr, u32 bytes) {
        u8 *m = ps2::gs::memory() + byte_addr;
        for (u32 i = 0; i < bytes; i += 8) {
            const u64 v = next();
            std::memcpy(m + i, &v, 8);
        }
    }

    // The memory word and the position of the texel. Returns false if the probe finds no change.
    bool probe(u32 psm, u32 x, u32 y, u32 &word, u32 &lo, u32 &nib) {
        u8 *mem = ps2::gs::memory();
        static std::vector<u8> snap;
        snap.assign(mem, mem + kTexBytes);
        const u32 before = ps2::gs::read_pixel(psm, 0, 1, x, y);
        ps2::gs::write_pixel(psm, 0, 1, x, y, ~before);
        int first = -1;
        u32 diffmask = 0;
        for (u32 i = 0; i < kTexBytes; ++i) {
            if (mem[i] != snap[i]) {
                if (first < 0) first = static_cast<int>(i);
                if (static_cast<u32>(first) == i) diffmask = static_cast<u32>(mem[i] ^ snap[i]);
            }
        }
        std::memcpy(mem, snap.data(), kTexBytes);
        if (first < 0) return false;
        lo = static_cast<u32>(first) & 3u;
        std::memcpy(&word, mem + (first & ~3), 4);
        nib = 0;
        if (psm == 0x14) nib = (diffmask & 0xF0u) ? 1u : 0u;
        if (psm == 0x2C) nib = 1;
        return true;
    }

    void run(const Case &c) {
        using ps2::gs::write;
        // 1. texture memory
        fill(0, kTexBytes);
        if (c.force_texel) {
            ps2::gs::write_pixel(c.psm, 0, 1, c.x, c.y, c.texel);
            ++texel_forced;
        }
        // 2. CLUT
        u64 tex0 = static_cast<u64>(c.psm) << 20 | 1ull << 14 | 6ull << 26 | 6ull << 30 | static_cast<u64>(c.tcc) << 34 | static_cast<u64>(c.tfx) << 35 |
                   static_cast<u64>(c.cpsm) << 51 | static_cast<u64>(c.csa) << 56;
        if (c.clut_src == 0) {
            fill(kClutBp * 256, kClutBytes);
            write(0x1C, static_cast<u64>(c.cbw) | static_cast<u64>(c.cou) << 6 | static_cast<u64>(c.cov) << 12);
            tex0 = (tex0 & ~(0xFull << 51)) | static_cast<u64>(c.ccpsm) << 51 | static_cast<u64>(kClutBp) << 37 | static_cast<u64>(c.csm) << 55 | 1ull << 61;
        } else if (c.clut_src == 1) {
            for (u32 i = 0; i < 512; ++i) ps2::gs::g_state.clut[i] = static_cast<u32>(next());
        }
        write(0x1A, 1);                                            // PRMODECONT: the attributes come from PRIM
        write(0x4C, 511u | 1ull << 16);                            // FRAME_1: FBP 511, FBW 1, PSMCT32
        write(0x40, 63ull << 16 | 31ull << 48);                    // SCISSOR_1
        write(0x18, 0);                                            // XYOFFSET_1
        write(0x47, 0);                                            // TEST_1: no test
        write(0x4E, 1ull << 32);                                   // ZBUF_1: Z mask on
        write(0x42, 0);                                            // ALPHA_1
        write(0x4A, 0);                                            // FBA_1
        write(0x22, 0);                                            // SCANMSK
        write(0x45, 0);                                            // DTHE
        write(0x3D, 0);                                            // COLCLAMP: wrap (no effect without blend)
        write(0x14, 0);                                            // TEX1_1: nearest
        write(0x08, 0);                                            // CLAMP_1: REPEAT
        write(0x3B, static_cast<u64>(c.ta0) | static_cast<u64>(c.aem) << 15 | static_cast<u64>(c.ta1) << 32);  // TEXA
        write(0x06, tex0);                                         // TEX0_1 (a load happens here with CLD 1)
        // 3. position of the texel, its CLUT slot
        u32 word = 0, lo = 0, nib = 0;
        if (!probe(c.psm, c.x, c.y, word, lo, nib)) {
            std::fprintf(stderr, "probe: no change, psm %02X x %u y %u\n", c.psm, c.x, c.y);
            ++bad;
            return;
        }
        int slot = -1;
        const u32 raw = ps2::gs::read_pixel(c.psm, 0, 1, c.x, c.y);
        if (c.psm == 0x13 || c.psm == 0x1B) slot = static_cast<int>(raw & 255u);
        else if (c.psm == 0x14 || c.psm == 0x24 || c.psm == 0x2C) slot = static_cast<int>(((c.csa & 15u) * 16u + (raw & 15u)) & 511u);
        if (slot >= 0 && c.force_clut) {
            ps2::gs::g_state.clut[slot] = c.clut_edge;
            ++clut_forced;
        }
        const u32 clut = slot >= 0 ? ps2::gs::g_state.clut[slot] : 0;
        // 4. the draw. The CPSM and CSA of the case are in TEX0 as written (a load used the CPSM of the load).
        if (c.clut_src == 0) {
            // The CPU GS keeps the TEX0 that was written, with the CPSM of the load. The draw must use the
            // CPSM of the case, thus write TEX0 again with CLD 0.
            write(0x06, (tex0 & ~(0xFull << 51) & ~(0x7ull << 61)) | static_cast<u64>(c.cpsm) << 51);
        }
        const u32 poison = static_cast<u32>(next());
        ps2::gs::write_pixel(0, kFbBp, 1, 0, 0, poison);
        const u64 rgbaq = static_cast<u64>(c.r) | static_cast<u64>(c.g) << 8 | static_cast<u64>(c.b) << 16 | static_cast<u64>(c.a) << 24 | 0x3F800000ull << 32;
        const u64 uv = (static_cast<u64>(c.x) * 16 + rnd(0, 15)) | (static_cast<u64>(c.y) * 16 + rnd(0, 15)) << 16;
        write(0x00, 6 | 1u << 4 | 1u << 8);                        // PRIM: sprite, TME, FST
        write(0x01, rgbaq);
        write(0x03, uv);
        write(0x05, 0);                                            // XYZ2 vertex 0: (0, 0)
        write(0x01, rgbaq);
        write(0x03, uv);
        write(0x05, 16ull | 16ull << 16);                          // XYZ2 vertex 1: (1, 1), draw
        const u32 got = ps2::gs::read_pixel(0, kFbBp, 1, 0, 0);
        if (got == poison) {
            std::fprintf(stderr, "no draw: psm %02X\n", c.psm);
            ++bad;
            return;
        }
        std::fprintf(out, "%u %u %u %u %u %u %u %u %u %u %u %u %u %u %d %08X %08X %08X\n", c.psm, c.tcc, c.tfx, c.cpsm, c.csa, c.ta0, c.aem, c.ta1, c.r, c.g, c.b, c.a, lo, nib,
                     slot, word, clut, got);
        ++count;
        ++per_psm[c.psm & 63];
        ++per_tfx[c.tfx];
        ++per_tcc[c.tcc];
        ++per_cpsm[c.cpsm];
        ++per_src[c.clut_src];
        if (slot >= 0) ++clut_used;
        if (c.aem && (c.psm == 0x01 || c.psm == 0x31) && (word & 0xFFFFFF) == 0) ++aem_zero;
        if (c.aem && (c.psm == 0x02 || c.psm == 0x0A || c.psm == 0x32 || c.psm == 0x3A) && ((lo & 2 ? word >> 16 : word) & 0x7FFF) == 0) ++aem_zero;
        if (c.r == 0x80 || c.g == 0x80 || c.b == 0x80) ++v80;
        if (c.r == 0xFF || c.g == 0xFF || c.b == 0xFF) ++vff;
        if (c.a == 0x80) ++ta80;
        if (c.a == 0xFF) ++taff;
        if (got >> 24 == 0xFF || (got & 0xFF) == 0xFF || ((got >> 8) & 0xFF) == 0xFF || ((got >> 16) & 0xFF) == 0xFF) ++clamp_hi;
    }

    u32 edge_texel(u32 psm) {
        const u32 alpha_edge[] = {0, 1, 0x7F, 0x80, 0x81, 0xFF};
        switch (psm) {
        case 0x01: case 0x31: return chance(50) ? 0 : static_cast<u32>(rng()) & 0xFFFFFF;
        case 0x02: case 0x0A: case 0x32: case 0x3A: {
            static const u32 e[] = {0, 0x8000, 0x7FFF, 0xFFFF, 0x0001, 0x8001, 0x001F, 0x03E0, 0x7C00};
            return e[rnd(0, 8)];
        }
        case 0x13: case 0x1B: case 0x14: case 0x24: case 0x2C: return chance(50) ? 0 : rnd(0, 255);
        default: {
            const u32 a = alpha_edge[rnd(0, 5)] << 24;
            static const u32 rgb[] = {0, 0xFFFFFF, 0x808080, 0x7F7F7F, 0x010101};
            return a | (chance(50) ? rgb[rnd(0, 4)] : static_cast<u32>(rng()) & 0xFFFFFF);
        }
        }
    }

    u32 edge_clut(u32 ccpsm) {
        if (ccpsm == 0 || ccpsm == 1) {
            static const u32 e[] = {0, 0x80000000u, 0x7F000000u, 0xFF000000u, 0xFFFFFFFFu, 0x80808080u, 0x00FFFFFFu, 0x01010101u};
            return e[rnd(0, 7)];
        }
        static const u32 e16[] = {0, 0x8000, 0x7FFF, 0xFFFF, 0x0001, 0x8001};
        return e16[rnd(0, 5)];
    }

    Case random_case() {
        Case c;
        c.psm = kPsms[rnd(0, sizeof kPsms / sizeof *kPsms - 1)];
        c.tcc = rnd(0, 1);
        c.tfx = rnd(0, 3);
        c.cpsm = chance(70) ? kClutFormats[rnd(0, 3)] : rnd(0, 15);
        c.csa = rnd(0, 31);
        c.ta0 = edge8();
        c.aem = rnd(0, 1);
        c.ta1 = edge8();
        c.r = edge8();
        c.g = edge8();
        c.b = edge8();
        c.a = edge8();
        c.x = rnd(0, 63);
        c.y = rnd(0, 63);
        const u32 k = rnd(0, 99);
        c.clut_src = k < 70 ? 0 : k < 85 ? 1 : 2;
        c.csm = rnd(0, 1);
        c.cbw = rnd(1, 4);
        c.cou = rnd(0, 3);
        c.cov = rnd(0, 31);
        c.ccpsm = chance(85) ? kClutFormats[rnd(0, 3)] : rnd(0, 15);
        if (chance(30)) {
            c.force_texel = true;
            c.texel = edge_texel(c.psm);
        }
        if (chance(30)) {
            c.force_clut = true;
            c.clut_edge = edge_clut(c.clut_src == 0 ? c.ccpsm : c.cpsm);
        }
        return c;
    }
};

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: texfn_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 40000;
    const u32 seed = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107;
    ps2::gs::render_reset();   // calls init()
    Gen g;
    g.rng.seed(seed);
    g.xs ^= seed;
    g.out = std::fopen(argv[1], "w");
    if (!g.out) {
        std::fprintf(stderr, "texfn_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    std::fprintf(g.out, "# texfn_vectors seed %u: textured 1x1 sprites of the CPU GS of ps2-native-recomp (nearest, FST, no blend, no fog, no alpha test)\n", seed);
    std::fprintf(g.out, "# psm tcc tfx cpsm csa ta0 aem ta1 r g b a lo nib slot (decimal), word clut exp (hex): see texfn_vectors.cpp\n");

    // Directed part: each PSM, each TFX, TCC 0 and 1, TEXA edges, vertex colour edges, texel alpha edges
    const u32 vcol[] = {0x80, 0xFF, 0x00, 0x7F};
    const u32 alphas[] = {0x80, 0xFF, 0x00, 0x01};
    for (u32 psm : kPsms)
        for (u32 tfx = 0; tfx < 4; ++tfx)
            for (u32 tcc = 0; tcc < 2; ++tcc)
                for (u32 aem = 0; aem < 2; ++aem)
                    for (u32 v : vcol)
                        for (int mode = 0; mode < 3; ++mode) {
                            Case c = g.random_case();
                            c.psm = psm;
                            c.tfx = tfx;
                            c.tcc = tcc;
                            c.aem = aem;
                            c.r = c.g = c.b = v;
                            c.a = alphas[g.rnd(0, 3)];
                            c.force_texel = true;
                            c.force_clut = true;
                            if (mode == 0) {
                                // RGB zero (AEM edge) and TA0, TA1 edges
                                c.texel = (psm == 0x01 || psm == 0x31) ? 0 : (psm == 0x02 || psm == 0x0A || psm == 0x32 || psm == 0x3A) ? (g.chance(50) ? 0u : 0x8000u) : (g.edge_texel(psm) & 0xFF000000u);
                                c.clut_edge = g.chance(50) ? 0 : 0x8000;
                                c.ta0 = alphas[g.rnd(0, 3)];
                                c.ta1 = alphas[g.rnd(0, 3)];
                            } else if (mode == 1) {
                                // texel alpha 0x80 and 0xFF
                                const u32 ta = g.chance(50) ? 0x80u : 0xFFu;
                                c.texel = (psm == 0x00 || psm == 0x30) ? (ta << 24 | static_cast<u32>(g.rng()) & 0xFFFFFF) : g.edge_texel(psm);
                                c.clut_edge = ta << 24 | (static_cast<u32>(g.rng()) & 0xFFFFFF);
                                c.ta0 = ta;
                                c.ta1 = 0xFF - ta + 0x80;
                            } else {
                                c.texel = g.edge_texel(psm);
                                c.clut_edge = g.edge_clut(c.cpsm);
                            }
                            g.run(c);
                        }
    const u64 directed = g.count;
    while (g.count < count) g.run(g.random_case());
    // Directed gap cases after the random cases (the old part of the file does not change): a 16-bit colour with AEM 1
    // and only bit 14 set (0x4000, 0x4001 with RGB bits, 0x7FFF without bit 15). The alpha must be TA0, not 0.
    // It covers a 16-bit texel (PSMCT16, PSMCT16S, PSMZ16, PSMZ16S) and a 16-bit CLUT entry (CT16, CT16S) of a T8 texel.
    // Each case has TCC 1 and TFX 0 to 3 (modulate and decal show the texel alpha), TA0 not 0, bit 15 clear.
    const u32 bit14[] = {0x4000, 0x7FFF, 0x4001, 0x4000};
    const u32 ta0s[] = {0x80, 0xFF, 0x01, 0x55};
    for (u32 psm : {0x02u, 0x0Au, 0x32u, 0x3Au})
        for (u32 tfx = 0; tfx < 4; ++tfx)
            for (u32 k = 0; k < 4; ++k) {
                Case c = g.random_case();
                c.psm = psm; c.tfx = tfx; c.tcc = 1; c.aem = 1;
                c.ta0 = ta0s[k]; c.ta1 = 0x20 + k;
                c.r = c.g = c.b = 0x80; c.a = 0x80;
                c.force_texel = true; c.texel = bit14[k];
                c.force_clut = false;
                g.run(c);
            }
    for (u32 psm : {0x13u, 0x1Bu, 0x14u, 0x24u, 0x2Cu})
        for (u32 cpsm : {2u, 0xAu})
            for (u32 tfx = 0; tfx < 4; ++tfx)
                for (u32 k = 0; k < 4; ++k) {
                    Case c = g.random_case();
                    c.psm = psm; c.tfx = tfx; c.tcc = 1; c.aem = 1; c.cpsm = cpsm; c.ccpsm = cpsm; c.clut_src = (k & 1) ? 0 : 1;
                    c.ta0 = ta0s[k]; c.ta1 = 0x20 + k;
                    c.r = c.g = c.b = 0x80; c.a = 0x80;
                    c.force_texel = true; c.texel = (psm == 0x13 || psm == 0x1B) ? (0x10 + k) : (k & 7);
                    c.force_clut = true; c.clut_edge = bit14[k];
                    g.run(c);
                }
    std::fclose(g.out);
    std::printf("texfn_vectors: %llu vectors (%llu directed), %llu failures of the tool\n", static_cast<unsigned long long>(g.count), static_cast<unsigned long long>(directed),
                static_cast<unsigned long long>(g.bad));
    std::printf("  psm:");
    for (u32 p = 0; p < 64; ++p)
        if (g.per_psm[p]) std::printf(" %02X=%llu", p, static_cast<unsigned long long>(g.per_psm[p]));
    std::printf("\n  tfx: %llu %llu %llu %llu, tcc: %llu %llu, clut source (load, buffer, keep): %llu %llu %llu\n", (unsigned long long)g.per_tfx[0], (unsigned long long)g.per_tfx[1],
                (unsigned long long)g.per_tfx[2], (unsigned long long)g.per_tfx[3], (unsigned long long)g.per_tcc[0], (unsigned long long)g.per_tcc[1],
                (unsigned long long)g.per_src[0], (unsigned long long)g.per_src[1], (unsigned long long)g.per_src[2]);
    std::printf("  cpsm:");
    for (u32 p = 0; p < 16; ++p) std::printf(" %X=%llu", p, static_cast<unsigned long long>(g.per_cpsm[p]));
    std::printf("\n  clut lookups %llu (forced edge %llu), forced texels %llu, AEM with RGB 0: %llu, vertex colour 0x80: %llu, 0xFF: %llu, vertex alpha 0x80: %llu, 0xFF: %llu, a result channel 255: %llu\n",
                (unsigned long long)g.clut_used, (unsigned long long)g.clut_forced, (unsigned long long)g.texel_forced, (unsigned long long)g.aem_zero, (unsigned long long)g.v80,
                (unsigned long long)g.vff, (unsigned long long)g.ta80, (unsigned long long)g.taff, (unsigned long long)g.clamp_hi);
    return g.bad ? 1 : 0;
}
