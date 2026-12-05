# First hardware test of the FPGA GS (zcu106_hdmi_gs)

Status: done on the board on 2026-11-08 (KNOWLEDGE K67, K68). The expected values are the values of that test.

This procedure does the first test of the design `zcu106_hdmi_gs` on the ZCU106 (PLAN M5ak, KNOWLEDGE K65, K66).
The procedure boots the board one time with U-Boot commands. Thus the SD card does not change.
The steps go from the TFTP files to a GS picture on the HDMI output.
Each step tells the expected result. Record each result as PASS, FAIL, NOT RUN or BLOCKED.
The column "Board access" of the procedure table tells which steps reset the board or write to the hardware.

## Values

| Item | Value | Source |
|---|---|---|
| Bitstream | `firmware/build/zcu106/2025.2/hw/bins/zcu106_hdmi_gs.bit.bin` | `FLOW=vivado make build` (K65) |
| Device tree | `firmware/build/zcu106/2025.2/hdmi_gs/system-zcu106-hdmi-gs.dtb` | `build-gs-dtb.sh` (K66) |
| GS registers | 0xB0000000, 64 KB window, 4 KiB used, UIO name `gs` | `zcu106-hdmi-gs.dtso`, `gs_regs.h` |
| GS interrupt | `pl_ps_irq0` bit 6, SPI 95, GIC ID 127, level high | K66 |
| Reserved memory | 0x70000000, 32 MiB, `no-map` | K66 |
| GS memory | 0x70000000, 4 MiB (generic `MEM_BASE_MB` = 1792) | K65 |
| GIF ring | 0x70400000, 1 MiB | K66 |
| Frame buffers | 0x70800000 (buffer 0) and 0x70B84000 (buffer 1), 1280 x 720, XRGB8888 | K66 |
| Board, server | `<board-ip>`, TFTP and NFS server `<server-ip>` | your network |
| Console | serial console of the board (`ttyPS0`, 115200 baud) | `files/uEnv.txt` |
| HDMI sink | a monitor or an HDMI capture device with the mode 720x576 at 50 Hz | `netboot/uEnv-recomp.txt` |

### PS registers of the AXI widths

The design uses `M_AXI_HPM1_FPD` and `S_AXI_HP2_FPD` with 128 bits (K65). The FSBL of the `BOOT.bin` on the card
belongs to a different design. Thus the PS can have other widths. The FSBL of the GS design is not used.

| Register | Address | Field | Expected value | Reset value |
|---|---|---|---|---|
| `FPD_SLCR` `AFI_FS` | 0xFD615000 | bits 9..8 `DW_SS0_SEL` (`M_AXI_HPM0_FPD`), bits 11..10 `DW_SS1_SEL` (`M_AXI_HPM1_FPD`). 00 = 32, 01 = 64, 10 = 128 bits | `(value & 0xF00) == 0xA00` | 0x00000A00 |
| `AFIFM4` `AFIFM_RDCTRL` (HP2) | 0xFD3A0000 | bits 1..0 `FABRIC_WIDTH`. 00 = 128, 01 = 64, 10 = 32 bits | `(value & 0x3) == 0` | 0x000003B0 |
| `AFIFM4` `AFIFM_WRCTRL` (HP2) | 0xFD3A0014 | bits 1..0 `FABRIC_WIDTH`, the same coding | `(value & 0x3) == 0` | 0x000003B0 |

Source of the addresses: the PS files that Vivado made for the GS design, in
`firmware/build/zcu106/2025.2/hw/zcu106_hdmi_gs/zcu106_hdmi_gs.gen/sources_1/bd/design_1/ip/design_1_zynq_ps_0/`.

- `psu_init.h`: `FPD_SLCR_AFI_FS_OFFSET` 0XFD615000, `AFIFM4_AFIFM_RDCTRL_OFFSET` 0XFD3A0000,
  `AFIFM4_AFIFM_WRCTRL_OFFSET` 0XFD3A0014. The `*_FABRIC_WIDTH_*` and `DW_SS*_SEL_*` macros give the field, the coding
  and the reset value.
