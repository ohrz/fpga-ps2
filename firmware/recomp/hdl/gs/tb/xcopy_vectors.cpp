// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_xcopy.vhd from the CPU GS of ps2-native-recomp
//  File       : xcopy_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: xcopy_vectors OUT [GROUPS] [SEED]
//               Sends copies in the local memory (TRXDIR 2) and readbacks to the host
//               (TRXDIR 1) to the CPU GS with gs::write (0x50 to 0x53), gs::read_image.
//               Before each group, the memory contains a known pattern (function
//               pattern). After each group, the file gets each byte that is not equal
//               to the pattern. Then the program writes the pattern again.
//               First a fixed list of edge cases and overlap cases, then GROUPS random
//               groups (default 2000). Each group has one transfer.
//
//  File format (one record on each line, numbers decimal, hex without 0x):
//    T <bitbltbuf> <trxpos> <trxreg> <dir>   registers (16 hex digits each), then the
//                                            TRXDIR write with XDIR = dir (0 to 3)
//    E <nq> <count>   expected result of the group. nq: number of readback quadwords
//                     (TRXDIR 1), count: number of changed bytes. Then follow:
//    R <data>         nq lines, one quadword each (32 hex digits, byte 15 first)
//    M <address> <value>   count lines, expected byte (address 0 to 4194303)
//  The pattern: u = a mod 32749, v = a / 32749, t = (u * u + v * 977 + 12345) mod 32749,
//  byte = (t + (t / 256) * 31 + v) mod 256.
//  gs_xcopy_tb.vhd has the same function.
//
//  Limit of the unit: the unit copies in chunks of whole destination rows. A chunk has
//  DEPTH (4096) pixels or less (but one row at least). The unit reads a chunk, then it
//  writes the chunk. The CPU GS reads all pixels first. Both give the same memory, if
//  the writes of a chunk do not change the source pixels of a later chunk. This program
//  computes the memory of the chunk method with sub-copies of the CPU GS. It writes a
//  copy of more than DEPTH pixels only if both memories are equal. It counts the others.
//  Rules of the CPU GS (runtime/src/gs/gs.cpp of the fork):
//    local_copy: reads all pixels of the source rectangle, then writes them. DIR bit 0
//    (TRXPOS bit 59) turns the x order, bit 1 (bit 60) the y order. RRW 0 or RRH 0: no pixel.
//    render_read_image: RRW 0 gives width 1, RRH 0 gives height 1.
//  A read of PSMCT24 with a call that ends inside the last pixel loses the rest of the pixel in
//  the CPU GS (render_read_image returns early). The program avoids this cut. The unit sends the whole pixel.
//  The vector program checks the readback quadwords against a second model that uses
//  read_pixel, and it checks that all quadwords after the end are zero.
//  Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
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

constexpr u32 kMem = ps2::gs::kMemorySize;
constexpr u32 kDepth = 4096;   // pixels in the chunk buffer of the unit (generic DEPTH)

u8 pattern(u32 a) {
    const u32 u = a % 32749u, v = a / 32749u;
    const u32 t = (u * u + v * 977u + 12345u) % 32749u;
    return static_cast<u8>((t + (t / 256u) * 31u + v) & 255u);
}

const u32 kFormats[] = {0x00, 0x01, 0x02, 0x0A, 0x13, 0x14, 0x1B, 0x24, 0x2C, 0x30, 0x31, 0x32, 0x3A};
const u32 kUnknown[] = {0x03, 0x12, 0x3F};  // not a GS format: the CPU GS uses PSMCT32

u32 bits_of(u32 psm) {
    switch (psm) {
    case 0x01: case 0x31: return 24;
    case 0x02: case 0x0A: case 0x32: case 0x3A: return 16;
    case 0x13: case 0x1B: return 8;
    case 0x14: case 0x24: case 0x2C: return 4;
    default: return 32;
    }
}

struct Xfer {
    u32 spsm = 0, sbp = 0, sbw = 1, ssax = 0, ssay = 0;
    u32 dpsm = 0, dbp = 0, dbw = 1, dsax = 0, dsay = 0;
    u32 rrw = 1, rrh = 1, dir = 0;   // dir: the DIR bits (0 to 3) of TRXPOS
    u32 xdir = 2;                    // the value of the TRXDIR write
};

