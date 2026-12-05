// ----------------------------------------------------------------------------------
//  Title      : Picture from the memory dump of gs_core_tb (PLAN M5f)
//  File       : core_picture.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: core_picture STIMULUS MEMORY OUT.ppm
//               Loads the words of MEMORY (gs_core_tb output: "<word address> <data>" in hex)
//               into the GS memory of the runtime. Reads the display registers from the V line
//               of STIMULUS. Makes the picture with ps2::gs::display and writes the PPM file
//               in the format of ps2gsreplay (the same as the live pictures of ps2run).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"
#include "hw.hpp"
#include "ps2/os.hpp"
#include "ps2/system.hpp"

#include <cinttypes>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

int main(int argc, char **argv) {
    if (argc < 4) {
        std::fprintf(stderr, "usage: core_picture STIMULUS MEMORY OUT.ppm\n");
        return 2;
    }
    std::FILE *st = std::fopen(argv[1], "r");
    if (!st) { std::fprintf(stderr, "core_picture: cannot open %s\n", argv[1]); return 1; }
    char line[512];
    unsigned long long f[7] = {};
    unsigned crt = 0, pal = 0;
    bool found = false;
    while (std::fgets(line, sizeof line, st))
        if (line[0] == 'V' && std::sscanf(line + 1, "%llx %llx %llx %llx %llx %llx %llx %x %x", &f[0], &f[1], &f[2], &f[3], &f[4], &f[5], &f[6], &crt, &pal) == 9) found = true;
    std::fclose(st);
    if (!found) { std::fprintf(stderr, "core_picture: no V line\n"); return 1; }

    ::setenv("PS2_GS", "cpu", 0);
    ::unsetenv("PS2_GS_DUMP");
    ps2::gs::init();
    std::uint8_t *mem = ps2::gs::memory();
    std::memset(mem, 0, ps2::gs::kMemorySize);
    std::FILE *m = std::fopen(argv[2], "r");
    if (!m) { std::fprintf(stderr, "core_picture: cannot open %s\n", argv[2]); return 1; }
    unsigned a, d;
    std::uint64_t words = 0;
    while (std::fscanf(m, "%x %x", &a, &d) == 2) {
        if (a >= ps2::gs::kMemorySize / 4) { std::fprintf(stderr, "core_picture: bad address\n"); return 1; }
        std::memcpy(mem + 4ull * a, &d, 4);
        ++words;
    }
    std::fclose(m);

    ps2::gs::DisplayRegs regs{f[1], f[2], {f[3], f[4]}, {f[5], f[6]}};
    ps2::hw::gs_set_crt(regs.smode2 & 1u, crt, (regs.smode2 >> 1) & 1u);  // as ps2gsreplay does
    ps2::g_options.pal = pal != 0;
    std::vector<std::uint32_t> rgba;
    std::uint32_t w = 0, h = 0;
    if (!ps2::gs::display(regs, rgba, w, h)) { std::fprintf(stderr, "core_picture: no picture\n"); return 1; }
    std::FILE *o = std::fopen(argv[3], "wb");
    if (!o) return 1;
    std::fprintf(o, "P6\n%u %u\n255\n", w, h);
    for (std::uint32_t p : rgba) {
        const std::uint8_t px[3] = {static_cast<std::uint8_t>(p), static_cast<std::uint8_t>(p >> 8), static_cast<std::uint8_t>(p >> 16)};
        std::fwrite(px, 1, 3, o);
    }
    std::fclose(o);
    std::printf("core_picture: %" PRIu64 " words, picture %ux%u\n", words, w, h);
    return 0;
}
