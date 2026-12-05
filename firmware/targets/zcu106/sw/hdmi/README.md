# ZCU106: HDMI input and output (`zcu106_hdmi`)

The design `zcu106_hdmi` has an HDMI 2.0 (TMDS) receiver and transmitter on the two HDMI connectors of the ZCU106.
Linux controls them. The HDMI input is a V4L2 capture device, and the HDMI output is a DRM display.
The layout follows the AMD HDMI example design for the ZCU106. It uses the HDMI 2.0 Tx/Rx subsystem 3.2, the Video
PHY Controller 2.2 and three GTH lanes of quad 223.

```
HDMI in  -> GTH quad 223 (3 lanes) -> HDMI RX SS -> frame buffer write -> DDR  (V4L2 capture, /dev/video0)
DDR -> frame buffer read -> HDMI TX SS -> GTH quad 223 (3 lanes) + TMDS clock (LVDS) -> DP159 -> HDMI out (DRM)
PS --AXI-Lite--> PHY, RX SS, TX SS, frame buffers, AXI IIC (HDMI_CTL: Si5324, DP159, TMDS181), control GPIO
```

The output is the upper HDMI port. The input is the lower HDMI port (UG1244).

## Resolutions

| | Limit | Reason |
|---|---|---|
| Output | 4K60 (3840x2160 at 60 Hz, 8 bit RGB or 4:4:4, TMDS clock 594 MHz) | DP159 to 6 Gb/s for each lane (UG1244), GTH 5.94 Gb/s |
| Input | 4K60 (8 bit) | TMDS181 and GTH, `MAX_COLS/ROWS` 3840x2160 |
| Not possible | HDMI 2.1 (FRL), 4:4:4 4K60 with more than 8 bit, audio, HDCP | only three GTH lanes. The design has no audio and no HDCP. |

The bring-up uses 1080p60 (TMDS clock 148.5 MHz). This is below the 3.4 Gb/s of HDMI 1.4 and needs no scrambling.
4K60 needs the DP159 retimer and the SCDC TMDS clock ratio of the monitor. This is the next step.

## Files

The paths are relative to `firmware/targets/zcu106`.

| Path | Content |
|---|---|
| `scripts/create-zcu106-hdmi-design.tcl` | generator of the Vivado project script (block design with PS, PHY, RX SS, TX SS, frame buffers, IIC, GPIO) |
| `scripts/2025.2/zcu106_hdmi.tcl` | generated project script (`write_project_tcl`), input of `FLOW=vivado make create` |
| `constraints/zcu106_hdmi.xdc` | HDMI pins and reference clocks |
| `dts/zcu106-hdmi-user.dtsi` | device tree glue to the PL nodes of device-tree-xlnx: Si5324, DP159, clocks, formats |
| `sw/hdmi/build-hdmi-modules.sh` | Xilinx HDMI modules outside the kernel tree (`_Checkouts/hdmi-modules`, branch `xlnx_rel_v2025.2`) |
| `sw/hdmi/patches/` | patches of the HDMI modules |
| `sw/hdmi/build-hdmi-dtb.sh` | device tree: kernel `zynqmp-zcu106-revA.dts`, generated `pl.dtsi` and the glue |
| `sw/hdmi/install.conf` | bundle for `firmware/common/scripts/install-hdmi-bundle.sh` (bitstream, DTB, `uEnv.txt`, modules, services) |
| `sw/hdmi/zcu106-hdmi.service`, `zcu106-hdmi-start.sh` | load the drivers at boot (only with the HDMI device tree) |
| `sw/hdmi/hdmi-test.conf` | board values for `firmware/common/software/board/hdmi-rx/hdmi-test.sh` (status, modes, test pattern, capture, loopback) |

The VCU design `zcu106_hdmi_vcu` and its commands `encode` and `stream` are not in this repository.
Thus the VCU parts of `install.conf` and `hdmi-test.conf` have no effect here.