std::mt19937_64 g_rng;
u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(g_rng); }
bool chance(u32 percent) { return rnd(0, 99) < percent; }

void registers(const Xfer &t, u64 &buf, u64 &pos, u64 &reg) {
    buf = g_rng();
    buf &= ~((0x3FFFull) | (0x3Full << 16) | (0x3Full << 24) | (0x3FFFull << 32) | (0x3Full << 48) | (0x3Full << 56));
    buf |= static_cast<u64>(t.sbp) | static_cast<u64>(t.sbw) << 16 | static_cast<u64>(t.spsm) << 24;
    buf |= static_cast<u64>(t.dbp) << 32 | static_cast<u64>(t.dbw) << 48 | static_cast<u64>(t.dpsm) << 56;
    pos = g_rng();
    pos &= ~(0x7FFull | (0x7FFull << 16) | (0x7FFull << 32) | (0x7FFull << 48) | (3ull << 59));
    pos |= static_cast<u64>(t.ssax) | static_cast<u64>(t.ssay) << 16 | static_cast<u64>(t.dsax) << 32 | static_cast<u64>(t.dsay) << 48;
    pos |= static_cast<u64>(t.dir) << 59;
    reg = g_rng();
    reg &= ~(0xFFFull | (0xFFFull << 32));
    reg |= static_cast<u64>(t.rrw) | static_cast<u64>(t.rrh) << 32;
}

void hw(u64 buf, u64 pos, u64 reg, u32 xdir) {
    ps2::gs::write(0x50, buf);
    ps2::gs::write(0x51, pos);
    ps2::gs::write(0x52, reg);
    ps2::gs::write(0x53, xdir);
}

class Writer {
public:
    explicit Writer(std::FILE *out) : out_(out), mem_(ps2::gs::memory()), pat_(kMem), keep_(kMem) {
        for (u32 a = 0; a < kMem; ++a) pat_[a] = pattern(a);
        std::memcpy(mem_, pat_.data(), kMem);
    }

    // One group. Returns false (and writes nothing) if a big copy would differ from the chunk method.
    bool group(const Xfer &t) {
        u64 buf, pos, reg;
        registers(t, buf, pos, reg);
        const bool big = t.xdir == 2 && static_cast<u64>(t.rrw) * t.rrh > kDepth;
        if (big) {
            hw(buf, pos, reg, 2);
            std::memcpy(keep_.data(), mem_, kMem);   // result of the CPU GS
            std::memcpy(mem_, pat_.data(), kMem);
            chunked(t);                              // result of the chunk method
            const bool same = std::memcmp(keep_.data(), mem_, kMem) == 0;
            std::memcpy(mem_, same ? keep_.data() : pat_.data(), kMem);
            if (!same) {
                ++skipped_;
                return false;
            }
            ++big_;
        }
        std::fprintf(out_, "T %016llX %016llX %016llX %u\n", static_cast<unsigned long long>(buf), static_cast<unsigned long long>(pos),
                     static_cast<unsigned long long>(reg), t.xdir);
        std::vector<u8> q;
        if (t.xdir == 1) {
            hw(buf, pos, reg, 1);
            readback(t, q);
        } else if (!big) {
            hw(buf, pos, reg, t.xdir);
        }
        std::vector<u32> changed;
        for (u32 a = 0; a < kMem; a += 64)
            if (std::memcmp(mem_ + a, pat_.data() + a, 64) != 0)
                for (u32 i = a; i < a + 64; ++i)
                    if (mem_[i] != pat_[i]) changed.push_back(i);
        std::fprintf(out_, "E %zu %zu\n", q.size() / 16, changed.size());
        for (size_t i = 0; i < q.size(); i += 16) {
            std::fprintf(out_, "R ");
            for (int k = 15; k >= 0; --k) std::fprintf(out_, "%02X", q[i + k]);
            std::fprintf(out_, "\n");
        }
        for (u32 a : changed) {
            std::fprintf(out_, "M %u %u\n", a, mem_[a]);
            mem_[a] = pat_[a];
        }
        ++groups_;
        if (t.xdir == 2) ++copies_;
        if (t.xdir == 1) ++reads_;
        quadwords_ += q.size() / 16;
        changed_ += changed.size();
        return true;
    }

