# Licenses

## Own work

All files of this repository that the tables below do not list are the own work of OHRZ (Konstantin Schmidt).
They have the MIT license. The full text is in [../LICENSE](../LICENSE).

The own work includes these parts:

- the FPGA GS and the FPGA VU1 in VHDL (`firmware/recomp/hdl/`) and their testbenches
- the tools, scripts and board programs of `firmware/recomp/`
- the Vivado project scripts (`firmware/targets/zcu106/scripts/`) and the device tree overlays
- the build flows (`Makefile`, `Makefiles/`), the scripts of `firmware/common/` and the board profiles
- the documentation

## Derived files

These files change or extend the files of other projects. They are derived works and have the license of the
other project:

| Path | Origin | License | Text |
|---|---|---|---|
| `firmware/common/linux/patches/` | [linux-xlnx](https://github.com/Xilinx/linux-xlnx) (Linux kernel of AMD/Xilinx) | GPL-2.0 | [GPL-2.0.txt](GPL-2.0.txt) |
| `firmware/targets/zcu106/sw/hdmi/patches/` | [hdmi-modules](https://github.com/Xilinx/hdmi-modules) (HDMI drivers of AMD/Xilinx, kernel modules) | GPL-2.0 | [GPL-2.0.txt](GPL-2.0.txt) |
| `firmware/targets/zcu106/dts/zynqmp-zcu106-revA.dts` | [linux-xlnx](https://github.com/Xilinx/linux-xlnx), (C) 2016 to 2022 Xilinx, Inc., (C) 2022 to 2023 Advanced Micro Devices, Inc. | GPL-2.0-or-later | [GPL-2.0.txt](GPL-2.0.txt) |
| `firmware/targets/zcu106/dts/zcu106-hdmi-user.dtsi` | device tree nodes for the drivers of linux-xlnx and hdmi-modules | GPL-2.0 | [GPL-2.0.txt](GPL-2.0.txt) |

## Third-party files

| Path | Origin | License | Text |
|---|---|---|---|
| `firmware/targets/zcu106/board_files/zcu106/2.6/` | AMD board files of the ZCU106 ([XilinxBoardStore](https://github.com/Xilinx/XilinxBoardStore)), Copyright (C) 2023 Advanced Micro Devices, Inc. | Apache-2.0 | [Apache-2.0-AMD-board-files.txt](Apache-2.0-AMD-board-files.txt) |

## Not included

The flows clone the projects that follow at pinned revisions (`firmware/recomp/checkouts.txt`,
`firmware/common/checkouts.txt`). This repository does not distribute them. Their licenses apply to them and to
everything that you build from them:

| Project | License |
|---|---|
| [ps2-native-recomp](https://github.com/exoteric33/ps2-native-recomp), fork [ohrz/ps2-native-recomp](https://github.com/ohrz/ps2-native-recomp) | MIT (parts with their own notices, for example Play! under BSD-2-Clause) |
| [gsKit](https://github.com/ps2dev/gsKit) | AFL-2.0 |
| [ASD-STE100](https://github.com/JAICHANGPARK/ASD-STE100) (rule engine of the documentation check) | MIT |
| [linux-xlnx](https://github.com/Xilinx/linux-xlnx) | GPL-2.0 |
| [hdmi-modules](https://github.com/Xilinx/hdmi-modules), [device-tree-xlnx](https://github.com/Xilinx/device-tree-xlnx) | see the source files |
| [soc-prebuilt-firmware](https://github.com/Xilinx/soc-prebuilt-firmware) | AMD/Xilinx binary license (`LICENSE` of the repository) |
| [vivado-library](https://github.com/Digilent/vivado-library) | MIT |
| Ubuntu 24.04 packages of the root file system | the licenses of each package |

A bitstream contains the IP of AMD/Xilinx from the Vivado installation (Zynq UltraScale+ MPSoC, HDMI 1.4/2.0
subsystem, Video PHY, frame buffer, audio). The license of Vivado applies to this IP.

## No game data

This repository contains no ROM, BIOS, firmware, Sony SDK file or game image. It also contains no part of a
game program. You supply the files that you can legally use. The recompiled programs, saved states, GS dumps
and pictures of a game are game data: do not put them into a repository.

Who wrote the projects that fpga-ps2 uses: [../README.md](../README.md#credits).
