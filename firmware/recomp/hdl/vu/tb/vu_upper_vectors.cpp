// ----------------------------------------------------------------------------------
//  Title      : Test programs for vu_upper.vhd with the VU rules of ps2-native-recomp
//  File       : vu_upper_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-10
// ----------------------------------------------------------------------------------
//  Description: vu_upper_vectors OUT MODE [COUNT] [SEED]
//               MODE host: the rules of ps2::vuops (vurecomp for VU1). MODE exact: ps2::fp.
//               Makes a random register file and COUNT upper instruction words. The
//               registers are mostly VF0 to VF7, thus many instructions depend on the one
//               before. The program executes the words in order with the table of upper()
//               of runtime/src/vu_micro.cpp and records each result.
//               Words: ADD, SUB, MADD, MSUB, MAX, MINI, MUL with bc, Q, I and vector, the
//               ACC forms, OPMULA, OPMSUB, ABS, ITOF0/4/12/15, FTOI0/4/12/15, and some NOP and
//               CLIP words (no result in vu_upper). ITOF and FTOI use fp::from_fixed and
//               fp::to_fixed in the two modes (the rules of vu_micro.cpp).
//               Text format (hexadecimal, 128-bit values with word 3 first):
//                 R reg value            initial register (1 .. 31, 32 = ACC)
//                 Q i q                  I and Q
//                 X word target value mac flags    result of the word (target 0 .. 32)
//                 N word                 word without a result
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "ps2/vu_ops.hpp"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>

using namespace ps2;

namespace {

std::mt19937_64 rng;
bool exact = false;

std::uint32_t rnd32() { return static_cast<std::uint32_t>(rng()); }

std::uint32_t value() {
    static const std::uint32_t special[] = {0x00000000u, 0x80000000u, 0x00000001u, 0x807FFFFFu, 0x00800000u,
                                            0x7F7FFFFFu, 0xFF7FFFFFu, 0x7F800000u, 0x7FFFFFFFu, 0x3F800000u,
                                            0xBF800000u, 0x40000000u, 0x3F000000u};
    switch (rng() % 6) {
    case 0: return special[rng() % (sizeof special / sizeof special[0])];
    case 1: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 6) + 250u) << 23);
    case 2: return (rnd32() & 0x807FFFFFu) | ((static_cast<std::uint32_t>(rng() % 30) + 112u) << 23);
    default: return rnd32();
    }
}

std::uint32_t add(std::uint32_t a, std::uint32_t b) { return exact ? fp::add(a, b) : vuops::add(a, b); }
std::uint32_t sub(std::uint32_t a, std::uint32_t b) { return exact ? fp::sub(a, b) : vuops::sub(a, b); }
std::uint32_t mul(std::uint32_t a, std::uint32_t b) { return exact ? fp::mul(a, b) : vuops::mul(a, b); }
std::uint32_t madd(std::uint32_t c, std::uint32_t a, std::uint32_t b) { return exact ? fp::add(c, fp::mul(a, b)) : vuops::madd(c, a, b); }
std::uint32_t msub(std::uint32_t c, std::uint32_t a, std::uint32_t b) { return exact ? fp::sub(c, fp::mul(a, b)) : vuops::msub(c, a, b); }
std::uint32_t vmax(std::uint32_t a, std::uint32_t b) { return exact ? fp::max(a, b) : vuops::max(a, b); }
std::uint32_t vmin(std::uint32_t a, std::uint32_t b) { return exact ? fp::min(a, b) : vuops::min(a, b); }

const int kFrac[4] = {0, 4, 12, 15};

struct Reg { std::uint32_t w[4]; };
Reg vf[32], acc;
std::uint32_t ri, rq;

void put(FILE *f, const Reg &r) { std::fprintf(f, " %08X%08X%08X%08X", r.w[3], r.w[2], r.w[1], r.w[0]); }

std::uint32_t mac_of(const Reg &v, unsigned dest) {
    std::uint32_t mac = 0;
    for (int i = 0; i < 4; ++i) {
        if (!(dest & (8u >> i))) continue;
        const std::uint32_t bit = 3u - static_cast<std::uint32_t>(i), x = v.w[i];
        if (!(x & 0x7F800000u)) mac |= 1u << bit;
        if (x & 0x80000000u) mac |= 1u << (bit + 4);
        if ((x & 0x7FFFFFFFu) == 0x7FFFFFFFu) mac |= 1u << (bit + 12);
    }
    return mac;
}