    u64 groups_ = 0, copies_ = 0, reads_ = 0, quadwords_ = 0, changed_ = 0, skipped_ = 0, big_ = 0;

private:
    // The copy in chunks of whole destination rows (the method of the unit)
    void chunked(const Xfer &t) {
        if (!t.rrw || !t.rrh) return;
        const u32 per = std::max<u32>(1, kDepth / t.rrw);
        for (u32 y0 = 0; y0 < t.rrh; y0 += per) {
            const u32 n = std::min(per, t.rrh - y0);
            const u32 symin = (t.dir & 2u) ? t.rrh - y0 - n : y0;
            Xfer c = t;
            c.ssay = (t.ssay + symin) & 0x7FFu;
            c.dsay = (t.dsay + y0) & 0x7FFu;
            c.rrh = n;
            u64 buf, pos, reg;
            registers(c, buf, pos, reg);
            hw(buf, pos, reg, 2);
        }
    }

    // The data of a TRXDIR 1 transfer: the quadwords until the last pixel, then a check of the zero tail
    void readback(const Xfer &t, std::vector<u8> &q) {
        const u32 w = std::max<u32>(t.rrw, 1), h = std::max<u32>(t.rrh, 1);
        const u32 bits = bits_of(t.spsm);
        const u64 total_bits = static_cast<u64>(w) * h * bits;
        const u32 nq = static_cast<u32>((total_bits + 127) / 128);
        const u32 extra = rnd(0, 3);
        q.assign(static_cast<size_t>(nq + extra) * 16, 0xEE);
        u32 done = 0;
        while (done < nq + extra) {   // calls of random size
            u32 n = std::min<u32>(rnd(1, 7), nq + extra - done);
            // Quirk of the CPU GS: if a call ends inside the last PSMCT24 pixel, the rest of the pixel is lost.
            // Then read all remaining quadwords with one call.
            const u64 total_bytes = total_bits / 8, cut = static_cast<u64>(done + n) * 16;
            if (bits == 24 && cut > total_bytes - 3 && cut < total_bytes) n = nq + extra - done;
            ps2::gs::read_image(q.data() + static_cast<size_t>(done) * 16, n);
            done += n;
        }
        // second model: pack the pixels with read_pixel
        std::vector<u8> m(static_cast<size_t>(nq) * 16, 0);
        u64 bit = 0;
        for (u32 y = 0; y < h; ++y)
            for (u32 x = 0; x < w; ++x) {
                const u32 v = ps2::gs::read_pixel(t.spsm, t.sbp, t.sbw, (t.ssax + x) & 0x7FFu, (t.ssay + y) & 0x7FFu);
                for (u32 b = 0; b < bits; ++b, ++bit)
                    if ((v >> b) & 1u) m[bit / 8] |= static_cast<u8>(1u << (bit & 7));
            }
        if (std::memcmp(m.data(), q.data(), m.size()) != 0) {
            std::fprintf(stderr, "xcopy_vectors: readback model differs from the CPU GS (psm %u, %ux%u)\n", t.spsm, t.rrw, t.rrh);
            std::exit(1);
        }
        for (size_t i = m.size(); i < q.size(); ++i)
            if (q[i] != 0) {
                std::fprintf(stderr, "xcopy_vectors: data after the end of the transfer is not zero\n");
                std::exit(1);
            }
        q.resize(m.size());
    }

    std::FILE *out_;
    u8 *mem_;
    std::vector<u8> pat_, keep_;
};

u32 coordinate() {
    const u32 r = rnd(0, 99);
    if (r < 15) return rnd(2040, 2047);
    if (r < 25) return 0;
    return rnd(0, 2047);
}

u32 psm_random() { return chance(95) ? kFormats[rnd(0, 12)] : kUnknown[rnd(0, 2)]; }
u32 bw_random() {
    const u32 b = rnd(0, 99);
    return b < 30 ? rnd(0, 4) : b < 40 ? 63 : rnd(0, 63);
}

