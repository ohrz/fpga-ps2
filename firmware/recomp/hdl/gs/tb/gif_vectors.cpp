// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gif_unpack.vhd from a GS dump (PLAN M5e)
//  File       : gif_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: gif_vectors DUMP STIMULUS EXPECTED [MAX_QWORDS]
//               gif_vectors random:<packets> STIMULUS EXPECTED
//               Replays the GS dump with the CPU GS of ps2-native-recomp, as ps2gsreplay does.
//               random:<packets> makes random GIF packets instead (fixed seed): all PACKED
//               descriptors, ADC, PRE, REGLIST with an odd number of registers, IMAGE, NLOOP 0,
//               the three paths with mixed parts, and GIF resets in the middle of packets
//               (the rest of each cut packet is dropped). The packets draw only points
//               (PRIM type 0) and write only a safe set of registers with A+D (no transfers).
//               A tap backend records the stream:
//                 STIMULUS: "G <path> <hex bits 127..0>" for each GIF quadword, "X" for a GIF reset
//                 EXPECTED: "R <reg> <hex value>" for each GS register write after the GIF unpack
//                           (tap::Backend::reg), "I <hex bits 127..0>" for each image quadword
//               The program stops after the GIF record that passes MAX_QWORDS (default 200000).
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/dump.hpp"
#include "gs/gif.hpp"
#include "gs/gs.hpp"
#include "gs/tap.hpp"

#include <cinttypes>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <random>
#include <set>
#include <string>
#include <vector>

namespace {

void put_qword(std::FILE *f, const std::uint8_t *q) {
    std::uint64_t lo, hi;
    std::memcpy(&lo, q, 8);
    std::memcpy(&hi, q + 8, 8);
    std::fprintf(f, "%016" PRIX64 "%016" PRIX64 "\n", hi, lo);
}

class Recorder final : public ps2::gs::tap::Backend {
public:
    Recorder(std::FILE *stim, std::FILE *exp) : stim_(stim), exp_(exp) {}
    bool wants_registers() const override { return true; }
    void gif(int path, const std::uint8_t *data, std::uint32_t qwc) override {
        for (std::uint32_t i = 0; i < qwc; ++i) {
            std::fprintf(stim_, "G %d ", path);
            put_qword(stim_, data + static_cast<std::size_t>(i) * 16);
        }
        qwords += qwc;
    }
    void read(std::uint32_t) override {}
    void reset(ps2::gs::tap::Reset kind) override {
        if (kind == ps2::gs::tap::Reset::gif) std::fprintf(stim_, "X\n");
    }
    void vsync(const ps2::gs::tap::Vsync &) override {}
    void reg(std::uint32_t reg, std::uint64_t value) override {
        std::fprintf(exp_, "R %02X %016" PRIX64 "\n", reg & 0xFFu, value);
        ++writes;
    }
    void image(const std::uint8_t *data, std::uint32_t qwords_in) override {
        for (std::uint32_t i = 0; i < qwords_in; ++i) {
            std::fprintf(exp_, "I ");
            put_qword(exp_, data + static_cast<std::size_t>(i) * 16);
        }
        images += qwords_in;
    }
    std::uint64_t qwords = 0, writes = 0, images = 0;

private:
    std::FILE *stim_, *exp_;
};

// Random GIF packets of one path, as quadwords (two 64-bit halves: lo, hi)
struct Qword {
    std::uint64_t lo, hi;
};

std::vector<Qword> random_packet(std::mt19937_64 &rng) {
    static const std::uint8_t kSafe[] = {0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x08, 0x0A, 0x0C, 0x0D, 0x14, 0x18, 0x1A, 0x1B,
                                         0x3B, 0x3D, 0x40, 0x42, 0x45, 0x46, 0x47, 0x4C, 0x4E};
    std::vector<Qword> out;
    const std::uint64_t flg = rng() % 5 < 3 ? 0 : rng() % 2 ? 1 : 2 + rng() % 2;
    const std::uint64_t nreg_field = rng() % 16;  // 0 means 16
    const std::uint64_t nreg = nreg_field ? nreg_field : 16;
    const std::uint64_t nloop = rng() % 8 == 0 ? 0 : 1 + rng() % 5;
    const std::uint64_t pre = rng() % 2;
    const std::uint64_t prim = (rng() & 0x7FFu) & ~7ull;  // type 0: points only
    std::uint64_t regs = rng();
    Qword tag{nloop | ((rng() & 1u) << 15) | (pre << 46) | (prim << 47) | (flg << 58) | (nreg_field << 60), regs};
    out.push_back(tag);
    auto desc = [&](std::uint64_t i) { return (regs >> (4 * (i % nreg))) & 0xFu; };
    auto fix = [&](std::uint64_t d, std::uint64_t &lo, std::uint64_t &hi) {
        if (d == 0x0) lo &= ~7ull;   // PRIM: points only
        if (d == 0xE) {              // A+D: a safe register
            const std::uint8_t r = kSafe[rng() % sizeof kSafe];
            hi = (hi & ~0xFFull) | r;
            if (r == 0x00) lo &= ~7ull;
        }
    };
    if (flg == 0) {
        for (std::uint64_t i = 0; i < nloop * nreg; ++i) {
            Qword q{rng(), rng()};
            fix(desc(i), q.lo, q.hi);
            out.push_back(q);
        }
    } else if (flg == 1) {
        const std::uint64_t halves = nloop * nreg;
        for (std::uint64_t i = 0; i < (halves + 1) / 2; ++i) {
            Qword q{rng(), rng()};
            if (desc(2 * i) == 0) q.lo &= ~7ull;
            if (2 * i + 1 < halves && desc(2 * i + 1) == 0) q.hi &= ~7ull;
            out.push_back(q);
        }
    } else {
        for (std::uint64_t i = 0; i < nloop; ++i) out.push_back({rng(), rng()});
    }
    return out;
}

// Sends the packets of the three paths in mixed parts of 1 to 4 quadwords
void random_stream(std::uint32_t packets) {
    std::mt19937_64 rng(20261107);
    std::vector<Qword> queued[4];
    std::set<std::size_t> starts[4];  // index of the tag quadword of each packet
    for (std::uint32_t n = 0; n < packets; ++n) {
        const int path = 1 + static_cast<int>(rng() % 3);
        const auto p = random_packet(rng);
        starts[path].insert(queued[path].size());
        queued[path].insert(queued[path].end(), p.begin(), p.end());
    }
    std::size_t at[4] = {};
    for (;;) {
        int ready[3], count = 0;
        for (int path = 1; path <= 3; ++path)
            if (at[path] < queued[path].size()) ready[count++] = path;
        if (!count) break;
        if (rng() % 8 == 0) {
            // GIF reset in the middle of packets: the rest of each cut packet is lost, the next packet starts clean
            ps2::gif::render_reset();
            for (int p = 1; p <= 3; ++p) {
                while (at[p] < queued[p].size() && !starts[p].count(at[p])) ++at[p];
            }
            continue;
        }
        const int path = ready[rng() % count];
        const std::size_t take = std::min<std::size_t>(1 + rng() % 4, queued[path].size() - at[path]);
        ps2::gif::render(path, reinterpret_cast<const std::uint8_t *>(&queued[path][at[path]]), static_cast<std::uint32_t>(take));
        at[path] += take;
    }
}

}