The kernel 6.12 has only the drivers for the HDMI 2.1 subsystems. The HDMI 2.0 IP of this board needs the
external modules `xilinx-vphy`, `xilinx-hdmi-rx`, `xilinx-hdmi-tx` and `dp159`. The kernel has the drivers of the
Si5324 (`clk-si5324`), the frame buffers, `xilinx-vipp` and `xlnx-pl-disp`.

## Build

Use the Vivado and Vitis 2025.2 environment. Type the commands in the root directory of this repository:

    PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi FLOW=vivado make create
    PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi VIVADO_JOBS=8 FLOW=vivado make build      # bins/zcu106_hdmi.bit(.bin)
    PLATFORM=zcu106 TOPLEVEL=zcu106_hdmi FLOW=vivado make xsa-export
    firmware/targets/zcu106/sw/hdmi/build-hdmi-modules.sh
    firmware/targets/zcu106/sw/hdmi/build-hdmi-dtb.sh
    PLATFORM=zcu106 FLOW=boot make copy                                           # uEnv.txt with boot menu entry 2

After a change of the design, make the project script again:

    cd firmware/build/zcu106/2025.2/hw
    vivado -mode batch -source ../../../../targets/zcu106/scripts/create-zcu106-hdmi-design.tcl \
        -tclargs zcu106_hdmi $(realpath ../../constraints/zcu106_hdmi.xdc) <out>/zcu106_hdmi.tcl

## SD card

    sudo firmware/common/scripts/install-hdmi-bundle.sh zcu106 <mounted partition 1> <mounted partition 2>
    firmware/common/scripts/install-hdmi-bundle.sh zcu106 --ssh fpga@<board-ip>     # or the board that runs

The kernel and the root file system on the card must come from `firmware/build/zcu106/2025.2/kernel`. The
modules agree only with that kernel.

The boot menu of `files/uEnv.txt` has these entries:

| Entry | Name | Function |
|---|---|---|
| 0 | `SD Boot` | kernel and root file system from the SD card, no PL design |
| 1 | `TFTP/NFS Boot` | kernel from the TFTP server, root file system over NFS, no PL design |
| 2 | `SD Boot - ZCU106 HDMI in/out` | U-Boot loads `zcu106_hdmi.bit.bin` into the PL, Linux boots `system-zcu106-hdmi.dtb` |
| 3 | `PS2 recomp` | the network boot of fpga-ps2 (`RECOMP_BOOTMENU := 3`, `FLOW=netboot make uenv`) |

The value `hdmi_video` in `uEnv.txt` sets the mode of the console on HDMI (fbcon). The default is empty. Then Linux
uses the preferred mode of the EDID of the sink, which is 1080p60 on a usual monitor. Set
`video=HDMI-A-1:<mode>` in `hdmi_video` to force a mode.

A DVI monitor on an HDMI-DVI adapter is single-link (pixel clock to 165 MHz). But it can announce a dual-link mode
as preferred (Dell U2711: 2560x1440, 241.5 MHz). That mode flickers or stays black. Thus patch 0006 of the TX
driver limits a sink without an HDMI vendor block in its EDID to 165 MHz. The console then uses the largest such
mode (U2711: 1920x1200 at 60 Hz, 154 MHz).

Install these packages on the board:

    sudo apt install i2c-tools v4l-utils libdrm-tests gpiod gstreamer1.0-tools gstreamer1.0-plugins-good gstreamer1.0-plugins-bad

## Bring-up

1. Type `sudo /opt/zcu106-hdmi/hdmi-test.sh status`. Make sure that `lsmod` shows the HDMI modules.
   Make sure that the kernel messages of `xilinx-vphy`, `si5324`, `dp159` and `xilinx-hdmi-tx/rx` show no error.
2. Make sure that the HDMI_CTL bus shows the I2C devices 0x68 (Si5324) and 0x5e (DP159). Make sure that the DRM
   connector and `/dev/video0` are there.