- `psu_init.c`, function of the AFI widths: the GS design writes `AFI_FS` with mask 0xF00 and value 0xA00, and
  `AFIFM2`, `AFIFM3` and `AFIFM4` `RDCTRL` and `WRCTRL` with `FABRIC_WIDTH` 0. HP2 (`S_AXI_HP2_FPD`, `SAXIGP4`) is
  `AFIFM4`.
- The `psu_init.c` of `zcu106_hdmi` writes only `DW_SS0_SEL` (mask 0x300) and `AFIFM2`, `AFIFM3`. Thus with an FSBL
  of `zcu106_hdmi` the HP2 and HPM1 widths keep the reset value, which is 128 bits.

### GS registers with known values

| Register | Address | Expected value | Source |
|---|---|---|---|
| `ID` | 0xB0000000 | 0x47530001 | `GS_REGS_ID_VALUE` |
| `CORE_STATUS` | 0xB0000070 | bit 31 `PRESENT` = 1. Bit 16 `IDLE` = 1 and bits 15..0 = 0 after the reset, thus 0x80010000 | `gs_regs.h`, `gs_regs.vhd` line 384 |
| `CSR` low word | 0xB0000200 | `(value & 0xFFFFC000) == 0x551B4000`. Bit 13 is `FIELD`, bits 4..0 are events | `gs_regs.vhd` line 342 |
| `IMR` low word | 0xB0000210 | 0x00007F00 | `GS_REGS_IMR_RESET_VALUE` |
| `VSYNC_COUNT` | 0xB0000058 | increases by about 599 in 10 s (NTSC timer of `gs_vtimer` after the reset, 59.94 Hz) | `gs_vtimer.vhd` |

## Preparation on the PC (no hardware)

1. Load the Xilinx environment:

       source /opt/Xilinx/2025.2/Vivado/settings64.sh

2. Build `gsfpga_play` for aarch64. The action also runs the host tests and a dry run with qemu-aarch64:

       PLATFORM=zcu106 FLOW=recomp make gsplay

   Expected: `1450 checks, 0 errors`, `2829 checks, 0 errors`, the statistics of the dry run and
   `aarch64 binaries: .../gsfpga/gsfpga_play .../gsfpga/gs_drmshow`.

3. Make sure that the files of the design exist:

       ls -l firmware/build/zcu106/2025.2/hw/bins/zcu106_hdmi_gs.bit.bin firmware/build/zcu106/2025.2/hdmi_gs/system-zcu106-hdmi-gs.dtb

4. Write the dry run of the test dump. The board run must give the same first 10 lines:

       firmware/build/zcu106/recomp/gsfpga/gsfpga_play --dry-run --frames 15 firmware/build/zcu106/recomp/homebrew/x86/gskit-basic/gs.dump

   Expected (host, 2026-11-08): `vsync records: 15 (TV mode 15, PAL 15, no circuit 0), frames 1 to 15` and
   `gif quadwords: path 1 0, path 2 0, path 3 1672`.

5. Copy the board suite into the NFS root. The script copies the binaries, the scripts, the 13 GS dumps
   and the reference frames. It also writes `suite.list`, `VERSION` and `SHA256SUMS`:

       PLATFORM=zcu106 FLOW=recomp make gs-board-stage

   Expected (2026-11-08): `suite: .../var/tmp/hb/gs/suite (13 tests, 0 errors, 0 warnings)`.
   The directory has 558 MB (`draw-teapot.gsd` has 362 MB). Use `--frames "15 60"` for more frames.
   The dump graph has a reference only for frame 15. The suite gives NOT RUN for the other frames.

## Procedure

