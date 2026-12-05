// ----------------------------------------------------------------------------------
//  Title      : Test programs for vu1_core.vhd, executed by the VU1 interpreter of ps2-native-recomp
//  File       : vu1_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-10
// ----------------------------------------------------------------------------------
//  Description: vu1_vectors OUT [PROGRAMS] [SEED] [CHAIN]
//               1. Checks the integer rules of the divide unit of vu_lower.vhd against fp::div,
//                  fp::sqrt and fp::rsqrt (random and special values). A difference stops the program.
//               2. Makes PROGRAMS random microprograms, executes each with ps2::vu::run(1, 0) and
//                  PS2_VU_EXACT = 1 (run_reference: the interpreter with the ps2::fp rules), and
//                  writes the start state, the code and the end state. A program that does not end
//                  (a loop with no exit) is dropped and replaced.
//               Program rules (the hardware does not model the cycle timing of the interpreter):
//                 - upper words of vu_upper (with ITOF and FTOI), lower words of vu_lower (with the
//                   flag words, XGKICK and the EFU words of vu_efu), CLIP, some I-bit pairs. XGKICK starts at one of
//                   4 GIF tags of the start memory. The program gets the packets through -Wl,--wrap of
//                   gif::transfer (build: -Wl,--wrap=_ZN3ps23gif8transferEiPKhj).
//                 - forward branches (B, BAL, IBEQ .. IBGEZ), JR after an IADDIU of its register,
//                   one counted loop with VI15 (no other word writes VI15). No branch in a delay slot.
//                 - DIV, SQRT and RSQRT: the next pair has WAITQ, and the two pairs have no upper Q word.
//                 - the pair N - 2 has the E bit, the pair N - 1 is its delay slot.
//               Text format (hexadecimal, a 128-bit value has word 3 first):
//                 P pairs                      start of a program
//                 C index hi lo                code pair
//                 F reg value                  start VF 1 .. 31, 32 = ACC
//                 V reg value                  start VI 1 .. 15
//                 M qword value                start data memory (all 1024)
//                 S q i r p top itop mac status clip   start registers
//                 G                            run
//                 f reg value / v reg value    end VF and ACC / end VI
//                 m qword value                end data memory (only the qwords that changed)
//                 s q i r status tpc mac clip  end registers (status: 12 bits)
//                 K qwords / k index value     a PATH1 packet of XGKICK and its qwords (in the order of the kicks)
//                 E                            end of the program
//               CHAIN > 0 (for vu1_dual_tb): groups of CHAIN runs. A group has 4 programs in one micro memory
//               (start pairs 0, 100, 200, 300). The first run of a group has the full start state. Each other run
//               continues with the state after the run before: its record has no F and no V record. It has the
//               M records of the qwords that the host writes before the run, and before them the record
//                 Y                            wait until no program runs
//               (thus the host does not write a qword that a program uses). A run with no M record can start
//               while the run before is in work. The record
//                 A pc                         start address (bytes) of the run
//               is before the S record. The flags continue from run to run and from group to group.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "hw.hpp"
#include "vu_micro.hpp"
#include "ps2/vu.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

using namespace ps2;

// PATH1 packets of XGKICK: the linker sends the calls of gif::transfer here (-Wl,--wrap).
std::vector<std::vector<std::uint8_t>> g_packets;
extern "C" void __wrap__ZN3ps23gif8transferEiPKhj(int path, const std::uint8_t *data, std::uint32_t qwc) {
    if (path == 1) g_packets.emplace_back(data, data + static_cast<std::size_t>(qwc) * 16);
}