3. Connect a monitor or an HDMI capture device to the output. Type `hdmi-test.sh modes` and
   `hdmi-test.sh show 1920x1080@60`.
4. Connect a source to the input. Type `hdmi-test.sh capture` and `media-ctl -p`.
5. Type `hdmi-test.sh loopback [SECONDS]`. The output shows the input live (see below).

## Loopback from input to output

    sudo /opt/zcu106-hdmi/hdmi-test.sh loopback        # until Ctrl-C, prints the frame rate

`v4l2src` (frame buffer write) gives its buffers as dmabuf to `kmssink` (frame buffer read). There is no copy,
and the CPU is idle. The two frame buffers only copy. They do not change the color format or the size.
Thus the script sets these values when it starts:

1. An RX EDID without YCbCr 4:4:4 and 4:2:2. This is the Xilinx EDID of the driver with the two CTA-861 bits set
   to 0 (`VIDIOC_SUBDEV_S_EDID`). The source then sends RGB, and the capture format is `XR24` (BGRx). A monitor
   with an EDID without a CTA-861 block (U2711) gets DVI mode, which has only RGB.
2. An output mode that is equal to the input timing. If the monitor does not list the mode, a DRM EDID override
   (`/sys/kernel/debug/dri/drm-pl-disp-drvhdmi_tx/HDMI-A-1/edid_override`) adds the input timing as a detailed
   timing descriptor. `kmssink force-modesetting=true` sets this mode.

A reboot removes the two values. To remove the output override, type `echo -n reset > .../edid_override`.
Without the two values, a YCbCr source needs a CPU conversion (`videoconvert n-threads=4`, about 25 fps at
1080p50). A mode with a different size needs a software copy with borders (`videoconvertscale add-borders=true`,
about 26 fps into 1920x1200).

## Register map and control GPIO

| Block | Address (HPM0_FPD) | PL IRQ (SPI) |
|---|---|---|
| Video PHY Controller | 0xA0000000 | 89 |
| HDMI RX SS | 0xA0010000 | 90 |
| HDMI TX SS | 0xA0020000 (128 KB) | 91 |
| frame buffer write | 0xA0040000 | 92 |
| frame buffer read | 0xA0050000 | 93 |
| AXI IIC (HDMI_CTL) | 0xA0060000 | 94 |
| control GPIO | 0xA0070000 | |

| GPIO | Direction | Function |
|---|---|---|
| 0 | output | `HDMI_TX_EN` (output enable of the DP159) |
| 1 | output | `HDMI_SI5324_RST` (high = the Si5324 runs) |
| 2, 3 | output | reset of the frame buffer read and of the frame buffer write (the `xilinx-frmbuf` driver needs a reset GPIO) |
| 4 and up | input | `HDMI_RX_PWR_DET`, `HDMI_TX_HPD`, `HDMI_SI5324_LOL` |

The clock `pl_clk0` has 100 MHz (AXI-Lite, PHY DRP). The clock `pl_clk1` has 300 MHz (video stream, frame
buffers, HP ports).

## Test results (2026-10-08, kernel 6.12)

| Item | Result |
|---|---|
| Boot menu entry 2 | All modules probe (`xilinx-vphy` 02.02, `xilinx-hdmi-rx`, `dp159`, `xilinx-hdmi-tx`). `/dev/dri/card1` (`xlnx`), `/dev/video0` and `/dev/media0` are there. The HDMI_CTL bus shows 0x68 (Si5324), 0x5e (DP159), 0x50 (EEPROM) and 0x5c (TMDS181). |
| Output | A Dell U2711 on its DVI input (HDMI-DVI adapter). DDC and HPD find the monitor, and the EDID read is correct. The console and the `modetest` patterns are stable at 1920x1200 at 60 Hz. 2560x1440 at 60 Hz is not stable (single-link DVI). |
| Input | A camera with 1920x1080p50 (148.5 MHz). `v4l2-ctl -d /dev/v4l-subdev0 --query-dv-timings` shows the timing. The capture of `/dev/video0` (UYVY 1920x1080, `--stream-mmap`) gives 50.00 fps and a correct picture. A write to the SD card limits the capture to about 16 fps. |
| Loopback | The camera at 1080p50 as RGB to the U2711 at 1920x1080 at 50 Hz (EDID override). 50.00 fps, no frame loss, the CPU is idle. |
| Hot-plug of the output | Disconnect: the connector shows `disconnected`. Connect: `connected`, and the console comes back (1920x1200). A sink that comes after the boot also gets the console (patch 0003). |
| Hot-plug of the input | The camera disconnected: no signal. The camera connected again: 1080p50 after about 13 s. |