| Step | Action | Board access |
|---|---|---|
| 1 | Connect the board | none |
| 2 | Files on the TFTP server | none (sudo on the PC) |
| 3 | Files in the NFS root | none |
| 4 | Open the console and stop U-Boot, reset | **reset** |
| 5 | Boot with U-Boot commands | **PL load (`fpga load`) and boot** |
| 6 | `dmesg` checks | read only |
| 7 | `/proc/iomem`, UIO and interrupt | read only |
| 8 | PS register read: AXI widths and PL clock | **first `/dev/mem` access** |
| 9 | GS register read | **first access to the PL** |
| 10 | `gsfpga_play` run | **the GS writes to the DDR** |
| 10a | Board suite: all dumps, pixel compare | **the GS writes to the DDR** |
| 11 | HDMI picture | read only |
| 12 | Rollback | **reset** |

### Step 1: connect the board

1. Connect a terminal on the PC to the serial console of the board (115200 baud).
2. Connect the Ethernet port of the board to the network of the TFTP and NFS server.
3. Connect a monitor or an HDMI capture device to the HDMI output (the upper HDMI port).

### Step 2: files on the TFTP server

This step does not change the boot menu entry 3 of the card. Entry 3 loads the bitstream of the TFTP server
(`RECOMP_DESIGN`, PLAN M5ak).

1. Copy the files of the GS design to `/srv/tftp/recomp-zcu106` (sudo):

       PLATFORM=zcu106 FLOW=netboot RECOMP_DESIGN=zcu106_hdmi_gs make tftpboot

   Alternative without make:

       sudo cp firmware/build/zcu106/2025.2/hw/bins/zcu106_hdmi_gs.bit.bin firmware/build/zcu106/2025.2/hdmi_gs/system-zcu106-hdmi-gs.dtb /srv/tftp/recomp-zcu106/
       sudo chmod a+r /srv/tftp/recomp-zcu106/zcu106_hdmi_gs.bit.bin /srv/tftp/recomp-zcu106/system-zcu106-hdmi-gs.dtb

2. Make sure that the files are on the server:

       ls -l /srv/tftp/recomp-zcu106/

   Expected: `Image`, `zynqmp-zcu106-revA.dtb`, `zcu106_hdmi.bit.bin`, `system-zcu106-hdmi.dtb`,
   `zcu106_hdmi_gs.bit.bin` (19311092 bytes), `system-zcu106-hdmi-gs.dtb` (62053 bytes on 2026-11-08).

CAUTION: If entry 3 on the card uses the design `zcu106_hdmi_gs`, it loads `zcu106_hdmi_gs.bit.bin` from the TFTP
server. Thus a new file changes the design of entry 3.

### Step 3: files in the NFS root

The directory `/var/tmp/hb` of the NFS root is writable for all users.

1. Copy the program, the dump and the picture script to the NFS root:

       N=firmware/build/zcu106/ubuntu24.04-console-rootfs/var/tmp/hb/gs
       mkdir -p $N
       cp firmware/build/zcu106/recomp/gsfpga/gsfpga_play $N/
       cp firmware/build/zcu106/recomp/homebrew/x86/gskit-basic/gs.dump $N/gskit-basic.gsd
       cp firmware/recomp/tools/gsfpga/gs_fbshow.py firmware/recomp/tools/gsfpga/rd32.py $N/

2. Copy the DRM client for HDMI to the NFS root. `PLATFORM=zcu106 FLOW=recomp make gsplay` compiles it:

       cp firmware/build/zcu106/recomp/gsfpga/gs_drmshow $N/

### Step 4: open the console, stop U-Boot, reset

1. Open the serial console on the PC.
2. Reset the board (power cycle or JTAG).
3. Push a key on the console when U-Boot shows "Hit any key to stop autoboot".
4. Make sure that U-Boot shows its prompt.

   Expected: the prompt `ZynqMP>`. If the board shows the boot menu, do steps 2 and 3 again.

### Step 5: boot with U-Boot commands

The commands do not write to the card. Do not type `run remember` (it writes `bootmenu-last.txt`, K26).
Type each command on the serial console. Wait for the prompt `ZynqMP>` after each command.

1. Set the network values. Replace the values in angle brackets with the values of your network:

       setenv serverip <server-ip>; setenv ipaddr <board-ip>; setenv netmask <netmask>; setenv gatewayip <gateway-ip>

