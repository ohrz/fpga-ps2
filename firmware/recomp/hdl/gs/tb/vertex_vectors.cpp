// ----------------------------------------------------------------------------------
//  Title      : Test vectors for gs_vertex.vhd from the CPU GS of ps2-native-recomp (PLAN M5)
//  File       : vertex_vectors.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: vertex_vectors OUT [WRITES]
//               Sends GS register writes to gs::write of the CPU GS: directed sequences first,
//               then WRITES random writes (default 300000, fixed seed). The program records
//               each primitive that kick() gives to the rasterizer.
//               Capture: the link option --wrap replaces raster::draw (gs.cpp calls it from
//               kick() with the vertex queue and the number of vertices). The wrapper records
//               the State and the vertices, then calls the real raster::draw.
//               Two checks for each write. Exit code 1 if a check fails:
//                 1. primitives_drawn() increases by the number of wrapper calls (0 or 1).
//                 2. The captured vertices are equal to the vertices that come from the queue:
//                    the slots below the new slot from the queue before the write, the new slot
//                    from the queue after the write (kick() does not write the new slot).
//               OUT has one line for each item:
//                 X                       reset of the GS (render_reset), i_reset in the testbench
//                 I <n>                   n clocks without a write
//                 W <reg> <value> 0       register write, no primitive
//                 W <reg> <value> 1 <attr> <nv> <ofx> <ofy> <vertex 0> .. <vertex nv-1>
//                                         register write that kicks a primitive with nv vertices
//               Fields (hexadecimal): reg 2 digits, value 16, attr 3 (bits 10..0 of the
//               attribute that the rasterizer uses: PRIM if PRMODECONT.AC is 1, else
//               PRIM type with PRMODE bits 10..3), nv 1 (decimal), ofx and ofy 4 (XYOFFSET of
//               the context in attr bit 9).
//               Vertex: x 4, y 4, z 8, rgba 8 (R in bits 7..0, A in bits 31..24), s 8, t 8,
//               q 8 (IEEE 754 single bits), u 4, v 4 (14 bits), f 2.
//               Link: libps2runtime.a of the fork (x86-64 build of FLOW=recomp) with
//               -Wl,--wrap=_ZN3ps22gs6raster4drawERKNS0_5StateEPKNS0_6VertexEi
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/gs.hpp"

#include <cinttypes>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include <vector>

using ps2::gs::State;
using ps2::gs::Vertex;
using u32 = std::uint32_t;
using u64 = std::uint64_t;

extern "C" void __real__ZN3ps22gs6raster4drawERKNS0_5StateEPKNS0_6VertexEi(const State &st, const Vertex *v, int count);

namespace {

struct Capture {
    int calls = 0;
    u64 attr = 0;
    u32 ofx = 0, ofy = 0;
    int count = 0;
    Vertex v[3]{};
};
Capture g_cap;

}

// The replacement of raster::draw (link option --wrap): record, then draw as before.
extern "C" void __wrap__ZN3ps22gs6raster4drawERKNS0_5StateEPKNS0_6VertexEi(const State &st, const Vertex *v, int count) {
    ++g_cap.calls;
    u64 attr = st.prim;  // the same rule as make_setup in raster.cpp and trace::draw in gs.cpp
    if (!(st.prmodecont & 1u)) attr = (st.prim & 7u) | (st.prmode & ~7ull);
    g_cap.attr = attr & 0x7FFu;
    const u64 ofs = st.ctx[(attr >> 9) & 1u].xyoffset;
    g_cap.ofx = static_cast<u32>(ofs & 0xFFFFu);
    g_cap.ofy = static_cast<u32>((ofs >> 32) & 0xFFFFu);
    g_cap.count = count;
    for (int i = 0; i < count && i < 3; ++i) g_cap.v[i] = v[i];
    __real__ZN3ps22gs6raster4drawERKNS0_5StateEPKNS0_6VertexEi(st, v, count);
}

