#!/usr/bin/env python3
# Company: OHRZ
# Author: mr_pleasant@gmx.de
"""Check the archived US fight logs and FPGA samples on the host (M14-R1a)."""

import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
import re
import sys
from typing import NamedTuple


class Run(NamedTuple):
    name: str
    design: str
    start: int
    end: int
    mode: str
    probe: bool


RUNS = [
    Run("p60_plain_9500", "VU44", 9500, 10300, "none", False),
    Run("p60_plain_10300", "VU44", 10300, 11200, "none", False),
    Run("p60_probe_9500", "VU44", 9500, 10300, "none", True),
    Run("p60_probe_10300", "VU44", 10300, 11200, "none", True),
    Run("p60_live_9500", "VU44", 9500, 10300, "live", True),
    Run("p60_live_10300", "VU44", 10300, 11200, "live", True),
    Run("vu45a", "VU45", 9500, 10300, "live", True),
    Run("vu45b", "VU45", 10300, 11200, "live", True),
]
BITSTREAMS = {
    "vu44/zcu106_hdmi_gs.bit.bin": "db651cce7923e9a486fc1be3bd268a520842c6177c3fbf3a5b10edd62dd50a5c",
    "vu45/zcu106_hdmi_gs.bit.bin": "3d19d0ce8a27323e0162a385d7cb0845a91c423e79c7ae6ae95df67b67086ec0",
}
INPUTS = {
    "vu/ps2run-c6b": "9ac874ee6d89068173196bcf1d66a30af41ed0d9d24938e71ec0c428baa10506",
    "vu/ps2run-p61t": "1a3d29e59b2f36d06ce8829d1c5a76bda566f95b972cdf1ee3e74a3163eecdeb",
    "sbp/s8900.state": "7efb42d349d5db36829a4482ee13bc3559140345653f53d70fd4f03f33fe42c1",
    "sbp/presses.txt": "589ee03e3c11fcf5de5fa62c9a5848ad6da19da88b3153633104d583e63a6e1d",
}
COUNTERS = ("clocks", "busy", "tex_wait", "pairs", "act", "run", "xstall")
FIELDS = [
    *Run._fields, "inventory", "wall_ms", "emu_ms", "vector_ms", "render_ms",
    "ee_frames", "ee_cycles", "flags", "timeouts", "display", "skipped", "dropped",
    "shown", "flip_warnings", "samples", *COUNTERS, *(f"{k}_per_frame" for k in COUNTERS),
    "pair_warnings", "valid", "comparison_ready",
]


def one(text, field, pattern):
    matches = re.findall("^" + pattern + "$", text, re.MULTILINE)
    if len(matches) != 1:
        raise ValueError(f"{field}: expected one record, found {len(matches)}")
    return matches[0]


def check_log(text, run):
    prefix = rf"\[time\] frames {run.start}-{run.end}: "
    wall = one(text, "wall_ms", prefix + r"(\d+(?:\.\d+)?) ms per frame")
    cpu = one(text, "CPU", prefix + r"CPU ms per frame of the threads: (.+)")
    result = {"wall_ms": wall}
    for label, key in (("emulation", "emu_ms"), ("vector units", "vector_ms"), ("render", "render_ms")):
        values = re.findall(rf"(?:^|, ){label} (\d+(?:\.\d+)?)(?=, |$)", cpu)
        if len(values) != 1:
            raise ValueError(f"{key}: expected one CPU time, found {len(values)}")
        result[key] = values[0]
    for key, value in result.items():
        if not math.isfinite(float(value)) or float(value) <= 0:
            raise ValueError(f"{key}: invalid time {value}")

    frames, cycles = one(text, "EE", r"\[ee\] stopped after (\d+) frames, (\d+) cycles: frame limit reached")
    flags = one(text, "CORE_STATUS", r"\[gs-fpga\] CORE_STATUS 0x[\da-fA-F]+: flags (0x[\da-fA-F]+).*")
    display, skipped, timeouts = one(
        text, "ASYNC", r"\[gs-fpga\] PS2_GS_FPGA_ASYNC: (\d+) display frames, (\d+) skipped, (\d+) fence timeouts, .*")
    dropped, shown = one(text, "GS", r"\[gs-fpga\] \d+ quadwords, .*?, (\d+) dropped, (\d+) shown, .*")
    result.update(ee_frames=int(frames), ee_cycles=int(cycles), flags=int(flags, 16), timeouts=int(timeouts),
                  display=int(display), skipped=int(skipped), dropped=int(dropped), shown=int(shown),
                  flip_warnings=text.count("DRM wait for the flip: no event"))
    for key, expected in (("ee_frames", 11300), ("ee_cycles", 55545314400), ("flags", 0), ("timeouts", 0)):
        if result[key] != expected:
            raise ValueError(f"{key}: expected {expected}, found {result[key]}")
    if result["display"] + result["skipped"] != 2400:
        raise ValueError("display: expected 2400 jobs including skips")
    modes = re.findall(r"^\[gs-fpga\] DRM live output .*? mode ([^,\s]+)", text, re.MULTILINE)
    if modes != (["640x480@60"] if run.mode == "live" else []):
        raise ValueError(f"mode: expected {run.mode}, found {modes}")
    return result


