// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_addr.vhd from the CPU GS of ps2-native-recomp
//  File       : gs_addr_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: gs_addr_vectors OUT [COUNT]
//               Writes one line for each vector: psm bp bw x y addr nibble (decimal).
//               The expected address comes from the swizzle tables of the runtime
//               (gs::swizzle_tables) and the page rule of gs.cpp. A second check reads each
//               pixel with gs::read_pixel from a memory with a known pattern. Thus the vectors
//               agree with the CPU GS. Exit code 1 if the two do not agree.
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>

namespace ps2::gs {
void swizzle_tables(std::vector<std::uint32_t> &out);  // gs.cpp, not in gs.hpp
}

namespace {

using u32 = std::uint32_t;

struct Format {
    u32 psm;
    u32 table;      // index into the table list of swizzle_tables
    u32 pw, ph;     // page size in pixels
    u32 tw;         // table width (the table height is ph)
    int bits;       // pixel size; 4: table entry is a nibble index
    bool byte3;     // PSMT8H, PSMT4HL, PSMT4HH: byte 3 of the 32-bit word
    bool high;      // PSMT4HH: bits 7..4
};

// The order of the tables in swizzle_tables: off32, offz32, off16, off16s, offz16, offz16s, off8, off4
const u32 kTableSize[8] = {32 * 64, 32 * 64, 64 * 64, 64 * 64, 64 * 64, 64 * 64, 64 * 128, 128 * 128};

const Format kFormats[] = {
    {0x00, 0, 64, 32, 64, 32, false, false},   {0x01, 0, 64, 32, 64, 32, false, false},   {0x30, 1, 64, 32, 64, 32, false, false},
    {0x31, 1, 64, 32, 64, 32, false, false},   {0x02, 2, 64, 64, 64, 16, false, false},   {0x0A, 3, 64, 64, 64, 16, false, false},
    {0x32, 4, 64, 64, 64, 16, false, false},   {0x3A, 5, 64, 64, 64, 16, false, false},   {0x13, 6, 128, 64, 128, 8, false, false},
    {0x14, 7, 128, 128, 128, 4, false, false}, {0x1B, 0, 64, 32, 64, 8, true, false},     {0x24, 0, 64, 32, 64, 4, true, false},
    {0x2C, 0, 64, 32, 64, 4, true, true},
};

// The byte pattern of the memory for the read check: three different seeds
std::uint8_t pattern(u32 a, u32 seed) {
    u32 h = a * 0x9E3779B1u + seed * 0x85EBCA77u;
    h ^= h >> 15;
    h *= 0x2C1B3C6Du;
    h ^= h >> 13;
    return static_cast<std::uint8_t>(h);
}

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: gs_addr_vectors OUT [COUNT]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 20000;
    ps2::gs::init();
    std::vector<u32> all;
    ps2::gs::swizzle_tables(all);
    std::vector<const u32 *> tables;
    u32 at = 0;
    for (u32 size : kTableSize) {
        tables.push_back(all.data() + at);
        at += size;
    }
    if (at != all.size()) {
        std::fprintf(stderr, "gs_addr_vectors: swizzle_tables has %zu entries, expected %u\n", all.size(), at);
        return 1;
    }

    // vectors: edge values first (page, block and column borders, BW 0 and 1), then random values
    struct Vec { u32 psm, bp, bw, x, y; };
    std::vector<Vec> vecs;
    std::mt19937 rng(20261107);
    const u32 edges[] = {0, 1, 7, 8, 15, 16, 31, 32, 63, 64, 127, 128, 255, 256, 1023, 2047};
    for (const Format &f : kFormats)
        for (u32 bw : {0u, 1u, 2u, 10u, 63u})
            for (u32 x : edges)
                for (u32 y : edges) vecs.push_back({f.psm, bw == 63 ? 0x3FFFu : 0x0123u, bw, x, y});
    std::uniform_int_distribution<u32> pick(0, sizeof kFormats / sizeof *kFormats - 1), bp(0, 0x3FFF), bwd(0, 63), xy(0, 2047);
    for (u32 i = 0; i < count; ++i) vecs.push_back({kFormats[pick(rng)].psm, bp(rng), bwd(rng), xy(rng), xy(rng)});

    std::FILE *out = std::fopen(argv[1], "w");
    if (!out) {
        std::fprintf(stderr, "gs_addr_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    std::uint8_t *mem = ps2::gs::memory();
    u32 failed = 0;
    for (u32 seed = 0; seed < 3; ++seed) {
        for (u32 a = 0; a < ps2::gs::kMemorySize; ++a) mem[a] = pattern(a, seed);
        for (const Vec &v : vecs) {
            const Format *f = nullptr;
            for (const Format &g : kFormats)
                if (g.psm == v.psm) f = &g;
            // page rule of gs.cpp (page_address)
            const u32 per_row = std::max<u32>(1, v.bw * 64 / f->pw);
            const u32 page = (v.x / f->pw) + (v.y / f->ph) * per_row;
            const u32 entry = tables[f->table][(v.y % f->ph) * f->tw + (v.x % f->tw)];
            u32 addr, nibble = 0;
            if (f->table == 7) {  // off4 holds nibble indexes
                addr = entry / 2;
                nibble = entry & 1u;
            } else {
                addr = entry;
            }
            addr = (v.bp * 256 + page * 8192 + addr) & (ps2::gs::kMemorySize - 1);
            if (f->byte3) {
                addr |= 3u;
                nibble = f->high ? 1u : 0u;
            }
            // read check: the CPU GS must read the pattern bytes at this address
            const u32 got = ps2::gs::read_pixel(v.psm, v.bp, v.bw, v.x, v.y);
            u32 want = 0;
            const u32 base = addr & ~3u;
            switch (f->bits) {
            case 32: want = mem[base] | mem[base + 1] << 8 | mem[base + 2] << 16 | static_cast<u32>(mem[base + 3]) << 24; break;
            case 16: want = mem[addr] | mem[addr + 1] << 8; break;
            case 8: want = mem[addr]; break;
            case 4: want = nibble ? mem[addr] >> 4 : mem[addr] & 15u; break;
            }
            if (v.psm == 0x01 || v.psm == 0x31) want &= 0xFFFFFFu;
            if (got != want) {
                if (++failed <= 10)
                    std::fprintf(stderr, "MISMATCH psm %02X bp %u bw %u x %u y %u: table address %u, read_pixel %X, pattern %X\n", v.psm, v.bp, v.bw, v.x, v.y, addr, got, want);
                continue;
            }
            if (seed == 0) std::fprintf(out, "%u %u %u %u %u %u %u\n", v.psm, v.bp, v.bw, v.x, v.y, addr, nibble);
        }
    }
    std::fclose(out);
    std::printf("gs_addr_vectors: %zu vectors, %u mismatches between the tables and read_pixel\n", vecs.size(), failed);
    return failed ? 1 : 0;
}
