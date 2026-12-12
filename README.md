# fpga-ps2

fpga-ps2 runs recompiled PlayStation 2 games on an AMD Zynq UltraScale+ board. The board does not interpret the game
code instruction by instruction. A static recompiler changes the MIPS code of the game into C++, and clang compiles it
for the Cortex-A53 cores. The Graphics Synthesizer (GS) and the vector unit VU1 are new hardware in VHDL in the
programmable logic (PL). Linux (Ubuntu 24.04) runs on the board. The picture and the sound go to the HDMI output.

> **Standing on the shoulders of giants.** fpga-ps2 is only a small layer on top of the work of many people.
> The recompiler and the runtime come from ps2-native-recomp and ps2-web-recomp. The knowledge of the PS2 hardware
> comes from many years of work of the PS2 emulator and homebrew communities. The kernel, the drivers, the HDMI IP
> and the board files come from AMD/Xilinx and the Linux community. fpga-ps2 adds these parts:
>
> - a GS and a VU1 in VHDL for the PL
> - a backend of the runtime that sends the GS data to the PL
> - the speed work on the runtime for the Cortex-A53 (in the fork of ps2-native-recomp)
> - the board support of the ZCU106 and the build flows
>
> None of this exists without the projects in the section [Credits](#credits). Please read that section first.

This is a hobby project. It is not affiliated with Sony Interactive Entertainment, AMD/Xilinx or the authors of the
projects in the credits. "PlayStation" and "PS2" are trademarks of Sony Interactive Entertainment.
**This repository contains no BIOS, no game, no game code and no Sony SDK file.** Please report problems of
fpga-ps2 here, not to the other projects.

## Status

| Item | State |
|---|---|
| Board | AMD ZCU106 (Zynq UltraScale+ XCZU7EV) only. Other boards are not supported now. |
| Tested game | God of War II, US DVD-9 (SCUS_974.81, NTSC). The tests use this game only. |
| Other tests | ps2sdk samples and gsKit examples (homebrew), ps2autotests (qemu) |
| Picture | HDMI 640x480 at 60 Hz (NTSC) or 720x576 at 50 Hz (PAL) |
| Sound | HDMI audio of the ZCU106 (ALSA) |
| Input | keyboard or game controller through Linux evdev (K81) |
| Speed | Not real time yet. The game runs with fewer pictures each second (section [Results](#results)) |
| Maturity | Experimental. The bitstream of the results does not meet the timing (see below) |

## Architecture

```text
 PC (x86-64)                                      ZCU106 board
 -----------                                      ------------
 game disc (your own copy)                         PS: 4x Cortex-A53, Ubuntu 24.04 (NFS root)
   |                                               +--------------------------------------------+
   v                                               | ps2run (runtime of ps2-native-recomp)      |
 eerecomp: EE code (MIPS R5900) -> C++             |  - EE: the recompiled game code             |
 vurecomp: VU programs -> C++                      |  - IOP, SPU2, DMA, VIF, timers (emulated)   |
   |                                               |  - FPGA GS backend (PS2_GS=fpga)            |
   v                                               |  - ALSA sound, evdev pad                    |
 clang 18 (aarch64, PGO) -> ps2run  ---TFTP/NFS--> +------------------+-------------------------+
                                                                      | GIF ring and VU1 data
                                                                      | in DDR (AXI HP ports)
                                                   PL (VHDL)          v
                                                   +--------------------------------------------+
                                                   | vu1_port, vu1_core   VU1 micro programs     |
                                                   | gs_gifdma, gif_unpack   GIF paths 1 to 3    |
                                                   | gs_core: setup, raster (tiles), texture,    |
                                                   |   CLUT, Z test, blend, transfers            |
                                                   | gs_pcache, gs_pstore   GS memory in URAM    |
                                                   | gs_pcrtc, gs_fbout   picture to DDR (XR24)  |
                                                   +----------------------+---------------------+
                                                                          v
                                                   frame buffer read, HDMI TX subsystem (AMD IP),
                                                   audio formatter  -->  HDMI output
```

1. On the PC, the recompiler of ps2-native-recomp reads the game program from the disc image. It writes C++ code for
   the EE program and for the VU programs. clang compiles this code and the runtime into one aarch64 program.
2. On the board, the Cortex-A53 cores run this program. The runtime emulates the other parts of the PS2: the IOP,
   the SPU2, the DMA controller, the VIF and the timers.
3. With `PS2_GS=fpga`, the runtime does not draw on the CPU. It writes the GIF data into a ring in DDR. The PL reads
   the ring through AXI. With `PS2_VU1_FPGA=1`, the VU1 programs also run in the PL (`vu1_core`).
4. `gs_core` draws into the GS memory in the PL (URAM, `GS_MEM_ONCHIP=1`). `gs_pcrtc` reads the front buffer, and
   `gs_fbout` writes the picture into a frame buffer in DDR. The DRM plane of the HDMI design shows this buffer.
5. The runtime sends the sound to the HDMI audio of the board through ALSA.

The design document of the GS backend is [firmware/recomp/docs/gs-fpga-backend.md](firmware/recomp/docs/gs-fpga-backend.md).
The VHDL units are in `firmware/recomp/hdl/gs` (GS) and `firmware/recomp/hdl/vu` (VU1).

## Tests and benches

Each level of evidence is separate: simulation, synthesis and timing, hardware.

| Bench | Command | What it examines |
|---|---|---|
| Self-check | `make test` | pins of the clones, shell scripts, dry runs of all flows, uEnv block, host tests of the GS library, GS backend unit test, ALSA unit test, ASD-STE100 check of the documentation |
| VHDL testbenches | `PLATFORM=zcu106 FLOW=recomp make sim` | about 60 testbenches (NVC or GHDL). Random vectors and GS dumps from the CPU GS of the runtime. `SIM_LEVEL=full` runs all vectors |
| Mutation tests | `PLATFORM=zcu106 FLOW=recomp make mutate` | changes in the VHDL that the testbenches must find |
| Runtime tests | `PLATFORM=zcu106 FLOW=recomp make check` | tests of the runtime on aarch64 (qemu) |
| ps2autotests | `PLATFORM=zcu106 FLOW=recomp make autotests` | the ps2autotests on aarch64 (qemu) |
| Homebrew | `PLATFORM=zcu106 FLOW=recomp make homebrew` | ps2sdk samples and gsKit examples on x86-64 and aarch64, compare of the pictures |
| GS replay | `PLATFORM=zcu106 FLOW=recomp make gsreplay` | replay of GS dumps on x86-64 and aarch64 |
| Board run | `make board-stage`, `make board-collect` | homebrew programs with the FPGA GS on the board, compare with x86-64 |

### Results

The values come from the board with the God of War II disc. The game program, the saved states and the pictures
are not in the repository. Details and the history are in [PLAN_PERFORMANCE.md](PLAN_PERFORMANCE.md) and in
[KNOWLEDGE.md](KNOWLEDGE.md).

| Workload | Bitstream | Result | Evidence |
|---|---|---|---|
| Title menu | VU44 | 20.28 ms for each vsync. The GS is the limit (K266, K293) | hardware, 1 run |
| Fight, frames 9500 to 11200 | VU44 | 26.40 to 26.41 ms for each frame. 8 of 8 pictures equal to the reference pictures, EE cycles equal to the host (K320) | hardware, 4 runs |
| Intro video, frames 1500 to 3300 | VU44 | 24.81 to 24.90 ms for each frame (K320) | hardware, 4 runs |
| Menu and fight in real time (`PS2_EE_SCALE=auto`) | VU24 | 16.68 ms for each vsync, about 20 game pictures each second, sound correct (K222 to K224) | hardware |
| Target | | 16.67 ms for each frame (60 pictures each second) | |

The bitstreams VU41 to VU46 are measurement bitstreams: the GS clock (200 MHz) and the VU clock (160 MHz in VU44
to VU46) do not meet the timing (VU44: WNS −1.014 ns). They work on the test board, but this is not guaranteed.
In the fight, the CPU part of the runtime, VU1 and the GS are near their limits at the same time (`PLAN_PERFORMANCE.md`).

## Quick start

The procedures are in [doc/USAGE.md](doc/USAGE.md). Short version:

1. Install Vivado and Vitis 2025.2, clang 18, cmake, ninja, `qemu-user-static`, Python 3, Node.js and NVC or GHDL.
2. Clone the external sources and do the self-check:

       make checkouts
       make test

3. Put your lab addresses into `lab.local.mk` (see `firmware/common/lab.mk`).
4. Build the kernel, the root file system and the network boot:

       PLATFORM=zcu106 FLOW=kernel make build
       PLATFORM=zcu106 FLOW=rootfs make build
       PLATFORM=zcu106 FLOW=netboot make install
       PLATFORM=zcu106 FLOW=netboot make tftpboot

5. Build the design with the FPGA GS:

       PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make create
       PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi_gs FLOW=vivado make build

6. Build the runtime and the tools:

       PLATFORM=zcu106 FLOW=recomp make tools
       PLATFORM=zcu106 FLOW=recomp make build

## Documentation

| File | Content |
|---|---|
| [doc/USAGE.md](doc/USAGE.md) | build, network boot, runtime, GS dump, GS HDL, sound, board runs |
| [firmware/recomp/docs/gs-fpga-backend.md](firmware/recomp/docs/gs-fpga-backend.md) | design of the FPGA GS backend |
| [firmware/targets/zcu106/README.md](firmware/targets/zcu106/README.md) | the ZCU106 in fpga-ps2 |
| [firmware/targets/zcu106/gs-bringup.md](firmware/targets/zcu106/gs-bringup.md) | first hardware test of the FPGA GS |
| [firmware/targets/zcu106/sw/hdmi/README.md](firmware/targets/zcu106/sw/hdmi/README.md) | HDMI design and drivers of the base system |
| [KNOWLEDGE.md](KNOWLEDGE.md) | rules and problems that we found, with the solutions (K numbers) |
| [PLAN.md](PLAN.md) | decisions (D numbers), work packages (M numbers), open items (O numbers) |
| [PLAN_PERFORMANCE.md](PLAN_PERFORMANCE.md) | speed, area and timing of each unit, studies |
| [LICENSES/README.md](LICENSES/README.md) | licenses of the own work, the derived files and the third-party files |

The documentation obeys ASD-STE100 Simplified Technical English. The rules come from
[JAICHANGPARK/ASD-STE100](https://github.com/JAICHANGPARK/ASD-STE100). `make test` examines all Markdown files.

## Credits

fpga-ps2 uses the projects that follow. The flows clone them at pinned revisions
(`firmware/recomp/checkouts.txt`, `firmware/common/checkouts.txt`). They keep their own licenses
([LICENSES/README.md](LICENSES/README.md)).

| Project | Authors | What fpga-ps2 takes from it |
|---|---|---|
| [ps2-native-recomp](https://github.com/exoteric33/ps2-native-recomp) | exoteric33 and contributors (among them n0madic, Nahshon Graham and Stilgear) | the static recompiler and the runtime. fpga-ps2 uses the fork [ohrz/ps2-native-recomp](https://github.com/ohrz/ps2-native-recomp) with the aarch64 and FPGA changes |
| [ps2-web-recomp](https://github.com/snuri00/ps2-web-recomp) | Samir Nuri | the start of the recompiler and the runtime |
| [Play!](https://github.com/jpd002/Play-) | Jean-Philip Desjardins and contributors | the VLC tables of the MPEG decoder (in ps2-native-recomp, BSD-2-Clause) |
| [PCSX2](https://github.com/PCSX2/pcsx2) | the PCSX2 team | reference for the PS2 hardware (read only, no code copied). ps2-native-recomp downloads its patch files on request |
| [paraLLEl-GS](https://github.com/Arntzen-Software/parallel-gs) | Hans-Kristian Arntzen and contributors | the model for the GS interface of the runtime (read only, no code copied) |
| [ps2sdk](https://github.com/ps2dev/ps2sdk), [gsKit](https://github.com/ps2dev/gsKit), [ps2dev](https://github.com/ps2dev/ps2dev) | the ps2dev community | the homebrew samples and examples, the Docker image of the toolchain |
| [ps2autotests](https://github.com/unknownbrackets/ps2autotests) | Unknown W. Brackets and contributors | tests of the PS2 hardware for the runtime |
| [linux-xlnx](https://github.com/Xilinx/linux-xlnx), [hdmi-modules](https://github.com/Xilinx/hdmi-modules), [device-tree-xlnx](https://github.com/Xilinx/device-tree-xlnx), [soc-prebuilt-firmware](https://github.com/Xilinx/soc-prebuilt-firmware) | AMD/Xilinx and the Linux community | kernel, HDMI drivers, device tree generator, boot firmware, ZCU106 board files (Vivado board store) |
| [vivado-library](https://github.com/Digilent/vivado-library) | Digilent, Inc. | IP library of the Vivado flow |
| [ASD-STE100](https://github.com/JAICHANGPARK/ASD-STE100) | JAICHANGPARK | the rule engine of the documentation check |
| [NVC](https://github.com/nickg/nvc), [GHDL](https://github.com/ghdl/ghdl) | Nick Gasson, Tristan Gingold and contributors | the VHDL simulators of the testbenches |
| [LLVM/clang](https://llvm.org/), [QEMU](https://www.qemu.org/), [Ubuntu](https://ubuntu.com/) | their communities | compiler, aarch64 tests on the PC, root file system |
| [fpga-mister](https://github.com/ohrz/fpga-mister) | OHRZ, based on [MiSTer](https://github.com/MiSTer-devel) | sibling project for the same board family, the PSX GPU of MiSTer was a reference for the GS study |

The names come from the upstream repositories and their commit histories. The contributor lists of those
repositories are the complete record. If you like these projects, please support their authors.

An AI coding assistant (Claude, Anthropic) helped with the development of this code and its documentation.

## License

The own work of this repository has the MIT license ([LICENSE](LICENSE)). Some files are derived works or
third-party files with other licenses: [LICENSES/README.md](LICENSES/README.md).