int main(int argc, char **argv) {
    if (argc < 4) {
        std::fprintf(stderr, "usage: gif_vectors DUMP STIMULUS EXPECTED [MAX_QWORDS]\n");
        return 2;
    }
    const std::uint64_t max_qwords = argc > 4 ? std::strtoull(argv[4], nullptr, 10) : 200000;
    const std::string source = argv[1];
    const bool random = source.rfind("random:", 0) == 0;
    ps2::gs::dump::Reader reader(random ? std::string() : source);
    if (!random && !reader.ok()) {
        std::fprintf(stderr, "gif_vectors: %s\n", reader.error().c_str());
        return 1;
    }
    std::FILE *stim = std::fopen(argv[2], "w"), *exp = std::fopen(argv[3], "w");
    if (!stim || !exp) {
        std::fprintf(stderr, "gif_vectors: cannot write the output files\n");
        return 1;
    }
    ::setenv("PS2_GS", "cpu", 0);
    ::unsetenv("PS2_GS_DUMP");
    ps2::gs::init();
    auto owned = std::make_unique<Recorder>(stim, exp);
    Recorder *rec = owned.get();
    ps2::gs::tap::attach(std::move(owned));
    ps2::gs::render_reset();
    ps2::gif::render_reset();

    std::vector<std::uint8_t> scratch;
    ps2::gs::dump::Reader::Record r;
    if (random) random_stream(static_cast<std::uint32_t>(std::strtoul(source.c_str() + 7, nullptr, 10)));
    while (!random && rec->qwords < max_qwords && reader.next(r)) {
        switch (r.type) {
        case ps2::gs::dump::kGif:
            ps2::gif::render(r.arg, r.payload.data(), static_cast<std::uint32_t>(r.payload.size() / 16));
            break;
        case ps2::gs::dump::kRead: {
            std::uint32_t qw = 0;
            std::memcpy(&qw, r.payload.data(), std::min<std::size_t>(r.payload.size(), 4));
            scratch.resize(static_cast<std::size_t>(qw) * 16);
            ps2::gs::render_read_image(scratch.data(), qw);
            break;
        }
        case ps2::gs::dump::kReset:
            switch (static_cast<ps2::gs::tap::Reset>(r.arg)) {
            case ps2::gs::tap::Reset::gs: ps2::gs::render_reset(); break;
            case ps2::gs::tap::Reset::soft: ps2::gs::soft_reset(); break;
            case ps2::gs::tap::Reset::gif: ps2::gif::render_reset(); break;
            }
            break;
        default: break;
        }
    }
    if (!random && !reader.error().empty()) {
        std::fprintf(stderr, "gif_vectors: %s\n", reader.error().c_str());
        return 1;
    }
    std::printf("gif_vectors: %" PRIu64 " quadwords, %" PRIu64 " register writes, %" PRIu64 " image quadwords\n", rec->qwords, rec->writes, rec->images);
    ps2::gs::tap::attach(nullptr);
    std::fclose(stim);
    std::fclose(exp);
    return rec->qwords ? 0 : 1;
}