Before patch 0003, a sink that came after the boot got no console ("Cannot find any crtc or sizes", no `/dev/fb0`).
Do not force the connector with `video=HDMI-A-1:...e`. Without a sink, the forced fbdev modeset waits for vblanks
that do not come. Then the boot stops for about 100 s in udev, the mount of `/mnt/boot` times out, and
Linux goes into the emergency mode.

### Si5324 crystal

The crystal of the Si5324 has 114.285 MHz, as the device tree tells. The clock detector of the PHY measures the
clocks. The register `0xA000020C` gives the TX reference clock, and `0xA0000210` gives the RX TMDS clock. The gate
is 1 s on the AXI clock of 100 MHz, with a resolution of 2048 Hz.

| Clock | Set value | Measured value |
|---|---|---|
| Si5324 in free-run mode for 1920x1200 | 154.128 MHz | 154.145 MHz (+112 ppm) |
| camera | 148.5 MHz | +45 ppm |
| Si5324 for 2560x1440 | 241.5 MHz | 241.699 MHz (divider of the driver) |

A different crystal gives an error of some percent. The driver makes the modes in about 0.1 %, and HDMI
permits 0.5 %. Read the registers with 32-bit loads. On aarch64, `devmem2` reads 64 bits and fails on addresses
that end in 4 or C.

### Not tested

* 4K60. It needs a 4K monitor and a 4K source. The DP159 and TMDS181 values above 3.4 Gb/s are the next step.
* The RGB quantization range in the loopback. Possibly the camera sends the limited range, and the DVI monitor
  expects the full range.

## Lessons of the bring-up

All items are correct in the repository now.

* The `BOOT.bin` on the card belongs to a different design. Its FSBL sets `pl1_ref` to 9.375 MHz. The device
  tree sets it to 300 MHz (`assigned-clocks` on the frame buffers). Without this, the frame buffer cannot supply
  the transmitter, and the output has no picture.
* With `pl1_ref` at 9.375 MHz the full system was very slow. The boot took 2.5 min, not 15 s. With 300 MHz the
  HDMI boot takes 15 s, the same as the usual boot.
* A different design that a service loads into the PL at boot replaces the HDMI design. Then the HDMI driver
  stops the kernel. The file `zcu106-eth-ref-not-with-hdmi.conf` is a systemd drop-in for such a service of a
  10G design. That design is not in this repository.
* udev must not load `xilinx-hdmi-tx`. Its first fbdev modeset can wait about 100 s for vblanks, and this
  stops the boot. Thus `zcu106-hdmi-modprobe.conf` blocks the udev load, and `zcu106-hdmi.service` loads the module.
* Only root and the group `video` can read `/dev/video0` (`sudo usermod -aG video fpga`).

## Items that are not checked

* Polarity: the design uses `HDMI_RX_PWR_DET` as active low (`C_CD_INVERT`) and HPD not inverted, as the AMD
  example design does. The camera is found, thus this agrees.
* The design has no NIDRU (no DRU reference clock). Thus the receiver cannot receive TMDS rates below 250 Mb/s for
  each lane (pixel clock below 25 MHz).
* The RX EDID: the driver uses its Xilinx EDID (no `xilinx/xilinx-hdmi-rx-edid.bin`). The camera accepts it.
