#!/usr/bin/env python3
# -----------------------------------------------------------------------------
# Title      : A/B runs of gs_core with the default and the compact bilinear filter
# File       : gs-core-ab-sim.py
# Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
# Company    : OHRZ
# Created    : 2026-11-10
# -----------------------------------------------------------------------------
# Description:
# The script runs the random texture, overlap and scoreboard cases of make sim
# (Makefiles/recomp/Makefile) with gs_core_tb. Each case runs two times:
# TEX_COMPACT = false (51-stage filter) and TEX_COMPACT = true (16 stages).
# core_random makes the expected picture and memory with the CPU GS.
# Both runs must give this picture and this memory. The script records the
# clocks of gs_core_tb for each run. It uses nvc. It does not start Vivado and
# it does not access a board. It needs the x86 runtime library of make x86-runtime.
# -----------------------------------------------------------------------------
# Copyright (c) 2026 by OHRZ
# -----------------------------------------------------------------------------
import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
HDL = ROOT / "firmware/recomp/hdl/gs"
CORE_HDL = """gif_unpack gs_addr gs_vertex gs_sprite gs_tri gs_tri_iip gs_line gs_ptest gs_ztest gs_blend gs_pixel
gs_xfer fp32_pkg fp32_add fp32_mul fp32_div fp32_from_int fp32_to_int gs_tex gs_clut gs_texfn gs_texlin_addr
gs_texlin gs_texlin_math gs_texlin_compact gs_texlin_q gs_texture gs_sprite_uv gs_tri_stq gs_texc gs_core""".split()
PRIMS = 40
PSMS = ("00", "01", "02", "0A")


