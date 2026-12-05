# PLAN_PERFORMANCE — performance of the PS2 GS and VU1 on the ZCU106

Company: OHRZ  
Author: mr_pleasant@gmx.de  
Date: 2026-11-21  
Device: XCZU7EV-FFVC1156-2-E (ZCU106), Vivado 2025.2

This file is the reference for the performance work of the GS and of VU1. It gives the present state, the
history of the bitstreams, the method and the next steps. Git keeps the analysis of the earlier bitstreams
(M10e and before, commit `-` and earlier, file `PLAN_PERFROMANCE.md`). `KNOWLEDGE.md` keeps the rules
that each step gave (K116 to K137). The text follows ASD-STE100.

Sections 1, 11, 12 and 13 give the present state and the remaining work. Sections 2 to 10 are the record of the
earlier bitstreams (S8 to VU19). Their numbers are correct for the bitstream that they name, not for VU19.

## 0. How to read this file

### 0.1 Levels of evidence

Each value has one of these levels. Do not mix them.

| Level | Meaning | Source |
|---|---|---|
| Board | Measured on the ZCU106 | `sb3/run.sh` (frame time), `prof3/run.sh` (GS counters) |
| Route | Routed design of the complete bitstream | timing summary and report of the resources of `impl_1` |
| OOC | Out-of-context implementation of one unit at 5.000 ns | `firmware/recomp/hdl/gs/syn/ooc_synth.tcl` |
| Sim | NVC simulation | testbenches in `firmware/recomp/hdl/*/tb` |
| Host | x86-64 run of the runtime | `build/native-gow2/ps2run` of the fork |
| Estimate | Calculation from values of other levels. No measurement | The text gives the inputs |

A successful build does not prove the function. Each board run compares the pictures of 6 frames with the CPU GS on the board (`sb3/f_ref`).
The frames are 120, 180, 240, 300, 360 and 400, in the three thread modes.

### 0.2 Workload

| Value | Workload |
|---|---|
| Frame time | The live game GoW2 (title menu), frames 300 to 400, 720x576 at 50 Hz. All runs have 1973950687 EE cycles after 401 frames |
| GS counters | The dump `gow2.gsd`, frames 231 to 240 (10 frames, the heaviest frames of the dump), difference of two `gsfpga_play` runs |
| Frame simulation | Frame 235 of the dump (213048 GIF quadwords), cut with `gsdcut.py`, in `gs_core_tb` with the generic PERF_CLASS |
| Game (fight) | The live game GoW2 from the saved state of frame 8900 (`sbp/s8900.state`), frames 9500 to 11200 of the first fight. The pad script `sbp/presses.txt` gives the input. All runs have 55545375724 EE cycles after 11300 frames |
| Game (video) | The intro video of GoW2, frames 1500 to 3300 |

The title menu is a light workload. The fight is the reference for the game (section 1.1).
The thread modes are `PS2_THREADS=0` (one thread, t0) and `PS2_THREADS=1` (emulation, vector units and render threads, t1).
The target mode is t1.

## 1. State and target

Status 2026-11-18. The fight of GoW2 (frames 9500 to 11200) is the workload. The title menu and the intro video
values of the earlier bitstreams are in the git history of this file (commit `-` and before).

| Item | Value | Level |
|---|---|---|
| Target | 16.67 ms for each frame (60 pictures each second, real time of the NTSC game, decision of the user 2026-11-18, K218, PLAN O28). HDMI 640x480 at 60 Hz (K220) | — |
| Frame time now | 39.36 ms median of 4 runs (39.30 to 39.66 ms, 25.4 fps), bitstream VU24 (K210), program `vu/ps2run-vc` (fork `9261945`, copy thread, K217, K219) | Board |
| Run variables | `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1 PS2_GS_FPGA_ASYNC=1 PS2_SPU2_THREAD=1 PS2_VIF_COPY=1` | — |
| CPU time of the threads for each frame | emulation 38.40 ms, vector units 22.74 ms, render 22.96 ms (medians, K219) | Board |
| VU1 in the FPGA (150 MHz) | VU1_RUN 96 % of the time (37.8 ms of 39.4 ms), 4.0 M pairs for each frame, XSTALL 8.3 % early and 0.3 % late (K219) | Board |
| GS in the FPGA (200 MHz) | busy 96.7 % (7.62 M clocks, 38.1 ms), early half 99.8 %, late half 92 % to 94 % (K219) | Board |
| EE work | about 2.10 M EE instructions in each frame, 57.3 % of the EE cycles are the vsync wait (K218). `gen::` needs about 15 A53 clocks for each EE instruction (K219) | Host, Estimate |
| Checks | US image from 2026-12-05 (K293): 8 of 8 pictures equal to `sbp/f_us44a`, EE cycles equal (55545314400). Before 2026-12-05: `sbp/f_q17` and 55545375724 | Board |
| Timing of VU24 | WNS −0.501 ns (GS clock), −0.547 ns (VU clock). VU22: −1.024 ns and −0.623 ns. It is a measurement bitstream (K210) | Route |
| Area of VU24 | 176284 LUTs (76.5 %), 286 of 312 BRAM tiles, 96 URAM (100 %) | Route |
| Real time with fewer pictures (M12) | `PS2_EE_SCALE=auto` and `PS2_GS_FPGA_PACE=timer`: 16.68 ms for each vsync in the menu and the fight, about 20 game pictures each second. The intro cutscene does not compensate the scale (K222 to K225) | Board |

### 1.1 Result

1. Three units are at the frame time at the same time (K219). They are the emulation thread (38.4 ms), VU1 (37.8 ms) and the GS (38.1 ms, early half 39.3 ms).
2. The render thread waits for the FPGA ring (K217). The GS stops the ring in the early half of the fight, VU1 in the late half. A gain on one unit alone gives less than about 1 ms.
3. 60 pictures each second (16.67 ms, K218) need a factor of about 2.3 on each of the three units.
4. The two large FPGA approaches (V1 two VU1 cores, G-P two raster units) do not fit in the XCZU7EV (K202).
5. The small steps since VU11 give 1 % or less each. Section 13 gives the remaining work.
6. M12 gives real time with about 20 pictures each second. The game skips pictures, the game time and the sound stay correct (K222). The intro cutscene stays slow until the GS and VU1 are about 1.9 times faster (K225).

## 2. History of the bitstreams (Board)

The step names (S1 to S8) are the names in the HDL comments, in the Makefile and in `KNOWLEDGE.md`.
Frame time: frames 300 to 400. Busy clocks: frames 231 to 240 of the dump. A WNS below 0 is a measurement bitstream, not a release.

| Bitstream | Change | t0 ms | t1 ms | Busy clocks | LUTs | WNS ns | Rule |
|---|---|---:|---:|---:|---:|---:|---|
| M9h | On-chip memory, texture cache, word scoreboard, write lane of `gs_pcache` | 185.12 | — | — | — | +0.009 | K101 |
| M10e | 200 MHz, compact filter, write update of the texture cache, skid register | 164.65 | 232.49 | 299.89 M | 124457 | +0.049 | K110, K115 |
| S1 | `gs_tri_cov`: 8 scan positions in each clock, only the pixels go to the pipeline | 119.79 | 201.20 | 222.24 M | 130246 | +0.047 | K116 |
| S2 | Line lane of `gs_pcache`: one read of 16 words fills a line of `gs_texc` | 110.15 | 181.41 | 201.20 M | 134081 | −0.009 | K118 |
| S4 (part 1) | Second write lane (frame word and Z word in one clock). Board program without a picture read in the thread mode | 108.71 | 103.46 | 189.39 M | 134624 | −0.133 | K119, K120 |
| L1 to L4 (S4, texel loop) | Fixed point bilinear filter, direct mode, short stages, `gs_pixel` with 5 clocks | 95.71 | 89.82 | 161.89 M | 122961 | −0.129 | K121, K122 |
| L5 | URAM cascade groups of 4 | 95.54 | 89.81 | — | 122296 | +0.006 | K123 |
| T1 (S4 part 2) | Tile stage for the SPRITE without texture (`gs_tile`, 8 words in sequence) | 92.21 | 81.86 | 141.53 M | 133672 | +0.019 | K124 |
| D1 (S5 part a) | Integer planes for the triangle attributes (`gs_tri_dda`), no fp32 units in the bitstream | 92.16 | 80.17 | 138.41 M | 118846 | +0.007 | K125 |
| TT1 (S5 part b) | TRIANGLE with texture in tiles, 2 texture lanes (`gs_ttile`, `gs_texlane`) | 82.80 | 57.98 | 99.52 M | 147875 | +0.001 | K126 |
| SP1 (S6) | SPRITE with texture on the integer planes, diagonal order, own word rule | 82.81 | 48.12 | 79.93 M | 147504 | +0.001 | K127 |
| S7a (S7) | TRIANGLE without texture and nearest filter in the tile path | 82.40 | 45.15 | 73.80 M | 148723 | −0.353 | K129 |
| S8b (S8) | 4 texture lanes in the tile path, register stage for the lane requests | 82.80 | 42.06 | 65.64 M | 176952 | −0.448 | K130 |
| S8c | S8b and a Z value for each pixel of a line | 82.61 | 42.56 | Not measured (the dump `gow2.gsd` is deleted) | 177920 | −0.648 | K134 |
| S8d | S8c and no start of a tile TRIANGLE with an empty box (candidate K) | Not measured | Not measured | Fight: 14.596 M for each frame (S8c 14.864 M) | 178786 (placed) | −0.267 | K146 |
| S9a | S8f (I1, `GS_NO_RX=1`) and the tile chain (`GS_TT_CHAIN=1`) | Not measured | Not measured | Fight: 10.809 M for each frame (S8f 14.169 M), frame 76.58 ms | 162906 (placed) | −0.130 | K156 |
| S9b | S9a and the setup pipe (`GS_TT_PIPE=1`), first version | Not measured | Not measured | Fight: FAIL, the GS stops (fault of the queued start, fixed) | 163505 (placed) | −0.280 | K159 |
| S9b (fix) | S9b with `o_qok` | Not measured | Not measured | Fight: 10.345 M for each frame (S9a 10.809 M), frame 76.72 ms | 163493 (placed) | −0.411 | K159 |

### 2.1 History of the fight measurements (Board)

The rows come from the handoff notes of the project (up to 2026-11-18). The board programs of the older rows are deleted (2026-11-15).
Section 1 gives the present state.

