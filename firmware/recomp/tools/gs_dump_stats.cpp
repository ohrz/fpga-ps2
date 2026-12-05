// ----------------------------------------------------------------------------------
//  Title      : Workload statistics of GS dumps for the design of an FPGA GS (PLAN M5)
//  File       : gs_dump_stats.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: gs_dump_stats [-j JOBS] DUMP... > stats.md
//               Replays each GS dump (docs/gs-dump.md of ps2-native-recomp) with the CPU GS, as
//               ps2gsreplay does. A tap backend records the GIF data of the three paths, each GS
//               register write after the GIF unpack, each IMAGE quadword and each VSYNC record.
//               The program writes Markdown: one table set for each dump and one summary over
//               all dumps. A frame is the part of the stream between two VSYNC records. Records
//               after the last VSYNC record do not count.
//               What the program counts:
//                 - GIF quadwords of each path, register writes, kicks (XYZ2 and XYZF2 writes) for
//                   each PRIM type, vertex writes without a kick (XYZ3, XYZF3), primitives.
//                 - Primitives with TME, ABE, IIP, FGE, FST, AA1, ZTE. The FRAME, ZBUF and TEX0
//                   format of each primitive.
//                 - IMAGE bytes, bytes of local to host reads, local to local copies, CLUT loads.
//               The program keeps its own copy of the registers that a primitive needs. It follows
//               the vertex queue of gs.cpp (kick, ADC, strip and fan). Check: the number of
//               primitives of the program is equal to ps2::gs::primitives_drawn() of the CPU GS
//               in each frame.
//               Pixel estimate (an ESTIMATE, not a measurement): for each primitive the program
//               counts the pixels that the CPU GS (raster.cpp) can write, after the XYOFFSET and
//               the SCISSOR clip. It does not look at the depth test, the alpha test or a write mask.
//                 sprite   : exact count of the sample points in the clipped rectangle
//                 triangle : exact count of the sample points in each row (integer arithmetic)
//                 line     : the pixels of the loop of raster.cpp that are inside the scissor
//                 point    : 1 if the pixel is inside the scissor
//               The CPU GS samples at integer coordinates. The real GS samples at pixel centers.
//               The count can differ by a small value at the edges. SCANMSK (2, 3) skips rows.
//               The headroom tables compare the numbers with a GS at 250 MHz that writes one
//               pixel in each clock. They are an ESTIMATE with the assumptions in the output.
//               The program starts one child process for each dump (fork). The CPU GS has global
//               state and a child gives each dump a clean state.
//               gs_dump_stats --selftest [N]  checks the pixel estimate against the CPU GS. It sends
//               N random primitives (point, line, triangle, sprite, random scissor, XYOFFSET and
//               SCANMSK, no depth test, no alpha blend) to ps2::gs::write and counts the pixels that
//               the CPU GS changes in an empty frame buffer. The result goes to stdout (PASS or FAIL).
//               A normal run does this check also (100000 primitives) and puts the result into the output.
//               The exit code is 1 if a dump has an error, a primitive check fails or the self test fails.
//               Build (static x86-64 library of FLOW=recomp):
//                 clang++-18 -std=c++20 -O2 -I<fork>/runtime/src -I<fork>/runtime/include \
//                     gs_dump_stats.cpp libps2runtime.a -ldl -pthread -o gs_dump_stats
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/dump.hpp"
#include "gs/gif.hpp"
#include "gs/gs.hpp"
#include "gs/tap.hpp"
#include "hw.hpp"

#include "ps2/system.hpp"

#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>

#include <algorithm>
#include <cinttypes>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <random>
#include <string>
#include <thread>
#include <vector>

