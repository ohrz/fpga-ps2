// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_clut.vhd from the CPU GS of ps2-native-recomp
//  File       : clut_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: clut_vectors OUT [LOADS] [SEED]
//               Sends random writes of TEX0, TEX2 and TEXCLUT through ps2::gs::write.
//               The memory of the GS has a pseudo random content (hash of the word
//               address and of a seed). A new seed starts each scenario of some writes.
//               Text format of OUT (hexadecimal values have all their digits):
//                 M seed                 new memory image (seed: 8 hex digits)
//                 C value                TEXCLUT write (16 hex digits)
//                 T reg value dec n      write of TEX0 (reg 6, 7) or TEX2 (reg 22, 23).
//                                        dec: 1 = the CPU GS loaded the CLUT, 0 = no load.
//                                        n: number of S lines that follow.
//                 S slot value           CLUT slot (decimal) and its new value (8 hex digits)
//               The expected values are g_state.clut of the CPU GS. The CPU GS does not show
//               the load decision. Thus the generator writes random values into all 512 slots
//               before each TEX write. A slot that has a new value after the write is a slot
//               that the load wrote. No changed slot means no load. The generator then
//               restores the CLUT without these random values.
//               A second model (the rules of PLAN M5 and of gs_clut.vhd, with read_pixel of
//               the CPU GS) must give the same decision, the same slots and the same values.
//               Exit code 1 if the model and the CPU GS do not agree.
//               The memory pattern: word w(wa, seed) = hash32, see hash32() below. gs_clut_tb.vhd
//               has the same function.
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
#include <map>
#include <random>
#include <vector>