| Workload | Configuration | Frame time | Notes |
|---|---|---:|---|
| Title menu, frames 300 to 400 | S8b, `PS2_THREADS=1` | 42.06 ms | emulation 24.58 ms, vector units 40.78 ms, render 18.55 ms |
| Intro video, frames 1500 to 3300 | S8b | 64.00 ms | emulation 63.82 ms (MPEG decode), GS busy 4.6 % |
| Fight, frames 9500 to 11200 | S8b, VU1 on the CPU, compiled programs | 91.33 ms | emulation 55.30 ms, vector units 90.63 ms, render 38.00 ms, GS busy 81.6 % (14.9 M clocks for each frame) |
| Fight, frames 9500 to 11200 | S8c, VU1 on the CPU, compiled programs | 91.23 ms | emulation 55.35 ms, vector units 90.55 ms, render 38.15 ms |
| Title menu, frames 300 to 400 | S8c, `PS2_THREADS=1` | 42.56 ms | emulation 24.66 ms, vector units 41.19 ms, render 18.57 ms |
| Fight, frames 9500 to 11200 | S8c, program v7 (vurecomp 6, K140, K142) | 86.36 ms | emulation 55.19 ms, vector units 84.86 ms, render 38.60 ms |
| Fight, frames 9500 to 11200 | S8c, program f3, `PS2_VU0_MACRO_FLAGS=0` (K144) | 86.35 ms | emulation 51.39 ms, vector units 84.86 ms, render 38.65 ms, GS busy 14.864 M clocks for each frame |
| Fight, frames 9500 to 11200 | S8d, program f3, `PS2_VU0_MACRO_FLAGS=0` (K146) | 85.80 ms | emulation 51.41 ms, vector units 84.84 ms, render 38.23 ms, GS busy 14.596 M clocks for each frame, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | S8d, program c2 (vurecomp 7, K147), `PS2_VU0_MACRO_FLAGS=0` | 84.60 ms | emulation 51.58 ms, vector units 83.08 ms, render 38.63 ms, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | S8d, program g1 (VIF thread, K148), `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1` | 81.15 ms | emulation 54.17 ms, vector units 76.91 ms, render 39.98 ms, VIF 22.31 ms, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | S8d, program c3 (vurecomp 8, K150), `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1` | 80.78 ms | emulation 53.79 ms, vector units 76.10 ms, render 39.85 ms, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | S8e (I1, K151), program c3 | 79.72 ms | vector units 76.18 ms, GS busy 14.159 M clocks for each frame (S8d: 14.340 M), 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | S8f (I1, `GS_NO_RX=1`, K152), program c3 | 79.69 ms | emulation 53.87 ms, vector units 76.12 ms, render 39.42 ms, VIF 22.32 ms, GS busy 14.163 M, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | S9a (tile chain, K156), program c3, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1` | 76.58 ms | emulation 54.12 ms, vector units 76.51 ms, render 35.99 ms, VIF 22.54 ms, GS busy 10.809 M (S8f 14.169 M), 8 of 8 pictures equal |
| Fight | S8b, VU1 programs not compiled | about 1100 ms | the interpreter runs the programs (K132) |
| Fight | VU1c, `PS2_VU1_FPGA=1` | 182.81 ms | correct pictures, `vu1_core` at 75 MHz is the limit (K133) |
| Fight, frames 9500 to 11200 | VU1d (GS 150 MHz, VU 100 MHz, D.1 to D.7, K155), program c3, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 133.21 ms | emulation 52.27 ms, vector units 23.65 ms, render 37.10 ms, GS busy 76.5 % at 150 MHz: the GS clock is the limit. 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU2 (GS 200 MHz, VU 100 MHz, 2 texture lanes, S9b, K162), program m1, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 113.68 ms | emulation 49.74 ms, vector units 23.97 ms, render 33.63 ms, GS busy 10.955 M (51 %), VU1 about 67 ms (Estimate): the VU clock is the limit. 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU4 (VU 150 MHz, K161, K163, K165), program e10 (fork d1ce90f with a test of K164), `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 84.61 ms | emulation 49.95 ms, vector units 23.84 ms, render 31.25 ms, GS busy 10.341 M (61 %), ring writes 52.3 ms, drain 25.2 ms. 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU6 (VU4, counters of K166, PATH1 FIFO 16 k quadwords, K167), program e2 (fork d1ce90f), `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 80.02 ms | emulation 49.74 ms, vector units 23.80 ms, render 30.29 ms, ring writes 48.5 ms, drain 24.4 ms, VU1_XSTALL 2.04 M. 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU7 (VU6, ACC distance 2, K168, K169), program e2, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 74.32 ms | emulation 49.74 ms, vector units 23.87 ms, render 29.48 ms, ring writes 43.3 ms, drain 23.9 ms, VU1_RUN 9.51 M, VU1_STARVE 0.21 M, VU1_XSTALL 2.38 M, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU8 (VU7 with register distance 5, K170), program e2, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 72.60 ms | emulation 49.77 ms, vector units 23.85 ms, render 29.21 ms, ring writes 41.8 ms, drain 23.6 ms, VU1_RUN 9.35 M, VU1_XSTALL 2.57 M, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU9 (VU8 with the PATH1 ring in DDR, K171), program e2, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 60.97 ms | emulation 50.11 ms, vector units 23.87 ms, render 27.72 ms, ring writes 30.1 ms, drain 23.8 ms, GS busy 10.11 M of 12.07 M clocks, VU1_XSTALL 0, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU10 (VU9 with the prefetch of the texture cache, K172), program e2, `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1` | 60.20 ms | emulation 50.04 ms, vector units 23.88 ms, render 27.61 ms, drain 23.0 ms, GS busy 9.64 M of 10.84 M clocks, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU10, program a1 (fork `42d7622`), `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1 PS2_VU1_FPGA=1 PS2_GS_FPGA_ASYNC=1` | 53.21 ms | emulation 50.37 ms, vector units 24.81 ms, render 27.11 ms, no drain, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU10, program e3 (fork `eee54a6`), the same variables | 52.75 ms | emulation 48.85 ms, vector units 24.53 ms, render 27.38 ms, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU11 (K175), program e3, the same variables | 49.99 ms | emulation 48.97 ms, vector units 25.06 ms, render 27.17 ms, GS busy 9.08 M clocks, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU11, program b2 (fork `3780feb`, E4 and E5, K178), the same variables | 49.40 ms | emulation 47.37 ms, vector units 23.83 ms, render 27.53 ms, GS busy 9.18 M clocks, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU11, program np (fork `3780feb` without PIE, K179), the same variables | 49.15 ms | emulation 46.13 ms, vector units 23.57 ms, render 27.49 ms, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU11, program r1 (fork `2f4a65c` without PIE, K179), the same variables | 49.16 ms | emulation 45.84 ms, vector units 23.74 ms, render 27.93 ms, 8 of 8 pictures equal |
| Fight, frames 9500 to 11200 | VU11, program i2 (fork `a40269b`, IOP interpreter, K180), the same variables | 49.18 ms | emulation 44.42 ms, 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU11, program po (i2 with PGO, K186), the same variables | 49.15 ms | emulation 41.78 ms, vector units 21.90 ms, render 26.36 ms, 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU12 (K187), program po, the same variables | 46.88 ms | emulation 41.93 ms, vector units 21.52 ms, render 25.79 ms, GS busy 97.3 % of the clocks (VU11: 99.8 %), 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU13 (K188), program po, the same variables | 46.29 ms | emulation 41.90 ms, vector units 21.94 ms, render 26.09 ms, GS busy 96.0 % of the clocks (VU12: 97.3 %), 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU14 (K189), program po, the same variables | 45.82 ms | emulation 41.98 ms, vector units 21.79 ms, render 25.63 ms, GS busy 91.9 % of the clocks, 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU14, program pt (po with fork `7504987`), the same variables and `PS2_SPU2_THREAD=1` | 45.78 ms | emulation 41.00 ms (without the worker 42.22 ms), sound chip 0.41 ms, WAV bit-identical, 8 of 8 pictures equal, EE cycles equal (K192) |
| Fight, frames 9500 to 11200 | VU15 (K193), program pt, the same variables and `PS2_SPU2_THREAD=1` | 45.23 ms | emulation 40.53 ms, vector units 21.80 ms, render 25.75 ms, GS busy 7.55 M clocks for each frame (VU14: 7.81 M), 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU16 (K194), program pu (fork `0e91107`), the same variables and `PS2_SPU2_THREAD=1` | 42.67 ms | emulation 41.03 ms, vector units 22.49 ms, render 24.61 ms, VU1_RUN 83 % to 97 %, GS busy 80 % to 99 % of the clocks, 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU16, program pv (fork `b53d21e`, PGO with `PS2_VU_MACRO_INLINE=1`), the same variables | 42.39 ms | emulation 39.86 ms, vector units 23.05 ms, render 25.13 ms, 8 of 8 pictures equal, EE cycles equal (K195) |
| Fight, frames 9500 to 11200 | VU17 (K196), program px (= pv), the same variables | 42.25 ms | emulation 39.96 ms, 8 of 8 pictures equal, EE cycles equal |
| Fight, frames 9500 to 11200 | VU17, program dl (fork `51c2d84`, delay loops, K198), the same variables | 42.24 ms | emulation 38.88 ms, vector units 22.70 ms, render 23.41 ms, 8 of 8 pictures equal to q17, EE cycles equal |
| Fight, frames 9500 to 11200 | VU19 (K200, COV2), program dl, the same variables | 42.01 ms | emulation 39.12 ms, vector units 22.92 ms, render 23.44 ms, 8 of 8 pictures equal to q17, EE cycles equal |
| Fight, frames 9500 to 11200 | VU21 (K204, ACC distance 1), program dl, the same variables | 39.94 ms | emulation 39.00 ms, vector units 22.82 ms, render 22.68 ms, 8 of 8 pictures equal to q17, EE cycles equal |
| Fight, frames 9500 to 11200 | VU22 (K205, shorter ACC path), program dl, the same variables | 39.89 ms | emulation 38.98 ms, vector units 22.84 ms, render 22.85 ms, 8 of 8 pictures equal to q17, EE cycles equal |
| Fight, frames 9500 to 11200 | VU24 (K210), program dl, the same variables | 39.91 ms | emulation 38.95 ms, vector units 22.65 ms, render 22.82 ms, 8 of 8 pictures equal to q17, EE cycles equal |
| Fight, frames 9500 to 11200 | VU24, program `vu/ps2run-ib` (H6, K213), the same variables | 39.80 ms | emulation 38.45 ms, 8 of 8 pictures equal to q17, EE cycles equal |
| Fight, frames 9500 to 11200 | VU24, program `vu/ps2run-vc` (K217), `sbp/gamen.sh`, the same variables and `PS2_VIF_COPY=1` | 39.28 ms to 39.30 ms | emulation 37.86 ms to 38.26 ms, three runs. The render thread waits for space in the FPGA ring. 8 of 8 pictures equal to q17 (`gamel.sh`), EE cycles equal |

Pictures of the fight with S8c and S8d: 8 of 8 are equal to the CPU GS of the host. S8b had differences in the frames 10500 and 11100 (line Z, K134).

### 2.2 Lessons

Lessons of the earlier bitstreams (M9 and M10, git history):

1. A copy of a complete unit for each lane does not fit. 4 textured triangle lanes with float units needed 146 % of the device (K105).
   The lanes must share the setup and must not have fp32 units for each pixel.
2. Hit under miss in the texture cache (TEX_HUM) makes GoW2 slower (K111).
3. Counters that are not exclusive give a wrong work order. Each new unit brings exclusive counters (section 4).

## 3. Present GS design

### 3.1 Path of each primitive class

Pixel classes of the complete dump (K108, CPU GS replay, 330 vsyncs, 901.3 M pixels) and their path now:

| Class | Share of the pixels | Path |
|---|---:|---|
| TRIANGLE, bilinear texture | 64.5 % | `gs_tri_cov` (coverage, 8 positions) → `gs_tri_dda` and `gs_dda_eval` (integer planes) → `gs_ttile` (texture lanes `gs_texlane`) → `gs_tile` |
| SPRITE, no texture | 20.3 % | `gs_sprite` → `gs_tile` |
| SPRITE, bilinear texture | 7.5 % | Integer planes and `gs_ttile` (`SPR_FIXED`). With the overlap rule: the one-pixel path with the diagonal order |
| TRIANGLE, no texture | 2.5 % | Integer planes and `gs_ttile` without a sample (`TT_NOTEX`) |
| TRIANGLE and SPRITE, nearest texture | 5.0 % | Integer planes and `gs_ttile`, address unit `gs_tex` in the lane (`TT_NEAR`) |
| LINE, POINT, IMAGE transfer | small | `gs_line`, `gs_xfer`, one pixel in each clock through `gs_pixel` |

Rules of the tile path:

1. A tile is 4 x 2 pixels. It is 8 words in sequence and one row in each bank of the store (K124).
2. `gs_ttile` issues groups of 1 to `TT_LANES` pixels with texture in each clock. Each texture lane has its own address unit,
   filter and line cache. All lanes share the setup, the planes and the fill port.
3. Each lane that requests the same texture line in the clock of the accept gets the response of the one fill.
4. The cache of a lane takes a line in 4 steps of 4 words. Thus each data copy needs 4 block RAMs, not 16 (K130).
5. The texture units of the lanes get the register writes and the CLUT words of the core one clock after the core.
6. A primitive that reads the frame that it writes uses the overlap rule (word scoreboard). The diagonal order and the
   own word rule remove the loop for most of these primitives (K117, K127).
7. The arithmetic is fixed point (class R, PLAN D17). The reference is the CPU GS of the fork with
   `PS2_GS_LIN_FIXED=8 PS2_GS_TRI_FIXED=1 PS2_GS_SPR_FIXED=1`.

### 3.2 Build values of the bitstream

`GS_NO_RX=1 GS_MEM_ONCHIP=1 AUDIO_EN=1 GS_TEX_COMPACT=1 GS_FAST_FP=1 GS_TEX_HUM=0 GS_MEM_QUAD=0 GS_MHZ=200 GS_TRI_COV=1 GS_TEX_LINE=1
GS_PERF_CLASS=1 GS_DUAL_WR=1 GS_LIN_FIXED=1 GS_LIN_DIRECT=1 GS_LIN_FASTSUB=1 GS_LIN_SHORT=1 GS_PIX_SHORT=1 GS_SB_FAST=1
GS_URAM_CAS=4 GS_TILE=1 GS_TRI_FIXED=1 GS_TTILE=1 GS_SPR_FIXED=1 GS_TT_NOTEX=1 GS_TT_NEAR=1 GS_TT_LANES=2 GS_TT_CHAIN=1
GS_TT_PIPE=1 GS_VU1=1 GS_VU_MHZ=150 GS_OVL_RECT=1 GS_VU_PF_LOG2=14 GS_VU_P1DDR=1 GS_TEX_PREF=1 GS_TT_SET_BITS=6
GS_TT_CT16=1 GS_TT_PREF=1 GS_TT_LOOK=16 GS_TT_SBUF=1 GS_XF_GROUP=1 GS_TEX_LOOK=16 GS_VU_DOVL=1 GS_TT_SBOX=1 GS_TT_SUFAST=0 GS_TT_COV2=1`

These are the values of the bitstreams VU19 to VU24 (K200, K204, K205, K210). VU25 adds `GS_AXI_DIRECT=1` (K230). VU26 also sets `GS_TT_SUFAST=1` (K231). VU27 also sets `GS_TT_CHPRIM=1` (K232). VU28 also sets `GS_XF_TILE=1` (K233). It is not the reference bitstream. VU29 has the values of VU27 and `GS_CH_FAST=7` (K239). Its VU1 has the lower-read bypass `LBYP`, an HDL default without a build value (K240). VU30 has the values of VU29 and `GS_VU_FAST=3` (K243, K244). VU30 is the reference bitstream (K246). VU31 has the values of VU30 and `GS_VU_MHZ=160`. Its timing is not met (K248). VU42 has the values of VU41 and `GS_GIF_FIFO=128` (K279). VU43 adds `GS_VU_FAST=127` (K281). VU44 adds `GS_VU_PB_LOG2=12` (K292). VU44 is the measurement bitstream on TFTP. V4 and the fix of K208 are HDL changes without a build value. `GS_VU_DUAL` stays 0 (K202).

`README.md` gives the meaning of each value. With `GS_NO_RX=1`, build the DTB with `GS_NO_RX=1 firmware/recomp/scripts/build-gs-dtb.sh` (K152). `GS_PERF_CLASS=1` adds the class counters of section 3.3.

### 3.3 Counters of the last board run (frames 231 to 240, 10 frames)

| Counter (`GS_PERF_CLASS=1`) | S7a | S8b |
|---|---:|---:|
| Busy clocks | 73.80 M | 65.64 M |
| TRIANGLE with texture, no overlap | 40.71 M | 32.89 M |
| SPRITE with texture, no overlap | 12.11 M | 12.25 M |
| Primitives with the overlap rule | 8.09 M | 8.09 M |
| Busy without a primitive (78 % of it is the IMAGE transfer, Sim) | 8.53 M | 8.53 M |
| SPRITE without texture | 3.14 M | 3.14 M |
| TRIANGLE without texture | 1.23 M | 0.73 M |
| Clocks of the texture tile stage | 44.59 M | 36.42 M |
| Clocks with a lane wait | 8.32 M | 10.39 M |
| Line requests of the texture lanes | 0.94 M | 1.03 M |
| Pixels that the one-pixel path accepts | 6.43 M | 6.43 M |

The class counters (the first six rows after the busy clocks) are exclusive. Their sum is the busy clocks.

### 3.4 Area and timing (Route, bitstream S8c)

Source: `report_utilization -hierarchical` and `report_timing` of the checkpoint `design_1_wrapper_postroute_physopt.dcp` (2026-11-12).

| Resource | Used | Device | Share |
|---|---:|---:|---:|
| LUTs | 177920 | 230400 | 77.22 % |
| Flip-flops | 135623 | 460800 | 29.43 % |
| Block RAM tiles (158 RAMB36 and 154 RAMB18) | 235 | 312 | 75.32 % |
| URAM | 96 | 96 | 100 % |
| DSP | 274 | 1728 | 15.86 % |

Each unit (the hierarchy report counts 178030 LUTs, a child is in the value of its parent):

| Unit | LUTs | Flip-flops | RAMB36 | RAMB18 | URAM | DSP |
|---|---:|---:|---:|---:|---:|---:|
| GS block (`gs_top_axi`) | 137547 | 84203 | 140 | 154 | 96 | 272 |
| — `gs_core` | 116535 | 76087 | 4 | 154 | 0 | 272 |
| — — `gs_ttile` (4 lanes) | 54759 | 31871 | 0 | 84 | 0 | 144 |
| — — — `gs_texlane`, each of 4 | 9653 to 10404 | about 4900 | 0 | 21 | 0 | 12 |
| — — — `gs_dda_eval`, each of 4 | 3220 to 3298 | 2756 | 0 | 0 | 0 | 24 |
| — — — control of `gs_ttile` | 2241 | 1216 | 0 | 0 | 0 | 0 |
| — — `gs_tri_dda` (setup and planes) | 20656 | 17133 | 0 | 0 | 0 | 96 |
| — — — `gs_tri_cov` | 6369 | 7976 | 0 | 0 | 0 | 48 |
| — — `gs_texc` (texture cache of the one-pixel path) | 6351 | 2790 | 0 | 64 | 0 | 0 |
| — — `gs_tile` | 6343 | 6499 | 0 | 0 | 0 | 0 |
| — — `gs_sprite_uv` | 5545 | 3108 | 4 | 0 | 0 | 2 |
| — — own logic of `gs_core` | 5503 | 4239 | 0 | 1 | 0 | 2 |
| — — `gs_tri` | 4735 | 1850 | 0 | 0 | 0 | 10 |
| — — `gs_line` (with the Z rule) | 2509 | 2332 | 0 | 0 | 0 | 6 |
| — — `gs_texture` | 2147 | 1375 | 0 | 5 | 0 | 12 |
| — — `gs_vertex` | 2124 | 1617 | 0 | 0 | 0 | 0 |
| — — `gs_texlin_addr` | 2109 | 765 | 0 | 0 | 0 | 0 |
| — — `gs_xfer` | 1501 | 546 | 0 | 0 | 0 | 0 |
| — — other units of `gs_core` | 2253 | — | — | — | — | — |
| — `gs_pcache` (GS memory) | 17681 | 4922 | 128 | 0 | 96 | 0 |
| — — `gs_pstore` | 6155 | 284 | 128 | 0 | 96 | 0 |
| — `gs_fbout` | 384 | 334 | 8 | 0 | 0 | 0 |
| — registers and ring reader of `gs_top` | 2947 | — | — | — | — | — |
| `hdmi_rx` (not used by the GS) | 12655 | 11067 | 8 | 0 | 0 | 0 |
| `hdmi_tx` | 8395 | 11472 | 4 | 0 | 0 | 0 |
| `frmbuf_wr` (not used by the GS) | 4608 | 6066 | 2 | 0 | 0 | 1 |
| `gs_axi` (interconnect) | 4225 | 5823 | 0 | 0 | 0 | 0 |
| `frmbuf_rd` | 3208 | 3807 | 4 | 0 | 0 | 1 |
| `hdmi_phy` | 2817 | 6258 | 0 | 0 | 0 | 0 |
| Other blocks | 4575 | — | — | — | — | — |

Findings of the area:

1. The 4 texture lanes with their plane units are 47 % of `gs_core`. The setup unit `gs_tri_dda` is 18 %.
2. The DSP are free (16 %). The URAM are full. The block RAM tiles are at 75 %: a FIFO of S9 must be small or use LUT RAM.
3. `hdmi_rx` and `frmbuf_wr` (17263 LUTs) are free area if the design does not need the HDMI input.

Timing of S8c at 200 MHz (5.000 ns):

| Item | Value |
|---|---|
| WNS | −0.648 ns |
| TNS | −1451.149 ns, 6328 of 413870 endpoints fail |
| WHS | +0.009 ns (the hold timing is met) |
| S8b (the same design without the Z rule of the lines) | WNS −0.448 ns, 2257 endpoints |

Groups of the 400 worst paths (all are on the GS clock):

| Start of the path | Paths | Worst slack | End of the path |
|---|---:|---:|---|
| IMAGE transfer of `gs_core` (read index `xf_rd` and count of the transfer FIFO, `gs_xfer`) | 232 | −0.637 ns | Registers of the issue stage of `gs_core` (`to_y`, `z_addr`, `sk_rgba`, `sk_z`) |
| `gs_texc` | 157 | −0.648 ns | `gs_texc` (register `m_excl`) |
| `gs_ttile` | 7 | — | — |
| `gs_pcache` | 3 | — | — |
| `gs_sprite_uv` | 1 | −0.646 ns | Read data of `gs_regs` (a counter read) |

The worst paths are not in `gs_line`. The two large groups are the transfer FIFO of the one-pixel path and the texture cache of the one-pixel path.

Designs with VU1 (section 6.2): VU1a runs at 200 MHz and 100 MHz. It has a WNS of −1.120 ns (GS clock) and −1.672 ns (VU clock). It has 203545 LUTs (88.34 %).
VU1b closes the timing at 150 MHz and 75 MHz (WNS +0.082 ns, 203297 LUTs, 245 block RAM tiles). A design with VU1 at 200 MHz needs area first (section 8, step 6).

### 3.5 Counters of one fight frame (Sim)

Frame 10500 of the fight (dump of a run from the state of frame 10499, `gs_core_tb` with PERF_CLASS, memory always ready, 4 texture lanes).
The frame has 69362 triangles, 535 sprites and 10 lines. The first 262144 quadwords are the state record (IMAGE transfer of the GS memory).

| Counter | Clocks | Share |
|---|---:|---:|
| All clocks (with the state record) | 15.55 M | 100 % |
| TRIANGLE with texture, no overlap | 6.89 M | 44.3 % |
| Primitives with the overlap rule | 2.68 M | 17.2 % |
| Busy without a primitive (it has the state record, about 1.7 M pixels of an IMAGE transfer) | 2.25 M | 14.5 % |
| SPRITE with texture, no overlap | 2.10 M | 13.5 % |
| TRIANGLE without texture | 1.25 M | 8.1 % |
| SPRITE without texture | 0.38 M | 2.4 % |
| Clocks of the texture tile stage | 8.25 M | — |
| Clocks with a lane wait | 1.45 M | — |
| Clocks with a wait for the texture cache | 2.28 M | — |

The tile stage draws 910321 tiles with 5693555 pixels (6.3 pixels for each tile of 8). It needs about 9 clocks for each tile.
A TRIANGLE with texture needs about 114 clocks and has about 41 pixels. A TRIANGLE without texture needs about 142 clocks.
Thus the cost of a small triangle is the limit: the setup, the wait for the texture lines and the clocks for each tile.

Section 7 has the data flow analysis of these clocks. The probe of the old step list (git history) splits the 114 clocks of a triangle into its phases.

## 4. Method

Do one step. Measure it on the board. Then select again. The counters of the last board run select the step.

1. Split the largest counter with a frame simulation before an HDL change (K129). `gsdcut.py` cuts one frame of the dump.
   `gs_core_tb` with PERF_CLASS runs it in about 25 minutes. A probe in a scratch copy of the HDL gives the phases.
2. Change the HDL in a scratch copy. Run the gs_core regression (92 cases of `core_random`) and the frame simulation.
3. Put the change into the repository. Run `PLATFORM=zcu106 FLOW=recomp make test` and `make sim`.
4. Build the bitstream. Record the routed WNS, the LUTs and the block RAM tiles.
5. Measure on the board: `prof3/run.sh` and `sb3/run.sh`. Compare the pictures with `sb3/f_ref`.
6. Each new unit brings its counters. The class counters must explain the busy clocks.
7. Write the result into section 2 and section 3 of this file and a K entry into `KNOWLEDGE.md`.
8. If the gain is less than half of the estimate, find the cause before the next step.

## 5. CPU timings (Board)

### 5.1 CPU time of the threads for each frame, `PS2_THREADS=1`

| Bitstream | Frame | Emulation | Vector units | Render |
|---|---:|---:|---:|---:|
| Model GS (K93, no FPGA GS) | 39.43 ms | 24.86 ms | 39.56 ms | 14.41 ms |
| S7a | 45.15 ms | 24.47 ms | 40.98 ms | 20.52 ms |
| S8b | 42.06 ms | 24.58 ms | 40.78 ms | 18.55 ms |
| S8c | 42.56 ms | 24.66 ms | 41.19 ms | 18.57 ms |
| S8c, fight (frames 9500 to 11200) | 91.23 ms | 55.35 ms | 90.55 ms | 38.15 ms |

The CPU work of the three threads is about 85 ms for each frame of the title menu. In the fight it is 184 ms for each frame.
Four cores give 80 ms in a frame of 20 ms. Thus 50 fps needs less CPU work, not only more threads.

### 5.2 Time of the VU1 programs in the fight

`PS2_VU_TIME=40`, bitstream S8c, fight from the state of frame 8900 (2400 frames). The board program of the fork gives the report at the end of the run.
542 compiled programs ran. 92664049 calls (38610 for each frame) need 177.72 s (74.0 ms for each frame, with the cost of the timer).
The timer makes the thread slower: 109.12 ms, not 90.55 ms. Thus the programs need about 65 ms without the timer. VIF1 and the transport need about 25 ms (Estimate from the two runs).

| Program | Calls | ns for each call | Share of the program time |
|---|---:|---:|---:|
| `6683E830B2A71E26` | 9451938 | 2606 | 13.9 % |
| `8307C66D776AF047` | 3132122 | 7327 | 12.9 % |
| `A012A718C8EA9A38` | 1369365 | 4154 | 3.2 % |
| `2745F950C03B9642` | 2729750 | 1718 | 2.6 % |
| `30359E71BCBFCB64` | 539726 | 6099 | 1.9 % |
| `6742D47299877E2A` | 11302038 | 287 | 1.8 % |
| `7F519C59A1B0D0E7`, `F2223B88B8A631A3`, `6886EF85E34D7ADF`, `22A7C15DA9D4C69B`, `4A920FF90021462B`, `35F741D08F9A9A1B` | about 335000 each | about 7720 | 1.5 % each |
| `1251EEE9BFF20313` | 196305 | 12984 | 1.4 % |
| Other 529 programs | — | — | about 53 % |

The time has no single hot program: the two largest have 27 %, and more than half of the time is in 529 programs.
Thus a change of one program does not give a large gain. A gain must come from the code that `vurecomp` makes for all programs, or from VU1 in the FPGA.
Title menu (earlier run, 401 frames): 78 programs, about 35 ms for each frame.
The patches of K93 (local vector registers, NEON) gave −4.4 % on the Cortex-A53 (−22 % on x86-64).

### 5.3 Wait time and work time of each thread with the bitstream SP1 (2026-11-12)

Tool: `firmware/recomp/tools/pcsamp` (a preload library, one sample of each thread in each ms of wall time, board script `vb/samp.sh`).
Run: GoW2 title menu, `PS2_THREADS=1`, no picture read, 401 frames. The window is the last 4.4 s (frames 300 to 400, about 4000 samples for each thread).
The frame time with the sampler is 45.34 ms (45.33 ms without it).

| Thread | Share of the wall time | Part |
|---|---:|---|
| Emulation | 42.4 % | Wait in `ps2::gs::post_present` (the render thread has not shown the frame before) |
| | 2.7 % | Wait in `sync_render_thread` |
| | 21.6 % | EE code (`gen::unit_*`) |
| | 14.4 % | VU0 macro operations (`ps2::vu::addbc`, `maddabc`, `mul` and others, called as functions) |
| | 4.6 % | IOP |
| | 4.4 % | VIF |
| | 3.9 % | Queue post (copy of the GIF data) |
| | 2.6 % | EE memory access (`st128`, `st32`) |
| Vector units | 12.5 % | Wait for work |
| | 63.8 % | VU1 programs (`gen::vu1_*`) |
| | 14.1 % | VIF (command loop, unpack, transfer) |
| | 3.2 % | Queue post (copy of the XGKICK data) |
| | 2.6 % | Interpreter and macro operations |
| | 2.1 % | GIF packet walk |
| Render | 68.1 % | Wait (drain of the GS at the vsync, wait for work) |
| | 18.2 % | GIF packet decode of the CPU side (`write_packed`, `kick`, `gif::render`) |
| | 12.7 % | Ring write and registers (`gsfpga_gif_write`) |

The table gives the VU1 programs with the most samples (share of the vector-unit thread).

| Program | Share |
|---|---:|
| `A012A718C8EA9A38` | 14.5 % |
| `8307C66D776AF047` | 11.2 % |
| `1251EEE9BFF20313` | 8.8 % |
| `93958DA78F7F6983` | 7.1 % |
| `63ED995DE2D25D1A` | 6.9 % |
| `6683E830B2A71E26` | 6.8 % |

The table of section 5.2 gives the time of each entry program with the programs that it jumps to.

Findings:

1. The GS sets the frame time: the render thread waits 68 % and the emulation thread waits 45 % for it. The vector-unit thread waits only 12.5 %.
   Thus a GS of no time gives a frame of about 40 ms (45.34 ms · 0.875).
2. The time of the VU1 programs has no single hot place. Six programs have 55 % of the thread. The hot loop of `A012A718C8EA9A38` has about 640 instructions.
   They are the fix rule of each float result (5 NEON instructions), the MAC and status flags and the flag pipeline. A change of one program does not give a large gain.
3. The CPU work of the three threads is about 85 ms for each frame (emulation 25, vector units 41, render 19). Four cores give 80 ms in a frame of 20 ms.
   Thus 50 frames each second need less CPU work, not only more threads. The VU1 in the FPGA (section 6) removes about 27 ms. The emulation thread (25 ms) must also go below 20 ms.
4. The emulation thread uses 14.4 % of its time (about a quarter of its work) in VU0 macro operations. These are function calls with the exact float rules.
   This is a candidate for the emulation thread.
5. The render thread decodes each GIF packet on the CPU (18 % of its time) although the FPGA draws. This is a candidate, if the render thread becomes a limit.

### 5.4 Profile of the fight with the PMU sampler (2026-11-12)

Tool: `perfsamp` (K141), program v6, 60 s of the fight, 2000 samples for each second of work of each thread. The values are shares of the work time, not of the wall time.

| Thread | Part | Share |
|---|---|---:|
| Vector units | VU1 programs (`gen::vu1_*`) | 75.3 % |
| | VIF (command loop, unpack) | 12.1 % |
| | Queue post (copy of the XGKICK data) | 3.5 % |
| | Interpreter | 2.7 % |
| Emulation | EE code (`gen::unit_*`) | 33.0 % |
| | VU0 macro operations (`ps2::vu::addbc`, `maddabc`, `sub`, `maddbc`, `mul` and others) | 28.5 % |
| | IOP | 16.7 % |
| | Queue post | 6.3 % |
| | VIF | 5.8 % |
| Render | `gsfpga_gif_write` 27 %, `write_packed` 25 %, `gs::kick` 20 %, `gif::render` 14 % | — |

Inlined helpers in the VU1 programs (share of the program samples): `vfix` 22.0 %, `vitof` 11.4 %, `flags_n` 5.6 %.
Also `vu::div` 8.0 % (with its parts), `clip_value` 4.4 %, `mac_slot` and `set_mac` 3.5 %. The rest is the code of the programs (moves, loads, stores, spills).

The steps K142 changed `vitof`, `clip_value` and `vu::div`. `vfix` has no exact short form with fewer instructions. The flush mode FZ of the A53 cuts
a result before the rounding. Thus it gives other bits near the smallest normal float.

The VU0 macro operations are 28.5 % of the emulation thread (about 15.7 ms for each frame). They are function calls with the exact float rules (`ps2::fp`).
This is the largest single part of the emulation thread (candidate F of section 10).

### 5.5 Profile of the emulation thread with S9a (2026-11-13)

Tool: `perfsamp` (K141), `sbp/psamp.sh pe vu/ps2run-c3 60 120` with `PS2_VU0_MACRO_FLAGS=0 PS2_VIF_THREAD=1`, bitstream S9a. Frame 76.88 ms with the sampler (76.58 ms without it).
Emulation thread: 81603 samples, 54.53 ms of work for each frame. The ms values are the share multiplied by 54.53 ms.

| Part | Share | ms for each frame |
|---|---:|---:|
| EE code (`gen::unit_*`, 101 units, 80 % of the samples in 31 units) | 36.9 % | 20.1 |
| VU0 macro operations (`addbc` 5.1 %, `maddabc` 4.9 %, `sub` 2.7 %, `maddbc` 2.5 %, `mul`, `ftoi`, `mulbc`, `add`) | 24.5 % | 13.4 |
| IOP interpreter (`iop::execute`) | 7.7 % | 4.2 |
| Queue post: copy of the VIF1 words and of PATH3 for the other threads (`memcpy` 5.1 %) | 8.3 % | 4.5 |
| VIF (the copy of VIF1 that the emulation thread also decodes, and VIF0) | 6.8 % | 3.7 |
| SPU2 job of the IOP kernel (with `PS2_AUDIO_ALSA=0`) | 3.9 % | 2.1 |
| IOP thread switch (`switch_pending`) | 2.1 % | 1.1 |
| EE memory access (`st128`, `st32` and others) | 4.6 % | 2.5 |
| DMAC, dispatch, other | 3.3 % | 1.8 |

Step 3 (K158, fork e6c5104): the VU0 macro add and mul use the float unit with round toward zero and flush to zero. Emulation thread 54.12 ms to 51.17 ms for each frame (board, program m1). The frame (76.66 ms) does not change, because the vector-unit thread (76.60 ms) sets it.


### 6.1 Design

| Part | Function |
|---|---|
| `vu1_core` | Micro memory (2048 pairs, block RAM), fetch registers, `vu_upper`, `vu_lower`, `vu_flags`, `vu_xgkick`. LEAN = true selects the short float unit for the `ps2::vuops` rules of the compiled programs |
| `vu1_port` | Between the ring reader and `gs_core`. It takes the VU1 commands CODE, DATA and RUN out of the GIF stream and gives the XGKICK packets to `gs_core` as PATH1 |
| `vu_xfifo` | FIFO between the GS clock and the VU clock (Gray pointers, the clocks can be not related, D.6) |
| `gs_top` | Generic VU1_EN, port `vclk`, registers VU1_RUNS (0x0D0), VU1_PAIRS (0x0D4), VU1_UNSUP (0x0D8, bit 31 = VU1 present) |
| Runtime (fork) | `PS2_VU1_FPGA=1` sends the VIF1 work as VU1 commands in the GIF ring. A state load sends the two memories again |
| Build | `GS_VU1=1`. `GS_VU_MHZ` gives the VU clock (default `GS_MHZ` / 2). `zcu106_hdmi_gs_vu1.xdc` limits the paths between the clocks (D.6) |

A VU1 command is a GIF tag with FLG = 2 and a magic value. The software that walks the tags of the ring sees an IMAGE packet.
The header of `vu1_port.vhd` gives the bits of the commands.

### 6.2 Results

| Test | Result | Level |
|---|---|---|
| `vu1_port_tb` (4 rate cases, 104 ring quadwords, 4 programs) and the negative case | PASS | Sim |
| `gs_top_core_tb` with VU1_EN and the homebrew sample `draw-vu1` (961 commands): picture of the DDR and of the display | Equal to the CPU GS with VU1 on the CPU | Sim |
| `gs_top_core_tb` with VU1_EN and the event phases (dump `graph`) | PASS, 1184483 checks | Sim |
| VU1a (200 MHz and 100 MHz) | WNS −1.120 ns on the GS clock, −1.672 ns on the VU clock, 203545 LUTs (88.34 %) | Route |
| VU1b (150 MHz and 75 MHz, port with the ring stall) | WNS +0.082 ns, 203297 LUTs (88.24 %), 245 block RAM tiles | Route |
| Title menu, VU1a, `PS2_VU1_FPGA=1`: pictures of the frames 240 and 400 | Equal. 202756 programs, 289093653 pairs (the count of the host), 0 unknown words | Board |
| Title menu, VU1a, frame time | 81.86 ms with VU1 in the FPGA, 42.56 ms with VU1 on the CPU (the same bitstream) | Board |
| Fight, VU1b, `PS2_VU1_FPGA=1`: pictures of the frames 9000 to 11100 | Equal to the run with VU1 on the CPU. 4561466 programs, 0 unknown words | Board |
| Fight, VU1b, frame time | 223.46 ms, vector units 23.53 ms | Board |

The first port stopped the ring after each RUN until `gs_core` had all PATH1 data. Thus VU1 and the GS worked in sequence, and the frame was slower than with VU1 on the CPU (K133).

Second port (bitstream VU1c, 2026-11-12): the commands do not wait for `gs_core`.

| Item | Value | Level |
|---|---|---|
| VU1c (150 MHz and 75 MHz, second port, PATH1 FIFO of 2048 quadwords) | WNS −0.501 ns (775 endpoints, worst path to a counter of `gs_core`), 203500 LUTs (88.32 %), 250.5 block RAM tiles. A measurement bitstream | Route |
| Fight, VU1c, `PS2_VU1_FPGA=1`: pictures | Equal to the run with VU1 on the CPU. 4561466 programs, 0 unknown words | Board |
| Fight, VU1c, frame time | 182.81 ms, emulation 55.47 ms, vector units 23.53 ms, render 43.70 ms | Board |
| Fight, VU1c, GS busy | 54.3 % of the clocks | Board |
| Fight, S8b, VU1 on the CPU (compiled programs) | 91.33 ms, GS busy 81.6 % | Board |

Result: VU1 in the FPGA is correct, but it is slower than the A53 now. The GS waits for data in 46 % of the clocks, and the CPU threads
have idle time. Thus the limit is `vu1_core` at 75 MHz. The best configuration for the game is S8c with VU1 on the CPU.

Bitstream VU1d (2026-11-13, candidate D steps D.1 to D.7, own VU clock, K153, K154, K155):

| Item | Value | Level |
|---|---|---|
| Build | Section 3.2 values with `GS_NO_RX=1`, `GS_VU1=1 GS_MHZ=150 GS_VU_MHZ=100`. GS 200 MHz and GS 150 MHz with VU 150 MHz do not route (K154) | Route |
| VU1d timing and area | WNS +0.112 ns (GS clock), +0.615 ns (VU clock), 187082 LUTs (81.20 %) | Route |
| Fight, VU1d, `PS2_VU1_FPGA=1 PS2_VIF_THREAD=1`: pictures | 8 of 8 equal to the run h1 (S8f, VU1 on the CPU). 4561466 programs, 0 unknown words | Board |
| Fight, VU1d, frame time | 133.21 ms, emulation 52.27 ms, vector units 23.65 ms, render 37.10 ms | Board |
| Fight, VU1d, GS busy | 76.5 % of the clocks at 150 MHz (about 15.3 M clocks for each frame, h1: 15.3 M at 200 MHz) | Board |
| Fight, VU2 (GS 200 MHz, VU 100 MHz, `GS_TT_LANES=2`, S9b, K162), frame time | 113.68 ms, GS busy 10.955 M clocks (51 %), ring writes 76.5 ms and drain 30.5 ms for each vsync. VU1 about 67 ms (Estimate) | Board |
| Fight, VU4 (VU 150 MHz, K161, K163, K165), frame time | 84.61 ms, GS busy 10.341 M clocks (61 %), ring writes 52.3 ms and drain 25.2 ms for each vsync. Without the drain (test) 84.28 ms | Board |
| Fight, VU6 (PATH1 FIFO 16 k quadwords, K167), frame time | 80.02 ms. VU1_XSTALL 3.42 M to 2.04 M clocks | Board |
| Fight, VU7 (ACC distance 2, counters VU1_RUN and VU1_STARVE, K168, K169), frame time | 74.32 ms. VU1_RUN 9.51 M, VU1_STARVE 0.21 M, VU1_XSTALL 2.38 M clocks | Board |
| Fight, VU8 (register distance 5, K170), frame time | 72.60 ms. VU1_RUN 9.35 M, VU1_XSTALL 2.57 M clocks | Board |
| Fight, VU9 (overflow ring of the PATH1 FIFO in DDR, K171), frame time | 60.97 ms. GS busy 10.11 M of 12.07 M clocks, VU1_XSTALL 0, VU1_SPILL 9.25 M | Board |
| Fight, VU10 (prefetch of the texture cache, K172), frame time | 60.20 ms. GS busy 9.64 M of 10.84 M clocks, texture cache S1 wait 1.02 M | Board |
| Fight, VU10 with `PS2_GS_FPGA_ASYNC=1` (fence and present thread, K173), frame time | 53.21 ms. Emulation thread 50.37 ms CPU time | Board |
| Fight, E3 (one FPCR switch for each group of VU0 macro instructions, K174), frame time | 52.75 ms. Emulation thread 48.85 ms CPU time | Board |
| Fight, VU11 (64 sets in the texture cache of each lane, K175), frame time | 49.99 ms. GS busy 9.08 M clocks, lane wait 1.19 M. Emulation thread 48.97 ms CPU time | Board |
| Fight, VU11, E4 and E5 (K178), frame time | 49.40 ms. GS busy 9.18 M of 9.58 M clocks. Emulation thread 47.37 ms CPU time | Board |
| Fight, VU11, E4, E5 and programs without PIE (K179), frame time | 49.15 ms. Emulation thread 46.13 ms CPU time | Board |

Result: the GS at 150 MHz needs about 102 ms for each frame. Thus the GS clock sets the frame time, not VU1. With VU1 in the FPGA, the frame needs
a GS of 200 MHz (about 77 ms) and fewer GS clocks (S9). The design with VU1 and the GS at 200 MHz needs about 25000 LUTs less (K154).

### 6.3 What VU1 in the FPGA needs

1. The fight needs 90.63 ms of A53 time for the VU1 programs. A frame of 20 ms needs the same pairs in less than about 15 ms.
2. Thus `vu1_core` must be about 10 times faster than now: a higher clock (100 MHz or more) and fewer clocks for each pair.
3. Measure the clocks for each pair of the fight programs first (counter VU1_PAIRS with 64 bits, a busy counter of `vu1_core`).
4. Done (K149): the recorded fight programs need 2.47 clocks for each pair in `vu1_core_tb` (LEAN). The fight has about 2.1 M pairs for each frame.
5. The VU1 work on two CPU threads is not possible without a change of the program order. The programs use the registers of the program before.

## 7. Data flow analysis (2026-11-12)

Question of the user: is the limit the area of the FPGA, or do the units wait for each other?
This section follows the data of one frame through all units. It uses the measurements of the fight (sections 1.1, 3.5, 5.3 and 6.2).
Result: the largest loss of the GS is a rule of the data flow, not the speed of a unit.

### 7.1 Chain of the units and their coupling

| Stage | Buffer to the next stage | The stage waits for | Measurement in the fight |
|---|---|---|---|
| Emulation thread (EE, IOP, VIF0, IPU) | Queue to the vector-unit thread and to the render thread | The frame before at the vsync (`post_present`) | 55.35 ms of work for each frame (Board) |
| Vector-unit thread (VIF1, VU1 programs, XGKICK) | Queue to the render thread (a copy of the XGKICK data) | Work of the emulation thread | 90.55 ms of work. The frame time is 91.23 ms (Board) |
| Render thread (GIF packet walk, ring write) | GIF ring in the DDR memory | Space in the ring, drain of the GS at the vsync | 38.15 ms of work (Board) |
| Ring reader, `vu1_port` | Command FIFO of `gs_core` (16 entries) | `o_ready` of `gs_core` | — |
| `gs_core` front end (`gif_unpack`, register file, `gs_vertex`) | None. One primitive record at a time | The end of all writes of the primitive before (hazard rule 7 of `gs_core`) | See section 7.2 |
| Setup (`gs_tri_dda`, about 40 clocks) | None. The planes are stable signals for the stages after it | Its start pulse | See section 7.2 |
| Coverage (`gs_tri_cov`), tile records | Credit FIFO of `gs_ttile` | Space in `gs_ttile` | — |
| Texture lanes (`gs_texlane`, 4 lanes) and `gs_tile` | Line caches, tile port of `gs_pcache` | Line fills, the tile of the store | Lane wait 1.45 M clocks, texture cache wait 2.28 M clocks (Sim) |
| GS memory (`gs_pcache`, URAM) | — | — | Not a limit now |
| `vu1_core` (build with `GS_VU1=1`) | PATH1 FIFO of 2048 quadwords to `gs_core` | Space in the PATH1 FIFO only | With VU1c the GS is busy in 54.3 % of the clocks: the GS waits for VU1 (Board) |

### 7.2 Findings

1. **The limit of the fight is the vector-unit thread now, not the GS.** The frame time (91.23 ms) is the work time of this thread (90.55 ms).
   The GS is busy 74.6 ms of each frame. Thus a GS of no time gives a frame of about 90 ms, not of 20 ms.
   - Measured (Board, `PS2_VU_TIME=40`, 2400 frames): 92664049 calls of compiled programs.
   This is 38610 calls for each frame. They need 74.0 ms for each frame with the timer. The thread needs 109.12 ms then. Without the timer cost the programs need about 65 ms of the 90.55 ms.
   VIF1 and the transport need about 25 ms. Thus the thread time is work, not a wait.
   - The programs `6683E830B2A71E26` (13.9 %) and `8307C66D776AF047` (12.9 %) have the most time. 542 programs ran.
2. **`gs_core` draws one primitive at a time through the full pipeline.** The front end takes the next FIFO entry only
   after the last write of the primitive before. The setup of triangle N + 1 does not start while triangle N is in the tile stages.
   Each primitive pays the decision, the setup and the drain of the pipeline in sequence.
3. **Split of the clocks of the tile primitives of fight frame 10500 (Sim, probe A, 2026-11-12, K145).**
   The first version of this finding was an estimate: 6.3 M serial clocks. Its parts were setup 2.8 M, drain 1.5 M and texture waits 2.2 M.
   The probe confirms the total of the serial cost, but not its parts. 68741 primitives go through the tile path in 8.727 M clocks.

   | Phase (exclusive) | Clocks for each frame | Clocks for each primitive | Estimate before |
   |---|---:|---:|---|
   | Overlap decision (7) and check of `gs_tile` (3) | 0.687 M | 10.0 | 2.0 M with the vertex writes |
   | Setup of `gs_tri_dda` | 2.029 M | 29.5 (40 with tiles, about 11 without) | 2.8 M |
   | Raster: issue 1.054 M, gaps of the DDA 0.402 M, other 0.094 M | 1.550 M | 22.6 | Issue 1.8 M |
   | Credit buffer full (texture fills, mostly 103 sprites) | 0.453 M | 6.6 | Texture waits 2.2 M |
   | Drain: a lane waits for a texture fill | 0.831 M | 12.1 | (in the texture waits) |
   | Drain: latency of `gs_dda_eval`, `gs_texlane` and collect | 2.079 M | 30.2 (median 52 with texture) | Drain 1.5 M |
   | Drain: `gs_tile` after the last record, back pressure | 1.098 M | 16.0 (median 21) | (in the drain) |
   | Sum | 8.727 M | 127.0 | 10.24 M (with 1.51 M of textured sprites on the pixel path) |

   The largest serial part is the drain of the lanes and of `gs_tile`: about 73 clocks for each triangle that draws (3.18 M).
   The setup is second (2.03 M). 23456 textured triangles (39 %) have no tile. They cost 26.7 clocks each (0.63 M).
   The gap between two primitives is 4 clocks (median). The command FIFO is almost never empty: the input stream is not the limit.

4. **VU1 and the GS are parallel already.** `vu1_port` (second version) does not stop the ring. `vu1_core` waits only if the PATH1 FIFO is full.
   The measurement VU1c shows the opposite direction: the GS has idle time and `vu1_core` at 75 MHz is the limit (section 6.2).
5. **The memories do not force a sequence.** Block RAM has two ports with two clocks. URAM has two ports with one clock.
   `gs_pcache` gives the GS memory to more than one reader and writer (tile lane, line lane, read port, two write ports).
   The VU1 memories are block RAM. `vu_xfifo` joins the two clocks.
6. **The CPU side copies each GIF quadword three times.** The emulation thread or the vector-unit thread posts it into a queue,
   the render thread walks the packet and writes it into the ring. The render thread needs 38 ms of a core for this work.

### 7.3 Other GPU designs

| Design | Data flow | What applies to the GS |
|---|---|---|
| PSX GPU of `fpga-mister` (`_Checkouts/PSX_MiSTer/rtl/gpu*.vhd`) | Input FIFO of 256 words. One command at a time: the FIFO read needs `proc_idle` and an empty pixel pipeline. `gpu_poly` has about 20 setup states, then it walks the edges and draws one line span after the other (`REQUESTLINE` reads the line of the VRAM, `PROCPIXELS` gives one pixel in each clock). Output FIFO of 256 pixel writes to the memory. The state `WAITIMING` makes the unit as slow as the console | The unit is serial also. It is fast enough because a PS1 frame has some thousand polygons and the FPGA is much faster than the console. The fight of GoW2 has 69000 triangles of 46 pixels: the cost for each primitive counts 20 times more. Parts to use: spans from an edge walk (no box scan), the read of the destination line before the pixels, FIFOs at the input and at the output |
| PS2 GS (console) | Setup unit (DDA) in front of 16 pixel engines in parallel. The EE fills a FIFO | Setup and pixel work are different stages with a buffer between them |
| PC GPU pipeline | Vertex, primitive assembly, setup, coarse and fine raster, fragment, output merge. A FIFO is between all stages. Many triangles are in the pipeline at the same time. The state goes with the primitive (state vector). The output stage keeps the order of the fragments of one pixel | The model for section 7.4 |
| Tile-based GPU (mobile) | The primitives of a frame go into bins of screen tiles first. Then each bin is drawn | Not applicable in a direct way: the GS reads the frame as a texture in the middle of a frame, and the game expects the order of the stream. A bin structure for parts of a frame is an option for later (more than one raster unit) |

### 7.4 Proposal S9: primitive pipeline in `gs_core`

The rule "one primitive in the pipeline" becomes "the stages work on different primitives". Each stage has a FIFO at its output and stops only for a full FIFO.

| Stage | Change | Buffer |
|---|---|---|
| A. Front end | It takes the register writes and the vertices without a wait for the pixels. Each primitive record gets a copy of the context registers that the later stages use (FRAME, ZBUF, TEST, ALPHA, SCISSOR, TEX0, TEX1, CLAMP and others) | Primitive FIFO (16 records or more, block RAM) |
| B. Setup | `gs_tri_dda` setup of primitive N + 1 while primitive N is in the raster. Two setup units in turn, or a shorter setup: the raster of a mean triangle needs 26 clocks, the setup 40 | Plane FIFO (planes, box, context tag) |
| C. Coverage | `gs_tri_cov` gives tile records with the tag of their primitive, one primitive directly after the other | The credit FIFO of `gs_ttile` |
| D. Texture lanes | The planes come from a table that the tag selects (now: stable signals). The setup stage knows the texture box of the primitive and requests the texture lines before the first tile | Line caches, prefetch requests |
| E. `gs_tile` | Tiles of primitive N + 1 follow the tiles of primitive N. A tile that has the address of a tile in work waits for its write (address compare, as the word scoreboard) | Tile FIFO |

Cases that drain the pipeline as now (the hazard rule stays for them):

1. A primitive with the overlap rule (the texture is the frame or the Z buffer).
2. An IMAGE transfer, a CLUT load, a write into a texture that is in the line caches (the coherence port has the rule).
3. A change of a register that has no copy in the primitive record.

Step S9a (done, Sim, K156) is a small form of the steps D and E for triangles with the same context.
Step S9b (Sim, K159): `gs_tri_dda` does the setup of the next triangle of the chain while it rasters the triangle before.
The window 45 % to 50 % of the fight frame gives −5.9 % of the chain clocks and −1.3 % of all clocks of the window.
Most triangles have 1 to 3 records, thus the setup of 41 clocks sets their rate.

The next step is a shorter setup (measure 2 of S9). The model gives about −3.4 % of the chain clocks for 41 to 25 clocks (K160).
The front end takes only the vertex writes of the next triangle (no context copy). `gs_ttile` keeps a copy of the planes, and `gs_tile` compares the addresses of the tiles in work.

This is the dual buffer of the question, at the level of the primitive and not of the frame.
A buffer of a full frame does not make the GS faster. The work of each stage stays the same, and the frame gets one frame of delay.
The frame is not the unit of the hazards either (texture from the frame in the middle of a frame).

Expected effect (Estimate, fight frame): the 6.3 M serial clocks go to the setup rate. With 2 units this is 20 clocks for each primitive, 1.4 M clocks in parallel to the raster.
The tile primitives then need about 1.8 M clocks for the issue and less than 2.2 M for the texture waits.
The value before is 10.24 M.
The other classes stay: primitives with the overlap rule 2.68 M, SPRITE without texture 0.38 M, IMAGE transfer.

Thus the frame goes from 14.9 M to about 6 M to 7 M clocks. The budget is 4.00 M. The overlap class is the next target after S9.

Risks: the context copy is wide (area). The design is at 77 % of the LUTs and has no timing margin. The proof of the order needs the test loop with random primitives that share tiles.

### 7.5 Data flow of the CPU side and of VU1

1. **Vector-unit thread (90.55 ms).** The VU1 programs run in sequence on one A53 core. The same code needs 7.25 ms on the host.
   Option (a): fewer instructions in the compiled programs (flag results only if a later instruction reads them, K132 and section 5.3).
   Option (b): VU1 in the FPGA with a pipelined `vu1_core` (about one pair in each clock, 100 MHz or more).
   Option (c): VIF1 on its own core (about 14 % of the thread).
   - The split is in section 7.2, finding 1: about 65 ms programs, about 25 ms VIF1 and transport.
2. **No render thread for PATH1.** New idea: the vector-unit thread writes its XGKICK packets directly into a second ring.
   The FPGA merges the two rings with sequence marks. This removes two copies and most of the 38 ms of the render thread. The core is then free for VIF1 or for the IPU.
3. **Vsync without a wait.** New idea: the end of a frame is a mark in the ring. The FPGA does the flip when the mark comes.
   The CPU then waits only for a full ring. Now the emulation thread waits in `post_present`, and the GS has no work in 18 % of the clocks.
4. **Emulation thread (55.35 ms).** It has no wait in the fight that a buffer removes. It needs a profile (done: sections 5.4 and 5.5).

### 7.6 Conclusion

1. The feeling of the user is correct for the GS. About 60 % of the clocks of the tile primitives are serial cost of the data flow (Estimate).
2. It is not the complete answer for the frame time: the vector-unit thread (90 ms) and the emulation thread (55 ms) are CPU work. A buffer does not remove work.
3. Order of the work: confirm the split of section 7.2 with a probe. Then build S9 (section 7.4) in the steps A to E. The vector-unit work (section 7.5) is a second line of work with the same weight.

## 8. Next steps

Replaced by section 13 (2026-11-15). The steps of the earlier list are done or are in section 13.
The done steps are S9, VU1 in the FPGA, the profile of the emulation thread and the CORE_STATUS report (PLAN O24, K227). The git history has the old list.

## 9. Commands and data

| Task | Command or file |
|---|---|
| Build of the bitstream | The values of section 3.2, then `PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make create` and `make build` in `systemd-run --user --scope -p MemoryMax=48G -p MemorySwapMax=0` |
| Simulation | `PLATFORM=zcu106 FLOW=recomp make sim` (quick set), `SIM_LEVEL=full` for the full set |
| OOC of one unit | `vivado -mode batch -source firmware/recomp/hdl/gs/syn/ooc_synth.tcl -tclargs <top> <dir> 5.000 xczu7ev-ffvc1156-2-e <files>`, generics in `OOC_GENERICS` |
| Cut one frame of a dump | `firmware/recomp/tools/gsdcut/gsdcut.py <dump> <out> <first vsync> <last vsync>` |
| Board frame time | `/var/tmp/hb/gow2/sb3/run.sh` (t0, t1, t2), result in `sb3/result.txt` |
| Board run of the fight | `/var/tmp/hb/gow2/sbp/gamel.sh <name> <program> [VAR=value ...]` (state of frame 8900, frame time, pictures, GS counters each 5 seconds) |
| Board run of the video | `/var/tmp/hb/gow2/sbp/run.sh <name> <program>` (3400 frames from the boot) |
| Game control | `--press frame:button[:frames]`, `--save-state frame:file`, `--load-state file` of `ps2run` (K131) |
| VU1 programs of a part of the game | Record run with `PS2_VU_RECORD=<fork>/games/gow2/vu1 PS2_VU0_RECORD=<fork>/games/gow2/vu0`, then `build/tools/vurecomp games/gow2/vu1 generated/gow2 --vu0-dir games/gow2/vu0` and a new build (K132) |
| VU1 in the FPGA | Build value `GS_VU1=1`, run with `PS2_VU1_FPGA=1` |
| Board GS counters | `/var/tmp/hb/gow2/prof3/run.sh`, difference of `p230.log` and `p240.log` |
| Thread sampler | `firmware/recomp/tools/pcsamp`, board script `vb/samp.sh` |
| VU1 time | `PS2_VU_TIME=1` (12 programs), `PS2_VU_TIME=9999` (all programs). The report comes at the end of the run (board program `vu/ps2run-vt` or later) |
| Area of each unit | `report_utilization -hierarchical` on `impl_1/design_1_wrapper_postroute_physopt.dcp` (section 3.4) |
| VU1 pairs | `PS2_VU_INTERPRET=1 PS2_VU_COUNT=1` |
| Pixel classes | `PS2_GS_PIXSTAT=1 ps2gsreplay gow2.gsd --stats` (K108). The same variable works in `ps2run` (the statistics come at the end of the run) |

## 10. Candidates: expected and measured effect

The table records the candidates of 2026-11-12 with the expected effect before the work.
Write the measured effect into the last column after each step. Do not change the expected values later.
Base: fight, bitstream S8c, frame 91.23 ms. Vector units 90.55 ms, emulation 55.35 ms, render 38.15 ms. GS busy 86.6 %, about 14.9 M GS clocks for each frame.

| ID | Candidate | Unit | Expected effect (Estimate, 2026-11-12) | Work | Risk | State | Measured effect |
|---|---|---|---|---|---|---|---|
| A | Probe in `gs_core`: clocks of each phase of a tile triangle (Sim, fight frame 10500) | GS | Confirms or rejects the 6.3 M serial clocks of section 7.2. It is the base for B | Small (about 1 day, Sim about 25 min) | Low | Done 2026-11-12 (Sim 67 min) | Total confirmed (serial cost about 6.3 M), parts rejected: drain 3.18 M (estimate 1.5 M), setup 2.03 M (2.8 M), texture waits 1.28 M (2.2 M). New estimate for B: tile path 8.73 M to about 2 M to 2.5 M, frame about 14.5 M to about 8 M (not 6 M to 7 M), section 7.2 (Sim) |
| B | S9 primitive pipeline in `gs_core` (section 7.4, steps A to E) | GS | 14.9 M to 6 M to 7 M GS clocks for each frame | Large | High: area, timing, order | Step S9a done 2026-11-13 (Sim, route, board, K156): tile chain, the tiles of the next triangle follow the tiles of the triangle before. Open: the steps B to E | S9a, Sim of fight frame 10500: 15.52 M to 11.70 M clocks (−24.6 %), memory equal. Board (bitstream S9a, program c3): GS busy 14.169 M to 10.809 M clocks for each fight frame (−23.7 %, 54 ms at 200 MHz), tile class 8.54 M to 5.86 M. Frame 79.69 ms to 76.58 ms: the vector-unit thread (76.51 ms) sets the frame. 8 of 8 pictures equal to S8f. 162906 LUTs, WNS −0.130 ns |
| C | Fewer instructions in the compiled VU1 programs (flags only if an instruction reads them, fewer NEON instructions for the fix rule) | Vector-unit thread | A part of the 65 ms of the VU1 programs. It applies to all 542 programs | Medium | Low, software only | Steps 1 and 2 done 2026-11-12 | Step 1 (K140, K142): frame 91.23 ms to 86.36 ms (−4.87 ms), vector units 90.57 ms to 84.86 ms (−5.71 ms). New generator in the tool −3.23 ms, `vitof`, `clip_value` and `fp::div` −2.48 ms. Pictures equal (Board). Step 2 (K147, vurecomp 7, fewer `vfix`): vector units 84.84 ms to 83.08 ms (−1.76 ms), frame 85.80 ms to 84.60 ms, 8 of 8 pictures equal (Board, S8d). The flags are only in the 118 programs that read them: no gain there |
| D | Pipelined `vu1_core` (about one pair in each clock, 100 MHz or more) | Vector-unit thread to the FPGA | Thread from 90 ms to about 25 ms. `vu1_core` must be about 10 times faster | Large | High: 88 % LUTs, timing | Analysis done 2026-11-12, work stopped (K149) | Sim with 699 recorded fight programs: 2.47 clocks for each pair (upper hazard 0.78, flag words 0.17, Q 0.15). The fight has about 2.1 M pairs for each frame (not 0.75 M): about 70 ms at 75 MHz. With VU1 the GS must run at 150 MHz (about 97 ms for each fight frame). D gives a gain only after H, with its own VU clock and about one pair in each clock (Sim, Estimate) |
| E | Second ring for PATH1 (the vector-unit thread writes the XGKICK data, the FPGA merges the rings) | Render and vector-unit thread | Removes most of the 38 ms of the render thread and a part of the 25 ms transport | Medium | Medium: sequence marks | Open | — |
| F | Profile of the emulation thread in the fight (first the cause of the `pcsamp` fault with `--load-state`), then VU0 macro operations as inline code | Emulation thread | Not known. Title menu: 14 % of the thread in VU0 macro operations | Small (profile), then medium | Low | Profile, F1, F2, F3 done 2026-11-12 (section 5.4, `perfsamp` in place of `pcsamp`) | Profile: VU0 macro operations 28.5 % of the thread (about 15.7 ms), IOP 16.7 %. F1 (inline): emulation +1.67 ms. F2 (float unit with correction): +1.27 ms. Both not taken (K143). F3 (`PS2_VU0_MACRO_FLAGS=0`, K144): emulation 55.47 ms to 51.39 ms (−4.08 ms), pictures equal (Board) |
| G | VIF1 on its own core | Vector-unit thread | About 14 % of the thread | Medium | Medium | Done 2026-11-12 (`PS2_VIF_THREAD=1`, K148) | Vector units 83.08 ms to 76.91 ms (−6.17 ms), frame 84.60 ms to 81.15 ms (−3.45 ms). VIF thread 22.31 ms, emulation 51.58 ms to 54.17 ms (4 threads on 4 cores). 8 of 8 pictures equal (Board, S8d), host pictures equal |
| H | Area and timing: remove `hdmi_rx` and `v_frmbuf_wr` (about 17000 LUTs), release build without `GS_PERF_CLASS` | Condition for B and D | Timing closed at 200 MHz | Small to medium | Low | Step 1 done 2026-11-13 (`GS_NO_RX=1`, bitstream S8f, K152). Open: the last 0.134 ns (release build without `GS_PERF_CLASS`, or a pipeline register) | Route, the same HDL as S8e: 178885 to 160948 LUTs (−17937, 69.9 %), WNS −1.276 ns to −0.134 ns (700 failing endpoints in place of 18653). Board: boot PASS, fight 79.69 ms, GS busy 14.163 M clocks for each frame, 8 of 8 pictures equal to S8e. Timing is not closed yet |
| I | Finer rule for the primitives with the overlap rule (2.68 M clocks in the fight) | GS | Up to 2.7 M clocks for each frame | Medium | Medium | Open | — |
| K | Test of an empty coverage before the setup of a triangle (new from probe A) | GS | Up to 0.63 M clocks for each fight frame (23456 textured triangles without a tile) | Small | Low | Done 2026-11-12 (bitstream S8d) | GS busy 14.864 M to 14.596 M clocks for each fight frame (−0.268 M, −1.8 %), tile path counter −3.5 %. Frame 86.35 ms to 85.80 ms (the vector units set the frame). 8 of 8 pictures equal (Board, K146) |
| I1 | Own word rule also for a SPRITE with the nearest filter and for PSMCT16 and PSMCT16S (step 1 of I). Host count, 20 fight frames: about 0.69 M pixels for each frame go through the overlap rule, but each pixel reads only its own word | GS | −0.3 M to −1.0 M GS clocks for each fight frame. No change of the frame time while the vector-unit thread (76.91 ms) is slower than the GS (about 73 ms) | Small | Low | Done 2026-11-13 (bitstream S8e, K151) | GS busy 14.340 M to 14.159 M clocks for each fight frame (−0.18 M, −1.3 %, counter sum of the whole run against S8d with the same program c3). Overlap class 2.627 M to 2.044 M, the tile classes +0.40 M. Frame 80.78 ms to 79.72 ms (−1.06 ms). 8 of 8 pictures equal (Board). WNS −1.276 ns (S8d −0.267 ns): a measurement bitstream |
| C3 | Step 3 of C: the MAC and status flags are not live at the end of a VU1 program when no program reads the status and no program reads the MAC flags before its first write (GoW2: no FSAND, FSEQ, FSOR in the 609 programs). The generator then computes the flags only before a reader in the same program | Vector-unit thread | −2 ms to −6 ms of the vector-unit thread (76.91 ms). The two hot programs (20.5 % of the thread) have 73 flag writers and 9 MAC readers. Frame −1 ms to −4 ms (the GS at about 73 ms is the next limit) | Small | Low: a check in the generator for each program | Done 2026-11-13 (fork `1f9acd3`, vurecomp 8, K150) | Static: 2550 flag writers to 928 (hot programs 73 to 23 and 44 to 11). Board, S8d: vector units 76.91 ms to 76.10 ms (−0.81 ms), frame 81.15 ms to 80.78 ms (−0.37 ms). 8 of 8 pictures equal (Board and host). Less than expected: the flag code is a small part of the thread time |
| J | Vsync without a wait (flip mark in the ring) | Emulation thread | Removes the wait in `post_present` | Small to medium | Low | Open | — |
| D.1 | Step 1 of D: bypass of the adder result to the ACC read of `vu_fmac` (LEAN). A word that reads ACC issues 3 clocks after the word that writes ACC, not 4 | `vu1_core` | Cycle model (`vu1model.py`, K153): 2.47 to about 2.24 clocks for each pair | Small | Low | Done 2026-11-13 (Sim) | Sim, 699 fight programs: 2648035 to 2409810 clocks (2.474 to 2.252 clocks for each pair). The same single difference (program 392, K149) |
| D.2 | Step 2 of D: a store word waits only while the XGKICK packet can still read its qword (end of the packet from the tag with EOP). `vu1_port` starts the next command before the packet is out | `vu1_core`, `vu1_port` | Store waits 0.12 clocks for each pair to about 0 | Small | Medium: memory order | Done 2026-11-13 (Sim) | Sim: store waits 0.124 to 0.002 clocks for each pair. Clocks to the ends of the programs: 2409810 to 2279723 (2.130 clocks for each pair) |
| D.3 | Step 3 of D: a flag word waits only for the flag events that it can see (cycle ts + 4 <= t) | `vu_flags` | Up to −0.17 clocks for each pair | Medium | Medium: ring of 8 entries | Done 2026-11-13 (Sim, K153) | Sim: clocks to the ends of the programs 2282265 to 2159688 (2.130 to 2.018 clocks for each pair). FMAND waits 5.2 clocks (10.0 before), FCGET 0.9 (7.8), FMEQ 3.0 (8.5). 4000 random programs PASS, two mutants fail |
| D.4 | Step 4 of D: adder loop of 2 clocks for ACC (ACC distance 2) | `vu_fmac` | −0.21 clocks for each pair (model) | Medium | Medium: timing of the adder | Done 2026-11-14 (Sim, OOC, board, K169). Close path and far path, LAT 7 to 6 | Sim: 1.891 to 1.589 clocks for each pair. OOC of `vu1_core` at 150 MHz: fmax 152.2 MHz. VU7: WNS +0.021 ns (VU clock), fight 80.02 ms to 74.32 ms |
| D.5 | Step 5 of D: bypass of the upper result to the operands (register distance 8 to 6) | `vu_upper` | −0.1 to −0.2 clocks for each pair (model) | Medium | Medium: issue path | Done 2026-11-13 (Sim, OOC, K153) | OOC of `vu1_core` at 150 MHz: WNS +0.159 ns, 29195 LUTs. Sim: the write-back lanes go to the operands of the upper word in the same clock. A source with one pending write waits one clock less. Clocks to the ends of the programs: 2159688 to 2108612 (2.018 to 1.970 clocks for each pair). 4000 random programs PASS |
| D.6 | Step 6 of D: own VU clock of 125 MHz to 150 MHz (cycle model of `vu_flags` with absolute times, more stages in `vu_efu` and in the divide unit, issue path, FIFOs between two clocks that are not related) | `vu1_core`, `vu1_port` | OOC at 150 MHz now: WNS −3.280 ns (`vu_flags`). With about 1.7 clocks for each pair: 2.1 M pairs in 24 ms (150 MHz) to 29 ms (125 MHz) | Large | High: timing | Done 2026-11-13 (OOC, Sim, route, board, K153 to K155). Bitstream VU1d: GS 150 MHz, VU 100 MHz, WNS +0.112 ns. Fight 133.21 ms (the GS clock is the limit), vector units 23.65 ms, 8 of 8 pictures equal | OOC of `vu1_core` at 150 MHz: WNS −3.280 ns to +0.474 ns (fmax 161.5 MHz), 26571 LUTs. `vu_xfifo` with Gray pointers, `vu1_port` with synchronizers, `GS_VU_MHZ` and `zcu106_hdmi_gs_vu1.xdc`. `vu1_port_tb` PASS with 150 MHz and 250 MHz against 200 MHz |
| D.7 | Step 7 of D: a load word (LQ, LQI, LQD, ILW, ILWR) blocks only the words that read its target, not the next pair | `vu_lower`, `vu1_core` | Model after D.3: 1.931 to 1.832 clocks for each pair (without the flag and store waits) | Medium | Medium: the VF and VI write ports of `vu_lower` | Done 2026-11-13 for LQ, LQI, LQD to VF1 .. VF31 (Sim, K153). ILW and ILWR still block one clock (Sim, OOC, K153) | OOC of `vu1_core` at 150 MHz with D.5 and D.7: WNS +0.113 ns, 27517 LUTs. Sim: 2108612 to 2024194 clocks (1.970 to 1.891 clocks for each pair). 4000 random programs PASS. Two mutants (no upper wait, no wait for the VF write port) give 55 and 110 errors |
| D.8 | Step 8 of D: the last stage of `vu_fmac` LEAN in the adder stage (register distance 6 to 5) | `vu_fmac` | Model: 1.600 to 1.515 clocks for each pair | Small | Medium: timing of A2 | Done 2026-11-14 (Sim, OOC, board, K170) | Sim: 1.589 to 1.485 clocks for each pair. OOC: WNS +0.133 ns. VU8: WNS 0.000 ns (VU clock), fight 74.32 ms to 72.60 ms |
| G1 | PSMCT16 and PSMCT16S frame in the tile path (`TT_CT16`, the channel shuffle sprites) and the prefetch of the lane caches (`TT_PREF`) | GS | −0.3 to −0.4 M GS clocks for each frame | Medium | Medium: half words in `gs_tile` | Done 2026-11-14 (board VU12, K182, K187) | Full frame sim 9.875 M to 9.769 M clocks (−1.1 %) |
| C1 | IOP interpreter: direct RAM access, switch check only after a slow instruction, pc and npc in registers | Emulation thread | 1 to 2 ms | Small | Low | Done 2026-11-14 (board, K180) | Emulation thread 45.84 ms to 44.42 ms (−1.42 ms), frame 49.18 ms |
| C2 | Copy into the VU ring (38 MB/s) faster | Emulation thread | 0.5 to 1 ms | Small | Low | Rejected 2026-11-14 (K181) | `stnp` copy: 44.80 ms against 44.42 ms. No safe copy without the ring |
| G6a | Look ahead of each texture lane (`TT_LOOK=16`): the lane cache finds the lines of the next quads before they arrive (prefetch queue) | GS | S1 stall of `gs_texc` (1.0 M clocks) less | Medium | Medium | Done 2026-11-14 (board VU12, K183, K187) | Full frame sim 9.375 M clocks (−5.1 % against VU11) |
| G6c | Line buffer of 2 lines in each texture lane (`TT_SBUF`): the lane reads the look ahead lines while its cache is busy | GS | Lane wait less | Medium | Medium: write snoop | Done 2026-11-14 (board VU12, K184, K187) | Full frame sim 9.212 M clocks (−6.7 % against VU11). Window 45 to 50 %: lane wait for each triangle 107 to 65 clocks. Board VU12 (G1, G6a, G6c): frame 49.15 ms to 46.88 ms |
| C3 | PGO of the game program with a profile of the fight (clang 18, `RECOMP_PGO_GEN`, `RECOMP_PGO_USE`) | Emulation thread | 1 to 3 ms | Small | Low | Done 2026-11-14 (board, K186) | Emulation thread 44.42 ms to 41.78 ms. Frame 49.15 ms (the GS is the limit) |
| C4 | VU0 macro instructions that the PGO build can inline (`PS2_VU_MACRO_INLINE`, fork `b53d21e`) | Emulation thread | 1 ms | Small | Low | Done 2026-11-15 (board VU16, K195) | Emulation thread 41.03 ms to 39.86 ms, frame 42.67 ms to 42.39 ms |
| G7 | IMAGE transfer with 4 pixels in each clock for aligned PSMT4 transfers (`XF_GROUP`) | GS | −0.5 M GS clocks for each frame | Small | Low | Done 2026-11-14 (board VU13, K188) | All 18 transfers of the frame: 1.460 M to 0.963 M clocks, memory equal. Board VU13: frame 46.88 ms to 46.29 ms |
| G8 | Bilinear copies of the frame on itself (16 PSMCT24 sprites, 32 x 256, U - X = 0 and U - X = 1): faster texture fills of the pixel path | GS | Up to −0.3 M GS clocks for each frame | Medium to large | Medium | Done 2026-11-14 (board VU15, K193) | The 16 sprites need 450 k clocks (3.4 clocks for each pixel), the diagonal order and the general overlap rule the same. Limit: 7051 demand fills for each 8 sprites (4240 are compulsory), 23 clocks each. A prefetch of line + 1 for bilinear quads: −11 k clocks only. Needs a look ahead in the pixel path. Done: look ahead of 16 quads and a write update that can wait (`GS_TEX_LOOK=16`). Full frame 8.451 M to 8.008 M clocks. Board VU15: 45.78 ms to 45.23 ms |
| G9 | Faster setup of `gs_tri_dda`: own multipliers for the area, divider with 3 bits in each clock | GS | −2 to −3 % of the chain clocks (model) | Medium | Low | Done 2026-11-14 (board VU14, K189) | Setup 40.9 to 32.0 clocks. Window 45 to 50 %: 1.937 M to 1.908 M clocks (−1.5 %), memory equal. Full frame sim with G7: 8.451 M clocks. Board VU14: frame 46.29 ms to 45.82 ms |
| D9 | DATA commands of `vu1_port` while a VU1 program runs (`GS_VU_DOVL`), sync bit after FLUSH in the fork | VU1 in the FPGA | −2.8 ms of VU1 time for each frame | Medium | Medium | Done 2026-11-15 (board VU16, K194) | VU1 was the limit after VU15 (VU1_ACT 97 % to 99.9 %). Board VU16: 45.20 ms to 42.67 ms |
| G10 | Tile area of a textured sprite is its rectangle clipped to SCISSOR (`TT_SBOX`): channel shuffle sprites with FBW 1 use the tile path | GS | −0.04 M GS clocks for each frame | Small | Low | Done 2026-11-15 (board VU17, K196) | Full frame sim 8.008 M to 7.967 M clocks, memory equal. Board VU17: frame 42.39 ms to 42.25 ms. The exact pixel box gives 7.935 M clocks but 34 words with a difference of 1 (open) |
| G11 | 4 texture lanes in the tile path (`TT_LANES=4`) | GS | Lane wait less | Small | Medium: area, timing | Rejected 2026-11-15 (K197) | Window 45 to 50 %: −1.2 % clocks, the lane wait goes up |

The vector-unit thread (90.55 ms) and the GS (about 79 ms busy) are both near the frame time. Thus one of them alone does not give a much shorter frame.

### 10.1 Candidates from the code analysis of 2026-11-13 (after VU2, K162)

The values are estimates from code reading and from the PMU profile of VU2 (program m1). Nothing was measured.

Feed path (render thread, `gsfpga.c`, `fpga.cpp`):

| Id | Change | Effect (Estimate) | Effort | Risk |
|---|---|---|---|---|
| R1 | START of the display frame at a ring pointer (register `START_AT`, shadow display registers, `FLIP_ACK`), the flip in the display thread, no drain at the vsync | 2 to 5 ms for each frame now, 5 to 12 ms at 50 fps | HDL 1.5 days, runtime 1 day | Medium (rule of K69) |
| R2 | Ring mapped as Normal-NC (write combining) and not Device-nGnRnE (K71) | Render thread about 20 ms to 3 to 5 ms CPU, the frame does not change now | 0.5 to 1 day | Low |
| R3 | Low-water mark when the ring is full (fewer `GIF_RD_PTR` reads and sleeps of 20 µs) | About 3 ms CPU | 0.5 day | Low |
| R4 | Ring of 4 MiB (only after R1) | 1 to 2 ms | Small | Low |
| R5 | `vu1fpga::data` writes directly into the queue slot (reserve and commit) | 1 to 2 ms CPU | 1 day | Low |

Emulation thread (fork runtime):

| Id | Change | Effect (Estimate) | Effort | Risk |
|---|---|---|---|---|
| E1 | Measure the IOP (`PS2_IOP_LOAD=1`, PC histogram). If it waits in a loop: skip the loop (rule of the EE skip in `hw.cpp`) | 2 to 4 ms | Small to medium | Low to medium |
| E2 | `iop::kernel::switch_pending` inline (it runs after each IOP instruction) | 1.3 ms | Very small | None |
| E3 | Fused VU0 matrix chain (`mulabc`, `maddabc`, `maddabc`, `maddbc`, about 700 places) and FPCR once for each run. Done for the FPCR (K174): emulation thread −1.5 ms | 2 to 2.8 ms | Medium (generator) | Low |
| E4 | Short dry decode of VIF1 on the emulation thread (only the ops that change state). Done (K178): −0.86 ms | 1.5 to 1.8 ms | Small to medium | Low |
| E5 | Join the `kVif1` posts (one message for each DMA chain). Done (K178): −0.68 ms | 0.7 to 1.0 ms | Medium | Low |
| E6 | SPU2 reverb without the 64-bit modulo. Tested: no gain on the board (K176), reverted | 0.6 to 1.0 ms | Small | None |
| E7 | IOP RAM access inline | 0.5 to 0.8 ms | Small | None |
| E8 | `st128` and `st32` always inline | 0.3 to 0.5 ms | Very small | None |
| E9 | IOP and SPU2 in their own thread | About 9 ms | Large | High (lockstep of SIF and events). Test 2026-11-14 (K190): a worker thread with a synchronous handoff gives no gain (sync_iop 5.62 to 5.43 ms). Only a parallel IOP gives a gain. Step E9a done 2026-11-14 (K192): the SPU2 render on a worker (`PS2_SPU2_THREAD=1`), emulation thread −1.2 ms, frame unchanged (FPGA side sets it). A parallel IOP needs a rollback |

GS (dump of fight frame 10500): after K161, the overlap mode stays only for 23 sprites. These are 16 bilinear PSMCT24 sprites (131 k pixels, each pixel reads its neighbour) and 7 small sprites. The gain of K161 for each frame is about 0.5 M GS clocks (64 sprites, Estimate from the window).

## 11. Plan: half the frame time (2026-11-15, measurements M1 to M4 done)

Status: the measurements M1 to M4 and the lines V1, V2 and V4 are done. Section 13 has the remaining work.
The small steps of K182 to K197 gave 45.78 to 42.25 ms. Each step now gives less than 1 % of the frame.
Three units are near the frame time at the same time. Thus each of them must become about two times faster.

### 11.1 Budget for each unit (board, VU17, fight, counters `sbp/q17.cnt`)

| Unit | Now for each frame | Budget for 20 ms | Factor | Limit in |
|---|---|---|---:|---|
| Emulation thread (EE, IOP, SPU2, VIF1 decode, ring copies) | 39.96 ms CPU on one A53 core at 1.2 GHz | 20 ms or less | 2.0 | All phases |
| VU1 in the FPGA | 5.7 M to 6.2 M VU clocks (150 MHz, 38 to 41 ms), 3.5 M to 4.2 M pairs, 1.48 clocks for each pair | 3.0 M VU clocks | 2.0 to 2.1 | Late phase (VU1_RUN 94 % to 97 %) |
| GS in the FPGA | 6.7 M to 8.4 M busy clocks (200 MHz, 34 to 42 ms). Sim of frame 10500: 7.97 M | 4.0 M clocks | 1.7 to 2.1 | Early phase (busy 97 % to 99.9 %) |

Reference: the PS2 does the same work in 20 ms. Its VU1 runs at 294 MHz with about 1 pair in each clock. Its GS has 16 pixel units (8 with texture).

### 11.2 Rules for this plan

1. Measure first. Each line of work starts with a measurement step that gives the real upper limit (model or probe).
2. A gain in one unit gives only a part for the frame (K195, K196). Thus plan the three lines of work together.
3. Keep the checks: 8 of 8 pictures equal, EE cycles equal, memory of the CPU GS equal, the VU1 interpreter end states equal.
4. The device has 165.6 k of 230.4 k LUTs in use (72 %) and all 96 URAM. Each FPGA approach must name its area.
5. The approaches in the tables also include ideas that do not look possible at first. Their first step is a study, not code.

### 11.3 Emulation thread (factor 2.0)

Profile p17 (K197): the generated EE code (`gen::unit_*`) is 67 % of the thread. The other parts: IOP interpreter 9.7 %, ring copies 8.7 %, VIF1 decode about 5 %, SPU2 about 2 %.
Static mix of the three hottest units: 15 % of the instructions are loads and stores, and 60 % of them access the CPU state (`ps2::Cpu`).

| Id | Approach | Expected effect (Estimate) | Effort | Risk | First step |
|---|---|---|---|---|---|
| H1 | A53 clock 1.2 GHz to 1.333 GHz (the maximum of speed grade -2 from memory, confirm it in DS925). Change in the base system (PLL of the APU), proposal first | −10 % of all CPU threads | Small | Low (power, heat) | Read the clock limits of DS925 for XCZU7EV-2. Write the change of the base system |
| H2 | Code generator of the fork: keep the EE registers in A64 registers across a block (no load and store of `ps2::Cpu` for each instruction). Tools: `noalias` and TBAA information for LLVM, or own register allocation in the generator | −15 % to −30 % of the generated code (Estimate) | Large | Medium: all games use the generator | Count the dynamic loads and stores of the CPU state with the PMU (event of the memory instructions) in the hottest units |
| H3 | Find wait loops of the game in the hottest units (poll of DMA, VIF, GS or vsync state). Skip them as the EE skip of `hw.cpp` does | Not known: 0 to 30 % | Small for the study | Low: EE cycles must stay equal | Map `unit_001C`, `unit_0011`, `unit_0021` to PS2 addresses, find the hot loops |
| H4 | IOP and SPU2 on their own core with a speculative run and a rollback (E9 of section 10.1, K190, K192) | −4 to −5 ms | Very large | High: lockstep of SIF and events | Study: which IOP events does the EE see, and how often must a rollback occur |
| H5 | The FPGA copies the DMA data from the EE memory into the ring (AXI port HPC with cache coherence through the CCI-400). The CPU does not read the cold data (K181) | −3 ms (the ring copies) | Large | Medium: coherence, the EE must wait for the copy | Measure the time of a coherent read of the PL from a cached EE page |
| H6 | A recompiler for the IOP code (the sound driver 989NOMID, 85 % of the IOP instructions, K180) with the method of the EE recompiler | −3 ms | Large | Medium: IOP timing | Count the different IOP blocks of the fight |
| H7 | A later board with a faster CPU (Cortex-A72 or A78 class). It is not the ZCU106 (decision of the user: only the ZCU106 now) | −50 % or more (Estimate) | Large (new target) | Low for the software | Decision of the user only |
| H8 | The EE (R5900 core, FPU, VU0, DMAC, VIF0, IPU, timers, INTC) in the FPGA, the game code runs directly | Not known. An FPGA R5900 reaches about 100 to 200 MHz (Estimate), the PS2 runs it at 294.912 MHz. Then the EE is 1.5 to 3 times slower than on the PS2 | Very large (years) | Very high: area, all PS2 rules of the EE, a kernel without the Sony BIOS (D11) | Not on the XCZU7EV: about 80 k to 120 k LUTs (Estimate) next to 165.6 k LUTs in use. Study only for a larger device |
| H9 | The IOP (R3000A, 36.864 MHz) in the FPGA, base: `cpu.vhd` of PSX_MiSTer (`fpga-mister`). The IOP code runs directly, SIF through shared memory | −4 ms (IOP interpreter 9.7 %), and SPU2 later | Large | High: the IOP time is then real time, thus the check "EE cycles equal" does not apply. License of PSX_MiSTer (GPL) against D11 | Study: SIF and IOP events, license, area of `cpu.vhd` |

H1 + H2 + H3 can give the factor 2 only if H2 or H3 is large. Thus H3 and the measurement of H2 come first.

### 11.4 VU1 (factor 2.0 to 2.1)

Model of the 699 recorded fight programs (`vu1model.py`, sim 1.485 clocks for each pair, K197).
The parts are upper stalls 0.291 (ACC chains 0.242) and lower hazards 0.100 (DIV after IBNE 0.031).
The other parts are flag words and stores 0.061 and lower busy 0.031.
ACC distance 1 gives 1.367 (−8 %). A Q latency of 1 gives no gain. Thus a faster `vu1_core` alone gives at most −30 % (all stalls removed).

| Id | Approach | Expected effect (Estimate) | Effort | Risk | First step |
|---|---|---|---|---|---|
| V1 | Two `vu1_core` units. `vu1_port` gives each MSCAL to the next free core. DATA and CODE go to both data memories. The XGKICK packets go to the GS in the order of the programs | −40 % to −50 % of the VU1 time | Very large | High: programs that use registers or memory of the program before. Area about 31 k LUTs and block RAM for each core | Analysis of the 699 recorded programs: which programs read VF, VI, ACC, Q or data memory that the program before wrote and DATA did not write. Without such programs V1 is possible |
| V2 | Rejected (K203: at most 1.4 %, the ACC chains stay). Offline schedule of the VU1 programs for the latencies of `vu1_core` (the fork knows all 542 programs). Interleave the iterations of the vertex loops. Each new program must give the same end state as the interpreter for all recorded vectors | −15 % to −25 % (the stalls u and h) | Large | Medium: the order of the flag and the XGKICK effects | Find the loops of the 10 programs with the most pairs. Count the stalls in these loops |
| V3 | VU clock 150 MHz to 200 MHz with more pipeline stages, and V2 to hide the larger latencies | −20 % | Large | High: timing, OOC fmax now 152 MHz | OOC of `vu1_core` with one more stage in the issue path |
| V4 | ACC chain in one clock: the ACC adder of `vu_fmac` LEAN reads ACC in stage A2 and adds in one clock (ACC distance 1) | −8 % | Medium | Medium: the LEAN rounding must stay the same | Done in HDL and simulation (K204): −8.3 % VU1 clocks of the fight record. Bitstream VU21: frame 39.94 ms (K204). VU22 with the shorter ACC path: WNS −0.623 ns at the VU clock, frame 39.89 ms (K205) |

V1 is the only single approach with a factor near 2, but it does not fit in the device (K202). V2 is rejected (K203).

### 11.5 GS (factor 1.7 to 2.1)

| Id | Approach | Expected effect (Estimate) | Effort | Risk | First step |
|---|---|---|---|---|---|
| G-M | Measurement: clocks of frame 10500 for each primitive class and size (triangles, pixels for each triangle, setup clocks, tiles, drains between primitives). Tool: the probes of the full frame sim and `gs_dump_stats` | — | Small | None | This is the first step of the GS line |
| G-P | Two raster units for two parts of the screen (for example the tile columns with an even and an odd number). Each unit has its own `gs_tri_cov`, `gs_ttile` with lanes and `gs_tile`. The order inside each part stays. A primitive that reads the frame (overlap rule) drains both units | −40 % of the triangle and sprite clocks | Very large | High: area (about +30 k LUTs), the memory bandwidth of `gs_pcache` | G-M must show that the raster and not the setup or the memory sets the rate |
| G-S | Steps B to E of S9 (section 7.4) for all primitives: two setup units, the context with each primitive, no drain between primitives with a different context | −15 % to −25 % | Large | Medium | G-M gives the drain clocks between the primitives |
| G-C | GS clock 200 MHz to 250 MHz: pipeline stages in the issue path of `gs_core` (worst path `res_rd` to `res_count`, 21 levels) | −20 % | Large | High: the timing has no margin now (WNS −0.263 ns) | Timing report of VU17: the 100 worst paths, sorted by unit |
| G-B | Tile buffer on the chip for the frame and the Z of a screen part (binning of the primitives of a render pass). The GS reads and writes the DDR only at the end of the pass | −30 % (memory waits) | Very large | Very high: the game reads the frame as a texture in the middle of a frame (section 7.3) | Count the render passes of a frame and the primitives between two reads of the frame |

### 11.6 Combinations

| Combination | Emulation thread | VU1 | GS | Frame (Estimate) |
|---|---|---|---|---|
| Now | 38.88 ms (K198) | 40 ms | 34 to 42 ms | 42.24 ms |
| H1 + H3 (if a wait loop is found) + V2 + G-S | 30 to 34 ms | 32 ms | 30 to 34 ms | about 33 ms |
| H1 + H2 + H5 + V1 + V2 + G-P + G-S | 20 to 24 ms | 20 ms | 18 to 22 ms | about 22 to 25 ms |
| Same and H7 (faster CPU board) | 12 ms | 20 ms | 18 to 22 ms | about 20 to 22 ms |

The table shows: 50 frames each second need V1 and G-P (or G-B) in the FPGA, and H2 or H7 for the CPU.

### 11.7 Order of the work (done, see 11.8 and section 13)

1. Measurements (no change of the design, about 1 day each):
   - M1 = H3 study (wait loops in the hottest EE units).
   - M2 = H2 measurement (dynamic loads and stores of the CPU state).
   - M3 = V1 analysis (dependence between the recorded VU1 programs).
   - M4 = G-M (clocks of the GS by class and size).
2. Decision of the user with the results of M1 to M4: one FPGA line (V1 or G-P first) and one CPU line (H2 or H7).
3. H1 as a change of the base system in parallel (small, independent).

### 11.8 Results of M1 to M4 (2026-11-15, K198, K199)

| Step | Result | Status |
|---|---|---|
| M1 (H3) | One wait loop (vsync delay loop, 4.1 % of the thread). Fixed in the fork (K198): emulation thread −1.08 ms, frame unchanged. The fight runs on one EE thread | PASS |
| M2 (H2) | 18.4 % of the samples in the hottest units are loads and stores of the CPU state. H2 gives about 5 to 8 ms of CPU time (Estimate) | PASS (lower limit) |
| M3 (V1) | 2 cores: factor 1.64 (K201), only with a private data memory for each core and the order of the dependent words. Common memory: 1.03 | PASS (model) |
| M4 (G-M) | Tile triangles 69 % of the frame. Large triangles (more than 256 pixels) 40 %, at 0.8 to 1.0 pixels each clock, lane wait 32 %. Small triangles (16 pixels or less, 66 % of all) 16 %, limited by the setup of 32 clocks | PASS (Sim) |

Parallel work (question of the user, 2026-11-15):

| Candidate | Possible | Gain (Estimate) | Condition |
|---|---|---|---|
| Two EE streams (game threads on two A53 cores) | No | — | The fight has one EE thread (K199). A split of one thread needs a speculative run with a rollback of the memory |
| IOP and SPU2 on their own core (H4) | Yes, with rollback | −4 to −5 ms of CPU time | Lockstep of SIF and events. No frame gain while the FPGA sets the frame |
| VU1 with 2 cores (V1) | Yes | VU1 time ×0.64 | Private data memory for each core, a table of the dependent addresses for each of the 542 programs, XGKICK in the program order. About 31 k LUTs and block RAM for each core |
| GS with 2 raster units (G-P) | Yes | Large triangles up to −40 % if the memory permits | The lane wait of 32 % shows a memory limit. Measure the bandwidth of `gs_pcache` first |
| Faster setup of `gs_tri_dda` (16 instead of 32 clocks) | Yes | About −0.5 M GS clocks (−6 %) | Small triangles only |

Consequence: the FPGA sets the frame now (K198). Thus the next line of work is in the FPGA: V1 for the late phase and the GS setup and G-P for the early phase.

The user decided on 2026-11-15: V1 and the GS setup first, then G-P.

## 12. V1: two VU1 cores with speculation (design, 2026-11-15)

### 12.1 Model results (K201)

Schedule model `vusched.cpp`, 10000 consecutive VU1 calls of the fight from frame 10500. The rule of M3 was too strict: a qword that the next program writes before it reads it is not a dependence. With the correct rule:

| Design | Factor of the VU1 time | Area |
|---|---:|---|
| 2 cores, start after the last write of each dependence (an oracle), packets in program order | 1.64 | +28.4 k LUTs, +4 block RAM (OOC of `vu1_core`) |
| 2 cores, the same, packets of the second core in a buffer | 1.95 | Same and a packet buffer |
| 2 cores, speculation and rollback (`two.py`), packet buffer | 1.65 | Same and the control |
| 2 cores, speculation, a predictor of 8 qwords (`two2.py`), packet buffer | 1.73 | Same |
| 1 core with 2 hardware threads (`mt.py`) | 1.41 | About +12 k LUTs (see below) |
| 1 core with 3 hardware threads | 1.47 | More |

OOC of `vu1_core` (EXACT false, LEAN, HOVL, 150 MHz): 28445 LUTs, 4 block RAM, 14 DSP, WNS +0.133 ns.
The parts: `vu_fmac` 8.0 k, `vu_efu` 6.0 k, `vu_upper` without FMAC 6.4 k, `vu_flags` 5.2 k, `vu_lower` 2.0 k.
Two threads can share only FMAC and EFU. Thus the threads cost about +12 k LUTs and many changes in all units.

Decision: V1 is two `vu1_core` units without changes (V1-2C) and a new control around them. The units stay as they are, which is less risk.
The device has 72 % LUTs in use. With V1-2C, the estimate is 85 %.

The model times are in pairs. A pair takes 1.478 clocks (trace of `vu1_core_tb`), and the copy takes 1 clock for each qword (0.68 pairs).
With the copy at 0.5 pairs for each qword, the factor is 1.77. Without the copy time, 1.80.

### 12.2 Dependences between consecutive programs

- Data memory: the next program reads few qwords that the program before wrote: the buffer headers 315 and 656 (step 4), and 246 and 587. The program before writes 315 and 656 early (about 5 % of its run), and 246 and 587 at its end. The next program reads 246 and 587 late.
- In 90 % of these dependences, the program before writes the qword one time.
- The pointer qwords 928 and 929 are not a dependence: each program writes them before it reads them.
- Registers: 48 of 10000 programs (2.8 % of the time) read registers that the program before wrote.
- A program writes 155 qwords on average, 517 at most.
- The release PC of a program is not constant. The last write of the same program is at PC 0108, 1340 or 08E0 (`release.py`). Thus a table of release PCs is not safe.

### 12.3 Rules of V1-2C

1. Core X runs program k (older), core Y runs program k + 1 (younger). The control gives the programs to the cores in turn.
2. Each core has its own data memory (as now in `vu_lower`). A host write (VIF1 UNPACK) goes to the two memories.
3. A store of the older core also goes to the memory of the younger core (through its host write buffer). It does not go to a qword that the younger core already wrote in its program (write bitmap, 1024 bits).
4. A store of the younger core goes only to its own memory and into a store queue (address and data, block RAM, 512 entries). When the older program ends, the older core takes the store queue into its memory (1 qword in each clock). Then it can start the next program. From then on, the roles change, and rule 3 sends the new stores directly.
5. Start of the younger program: at once, without a table.
6. Rollback: the younger core has a read bitmap (1024 qwords). A bit is set when the core reads a qword that it did not write in this program. A store of the older core to a marked qword stops the younger program. The control restores the qwords that the younger core wrote (from the memory of the older core) and starts the program again.
7. Predictor: a table of 8 qwords that caused a rollback. A read of the younger core from a qword in the table waits for the older core. The older core must write that qword one time in its program, or end.
8. Registers (as implemented in `vu1_dual`, K202): the cores report the lanes that each pair reads and writes.
   - `stale`: lanes for which a core does not have the newest value. `vol`: lanes that an older program wrote after the younger program read them (learned).
   - A read of the younger program from a lane of `stale` or `vol` that it did not write gives a poison bit. The core follows the poison through VF, ACC, VI, Q, P, R and the flags.
   - A conflict comes only at a sink: an address, a store, a branch, a status read or a word that the core does not follow. A conflict also comes when the older program writes a lane that the younger program read without a poison.
8a. Sign read: a product of an old lane with a zero (without a poison) uses only the sign of the lane. The result gets no poison. Before the commit, the control compares the signs with the final registers of the older core. In the fight, all programs read VF5 lanes this way (`MUL vf5, vf5, vf9` with VF9 = 0).
8b. Flags (MAC, status, clip): each core keeps its own flags. A read by the younger program of a flag part that is not from its own words is a conflict. At the commit, the control gives the flags of the older core to the younger core (`i_fold_we` of `vu1_core`). The random chains of `vu1_vectors` need this rule: the perturbation test of the fight did not find it.
8c. Commit: the older program ended, its store queue is empty and the younger program has no poison (wait up to `PZ_WAIT` clocks, else rollback). The control copies the `stale` lanes into the younger core.
8d. Restore at a rollback: the control writes the qwords and registers that the younger core wrote with the values of the older core. It also writes the flags of the older core. Then the program starts again, alone.
8e. Memory lanes: the lane table (`PRED` qwords that gave a conflict) keeps the read and write sets for each lane of these qwords. A load from a lane that gave a conflict waits for the store of the older program to that lane (rule 7 for each lane).
9. XGKICK: the packets go out in program order. The packets of the younger core go into a packet buffer (block RAM) at the time of the XGKICK. They go to the GIF after the last packet of the older program. A full packet buffer stops the younger core. A rollback discards its packets.
10. Counters: rollbacks, predictor stalls, copy clocks, register restarts. The board run must show 8 of 8 equal pictures.

### 12.4 Steps

| Step | Content | Proof |
|---|---|---|
| V1.1 | Model: release PC, MT, 2 cores with speculation and predictor | Done: `release.py`, `mtspec.py`, `two.py`, `two2.py` (K201) |
| V1.2 | HDL `vu1_core`: ports for the store events (address, data), the read events of the data memory, the register write and read events, a stall input | Done: `vu1_core_tb` PASS, the same clocks (7710) |
| V1.3 | HDL `vu1_dual`: two cores, store queue, bitmaps, predictor, rollback, register copy, packet buffer, counters | Done (simulation, K202): fight record of 400 programs PASS, 444595 clocks against 688283 (factor 1.55). Random chains (`make sim`) PASS |
| V1.4 | `vu1_port`: `vu1_dual` instead of `vu1_core`, the start rule | Done (simulation, K202): `vu1_port_tb` PASS, `gs_top_core_tb` draw-vu1 PASS. OOC timing at 150 MHz: not closed (WNS −1.912 ns after fix 3) |
| V1.5 | Bitstream, board | BLOCKED (K202): the GS IP with `vu1_dual` has 218903 LUTs (95 %) and 294 BRAM tiles after synthesis. OOC WNS −4.344 ns at 150 MHz. Two full cores do not fit in the XCZU7EV. VU41 (77.1 % LUTs): still about 105 % with `vu1_dual` (K277) |

## 13. Remaining work (plan of 2026-11-15)

### 13.1 Limits

1. M11 (K219) measured all limits with one program and one bitstream. The emulation thread needs 38.4 ms, VU1 37.8 ms and the GS 38.1 ms for each frame. The frame is 39.36 ms (median).
2. Thus a gain on one unit alone gives less than about 1 ms. Each line (CPU, VU1, GS) must become faster.
3. The render thread waits for the FPGA ring (K217). The GS stops the ring in the early half of the fight, VU1 in the late half (K219).
4. Area of VU24: 76.5 % LUTs, 286 of 312 BRAM tiles, 96 of 96 URAM. V1 and G-P need about +45 k LUTs or +37 BRAM tiles (K202, K212).
5. Timing of VU24: WNS −0.501 ns (GS) and −0.547 ns (VU). Each new stage must not make the WNS worse.
6. 2026-11-21 (K228): the frame is 39.28 to 39.35 ms in all runs, the emulation thread 37.7 to 38.5 ms. Thus the FPGA path sets the frame. A CPU gain gives no frame gain now.

### 13.2 Candidates

| Order | Id | Work | Expected effect (Estimate) | Effort | Status |
|---:|---|---|---|---|---|
| 1 | V4 | Done: VU22 frame 39.89 ms, 8 of 8 pictures (K204, K205). The VU clock has WNS −0.623 ns (VU21: −1.597 ns). Open: the `p_sel` adder path and the GS clock (−1.024 ns) | Release timing | Small | Board PASS, timing open |
| 2 | H2 | Code generator of the fork: keep the EE registers in A64 registers across a block | Emulation thread −5 to −8 ms (M2, K199) | Large | Stopped: step 1 (global `g_cpu`, K206) and step 2 (locals between sync points, K207) are correct but slower. A load from `c` is an L1 hit, the gain of M2 is too high. Only a full allocator across branches is left, gain small (Estimate) |
| 3 | SU_FAST | Done in the simulation: the cause of the 9 words was an error of `gs_texc` (PUPD, K208), not of the setup. Full frame with COV2: 7684471 clocks (−1.80 %), memory equal. Bitstream VU23 with `GS_TT_SUFAST=1` did not route (+5530 LUTs, congestion, K209). Stopped until the GS has less area | GS clocks −1.8 % | Small | Done in VU26 with the area of A2 (K231): frame 38.67 ms, Board PASS |
| 4 | G-S | Steps B to E of S9 for all primitives: two setup units, no drain between primitives with a different context | GS clocks −15 % to −25 % | Large | G-S1 `CH_PRIM` done in VU27 (K232): GS clocks −3.0 %, frame 38.34 ms mean (−0.35 ms), Board PASS. Only about 210 transitions change the context, thus steps B to E give less than the estimate. G-S2 `XF_TILE` in VU28 (K233): Board PASS, but frame 38.23 ms median, no gain above the noise. The emulation thread is the limit now |
| 5 | A1 | Area study: `report_utilization -hierarchical` of VU24 (K212). The largest units are `vu1_core` 35.1 k, `gs_ttile` 27.9 k, `gs_tri_dda` 25.1 k (2 COV2 units 12.4 k) and `gs_pcache` 17.6 k LUTs | Room for V1 or G-P: target +45 k LUTs, +40 BRAM tiles | Medium | Report done (K212). A2a to A2c done in VU25 (section 15.5, K230): 15.1 k LUTs less, frame 39.02 ms, Board PASS |
| 6 | V5 | One `vu1_core` with 2 hardware threads (`mt.py`, K201) | VU1 time ×0.71 (model factor 1.41), about +48 k LUTs with the speculation (K230) | Very large | BLOCKED by area: A2 gives 15.1 k LUTs (K230) |
| 7 | H6 | Hot IOP blocks compiled ahead of time (fork `7956862`, K213). State equal on x86, unit test PASS | Emulation thread −0.9 ms, frame −0.35 ms (Board) | Large | Done, Board PASS |
| 8 | H5 | The FPGA copies the VIF1 DMA data (coherent AXI port) | None: the EE waits for the copy (2 DMAs of 3.5 MB for each frame, K214) | Large | Done as a copy thread (`PS2_VIF_COPY=1`, fork `9261945`, K217): emulation thread −0.6 ms, frame unchanged. The render path to the FPGA GS is now the limit (39.3 ms) |
| 9 | H1 | A53 clock 1.2 GHz to 1.333 GHz | All CPU threads −10 % | Small | BLOCKED: an OPP in the DTB does not change the APLL, the FSBL of the SD card sets it (K211). Needs a `BOOT.bin` change (user) or an APLL change at run time through the PMU firmware |
| 10 | V3 | VU clock 150 MHz to 200 MHz with more stages | VU1 time −20 % | Large | Not started. OOC fmax now about 152 MHz |
| 11 | G-C | GS clock 200 MHz to 250 MHz | GS time −20 % | Large | Not started |
| 12 | T1 | Timing closure of the release bitstream (WNS 0 or more) | None for the frame | Medium | Not started |
| 13 | H7 | Other board with a faster CPU and a larger FPGA | CPU −50 % or more, room for V1 and G-P | Large | Decision of the user (decision of the user: only the ZCU106 now) |
| 14 | H10 | Profile of the emulation thread with the inlined functions, then small CPU changes (VIF1 prefetch, SPU2 spin, MADD with one check) | Emulation thread −0.1 ms (Board, within the noise) | Small | Done 2026-11-21 (K228). No change kept: the FPGA path sets the frame (39.28 ms), the emulation thread is at 37.8 ms |

| 15 | H11 | VU0 macro operations without the stack round trip of the flag code, FTOI with four lanes (K234) | Emulation thread −0.94 ms, frame −0.25 ms (Board, 3 runs each) | Small | Done 2026-11-21, fork `232392b`, Board PASS |
| 16 | H12 | VU0 macro add and multiply with one range check of the result, shorter `cut` (K235) | Emulation thread −0.70 ms, frame no change (Board, 3 runs each on VU27 and VU28) | Small | Done 2026-11-21, fork `1539a1b`, Board PASS |
| 17 | H13 | SPU2 worker: a job queue, thus a tick does not wait for the render of the tick before it (K236) | Emulation thread no change (Board, 3 runs each). The first ENVX read of the sound driver waits for the queue | Small | Rejected 2026-11-21. Not in the fork |
| 18 | H14 | A hot function and a slow function for each unit (`eerecomp --hot-split`), no watch test, clang option for the address users (K237) | Emulation thread −2.73 ms, frame no change on VU27 (Board, 3 runs each) | Medium | Done 2026-11-22, fork `b57c8e1`, Board PASS |
| 19 | H15 | Guest RAM at the host address 0 (`RECOMP_RAM_HOST=0`), guard tests in macros (K238) | Emulation thread −0.65 ms (Board, 3 runs each on VU29) | Small | Done 2026-11-22, fork `2016604`, Board PASS |
| 20 | G1 | Tile chain without three serial waits (`GS_CH_FAST=7`, K239) | GS clocks −10.5 % (Simulation, frame 10500) | Small | Done in VU29 (K241): frame −1.83 ms with V-1, Board PASS |
| 21 | V-1 | VU1 lower-read bypass (`LBYP`, K240) | VU clocks −3.2 % (Simulation, 699 programs) | Small | Done in VU29 (K241), Board PASS |
| 22 | H16 | A small window for the GS rings, so that the data stays in the L2 cache (K242) | None (Board): the consumers are megabytes behind | Small | Rejected 2026-11-21. Not in the fork |
| 23 | V-2 | `vu_fmac` LEAN with a latency of 4 clocks (`LAT4`, K243) | VU clocks −5.6 % (Simulation, 699 programs) | Small | Done in VU30 (K246), Board PASS |
| 24 | V-3 | Divide unit with 6 quotient bits in each clock, DIV writes Q in the last step (`QFAST`, K244) | VU clocks −10.9 % with V-2 (Simulation) | Small | Done in VU30 (K246): frame −2.31 ms with V-2, Board PASS |

Rejected or blocked: V1 two full cores (K202, area) and G-P two raster units (K202, area). Also V2 reschedule (K203, 1.4 %) and H3 wait loops (K198, done, no frame gain). The new profile of K234 shows no wait loop of the game, only waits of the runtime (copy thread, SPU2 worker).

Other open items: GS sprite box with 34 words of difference (K196), PLAN O23 (frame in PSMZ32 or PSMZ24).
Also open: `PS2_GS_FPGA_ASYNC=1` and `PS2_SPU2_THREAD=1` as the default of the fork.

### 13.3 State after H10 (2026-11-21)

The candidates without new area are done or give less than the noise:

| Unit | Limit now | Why the open candidates do not help |
|---|---|---|
| GS (early half of the fight) | About 1 pixel each clock in the tile path, setup of 32 clocks | A texture memory without misses gives only −0.3 % (K196), 4 lanes −1.2 % (K197). SU_FAST does not route (K209). G-S and G-P need area |
| VU1 (late half of the fight) | 1.4 VU clocks for each pair at 150 MHz | V2 1.4 % (K203). V1 does not fit (K202). V3 needs a clock that the timing does not give (WNS −0.547 ns at 150 MHz) |
| Emulation thread | 36.4 ms with H11 and H12 (K234, K235), 1.7 ms below the frame of 38.1 ms | The CPU is not the limit: the FPGA path sets the frame again. H2 gave no gain (K206, K207) |

The next steps that can give a frame gain need a decision of the user:

1. More area for the GS and VU1: H7 (a board with a larger device). Or a study that removes or shares units (A1, K212), with the risk of the route (K209).
2. H1 (A53 at 1333 MHz) needs a new `BOOT.bin` on the SD card (K211). It helps only after GS and VU1 are faster.
3. Accept the frame of about 38.1 ms (VU27, `vu/ps2run-ct`, K235). M12 gives real time with `PS2_EE_SCALE=auto` (K222, K223).

### 13.4 Combinations (Estimate)

| Combination | Emulation thread | VU1 | GS | Frame |
|---|---|---|---|---|
| VU19 | 39.1 ms | 38 to 41 ms | 34 to 42 ms | 42.0 ms |
| VU22, V4 | 39.0 ms | 35 to 38 ms | 34 to 42 ms | 39.9 ms (Board) |
| Now (VU24, H6, copy thread) | 38 ms | 35 to 38 ms | 34 to 42 ms | 39.3 ms (Board) |
| V4 + SU_FAST | 39.0 ms | 35 to 38 ms | 33 to 41 ms | about 39 ms |
| V4 + SU_FAST + G-S + H2 | 31 to 34 ms | 35 to 38 ms | 28 to 34 ms | about 35 to 38 ms |
| Same, A1 + V5 or V1 | 31 to 34 ms | 25 to 28 ms | 28 to 34 ms | about 32 to 34 ms |
| Same, H7 | 16 to 20 ms | 25 to 28 ms | 28 to 34 ms | about 28 to 34 ms |

The table shows: 50 frames each second on the ZCU106 need all FPGA lines and the CPU line together. The target is now 60 pictures each second (16.67 ms, K218), thus the gap is larger. With the present area, 30 to 35 ms is a realistic target.

### 13.5 State after VU29 (2026-11-22, K237 to K241)

| Unit | State | Evidence |
|---|---|---|
| Frame | 36.27 ms (VU29, `vu/ps2run-p8`). VU27 with `vu/ps2run-ct`: 38.1 ms | Board, 3 runs |
| Emulation thread | 33.1 to 33.8 ms. 3.1 ms below the frame | Board, 3 runs |
| FPGA path | Still the limit of the frame | Board |

Open candidates of study A3 (section 16), in the order of the expected gain for the frame:

| Id | Work | Area (Estimate) | Expected effect | Evidence | Risk |
|---|---|---|---|---|---|
| G2 | Early Z reject of a record in `gs_ttile` before the texture lanes | +1.0 to 1.5 k LUTs, 4 DSP | Done as `TT_ZPRE` (K263): menu frame −13.7 %, fight frame −4.7 % GS clocks (simulation) | Board VU37: menu 28.80 ms to 24.47 ms, fight without change (CPU-bound) | Medium |
| V-2 | `vu_fmac` LEAN with latency 4 (merge stage A1 into M2) | 0 LUTs, −600 FF | Done in VU30 (K243, K246) | Board | None |
| V-3 | DIV with 7 clocks, not 9 | +100 to 150 LUTs | Done in VU30 with 6 clocks (K244, K246) | Board | None |
| G3 | Setup of `gs_tri_dda` in two stages (a start each 10 to 12 clocks) | +0.5 to 1 k LUTs | GS clocks −300 k to −480 k after G1 | Model | High (K159) |
| H17 | One guard for a group of accesses with the same base register | None | 30 % fewer guards (count on the unit text) | Count | Small |

### 13.6 State after VU31 (2026-11-22, K243 to K250)

| Unit | State | Evidence |
|---|---|---|
| Frame | 32.98 ms (VU31, `vu/ps2run-p18`). With `vu/ps2run-p17`: 33.08 ms. VU30 with `vu/ps2run-p8`: 33.96 ms. VU29: 36.27 ms | Board, 3 runs |
| Emulation thread | 31.9 ms (guard groups, K250). With `PS2_NE` only: 32.3 ms (K247). 1.1 ms below the frame | Board, 3 runs |
| VU1 | Active in 98 % of the time. 0.829 pairs for each VU clock of 160 MHz (K248) | Board counters |
| Limit | VU1, and the emulation thread 1.1 ms behind. A gain needs the two | Board |
| Timing of VU31 | Not met: WNS −0.902 ns (VU clock), −0.656 ns (GS clock). VU30 is the bitstream with the smaller violation | Route |

A gain on the emulation thread alone gives nothing. A gain on VU1 alone gives 1.1 ms at most.

CPU ideas that the board rejected (K245). Do not try them again without a new fact:

| Idea | Result |
|---|---|
| Program fully in the cache | Not possible: 7.3 MiB of lines for each frame against 1 MiB L2 |
| Code prefetch in the hot units | +2.6 to +3.8 ms |
| Smaller code (`-Oz`, `-Os`, machine outliner) | +0.5 to +9 ms |
| Data prefetch in the VIF1 dry decoder and in the DMA chain, with a look-ahead to the next tag | No change |
| MADD and MSUB families of the VU0 macro operations inline | No change |
| Longer time slices of the EE (60000 and 200000 EE cycles, K247) | No change, other EE cycles |
| Restart of a region of a hot function (K247) | Count: 0.6 % of the instructions |
| Less L2 traffic of the other threads | Bound: about 0.13 ms for each 1 M lines each second |

Open candidates:

| Id | Side | Work | Expected effect | Evidence | Risk |
|---|---|---|---|---|---|
| V-7 | VU1 | VU clock of 160 MHz (bitstream VU31) | Done (K248): +4.7 % pairs each second, frame −0.44 ms. The timing is not met | Board | Timing |
| V-4 | VU1 | Flag words (FMAND, FCGET, FMEQ) without the wait | Done (K249, `FLFAST`, VU32): −2.2 % of the VU clocks, frame −0.05 ms (K254) | Board | Medium |
| V-5, V-6 | VU1 | ILW block of one clock, EFU busy | Done (K251 to K253, VU33): −4.1 % of the VU clocks, frame −0.02 ms (K257) | Board | Medium |
| H18 | CPU | Faster SPU2 render (the emulation thread waits for the worker in 2.5 % of its time, K236) | Done (K255, fork `506af17`): emulation thread −0.37 ms, frame −0.11 ms | Board | Small |
| H19 | CPU | Hot IOP code that the interpreter runs (`iop::execute` 2.7 %) as compiled blocks | 0.5 ms | Profile | Small |
| H17 | CPU | One guard for a group of accesses with the same base register (`eerecomp --guard-groups`) | Done (K250): emulation thread −0.35 ms (1.1 %), frame −0.09 ms. Open: groups that continue after a conditional branch (42.3 % in place of 38.3 % of the guards) | Board | Small |
| H20 | CPU | IOP on its own thread, one time slice behind the EE | 8 to 13 % of the thread time | Profile | High: the time of the IOP answers changes |
| G2, G3 | GS | Early Z reject (done, K263), setup in two stages | The menu is GS-bound (K264) | Simulation, model | Medium, high |

### 13.7 State after VU33 (2026-11-22, K251 to K257)

| Unit | State | Evidence |
|---|---|---|
| Frame | 32.79 ms (VU33, `vu/ps2run-p19`). VU32 with the same program: 32.81 ms | Board, 3 runs |
| Emulation thread | 31.4 ms (SPU2 render H18, K255). 1.4 ms below the frame | Board, 3 runs |
| VU1 | 0.926 pairs for each VU clock without the wait at XGKICK (K257). VU1 waits for the GS in 9.0 % of the time | Board counters |
| GS | Busy in 97.3 % of the clocks | Board counters |
| Limit | The GS. VU1 and the emulation thread are near | Board |
| Timing of VU33 | Not met: WNS −0.534 ns (GS clock), −0.464 ns (VU clock) | Route |

A faster VU1 alone gives nothing now. The next gain must come from the GS, then from the emulation thread.

Candidates after VU33:

| Id | Side | Work | Expected effect | Evidence | State |
|---|---|---|---|---|---|
| G-C1 | GS | Copy mode of `gs_tile` for a SPRITE with one texel for each pixel (`TCOPY`, K256) | −14.0 % of the drawing clocks of the fight frame (Simulation). Board: frame 32.73 ms to 31.09 ms (K260) | Board | Done, bitstream VU34 |
| G-B1 | GS | The bilinear blur that reads its own buffer (overlap rule, 2.03 clocks for each pixel, 4.3 % of the GS clocks) | Up to −3 % of the GS clocks | Simulation (count) | Not started |
| H20 | CPU | IOP on its own thread (`PS2_IOP_THREAD=1`, fork branch `h20-iop-thread`) | Emulation thread −1.95 ms with the SPU2 render on the IOP thread, frame −0.38 ms (VU33, K258) | Board, 2 runs | In fork main (`8ff2af0`), off by default. The game result changes (later IOP answers). Rejected for use 2026-11-22 (decision of the user): no new reference |
| H21 | CPU | `eerecomp --local-budget`: the budget of a hot function in a local variable | Emulation thread −0.16 ms, frame −0.05 ms (K259). The change moves the PGO inlining of VU0 and FPU operations | Board, 3 runs | Done, fork `c43fa29`, program `vu/ps2run-p21` |
| H21-2 | CPU | Dead stores of guest registers on the hot path (52 % of the GPR stores) | Rejected (K261): clang already moves the stores into the cold exit paths | Static count | Rejected |
| H22 | CPU | The hot VU0 and FPU operations always inline (`eerecomp --hot-inline`) | Emulation thread −0.31 ms, frame −0.31 ms (K261) | Board, 3 runs | Done, fork `71a7e17`, program `vu/ps2run-p22` |
| H23 | CPU | Queue of 4 ticks for the SPU2 worker. Bit filter in front of the IOP block table | No gain (K261) | Board, 3 runs | Rejected |
| H21-3 | CPU | Group guard in 64 bits, then the members use the base register with an offset (`eerecomp --group-base`) | Emulation thread −0.17 ms, frame −0.16 ms (K262) | Board, 3 runs | Done, fork `1911a3c`, program `vu/ps2run-p28` |
| G-SP | GS | Span scan of `gs_tri_cov` in the tile mode (`TT_SPAN`): only the columns of the triangle in each tile line | Menu frame −15.3 % of the GS clocks (Simulation). Board: menu 23.76 ms to 20.30 ms, fight without change (CPU-bound, K266) | Board, 3 runs | Done, bitstream VU41 |
| H24 | CPU | The VIF1 dry run takes the data of a split command from the new DMA block (no copy into `pending`) | Emulation thread −0.28 ms, frame −0.28 ms (K268) | Board, 3 runs | Done, fork `70b2c94`, program `vu/ps2run-p41c` |
| H25 | CPU | Machine function splitting (`-fsplit-machine-functions`) for a denser hot code | Frame +0.15 to +0.21 ms, 10.6 % of the EE code samples in the `.cold` parts (K269) | Board, 3 runs | Rejected |
| H26 | CPU | Higher read priority of the CPU in the DDR controller (CCI QoS override) | DDR load 142.5 ns idle, 167 to 170 ns in the fight (K267) | Board | CCI BLOCKED (secure only). DDRC map of QoS 0 to HPR on the ports 1 and 2: open, risk of a stop of the board (K269) |
| H27 | CPU | The emulation thread copies the jobs of the VIF1 copy that the copy thread has not taken | No gain (K270) | Board, 3 runs | Rejected |
| H28 | CPU | Prefetch of the VIF1 command words from a table of the last dry run of each block | Frame +0.6 ms (K270) | Board, 3 runs | Rejected |
| H29 | CPU | `transfer_words` reads the thread role once for each call | Frame −0.30 ms (K270) | Board, 3 runs | Done, fork `62793da`, program `vu/ps2run-p45r` |
| H30 | CPU | The DMA gives the tag words and the data after the tag to VIF1 in one call | Frame −0.08 ms (K271) | Board, 3 runs | Done, fork `c3237de`, program `vu/ps2run-p46m` |
| H31 | CPU | Direct-mapped copy of 256 entries in front of the hash table of the IOP blocks | No gain (K271) | Board, 3 runs | Rejected |
| H32 | CPU | Ring positions with a mask, own cache line for `sleeping` of the copy thread | No gain (K272) | Board, 3 runs | Rejected |
| H33 | CPU | Memo of the VIF1 dry run for the REF blocks (`PS2_VIF_MEMO`) | Oracle without a check of the data: frame +0.65 ms (K272) | Board, 3 runs | Rejected |
| H34 | CPU | IR level profile for PGO (`RECOMP_PGO_IR=1`, profile `gow2-fight-ir1`) | Frame −0.83 ms, emulation thread −1.1 ms (K273) | Board, 3 runs | Done, program `vu/ps2run-p55r` |
| H35 | CPU | Machine function splitting with the IR level profile (1.16 % of the unit samples in the `.cold` parts). Also: iterative BFI with the front end profile (14.0 %) | No gain (K273) | Board, 3 runs | Rejected |
| H36 | CPU | Denser layout of the hot code: machine function splitting with the IR level profile and a lower cutoff (2.1 to 3.3 MiB of hot unit code) | No gain. The stall of the instruction cache misses (0xE1, 18 % of the clocks) does not decrease (K274) | Board, 2 runs | Rejected |
| H37 | CPU | One check of the high results for each segment of VU0 macro operations (`eerecomp --defer-high`), new IR level profile `gow2-fight-ir58` | Frame −0.37 ms, emulation thread −1.04 ms. A second limit at about 28.7 ms (fence wait +0.97 ms, K275) | Board, 3 runs | Done, fork `4419782`, program `vu/ps2run-p58d` |
| H38 | Analysis | Limit at 28.7 ms after H37: counters for each 5 s, vsync times, queue waits | Frames 9500 to 10300: emulation thread (27.87 ms). Frames 10300 to 11200: VU1 in the FPGA at 100 % (29.85 ms). One pair for each VU clock gives at least 25.4 ms (K276) | Board | Done |
| H39 | CPU | The producer copies open jobs of the `PS2_VIF_COPY` copier in `Ring::wait_copies` | Frame 28.74 ms against 28.73 ms (K278) | Board, 3 runs | Rejected |
| H40 | CPU | Two-lane forms of the deferred VU0 operations for a dest in one half | Emulation thread 27.79 to 27.65 ms, frame 28.74 to 28.70 ms (K278) | Board, 3 runs | Done, fork `4827018`, program `vu/ps2run-p60h` |
| H41 | CPU | `cut` with a table of shift counts (UQSUB, TBL), 10 instead of 14 vector instructions | Emulation thread 27.66 to 27.40 ms, frame 28.71 to 28.62 ms (K278) | Board, 3 runs | Done, fork `b4bbb82`, program `vu/ps2run-p61t` |
| H42 | FPGA | GIF ring reader FIFO of 128 quadwords (`GS_GIF_FIFO=128`, 8 open bursts), bitstream VU42 | VU1_STARVE 2.4 % to 0.1 %, frame 28.62 to 28.46 ms, menu 20.30 ms without change (K279) | Simulation, route, board, 3 runs | Done, bitstream VU42 |
| H43 | Analysis | Time without a VU1 program in the VU1-bound part: HDL rules of the counters, x86 GS dump with `tools/vu1gaps` | 2.1 % of the time (VU42). About 69k of about 95k VU clocks for each frame are commands that wait for the end of a program, 45.5k of them PASS packets of PATH2 (K280) | HDL, x86 dump, board counters | Done |
| H44 | FPGA | Flag words of VU1: early MAC of ADD and SUB, lookup of the flags for the next pair, two flag events in one clock (`GS_VU_FAST` bit 64, `FLNEXT`), bitstream VU43 | Wait of the flag words 27284 to 10358 clocks (Simulation, −1.47 % of the clocks). Pairs for each VU clock 0.92 to 0.935, frame 28.46 to 28.17 ms (K281) | Simulation, OOC route, route, board, 3 runs | Done, bitstream VU43 |
| H45 | Analysis | Work on the two Cortex-R5F cores (RPU, 500 MHz, no NEON, not coherent) | EE side: no gain, the limit is one serial thread (K282). IOP and SPU2 side: no gain, the R5F needs 11.9 ms to 14.2 ms for the IOP instructions of a mean fight frame (A53 2.0 ms) and 39 % to 52 % of a core for the SPU2 (K285) | Board (replay) | Rejected, section 17 |
| H46 | Analysis | Fewer VU1 pairs by a rewrite of the VU1 programs (NOP pairs, new pairing of the upper and lower words), the condition for 20 ms | NOP pairs 1.7 %, removable 0.4 %. New pairing inside the blocks at most −1.7 %, without any rule −13.7 %. VU1 stays above 20 ms with one core (K288) | x86-64 record, script | Rejected |
| A4 | Area | Area study for a second VU1 core (section 18) | About 47 k LUTs can become free, V1 needs about 69 k, V5 about 48 k, a GS for 20 ms about +30 k more. 50 pictures each second BLOCKED by area (K289) | Placed checkpoint VU43 | BLOCKED |
| H47 | FPGA | Pass buffer of `vu1_port` (`GS_VU_PB_LOG2=12`, 4095 quadwords): a PASS packet starts while a VU1 program runs, bitstream VU44 | Frame 28.17 to 28.11 ms, VU1_RUN in part B 97.0 % to 97.2 %, 14.5 more BRAM tiles (K292) | Simulation, route, board, 3 runs | Done, bitstream VU44 |
| G-SB | GS | Textured sprites of the post processing of the menu (bloom): 0.89 M of 3.90 M clocks at 0.35 pixels for each clock (probe P, K266) | Line latency 1 in place of 4: −7.7 % of a window. 128 sets: −2.1 % | Simulation | Open |

## 14. Study: Mali-400 GPU of the ZCU106 (not started, 2026-11-15)

Question of the user: can the Mali-400 GPU of the ZynqMP do the work of the GS, of VU1 or of other parts? This section gives an Estimate only.
Nobody measured the Mali-400 on the board. All numbers in this section are Estimates or come from the data sheets.

### 14.1 The hardware

| Item | Value |
|---|---|
| GPU | Mali-400 MP2: one GP (vertex processor), two PP (fragment processors). Clock to 667 MHz (data sheet) |
| Peak fill rate | About 2 pixels each clock, about 1.3 Gpixel/s (Estimate, without blend and texture misses) |
| Vertex rate | Some 10 M vertices each second (Estimate) |
| API | OpenGL ES 2.0 only, through Mesa `lima` (K10, K11). No compute shader, no OpenCL, no transform feedback, no integer arithmetic in the shaders |
| Precision | GP: fp32. PP: fp16 (`mediump`) only |
| Memory | Shares the PS DDR with the A53 cores and with the GS of the FPGA |
| Output | Lima renders into a buffer in DDR. The HDMI chain needs a buffer export (K11, not tested) |

### 14.2 Load of the fight (from sections 5 and 13)

The fight of GoW2 has about 69000 triangles of 46 pixels in each frame (section 7.3). This is about 3.2 Mpixel and 0.2 M vertices.
The raw rates of the Mali-400 are sufficient for this load (Estimate: below 10 ms). The rates are not the problem. The problems are the rules of the PS2 and the CPU time.

### 14.3 Assessment of each part

| Part | What the Mali-400 can do | Problems | Chance (Estimate) |
|---|---|---|---|
| GS (raster) | Draws textured triangles with Gouraud shading, alpha blend, depth test | The GS local memory uses swizzled formats (PSMCT16, PSMCT24, PSMT8 with CLUT, PSMZ). The game reads the frame as a texture in the middle of a frame. The blend formula (A−B)×C+D, the destination alpha test, FBA, the fixed-point raster rules and the texture LOD of the GS have no direct match. The PP has fp16 only, thus colors and texture coordinates are not exact. Each local memory transfer and each readback needs a conversion on the A53 | Bit-exact: very low. Approximate output (HLE renderer): medium, with a large effort. The present proof (8 of 8 pictures equal to the reference) is then not possible |
| VU1 | The GP can transform vertices with a fixed vertex shader (matrix, perspective divide, clip) | VU1 runs more than 500 microcode programs with branches, integer registers, VU memory and XGKICK. A GLES 2.0 vertex shader has no branches on data, no memory writes and no output to a buffer. Each program needs a manual rewrite for each game. The FMAC rounding of the PS2 is not IEEE, thus the results are different | Very low |
| VU0 macro, EE code, IOP, SPU2 | Nothing | Serial code with many branches. A GPU has no gain for this type of code | None |
| Display scaler and post process | A full-screen pass (scale, filter, color conversion) | The FPGA does the scale now (K55). A pass on the Mali adds a DDR copy and a CPU wait | Possible, but no frame gain |

### 14.4 The CPU limit

The emulation thread needs 39.12 ms of CPU time for each frame (13.1). The FPGA GS and the FPGA VU1 take work away from the A53 cores now.
An offload to the Mali-400 moves work back to the A53 cores: GLES calls, texture conversion, state translation and synchronisation with the driver.
Estimate: 5 to 15 ms of more CPU time for each frame. Thus a Mali path makes the frame slower than the present FPGA path, also when the Mali is fast.

### 14.5 Result and next step

1. Do not start this work now. The chance for a frame gain is very low.
2. A Mali path is only an option for a board without an FPGA GS, as an approximate renderer.
3. A first study step for later: run a GLES 2.0 benchmark with `lima` on the board. Measure the fill rate, the triangle rate and the CPU time for each draw call.
4. A second study step: play back a GS dump subset (one draw list of the fight) through GLES 2.0. Compare the picture and the CPU time with the FPGA GS.

## 15. Area study A2: units that can go or that can be shared (2026-11-21, K229)

Question of the user: which units can go, and which units can be shared? The base is the placed checkpoint of VU24 (`report_utilization -hierarchical`, depth 12) and the board counters of the fight (K219, `sbp/m11c1.cnt`).
VU24 has 176284 LUTs (76.5 %), 286 of 312 block RAM tiles, 96 of 96 URAM and 267 DSP. VU22 routed with 176421 LUTs. VU23 did not route with 181951 LUTs (K209).

### 15.1 Use of the two paths of `gs_core` in the fight

| Path | Units | Use in the fight (board, for each frame) |
|---|---|---|
| Tile path | `gs_tri_dda`, `gs_ttile` (2 texture lanes), `gs_tile` | Tile triangles in work in 75.7 % of the GS clocks. 204551 line fills of the lanes |
| Pixel path, textured | `tex`, `g_tc_block.tcache`, `alx`, `atx` | Textured primitives with the overlap rule in 5.9 % of the clocks. 536 line fills |
| Pixel path, other | `pixel`, `sprite`, `line`, `tri` | 293572 pixels into the pixel path. SPRITE without texture 4.9 % of the clocks |
| IMAGE transfer | `xfer` | Necessary (IMAGE, CLUT, local copies) |

### 15.2 Candidates

| Id | Unit | LUTs | Other resources | What changes | Effort | Risk and condition |
|---|---|---:|---|---|---|---|
| A2a | `gs_sprite_uv` (`spr_uv`) | 5473 | 3107 FF, 4 RAMB36, 2 DSP | Remove it with `SPR_FIXED`. The kind `K_TSP` cannot occur then (K229), but synthesis does not see this | Small: a generate condition | Low. Check: the `core_random` runs and the window simulations stay equal |
| A2b | `gs_tri` (`tri`) | 4829 | 1850 FF, 10 DSP | With `TRI_FIXED`, a flat TRIANGLE without texture also uses `gs_tri_dda` (kind `K_IIP`). Then `gs_tri` can go | Small to medium | Medium: the simulation must show equal pixels for flat triangles (IIP 0, equal colors, equal Z). The speed of these triangles is not known |
| A2c | `gs_axi` (SmartConnect) | 5770 | 7594 FF | Connect each of the 4 masters of the GS directly to a port of the PS: HP0 (free since `GS_NO_RX=1`), HP2, HPC0 and HPC1 | Medium: build script only | Medium: the latency of HPC0 and HPC1 (through the CCI). Board test of the ring, the frame output and the PATH1 overflow ring |
| A2d | Second `gs_tri_cov` of COV2 | 6238 | 7970 FF, 48 DSP | `GS_TT_COV2=0` | Build value only | GS clocks +1.8 % (K200) |
| A2e | Texture unit of the pixel path (`tex`, `tcache`, `alx`, `atx`) | 8672 | 64 RAMB18 (32 tiles), 12 DSP | The textured pixel path uses texture lane 0 of `gs_ttile` | Large: two different interfaces | High: the pixel path must not run while the tile path works. Each primitive with the overlap rule drains the tile path now. Find the other cases first |
| A2f | HDMI output (`v_hdmi_tx`, `v_tc`, `v_axi4s_vid_out`, `frmbuf_rd`) | About 10000 | About 13000 FF | A small TMDS encoder with audio packets behind `gs_fbout` | Very large | Change of the design of the base system: proposal in `PLAN.md` first. The audio of M12 must stay |

Units that must stay: `vu1_core` (all parts are used, LEAN and EXACT false are already set), `vu_p1ddr` (K171), `gs_pcache`, `gs_tile`, `gs_ttile`, `gs_tri_dda`, `xfer`, `line`, `pixel`, `sprite`, `vertex`, the HDMI PHY.

### 15.3 Sums and what they permit

| Combination | LUTs less | LUTs after (Estimate) | Permits |
|---|---:|---:|---|
| A2a | 5.5 k | 170.8 k (74.1 %) | SU_FAST (+5.5 k, GS −1.8 %) at the LUT count of VU22 |
| A2a + A2b + A2c | 16.1 k | 160.2 k (69.5 %) | SU_FAST. V5 does not fit: it needs about +48 k LUTs, not +12 k (section 15.5, K230) |
| Same + A2e | 24.7 k | 151.6 k (65.8 %) | Also 32 block RAM tiles more |
| Same + A2d + A2f | About 41 k | About 135 k (58.6 %) | V1 or G-P (about +30 k LUTs each, K202) |

The LUT counts after the removal are Estimates. The placement and the route give the real values.

### 15.4 Result and order

1. A2a first: the proof is in the HDL, and the effort is small. It gives the room for SU_FAST.
2. A2c and A2b next: together with A2a they give the room for V5 in VU1.
3. A2e only after a study of the cases that start the pixel path while the tile path works.
4. A2f needs a change of the base system and a decision of the user.
5. Area alone does not give a frame gain. The frame needs GS and VU1 together (K228). VU1 can use the room of step 2 (V5). The GS needs a large change too (G-S or G-P).

### 15.5 Result of A2a to A2c (VU25) and the decision on V5 (2026-11-21, K230)

| Item | Result | Level |
|---|---|---|
| A2a, A2b (`gs_core.vhd`) | `gs_sprite_uv` and `gs_tri` are not made with `SPR_FIXED` and `TRI_FIXED`. Each TRIANGLE goes through `gs_tri_dda` | HDL, simulation |
| A2c (`GS_AXI_DIRECT=1`) | No `gs_axi`. `m_mem_axi` goes to HP2, `m_gif_axi` to HP0, `m_fb_axi` to HPC0, `m_p1_axi` to HPC1 | Build script |
| Bitstream VU25 | 161212 LUTs (69.97 %, VU24: 176284), 282 of 312 BRAM tiles. WNS −0.406 ns (GS clock), −0.186 ns (VU clock) | Route |
| Board, fight | 8 of 8 pictures equal to `q17`, EE cycles equal. Frame 39.02 to 39.03 ms in 3 runs (VU24: 39.28 to 39.29 ms) | Board |
| V5 | Not started. OOC of `vu1_dual`: one core with SPEC has 49.3 k LUTs. V5 needs about 83 k LUTs, thus about +48 k. A2 gives 15.1 k | Synthesis |

The frame gain of VU25 (−0.26 ms) comes from A2c (Estimate): each master has its own port, thus the masters do not wait for each other.
The free area goes to SU_FAST: VU26 (`GS_TT_SUFAST=1`) has 166817 LUTs and WNS −0.397 ns. Frame 38.62 to 38.77 ms, 8 of 8 pictures equal (K231).
VU27 adds G-S1 (`GS_TT_CHPRIM=1`): 166885 LUTs, WNS −0.592 ns. Frame 38.25 to 38.47 ms, 8 of 8 pictures equal (K232).
VU28 adds G-S2 (`GS_XF_TILE=1`): 168208 LUTs, WNS −0.932 ns. Frame 38.21 to 38.32 ms, 8 of 8 pictures equal. The emulation thread (37.7 to 37.9 ms) is the limit now (K233).
VU29 (VU27, `GS_CH_FAST=7` and `LBYP`): 167462 LUTs, WNS −0.580 ns. Frame 36.26 to 36.35 ms, 8 of 8 pictures equal (K241).
VU30 (VU29 with `GS_VU_FAST=3`): 166435 LUTs, WNS −0.215 ns. Frame 33.96 to 33.97 ms, 8 of 8 pictures equal (K246).
VU31 (VU30 with `GS_VU_MHZ=160`): 166347 LUTs, WNS −0.902 ns (VU clock). Frame 33.07 to 33.09 ms with `vu/ps2run-p17`, 8 of 8 pictures equal (K248).

## 16. Study A3: serial waits in the GS chain and in VU1 (2026-11-21, K239 to K241)

The study used probes in the simulation of frame 10500 (GS) and the record of 699 VU1 programs of the fight.
The user gave the limits: no larger FPGA, no higher CPU clock.

### 16.1 GS: where the clocks of the frame go (Simulation, VU27 values)

| Class | Clocks | Share |
|---|---:|---:|
| Triangles with texture, without the overlap rule | 2913973 | 42.5 % |
| Sprites with texture | 1756936 | 25.6 % |
| Triangles without texture | 734047 | 10.7 % |
| Busy without a primitive (with the upload) | 586539 | 8.5 % |
| Overlap class | 494675 | 7.2 % |
| Sprites without texture | 377136 | 5.5 % |

- In a tile chain the raster unit works in 65.7 % of the clocks. 55 % of the started triangles have 16 pixels or fewer.
- A triangle with 1 to 4 pixels needed 33.6 clocks, a triangle with 17 to 64 pixels 54.8 clocks.
- G1 (`CH_FAST`) removes three waits between the triangles of a chain (K239).
- After G1, one triangle in the setup at a time (24 clocks) is the limit of the small triangles. This is G3.

### 16.2 GS: pixels that the Z test kills (Simulation)

- 1595368 of 7191667 launched pixels (22.2 %) fail the Z test in `gs_tile`.
- 299455 of 1097585 tile launches (27.3 %) have no pixel that passes.
- 270794 of 839537 records of `gs_ttile` (32 %) have no pixel that passes.
- Each killed pixel uses a place in a texture lane, its texture line fills and a Z tile read.
- G2: a Z plane unit at the record level and an early read of the Z tile. A record whose pixels all fail does not go to the issue stage.
- Why G2 is correct: all triangles of a chain have the same TEST. With GEQUAL or GREATER the writes in flight only raise Z. A pixel that fails against an older Z word also fails against the newest. The test of `gs_tile` stays.

### 16.3 GS: ideas with a small gain

| Idea | Result |
|---|---|
| Reject of triangles with an empty box before the front end | 29 k clocks at most (Model). Not worth the LUTs |
| Early end of a queued triangle without a record | About 30 k clocks (Estimate) |
| A coarse span stage before the scan of `gs_tri_cov` | About 2 to 2.5 k LUTs (Estimate), gain not measured |
| A faster nearest lane | None: 100 % of the pixels with texture use the bilinear filter |
| A plane unit for 8 pixels without texture | About 1.5 k LUTs (Estimate), up to 4 times the rate for 10.7 % of the clocks. Not measured |
| 4 texture lanes | +26 k LUTs, does not fit |

### 16.4 VU1: stall clocks for each pair (Simulation, 1070155 pairs)

A pair needs 1.362 clocks. 0.3585 of them are stall clocks:

| Cause | Clocks for each pair |
|---|---:|
| Lower read of a VF that `vu_fmac` writes (V-1, done) | 0.0968 |
| Upper operand that is not written back (distance 5) | 0.0773 |
| Flag words (FMAND, FCGET, FMEQ), before K281 | 0.0720 |
| Q busy (DIV 9 clocks) | 0.0381 |
| EFU busy | 0.0300 |
| ILW and ILWR block of one clock | 0.0225 |
| MOVE after LQ | 0.0102 |
| Others | 0.0073 |

- The game programs are scheduled for the latency 4 of the PS2. The HDL has 5 (upper) and 6 (lower).
- V-1, V-2 and V-3 together: 1.169 clocks for each pair (Model), −13.2 % of the VU clocks. The HDL gives 1.175 clocks (Simulation, K244). The board has 0.841 pairs for each clock, this is 1.189 clocks (K246).
- A VU clock of 170 MHz is not realistic: four path families are within 0.06 ns of the worst path.
- A reject in `vu_xgkick` reaches only 0.6 % of the triangles. The box test belongs in the GS.
- K281 (`FLNEXT`, VU43) decreases the wait of the flag words by 62 % (fight record: 27284 to 10358 clocks). Of the rest, about 4.4k clocks come from MADD and MSUB chains or from two events of the upper flags in sequence. About 5.9k clocks are real data waits of 2 clocks.

### 16.5 Area candidates (Route cells of VU28, not started)

| Id | Change | Area (Estimate) | Risk |
|---|---|---|---|
| A3-1 | Bits of `gs_pcache` in distributed RAM | −6 k LUTs | Dirty bits |
| A3-2 | PATH1 FIFO with 2^11 entries | −50 RAMB36 | Needs the board counters VU1_SPILL and VU1_XSTALL |
| A3-4 | Setup multipliers as DSP cascades | −5 k LUTs, +16 DSP | Timing |


## 17. Plan: work on the two Cortex-R5F cores (RPU) (2026-11-24, not started)

Direction of the user (2026-11-24): use the two R5F cores. Changes of the device tree and of the FPGA design are permitted.
This section gives the plan, the gates and the gain ceiling. All gain values are Estimates. Nobody ran code on the RPU yet.

### 17.1 What the board has

| Item | Value | Level |
|---|---|---|
| Cores | 2 Cortex-R5F (ARMv7-R, 32 bit), 500 MHz (`CPU_R5_CTRL` of the PS configuration of the base system) | Configuration |
| Kernel | `CONFIG_XLNX_R5_REMOTEPROC=y`, `CONFIG_ZYNQMP_IPI_MBOX=y`, RPMSG (kernel of the NFS root) | Configuration |
| Device tree | Two reserved regions of 256 KiB (0x3ED00000, 0x3EF00000), IPI mailbox. No node for the R5F cluster | DTB |
| Change path | Own overlay `firmware/recomp/dts/*.dtso` with `build-gs-dtb.sh`. The base design does not change | Repository |
| TCM in split mode | 64 KiB ATCM and 64 KiB BTCM for each core (`xlnx_r5_remoteproc.c`). The RP0 firmware runs in it (K283) | Source, board |
| Caches, no NEON, no MMU | 32 KiB for instructions and 32 KiB for data. A load chain of 16 KiB needs 10 ns, of 256 KiB 138 ns (K283) | From memory, board |
| Coherence | The DDR port of the RPU is not coherent with the A53 caches. RP0 used memory without cache on both sides. A53 `DC CVAC` and `DC CIVAC` at EL0 are permitted (4 to 7 ns for each line, K283) | From memory (coherence), board (EL0 operations) |
| Handover | Round trip A53 to R5F to A53 through shared DDR without cache: 0.94 µs mean (K283) | Board |
| Access to the PL | R5F read of a GS register: 185 ns (K283) | Board |
| OCM | 256 KiB on the chip. BL31 is at 0xFFFEA000, thus 168 KiB are free (K283) | ELF of bl31 |

### 17.2 Why the IOP side fits the RPU

1. On the A53 the IOP needs about 31 to 34 ns for each IOP cycle (K190). The cause is call overhead and cold caches of short slices, not the instructions (K164, K191).
2. The SPU2 tick has the same cause: misses of the voice state and of the SPU2 RAM (K191).
3. On a dedicated R5F core, the EE code does not remove the IOP lines from the caches. The hot IOP code and the voice state can stay in the TCM.
4. The IOP is a 32-bit MIPS core. Its operations map directly to 32-bit ARMv7 operations.
5. The EE side does not fit: the EE code is serial and uses NEON. The VIF1 dry run and the GS queue read the EE state at each access (K282).

Thus the speed of the R5F against the A53 is not known for this work. Gate 2 measures it.

### 17.3 Exact protocol for a parallel IOP (H4 on the RPU)

Reference order (`runtime/src/system.cpp`): at each border, `sync_iop` runs `iop::run` up to the EE time. Then `sif::pump` gives the IOP packets to the EE, and the events run.
A slice has at most 20000 EE cycles (`kMaxSlice`). The fight has about 300 borders in each frame.

The two known variants do not fit:

| Variant | Result |
|---|---|
| Synchronous handover to a worker (K190) | No gain: the EE waits for each job |
| IOP one slice behind (K258, `PS2_IOP_THREAD=1`) | Emulation thread −1.95 ms, but other pictures. The user did not accept the mode |

New protocol (speculation on the IOP side, the EE stays the reference):

1. At the border T, the EE knows the predicted end P of its slice (`refill`: next event or T + 20000).
2. R5F core 0 runs the IOP job from T to P in parallel with the EE slice.
3. The job writes an undo log of the IOP RAM, of the SPU2 RAM and of the IOP state. Its packets for the EE go into a list.
4. Normal case: the next border is P, and the EE did not touch the IOP state. The EE waits for the end of the job and applies the list. The result is equal to the reference.
5. Miss: the border comes before P (`request_iop_sync`, spin skip, idle skip), or the EE writes the IOP state during the job. The R5F undoes the job and runs it again with the real end and the change of the EE. The EE waits.
6. A read of the IOP state by the EE during a job uses a copy of the state at T, or it causes a miss.

Correction after RP1 (K284): the normal case of step 4 does not occur. Only 24 % of the borders give the predicted IOP target, because the EE passes the predicted end by 63 EE cycles on average. The length of the last IOP chunk (`kSlice` 512) depends on the target. Thus a job has a body up to about one chunk before the border and a tail after the EE gives the border. The EE waits at each of the 289 borders of a frame for the tail and for the answer "no output".

R5F core 1 renders the SPU2 ticks (now `PS2_SPU2_THREAD=1` on an A53 core). The SPU2 accesses then go from R5F core 0 to R5F core 1, not from the emulation thread.

The undo log must cover all IOP state. This includes the HLE state of `sif.cpp` and of the IOP kernel in standard containers (`g_held_calls`, `g_outgoing`, the IOP schedule). Thus the effort is very large.

### 17.4 Gain ceiling

| Item | Value | Level |
|---|---|---|
| Emulation thread, upper limit | About −4.0 ms: IOP 3.0 ms and SPU2 1.0 ms (K267) | Board, K267 |
| Emulation thread, expected | −1.5 to −3 ms: misses, waits in the idle phases of the EE and the handovers cost time | Estimate |
| Frame | Only in the part of the fight that the emulation thread sets (frames 9500 to 10300, K276). The VU1-bound part does not change | Estimate |
| Free A53 time | About 11.5 % of a core (SPU2 worker) | Board, K267 |

The plan does not remove the VU1 limit (K276, K277). A frame of 20 ms or 16.67 ms needs a VU1 solution as well.

### 17.5 Work packages and gates

| Id | Work | Gate (PASS condition) | Level | Effort |
|---|---|---|---|---|
| RP0 | Overlay with the R5F cluster in split mode, TCM, a DDR region of 64 MiB below 2 GiB, IPI. Toolchain `arm-none-eabi`. First program: a sampler of the GS and VU1 counters each 100 µs into a ring. Load with remoteproc (sysfs). Measure the round trip A53 to R5F through shared memory, the DDR load time of the R5F, the cost of `DC CIVAC` at EL0 on the A53 and the access of the R5F to the PL | The program runs and the A53 reads its ring. All open facts of 17.1 have a value. Done 2026-11-24: PASS, coherence NOT RUN (K283) | Board | Medium |
| RP1 | Gate 1, counts on x86 for each frame: borders with another end than the prediction, EE accesses to the IOP state during a job (the join hooks of the branch `h20-iop-thread` are the list), IOP work in the idle time of the EE | Misses in less than 10 % of the borders. IOP work in the idle time less than 20 %. Done 2026-11-24: FAIL, 15.0 % of the borders. Idle time 0 % (K284) | Host | Small |
| RP2 | Gate 2, speed: record IOP jobs and SPU2 ticks on x86 (state and inputs). Replay them bare-metal on the R5F | X (IOP time of the R5F for each fight frame) at most 10 ms. Derivation (K284 model): a net gain of at least 1 ms needs 0.27 ms + 0.25 × X ≤ 3.0 ms. X = E + H, see the rule below the table. The SPU2 ticks of 16.67 ms of game time need less than 50 % of R5F core 1. Done 2026-11-24: FAIL, E = 11.9 ms to 14.2 ms, SPU2 up to 52 % (K285) | Board | Medium |
| RP3 | Gate 3, exactness: the protocol of 17.3 with a host thread in place of the R5F. Also a 32-bit build of the IOP side with a hash of the state after each job | EE cycles 55545375724, 8 of 8 pictures equal to `sbp/f_q17`, equal WAV md5. The same from the boot | Host | Very large |
| RP4 | Port of the IOP side and of the SPU2 side to the R5F (bare-metal, newlib), rings in shared memory, cache operations on the A53 | Gate 3 on the board | Board | Large |
| RP5 | Fight A/B, 3 runs in turn | Frame and emulation thread against `vu/ps2run-p61t` | Board | Small |

Order: RP0, RP1 and RP2 first. They are independent. RP3 starts only when RP1 and RP2 PASS. If a gate FAILs, stop the line and write the result as a K entry.

State 2026-11-24: RP0 PASS (K283). RP1 FAIL (K284). The user approved on 2026-11-24: the time model of K284 replaces the border limit of RP1, and RP2 is the deciding gate.

Rule of RP2 (set before the measurement):

| Part | Meaning | Source |
|---|---|---|
| E | Time of the IOP instructions (interpreter and compiled blocks) on the R5F | Board: replay of a log of the `execute` calls from x86. The replay applies the results of syscalls, HLE calls and hardware reads from the log |
| H | Time of the HLE calls, the loop of `iop::run`, the interrupts, the thread switches and the jobs without the SPU2 tick | Estimate: A53 time (`iop run` minus `sound chip` of `PS2_IOP_LOAD`, minus the A53 replay time of the same log) × (R5F replay time / A53 replay time) × 1.5 |

- PASS: E + H ≤ 10 ms.
- FAIL: E > 10 ms.
- Else: NOT DECIDED.
- The frames of the log have IOP cycles near the mean of the window (118.7 k, K284). Do not scale by the number of cycles (K164).
- Without the SPU2 replay, the SPU2 condition is NOT RUN.

State 2026-11-24 after RP2: FAIL (K285). E = 11.9 ms (Thumb-2) to 14.2 ms (ARM) for the mean frames, 16.1 ms to 19.2 ms for the heavy frames. The SPU2 needs up to 52 % of an R5F core. RP3 to RP5 do not start. The line stops. A new IOP code generator for the R5F is a new decision of the user.

State 2026-11-24 after K286: the SPU2 render alone on an R5F core is also a FAIL. With the time of an R5F core for each tick, the emulation thread needs 4.6 ms to 6.1 ms more for each frame, because it waits for the render at each SPU2 access. A protocol in which the emulation thread keeps the control state of the voices removes these waits. It is exact, but it gives only about 0.18 ms for each frame with the A53 or the R5F (K287). Not built.

### 17.6 Other uses of the RPU

| Id | Use | Effect | Condition |
|---|---|---|---|
| RP6 | The sampler of RP0 as a permanent tool: counters for each frame part without load on the A53 | Measurement only | None |
| RP7 | R5F core 1 writes the sound directly into an audio FIFO in the PL (HDMI audio). No ALSA path | Possibly no gaps of K224. No frame gain | FPGA change. The HDMI audio path of `zcu106-hdmi-gs-audio.dtso` changes |
| RP8 | A2f (section 15.2): a small HDMI output in the PL. The R5F does the control, the PHY settings and the InfoFrames | About −10 k LUTs. Not sufficient for V5 alone (+48 k LUTs, K277) | Change of the HDMI design of the base system: proposal in `PLAN.md` first |

Not for the RPU: the EE code, the VIF1 dry run, the GS queue and the DMAC (K282). VU1 and the GS raster: the R5F is too slow and has no PS2 float rules. The IPU (MPEG of the intro): a free A53 core is the better place.

## 18. Area study A4: a second VU1 core for 50 pictures each second (2026-11-24, K289)

Question of the user: can the device get the area for a second VU1 core? The target is 20 ms for each fight frame. One VU1 core needs at least 25.4 ms (K276), and a rewrite of the VU1 programs gives at most 1.7 % (K288).
The base is the placed checkpoint of VU43 (`report_utilization -hierarchical`, copy in `firmware/build/zcu106/vu43/design_1_wrapper_utilization_hier_placed.rpt`).

### 18.1 Area now

| Part | LUTs | Note |
|---|---:|---|
| Device XCZU7EV | 230400 | — |
| VU43, all | 180723 (78.4 %) | Routes with WNS −1.086 ns. VU23 did not route with 181951 LUTs (K209). Thus about 181 k LUTs is the limit of this design now |
| `vu1_port` | 40520 | `vu1_core` 36818 (`vu_upper` 18272, `vu_lower` 9421, `vu_flags` 8381), `vu_p1ddr` 2796 |
| `gs_core` | 99743 | `gs_tri_dda` 36188 (two `gs_tri_cov` 8820 and 8889), `gs_ttile` 29012 (each texture lane with its evaluator about 13.4 k), `gs_tile` 8783, texture unit of the pixel path about 8.2 k, `xfer` 2600, `line` 2570, `vertex` 2428, own logic 6381 |
| `gs_pcache` | 18033 | Page cache of the GS memory |
| HDMI output | 18.3 k | `hdmi_tx` 8394, `frmbuf_rd` 3215, `hdmi_phy` 2787, sound blocks 1886, AXI-Lite and control about 2.4 k |

### 18.2 What a second core needs

| Variant | LUTs more (Estimate) | LUTs after | Gain for VU1 | State |
|---|---:|---:|---|---|
| V1: two cores with speculation (`vu1_dual`, K202, K230) | About +69 k (each core about 51.8 k with SPEC, own logic about 2 k) | About 250 k (108 %) | Factor 1.55 (K202) | Does not fit |
| V5: two threads in one core with speculation (K230) | About +48 k | About 229 k (99 %) | Factor 1.41 (K201) | Does not route |
| Two cores without speculation | About +39 k | About 220 k (95 %) | Not safe: the last write of a dependent qword is not at a fixed PC, and all programs read VF5.z before they write it (K201, K202) | Not safe |

For 20 ms, VU1 needs about 1.27 pairs for each VU clock at 160 MHz (4.06 M pairs). Only V1 and V5 give this. The design can have about 181 k LUTs. Thus V5 needs about 48 k LUTs less in the other units, and V1 needs about 69 k less.

### 18.3 Area that can become free

| Id | Unit | LUTs less (Estimate) | Cost |
|---|---|---:|---|
| A4a | HDMI output as a small TMDS encoder with sound packets behind `gs_fbout` (A2f, RP8) | About 10 k to 12 k (the PHY and a small encoder stay) | Very large work, change of the base system (proposal and decision of the user). No frame cost |
| A4b | Second `gs_tri_cov` (COV2, A2d) | 8.9 k | GS clocks +1.8 % (K200) |
| A4c | Texture unit of the pixel path (A2e): the pixel path uses texture lane 0 | About 8.2 k | Large work, high risk (A2e). GS clocks not known |
| A4d | Second texture lane of `gs_ttile` (`TT_LANES=1`) | About 13.4 k | GS clocks not measured. Estimate: large, the lanes wait already with 2 lanes (K197) |
| A4e | SU_FAST (K231) | About 5.5 k | GS clocks +1.8 % |
| Sum | | About 46 k to 48 k | GS slower by more than 3.6 % plus A4c and A4d |

### 18.4 The GS condition

50 pictures each second also need the GS below 20 ms. In the first part of the fight the GS is busy in 92 % to 98 % of 27.87 ms, thus about 25.6 ms to 27.3 ms (K276). The GS needs about 22 % to 27 % fewer clocks. The last GS steps gave 1 % to 3 % each for about 5 k LUTs each (K200, K231). G-P (two raster units, about +30 k LUTs, K202) is the only known step with a large factor.

### 18.5 Result

1. V1 does not fit: even all of 18.3 (about 47 k) is less than the 69 k of V1.
2. V5 fits only with all of 18.3. Then the GS loses more than 3.6 % plus the unknown cost of A4c and A4d, while 20 ms needs a GS that is 22 % to 27 % faster.
3. The VU1 condition and the GS condition of 20 ms need about +48 k to +69 k and about +30 k LUTs together. The device has about 47 k LUTs that can become free, and most of them cost GS clocks.
4. Thus the area of the XCZU7EV stops 50 pictures each second in the fight (BLOCKED). With one VU1 core the limit is about 25 ms (about 40 pictures each second, Estimate from K276 and K288).
5. A non-speculative second core (+39 k) is safe only with a new rule for the dependent qwords and VF5.z. No such rule is known (K201, K202). It also needs nearly all of 18.3.

## 19. Plan: toward 40 pictures each second (2026-11-24, K290)

Target of the user: 25 ms for each fight frame (40 pictures each second). The two parts of the fight have different limits (K276). A gain in one part does not change the other part. The mean is (800 × A + 900 × B) / 1700.

### 19.1 Budget on VU43 (board, `vu/ps2run-p61t`)

| Part | Frames | Now | Limit | Floor (Estimate) |
|---|---|---:|---|---:|
| A | 9500 to 10300 | 27.42 ms | Emulation thread | GS about 25.5 ms to 27.1 ms |
| B | 10300 to 11200 | 29.28 ms | VU1 (4.22 M pairs, 0.934 pairs for each VU clock, 3.6 % without a program) | 26.4 ms (one pair for each VU clock) |
| Window | 9500 to 11200 | 28.38 ms (with the log), 28.17 ms without | — | About 26.4 ms |

25 ms is not possible with one VU1 core at 160 MHz: part B needs at least 26.4 ms. The realistic target is 26.5 ms to 27 ms (37 to 38 pictures each second).

### 19.2 Order of the work

| Step | Part | Work | Gain (Estimate) | Condition |
|---|---|---|---|---|
| 1 | B | Stall clocks for each cause with the values of VU43 (fight record, simulation) | Done (K291), section 19.3 | Use this table, not the table of section 16.4 |
| 2 | B | Separate PASS buffer in block RAM (K280). Done: VU44, window −0.06 ms (K292) | About −0.28 ms in part B, measured about −0.1 ms | No LUTs of the GS. VU43 has about 181 k LUTs, the route limit |
| 3 | B | The largest stall cause of step 1 | 0.3 ms to 1 ms in part B | Area only from units without GS cost (A3-1, A3-4) |
| 4 | A | Make the build of `p61t` reproducible (list of `--hot-inline`, profile), new profile of the emulation thread | Base for all CPU steps | 27.4 ms on the board |
| 5 | A | The largest item of the profile of step 4 | Down to the GS limit, about −0.5 ms to −1.5 ms | Each step with 3 runs |

Rejected: one clock for VU1 and the GS (K290). It saves about 0.9 k LUTs and gives no frame gain.

### 19.3 Result of step 1 (K291)

| Item | Share of the VU1 clocks in part B | Gain in part B (Estimate) | State |
|---|---:|---:|---|
| Time without a program (PASS, CODE, DATA with sync, K280) | 3.6 % of the time | Up to about 1.0 ms, PASS buffer about 0.3 ms | Step 2 |
| Lower word after LQ | 0.87 % | About 0.25 ms | Next candidate after step 2 |
| Flag words | 0.44 % | About 0.1 ms | Open |
| Stores and XGKICK while a packet goes out | 0.2 % | About 0.06 ms | Open |
| VF waits with the latency 4 of the PS2 | 4.4 % | Only with a float unit of 3 clocks | Not possible at 160 MHz |

Part B floor with the PS2 latency: about 27.8 ms. Window target: about 27.3 ms (Estimate, 36.6 pictures each second).

## 20. Study: Dynamic Function eXchange (DFX) for parts of the design (2026-11-24, not started)

Idea of the user: reconfigure a part of the PL for each frame or for each phase of the game. The DFX region has different designs, and the static part keeps the shared logic.

### 20.1 Limits

| Item | Value | Source |
|---|---|---|
| Full bitstream of VU43 | 19.3 MB for 230400 LUTs | `zcu106_hdmi_gs.bit` |
| Partial bitstream for a region of about 40 k LUTs (one VU1 core) | About 3 MB to 4 MB | Estimate: the share of the device, block RAM columns included |
| ICAPE3 | 32 bits at up to 200 MHz: up to 800 MB/s, needs an own DMA controller | Literature (section 20.5) |
| PCAP (Linux FPGA manager) | Up to about 256 MB/s for the hardware, plus the time of the software | Literature |
| Time for a region of 3 MB to 4 MB | About 4 ms to 5 ms (ICAP) or 12 ms to 16 ms (PCAP), Estimate | — |
| State in the region | Block RAM and registers of the region lose their values. VU1 memory, VU1 registers and the GS memory must stay in the static part, or the design saves them | UG909 |

### 20.2 Change for each frame: not useful in the fight

The units work at the same time, not one after the other (K290): in part B VU1_ACT is 99 % and the GS is busy in 82 % to 88 % of the time. In part A the GS is busy in 90 % to 99 % and VU1 in 88 % to 96 %. Thus no unit has a free phase of 4 ms or more in a frame. Two changes in each frame cost 8 ms to 30 ms of a frame of 28 ms. This scenario gives no gain. A frame line with a resolution of about 0.1 ms can find free phases that the 5 s counters do not show (step D1).

### 20.3 Scenarios with a chance

| Id | Scenario | Change | Gain (Estimate) | Risk |
|---|---|---|---|---|
| D-A | Two variants for the phases of the game: the design of now for GS-bound phases (part A, title menu), and a variant for VU1-bound phases (part B) with V5 (two VU1 threads, +48 k LUTs, K230) in the area of GS units that part B uses less (second texture lane, COV2, texture unit of the pixel path, A4) | At a phase change, a few times each minute | Part B 29.3 ms to about 27 ms, then the GS and the emulation thread are the limit. Window about −1 ms | Very large: V5 does not route yet. Floorplan at 78 % LUTs. The GS must stop at the change |
| D-B | Hardware for the hot VU1 programs: each hot program is a fixed pipeline (no instruction decode, one vertex for each clock or more). The region gets the pipelines of the programs of a scene | At a scene change | Not known. If few programs give most of the pairs of part B, the floor of 1 pair for each clock goes away | Very large: a compiler from VU1 code to VHDL. A fall-back to `vu1_core` for all other programs |
| D-C | Change for each frame with free phases | Twice in each frame | Only if D1 finds free phases of more than about 10 ms | See 20.2 |

### 20.4 Steps for a test

| Step | Work | Gate |
|---|---|---|
| D0 | Count: the share of the pairs of part B for each VU1 program (code without the data), from the record of K291 | D-B continues only if 3 to 5 programs give 60 % or more of the pairs |
| D1 | Frame line: a counter unit in the PL writes GS busy and VU1_ACT each 0.1 ms into a ring. A run of the fight | D-C continues only with free phases of 10 ms or more |
| D2 | Test design `zcu106_dfx_test` (own TOPLEVEL, not the GS design): a static part with an AXI register, a DFX region of 5 k, 20 k and 40 k LUTs with two variants. Load the partial bitstream through the Linux FPGA manager and through an own ICAP DMA. Measure the time with a counter of the PL, check the function after each change | Time for a region of 40 k LUTs ≤ 5 ms (ICAP) |
| D3 | Only after D0 to D2: a design decision of the user (D-A or D-B) | — |

### 20.5 Sources

- AMD UG909, Dynamic Function eXchange through ICAP for Zynq devices: https://docs.amd.com/r/2023.2-English/ug909-vivado-partial-reconfiguration/Dynamic-Function-eXchange-through-ICAP-for-Zynq-Devices
- AMD UG909, configuration time: https://docs.amd.com/r/2020.2-English/ug909-vivado-partial-reconfiguration/Configuration-Time
- VR-ZYCAP (ICAP 800 MB/s at 200 MHz, PCAP 256 MB/s): https://e-archivo.uc3m.es/bitstream/10016/33501/1/VR-ZYCAP_Electronics_2021.pdf
