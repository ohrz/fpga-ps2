// ----------------------------------------------------------------------------------
//  Title      : Unit test of the FPGA GS backend with the register model
//  File       : test_fpga_backend.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-08
//  License    : MIT
// ----------------------------------------------------------------------------------
//  Description: test_fpga_backend <scratch folder>
//               Build (x86-64, selfcheck.sh step 9; the runtime of the fork built with
//               PS2_GS_FPGA_DIR, FLOW=recomp make relink):
//                 clang++-18 -std=gnu++20 -O1 -DPS2_GS_FPGA -I<fork>/runtime/src/gs
//                   -I<fork>/runtime/src -isystem <fork>/runtime/include test_fpga_backend.cpp
//                   <x86 build>/libps2runtime.a -ldl -lpthread -lm
//               The homebrew dumps have no path interleave, no TRXDIR 1, no TRXDIR 2 and no
//               saved state. This test gives these cases to the backend (tap::make_fpga with
//               PS2_GS_FPGA_MODEL) and checks the ring content of the model dump and
//               gs::memory(). One PASS or FAIL line for each check. Exit code 0: all PASS.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "dump.hpp"
#include "gif.hpp"
#include "gs.hpp"
#include "tap.hpp"

#include <fcntl.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

using namespace ps2::gs;

namespace {

int g_fail = 0;
std::string g_dir;

void check(bool ok, const char *what) {
    std::printf("%s %s\n", ok ? "PASS" : "FAIL", what);
    if (!ok) ++g_fail;
}

struct Qw {
    std::uint64_t d0, d1;
};
Qw tag(std::uint64_t nloop, std::uint64_t flg, std::uint64_t nreg, std::uint64_t regs, bool eop = true) {
    return {nloop | (eop ? 1ull << 15 : 0) | (flg << 58) | (nreg << 60), regs};
}
Qw ad(std::uint64_t reg, std::uint64_t value) { return {value, reg}; }

void gif(tap::Backend &b, int path, const std::vector<Qw> &q) {
    b.gif(path, reinterpret_cast<const std::uint8_t *>(q.data()), static_cast<std::uint32_t>(q.size()));
}

// The GIF payload of a model dump as quadwords, and the vsync records
struct Out {
    std::vector<Qw> ring;
    std::vector<tap::Vsync> vsync;
    int resets = 0;
};
Out read_dump(const std::string &path) {
    Out o;
    dump::Reader r(path);
    dump::Reader::Record rec;
    while (r.next(rec)) {
        if (rec.type == dump::kGif) {
            const std::size_t n = rec.payload.size() / 16;
            const std::size_t at = o.ring.size();
            o.ring.resize(at + n);
            std::memcpy(o.ring.data() + at, rec.payload.data(), n * 16);
        } else if (rec.type == dump::kVsync) {
            o.vsync.push_back(dump::Reader::vsync(rec));
        } else if (rec.type == dump::kReset) {
            ++o.resets;
        }
    }
    return o;
}

bool same(const std::vector<Qw> &a, std::size_t at, const std::vector<Qw> &b) {
    if (at + b.size() > a.size()) return false;
    return std::memcmp(a.data() + at, b.data(), b.size() * 16) == 0;
}

std::unique_ptr<tap::Backend> make(const char *name, bool mirror) {
    const std::string path = g_dir + "/" + name + ".dump";
    setenv("PS2_GS_FPGA_MODEL", path.c_str(), 1);
    return tap::make_fpga(mirror);
}

std::uint32_t pattern(std::uint32_t i) { return 0xA5000000u ^ (i * 2654435761u); }

}  // namespace