namespace {

using u32 = std::uint32_t;
using u64 = std::uint64_t;
using i64 = long long;

// ----------------------------------------------------------------------------------
//  Constants
// ----------------------------------------------------------------------------------

constexpr int kTypes = 8;  // PRIM type 0 to 7
constexpr int kPsm = 64;   // PSM has 6 bits
const char *const kTypeName[kTypes] = {"point", "line", "line strip", "triangle", "triangle strip", "triangle fan", "sprite", "reserved (7)"};
// The number of vertices that the CPU GS needs before it starts a primitive (kick in gs.cpp)
constexpr int kNeeded[kTypes] = {1, 2, 2, 3, 3, 3, 2, 1};

// The GS model of the estimate
constexpr double kClockHz = 250e6;
constexpr double kFrameHz = 60.0;
constexpr double kBudget = kClockHz / kFrameHz;  // clocks in one frame
constexpr double kBytesPerClock = 4.0;            // IMAGE data: one 32-bit word of GS memory in each clock
constexpr unsigned kSelfTestPrimitives = 100000;

// ----------------------------------------------------------------------------------
//  Counters of one frame. All counters are in two arrays: the sum of two frames is a loop.
// ----------------------------------------------------------------------------------

constexpr int C_GIF = 0;                  // [4] quadwords of path 1 to 3 (index 0 is not used)
constexpr int C_WRITES = C_GIF + 4;       // all register writes
constexpr int C_W_XYZ = C_WRITES + 1;     // XYZ2, XYZF2, XYZ3, XYZF3
constexpr int C_W_ATTR = C_W_XYZ + 1;     // RGBAQ, ST, UV, FOG
constexpr int C_W_PRIM = C_W_ATTR + 1;    // PRIM
constexpr int C_W_TEX0 = C_W_PRIM + 1;    // TEX0_x, TEX2_x
constexpr int C_W_FRAME = C_W_TEX0 + 1;   // FRAME_x
constexpr int C_W_HWREG = C_W_FRAME + 1;  // HWREG (image data as A+D write)
constexpr int C_KICK = C_W_HWREG + 1;     // [8] XYZ2 and XYZF2 writes for each PRIM type
constexpr int C_ADC = C_KICK + kTypes;    // [8] XYZ3 and XYZF3 writes (vertex without kick)
constexpr int C_PRIM = C_ADC + kTypes;    // [8] primitives for each PRIM type
constexpr int C_P_TME = C_PRIM + kTypes;  // primitives with texture mapping
constexpr int C_P_ABE = C_P_TME + 1;
constexpr int C_P_IIP = C_P_ABE + 1;
constexpr int C_P_FGE = C_P_IIP + 1;
constexpr int C_P_FST = C_P_FGE + 1;
constexpr int C_P_AA1 = C_P_FST + 1;
constexpr int C_P_ZTE = C_P_AA1 + 1;
constexpr int C_P_CTX2 = C_P_ZTE + 1;     // primitives of context 2 (PRIM CTXT 1)
constexpr int C_P_BILIN = C_P_CTX2 + 1;   // textured primitives with TEX1 MMAG 1 (the filter flag of the CPU GS)
constexpr int C_IMAGE_QW = C_P_BILIN + 1; // IMAGE quadwords (GIF data in IMAGE mode)
constexpr int C_READ_QW = C_IMAGE_QW + 1; // quadwords of local to host reads
constexpr int C_X_DIR = C_READ_QW + 1;    // [4] TRXDIR writes: 0 host to local, 1 local to host, 2 local to local, 3 off
constexpr int C_L2L_PX = C_X_DIR + 4;     // pixels of local to local copies (TRXREG)
constexpr int C_CLUT = C_L2L_PX + 1;      // TEX0 writes that ask for a CLUT load (CLD 1 to 5, 4-bit or 8-bit format)
constexpr int C_RT_PRIMS = C_CLUT + 1;    // primitives of the CPU GS (primitives_drawn), for the check
constexpr int C_FB_PSM = C_RT_PRIMS + 1;  // [64] primitives for each FRAME PSM
constexpr int C_TEX_PSM = C_FB_PSM + kPsm;  // [64] textured primitives for each TEX0 PSM
constexpr int C_Z_PSM = C_TEX_PSM + kPsm;   // [64] primitives with ZTE 1 for each ZBUF format (0x30 to 0x3F)
constexpr int C_IMG_PSM = C_Z_PSM + kPsm;   // [64] IMAGE bytes for each BITBLTBUF DPSM
constexpr int kCounters = C_IMG_PSM + kPsm;

constexpr int D_PX = 0;                  // estimated pixels
constexpr int D_PX_TYPE = D_PX + 1;      // [8] for each PRIM type
constexpr int D_PX_TME = D_PX_TYPE + kTypes;
constexpr int D_PX_BILIN = D_PX_TME + 1;
constexpr int D_PX_ABE = D_PX_BILIN + 1;
constexpr int D_PX_IIP = D_PX_ABE + 1;
constexpr int D_PX_ZTE = D_PX_IIP + 1;
constexpr int kDoubles = D_PX_ZTE + 1;

struct Frame {
    u64 c[kCounters] = {};
    double d[kDoubles] = {};
    void add(const Frame &o) {
        for (int i = 0; i < kCounters; ++i) c[i] += o.c[i];
        for (int i = 0; i < kDoubles; ++i) d[i] += o.d[i];
    }
};
static_assert(std::is_trivially_copyable_v<Frame>);

// ----------------------------------------------------------------------------------
//  Pixel estimate. The vertex values are 12.4 fixed point, after the subtraction of XYOFFSET.
// ----------------------------------------------------------------------------------

struct Area {
    int x0, x1, y0, y1;  // SCISSOR, the end values are inside
    int ofx, ofy;        // XYOFFSET
    int scanmsk;         // 2: only odd rows, 3: only even rows (as raster.cpp), else all rows
};

inline int ceil16(int a) { return (a + 15) >> 4; }  // ceil(a / 16)
inline i64 ceil_div(i64 n, i64 d) { return n >= 0 ? (n + d - 1) / d : -((-n) / d); }  // d > 0

// Number of rows in [a, b] that SCANMSK lets through (a is not negative: SCISSOR is not negative)
inline u64 rows_in(int a, int b, int mask) {
    if (b < a) return 0;
    if (mask < 2) return static_cast<u64>(b - a + 1);
    const bool odd = mask == 2;
    const auto upto = [odd](int y) { return y < 0 ? 0 : odd ? (y + 1) / 2 : y / 2 + 1; };
    return static_cast<u64>(upto(b) - upto(a - 1));
}

inline bool row_passes(int y, int mask) { return !((mask == 2 && !(y & 1)) || (mask == 3 && (y & 1))); }

u64 sprite_pixels(const Area &a, int X0, int Y0, int X1, int Y1) {
    const int minx = std::max(a.x0, ceil16(std::min(X0, X1))), maxx = std::min(a.x1, ceil16(std::max(X0, X1)) - 1);
    const int miny = std::max(a.y0, ceil16(std::min(Y0, Y1))), maxy = std::min(a.y1, ceil16(std::max(Y0, Y1)) - 1);
    if (minx > maxx || miny > maxy) return 0;
    return static_cast<u64>(maxx - minx + 1) * rows_in(miny, maxy, a.scanmsk);
}

u64 triangle_pixels(const Area &a, const int *X, const int *Y) {
    const i64 area2 = static_cast<i64>(X[1] - X[0]) * (Y[2] - Y[0]) - static_cast<i64>(X[2] - X[0]) * (Y[1] - Y[0]);
    if (area2 == 0) return 0;  // raster.cpp skips it
    const int minx = std::max(a.x0, ceil16(std::min({X[0], X[1], X[2]}))), maxx = std::min(a.x1, ceil16(std::max({X[0], X[1], X[2]})) - 1);
    const int miny = std::max(a.y0, ceil16(std::min({Y[0], Y[1], Y[2]}))), maxy = std::min(a.y1, ceil16(std::max({Y[0], Y[1], Y[2]})) - 1);
    if (minx > maxx || miny > maxy) return 0;
    u64 n = 0;
    for (int y = miny; y <= maxy; ++y) {
        if (!row_passes(y, a.scanmsk)) continue;
        const int y16 = y * 16;
        i64 lo = LLONG_MAX, hi = LLONG_MIN;  // first pixel column and first column after the last pixel
        for (int e = 0; e < 3; ++e) {
            const int ia = e, ib = e == 2 ? 0 : e + 1;
            const int ya = Y[ia], yb = Y[ib];
            if (ya == yb || y16 < std::min(ya, yb) || y16 > std::max(ya, yb)) continue;  // a flat edge: its two end points belong to the other edges
            i64 num = static_cast<i64>(X[ia]) * (yb - ya) + static_cast<i64>(X[ib] - X[ia]) * (y16 - ya);
            i64 den = yb - ya;
            if (den < 0) num = -num, den = -den;
            const i64 col = ceil_div(num, 16 * den);  // ceil(x / 16) of the edge in this row
            lo = std::min(lo, col);
            hi = std::max(hi, col);
        }
        if (hi == LLONG_MIN) continue;
        const i64 l = std::max<i64>(lo, minx), r = std::min<i64>(hi - 1, maxx);
        if (r >= l) n += static_cast<u64>(r - l + 1);
    }
    return n;
}

u64 line_pixels(const Area &a, int X0, int Y0, int X1, int Y1) {
    const int steps = std::max(std::abs(X1 - X0), std::abs(Y1 - Y0)) / 16;  // raster.cpp casts the length in pixels to int
    const int count = std::max(steps, 1);
    // All rounded positions are in [floor(min), ceil(max)]. If that box is in the scissor, all pixels count.
    if (a.scanmsk < 2 && (std::min(X0, X1) >> 4) >= a.x0 && ceil16(std::max(X0, X1)) <= a.x1 && (std::min(Y0, Y1) >> 4) >= a.y0 &&
        ceil16(std::max(Y0, Y1)) <= a.y1)
        return static_cast<u64>(count);
    // The same float arithmetic as line() of raster.cpp: a value near a half pixel rounds in the same way
    const float x0 = static_cast<float>(X0) / 16.0f, y0 = static_cast<float>(Y0) / 16.0f;
    const float x1 = static_cast<float>(X1) / 16.0f, y1 = static_cast<float>(Y1) / 16.0f;
    u64 n = 0;
    for (int i = 0; i < count; ++i) {
        const float t = steps ? static_cast<float>(i) / static_cast<float>(steps) : 0.0f;
        const long x = std::lround(x0 + (x1 - x0) * t), y = std::lround(y0 + (y1 - y0) * t);
        if (x >= a.x0 && x <= a.x1 && y >= a.y0 && y <= a.y1 && row_passes(static_cast<int>(y), a.scanmsk)) ++n;
    }
    return n;
}

u64 point_pixels(const Area &a, int X, int Y) {
    const int x = X / 16, y = Y / 16;  // the cast of raster.cpp cuts toward zero
    return x >= a.x0 && x <= a.x1 && y >= a.y0 && y <= a.y1 && row_passes(y, a.scanmsk) ? 1 : 0;
}

// ----------------------------------------------------------------------------------
//  The recording backend
// ----------------------------------------------------------------------------------

// The registers that a primitive needs. A GS reset or a soft reset sets all of them to zero (gs.cpp).
struct Shadow {
    u64 prim = 0, prmode = 0, prmodecont = 0, scanmsk = 0, bitbltbuf = 0, trxreg = 0;
    u64 frame[2] = {}, zbuf[2] = {}, tex0[2] = {}, tex1[2] = {}, scissor[2] = {}, xyoffset[2] = {}, test[2] = {};
    int count = 0;
    struct V {
        int x = 0, y = 0;
    } q[3];
};

constexpr u64 kTex2Mask = 0xFFFFFFE0'03F00000ull;  // the part of TEX0 that TEX2 writes

bool indexed_psm(u32 psm) { return psm == 0x13 || psm == 0x14 || psm == 0x1B || psm == 0x24 || psm == 0x2C; }

class Recorder final : public ps2::gs::tap::Backend {
public:
    explicit Recorder(std::vector<Frame> &frames) : frames_(frames) {}

    bool wants_registers() const override { return true; }

    void gif(int path, const std::uint8_t *, u32 qwc) override { cur.c[C_GIF + path] += qwc; }

    void read(u32 qwords) override { cur.c[C_READ_QW] += qwords; }

    void reset(ps2::gs::tap::Reset kind) override {
        if (kind == ps2::gs::tap::Reset::gs) {  // the primitive counter of the CPU GS goes to zero
            cur.c[C_RT_PRIMS] += ps2::gs::primitives_drawn() - rt_last_;
            rt_last_ = 0;
        }
        if (kind != ps2::gs::tap::Reset::gif) gs_ = Shadow{};
    }

    void vsync(const ps2::gs::tap::Vsync &) override {
        cur.c[C_RT_PRIMS] += ps2::gs::primitives_drawn() - rt_last_;
        rt_last_ = ps2::gs::primitives_drawn();
        frames_.push_back(cur);
        cur = Frame{};
    }

    void image(const std::uint8_t *, u32 qwords) override {
        cur.c[C_IMAGE_QW] += qwords;
        cur.c[C_IMG_PSM + ((gs_.bitbltbuf >> 56) & 0x3F)] += static_cast<u64>(qwords) * 16;
    }

    void reg(u32 r, u64 v) override {
        Frame &f = cur;
        Shadow &s = gs_;
        ++f.c[C_WRITES];
        ++by_addr[r & 0xFF];
        switch (r) {
        case 0x00: s.prim = v & 0x7FF; s.count = 0; ++f.c[C_W_PRIM]; break;  // PRIM empties the vertex queue
        case 0x01: case 0x02: case 0x03: case 0x0A: ++f.c[C_W_ATTR]; break;
        case 0x04: case 0x05: ++f.c[C_W_XYZ]; vertex(v, true); break;
        case 0x0C: case 0x0D: ++f.c[C_W_XYZ]; vertex(v, false); break;
        case 0x06: case 0x07: ++f.c[C_W_TEX0]; s.tex0[r - 0x06] = v; clut(v); break;
        case 0x16: case 0x17: {
            ++f.c[C_W_TEX0];
            u64 &t = s.tex0[r - 0x16];
            t = (t & ~kTex2Mask) | (v & kTex2Mask);
            clut(t);
            break;
        }
        case 0x14: case 0x15: s.tex1[r - 0x14] = v; break;
        case 0x18: case 0x19: s.xyoffset[r - 0x18] = v; break;
        case 0x1A: s.prmodecont = v; break;
        case 0x1B: s.prmode = v; break;
        case 0x22: s.scanmsk = v; break;
        case 0x40: case 0x41: s.scissor[r - 0x40] = v; break;
        case 0x47: case 0x48: s.test[r - 0x47] = v; break;
        case 0x4C: case 0x4D: ++f.c[C_W_FRAME]; s.frame[r - 0x4C] = v; break;
        case 0x4E: case 0x4F: s.zbuf[r - 0x4E] = v; break;
        case 0x50: s.bitbltbuf = v; break;
        case 0x52: s.trxreg = v; break;
        case 0x53: {
            const u32 dir = static_cast<u32>(v & 3u);
            ++f.c[C_X_DIR + dir];
            if (dir == 2) f.c[C_L2L_PX] += (s.trxreg & 0xFFFu) * ((s.trxreg >> 32) & 0xFFFu);
            break;
        }
        case 0x54:  // HWREG: 8 bytes of image data
            ++f.c[C_W_HWREG];
            f.c[C_IMG_PSM + ((s.bitbltbuf >> 56) & 0x3F)] += 8;
            break;
        default: break;
        }
    }