def check_csv(stream, run):
    rows = csv.reader(stream, strict=True)
    if next(rows, None) != ["seconds", "frame", *COUNTERS]:
        raise ValueError("CSV: wrong header")
    totals = dict.fromkeys(COUNTERS, 0)
    previous = None
    warnings = 0
    for index, row in enumerate(rows, 1):
        where = f"CSV line {index + 1}"
        if len(row) != 2 + len(COUNTERS):
            raise ValueError(f"{where}: wrong field count")
        try:
            seconds = float(row[0])
        except ValueError:
            raise ValueError(f"{where} seconds: invalid timestamp") from None
        if not math.isfinite(seconds):
            raise ValueError(f"{where} seconds: nonfinite timestamp")
        if not row[1].isdecimal():
            raise ValueError(f"{where} frame: invalid frame number")
        frame = int(row[1])
        current = {}
        for key, value in zip(COUNTERS, row[2:]):
            if not value.isdecimal() or int(value) >= 2**32:
                raise ValueError(f"{where} {key}: expected an unsigned 32-bit value")
            current[key] = int(value)
        if previous is None:
            if frame != run.start:
                raise ValueError(f"{where} frame: expected start {run.start}, found {frame}")
        else:
            dt = seconds - last_time
            if not 0 < dt <= 1.5:
                raise ValueError(f"{where} seconds: invalid interval {dt:g}")
            if frame < last_frame:
                raise ValueError(f"{where} frame: frame number decreased")
            delta = {k: (current[k] - previous[k]) % 2**32 for k in COUNTERS}
            clocks = delta["clocks"]
            if abs(clocks / 200_000_000 - dt) > 0.002:
                raise ValueError(f"{where} clocks: {clocks} clocks in {dt:g} s")
            for key, value in delta.items():
                if key == "pairs":
                    if value > 0.8 * clocks + 320_000:
                        warnings += 1
                        print(f"{run.name}: {where} pairs: check the program boundary ({value})", file=sys.stderr)
                elif value > clocks + 400_000:
                    raise ValueError(f"{where} {key}: delta {value} exceeds {clocks} GS clocks plus tolerance")
                totals[key] += value
        previous, last_time, last_frame = current, seconds, frame
    if previous is None or last_frame != run.end:
        raise ValueError(f"CSV frame: missing end {run.end}")
    per_frame = {f"{k}_per_frame": value / (run.end - run.start) for k, value in totals.items()}
    return dict(samples=index, pair_warnings=warnings, **totals, **per_frame)


def fingerprint(path):
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
            size += len(chunk)
    return {"size": size, "sha256": digest.hexdigest()}


def report(root, build, out):
    files = {}
    errors = []
    for directory, expected in ((build, BITSTREAMS), (root, INPUTS)):
        for name, sha in expected.items():
            path = directory / name
            try:
                files[str(path)] = fingerprint(path)
                if files[str(path)]["sha256"] != sha:
                    raise ValueError(f"{name}: SHA-256 mismatch")
            except (OSError, ValueError) as exc:
                errors.append(("archive", exc))

    rows = []
    for run in RUNS:
        # The archive has no boot manifest or live control without probes.
        row = dict(run._asdict(), inventory="inventory.json", valid=False, comparison_ready=False)
        rows.append(row)
        try:
            log = root / (run.name + ".log")
            files[str(log)] = fingerprint(log)
            if run.probe:
                samples = root / (run.name + ".csv")
                files[str(samples)] = fingerprint(samples)
            row.update(check_log(log.read_text(), run))
            if row["flip_warnings"]:
                print(f"{run.name}: flip_warnings: {row['flip_warnings']} DRM waits without an event", file=sys.stderr)
            if run.probe:
                with samples.open(newline="") as stream:
                    row.update(check_csv(stream, run))
            row["valid"] = True
        except (OSError, ValueError, csv.Error) as exc:
            errors.append((run.name, exc))

    status = "PASS"
    if errors:
        status = "BLOCKED" if all(isinstance(exc, FileNotFoundError) for _, exc in errors) else "FAIL"
    for name, exc in errors:
        print(f"{name}: {exc}", file=sys.stderr)
    inventory = {"set": "vu44-vu45", "status": status, "boot_id": "unknown", "reset_sequence": "unknown",
                 "historical_manifest": "unknown", "files": files}
    out.mkdir(parents=True, exist_ok=True)
    (out / "inventory.json").write_text(json.dumps(inventory, indent=2) + "\n")
    with (out / "runs.csv").open("w", newline="") as stream:
        writer = csv.DictWriter(stream, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    print(f"{status}: {sum(r['valid'] for r in rows)}/{len(rows)} valid logs, "
          f"{sum('samples' in r for r in rows)} counter files, {len(files)} inputs")
    return int(bool(errors))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True, help="Local gow2 directory")
    parser.add_argument("--build", type=Path, default=Path("firmware/build/zcu106"), help="Bitstream directory")
    parser.add_argument("--set", choices=["vu44-vu45"], required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    return report(args.root, args.build, args.out)


if __name__ == "__main__":
    sys.exit(main())
