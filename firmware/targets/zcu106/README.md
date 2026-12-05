# ZCU106 in fpga-ps2

The ZCU106 has a Zynq UltraScale+ ZU7EV (four Cortex-A53, two Cortex-R5F, a Mali-400 MP2, PL with GTH
transceivers). It is the only board of fpga-ps2 now.

## Files

| Path | Content |
|---|---|
| `platform.mk` | Board profile. It includes `platform-base.mk` and changes the values of fpga-ps2. |
| `platform-base.mk` | Base profile: kernel, boot firmware, root file system |
| `netboot/uEnv-recomp.txt` | Template of boot menu entry 3. `RECOMP_DESIGN` (`zcu106_hdmi` or `zcu106_hdmi_gs`) selects the bitstream and the DTB |
| `gs-bringup.md` | Procedure of the first hardware test of the FPGA GS (`zcu106_hdmi_gs`) |
| `kernel-recomp.config` | Kernel options of fpga-ps2: `CONFIG_DRM_LIMA=m` (Mali-400 MP2) |
| `scripts/2025.2/zcu106_hdmi.tcl` | Vivado project of the HDMI design of the base system |
| `scripts/2025.2/zcu106_hdmi_gs.tcl` | Vivado project of the HDMI design with the FPGA GS (KNOWLEDGE K65) |
| `scripts/create-zcu106-hdmi-design.tcl` | Generator of `zcu106_hdmi.tcl` |
| `board_files/zcu106/2.6/` | Board files of AMD (Apache-2.0, `LICENSE` in the directory) |
| `constraints/zcu106_hdmi.xdc` | Pins and clocks of the HDMI design |
| `dts/` | Board device tree of the kernel and the HDMI nodes |
| `files/` | Kernel options of the board and the `uEnv.txt` template of the SD card |
| `sw/hdmi/` | HDMI drivers (patches for the Xilinx hdmi-modules), device tree script, services ([README](sw/hdmi/README.md)) |

## Values of fpga-ps2

| Variable | Value | Base profile |
|---|---|---|
| `PLATFORM_FLOWS` | `vivado kernel boot rootfs netboot recomp` | (in `platform.mk` only) |
| `BOOT_DEFAULT_TOPLEVEL` | `zcu106_hdmi` | `zcu106_hdmi` |
| `TFTP_DIR` | `recomp-zcu106` | `zcu106` |
| `RECOMP_KERNEL_FRAGMENTS` | `firmware/targets/zcu106/kernel-recomp.config` | (none) |
| `RECOMP_HOSTNAME` | `recomp-zcu106` | (`ubuntu-zcu106`) |
| `RECOMP_BOOTMENU` | `3` | (entries 0 to 2 are used) |

## Network

The addresses come from `firmware/common/lab.mk`. Put your own values into `lab.local.mk` in the repository root.

| Item | Variable |
|---|---|
| Board address | `LAB_BOARD_IP_zcu106` |
| TFTP and NFS server | `LAB_TFTP_SERVER_IP` |
| Console | `ttyPS0`, 115200 Bd, the USB UART of the board (interface 0) |
