// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_xfer.vhd from the CPU GS of ps2-native-recomp
//  File       : xfer_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: xfer_vectors OUT [GROUPS] [SEED]
//               Sends transfers from the host to the local memory (TRXDIR 0) to the
//               CPU GS with gs::write (0x50 to 0x54) and gs::write_image. Before each
//               group, the memory contains a known pattern (function pattern). After
//               each group, the file gets each byte that is not equal to the pattern.
//               Then the program writes the pattern again.
//               First a fixed list of edge cases for each format, then GROUPS random
//               groups (default 1500). A group has one to three transfers.
//
//  File format (one record on each line, numbers decimal, hex without 0x):
//    T <bitbltbuf> <trxpos> <trxreg> <dir>   registers (16 hex digits each), then the
//                                            TRXDIR write with XDIR = dir (0 to 3).
//                                            XDIR 2 always has RRW 0 or RRH 0: the copy of the
//                                            CPU GS changes no memory
//    Q <data>     one quadword (32 hex digits, byte 15 first), gs::write_image
//    H <data>     one 64-bit HWREG write (16 hex digits), gs::write(0x54)
//    E <busy> <done> <pixels> <count>
//                 end of the group. busy: 1 if a transfer is still active (RRW 0 or
//                 not sufficient data). done: number of transfers that ended in this
//                 group. pixels: number of pixel writes in this group.
//                 Then <count> lines follow:
//    M <address> <value>   expected byte (address 0 to 4194303, value 0 to 255)
//  The pattern: (a mod 256) * 37 + ((a / 256) mod 256) * 101 + (a / 65536) * 59 + 90,
//  modulo 256. gs_xfer_tb.vhd has the same function.
//  busy, done and pixels come from a model in this program (class Model), not from
//  the CPU GS. The memory result comes from the CPU GS.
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

u8 pattern(u32 a) { return static_cast<u8>(((a & 255u) * 37u + ((a >> 8) & 255u) * 101u + (a >> 16) * 59u + 90u) & 255u); }

const u32 kFormats[] = {0x00, 0x01, 0x02, 0x0A, 0x13, 0x14, 0x1B, 0x24, 0x2C, 0x30, 0x31, 0x32, 0x3A};
const u32 kUnknown[] = {0x03, 0x12, 0x3F};  // not a GS format: the CPU GS uses PSMCT32

// bits_per_pixel of gs.cpp
u32 bits_of(u32 psm) {
    switch (psm) {
    case 0x01: case 0x31: return 24;
    case 0x02: case 0x0A: case 0x32: case 0x3A: return 16;
    case 0x13: case 0x1B: return 8;
    case 0x14: case 0x24: case 0x2C: return 4;
    default: return 32;
    }
}

struct Transfer {
    u32 psm = 0, dbp = 0, dbw = 1, dsax = 0, dsay = 0, rrw = 1, rrh = 1, dir = 0;
    u64 bytes = 0;    // data after the TRXDIR write
    bool half = false; // some chunks as 64-bit HWREG writes
};

// The expected transfer state (the same rules as transfer_pixel and feed_image)
struct Model {
    bool active = false;
    u32 bits = 32, carry = 0;
    u64 remaining = 0;
    bool writes = false;
};

class Writer {
public:
    explicit Writer(std::FILE *out) : out_(out), mem_(ps2::gs::memory()), pat_(kMem) {
        for (u32 a = 0; a < kMem; ++a) pat_[a] = pattern(a);
        std::memcpy(mem_, pat_.data(), kMem);
    }

