#!/usr/bin/env python3
# Company: OHRZ
# Author: mr_pleasant@gmx.de
"""Run one US fight window in /var/tmp/hb/gow2 on the ZCU106 with VU44."""

import argparse
import csv
import mmap
import os
from pathlib import Path
import re
import statistics
import struct
import subprocess
import time


def summarize_counters(path, start, end):
    with open(path) as stream:
        rows = list(csv.DictReader(stream))
    if not rows or int(rows[0]["frame"]) != start or int(rows[-1]["frame"]) != end:
        raise ValueError(f"{path}: missed window boundary")
    totals = dict.fromkeys(list(rows[0])[2:], 0)
    for a, b in zip(rows, rows[1:]):
        dt = float(b["seconds"]) - float(a["seconds"])
        if not 0 < dt < 20 or int(b["frame"]) < int(a["frame"]):
            raise ValueError(f"{path}: invalid sample interval")
        for key in totals:
            totals[key] += (int(b[key]) - int(a[key])) % (1 << 32)
    print(path, "per frame:", *(f"{key}={value / (end - start):.0f}" for key, value in totals.items()))


def check_log(name, start, end, live):
    log = Path(name + ".log").read_text(errors="replace")
    times = [line for line in log.splitlines() if line.startswith(f"[time] frames {start}-{end}:")]
    for line in times:
        print(line)
    if len(times) != 2 or "[ee] stopped after 11300 frames, 55545314400 cycles" not in log:
        raise ValueError(f"{name}: check the window and EE cycle count")
    if "CORE_STATUS 0x80010000: flags 0x0000" not in log or ", 0 fence timeouts," not in log:
        raise ValueError(f"{name}: check the FPGA status")
    if live and not re.search(r"DRM live output .* mode 640x480@60", log):
        raise ValueError(f"{name}: check the HDMI mode")
    for record in ("frame_wait", "DRM", "GIF"):
        samples = [float(ms) for frame, ms in re.findall(
            rf"^\[(?:present|fence)\] frame (\d+) .*?\b{record} ([\d.]+)", log, re.M)
                   if start < int(frame) <= end]
        if samples:
            print(f"{record}: {len(samples)} samples, mean {statistics.mean(samples):.3f} ms")


def sample(child, address, start, end, output):
    # Read the frame from the child. Do not change the code layout of the reference.
    with open(f"/proc/{child.pid}/mem", "rb", buffering=0) as mem, \
            open("/dev/mem", "rb", buffering=0) as dev, \
            mmap.mmap(dev.fileno(), 4096, mmap.MAP_SHARED, mmap.PROT_READ, offset=0xB0000000) as regs:
        writer = csv.writer(output)
        writer.writerow(["seconds", "frame", "clocks", "busy", "tex_wait", "pairs", "act", "run", "xstall"])
        deadline = 0
        while child.poll() is None:
            now = time.monotonic()
            raw = os.pread(mem.fileno(), 8, address)
            if not raw:
                break
            frame, = struct.unpack("<Q", raw)
            if frame >= start and (now >= deadline or frame >= end):
                values = [struct.unpack_from("<I", regs, off)[0]
                          for off in (0x80, 0x84, 0xb4, 0xd4, 0xdc, 0xe8, 0xe4)]
                writer.writerow([now, frame, *values])
                deadline = now + 1
                if frame >= end:
                    return
            time.sleep(.005 if frame >= start - 5 else .1)
    raise RuntimeError("Incomplete window")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name")
    parser.add_argument("start", type=int, choices=[9500, 10300])
    parser.add_argument("--program", default="vu/ps2run-c6b")
    parser.add_argument("--live", action="store_true")
    parser.add_argument("--probe", action="store_true")
    parser.add_argument("--summary", action="store_true", help="Read the log and optional CSV file without a board run")
    args = parser.parse_args()
    end = 10300 if args.start == 9500 else 11200
    if args.summary:
        check_log(args.name, args.start, end, args.live)
        if Path(args.name + ".csv").exists():
            summarize_counters(args.name + ".csv", args.start, end)
        return
    env = dict(os.environ, PS2_THREADS="1", PS2_EE_SCALE="1", PS2_VU0_MACRO_FLAGS="0",
               PS2_VIF_THREAD="1", PS2_VU1_FPGA="1", PS2_GS_FPGA_ASYNC="1",
               PS2_SPU2_THREAD="1", PS2_VIF_COPY="1", PS2_GS="fpga", PS2_EVDEV="0",
               PS2_AUDIO_ALSA="0", PS2_TIME=f"{args.start},{end - args.start}",
               PS2_GS_FPGA_MODE="640x480@60", PS2_GS_FPGA_SHOW="live" if args.live else "none")
    command = [args.program, "--disc", "game/disc.iso", "--game-dir", "game", "--frames", "11300",
               "--load-state", "sbp/s8900.state", *Path("sbp/presses.txt").read_text().split()]
    if args.probe:
        # The board programs use fixed ELF addresses.
        symbols = subprocess.check_output(["nm", "-C", args.program], text=True)
        address, = [int(line.split()[0], 16) for line in symbols.splitlines()
                    if line.endswith(" ps2::(anonymous namespace)::g_frames")]
    with open(args.name + ".log", "x") as log, \
            subprocess.Popen(command, env=env, stdout=log, stderr=log) as child:
        try:
            if args.probe:
                with open(args.name + ".csv", "x") as out:
                    sample(child, address, args.start, end, out)
            if child.wait(timeout=300):
                raise RuntimeError(f"Program exit {child.returncode}")
        except BaseException:
            child.kill()
            raise
    check_log(args.name, args.start, end, args.live)
    if args.probe:
        summarize_counters(args.name + ".csv", args.start, end)


if __name__ == "__main__":
    main()