    Frame cur;
    u64 by_addr[256] = {};

private:
    void clut(u64 tex0) {
        const u32 cld = static_cast<u32>(tex0 >> 61) & 7u;
        if (cld >= 1 && cld <= 5 && indexed_psm(static_cast<u32>(tex0 >> 20) & 0x3Fu)) ++cur.c[C_CLUT];
    }

    // A vertex write. The queue follows kick() and vertex() of gs.cpp.
    void vertex(u64 v, bool kick) {
        Shadow &s = gs_;
        const u32 type = static_cast<u32>(s.prim) & 7u;
        ++cur.c[(kick ? C_KICK : C_ADC) + type];
        if (s.count >= 3) s.count = 2;
        s.q[s.count].x = static_cast<int>(v & 0xFFFFu);
        s.q[s.count].y = static_cast<int>((v >> 16) & 0xFFFFu);
        ++s.count;
        if (s.count < kNeeded[type]) return;
        if (kick) primitive(type);
        switch (type) {
        case 2: s.q[0] = s.q[1]; s.count = 1; break;
        case 4: s.q[0] = s.q[1]; s.q[1] = s.q[2]; s.count = 2; break;
        case 5: s.q[1] = s.q[2]; s.count = 2; break;
        default: s.count = 0; break;
        }
    }

    // One primitive: the attributes, the formats and the pixel estimate
    void primitive(u32 type) {
        Frame &f = cur;
        const Shadow &s = gs_;
        const u64 attr = (s.prmodecont & 1u) ? s.prim : ((s.prim & 7u) | (s.prmode & ~7ull));  // as make_setup of raster.cpp
        const int ctx = static_cast<int>((attr >> 9) & 1u);
        const bool tme = attr & 0x10, abe = attr & 0x40, iip = attr & 0x08;
        const bool zte = (s.test[ctx] >> 16) & 1u;
        const bool bilin = tme && ((s.tex1[ctx] >> 5) & 1u);
        ++f.c[C_PRIM + type];
        f.c[C_P_TME] += tme;
        f.c[C_P_ABE] += abe;
        f.c[C_P_IIP] += iip;
        f.c[C_P_FGE] += (attr >> 5) & 1u;
        f.c[C_P_FST] += (attr >> 8) & 1u;
        f.c[C_P_AA1] += (attr >> 7) & 1u;
        f.c[C_P_ZTE] += zte;
        f.c[C_P_CTX2] += static_cast<u64>(ctx);
        f.c[C_P_BILIN] += bilin;
        ++f.c[C_FB_PSM + ((s.frame[ctx] >> 24) & 0x3F)];
        if (tme) ++f.c[C_TEX_PSM + ((s.tex0[ctx] >> 20) & 0x3F)];
        if (zte) ++f.c[C_Z_PSM + (0x30u | ((s.zbuf[ctx] >> 24) & 0xFu))];

        Area a;
        a.x0 = static_cast<int>(s.scissor[ctx] & 0x7FF);
        a.x1 = static_cast<int>((s.scissor[ctx] >> 16) & 0x7FF);
        a.y0 = static_cast<int>((s.scissor[ctx] >> 32) & 0x7FF);
        a.y1 = static_cast<int>((s.scissor[ctx] >> 48) & 0x7FF);
        a.ofx = static_cast<int>(s.xyoffset[ctx] & 0xFFFF);
        a.ofy = static_cast<int>((s.xyoffset[ctx] >> 32) & 0xFFFF);
        a.scanmsk = static_cast<int>(s.scanmsk & 3u);
        int X[3], Y[3];
        for (int i = 0; i < kNeeded[type]; ++i) X[i] = s.q[i].x - a.ofx, Y[i] = s.q[i].y - a.ofy;
        u64 px = 0;
        switch (type) {
        case 0: px = point_pixels(a, X[0], Y[0]); break;
        case 1: case 2: px = line_pixels(a, X[0], Y[0], X[1], Y[1]); break;
        case 3: case 4: case 5: px = triangle_pixels(a, X, Y); break;
        case 6: px = sprite_pixels(a, X[0], Y[0], X[1], Y[1]); break;
        default: break;  // raster.cpp does not draw type 7
        }
        const double p = static_cast<double>(px);
        f.d[D_PX] += p;
        f.d[D_PX_TYPE + type] += p;
        if (tme) f.d[D_PX_TME] += p;
        if (bilin) f.d[D_PX_BILIN] += p;
        if (abe) f.d[D_PX_ABE] += p;
        if (iip) f.d[D_PX_IIP] += p;
        if (zte) f.d[D_PX_ZTE] += p;
    }