// One word: the table of upper() in vu_micro.cpp. Returns false if the word has no result.
bool exec(std::uint32_t w, int &target, Reg &out, bool &flags, unsigned &dest_out) {
    const unsigned dest = (w >> 21) & 15u, ft = (w >> 16) & 31u, fs = (w >> 11) & 31u, fd = (w >> 6) & 31u, bc = w & 3u;
    const Reg s = vf[fs], t = vf[ft];
    const std::uint32_t b = t.w[bc];
    const unsigned funct = w & 63u;
    unsigned idx = funct;
    target = static_cast<int>(fd);
    if (funct >= 0x3C) {
        idx = fd * 4u + (funct & 3u);
        target = 32;
    }
    Reg v{};
    unsigned d = dest;
    flags = true;
    auto lanes = [&](auto f) { for (int i = 0; i < 4; ++i) v.w[i] = f(i); };
    const bool three = funct < 0x3C;
    switch (idx) {
    case 0x00: case 0x01: case 0x02: case 0x03: lanes([&](int i) { return add(s.w[i], b); }); break;
    case 0x04: case 0x05: case 0x06: case 0x07: lanes([&](int i) { return sub(s.w[i], b); }); break;
    case 0x08: case 0x09: case 0x0A: case 0x0B: lanes([&](int i) { return madd(acc.w[i], s.w[i], b); }); break;
    case 0x0C: case 0x0D: case 0x0E: case 0x0F: lanes([&](int i) { return msub(acc.w[i], s.w[i], b); }); break;
    case 0x10: case 0x11: case 0x12: case 0x13:
        flags = false;
        if (!three) {
            target = static_cast<int>(ft);
            lanes([&](int i) { return fp::from_fixed(static_cast<std::int32_t>(s.w[i]), kFrac[idx & 3u]); });
        } else lanes([&](int i) { return vmax(s.w[i], b); });
        break;
    case 0x14: case 0x15: case 0x16: case 0x17:
        flags = false;
        if (!three) {
            target = static_cast<int>(ft);
            lanes([&](int i) { return fp::to_fixed(s.w[i], kFrac[idx & 3u]); });
        } else lanes([&](int i) { return vmin(s.w[i], b); });
        break;
    case 0x18: case 0x19: case 0x1A: case 0x1B: lanes([&](int i) { return mul(s.w[i], b); }); break;
    case 0x1C: lanes([&](int i) { return mul(s.w[i], rq); }); break;
    case 0x1D:
        flags = false;
        if (three) lanes([&](int i) { return vmax(s.w[i], ri); });
        else { target = static_cast<int>(ft); lanes([&](int i) { return s.w[i] & 0x7FFFFFFFu; }); }
        break;
    case 0x1E: lanes([&](int i) { return mul(s.w[i], ri); }); break;
    case 0x1F:
        if (!three) return false;
        flags = false; lanes([&](int i) { return vmin(s.w[i], ri); }); break;
    case 0x20: lanes([&](int i) { return add(s.w[i], rq); }); break;
    case 0x21: lanes([&](int i) { return madd(acc.w[i], s.w[i], rq); }); break;
    case 0x22: lanes([&](int i) { return add(s.w[i], ri); }); break;
    case 0x23: lanes([&](int i) { return madd(acc.w[i], s.w[i], ri); }); break;
    case 0x24: lanes([&](int i) { return sub(s.w[i], rq); }); break;
    case 0x25: lanes([&](int i) { return msub(acc.w[i], s.w[i], rq); }); break;
    case 0x26: lanes([&](int i) { return sub(s.w[i], ri); }); break;
    case 0x27: lanes([&](int i) { return msub(acc.w[i], s.w[i], ri); }); break;
    case 0x28: lanes([&](int i) { return add(s.w[i], t.w[i]); }); break;
    case 0x29: lanes([&](int i) { return madd(acc.w[i], s.w[i], t.w[i]); }); break;
    case 0x2A: lanes([&](int i) { return mul(s.w[i], t.w[i]); }); break;
    case 0x2B:
        if (!three) return false;
        flags = false; lanes([&](int i) { return vmax(s.w[i], t.w[i]); }); break;
    case 0x2C: lanes([&](int i) { return sub(s.w[i], t.w[i]); }); break;
    case 0x2D: lanes([&](int i) { return msub(acc.w[i], s.w[i], t.w[i]); }); break;
    case 0x2E:
        d = 0xEu;
        if (three) {
            v.w[0] = msub(acc.w[0], s.w[1], t.w[2]);
            v.w[1] = msub(acc.w[1], s.w[2], t.w[0]);
            v.w[2] = msub(acc.w[2], s.w[0], t.w[1]);
        } else {
            v.w[0] = mul(s.w[1], t.w[2]);
            v.w[1] = mul(s.w[2], t.w[0]);
            v.w[2] = mul(s.w[0], t.w[1]);
        }
        break;
    case 0x2F:
        if (!three) return false;
        flags = false; lanes([&](int i) { return vmin(s.w[i], t.w[i]); }); break;
    default: return false;
    }
    Reg &dst = target == 32 ? acc : vf[target];
    Reg r = dst;
    if (target == 0) r = vf[0];
    for (int i = 0; i < 4; ++i)
        if (d & (8u >> i)) r.w[i] = v.w[i];
    if (target != 0) dst = r;
    out = r;
    dest_out = d;
    return true;
}