2. Load the bitstream into the PL:

       tftpboot 0x04000000 recomp-zcu106/zcu106_hdmi_gs.bit.bin && fpga load 0 0x04000000 ${filesize}

   Expected: `Bytes transferred = 19311092` and no error of `fpga load`. If `fpga load` fails, stop here and do step 12.

3. Load the kernel and the device tree of the GS design:

       tftpboot 0x00200000 recomp-zcu106/Image && tftpboot 0x00100000 recomp-zcu106/system-zcu106-hdmi-gs.dtb

4. Set the kernel arguments. This is one line. `<nfs-root>` is the absolute path of
   `firmware/build/zcu106/ubuntu24.04-console-rootfs` on the server (`NFS_ROOT`):

       setenv bootargs "console=ttyPS0,115200 root=/dev/nfs rw nfsroot=<server-ip>:<nfs-root>,v3,tcp ip=<board-ip>:<server-ip>:<gateway-ip>:<netmask>:recomp-zcu106:eth0:off systemd.unit=multi-user.target cpuidle.off=1 cma=256M uio_pdrv_genirq.of_id=generic-uio net.ifnames=0 video=HDMI-A-1:720x576@50"

5. Boot the kernel:

       booti 0x00200000 - 0x00100000

   Expected: the login prompt in less than 3 minutes.

6. Log in as `root` with the password of the root file system (`ROOTFS_PASSWORD`, default `fpga`).

### Step 6: dmesg checks

1. Examine the reserved memory and the CMA area:

       dmesg | grep -i -E 'reserved mem|cma'

   Expected: a line `OF: reserved mem: 0x0000000070000000..0x0000000071ffffff (32768 KiB) nomap non-reusable gs-memory@70000000`.
   A line `cma: Reserved 256 MiB at 0x...`. The CMA area must be fully below 0x70000000 or fully above 0x71ffffff.
   Estimate (not measured): the kernel puts CMA below 0x70000000, because 0x72000000 to 0x7fffffff has less than 256 MiB (K66).
   If the kernel shows a CMA error, stop here and do step 12.

2. Examine the HDMI drivers and the UIO driver:

       dmesg | grep -i -E 'uio|xlnx|hdmi|error|fail' | head -40
       lsmod | grep -E 'uio|xilinx_hdmi'

   Expected: `uio_pdrv_genirq` and `uio` are loaded. The HDMI modules are loaded as in K26. No error from `uio`.
   If `uio_pdrv_genirq` is not loaded, load it:

       modprobe uio_pdrv_genirq of_id=generic-uio

### Step 7: /proc/iomem, UIO and interrupt

1. Examine the address map:

       grep -i -E '70000000|b0000000' /proc/iomem

   Expected: `70000000-71ffffff : reserved` and a line for 0xb0000000 to 0xb000ffff with the name of the GS node
   (estimate: `gs@b0000000`). If a `System RAM` line includes 0x70000000, stop here and do step 12.

2. Find the UIO device of the GS:

       for d in /sys/class/uio/uio*; do echo "$d $(cat $d/name) $(cat $d/maps/map0/addr) $(cat $d/maps/map0/size)"; done

   Expected: one line with `gs 0x00000000b0000000 0x0000000000010000`. Write down the number N of `uioN`.

3. Examine the interrupt:

       grep -w gs /proc/interrupts

   Expected: a line with `GICv2 127 Level gs` and count 0.

### Step 8: PS registers and PL clock (first /dev/mem access)

CAUTION: A read of an address that the PS protects can stop the kernel. These addresses are PS registers.
Do the reads one at a time. Do not use `devmem2`: its `w` reads 64 bits on aarch64, and an address 4 modulo 8
gives "Bus error" (K67). `rd32.py` reads 32 bits.

1. Read the width of the master ports:

       python3 /var/tmp/hb/gs/rd32.py 0xFD615000

   Expected: `(value & 0xF00) == 0xA00` (`M_AXI_HPM0_FPD` and `M_AXI_HPM1_FPD` with 128 bits).

