#!/usr/bin/env python3
# Company: OHRZ
# Author: mr_pleasant@gmx.de
"""Synthetic log and counter checks for M14-R1a."""

import io
from pathlib import Path
import runpy
import unittest


report = runpy.run_path(str(Path(__file__).with_name("p60-report.py")))
run = report["Run"]("test", "VU45", 9500, 10300, "live", True)
check_csv = report["check_csv"]
check_log = report["check_log"]
LOG = """[gs-fpga] DRM live output /dev/dri/card2 mode 640x480@60, GS frame buffers
[gs-fpga] DRM wait for the flip: no event
[time] frames 9500-10300: 26.34 ms per frame
[time] frames 9500-10300: CPU ms per frame of the threads: render 18.58, vector units 20.37, emulation 25.98
[ee] stopped after 11300 frames, 55545314400 cycles: frame limit reached
[gs-fpga] 10 quadwords, 2381 frames, 0 dropped, 2380 shown, 0 GIF resets
[gs-fpga] PS2_GS_FPGA_ASYNC: 2381 display frames, 19 skipped, 0 fence timeouts, fence wait 0 ms
[gs-fpga] CORE_STATUS 0x80010000: flags 0x0000 (none)
"""
HEADER = "seconds,frame,clocks,busy,tex_wait,pairs,act,run,xstall\n"
FIRST = "0,9500,0,4294967290,0,0,0,0,0\n"
MID = "1,9900,200000000,7,0,0,0,0,0\n"
LAST = "2,10300,400000000,7,0,0,0,0,0\n"


class ReportTest(unittest.TestCase):
    def test_log(self):
        row = check_log(LOG, run)
        self.assertEqual((row["emu_ms"], row["render_ms"]), ("25.98", "18.58"))
        self.assertEqual((row["skipped"], row["dropped"], row["flip_warnings"]), (19, 0, 1))

    def test_log_faults(self):
        for before, after, field in [
            ("55545314400", "55545314401", "ee_cycles"),
            ("640x480@60", "640x480@50", "mode"),
            ("19 skipped", "20 skipped", "display"),
            ("0 fence timeouts", "1 fence timeouts", "timeouts"),
            ("flags 0x0000", "flags 0x0100", "flags"),
            ("render 18.58", "render 18.58, render 19.58", "render_ms"),
            ("[time]", "[time] frames 9500-10300: 26.34 ms per frame\n[time]", "wall_ms"),
        ]:
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, field):
                check_log(LOG.replace(before, after, 1), run)

    def test_wrap_and_short_interval(self):
        row = check_csv(io.StringIO(HEADER + FIRST + MID + "1.005,10300,201000000,7,0,0,0,0,0\n"), run)
        self.assertEqual(row["busy"], 13)
        self.assertEqual(row["busy_per_frame"], 13 / 800)

    def test_total_above_32_bits(self):
        rows = [f"{i},{9500 + i * 32},{i * 200000000 % 2**32},0,0,0,0,0,0\n" for i in range(26)]
        row = check_csv(io.StringIO(HEADER + "".join(rows)), run)
        self.assertEqual(row["clocks"], 5_000_000_000)

    def test_sample_faults(self):
        for text, field in [
            (FIRST + MID, "end"),
            (MID + LAST, "start"),
            (FIRST + LAST, "interval"),
            (FIRST + MID + MID + LAST, "interval"),
            (FIRST + MID + LAST.replace("400000000", "0"), "clocks"),
            (FIRST + MID.replace("1,", "nan,", 1) + LAST, "seconds"),
            (FIRST + MID.replace(",7,", ",4294967296,") + LAST, "busy"),
            (FIRST + MID.replace(",7,", ",300000000,") + LAST, "busy"),
            (FIRST + MID + LAST[:-3], "field count"),
        ]:
            with self.subTest(text=text), self.assertRaisesRegex(ValueError, field):
                check_csv(io.StringIO(HEADER + text), run)


if __name__ == "__main__":
    unittest.main()