std::uint32_t word() {
    static const unsigned three[] = {0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0x21,
                                     0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F};
    static const unsigned two[] = {0x00, 0x04, 0x08, 0x0C, 0x10, 0x14, 0x18, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0x21,
                                   0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2C, 0x2D, 0x2E, 0x2F};
    auto reg = [] { return static_cast<std::uint32_t>(rng() % 10 == 0 ? rng() % 32 : rng() % 8); };
    const std::uint32_t dest = rng() % 8 == 0 ? static_cast<std::uint32_t>(rng() % 16) : (rng() % 2 ? 15u : static_cast<std::uint32_t>(rng() % 16));
    const std::uint32_t ft = reg(), fs = reg();
    std::uint32_t lo;
    if (rng() % 3) {
        unsigned f = three[rng() % (sizeof three / sizeof three[0])];
        if (f < 0x1C) f += static_cast<unsigned>(rng() % 4);
        lo = (reg() << 6) | f;
    } else {
        const unsigned idx = two[rng() % (sizeof two / sizeof two[0])] + (rng() % 4 == 0 ? 0 : 0);
        unsigned i2 = idx;
        if (idx < 0x1C) i2 += static_cast<unsigned>(rng() % 4);
        lo = ((i2 >> 2) << 6) | 0x3Cu | (i2 & 3u);
    }
    return (dest << 21) | (ft << 16) | (fs << 11) | lo;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: vu_upper_vectors OUT host|exact [COUNT] [SEED]\n");
        return 2;
    }
    exact = std::strcmp(argv[2], "exact") == 0;
    const long count = argc > 3 ? std::atol(argv[3]) : 20000;
    rng.seed(argc > 4 ? std::strtoull(argv[4], nullptr, 0) : 1);
    FILE *f = std::fopen(argv[1], "w");
    if (!f) return 2;
    vf[0] = Reg{{0, 0, 0, 0x3F800000u}};
    for (int k = 1; k < 33; ++k) {
        Reg r{{value(), value(), value(), value()}};
        if (k < 32) vf[k] = r; else acc = r;
        std::fprintf(f, "R %d", k);
        put(f, r);
        std::fprintf(f, "\n");
    }
    ri = value();
    rq = value();
    std::fprintf(f, "Q %08X %08X\n", ri, rq);
    long results = 0;
    for (long n = 0; n < count; ++n) {
        std::uint32_t w = word();
        if (rng() % 20 == 0)                                                                                     // ITOF, FTOI
            w = (w & ~0x7FFu) | (static_cast<std::uint32_t>(rng() % 2 ? 4 : 5) << 6) | (0x3Cu + static_cast<std::uint32_t>(rng() % 4));
        if (rng() % 80 == 0) w = (w & ~0x7FFu) | (0xBu << 6) | 0x3Fu;                                          // NOP
        int target = 0;
        Reg out{};
        bool flags = false;
        unsigned dest = 0;
        if (exec(w, target, out, flags, dest)) {
            std::fprintf(f, "X %08X %d", w, target);
            put(f, out);
            std::fprintf(f, " %04X %d\n", mac_of(out, dest), flags ? 1 : 0);
            ++results;
        } else {
            std::fprintf(f, "N %08X\n", w);
        }
    }
    std::fclose(f);
    std::printf("vu_upper_vectors: %ld words, %ld results (%s rules)\n", count, results, exact ? "exact" : "host");
    return 0;
}
