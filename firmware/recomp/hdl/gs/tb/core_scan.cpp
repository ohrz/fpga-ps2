// ----------------------------------------------------------------------------------
//  Title      : Scanner: does a GS dump use only what gs_core supports (PLAN M5f)
//  File       : core_scan.cpp
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-07
// ----------------------------------------------------------------------------------
//  Description: core_scan DUMP
//               Replays the dump with the CPU GS and a tap backend that sees the register writes.
//               At each VSYNC record, it prints the counts since the start of the dump:
//               sprites drawn, and the uses of features that gs_core does not support
//               (other primitives, TME, ABE, FGE, alpha test, Z test, DATE, FBMSK, DTHE,
//               image transfers, formats). The text "old=ok" means that the picture of this
//               frame only needs untextured SPRITE primitives with a flat colour, no blend.
//               The text "new=ok" means that gs_core with gs_tri and gs_blend can draw it:
//               untextured SPRITE and TRIANGLE primitives (IIP 0), ABE, FBMSK, FBA, PABE, COLCLAMP,
//               formats PSMCT32, PSMCT24, PSMCT16, PSMCT16S. Counts for the new parts:
//               tri (triangle kicks), IIP (Gouraud), tri_big (a bounding box above 180 pixels),
//               psm_<hex> for each FRAME format.
//               The text "z=ok" means that gs_core with gs_pixel, gs_tri_iip and gs_line can draw it: all of "new" and
//               also POINT, LINE and LINESTRIP, Gouraud triangles, Z test and Z write (ZBUF Z32, Z24, Z16, Z16S) and DATE.
//               It is "NOT-ok" for TME, FGE, AA1 is ignored, a line with ZTE and different Z values at the two vertices
//               (line_zgrad), a Gouraud triangle or a triangle with a Z gradient and a box above 180 pixels
//               (tri_iip_big), a ZBUF format that is not a Z format with ZTE (zfmt_bad), PSM4 and other formats.
//               The text "tex=ok" means that gs_core with the IMAGE transfer (gs_xfer, TRXDIR 0) and the texture units
//               (gs_sprite_uv, gs_tri_stq, gs_texture) can draw it: all of "z" and also TME on SPRITE and TRIANGLE
//               primitives with the nearest filter or the bilinear filter (TEX1 MMAG), IMAGE data and host to local transfers.
//               It is "NOT-ok" for TME on a point or a line (tex_pl), a transfer with TRXDIR 1 or 2
//               (xfer_other), a read of GS memory and the other "z" reasons (FGE, formats, line_zgrad, tri_iip_big).
//               Counts for the texture: TME (textured primitives), FST and STQ, tpsm_<hex> (texture format),
//               tfx_<n>, tcc, tex_pix (an estimate of the textured pixels: sprite area, half of the box of a triangle),
//               xfer_h2l (TRXDIR 0), xfer_other, imgpsm_<hex> (DPSM of each transfer).
//               Counts for these parts: point, line (also strips), tri_iip (triangles that gs_tri_iip draws),
//               tri_iip_big, tri_flat_big (triangles of gs_tri with a box above 180 pixels), line_zgrad,
//               zfmt_bad, ZTE (Z test enabled), ZWRITE (ZTE and ZMSK = 0).
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
#include "gs/dump.hpp"
#include "gs/gif.hpp"
#include "gs/gs.hpp"
#include "gs/tap.hpp"

#include <algorithm>
#include <cinttypes>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <vector>
#include <memory>
#include <string>