    void start(u64 buf, u64 pos, u64 reg, u32 dir) {
        ps2::gs::write(0x50, buf);
        ps2::gs::write(0x51, pos);
        ps2::gs::write(0x52, reg);
        ps2::gs::write(0x53, dir);
        std::fprintf(out_, "T %016llX %016llX %016llX %u\n", static_cast<unsigned long long>(buf), static_cast<unsigned long long>(pos),
                     static_cast<unsigned long long>(reg), dir);
        const u32 psm = static_cast<u32>(buf >> 56) & 0x3Fu, rrw = static_cast<u32>(reg) & 0xFFFu, rrh = static_cast<u32>(reg >> 32) & 0xFFFu;
        model_ = Model{};
        if ((dir & 3u) == 0) {
            model_.active = true;
            model_.bits = bits_of(psm);
            model_.writes = rrw != 0;
            model_.remaining = static_cast<u64>(rrw) * std::max<u32>(rrh, 1);
        }
        ++transfers_;
    }

    void data(const u8 *d, u32 bytes) {
        if (bytes == 16) {
            ps2::gs::write_image(d, 1);
            std::fprintf(out_, "Q ");
            for (int i = 15; i >= 0; --i) std::fprintf(out_, "%02X", d[i]);
            std::fprintf(out_, "\n");
        } else {
            u64 v;
            std::memcpy(&v, d, 8);
            ps2::gs::write(0x54, v);
            std::fprintf(out_, "H %016llX\n", static_cast<unsigned long long>(v));
        }
        if (!model_.active) return;
        u64 px;
        if (model_.bits == 24) {
            model_.carry += bytes;
            px = model_.carry / 3;
            model_.carry %= 3;
        } else {
            px = static_cast<u64>(bytes) * 8 / model_.bits;
        }
        if (!model_.writes) return;
        const u64 take = std::min(px, model_.remaining);
        pixels_ += take;
        model_.remaining -= take;
        if (!model_.remaining) {
            model_.active = false;
            ++done_;
        }
    }

    void end() {
        std::vector<u32> changed;
        for (u32 a = 0; a < kMem; a += 64)
            if (std::memcmp(mem_ + a, pat_.data() + a, 64) != 0)
                for (u32 i = a; i < a + 64; ++i)
                    if (mem_[i] != pat_[i]) changed.push_back(i);
        std::fprintf(out_, "E %d %u %llu %zu\n", model_.active ? 1 : 0, done_, static_cast<unsigned long long>(pixels_), changed.size());
        for (u32 a : changed) {
            std::fprintf(out_, "M %u %u\n", a, mem_[a]);
            mem_[a] = pat_[a];
        }
        total_pixels_ += pixels_;
        total_changed_ += changed.size();
        ++groups_;
        done_ = 0;
        pixels_ = 0;
    }

    u64 groups_ = 0, transfers_ = 0, total_pixels_ = 0, total_changed_ = 0;

private:
    std::FILE *out_;
    u8 *mem_;
    std::vector<u8> pat_;
    Model model_;
    u32 done_ = 0;
    u64 pixels_ = 0;
};

std::mt19937_64 g_rng;

u32 rnd(u32 lo, u32 hi) { return std::uniform_int_distribution<u32>(lo, hi)(g_rng); }
bool chance(u32 percent) { return rnd(0, 99) < percent; }

// Register values with random bits outside the fields that the CPU GS reads
void registers(const Transfer &t, u64 &buf, u64 &pos, u64 &reg) {
    buf = g_rng();
    buf &= ~((0x3FFFull << 32) | (0x3Full << 48) | (0x3Full << 56));
    buf |= static_cast<u64>(t.dbp) << 32 | static_cast<u64>(t.dbw) << 48 | static_cast<u64>(t.psm) << 56;
    pos = g_rng();
    pos &= ~((0x7FFull << 32) | (0x7FFull << 48));
    pos |= static_cast<u64>(t.dsax) << 32 | static_cast<u64>(t.dsay) << 48;
    reg = g_rng();
    reg &= ~(0xFFFull | (0xFFFull << 32));
    reg |= static_cast<u64>(t.rrw) | static_cast<u64>(t.rrh) << 32;
}