int main(int argc, char **argv) {
    if (argc != 2) {
        std::fprintf(stderr, "usage: test_fpga_backend <scratch folder>\n");
        return 2;
    }
    g_dir = argv[1];
    setenv("PS2_GS_FPGA_CLEAR", "0", 1);
    unsetenv("PS2_GS");
    unsetenv("PS2_GS_DUMP");
    init();  // swizzle tables; no backend is attached (PS2_GS is not set)

    // GS memory of the model: a known pattern
    const std::string mem_path = g_dir + "/pattern.bin";
    {
        std::vector<std::uint32_t> words(kMemorySize / 4);
        for (std::uint32_t i = 0; i < words.size(); ++i) words[i] = pattern(i);
        std::FILE *f = std::fopen(mem_path.c_str(), "wb");
        std::fwrite(words.data(), 4, words.size(), f);
        std::fclose(f);
    }
    setenv("PS2_GS_FPGA_MODEL_MEM", mem_path.c_str(), 1);

    // 1. Path interleave: path 3 waits until the open tag of path 2 is complete
    {
        auto b = make("interleave", false);
        check(b != nullptr, "1 backend with the model opens");
        if (!b) return 1;
        check(b->draws(), "1 PS2_GS=fpga: the backend draws");
        gif(*b, 2, {tag(2, 0, 1, 0xE), ad(0x3F, 0)});
        gif(*b, 3, {tag(1, 0, 1, 0xE), ad(0x3F, 1)});
        gif(*b, 2, {ad(0x3F, 2)});
        b.reset();
        const Out o = read_dump(g_dir + "/interleave.dump");
        check(o.ring.size() == 5 && same(o.ring, 0, {tag(2, 0, 1, 0xE), ad(0x3F, 0), ad(0x3F, 2), tag(1, 0, 1, 0xE), ad(0x3F, 1)}),
              "1 ring order: the path 2 tag is complete before the path 3 tag");
    }

    // 2. TRXDIR 1 (draws): the source range is in gs::memory() after the TRXDIR quadword, the rest is not touched
    {
        std::memset(memory(), 0, kMemorySize);
        auto b = make("read", false);
        const std::uint64_t buf = 64u | (1ull << 16);  // SBP 64 (byte 0x4000, page 2), SBW 1, PSMCT32
        gif(*b, 3, {tag(5, 0, 1, 0xE), ad(0x50, buf), ad(0x51, 0), ad(0x52, 64u | (32ull << 32)), ad(0x53, 1), ad(0x3F, 0)});
        bool in = true, out = true;
        const std::uint32_t *m = reinterpret_cast<const std::uint32_t *>(memory());
        for (std::uint32_t i = 0x4000 / 4; i < 0x6000 / 4; ++i) in = in && m[i] == pattern(i);
        for (std::uint32_t i = 0; i < 0x4000 / 4; ++i) out = out && m[i] == 0;
        for (std::uint32_t i = 0x6000 / 4; i < 0x10000 / 4; ++i) out = out && m[i] == 0;
        check(in, "2 TRXDIR 1: page 2 of the FPGA memory is in gs::memory()");
        check(out, "2 TRXDIR 1: the pages around it are not touched");
        b.reset();
        const Out o = read_dump(g_dir + "/read.dump");
        check(o.ring.size() == 6, "2 TRXDIR 1: the ring has the packet and nothing more");
    }

    // 3. TRXDIR 2 (draws): copy of page 2 to page 5, the upload comes after the end of the tag
    {
        std::memset(memory(), 0, kMemorySize);
        auto b = make("copy", false);
        const std::uint64_t buf = 64u | (1ull << 16) | (160ull << 32) | (1ull << 48);  // page 2 to page 5, PSMCT32, BW 1
        const std::uint64_t pos = 0, reg = 64u | (32ull << 32);
        const std::vector<Qw> packet = {tag(5, 0, 1, 0xE), ad(0x50, buf), ad(0x51, pos), ad(0x52, reg), ad(0x53, 2), ad(0x3F, 7)};
        gif(*b, 3, packet);
        b.reset();
        const Out o = read_dump(g_dir + "/copy.dump");
        const std::size_t up = packet.size();
        const std::vector<Qw> head = {tag(4, 0, 1, 0xE), ad(0x50, (160ull << 32) | (1ull << 48)), ad(0x51, 0), ad(0x52, 64u | (32ull << 32)), ad(0x53, 0),
                                      tag(512, 2, 0, 0)};
        check(same(o.ring, 0, packet), "3 TRXDIR 2: the packet with TEXFLUSH after TRXDIR goes first, complete");
        check(same(o.ring, up, head), "3 TRXDIR 2: then the IMAGE transfer of page 5 (DBP 160, DBW 1, 64 x 32)");
        bool data = o.ring.size() >= up + 6 + 512;
        for (std::uint32_t y = 0; data && y < 32; ++y)
            for (std::uint32_t x = 0; x < 64; ++x) {
                std::uint32_t v;
                std::memcpy(&v, reinterpret_cast<const std::uint8_t *>(o.ring.data() + up + 6) + (y * 64 + x) * 4, 4);
                data = data && v == pattern(address32(64, 1, x, y) / 4);
            }
        check(data, "3 TRXDIR 2: the IMAGE data is the source page in PSMCT32 order");
        check(same(o.ring, up + 6 + 512, {tag(3, 0, 1, 0xE), ad(0x50, buf), ad(0x51, pos), ad(0x52, reg)}) && o.ring.size() == up + 6 + 512 + 4,
              "3 TRXDIR 2: then BITBLTBUF, TRXPOS and TRXREG of the stream again");
        check(std::memcmp(memory() + 0xA000, memory() + 0x4000, 0x2000) == 0, "3 TRXDIR 2: gs::memory() page 5 is a copy of page 2");
    }

    // 4. TRXDIR 2 (fpga-mirror): the upload waits for the next call (the CPU GS makes the copy)
    {
        auto b = make("mirror", true);
        check(!b->draws(), "4 PS2_GS=fpga-mirror: the CPU GS draws");
        const std::uint64_t buf = 64u | (1ull << 16) | (160ull << 32) | (1ull << 48);
        gif(*b, 3, {tag(4, 0, 1, 0xE), ad(0x50, buf), ad(0x51, 0), ad(0x52, 64u | (32ull << 32)), ad(0x53, 2)});
        gif(*b, 3, {tag(1, 0, 1, 0xE), ad(0x3F, 9)});
        b.reset();
        const Out o = read_dump(g_dir + "/mirror.dump");
        check(o.ring.size() == 5 + 6 + 512 + 4 + 2, "4 mirror: packet, upload, register restore, next packet");
        check(same(o.ring, 5, {tag(4, 0, 1, 0xE)}) && same(o.ring, 5 + 6 + 512 + 4, {tag(1, 0, 1, 0xE), ad(0x3F, 9)}),
              "4 mirror: the upload is in front of the next packet");
    }

    // 5. GIF reset with an open tag: the walkers forget the tag, nothing waits
    {
        auto b = make("gifreset", false);
        gif(*b, 2, {tag(3, 0, 1, 0xE), ad(0x3F, 0)});
        b->reset(tap::Reset::gif);
        gif(*b, 3, {tag(1, 0, 1, 0xE), ad(0x3F, 1)});
        b.reset();
        const Out o = read_dump(g_dir + "/gifreset.dump");
        check(o.ring.size() == 4, "5 GIF reset: path 3 data goes into the ring (the FPGA has no GIF reset: see the message)");
    }

    // 6. Saved state: all 512 pages and one register packet
    {
        g_state.ctx[0].tex0 = 0xE000000000000123ull;  // CLD 7 must not go out
        auto b = make("state", false);
        b->state_loaded();
        b.reset();
        const Out o = read_dump(g_dir + "/state.dump");
        const std::size_t pages = 512 * (6 + 512);
        bool ok = o.ring.size() > pages;
        std::uint64_t nloop = ok ? (o.ring[pages].d0 & 0x7FFF) : 0;
        ok = ok && o.ring.size() == pages + 1 + nloop;
        bool tex0 = false;
        for (std::size_t i = pages + 1; ok && i < o.ring.size(); ++i)
            if (o.ring[i].d1 == 0x06) tex0 = o.ring[i].d0 == 0x0000000000000123ull;
        check(ok, "6 saved state: 512 page uploads and one A+D packet");
        check(tex0, "6 saved state: TEX0_1 without CLD");
        g_state.ctx[0].tex0 = 0;
    }

    // 7. Vsync: one VSYNC record with the values of the call, after the GIF data
    {
        auto b = make("vsync", false);
        gif(*b, 3, {tag(1, 0, 1, 0xE), ad(0x3F, 1)});
        tap::Vsync v{};
        v.frame = 42;
        v.regs.pmode = 0x66;
        v.regs.smode2 = 1;
        v.regs.dispfb[1] = 0x1400;
        v.regs.display[1] = 0x1DF9FF0182268Cull;
        v.crt_mode = 2;
        b->vsync(v);
        b->vsync(v);
        b.reset();
        const Out o = read_dump(g_dir + "/vsync.dump");
        check(o.vsync.size() == 2 && o.vsync[0].frame == 42 && o.vsync[0].regs.display[1] == v.regs.display[1] && o.vsync[0].crt_mode == 2,
              "7 vsync: the records have the values of the call");
    }

    // 8. Round trip of the page upload through the CPU GS: the IMAGE transfers of a saved state give the same 4 MiB
    {
        std::FILE *f = std::fopen(mem_path.c_str(), "rb");
        const bool got = f && std::fread(memory(), 1, kMemorySize, f) == kMemorySize;
        if (f) std::fclose(f);
        auto b = make("roundtrip", false);
        b->state_loaded();
        b.reset();
        const Out o = read_dump(g_dir + "/roundtrip.dump");
        std::memset(memory(), 0, kMemorySize);
        ps2::gif::render_reset();
        ps2::gif::render(3, reinterpret_cast<const std::uint8_t *>(o.ring.data()), static_cast<std::uint32_t>(o.ring.size()));
        bool equal = got;
        const std::uint32_t *m = reinterpret_cast<const std::uint32_t *>(memory());
        for (std::uint32_t i = 0; equal && i < kMemorySize / 4; ++i) equal = m[i] == pattern(i);
        check(equal, "8 page upload: the CPU GS that gets the upload stream has the same 4 MiB");
    }

    // 9. Fallback: the ring does not move. After the timeout the CPU GS draws again, with the DDR content in gs::memory()
    {
        std::memset(memory(), 0, kMemorySize);
        setenv("PS2_GS_FPGA_MODEL_STUCK", "1", 1);
        auto b = make("stuck", false);
        unsetenv("PS2_GS_FPGA_MODEL_STUCK");
        tap::attach(std::move(b));
        check(tap::g_backend_draws, "9 attach: the CPU GS does not draw");
        std::vector<Qw> big(1u << 16, Qw{0, 0});  // more than the ring holds
        big[0] = tag(0x7FFF, 2, 0, 0);
        tap::backend()->gif(3, reinterpret_cast<const std::uint8_t *>(big.data()), static_cast<std::uint32_t>(big.size()));
        check(!tap::g_backend_draws, "9 ring full for 2 s: the CPU GS draws again");
        check(reinterpret_cast<const std::uint32_t *>(memory())[100] == pattern(100), "9 fallback: gs::memory() has the DDR content");
        tap::backend()->gif(3, reinterpret_cast<const std::uint8_t *>(big.data()), 1);  // no second wait, no crash
        tap::attach(nullptr);
    }

    // 10. CORE_STATUS report at the end of a run (PLAN O24): the backend writes the sticky flags of gs_core to stderr
    {
        auto report = [](const char *flags) {
            if (flags) setenv("PS2_GS_FPGA_MODEL_CORE_FLAGS", flags, 1);
            auto b = make("core", false);
            unsetenv("PS2_GS_FPGA_MODEL_CORE_FLAGS");
            const std::string path = g_dir + "/core.txt";
            std::fflush(stderr);
            const int saved = dup(2);
            const int fd = open(path.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
            dup2(fd, 2);
            close(fd);
            b.reset();
            std::fflush(stderr);
            dup2(saved, 2);
            close(saved);
            std::string text;
            if (std::FILE *f = std::fopen(path.c_str(), "r")) {
                char line[512];
                while (std::fgets(line, sizeof line, f))
                    if (std::strstr(line, "CORE_STATUS")) text = line;
                std::fclose(f);
            }
            return text;
        };
        check(report(nullptr).find("CORE_STATUS 0x80010000: flags 0x0000 (none)\n") != std::string::npos,
              "10 CORE_STATUS: no flag gives 'none'");
        check(report("128").find("flags 0x0080 (7 TRXDIR 1 or 2)\n") != std::string::npos, "10 CORE_STATUS: flag 7 alone is normal");
        const std::string two = report("0x0404");
        check(two.find("flags 0x0404 (2 FGE, 10 latency of gs_pixel), the picture can differ from the CPU GS") != std::string::npos,
              "10 CORE_STATUS: flags 2 and 10 with their names and the warning");
    }

    std::printf("RESULT %s (%d failures)\n", g_fail ? "FAIL" : "PASS", g_fail);
    return g_fail ? 1 : 0;
}