namespace {

class Scan final : public ps2::gs::tap::Backend {
public:
    bool wants_registers() const override { return true; }
    void gif(int, const std::uint8_t *, std::uint32_t) override {}
    void read(std::uint32_t) override { ++v["read"]; }
    void reset(ps2::gs::tap::Reset) override {}
    void vsync(const ps2::gs::tap::Vsync &) override {}
    void image(const std::uint8_t *, std::uint32_t q) override { v["imageqw"] += q; }
    void reg(std::uint32_t r, std::uint64_t x) override {
        r &= 0xFF;
        switch (r) {
        case 0x00: prim = x; count = 0; break;
        case 0x01: rgbaq = x; break;
        case 0x1A: prmodecont = x; break;
        case 0x1B: prmode = x; break;
        case 0x47: case 0x48: test[r - 0x47] = x; break;
        case 0x4C: case 0x4D: frame[r - 0x4C] = x; break;
        case 0x4E: case 0x4F: zbuf[r - 0x4E] = x; break;
        case 0x45: dthe = x; break;
        case 0x06: case 0x07: tex0[r - 0x06] = x; break;
        case 0x14: case 0x15: tex1[r - 0x14] = x; break;
        case 0x50: {
            bltbuf = x;
            break;
        }
        case 0x53:
            if ((x & 3) == 0) {
                ++v["xfer_h2l"];
                char nm[16];
                std::snprintf(nm, sizeof nm, "imgpsm_%02X", static_cast<unsigned>((bltbuf >> 56) & 0x3F));
                ++v[nm];
            } else if ((x & 3) != 3) {
                ++v["xfer_other"];
            }
            break;
        case 0x04: case 0x05: case 0x0C: case 0x0D: vertex(r == 0x04 || r == 0x05, x); break;
        default: break;
        }
    }
    void vertex(bool kick, std::uint64_t xyz) {
        const std::uint64_t a = (prmodecont & 1) ? (prim & 0x7FF) : ((prim & 7) | (prmode & 0x7F8));
        const int type = a & 7, ctx = (a >> 9) & 1;
        static const int need[8] = {1, 2, 2, 3, 3, 3, 2, 1};
        // vertex queue as in gs_vertex.vhd: the new vertex goes to slot count
        if (count == 3) count = 2;
        q[count] = xyz;
        qc[count] = rgbaq;
        ++count;
        if (count < need[type]) return;
        std::uint64_t k[3] = {q[0], q[1], q[2]};
        std::uint32_t kc[3] = {static_cast<std::uint32_t>(qc[0]), static_cast<std::uint32_t>(qc[1]), static_cast<std::uint32_t>(qc[2])};
        switch (type) {
        case 2: q[0] = q[1]; qc[0] = qc[1]; count = 1; break;
        case 4: q[0] = q[1]; q[1] = q[2]; qc[0] = qc[1]; qc[1] = qc[2]; count = 2; break;
        case 5: q[1] = q[2]; qc[1] = qc[2]; count = 2; break;
        default: count = 0; break;
        }
        if (!kick) return;
        const std::uint64_t t = test[ctx], f = frame[ctx];
        if (type == 3 || type == 4 || type == 5) {
            ++v["tri"];
            if (a & 0x8) ++v["IIP"];
            int lo_x = 1 << 20, hi_x = -(1 << 20), lo_y = 1 << 20, hi_y = -(1 << 20);
            for (int i = 0; i < 3; ++i) {
                const int px = static_cast<int>(k[i] & 0xFFFF), py = static_cast<int>((k[i] >> 16) & 0xFFFF);
                lo_x = px < lo_x ? px : lo_x; hi_x = px > hi_x ? px : hi_x;
                lo_y = py < lo_y ? py : lo_y; hi_y = py > hi_y ? py : hi_y;
            }
            const bool big = hi_x - lo_x > 180 * 16 || hi_y - lo_y > 180 * 16;
            if (big) ++v["tri_big"];
            const bool zte = (t >> 16) & 1;
            const bool cflat = !(a & 0x8) || (kc[0] == kc[1] && kc[1] == kc[2]);
            const bool zflat = (k[0] >> 32) == (k[1] >> 32) && (k[1] >> 32) == (k[2] >> 32);
            if (!cflat || (zte && !zflat)) {
                ++v["tri_iip"];
                if (big) ++v["tri_iip_big"];
            } else if (big) ++v["tri_flat_big"];
        } else if (type != 6) {
            ++v[type == 0 ? "point" : type == 7 ? "prim_other" : "line"];
            if (type == 7) return;
            if (type != 0 && ((t >> 16) & 1) && (k[0] >> 32) != (k[1] >> 32)) ++v["line_zgrad"];
        }
        else ++v["sprites"];
        if (a & 0x10) {
            ++v["TME"];
            const std::uint64_t t0 = tex0[ctx], t1 = tex1[ctx];
            if (!shown_tex && std::getenv("CORE_SCAN_TEX")) {
                shown_tex = true;
                std::fprintf(stderr, "first TME: TEX0 %016llX FRAME %016llX ZBUF %016llX\n", static_cast<unsigned long long>(t0),
                             static_cast<unsigned long long>(frame[ctx]), static_cast<unsigned long long>(zbuf[ctx]));
            }
            if (type == 0 || type == 1 || type == 2) ++v["tex_pl"];
            if ((t1 >> 5) & 1) ++v["MMAG"];
            ++v[(a & 0x100) ? "FST" : "STQ"];
            char nm[16];
            std::snprintf(nm, sizeof nm, "tpsm_%02X", static_cast<unsigned>((t0 >> 20) & 0x3F));
            ++v[nm];
            std::snprintf(nm, sizeof nm, "tfx_%u", static_cast<unsigned>((t0 >> 35) & 3));
            ++v[nm];
            if ((t0 >> 34) & 1) ++v["tcc"];
            const int bx0 = static_cast<int>(k[0] & 0xFFFF), bx1 = static_cast<int>(k[1] & 0xFFFF), bx2 = static_cast<int>(k[2] & 0xFFFF);
            const int by0 = static_cast<int>((k[0] >> 16) & 0xFFFF), by1 = static_cast<int>((k[1] >> 16) & 0xFFFF), by2 = static_cast<int>((k[2] >> 16) & 0xFFFF);
            if (type == 6) {
                v["tex_pix"] += static_cast<std::uint64_t>(std::abs(bx1 - bx0) / 16) * static_cast<std::uint64_t>(std::abs(by1 - by0) / 16);
            } else if (type >= 3 && type <= 5) {
                const int w = std::max({bx0, bx1, bx2}) - std::min({bx0, bx1, bx2}), h = std::max({by0, by1, by2}) - std::min({by0, by1, by2});
                v["tex_pix"] += static_cast<std::uint64_t>(w / 16) * static_cast<std::uint64_t>(h / 16) / 2;
            }
        }
        if (a & 0x20) ++v["FGE"];
        if (a & 0x40) ++v["ABE"];
        if (a & 0x80) ++v["AA1"];
        if (t & 1) {  // alpha test: the colour is flat, so gs_core decides it for each primitive
            const std::uint32_t av = (rgbaq >> 24) & 0xFF, aref = (t >> 4) & 0xFF;
            bool pass;
            switch ((t >> 1) & 7) {
            case 0: pass = false; break;
            case 1: pass = true; break;
            case 2: pass = av < aref; break;
            case 3: pass = av <= aref; break;
            case 4: pass = av == aref; break;
            case 5: pass = av >= aref; break;
            case 6: pass = av > aref; break;
            default: pass = av != aref; break;
            }
            const int afail = (t >> 12) & 3;
            ++v["ate_gated"];
            if (!pass) {
                ++v["ate_failed"];
                if (afail == 3) ++v["ATE_RGB_ONLY"];
            }
        }
        if ((t >> 14) & 1) ++v["DATE"];
        if (((t >> 16) & 1) && ((t >> 17) & 3) != 1) ++v["ZTE_not_always"];
        if ((t >> 16) & 1) {
            ++v["ZTE"];
            const unsigned zf = (zbuf[ctx] >> 24) & 0xF;
            if (zf != 0 && zf != 1 && zf != 2 && zf != 0xA) ++v["zfmt_bad"];
            if (!((zbuf[ctx] >> 32) & 1)) ++v["ZWRITE"];
        }
        if ((t >> 16) & 1 && !((zbuf[ctx] >> 32) & 1)) ++v["ZWRITE_ignored"];
        if (f >> 32) ++v["FBMSK"];
        if (dthe & 1) ++v["DTHE"];
        const int psm = (f >> 24) & 0x3F;
        char name[16];
        std::snprintf(name, sizeof name, "psm_%02X", psm);
        ++v[name];
        if (psm == 0x14 || psm == 0x24 || psm == 0x2C) ++v["PSM4"];
        else if (psm != 0 && psm != 1 && psm != 2 && psm != 0x0A) ++v["PSM_other"];
    }
    std::map<std::string, std::uint64_t> v;
    std::uint64_t rgbaq = 0, prim = 0, prmodecont = 0, prmode = 0, dthe = 0, test[2] = {}, frame[2] = {}, zbuf[2] = {};
    std::uint64_t tex0[2] = {}, tex1[2] = {}, bltbuf = 0;
    bool shown_tex = false;
    int count = 0;
    std::uint64_t q[3] = {}, qc[3] = {};
};

}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    ps2::gs::dump::Reader reader(argv[1]);
    if (!reader.ok()) { std::fprintf(stderr, "core_scan: %s\n", reader.error().c_str()); return 1; }
    ::setenv("PS2_GS", "cpu", 0);
    ::unsetenv("PS2_GS_DUMP");
    ps2::gs::init();
    auto owned = std::make_unique<Scan>();
    Scan *s = owned.get();
    ps2::gs::tap::attach(std::move(owned));
    ps2::gs::render_reset();
    ps2::gif::render_reset();
    ps2::gs::dump::Reader::Record r;
    std::vector<std::uint8_t> scratch;
    while (reader.next(r)) {
        if (r.type == ps2::gs::dump::kGif) ps2::gif::render(r.arg, r.payload.data(), static_cast<std::uint32_t>(r.payload.size() / 16));
        else if (r.type == ps2::gs::dump::kRead) {
            std::uint32_t qw = 0;
            std::memcpy(&qw, r.payload.data(), 4);
            scratch.resize(static_cast<std::size_t>(qw) * 16);
            ps2::gs::render_read_image(scratch.data(), qw);
        } else if (r.type == ps2::gs::dump::kReset) {
            switch (static_cast<ps2::gs::tap::Reset>(r.arg)) {
            case ps2::gs::tap::Reset::gs: ps2::gs::render_reset(); break;
            case ps2::gs::tap::Reset::soft: ps2::gs::soft_reset(); break;
            case ps2::gs::tap::Reset::gif: ps2::gif::render_reset(); break;
            }
        } else if (r.type == ps2::gs::dump::kVsync) {
            const auto vs = ps2::gs::dump::Reader::vsync(r);
            if (vs.frame == 15 || vs.frame % 60 == 0) {
                std::printf("frame %llu:", static_cast<unsigned long long>(vs.frame));
                bool old_bad = false, new_bad = false, z_bad = false, tex_bad = false;
                for (auto &kv : s->v) {
                    std::printf(" %s=%llu", kv.first.c_str(), static_cast<unsigned long long>(kv.second));
                    const std::string &k = kv.first;
                    if (k == "ZTE" || k == "ZWRITE" || k == "tri_iip" || k == "tri_iip_big" || k == "tri_flat_big" || k == "line_zgrad" || k == "zfmt_bad") continue;
                    if (k != "sprites" && k != "ZWRITE_ignored" && k != "ate_gated" && k != "ate_failed" && k.rfind("psm_", 0) != 0) old_bad = true;
                    const bool new_ok = k == "sprites" || k == "tri" || k == "ABE" || k == "ATE_RGB_ONLY" || k == "ZWRITE_ignored" || k == "ate_gated" ||
                                        k == "ate_failed" || k == "FBMSK" || k == "AA1" || k == "DTHE" || k.rfind("psm_", 0) == 0;
                    if (!new_ok) new_bad = true;
                    if (k == "psm_00" || k == "psm_01" || k == "psm_02" || k == "psm_0A") continue;
                    if (k.rfind("psm_", 0) == 0) new_bad = true;
                }
                for (auto &kv : s->v) {
                    const std::string &k = kv.first;
                    if (k == "TME" || k == "FGE" || k == "prim_other" || k == "line_zgrad" || k == "tri_iip_big" || k == "zfmt_bad" || k == "PSM4" ||
                        k == "PSM_other" || k == "xfer_h2l" || k == "imageqw" || k == "read")
                        z_bad = true;
                    if (k.rfind("psm_", 0) == 0 && k != "psm_00" && k != "psm_01" && k != "psm_02" && k != "psm_0A") z_bad = true;
                }
                for (auto &kv : s->v) {
                    const std::string &k = kv.first;
                    if (k == "FGE" || k == "prim_other" || k == "line_zgrad" || k == "tri_iip_big" || k == "zfmt_bad" || k == "PSM4" ||
                        k == "PSM_other" || k == "xfer_other" || k == "read" || k == "tex_pl")
                        tex_bad = true;
                    if (k.rfind("psm_", 0) == 0 && k != "psm_00" && k != "psm_01" && k != "psm_02" && k != "psm_0A") tex_bad = true;
                }
                std::printf(" old=%s new=%s z=%s tex=%s\n", old_bad ? "NOT-ok" : "ok", new_bad ? "NOT-ok" : "ok", z_bad ? "NOT-ok" : "ok", tex_bad ? "NOT-ok" : "ok");
            }
        }
    }
    return 0;
}