void size_random(Xfer &t, bool for_read) {
    const u32 s = rnd(0, 99);
    if (s < 10) { t.rrw = 1; t.rrh = 1; }
    else if (s < 14) { t.rrw = 0; t.rrh = rnd(0, 10); }
    else if (s < 18) { t.rrw = rnd(1, 40); t.rrh = 0; }
    else if (s < 70) { t.rrw = rnd(1, 40); t.rrh = rnd(1, 40); }
    else if (s < 82) { t.rrw = rnd(41, 600); t.rrh = rnd(1, 4); }
    else if (s < 92) { t.rrw = rnd(1, 130); t.rrh = rnd(1, 130); }   // more than DEPTH pixels possible
    else if (s < 96) { t.rrw = rnd(2000, 4095); t.rrh = rnd(1, 3); }  // wraps at x 2048
    else { t.rrw = rnd(1, 64); t.rrh = rnd(1, 64); }
    if (for_read) {
        while (static_cast<u64>(std::max<u32>(t.rrw, 1)) * std::max<u32>(t.rrh, 1) > 16000) t.rrh = std::max<u32>(1, t.rrh / 2);
    }
}

Xfer random_copy() {
    Xfer t;
    t.spsm = psm_random();
    t.dpsm = chance(40) ? t.spsm : psm_random();
    t.sbp = rnd(0, 0x3FFF);
    t.sbw = bw_random();
    t.dbw = chance(50) ? t.sbw : bw_random();
    t.ssax = coordinate();
    t.ssay = coordinate();
    t.dsax = coordinate();
    t.dsay = coordinate();
    size_random(t, false);
    t.dir = rnd(0, 3);
    const u32 o = rnd(0, 99);
    if (o < 30) {
        // overlap: same or near base pointer, a small shift of the position
        t.dbp = chance(60) ? t.sbp : (t.sbp + rnd(0, 6)) & 0x3FFF;
        if (chance(70)) t.dbw = t.sbw;
        if (chance(70)) t.dpsm = t.spsm;
        t.dsax = (t.ssax + rnd(0, 20) + 2048 - 10) & 0x7FF;
        t.dsay = (t.ssay + rnd(0, 20) + 2048 - 10) & 0x7FF;
    } else {
        t.dbp = rnd(0, 0x3FFF);
    }
    return t;
}