namespace {

std::mt19937_64 rng;
std::uint32_t rnd32() { return static_cast<std::uint32_t>(rng()); }
unsigned pick(unsigned n) { return static_cast<unsigned>(rng() % n); }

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

// ---- integer rules of the divide unit (vu_lower.vhd) ----
using u128 = unsigned __int128;
std::uint32_t pack(std::uint32_t sign, int e, std::uint32_t m) {
    if (e > 255) return sign | 0x7FFFFFFFu;
    if (e <= 0) return sign;
    return sign | (static_cast<std::uint32_t>(e) << 23) | (m & 0x7FFFFFu);
}
u128 isqrt(u128 x) {
    u128 r = 0, b = static_cast<u128>(1) << 126;
    while (b > x) b >>= 2;
    while (b) {
        if (x >= r + b) { x -= r + b; r = (r >> 1) + b; } else { r >>= 1; }
        b >>= 2;
    }
    return r;
}
std::uint32_t hw_div(std::uint32_t a, std::uint32_t b, bool &inv) {
    const std::uint32_t s = (a ^ b) & 0x80000000u;
    const int ea = (a >> 23) & 255, eb = (b >> 23) & 255;
    inv = false;
    if (!eb) { inv = true; return s | 0x7FFFFFFFu; }
    if (!ea) return s;
    const std::uint64_t ma = (a & 0x7FFFFFu) | 0x800000u, mb = (b & 0x7FFFFFu) | 0x800000u;
    if (ma >= mb) return pack(s, ea - eb + 127, static_cast<std::uint32_t>((ma << 23) / mb));
    return pack(s, ea - eb + 126, static_cast<std::uint32_t>((ma << 24) / mb));
}
std::uint32_t hw_sqrt(std::uint32_t b) {
    const int eb = (b >> 23) & 255;
    if (!eb) return 0;
    const std::uint64_t mb = (b & 0x7FFFFFu) | 0x800000u;
    const int x = eb - 127;
    const int xm = ((x % 2) + 2) % 2;
    const u128 rad = xm ? (static_cast<u128>(mb) << 24) : (static_cast<u128>(mb) << 23);
    return pack(0, (x - xm) / 2 + 127, static_cast<std::uint32_t>(isqrt(rad)));
}
std::uint32_t hw_rsqrt(std::uint32_t a, std::uint32_t b, bool &inv) {
    const std::uint32_t s = a & 0x80000000u;
    const int ea = (a >> 23) & 255, eb = (b >> 23) & 255;
    inv = false;
    if (!eb) { inv = true; return s | 0x7FFFFFFFu; }
    if (!ea) return s;
    u128 ma = (a & 0x7FFFFFu) | 0x800000u, mb = (b & 0x7FFFFFu) | 0x800000u;
    const int xa = ea - 150;
    int xb = eb - 150;
    if (((xb % 2) + 2) % 2) { mb <<= 1; --xb; }
    const u128 t = ((ma * ma) << 26) / mb;
    u128 r = isqrt(t);
    int k = 0;
    if (r >> 25) k = 2; else if (r >> 24) k = 1;
    r >>= k;
    return pack(s, 137 + k + xa - xb / 2, static_cast<std::uint32_t>(r));
}

int check_divide(unsigned n) {
    int bad = 0;
    for (unsigned i = 0; i < n; ++i) {
        const std::uint32_t a = value(), b = value();
        bool inv;
        const fp::Result d = fp::div(a, b);
        if (hw_div(a, b, inv) != d.value || inv != d.invalid) {
            if (bad++ < 10) std::fprintf(stderr, "div %08X %08X: hw %08X fp %08X\n", a, b, hw_div(a, b, inv), d.value);
        }
        if (hw_sqrt(b) != fp::sqrt(b)) {
            if (bad++ < 10) std::fprintf(stderr, "sqrt %08X: hw %08X fp %08X\n", b, hw_sqrt(b), fp::sqrt(b));
        }
        const fp::Result r = fp::rsqrt(a, b);
        if (hw_rsqrt(a, b, inv) != r.value || inv != r.invalid) {
            if (bad++ < 10) std::fprintf(stderr, "rsqrt %08X %08X: hw %08X fp %08X\n", a, b, hw_rsqrt(a, b, inv), r.value);
        }
    }
    return bad;
}

// ---- program generator ----
constexpr std::uint32_t kUpNop = 0x000002FFu, kLoNop = 0x8000033Cu;

unsigned vfreg() { return pick(10) < 7 ? pick(8) : pick(32); }
unsigned vireg() { return pick(15); }            // 0 .. 14 (VI15 is the loop counter)
unsigned vidst() { return 1 + pick(14); }        // 1 .. 14

std::uint32_t upper_word(bool no_q) {
    static const unsigned three[] = {0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
                                     0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E, 0x1F,
                                     0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F};
    static const unsigned acc[] = {0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
                                   0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27,
                                   0x28, 0x29, 0x2A, 0x2C, 0x2D, 0x2E, 0x2F, 0x1F, 0x1F, 0x1F,    // 0x1F: CLIP
                                   0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17};               // ITOF, FTOI
    const auto is_q = [](unsigned idx) { return idx == 0x1C || idx == 0x20 || idx == 0x21 || idx == 0x24 || idx == 0x25; };
    if (pick(10) == 0) return kUpNop;
    const std::uint32_t dest = 1 + pick(15);
    for (;;) {
        if (pick(3)) {
            const unsigned f = three[pick(sizeof three / sizeof three[0])];
            if (no_q && is_q(f)) continue;
            return (dest << 21) | (vfreg() << 16) | (vfreg() << 11) | (vfreg() << 6) | f;
        }
        const unsigned idx = acc[pick(sizeof acc / sizeof acc[0])];
        if (no_q && is_q(idx)) continue;
        return (dest << 21) | (vfreg() << 16) | (vfreg() << 11) | ((idx >> 2) << 6) | 0x3Cu | (idx & 3u);
    }
}

std::uint32_t special(unsigned idx, std::uint32_t dest, unsigned ft, unsigned fs) {
    return 0x80000000u | (dest << 21) | (ft << 16) | (fs << 11) | ((idx >> 2) << 6) | 0x3Cu | (idx & 3u);
}
std::uint32_t imm11() { return pick(4) ? pick(16) : (rnd32() & 0x7FFu); }

// one random lower word without a branch and without a divide
std::uint32_t lower_plain() {
    const std::uint32_t dest = pick(16);
    switch (pick(36)) {
    case 0: return 0x80000000u | (vireg() << 16) | (vireg() << 11) | (vidst() << 6) | 0x30u;   // IADD
    case 1: return 0x80000000u | (vireg() << 16) | (vireg() << 11) | (vidst() << 6) | 0x31u;   // ISUB
    case 2: return 0x80000000u | (vidst() << 16) | (vireg() << 11) | ((rnd32() & 31u) << 6) | 0x32u;   // IADDI
    case 3: return 0x80000000u | (vireg() << 16) | (vireg() << 11) | (vidst() << 6) | 0x34u;   // IAND
    case 4: return 0x80000000u | (vireg() << 16) | (vireg() << 11) | (vidst() << 6) | 0x35u;   // IOR
    case 5: { const std::uint32_t im = rnd32() & 0x7FFFu;                                          // IADDIU, ISUBIU
              return ((pick(2) ? 0x08u : 0x09u) << 25) | ((im >> 11) << 21) | (vidst() << 16) | (vireg() << 11) | (im & 0x7FFu); }
    case 6: return (0x00u << 25) | (dest << 21) | (vfreg() << 16) | (vireg() << 11) | imm11();   // LQ
    case 7: return (0x01u << 25) | (dest << 21) | (vireg() << 16) | (vfreg() << 11) | imm11();   // SQ
    case 8: return (0x04u << 25) | (dest << 21) | (vidst() << 16) | (vireg() << 11) | imm11();   // ILW
    case 9: return (0x05u << 25) | (dest << 21) | (vireg() << 16) | (vireg() << 11) | imm11();   // ISW
    case 10: return special(0x30, dest, vfreg(), vfreg());                                       // MOVE
    case 11: return special(0x31, dest, vfreg(), vfreg());                                       // MR32
    case 12: return special(0x34, dest, vfreg(), vidst());                                       // LQI
    case 13: return special(0x35, dest, vidst(), vfreg());                                       // SQI
    case 14: return special(0x36, dest, vfreg(), vidst());                                       // LQD
    case 15: return special(0x37, dest, vidst(), vfreg());                                       // SQD
    case 16: return special(0x3C, pick(4), vidst(), vfreg());                                    // MTIR (fsf)
    case 17: return special(0x3D, dest, vfreg(), vireg());                                       // MFIR
    case 18: return special(0x3E, dest, vidst(), vireg());                                       // ILWR
    case 19: return special(0x3F, dest, vireg(), vireg());                                       // ISWR
    case 20: return special(0x40 + pick(2), dest, vfreg(), 0);                                   // RNEXT, RGET
    case 21: return special(0x42 + pick(2), pick(4), 0, vfreg());                                // RINIT, RXOR
    case 22: return special(pick(2) ? 0x68 : 0x69, 0, vidst(), 0);                               // XTOP, XITOP
    case 23: {                                                                                   // EFU, WAITP
        static const unsigned op[] = {0x70, 0x71, 0x72, 0x73, 0x76, 0x78, 0x79, 0x7A, 0x7E, 0x7B};
        return special(op[pick(10)], pick(4), 0, vfreg());
    }
    case 24: case 25: case 26: {                                                                 // FCEQ .. FCGET
        static const unsigned op[] = {0x10, 0x11, 0x12, 0x13, 0x1C};
        const unsigned m = op[pick(5)];
        const std::uint32_t im = pick(2) ? (rnd32() & 0xFFFFFFu) : (pick(2) ? 0xFFFFFFu : pick(64));
        return m == 0x1C ? ((m << 25) | (vidst() << 16)) : ((m << 25) | im);
    }
    case 27: case 28: case 29: {                                                                 // FSEQ, FSSET, FSAND, FSOR
        const unsigned m = 0x14 + pick(4);
        const std::uint32_t im = pick(2) ? (rnd32() & 0xFFFu) : pick(16);
        return (m << 25) | (((im >> 11) & 1u) << 21) | (vidst() << 16) | (im & 0x7FFu);
    }
    case 30: case 31: {                                                                          // FMEQ, FMAND, FMOR
        static const unsigned op[] = {0x18, 0x1A, 0x1B};
        return (op[pick(3)] << 25) | (vidst() << 16) | (vireg() << 11);
    }
    case 32: case 33: case 34: return special(0x64, dest, vfreg(), 0);                          // MFP
    default: return kLoNop;
    }
}

std::uint32_t divide_word() {
    const unsigned k = pick(3);
    const std::uint32_t f = (pick(4) << 2) | pick(4);   // ftf bits 24..23, fsf bits 22..21
    // ft = VF0 in one of two words: x, y, z are 0 (status D = 1), w is 1.0 (D = 0)
    return special(0x38 + k, f, pick(2) ? 0 : vfreg(), vfreg());
}

std::uint32_t branch_word(unsigned k, unsigned target) {
    const std::uint32_t off = (target - k - 1) & 0x7FFu;
    static const unsigned major[] = {0x20, 0x21, 0x28, 0x29, 0x2C, 0x2D, 0x2E, 0x2F};
    const unsigned m = major[pick(8)];
    const unsigned it = m == 0x21 ? vidst() : pick(16), is = pick(16);
    return (m << 25) | (it << 16) | (is << 11) | off;
}

struct Program {
    std::vector<std::uint32_t> hi, lo;
    std::vector<unsigned> tags;        // qwords with a GIF tag in the start memory
};

Program make_program(unsigned base = 0) {
    const unsigned n = 16 + pick(64);
    Program p;
    p.hi.assign(n, kUpNop);
    p.lo.assign(n, kLoNop);
    std::vector<int> role(n, 0);       // 0 free, 1 fixed, 2 branch, 3 delay slot, 4 loop body
    std::vector<bool> no_q(n, false), fixed_hi(n, false);
    for (int k = 0; k < 4; ++k) p.tags.push_back(pick(1024));
    role[n - 2] = 1; role[n - 1] = 3;
    p.lo[n - 2] = lower_plain();
    p.lo[n - 1] = lower_plain();
    int loop_lo = -1, loop_hi = -1;
    if (pick(3) == 0 && n >= 24) {
        const unsigned a = 1 + pick(n - 16), len = 2 + pick(5), b = a + 1 + len;
        p.lo[a] = (0x08u << 25) | (15u << 16) | (1 + pick(3));                     // IADDIU vi15, vi0, n
        role[a] = 1;
        for (unsigned k = a + 1; k < b; ++k) { role[k] = 4; p.lo[k] = lower_plain(); }
        p.lo[b] = (0x09u << 25) | (15u << 16) | (15u << 11) | 1u;                  // ISUBIU vi15, vi15, 1
        role[b] = 1;
        p.lo[b + 1] = (0x29u << 25) | (0u << 16) | (15u << 11) | (((a + 1) - (b + 1) - 1) & 0x7FFu);   // IBNE vi15, vi0
        role[b + 1] = 2;
        p.lo[b + 2] = lower_plain();
        role[b + 2] = 3;
        loop_lo = static_cast<int>(a + 1); loop_hi = static_cast<int>(b + 2);
    }
    const auto in_loop = [&](unsigned t) { return static_cast<int>(t) >= loop_lo && static_cast<int>(t) <= loop_hi; };
    for (unsigned k = 0; k + 2 < n; ++k) {
        if (role[k] != 0) continue;
        const bool slot = k > 0 && role[k - 1] == 2;
        if (slot) { role[k] = 3; p.lo[k] = lower_plain(); continue; }
        const unsigned r = pick(100);
        if (r < 8 && k + 4 < n && role[k + 1] == 0) {
            // forward branch, target in k + 2 .. n - 2, not into the loop
            unsigned t = k + 2 + pick(n - 2 - (k + 2) + 1);
            if (in_loop(t)) t = n - 2;
            p.lo[k] = branch_word(k, t);
            role[k] = 2;
        } else if (r < 10 && k + 5 < n && role[k + 1] == 0 && role[k + 2] == 0) {
            // IADDIU vX, vi0, t then JR vX (or JALR)
            unsigned t = k + 3 + pick(n - 2 - (k + 3) + 1);
            if (in_loop(t)) t = n - 2;
            const unsigned x = vidst();
            p.lo[k] = (0x08u << 25) | (x << 16) | (t + base);
            role[k] = 1;
            p.lo[k + 1] = pick(2) ? ((0x24u << 25) | (x << 11)) : ((0x25u << 25) | (vidst() << 16) | (x << 11));
            role[k + 1] = 2;
        } else if (r < 12 && k + 5 < n && role[k + 1] == 0 && role[k + 2] == 0 && role[k + 3] == 0) {
            // directed: the status of the ADD has the D bit from before the divide, FSAND reads it after WAITQ
            p.hi[k] = (0xFu << 21) | (vfreg() << 16) | (vfreg() << 11) | (vfreg() << 6) | 0x28u;   // ADD.xyzw
            p.lo[k] = kLoNop;
            p.lo[k + 1] = special(0x38, (pick(4) << 2) | pick(4), 0, vfreg());   // DIV by VF0.x .. VF0.w
            p.lo[k + 2] = special(0x3B, 0, 0, 0);                      // WAITQ
            p.lo[k + 3] = (0x16u << 25) | (vidst() << 16) | 0x030u;    // FSAND vi, 0x030
            for (unsigned j = 0; j < 4; ++j) { role[k + j] = 1; fixed_hi[k + j] = true; no_q[k + j] = true; }
            for (unsigned j = 1; j < 4; ++j) p.hi[k + j] = kUpNop;
        } else if (r < 13 && k + 7 < n && role[k + 1] == 0 && role[k + 2] == 0 && role[k + 3] == 0 && role[k + 4] == 0 &&
                   role[k + 5] == 0) {
            // directed: CLIP, then FCGET after 3 .. 5 pairs (the clip flags are visible 4 cycles after CLIP)
            const unsigned d = 3 + pick(3);
            p.hi[k] = (0xEu << 21) | (vfreg() << 16) | (vfreg() << 11) | (7u << 6) | 0x3Fu;   // CLIP.xyz
            for (unsigned j = 0; j <= d; ++j) {
                role[k + j] = 1; fixed_hi[k + j] = true; no_q[k + j] = true;
                p.lo[k + j] = kLoNop;
                if (j > 0) p.hi[k + j] = kUpNop;
            }
            p.lo[k + d] = (0x1Cu << 25) | (vidst() << 16);           // FCGET vi
        } else if (r < 15 && k + 3 < n && role[k + 1] == 0) {
            // XGKICK of a packet at a GIF tag (IADDIU vX, vi0, address)
            const unsigned x = vidst();
            p.lo[k] = (0x08u << 25) | (x << 16) | p.tags[pick(4)];
            p.lo[k + 1] = special(0x6C, 0, 0, x);
            role[k] = role[k + 1] = 1;
        } else if (r < 21 && k + 3 < n && role[k + 1] == 0) {
            p.lo[k] = divide_word();
            p.lo[k + 1] = special(0x3B, 0, 0, 0);       // WAITQ
            role[k] = 1; role[k + 1] = 1;
            no_q[k] = no_q[k + 1] = true;
        } else {
            p.lo[k] = lower_plain();
        }
    }
    for (unsigned k = 0; k < n; ++k) {
        if (fixed_hi[k]) continue;
        p.hi[k] = upper_word(no_q[k]);
        if ((role[k] == 0 || role[k] == 3 || role[k] == 4) && !no_q[k] && pick(25) == 0) {
            p.hi[k] |= 0x80000000u;                    // I bit: lo is the new I
            p.lo[k] = value();
        }
    }
    p.hi[n - 2] |= 0x40000000u;
    return p;
}

void put128(std::FILE *f, const char *tag, unsigned idx, const std::uint32_t *w) {
    std::fprintf(f, "%s %u %08X%08X%08X%08X\n", tag, idx, w[3], w[2], w[1], w[0]);
}

void put_end(std::FILE *f, const Vu0Regs &r, const std::vector<std::uint8_t> &before) {
    for (unsigned k = 1; k < 32; ++k) put128(f, "f", k, r.vf[k].w);
    put128(f, "f", 32, r.acc.w);
    for (unsigned k = 1; k < 16; ++k) std::fprintf(f, "v %u %04X\n", k, r.vi[k]);
    for (unsigned q = 0; q < 1024; ++q) {
        if (std::memcmp(before.data() + 16 * q, g_vu1_mem + 16 * q, 16) == 0) continue;
        std::uint32_t w[4];
        std::memcpy(w, g_vu1_mem + 16 * q, 16);
        put128(f, "m", q, w);
    }
    std::fprintf(f, "s %08X %08X %08X %03X %04X %04X %06X\n", r.q, r.i, r.r, r.status & 0xFFFu, r.tpc, r.mac & 0xFFFFu,
                 r.clip & 0xFFFFFFu);
    for (const auto &pk : g_packets) {
        std::fprintf(f, "K %zu\n", pk.size() / 16);
        for (std::size_t q = 0; q < pk.size() / 16; ++q) {
            std::uint32_t w[4];
            std::memcpy(w, pk.data() + 16 * q, 16);
            put128(f, "k", static_cast<unsigned>(q), w);
        }
    }
    std::fprintf(f, "E\n");
}

// Groups of runs that continue with the state of the run before (see the description).
int chain_main(std::FILE *out, unsigned programs, unsigned chain) {
    constexpr unsigned kBase[4] = {0, 100, 200, 300};
    Vu0Regs &r = vu::regs(1);
    unsigned done = 0, groups = 0, dropped = 0, serial = 0;
    unsigned long long kicks = 0;
    r.mac = rnd32() & 0xFFFFu; r.status = rnd32() & 0xFCFu; r.clip = rnd32() & 0xFFFFFFu;
    std::uint32_t p_first = 0;
    bool have_p = false;
    while (done < programs) {
        ++groups;
        Program ps[4];
        std::memset(g_vu1_code, 0, sizeof g_vu1_code);
        for (unsigned j = 0; j < 4; ++j) {
            ps[j] = make_program(kBase[j]);
            for (unsigned k = 0; k < ps[j].hi.size(); ++k) {
                std::memcpy(g_vu1_code + 8 * (kBase[j] + k), &ps[j].lo[k], 4);
                std::memcpy(g_vu1_code + 8 * (kBase[j] + k) + 4, &ps[j].hi[k], 4);
            }
        }
        vu::code_changed(1);
        for (unsigned run = 0; run < chain && done < programs; ++run) {
            std::FILE *f = std::tmpfile();
            if (!f) return 1;
            const unsigned j = pick(4);
            const unsigned n = static_cast<unsigned>(ps[j].hi.size());
            const std::uint32_t s_mac = r.mac, s_status = r.status, s_clip = r.clip;
            std::fprintf(f, "P %u\n", n);
            if (run == 0) {
                for (unsigned q = 0; q < 4; ++q)
                    for (unsigned k = 0; k < ps[q].hi.size(); ++k)
                        std::fprintf(f, "C %u %08X %08X\n", kBase[q] + k, ps[q].hi[k], ps[q].lo[k]);
                for (unsigned k = 1; k < 32; ++k) {
                    for (int i = 0; i < 4; ++i) r.vf[k].w[i] = value();
                    put128(f, "F", k, r.vf[k].w);
                }
                for (int i = 0; i < 4; ++i) r.acc.w[i] = value();
                put128(f, "F", 32, r.acc.w);
                r.vf[0].w[0] = r.vf[0].w[1] = r.vf[0].w[2] = 0; r.vf[0].w[3] = fp::kOne;
                r.vi[0] = 0;
                for (unsigned k = 1; k < 16; ++k) {
                    r.vi[k] = static_cast<std::uint16_t>(pick(2) ? pick(1024) : rnd32());
                    if (k == 15) r.vi[k] = static_cast<std::uint16_t>(pick(4));
                    std::fprintf(f, "V %u %04X\n", k, r.vi[k]);
                }
                std::fprintf(f, "Y\n");
                for (unsigned q = 0; q < 1024; ++q) {
                    std::uint32_t w[4];
                    for (int i = 0; i < 4; ++i) w[i] = pick(3) ? value() : (rnd32() & 0x3FFu);
                    for (unsigned a = 0; a < 4; ++a) {
                        for (unsigned t : ps[a].tags) {
                            if (t != q) continue;
                            w[0] = pick(4) | (pick(8) ? 0x8000u : 0u);
                            w[1] = (pick(4) << 26) | (pick(16) << 28) | (rnd32() & 0x03FFFFFFu);
                        }
                    }
                    std::memcpy(g_vu1_mem + 16 * q, w, 16);
                    put128(f, "M", q, w);
                }
                r.q = value(); r.i = value(); r.r = rnd32() & 0x7FFFFFu;
                if (!have_p) { r.p = value(); p_first = r.p; have_p = true; }
            } else if (pick(5) < 2) {
                // the host writes some qwords: it waits for the end of the runs before
                ++serial;
                std::fprintf(f, "Y\n");
                for (unsigned k = 0, m = 1 + pick(8); k < m; ++k) {
                    const unsigned q = pick(1024);
                    std::uint32_t w[4];
                    for (int i = 0; i < 4; ++i) w[i] = pick(3) ? value() : (rnd32() & 0x3FFu);
                    std::memcpy(g_vu1_mem + 16 * q, w, 16);
                    put128(f, "M", q, w);
                }
            }
            const std::vector<std::uint8_t> before(g_vu1_mem, g_vu1_mem + 16384);
            const Vu0Regs r_before = r;
            const std::uint32_t top = pick(1024), itop = pick(1024);
            vu::set_tops(top, itop);
            // the testbench does not write P again: all S records have the first value of P
            std::fprintf(f, "A %04X\nS %08X %08X %08X %08X %03X %03X %04X %03X %06X\nG\n", kBase[j] * 8, r.q, r.i, r.r, p_first,
                         top, itop, s_mac, s_status, s_clip);
            r.tpc = 0xFFFFu;
            g_packets.clear();
            vu::run(1, kBase[j] * 8);
            if (r.tpc == 0xFFFFu) {
                // the run did not end: drop it and start a new group. The registers and the memory of before stay
                // (the next group writes them all), the flags stay also (the testbench does not write them).
                std::fclose(f);
                ++dropped;
                r = r_before;
                std::memcpy(g_vu1_mem, before.data(), 16384);
                break;
            }
            put_end(f, r, before);
            kicks += g_packets.size();
            ++done;
            std::rewind(f);
            char buf[4096];
            for (std::size_t k; (k = std::fread(buf, 1, sizeof buf, f)) > 0;) std::fwrite(buf, 1, k, out);
            std::fclose(f);
        }
    }
    std::fclose(out);
    std::fprintf(stderr, "vu1_vectors: chain: %u runs in %u groups, %u runs after a host write, %u runs that did not end were "
                 "dropped, %llu XGKICK packets\n", done, groups, serial, dropped, kicks);
    return 0;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: vu1_vectors OUT [PROGRAMS] [SEED] [CHAIN]\n");
        return 2;
    }
    const unsigned programs = argc > 2 ? static_cast<unsigned>(std::strtoul(argv[2], nullptr, 0)) : 100;
    rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 0) : 1);
    const int bad = check_divide(200000);
    std::fprintf(stderr, "vu1_vectors: divide check, %d differences in 600000 operations\n", bad);
    if (bad) return 1;
    setenv("PS2_VU_EXACT", "1", 1);
    std::FILE *f = std::fopen(argv[1], "w");
    if (!f) return 1;
    std::FILE *const out = f;
    if (argc > 4 && std::strtoul(argv[4], nullptr, 0) > 0)
        return chain_main(out, programs, static_cast<unsigned>(std::strtoul(argv[4], nullptr, 0)));
    unsigned long long pairs = 0;
    unsigned dropped = 0;
    unsigned long long kicks = 0;
    for (unsigned pr = 0; pr < programs; ++pr) {
        // The text of the program goes to a temporary file first. A program that does not end is dropped.
        f = std::tmpfile();
        if (!f) return 1;
        const Program p = make_program();
        const unsigned n = static_cast<unsigned>(p.hi.size());
        std::memset(g_vu1_code, 0, sizeof g_vu1_code);
        for (unsigned k = 0; k < n; ++k) {
            std::memcpy(g_vu1_code + 8 * k, &p.lo[k], 4);
            std::memcpy(g_vu1_code + 8 * k + 4, &p.hi[k], 4);
        }
        vu::code_changed(1);
        Vu0Regs &r = vu::regs(1);
        std::fprintf(f, "P %u\n", n);
        for (unsigned k = 0; k < n; ++k) std::fprintf(f, "C %u %08X %08X\n", k, p.hi[k], p.lo[k]);
        for (unsigned k = 1; k < 32; ++k) {
            for (int i = 0; i < 4; ++i) r.vf[k].w[i] = value();
            put128(f, "F", k, r.vf[k].w);
        }
        for (int i = 0; i < 4; ++i) r.acc.w[i] = value();
        put128(f, "F", 32, r.acc.w);
        r.vf[0].w[0] = r.vf[0].w[1] = r.vf[0].w[2] = 0; r.vf[0].w[3] = fp::kOne;
        r.vi[0] = 0;
        for (unsigned k = 1; k < 16; ++k) {
            r.vi[k] = static_cast<std::uint16_t>(pick(2) ? pick(1024) : rnd32());
            if (k == 15) r.vi[k] = static_cast<std::uint16_t>(pick(4));
            std::fprintf(f, "V %u %04X\n", k, r.vi[k]);
        }
        std::vector<std::uint8_t> before(g_vu1_mem, g_vu1_mem + 16384);
        for (unsigned q = 0; q < 1024; ++q) {
            std::uint32_t w[4];
            for (int i = 0; i < 4; ++i) w[i] = pick(3) ? value() : (rnd32() & 0x3FFu);
            for (unsigned t : p.tags) {
                if (t != q) continue;
                // GIF tag: NLOOP 0 .. 3, EOP (7 of 8), FLG, NREG (0 = 16)
                w[0] = pick(4) | (pick(8) ? 0x8000u : 0u);
                w[1] = (pick(4) << 26) | (pick(16) << 28) | (rnd32() & 0x03FFFFFFu);
            }
            std::memcpy(g_vu1_mem + 16 * q, w, 16);
            put128(f, "M", q, w);
        }
        before.assign(g_vu1_mem, g_vu1_mem + 16384);
        r.q = value(); r.i = value(); r.r = rnd32() & 0x7FFFFFu; r.p = value();
        r.mac = pick(2) ? (rnd32() & 0xFFFFu) : 0;
        r.status = pick(2) ? (rnd32() & 0xFCFu) : 0;      // bits 5 .. 4 (D, I) start at 0
        r.clip = pick(2) ? (rnd32() & 0xFFFFFFu) : 0;
        const std::uint32_t top = pick(1024), itop = pick(1024);
        vu::set_tops(top, itop);
        std::fprintf(f, "S %08X %08X %08X %08X %03X %03X %04X %03X %06X\nG\n", r.q, r.i, r.r, r.p, top, itop, r.mac, r.status,
                     r.clip);
        r.tpc = 0xFFFFu;
        g_packets.clear();
        vu::run(1, 0);
        if (r.tpc == 0xFFFFu) {
            std::fclose(f);
            ++dropped;
            --pr;
            continue;
        }
        for (unsigned k = 1; k < 32; ++k) put128(f, "f", k, r.vf[k].w);
        put128(f, "f", 32, r.acc.w);
        for (unsigned k = 1; k < 16; ++k) std::fprintf(f, "v %u %04X\n", k, r.vi[k]);
        for (unsigned q = 0; q < 1024; ++q) {
            if (std::memcmp(before.data() + 16 * q, g_vu1_mem + 16 * q, 16) == 0) continue;
            std::uint32_t w[4];
            std::memcpy(w, g_vu1_mem + 16 * q, 16);
            put128(f, "m", q, w);
        }
        std::fprintf(f, "s %08X %08X %08X %03X %04X %04X %06X\n", r.q, r.i, r.r, r.status & 0xFFFu, r.tpc, r.mac & 0xFFFFu,
                     r.clip & 0xFFFFFFu);
        for (const auto &pk : g_packets) {
            std::fprintf(f, "K %zu\n", pk.size() / 16);
            for (std::size_t q = 0; q < pk.size() / 16; ++q) {
                std::uint32_t w[4];
                std::memcpy(w, pk.data() + 16 * q, 16);
                put128(f, "k", static_cast<unsigned>(q), w);
            }
        }
        kicks += g_packets.size();
        std::fprintf(f, "E\n");
        pairs += n;
        std::rewind(f);
        char buf[4096];
        for (std::size_t k; (k = std::fread(buf, 1, sizeof buf, f)) > 0;) std::fwrite(buf, 1, k, out);
        std::fclose(f);
    }
    std::fclose(out);
    std::fprintf(stderr, "vu1_vectors: %u programs, %llu code pairs, %u programs that did not end were dropped, %llu XGKICK packets\n",
                 programs, pairs, dropped, kicks);
    return 0;
}
