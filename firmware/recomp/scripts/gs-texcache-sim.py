#!/usr/bin/env python3
"""Run isolated NVC texture-cache tests. No Vivado or hardware access."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import time


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--out", required=True, type=Path)
    p.add_argument("--extended", action="store_true")
    args = p.parse_args()
    root = Path(__file__).resolve().parents[3]
    src = root / "firmware/recomp/hdl/gs"
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    snapshot = out / "source"
    snapshot.mkdir()
    summary = {"head": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip(),
               "commands": [], "measurements": []}

    def run(command, name, failure=None):
        start = time.perf_counter()
        r = subprocess.run(list(map(str, command)), cwd=out, text=True,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
        (out / (name+".log")).write_text(r.stdout)
        summary["commands"].append({"command": list(map(str, command)), "seconds": time.perf_counter()-start,
                                    "exit": r.returncode, "expected_failure": failure, "log": name+".log"})
        (out / "summary.json").write_text(json.dumps(summary, indent=2)+"\n")
        assert (r.returncode == 0 if failure is None else r.returncode != 0 and failure in r.stdout), r.stdout
        for line in r.stdout.splitlines():
            if "PERF " in line:
                summary["measurements"].append({"test": name, "result": line})
                if "-seed1-d8" in name:
                    print(name, line, flush=True)
        return r.stdout

    summary["nvc"] = run(["nvc", "--version"], "version")
    names = ["gs_texc", "gs_texc_queue", "gs_texc_hum", "tb/gs_texc_queue_tb", "tb/gs_texc_probe_tb",
             "tb/gs_texc_hum_tb", "tb/gs_texc_tb"]
    sources = []
    for name in names:
        target = snapshot / (Path(name).name+".vhd")
        target.write_bytes((src / (name+".vhd")).read_bytes())
        sources.append(target)
    # Pin the original cache (revision GS_TEXC_BASELINE, default HEAD), not the newly edited wrapper, for A/B measurements.
    baseline = snapshot / "gs_texc_original.vhd"
    baseline.write_bytes(subprocess.check_output(["git", "show", os.environ.get("GS_TEXC_BASELINE", "HEAD") + ":firmware/recomp/hdl/gs/gs_texc.vhd"], cwd=root))
    mapping = f"--map=original:{out / 'original'}"
    run(["nvc", "--std=2008", f"--work=original:{out / 'original'}", "-a", baseline,
         snapshot / "gs_texc_tb.vhd"], "original-analysis")
    run(["nvc", "--std=2008", mapping, "-a", *sources], "analysis")
    assert "PASS gs_texc_queue_tb" in run(["nvc", "--std=2008", "-e", "gs_texc_queue_tb", "-r"], "queue")
    assert "PASS gs_texc_probe_tb" in run(["nvc", "--std=2008", "-e", "gs_texc_probe_tb", "-r"], "probe")
    for latency in ((1, 32, 80) if args.extended else (32,)):
        for stalls in (False, True):
            for seed in ((1, 73129) if args.extended else (1,)):
                for hum in (False, True):
                    for depth in ((4, 8, 16) if hum and args.extended else (8,)):
                        tag = f"hum{int(hum)}-lat{latency}-s{int(stalls)}-seed{seed}-d{depth}"
                        text = run(["nvc", "--std=2008", mapping, "-e", "gs_texc_hum_tb",
                                    f"-gHUM={str(hum).lower()}", f"-gMEM_LATENCY={latency}",
                                    f"-gSTALLS={str(stalls).lower()}", f"-gSEED={seed}", f"-gDEPTH={depth}", "-r"], tag)
                        assert "PASS gs_texc_hum_tb" in text
    if args.extended:
        for sets in (5, 7):
            for hum in (False, True):
                text = run(["nvc", "--std=2008", mapping, "-e", "gs_texc_hum_tb", f"-gSET_BITS={sets}",
                            f"-gHUM={str(hum).lower()}", "-gSEED=73129", "-gSTALLS=true", "-r"],
                           f"larger-sets{sets}-hum{int(hum)}")
                assert "PASS gs_texc_hum_tb" in text
    run(["nvc", "--std=2008", mapping, "-e", "gs_texc_hum_tb", "-gCORRUPT=true", "-r"],
        "bad-data", "quad data/order mismatch")
    run(["nvc", "--std=2008", "-e", "gs_texc_queue_tb", "-gFAULT=true", "-r"],
        "duplicate-completion", "texture queue duplicate completion")
    # Existing directed, hit-rate, poison, go-gate, and random tests on the wrapper.
    configs = [[], ["-gSET_BITS=2", "-gSEED=2", "-gMAX_LAT=0"],
               ["-gSEED=3", "-gMIN_LAT=3", "-gMAX_LAT=20", "-gRDY_PCT=40", "-gGO_PCT=50"],
               ["-gSEED=4", "-gSET_BITS=7", "-gRDY_PCT=100", "-gIN_PCT=100", "-gGO_PCT=100", "-gWR_PCT=30"]]
    for index, config in enumerate(configs if args.extended else configs[:2]):
        lengths = [] if args.extended else ["-gN_SEQ=32", "-gN_RATE=64", "-gN_POIS=8", "-gN_HOLD=8", "-gN_RND=64"]
        totals = []
        for original in (True, False):
            library = [f"--work=original:{out / 'original'}"] if original else []
            text = run(["nvc", "--std=2008", *library, "-H", "256m", "-e", "gs_texc_tb",
                        *config, *lengths, "-r"], f"{'original' if original else 'compatible'}-cfg{index}")
            assert "PASS" in text
            totals.append(re.findall(r"gs_texc_tb: [^\n]+", text))
        assert totals[0] == totals[1], totals
    summary["sha256"] = {str(f.relative_to(out)): hashlib.sha256(f.read_bytes()).hexdigest()
                         for f in out.rglob("*") if f.is_file() and f.suffix in (".vhd", ".log")}
    (out / "summary.json").write_text(json.dumps(summary, indent=2)+"\n")
    print(f"PASS {out / 'summary.json'}")


if __name__ == "__main__":
    main()