2. Read the widths of HP2:

       python3 /var/tmp/hb/gs/rd32.py 0xFD3A0000
       python3 /var/tmp/hb/gs/rd32.py 0xFD3A0014

   Expected: bits 1..0 are 00 in both values (128 bits, reset value 0x000003B0).

3. If a width is not 128 bits, stop here. Do not do steps 9 and 10. A wrong width gives wrong data on the port.
   Record the values as FAIL. A correction is a write in U-Boot before `fpga load`. Write a proposal for it in `PLAN.md`.

4. Read the frequency of `pl_clk0`. The MMCM of the GS needs 100 MHz:

       cat /sys/kernel/debug/clk/pl0_ref/clk_rate

   Expected: about 100000000 (the PS can give 99999000). If the value is far from 100 MHz, stop here.
   The MMCM then does not lock, and the GS register port has no clock. A read in step 9 can then stop the CPU.

### Step 9: GS register read (first access to the PL)

CAUTION: The register port `M_AXI_HPM1_FPD` uses the GS clock of the MMCM. If the PL does not have the GS design
or the clock does not run, a read can stop the CPU. Then only a reset helps (step 12).

1. Read the ID register:

       python3 /var/tmp/hb/gs/rd32.py 0xB0000000

   Expected: `0x47530001`.

2. Read `CORE_STATUS`:

       python3 /var/tmp/hb/gs/rd32.py 0xB0000070

   Expected: bit 31 is 1 (`PRESENT`). After the reset the value is 0x80010000.

3. Read `CSR` and `IMR`:

       python3 /var/tmp/hb/gs/rd32.py 0xB0000200
       python3 /var/tmp/hb/gs/rd32.py 0xB0000210

   Expected: `CSR` & 0xFFFFC000 = 0x551B4000. `IMR` = 0x00007F00.

4. Measure the vsync rate of `gs_vtimer`. This proves the GS clock:

       a=$(python3 /var/tmp/hb/gs/rd32.py 0xB0000058 | awk '{print $2}'); sleep 10; b=$(python3 /var/tmp/hb/gs/rd32.py 0xB0000058 | awk '{print $2}'); echo $((b - a))

   Expected: 598 to 600 (59.94 Hz NTSC). A different value shows a wrong GS clock or a wrong `pl_clk0`.

### Step 10: gsfpga_play run (the GS writes to the DDR)

The program needs root, because it uses `/dev/mem` for the ring and the frame buffers.
The options agree with the layout of K66 (see "Options of gsfpga_play" below).

1. Do the first run: 15 frames, without a clear of the GS memory:

       U=/dev/uioN
       /var/tmp/hb/gs/gsfpga_play --uio $U --ring 0x70400000 --ring-size 1M --fb 0x70800000 --fb-width 1280 --fb-height 720 --strict --verbose --frames 15 /var/tmp/hb/gs/gskit-basic.gsd; echo "exit $?"

   Expected (an estimate from the dry run and the model test, not measured on the board):
   - 15 lines `vsync N: frame N pmode 0000000000008046 smode2 0000000000000001 tv 1 pal 1 frame result done`
   - the 10 statistic lines of the dry run of the preparation, step 4
   - `ring: 1672 quadwords written`
   - `frames: started 15, done 15, dropped 0, skipped 0, no picture 0`
   - `hardware: frames 15, drops 0, vsync count ...`
   - `exit 0`

   Exit code 3 is a hardware error. The program prints the step and the error. Record the output as FAIL.

2. Examine the registers after the run:

       python3 /var/tmp/hb/gs/rd32.py 0xB0000044
       python3 /var/tmp/hb/gs/rd32.py 0xB000003C
       python3 /var/tmp/hb/gs/rd32.py 0xB0000070

   Expected: `MEM_STATUS` bit 1 (`ERROR`) = 0. `FB_COUNT` bits 15..0 = the value `hardware: frames` of the program,
   bits 31..16 (drops) = 0. `CORE_STATUS` bits 15..0 = 0 (no unsupported feature).