// The registers, the TRXDIR write, then t.bytes random data bytes (rounded up to 8 or 16)
void send(Writer &w, const Transfer &t) {
    u64 buf, pos, reg;
    registers(t, buf, pos, reg);
    w.start(buf, pos, reg, t.dir);
    u64 left = t.half ? (t.bytes + 7) / 8 * 8 : (t.bytes + 15) / 16 * 16;
    u8 d[16];
    while (left) {
        const u32 n = (t.half && (left == 8 || chance(40))) ? 8 : 16;
        for (u32 i = 0; i < n; ++i) d[i] = static_cast<u8>(g_rng());
        w.data(d, n);
        left -= n;
    }
}

u64 needed(const Transfer &t) {
    const u64 px = static_cast<u64>(t.rrw) * std::max<u32>(t.rrh, 1);
    return (px * bits_of(t.psm) + 7) / 8;
}

u32 coordinate() {
    const u32 r = rnd(0, 99);
    if (r < 15) return rnd(2040, 2047);
    if (r < 25) return 0;
    return rnd(0, 2047);
}

Transfer random_transfer() {
    Transfer t;
    t.psm = chance(95) ? kFormats[rnd(0, 12)] : kUnknown[rnd(0, 2)];
    t.dbp = rnd(0, 0x3FFF);
    const u32 b = rnd(0, 99);
    t.dbw = b < 30 ? rnd(0, 4) : b < 40 ? 63 : rnd(0, 63);
    t.dsax = coordinate();
    t.dsay = coordinate();
    const u32 s = rnd(0, 99);
    if (s < 10) { t.rrw = 1; t.rrh = 1; }
    else if (s < 13) { t.rrw = 0; t.rrh = rnd(0, 10); }
    else if (s < 16) { t.rrw = rnd(1, 40); t.rrh = 0; }
    else if (s < 76) { t.rrw = rnd(1, 40); t.rrh = rnd(1, 40); }
    else if (s < 91) { t.rrw = rnd(41, 600); t.rrh = rnd(1, 4); }
    else { t.rrw = rnd(1, 64); t.rrh = rnd(1, 64); }
    if (s >= 91 && chance(20)) t.rrw = rnd(2000, 4095), t.rrh = 1;  // wraps at x 2048
    // PSMT4 with DSAX and RRW multiples of 32: the group mode of gs_xfer (generic GROUP4, KNOWLEDGE K188)
    if (chance(12)) t.psm = 0x14, t.dsax = 32 * rnd(0, 63), t.rrw = 32 * rnd(1, 8), t.rrh = rnd(0, 20);
    t.dir = chance(90) ? 0 : 1 + rnd(0, 2);
    // TRXDIR 2 is a local copy in the CPU GS. A copy with RRW 0 or RRH 0 changes no memory (K49), thus the
    // expected memory stays the same. gs_xfer must stop and must not take the data that follows.
    if (t.dir == 2) {
        if (chance(50)) t.rrw = 0, t.rrh = rnd(0, 10);
        else t.rrw = rnd(1, 40), t.rrh = 0;
    }
    t.half = chance(25);
    const u64 need = needed(t);
    const u32 m = rnd(0, 99);
    if (t.dir != 0 || t.rrw == 0) t.bytes = rnd(0, 48);
    else if (m < 70) t.bytes = need;
    else if (m < 85) t.bytes = need + rnd(1, 48);
    else t.bytes = need ? rnd(0, static_cast<u32>(need - 1)) : 0;
    return t;
}