    std::vector<Frame> &frames_;
    Shadow gs_;
    u64 rt_last_ = 0;
};

// ----------------------------------------------------------------------------------
//  Result of one dump. The child sends Meta, then the frames, to the parent.
// ----------------------------------------------------------------------------------

struct Meta {
    u32 magic = 0x47534453;  // "GSDS"
    u32 status = 0;          // 0 good, 1 error (text in error)
    u32 frames = 0;          // complete frames (VSYNC records)
    u32 truncated = 0;       // the file ends inside a record
    u32 pic_w = 0, pic_h = 0;  // picture size of gs::display at the last VSYNC, 0 if unknown
    u32 pal = 0, crt_mode = 0;
    u64 records[6] = {};     // records of each type (0: unknown)
    u64 tail_gif_qw = 0, tail_writes = 0;  // data after the last VSYNC record
    u64 by_addr[256] = {};   // register writes for each address, all frames
    char error[200] = {};
};

struct Result {
    std::string name, path;
    u64 file_bytes = 0;
    Meta meta;
    std::vector<Frame> frames;
    Frame sum;
};

// The CPU GS prints a line for SetGsCrt. This guard hides it.
struct QuietStderr {
    int saved = dup(2);
    QuietStderr() {
        const int null = open("/dev/null", O_WRONLY);
        if (null >= 0) dup2(null, 2), close(null);
    }
    ~QuietStderr() {
        if (saved >= 0) dup2(saved, 2), close(saved);
    }
};

void analyze(const std::string &path, Meta &meta, std::vector<Frame> &frames) {
    ps2::gs::dump::Reader reader(path);
    if (!reader.ok()) {
        meta.status = 1;
        std::snprintf(meta.error, sizeof meta.error, "%s", reader.error().c_str());
        return;
    }
    ::setenv("PS2_GS", "cpu", 0);
    ::unsetenv("PS2_GS_DUMP");
    ps2::gs::init();  // GS memory and registers start at zero, the dump has the resets of the run
    auto owned = std::make_unique<Recorder>(frames);
    Recorder *rec = owned.get();
    ps2::gs::tap::attach(std::move(owned));

    std::vector<std::uint8_t> scratch;
    ps2::gs::dump::Reader::Record r;
    ps2::gs::tap::Vsync last{};
    bool have_vsync = false;
    while (reader.next(r)) {
        ++meta.records[r.type < 6 ? r.type : 0];
        switch (r.type) {
        case ps2::gs::dump::kGif:
            ps2::gif::render(r.arg, r.payload.data(), static_cast<u32>(r.payload.size() / 16));
            break;
        case ps2::gs::dump::kRead: {
            u32 qwords = 0;
            std::memcpy(&qwords, r.payload.data(), 4);
            if (qwords > ps2::gs::kMemorySize / 16) {
                meta.status = 1;
                std::snprintf(meta.error, sizeof meta.error, "bad READ record (%u quadwords)", qwords);
                break;
            }
            scratch.resize(static_cast<std::size_t>(qwords) * 16);
            ps2::gs::render_read_image(scratch.data(), qwords);
            break;
        }
        case ps2::gs::dump::kReset:
            switch (static_cast<ps2::gs::tap::Reset>(r.arg)) {
            case ps2::gs::tap::Reset::gs: ps2::gs::render_reset(); break;
            case ps2::gs::tap::Reset::soft: ps2::gs::soft_reset(); break;
            case ps2::gs::tap::Reset::gif: ps2::gif::render_reset(); break;
            }
            break;
        case ps2::gs::dump::kVsync:
            last = ps2::gs::dump::Reader::vsync(r);
            have_vsync = true;
            rec->vsync(last);
            break;
        case ps2::gs::dump::kStateLoaded:
            meta.status = 1;
            std::snprintf(meta.error, sizeof meta.error, "the run loaded a saved state, the dump does not contain it");
            break;
        default: break;
        }
        if (meta.status) break;
    }
    if (!meta.status && !reader.error().empty()) {
        meta.status = 1;
        std::snprintf(meta.error, sizeof meta.error, "%s", reader.error().c_str());
    }
    meta.truncated = reader.truncated();
    meta.frames = static_cast<u32>(frames.size());
    meta.tail_gif_qw = rec->cur.c[C_GIF + 1] + rec->cur.c[C_GIF + 2] + rec->cur.c[C_GIF + 3];
    meta.tail_writes = rec->cur.c[C_WRITES];
    std::memcpy(meta.by_addr, rec->by_addr, sizeof meta.by_addr);
    if (have_vsync && !meta.status) {  // the picture size comes from the display registers (the same code as ps2gsreplay)
        QuietStderr quiet;
        ps2::hw::gs_set_crt(last.regs.smode2 & 1u, last.crt_mode, (last.regs.smode2 >> 1) & 1u);
        ps2::g_options.pal = last.pal != 0;
        std::vector<u32> rgba;
        u32 w = 0, h = 0;
        if (ps2::gs::display(last.regs, rgba, w, h)) meta.pic_w = w, meta.pic_h = h;
        meta.pal = last.pal;
        meta.crt_mode = last.crt_mode;
    }
    ps2::gs::tap::attach(nullptr);
}

bool write_all(int fd, const void *data, std::size_t n) {
    const char *p = static_cast<const char *>(data);
    while (n) {
        const ssize_t w = write(fd, p, n);
        if (w <= 0) return false;
        p += w, n -= static_cast<std::size_t>(w);
    }
    return true;
}

bool read_all(int fd, void *data, std::size_t n) {
    char *p = static_cast<char *>(data);
    while (n) {
        const ssize_t r = read(fd, p, n);
        if (r <= 0) return false;
        p += r, n -= static_cast<std::size_t>(r);
    }
    return true;
}

[[noreturn]] void child_main(const std::string &path, int fd) {
    Meta meta;
    std::vector<Frame> frames;
    analyze(path, meta, frames);
    bool ok = write_all(fd, &meta, sizeof meta);
    if (ok && !frames.empty()) ok = write_all(fd, frames.data(), frames.size() * sizeof(Frame));
    close(fd);
    _exit(ok ? 0 : 1);
}

std::string dump_name(const std::string &path) {
    const std::size_t slash = path.find_last_of('/');
    const std::string file = slash == std::string::npos ? path : path.substr(slash + 1);
    if (file == "gs.dump" && slash != std::string::npos) {
        const std::string dir = path.substr(0, slash);
        const std::size_t s2 = dir.find_last_of('/');
        return s2 == std::string::npos ? dir : dir.substr(s2 + 1);
    }
    return file;
}

// Starts a child for each dump (at most `jobs` at one time) and collects the results in the order of the arguments
std::vector<Result> run_all(const std::vector<std::string> &paths, std::size_t jobs) {
    const std::size_t n = paths.size();
    std::vector<Result> results(n);
    std::vector<std::size_t> order(n);
    for (std::size_t i = 0; i < n; ++i) {
        order[i] = i;
        results[i].path = paths[i];
        results[i].name = dump_name(paths[i]);
        struct stat st {};
        if (stat(paths[i].c_str(), &st) == 0) results[i].file_bytes = static_cast<u64>(st.st_size);
    }
    // The big dumps start first
    std::stable_sort(order.begin(), order.end(), [&](std::size_t a, std::size_t b) { return results[a].file_bytes > results[b].file_bytes; });
    std::vector<pid_t> pids(n, -1);
    std::vector<int> fds(n, -1);
    std::size_t next = 0;
    const auto launch = [&](std::size_t i) {
        int pipefd[2];
        if (pipe(pipefd) != 0) {
            std::perror("pipe");
            std::exit(1);
        }
        std::fflush(nullptr);
        const pid_t pid = fork();
        if (pid < 0) {
            std::perror("fork");
            std::exit(1);
        }
        if (pid == 0) {
            close(pipefd[0]);
            child_main(paths[i], pipefd[1]);
        }
        close(pipefd[1]);
        pids[i] = pid;
        fds[i] = pipefd[0];
    };
    for (; next < std::min(jobs, n);) launch(order[next++]);
    for (std::size_t k = 0; k < n; ++k) {
        const std::size_t i = order[k];
        Result &res = results[i];
        bool ok = read_all(fds[i], &res.meta, sizeof res.meta) && res.meta.magic == 0x47534453;
        if (ok && res.meta.frames) {
            res.frames.resize(res.meta.frames);
            ok = read_all(fds[i], res.frames.data(), res.frames.size() * sizeof(Frame));
        }
        close(fds[i]);
        int status = 0;
        waitpid(pids[i], &status, 0);
        if (!ok) {
            res.meta.status = 1;
            res.frames.clear();
            res.meta.frames = 0;
            std::snprintf(res.meta.error, sizeof res.meta.error, "the child process failed (status %d)", status);
        }
        for (const Frame &f : res.frames) res.sum.add(f);
        if (next < n) launch(order[next++]);
        std::fprintf(stderr, "gs_dump_stats: %s done (%u frames)\n", res.name.c_str(), res.meta.frames);
    }
    return results;
}

// ----------------------------------------------------------------------------------
//  Metrics: a value for each frame. A NaN value means that the frame has no value (a ratio without a divisor).
// ----------------------------------------------------------------------------------

using Getter = std::function<double(const Frame &)>;
enum class Fmt { Int, Dec1, Dec2, Auto };  // Auto: one decimal below 100, else an integer

u64 sum_counters(const Frame &f, int base, int n) {
    u64 s = 0;
    for (int i = 0; i < n; ++i) s += f.c[base + i];
    return s;
}

double gif_all(const Frame &f) { return static_cast<double>(sum_counters(f, C_GIF + 1, 3)); }
double writes(const Frame &f) { return static_cast<double>(f.c[C_WRITES]); }
double kicks(const Frame &f) { return static_cast<double>(sum_counters(f, C_KICK, kTypes)); }
double adcs(const Frame &f) { return static_cast<double>(sum_counters(f, C_ADC, kTypes)); }
double prims(const Frame &f) { return static_cast<double>(sum_counters(f, C_PRIM, kTypes)); }
double image_bytes(const Frame &f) { return static_cast<double>(f.c[C_IMAGE_QW] * 16 + f.c[C_W_HWREG] * 8); }
double pixels(const Frame &f) { return f.d[D_PX]; }
// Clocks of IMAGE data (one 32-bit word in each clock) and of local copies (one pixel in each clock)
double xfer_clocks(const Frame &f) { return image_bytes(f) / kBytesPerClock + static_cast<double>(f.c[C_L2L_PX]); }

Getter cnt(int i) { return [i](const Frame &f) { return static_cast<double>(f.c[i]); }; }
Getter dbl(int i) { return [i](const Frame &f) { return f.d[i]; }; }
Getter scale(Getter g, double k) { return [g, k](const Frame &f) { return g(f) * k; }; }
Getter ratio(Getter a, Getter b, double k = 1.0) {
    return [a, b, k](const Frame &f) {
        const double den = b(f);
        return den > 0 ? k * a(f) / den : std::nan("");
    };
}

struct Metric {
    std::string name;
    Getter get;
    Fmt fmt = Fmt::Int;
    bool hide_zero = false;  // leave out the row if the sum of all frames is zero
    bool worst_min = false;  // a small value is the bad case (headroom)
};

struct Group {
    std::string title;
    bool totals;  // a column with the value of the sum of all frames (a ratio of sums for a ratio)
    std::vector<Metric> metrics;
};

struct Stat {
    double min = std::nan(""), mean = std::nan(""), max = std::nan(""), total = std::nan("");
    int arg_min = -1, arg_max = -1, n = 0;
};

Stat stat_of(const Getter &g, const std::vector<Frame> &frames, const Frame &sum) {
    Stat s;
    double acc = 0;
    for (std::size_t i = 0; i < frames.size(); ++i) {
        const double v = g(frames[i]);
        if (std::isnan(v)) continue;
        if (!s.n || v < s.min) s.min = v, s.arg_min = static_cast<int>(i);
        if (!s.n || v > s.max) s.max = v, s.arg_max = static_cast<int>(i);
        acc += v;
        ++s.n;
    }
    if (s.n) s.mean = acc / s.n;
    s.total = g(sum);
    return s;
}

std::string group_digits(const std::string &digits) {  // "1234567" to "1,234,567"
    std::string out;
    int n = 0;
    for (std::size_t i = digits.size(); i-- > 0;) {
        out.insert(out.begin(), digits[i]);
        if (++n % 3 == 0 && i > 0 && std::isdigit(static_cast<unsigned char>(digits[i - 1]))) out.insert(out.begin(), ',');
    }
    return out;
}

std::string fmt(double v, Fmt f = Fmt::Int) {
    if (std::isnan(v)) return "-";
    char buf[64];
    switch (f) {
    case Fmt::Int: std::snprintf(buf, sizeof buf, "%.0f", v); break;
    case Fmt::Dec1: std::snprintf(buf, sizeof buf, "%.1f", v); break;
    case Fmt::Dec2: std::snprintf(buf, sizeof buf, "%.2f", v); break;
    case Fmt::Auto: std::snprintf(buf, sizeof buf, std::fabs(v) < 100.0 ? "%.1f" : "%.0f", v); break;
    }
    std::string s = buf;
    const bool neg = !s.empty() && s[0] == '-';
    if (neg) s.erase(0, 1);
    const std::size_t dot = s.find('.');
    const std::string whole = group_digits(s.substr(0, dot));
    return (neg ? "-" : "") + whole + (dot == std::string::npos ? "" : s.substr(dot));
}

std::string psm_name(u32 psm) {
    switch (psm) {
    case 0x00: return "CT32";
    case 0x01: return "CT24";
    case 0x02: return "CT16";
    case 0x0A: return "CT16S";
    case 0x13: return "T8";
    case 0x14: return "T4";
    case 0x1B: return "T8H";
    case 0x24: return "T4HL";
    case 0x2C: return "T4HH";
    case 0x30: return "Z32";
    case 0x31: return "Z24";
    case 0x32: return "Z16";
    case 0x3A: return "Z16S";
    default: {
        char b[16];
        std::snprintf(b, sizeof b, "0x%02X", psm);
        return b;
    }
    }
}

// The formats of a counter array as text: "CT32 97.0%, CT16 3.0%" (shares of at least 0.5%, largest first)
std::string shares(const Frame &sum, int base, std::size_t max_items = 4) {
    u64 total = 0;
    for (int i = 0; i < kPsm; ++i) total += sum.c[base + i];
    if (!total) return "-";
    std::vector<std::pair<u64, int>> v;
    for (int i = 0; i < kPsm; ++i)
        if (sum.c[base + i]) v.push_back({sum.c[base + i], i});
    std::sort(v.begin(), v.end(), [](const auto &a, const auto &b) { return a.first != b.first ? a.first > b.first : a.second < b.second; });
    std::string out;
    for (std::size_t i = 0; i < v.size() && i < max_items; ++i) {
        const double share = 100.0 * static_cast<double>(v[i].first) / static_cast<double>(total);
        if (share < 0.5 && i > 0) break;
        char b[48];
        std::snprintf(b, sizeof b, "%s%s %.1f%%", out.empty() ? "" : ", ", psm_name(static_cast<u32>(v[i].second)).c_str(), share);
        out += b;
    }
    return out;
}

// ----------------------------------------------------------------------------------
//  Markdown tables
// ----------------------------------------------------------------------------------

struct Table {
    std::vector<std::string> head;
    std::vector<std::vector<std::string>> rows;
    std::vector<bool> right;  // alignment of each column
    void print() const {
        std::printf("|");
        for (const auto &h : head) std::printf(" %s |", h.c_str());
        std::printf("\n|");
        for (std::size_t i = 0; i < head.size(); ++i) std::printf(right[i] ? " ---: |" : " --- |");
        std::printf("\n");
        for (const auto &r : rows) {
            std::printf("|");
            for (const auto &c : r) std::printf(" %s |", c.c_str());
            std::printf("\n");
        }
        std::printf("\n");
    }
};

// ----------------------------------------------------------------------------------
//  The tables of one dump
// ----------------------------------------------------------------------------------

std::vector<Group> make_groups(double picture_px) {
    std::vector<Group> g;
    {
        Group t{"GIF data and transfers", true, {}};
        t.metrics.push_back({"GIF quadwords, path 1", cnt(C_GIF + 1), Fmt::Int, true});
        t.metrics.push_back({"GIF quadwords, path 2", cnt(C_GIF + 2), Fmt::Int, true});
        t.metrics.push_back({"GIF quadwords, path 3", cnt(C_GIF + 3), Fmt::Int, true});
        t.metrics.push_back({"GIF quadwords, all paths", gif_all});
        t.metrics.push_back({"GIF data (KiB)", scale(gif_all, 16.0 / 1024.0), Fmt::Dec1});
        t.metrics.push_back({"IMAGE transfer data (KiB), IMAGE mode and HWREG", scale(image_bytes, 1.0 / 1024.0), Fmt::Dec1});
        t.metrics.push_back({"transfers host to local (TRXDIR 0)", cnt(C_X_DIR + 0), Fmt::Int, true});
        t.metrics.push_back({"transfers local to local (TRXDIR 2)", cnt(C_X_DIR + 2), Fmt::Int, true});
        t.metrics.push_back({"pixels copied local to local (TRXREG)", cnt(C_L2L_PX), Fmt::Int, true});
        t.metrics.push_back({"reads local to host (KiB)", scale(cnt(C_READ_QW), 16.0 / 1024.0), Fmt::Dec1, true});
        t.metrics.push_back({"CLUT load requests (TEX0 CLD 1 to 5)", cnt(C_CLUT), Fmt::Int, true});
        g.push_back(t);
    }
    {
        Group t{"Register writes", true, {}};
        t.metrics.push_back({"register writes, all", writes});
        t.metrics.push_back({"vertex (XYZ2, XYZF2, XYZ3, XYZF3)", cnt(C_W_XYZ)});
        t.metrics.push_back({"vertex attribute (RGBAQ, ST, UV, FOG)", cnt(C_W_ATTR)});
        t.metrics.push_back({"PRIM", cnt(C_W_PRIM)});
        t.metrics.push_back({"TEX0_x, TEX2_x", cnt(C_W_TEX0)});
        t.metrics.push_back({"FRAME_x", cnt(C_W_FRAME)});
        t.metrics.push_back({"HWREG", cnt(C_W_HWREG), Fmt::Int, true});
        t.metrics.push_back({"other registers", [](const Frame &f) {
                                 return writes(f) - static_cast<double>(f.c[C_W_XYZ] + f.c[C_W_ATTR] + f.c[C_W_PRIM] + f.c[C_W_TEX0] + f.c[C_W_FRAME] + f.c[C_W_HWREG]);
                             }});
        g.push_back(t);
    }
    {
        Group t{"Kicks and primitives", true, {}};
        t.metrics.push_back({"kicks (XYZ2, XYZF2 writes), all types", kicks});
        for (int i = 0; i < kTypes; ++i) t.metrics.push_back({std::string("kicks, ") + kTypeName[i], cnt(C_KICK + i), Fmt::Int, true});
        t.metrics.push_back({"vertex writes without kick (XYZ3, XYZF3)", adcs, Fmt::Int, true});
        t.metrics.push_back({"primitives, all types", prims});
        for (int i = 0; i < kTypes; ++i) t.metrics.push_back({std::string("primitives, ") + kTypeName[i], cnt(C_PRIM + i), Fmt::Int, true});
        t.metrics.push_back({"vertex writes for each primitive", [](const Frame &f) { return prims(f) > 0 ? (kicks(f) + adcs(f)) / prims(f) : std::nan(""); }, Fmt::Dec2});
        t.metrics.push_back({"primitives with texture (PRIM TME)", cnt(C_P_TME), Fmt::Int, true});
        t.metrics.push_back({"primitives with texture, share (%)", ratio(cnt(C_P_TME), prims, 100.0), Fmt::Dec1});
        t.metrics.push_back({"primitives with alpha blend (PRIM ABE)", cnt(C_P_ABE), Fmt::Int, true});
        t.metrics.push_back({"primitives with alpha blend, share (%)", ratio(cnt(C_P_ABE), prims, 100.0), Fmt::Dec1});
        t.metrics.push_back({"primitives with Gouraud shading (PRIM IIP)", cnt(C_P_IIP), Fmt::Int, true});
        t.metrics.push_back({"primitives with Gouraud shading, share (%)", ratio(cnt(C_P_IIP), prims, 100.0), Fmt::Dec1});
        t.metrics.push_back({"primitives with fog (PRIM FGE)", cnt(C_P_FGE), Fmt::Int, true});
        t.metrics.push_back({"primitives with fixed UV (PRIM FST)", cnt(C_P_FST), Fmt::Int, true});
        t.metrics.push_back({"primitives with antialiasing (PRIM AA1)", cnt(C_P_AA1), Fmt::Int, true});
        t.metrics.push_back({"primitives with Z test (TEST ZTE)", cnt(C_P_ZTE), Fmt::Int, true});
        t.metrics.push_back({"primitives of context 2 (PRIM CTXT)", cnt(C_P_CTX2), Fmt::Int, true});
        t.metrics.push_back({"textured primitives with bilinear flag (TEX1 MMAG)", cnt(C_P_BILIN), Fmt::Int, true});
        g.push_back(t);
    }
    {
        Group t{"Pixels (estimate, before depth test, alpha test and write mask)", true, {}};
        t.metrics.push_back({"pixels, all primitives", pixels});
        for (int i = 0; i < kTypes; ++i) t.metrics.push_back({std::string("pixels, ") + kTypeName[i], dbl(D_PX_TYPE + i), Fmt::Int, true});
        t.metrics.push_back({"pixels of textured primitives", dbl(D_PX_TME), Fmt::Int, true});
        t.metrics.push_back({"pixels of textured primitives, share (%)", ratio(dbl(D_PX_TME), pixels, 100.0), Fmt::Dec1});
        t.metrics.push_back({"pixels with bilinear flag", dbl(D_PX_BILIN), Fmt::Int, true});
        t.metrics.push_back({"pixels with alpha blend", dbl(D_PX_ABE), Fmt::Int, true});
        t.metrics.push_back({"pixels with alpha blend, share (%)", ratio(dbl(D_PX_ABE), pixels, 100.0), Fmt::Dec1});
        t.metrics.push_back({"pixels with Gouraud shading", dbl(D_PX_IIP), Fmt::Int, true});
        t.metrics.push_back({"pixels with Z test", dbl(D_PX_ZTE), Fmt::Int, true});
        t.metrics.push_back({"pixels for each primitive", ratio(pixels, prims), Fmt::Dec1});
        g.push_back(t);
    }
    {
        // Headroom of a GS at 250 MHz with one pixel in each clock. The first metric of each row set is the load, the last ones the margin.
        Group t{"Headroom of a GS at 250 MHz, one pixel in each clock, 60 Hz frame (estimate)", false, {}};
        const double b = kBudget;
        t.metrics.push_back({"fill clocks, one for each pixel (% of frame budget)", scale(pixels, 100.0 / b), Fmt::Dec1});
        t.metrics.push_back({"register writes, one for each clock (% of frame budget)", scale(writes, 100.0 / b), Fmt::Dec2});
        t.metrics.push_back({"GIF quadwords, one for each clock (% of frame budget)", scale(gif_all, 100.0 / b), Fmt::Dec2});
        t.metrics.push_back({"IMAGE and copy clocks, 4 bytes or 1 pixel in each clock (% of frame budget)", scale(xfer_clocks, 100.0 / b), Fmt::Dec2});
        t.metrics.push_back({"fill, IMAGE and copy together, no overlap (% of frame budget)", [b](const Frame &f) { return 100.0 * (pixels(f) + xfer_clocks(f)) / b; }, Fmt::Dec1});
        t.metrics.push_back({"margin of the frame budget, no overlap (%)", [b](const Frame &f) { return 100.0 - 100.0 * (pixels(f) + xfer_clocks(f)) / b; }, Fmt::Dec1, false, true});
        t.metrics.push_back({"clocks for each primitive if setup overlaps fill (budget / primitives)", ratio([b](const Frame &) { return b; }, prims), Fmt::Dec1, false, true});
        t.metrics.push_back({"clocks for each primitive left after fill, IMAGE and copy",
                             ratio([b](const Frame &f) { return b - pixels(f) - xfer_clocks(f); }, prims), Fmt::Dec1, false, true});
        if (picture_px > 0) t.metrics.push_back({"overdraw: pixels for each picture pixel", scale(pixels, 1.0 / picture_px), Fmt::Dec2});
        g.push_back(t);
    }
    return g;
}

void print_group(const Group &g, const Result &r) {
    Table t;
    t.head = {"Metric"};
    if (g.totals) t.head.push_back("Total");
    t.head.insert(t.head.end(), {"Min", "Mean", "Max", g.totals ? "Frame of max" : "Worst frame"});
    t.right.assign(t.head.size(), true);
    t.right[0] = false;
    for (const Metric &m : g.metrics) {
        const Stat s = stat_of(m.get, r.frames, r.sum);
        if (m.hide_zero && (std::isnan(s.total) || s.total == 0)) continue;
        std::vector<std::string> row{m.name};
        if (g.totals) row.push_back(fmt(s.total, m.fmt));
        row.push_back(fmt(s.min, m.fmt));
        row.push_back(fmt(s.mean, m.fmt));
        row.push_back(fmt(s.max, m.fmt));
        const int arg = m.worst_min ? s.arg_min : s.arg_max;
        row.push_back(arg >= 0 && s.min != s.max ? std::to_string(arg) : "-");  // "-": the value is the same in all frames
        t.rows.push_back(row);
    }
    std::printf("#### %s\n\n", g.title.c_str());
    t.print();
}

void print_formats(const Result &r) {
    struct Col {
        const char *title;
        int base;
    };
    const Col cols[] = {{"FRAME_x format, primitives", C_FB_PSM}, {"TEX0_x format, textured primitives", C_TEX_PSM}, {"ZBUF_x format, primitives with Z test", C_Z_PSM},
                        {"IMAGE bytes, BITBLTBUF DPSM", C_IMG_PSM}};
    Table t;
    t.head = {"Format"};
    for (const Col &c : cols) t.head.insert(t.head.end(), {c.title, "share (%)"});
    t.right.assign(t.head.size(), true);
    t.right[0] = false;
    u64 totals[4] = {};
    for (int k = 0; k < 4; ++k)
        for (int p = 0; p < kPsm; ++p) totals[k] += r.sum.c[cols[k].base + p];
    for (int p = 0; p < kPsm; ++p) {
        bool any = false;
        for (const Col &c : cols) any |= r.sum.c[c.base + p] != 0;
        if (!any) continue;
        std::vector<std::string> row{psm_name(static_cast<u32>(p))};
        for (int k = 0; k < 4; ++k) {
            const u64 v = r.sum.c[cols[k].base + p];
            row.push_back(v ? fmt(static_cast<double>(v)) : "-");
            row.push_back(v ? fmt(100.0 * static_cast<double>(v) / static_cast<double>(totals[k]), Fmt::Dec1) : "-");
        }
        t.rows.push_back(row);
    }
    std::printf("#### Formats (sum of all frames)\n\n");
    if (t.rows.empty()) std::printf("No primitive and no transfer.\n\n");
    else t.print();
}

// Primitives of the register stream and primitives_drawn() of the CPU GS, frame by frame
struct Check {
    bool pass;
    u64 own, runtime;
    std::size_t bad_frames;
};

Check check_of(const Result &r) {
    Check c{true, 0, 0, 0};
    for (const Frame &f : r.frames) {
        const u64 own = sum_counters(f, C_PRIM, kTypes);
        c.own += own;
        c.runtime += f.c[C_RT_PRIMS];
        if (own != f.c[C_RT_PRIMS]) ++c.bad_frames;
    }
    c.pass = c.bad_frames == 0;
    return c;
}

void print_dump(const Result &r) {
    std::printf("### %s\n\n", r.name.c_str());
    if (r.meta.status) {
        std::printf("FAIL: %s\n\n", r.meta.error);
        return;
    }
    const Check chk = check_of(r);
    const double picture_px = static_cast<double>(r.meta.pic_w) * r.meta.pic_h;
    std::printf("- File: `%s` (%.1f MiB)\n", r.path.c_str(), static_cast<double>(r.file_bytes) / (1024.0 * 1024.0));
    std::printf("- Records: GIF %s, READ %s, RESET %s, VSYNC %s\n", fmt(static_cast<double>(r.meta.records[1])).c_str(), fmt(static_cast<double>(r.meta.records[2])).c_str(),
                fmt(static_cast<double>(r.meta.records[3])).c_str(), fmt(static_cast<double>(r.meta.records[4])).c_str());
    std::printf("- Frames: %u (between VSYNC records, numbered from 0).", r.meta.frames);
    if (r.meta.tail_gif_qw || r.meta.tail_writes)
        std::printf(" After the last VSYNC record: %s GIF quadwords and %s register writes (not counted).", fmt(static_cast<double>(r.meta.tail_gif_qw)).c_str(),
                    fmt(static_cast<double>(r.meta.tail_writes)).c_str());
    if (r.meta.truncated) std::printf(" The file ends inside a record.");
    std::printf("\n");
    if (r.meta.pic_w) std::printf("- Picture size of gs::display at the last VSYNC: %ux%u (CRT mode 0x%X, PAL flag %u)\n", r.meta.pic_w, r.meta.pic_h, r.meta.crt_mode, r.meta.pal);
    else std::printf("- Picture size: not known (no display circuit enabled at the last VSYNC)\n");
    std::printf("- Check, primitives of the register stream against primitives_drawn() of the CPU GS: **%s** (%s against %s, %zu frames differ)\n\n", chk.pass ? "PASS" : "FAIL",
                fmt(static_cast<double>(chk.own)).c_str(), fmt(static_cast<double>(chk.runtime)).c_str(), chk.bad_frames);
    if (r.frames.empty()) {
        std::printf("No complete frame.\n\n");
        return;
    }
    const std::vector<Group> groups = make_groups(picture_px);
    std::printf("Min, mean and max are values of one frame over %zu frames. Total is the sum of all frames (for a share or a ratio: the ratio of the sums). "
                "A \"-\" in the last column means that the value is the same in all frames.\n\n", r.frames.size());
    for (std::size_t i = 0; i < groups.size(); ++i) {
        print_group(groups[i], r);
        if (i == 2) print_formats(r);  // after the primitives
    }
}

// ----------------------------------------------------------------------------------
//  The summary over all dumps
// ----------------------------------------------------------------------------------

struct Worst {
    double value = std::nan("");
    std::string dump;
    int frame = -1;
};

void keep_worst(Worst &w, double v, const std::string &dump, int frame, bool want_min) {
    if (std::isnan(v)) return;
    if (std::isnan(w.value) || (want_min ? v < w.value : v > w.value)) w.value = v, w.dump = dump, w.frame = frame;
}

std::string mix_of(const Frame &sum) {  // primitive mix for each type
    const double total = prims(sum);
    if (total <= 0) return "-";
    std::vector<std::pair<double, int>> v;
    for (int i = 0; i < kTypes; ++i)
        if (sum.c[C_PRIM + i]) v.push_back({static_cast<double>(sum.c[C_PRIM + i]), i});
    std::sort(v.begin(), v.end(), [](const auto &a, const auto &b) { return a.first > b.first; });
    std::string out;
    for (std::size_t i = 0; i < v.size() && i < 3; ++i) {
        const double share = 100.0 * v[i].first / total;
        if (share < 0.5) break;
        char b[64];
        std::snprintf(b, sizeof b, "%s%s %.1f%%", out.empty() ? "" : ", ", kTypeName[v[i].second], share);
        out += b;
    }
    return out;
}

void print_summary(const std::vector<Result> &results) {
    std::vector<const Result *> good;
    for (const Result &r : results)
        if (!r.meta.status && !r.frames.empty()) good.push_back(&r);

    std::printf("### Input stream for each frame\n\n");
    {
        Table t;
        t.head = {"Dump", "Frames", "GIF quadwords mean", "max", "Register writes mean", "max", "IMAGE KiB mean", "max"};
        t.right.assign(t.head.size(), true);
        t.right[0] = false;
        for (const Result *r : good) {
            const Stat g = stat_of(gif_all, r->frames, r->sum), w = stat_of(writes, r->frames, r->sum);
            const Getter ik = scale(image_bytes, 1.0 / 1024.0);
            const Stat i = stat_of(ik, r->frames, r->sum);
            t.rows.push_back({r->name, std::to_string(r->frames.size()), fmt(g.mean, Fmt::Auto), fmt(g.max), fmt(w.mean, Fmt::Auto), fmt(w.max), fmt(i.mean, Fmt::Dec1), fmt(i.max, Fmt::Dec1)});
        }
        t.print();
    }

    std::printf("### Primitives for each frame\n\n");
    {
        Table t;
        t.head = {"Dump", "Primitives mean", "max", "Vertex kicks mean", "Mix of types", "Textured (%)", "Alpha blend (%)", "Gouraud (%)"};
        t.right.assign(t.head.size(), true);
        t.right[0] = t.right[4] = false;
        for (const Result *r : good) {
            const Stat p = stat_of(prims, r->frames, r->sum), k = stat_of(kicks, r->frames, r->sum);
            const double pt = prims(r->sum);
            const auto share = [&](int idx) { return pt > 0 ? fmt(100.0 * static_cast<double>(r->sum.c[idx]) / pt, Fmt::Dec1) : std::string("-"); };
            t.rows.push_back({r->name, fmt(p.mean, Fmt::Auto), fmt(p.max), fmt(k.mean, Fmt::Auto), mix_of(r->sum), share(C_P_TME), share(C_P_ABE), share(C_P_IIP)});
        }
        t.print();
    }

    std::printf("### Formats (shares of primitives, textured primitives and IMAGE bytes of all frames)\n\n");
    {
        Table t;
        t.head = {"Dump", "FRAME_x format", "TEX0_x format (textured primitives)", "IMAGE bytes (DPSM)"};
        t.right.assign(t.head.size(), false);
        for (const Result *r : good) t.rows.push_back({r->name, shares(r->sum, C_FB_PSM), shares(r->sum, C_TEX_PSM), shares(r->sum, C_IMG_PSM)});
        t.print();
    }

    std::printf("### Fill and headroom (estimate, GS at 250 MHz, one pixel in each clock, 60 Hz)\n\n");
    std::printf("Frame budget: %s clocks. \"Fill\" is the number of estimated pixels. \"Transfer\" is IMAGE data at 4 bytes in each clock plus local copies at 1 pixel in each clock. "
                "No overlap of fill and transfer is the safe assumption.\n\n",
                fmt(kBudget).c_str());
    Worst w_gif, w_wr, w_prim, w_kick, w_img, w_px, w_fill, w_sum, w_setup, w_over;
    {
        Table t;
        t.head = {"Dump", "Picture", "Pixels mean", "max", "Overdraw mean", "max", "Fill mean (% of budget)", "max", "Fill and transfer max (%)", "Spare clocks for each primitive, min"};
        t.right.assign(t.head.size(), true);
        t.right[0] = t.right[1] = false;
        for (const Result *r : good) {
            const double picture_px = static_cast<double>(r->meta.pic_w) * r->meta.pic_h;
            const std::vector<Group> groups = make_groups(picture_px);
            const Group &h = groups.back();
            const auto find = [&](const char *prefix) -> const Metric * {
                for (const Metric &m : h.metrics)
                    if (m.name.rfind(prefix, 0) == 0) return &m;
                return nullptr;
            };
            const Stat px = stat_of(pixels, r->frames, r->sum);
            const Stat fill = stat_of(find("fill clocks")->get, r->frames, r->sum);
            const Stat both = stat_of(find("fill, IMAGE and copy together")->get, r->frames, r->sum);
            const Stat spare = stat_of(find("clocks for each primitive left")->get, r->frames, r->sum);
            const Metric *od = find("overdraw");
            const Stat over = od ? stat_of(od->get, r->frames, r->sum) : Stat{};
            const std::string picture = r->meta.pic_w ? std::to_string(r->meta.pic_w) + "x" + std::to_string(r->meta.pic_h) + (r->meta.pal ? " PAL" : " NTSC") : std::string("-");
            t.rows.push_back({r->name, picture, fmt(px.mean, Fmt::Auto), fmt(px.max), fmt(over.mean, Fmt::Dec2), fmt(over.max, Fmt::Dec2), fmt(fill.mean, Fmt::Dec1), fmt(fill.max, Fmt::Dec1),
                              fmt(both.max, Fmt::Dec1), fmt(spare.min, Fmt::Dec1)});
            const Stat g = stat_of(gif_all, r->frames, r->sum), wr = stat_of(writes, r->frames, r->sum), pr = stat_of(prims, r->frames, r->sum), ki = stat_of(kicks, r->frames, r->sum);
            const Stat im = stat_of(scale(image_bytes, 1.0 / 1024.0), r->frames, r->sum);
            keep_worst(w_gif, g.max, r->name, g.arg_max, false);
            keep_worst(w_wr, wr.max, r->name, wr.arg_max, false);
            keep_worst(w_prim, pr.max, r->name, pr.arg_max, false);
            keep_worst(w_kick, ki.max, r->name, ki.arg_max, false);
            keep_worst(w_img, im.max, r->name, im.arg_max, false);
            keep_worst(w_px, px.max, r->name, px.arg_max, false);
            keep_worst(w_fill, fill.max, r->name, fill.arg_max, false);
            keep_worst(w_sum, both.max, r->name, both.arg_max, false);
            keep_worst(w_setup, spare.min, r->name, spare.arg_min, true);
            keep_worst(w_over, over.max, r->name, over.arg_max, false);
        }
        t.print();
    }

    std::printf("### Worst frame over all dumps\n\n");
    {
        Table t;
        t.head = {"Quantity for one frame", "Value", "Dump", "Frame"};
        t.right = {false, true, false, true};
        const auto row = [&](const char *name, const Worst &w, Fmt f = Fmt::Int) {
            t.rows.push_back({name, fmt(w.value, f), w.dump.empty() ? "-" : w.dump, w.frame >= 0 ? std::to_string(w.frame) : "-"});
        };
        row("GIF quadwords", w_gif);
        row("register writes", w_wr);
        row("vertex kicks", w_kick);
        row("primitives", w_prim);
        row("IMAGE data (KiB)", w_img, Fmt::Dec1);
        row("estimated pixels", w_px);
        row("overdraw (pixels for each picture pixel)", w_over, Fmt::Dec2);
        row("fill (% of frame budget)", w_fill, Fmt::Dec1);
        row("fill and transfer (% of frame budget)", w_sum, Fmt::Dec1);
        row("spare clocks for each primitive after fill and transfer (smallest value)", w_setup, Fmt::Dec1);
        t.print();
    }

    // The text for the design. The numbers come from the tables above.
    std::printf("### What the numbers mean for a GS at 250 MHz with one pixel in each clock (estimate)\n\n");
    std::printf("These statements are estimates. They hold only for the %zu homebrew programs and for the model below.\n\n", good.size());
    std::printf("Model:\n\n");
    std::printf("1. The GS runs at 250 MHz. One frame at 60 Hz has %s clocks.\n", fmt(kBudget).c_str());
    std::printf("2. The fill unit writes one pixel in each clock. It needs one clock for each estimated pixel, also for a pixel that fails the depth test.\n");
    std::printf("3. Texture, depth and frame buffer accesses do not stop the fill unit. This is the target of the design and not a result.\n");
    std::printf("4. The input takes one register write or one GIF quadword in each clock. IMAGE data takes 4 bytes in each clock. A local copy takes one pixel in each clock.\n");
    std::printf("5. Fill and transfer use the GS memory one after the other. The fill rows count no clock for the setup of a primitive. The two setup rows show how many clocks are left for it.\n\n");
    std::printf("Result:\n\n");
    std::printf("- The largest fill load is %s%% of the frame budget (%s, frame %d). Fill and transfer together are at most %s%% (%s, frame %d). The margin is at least %s%%.\n",
                fmt(w_fill.value, Fmt::Dec1).c_str(), w_fill.dump.c_str(), w_fill.frame, fmt(w_sum.value, Fmt::Dec1).c_str(), w_sum.dump.c_str(), w_sum.frame,
                fmt(100.0 - w_sum.value, Fmt::Dec1).c_str());
    std::printf("- The largest overdraw is %s pixels for each picture pixel (%s, frame %d).\n", fmt(w_over.value, Fmt::Dec2).c_str(), w_over.dump.c_str(), w_over.frame);
    std::printf("- The register input is not a limit: the largest frame has %s writes (%s%% of the budget at one write in each clock). The largest GIF load is %s quadwords (%s%%).\n",
                fmt(w_wr.value).c_str(), fmt(100.0 * w_wr.value / kBudget, Fmt::Dec2).c_str(), fmt(w_gif.value).c_str(), fmt(100.0 * w_gif.value / kBudget, Fmt::Dec2).c_str());
    std::printf("- Setup of a primitive is the tighter limit. After fill and transfer, the smallest value is %s clocks for each primitive (%s, frame %d). "
                "If setup does not overlap fill, the setup unit must need fewer clocks for a primitive than this value.\n",
                fmt(w_setup.value, Fmt::Dec1).c_str(), w_setup.dump.c_str(), w_setup.frame);
    std::printf("- The largest IMAGE load is %s KiB in one frame (%s, frame %d).\n\n", fmt(w_img.value, Fmt::Dec1).c_str(), w_img.dump.c_str(), w_img.frame);
    std::printf("Limits of the estimate: the programs are homebrew samples, no game. The CPU GS samples at integer coordinates. SCISSOR is the only clip. "
                "A real game can draw many more pixels. PAL (50 Hz) gives 20%% more clocks in a frame.\n\n");
}

// ----------------------------------------------------------------------------------
//  Self test of the pixel estimate against the CPU GS
// ----------------------------------------------------------------------------------

// Sends random primitives to the CPU GS. For each primitive: the estimate of the recorder against the number of
// pixels that change in the frame buffer. The frame buffer is empty and the primitive writes a colour that is not zero.
int selftest(unsigned n) {
    ::setenv("PS2_GS", "cpu", 0);
    ::unsetenv("PS2_GS_DUMP");
    ps2::gs::init();
    std::vector<Frame> frames;
    auto owned = std::make_unique<Recorder>(frames);
    Recorder *rec = owned.get();
    ps2::gs::tap::attach(std::move(owned));
    ps2::gs::render_reset();
    constexpr u32 kFbw = 10;  // 640 pixels
    ps2::gs::write(0x1A, 1);  // PRMODECONT: PRIM has the attributes
    ps2::gs::write(0x4C, static_cast<u64>(kFbw) << 16);  // FRAME_1: FBP 0, CT32, no mask
    ps2::gs::write(0x4E, 0x100 | (1ull << 32));         // ZBUF_1: far from the frame buffer, no Z write
    ps2::gs::write(0x47, 0);                            // TEST_1: no alpha test, no depth test
    ps2::gs::write(0x01, 0x3F800000FFFFFFFFull);        // RGBAQ: white, Q 1.0
    std::mt19937_64 rng(20261107);
    const int types[4] = {0, 1, 3, 6};
    struct Row {
        u64 n = 0, exact = 0;
        double est = 0, act = 0;
        i64 max_diff = 0;
    } rows[4];
    u64 zero_pixels = 0;
    for (unsigned k = 0; k < n; ++k) {
        const int ti = static_cast<int>(rng() % 4), type = types[ti];
        // One primitive in three has whole pixel positions (offset and vertices): the sample points are then on the edges
        const bool whole = rng() % 3 == 0;
        u32 ofx = 0x1000 + static_cast<u32>(rng() % 0x6000), ofy = 0x1000 + static_cast<u32>(rng() % 0x6000);
        if (whole) ofx &= ~15u, ofy &= ~15u;
        const u32 sx0 = static_cast<u32>(rng() % 31), sy0 = static_cast<u32>(rng() % 31);
        const u32 sx1 = sx0 + 60 + static_cast<u32>(rng() % (68 - sx0)), sy1 = sy0 + 60 + static_cast<u32>(rng() % (68 - sy0));
        const u32 mask = static_cast<u32>(rng() % 4);
        ps2::gs::write(0x18, ofx | (static_cast<u64>(ofy) << 32));
        ps2::gs::write(0x40, sx0 | (static_cast<u64>(sx1) << 16) | (static_cast<u64>(sy0) << 32) | (static_cast<u64>(sy1) << 48));
        ps2::gs::write(0x22, mask);
        ps2::gs::write(0x00, static_cast<u64>(type));  // PRIM: no attribute
        const int spreads[4] = {24, 100, 400, 1200};
        const int spread = spreads[rng() % 4], cx = static_cast<int>(rng() % 2048), cy = static_cast<int>(rng() % 2048);
        const double before = rec->cur.d[D_PX];
        const int need = kNeeded[type];
        for (int i = 0; i < need; ++i) {
            int x = cx + static_cast<int>(rng() % (2 * spread + 1)) - spread, y = cy + static_cast<int>(rng() % (2 * spread + 1)) - spread;
            if (whole) x &= ~15, y &= ~15;
            const u32 vx = static_cast<u32>(static_cast<int>(ofx) + x) & 0xFFFF, vy = static_cast<u32>(static_cast<int>(ofy) + y) & 0xFFFF;
            ps2::gs::write(0x05, vx | (static_cast<u64>(vy) << 16));  // XYZ2
        }
        const double est = rec->cur.d[D_PX] - before;
        u64 act = 0;
        for (u32 y = sy0; y <= sy1; ++y)
            for (u32 x = sx0; x <= sx1; ++x)
                if (ps2::gs::read_pixel(0, 0, kFbw, x, y)) {
                    ++act;
                    ps2::gs::write_pixel(0, 0, kFbw, x, y, 0);
                }
        Row &row = rows[ti];
        ++row.n;
        row.est += est;
        row.act += static_cast<double>(act);
        const i64 diff = static_cast<i64>(est) - static_cast<i64>(act);
        row.exact += diff == 0;
        row.max_diff = std::max(row.max_diff, diff < 0 ? -diff : diff);
        zero_pixels += act == 0;
    }
    ps2::gs::tap::attach(nullptr);
    bool pass = true;
    std::printf("## Self test of the pixel estimate\n\n");
    std::printf("%u random primitives (a third with whole pixel positions) went to the CPU GS. The pixels that changed in the empty frame buffer are the reference. "
                "The estimate of the tool must be equal. The test has no depth test, no alpha blend and no texture.\n\n", n);
    std::printf("| Type | Primitives | Exact | Estimate | CPU GS | Largest difference |\n| --- | ---: | ---: | ---: | ---: | ---: |\n");
    for (int i = 0; i < 4; ++i) {
        const Row &r = rows[i];
        std::printf("| %s | %" PRIu64 " | %" PRIu64 " | %.0f | %.0f | %lld |\n", kTypeName[types[i]], r.n, r.exact, r.est, r.act, r.max_diff);
        // A sprite, a point and a line must be exact. A triangle can differ at the edges (float edge function of the CPU GS).
        const double tolerance = types[i] == 3 ? 0.001 * r.act + 2 : 0;
        if (std::fabs(r.est - r.act) > tolerance) pass = false;
        if (types[i] != 3 && r.exact != r.n) pass = false;
    }
    std::printf("\nPrimitives without a pixel in the scissor: %" PRIu64 ". Result: **%s**\n\n", zero_pixels, pass ? "PASS" : "FAIL");
    return pass ? 0 : 1;
}

std::string command_line(int argc, char **argv) {
    std::string s;
    for (int i = 0; i < argc; ++i) s += (i ? " " : "") + std::string(argv[i]);
    return s;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc >= 2 && std::string(argv[1]) == "--selftest") return selftest(argc > 2 ? static_cast<unsigned>(std::strtoul(argv[2], nullptr, 10)) : kSelfTestPrimitives);
    std::size_t jobs = std::max(1u, std::thread::hardware_concurrency());
    std::vector<std::string> paths;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "-j" && i + 1 < argc) jobs = std::max<std::size_t>(1, std::strtoul(argv[++i], nullptr, 10));
        else if (!a.empty() && a[0] == '-') {
            std::fprintf(stderr, "usage: gs_dump_stats [-j JOBS] DUMP... > stats.md | gs_dump_stats --selftest [N]\n");
            return 2;
        } else paths.push_back(a);
    }
    if (paths.empty()) {
        std::fprintf(stderr, "usage: gs_dump_stats [-j JOBS] DUMP... > stats.md | gs_dump_stats --selftest [N]\n");
        return 2;
    }
    const std::vector<Result> results = run_all(paths, jobs);

    std::printf("# GS dump workload statistics\n\n");
    std::printf("Tool: `firmware/recomp/tools/gs_dump_stats.cpp`. Command: `%s`\n\n", command_line(argc, argv).c_str());
    std::printf("## Method and limits\n\n");
    std::printf("- The tool replays each GS dump with the CPU GS of ps2-native-recomp. A tap backend records the GIF data, each register write after the GIF unpack and each IMAGE quadword.\n");
    std::printf("- A frame is the part of the stream between two VSYNC records. The data after the last VSYNC record does not count. Frame 0 includes the start of the program.\n");
    std::printf("- Kicks are XYZ2 and XYZF2 writes. The PRIM type (bits 2 to 0) at the write gives the type. XYZ3 and XYZF3 add a vertex without a kick.\n");
    std::printf("- A primitive is a kick that completes a primitive: 1 vertex for a point, 2 for a line and a sprite, 3 for a triangle. A line strip needs 2 vertices for the first line and 1 for each next line. "
                "A triangle strip and a triangle fan need 3 vertices for the first triangle and 1 for each next triangle.\n");
    std::printf("- The tool keeps its own copy of the registers and follows the vertex queue of the CPU GS. The check line of each dump compares the primitives with `primitives_drawn()` of the CPU GS.\n");
    std::printf("- PRIM attributes (TME, ABE, IIP, FGE, FST, AA1, CTXT) come from PRIM if PRMODECONT.AC is 1, else from PRMODE (as the CPU GS). Formats come from the context of the primitive.\n");
    std::printf("- **Pixels are an estimate.** For each primitive the tool counts the sample points that the CPU GS can write after the XYOFFSET and SCISSOR clip: "
                "sprite = exact count in the clipped rectangle, triangle = exact count in each row (integer arithmetic, left edge in, right edge out), "
                "line = the pixels of the line loop of the CPU GS that are inside the scissor, point = 1 if inside. SCANMSK 2 and 3 skip rows.\n");
    std::printf("- The estimate does not include the depth test, the alpha test, the write mask and the frame buffer width. The CPU GS samples at integer coordinates and the real GS samples at pixel centers. "
                "The count can differ by a small value at the edges.\n");
    std::printf("- Rows for a share or a ratio: Min, Mean and Max are the values of single frames (a frame without a divisor has no value). Total is the ratio of the sums.\n");
    std::printf("- Texture filter: the CPU GS looks only at TEX1 MMAG. The row with the bilinear flag uses the same flag. MMIN and mip levels are not counted.\n\n");

    std::printf("## Summary over all dumps\n\n");
    print_summary(results);
    const int selftest_rc = selftest(kSelfTestPrimitives);  // the parent has not used the CPU GS: the state is clean
    std::printf("## Tables of each dump\n\n");
    for (const Result &r : results) print_dump(r);

    int failed = selftest_rc ? 1 : 0;
    for (const Result &r : results) {
        if (r.meta.status) ++failed;
        else if (!check_of(r).pass) ++failed;
    }
    std::fprintf(stderr, "gs_dump_stats: %zu dumps, %d with a problem (self test %s)\n", results.size(), failed, selftest_rc ? "FAIL" : "PASS");
    return failed ? 1 : 0;
}