3. Do the second run: all 600 frames, with a clear of the GS memory (only tested with the model, K62):

       /var/tmp/hb/gs/gsfpga_play --uio $U --ring 0x70400000 --ring-size 1M --fb 0x70800000 --fb-width 1280 --fb-height 720 --strict --clear-gs-mem /var/tmp/hb/gs/gskit-basic.gsd; echo "exit $?"

   Expected: `frames: started 600, done 600, dropped 0` and `exit 0`. A PAL dump takes 12 s at 50 Hz.

4. If the UIO path fails, do the run with `/dev/mem` and the poll of `IRQ_STATUS`. Replace `--uio $U` with:

       --regs 0xB0000000

### Step 10a: board suite (the GS writes to the DDR)

The suite replays each dump up to its frame and compares the front buffer with the CPU GS picture.
Each dump gives one line PASS, FAIL or NOT RUN. A replay that takes more than its time limit stops (`timeout`).

CAUTION: Do steps 6 to 9 first. A register read without the GS design in the PL can stop the CPU.
The time limit of the suite cannot stop such a read.

1. Reproduce the result of K67 with the clear of the GS memory off:

       /var/tmp/hb/gs/suite/gs-board-suite.sh --no-clear-gs-mem gskit-basic; echo "exit $?"

   Expected: `PASS gskit-basic frame 15: play 0 (started 15, done 15, dropped 0, ...), IDENTICAL (327680 compared, 0 differ, ...)`.

2. Do the full suite. The default uses `--clear-gs-mem` (only tested with the model, K62):

       /var/tmp/hb/gs/suite/gs-board-suite.sh --verify; echo "exit $?"

   Expected: 13 lines and `summary: 13 PASS, 0 FAIL, 0 NOT RUN`. Exit code 0.
   Exit code 1 is one FAIL or more. Exit code 3 is BLOCKED (no root, no UIO device `gs`, wrong ID, a checksum).

3. If the run with `--clear-gs-mem` gives FAIL for each dump, do step 2 again with `--no-clear-gs-mem`.
   Record both results.

4. Get the results on the PC. The suite writes them into a new directory of the NFS root:

       ls firmware/build/zcu106/ubuntu24.04-console-rootfs/var/tmp/hb/gs/suite/results/

   Each test has `ID.play.log`, `ID.rd32.log`, `ID.board.ppm`, `ID.cmp.log` and `ID.diff.ppm` (ID is
   `NAME.fNNNNN`). `summary.txt` has all lines. Magenta pixels in `ID.diff.ppm` are the differences.

5. Compare a result again on the PC (the same script, the same verdict):

       python3 firmware/recomp/tools/gsfpga/gs_fbcmp.py <results>/gskit-basic.f00015.board.ppm firmware/build/zcu106/recomp/homebrew/x86/gskit-basic/frames/frame_00015.ppm

### Step 11: HDMI picture

Linux shows only its own DRM plane on HDMI (`xlnx-pl-disp`). The GS frame buffers are not on the plane.
`/dev/fb0` (`xlnxdrmfb`) accepts no `write` and no `mmap` (K67). Thus the DRM client `gs_drmshow` makes its own
plane buffer and copies the GS front buffer into it. `gs_fbshow.py` writes a PPM file.

CAUTION: Do not use 1280x720 or 720x480. The HDMI design of the base system gives no picture in these modes (K67), and
the modeset can wait for vblanks. The default mode of `gs_drmshow` is the PS2 mode (D7). This is 720x576 at 50 Hz (PAL), or
640x480 at 60 Hz if the GS is in the NTSC mode.

1. Make sure that the monitor or the HDMI capture device of step 1 shows the HDMI output.

2. Show color bars on HDMI for 30 s. This checks the HDMI path without the GS:

       /var/tmp/hb/gs/gs_drmshow --bars --seconds 30 &

3. Examine the picture.

   Expected: 8 vertical color bars.

