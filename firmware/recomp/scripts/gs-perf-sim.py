#!/usr/bin/env python3
"""OHRZ. Author: mr_pleasant@gmx.de. Isolated NVC performance checks.

No Vivado or board access. Keep immutable source snapshots and raw logs.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--baseline-rev", default="HEAD")
    parser.add_argument("--baseline-only", action="store_true")
    parser.add_argument("--verify-count", type=int, default=64)
    parser.add_argument("--timing-repeats", type=int, default=1)
    parser.add_argument("--bench-repeat", type=int, default=8)
    parser.add_argument("--regress-memory", action="store_true")
    parser.add_argument("--fault-checks", action="store_true")
    args = parser.parse_args()
    if args.verify_count < 0 or args.timing_repeats < 1 or args.bench_repeat < 1:
        parser.error("counts must be nonnegative and repetition counts must be positive")
    root = Path(__file__).resolve().parents[3]
    src = root / "firmware/recomp/hdl/gs"
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    manifest = {"head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip(),
                "baseline_rev": args.baseline_rev, "environment": dict(os.environ), "commands": [], "results": []}
    manifest["environment"] = {k: v for k, v in os.environ.items() if k.startswith(("NVC", "OMP"))}

    def run(command, cwd, name, timeout=120, expect_failure=False):
        log = out / (name + ".log")
        usage = out / (name + ".usage")
        start = time.perf_counter()
        with log.open("w") as stream:
            result = subprocess.run(["/usr/bin/time", "-f", "%e %M", "-o", str(usage), *map(str, command)],
                                    cwd=cwd, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
        elapsed = time.perf_counter() - start
        record = {"command": list(map(str, command)), "cwd": str(cwd), "log": str(log),
                  "wrapper_seconds": elapsed, "exit": result.returncode, "expected_failure": expect_failure}
        fields = usage.read_text().splitlines()[-1].split()
        record["seconds"] = float(fields[0])
        record["peak_rss_kib"] = int(fields[1])
        manifest["commands"].append(record)
        (out / "summary.json").write_text(json.dumps(manifest, indent=2) + "\n")
        if bool(result.returncode) != expect_failure:
            raise RuntimeError(f"FAIL {name}: {log}\n{log.read_text()[-4000:]}")
        return record, log.read_text()

    _, version = run(["nvc", "--version"], out, "version")
    manifest["nvc"] = version
    executable = Path(shutil.which("nvc")).resolve()
    manifest["nvc_executable"] = str(executable)
    manifest["nvc_executable_sha256"] = hashlib.sha256(executable.read_bytes()).hexdigest()
    vector_tool = out / "fp32_vectors"
    run(["g++", "-std=c++20", "-O2", "-ffp-contract=off", "-fno-fast-math",
         src / "tb/fp32_vectors.cpp", "-o", vector_tool], out, "vector-build")
    vectors = out / "vectors.txt"
    run([vector_tool, vectors, args.verify_count, "20261110", "direct"], out, "vectors")
    bench = out / "bench.txt"
    run([vector_tool, bench, "64", "20261110", "direct"], out, "bench-vectors")
    manifest["vector_sha256"] = hashlib.sha256(vectors.read_bytes()).hexdigest()
    tex_tool = out / "texlin_vectors"
    run(["g++", "-std=c++20", "-O2", "-ffp-contract=off", "-fno-fast-math",
         src / "tb/texlin_vectors.cpp", "-o", tex_tool], out, "tex-vector-build")
    tex_vectors = out / "texlin.txt"
    run([tex_tool, tex_vectors, max(128, args.verify_count), "20261110"], out, "tex-vectors")
    units = ["fp32_pkg", "fp32_add", "fp32_mul", "fp32_div", "fp32_from_int", "fp32_to_int"]
    configs = [("before", False, [10, 9, 33, 5, 4])]
    if not args.baseline_only:
        configs += [("after-compatible", False, [10, 9, 33, 5, 4]),
                    ("after-fast", True, [8, 7, 20, 4, 3])]
    for variant, fast, latencies in configs:
        work = out / variant
        work.mkdir()
        snapshots = work / "source"
        snapshots.mkdir()
        hashes = {}
        for unit in units:
            relative = f"firmware/recomp/hdl/gs/{unit}.vhd"
            data = (subprocess.check_output(["git", "show", f"{args.baseline_rev}:{relative}"], cwd=root)
                    if variant == "before" else (src / (unit + ".vhd")).read_bytes())
            (snapshots / (unit + ".vhd")).write_bytes(data)
            hashes[unit] = hashlib.sha256(data).hexdigest()
        tb = (src / "tb/fp32_direct_tb.vhd").read_text()
        if variant == "before":
            tb = tb.replace("      generic map (FAST => FAST)\n", "")
        (snapshots / "fp32_direct_tb.vhd").write_text(tb)
        (snapshots / "fp32_pkg_tb.vhd").write_bytes((src / "tb/fp32_pkg_tb.vhd").read_bytes())
        manifest[variant + "_source_sha256"] = hashes
        run(["nvc", "--std=2008", "-a", *[snapshots / (x + ".vhd") for x in units],
             snapshots / "fp32_direct_tb.vhd", snapshots / "fp32_pkg_tb.vhd"], work, variant + "-analysis")
        _, text = run(["nvc", "--std=2008", "-e", "fp32_pkg_tb", "-r"], work, variant + "-helpers")
        assert "PASS fp32_pkg_tb" in text
        if variant == "after-compatible":
            golden = out / "original"
            run(["nvc", "--std=2008", f"--work=original:{golden}", "-a",
                 *[out / "before/source" / (x + ".vhd") for x in units]], work, "equivalence-original-analysis")
            run(["nvc", "--std=2008", f"--map=original:{golden}", "-a", src / "tb/fp32_equiv_tb.vhd"],
                 work, "equivalence-analysis")
            _, text = run(["nvc", "--std=2008", f"--map=original:{golden}", "-e", "fp32_equiv_tb", "-r"],
                          work, "equivalence")
            assert "PASS fp32_equiv_tb" in text
        for index, (name, latency) in enumerate(zip(units[1:], latencies)):
            base = ["nvc", "--std=2008", "-H", "256m", "-e", "fp32_direct_tb",
                    f"-gUNIT_ID={index}", f"-gLATENCY={latency}", f"-gFAST={str(fast).lower()}"]
            for bubbles in (False, True):
                tag = f"{variant}-{name}-b{int(bubbles)}"
                run([*base, f"-gVECTORS={vectors}", f"-gBUBBLES={str(bubbles).lower()}"], work, tag + "-elab")
                _, text = run(["nvc", "--std=2008", "-H", "256m", "-r", "fp32_direct_tb"], work, tag)
                assert "PASS fp32_direct_tb" in text
            if variant == "after-fast" and args.fault_checks:
                corrupt = out / f"corrupt-unit-{index}.txt"
                lines = bench.read_text().splitlines()
                operations = ["AS", "M", "D", "I", "TF"][index]
                for k, line in enumerate(lines):
                    if line and line[0] in operations:
                        fields = line.split(); fields[3] = f"{int(fields[3], 16) ^ 1:08x}"
                        lines[k] = " ".join(fields); break
                corrupt.write_text("\n".join(lines) + "\n")
                run([*base, f"-gVECTORS={corrupt}"], work, tag + "-bad-data-elab")
                _, text = run(["nvc", "--std=2008", "-r", "fp32_direct_tb"], work,
                              tag + "-bad-data", expect_failure=True)
                assert "data mismatch" in text, text
                edge_base = [x for x in base if not str(x).startswith("-gLATENCY=")]
                run([*edge_base, f"-gLATENCY={latency + 1}", f"-gVECTORS={bench}"], work, tag + "-bad-edge-elab")
                _, text = run(["nvc", "--std=2008", "-r", "fp32_direct_tb"], work,
                              tag + "-bad-edge", expect_failure=True)
                assert "valid mismatch" in text, text
            tag = f"{variant}-{name}-bench"
            run([*base, f"-gVECTORS={bench}", f"-gREPEATS={args.bench_repeat}"], work, tag + "-elab")
            samples, rss = [], []
            for repeat in range(args.timing_repeats + 1):
                record, text = run(["nvc", "--std=2008", "-H", "256m", "-r", "fp32_direct_tb"],
                                   work, tag + f"-{repeat}")
                assert "PASS fp32_direct_tb" in text
                if repeat:
                    samples.append(record["seconds"]); rss.append(record["peak_rss_kib"])
            perf = re.search(r"PERF unit=(\d+) latency=(\d+) tokens=(\d+) issue_cycles=(\d+) total_cycles=(\d+)", text)
            assert perf, text
            result = dict(zip(["unit", "latency", "tokens", "issue_cycles", "total_cycles"], map(int, perf.groups())))
            result.update(variant=variant, name=name, seconds_median=statistics.median(samples),
                          seconds_min=min(samples), seconds_max=max(samples), peak_rss_kib=max(rss))
            manifest["results"].append(result)
            print(json.dumps(result), flush=True)
        # Real-child QUAD chain. Preserve the original source for the A/B run.
        # A baseline with the compact filter (GS_TEX_COMPACT) also needs the compact filter units. Older baselines do not have them.
        compact_sources = []
        for name in ("gs_texlin_math", "gs_texlin_compact"):
            relative = f"firmware/recomp/hdl/gs/{name}.vhd"
            if variant == "before":
                shown = subprocess.run(["git", "show", f"{args.baseline_rev}:{relative}"], cwd=root,
                                       capture_output=True)
                if shown.returncode:
                    continue
                data = shown.stdout
            else:
                data = (src / (name + ".vhd")).read_bytes()
            target = snapshots / (name + ".vhd")
            target.write_bytes(data)
            hashes[name] = hashlib.sha256(data).hexdigest()
            compact_sources.append(target)
        for name in ["gs_texlin_q", "gs_memarb", "gs_pstore", "gs_ptest", "gs_ztest", "gs_blend", "gs_pixel"]:
            relative = f"firmware/recomp/hdl/gs/{name}.vhd"
            data = (subprocess.check_output(["git", "show", f"{args.baseline_rev}:{relative}"], cwd=root)
                    if variant == "before" else (src / (name + ".vhd")).read_bytes())
            (snapshots / (name + ".vhd")).write_bytes(data)
            hashes[name] = hashlib.sha256(data).hexdigest()
        for name in ["gs_texlin_q_tb", "gs_memarb_direct_tb", "gs_pstore_direct_tb", "gs_pixel_path_tb"]:
            tb = (src / "tb" / (name + ".vhd")).read_text()
            if variant == "before":
                tb = tb.replace(", COMPACT => COMPACT", "")
                tb = tb.replace(", FAST => FAST", "").replace(", RECYCLE_TAGS => RECYCLE_TAGS", "")
                tb = tb.replace("    generic map (FAST => FAST)\n", "").replace(", RECYCLE_TAGS => FAST", "")
            (snapshots / (name + ".vhd")).write_text(tb)
        run(["nvc", "--std=2008", "-a", *compact_sources, *[snapshots / (x + ".vhd") for x in
             ["gs_texlin_q", "gs_memarb", "gs_pstore", "gs_ptest", "gs_ztest", "gs_blend", "gs_pixel",
              "gs_texlin_q_tb", "gs_memarb_direct_tb", "gs_pstore_direct_tb", "gs_pixel_path_tb"]]],
             work, variant + "-chain-analysis")
        for bubbles in (False, True):
            tag = variant + "-quad-b" + str(int(bubbles))
            record, text = run(["nvc", "--std=2008", "-H", "256m", "-e", "gs_texlin_q_tb",
                               f"-gVECTORS={tex_vectors}", f"-gFAST={str(fast).lower()}",
                               f"-gLATENCY={41 if fast else 51}", f"-gBUBBLES={str(bubbles).lower()}", "-r"], work, tag)
            assert "PASS gs_texlin_q_tb" in text
            manifest["results"].append({"variant": variant, "name": "gs_texlin_q", "bubbles": bubbles,
                                        "latency": 41 if fast else 51, "seconds": record["seconds"]})
        # COMPACT (16 stages) runs only in the fast variant. It takes priority over FAST in the filter.
        for compact in ([False, True] if variant == "after-fast" else [False]):
            suffix = "-compact" if compact else ""
            if compact:
                for bubbles in (False, True):
                    record, text = run(["nvc", "--std=2008", "-H", "256m", "-e", "gs_texlin_q_tb",
                                        f"-gVECTORS={tex_vectors}", "-gCOMPACT=true", "-gLATENCY=16",
                                        f"-gBUBBLES={str(bubbles).lower()}", "-r"],
                                       work, f"{variant}-quad-compact-b{int(bubbles)}")
                    assert "PASS gs_texlin_q_tb" in text
                    manifest["results"].append({"variant": variant, "name": "gs_texlin_q", "compact": True,
                                                "bubbles": bubbles, "latency": 16, "seconds": record["seconds"]})
            for stalls in (False, True):
                command = ["nvc", "--std=2008", "-e", "gs_pixel_path_tb",
                           f"-gFAST={str(fast).lower()}", f"-gSTALLS={str(stalls).lower()}"]
                if compact:
                    command.append("-gCOMPACT=true")
                record, text = run([*command, "-r"], work, f"{variant}-pixel-path{suffix}-s{int(stalls)}")
                assert "PASS gs_pixel_path_tb" in text
                pixels, cycles = map(int, re.search(r"PERF pixel_path pixels=(\d+) cycles=(\d+)", text).groups())
                manifest["results"].append({"variant": variant, "name": "gs_pixel_path", "compact": compact,
                                            "stalls": stalls, "pixels": pixels, "cycles": cycles,
                                            "seconds": record["seconds"]})
        if variant == "after-fast":
            continue
        for recycle in ([False] if variant == "before" else [False, True]):
            for depth in (2, 4, 16):
                for stalls in (False, True):
                    tag = f"{variant}-memarb-r{int(recycle)}-d{depth}-s{int(stalls)}"
                    record, text = run(["nvc", "--std=2008", "-e", "gs_memarb_direct_tb",
                                        f"-gRECYCLE_TAGS={str(recycle).lower()}", f"-gTAG_DEPTH={depth}",
                                        f"-gSTALLS={str(stalls).lower()}", "-r"], work, tag)
                    assert "PASS gs_memarb_direct_tb" in text
                    count, cycles = map(int, re.search(r"PERF memarb reads=(\d+) cycles=(\d+)", text).groups())
                    manifest["results"].append({"variant": variant, "name": "gs_memarb", "recycle": recycle,
                                                "depth": depth, "stalls": stalls, "reads": count,
                                                "cycles": cycles, "seconds": record["seconds"]})
            _, text = run(["nvc", "--std=2008", "-e", "gs_memarb_direct_tb",
                           f"-gRECYCLE_TAGS={str(recycle).lower()}", "-gMIX_CLIENTS=true", "-gSTALLS=true", "-r"],
                          work, f"{variant}-memarb-mixed-r{int(recycle)}")
            assert "PASS gs_memarb_direct_tb" in text
        for banks in (2, 4, 8):
            for pipe in (0, 1, 2):
                tag = f"{variant}-store-b{banks}-p{pipe}"
                _, text = run(["nvc", "--std=2008", "-e", "gs_pstore_direct_tb", f"-gNB={banks}",
                               f"-gRD_PIPE={pipe}", "-r"], work, tag)
                assert "PASS gs_pstore_direct_tb" in text
        if variant == "after-compatible" and args.regress_memory:
            # Existing mixed-traffic, masks, error, reset, and flush regressions.
            run(["nvc", "--std=2008", "-a", src / "gs_addr.vhd", src / "gs_mem.vhd",
                 src / "gs_pcache.vhd", src / "gs_texc.vhd", src / "tb/axi_mem_model.vhd",
                 src / "tb/gs_memarb_tb.vhd", src / "tb/gs_pcache_tb.vhd", src / "tb/gs_texc_tb.vhd"],
                work, "memory-regression-analysis")
            for recycle in (False, True):
                for model in (True, False):
                    _, text = run(["nvc", "--std=2008", "-H", "1g", "-e", "gs_memarb_tb",
                                   "-gN_REQ=32", "-gTAG_DEPTH=4", "-gMAX_LAT=12", "-gGAP_PCT=40",
                                   f"-gUSE_MODEL={str(model).lower()}",
                                   f"-gRECYCLE_TAGS={str(recycle).lower()}", "-r"],
                                  work, f"memarb-regression-r{int(recycle)}-m{int(model)}")
                    assert "PASS" in text
            for banks in (2, 4, 8):
                _, text = run(["nvc", "--std=2008", "-H", "1g", "-e", "gs_pcache_tb",
                               "-gSCALE=1", f"-gNB={banks}", "-r"], work, f"pcache-regression-b{banks}")
                assert "PASS" in text
            _, text = run(["nvc", "--std=2008", "-H", "1g", "-e", "gs_texc_tb", "-gN_SEQ=32",
                           "-gN_RATE=32", "-gN_POIS=8", "-gN_HOLD=8", "-gN_RND=64", "-r"],
                          work, "texc-regression")
            assert "PASS" in text
    manifest["artifact_sha256"] = {str(p.relative_to(out)): hashlib.sha256(p.read_bytes()).hexdigest()
                                   for p in out.rglob("*") if p.is_file() and
                                   p.suffix in (".vhd", ".log", ".txt")}
    manifest["generator_source_sha256"] = {
        name: hashlib.sha256((src / "tb" / name).read_bytes()).hexdigest()
        for name in ("fp32_vectors.cpp", "texlin_vectors.cpp")}
    (out / "summary.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(f"PASS: {out / 'summary.json'}", flush=True)


if __name__ == "__main__":
    main()