void loose_data(Writer &w, u32 bytes) {
    u8 d[16];
    for (u32 left = bytes; left; left -= 16) {
        for (u8 &v : d) v = static_cast<u8>(g_rng());
        w.data(d, 16);
    }
}

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: xfer_vectors OUT [GROUPS] [SEED]\n");
        return 2;
    }
    const u32 groups = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 1500;
    g_rng.seed(argc > 3 ? std::strtoull(argv[3], nullptr, 10) : 20261107);
    setenv("PS2_GS", "cpu", 1);  // software GS also in a build with the GPU backend
    ps2::gs::init();
    ps2::gs::render_reset();
    std::FILE *out = std::fopen(argv[1], "w");
    if (!out) {
        std::fprintf(stderr, "xfer_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    Writer w(out);

    // Edge cases for each format (and one unknown format)
    std::vector<u32> formats(std::begin(kFormats), std::end(kFormats));
    formats.push_back(0x3F);
    for (u32 psm : formats) {
        auto one = [&](u32 dbp, u32 dbw, u32 dsax, u32 dsay, u32 rrw, u32 rrh, int extra, bool half) {
            Transfer t;
            t.psm = psm, t.dbp = dbp, t.dbw = dbw, t.dsax = dsax, t.dsay = dsay, t.rrw = rrw, t.rrh = rrh, t.half = half;
            t.bytes = static_cast<u64>(std::max<long long>(0, static_cast<long long>(needed(t)) + extra));
            send(w, t);
            w.end();
        };
        one(0, 1, 0, 0, 1, 1, 0, false);           // 1x1 at the origin
        one(0x3FFF, 0, 2047, 2047, 1, 1, 0, false); // 1x1 at the last position, BW 0, BP at the end
        one(0x100, 1, 2040, 2045, 13, 5, 0, false); // wraps in x and y
        one(0x200, 3, 5, 7, 7, 3, 0, true);         // width 7, HWREG writes
        one(0x300, 2, 0, 0, 9, 0, 0, false);        // RRH 0: one row
        one(0x400, 2, 0, 0, 0, 3, 32, false);       // RRW 0: no pixel, the transfer stays active
        one(0x500, 4, 100, 3, 11, 2, 48, false);    // data after the end of the rectangle
        one(0x600, 4, 30, 40, 5, 5, -7, false);     // not sufficient data
        one(0, 10, 0, 0, 4095, 1, 0, false);        // RRW 4095: x wraps at 2048
        one(0, 2, 0, 0, 64, 64, 0, false);          // 4096 pixels (throughput)
    }
    // Group with three transfers: a part pixel of PSMCT24, a restart, a stop with XDIR 1
    {
        Transfer a;
        a.psm = 0x01, a.dbp = 0x40, a.dbw = 1, a.rrw = 8, a.rrh = 8, a.bytes = 16;
        Transfer b = a;
        b.dsax = 3, b.bytes = 32, b.half = true;
        Transfer c = a;
        c.dir = 1, c.bytes = 32;
        send(w, a);
        send(w, b);
        send(w, c);
        w.end();
        // a stop with XDIR 2 (a copy of 0 pixels in the CPU GS): the data after it is not a transfer
        for (u32 psm : {0x00u, 0x01u, 0x14u}) {
            Transfer e = a, f = a;
            e.psm = f.psm = psm, e.rrw = 0, e.rrh = 4, e.dir = 2, e.bytes = 48;
            f.dir = 2, f.rrw = 6, f.rrh = 0, f.bytes = 32, f.half = true;
            send(w, a);
            send(w, e);
            w.end();
            send(w, a);
            send(w, f);
            w.end();
        }
        // data with no transfer, then a new transfer, then data in the next group
        loose_data(w, 32);
        Transfer d;
        d.psm = 0x14, d.dbp = 0x80, d.dbw = 2, d.rrw = 40, d.rrh = 4, d.bytes = 32;
        send(w, d);
        w.end();
        loose_data(w, 64);
        w.end();
    }

    for (u32 g = 0; g < groups; ++g) {
        if (chance(10)) loose_data(w, 16 * rnd(1, 3));  // data before the first TRXDIR write
        const u32 n = chance(75) ? 1 : rnd(2, 3);
        for (u32 i = 0; i < n; ++i) send(w, random_transfer());
        w.end();
    }
    std::fclose(out);
    std::printf("xfer_vectors: %llu groups, %llu transfers, %llu pixels, %llu changed bytes\n", static_cast<unsigned long long>(w.groups_),
                static_cast<unsigned long long>(w.transfers_), static_cast<unsigned long long>(w.total_pixels_),
                static_cast<unsigned long long>(w.total_changed_));
    return 0;
}