4. Do step 10.1 again. Then show the GS front buffer for 60 s and examine the picture as in step 3:

       /var/tmp/hb/gs/gs_drmshow --seconds 60 &

   Expected: `gs_drmshow: /dev/dri/card2 connector 39 crtc 35 mode 720x576@50, GS buffers 0x70800000 0x70b84000`.
   The picture shows the 640 x 512 gskit-basic picture at x 40, y 32 of the 720 x 576 mode.

5. Write the front buffer to a file and compare it with the CPU GS picture:

       python3 /var/tmp/hb/gs/gs_fbshow.py --ppm /var/tmp/hb/gs/gskit-basic-15.ppm

       python3 /var/tmp/hb/gs/suite/gs_fbcmp.py /var/tmp/hb/gs/gskit-basic-15.ppm /var/tmp/hb/gs/suite/gskit-basic.f00015.ppm

   Expected: `placement: gs_fbout x 320 y 104, rectangle 640x512`, `0 differ` and `RESULT IDENTICAL`.

6. Show a full replay live, without a copy and with the vblank sync (K69):

       /var/tmp/hb/gs/gsfpga_play --uio $U --ring 0x70400000 --ring-size 1M --strict --drm-live /var/tmp/hb/gs/gskit-basic.gsd

   Expected: `drm: ... mode 720x576@50, buffers at 0x...` and at the end `drm: flips N, flip waits N, ..., errors 0`
   with N = the frames done.

7. After `gs_drmshow` stops, the CRTC can stay off. The HDMI console is then black until the next boot.

### Step 12: rollback (reset)

The test changes nothing on the card. The boot menu entry 3 on the card loads the design files of the TFTP server.

1. Reset the board (power cycle or JTAG). U-Boot then boots the remembered boot menu entry of the card.

2. Make sure that the board boots the old entry. Read the serial console.

3. Optional: remove the test files from the NFS root:

       rm -r firmware/build/zcu106/ubuntu24.04-console-rootfs/var/tmp/hb/gs

4. Close the serial console.

## Options of gsfpga_play

The check compares `gsfpga_play_main.c` and `gsplay_parse_args` (`gsfpga_play.c`) with the layout of K66.

| Option | Value | Check |
|---|---|---|
| `--uio /dev/uioN` | UIO device with the name `gs` | map 0, `gsfpga_open_uio` maps 4 KiB (`GS_REGS_BLOCK_SIZE`) of the 64 KB window |
| `--regs 0xB0000000` | alternative to `--uio` | `/dev/mem`, poll of `IRQ_STATUS`, no interrupt |
| `--ring 0x70400000` | GIF ring | multiple of 16, below 4 GiB, in the reserved region |
| `--ring-size 1M` | the default | 0x70400000 to 0x704FFFFF, below the frame buffers |
| `--fb 0x70800000` | frame buffer 0 | multiple of 16 |
| `--fb-width 1280 --fb-height 720` | the defaults, the HDMI mode of PLAN D7 | width a multiple of 4, stride 5120 (a multiple of 16) |
| buffer 1 | `--fb` + 1280 x 720 x 4 = 0x70B84000 | both buffers end at 0x70F08000, below the end of the 8 MiB window (0x71000000) |
| GS memory | no option | the generic `MEM_BASE_MB` = 1792 sets 0x70000000. The ring and the buffers do not overlap it |

The program maps the ring and the buffers with `/dev/mem` (`--ring-dev`, `--fb-dev` not given). The kernel maps a
`no-map` region as device memory. The library writes the ring with aligned 64-bit stores. `--cached` is not used,
thus no cache maintenance is necessary.

Exact command line for the board (replace N with the number of step 7.2):

    /var/tmp/hb/gs/gsfpga_play --uio /dev/uioN --ring 0x70400000 --ring-size 1M --fb 0x70800000 --fb-width 1280 --fb-height 720 --strict --verbose --frames 15 /var/tmp/hb/gs/gskit-basic.gsd

## Not checked by this procedure

- The interrupt rate and the time of each frame.
- The dumps with IMAGE transfers (`--clear-gs-mem` is the only IMAGE transfer of this procedure).