def cases(level):
    """Return (name, features, seed, read latency) like CORE_TEX_FEAT, CORE_OVL_FEAT and CORE_SB_RUNS."""
    seeds = (1,) if level == "quick" else (1, 2)
    out = []
    for ft in ((31,) if level == "quick" else (16, 31, 48)):
        for s in seeds:
            out += [(f"tex_f{ft}_s{s}_p{p}", ft, s, p, 2) for p in PSMS]
    for ft in ((113,) if level == "quick" else (81, 113)):
        for s in seeds:
            out += [(f"ovl_f{ft}_s{s}_p{p}", ft, s, p, 2) for p in PSMS]
    for ft, s, lat in (((209, 1, 24),) if level == "quick" else ((209, 1, 24), (241, 2, 2))):
        out += [(f"sb_f{ft}_s{s}_l{lat}_p{p}", ft, s, p, lat) for p in PSMS]
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True)
    parser.add_argument("--level", choices=("quick", "full"), default="full")
    parser.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) // 2))
    parser.add_argument("--clang", default="clang++-18")
    parser.add_argument("--x86", default=str(ROOT / "firmware/build/zcu106/recomp/x86"))
    args = parser.parse_args()
    out = Path(args.out)
    if out.exists():
        raise SystemExit(f"{out} exists. Use a new directory, the old results stay.")
    out.mkdir(parents=True)
    runtime = ROOT / "_Checkouts/ps2-native-recomp/runtime"
    lib = Path(args.x86) / "libps2runtime.a"
    if not lib.is_file():
        raise SystemExit(f"BLOCKED: {lib} missing (make x86-runtime)")
    manifest = {"head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
                "dirty": bool(subprocess.check_output(["git", "status", "--porcelain", "--", str(HDL)], cwd=ROOT)),
                "nvc": subprocess.check_output(["nvc", "--version"], text=True).splitlines()[0],
                "source_sha256": {n: hashlib.sha256((HDL / (n + ".vhd")).read_bytes()).hexdigest() for n in CORE_HDL},
                "runs": []}

    def run(cmd, cwd, log):
        start = time.perf_counter()
        with open(log, "w") as stream:
            rc = subprocess.run([str(c) for c in cmd], cwd=cwd, stdout=stream, stderr=subprocess.STDOUT).returncode
        return rc, time.perf_counter() - start

    tools = out / "tools"
    tools.mkdir()
    for name, extra in (("core_stimulus", []),
                        ("core_random", [f"-I{runtime}/src", f"-I{runtime}/include", lib, "-ldl", "-pthread"]),
                        ("core_picture", [f"-I{runtime}/src", f"-I{runtime}/include", lib, "-ldl", "-pthread"])):
        src = HDL / "tb" / (name + ".cpp")
        cmd = [args.clang, "-std=c++20", "-O2", src, *extra[:2], "-o", tools / name, *extra[2:]]
        rc, _ = run(cmd, tools, tools / (name + ".log"))
        if rc:
            raise SystemExit(f"FAIL build {name}: {tools / (name + '.log')}")
    work = out / "lib"
    work.mkdir()
    files = [HDL / (n + ".vhd") for n in CORE_HDL] + [HDL / "tb/gs_core_tb.vhd"]
    rc, _ = run(["nvc", "--std=2008", "-a", *files], work, out / "analysis.log")
    if rc:
        raise SystemExit(f"FAIL analysis: {out / 'analysis.log'}")

    def one(case):
        name, ft, seed, psm, lat = case
        d = out / name
        d.mkdir()
        rc, _ = run([tools / "core_random", d / "ref.dump", d / "ref.ppm", seed, psm, PRIMS, ft,
                     d / "ref.mem", d / "ref.ovl"], d, d / "core_random.log")
        if rc:
            return [{"case": name, "result": "FAIL core_random"}]
        rc, _ = run([tools / "core_stimulus", d / "ref.dump", d / "core_stimulus.txt", 1], d, d / "core_stimulus.log")
        ovl = (d / "ref.ovl").read_text().strip()
        results = []
        for compact in (False, True):
            v = d / ("compact" if compact else "default")
            shutil.copytree(work, v)
            cmd = ["nvc", "--std=2008", "-H", "1g", "-e", "gs_core_tb", f"-gSTIM={d / 'core_stimulus.txt'}",
                   f"-gMEMOUT={v / 'core_memory.txt'}", "-gMEM_READY=1", f"-gRD_LAT={lat}",
                   f"-gREFMEM={d / 'ref.mem'}", f"-gOVL_PRIMS={ovl}", f"-gTEX_COMPACT={str(compact).lower()}", "-r"]
            rc, seconds = run(cmd, v, v / "gs_core.log")
            text = (v / "gs_core.log").read_text(errors="replace")
            entry = {"case": name, "features": ft, "seed": seed, "psm": psm, "rd_lat": lat,
                     "compact": compact, "seconds": round(seconds, 2)}
            m = re.search(r"memory reads, \d+ words that are not zero, (\d+) clocks", text)
            entry["clocks"] = int(m.group(1)) if m else None
            m = re.search(r"(\d+) textured pixels", text)
            entry["tex_pixels"] = int(m.group(1)) if m else None
            m = re.search(r"counters \(([^)]*)\): ([\d ]+)", text)
            if m:
                entry["counters"] = list(map(int, m.group(2).split()))
            ok = rc == 0 and "gs_core_tb: PASS" in text
            if ok:
                subprocess.run([tools / "core_picture", d / "core_stimulus.txt", v / "core_memory.txt",
                                v / "core.ppm"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                ok = ((v / "core.ppm").read_bytes() == (d / "ref.ppm").read_bytes() and
                      (v / "core_memory.txt").read_bytes() == (d / "ref.mem").read_bytes())
            entry["result"] = "PASS" if ok else "FAIL"
            for f in ("work", ".nvc-gen-gs_core_tb"):
                shutil.rmtree(v / f, ignore_errors=True)
            results.append(entry)
        return results

    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        for results in pool.map(one, cases(args.level)):
            for r in results:
                manifest["runs"].append(r)
                print(json.dumps(r), flush=True)
    (out / "summary.json").write_text(json.dumps(manifest, indent=2) + "\n")
    bad = [r for r in manifest["runs"] if r["result"] != "PASS"]
    pairs = {}
    for r in manifest["runs"]:
        pairs.setdefault(r["case"], {})[r["compact"]] = r.get("clocks")
    total = [sum(p[c] for p in pairs.values() if None not in p.values()) for c in (False, True)]
    print(f"clocks total: default {total[0]}, compact {total[1]}")
    print(("FAIL" if bad else "PASS") + f": {len(manifest['runs']) - len(bad)} of {len(manifest['runs'])} runs, "
          f"{out / 'summary.json'}")
    raise SystemExit(1 if bad else 0)


if __name__ == "__main__":
    main()