namespace {

u32 bits(float f) {
    u32 b;
    std::memcpy(&b, &f, 4);
    return b;
}

bool same(const Vertex &a, const Vertex &b) {
    return a.x == b.x && a.y == b.y && a.z == b.z && a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a && bits(a.q) == bits(b.q) &&
           bits(a.s) == bits(b.s) && bits(a.t) == bits(b.t) && a.u == b.u && a.v == b.v && a.f == b.f;
}

std::FILE *g_out = nullptr;
u32 g_failed = 0;
u64 g_lines = 0;

struct Stats {
    u64 writes = 0, kicks = 0, by_type[8] = {}, by_nv[4] = {}, ac[2] = {}, ctx[2] = {}, no_kick3 = 0, shift3 = 0, prim_mid = 0, resets = 0;
} g_stats;

void reset() {
    ps2::gs::render_reset();
    std::fprintf(g_out, "X\n");
    ++g_stats.resets;
    ++g_lines;
}

void idle(u32 n) {
    std::fprintf(g_out, "I %u\n", n);
    ++g_lines;
}

// One register write: through gs::write, with the checks, into the vector file.
void put(u32 reg, u64 value) {
    State &s = ps2::gs::g_state;
    Vertex before[3];
    for (int i = 0; i < 3; ++i) before[i] = s.queue[i];
    const int count_before = s.count;
    if (reg == 0x00 && s.count > 0) ++g_stats.prim_mid;
    const u64 drawn = ps2::gs::primitives_drawn();
    g_cap.calls = 0;
    ps2::gs::write(reg, value);
    const u64 delta = ps2::gs::primitives_drawn() - drawn;
    ++g_stats.writes;
    const bool vertex = reg == 0x04 || reg == 0x05 || reg == 0x0C || reg == 0x0D;
    const bool no_draw = reg == 0x0C || reg == 0x0D;
    if (delta != static_cast<u64>(g_cap.calls) || g_cap.calls > 1 || (g_cap.calls && (!vertex || no_draw))) {
        std::fprintf(stderr, "vertex_vectors: write %02X: primitives_drawn +%" PRIu64 ", raster::draw calls %d\n", reg, delta, g_cap.calls);
        ++g_failed;
    }
    if (no_draw) {
        // kick(false): the queue moves as for a drawn primitive (no count increase means a kick)
        if (s.count <= count_before) ++g_stats.shift3;
        else ++g_stats.no_kick3;
    }
    std::fprintf(g_out, "W %02X %016" PRIX64 " %d", reg, value, g_cap.calls ? 1 : 0);
    if (g_cap.calls) {
        // check 2: the queue gives the same vertices
        const int c = count_before >= 3 ? 2 : count_before;
        for (int i = 0; i < g_cap.count; ++i) {
            const Vertex &want = i == c ? s.queue[c] : before[i];
            if (!same(want, g_cap.v[i])) {
                std::fprintf(stderr, "vertex_vectors: write %02X: vertex %d of raster::draw is not the queue vertex\n", reg, i);
                ++g_failed;
            }
        }
        if (c != g_cap.count - 1) {
            std::fprintf(stderr, "vertex_vectors: write %02X: new slot %d, %d vertices\n", reg, c, g_cap.count);
            ++g_failed;
        }
        std::fprintf(g_out, " %03X %d %04X %04X", static_cast<u32>(g_cap.attr), g_cap.count, g_cap.ofx, g_cap.ofy);
        for (int i = 0; i < g_cap.count; ++i) {
            const Vertex &v = g_cap.v[i];
            const u32 rgba = v.r | (v.g << 8) | (v.b << 16) | (static_cast<u32>(v.a) << 24);
            std::fprintf(g_out, " %04X %04X %08X %08X %08X %08X %08X %04X %04X %02X", v.x, v.y, v.z, rgba, bits(v.s), bits(v.t), bits(v.q), v.u, v.v, v.f);
        }
        ++g_stats.kicks;
        ++g_stats.by_type[g_cap.attr & 7u];
        ++g_stats.by_nv[g_cap.count & 3];
        ++g_stats.ac[s.prmodecont & 1u];
        ++g_stats.ctx[(g_cap.attr >> 9) & 1u];
    }
    std::fprintf(g_out, "\n");
    ++g_lines;
}

// Small drawing area for both contexts: random primitives touch few pixels.
void setup() {
    for (u32 c = 0; c < 2; ++c) {
        put(0x40 + c, (7ull << 16) | (7ull << 48));  // SCISSOR: x 0..7, y 0..7
        put(0x4C + c, 1ull << 16);                   // FRAME: FBP 0, FBW 1 (64 pixels), PSMCT32
    }
}

std::mt19937_64 g_rng(20261107);
u64 rnd() { return g_rng(); }
u32 below(u32 n) { return static_cast<u32>(g_rng() % n); }

u64 xyz(u32 x, u32 y, u64 high) { return x | (static_cast<u64>(y) << 16) | (high << 32); }

// Per-vertex registers with values that show the source of each field
void attributes(u32 n) {
    put(0x01, (static_cast<u64>(0x3F800000u + n) << 32) | (0x10203040u + n * 0x01010101u));  // RGBAQ: Q in bits 63..32
    put(0x02, (static_cast<u64>(0x40000000u + n) << 32) | (0x3E000000u + n));                 // ST
    put(0x03, (0xFFFFC000ull | (0x100u + n)) | (static_cast<u64>(0xFFFFC000u | (0x200u + n)) << 16));  // UV: bits above 13 set
    put(0x0A, static_cast<u64>(0x80u + n) << 56 | 0x00FFFFFFFFFFFFFFull);                    // FOG: only bits 63..56 count
}

void directed() {
    // 1. All eight PRIM types with AC 1: eight vertices, mixed XYZ2 and XYZF2, one XYZ3 and one XYZF3
    put(0x1A, 1);
    for (u32 type = 0; type < 8; ++type) {
        put(0x00, type | 0x7F8u);  // all attribute bits, CTXT 1
        for (u32 n = 0; n < 8; ++n) {
            attributes(type * 16 + n);
            const u32 x = 0x1000 + n * 0x35, y = 0x2000 + n * 0x47;
            const u32 reg = n == 3 ? 0x0D : n == 6 ? 0x0C : (n & 1u) ? 0x04 : 0x05;
            put(reg, xyz(x, y, reg == 0x05 || reg == 0x0D ? 0xA0B0C0D0u + n : 0xEE000000u | (0x123456u + n)));
        }
        put(0x00, type);  // CTXT 0, no attributes
        for (u32 n = 0; n < 4; ++n) put(0x05, xyz(n, n, n));
    }
    // 2. AC 0: the attributes come from PRMODE, the type from PRIM
    put(0x1A, 0);
    put(0x1B, 0xFFFFFFFFFFFFFFFFull);
    for (u32 type = 0; type < 8; ++type) {
        put(0x00, type);
        for (u32 n = 0; n < 4; ++n) put(0x05, xyz(n * 16, n * 32, n));
    }
    put(0x1B, 0x200);  // only CTXT
    put(0x00, 0x7FF);
    for (u32 n = 0; n < 4; ++n) put(0x04, xyz(n, n, n));
    put(0x1A, 2);  // bit 1 does not count: AC is bit 0
    put(0x00, 0x3);
    for (u32 n = 0; n < 3; ++n) put(0x05, xyz(n, n, n));
    // 3. PRIM writes in the middle of a strip and of a fan clear the queue
    put(0x1A, 1);
    for (u32 type : {2u, 4u, 5u}) {
        put(0x00, type);
        for (u32 n = 0; n < 5; ++n) put(0x05, xyz(0x100 + n, 0x200 + n, n));
        put(0x00, type);  // the same value
        for (u32 n = 0; n < 4; ++n) put(0x05, xyz(0x300 + n, 0x400 + n, n));
        put(0x00, (type + 1) & 7u);  // a different type
        for (u32 n = 0; n < 4; ++n) put(0x05, xyz(0x500 + n, 0x600 + n, n));
    }
    // 4. XYZ3 and XYZF3 only: the queue moves, there is no primitive
    for (u32 type = 0; type < 8; ++type) {
        put(0x00, type);
        for (u32 n = 0; n < 5; ++n) put(n & 1u ? 0x0C : 0x0D, xyz(0x700 + n, 0x800 + n, n));
        put(0x05, xyz(0x900, 0xA00, 0x55));
        put(0x0D, xyz(0x901, 0xA01, 0x56));
        put(0x04, xyz(0x902, 0xA02, 0x57));
    }
    // 5. XYOFFSET of each context, changes between kicks
    put(0x18, 0x0000'1234'0000'5678ull | 0xFFFF0000'FFFF0000ull);
    put(0x19, 0x0000'9ABC'0000'DEF0ull);
    for (u32 ctxt = 0; ctxt < 2; ++ctxt) {
        put(0x00, 6u | (ctxt << 9));
        put(0x05, xyz(1, 2, 3));
        put(0x05, xyz(4, 5, 6));
        put(0x18 + ctxt, 0x0000'0001'0000'0002ull);
        put(0x05, xyz(7, 8, 9));
        put(0x05, xyz(10, 11, 12));
    }
    // 6. Register numbers that are not vertex registers (bit 7 set, gaps)
    put(0x00, 0);
    for (u32 reg : {0x84u, 0x85u, 0x8Cu, 0x8Du, 0x80u, 0x81u, 0x9Au, 0x9Bu, 0x98u, 0x0Bu, 0x0Eu, 0x10u, 0x11u, 0xFFu}) put(reg, 0x1234567812345678ull);
    put(0x05, xyz(0x11, 0x22, 0x33));
    // 7. Reset in the middle of a strip: the queue, PRMODECONT and the latches go to zero
    put(0x00, 4);
    put(0x05, xyz(1, 1, 1));
    put(0x05, xyz(2, 2, 2));
    reset();
    for (u32 n = 0; n < 4; ++n) put(0x05, xyz(n, n, n));
    put(0x00, 4);
    for (u32 n = 0; n < 4; ++n) put(0x05, xyz(n, n, n));
    setup();
    idle(3);
}

// Safe registers that the unit does not use (no transfers, no CLUT loads, no signals)
const u32 kOther[] = {0x08, 0x09, 0x14, 0x15, 0x1C, 0x22, 0x34, 0x35, 0x36, 0x37, 0x3B, 0x3D, 0x3F, 0x42, 0x43, 0x44, 0x45, 0x46,
                      0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4E, 0x4F, 0x50, 0x51, 0x52, 0x0B, 0x0E, 0x0F, 0x10, 0x11, 0x12, 0x13, 0x1D,
                      0x1E, 0x1F, 0x84, 0x85, 0x8C, 0x8D, 0x80, 0x81, 0x82, 0x83, 0x8A, 0x98, 0x99, 0x9A, 0x9B, 0xC4, 0xFF};

void random_writes(u32 count) {
    for (u32 i = 0; i < count; ++i) {
        const u32 w = below(1000);
        if (w < 1) {
            reset();
            setup();
        } else if (w < 30) {
            idle(1 + below(3));
        } else if (w < 60) {
            put(0x00, below(4) ? rnd() & 0x7FFu : rnd());  // PRIM
        } else if (w < 80) {
            put(0x1A, rnd() & (below(2) ? 1u : ~0ull));  // PRMODECONT
        } else if (w < 100) {
            put(0x1B, rnd());  // PRMODE
        } else if (w < 130) {
            put(0x18 + below(2), rnd());  // XYOFFSET_1/2
        } else if (w < 230) {
            put(0x01, rnd());  // RGBAQ
        } else if (w < 290) {
            put(0x02, rnd());  // ST
        } else if (w < 350) {
            put(0x03, rnd());  // UV
        } else if (w < 410) {
            put(0x0A, rnd());  // FOG
        } else if (w < 470) {
            put(kOther[below(sizeof kOther / sizeof *kOther)], rnd());
        } else {
            // vertices: x and y sometimes near the offset, then the primitives cover pixels of the scissor
            static const u32 regs[] = {0x04, 0x05, 0x04, 0x05, 0x04, 0x05, 0x0C, 0x0D};
            const u32 reg = regs[below(8)];
            u64 v = rnd();
            if (below(2)) {
                const u32 c = (static_cast<u32>(ps2::gs::g_state.prim) >> 9) & 1u;
                const u64 ofs = ps2::gs::g_state.ctx[c].xyoffset;
                const u32 x = static_cast<u32>(ofs + below(256)) & 0xFFFFu, y = static_cast<u32>((ofs >> 32) + below(256)) & 0xFFFFu;
                v = (v & ~0xFFFFFFFFull) | x | (static_cast<u64>(y) << 16);
            }
            put(reg, v);
        }
    }
}

}

int main(int argc, char **argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: vertex_vectors OUT [WRITES]\n");
        return 2;
    }
    const u32 count = argc > 2 ? static_cast<u32>(std::strtoul(argv[2], nullptr, 10)) : 300000;
    g_out = std::fopen(argv[1], "w");
    if (!g_out) {
        std::fprintf(stderr, "vertex_vectors: cannot write %s\n", argv[1]);
        return 1;
    }
    ps2::gs::init();
    reset();
    setup();
    directed();
    random_writes(count);
    std::fclose(g_out);
    const Stats &t = g_stats;
    std::printf("vertex_vectors: %" PRIu64 " lines, %" PRIu64 " writes, %" PRIu64 " primitives (types 0..7:", g_lines, t.writes, t.kicks);
    for (u64 n : t.by_type) std::printf(" %" PRIu64, n);
    std::printf("), 1/2/3 vertices: %" PRIu64 "/%" PRIu64 "/%" PRIu64 ", AC 0/1: %" PRIu64 "/%" PRIu64 ", CTXT 0/1: %" PRIu64 "/%" PRIu64 "\n",
                t.by_nv[1], t.by_nv[2], t.by_nv[3], t.ac[0], t.ac[1], t.ctx[0], t.ctx[1]);
    std::printf("vertex_vectors: XYZ3/XYZF3 with queue move %" PRIu64 ", without %" PRIu64 ", PRIM writes with vertices in the queue %" PRIu64
                ", resets %" PRIu64 ", check errors %u\n",
                t.shift3, t.no_kick3, t.prim_mid, t.resets, g_failed);
    return g_failed ? 1 : 0;
}