namespace {

using u8 = std::uint8_t;
using u32 = std::uint32_t;
using u64 = std::uint64_t;

constexpr u32 kPsmT8 = 0x13, kPsmT8H = 0x1B, kPsmT4 = 0x14, kPsmT4HL = 0x24, kPsmT4HH = 0x2C;

// Memory word of the 4 MiB image: the same function is in gs_clut_tb.vhd (function mem_word)
u32 hash32(u32 wa, u32 seed) {
    u32 h = wa * 0x9E3779B1u + seed * 0x85EBCA77u;
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    h ^= h >> 13;
    h *= 0x297A2D39u;
    h ^= h >> 16;
    return h;
}

void fill_memory(u32 seed) {
    u8 *mem = ps2::gs::memory();
    for (u32 wa = 0; wa < ps2::gs::kMemorySize / 4; ++wa) {
        const u32 w = hash32(wa, seed);
        mem[wa * 4 + 0] = static_cast<u8>(w);
        mem[wa * 4 + 1] = static_cast<u8>(w >> 8);
        mem[wa * 4 + 2] = static_cast<u8>(w >> 16);
        mem[wa * 4 + 3] = static_cast<u8>(w >> 24);
    }
}

// ---- model of the CLUT load rules (PLAN M5, step 1) ----
struct Model {
    u32 cbp0 = ~0u, cbp1 = ~0u;  // as the static variables of load_clut: no CBP of 14 bits is equal to ~0
};

struct Result {
    bool load = false;
    std::map<u32, u32> slots;  // slot -> value
};

// tex: the 64-bit value, texclut: the TEXCLUT register at the time of the write
Result model_load(Model &m, u64 tex, u64 texclut) {
    Result r;
    const u32 cld = static_cast<u32>(tex >> 61) & 7u;
    const u32 cbp = static_cast<u32>(tex >> 37) & 0x3FFFu;
    switch (cld) {
    case 1: r.load = true; break;
    case 2: r.load = true; m.cbp0 = cbp; break;
    case 3: r.load = true; m.cbp1 = cbp; break;
    case 4: r.load = m.cbp0 != cbp; m.cbp0 = cbp; break;
    case 5: r.load = m.cbp1 != cbp; m.cbp1 = cbp; break;
    default: break;  // 0, 6, 7
    }
    if (!r.load) return r;
    const u32 psm = static_cast<u32>(tex >> 20) & 0x3Fu;
    const u32 cpsm = static_cast<u32>(tex >> 51) & 0xFu;
    const bool csm = (tex >> 55) & 1u;
    const u32 csa = static_cast<u32>(tex >> 56) & 0x1Fu;
    const bool eight = psm == kPsmT8 || psm == kPsmT8H;
    const u32 n = eight ? 256 : 16;
    const u32 cbw = static_cast<u32>(texclut) & 0x3Fu, cou = static_cast<u32>(texclut >> 6) & 0x3Fu, cov = static_cast<u32>(texclut >> 12) & 0x3FFu;
    for (u32 i = 0; i < n; ++i) {
        u32 x, y, bw, slot;
        if (csm) {
            x = cou * 16 + i;
            y = cov;
            bw = cbw;
            slot = (csa * 16 + i) & 511u;
        } else {
            bw = 1;
            if (eight) {
                const u32 j = (i & ~0x18u) | ((i & 0x08u) << 1) | ((i & 0x10u) >> 1);
                x = j & 15u;
                y = j >> 4;
                slot = i;
            } else {
                x = i & 7u;
                y = i >> 3;
                slot = ((csa & 15u) * 16 + i) & 255u;
            }
        }
        r.slots[slot] = ps2::gs::read_pixel(cpsm, cbp, bw, x, y);
    }
    return r;
}

u64 rng64(std::mt19937_64 &rng) { return rng(); }

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: clut_vectors OUT [LOADS] [SEED]\n");
        return 2;
    }
    const u32 loads = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 4000;
    const u32 seed0 = argc > 3 ? static_cast<u32>(std::strtoul(argv[3], nullptr, 10)) : 20261107u;
    setenv("PS2_GS", "cpu", 1);  // no GPU renderer (a build without PS2_GPU ignores this)
    ps2::gs::init();
    ps2::gs::render_reset();
    std::FILE *out = std::fopen(argv[1], "w");
    if (!out) {
        std::fprintf(stderr, "clut_vectors: cannot write %s\n", argv[1]);
        return 1;
    }

    std::mt19937_64 rng(seed0);
    Model model;
    u64 texclut = 0;
    u32 clut[512];
    std::memcpy(clut, ps2::gs::g_state.clut, sizeof clut);

    // statistics
    u32 n_writes = 0, n_load = 0, n_skip = 0, n_clut = 0, n_scen = 0, bad = 0;
    u32 by_cld[8] = {}, by_cld_load[8] = {}, by_cpsm[16] = {}, by_psm_class[2] = {}, by_csm[2] = {}, by_reg[4] = {};

    const u32 edge_cbp[] = {0, 1, 0x3FFF, 0x3FFE, 0x2000, 0x1FFF};
    const u32 psm_pool[] = {kPsmT8, kPsmT8, kPsmT8H, kPsmT4, kPsmT4, kPsmT4HL, kPsmT4HH, 0x00, 0x02, 0x0A, 0x30, 0x01};
    const u32 cpsm_pool[] = {0, 0, 2, 2, 0xA, 0xA, 1, 3, 9, 0xF};

    // One write of TEX0 or TEX2: the CPU GS, the model, the vector lines and the statistics
    const auto tex_write = [&](u32 reg_pick, u32 reg, u64 value) {
        const u32 cld = static_cast<u32>(value >> 61) & 7u, cpsm = static_cast<u32>(value >> 51) & 15u, csm = static_cast<u32>(value >> 55) & 1u;
        const u32 psm = static_cast<u32>(value >> 20) & 0x3Fu;
        // the CPU GS writes slots; random values show which ones (see the description)
        u32 poison[512];
        std::memcpy(clut, ps2::gs::g_state.clut, sizeof clut);
        for (u32 &p : poison) p = static_cast<u32>(rng64(rng));
        std::memcpy(ps2::gs::g_state.clut, poison, sizeof poison);
        const Result want = model_load(model, value, texclut);
        ps2::gs::write(reg, value);
        std::map<u32, u32> changed;
        for (u32 i = 0; i < 512; ++i)
            if (ps2::gs::g_state.clut[i] != poison[i]) changed[i] = ps2::gs::g_state.clut[i];
        std::memcpy(ps2::gs::g_state.clut, clut, sizeof clut);
        for (const auto &kv : changed) ps2::gs::g_state.clut[kv.first] = kv.second;
        std::memcpy(clut, ps2::gs::g_state.clut, sizeof clut);

        const bool loaded = !changed.empty();
        if (loaded != want.load || changed != want.slots) {
            if (++bad <= 10)
                std::fprintf(stderr, "MISMATCH reg %02X value %016llX texclut %016llX: CPU GS load %d (%zu slots), model load %d (%zu slots)\n", reg,
                             static_cast<unsigned long long>(value), static_cast<unsigned long long>(texclut), loaded, changed.size(), want.load, want.slots.size());
        }
        std::fprintf(out, "T %u %016llX %d %zu\n", reg, static_cast<unsigned long long>(value), loaded ? 1 : 0, changed.size());
        for (const auto &kv : changed) std::fprintf(out, "S %u %08X\n", kv.first, kv.second);

        ++n_writes;
        ++by_cld[cld];
        ++by_reg[reg_pick];
        if (loaded) {
            ++n_load;
            ++by_cld_load[cld];
            ++by_cpsm[cpsm];
            ++by_psm_class[(psm == kPsmT8 || psm == kPsmT8H) ? 1 : 0];
            ++by_csm[csm];
            n_clut += static_cast<u32>(changed.size());
        } else {
            ++n_skip;
        }
    };
    const auto make_tex = [](u64 junk, u32 psm, u32 cbp, u32 cpsm, u32 csm, u32 csa, u32 cld) {
        u64 value = junk;  // random bits in all other fields
        value &= ~((0x3FFFull << 37) | (0xFull << 51) | (1ull << 55) | (0x1Full << 56) | (7ull << 61) | (0x3Full << 20));
        return value | (static_cast<u64>(psm) << 20) | (static_cast<u64>(cbp) << 37) | (static_cast<u64>(cpsm) << 51) | (static_cast<u64>(csm) << 55) |
               (static_cast<u64>(csa) << 56) | (static_cast<u64>(cld) << 61);
    };

    // First scenario (directed): CLD 4 and 5 at the start. CBP0 and CBP1 are invalid, so the first
    // CLD 4 and the first CLD 5 load, also with CBP 0 (a start value of 0 would skip them).
    // Then the same CBP is a skip. A CLD 1 write and a CLD 2 write to the other register do not change that.
    {
        const u32 seed = static_cast<u32>(rng64(rng));
        fill_memory(seed);
        std::fprintf(out, "M %08X\n", seed);
        ++n_scen;
        struct Step { u32 reg_pick, cld, cbp; };
        const Step steps[] = {{0, 4, 0}, {1, 4, 0}, {2, 5, 0}, {3, 5, 0}, {0, 5, 0x3FFF}, {0, 4, 0x3FFF}, {1, 5, 0x3FFF}, {1, 3, 0x3FFF},
                              {2, 5, 0x3FFF}, {2, 2, 5}, {3, 4, 5}, {3, 4, 6}, {0, 4, 5}, {0, 4, 5}};
        for (const Step &st : steps) {
            const u32 reg = st.reg_pick == 0 ? 6u : st.reg_pick == 1 ? 7u : st.reg_pick == 2 ? 0x16u : 0x17u;
            tex_write(st.reg_pick, reg, make_tex(rng64(rng), kPsmT4, st.cbp, 0, 0, 0, st.cld));
        }
    }

    while (n_writes < loads) {
        const u32 seed = static_cast<u32>(rng64(rng));
        fill_memory(seed);
        std::fprintf(out, "M %08X\n", seed);
        ++n_scen;
        // a small pool of CBP values: CLD 4 and 5 then meet an equal CBP often
        u32 pool[4];
        for (u32 &p : pool) p = (rng() % 4 == 0) ? edge_cbp[rng() % 6] : static_cast<u32>(rng() % 0x4000);
        const u32 commands = 3 + static_cast<u32>(rng() % 6);
        for (u32 c = 0; c < commands && n_writes < loads; ++c) {
            if (rng() % 100 < 30) {
                // TEXCLUT: random junk above bit 21 (the unit must ignore it)
                u32 cbw = static_cast<u32>(rng() % 64), cou = static_cast<u32>(rng() % 64), cov = static_cast<u32>(rng() % 1024);
                const u32 pick = static_cast<u32>(rng() % 8);
                if (pick == 0) cbw = 0;
                if (pick == 1) cbw = 63;
                if (pick == 2) cou = 63;
                if (pick == 3) cov = 1023;
                texclut = (rng64(rng) & ~0x3FFFFFull) | cbw | (static_cast<u64>(cou) << 6) | (static_cast<u64>(cov) << 12);
                ps2::gs::write(0x1C, texclut);
                std::fprintf(out, "C %016llX\n", static_cast<unsigned long long>(texclut));
                continue;
            }
            // TEX0 or TEX2 write
            const u32 reg_pick = static_cast<u32>(rng() % 4);
            const u32 reg = reg_pick == 0 ? 6u : reg_pick == 1 ? 7u : reg_pick == 2 ? 0x16u : 0x17u;
            u32 cld = static_cast<u32>(rng() % 100);
            cld = cld < 10 ? 0 : cld < 25 ? 1 : cld < 40 ? 2 : cld < 55 ? 3 : cld < 75 ? 4 : cld < 95 ? 5 : 6 + (cld & 1u);
            const u32 cbp = (rng() % 100 < 85) ? pool[rng() % 4] : static_cast<u32>(rng() % 0x4000);
            const u32 psm = (rng() % 8 == 0) ? static_cast<u32>(rng() % 64) : psm_pool[rng() % (sizeof psm_pool / sizeof *psm_pool)];
            const u32 cpsm = (rng() % 6 == 0) ? static_cast<u32>(rng() % 16) : cpsm_pool[rng() % (sizeof cpsm_pool / sizeof *cpsm_pool)];
            const u32 csm = static_cast<u32>(rng() % 2);
            const u32 csa = static_cast<u32>(rng() % 32);
            const u64 value = make_tex(rng64(rng), psm, cbp, cpsm, csm, csa, cld);
            tex_write(reg_pick, reg, value);
        }
    }
    std::fclose(out);
    std::printf("clut_vectors: %u scenarios, %u TEX writes (%u loads, %u skipped), %u slot writes, %u mismatches between the model and the CPU GS\n", n_scen, n_writes, n_load,
                n_skip, n_clut, bad);
    std::printf("  by CLD (writes/loads):");
    for (u32 i = 0; i < 8; ++i) std::printf(" %u:%u/%u", i, by_cld[i], by_cld_load[i]);
    std::printf("\n  loads: CSM1 %u, CSM2 %u, 256 entries %u, 16 entries %u\n  loads by CPSM:", by_csm[0], by_csm[1], by_psm_class[1], by_psm_class[0]);
    for (u32 i = 0; i < 16; ++i)
        if (by_cpsm[i]) std::printf(" %X:%u", i, by_cpsm[i]);
    std::printf("\n  writes by register: TEX0_1 %u, TEX0_2 %u, TEX2_1 %u, TEX2_2 %u\n", by_reg[0], by_reg[1], by_reg[2], by_reg[3]);
    return bad ? 1 : 0;
}