Xfer random_read() {
    Xfer t;
    t.xdir = 1;
    t.spsm = psm_random();
    t.sbp = rnd(0, 0x3FFF);
    t.sbw = bw_random();
    t.ssax = coordinate();
    t.ssay = coordinate();
    t.dpsm = rnd(0, 0x3F);   // not used
    t.dbp = rnd(0, 0x3FFF);
    size_random(t, true);
    t.dir = rnd(0, 3);
    return t;
}

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: xcopy_vectors OUT [GROUPS] [SEED]\n");
        return 2;
    }
    const u32 groups = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 2000;
    g_rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 10) : 20261107);
    setenv("PS2_GS", "cpu", 1);  // software GS also in a build with the GPU backend
    ps2::gs::init();
    ps2::gs::render_reset();
    std::FILE *out = std::fopen(argv[1], "w");
    if (!out) {
        std::fprintf(stderr, "xcopy_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    Writer w(out);

    // Directed: overlap in all four DIR settings, all formats (same format, then a change of format)
    const int shifts[][2] = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {3, 2}, {-5, 4}, {4, -3}, {-2, -2}, {0, 0}};
    std::vector<u32> formats(std::begin(kFormats), std::end(kFormats));
    formats.push_back(0x3F);
    for (u32 psm : formats)
        for (u32 dir = 0; dir < 4; ++dir)
            for (const auto &s : shifts) {
                Xfer t;
                t.spsm = t.dpsm = psm;
                t.sbp = t.dbp = 0x10;
                t.sbw = t.dbw = 2;
                t.ssax = 20, t.ssay = 10;
                t.dsax = static_cast<u32>(20 + s[0]), t.dsay = static_cast<u32>(10 + s[1]);
                t.rrw = 40, t.rrh = 20;
                t.dir = dir;
                w.group(t);
            }
    // Directed: a format change with the same memory
    for (u32 sp : formats)
        for (u32 dp : formats) {
            if (sp == dp) continue;
            Xfer t;
            t.spsm = sp, t.dpsm = dp;
            t.sbp = t.dbp = 0x20;
            t.sbw = t.dbw = 3;
            t.ssax = 5, t.ssay = 3;
            t.dsax = 9, t.dsay = 4;
            t.rrw = 13, t.rrh = 9;
            t.dir = rnd(0, 3);
            w.group(t);
            t.dbp = 0x400;   // no overlap
            t.dir = rnd(0, 3);
            w.group(t);
        }
    // Edge cases for each format: 2047, wrap, RRW 0, RRH 0, 1x1, big, RRW 4095, all DIR settings
    for (u32 psm : formats) {
        for (u32 dir = 0; dir < 4; ++dir) {
            Xfer t;
            t.spsm = t.dpsm = psm;
            t.dir = dir;
            auto go = [&](u32 sbp, u32 dbp, u32 bw, u32 sx, u32 sy, u32 dx, u32 dy, u32 rw, u32 rh) {
                t.sbp = sbp, t.dbp = dbp, t.sbw = t.dbw = bw;
                t.ssax = sx, t.ssay = sy, t.dsax = dx, t.dsay = dy, t.rrw = rw, t.rrh = rh;
                w.group(t);
            };
            go(0, 0x800, 1, 0, 0, 0, 0, 1, 1);
            go(0x3FFF, 0x3FFE, 0, 2047, 2047, 2047, 2047, 1, 1);
            go(0x100, 0x800, 1, 2040, 2045, 2043, 2046, 13, 5);     // source and destination wrap
            go(0x100, 0x100, 1, 2040, 2045, 2041, 2046, 13, 5);     // overlap with wrap
            go(0x200, 0x900, 2, 5, 7, 100, 100, 9, 0);              // RRH 0
            go(0x200, 0x900, 2, 5, 7, 100, 100, 0, 9);              // RRW 0
            go(0x200, 0x900, 2, 5, 7, 100, 100, 0, 0);              // both 0
            go(0, 0x1000, 10, 0, 0, 0, 0, 64, 64);                  // 4096 pixels: one chunk
            go(0, 0x1000, 10, 0, 0, 0, 0, 65, 64);                  // more than 4096: chunks
            go(0, 0x1000, 10, 0, 0, 3, 5, 100, 100);                // chunks, overlap not likely
            go(0x10, 0x10, 4, 7, 7, 8, 9, 100, 100);                // chunks and overlap
            go(0x10, 0x10, 4, 7, 9, 8, 7, 4095, 3);                 // RRW 4095
            go(0x10, 0x1000, 4, 0, 0, 0, 0, 4095, 1);               // RRW 4095, x wraps at 2048
        }
    }
    // The TRXDIR values 0 and 3 do not start a copy or a readback
    for (u32 x : {0u, 3u}) {
        Xfer t;
        t.xdir = x;
        t.rrw = 8, t.rrh = 8;
        w.group(t);
    }
    // Directed readbacks: edge cases for each format
    for (u32 psm : formats) {
        Xfer t;
        t.xdir = 1;
        t.spsm = psm;
        auto go = [&](u32 sbp, u32 bw, u32 sx, u32 sy, u32 rw, u32 rh) {
            t.sbp = sbp, t.sbw = bw, t.ssax = sx, t.ssay = sy, t.rrw = rw, t.rrh = rh;
            w.group(t);
        };
        go(0, 1, 0, 0, 1, 1);
        go(0x3FFF, 0, 2047, 2047, 1, 1);
        go(0x100, 1, 2040, 2045, 13, 5);
        go(0x200, 2, 5, 7, 9, 0);
        go(0x200, 2, 5, 7, 0, 9);
        go(0x200, 2, 5, 7, 0, 0);
        go(0x300, 2, 0, 0, 64, 64);
        go(0, 10, 0, 0, 4095, 1);
        for (u32 n = 1; n <= 40; n += 3) go(0x40, 3, 9, 9, n, 1);   // sizes that are not a multiple of a quadword
    }

    u32 made = 0;
    while (made < groups) {
        const bool copy = chance(70);
        if (w.group(copy ? random_copy() : random_read())) ++made;
    }
    std::fclose(out);
    std::printf("xcopy_vectors: %llu groups, %llu copies (%llu with chunks), %llu readbacks, %llu quadwords, %llu changed bytes, "
                "%llu big copies skipped (chunk method differs)\n",
                static_cast<unsigned long long>(w.groups_), static_cast<unsigned long long>(w.copies_), static_cast<unsigned long long>(w.big_),
                static_cast<unsigned long long>(w.reads_), static_cast<unsigned long long>(w.quadwords_),
                static_cast<unsigned long long>(w.changed_), static_cast<unsigned long long>(w.skipped_));
    return 0;
}
