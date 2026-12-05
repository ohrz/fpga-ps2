#!/usr/bin/env python3
"""Run only bilinear NVC tests. Archive sources, vectors, commands, and times."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--count", type=int, default=50000)
    parser.add_argument("--repeats", type=int, default=3)
    args = parser.parse_args()
    if args.count < 128 or args.repeats < 1:
        parser.error("use count >= 128 and repeats >= 1")
    root = Path(__file__).resolve().parents[3]
    src = root / "firmware/recomp/hdl/gs"
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    snapshot = out / "source"
    snapshot.mkdir()
    names = ["fp32_pkg", "fp32_add", "fp32_mul", "gs_texlin_math", "gs_texlin_compact", "gs_texlin_q",
             "tb/gs_texlin_q_tb", "tb/gs_texlin_math_tb"]
    sources = []
    for name in names:
        target = snapshot / (Path(name).name + ".vhd")
        shutil.copyfile(src / (name + ".vhd"), target)
        sources.append(target)
    shutil.copyfile(src / "tb/texlin_vectors.cpp", snapshot / "texlin_vectors.cpp")
    summary = {"head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip(),
               "commands": [], "results": []}

    def run(command, name, failure=None):
        start = time.perf_counter()
        result = subprocess.run(list(map(str, command)), cwd=out, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
        elapsed = time.perf_counter() - start
        (out / (name + ".log")).write_text(result.stdout)
        summary["commands"].append({"command": list(map(str, command)), "seconds": elapsed,
                                    "exit": result.returncode, "expected_failure": failure, "log": name + ".log"})
        (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        if failure:
            assert result.returncode != 0 and failure in result.stdout, result.stdout
        else:
            assert result.returncode == 0, result.stdout
        return elapsed, result.stdout

    _, summary["nvc"] = run(["nvc", "--version"], "version")
    run(["g++", "-std=c++20", "-O2", "-ffp-contract=off", "-fno-fast-math",
         snapshot / "texlin_vectors.cpp", "-o", out / "vectors"], "generator-build")
    for seed in (20261110, 73129):
        vectors = out / f"filter-{seed}.txt"
        leaves = out / f"leaves-{seed}.txt"
        run([out / "vectors", vectors, args.count, seed, leaves], f"generate-{seed}")
    run(["nvc", "--std=2008", "-a", *sources], "analysis")
    for seed in (20261110, 73129):
        _, text = run(["nvc", "--std=2008", "-e", "gs_texlin_math_tb",
                       f"-gVECTORS={out / f'leaves-{seed}.txt'}", "-r"], f"leaves-{seed}")
        assert "PASS gs_texlin_math_tb" in text
        for mode, latency, fast, compact in (("normal", 51, False, False),
                                             ("fast", 41, True, False), ("compact", 20, False, True)):
            for bubbles in (False, True):
                base = ["nvc", "--std=2008", "-e", "gs_texlin_q_tb",
                        f"-gVECTORS={out / f'filter-{seed}.txt'}", f"-gLATENCY={latency}",
                        f"-gFAST={str(fast).lower()}", f"-gCOMPACT={str(compact).lower()}",
                        f"-gBUBBLES={str(bubbles).lower()}"]
                tag = f"{mode}-{seed}-b{int(bubbles)}"
                run(base, tag + "-elab")
                samples = []
                for repeat in range(args.repeats + 1):
                    seconds, text = run(["nvc", "--std=2008", "-r", "gs_texlin_q_tb"], tag + f"-run{repeat}")
                    assert "PASS gs_texlin_q_tb" in text
                    if repeat:
                        samples.append(seconds)
                summary["results"].append({"mode": mode, "latency": latency, "seed": seed,
                                            "bubbles": bubbles, "count": args.count, "seconds": samples})
    # The checker must reject a wrong compact latency and an incorrect colour.
    base = ["nvc", "--std=2008", "-e", "gs_texlin_q_tb", "-gCOMPACT=true"]
    run([*base, f"-gVECTORS={out / 'filter-20261110.txt'}", "-gLATENCY=21"], "bad-edge-elab")
    run(["nvc", "--std=2008", "-r", "gs_texlin_q_tb"], "bad-edge", "QUAD valid edge mismatch")
    lines = (out / "filter-20261110.txt").read_text().splitlines()
    for i, line in enumerate(lines):
        if line.startswith("B "):
            fields = line.split(); fields[-1] = f"{int(fields[-1], 16) ^ 1:08x}"
            lines[i] = " ".join(fields)
            break
    (out / "corrupt.txt").write_text("\n".join(lines) + "\n")
    run([*base, f"-gVECTORS={out / 'corrupt.txt'}", "-gLATENCY=20"], "bad-colour-elab")
    run(["nvc", "--std=2008", "-r", "gs_texlin_q_tb"], "bad-colour", "QUAD colour got")
    summary["sha256"] = {str(p.relative_to(out)): hashlib.sha256(p.read_bytes()).hexdigest()
                         for p in out.rglob("*") if p.is_file() and p.suffix in (".vhd", ".cpp", ".txt", ".log")}
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    print(f"PASS: {out / 'summary.json'}")


if __name__ == "__main__":
    main()
