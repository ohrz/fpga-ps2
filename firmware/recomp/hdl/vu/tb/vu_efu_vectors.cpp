// ----------------------------------------------------------------------------------
//  Title      : Test vectors for vu_efu.vhd with the EFU rules of ps2-native-recomp
//  File       : vu_efu_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-10
// ----------------------------------------------------------------------------------
//  Description: vu_efu_vectors OUT [COUNT] [SEED]
//               Makes COUNT random EFU words (ESADD, ERSADD, ELENG, ERLENG, ESUM, ESQRT,
//               ERSQRT, ERCPR, EEXP) with random and special operands. The expected P value
//               comes from vuops::efu_value (runtime/include/ps2/vu_ops.hpp).
//               The operands: special values, numbers near 1, small and large exponents,
//               all exponents, and random bits. EEXP also gets values in -4 .. 4.
//               Text format (hexadecimal, the 128-bit value has word 3 first):
//                 T index fsf value p
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "ps2/vu_ops.hpp"

#include <cstdio>
#include <cstdlib>
#include <random>

using namespace ps2;

namespace {

std::mt19937_64 rng;

std::uint32_t rnd32() { return static_cast<std::uint32_t>(rng()); }

std::uint32_t value(bool small) {
    static const std::uint32_t special[] = {0x00000000u, 0x80000000u, 0x00000001u, 0x807FFFFFu, 0x00800000u,
                                            0x7F7FFFFFu, 0xFF7FFFFFu, 0x7F800000u, 0x7FFFFFFFu, 0x3F800000u,
                                            0xBF800000u, 0x40000000u, 0x3F000000u, 0x40400000u, 0x41600000u,
                                            0x40490FDBu, 0xDEADBEEFu, 0x4096CBE4u, 0x3FFFFFFFu, 0x40800000u};
    if (small && rng() % 2) {
        const double d = (static_cast<double>(rng() % 2000001) - 1000000.0) / 250000.0;   // -4 .. 4
        return fp::from_double(d);
    }
    switch (rng() % 7) {
    case 0: return special[rng() % (sizeof special / sizeof special[0])];
    case 1: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 6) + 250u) << 23);
    case 2: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 6) + 1u) << 23);
    case 3: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 30) + 112u) << 23);
    case 4: return (rnd32() & 0x80000FFFu) | ((static_cast<std::uint32_t>(rng() % 4) + 125u) << 23);
    default: return rnd32();
    }
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: vu_efu_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const long count = argc > 2 ? std::atol(argv[2]) : 20000;
    rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 0) : 1);
    FILE *f = std::fopen(argv[1], "w");
    if (!f) return 2;
    static const unsigned ops[] = {0x70, 0x71, 0x72, 0x73, 0x76, 0x78, 0x79, 0x7A, 0x7E, 0x73, 0x7A, 0x7E};
    for (long n = 0; n < count; ++n) {
        const unsigned idx = ops[rng() % (sizeof ops / sizeof ops[0])];
        const unsigned fsf = static_cast<unsigned>(rng() % 4);
        Reg128 v{};
        for (int i = 0; i < 4; ++i) v.w[i] = value(idx == 0x7E);
        Vu0Regs r{};
        r.p = 0x12345678u;
        vuops::efu_value(r, idx, v, fsf);
        std::fprintf(f, "T %02X %u %08X%08X%08X%08X %08X\n", idx, fsf, v.w[3], v.w[2], v.w[1], v.w[0], r.p);
    }
    std::fclose(f);
    std::printf("vu_efu_vectors: %ld words\n", count);
    return 0;
}
