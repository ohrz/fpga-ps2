// ----------------------------------------------------------------------------------
//  Title      : Stimulus file for gs_core_tb from a GS dump (PLAN M5f)
//  File       : core_stimulus.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: core_stimulus DUMP STIMULUS FRAME
//               Reads the records of the GS dump up to the VSYNC record of frame FRAME.
//               Lines of the STIMULUS file:
//                 G <path> <32 hex digits>   one GIF quadword (bits 127..0)
//                 X                          GIF reset
//                 Z <kind>                   GS reset (0) or CSR soft reset (1)
//                 R <quadwords>              read of GS memory (gs_core does not support it)
//                 V <frame> <pmode> <smode2> <dispfb1> <dispfb2> <display1> <display2> <crt_mode> <pal>
//                                            the VSYNC record of FRAME (hex, the last line)
//               It does not use the runtime library: only the dump format of docs/gs-dump.md.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

int main(int argc, char **argv) {
    if (argc < 4) {
        std::fprintf(stderr, "usage: core_stimulus DUMP STIMULUS FRAME\n");
        return 2;
    }
    const std::uint64_t want = std::strtoull(argv[3], nullptr, 10);
    std::FILE *in = std::fopen(argv[1], "rb"), *out = std::fopen(argv[2], "w");
    if (!in || !out) {
        std::fprintf(stderr, "core_stimulus: cannot open the files\n");
        return 1;
    }
    std::uint8_t head[16];
    if (std::fread(head, 1, 16, in) != 16 || std::memcmp(head, "FRGSDUMP", 8) != 0) {
        std::fprintf(stderr, "core_stimulus: not a GS dump\n");
        return 1;
    }
    std::uint64_t qwords = 0, vsyncs = 0;
    std::uint8_t rh[8];
    while (std::fread(rh, 1, 8, in) == 8) {
        std::uint32_t len;
        std::memcpy(&len, rh + 4, 4);
        std::vector<std::uint8_t> p(len);
        if (len && std::fread(p.data(), 1, len, in) != len) break;
        switch (rh[0]) {
        case 1:
            for (std::uint32_t i = 0; i + 16 <= len; i += 16) {
                std::uint64_t lo, hi;
                std::memcpy(&lo, &p[i], 8);
                std::memcpy(&hi, &p[i + 8], 8);
                std::fprintf(out, "G %u %016" PRIX64 "%016" PRIX64 "\n", rh[1], hi, lo);
                ++qwords;
            }
            break;
        case 2: {
            std::uint32_t q = 0;
            std::memcpy(&q, p.data(), len < 4 ? len : 4);
            std::fprintf(out, "R %u\n", q);
            break;
        }
        case 3:
            if (rh[1] == 2) std::fprintf(out, "X\n");
            else std::fprintf(out, "Z %u\n", rh[1]);
            break;
        case 4: {
            if (len != 64) { std::fprintf(stderr, "core_stimulus: bad VSYNC record\n"); return 1; }
            std::uint64_t f[7];
            std::uint32_t m[2];
            std::memcpy(f, p.data(), 56);
            std::memcpy(m, p.data() + 56, 8);
            ++vsyncs;
            if (f[0] == want) {
                std::fprintf(out, "V %" PRIX64 " %" PRIX64 " %" PRIX64 " %" PRIX64 " %" PRIX64 " %" PRIX64 " %" PRIX64 " %X %X\n",
                             f[0], f[1], f[2], f[3], f[4], f[5], f[6], m[0], m[1]);
                std::fclose(out);
                std::printf("core_stimulus: %" PRIu64 " GIF quadwords, %" PRIu64 " VSYNC records, frame %" PRIu64 "\n", qwords, vsyncs, want);
                return 0;
            }
            break;
        }
        default: break;
        }
    }
    std::fprintf(stderr, "core_stimulus: frame %" PRIu64 " not found\n", want);
    return 1;
}
