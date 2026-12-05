// ----------------------------------------------------------------------------------
//  Title      : Test vectors for vu_fmac.vhd from the VU rules of ps2-native-recomp
//  File       : vu_fmac_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-10
// ----------------------------------------------------------------------------------
//  Description: vu_fmac_vectors OUT [COUNT] [SEED]
//               Makes COUNT operations (ADD, SUB, MUL, MADD, MSUB, MAX, MINI) with random
//               dest masks and operands. Many operands are special values: zeros, denormals,
//               field E = 255, the largest and the smallest normal values, values near the
//               overflow and the underflow, and pairs that cancel.
//               Expected values of the two rule sets of the runtime:
//                 host  = ps2::vuops (vurecomp for VU1): scalar functions add, sub, mul, madd,
//                         msub, max, min. The vector functions vadd, vsub, vmul, vmadd, vmsub,
//                         vmax and vmin must give the same values (else exit code 1).
//                 exact = ps2::fp (vurecomp for VU0, vu_micro.cpp): fp::add, fp::sub, fp::mul,
//                         fp::max, fp::min.
//               MAC flags: the rule of vuops::flags for the lanes of dest.
//               Text format (hexadecimal, lane x first in each 128-bit value is word 0):
//                 V op dest fs ft acc old host_res host_mac exact_res exact_mac
//               A 128-bit value has 32 digits, word 3 (w) first, word 0 (x) last.
//               Header only: the program needs runtime/include, not libps2runtime.a.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "ps2/vu_ops.hpp"

#include <cstdio>
#include <cstdlib>
#include <random>

using namespace ps2;

namespace {

enum Op { kAdd, kSub, kMul, kMadd, kMsub, kMax, kMini, kOps };

std::mt19937_64 rng;

std::uint32_t rnd32() { return static_cast<std::uint32_t>(rng()); }

std::uint32_t operand() {
    static const std::uint32_t special[] = {
        0x00000000u, 0x80000000u, 0x00000001u, 0x807FFFFFu, 0x00400000u, 0x00800000u, 0x80800000u, 0x00800001u,
        0x7F7FFFFFu, 0xFF7FFFFFu, 0x7F800000u, 0xFF800000u, 0x7FFFFFFFu, 0x7FC00000u, 0xFFC00001u, 0x7F800001u,
        0x3F800000u, 0xBF800000u, 0x3F800001u, 0x3F7FFFFFu, 0x40000000u, 0x3F000000u, 0x4B000000u, 0x33800000u};
    switch (rng() % 8) {
    case 0: return special[rng() % (sizeof special / sizeof special[0])];
    case 1: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 6) + 250u) << 23);  // near overflow
    case 2: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 6)) << 23);        // near underflow
    case 3: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 20) + 117u) << 23);  // near 1
    default: return rnd32();
    }
}

std::uint32_t mac_of(const std::uint32_t (&v)[4], unsigned dest) {
    std::uint32_t mac = 0;
    for (int i = 0; i < 4; ++i) {
        if (!(dest & (8u >> i))) continue;
        const std::uint32_t bit = 3u - static_cast<std::uint32_t>(i);
        const std::uint32_t x = v[i];
        if (!(x & 0x7F800000u)) mac |= 1u << bit;
        if (x & 0x80000000u) mac |= 1u << (bit + 4);
        if ((x & 0x7FFFFFFFu) == 0x7FFFFFFFu) mac |= 1u << (bit + 12);
    }
    return mac;
}

void put128(FILE *f, const std::uint32_t (&v)[4]) { std::fprintf(f, " %08X%08X%08X%08X", v[3], v[2], v[1], v[0]); }

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: vu_fmac_vectors OUT [COUNT] [SEED]\n");
        return 2;
    }
    const long count = argc > 2 ? std::atol(argv[2]) : 100000;
    rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 0) : 1);
    FILE *f = std::fopen(argv[1], "w");
    if (!f) return 2;
    long bad = 0;
    for (long n = 0; n < count; ++n) {
        const Op op = static_cast<Op>(rng() % kOps);
        const unsigned dest = static_cast<unsigned>(rng() % 16);
        std::uint32_t fs[4], ft[4], acc[4], old[4], hr[4], xr[4];
        for (int i = 0; i < 4; ++i) {
            fs[i] = operand();
            ft[i] = operand();
            acc[i] = operand();
            old[i] = rnd32();
            if (rng() % 8 == 0) ft[i] = fs[i] ^ 0x80000000u ^ static_cast<std::uint32_t>(rng() % 3);  // cancellation
            if (rng() % 8 == 0) acc[i] = fp::mul(fs[i], ft[i]) ^ static_cast<std::uint32_t>(rng() % 3);
        }
        vuops::v4u vs = vuops::vload_ptr(fs), vt = vuops::vload_ptr(ft), va = vuops::vload_ptr(acc), vr{};
        switch (op) {
        case kAdd: vr = vuops::vadd(vs, vt); break;
        case kSub: vr = vuops::vsub(vs, vt); break;
        case kMul: vr = vuops::vmul(vs, vt); break;
        case kMadd: vr = vuops::vmadd(va, vs, vt); break;
        case kMsub: vr = vuops::vmsub(va, vs, vt); break;
        case kMax: vr = vuops::vmax(vs, vt); break;
        default: vr = vuops::vmin(vs, vt); break;
        }
        for (int i = 0; i < 4; ++i) {
            std::uint32_t h = 0, x = 0;
            switch (op) {
            case kAdd: h = vuops::add(fs[i], ft[i]); x = fp::add(fs[i], ft[i]); break;
            case kSub: h = vuops::sub(fs[i], ft[i]); x = fp::sub(fs[i], ft[i]); break;
            case kMul: h = vuops::mul(fs[i], ft[i]); x = fp::mul(fs[i], ft[i]); break;
            case kMadd: h = vuops::madd(acc[i], fs[i], ft[i]); x = fp::add(acc[i], fp::mul(fs[i], ft[i])); break;
            case kMsub: h = vuops::msub(acc[i], fs[i], ft[i]); x = fp::sub(acc[i], fp::mul(fs[i], ft[i])); break;
            case kMax: h = vuops::max(fs[i], ft[i]); x = fp::max(fs[i], ft[i]); break;
            default: h = vuops::min(fs[i], ft[i]); x = fp::min(fs[i], ft[i]); break;
            }
            if (h != vr[i]) ++bad;
            hr[i] = (dest & (8u >> i)) ? h : old[i];
            xr[i] = (dest & (8u >> i)) ? x : old[i];
        }
        std::fprintf(f, "V %u %X", static_cast<unsigned>(op), dest);
        put128(f, fs); put128(f, ft); put128(f, acc); put128(f, old);
        put128(f, hr); std::fprintf(f, " %04X", mac_of(hr, dest));
        put128(f, xr); std::fprintf(f, " %04X\n", mac_of(xr, dest));
    }
    std::fclose(f);
    std::printf("vu_fmac_vectors: %ld operations, %ld lanes where scalar and vector functions differ\n", count, bad);
    return bad ? 1 : 0;
}
